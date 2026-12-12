# Elasticsearch: Production Operations and Scalability

## 1. Capacity and Shard Planning

- Start with daily source bytes, indexed expansion or compression measured on representative mappings, retention, replica count, query rate, ingest rate, growth, recovery objectives, and failure-domain capacity.
- A useful initial shard-size range is roughly 10-50 GB and fewer than about 200 million documents per shard for many workloads. These are starting points, not hard targets or substitutes for benchmarks.
- Too many small shards increase per-shard heap, file handles, cluster-state, and search fan-out. Oversized shards can lengthen recovery, relocation, reindexing, and single-shard query latency.
- Primary count affects write parallelism and per-query fan-out. Replicas add available read copies and failure tolerance but also storage, indexing work, and recovery traffic.
- Actual usable storage must include disk-watermark headroom, merges, indexing buffers, growth, relocation/recovery, snapshots where relevant, and the capacity needed after a node or zone failure.

### Worked example

Assume 100 GB/day of source data, a measured indexed-primary footprint of 1.5 times source bytes, 30 days of retention, and one replica:

- Primary storage: `100 x 1.5 x 30 = 4,500 GB`.
- Primary plus one replica: `4,500 x 2 = 9,000 GB`.
- At an illustrative 70% planned disk utilization: `9,000 / 0.70 = 12,857 GB` usable capacity before additional growth, recovery, transient copies, and snapshots.
- With a new four-primary index each day: `150 / 4 = 37.5 GB` average primary-shard size; over 30 days, `30 x 4 x 2 = 240` primary and replica copies.
- Average is not a maximum: routing skew, uneven days, and Lucene overhead change real shard sizes. Verify both disk and workload capacity after losing a zone; 70% is an example, not a product setting.

## 2. Scale the Actual Bottleneck

| Bottleneck | Evidence | Candidate response | Trade-off |
|---|---|---|---|
| Ingest | Bulk latency, 429s, write queues, CPU, disk | Bound concurrency, batch efficiently, spread keys, optimize mappings or add data capacity | More replicas and pipelines add write work. |
| Search CPU | Query profiling, CPU, search queues, p99 | Reduce shard fan-out and expensive queries; add read capacity or replicas | Replicas add write and storage load. |
| Disk or merge I/O | Merge backlog, I/O latency, disk utilization | Add faster or more disks/nodes, improve refresh and rollover strategy | Cost and recovery traffic rise; forced merges are not a routine live-index fix. |
| Heap / GC | Heap, GC pauses, breaker trips, field and bucket cardinality | Fix mappings, shard count, and costly aggregations; resize judiciously | Oversized heap leaves less memory for the OS page cache. |
| Hot shard or tenant | Per-shard bytes, operations, latency and routing-key distribution | Redesign routing or partition large tenants; reindex if needed | More fan-out and a migration plan may be required. |
| Coordinator saturation | Coordinator CPU/heap, network, reduction and fetch times | Reduce response size or fan-out; add coordinating capacity where justified | Extra nodes cost money and do not speed the underlying shard work. |

- Benchmark representative documents, analyzers, query mix, concurrency, refresh interval, retention, and traffic bursts. Measure steady state, recovery, and a node/zone-loss workload.
- Vertical resources all depend on each other: heap holds JVM structures, OS page cache holds index data, CPU handles analysis and queries, disk I/O carries indexing/merges/recovery, and network carries replication and fan-out. A bottleneck in one often shows up as pressure somewhere else.
- Circuit breakers bound heap pressure before it turns into an out-of-memory crash. A parent breaker (commonly ~70% of heap on estimated accounting, or ~95% on real-memory accounting) caps total tracked memory, while request and fielddata child breakers (commonly ~60% and ~40% of heap) bound specific categories underneath it. A rising rate of `circuit_breaking_exception`s is a direct signal to fix whatever is generating the pressure — bad mappings, costly aggregations, high cardinality — not simply to raise the limits.

