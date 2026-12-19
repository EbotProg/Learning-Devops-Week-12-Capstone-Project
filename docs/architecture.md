# Architecture

GitHub renders the diagram below. For LinkedIn or slides, paste it into
https://mermaid.live, export a PNG to `docs/diagrams/architecture.png`, or redraw it in draw.io.

```mermaid
flowchart LR
    dev([Developer]) -->|git push master| w3[(Week 3 repo<br/>Next.js + Parse Server)]

    subgraph CI["GitHub Actions — deploy.yml"]
        b[Build both images] --> s{Trivy gate<br/>HIGH/CRITICAL?}
        s -->|found| x[Pipeline stops]
        s -->|clean| p[Push :commitSHA]
    end
    w3 --> b
    p -->|OIDC role<br/>1 repo + 1 branch,<br/>no stored keys| ecr[(ECR<br/>frontend + backend)]

    dev -->|bump tag in values-prod.yaml| w9[(Week 9 repo<br/>Helm chart + ArgoCD app)]

    subgraph AWS["AWS eu-north-1 — Terraform"]
        subgraph F["foundation stack (long-lived)"]
            ecr
            oidc[GitHub OIDC + CI role]
        end
        subgraph P["platform stack (per session)"]
            subgraph VPC["VPC 192.168.0.0/16, 2 AZs, single NAT"]
                alb[ALB + ACM cert]
                subgraph EKS["EKS 'capstone' — 2 × m7i-flex.large, private subnets"]
                    argo[ArgoCD] -->|sync| app[frontend + backend<br/>HPA]
                    eso[External Secrets<br/>IRSA] -->|backend-secrets| app
                    lbc[LB Controller<br/>IRSA] -.creates.-> alb
                    prom[Prometheus] -->|scrape /metrics| app
                    prom --> am[Alertmanager]
                    graf[Grafana] --> prom
                end
                nat[NAT gateway]
            end
        end
    end

    argo -->|watches| w9
    app -->|pull| ecr
    eso -->|read crud/backend| sm[(Secrets Manager)]
    app -->|via NAT, allow-listed IP| atlas[(MongoDB Atlas)]
    users([Users]) -->|https://w9.ebotprog.ink| alb --> app
    am -->|webhook| discord([Discord])
```

## Flow in one paragraph

Terraform builds two stacks: a cheap **foundation** (ECR, GitHub OIDC, CI role) that stays up,
and a **platform** (VPC, EKS, IRSA roles) created for a session and destroyed after it. A push to
the Week 3 repo builds both images, and Trivy blocks any image with HIGH/CRITICAL findings. Clean
images go to ECR through a keyless OIDC role. Releasing means committing the new SHA to
`values-prod.yaml` in the Week 9 repo. ArgoCD sees the commit and rolls it out. External Secrets
pulls the database credentials from Secrets Manager. The Load Balancer Controller exposes the app
over HTTPS. Prometheus scrapes the backend's `/metrics`, and Alertmanager posts alerts to Discord.

## Repo set

| Repo | Holds | Week |
|---|---|---|
| **capstone** (this one) | Terraform (foundation + platform), bring-up / teardown / measure scripts, case study, diagram, demo | 12 |
| [Learning-Devops-Week-3-Docker-Deep-Dive](https://github.com/EbotProg/Learning-Devops-Week-3-Docker-Deep-Dive) | App code (Next.js + Parse Server with `/metrics`), Dockerfiles, CI pipeline + Trivy gate, `.trivyignore` | 3, 7, 11 |
| [Learning-Devops-Week-9-Kubernetes-Fundamentals-and-Amazon-EKS](https://github.com/EbotProg/Learning-Devops-Week-9-Kubernetes-Fundamentals-and-Amazon-EKS) | Helm chart, ArgoCD Application, monitoring values + alert rules — the GitOps source of truth | 9, 10, 11 |

## Decisions

| Layer | Choice | Rejected | Why / cost |
|---|---|---|---|
| IaC | Terraform, 2 stacks | eksctl (Week 9), one big stack | Same tool for everything; a teardown can't delete the images ArgoCD needs. Cost: 2 states to manage |
| Adopting existing resources | `terraform import` | Delete and recreate | GitHub variable `AWS_ROLE_ARN` and stored images keep working |
| Nodes | 2 × m7i-flex.large | t3.medium | Free plan rejects t3.medium. 8 GiB fits the monitoring stack; 29 pods/node |
| Network | Single NAT | NAT per AZ | About half the NAT cost; an AZ outage cuts outbound traffic |
| CI auth | OIDC, exact owner/repo/branch | Access keys; wildcard trust (Week 8) | Nothing to leak or rotate; fixes the Week 8 audit finding |
| Deploy | ArgoCD pull | `helm upgrade` from CI | CI has no cluster access; rollback = `git revert`; drift is undone |
| Secrets | Secrets Manager → ESO → Secret | Secrets in Git or Helm values | Git only holds a pointer; ESO role can read only `crud/backend-*` |
| Controller permissions | IRSA per controller | Permissions on the node role | Blast radius = one ServiceAccount |
| Ingress | One ALB + ACM | LoadBalancer Service per app | One entry point, path routing, free auto-renewed TLS |
| Security gate | Trivy, fail on HIGH/CRITICAL + documented `.trivyignore` | Report only | Blocked 60+ findings incl. a critical Next.js RCE; 2 unfixable ones accepted in writing |
| Observability | kube-prometheus-stack + Discord | CloudWatch Container Insights | Free, portable PromQL; alerts reach a phone |
