# Scalability Design and Capacity Planning: Architecture Cases

## 1. Capacity math before design

- **Little's Law:** average concurrency = arrival rate × average time in system (L = λ × W). Use it to size thread pools, connection pools, and worker counts from a target throughput and measured latency, instead of guessing a round number.
- **Back-of-envelope sizing for interviews:** derive request rate from active users × actions per user per day, divide by seconds per day, then multiply by a peak-to-average ratio (commonly 2-10x depending on traffic shape). Derive storage from record size × record count × replication/retention factor. State assumptions out loud; the method matters more than the exact number.
- **Size for P99 load plus a failure domain, not for average load.** Capacity must survive the peak window and the loss of at least one zone/AZ simultaneously, or a "normal" spike becomes an outage.
- Sanity-check estimates against real service ceilings: a DynamoDB partition's practical throughput, a Kubernetes node's IP/ENI limit, an RDS/Aurora max-connections setting, a Lambda account concurrency limit. A design that is correct on paper can still be wrong against a specific service's hard limit.
- **Q: Why does average latency mislead capacity planning?** **A:** Concurrency is driven by the full latency distribution, not the mean. A long tail (P99) holds connections/threads open longer than the average suggests, so sizing from the mean under-provisions for real traffic.

## 2. Observe before you optimize

- **Define the numeric target before touching anything:** vague "make it faster" isn't testable. A real target looks like "P95 < 200 ms, P99 < 500 ms, 20K RPS, availability >= 99.95%" — specific enough to measure against and to know when you're done.
- **Trace the full request path end-to-end** (client -> CDN/edge -> load balancer -> app -> cache -> database -> downstream dependencies) and measure latency contributed by each hop, not just the total. Distributed tracing, load-balancer/ingress metrics, and database-side performance insight tools (query/wait-event views) each cover a different segment of that path.
- **Find the single largest, measured constraint and fix that one first.** Applying every scaling best practice at once wastes effort on constraints that were never actually present, and makes it impossible to tell which change produced the improvement.
- **Q: Why measure instead of reasoning about where the bottleneck "should" be?** **A:** Intuition over-indexes on compute/CPU, but the real constraint is often a saturated connection pool, lock contention, a slow downstream call, or an I/O wait that a CPU graph won't show. Per-hop tracing reveals which one it actually is.

## 3. Vertical versus horizontal scaling and workload-matched compute

- **Vertical scaling** (a bigger instance/node) is the simplest change and needs no architectural rework, but it has a hard ceiling and concentrates more traffic and blast radius behind a single machine.
- **Horizontal scaling** (more instances/replicas) is the default preference for stateless, cloud-native services: capacity can be added without a restart, and losing one replica doesn't threaten the whole service — but it depends on the statelessness design in §4 to actually work safely.
- Typical shape: edge/load balancer in front of an autoscaled fleet of app instances or containers, backed by shared, independently-scaled data and cache tiers.
- **Match the compute family to the actual constraint, not habit:** general-purpose for balanced workloads, compute-optimized for CPU-bound work, memory-optimized for in-memory/caching-heavy workloads, GPU-accelerated instances for ML/transcoding, and ARM-based instances for better price-performance on compatible workloads.
- **Q: Vertical or horizontal by default?** **A:** Horizontal, for anything that can be made stateless — it scales further and fails more gracefully. Vertical scaling is reasonable only where splitting isn't yet practical (a single-writer primary database, for example); treat it as buying time, not as a permanent fix for a growing constraint.

## 4. Statelessness as the foundation for horizontal scale

- Keep the application tier free of local state that must survive a request: externalize sessions to a cache or token (signed JWT or opaque reference), store uploaded files in object storage, and keep only short-lived, in-request data in process memory.
- **Sticky sessions are a scaling anti-pattern for new designs:** they re-create a single point of failure per user and prevent even load distribution during scale-in or a bad-instance replacement. Only accept them for a legacy workload that cannot be refactored in the review window.
- Make write operations idempotent (idempotency keys, conditional writes, upserts) so that horizontal scaling's inevitable retries and duplicate deliveries do not corrupt state.
- **Q: Why does statelessness matter more for scaling than for availability?** **A:** A stateless replica can be added, removed, or replaced at any time without a coordinated handoff. State pinned to one instance turns every scale-out or scale-in event into a migration, which caps how fast and how far you can scale.

## 5. Demand-matched autoscaling design

