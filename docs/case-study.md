# One command from an empty AWS account to a secure, observable app on EKS

**Achale Ebot** · DevOps training capstone · December 2026
Repos: [capstone](https://github.com/EbotProg/Learning-Devops-Week-12-Capstone-Project) · [app + CI](https://github.com/EbotProg/Learning-Devops-Week-3-Docker-Deep-Dive) · [GitOps](https://github.com/EbotProg/Learning-Devops-Week-9-Kubernetes-Fundamentals-and-Amazon-EKS) · Demo: [[VIDEO LINK]]

**Summary.** A CRUD app (Next.js + Parse Server + MongoDB Atlas) runs on Amazon EKS behind HTTPS.
Every image is scanned before it can ship, every release is a Git commit, and alerts reach Discord.
The whole platform comes up from an empty account with one command in about 20 minutes and goes
down with another in under 12. The Trivy gate blocked 60+ known vulnerabilities, including a critical
Next.js remote code execution flaw, and three weeks later blocked 24 newly published ones in code
nobody had changed. A manual change in the cluster is undone in 2 seconds, and a bad release rolls
back with `git revert` in 1 second.

## 1. The problem

By Week 9 the app ran on EKS, but getting there took about 10 manual commands across eksctl, four
shell scripts, Helm, a DNS script and a console visit, spread over an evening. Each step depended on
the one before it. Tearing it down went wrong once: a leftover network interface blocked the VPC
deletion. There were also two security gaps. The Week 8 CI role trusted a **wildcard**, so any
branch could assume it. And until Week 11, nothing checked the images for known vulnerabilities.

**Goal:** the platform should be rebuildable from code in one command, and a commit should become a
safe, observable release with no cluster access from CI.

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
- Managing the Route 53 zone, the ACM certificate and the Secrets Manager secret in Terraform. They
  outlive every cluster and are created once, with scripts from the Week 9 repo

## 3. Architecture

![Architecture](diagrams/architecture.png)

Full diagram and decision table: [architecture.md](architecture.md).

1. **Terraform, two stacks.** _foundation_: both ECR repositories, the GitHub OIDC provider and the
   CI role. It stays up. _platform_: VPC, EKS, node group and IRSA roles. It is created and
   destroyed per session. Destroying the cluster can never delete the images ArgoCD needs.
2. **CI** (Week 3 repo) builds the frontend and backend images and runs **Trivy**. Any HIGH or
   CRITICAL finding stops the pipeline. Clean images are pushed to ECR, tagged with the commit SHA,
   through an **OIDC role** that trusts one owner, one repo and one branch.
3. **Release** = change the tag in `values-prod.yaml` in the Week 9 repo and commit. **ArgoCD**,
   running in the cluster, applies it. CI never touches the cluster.
4. **External Secrets** reads `crud/backend` from Secrets Manager through its own IRSA role and
   creates the Kubernetes Secret. Git holds only the secret's name.
5. The **AWS Load Balancer Controller** turns the Ingress into one ALB with an ACM certificate
   (`https://w9.ebotprog.ink`, `/parse` → backend, `/` → frontend).
6. **Prometheus** scrapes the backend's `/metrics` (request rate, errors, latency histogram).
   **Grafana** shows them, and **Alertmanager** sends alerts to Discord.

## 4. Decisions and trade-offs

| Decision                                 | Alternative                   | Why                                                                                    | What it cost                                                                                                                                                         |
| ---------------------------------------- | ----------------------------- | -------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Terraform replaces eksctl                | Keep eksctl                   | One tool and one state for all infra; plan/diff before changes                         | Had to recreate what eksctl did implicitly: subnet tags for the LB controller, the IRSA OIDC provider, ServiceAccounts, and a security-group rule for metrics-server |
| `terraform import` for Week 11 resources | Delete and recreate           | `AWS_ROLE_ARN` in GitHub and all images keep working                                   | An import script, and checking the plan showed no replacements                                                                                                       |
| 2 × m7i-flex.large                       | 3 × t3.medium (original plan) | The Free plan rejects t3.medium; 8 GiB fits monitoring; 29 pods per node               | Uses free credits faster per node, but one node fewer                                                                                                                |
| GitOps pull (ArgoCD)                     | `helm upgrade` from CI        | CI needs no cluster credentials; rollback = `git revert`; drift undone                 | A manual tag-bump commit per release                                                                                                                                 |
| OIDC, exact `sub`                        | Wildcard trust (Week 8)       | Only `master` of one repo can push images                                              | Two `sub` patterns needed (classic + immutable-ID format)                                                                                                            |
| Trivy hard gate + written exceptions     | Warn only                     | Blocked 60+ findings; forced real fixes (npm `overrides`, `apk upgrade`)               | 2 `@graphql-tools/utils` CVEs accepted in `.trivyignore`: GraphQL is never mounted and the fix needs a major version Parse Server doesn't support                    |
| IRSA per controller                      | Node-role permissions         | Each controller can do only its own job (the ESO role reads `crud/backend-*` only)     | More IAM roles to manage                                                                                                                                             |
| Single NAT                               | NAT per AZ                    | About half the NAT cost                                                                | An AZ outage cuts outbound traffic, including to Atlas                                                                                                               |
| `includePath: false` on metrics          | Per-URL labels                | Parse URLs contain object IDs, so per-path labels would create a new series per object | No per-endpoint breakdown                                                                                                                                            |

## 5. The hardest problems

### 5.1 Nodes that never joined (Week 9)

**Symptom.** `eksctl create cluster` built the control plane, then the node group stack failed.
`kubectl get nodes` returned nothing.

**Investigation.**

1. The CloudFormation stack events for the node group showed `AsgInstanceLaunchFailures`.
2. `aws eks describe-nodegroup` returned `ResourceNotFoundException`, because the group had already
   rolled back.
3. The full event message gave the cause: _"The specified instance type is not eligible for Free
   Tier."_ The account is on AWS's Free plan, which only launches free-tier-eligible instance types.

**Fix.** `aws ec2 describe-instance-types --filters Name=free-tier-eligible,Values=true` listed
`m7i-flex.large` (2 vCPU, 8 GiB, x86_64). That's twice t3.medium's memory, and 29 pods per node
instead of 17, so 2 nodes replaced 3. I skipped the arm64 types (t4g) because the images are built
for amd64. During the retry, eksctl's CloudFormation **termination protection** also had to be
turned off before the failed stack could be deleted.

**Lesson.** Account-level limits fail late and far from where they're set. The instance type is now
a Terraform variable with the reason in its description, so the next person doesn't rediscover it.

### 5.2 The from-scratch rebuild: six hidden dependencies (20 Dec)

The first from-scratch `bring-up.sh` run took seven attempts. Each one exposed something the
incremental Week 9–11 setup had quietly depended on. Every fix went into code, not into a manual
step:

| #   | Symptom                                                                        | Root cause                                                                                                                                          | Fix (in code)                                                      |
| --- | ------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| 1   | ArgoCD **Degraded** although the site worked                                   | The EKS metrics-server add-on listens on port 10251; the Terraform module's node security group doesn't open it to the control plane (eksctl's did) | `node_security_group_additional_rules` in `infra/platform/main.tf` |
| 2   | `namespaces "crud" not found`                                                  | Alert rule applied before ArgoCD created the namespace                                                                                              | Script creates `crud` first                                        |
| 3   | NetworkPolicy invalid: `PUBLIC_SUBNET_CIDR_1`                                  | Week 11 template placeholders                                                                                                                       | Script fills in the new VPC's public subnets                       |
| 4   | `x509: certificate signed by unknown authority` from the LB controller webhook | `helm upgrade` regenerates the webhook certificate; running pods keep the old one                                                                   | Script restarts the controller after the upgrade                   |
| 5   | Backend `CreateContainerConfigError`                                           | Secrets Manager secret deleted in an earlier cleanup                                                                                                | Recreated; now a documented prerequisite                           |
| 6   | Ingress: `CertificateNotFound`                                                 | ACM certificate deleted in an earlier cleanup                                                                                                       | New certificate; ARN committed to the GitOps repo                  |

The hardest was **#1**, because the symptom was three layers away from the cause. I traced it from
the HPA events ("unable to fetch metrics"), to `kubectl top` saying the Metrics API was unavailable,
to the APIService condition showing a timeout on `https://<pod>:10251`, to a security-group default
that differs between eksctl and the Terraform module.

### 5.3 Smaller lessons from the rebuild

- **A misleading TLS error.** After a rebuild, the backend crash-looped with
  `SSL routines … tlsv1 alert internal error … SSL alert number 80`. It looked like a TLS bug. The
  real cause: Atlas rejects connections from IPs that aren't on its access list by aborting the TLS
  handshake. The new NAT gateway had a new public IP. Fix: add it to Atlas before the backend starts.
- **Orphaned load balancers.** To show the ArgoCD and Grafana UIs over a flaky connection, I exposed
  them temporarily as `LoadBalancer` Services. Switching them back to `ClusterIP` left both NLBs
  running: the controller kept failing to update the Service status and never deleted them.
  Deleting the Services triggered the controller's clean-up path instead. Lesson: give a temporary
  exposure its own Service and delete it afterwards.
- **Cluster access is per identity.** EKS only trusts the identity that created the cluster. My PC
  used a different IAM user, so `kubectl` from the PC was `Unauthorized` until I added an EKS access
  entry for it. Next step: add that access entry in Terraform.

### 5.4 Same gate, three weeks later (19 Dec)

Re-running the unchanged Week 11 commit, Trivy blocked **24 newly published findings (1 critical**:
MongoDB driver SRV redirect). Nothing reached ECR. The fix was one commit: `apk upgrade` in both
images for the busybox and OpenSSL findings, and npm `overrides` for `mongodb`, `ws` and
`websocket-driver`. This shows why the gate matters even when nobody changes the code: the
vulnerability database changes every day.

## 6. Results

Measured with `scripts/measure.sh` and the bring-up/teardown timers on 19–20 December 2026.
Week 10/11 numbers are from those weeks' recorded runs.

| Metric                                   | Before                                 | After                                                |
| ---------------------------------------- | -------------------------------------- | ---------------------------------------------------- |
| Empty account → app live on HTTPS        | an evening, ~10 manual commands        | ≈ 20 min, 1 command                                  |
| Cluster + network (Terraform)            | ~15–20 min (eksctl)                    | 12 min 15 s (same on two runs)                       |
| Platform torn down                       | manual; blocked once by a leftover ENI | 11 min 50 s, 1 command                               |
| Pipeline: commit → scanned images in ECR | —                                      | 2 min 43 s                                           |
| Pod killed → back to full strength       | manual restart                         | 14 s                                                 |
| Manual `kubectl scale` → reverted        | stays until noticed                    | 2 s                                                  |
| Bad release → rolled back                | `helm rollback` by hand                | 1 s after `git revert`                               |
| Known vulnerabilities blocked before ECR | not checked                            | 60+, incl. a critical Next.js RCE; 24 more on 19 Dec |
| AWS keys stored in CI                    | wildcard-trust role                    | 0 (OIDC, one repo + one branch)                      |
| Running cost                             | —                                      | ≈ $0.35–0.40 / hour, only while up                   |

## 7. What I'd do next

- CI opens the tag-bump PR on the GitOps repo automatically (or ArgoCD Image Updater)
- Staging + production via ArgoCD ApplicationSets, promoted by PR
- IMMUTABLE ECR tags and signed images (cosign), with admission checks for signatures
- One NAT per AZ and a PodDisruptionBudget for the backend
- Manage the Atlas IP allow-list through the Atlas Terraform provider (today it's a manual step on
  every rebuild)
- EKS access entries for every admin identity in Terraform, not only the creator

---

## LinkedIn post (paste, then attach the diagram)

I finished my DevOps training capstone. One command now takes an empty AWS account to a secure,
monitored app on EKS in about 20 minutes.

The stack: Terraform → GitHub Actions with a Trivy gate → ECR (through OIDC, no stored keys) →
ArgoCD → EKS → Prometheus/Grafana with alerts in Discord.

What it caught and fixed:
→ The security gate blocked 60+ known vulnerabilities, including a critical Next.js RCE. Three weeks
later it blocked 24 new ones in code nobody had changed
→ A manual change in the cluster is reverted in 2 s. A bad release rolls back with git revert in 1 s
→ The CI role used to trust a wildcard. Now only one branch of one repo can push images

The decision I'd defend: CI never touches the cluster. It pushes a scanned image, and a Git commit
decides what runs.

The hardest bug: ArgoCD said "Degraded" while the site worked fine. The cause was three layers down:
a blocked metrics port in a security-group default that differs between eksctl and Terraform.

The trade-off I accepted: one NAT gateway instead of one per AZ. It's cheaper but less resilient,
and it's the first thing I'd change for production.

Repos + 4-min demo: [[LINK]]

#DevOps #AWS #Kubernetes #Terraform #GitOps #DevSecOps
