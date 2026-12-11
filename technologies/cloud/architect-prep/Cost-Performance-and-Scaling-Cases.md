# Cost, Performance, and Scaling: Architecture Cases

## 1. AWS cost optimization

1. **Attribute:** Cost Explorer, cost and usage reports, Cost Optimization Hub, Compute Optimizer, accounts, tags, owners, and shared-cost allocation.
2. **Baseline:** spend by service and cost driver; dollars per request, transaction, tenant, or GB alongside traffic and SLOs.
3. **Remove waste:** investigate idle compute, volumes, snapshots, load balancers, caches, and network resources; low usage alone is not proof of no dependency.
4. **Right-size:** inspect CPU, memory, network, IOPS, connections, and peak behavior; retain zone-failure and growth headroom. Consider Graviton for workloads that tolerate ARM after validating runtime/dependency compatibility.
5. **Match demand:** autoscale with relevant demand signals; use schedules for predictable load and Spot only for interruption-tolerant work.
6. **Price the stable baseline:** consider Savings Plans or Reserved Instances after rightsizing; compare coverage, term, utilization, and restrictions.
7. **Validate:** canary, compare cost and latency/error metrics, monitor, document owner, and retain a tested rollback.

- **Storage and delivery:** select S3 Standard for frequently accessed data; evaluate Intelligent-Tiering for uncertain access and lifecycle transitions to archive classes for colder data. Compare monitoring/minimum-duration and retrieval costs, access latency, and restore requirements. CloudFront can reduce repeated origin requests when caching and invalidation match the workload.
- **Network:** use S3/DynamoDB gateway endpoints or appropriate interface endpoints where they fit; compare NAT processing saved against endpoint, transfer, and operational charges. Preserve required egress and test authorization and DNS.

**Avoid:** fixed savings promises, choosing an instance from user count alone, committing before rightsizing, or optimizing spend while breaking reliability.

- **Reported case (attributed, not a forecast):** a startup's bill fell from roughly $12K/month to about $3.5K/month at the same ~500-user load — a combination of right-sizing (dropping an oversized instance class to one that actually matched load), adding a cache in front of the database plus a CDN for static assets, scaling workers down during off-peak hours instead of running peak capacity around the clock, and moving the stable baseline onto a committed-use discount. Treat the ~70% figure as one attributed outcome of several combined changes, not a number you can promise before measuring the actual workload.
- **Q: How would you cut 30% from spend?** **A:** Request a cost/traffic baseline, rank the largest drivers, and propose staged actions with measured savings and SLO gates. Do not promise a percentage before investigation.
- **Q: Can offboarding an owner justify deleting their EC2 resources?** **A:** Revoke access promptly, but establish workload ownership and dependencies separately. Quarantine/stop confirmed unused resources with a recovery plan; do not delete live services merely because an employee left.

## 2. Azure cost control

**Layer 1: visibility**

- Standardize tags/labels (owner, environment, application, cost center) so you can actually attribute spend, not just total it up.
- Build cost dashboards by subscription/management group, cluster/namespace, and service/team.
- Track unit economics — cost per request, per customer, or per transaction — alongside traffic and SLOs, not spend on its own.

**Layer 2: control (stop waste before it happens)**

- Budgets, alerts, and anomaly detection on spend.
- Azure Policy can enforce supported configurations and restrict SKUs; Kubernetes quotas still need explicit manifests. Use reviewed automation to find and delete orphaned disks/IPs — Policy is not a general-purpose cleanup engine for idle resources.
- A budget sends a notification or triggers automation you've configured; it is not a hard spending cap on its own.
- Schedule dev/test resources to shut down automatically outside working hours.
- Only commit to Reserved Instances/Savings Plans after right-sizing, and only where demand is stable enough to justify locking yourself in.

**Layer 3: optimization (keep tuning over time)**

- Right-size nodes/pods and improve how tightly workloads pack onto nodes.
- Use Spot for workloads that can tolerate being interrupted.
- Tier and tune storage retention.
- Cut data transfer with caching, colocation, and compression.
- Make architectural changes (queueing, caching, async processing) that lower the actual peak capacity you need, instead of only buying more capacity to cover the peak.

- **Q: Once you've found waste, is cutting it always safe?** **A:** No. Cutting too aggressively can hurt reliability and developer speed. Check the latency/error/availability impact of a cost change before and after, the same way you'd validate a performance change.
- **Q: Are Reserved Instances/Savings Plans a safe first move?** **A:** Only once you've already right-sized and demand looks stable. Committing before right-sizing locks in whatever waste is already there; committing for uncertain or spiky demand risks paying for capacity you never use.