- Scale on the signal closest to the actual constraint, not a convenient one: web/API tier on requests-per-target or concurrent connections, queue/stream consumers on backlog depth or oldest-message age, CPU- or memory-bound batch workers on CPU/memory, GPU workloads on queue depth plus GPU utilization together.
- Configure min/max explicitly, and set scale-out aggressively (react fast to growing load) with a more conservative, cooldown-protected scale-in (avoid flapping and avoid killing an instance still draining connections).
- **Connection draining/termination lifecycle hooks are part of scaling, not just deployment:** without them, scale-in cancels in-flight requests and causes avoidable errors precisely while proving the system can shrink.
- **Predictive and scheduled scaling** for known patterns (daily peak, start-of-month batch, marketing campaign, ticket sale) should pre-provision ahead of the spike; reactive metric-based autoscaling alone always lags the actual demand curve by at least one evaluation period.
- AWS: EC2/ECS target-tracking and scheduled scaling policies, Application Auto Scaling, Lambda provisioned/reserved concurrency for latency-sensitive cold-start avoidance. Azure: VM Scale Set autoscale rules and scheduled profiles, Container Apps/KEDA scale rules including scale-to-zero, Functions Premium plan pre-warmed instances.
- **Q: Why can CPU-based autoscaling under-react for an I/O-bound service?** **A:** A service waiting on a database or downstream call can show low CPU while every worker thread is blocked and latency is already climbing. Scale I/O-bound tiers on concurrency, queue depth, or latency/error signals instead of CPU alone.

## 6. Container and Kubernetes scaling depth

- Pod, node, and cluster autoscaling react to different signals (HPA/VPA to metrics and resource requests, Cluster Autoscaler/Karpenter to unschedulable pods) and on different timescales; design for the slowest layer in the chain, which is usually node provisioning time.
- **Bin-packing and consolidation:** Karpenter (and similarly configured Cluster Autoscaler profiles) actively consolidates workloads onto fewer, better-fitting nodes as usage changes, instead of only ever adding capacity. Review consolidation settings against your disruption tolerance — aggressive consolidation saves cost but increases pod churn.
- **Overprovisioning placeholder pods** (low-priority pods that exist only to reserve slack capacity) let a cluster add a node before it is strictly needed, trading some idle cost for faster response to a sudden burst than cold node provisioning allows.
- **PodDisruptionBudgets must be sized for real scale-in, not just voluntary maintenance:** a budget that is too strict can block the Cluster Autoscaler or Karpenter from consolidating nodes at all, silently keeping cost and footprint inflated.
- KEDA-based scale-to-zero (Container Apps, AKS add-on) is attractive for bursty or infrequent workloads but reintroduces cold-start latency; reserve it for background/batch paths, not latency-sensitive synchronous request paths.
- **Q: Why can a Kubernetes cluster fail to scale out even with correct HPA settings?** **A:** HPA only changes the desired pod count. If the node-level autoscaler can't provision a node fast enough, lacks quota, or no node shape in the pool fits the pod's requests, pods stay pending regardless of a correct HPA target.

## 7. Database and data-layer scaling ladder

Work through the ladder in order; skipping straight to sharding multiplies operational complexity for a gain the earlier steps might already deliver.

1. Query and index optimization — the highest-leverage, lowest-risk step, and the one most often skipped.
2. Connection pooling and pool sizing matched to actual concurrency (see capacity math in §1).
3. Caching repeated reads (see §8) to remove load before adding database capacity.
4. Vertical scaling of the primary, when headroom is simple and still available.
5. Read replicas for read-heavy workloads; design the application to tolerate replica lag or route lag-sensitive reads to the primary.
6. Partitioning/sharding by a key that matches the access pattern — range (ordered scans, but risks hot ranges for monotonically increasing keys), hash (even distribution, loses efficient range scans), or directory-based (flexible rebalancing, adds a lookup indirection and a new availability dependency).
7. Resharding or rebalancing without downtime requires dual-write or change-data-capture-based backfill, a cutover point, and verification before retiring the old shard map — plan this before the first shard split, not during an incident.
8. For extreme write scale, consider CQRS/event sourcing (separate write model from read models, materialize read-optimized views asynchronously) or polyglot persistence (move a specific access pattern to a purpose-built store) instead of forcing one database to serve every pattern.
- **Hot-key/hot-partition mitigation:** add a random or hashed suffix to spread a single hot key across partitions, pre-split before a known traffic event, or cache the hot key's reads aggressively; detect it from per-partition/per-key throttling or latency, not aggregate metrics alone.
- **Q: When is sharding the right first move instead of the last resort?** **A:** Essentially never as a first move. Sharding is justified only after query/index tuning, pooling, caching, vertical scaling, and read replicas are exhausted or structurally inapplicable (for example, a write-heavy workload with no read/write skew to exploit).

## 8. Caching for scale

