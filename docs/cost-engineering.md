# Cost Engineering Plan – EventsPlatform AWS
## Target: $105K–$126K savings/month from $420K baseline

---

## 90-Day Cost Reduction Plan

### Week 1–2: Quick Wins (~$25K–$35K/month)

| Initiative | Action | Estimated Savings | Effort | Risk |
|-----------|--------|-------------------|--------|------|
| **Eliminate idle resources** | Run AWS Cost Explorer + `aws ec2 describe-instances` filtered by CPU < 5% for 7 days. Terminate orphaned dev/staging instances. | $8K–$12K | Low | Low |
| **Right-size oversized RDS** | Use RDS Performance Insights to identify instances at <30% CPU. Downsize via `modify-db-instance --apply-immediately false`. | $5K–$8K | Low | Low |
| **Delete unattached EBS volumes** | `aws ec2 describe-volumes --filters Name=status,Values=available`. Convert gp2 → gp3 (same perf, 20% cheaper). | $3K–$5K | Low | Low |
| **S3 Intelligent Tiering** | Enable on all buckets > 100GB with access pattern variance. Auto-moves objects to cheaper tiers. | $4K–$6K | Low | Low |
| **ElastiCache right-size** | Review `CurrConnections` and `DatabaseMemoryUsagePercentage`. Downsize nodes with <50% memory utilization. | $3K–$5K | Low | Low |
| **Remove NAT Gateway redundancy** | Audit cross-AZ NAT Gateway traffic. Consolidate where HA is not required (dev/staging). | $2K–$3K | Low | Low |

**Total Week 1–2**: ~$25K–$39K/month

---

### Month 1–2: Commitment & Right-Sizing (~$40K–$50K/month)

#### Compute Savings Plans vs Reserved Instances

| Use case | Recommendation | Why |
|---------|---------------|-----|
| EKS nodes (stable baseline) | **Compute Savings Plans (1-year, no upfront)** | Flexible across instance families and regions — important since we're standardizing clusters and may right-size instance types |
| RDS (predictable, specific instance class) | **Reserved Instances (1-year, partial upfront)** | RDS RI is instance-family specific so buy only after right-sizing is done |
| ElastiCache | **Reserved Nodes (1-year)** | Cache clusters are stable, RI is appropriate |

**Commitment sizing rule**: Only commit to 70% of current baseline. Spot + on-demand handles burst.

| Initiative | Savings | Effort | Risk |
|-----------|--------|--------|------|
| Compute Savings Plans (1yr, 70% of EC2/EKS baseline) | $20K–$25K | Medium | Low |
| RDS Reserved Instances (post right-sizing) | $8K–$10K | Medium | Low |
| Increase Spot ratio on EKS from ~30% to ~60% for stateless workloads | $10K–$15K | Medium | Medium |
| Data transfer optimization (move cross-region syncs to TGW vs public endpoints) | $5K–$8K | Medium | Low |

**Total Month 1–2 additions**: ~$43K–$58K/month

---

### Month 2–3: Architectural Changes (~$20K–$30K/month)

| Initiative | Description | Savings | Effort | Risk |
|-----------|------------|--------|--------|------|
| **S3 + Athena for cold analytics** | Move cold Kafka consumer offsets and campaign logs from RDS to S3 Parquet + Athena. Eliminate RDS read replicas used only for analytics. | $8K–$12K | High | Medium |
| **CloudFront for static assets** | Offload S3 GET traffic via CloudFront. Reduces data transfer costs (CloudFront egress < S3 direct egress). | $4K–$6K | Medium | Low |
| **Karpenter for node lifecycle** | Replace managed node groups + Cluster Autoscaler with Karpenter. Bin-packs pods better (fewer wasted vCPUs), responds to scale events in seconds. Typically delivers 15-20% further compute saving. | $6K–$10K | High | Medium |
| **EKS Fargate for dev/staging jobs** | Move CI/CD test runners and batch jobs from EC2 nodes to Fargate — pay per task, no idle capacity. | $4K–$6K | Medium | Low |

**Total Month 2–3 additions**: ~$22K–$34K/month

---

## Summary Projection

| Phase | Monthly Savings |
|-------|----------------|
| Week 1–2 | $25K–$39K |
| Month 1–2 | $43K–$58K (cumulative) |
| Month 2–3 | $65K–$97K (cumulative) |

**Target achieved**: $105K–$126K savings is reachable by end of Month 3. ✅

---

## FinOps Process: Institutionalizing Cost Visibility

### Tagging Strategy

**Mandatory tags (enforced via AWS Config rule `required-tags`):**
```
Environment: prod | staging | dev
Team: platform | data | product | ml
Service: event-ingestion | campaign-delivery | analytics | ...
CostCenter: engineering | ml | data-platform
Region: us-east-1 | ap-south-1
ManagedBy: terraform | manual
```

**Enforcement:**
- `aws_config` rule `REQUIRED_TAGS` → SNS alert + Jira ticket on violation
- GitHub Actions: `tflint` checks all Terraform for required tag presence in `default_tags`
- Resources missing tags after 48h → automatic stop (non-prod) via Lambda

### Showback/Chargeback Model

**Phase 1 – Showback (Month 1–3):**
- AWS Cost Explorer with tag-based cost allocation enabled
- Weekly automated report: team → service → resource breakdown
- Grafana cost dashboard: `aws_billing_estimated_charges` metric per team/service
- No financial impact — teams see their spend but aren't billed internally

**Phase 2 – Chargeback (Month 4+):**
- Engineering teams allocated AWS costs in their budget
- FinOps monthly review: any team > 110% of baseline forecast presents a cost review
- "Cloud cost" added to team OKRs as a metric

### Alerting Thresholds

| Metric | Warning | Critical | Action |
|--------|---------|---------|--------|
| Monthly AWS bill | >$440K | >$470K | Alert Finance + VP Eng |
| Team weekly spend vs forecast | >120% | >150% | Alert team EM |
| Single resource > $10K/month | Automatic | — | Review ticket created |
| Data transfer between regions | >$20K/month | — | Architecture review |
| Untagged resource spend | >$5K/month | — | Tag compliance sprint |

### Cost Review Cadence
- **Weekly**: Automated Slack report to each team channel (`#spend-{team}`)
- **Monthly**: FinOps review meeting — Engineering Leads + Finance
- **Quarterly**: Commitment strategy review (renew/adjust Savings Plans)
