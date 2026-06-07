# Infrastructure Design Decisions

## 1. Terraform State Management

### Structure

State is partitioned by **account × region × component**. This minimises blast radius:
a failing plan in `prod/us-east-1/eks` cannot affect `prod/us-east-1/vpc`.

```
s3://eventsplatform-terraform-state-{account}/
├── dev/
│   └── us-east-1/
│       ├── vpc/terraform.tfstate
│       ├── eks/terraform.tfstate
│       └── rds/terraform.tfstate
├── staging/
│   ├── us-east-1/
│   └── ap-south-1/
└── prod/
    ├── us-east-1/
    │   ├── vpc/terraform.tfstate
    │   ├── eks/terraform.tfstate
    │   └── shared/terraform.tfstate    # TGW, Transit accounts
    └── ap-south-1/
        ├── vpc/terraform.tfstate
        └── eks/terraform.tfstate
```

**S3 bucket config:**
- Separate S3 bucket per AWS account (dev/staging/prod) — cross-account IAM roles for access
- Versioning: enabled (recover from bad applies)
- Server-side encryption: SSE-KMS
- DynamoDB table per account for state locking (prevents concurrent applies)

**Multi-team contributions:**
- Each team works in a sub-directory of the monorepo (e.g., `terraform/services/team-data/`)
- Atlantis runs Terraform plans on PRs scoped to changed directories only
- Atlantis applies require approval from CODEOWNERS of that directory
- No direct `terraform apply` from laptops in prod — only via CI

---

## 2. Drift Detection & Remediation

**Tooling:**
- **Atlantis** (primary): runs `terraform plan` on every PR. Plan output shown as PR comment. Merge = apply.
- **Driftctl** (or `terraform plan` in scheduled mode): runs daily as a GitHub Actions cron job against all prod state files. Posts diff to `#infra-drift` Slack channel.
- **AWS Config**: detects resource-level config changes (security group rules, IAM policies) independently of Terraform.

**Drift Remediation Process:**
1. Driftctl alert fires → auto-creates Jira ticket tagged `drift`
2. On-call SRE reviews: Is it intentional (someone made a safe manual fix under pressure)?
   - **Yes** → `terraform import` the resource, commit to code, close ticket
   - **No** → `terraform apply` to revert, root-cause why click-ops occurred, update runbook
3. Recurring drift in same resource → mandatory post-mortem, process improvement

**Metric to track**: `drift_resources_count` — target < 5 drifted resources at any time.

---

## 3. EU Expansion – Data Residency Architecture

### Requirement
EU customer data must never leave `eu-west-1`. A single control plane must manage deployments across all regions.

### Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                   Single Control Plane (us-east-1)              │
│   GitHub Actions + Atlantis + ArgoCD (multi-cluster)           │
│   ArgoCD ApplicationSets target clusters by label              │
└──────────┬──────────────────────────────┬───────────────────────┘
           │                              │
    ┌──────▼──────┐                ┌──────▼──────┐
    │  EKS Prod   │                │  EKS EU     │
    │  us-east-1  │                │  eu-west-1  │
    │             │                │             │
    │  All tenants│                │  EU tenants │
    │  excl. EU   │                │  ONLY       │
    └─────────────┘                └─────────────┘
           │                              │
    ┌──────▼──────┐                ┌──────▼──────┐
    │  RDS, S3    │                │  RDS, S3    │
    │  us-east-1  │                │  eu-west-1  │
    └─────────────┘                └─────────────┘
                          ✗ NO cross-region data flow for EU
```

### Cluster Isolation

- EU cluster runs in a **separate AWS account** (eu-prod) under the same AWS Organization
- Service Control Policy (SCP) at the OU level:
  ```json
  {
    "Effect": "Deny",
    "Action": ["s3:PutObject", "rds:CreateDBInstanceReadReplica"],
    "Resource": "*",
    "Condition": {
      "StringNotEquals": {"aws:RequestedRegion": "eu-west-1"}
    }
  }
  ```
  This denies any data write outside eu-west-1 at the IAM/SCP level — not just policy.

- **IAM permission boundary** on all EU workload roles:
  ```json
  {
    "Effect": "Deny",
    "Action": ["s3:*", "rds:*", "kinesis:*", "kafka:*"],
    "Resource": "*",
    "Condition": {
      "StringNotEquals": {"aws:RequestedRegion": "eu-west-1"}
    }
  }
  ```

### CI/CD Pipeline Enforcement

ArgoCD ApplicationSets use cluster selectors:

```yaml
# ApplicationSet – deploys to EU cluster only for EU-tagged apps
generators:
  - clusters:
      selector:
        matchLabels:
          region: eu-west-1
          data-residency: gdpr
template:
  spec:
    destination:
      server: "{{server}}"
      namespace: "{{metadata.annotations.namespace}}"
```

- Deployment pipeline checks tenant metadata before routing:
  ```bash
  # In GitHub Actions deploy step:
  TENANT_REGION=$(./scripts/get-tenant-region.sh $TENANT_ID)
  if [ "$TENANT_REGION" = "EU" ]; then
    argocd app sync ${APP_NAME}-eu --server argocd.eu-west-1.internal
  else
    argocd app sync ${APP_NAME}-us --server argocd.us-east-1.internal
  fi
  ```
- OPA Gatekeeper policy on EU cluster rejects any workload without `data-residency: gdpr` label
- Separate ECR registry in `eu-west-1` — images are replicated (not cross-region pulled)

### No Cross-Region Data Flow

- No VPC peering or TGW between EU VPC and US VPCs
- EU cluster has NO IAM permissions to US region resources
- Separate Kafka cluster in eu-west-1 (no cross-region replication of customer event data)
- CloudWatch Logs for EU cluster shipped to S3 in eu-west-1 only

### Audit & Compliance

- AWS Config + CloudTrail in eu-west-1 with GuardDuty enabled
- Quarterly IAM Access Analyzer review for cross-region resource access
- CloudTrail Lake query to detect any S3 `PutObject` to non-EU buckets from EU workload roles
