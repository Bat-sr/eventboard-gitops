# Roadmap: from kind to Amazon EKS

This is a plan, not done work. Nothing here is built yet. The goal is a short list of steps you can explain in an interview.

## 1. Infrastructure with Terraform

- Network: the `terraform-aws-modules/vpc` module, 2 availability zones, private subnets, one NAT gateway (cheaper than one per zone).
- Cluster: the `terraform-aws-modules/eks` module with a managed node group (for example 2 x t3.medium). Karpenter is a later option.
- State: S3 bucket with locking.

## 2. Ingress

- Use the AWS Load Balancer Controller (with IRSA or Pod Identity) and an ALB: `ingressClassName: alb` and the annotation `alb.ingress.kubernetes.io/group.name: eventboard`, so one ALB serves all environments.
- Why not NLB plus ingress-nginx: ingress-nginx was retired in March 2026.
- Why not NLB plus Istio: heavier. Use it only if you need mesh features.
- The chart already has `ingress.className` and `ingress.host`. An `ingress.annotations` value must be added.

## 3. TLS and DNS

- ACM certificate with DNS validation.
- If the domain is bought at GoDaddy with name servers moved to Cloudflare: validate in Cloudflare, create CNAME records from the app hosts to the ALB.
- Cloudflare SSL mode "Full (strict)" works because ACM ends TLS at the ALB.

## 4. Images

- One ECR repository per service.
- CI pushes with OIDC (GitLab ID token to an AWS role), or mirrors from the GitLab registry.
- Nodes pull through the node role, so no `imagePullSecret` is needed.

## 5. Secrets

- External Secrets Operator with AWS Secrets Manager replaces the secrets that `bootstrap-kind.ps1` creates: the three database secrets, `postgres-admin`, `jwt-user-keys` and `jwt-internal`.

## 6. Database

- RDS PostgreSQL 16 (one instance, three databases), or the in-cluster StatefulSet on gp3 for demos.
- With RDS, set `database.host` in `apps/*/values.yaml` and remove `platform/env` (the init Job is replaced by Terraform or a one-time script).

## 7. Argo CD

- Install with a Terraform Helm release, or the same Kustomize bootstrap.
- The same ApplicationSets work. Add an `eks` entry to the env list when you want a new environment.

## 8. Cost

- EKS control plane about 0.10 USD per hour, plus 2 nodes, the NAT gateway and the ALB. Check the AWS pricing page for the real numbers in your region.
- Run `terraform apply` before a demo and `terraform destroy` after it. A small create/destroy script makes this safe.
