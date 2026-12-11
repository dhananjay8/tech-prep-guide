# Compute, Containers, and Delivery: Architecture Cases

## 1. Interview design approach

1. **Clarify:** users/tenants, critical journeys, peak and steady traffic, payloads, read/write mix, growth, consistency, latency, availability, residency, compliance, RTO/RPO, and team ownership.
2. **State assumptions:** write down estimates and constraints; invite correction before optimizing.
3. **Set boundaries:** accounts/subscriptions, Regions, zones, networks, trust boundaries, data ownership, and blast radius.
4. **Draw one request:** client/DNS/edge, ingress, service, data, async work, identity, and telemetry. Mark synchronous versus asynchronous edges.
5. **Prove failure behavior:** pod/instance, AZ, Region, dependency timeout, overload, bad deploy, credential/key issue, and operator error.
6. **Explain operations:** delivery, rollback, migrations, scaling signals, SLO alerts, runbooks, backup restore, and capacity/quota ownership.
7. **Compare options:** name one simpler or more scalable alternative and quantify its cost, latency, consistency, and operational trade-offs.

Separate hard constraints from preferences. Verify current region, SKU, product lifecycle, and topology support rather than assuming a specific feature is available.

- **Q: Which assumption would change the design first?** **A:** Identify the binding constraint—write consistency, residency, latency, recovery, or operational ownership—and show how a changed requirement alters the simplest viable design.
- **Q: What if the interviewer gives no scale?** **A:** State a bounded traffic/storage estimate, separate average from peak and skew, and invite correction. Label assumptions rather than inventing requirements or service guarantees.

## 2. Azure application reference architecture

```text
DNS: client resolver -> Azure DNS -> Front Door hostname
HTTP: user -> Front Door Premium/WAF -> approved Private Link Service origin
      -> Standard internal Load Balancer -> supported ingress -> web/API pods
Data: API -> private PostgreSQL Flexible Server (zone-redundant HA)
      API -> Azure Managed Redis (cache only)
Async: API -> durable state/outbox -> Service Bus -> independent workers
Identity: pod service account -> Entra Workload ID -> Key Vault/data permissions
Deploy: CI OIDC identity -> scan/sign image -> ACR digest
        VNet-connected deployment runner -> private AKS API
Observe: workload/control-plane telemetry -> Azure Monitor/logs/traces
```

The example assumes a regional AKS workload behind a global edge. A serverless or managed application platform may be simpler and cheaper if Kubernetes-specific controls are not required.

## 3. Azure network paths

### Inbound

1. Azure DNS resolves the application hostname to Azure Front Door; DNS resolution is not the HTTP request path.
2. Front Door Premium applies edge routing and WAF policy, then reaches a private origin over an approved Private Link connection.
3. An internal load balancer and a supported Gateway API implementation route to Kubernetes Services and healthy pods.
4. Configure origin restrictions so callers cannot bypass Front Door. Validate the Front Door identifier/host and health-probe behavior at the origin.

Front Door, Application Gateway, and Application Gateway for Containers are different products and are not interchangeable. Avoid inserting multiple L7 proxies by default: use an additional gateway only for a clear regional, protocol, policy, or ownership requirement.

### East-west and egress

- Use a private AKS API endpoint when the threat model and operations support it; provide private DNS and a controlled operator/CI path.
- Prefer Azure CNI Overlay for many new AKS deployments when its connectivity model fits. The node subnet and pod CIDR must not overlap with peered, on-premises, or service ranges. Choose a flat/pod-subnet model when directly routable pod IPs are required.
- Route outbound traffic through an explicit design such as Azure Firewall or NAT Gateway. Account for SNAT capacity, allowlists, service tags, DNS, and failure behavior.
- Use Private Link/private endpoints for supported PaaS services and private DNS zones. PostgreSQL Flexible Server can use VNet-integrated private networking; do not assume every service uses the same private-endpoint model.
- Draw the control-plane/API path separately from the user data path.

## 4. AKS workload design

