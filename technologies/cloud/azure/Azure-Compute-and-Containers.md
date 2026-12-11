# Azure Compute, Containers, and Serverless

## 1. Compute service decision matrix

| Workload pattern | Recommended service | Why |
|---|---|---|
| Full OS/kernel control, licensing, lift-and-shift | Azure VMs / Virtual Machine Scale Sets | Predictable cost at steady state; you own patching and scaling policy |
| Containerized microservices needing Kubernetes-specific control | AKS | Custom schedulers, DaemonSets, service mesh, GPU scheduling, multi-cloud portability |
| Containerized app without Kubernetes operations | Azure Container Apps | Managed Kubernetes-based platform (KEDA-based scaling, Dapr integration) without cluster operations |
| One-off container task or simple container without an orchestrator | Azure Container Instances | Fast, simple container execution; limited orchestration and scaling capabilities |
| Simple web/API app, minimal container operations | Azure App Service | Managed runtime, deployment slots, easy TLS/custom domains; less low-level control than AKS |
| Event-driven handlers | Azure Functions | Flex Consumption supports VNet integration and optional always-ready instances; timeout/scaling behavior depends on hosting plan |
| Durable multi-step workflows on top of Functions | Durable Functions | Adds orchestration, state, and replay on top of the Functions runtime |
| Batch/HPC, interruptible compute | VM Scale Sets with Spot instances / Azure Batch | Lower cost for fault-tolerant, non-interactive jobs |
| Managed OpenShift platform required by existing skills or ecosystem | Azure Red Hat OpenShift | Adds OpenShift-specific capabilities and operating constraints; use only when those capabilities are needed |

- **Q: Why not default to AKS for everything containerized?** **A:** AKS adds real operational surface: node pools, upgrades, networking, and security baseline ownership. Container Apps or App Service remove most of that for workloads that do not need Kubernetes-specific primitives; justify AKS by an actual platform requirement.
- **Q: App Service or Container Apps for a containerized API?** **A:** Both run containers. App Service suits a more traditional web-app operational model (slots, built-in scaling rules per app); Container Apps is built on Kubernetes primitives (KEDA scalers, Dapr sidecars, revisions) and fits event-driven or microservice-style scaling needs more directly.

### Deeper comparison: AKS vs. Container Apps vs. App Service vs. Functions

| Dimension | AKS | Container Apps | App Service | Functions |
|---|---|---|---|---|
| Operational model | You manage node pools, upgrades, networking baseline | Fully managed; no nodes/cluster to operate | Fully managed app platform; no containers required | Fully managed; no infrastructure |
| Container OS support | Linux and Windows containers | Linux (`linux/amd64`) only; no Windows containers, no privileged mode | Linux and Windows containers (tier-dependent; some newer tiers drop Windows container support) | Linux and Windows (Consumption/Premium); containers optional |
| Scaling granularity | Pod-level (HPA/KEDA) plus node-level (Cluster Autoscaler) | Replica-level via built-in KEDA scale rules, including scale to zero | Plan-level (per-app scaling available on Standard/Premium+ tiers, capped by plan worker count) | Per-function, event-driven, scale to zero on Consumption/Flex |
| Cold start | None once pods are running; new pod scheduling has node-provisioning latency if scaling from zero nodes | Can scale to zero; cold start on next request | No cold start on always-on tiers | Consumption has cold starts; Premium/Flex reduce or eliminate them |
| Kubernetes ecosystem access | Full (Helm, operators, CRDs, service mesh, CNCF tooling) | None directly (Dapr sidecars available, but no raw Kubernetes API) | None | None |
| Networking control | Full (CNI model choice, network policies, custom ingress) | VNet integration available; less low-level control than AKS | VNet integration available (tier-dependent) | VNet integration tier-dependent (see hosting-plan table) |
| Identity model | Workload ID (federated OIDC to Entra) | Managed identity (system/user-assigned) | Managed identity (system/user-assigned) | Managed identity (system/user-assigned) |
| Fits | Platform teams needing Kubernetes-specific primitives or multi-cloud portability | Microservices/APIs/event-driven workloads wanting Kubernetes-grade scaling without cluster ops | Traditional web apps/APIs wanting deployment slots and minimal container concerns | Short, event-triggered handlers and orchestrated workflows (Durable Functions) |

