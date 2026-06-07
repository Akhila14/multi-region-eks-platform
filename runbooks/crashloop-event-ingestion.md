# Runbook: KubePodCrashLooping – event-ingestion (Production)

**Severity**: P1 (if >50% pods affected) / P2 (partial)
**Owner**: On-call SRE
**Last Updated**: 2025
**Alert**: `KubePodCrashLooping` – namespace `event-ingestion`, cluster `eventsplatform-prod-use1`

---

## Context

The `event-ingestion` service receives inbound campaign events from all EventsPlatform customers and publishes them to a downstream Kafka topic (`events.raw`). CrashLooping pods mean events are being dropped or delayed, directly impacting customer campaign delivery SLAs.

**Blast radius**: ~40B events/day pass through this service. Every 5 minutes of full outage ≈ 139M dropped events.

---

## 1. Acknowledge & Triage (< 5 minutes)

```bash
# 1a. Acknowledge the alert in PagerDuty to stop escalation
#     (do this before any other action)

# 1b. Check cluster-wide health first
kubectl get nodes -o wide
kubectl top nodes

# 1c. How many pods are crashing?
kubectl get pods -n event-ingestion -o wide
kubectl get pods -n event-ingestion | grep -E 'CrashLoopBackOff|Error|OOMKilled'

# 1d. Get restart count and last state
kubectl describe pod <pod-name> -n event-ingestion | grep -A 10 "Last State"
```

**Triage decision at this step:**
- If ALL pods are crashing → likely a bad deployment or config change → **go to Section 2**
- If SOME pods are crashing in one AZ → node-level issue → **go to Section 3**
- If restarts just started after a recent deploy → bad release → **go to Section 2**

---

## 2. Determine Root Cause

### 2a. Read crash logs
```bash
# Current logs
kubectl logs <pod-name> -n event-ingestion --tail=200

# Logs from crashed container (previous run)
kubectl logs <pod-name> -n event-ingestion --previous --tail=200

# If log aggregation is set up (preferred)
# Grafana Loki: search for {namespace="event-ingestion"} |= "error" last 30min
```

### 2b. Check exit codes
```bash
kubectl describe pod <pod-name> -n event-ingestion | grep "Exit Code"
```

| Exit Code | Likely Cause |
|-----------|-------------|
| 1         | Application error / unhandled exception |
| 137       | OOMKilled – pod exceeded memory limit |
| 139       | Segfault |
| 143       | SIGTERM not handled (bad graceful shutdown) |

### 2c. Check recent changes
```bash
# Was there a recent rollout?
kubectl rollout history rollout/event-ingestion -n event-ingestion

# What changed?
kubectl rollout history rollout/event-ingestion -n event-ingestion --revision=<N>

# Check config maps and secrets for recent changes
kubectl describe configmap event-ingestion-config -n event-ingestion
```

### 2d. Check resource pressure
```bash
kubectl top pods -n event-ingestion
kubectl describe pod <pod-name> -n event-ingestion | grep -A 5 "Limits\|Requests"

# Check if Kafka downstream is healthy
kubectl exec -it <pod-name> -n event-ingestion -- \
  kafka-consumer-groups.sh --bootstrap-server $KAFKA_BOOTSTRAP_SERVERS \
  --describe --group event-ingestion
```

---

## 3. Decision Tree

```
Are ALL pods crashing?
├── YES → Was there a deploy in the last 2 hours?
│         ├── YES → ROLLBACK (Section 4a)
│         └── NO  → Check external deps (Kafka, DB) → HOTFIX if env issue (Section 4b)
└── NO  → Is it OOMKilled?
           ├── YES → SCALE-OUT immediately, then right-size (Section 4c)
           └── NO  → Is it isolated to one AZ/node?
                      ├── YES → Cordon the node, reschedule pods (Section 4d)
                      └── NO  → Escalate to service owner (Section 5)
```

---

## 4. Remediation Actions

### 4a. Rollback (preferred – fastest, lowest risk)
```bash
# Argo Rollouts – undo to previous stable revision
kubectl argo rollouts undo event-ingestion -n event-ingestion

# Monitor rollback
kubectl argo rollouts status event-ingestion -n event-ingestion

# Verify pods recover
kubectl get pods -n event-ingestion -w
```
⏱ Expected recovery: **2–5 minutes**