## 3. Performance bottleneck diagnosis

1. Define throughput, concurrency, p95/p99 latency, error rate, and availability targets.
2. Trace the request: client -> edge -> load balancer -> app -> cache -> database -> dependencies.
3. Measure saturation: queue age/depth, CPU/memory, connection pools, locks, IOPS, network, cache hit rate, and replica lag.
4. Choose changes based on measured bottlenecks: query/index tuning, connection pooling, appropriate caching, capacity/replicas, or partitioning and sharding.
5. Load test steady traffic, burst, slow dependencies, and failure recovery; compare before/after metrics and cost.

**Cache trade-off:** lower latency and database load versus invalidation, stale reads, stampedes, and operational cost. **Backpressure:** use bounded concurrency, timeouts, rate limits, retries with jitter, and load shedding.

- **Q: Why can higher concurrency reduce throughput?** **A:** Saturated connections, I/O, locks, or provider quotas increase latency and retries. Find sustainable concurrency through load tests and bound it at the bottleneck.
- **Q: Why can adding application replicas fail to improve latency?** **A:** A shared database, cache, or rate-limited external API may already be saturated. More replicas can increase contention; measure the limiting dependency first.
- **Q: How do you prove a change is safe?** **A:** Use a representative canary, cost/user-impact metrics, dependency and failure tests, explicit rollback triggers, and a recovery check—not a lower bill alone.

## 4. Scaling patterns