- **Q: Can a Windows container run on Container Apps?** **A:** No. Container Apps requires Linux-based (`linux/amd64`) container images; a Windows-container workload needs AKS (Windows node pools) or App Service's Windows container support instead.
- **Q: Does "serverless" mean the same operational model across Container Apps, App Service, and Functions?** **A:** No. All three remove infrastructure management, but they differ in billing granularity (per-function invocation vs. per-replica vs. per-plan-instance), cold-start behavior, and how finely you control scaling — treat "serverless" as a spectrum of managed-ness, not one uniform model.

### Production-grade decision patterns

| Production scenario | Recommended service | Reasoning |
|---|---|---|
| Public-facing REST API, bursty traffic, team wants minimal ops burden, Linux containers | Container Apps | KEDA-based autoscaling (including scale to zero) without cluster operations; fits variable load without a standing node fleet |
| Public-facing REST API, needs Windows containers or App Service-specific features (deployment slots, easy custom domains/TLS) | App Service | Mature web-app platform with slot-based safe deployment and broad OS/runtime support |
| Multi-tenant platform needing custom schedulers, service mesh, strict per-tenant network isolation, or multi-cloud portability | AKS | Only option offering Kubernetes-native primitives (NetworkPolicy, CRDs, custom admission control) at this depth |
| Latency-sensitive, high-throughput backend with a persistent connection pool (e.g., heavy synchronous DB access) | AKS or App Service (always-on tier) | Avoids cold starts and repeated connection-pool warmup that a scale-to-zero or per-invocation model would incur |
| Spiky, infrequent event processing (file uploads, queue messages, scheduled jobs) | Functions (Consumption or Flex) | Pay-per-invocation billing fits genuinely intermittent load; avoids paying for idle capacity |
| Multi-step business workflow needing retries, compensation, human-in-the-loop approval | Durable Functions | Built-in orchestration/state/replay on top of the Functions runtime; avoids hand-rolling a state machine |
| Batch/ML training job, GPU or large memory, fault-tolerant and interruptible | VM Scale Sets with Spot instances or Azure Batch | Lowest cost for non-interactive, restartable compute; full control over GPU SKUs |
| Internal admin tool or low-traffic utility API, minimal engineering investment desired | App Service (Basic/Standard tier) or Container Apps with aggressive scale-to-zero | Lowest total operational and cost footprint for a workload that doesn't justify AKS or a dedicated always-on fleet |
| Legacy Windows/.NET Framework application being lifted into containers | App Service (Windows containers) or AKS (Windows node pools) | Container Apps cannot run Windows containers; choose based on whether Kubernetes-specific control is also needed |

- **Q: For the "multi-tenant platform" row, why not Container Apps with per-tenant revisions instead of AKS?** **A:** Container Apps can isolate tenants at the replica/revision level, which is sufficient for many SaaS designs; reach for AKS specifically when a tenant requires network-policy-level isolation, a custom scheduler, or Kubernetes APIs/CRDs that Container Apps does not expose — not merely because "Kubernetes sounds more scalable."
- **Q: Is "avoid cold starts" always a good enough reason to rule out serverless options?** **A:** No — quantify it. A cold start of a few hundred milliseconds on an infrequently-called internal endpoint is often irrelevant; a cold start on a customer-facing checkout API's p99 latency budget is not. Make the decision from a measured latency budget, not a blanket "serverless is unpredictable" assumption.

## 2. Azure VMs and Virtual Machine Scale Sets