- **Start from the workload, not the platform:** stateless versus stateful, latency sensitivity, GPU/batch needs, and target SLOs/RTO/RPO and compliance/data-residency constraints should decide the cluster's shape before any networking or node-pool detail is picked.
- **API access by environment:** use a private AKS API endpoint in production once the threat model and operations support it (private DNS, a controlled operator/CI path); a public API with a tight IP allow-list is a reasonable, lower-friction choice for dev/test where the operational cost of private access isn't yet justified.
- **CIDR and subnet planning up front:** size pod/node/service CIDRs for peak scale and confirm they do not overlap with peered VNets, on-premises ranges, or other service ranges — this is foundational and expensive to fix after the cluster exists, not a detail to defer. Put node pools, ingress/internal load balancers, and private endpoints (for databases, caches, registries) in separate subnets so each has its own route table and NSG boundary.
- Separate a small, stable **system node pool** (core AKS/platform components only) from one or more **user node pools** sized for actual workload shapes — general-purpose, memory-optimized, GPU, and Spot/interruptible — rather than running everything on one generic pool. Use taints/tolerations to keep platform-critical pods off Spot capacity and affinity/anti-affinity to steer workload pods onto the right pool.
- Distribute supported node pools across Availability Zones where the Region and VM SKU support them. Use topology spread, PodDisruptionBudgets, readiness probes, and realistic resource requests; none alone guarantees application availability. Use surge upgrades and canary-test a new Kubernetes/node-image version against a non-production cluster before rolling it to production node pools.
- Use HPA for pod replicas and Cluster Autoscaler for node capacity. They react to different signals and have different delays. Scale workers on queue age/depth, not only CPU.
- Add a service mesh only when a concrete need justifies its cost and operational complexity — mutual TLS between services, fine-grained traffic shaping/canary routing at the mesh layer, consistent retry/timeout policy, or a platform team standardizing this across many clusters. Do not default to a mesh "for observability" alone; a sidecar-free approach (ingress-level mTLS, application-level tracing) is simpler to operate for a single team or a small number of services.
- Select an ingress implementation deliberately. For new designs, prefer a supported Gateway API implementation; evaluate Application Gateway for Containers, the AKS Gateway API options, or the Istio add-on against required features and support lifecycle. Treat AGIC/legacy ingress as an existing-deployment migration concern, not the default new-build answer. Standardize TLS/certificate issuance, WAF, and rate limiting at the ingress layer rather than per-application.
- Instrument logs, metrics, and traces (an OpenTelemetry-compatible pipeline into the platform's monitoring stack) from day one; retrofitting observability after an incident is far more expensive than building it into the cluster baseline.
- **Cost controls belong in the cluster design, not an afterthought:** right-size node-pool SKUs from measured usage, default non-production/batch workloads to Spot capacity, enforce namespace-level resource quotas tied to actual requests/limits, and schedule non-production node pools to scale down outside working hours.
- Use Microsoft Entra Workload ID with federated service-account credentials for pod-to-Azure access. Keep separate identities and least-privilege roles per workload.
- Retrieve secrets from Key Vault through a supported CSI/provider integration or a runtime secret client. Do not bake secrets into images, Helm values, or source control; plan rotation and cache/refresh behavior.
- AKS control-plane availability/SLA is not the application SLO. The application still needs multi-zone replicas, healthy dependencies, capacity, and tested operations.

## 5. Azure deployment and cost

- Federate GitHub Actions to Microsoft Entra using OIDC. Grant separate minimum permissions for ACR push and cluster deployment.
- For a private AKS API, use a VNet-connected self-hosted runner or another approved private deployment path; a GitHub-hosted runner cannot reach a private endpoint merely because it has an OIDC token.
- Build once, scan/sign the artifact, deploy by immutable image digest, and promote the same artifact through environments.
- Use a real progressive-delivery mechanism (for example, a rollout controller plus weighted Gateway API routes) when canary is required. Helm alone does not provide SLO-aware canary analysis or automatic rollback.
- Gate promotion on error rate, latency, saturation, and business metrics. Make schema changes backward-compatible across old and new versions.
- Model costs for AKS node pools, idle capacity, Front Door/WAF, Private Link, egress/firewall, logs/retention, database HA/replicas, and Redis. A service being “managed” does not make it cost-free.

| Need | Starting option | Decision point |
|---|---|---|
| Build and release automation | Azure DevOps or GitHub Actions | Use workload federation, environment approvals, and scoped deployment permissions |
| Infrastructure as code | Bicep or ARM templates | Prefer repeatable reviewed deployments; validate drift and runtime health separately |

## 6. Highly available application API

- **Requirements:** a public API with a private app tier and a private database, able to survive losing one entire Availability Zone (AZ). Before picking compute, work out peak traffic, how many database connections you'll need, and how much spare capacity the surviving zones must carry.
- **Path:** DNS -> CloudFront/WAF -> ALB -> private ECS/EKS/EC2 spread across AZs -> private Aurora/RDS PostgreSQL.
- **Decision:** pick ECS if you want AWS to manage container scheduling, EKS if you need Kubernetes, or EC2 if you need direct host control. Pick one — don't bolt all three onto the same design.
- **Security:** the app only accepts traffic from the ALB's security group; the database only accepts traffic from the app's security group. Use workload IAM roles, Secrets Manager for credentials, TLS, and endpoints scoped narrowly.
- **Failure:** replace unhealthy tasks, drain connections cleanly, reconnect after a database failover, and cap retries. Multi-AZ gives you spare capacity and healthy dependencies — it is not the same thing as regional disaster recovery.
- **Prove:** test losing a zone, a database failover, a sudden burst of new connections, and a deployment rollback. Track p99 latency and error rate. Don't promise a fixed database failover time — it varies.
- **Q: Does the ALB have to face the internet directly?** **A:** Only if clients reach it straight from the internet. A supported CloudFront VPC-origin setup can point at an internal ALB instead; check that your origin type and network configuration actually support it.
- **Q: Why run one NAT gateway per AZ instead of one for the whole VPC?** **A:** So each zone keeps internet egress even if another zone's NAT gateway fails. Use VPC endpoints where you can to avoid NAT entirely, and weigh the extra hourly NAT cost against the resilience you gain.

## 7. Production CI/CD and safe rollout

- **Path:** protected branch merge -> tests and policy checks -> build once -> scan and sign an immutable image -> push by digest to ECR -> new deployment revision -> staging/canary -> promote once metrics look healthy.
- **Identity:** use separate roles for CI build, deployment, and runtime. Scope OIDC trust tightly to the exact repository, branch/environment, issuer, and audience.
- **Decision:** choose rolling, canary, or blue/green based on your risk tolerance, spare capacity, whether old/new versions can coexist, and what analysis tooling you have — not by default preference.
- **Failure:** stop promotion the moment users are impacted. Only roll back to the previous image/config if the database is still compatible with it. Keep a roll-forward path ready for changes you can't simply undo.
- **Prove:** check provenance, required approvals, artifact integrity, that canary traffic is actually representative, how long rollback takes, and that database changes follow expand -> migrate -> contract.
- **Q: Blue/green or canary?** **A:** Blue/green gives you a separate environment and an instant traffic switch back, at the cost of running double capacity. Canary limits the blast radius up front but needs enough real traffic and trustworthy metrics to compare against. You can combine both.
- **Q: What decides whether a release is safe to promote?** **A:** Error rate, tail latency, resource saturation, and business success metrics compared to a baseline. A passing health check alone does not prove a release is safe.
- **Push versus pull (GitOps) delivery for Kubernetes:** a push model has CI call `kubectl`/Helm directly against the cluster after the image is built. A GitOps/pull model instead has CI only update a manifest or Helm-values reference in a Git repository; an in-cluster controller (Argo CD, Flux) detects the change and reconciles the cluster to match it. GitOps gives you an auditable, reconciled desired state and automatic drift correction, at the cost of an extra hop (the controller's sync interval) between merge and rollout, and a cluster-side component that itself needs securing.
- **Q: Why would a team add a GitOps controller instead of letting CI deploy directly?** **A:** A pull-based controller continuously reconciles live cluster state against Git, so manual `kubectl` drift gets corrected automatically and every change has a Git-auditable history. Direct CI deploys are simpler and faster to wire up, but any out-of-band change (a hotfix applied by hand) silently diverges from what CI thinks is deployed.

## 8. EKS node size and pod density

- **Requirements:** fit as many pods as needed onto a cluster without starving pods of IPs, without wasting capacity on oversized nodes, and without one node's failure taking out too much of the workload.
- **Decision:** smaller instance types have fewer Elastic Network Interfaces (ENIs) and IPs available, which directly caps how many pods they can run — a `t3.medium` tops out around 17 pods without prefix delegation. Enabling **prefix delegation** (handing a node a block of IPs instead of one IP per ENI slot) raises that same `t3.medium` to roughly 110 pods; a much larger instance like `m5.8xlarge` can run upwards of 230.
- **Trade-off:** more, smaller nodes mean every node runs its own copy of `kube-proxy`, the CNI agent, and monitoring DaemonSets — real overhead multiplied by node count, and nodes that often sit mostly idle while you still pay for the whole instance. Fewer, larger nodes pack better and cut per-node overhead, but concentrate more workload behind a single node failure.
- **Decision:** right-size pod CPU/memory *requests* (not just limits) from real usage data first — oversized requests waste schedulable capacity regardless of node size. Then pick node size for the right balance of bin-packing, blast radius, and operational overhead, not simply "fewest nodes."
- **Prove:** test pod scheduling at the node's real IP/ENI ceiling, confirm prefix delegation is actually enabled where you're counting on it, and measure allocatable vs. requested resources before and after a node-size change.
- **Q: Why are pods stuck pending even though cluster-wide CPU usage looks low?** **A:** Scheduling runs on resource *requests* and placement rules, not actual usage — check requests, affinity/taints, available IPs/ENIs, `maxPods`, and quotas before assuming you simply need more nodes.
- **Q: Is picking the biggest instance type always the efficient choice?** **A:** No. It packs more pods per node and cuts per-node overhead, but it also means losing that one node (for a crash, a drain, or a patch) removes a much bigger slice of your capacity at once. Balance pod density against how much blast radius you can tolerate.

## 9. Azure production-readiness review

- **Setup:** a containerized web app (API plus a server-rendered frontend sharing one deployable) runs in production with no CI/CD — a developer's laptop runs the build and pushes a manual deploy via the CLI. Public ingress has no WAF, IP restriction, or edge service in front of it. Database credentials and a third-party API key sit as plaintext container environment variables, visible to anyone with read access to the resource group, not only to the application. The managed database has high availability turned off in a single availability zone, with local-only backups. A cache tier sits provisioned on a basic, non-replicated tier and goes unused. `minReplicas` is set to 1, so there's no steady-state redundancy if a single instance crashes, and autoscaling is left on the platform default signal (commonly HTTP concurrency), which doesn't match the workload's actual bottleneck. The database also turns out to be deployed in a different region than the rest of the stack, adding a cross-region hop to every request.
- **Path:** list out every gap, then prioritize by blast radius and exploitability — not by whatever's easiest to fix first.
- **Decision (P0 — security):** move plaintext credentials to Key Vault references and rotate the exposed values. Scope secret-read and registry-pull roles separately. Use supported private networking for the database/cache and disable public data access once you've verified DNS. Put a WAF at the entry point and make sure the origin can't be bypassed — public ingress alone isn't proof of an exploitable vulnerability, but it's still the first thing to close.
- **Decision (P1 — reliability):** turn on zone-redundant database HA and test restoring from it; geo-backups are disaster recovery, not a substitute for HA. Keep synchronous database traffic in the same region as compute. Run multiple replicas (two or more) and a zone-redundant Container Apps environment where you need one — turning on environment zone redundancy can require recreating it. A Container Apps single-revision deployment keeps the old revision serving traffic until the new one is ready, so a routine deploy isn't necessarily a full outage by itself — the real risk is a crash or node reclaim while only one replica is running. Use dependency-aware readiness checks, but don't tie liveness to a shared database outage, since restarting every replica during a shared dependency failure only makes the incident worse. If a provisioned cache tier is actually load-bearing (sessions, hot reads), move it off a basic, non-replicated tier to a replicated/zone-redundant one before relying on it — an unreplicated cache is itself a single point of failure once the application depends on it.
- **Decision (P2 — scalability):** replace the platform's default autoscaling signal with explicit rules matched to the real bottleneck — for example request concurrency plus a CPU backstop. If static content and an API share one deployable and traffic grows, split them so a burst of static-asset traffic doesn't scale the same instances holding the database connection pool. Keep the connection pool size, multiplied by replica count, under the database's connection ceiling — add a connection pooler if it doesn't fit.
- **Decision (P3/P4 — delivery and edge):** use federated CI identity, immutable digests, tests, and metrics-gated revision traffic splitting. Single-revision mode also waits for a ready replacement before cutting over; multiple-revision mode gives you explicit canary/rollback control. Alert on the error-log rate and container restart count in the centralized log workspace so a failure surfaces on its own instead of depending on someone tailing logs. A basic-tier registry has no content-trust/vulnerability-scanning-at-scale story; move to a tier that supports it once you need provenance checks across more than a handful of images. Put a custom domain with a managed certificate, and a WAF, in front of the platform's default endpoint — a WAF handles HTTP-layer attacks, and network-level DDoS protection is a separate layer on top of it. Once the workload is VNET-integrated, route its egress through a controlled path (NAT gateway or firewall/NSG) so the outbound IP is stable and auditable, which also matters for any downstream system that allowlists by IP.
- **Sequencing:** do the config-only P0/P1 fixes first, since they need no application code changes and close the highest-risk gaps fastest. Schedule the database region/HA fix as the one step most likely to need a maintenance window. Do private networking after the region fix, so you're not migrating region and network connectivity in the same change. Build CI/CD and edge hardening once the origin itself is already secure and reliable.
- **Prove:** tell apart literal environment values from secret references, since the latter need separate permissions to actually retrieve their value. Confirm the managed identity can only do its two or three required actions, that readiness checks are dependency-aware, and that autoscaling actually matches the workload. Test replica termination, a planned database failover, a restore, and scale-out under realistic connection-pool load. Use controlled failure exercises rather than assuming you can simply terminate an Azure zone.
- **Q: Why fix secrets and reliability before building a CI/CD pipeline?** **A:** The highest-risk gaps — plaintext secrets, no HA, public exposure, a single replica — are usually config-only changes that don't need app code changes or pipeline tooling first. CI/CD maturity reduces *future* risk; it doesn't close an exposure that already exists today.
- **Q: Is "it's been working fine in production" evidence the design is sound?** **A:** No. A system can run incident-free for a long time while still carrying a latent single point of failure — one replica, one zone, one unrotated exposed secret. No incident yet is not the same as no risk, and a production-readiness review should be driven by what *could* fail, not only by what already has.
- **Q: Is "the platform's default autoscaling" good enough?** **A:** Only if that default signal (commonly concurrent HTTP requests) actually matches the workload's real bottleneck. A mixed workload — say static content plus a database-heavy API sharing one deployable — usually needs an explicit rule (concurrency plus a resource-utilization backstop) instead of the unexamined default.

## 10. Azure compute service choice

- **Requirements:** a team asks "should this run on App Service, Container Apps, AKS, or Functions?" for a new internal application. Traffic is modest and uneven, the team has no existing Kubernetes experience, and the app needs to reach a private database.
- **Decision:** default to the simplest service that meets the actual requirement, not the most powerful one. For a team with no Kubernetes skills and modest traffic, Container Apps (VNet-integrated, internal ingress only) is usually a better starting point than AKS — it gives you containers, autoscaling (including scale-to-zero), and revision-based rollout, without a cluster to operate. Reach for AKS specifically when you need Kubernetes-level control — custom schedulers, a service mesh, very fine-grained networking, or an existing platform-team investment in Kubernetes tooling. Reach for Functions when the workload is naturally event-driven and bursty. Reach for App Service when you have a traditional web app that doesn't need container-level flexibility.
- **Supporting design:** give the app a user-assigned managed identity so it can authenticate to the database with Entra authentication instead of a stored password; put the database behind a Private Endpoint with public access disabled, and link a private DNS zone to the VNet so the normal hostname still resolves privately. Send logs to a Log Analytics workspace with Application Insights, alert on failure rate and latency, tag everything with team and cost center, and deploy through a pipeline using infrastructure as code so test and production stay in sync.
- **Failure:** picking AKS "because it's the most flexible option" for a team with no Kubernetes experience and modest traffic adds real operational burden — cluster upgrades, node-pool management, networking complexity — with no corresponding benefit for this workload's actual needs.
- **Prove:** confirm the chosen service meets the traffic and latency requirement under load, that the database connection is private end to end, and that the team can actually operate what they picked without specialist platform support.
- **Q: Isn't AKS always the "safe" choice since it can do everything?** **A:** No. Its flexibility comes with ongoing operational cost — cluster lifecycle, upgrades, and networking are now your team's job. Match the service to the team's actual operational capacity and the workload's actual requirements, not to which option has the most features on paper.
- **Q: When does it make sense to move from Container Apps to AKS later?** **A:** When you hit a concrete need Container Apps doesn't support — a service mesh, custom schedulers, very fine-grained network policy, or a platform team standardizing shared tooling across many workloads on Kubernetes. Moving "just in case" before you hit that need usually isn't worth the extra operational load.

## 11. AWS EC2 availability

- **Path:** DNS -> CloudFront/WAF -> regional ALB -> private EC2 Auto Scaling group across zones -> private RDS/Aurora.
- **Decision:** choose EC2 when OS/runtime control outweighs container orchestration or serverless simplicity.
- **Failure:** survive a zone loss only if healthy application and database capacity, quotas, and dependencies can carry the load. Multi-AZ is not regional disaster recovery.
- **Operate:** health checks, session externalization, per-zone egress where needed, blue/green deployment, rollback, and restore tests.
- **Q: EC2, containers, or Lambda?** **A:** Start with runtime/control needs, duration, demand shape, and team operations. EC2 provides host control; containers standardize deployment; Lambda suits bounded event/API work. None is automatically cheapest.

## 12. AWS multi-AZ EKS

- **Path:** CloudFront/WAF -> ALB -> pod IP targets on private nodes in multiple zones -> database.
- **Decision:** EKS fits container orchestration and platform needs; HPA scales pods, while Karpenter or Cluster Autoscaler manages node capacity.
- **Failure:** spread replicas, reserve failure headroom, test node/zone loss and database failover. A PodDisruptionBudget governs voluntary disruptions, not zone failure.
- **Trap:** the AWS Load Balancer Controller configures the ALB; it is not a request proxy. IP capacity, pod requests, readiness, and node overhead limit useful density.
- **Q: HPA or node autoscaling?** **A:** HPA changes pod replicas; Karpenter/Cluster Autoscaler supplies node capacity. Both need suitable resource requests, quotas, scheduling constraints, and startup headroom.
- **Q: Does a PodDisruptionBudget guarantee zone availability?** **A:** No. It limits supported voluntary disruptions; topology spread, surviving capacity, and dependency resilience handle zone loss.

## 13. AWS serverless web and workers

- **Path:** CloudFront -> private S3 origin for static assets; API Gateway -> Lambda for API requests; SQS -> worker Lambda for background work.
- **Decision:** choose serverless for variable demand and lower server management; compare duration, concurrency, cold starts, and downstream connection limits.
- **Failure:** visibility timeout, bounded retries, DLQ, idempotency, and reserved concurrency protect downstream systems. VPC-attached Lambda needs a network path to each dependency.
- **Trap:** a DLQ does not repair failed work; assign an owner and replay procedure.
- **Q: What happens if a worker succeeds and crashes before acknowledgment?** **A:** The message can be delivered again. Commit local effects with an idempotency record, reuse downstream idempotency keys, and make replay safe.
- **Q: Does placing Lambda in a public subnet give it internet access?** **A:** No. VPC attachment does not assign a public IP to the function; provide an appropriate NAT/IPv6 egress path or private service endpoint.

## 14. AWS private EKS

- **Path:** public CloudFront/WAF -> supported CloudFront VPC origin -> internal ALB -> private EKS pods -> private data services.
- **Control path:** deploy with a VPC-connected runner or in-cluster reconciler that can reach the private Kubernetes API.
- **Security:** workload IAM roles, scoped Kubernetes access, network policies/security groups, admission controls, private endpoints, and audited access.
- **Trap:** CI federation proves identity; it does not provide network reachability. Verify VPC-origin and load-balancer support for the chosen configuration.
- **Q: Why can CI assume its role but not deploy?** **A:** The runner may lack a route/DNS path to the private API, or Kubernetes authorization. Verify federation, AWS permissions, network reachability, and cluster access separately.

## 15. Azure enterprise AKS

- **Path:** Azure Front Door Premium/WAF -> approved Private Link origin path -> internal ingress/load balancer -> zone-spread AKS pods -> private PostgreSQL.
- **Security:** Entra Workload ID for applications; distinct kubelet identity for registry pulls; private DNS and VNet-connected deployment access.
- **Failure:** zone-redundant database HA is regional; plan and test separate regional recovery.
- **Trade-off:** private ingress and API reduce exposure but increase DNS, routing, deployment, and incident-response complexity. Validate supported Private Link origin configurations.
- **Q: Why separate workload and kubelet identities?** **A:** Application access and node-level image pulls are different duties. Give each identity only its required permissions; do not share broad registry/data access.

## 16. AWS ECS containerization and delivery

### Build and promote one immutable artifact

- Pin a supported runtime/base image and dependencies; match the image CPU architecture to task capacity. Use lockfiles, a non-root user, a minimal build context, and no baked-in secrets.
- Build once, scan, generate an SBOM, sign/attest, and push to ECR. Promote the same digest through environments; retain provenance and the previous known-good digest.
- **Q: Why not rebuild for production?** **A:** Rebuilding can change dependencies or base layers, so production may run an artifact never tested in staging. Inject environment configuration separately.

### Separate ECS runtime and identity concepts

| Concept | Responsibility |
|---|---|
| Task definition | Versioned image, CPU/memory, ports, health, logs, secrets, roles, and networking |
| Task | Running instance of a task definition; can be standalone for one-off work |
| Service | Maintains desired task count, replaces unhealthy tasks, and manages deployments |
| Cluster/capacity provider | Scheduling/capacity boundary for Fargate or EC2-backed tasks |
| Execution role | Agent operations such as pulling images, configured secret retrieval, and log delivery |
| Task role | AWS permissions used by application code |

- **Q: Why does image pull succeed while the application gets AccessDenied?** **A:** Agent operations use the execution role; application SDK calls use the task role. Inspect the actual principal, resource policy, and KMS permissions.

### Select capacity and network paths

- Fargate reduces host management; ECS on EC2 fits host customization, specialized hardware, or highly utilized fleets when operational ownership is justified.
- Spread service tasks/targets across AZs with sufficient surviving capacity. Private tasks need ECR API/registry and S3 layer access, plus paths to logs, secrets, and application dependencies.
- Use appropriate VPC endpoints or NAT egress; check DNS, endpoint policies, security groups, and KMS. The database permits ingress from the application security group, not the internet.
- **Q: Does a private subnet make a task fully isolated?** **A:** No. Routing, security groups, endpoints, and outbound paths determine reachability; IAM controls permitted AWS actions independently.

### Deploy safely

- CI registers a task-definition revision and updates the ECS deployment. Argo CD, Helm, Deployments, and ReplicaSets are Kubernetes concepts, not native ECS rollout resources.
- Rolling preserves healthy capacity using deployment settings; blue/green provides a separate task set/environment; canary/linear traffic shifting limits exposure where supported.
- Container/target health, readiness, graceful shutdown, connection draining, errors, tail latency, and business metrics gate promotion.
- **Q: Is rollback only restoring the old task definition?** **A:** No. Configuration, schema, caches, and external effects must remain compatible. Use expand/migrate/contract changes and a tested roll-forward path for irreversible work.
- **Q: Which metric triggers rollback without a noisy rollback loop?** **A:** Gate on error rate, latency, saturation, and a business metric against a baseline, with a minimum sample and sustained breach window. Alert if rollback fails or oscillates.

### Scale and operate

- Scale on the limiting signal: request rate per target, backlog per worker, queue age, CPU/memory, or downstream saturation. Bounds and quotas protect dependencies and cost.
- Maintain deployment/failure headroom, retry budgets, idempotency, SLO alerts, correlated telemetry, and tested restoration.
- **Q: Why are tasks healthy while users see failures?** **A:** Health checks may miss database exhaustion, slow dependencies, or a bad business path. Validate user journeys and SLOs, not just process liveness.
