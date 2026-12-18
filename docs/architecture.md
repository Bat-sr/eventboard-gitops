# Architecture

EventBoard was one ASP.NET Core app with one database. It is now four services. The website looks and works the same.

## Services

| Service | Owns | Database | Port in container |
|---|---|---|---|
| web | pages, forms, JavaScript, the login cookie | none | 8080 |
| user-service | users, passwords, profiles, user tokens | `users_db` | 8080 |
| event-service | posts, applications, invitations, outbox | `events_db` | 8080 |
| engagement-service | notifications, reviews, the expiry job | `engagement_db` | 8080 |

One PostgreSQL server per environment holds the three databases. Each service has its own database user, and it cannot read the other databases.

## Who calls whom

```mermaid
flowchart LR
    Browser["Browser"] --> Traefik["Traefik ingress"]
    Traefik --> Web["web"]
    Web -- "login, register, profile, people" --> User["user-service"]
    Web -- "posts, calendar, invitations, my board" --> Event["event-service"]
    Web -- "notifications, reviews" --> Eng["engagement-service"]
    Event -- "who is this user? (service token)" --> User
    Event -- "notifications from the outbox (service token)" --> Eng
    Eng -- "expire due posts every 30 s (service token)" --> Event
    Eng -- "post details, reviewer name (service token)" --> Event
    Eng --> User
    User --> UDB[("users_db")]
    Event --> EDB[("events_db")]
    Eng --> NDB[("engagement_db")]
```

The browser only talks to the web. The three APIs are not reachable from outside the cluster (no Ingress, and a NetworkPolicy allows only the listed callers).

## Authentication

```mermaid
sequenceDiagram
    participant B as Browser
    participant W as web
    participant U as user-service
    participant E as event-service
    B->>W: POST /Login/Index (email, password)
    W->>U: POST /api/auth/login
    U-->>W: user token (RS256, 60 min)
    W-->>B: encrypted cookie (the token is inside)
    B->>W: GET /MyBoard/Index (cookie)
    W->>E: GET /api/me/board (Bearer token)
    E->>E: check signature with the PUBLIC key
    E-->>W: data
    W-->>B: HTML page
```

- **User token:** RS256. Only user-service has the private key. The other services only have the public key, so a hacked event-service cannot create user tokens.
- **Service token:** HS256, 5 minutes, signed with a shared secret that only the three APIs have. It is used for calls between services (`/internal/*` and user lookups).
- **Web cookie:** the user token lives inside the encrypted cookie. The browser never sees it. The web renews the token when less than 5 minutes are left. If user-service says 401, the user is signed out.

## Notifications: the outbox

Posts and notifications live in different databases, so one database transaction cannot cover both. event-service writes the notification request into a table `OutboxMessages` in the same transaction as the post change. A background worker reads that table every 2 seconds and sends the requests to engagement-service. Each request carries a unique `SourceKey`. engagement-service ignores a key it has already stored. So a notification is delivered at least once and stored once.

## Environments

dev, uat and prod are three namespaces (`eventboard-dev`, `eventboard-uat`, `eventboard-prod`) in one kind cluster. Each has its own PostgreSQL, secrets and key pair.

## Where things live in this repo

| Path | What |
|---|---|
| `charts/dotnet-service` | one generic Helm chart for all four services |
| `apps/<service>/` | `values.yaml` (same everywhere) and `dev|uat|prod.yaml` (image tag, replicas, host) |
| `platform/env` | PostgreSQL, database init Job and NetworkPolicies (Kustomize, base plus 3 overlays) |
| `argocd/` | Argo CD install (bootstrap), projects, ApplicationSets |
| `local/` | docker compose for the feature parity test |