- A VM Scale Set manages a group of identical, load-balanced VMs with autoscale rules; it is the horizontal-scaling building block for VM-based compute, analogous in role to an Auto Scaling group.
- Scale on the signal closest to demand (queue depth/age, request count, custom metric), not CPU alone, for workloads where CPU does not reflect saturation.
- Spot VMs/Spot scale sets offer discounted capacity that can be evicted with short notice; use only for interruption-tolerant, stateless, or checkpointed work.
- Availability for VMs is expressed through Availability Zones (physically separate datacenters within a Region) and Availability Sets (fault/update domains within a single datacenter); choose Availability Zones when the Region/SKU supports them and cross-zone resilience is required.
- **Q: Do Availability Sets protect against a datacenter-level failure?** **A:** No. Availability Sets separate VMs across fault/update domains inside one datacenter; only Availability Zones protect against the loss of an entire datacenter/zone.

### Availability building blocks

| Building block | Failure scope | Limitation |
|---|---|---|
| Availability Set | Rack-level power/network faults and planned maintenance, using fault/update domains | Does not cover loss of the datacenter or zone |
| Availability Zones | Separate datacenters with independent power, networking, and cooling within a region | Region, service, and SKU must support zones; does not cover regional failure |
| Independent regional deployments | Regional-scale outage | Requires data replication, traffic routing, spare capacity, and a tested recovery plan |

- A region without availability zones is not necessarily a single datacenter. Verify zone and SKU support instead of assuming a fixed percentage of regions supports zones.
- Region pairing is separate from zone support. Some regions are unpaired; pairing can support coordinated platform updates and geo-replication for specific services, but provides no automatic application replication or failover. Verify residency requirements and service-specific replication destinations.
- **Q: Does choosing a region pair make the application disaster-ready?** **A:** No. You still need independent compute, data recovery, identities, networking, and a rehearsed failover. Pairing only helps where the service explicitly uses it.

## 3. AKS control plane architecture

- AKS's control plane (`kube-apiserver`, `etcd`, `kube-scheduler`, `kube-controller-manager`, and the Azure cloud-controller-manager) is **fully Azure-managed** in both the Free and Standard pricing tiers — the customer never operates etcd or the API server directly; the customer only operates the node pools (the data plane).
- The **Free tier** has no financially backed uptime SLA and supports up to 1,000 nodes; it fits dev/test or small clusters (Microsoft recommends under 10 nodes as a practical ceiling for this tier). The **Standard tier** adds a financially backed control-plane uptime SLA and pod-readiness SLA, and supports up to 5,000 nodes — the tier most production workloads should run on.
- Because the control plane is managed, "losing the API server" is an Azure-side incident, not something customer action typically triggers (barring a customer-caused network/identity misconfiguration that blocks a private API endpoint); customer-caused outages are almost always in the **data plane** (node pools, workloads, or the networking path to reach them).
- **Q: Does paying for the Standard tier make application workloads more available?** **A:** Not directly. The Standard tier's SLA covers the control plane (API server reachability, pod-readiness operations) and raises the node-count ceiling; it does not change how many replicas of your application run or how they're distributed — that is still the application team's responsibility via node pool zone-spread, PodDisruptionBudgets, and realistic resource requests.

## 4. AKS cluster design

### Start with requirements

State workload type (stateless/stateful, latency-sensitive, GPU, batch), SLOs (availability, RTO/RPO, scaling), security/compliance needs (private cluster, data residency, auditability), and the operating model (centralized platform team vs. self-serve app teams) before choosing cluster shape.

### Cluster architecture

- Prefer a **private API endpoint** when the threat model and operator/CI connectivity justify it. A public API with restricted authorized IP ranges and strong identity can also be a deliberate production design.
- Prefer **Azure CNI** for enterprise networking and IP visibility; see the networking notes for CNI Overlay vs. flat CNI vs. kubenet trade-offs and IP-exhaustion planning.
- Use separate subnets for node pools, ingress/internal load balancers, and private endpoints (Key Vault, ACR, databases) so IP planning and firewall rules stay legible.

### Node pool strategy

| Pool | Purpose |
|---|---|
| System pool | Small, stable, runs core cluster components only |
| User pool(s) by workload class | General compute, memory-optimized, GPU, or Spot, isolated with taints/tolerations and node selectors/affinity |