### 4b. Hotfix (when rollback is not possible / external dependency)
```bash
# Update a config value without a full deploy (e.g., Kafka endpoint changed)
# Edit the ExternalSecret or ConfigMap, then force pod restart
kubectl rollout restart rollout/event-ingestion -n event-ingestion

# If secrets need updating:
# 1. Update the secret in AWS Secrets Manager console / CLI
# 2. Force ESO to refresh
kubectl annotate externalsecret event-ingestion-secrets \
  force-sync=$(date +%s) -n event-ingestion
```

### 4c. Scale-Out (OOM / traffic spike)
```bash
# Immediately increase replicas to reduce per-pod load
kubectl scale rollout event-ingestion --replicas=30 -n event-ingestion

# Temporarily increase memory limit as a stopgap
kubectl set resources rollout event-ingestion \
  --limits=memory=4Gi --requests=memory=2Gi -n event-ingestion

# Check HPA bounds – ensure autoscaler can act
kubectl describe hpa event-ingestion -n event-ingestion
```
⏱ Expected recovery: **3–7 minutes**
📌 Follow up: open ticket to right-size resource limits after incident.

### 4d. Node Isolation
```bash
# Cordon the bad node (no new pods scheduled here)
kubectl cordon <node-name>

# Drain (evict pods to healthy nodes)
kubectl drain <node-name> --ignore-daemonsets --delete-emptydir-data --timeout=120s

# Verify pods rescheduled
kubectl get pods -n event-ingestion -o wide
```

---

## 5. Escalation Criteria

Escalate **immediately** if:
- Recovery is not observed within **15 minutes** of action
- All rollback/hotfix options have been tried and failed
- You identify a data corruption risk (wrong Kafka topic, malformed events)
- >10% of customers are likely impacted (check Kafka consumer lag > 500K)

**Escalation path:**
1. On-call Engineer → On-call Lead (PagerDuty escalation, 10 min auto-escalation)
2. On-call Lead → Service Owner (Slack: #incident-response + phone)
3. Service Owner → VP Engineering (for P0: full outage > 30 min)

---

## 6. Communication Templates

### Internal Slack (post to #incidents every 15 min)
```
🔴 INCIDENT IN PROGRESS – event-ingestion CrashLooping
Time: {{ HH:MM UTC }}
Impact: {{ N }} pods crashing, Kafka lag {{ N }} messages
Action taken: {{ rollback / hotfix / scale-out }}
Next update: {{ HH:MM UTC }}
IC: @{{ your-name }}
```

### Customer-Facing (Status Page – use for P0/P1 only)
```
Investigating: We are currently investigating reports of delays in campaign
event processing. Our team is actively working on a resolution and we will
provide updates every 15 minutes. We apologize for any inconvenience.
```
*Do NOT mention CrashLoopBackOff, Kubernetes, or specific infrastructure details externally.*

---

## 7. Post-Incident Review (PIR) – Required Artifacts

File the PIR document within **48 hours** of resolution. It must capture:

| Section | Content |
|---------|---------|
| **Incident timeline** | Exact timestamps: alert fired, acknowledged, root cause identified, remediation applied, recovery confirmed |
| **Root cause** | 5-whys analysis. What actually caused the crash? |
| **Detection gap** | How long did the issue exist before the alert fired? |
| **Impact** | Duration, estimated events dropped/delayed, customers affected, SLA breach? |
| **Remediation taken** | Exact commands/actions, who performed them |
| **What worked** | What helped resolve this quickly? |
| **What didn't work** | Where did the runbook fail or slow you down? |
| **Action items** | Specific, assignable tasks with DRI and due date. E.g.: "Add Kafka lag alert with 5-min window – @alice – by 2025-06-15" |
| **Runbook updates** | Any gaps identified in this document |

**PIR template**: [Confluence PIR Template](https://wiki.eventsplatform.com/pir-template)
**PIR review meeting**: Schedule within 5 business days, invite: on-call team, service owner, EM.