## 3. Availability and Failure Domains

- Spread primary and replica copies across independent nodes, and across availability zones when required, using allocation awareness. Forced awareness can leave copies unassigned rather than placing every copy into the zones that are still up.
- You need at least `replicas + 1` eligible data nodes to allocate every copy of a shard. Adding more nodes beyond that doesn't help if allocation rules, disk watermarks, or tier constraints are what's actually blocking placement.
- Disk-based allocation uses three staged watermarks on each data node: a **low** watermark blocks new shard allocation onto a node that's already fairly full; a **high** watermark actively relocates shards away from that node; a **flood-stage** watermark forces the affected indices read-only to stop an out-of-disk failure outright. The exact default percentages — and whether an absolute headroom value also applies — are version-dependent, so verify the running version's settings rather than assuming one fixed number. Also remember: crossing just the low watermark on most nodes can silently stall replica allocation long before the cluster turns yellow for what looks like an unrelated reason.
- Rebalancing runs automatically, but it's constrained. The allocator computes a weight score per node from its shard count, disk usage, and write load, then moves shards to reduce the heaviest node's weight — but only if the move clears `cluster.routing.allocation.balance.threshold` (the minimum improvement needed to justify moving a shard at all), and only within whatever awareness or filtering rules are configured. A cluster can stay visibly imbalanced on purpose, when those rules prevent a better placement. That's a different problem from "the balancer is broken."
- Use a master-eligible voting configuration that spans failure domains; three independent master-eligible nodes is a common production starting point. Both leader election and cluster-state publication need a majority of the current voting configuration to agree.
- A partition or zone failure can interrupt writes, leave replicas unassigned, and trigger recovery. Both surviving capacity and election quorum matter here — test against the actual topology, not a theoretical one.
- A node dropping out (a crash, a rolling restart, a brief network blip) does not trigger immediate reallocation of its shards. `index.unassigned.node_left.delayed_timeout` (default 1 minute) gives the node a window to rejoin and resync its existing shard copies cheaply, instead of immediately paying the full cost of building brand-new replicas elsewhere. Set it shorter only if you'd rather pay that rebuild cost sooner than wait; set it longer for maintenance windows you know will outlast a minute.
- A shard that repeatedly fails to allocate (for example, a corrupt copy or a persistent mapping problem) stops retrying automatically after `index.allocation.max_retries` attempts (default 5) and sits unassigned even after the underlying problem is fixed. `POST _cluster/reroute?retry_failed=true` is what actually makes Elasticsearch try again — this is a frequent reason a shard stays red/yellow well after the real cause was already resolved.
- **Green** means every configured shard is allocated. **Yellow** means every primary is allocated, but at least one replica is not. **Red** means at least one primary is unassigned, so the data it holds can be unavailable.
- A green cluster proves none of the following: correct data, adequate backups, good latency, or that copies actually sit in independent failure domains.

## 4. Backups and Disaster Recovery

1. Set recovery point and recovery time objectives from business needs; choose snapshot frequency, retention, independent repository access, and cross-region strategy accordingly.
2. Use Elasticsearch snapshots to a supported repository. Snapshot only copies segments needed for the snapshot; retention and repository lifecycle must remain under Elasticsearch's control.
3. Automate scheduling, retention, and deletion with Snapshot Lifecycle Management (SLM) rather than running manual snapshot calls from a script. SLM policies define when to snapshot, how many to retain, and alert on missed or failed runs — the same declared-policy discipline ILM applies to index tiers.
4. Snapshots are not a single cluster-wide atomic instant: each shard is captured at a point between the snapshot start and end. Plan application-consistent recovery or source replay if required.
5. Test isolated restore, required index and cluster metadata, permissions, encryption keys, aliases, templates, application configuration, and data validation. Measure actual end-to-end restore time.
6. Cross-cluster replication can improve regional read locality or recovery posture, but asynchronous lag and replicated deletes or bad writes mean it is not a backup. Failover and failback need explicit runbooks.

