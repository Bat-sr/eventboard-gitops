# EventBoard GitOps: desired state for Kubernetes

> **Who built what.** The EventBoard web app was built by a **team of 5 for a university course**.
> Splitting it into 4 services, the CI/CD pipelines, the container images, the Helm chart, the Kustomize platform,
> the GitOps setup (Argo CD) and the AWS infrastructure (Terraform, repo `infra`) are **Saharat Thanoi's own work**.
> No measured results (speed, uptime, load) are claimed.

This repo holds **what should run** in Kubernetes. It does not hold app code.
The four service repos build the images. This repo says which image tag of which service runs in dev, uat and prod.
[Argo CD](https://argo-cd.readthedocs.io/) runs inside the cluster, watches this repo, and makes the cluster match it.

## Project structure

The project has three layers. Each layer lives in its own repos and only talks to the next one.

```mermaid
flowchart TB
    subgraph L1["1. Code: what the app does"]
        W["web"] ~~~ U["user-service"] ~~~ E["event-service"] ~~~ G["engagement-service"]
    end
    subgraph L2["2. Delivery: how a change becomes a running version"]
        CT["ci-templates<br/>shared pipeline"] ~~~ REG[("GitLab registry<br/>images :SHA")] ~~~ GO["gitops<br/>which tag runs where"]
    end
    subgraph L3["3. Platform: where it runs"]
        KIND["kind on a laptop<br/>dev, uat, prod"] ~~~ EKS["AWS EKS (repo infra)<br/>prod"]
    end
    L1 -- "git push → CI test, scan, build" --> L2
    L2 -- "Argo CD pulls Git" --> L3
```

### All repos and their main folders

```text
GitLab group eventboard2 (mirrored to github.com/Bat-sr/eventboard-<repo>)
│
├── web/                          ASP.NET Core MVC website (pages, cookie login), no database
├── user-service/                 users, login, user tokens → users_db
│   ├── src/EventBoard.UserService/
│   │   ├── Controllers/          HTTP API (/api/auth, /api/users)
│   │   ├── Auth/                 JWT setup, token issuer (RS256 private key only here)
│   │   ├── Data/ + Migrations/   EF Core DbContext and database migrations
│   │   ├── Health/               health checks (/healthz/ready)
│   │   └── Program.cs
│   ├── tests/                    unit + flow tests (run in CI)
│   ├── Dockerfile                multi-stage build, non-root runtime image
│   └── .gitlab-ci.yml            includes the shared pipeline from ci-templates
├── event-service/                posts, applications, invitations, outbox → events_db (same layout)
├── engagement-service/           notifications, reviews, expiry job → engagement_db (same layout)
│
├── ci-templates/
│   ├── templates/dotnet-service.yml   the one pipeline all 4 services use
│   └── images/promote, images/odc-data  helper images (tag promotion, OWASP data cache)
│
├── gitops/  (this repo)
│   ├── charts/dotnet-service/    one Helm chart for all 4 services (+ values.schema.json)
│   ├── apps/<service>/           values.yaml + dev/uat/prod.yaml (image tag written by CI)
│   │                             + eks-prod.yaml (web only: ALB, domain)
│   ├── platform/env/             PostgreSQL, DB init Job, NetworkPolicies (Kustomize base + 3 overlays)
│   ├── argocd/bootstrap/         Argo CD install for kind + root app
│   ├── argocd/apps/              kind: projects, ApplicationSets, Traefik, metrics-server
│   ├── argocd/eks/               EKS: project, prod-only ApplicationSet, platform app
│   ├── local/                    docker compose of the whole system (+ e2e override)
│   ├── scripts/                  bootstrap-kind, validate, smoke test, feature-parity test
│   ├── loadtest/                 k6 script
│   └── docs/                     architecture, runbook, demo, troubleshooting, images
│
└── infra/
    ├── *.tf                      VPC, EKS, IAM, ACM + Cloudflare, add-ons, secrets
    ├── bootstrap/                CloudFormation: GitLab OIDC → IAM role
    ├── scripts/pre-destroy.sh    removes ALB, DNS record, volumes before destroy
    └── .gitlab-ci.yml            plan / apply / destroy / inventory
```

### The app inside the cluster

| Service | Owns | Database | Reachable from |
|---|---|---|---|
| web | pages, forms, login cookie | none | internet (Ingress: Traefik on kind, ALB on EKS) |
| user-service | users, passwords, profiles, user tokens | `users_db` | web, event, engagement |
| event-service | posts, applications, invitations, outbox | `events_db` | web, engagement |
| engagement-service | notifications, reviews, expiry job | `engagement_db` | web, event |

One PostgreSQL server per environment holds the three databases; each service has its own database user and cannot read the others.
Calls between services, the login design and the outbox are explained in [docs/architecture.md](docs/architecture.md).

### Where each environment runs

| Environment | Cluster | Namespace | URL | How it is updated |
|---|---|---|---|---|
| dev | kind (laptop) | `eventboard-dev` | http://dev.eventboard.localtest.me | CI commits the new tag |
| uat | kind (laptop) | `eventboard-uat` | http://uat.eventboard.localtest.me | CI commits the new tag |
| prod | kind (laptop) | `eventboard-prod` | http://eventboard.localtest.me | merge request (human approval) |
| prod | AWS EKS (Sydney) | `eventboard-prod` | https://eventboard.saharat-t.xyz (only while the demo cluster runs) | the same merge request |

## Verified results (December 2026)

Everything below was run for real, not only written.

| What | Result |
|---|---|
| CI of 4 service repos (lint, unit tests, SonarQube Cloud, OWASP Dependency-Check, build, Trivy, SBOM, promote) | all green; one web pipeline from push to promoted tag: about 4 minutes |
| End-to-end test in CI (`e2e:compose`: whole system on docker compose, images from the registry) | smoke test + feature parity **18/18** (3 users, every feature of the original app) |
| kind cluster + Argo CD (app-of-apps, 2 ApplicationSets) | 18 apps Synced/Healthy: Traefik, metrics-server, 3 platform apps, 4 services x dev/uat/prod |
| Production approval | prod changes only by merging the merge request the CI bot opens; done for all 4 services |
| Rolling update | web "v2" pushed, dev and uat updated with no downtime, prod waited for approval |
| Rollback | `git revert` of the deploy commit put dev back to v1 in seconds, no rebuild |
| Self-heal | `kubectl scale` to 2 replicas while Git says 3: Argo CD put it back to 3 |
| Pod deleted | ReplicaSet replaced it; prod kept serving (2 replicas, PodDisruptionBudget) |
| AWS EKS (prod) | `terraform apply` from GitLab CI (OIDC, no AWS keys) built EKS + ALB + ACM + external-dns + Argo CD in about 25 minutes; Argo CD deployed prod from `argocd/eks`; **https://eventboard.saharat-t.xyz** answered over HTTPS, `/healthz/ready` = 200, version v2. Destroyed after the demo (credits) |
| HPA | prod web autoscales between 2 and 4 pods on CPU (metrics-server); load test: `k6 run loadtest/k6-smoke.js` (30 virtual users) |

### Screenshots

**Prod on AWS EKS** (21 Dec 2026): real domain, HTTPS (ACM certificate behind Cloudflare), web v2

![Prod on AWS EKS over HTTPS](docs/images/eks-prod-https.jpg)

**The same app on the laptop (kind)**: one cluster, three environments, each with its own namespace and database (20 Dec 2026, prod before the v2 rollout)

| dev | uat | prod |
|---|---|---|
| ![dev on kind](docs/images/kind-dev.jpg) | ![uat on kind](docs/images/kind-uat.jpg) | ![prod on kind](docs/images/kind-prod.jpg) |

The data differs per environment on purpose (dev has a test post, uat and prod are empty): the environments share nothing.

### Problems found and fixed during the real run

- **OWASP false positive (CVSS 9.8):** Dependency-Check matched the .NET library *Npgsql 10* to the *PostgreSQL server 10* CPE. Checked the CVEs (server bugs from 2018-2019), then added a suppression with the reason written in the file, instead of turning the scan off.
- **Argo CD kept retrying an old revision:** prod first pointed at a placeholder tag, the migration Job could not pull it, and the automatic retries reused the old revision. Fixed by terminating the stuck operation and syncing the new revision. Lesson: promote a real version to prod as the first step.
- **Helm chart schema changed (Traefik chart 42):** `logs.access` was rejected and `service.type` was ignored. Moved to `accessLog` and `service.spec.type`, validated against the chart's JSON schema.
- **Kustomize patch did not match:** the Argo CD ConfigMap patch had a namespace the upstream manifest did not have yet. Removed it; reproduced and verified with the same kustomize version.
- **AWS Free plan limits (EKS):** the account's Service Control Policy allowed only the Sydney region and free-tier instance types. Moved to `ap-southeast-2` and `m7i-flex.large` (2 vCPU, 8 GiB). Found from the exact error messages in the Terraform log, not by guessing.
- **EBS CSI add-on stuck in CREATING for 20 minutes:** the add-on was created in the first (targeted) apply step, but the IAM policy of its role only in the second step. Moved the policy attachment into the first step.
- **Flaky test script (exit 141):** `head -1` under `set -o pipefail` killed the producer with SIGPIPE. Replaced with a pipe that reads to the end.

### Links

- GitHub mirrors (read-only copies of GitLab): [gitops](https://github.com/Bat-sr/eventboard-gitops), [ci-templates](https://github.com/Bat-sr/eventboard-ci-templates), [web](https://github.com/Bat-sr/eventboard-web), [user-service](https://github.com/Bat-sr/eventboard-user-service), [event-service](https://github.com/Bat-sr/eventboard-event-service), [engagement-service](https://github.com/Bat-sr/eventboard-engagement-service)
- SonarQube Cloud: [user-service](https://sonarcloud.io/project/overview?id=Bat-sr_eventboard-user-service), [web](https://sonarcloud.io/project/overview?id=Bat-sr_eventboard-web)
- Source of truth: GitLab group `eventboard2` (private); pushes are mirrored to GitHub.

## The seven repos

| Repo | What it holds |
|---|---|
| `infra` | Terraform for AWS (VPC, EKS, ALB controller, external-dns, ACM, Argo CD) and its GitLab pipeline |
| `ci-templates` | the shared GitLab CI pipeline, plus the `promote` and `odc-data` tool images |
| `gitops` (this repo) | Helm chart, per-service values, platform (PostgreSQL, NetworkPolicies), Argo CD, scripts, docs |
| `web` | the website (same pages and JavaScript as the original app), no database |
| `user-service` | users, login, tokens (`users_db`) |
| `event-service` | posts, applications, invitations, outbox (`events_db`) |
| `engagement-service` | notifications, reviews, expiry job (`engagement_db`) |

## How it works

```mermaid
flowchart LR
    Dev["Developer<br/>git push"] --> Svc["GitLab: a service repo<br/>CI pipeline (shared template)"]
    Svc -- "push image :SHA" --> Reg[("GitLab Container<br/>Registry")]
    Svc -- "commit new tag<br/>(dev, uat)" --> Gitops["GitLab: gitops<br/>this repo"]
    Svc -- "open merge request<br/>(prod)" --> Gitops

    subgraph Laptop["Laptop: kind cluster"]
        Argo["Argo CD"]
        subgraph NS["namespaces eventboard-dev / -uat / -prod"]
            Web["web"]
            Apis["user / event / engagement"]
            PG[("PostgreSQL<br/>3 databases")]
        end
        Traefik["Traefik ingress"]
    end

    Argo -- "pulls every ~3 min" --> Gitops
    Argo -- "applies" --> NS
    Reg -- "image pull" --> NS
    Traefik --> Web
    Web --> Apis
    Apis --> PG
```

Argo CD **pulls** from Git. The CI never connects to the cluster. This is needed here because a kind cluster on a laptop cannot be reached from GitLab.
The same repo also drives prod on AWS EKS (next section).
See `docs/architecture.md` for the calls between the services and the login design.

## Production on AWS EKS

The cluster is created and deleted by the `infra` repo (Terraform in GitLab CI). Argo CD on EKS reads `argocd/eks`:
prod only, the same chart and the same `prod.yaml` (so one promotion merge request updates kind and EKS),
plus `apps/web/eks-prod.yaml` for what is different on AWS.

```mermaid
flowchart LR
    User["Browser / phone"] -- HTTPS --> CF["Cloudflare<br/>DNS + proxy<br/>SSL Full strict"]
    CF -- HTTPS --> ALB["AWS ALB<br/>ACM certificate"]
    subgraph EKS["AWS EKS, ap-southeast-2 (2 nodes, 2 AZ)"]
        LBC["AWS Load Balancer<br/>Controller"]
        XDNS["external-dns"]
        Argo2["Argo CD"]
        Web2["web pods"] --> Apis2["user / event / engagement"] --> PG2[("PostgreSQL<br/>gp3 EBS")]
    end
    ALB -- "target type ip" --> Web2
    LBC -. "creates from Ingress" .-> ALB
    XDNS -. "writes eventboard record" .-> CF
    Argo2 -- "pulls argocd/eks" --> Git["gitops repo"]
```

| Piece | How |
|---|---|
| Login from CI to AWS | GitLab OIDC token → IAM role, only for `eventboard2/infra` on `main`. No stored AWS keys |
| Load balancer | AWS Load Balancer Controller turns the web Ingress (`className: alb`) into an internet-facing ALB, HTTP→HTTPS redirect |
| Certificate | ACM `*.saharat-t.xyz`, validated by a DNS record Terraform writes in Cloudflare; the ALB finds it by host name |
| DNS | external-dns writes `eventboard.saharat-t.xyz` in Cloudflare from the Ingress, and deletes it again on destroy |
| Pod access to AWS | EKS Pod Identity (EBS CSI driver, load balancer controller). No AWS keys in the cluster |
| Disks | StorageClass `standard` = encrypted gp3, so the GitOps repo needs no change between kind and EKS |
| Secrets | random values generated by Terraform, kept in the encrypted GitLab-managed state |
| Cost control | `apply` and `destroy` are manual buttons; a read-only `inventory` job lists anything billable left |

Chosen on purpose for a small demo, and different in a company setup: public subnets without NAT gateway,
PostgreSQL in the cluster instead of RDS, secrets in Terraform state instead of AWS Secrets Manager.

### How a new version reaches production

```mermaid
sequenceDiagram
    participant D as Developer
    participant CI as GitLab CI (service repo)
    participant G as gitops repo
    participant A as Argo CD
    participant H as Human reviewer

    D->>CI: merge to main
    CI->>CI: test, scan, build, push image :SHA
    CI->>G: commit tag to apps/SERVICE/dev.yaml (direct)
    A->>G: pull change
    A->>A: roll out dev
    CI->>G: commit tag to apps/SERVICE/uat.yaml (direct)
    A->>A: roll out uat
    CI->>G: push branch promote/prod-SERVICE and open a merge request
    H->>G: review and merge (= production approval)
    A->>G: pull change
    A->>A: roll out prod
```

## What is in this repo

| Path | What |
|---|---|
| `charts/dotnet-service` | one generic chart for all four services (Deployment, Service, ConfigMap, migration Job, NetworkPolicy, optional Ingress, PVC, HPA, PDB) |
| `apps/<service>/values.yaml` | what is the same in every environment |
| `apps/<service>/{dev,uat,prod}.yaml` | image tag (written by CI), replicas, host |
| `platform/env/base` | PostgreSQL StatefulSet, database init Job, default-deny NetworkPolicy |
| `platform/env/overlays/<env>` | namespace per environment (prod has a bigger volume) |
| `argocd/bootstrap` | Argo CD install (Kustomize, pinned version), root app |
| `argocd/apps` | projects, two ApplicationSets (12 service apps, 3 platform apps), Traefik, metrics-server (kind) |
| `argocd/eks` | project, prod-only ApplicationSet and platform app for AWS EKS |
| `apps/web/eks-prod.yaml` | ALB ingress, domain, HTTPS redirect, pod placement for EKS |
| `local/` | docker compose for the whole system, `clone-all.ps1` |
| `scripts/` | bootstrap for kind (PowerShell 7.4 and bash), validation, smoke test |
| `docs/` | architecture, feature parity checklist, runbook, demo, EKS roadmap, industry notes |

## Rules that keep it safe

- No secret is in Git. `scripts/bootstrap-kind.ps1` creates them in the cluster (random values).
- `image.tag` must be a git SHA. The chart schema rejects `latest`.
- Prod is changed only by merging a merge request.
- The three database services use different database users. A service cannot read another service's database.
- The private signing key for user tokens is mounted in user-service only.

## Checks

```bash
bash scripts/validate.sh
```

It needs yamllint, helm 3, kustomize and kubeconform. The same script runs in the GitLab pipeline of this repo.

## First steps

1. Create a group deploy token (`read_repository`, `read_registry`) in GitLab.
2. Create the cluster (PowerShell 7.4+): `.\scripts\bootstrap-kind.ps1 -RegistryUser <token user> -RegistryToken $tok`
3. Follow `../GETTING-STARTED.md` for the GitLab web UI steps, the pipelines and the checks.