- **Cache-aside (lazy load):** application reads cache first, falls back to the database on a miss, then populates the cache. Most common; simplest failure mode (cache loss just increases database load temporarily).
- **Write-through:** every write updates the cache and the database together, keeping the cache always warm for subsequent reads at the cost of added write latency.
- **Write-behind (write-back):** writes land in the cache and are asynchronously flushed to the database, improving write latency but risking data loss on a cache failure before the flush — use only where that loss is acceptable.
- **Cache stampede prevention:** jitter TTLs so cached items don't expire in a synchronized wave, use request coalescing/single-flight so only one caller repopulates a given key while others wait, and hold a short-lived lock around expensive repopulation.
- **Multi-tier caching** (browser/client, CDN/edge, application/in-memory, database buffer pool/query cache) compounds latency and load reduction, but each added tier is another place staleness and invalidation can hide — have an explicit invalidation strategy per tier, not an assumption that TTL alone is enough.
- **Don't reach for a cache as the first move.** If query/index tuning or connection pooling (§7) already gets you under the latency target, a cache is pure added operational surface for no real gain — add it once those cheaper steps are genuinely exhausted, not by default.
- **Q: Why can introducing a cache make an incident harder to diagnose, not easier?** **A:** A cache adds a layer where stale, inconsistent, or partially invalidated data can mask the true state of the system under load. Instrument cache hit ratio, staleness, and invalidation events explicitly so an incident review can tell whether the cache or the source of truth is misbehaving.

## 9. Queue-based load leveling and consumer scaling

- A queue between producers and consumers converts a spiky arrival rate into a controlled processing rate; consumers scale to what they can sustainably handle instead of the raw burst.
- **Good candidates for moving off the synchronous request path:** email/notification dispatch, report generation, image/video processing, ML/batch inference, and analytics ingestion — anything the caller doesn't need an immediate answer from. Benefits: lower request latency, the queue absorbs traffic spikes, and workers scale independently with better fault isolation from the request path.
- **Competing consumers:** scale consumer count on backlog depth and oldest-message age, not on a fixed worker count — a fixed pool simply lets the backlog grow unbounded during a spike.
- **Fan-out/fan-in:** route one event to multiple independent consumer groups for parallel processing paths, then reconcile or aggregate results where the workflow requires a single outcome; design each path's scaling and failure handling independently.
- **Delivery semantics at scale:** at-least-once delivery is the common default and requires idempotent consumers; exactly-once is costly and narrow in scope (usually within one system, like a single transactional outbox), so design for safe duplicate handling instead of assuming it away.
- **Poison messages at scale:** bound retry attempts per message, route failures to a dead-letter destination, and alert — an unbounded retry loop on a single bad message can starve an entire consumer group of capacity.
- **Q: Why does scaling consumers on CPU utilization often fail for queue-backed workers?** **A:** A worker can be CPU-idle while waiting on a downstream call yet still behind on backlog, or CPU-busy while comfortably keeping up. Backlog depth and oldest-message age reflect the thing you actually care about: whether work is piling up.

## 10. Global and multi-region scale-out

This is a capacity/latency problem, distinct from disaster recovery — the goal is serving more users closer to them and spreading load, not surviving a regional failure.

- **Geo-routing/anycast at the edge** (CDN, Global Accelerator/Front Door-style edge routing) directs each user to the nearest healthy point of presence, cutting both latency and the load any single region must absorb.
- **Trim the network path itself before adding regions:** fewer proxy hops, connection reuse/keep-alive instead of a fresh handshake per call, and payload compression often cut as much latency as a new point of presence, and they help every region, not just the newest one. Track latency, bandwidth, and packet loss per path, not only an aggregate average.
- **Read-local, write-global** is a common pattern: serve reads from the nearest regional replica, route writes to a single owning region (or partition ownership by tenant/key) to avoid the cost and complexity of multi-region write conflict resolution.
- **Data locality and consistency trade-off:** a globally distributed data layer configured for multi-region writes needs an explicit conflict-resolution and idempotency plan; most workloads scale further and more simply by choosing data locality per key/tenant instead of allowing uncoordinated writes everywhere.
- **CDN and edge compute** cache static and cacheable dynamic content at the edge, reducing origin traffic and often reducing cost alongside latency — but they add another layer where the stampede and invalidation concerns from §8 apply.
- **Q: Does adding more regions always increase scalability?** **A:** Only for the portion of load that is genuinely regional (user traffic, read replicas). A single global database writer, a shared identity provider, or a shared control plane that every region depends on recreates a single bottleneck regardless of how many regions serve traffic.

## 11. Predictable spike handling playbook