- Run Cluster Autoscaler on user pools; keep the system pool's scaling conservative and isolated from application workloads.
- **Q: Why separate a system pool from user pools?** **A:** It isolates core cluster components (CoreDNS, metrics server, etc.) from application workload scheduling pressure and node churn, so an application spike or Spot eviction does not threaten cluster-critical pods.

### Reliability

- Spread node pools across Availability Zones where the Region and VM SKU support them; zone spread alone does not guarantee application availability without matching topology spread constraints, PodDisruptionBudgets, readiness probes, and realistic resource requests.
- Use surge upgrades and test cluster/node-image upgrades in a non-production cluster first; plan for limited version skew during a rolling upgrade.
- AKS control-plane availability/SLA is not the same thing as the application's SLO: the application still needs multi-zone replicas, healthy dependencies, sufficient capacity, and tested operational procedures.

| Failure | What happens | Required preparation |
|---|---|---|
| Pod crash | Kubelet restarts containers; controllers replace lost pods when needed | Multiple replicas and readiness checks that stop traffic to unready pods |
| Node failure | Pods can be rescheduled to healthy nodes | Available capacity, placement rules, IP capacity, and working control plane |
| Zone failure | Workloads in that zone become unavailable | Zone-spread replicas and enough capacity in surviving zones; do not assume exactly one-third of capacity is lost |
| AKS API/control-plane outage | Already-running pods can continue serving; deployment, scheduling, and scaling are impaired | Stable data-plane dependencies; distinguish API reachability from workload health |
| Region failure | The whole regional stack can become unavailable | Independent regional stack and coordinated data/traffic recovery |

- PodDisruptionBudgets constrain supported voluntary disruptions, such as drains; they do not prevent involuntary node or zone failures.
- **Q: Does a zone-spread node pool guarantee zone-spread app replicas?** **A:** No. Use topology spread constraints or anti-affinity to distribute replicas, and test that the remaining zones have enough capacity.
- **Q: Do running pods stop when the AKS API is unavailable?** **A:** Not necessarily. They can keep serving, but replacements and scaling depend on the control plane. Existing DNS, ingress, and other data-plane dependencies must also remain healthy.

### Platform services

- Choose an ingress approach deliberately: a supported Gateway API implementation, Application Gateway for Containers, AGIC, or a service-mesh ingress, evaluated against required features and support lifecycle rather than defaulted to the oldest option.
- Add a service mesh only when mTLS, fine-grained traffic shaping, or policy enforcement is a genuine requirement; it adds real operational and cost overhead otherwise.
- Instrument logs, metrics, and traces (for example via OpenTelemetry) from the first deployment, not as a later addition.

### Identity and secrets

- Use Microsoft Entra Workload ID (federated credentials, OIDC-based) for pod-to-Azure access instead of legacy pod-managed identity or embedded credentials; each workload gets its own identity and least-privilege role.
- Retrieve secrets from Key Vault through a supported CSI driver or secrets operator; never bake secrets into images, Helm values, or source control, and plan rotation/cache-refresh behavior explicitly.
- **Q: Is Workload ID the same as a managed identity?** **A:** Workload ID is the mechanism that lets a Kubernetes service account federate to a Microsoft Entra application or user-assigned managed identity via OIDC; the managed identity is still the Azure-side identity that holds role assignments.

### Cost controls embedded in design

Right-size node SKUs from measured usage, use Spot pools for dev/batch workloads, set namespace resource quotas and pod requests/limits, and schedule non-production workloads off-hours where feasible.

## 5. AKS security guardrails

### Identity and access

- Use Entra ID integration and Azure RBAC for Kubernetes authorization; avoid static kubeconfig/local-account sprawl.
- Apply least privilege: cluster-admin only for break-glass access; namespace-scoped roles for application teams by default.

### Network security

- Choose a compatible supported network-policy engine (for example Cilium or Calico) for the selected CNI/data plane; default-deny with explicit DNS, service, and management allowances.
- Centralize ingress with TLS everywhere and automated certificate rotation (Key Vault plus a cert-management controller).
- Use Azure Firewall or a compatible policy engine for FQDN-aware egress controls. NAT Gateway provides SNAT, not filtering; pairing it with an NSG alone does not create an FQDN allowlist.

