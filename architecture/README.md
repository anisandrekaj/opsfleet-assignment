# Innovate Inc. · AWS architecture

**Recommendation.** Serve React from private S3 through CloudFront, run the Flask REST API on Amazon EKS, and keep PostgreSQL on Amazon RDS with Multi-AZ failover. Use one active AWS Region across three Availability Zones (AZs) and replicate recovery data to a second approved Region.

Innovate expects a few hundred daily users at launch and potentially millions later. The team wants managed Kubernetes and has limited cloud experience. I chose AWS because CloudFront can reach a private load balancer, EKS integrates workload access with IAM, and RDS handles database patching, backups and failover. Static requests never need a Kubernetes node. This keeps the team focused on API reliability, release safety and protecting customer records.

This is a proposed production design. The [Terraform exercise](../terraform/README.md) demonstrates EKS and Karpenter in a separate sandbox. The production design adds private access, application infrastructure and recovery controls.

## High-level design

![Production request path from a browser through CloudFront and WAF to private S3 or an internal ALB, EKS and Multi-AZ PostgreSQL. RDS copies backups to a second Region.](production.svg)

**Reading the diagram.** Solid arrows show requests and outbound connections. Dashed arrows show replication. A Route 53 alias resolves the application hostname to CloudFront. The browser signs in with Cognito, then sends an access token with API requests. The standby handles database failover within a Region. Regional recovery requires a restore.

## 1. Accounts and access