## 5. Index Lifecycle and Reindexing

- Use time-oriented indices or data streams for append-heavy events. Roll over based on measured size, age, or document count rather than calendar boundaries alone, and size shards and retention for real traffic.
- ILM and data-stream lifecycle features vary by version and deployment. Use whatever policy mechanism the running version supports for rollover, tier movement, retention, and deletion, and verify the tier and snapshot prerequisites it needs.
- Hot tiers prioritize ingest and recent queries. Warmer or colder tiers trade latency and resource cost for cheaper long-term retention. Exact searchable-snapshot and frozen-tier behavior depends on the deployment.
- Data tiers map onto dedicated node roles: `data_content` (general, non-time-series data), `data_hot`, `data_warm`, `data_cold`, and `data_frozen`. A node can hold more than one role, but a production topology usually gives hot-tier nodes fast local disks, and gives cold/frozen-tier nodes cheaper, larger storage since they rely on searchable snapshots instead of local replicas. An ILM policy must declare a phase for every tier actually in use — even an empty one — or indices can stall mid-migration instead of moving to the next tier.
- The cold tier commonly uses fully mounted searchable snapshots: the index is served directly from the snapshot repository, with no local replicas, which can cut disk usage roughly in half compared with a normally replicated index. The frozen tier goes further with partially mounted searchable snapshots, fetching data from the repository on demand — this extends storage capacity well beyond the warm tier, at the cost of slower, repository-dependent search. Force-merging an index before moving it to frozen reduces how often that repository has to be read later.
- For a mapping change or a shard-count redesign, build a brand-new index and migrate into it with a backfill, concurrent change capture, validation, and an alias switch. `split`/`shrink` can be alternatives, but only when their restrictions actually fit your case.
- Do not force-merge an actively written index as a routine optimization. Merges are expensive, and later writes just create new segments again anyway.

## 6. Cross-Cluster Search and Replication

| Capability | What happens | Primary use case | Cost or limitation |
|---|---|---|---|
| Cross-cluster search (CCS) | Query-time fan-out: the local cluster sends the search to configured remote clusters and merges results into one response | Federated investigation across regional or tenant-isolated clusters without centralizing data | Depends on the remote cluster being reachable at query time; adds network latency and per-remote partial-failure handling. |
| Cross-cluster replication (CCR) | Continuous, near-real-time (commonly sub-second to low-second lag) replication of a leader index into a read-only follower index on another cluster | Disaster recovery (promote the follower on failover), regional read-locality, or isolating heavy analytics from a production cluster | Needs ongoing storage and replication capacity; follower lag means it is not a substitute for a tested backup, and a bad write or delete on the leader replicates too. |

- CCS and CCR solve different problems, and teams often combine them: CCR gives each region its own continuously updated local copy for low-latency regional reads and failover. CCS then lets an operator query across those regional clusters — or across separate environments or tenants — without ever copying everything into one place.
- Both need the `remote_cluster_client` role on the originating node(s) and an explicit remote-cluster connection. Neither replaces the backup/restore discipline in Section 4 — replication faithfully propagates a mistake just as reliably as it propagates a correct write.

## 7. Security and Multi-Tenancy

- Enforce TLS in transit, supported encryption at rest, authentication, least-privilege roles, secret rotation, audit logging, network restrictions, and secured snapshot repositories.
- Choose shared indices, per-tenant indices, or a hybrid based on isolation, tenant count, mappings, cardinality, shard overhead, and noisy-neighbor risk.
- Shared index: authenticate tenant context server-side and enforce an unbypassable tenant constraint using appropriate permissions and document-level controls. A routing value or client-supplied filter alone is not authorization.
- Per-tenant index: stronger operational separation and tailored lifecycle, but many small tenants can cause shard and cluster-state overhead. Large tenants may need their own indices or partitioning.
- Field-level access, log redaction, retention, and deletion requirements must also apply to replicas, snapshots, downstream pipelines, and analytics.