- **Pre-warm, don't just autoscale, for a known event:** schedule capacity ahead of a predictable surge (sale launch, ticket release, marketing push); reactive autoscaling alone will always lag the first seconds of a step-function traffic increase.
- **Load test the exact expected shape before the event:** ramp to the forecast peak plus margin, not just to current steady-state traffic, and include the downstream dependencies (payment gateway, inventory service) that will see the same spike.
- **Admission control and priority shedding:** when capacity is still insufficient, reject or queue excess load deliberately and visibly (a clear "try again" response) rather than letting every component degrade unpredictably; protect the critical path (checkout) ahead of a non-critical one (recommendations).
- **Graceful feature degradation:** have a tested way to disable expensive, non-essential features (personalization, recommendations, non-critical analytics) under load to protect capacity for the core transaction.
- **Q: What's the actual risk of "just" autoscaling for a flash sale?** **A:** Autoscaling reacts after a metric breaches a threshold, then waits for new capacity to become ready — during that gap the system absorbs the spike with whatever capacity already exists. For a sudden, large, predictable spike, pre-provisioned capacity closes that gap; reactive autoscaling alone is a steady-state tool.

## 12. Load and stress testing methodology

- **Ramp test:** gradually increase RPS/concurrency to find the first bottleneck and the saturation point, tracking P50/P95/P99 latency, throughput, error rate, CPU/memory, database latency/connections, queue depth, and cache hit rate together.
- **Soak test:** sustain realistic load for an extended period to catch slow leaks (connection pools, memory, file handles, unbounded in-memory caches) that a short ramp test never reveals.
- **Spike test:** apply a sudden step-function increase to validate autoscaling reaction time and admission-control behavior under the worst-case arrival pattern, not just a gradual one.
- **Dependency-failure-under-load test:** inject a slow or failing downstream dependency while under load to confirm circuit breakers, timeouts, and bulkheads behave as designed — a dependency failure at low load and the same failure at peak load can expose completely different behavior.
- Always compare a concrete before/after: P95/P99 latency, throughput, error rate, and cost per unit of work — not a bill reduction or a passed load test in isolation.
- **Q: Why run a dependency-failure test under load instead of only at idle?** **A:** Timeouts, retries, and circuit breakers interact with concurrency. A retry storm or thread-pool exhaustion triggered by a failing dependency often only appears once the system is already near its concurrency ceiling, which an idle-state test cannot surface.

## 13. Common scalability anti-patterns

| Anti-pattern | Why it caps scale | Fix |
|---|---|---|
| N+1 query pattern | Linear query growth with result size turns one request into hundreds of round trips | Batch-load or join; cap and paginate the triggering collection |
| Synchronous service chain ("distributed monolith") | End-to-end latency and failure probability compound across every hop | Decouple with async/queues where the workflow allows; set per-hop timeouts and budgets |
| Thundering herd | Many clients retry or recompute at the same instant (cache expiry, reconnect-after-outage) | Jittered TTL/backoff, request coalescing, staggered reconnect |
| Chatty cross-service calls | Network overhead dominates over actual work per call | Batch calls, colocate high-volume communicating services, cache results |
| Unbounded retries/queues | A slow dependency turns into unbounded memory/backlog growth instead of a contained failure | Bounded retries with jitter, bounded queue depth, load shedding |
| Noisy neighbor | One tenant's/workload's burst starves shared capacity for everyone else | Quotas, rate limiting per tenant, or cell-based isolation for the highest-risk tenants |
| Premature sharding | Operational complexity added before query/cache/replica options were exhausted | Walk the scaling ladder in §7 before splitting data |
- **Q: Why is "add more replicas" sometimes the wrong first reaction to a latency problem?** **A:** If the real bottleneck is a shared downstream dependency (database, cache, rate-limited external API) that is already saturated, more replicas add contention instead of capacity. Trace the request path and measure before scaling the layer that happens to be easiest to scale.

## 14. Scalability trade-off decision framework

- **Consistency versus scale:** every relaxation of consistency (async replication, eventual consistency, read-local writes) buys scale headroom at the cost of a harder application-level correctness story. Choose this trade per workload, not once for the whole system.
- **Cost versus headroom:** capacity sized for P99-plus-failure is not fully utilized most of the time; that idle headroom is the price of surviving the peak, and should be sized deliberately, not left unexamined.
- **Operational complexity versus elasticity:** sharding, multi-region active-active, and cell-based isolation all scale further than a single-region, single-writer design, but each adds real operational surface area (rebalancing, conflict resolution, cross-cell routing). Justify the added complexity against a measured, not hypothetical, scale requirement.
- **Decision checklist for an interview or a design review:** define the target (§1) -> remove the cheapest bottleneck first (§7, §8) -> decouple what can be async (§9) -> protect the system under overload (§5, §11) -> prove it with representative load tests (§12) -> only then add structural complexity (sharding, multi-region writes, cell isolation).
- **Q: How do you know when you've scaled "enough"?** **A:** When load tests confirm the system meets its defined SLO (§1) at the forecast peak plus an explicit failure-domain margin, at a cost and operational complexity the organization has consciously accepted — not when an arbitrary best practice has been applied everywhere.
