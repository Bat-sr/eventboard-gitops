# Demo script

PowerShell commands. Run them from the `gitops` folder unless it says otherwise.
Before you start: the cluster is up (`pwsh .\scripts\bootstrap-kind.ps1`), all Argo CD apps are Healthy, and one pipeline per service has finished.

Tip: keep the Argo CD UI open (https://localhost:8443) while you demo.

## 1. Push, then automatic rollout to dev and uat

In the **web repo**:

```powershell
cd ..\web
git switch -c feat/login-text
# Change a visible text in src\EventBoard.Web\Views\Login\Login.cshtml, for example the <h1>Event Board</h1> line.
git add src/EventBoard.Web/Views/Login/Login.cshtml
git commit -m "feat(login): update welcome text"
git push -u origin feat/login-text
```

1. Open the merge request in GitLab. Watch the **merge request pipeline** (lint, test, sonar, dependency check, build without push).
2. Merge it. Watch the **main pipeline** (also build and push, scan, promote).
3. In the gitops repo you now see 2 bot commits (`deploy(dev): web <sha>` and `deploy(uat): web <sha>`) and 1 open merge request (`Promote web to production`).
4. Watch the rollout:

```powershell
kubectl -n eventboard-dev get pods -w
curl.exe http://dev.eventboard.localtest.me/version
curl.exe http://uat.eventboard.localtest.me/version
```

The `version` field shows the new commit SHA. Prod still shows the old one.

## 2. Production approval

1. Open the gitops merge request **Promote web to production**.
2. Look at the diff. It is one line: `image.tag` in `apps/web/prod.yaml`.
3. Merge it. Then:

```powershell
kubectl -n eventboard-prod rollout status deploy/web
curl.exe http://eventboard.localtest.me/version
```

## 3. Change one service without touching the others

Change only event-service (for example a log message), push, merge. Only `apps/event-service/*.yaml` changes in gitops. The other three services keep running their old image. This is the point of the split.

## 4. Self-healing: a pod dies

```powershell
kubectl -n eventboard-prod get pods
kubectl -n eventboard-prod delete pod <one-web-pod-name>
kubectl -n eventboard-prod get pods -w
```

The ReplicaSet creates a new pod. Prod runs 2 web pods, so the site stays up.

## 5. Drift revert: someone changes the cluster by hand

```powershell
kubectl -n eventboard-dev scale deploy/event-service --replicas=3
# or
kubectl -n eventboard-dev set env deploy/event-service FOO=bar
```

Watch the Argo CD UI: the app `event-service-dev` turns **OutOfSync**, then Argo CD reverts the change (self-heal). It can take a few seconds up to 3 minutes. Check:

```powershell
kubectl -n eventboard-dev get deploy event-service -o jsonpath='{.spec.replicas}'
```

It prints `1` again.

## 6. One service down, the rest keeps working

```powershell
kubectl -n eventboard-dev scale deploy/engagement-service --replicas=0
```

Open the site: the board and posts still work. The bell does not update. Create a post or join one: the notification waits in the outbox of event-service. Then:

```powershell
kubectl -n eventboard-dev scale deploy/engagement-service --replicas=1
```

The waiting notifications arrive within seconds. (Argo CD self-heal also sets the replicas back after a while.)

## 7. Rollback with git revert

```powershell
git log --oneline -- apps/web/prod.yaml
git revert <sha-of-the-bad-deploy-commit>
git push
```

Better: do it in a branch and a merge request, so a human approves the rollback too. Argo CD syncs the previous tag.

Important: the **database schema is not rolled back**. EF Core migrations only go forward. See the expand/contract note in `industry-notes.md`.

## 8. (Optional) A failed migration blocks the rollout

The migration Job is an Argo CD Sync hook in wave 0. The Deployment is in wave 1. If the Job fails, the sync stops and the Deployment is never updated. The old version keeps serving.

```powershell
kubectl -n eventboard-dev get jobs
kubectl -n eventboard-dev logs job/user-service-migrate
```

## 9. (Optional) HPA under load

The web in prod has an HPA.

```powershell
kubectl -n eventboard-prod get hpa -w
```

In a second window run k6 (see the top of `loadtest\k6-smoke.js` for the Docker option):

```powershell
k6 run loadtest/k6-smoke.js
```

Write down what you see: (fill in after your run).

## 10. Pod Security upgrade

```powershell
kubectl label ns eventboard-dev pod-security.kubernetes.io/enforce=restricted --overwrite
kubectl -n eventboard-dev delete pod -l app.kubernetes.io/name=web
kubectl -n eventboard-dev get pods
```

The new pod is admitted, because the chart already meets "restricted". To keep it, change `managedNamespaceMetadata` in `argocd/apps/services-appset.yaml` and `platform-env-appset.yaml` and push. Otherwise Argo CD sets the label back to `baseline`.

## Screenshots to take

Pipeline graph of one service, the environments page in GitLab, a prod merge request, the Argo CD app tree (showing the sync waves), the OutOfSync to Synced drift revert, and the `git revert`. Put them in the README.
