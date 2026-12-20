# DevOps Capstone: End-to-End Cloud-Native Platform

One command takes an empty AWS account to a secure, observable CRUD app on Amazon EKS, at
**https://w9.ebotprog.ink**. One more command removes everything that bills by the hour.

**Terraform** (VPC, EKS, IRSA, ECR, GitHub OIDC) → **GitHub Actions** (build, Trivy gate, push via OIDC)
→ **ArgoCD** (GitOps from the Helm chart) → **Prometheus / Grafana / Alertmanager → Discord**

📄 [Case study](docs/case-study.md) · 🏗️ [Architecture & decisions](docs/architecture.md) ·
📊 [Measured results](docs/metrics.md) · 🎬 Demo: [[VIDEO LINK]]

![Architecture](docs/diagrams/architecture.png)

## The repo set

| Repo | Role |
|---|---|
| **capstone** (this repo) | All AWS infrastructure as Terraform + bring-up / teardown / measure scripts + docs |
| [Week 3 repo](https://github.com/EbotProg/Learning-Devops-Week-3-Docker-Deep-Dive) | App (Next.js + Parse Server with Prometheus `/metrics`), Dockerfiles, CI pipeline with Trivy gate |
| [Week 9 repo](https://github.com/EbotProg/Learning-Devops-Week-9-Kubernetes-Fundamentals-and-Amazon-EKS) | Helm chart `charts/crud`, ArgoCD Application, monitoring values and alert rules (GitOps source of truth) |

## Layout

```
infra/foundation/   ECR x2, GitHub OIDC provider, CI role  (long-lived; adopted with terraform import)
infra/platform/     VPC, EKS (2 x m7i-flex.large), add-ons, IRSA roles for LB Controller + External Secrets
scripts/
  setup-cloudshell.sh   terraform / kubectl / helm into ~/bin
  import-foundation.sh  adopt the Week 11 ECR repos, OIDC provider and CI role into Terraform state
  bring-up.sh           platform + add-ons + monitoring + ArgoCD + DNS + smoke test (timed)
  measure.sh            recovery, self-heal, CI and bring-up numbers -> docs/metrics.md
  teardown.sh           apps (so the ALB is deleted) -> DNS record -> terraform destroy (timed)
docs/               case study, architecture, demo script, metrics
```

## Prerequisites (already in place from Weeks 8–11)

- S3 state bucket `ebotprog-terraform-state` + DynamoDB table `terraform-locks` (eu-north-1)
- Route 53 hosted zone `ebotprog.ink`, the ACM certificate referenced in `values-prod.yaml`
- Secrets Manager secret `crud/backend`, MongoDB Atlas cluster
- Week 9 repo cloned in CloudShell at `~/w9`, with the git-ignored `monitoring/monitoring-secrets.yaml` (Discord webhook)

## Run it (AWS CloudShell, eu-north-1)

```bash
# 0. Tools + code (the repo goes in /tmp: provider downloads are too big for CloudShell's 1 GB home;
#    state is in S3, so losing /tmp loses nothing)
git clone https://github.com/EbotProg/Learning-Devops-Week-12-Capstone-Project.git /tmp/capstone && cd /tmp/capstone
bash scripts/setup-cloudshell.sh && source ~/.bashrc
[ -d ~/w9 ] || git clone https://github.com/EbotProg/Learning-Devops-Week-9-Kubernetes-Fundamentals-and-Amazon-EKS.git ~/w9

# 1. Foundation (once): adopt what Week 11 created, then manage it
bash scripts/import-foundation.sh
cd infra/foundation && terraform plan      # check: NO "must be replaced"
terraform apply && cd ../..

# 2. Platform (each session, ~20-25 min, one command)
bash scripts/bring-up.sh

# 3. Numbers for the case study
bash scripts/measure.sh

# 4. ALWAYS at the end of a session
bash scripts/teardown.sh
```

## Security

- CI authenticates with **GitHub OIDC**: no AWS keys stored. The role trusts one owner, repo and branch, and can push to two ECR repos only
- CI has **no cluster access**. ArgoCD pulls from Git; rollback = `git revert`; `selfHeal` undoes manual changes
- **Trivy** blocks HIGH/CRITICAL findings; accepted exceptions are written down in `.trivyignore` with reasons. ECR scan-on-push is a second check
- Secrets live in **Secrets Manager**, synced by External Secrets through an **IRSA** role that can read `crud/backend-*` only
- Each controller has its **own IRSA role**; nodes are in private subnets
- `/metrics` is cluster-internal: the Ingress routes only `/parse` and `/`

## Cost

≈ $0.35–0.40/hour while the platform stack is up (EKS control plane, 2 nodes, NAT, ALB).
The foundation stack costs cents a month (ECR storage).

## Author

Achale Ebot · linkedin.com/in/achale-ebot-97bb29224
