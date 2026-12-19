# One command from an empty AWS account to a secure, observable app on EKS

**Achale Ebot** · DevOps training capstone · December 2026
Repos: [capstone](https://github.com/EbotProg/Learning-Devops-Week-12-Capstone-Project) · [app + CI](https://github.com/EbotProg/Learning-Devops-Week-3-Docker-Deep-Dive) · [GitOps](https://github.com/EbotProg/Learning-Devops-Week-9-Kubernetes-Fundamentals-and-Amazon-EKS) · Demo: [[VIDEO LINK]]

> **Before publishing:** replace every `[[...]]` with values from `docs/metrics.md`
> (`scripts/measure.sh`) and your Week 9 notes. Numbers already filled in come from
> runs recorded in Weeks 10–11.

**Summary.** A CRUD app (Next.js + Parse Server + MongoDB Atlas) now runs on Amazon EKS behind
HTTPS. Every image is scanned before it can ship, every release is a Git commit, and alerts reach
Discord. The whole platform comes up from an empty account with one command in
[[UP_TIME]] and goes down with another. The Trivy gate blocked 60+ known vulnerabilities, including
a critical Next.js remote code execution flaw. A manual change in the cluster is undone in about
3 seconds, and a bad release rolls back with `git revert` in 1 second.

## 1. The problem

By Week 9 the app ran on EKS, but getting there took **[[N]] manual commands** across eksctl,
four shell scripts, Helm, a DNS script and a console visit, spread over [[BEFORE_TIME]]. Each
step depended on the one before it. Tearing it down went wrong once: a leftover network interface
blocked the VPC deletion. There were also two security gaps. The Week 8 CI role trusted a
**wildcard**, so any branch could assume it. And until Week 11, nothing checked the images for
known vulnerabilities.

**Goal:** the platform should be rebuildable from code in one command, and a commit should become
a safe, observable release with no cluster access from CI.

## 2. Goals and non-goals

**Goals**
- All AWS infrastructure in Terraform, including resources that already existed
- Bring-up and teardown as single, timed commands
- No long-lived AWS credentials in CI or in Git
- Known HIGH/CRITICAL vulnerabilities blocked before an image reaches the registry
- Git as the only way to change what runs, with automatic drift correction
- Golden-signal dashboards and alerts that reach a phone

**Non-goals**
- Multi-region, or separate staging and production clusters (next step: ApplicationSets)
- Automatic image-tag promotion from CI to the GitOps repo. Releases are a deliberate commit
- Highly available networking (one NAT gateway)
- Managing the Route 53 zone, the ACM certificate and the Secrets Manager secret in Terraform.
  They outlive every cluster and were created once in Week 9

## 3. Architecture

![Architecture](diagrams/architecture.png)

Full diagram and decision table: [architecture.md](architecture.md).

1. **Terraform, two stacks.** *foundation*: both ECR repositories, the GitHub OIDC provider and
   the CI role. It stays up. *platform*: VPC, EKS, node group and IRSA roles. It gets
   created and destroyed per session. Destroying the cluster can never delete the images
   ArgoCD needs.
2. **CI** (Week 3 repo) builds the frontend and backend images and runs **Trivy**. Any HIGH or
   CRITICAL finding stops the pipeline. Clean images are pushed to ECR, tagged with the commit
   SHA, through an **OIDC role** that trusts one owner, one repo and one branch.
3. **Release** = change the tag in `values-prod.yaml` in the Week 9 repo and commit.
   **ArgoCD**, running in the cluster, applies it. CI never touches the cluster.
4. **External Secrets** reads `crud/backend` from Secrets Manager through its own IRSA role and
   creates the Kubernetes Secret. Git holds only the secret's name.
5. The **AWS Load Balancer Controller** turns the Ingress into one ALB with an ACM certificate
   (`https://w9.ebotprog.ink`, `/parse` → backend, `/` → frontend).
6. **Prometheus** scrapes the backend's `/metrics` (request rate, errors, latency histogram).
   **Grafana** shows them, and **Alertmanager** sends alerts to Discord.

## 4. Decisions and trade-offs

| Decision | Alternative | Why | What it cost |
|---|---|---|---|
| Terraform replaces eksctl | Keep eksctl | One tool and one state for all infra; plan/diff before changes | Had to recreate what eksctl did implicitly: subnet tags for the LB controller, the IRSA OIDC provider, ServiceAccounts |
| `terraform import` for Week 11 resources | Delete and recreate | `AWS_ROLE_ARN` in GitHub and all images keep working | An import script, and checking the plan showed no replacements |
| 2 × m7i-flex.large | 3 × t3.medium (original plan) | The Free plan rejects t3.medium; 8 GiB fits monitoring; 29 pods per node | Uses free credits faster per node, but one node fewer |
| GitOps pull (ArgoCD) | `helm upgrade` from CI | CI needs no cluster credentials; rollback = `git revert`; drift undone | A manual tag-bump commit per release |
| OIDC, exact `sub` | Wildcard trust (Week 8) | Only `master` of one repo can push images | Two `sub` patterns needed (classic + immutable-ID format) |
| Trivy hard gate + written exceptions | Warn only | Blocked 60+ findings; forced real fixes (npm `overrides`) | 2 `@graphql-tools/utils` CVEs accepted in `.trivyignore`: GraphQL is never mounted and the fix needs a major version Parse Server doesn't support |
| IRSA per controller | Node-role permissions | Each controller can do only its own job (the ESO role reads `crud/backend-*` only) | More IAM roles to manage |
| Single NAT | NAT per AZ | About half the NAT cost | An AZ outage cuts outbound traffic, including to Atlas |
| `includePath: false` on metrics | Per-URL labels | Parse URLs contain object IDs, so per-path labels would create a new series per object | No per-endpoint breakdown |

## 5. The hardest problem: nodes that never joined

**Symptom.** `eksctl create cluster` built the control plane, then the node group stack failed.
`kubectl get nodes` returned nothing.

**Investigation.**
1. The CloudFormation stack events for the node group showed `AsgInstanceLaunchFailures`.
2. `aws eks describe-nodegroup` returned `ResourceNotFoundException`, because the group had
   already rolled back.
3. The full event message gave the cause: *"The specified instance type is not eligible for
   Free Tier."* The account is on AWS's Free plan, which only launches free-tier-eligible
   instance types.

**Fix.** `aws ec2 describe-instance-types --filters Name=free-tier-eligible,Values=true` listed
`m7i-flex.large` (2 vCPU, 8 GiB, x86_64). That's twice t3.medium's memory, and 29 pods per node
instead of 17, so 2 nodes replaced 3. I skipped the arm64 types (t4g) because the images are
built for amd64. A second problem came up during the retry: eksctl turns on CloudFormation
**termination protection**, so the failed stack couldn't be deleted until I turned it off.

**Lesson.** Account-level limits fail late and far from where they're set. The capstone encodes
the answer: the instance type is a Terraform variable with the reason in its description, so the
next person doesn't rediscover it.

[[Add the most interesting problem from the Terraform migration itself, if one comes up. Likely
candidates: the LB controller can't discover subnets (missing tags), ESO `WebIdentityErr`
(ServiceAccount name mismatch), or the import plan wanting to replace a resource.]]

## 6. Results

Measured with `scripts/measure.sh` on [[DATE]]. Week 10/11 numbers are from those weeks' recorded runs.

| Metric | Before | After |
|---|---|---|
| Empty account → app live on HTTPS | [[BEFORE_TIME]], [[N]] manual commands | [[UP_TIME]], 1 command |
| Platform torn down | manual; blocked once by a leftover ENI | [[DOWN_TIME]], 1 command |
| Manual `kubectl scale` → reverted | stays until noticed | ~3 s |
| Bad release → rolled back | `helm rollback` by hand | 1 s after `git revert` |
| Known vulnerabilities blocked before ECR | not checked | 60+, incl. a critical Next.js RCE |
| AWS keys stored in CI | wildcard-trust role | 0 (OIDC, one repo + one branch) |
| Running cost | — | ≈ $0.35–0.40 / hour, only while up |

## 7. What I'd do next

- CI opens the tag-bump PR on the GitOps repo automatically (or ArgoCD Image Updater)
- Staging + production via ArgoCD ApplicationSets, promoted by PR
- IMMUTABLE ECR tags and signed images (cosign), with admission checks for signatures
- One NAT per AZ and a PodDisruptionBudget for the backend
- Manage the Atlas IP allow-list through the Atlas Terraform provider (today it's a manual step on every rebuild)

---

## LinkedIn post (paste, then attach the diagram or a carousel)

I finished my DevOps training capstone. One command now takes an empty AWS account to a
secure, monitored app on EKS, in [[UP_TIME]].

The stack: Terraform → GitHub Actions with a Trivy gate → ECR (through OIDC, no stored keys)
→ ArgoCD → EKS → Prometheus/Grafana with alerts in Discord.

What it caught and fixed:
→ The security gate blocked 60+ known vulnerabilities, including a critical Next.js RCE, before they could ship
→ A manual change in the cluster gets reverted in ~3 s. A bad release rolls back with git revert in 1 s
→ The CI role used to trust a wildcard. Now only one branch of one repo can push images

The decision I'd defend: CI never touches the cluster. It pushes a scanned image, and a Git
commit decides what runs.

The trade-off I accepted: one NAT gateway instead of one per AZ. It's cheaper but less resilient,
and it's the first thing I'd change for production.

The hardest bug: nodes that never joined, because the AWS Free plan silently refuses some
instance types. The fix and the reason now live in a Terraform variable description.

Repos + 4-min demo: [[LINK]]

#DevOps #AWS #Kubernetes #Terraform #GitOps #DevSecOps