| Layer | Mechanism |
|---|---|
| Application | Thread pools, connection pools, async workers |
| Kubernetes pod | HPA (scales pod replicas on a metric), VPA (adjusts requests/limits; use cautiously in production) |
| Kubernetes node | Cluster Autoscaler (reacts to pods it can't schedule due to resource limits, not directly to a CPU percentage) |
| Container Apps | KEDA-based scale rules (HTTP concurrency, queue length, custom metrics), including scale to zero |
| Infrastructure | VM Scale Sets, serverless concurrency autoscale (Functions) |

**Common architectural scaling patterns**

- **Stateless services plus externalized state:** the basic thing that makes fast, safe horizontal scaling possible at all.
- **Queue-based load leveling:** a queue between producers and consumers absorbs bursts, so consumers scale to a sustainable rate instead of the raw, spiky arrival rate.
- **Sharding/partitioning:** split data or work by key so a database or cache can scale past what a single node can hold.
- **Caching:** cuts database load and latency, but needs an explicit plan for invalidation and staleness.
- **Rate limiting and backpressure:** cap concurrency and reject or delay excess load before it cascades into a dependency failure.
- **Bulkhead isolation:** give critical and non-critical work separate resource pools so one can't starve the other.
- **Circuit breakers and timeouts:** fail fast when a dependency degrades instead of piling up unbounded work behind it.

- **Q: Does Kubernetes Cluster Autoscaler react to CPU utilization directly?** **A:** No. It mainly reacts to pods that can't be scheduled because a node doesn't have enough resources. HPA (which can use CPU/memory or custom metrics) controls how many pod replicas exist, and that in turn can create the unschedulable pods that trigger the Cluster Autoscaler. The two react to different signals, with different delays.
- **Q: Vertical or horizontal scaling by default?** **A:** Prefer horizontal scaling for cloud-native, stateless workloads — it's more resilient and usually doesn't need a restart. Vertical scaling (a bigger VM/node) is simpler but has a ceiling and often needs a restart; it fits workloads that can't easily be split across machines.
- **Q: What goes wrong with scaling triggers that are too twitchy?** **A:** Rapid scale-out/scale-in cycles waste money and can destabilize a cluster if pod requests/limits aren't set right. Base scaling targets on latency and error rate, with sensible cooldown/stabilization windows — not on a raw, noisy metric.

## 5. Network cost and performance

- Cutting unnecessary network hops — fewer proxy layers, sensible region/zone placement, reusing connections, compression — usually has a bigger effect on latency and cost than compute tuning alone, especially for chatty service-to-service calls.
- Cross-region data transfer (cross-subscription event routing, geo-redundant storage replication) is billed and adds latency. Keep latency-sensitive, synchronous calls inside one region, and save cross-region calls for asynchronous or infrequent traffic.
- Private Endpoints and your NAT/Firewall design affect both cost and failure isolation. Standard NAT Gateway is zonal; StandardV2 is zone-redundant. Size the whole regional egress path instead of just worrying that a shared NAT is a single point of failure.
- **Q: Is a Private Endpoint always worth its extra cost over a public endpoint with IP restrictions?** **A:** Weigh the Private Endpoint's cost and operational overhead (DNS, per-resource setup) against the real risk and traffic volume. For low-value internal traffic a simpler network control may be enough; data-exfiltration-sensitive traffic usually justifies the Private Endpoint.

## 6. Cross-cloud data-movement economics

When a design spans more than one cloud, or replicates data across clouds:

- **Operational model:** one control plane across clouds vs. separate per-cloud managed services is itself a cost and complexity trade-off, not only a technical one.
- **Egress costs:** replicating data across cloud boundaries can become one of your biggest line items — model it explicitly before committing to a cross-cloud replication design.
- **Latency:** cross-cloud synchronous writes are rarely a good idea. Treat cross-cloud replication as asynchronous by default.
- **Compliance:** data residency and audit requirements can force you into a single system-of-record region or cloud, regardless of any other preference.
- A reasonable default: keep one primary system of record (strongly consistent where you need it), replicate asynchronously to other clouds/regions for read locality or DR, and keep analytics in a separate warehouse/lake fed by streaming or batch — not by querying the operational store directly.
- **Q: Why avoid synchronous cross-cloud writes?** **A:** Cross-cloud network paths are meaningfully slower and less predictable than paths within one cloud. A synchronous write that waits on a cross-cloud acknowledgment turns an occasional network hiccup into a widespread latency or availability problem for every write.

## 7. AWS archive and event fan-out

- **Reported scenario:** a Levels.fyi case study describes historical S3 data, an archive migration, and a concern about downstream SQS consumers. Its headline reports a 15% AWS cost reduction; treat that as an attributed case-study claim, not a general forecast.
- **Decision:** inventory object access, retrieval latency, retention, storage-class transition/request charges, and all event consumers before migration.
- **Correctness:** S3 notifications are based on configured event types; a lifecycle transition, object copy, and object creation do not all generate the same events. Inspect the actual configuration and test the planned operation.
- **Safe change:** estimate event volume, canary a representative prefix, control or throttle consumers if appropriate, preserve unrelated events, and reconcile anything missed during any pause.
- **Prove:** compare complete storage, retrieval, transition, queue, and processing costs; verify application SLOs.
- **Q: Should you pause all S3 listeners during archival?** **A:** Not by default. Identify the actual configured events and operation, canary the change, and throttle only affected consumers where necessary. If events are paused, reconcile missed work before declaring success.

## 8. Unused-looking cache

- **Investigate:** identify the owner and search IaC, application configuration, client activity, connection counts, metrics, and scheduled jobs. Connect directly to the cache and check `DBSIZE`, `INFO` (notably `connected_clients` and `total_commands_processed`), and the active client list before concluding it is idle — a quiet-looking metric dashboard can still hide an active backup/replication job.
- **Watch for:** backups, infrequent workloads, disaster-recovery dependencies, and traffic that only occurs at month-end. Correlate CPU and byte I/O spikes against scheduled backup/snapshot windows before assuming the activity is unexplained; a cache that only "does something" during its own backup window is not idle, it is working as designed.
- **Change:** take and verify an appropriate backup; stage decommissioning, monitor dependent services, and keep an actionable restore plan.
- **Sound bite:** “Low CPU is a signal to investigate, not permission to delete.”
- **Q: How do you distinguish an orphan cache from an infrequent dependency?** **A:** Correlate owner/configuration searches, clients, command activity, backups, and scheduled jobs over representative periods. Verify backup/restoration and stage removal with dependent-service monitoring.

## 9. EKS node efficiency

- **Problem:** inflated pod requests reduce schedulable capacity even when actual usage is low; every additional node also runs system agents and consumes IP capacity.
- **Action:** measure CPU/memory distributions and startup spikes; adjust requests safely, review HPA targets, and test autoscaler and disruption behavior.
- **Trade-off:** larger nodes improve packing and reduce per-node overhead, but concentrate more workloads per failure. Small nodes can improve failure granularity but add overhead.
- **Network:** pod density depends on instance ENI/IP limits, kubelet `maxPods`, CNI configuration, available subnet IPs, and resource requests.
- **Correction:** IPv4 VPC CNI prefix delegation must be enabled/configured where applicable; it is not universally on by default. IPv6 prefix mode differs. Check contiguous subnet space and actual node limits rather than quoting a universal pod count.
- **Prove:** allocatable versus requested resources, node count, pending pods, throttling, OOMs, availability, and cost per workload.
- **Q: Why are pods pending despite low CPU?** **A:** Scheduling uses resource requests and placement constraints, not just actual usage. Check allocatable resources, requests, affinity/taints, IP/ENI limits, `maxPods`, quotas, and autoscaler events.
- **Q: Does Cluster Autoscaler add nodes when CPU crosses a threshold?** **A:** No. It primarily reacts to unschedulable pods under scheduling/resource constraints. HPA utilization targets and node-capacity scaling are separate mechanisms.
- **Q: Requests were set high "to be safe" years ago and never revisited—why does that quietly cost money?** **A:** Cluster Autoscaler sizes nodes to fit requested capacity, not observed usage, so an inflated request reserves room on every node whether or not the pod ever consumes it. Right-size the request (not just the limit) from measured usage distributions, and let brief startup spikes burst within the limit rather than shaping the request around them.

## 10. Lambda retry cost incident

- **Problem:** production inputs exceed tested size; repeated timeouts drive compute, queue, logging, and downstream costs.
- **Contain:** cap concurrency, alarm on age/failures/cost, bound retries, and route poison messages to a DLQ. Protect valid queued work.
- **Fix:** test representative maximum inputs; chunk or use a better-suited long-running service when processing exceeds Lambda's limits.
- **Validate:** timeout and SQS visibility settings, partial batch failure behavior, idempotency, log retention, and replay runbook. A DLQ or shorter timeout alone does not solve an oversized job.
- **Q: Would a shorter timeout and DLQ fix this incident?** **A:** They limit damage, but the job still needs a viable execution model. Validate maximum inputs, choose bounded chunks or long-running compute, and reconcile/replay failed work safely.
- **Q: Why is a job that times out near the function's maximum duration disproportionately expensive?** **A:** It is billed for the full configured timeout at whatever memory (and proportional CPU) tier is set, every attempt; a bounded retry count on a function already at its highest viable memory multiplies that worst-case cost by the retry count, and each failed attempt can also emit a full set of verbose logs, adding ingestion cost on top. Testing only with small sample inputs hides this failure mode until production sends the larger, realistic ones.

## 11. AWS NAT traffic cost

- **Problem:** a private-subnet service reaches public S3/DynamoDB endpoints or external APIs through a NAT gateway, incurring hourly and per-GB processing charges and potentially cross-AZ transfer charges. Normal VPC-local peer traffic does not automatically traverse NAT; inspect actual destinations and routes.
- **Investigate:** break down NAT data-processing cost by source service/subnet, identify which destinations are actually AWS services reachable via a private endpoint, and separate same-AZ from cross-AZ flows.
- **Fix:** add a gateway endpoint for S3/DynamoDB traffic (no NAT processing charge) and interface endpoints for other AWS APIs where justified; keep chatty same-AZ services routed within the AZ rather than through a shared NAT in a different zone.
- **Trade-off:** interface endpoints have their own hourly/processing cost per AZ; compare that against the NAT processing and cross-AZ charges for the actual traffic volume before switching everything over.
- **Prove:** before/after NAT data-processing cost, endpoint cost, and that private connectivity and DNS resolution still work for every consumer after the change.
- **Q: Does adding a NAT gateway per AZ fix this?** **A:** It fixes a different problem (an AZ losing egress if the single NAT's AZ fails); it does not reduce the per-GB processing charge or replace a private endpoint for AWS-service traffic.
- **Q: Is a VPC endpoint always the cheaper choice?** **A:** No. Compare its own hourly/processing cost against the NAT and cross-AZ charges for the actual traffic volume; low-volume traffic to a service may not justify an interface endpoint.

## 12. AWS orphaned volumes and snapshots

- **Problem:** terminating an EC2 instance only deletes the volumes flagged for deletion; an additional (non-root) volume attached via the console defaults to being preserved, not deleted, and keeps billing as a standalone, unattached volume. Snapshots taken before cleanup are not deleted automatically and accumulate incremental storage cost indefinitely without a retention policy.
- **Investigate:** search for unattached (`available`-state) volumes and snapshots with no corresponding live volume/instance; check tags/owner metadata and the account's actual deletion workflow for past migrations, not just the current one.
- **Fix:** confirm each candidate has no dependency (DR copy, compliance hold, pending restore) before deleting; automate a lifecycle policy for future snapshots so cleanup does not rely on someone remembering.
- **Prevent:** set `DeleteOnTermination` deliberately for every attached volume at launch, and tag volumes/snapshots with an owner and purpose so an orphan is traceable instead of ambiguous.
- **Prove:** confirmed-unattached inventory, dependency check results, and the before/after storage cost for volumes and snapshots.
- **Q: Does terminating an instance always delete its data?** **A:** Not necessarily. The root volume is commonly deleted by default, but additional attached volumes can default to being preserved; an instance can be gone while its data volumes keep running up a bill, unattached, until someone finds and deletes them.
- **Q: Is an old snapshot free because the source volume still exists?** **A:** No. Each snapshot is its own billed, incremental object; keeping snapshots indefinitely accumulates storage cost independent of whether the source volume is still in use.

## 13. AWS log-ingestion cost

- **Problem:** a service left verbose/debug-level logging on in production, and its log groups were created with the default retention, which keeps log data indefinitely; ingestion volume and accumulated storage both grow unbounded.
- **Investigate:** break down CloudWatch Logs cost by log group to find the largest ingesters, check each group's configured retention, and sample the actual log content for volume drivers (per-request debug lines, repeated stack traces, verbose SDK/framework logging).
- **Fix:** set an explicit retention policy sized to the real operational/compliance need (not "forever") on every log group, reduce log level and remove per-request debug logging in production, and sample or aggregate high-volume log lines instead of emitting one per event.
- **Trade-off:** shorter retention reduces storage cost but also reduces the lookback window for incident investigation; pick retention per log group based on how long that log is actually useful, and export to cheaper storage first if longer retention is genuinely required.
- **Prove:** before/after ingestion volume and storage cost per log group, and that incident investigation still has enough lookback window after retention is tightened.
- **Q: Will deleting old logs today stop the bill from growing?** **A:** It reduces stored-data cost but not ingestion cost; the volume of new logs being written is usually the larger, ongoing driver and needs the logging level/volume fixed at the source.
- **Q: Is "Never Expire" a safe default to leave alone?** **A:** Treat it as a cost and governance gap, not a default to ignore. Set retention deliberately per log group instead of relying on the account-wide default.

## 14. DynamoDB hot-key capacity

- **Problem:** one item (or a small item collection) receives disproportionate traffic and throttles; the team responds by multiplying the table's provisioned or on-demand capacity, but the same key keeps throttling because the constraint was never aggregate table capacity.
- **Investigate:** check whether throttling is reported against the whole table or a specific key range/partition, and whether a single item collection is actually the hot spot rather than traffic being broadly distributed.
- **Correctness:** a partition's replication group has a fixed per-partition throughput ceiling regardless of how much capacity the table has overall; adaptive capacity can redistribute or split a hot item collection, but it cannot divide a single, truly hot item further.
- **Fix:** redesign the key (write-sharded suffix with read-side fan-in, or a different access pattern) for the specific hot key, add caching for the repeated reads, and only then size capacity to the corrected traffic shape.
- **Prove:** per-key/partition throttling metrics before and after the key-design change, confirmation that overall table capacity was not the actual bottleneck, and cost comparison between the capacity increase and the fix.
- **Q: Why didn't 10x-ing the table's capacity fix the throttling?** **A:** The table-wide capacity was never the limiting resource. A single partition's replication group has its own fixed throughput ceiling, and adaptive capacity can redistribute load or split a hot item collection but cannot divide one truly hot item further; table-wide provisioning does not raise that per-item ceiling.
- **Q: Would switching the whole table to on-demand solve it?** **A:** Not for a single intrinsically hot key. On-demand changes how capacity is billed and managed, not the per-partition/per-key ceiling; the access pattern still needs to change.

## 15. Azure reservation mismatch

- **Problem:** a platform team buys a 3-year Reserved VM Instance commitment for the node SKU an AKS cluster uses, then migrates the cluster's user node pools to a different, cheaper SKU six months later for better price/performance. The reservation now covers a SKU the cluster no longer runs, and the team ends up paying for both the unused reservation and the new on-demand node pool.
- **Investigate:** check reservation utilization reports, and confirm whether the reservation is scoped to one specific VM size/region (less flexible) or uses instance-size flexibility within a VM series (more flexible — it applies automatically to compatible sizes in the same series).
- **Change:** prefer Savings Plans (committing to an hourly spend, flexible across VM families/regions) over a size-specific Reserved Instance for workloads expected to change shape during the commitment. Reserve specific-SKU Reserved Instances only for genuinely stable, long-lived workloads, like a system node pool.
- **Trade-off:** Savings Plans typically give a slightly smaller discount than a size-locked Reserved Instance on the exact same SKU — you trade some discount depth for flexibility. The right choice depends on how confident you are the SKU won't change for the whole commitment term.
- **Validate:** review reservation/savings-plan utilization every month, not only at purchase time. Treat sustained low utilization as a signal to right-size the commitment, not only the workload.
- **Q: Does instance-size flexibility fully solve this problem?** **A:** Only within the same VM series — for example, different sizes within the same Dv5 family. Moving to an entirely different series or a different region for cost/performance reasons still strands the reservation. Savings Plans are the more flexible tool when you expect that kind of change.

## 16. Azure stopped versus deallocated VM

- **Problem:** a team "shuts down" a VM for the night by running `shutdown` inside the guest OS, or stops it from a tool that doesn't fully deallocate it, and is surprised the next month's bill shows no savings — the VM kept billing for compute the entire time it was "off."
- **Root cause:** Azure only stops billing compute when a VM is in the **Stopped (deallocated)** state, which releases the underlying hardware allocation. A VM that's merely stopped from inside the guest OS, or stopped through some paths, can stay in a **Stopped** (not deallocated) state — still holding its hardware allocation and still billing for compute, even though nothing is running inside it.
- **Fix:** stop VMs through the Azure CLI/portal/API action that explicitly deallocates them, and verify the VM's power state actually shows `deallocated`, not just `stopped`. Automate scheduled shutdowns with a mechanism that calls the deallocate action directly, rather than trusting an in-guest shutdown script.
- **Trade-off:** a deallocated VM releases its dynamic private IP (unless it's a static one) and loses any temporary disk contents; plan for that in automation that relies on scheduled start/stop.
- **Prove:** check the VM's actual power state after every scheduled "stop," and compare compute cost before and after automating deallocation — storage (the OS/data disks) keeps billing either way, so the savings only show up in the compute line.
- **Q: If storage still bills while a VM is deallocated, is stopping it even worth doing?** **A:** Yes for compute-heavy VM sizes, since compute is usually the larger share of the bill. For dev/test environments running on-and-off, scheduled deallocation is still one of the simplest, highest-leverage cost actions — just don't expect it to zero out the bill, since attached disks keep costing money.

## 17. Disk-processing fleet: capacity and cost

- **Problem:** a scanning or backup workload attaches disks to worker machines. Oversized workers waste money, but too many parallel attachments or reads can exhaust provider limits and hurt completion time.
- **Investigate:** measure disks per job, attach latency/errors, queue age, active workers, disk IOPS/throughput, host bandwidth, completion time, and cost per disk/job. Check machine-specific attachment limits, including boot disks and any shared attachment slots.
- **Decision:** select the smallest machine type that satisfies attachment capacity, compute, memory, and aggregate I/O needs. Use bounded, adaptive concurrency: increase gradually while throughput and latency are healthy; reduce on throttling, failures, or saturation. Apply provider quotas and a hard worker/attachment ceiling.
- **Failure:** too much concurrency can cause attachment-limit errors, API throttling, disk contention, and costly retries; too little leaves workers idle. Bound retries with jitter and a deadline; ensure cleanup detaches temporary disks and removes only explicitly owned resources after validation.
- **Azure snapshot workflow:** evaluate whether a separate snapshot-copy step is actually required. Remove it only when the supported source-to-disk path meets location, subscription, access, encryption, consistency, and recovery requirements. A snapshot or a restored disk may have background-copy/readiness constraints; wait for the applicable supported state.
- **Prove:** compare cost per completed scan, throughput, queue age, p95 completion time, throttles, orphaned resources, and result correctness under normal and peak load. Test cancellation, partial failure, cleanup, and restore before production rollout.
- **Q: Does a smaller machine always reduce total job cost?** **A:** No. Longer runtime, I/O bottlenecks, extra workers, or retries may cost more. Compare total cost per successful job while meeting its SLO.
- **Q: Can every snapshot copy be removed?** **A:** No. A copy may be needed for cross-region recovery, isolation, sharing, or compliance; preserve it unless the alternative is supported and tested against those requirements.