### Policy as code

- Enforce a baseline with Azure Policy for Kubernetes (Gatekeeper-based): disallow privileged pods and `hostNetwork`/`hostPID`/`hostIPC`, require non-root users and read-only root filesystems, require resource requests/limits, restrict `hostPath` volumes, and allow only approved image registries.
- Treat policy violations as CI/CD deployment blockers, not best-effort warnings.

### Supply chain

- Scan ACR images with Defender for Containers or CI tooling; deploy by digest and lock protected tags. Retention/SKU support and admission-time signature verification require explicit configuration, not merely creating a registry.
- Generate an SBOM, scan for vulnerabilities with a fail-on-critical/high gate in production, and pin dependencies/base images instead of using `latest`.

### Secrets and runtime monitoring

- Mount secrets via Key Vault CSI or an external-secrets operator; rotate automatically and avoid long-lived Kubernetes Secrets where possible. Enable encryption at rest for Kubernetes Secrets.
- Enable Defender for Cloud for AKS (threat detection, posture) and centralize Kubernetes audit logs; alert on unexpected privileged pods, new ClusterRoleBindings, untrusted-registry pulls, and sudden egress spikes.

### Deployment guardrails

- Promote through environments using the same immutable image digest; run policy checks, manifest linting, and IaC drift detection before deploy.
- Use a logged, time-bound break-glass process for emergency elevated access, with mandatory post-incident review.

- **Q: Do these guardrails slow teams down?** **A:** Tight policy can add short-term friction; mitigate it by defining a small baseline policy bundle (roughly 10-15 rules), enforcing it in non-production first, and standardizing namespace templates (RBAC, quotas, network policies) so new teams start compliant rather than retrofitting.
- **Q: Does a private cluster eliminate operational complexity?** **A:** No. It removes public API exposure but adds its own complexity: jump hosts or VNet-connected runners, private DNS, and a deliberate CI/CD network path, all of which must be designed and tested.

## 6. Multi-region AKS

- The common pattern is **one AKS cluster per Region**, not a single cluster stretched across Regions, fronted by global traffic management (Azure Front Door for HTTP/HTTPS, or Traffic Manager for DNS-based routing of non-HTTP or simpler patterns).
- Decide per data store whether it is active/active or active/passive, and match replication/consistency design to that choice; avoid unplanned multi-writer "split-brain" scenarios.
- Use hub-spoke VNets per Region connected via global connectivity (Virtual WAN or VNet peering as appropriate), with consistent private DNS/private endpoints and workload identities in every Region.
- Keep clusters converged through GitOps/CI: same baseline policies, add-ons, and versions, with a defined, limited version-skew policy during rollouts.
- Define explicitly what fails over: stateless services are straightforward; stateful services and background jobs need idempotency and leader-election design, not just infrastructure replication. Test region-evacuation runbooks and chaos scenarios (kill region ingress, simulate database lag) regularly, not only on paper.
- **Q: Does deploying AKS in two Regions make the application active-active?** **A:** Not by itself. Active-active requires every tier, including the database, to have a defined write-ownership and conflict-resolution model; two independently healthy clusters do not make a single-writer database active-active.

## 7. Durable Functions patterns

Durable Functions add orchestration, state, and replay on top of the Azure Functions runtime.

| Building block | Role |
|---|---|
| Orchestrator function | Coordinates steps; must be deterministic |
| Activity function | Performs the actual work and side effects |
| Entity | Stateful actor with keyed state and operations |
| Durable timer | Durable sleep/backoff without holding compute resources |

### Common patterns

