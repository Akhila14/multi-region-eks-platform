# Multi-Region EKS Infrastructure Platform

Production-grade infrastructure platform for multi-region EKS workloads processing high-throughput event streams, covering IaC, CI/CD, observability, and cost optimization.

## Repository Structure

```
├── terraform/
│   ├── modules/
│   │   ├── vpc/          # Reusable multi-region VPC module
│   │   └── eks/          # EKS cluster module (private API, IRSA, mixed nodes)
│   └── environments/
│       └── prod/         # Multi-region production deployment
├── cicd/
│   └── .github/workflows/pipeline.yaml
├── kubernetes/
│   └── manifests/
│       ├── rollout.yaml          # Argo Rollouts canary config
│       └── external-secret.yaml  # ESO + AWS Secrets Manager
├── runbooks/
│   └── crashloop-event-ingestion.md
├── observability/
│   └── observability-design.md
└── docs/
    ├── design-decisions.md       # State mgmt, drift detection, EU residency
    └── cost-engineering.md       # 90-day cost reduction + FinOps process
```

## Key Decisions

- **Transit Gateway over VPC Peering** — hub-and-spoke scales better than N×(N-1)/2 peering connections
- **Mixed node groups** — On-Demand for system workloads, Spot (5 instance families) for stateless processors
- **SLO burn rate alerting** — replaces threshold alerts to reduce noise
- **Zero secrets in YAML** — External Secrets Operator pulls from AWS Secrets Manager via IRSA
- **Canary deployments** — Argo Rollouts with automated rollback on error rate, latency, and Kafka lag

## Prerequisites

- Terraform >= 1.5.0
- AWS CLI v2
- kubectl and Helm 3
- Argo Rollouts kubectl plugin