## 8. Observability and Incident Runbook

| Signal | Investigate | Action and validation |
|---|---|---|
| Write 429s / queue growth | Bulk bytes, concurrency, hot shard, CPU, disk, merge pressure | Back off, protect the durable queue, isolate cause; verify error rate and backlog age fall. |
| Yellow or red health | Unassigned-shard reason, node health, disk watermarks, allocation rules | Restore capacity or fix allocation; verify placement and recovery, not only color. |
| Search p99 rises | Slow shards, query/fetch time, GC, disk, fan-out, recent deployments | Reduce load or roll back safely; compare p95/p99 and completeness. |
| JVM pressure / circuit breakers | Aggregations, shard count, mappings, concurrent requests | Reduce offending work and cardinality; verify heap, GC, and rejection recovery. |
| Stale results / CDC lag | Source checkpoint, queue age, item errors, refresh, failed mapping | Replay safely, repair failures, reconcile source and index. |
| Snapshot or restore failure | Repository credentials, network, repository health, keys, capacity | Repair and rerun; prove restore in isolation against recovery objectives. |

- Alert on user-facing SLOs and leading indicators: ingest lag, item failures, indexing/search latency, shard failures, unassigned primaries, disk headroom, merge pressure, heap/GC, rejected tasks, snapshot age, and restore outcomes.
- During incidents, contain load and preserve durable input before increasing retries. Record impact and baseline, change one plausible cause, verify, and keep a rollback path.

## 9. Hard Gotchas

- Adding data nodes does not change primary-shard count or fix a single hot routing key; shard relocation and redesigned routing solve different problems.
- A replica can faithfully replicate an accidental delete. Backups and restore tests protect a different failure class.
- A local disk capacity estimate without replica, zone-loss, merge, and relocation headroom is not a production capacity plan.
- Search results can be incomplete despite HTTP 200; health color and cluster averages hide per-shard and per-tenant problems.
- Cross-cluster replication is not a backup: it replicates deletes and bad writes just as faithfully as correct ones, and a lagging follower can silently fall further behind until a reconciliation check catches it.
- A cluster can stay imbalanced on purpose. Allocation awareness, filtering, or tier constraints can prevent the balancer from reaching an even distribution even though rebalancing is actively running.

## 10. Staff-Level Interview Sound Bites

- "I size for the failure state and recovery workload, not just the normal-day average."
- "Shard count buys parallelism at the cost of fan-out and management overhead."
- "A backup is an objective only after a restore proves the data and elapsed time."
- "CCR gives me a live copy for failover; CCS lets me query copies I never had to make. They solve different halves of a multi-cluster design."

## 11. Quick Reference

| Item | Practical reference |
|---|---|
| Shard sizing starting point | Often 10-50 GB and fewer than about 200 million documents per shard; benchmark. |
| Shard copy count | `primary shards x (1 + replicas)` for each index. |
| Minimum eligible data nodes | At least `replicas + 1` to allocate every copy of one shard. |
| Election | Majority of the current voting configuration; tolerate failures only if quorum remains. |
| Snapshot consistency | Per-shard capture during the snapshot interval, not one cluster-wide instant. |
| Disk watermarks | Staged low / high / flood-stage thresholds; verify exact defaults for the running version. |
| Delayed allocation | `index.unassigned.node_left.delayed_timeout` default 1 minute before a lost replica is rebuilt elsewhere. |
| Shard allocation retries | `index.allocation.max_retries` default 5, then `POST _cluster/reroute?retry_failed=true` to retry manually. |
| Data tier node roles | `data_content`, `data_hot`, `data_warm`, `data_cold`, `data_frozen`. |
| CCS vs. CCR | CCS fans out at query time with no data copy; CCR continuously replicates into a read-only follower index. |

Verify exact product version, service tier, cluster configuration, and workload before quoting limits or guarantees.