- **Function chaining:** Step1 -> Step2 -> Step3 with durable state carried between steps; fits multi-step workflows such as ETL or onboarding.
- **Fan-out/fan-in:** run many activities in parallel, then aggregate results; fits batch processing or parallel external calls.
- **Async HTTP API:** return an immediate accepted response plus a status endpoint, and continue work in the background, avoiding request timeouts for long-running work.
- **Human interaction:** pause the workflow waiting for an external event such as an approval.
- **Saga/compensation:** run steps with explicit compensating steps on failure, for a distributed transaction that cannot be atomic.
- **Monitor:** poll periodically until a condition is met using durable timers rather than a tight loop.

### Guardrails

- Orchestrator code must be deterministic: no direct randomness, no reading the current time directly, and no direct network calls inside the orchestrator; side effects belong in activity functions.
- Activities can be retried, so they must be idempotent; a retried activity should not re-apply its effect.
- Control replay-driven logging noise, and size host concurrency/partitioning settings for the expected throughput.
- **Q: Why must the orchestrator avoid direct I/O and randomness?** **A:** The orchestrator's history is replayed to reconstruct state after a restart; non-deterministic code would produce a different sequence of decisions on replay than it did originally, corrupting the workflow. Side effects and non-deterministic calls belong in activity functions, which are not replayed the same way.

## 8. Azure Functions hosting plans in depth

| Plan | Scale model | Default timeout | VNet integration | Fits |
|---|---|---|---|---|
| Consumption | Event-driven, scale to zero | 5 minutes default, 10 minutes max | Not supported | Spiky, cost-sensitive workloads tolerant of cold starts |
| Flex Consumption | Event-driven, fast scale-out, scale to zero | 30 minutes default, effectively unbounded with `functionTimeout` set explicitly | Supported | Modern default serverless choice needing private networking without Premium's always-on cost |
| Premium | Event-driven plus optional always-ready instances | 30 minutes default, effectively unbounded | Supported | Needs no cold start, VNet integration, or longer-running executions |
| Dedicated (App Service plan) | Manual/autoscale on a reserved plan | 30 minutes default, effectively unbounded | Supported | Already running an App Service plan; predictable, non-spiky load |
| Container Apps hosting | Scale rules via KEDA, scale to zero | Effectively unbounded | Supported | Needs a custom container/runtime Functions doesn't natively support |

- "Unbounded" execution is not absolute: the platform can still recycle a worker after roughly 60 minutes of idle time, during a scale-in grace period, or during a platform upgrade (around a 10-minute grace window). Do not design a single invocation to run for many hours unattended.
- Flex Consumption lets you pick a per-app instance memory size (roughly 512 MB, 2,048 MB, or 4,096 MB), each with a fixed vCPU allocation; smaller instances fit high-fan-out/low-cost-per-invocation workloads, larger instances fit CPU/memory-intensive functions. A regional quota caps total memory across all Flex apps in a subscription/region.
- **Q: Why would a team move from Consumption straight to Flex Consumption instead of Premium?** **A:** Flex Consumption adds private networking and fast, near-unbounded scale-out while keeping consumption-style billing (pay for what you use); Premium additionally offers always-ready pre-warmed instances to eliminate cold starts entirely, at the cost of a standing minimum charge. Choose Premium specifically when cold start latency itself is unacceptable.
- **Q: Does a 30-minute default timeout mean a function can never run longer?** **A:** On Flex Consumption, Premium, Dedicated, and Container Apps hosting, `functionTimeout` can be configured effectively unbounded; Consumption plan is hard-capped at 10 minutes regardless of configuration. Pick the hosting plan based on the workload's real duration, not just its trigger type.

## 9. Azure Container Apps scaling and revisions

- Container Apps scaling is built on **KEDA**: scale rules can trigger on HTTP concurrency, queue length (Service Bus, Storage Queue, Event Hubs), CPU/memory, or a custom metric, including scaling to zero when `minReplicas` is 0.
- Default replica range is 0-10 per revision; both bounds are configurable up to a maximum of 1,000 replicas per revision. If ingress is disabled and no scale rule or `minReplicas` is set, the app scales to zero with no external trigger to wake it back up.
- **Single revision mode** cuts over traffic entirely to the new revision once it is ready (the old revision keeps serving until then, avoiding a hard gap, but there is no gradual traffic shift). **Multiple revision mode** allows explicit weighted traffic splitting across active revisions for canary/blue-green rollouts.
- **Q: If `minReplicas` is 0 and ingress is enabled, does the app actually go fully cold?** **A:** Yes for compute, but an incoming HTTP request to the ingress endpoint triggers the platform to scale up from zero; the first request pays a cold-start penalty while a replica starts. Pure background/queue-triggered apps with ingress disabled need an explicit scale rule or nonzero `minReplicas`, or they cannot restart themselves at all.

