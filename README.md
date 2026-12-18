# EventBoard GitOps: desired state for Kubernetes

> **Who built what.** The EventBoard web app was built by a **team of 5 for a university course**.
> Splitting it into 4 services, the CI/CD pipelines, the container images, the Helm chart, the Kustomize platform
> and the GitOps setup (Argo CD) in these repos are **Saharat Thanoi's own work**.
> No measured results (speed, uptime, load) are claimed.

This repo holds **what should run** in Kubernetes. It does not hold app code.
The four service repos build the images. This repo says which image tag of which service runs in dev, uat and prod.
[Argo CD](https://argo-cd.readthedocs.io/) runs inside the cluster, watches this repo, and makes the cluster match it.

> Status: written and checked with linters, a Helm stand-in renderer and schema validators.
> The first full run on GitLab, docker compose and a kind cluster is for you to do (see `../GETTING-STARTED.md`).
> Results from your own run: (fill in after your run).

## The six repos

| Repo | What it holds |
|---|---|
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
See `docs/architecture.md` for the calls between the services and the login design.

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
| `argocd/apps` | projects, two ApplicationSets (12 service apps, 3 platform apps), Traefik, metrics-server |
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

1. Replace the placeholder group: `.\scripts\set-gitlab-group.ps1 -Group <your-group>`
2. Create the cluster: `pwsh .\scripts\bootstrap-kind.ps1`
3. Follow `../GETTING-STARTED.md` for the GitLab web UI steps, the pipelines and the checks.