Use **five accounts** in AWS Organizations. [Control Tower](https://docs.aws.amazon.com/controltower/latest/userguide/what-shared.html) provides the three shared accounts. Two workload accounts keep production changes and customer data separate from routine development.

| Account | Responsibility |
| --- | --- |
| Management | Consolidated billing, account enrollment and organization policies. Keep workloads out. |
| Log Archive | Retain organization CloudTrail events, AWS Config history and VPC Flow Logs. Restrict deletion to designated custodians. |
| Audit | Aggregate Security Hub and GuardDuty findings. Grant incident responders time-limited access. |
| Production | Operate the customer-facing stack, its release artifacts and recovery resources. |
| Non-production | Share one EKS cluster for development and staging, with separate namespaces, quotas, identities, secrets and databases. Use synthetic data. |

Sharing non-production reduces fixed costs. Move staging to a separate account and cluster when shared upgrades or load tests interfere with release validation. Track spend by account, environment and service owner. Set AWS Budgets alerts and investigate unexpected changes with Cost Anomaly Detection.

Use IAM Identity Center with MFA for people. Scope developer access to their namespaces, require approval for production elevation and audit emergency access. Restrict Regions with service control policies while allowing required global services. Reuse Terraform modules with separate deployment roles and versioned, encrypted S3 state per environment and component. Enable state locking and keep recovery configuration accessible during a primary Region outage.

## 2. Network and customer data

### Request path

| Traffic | Route and controls |
| --- | --- |
| React and static assets | CloudFront reads the S3 REST origin through [Origin Access Control (OAC)](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-restricting-access-to-s3.html). Block public access and restrict bucket reads to this distribution. Cache hashed assets, keep `index.html` short-lived and rewrite only SPA routes. |
| `/api` and `/api/*` | Send both paths through a [CloudFront VPC origin](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-vpc-origins.html) to an internal Application Load Balancer (ALB). Allow the REST methods, disable caching, and [forward Authorization](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/add-origin-custom-headers.html), required query parameters and the application `Host` header. Keep API errors out of the SPA fallback. |
| Sign-in and authorization | Use the authorization code flow with PKCE. Flask [validates the access token](https://docs.aws.amazon.com/cognito/latest/developerguide/amazon-cognito-user-pools-using-tokens-verifying-a-jwt.html) against Cognito signing keys, issuer, expiration, token type, client ID and scopes. Check the caller’s rights to each record on the server. |
| Database | Allow TLS on TCP 5432 from the API and migration job security groups only. Use separate database roles for application queries and schema changes. |

Enforce HTTPS at CloudFront and use WAF managed rules and rate limits. Use ACM certificates for CloudFront and the ALB. The [origin certificate](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/using-https-cloudfront-to-custom-origin.html) must cover the forwarded hostname. Restrict ALB ingress on 443 to the CloudFront VPC origin service-managed security group once the origin exists.

### VPC layout

Reserve a non-overlapping IPv4 `/16` per workload VPC. Repeat these three subnet tiers in each AZ. Check peak pod IP demand, ENI capacity and rolling upgrade headroom before allocating ranges.

| Tier | Example size per AZ | Routing |
| --- | --- | --- |
| Public | `/24` | NAT gateway with a default route from its subnet to the internet gateway. |
| Private application | `/20` | Internal ALB, VPC origin interfaces and EKS workers without public IPs. Route internet egress through the same AZ’s NAT gateway. Use an S3 gateway endpoint. |
| Isolated data | `/24` | RDS subnet group with VPC-local routes and no internet or NAT default route. |

Keep the Kubernetes control plane endpoint private. Bootstrap from a runner inside the VPC and provide audited operator access through Systems Manager on a private host. Use the AWS Load Balancer Controller to register pod IPs from a Kubernetes Ingress and ClusterIP Service. Terminate backend HTTPS in a reverse proxy in each API pod and proxy to Gunicorn on loopback. Permit the ALB on the target port and allow the required node health probes.

Use [security groups for pods](https://docs.aws.amazon.com/eks/latest/userguide/security-groups-for-pods.html) on supported instance families. Enable pod ENIs and use standard enforcement mode in the VPC CNI. Apply default-deny network policies in application namespaces and explicitly allow load balancer traffic, DNS, authentication, required AWS services and database access. Give workloads that need AWS access a dedicated service account and a least-privilege [Pod Identity](https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html) role. Rotate database credentials through Secrets Manager and refresh application connections on rotation.

Encrypt databases, backups, sensitive objects and Kubernetes secrets with KMS. Redact tokens and customer identifiers from logs. Agree on retention and data residency before enabling replication. Enable EKS audit logs, GuardDuty detection for EKS and RDS, and Inspector scanning for nodes and images. Route critical findings through Security Hub to the on-call engineer.

## 3. Kubernetes, delivery and cost

### Capacity at launch

| Workload | Scheduling and scaling |
| --- | --- |
| Cluster services | Start with three On-Demand nodes in an EKS managed node group spanning three AZs. Reserve them for CoreDNS, Argo CD, Karpenter and controllers. Spread redundant replicas across nodes. |
| Flask API | Run Gunicorn with at least two replicas on different nodes and spread across zones. Use an On-Demand Graviton NodePool for reliable baseline service. Use x86 capacity for incompatible dependencies. |
| Interruptible jobs | Add diversified Graviton Spot capacity for retryable workers when background processing is needed. Use idempotent jobs and handle termination signals. |

For initial load tests, use **250 millicores and 512 MiB requested per API pod**, a 1 GiB memory limit and a Horizontal Pod Autoscaler (HPA) targeting 60% CPU utilization via Metrics Server. Set the initial range to 2–10 replicas. The HPA adjusts pod count. [Karpenter](https://docs.aws.amazon.com/eks/latest/best-practices/karpenter.html) adds nodes for unschedulable pods and consolidates spare capacity within disruption budgets. Bound each pool by vCPU and set namespace quotas. Tune against p95 latency, queue depth, pod startup time, memory and database load.

**Budget database connections before raising the HPA limit.** With ten replicas, one surge pod, two Gunicorn workers per pod and three connections per worker, the API can open `11 × 2 × 3 = 66` sessions with overflow disabled. Leave capacity for terminating pods, migrations, monitoring and recovery. If that exceeds the database budget, reduce pool sizes or concurrency before scaling. Consider RDS Proxy if connection churn becomes a bottleneck.

Use startup and readiness probes, graceful shutdown, `maxUnavailable: 0` and `maxSurge: 1` for rollouts. Start with a PodDisruptionBudget of `minAvailable: 1` for voluntary evictions. Keep enough spare capacity to serve peak traffic after losing one AZ. Verify this with a failure exercise.

### Build, release and rollback

1. **Build once.** GitHub Actions tests Flask and React. Build a multi-architecture image for `linux/amd64` and `linux/arm64` using multi-stage Dockerfiles, pinned base image digests and a non-root runtime. Keep build tools and secrets out of the final image. Test both variants, scan dependencies and images, and publish to private ECR with immutable tags. Store the React build with its release identifier.
2. **Deploy to staging.** Use [GitHub OIDC](https://docs.github.com/en/actions/how-tos/security-for-github-actions/security-hardening-your-deployments/configuring-openid-connect-in-amazon-web-services) with separate roles scoped to the repository and protected environments. Only the approved promotion workflow can publish to the production registry and bucket. Argo CD pulls reviewed manifests from Git inside the cluster. Nodes pull the image by digest from ECR. Enforce the Kubernetes Restricted Pod Security Standard for application namespaces. Run a migration job with a dedicated role, then check login, authorization and API behavior.
3. **Promote.** Copy the approved image index and both platform images to production ECR and verify the digest. Promote that digest through a reviewed pull request. Publish the same React assets to versioned S3 before switching `index.html`. Keep environment-specific configuration outside the build.
4. **Roll back.** Stop promotion on elevated error rate or latency. Revert the deployment commit and restore the previous HTML entry point. Keep the previous container images in ECR and the corresponding frontend releases in S3 until the rollback window closes. Apply additive schema changes first and remove old columns only after the rollback window closes.

Pin EKS, add-ons, node images and Karpenter versions. Rehearse [one-minor-at-a-time upgrades](https://docs.aws.amazon.com/eks/latest/best-practices/cluster-upgrades.html) in staging. Check deprecated APIs and version compatibility, upgrade the control plane and compatible add-ons in the required order, then rotate nodes within disruption budgets.

### Operating costs and growth

At launch, fixed capacity drives cost. For a 730-hour month, price one production EKS control plane, three system nodes, two baseline API nodes, three NAT gateways, one ALB and one Multi-AZ database. That gives **3,650 EC2 instance-hours and 2,190 NAT gateway-hours** before scaling. Add storage, traffic, NAT processing, backups, logs, security services and identity replication in the [AWS Pricing Calculator](https://calculator.aws/). Confirm the Region, instance sizes and traffic profile before quoting a monthly total.

Use one NAT gateway and Single-AZ databases in non-production. Scale idle development workloads to zero outside working hours. Rehearse failover on a temporary Multi-AZ staging database before launch. Track cost per thousand requests. Commit to Savings Plans only after measuring sustained demand.

Use CloudWatch to alert on API latency and errors, unavailable replicas, pending pods, database saturation and backup lag. As traffic grows, replay representative peak traffic and measure the bottleneck. Move slow tasks to queued workers, index expensive queries and add read replicas for sustained read pressure. Daily user counts alone cannot determine capacity.

## 4. PostgreSQL availability and disaster recovery

Choose an encrypted [RDS for PostgreSQL Multi-AZ DB instance](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Concepts.MultiAZSingleStandby.html). It preserves standard PostgreSQL tooling and gives a small team managed patching and automatic failover. The synchronous standby serves failover only. Reassess Aurora PostgreSQL when measured read demand or recovery requirements justify the migration and operating cost.

| Failure | Response |
| --- | --- |
| Database host or AZ loss | RDS promotes the standby. Connect through the RDS DNS endpoint with TLS hostname verification. Discard stale connections and retry safe operations with backoff. Reconcile ambiguous writes before retrying them. |
| Accidental deletion or corrupt migration | Enable deletion protection, retain 14 days of point-in-time recovery and snapshot before high-risk changes. Restore to a new instance, validate records and reconcile later writes before switching the application. |
| Regional outage | Replicate [encrypted automated backups and transaction logs](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_ReplicateBackups.html) to an approved second Region. Replicate ECR images and versioned frontend assets. Prepare regional keys, secrets, certificates and recovery configuration in advance. Use separate recovery state so the rebuild cannot replace primary resources. Rebuild compute and restore the database in parallel. |

**Proposed regional objectives** are at most one hour of lost writes (RPO) and four hours to restore service (RTO). Confirm both with the business. Monitor the destination’s latest restorable time. Time quarterly recovery drills from incident declaration through a successful authenticated write. Move to a warm standby if rebuilding takes too long. Evaluate cross-Region database replication if backup lag exceeds the loss budget.

**Include sign-in in the recovery plan.** Budget for [Cognito multi-Region replication](https://docs.aws.amazon.com/cognito/latest/developerguide/user-pool-multi-region.html) on an eligible plan with a multi-Region KMS key, a custom domain and Route 53 health checks. Verify issuer handling and the chosen MFA flow in the secondary Region. Existing users can sign in with supported factors. The secondary cannot handle TOTP MFA, new registrations or password resets. If TOTP is mandatory, resolve that constraint before accepting the recovery objective.

**Cutover.** Fence the original writer, verify the recovery point, bind the restored database endpoint and credentials, and check sign-in and tenant isolation. Switch CloudFront to the recovery origins only after those checks pass. Keep one writable Region and reconcile changes before a planned failback.

## Delivery sequence

| Milestone | Acceptance criteria |
| --- | --- |
| Foundation | Confirm data residency, retention and recovery targets. Verify account boundaries, central audit delivery, state recovery and private operator access. |
| Staging | Demonstrate a release and rollback. Check direct origin access is denied, a user cannot read another user’s records, and unrelated pods cannot reach PostgreSQL. |
| Production launch | Exercise an AZ failure and regional restore with representative data. Confirm alert routing, connection limits and budget thresholds. Record the observed recovery time and data gap. |
| Growth | Repeat peak-load tests after material traffic changes. Review latency, saturation and unit cost before raising limits or changing the database architecture. |