## 10. Hard Azure compute gotchas

### AKS
- A node pool's VM SKU, OS type, and network plugin cannot be changed after creation; add a new node pool and migrate workloads instead of trying to mutate one in place.
- The Cluster Autoscaler only reacts to pods that are unschedulable due to resource pressure; a pod stuck in `Pending` for a non-resource reason (taint mismatch, affinity rule, missing PVC) never triggers a scale-up.
- Upgrading the control plane does not upgrade node images; both need to be upgraded, and a large version skew between the two is unsupported.
- A single AKS cluster has a maximum of 5,000 nodes across all node pools (with Virtual Machine Scale Sets and a Standard Load Balancer) and 100 node pools; the maximum pods-per-node is 250 regardless of CNI model, but the **default** differs sharply by deployment path — the Azure portal defaults a new cluster to only 30 pods per node, while the CLI/ARM-template default is 110. A cluster quietly deployed through the portal can hit pod density limits far earlier than a team expects if they only tested with CLI defaults.

### Functions and Container Apps
- Environment variables and app settings are visible to anyone with read access on the resource; secrets belong in Key Vault references, not plain app settings.
- A Consumption-plan function cannot be VNet-integrated at all; teams that discover a private-networking requirement after building on Consumption must re-platform to Flex Consumption, Premium, or Dedicated.
- Container Apps with `minReplicas: 0` and ingress disabled, and no scale rule, has no way to wake itself up; this is a common "the job silently stopped running" root cause after a config change removed the only trigger.

### VMs and Scale Sets
- A Spot VM/Scale Set instance is evicted whenever Azure needs the capacity back, with a **minimum of 30 seconds** advance notice delivered via the Scheduled Events endpoint (far shorter than some other clouds' multi-minute Spot warnings); code must poll for and react to this signal as a first-class event, not an edge case.
- Resizing a VM (changing SKU) requires a stop/start and can fail if the target SKU is unavailable in the VM's current hardware cluster, occasionally forcing a region/zone move.

## 11. Staff-level interview sound bites

- "AKS is Kubernetes operations as a managed control plane; the real decision is whether the team needs Kubernetes's extensibility, not whether Azure can run containers for them."
- "A private AKS API endpoint solves exposure, not operations: you still need a deliberate network path for CI/CD and break-glass access."
- "Cluster Autoscaler and HPA react to different signals on different timescales; do not expect a CPU spike to directly produce new nodes."
- "Flex Consumption is the modern default for new serverless Functions workloads; reach for Premium specifically when cold starts themselves are the unacceptable cost, not just when VNet integration is needed."
- "Container Apps scaling is KEDA under the hood — if you can describe the trigger as 'scale on X metric from Y source,' it's almost certainly a KEDA scaler."

## 12. Quick reference: compute limits

| Limit | Value |
|---|---|
| AKS nodes per cluster (VMSS + Standard LB) | 5,000 across all node pools |
| AKS node pools per cluster | 100 |
| AKS pods per node maximum | 250 (same ceiling regardless of CNI model) |
| AKS pods per node default | Portal: 30, CLI/ARM template: 110 |
| Functions Consumption timeout | 5 min default, 10 min max |
| Functions Flex/Premium/Dedicated timeout | 30 min default, effectively unbounded |
| Container Apps replicas per revision | 0-10 default, up to 1,000 configurable |
| Flex Consumption instance memory options | 512 MB / 2,048 MB / 4,096 MB |

Treat these as interview-grade approximations; verify exact current values in Microsoft Learn service-limits documentation before quoting them in a production design.
