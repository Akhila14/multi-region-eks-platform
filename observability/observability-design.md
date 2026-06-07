# Observability Stack Design – EventsPlatform

## Architecture Overview

```
┌─────────────────────────────────────────────────────────────────────┐
│                         Data Sources                                 │
│  EKS nodes │ App pods │ RDS │ ElastiCache │ Kafka │ ALB │ Lambda    │
└──────┬──────┴────┬─────┴──────────────────────────────────────────┘
       │           │
  ┌────▼────┐  ┌───▼──────────────────────────────────────────────┐
  │ Metrics │  │              Logs & Traces                        │
  └────┬────┘  └───┬──────────────────────────────────────────────┘
       │           │
┌──────▼───────────▼───────────────────────────────────────────────┐
│                    Collection Layer                                │
│  Prometheus Operator │ OpenTelemetry Collector │ Fluent Bit       │
└──────┬───────────────────────┬──────────────────────────────────┘
       │                       │
┌──────▼──────────┐  ┌────────▼──────────────────────────────────┐
│  Thanos         │  │  Grafana Loki (logs) │ Tempo (traces)      │
│  (long-term     │  │  S3 backend          │ S3 backend          │
│   metrics, S3)  │  └───────────────────────────────────────────┘
└──────┬──────────┘
       │
┌──────▼──────────────────────────────────────────────────────────┐
│              Grafana (unified UI + Alerting)                     │
│  Dashboards │ SLO panels │ Alert rules │ On-call routing         │
└──────┬──────────────────────────────────────────────────────────┘
       │
┌──────▼───────────────────────────────────────────────────────────┐
│              Alertmanager → PagerDuty / Slack                    │
└──────────────────────────────────────────────────────────────────┘
```

---

## Pillar 1: Metrics

**Tooling**: Prometheus Operator + Thanos + Grafana

**Justification:**
- Prometheus Operator provides native Kubernetes service discovery — no manual scrape config
- Thanos adds: global query view across both regions, long-term S3 storage (avoid Prometheus disk bloat), deduplication of HA replicas
- OSS: no vendor lock-in, large ecosystem

**Cardinality Management (critical at 30B events/day):**
- Label hygiene: never use high-cardinality labels (user_id, request_id, campaign_id) on metrics. Use traces instead.
- `recording_rules.yaml` to pre-aggregate expensive queries
- `metric_relabel_configs` to drop cardinality bombs at scrape time:
  ```yaml
  metric_relabel_configs:
    - source_labels: [__name__]
      regex: '(go_gc_|python_gc_).*'
      action: drop
  ```
- Thanos Compact with downsampling: raw → 5m → 1h → for long-term retention
- Alert on cardinality growth: `prometheus_tsdb_symbol_table_size_bytes`

---

## Pillar 2: Logs

**Tooling**: Fluent Bit (agent) → Grafana Loki → S3 (storage)

**Justification:**
- Fluent Bit: lightweight DaemonSet, ~50MB RAM vs Fluentd's ~300MB
- Loki: index-free log storage (only indexes labels, not content). 10x cheaper than Elasticsearch at EventsPlatform's scale. Natively integrates with Grafana for correlated dashboards.
- S3 backend: pay-per-query via Loki's Thanos-like chunks, lifecycle policies for 30-day hot / 1-year cold

**Data flow:**
```
Pod stdout/stderr
  → Fluent Bit DaemonSet (tail /var/log/containers/)
  → Loki Distributor (ingest)
  → Loki Ingester (writes to S3 in chunks)
  → Grafana (query via LogQL)
```

**Log structure mandate**: JSON-structured logs only. Enforce via OPA/Gatekeeper admission webhook.

---

## Pillar 3: Traces

**Tooling**: OpenTelemetry SDK (app instrumentation) → OTel Collector → Grafana Tempo → S3

**Justification:**
- OpenTelemetry is the CNCF standard — no vendor lock-in, SDK available for all runtimes
- Tempo: cost-effective trace backend (no indexing, only trace ID lookup + tag search). Same S3 backend as Loki.
- Grafana correlates logs + metrics + traces in a single pane (Explore: switch from log line → trace in one click)

**Sampling strategy:**
- Head-based: sample 100% of error traces, 1% of success traces
- Tail-based: OTel Collector tail-sampling processor promotes slow traces (>200ms) from 1% to 100%

---

## Pillar 4: Events

**Tooling**: Kubernetes Events → kube-state-metrics → Prometheus; AWS CloudTrail → CloudWatch Events → Grafana

- Kubernetes events (OOMKilled, ImagePullBackOff, Node NotReady) shipped via kube-state-metrics to Prometheus
- AWS API events (security group changes, IAM policy changes) via CloudTrail → EventBridge → SNS → alert

---

## SLO-Based Alerting (vs Threshold Alerting)

### Why threshold alerting fails at scale
> 200 alerts/day with the majority non-actionable is the result of threshold alerts:
> - "CPU > 80% for 5 min" fires during normal batch jobs
> - They don't encode business impact
> - Engineers tune them down → alert coverage gaps

### SLO Error Budget Burn Rate Model

**SLO definition** (example: event-ingestion):
- SLO: 99.9% of events processed successfully within 500ms
- Error budget: 0.1% = 43.2 minutes/month of allowed downtime

**Burn rate alerts (multi-window):**
```yaml
# Fires when error budget is burning 14x faster than sustainable
# (would exhaust budget in ~2 hours at this rate)
- alert: EventIngestionFastBurn
  expr: |
    (
      sum(rate(events_processed_error_total[1h])) /
      sum(rate(events_processed_total[1h]))
    ) > (14 * 0.001)
    AND
    (
      sum(rate(events_processed_error_total[5m])) /
      sum(rate(events_processed_total[5m]))
    ) > (14 * 0.001)
  for: 2m
  labels:
    severity: page          # Wake someone up
  annotations:
    summary: "Error budget burning at 14x — exhausted in ~2h"

# Slow burn — degraded but not critical
- alert: EventIngestionSlowBurn
  expr: |
    (
      sum(rate(events_processed_error_total[6h])) /
      sum(rate(events_processed_total[6h]))
    ) > (2 * 0.001)
  for: 30m
  labels:
    severity: ticket        # Create a ticket, no page
```

**Why this reduces alert noise:**
- A brief CPU spike that resolves in 3 minutes doesn't consume enough error budget to fire
- Alerts are proportional to actual customer impact, not server metrics
- Target: < 5 actionable pages per on-call week

---

## Alert Noise Reduction Plan (60% auto-resolving)

**Phase 1: Audit (Week 1)**
- Export all alert rules. For each: count fires in last 90 days, count auto-resolutions within 5 min, check if any action was taken in PagerDuty
- Classify each as: Actionable | Flapping | Obsolete | Duplicate

**Phase 2: Remediate (Week 2–3)**
| Category | Action |
|----------|--------|
| Flapping (auto-resolves < 5 min) | Add `for: 10m` window or convert to SLO burn rate |
| Obsolete (no service exists) | Delete |
| Duplicate (same condition, 2 rules) | Consolidate |
| Actionable but noisy | Add deduplication in Alertmanager, improve runbook |

**Phase 3: Governance (Ongoing)**
- Require runbook URL in every alert annotation (PR check enforces this)
- Alert review in weekly SRE sync: review any alert that fired >3x/week with no human action
- Track alert fatigue metrics in Grafana:
  - `alerts_fired_total` by severity
  - `alerts_resolved_without_action_ratio`
  - Mean-time-to-acknowledge (MTTA) per alert
  - On-call hours paged per week
