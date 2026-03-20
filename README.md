# Credit Karma GCP SRE Platform POC

Demonstrates Senior SRE II capabilities for Credit Karma's London Platform Engineering team:
GKE-based platform reliability, Cloud SQL MySQL HA with distributed replication, SLO/error-budget
engineering, and Python-based toil elimination — serving 140M+ members at 99.95% availability.

## Architecture

```
GitHub Actions (OIDC)
       │
       ▼
Artifact Registry ──► GKE Private Cluster (europe-west2)
                              │
                    ┌─────────┴──────────┐
                    │                    │
              SRE Node Pool        Cloud SQL MySQL
           (n2-standard-4)         Primary (HA/REGIONAL)
           autoscale 2-10              │
                    │              Read Replica
              Workload Identity    (distributed reads)
           (no SA keys stored)         │
                    │              Private IP only
              Prometheus/Grafana   (no public endpoint)
           (SLO error budgets,     Binary Log → PITR
            burn rate alerts,      InnoDB tuning
            replica lag alerts)    Slow query digest
```

## Key Technical Choices

| Decision | Rationale |
|---|---|
| Cloud SQL REGIONAL HA | Synchronous replication across zones — zero data loss on zonal failure |
| Binary log enabled | Required for async read replica + PITR (point-in-time recovery) |
| Private IP only + SSL required | No public Cloud SQL endpoint; in-transit encryption enforced |
| InnoDB buffer pool 4 GB | Maximises cache hit ratio; reduces disk I/O for analytics queries |
| Slow query log (1s threshold) | Surfaces InnoDB query impact without general_log overhead |
| GKE Workload Identity | Pods authenticate via GKE metadata server — no service account keys |
| GCP OIDC for GitHub Actions | No static credentials stored in GitHub Secrets |
| Error budget burn rate 14× | Multi-window alerting: page at 14× (fast burn), warn at 6× (slow burn) |

## SLO Framework

| SLO | Target | Alert |
|---|---|---|
| API Availability | 99.95% | Burn rate > 14× (P1) / > 6× (warning) |
| Cloud SQL Replica Lag | < 5s warn / < 30s critical | Page if > 30s |
| Platform Pod Availability | > 90% | Critical if < 90% for 5 min |
| P1 MTTR | < 30 min | Alert if incident open > 30 min |
| Toil Ratio | < 30% | Warning if > 30% over 7 days |

## Toil Elimination (Python)

```bash
# Run all checks (CI-safe — no real GCP API calls)
python scripts/toil_eliminator.py --check-all --skip-gcp

# Cloud SQL health + replica lag
python scripts/toil_eliminator.py --check-cloudsql --skip-gcp

# Pod health
python scripts/toil_eliminator.py --check-pods --skip-gcp

# Error budget report (JSON)
python scripts/toil_eliminator.py --error-budget --slo 0.9995 --skip-gcp --json
```

## Running Tests

```bash
pip install pytest pyyaml
pytest tests/ -v
```

Expected: **all tests PASS** (no external GCP dependencies required).

## Infrastructure Deployment

```bash
cd terraform
terraform init
terraform plan -var="project_id=YOUR_PROJECT" -var="db_password=SECRET"
terraform apply
```
