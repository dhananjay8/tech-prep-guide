# SQL: Partitioning, Sharding and Distributed SQL

## 1. Mental Model and Scaling Ladder

Distribute work only after identifying the bottleneck. SQL can scale horizontally, but routing, transaction locality and failure handling become part of database design.

| Technique | What changes | Does it distribute primary writes? |
|---|---|---|
| Vertical scaling | Larger CPU/RAM/storage/network on one server | No |
| Query/index tuning | Less work per request | No, but increases useful capacity |
| Read replicas | Copies serve eligible reads | Not for a normal single-primary topology |
| Local table partitioning | One table split into physical subsets | Not automatically |
| Cache/projections | Offload suitable reads | Not authoritative writes |
| Sharding | Different row subsets on independent placements | Yes, if traffic distributes |
| Distributed SQL | Integrated SQL, placement, replication and transaction coordination | Yes, with coordination costs |

- Traditional SQL deployments often have one writer because local joins and transactions are simpler.
- More replicas can add replication work to the writer rather than increase its write capacity.
- Scale-up avoids routing complexity but has hardware, cost and failover limits.
- Scale-out adds aggregate capacity but network, skew and coordination prevent guaranteed linear gains.

## 2. Partitioning: Rows, Columns and Pruning

### 2.1 Distinguish the terms

- **Horizontal partitioning:** split rows using a rule.
- **Table partitioning:** one logical table backed by physical partitions, often within one instance.
- **Sharding:** horizontal partitioning across independent nodes/instances/ownership placements.
- **Vertical partitioning:** split columns or functional data groups, such as core user fields versus large profile data.
- **Replication:** duplicate the same dataset, not divide it.

```text
One database + monthly event tables behind one parent:
partitioning, not necessarily sharding.

Database A owns tenant group A; database B owns group B:
sharding; each database may also have local monthly partitions.

Database B copies all rows from A:
replication, not sharding.
```

Splitting core/profile locally can narrow hot reads. Moving them to separate services additionally introduces distributed joins and transaction boundaries.

### 2.2 Partition methods

| Method | Small example | Suitable need | Risk |
|---|---|---|---|
| Range | January versus February events | Time pruning and retention | Latest partition may be hot |
| List | Region/tier values | Explicit groups | Skew and missing-value routing |
| Hash | Hash tenant ID into partitions | Spread within an instance | Range queries inspect many partitions |
| Composite | Month then hash bucket | Bound history and spread active data | More partitions and management |

### 2.3 PostgreSQL working example

```sql
CREATE TABLE events (
    event_id BIGINT NOT NULL,
    tenant_id BIGINT NOT NULL,
    created_at TIMESTAMP NOT NULL,
    payload JSONB,
    PRIMARY KEY (event_id, created_at)
) PARTITION BY RANGE (created_at);

CREATE TABLE events_2026_01 PARTITION OF events
FOR VALUES FROM ('2026-01-01') TO ('2026-02-01');

CREATE INDEX ix_events_tenant_time
ON events(tenant_id, created_at);

SELECT event_id
FROM events
WHERE tenant_id = 7
  AND created_at >= '2026-01-01'
  AND created_at < '2026-02-01';
```

- Boundaries are lower-inclusive, upper-exclusive; timestamp/time-zone types must match intended retention.
- The query's time predicate allows pruning; the tenant/time index then locates rows inside the retained partition.
- Pruning does not require an index. An index and pruning solve different levels of access.
- Inserts outside known ranges fail unless an appropriate partition/default exists. Create future partitions ahead of time.
- PostgreSQL partitioned-table primary/unique constraints must include partition-key columns under the applicable restrictions; this example does **not** enforce global uniqueness of `event_id` alone.
- Attach/detach/drop maintenance has lock, validation and dependency implications; not every operation is instant or nonblocking.
- Too many partitions increase planning/catalog/maintenance overhead. No fixed partition count is right for every workload.

### 2.4 Sizing example

Suppose an events table receives 2 million rows/day at an estimated 200 bytes/row before indexes and replication.

- About 400 MB/day, or 12 GB for an illustrative 30-day partition.
- Add measured index, tuple, free-space and replication overhead; 12 GB is not the final disk requirement.
- Select day/week/month from query windows, ingestion skew, retention operations and maintenance duration.
- A billion-row count alone does not imply sharding. A well-indexed cold history can be easier than a small hot counter table.

## 3. Shard Placement Strategies

| Strategy | Mechanism/example | Strength | Failure/trade-off |
|---|---|---|---|
| Range | Users 1-1000 -> A; 1001-2000 -> B | Natural range targeting/locality | Uneven ranges; new-key hotspot |
| Hash | Hash customer key into ownership buckets | Spread many keys | Cross-shard ranges; hot single key remains |
| Entity/tenant | Keep customer/tenant-related rows together | Local joins and transactions | Large tenant becomes hot |
| Geographic | Home region selects placement | Residency/local latency | Region skew; moving users/workflows |
| Directory | Versioned tenant -> shard map | Flexible relocation/dedicated tenants | Critical metadata service; stale routing |
| Hybrid | Geography -> tenant/hash -> time partitions | Balance residency, locality and scale | More routing/migration complexity |
| Vertical decomposition | Core versus activity/profile data | Separate workload/lifecycle | Not conventional horizontal sharding |

- Entity placement is a locality policy; hash/range/directory can implement it. It does not always require a directory.
- Hashing spreads distinct keys, not a single extremely hot key.
- Geographic placement is not sufficient compliance by itself; replicas, backups, logs and exports need residency controls too.
- "Vertical sharding" is often imprecise terminology for vertical partitioning/service decomposition; state the actual physical boundary.

### 3.1 Shard-key checklist

Evaluate cardinality, row/traffic skew, query locality, write rate, stable identity, related-row colocation, future growth and tenant isolation.

- `tenant_id` suits tenant-scoped transactions; put it in predicates, joins and relevant composite indexes.
- Dedicated placement for a huge tenant often preserves locality better than immediately bucketing its transactional rows.
- `(tenant_id,bucket)` can spread append history but forces fan-out for full tenant reads.
- Placement keys are not authorization boundaries; enforce tenant isolation separately.
- Changing the key requires an explicit row-movement protocol.

### 3.2 Naive modulo and stable ownership

Illustrative identity hash: key 10 maps to `10 % 4 = 2`, but after adding a fifth shard maps to `10 % 5 = 0`.

- Many keys change owners when the modulo denominator changes, causing large migrations.
- Consistent hashing moves affected ring ranges; virtual nodes improve balancing but do not remove skew.
- Rendezvous hashing chooses highest key/node score and limits remapping on membership changes.
- Virtual shards decouple logical partitions from physical nodes: `hash(key) % 1024` -> versioned bucket-owner map.
- Adding servers moves selected bucket ownership without changing the 1024-bucket hash function. Bucket-count changes still need a plan.
- Stable hashing reduces remapping, not migration correctness work.

### 3.3 Hot-shard diagnosis and capacity math

- Compare per-shard CPU, I/O, lock waits, bytes, requests and hottest keys—not cluster averages.
- Cache/rate-limit hot reads, split ranges, isolate large tenants, or bucket suitable append writes.
- A single transactional row cannot be made scalable just by placing unrelated data on more nodes.

Illustrative load test: each shard supports 5,000 writes/sec at the required latency; peak is 30,000.

- At 60% planned utilization, initial capacity estimate is `30,000 / (5,000 x 0.6) = 10` shards.
- Then account for skew, failure headroom, replica capacity, coordination and maintenance.
- Doubling replicas does not double write capacity; each replica replays its shard's writes.

## 4. Distributed Queries and Transaction Boundaries

### 4.1 Joins and global reads

```text
Colocated join: route tenant -> one shard -> local join -> return.
Cross-shard join: target shards -> broadcast/repartition/gather
-> network exchange -> distributed join/aggregate -> coordinator.
```

- Replicate small reference tables where safe; keep core transaction rows colocated.
- Global sorting/top N requires merging shard outputs. Global aggregates may combine local partial aggregates; DISTINCT/joins require extra coordination.
- Unbounded fan-out multiplies network and coordinator memory costs.
- Local SQL foreign keys and uniqueness see only their constraint scope; independent shards cannot enforce unseen global state.
- `UNIQUE(tenant_id,email)` is tenant-scoped. It is globally tenant-correct only if all rows for that tenant go to one enforcing domain.
- Global IDs can use UUIDs, allocated ranges or a service; uniqueness of an ID is not uniqueness of a business attribute.
- Global email claims need a coordinated registry or a distributed engine supporting the required constraint.

### 4.2 Distributed transactions versus application workflows

- Two-phase commit: participants prepare durably -> coordinator decides commit/abort -> participants finish.
- Prepared participants can hold resources while a coordinator decision is unavailable. Replicated coordination improves availability but does not remove all network costs.
- Consensus orders/replicates a group's log; two-phase commit coordinates atomic outcomes across groups. They solve different problems.
- Distributed SQL may combine both with MVCC/conflict checking; isolation guarantees remain product-specific.
- A saga runs separate commits with compensating business actions; it is not equivalent to an atomic multi-shard transaction.
- External payment calls belong in an idempotent state machine/outbox workflow, not inside long-held SQL locks.

### 4.3 Two-shard commit: exact decision boundaries

```text
Transfer touches shard A and shard B.
Coordinator -> ask both to prepare.
A/B -> validate, persist prepared state, retain required resources.
Coordinator -> durably record one global commit/abort decision.
Coordinator -> tell participants decision.
Participants -> finish consistently; retry decision delivery if interrupted.
```

- A lost message after the decision is different from no decision ever being durably recorded.
- A prepared participant cannot safely guess commit versus abort merely because its timeout expired.
- Replicating transaction coordination and recovery state improves resilience; it does not make independent failures impossible.
- Consensus replication protects each group's agreed history; distributed commit coordinates the transaction across those histories.
- A successful cross-shard transaction may need multiple coordination rounds plus replication acknowledgements; WAN placement increases the latency.
- For a local transaction, route all related rows to one enforcing domain whenever the workload permits.

## 5. Online Sharding and Safe Rebalancing

```text
Design shard key/map
-> create target schemas/indexes
-> capture a consistent snapshot boundary and change-log position
-> backfill snapshot
-> replay later changes in order / with version protection
-> reconcile counts, checksums, business invariants and critical reads
-> controlled cutover with authoritative write ownership
-> monitor -> retain rollback path -> retire old copy after proof
```

- Starting CDC alone is not enough: coordinate the snapshot boundary so older backfill cannot overwrite newer changes.
- Capture inserts, updates and deletes; make retries idempotent and handle schema changes.
- Version the routing map. Fence/drain old writes, handle stale clients and in-flight transactions, then activate new ownership.
- Do not let uncontrolled dual writes silently diverge on partial success.
- Rollback after new writes requires reverse catch-up or another supported reconciliation protocol.
- Shard rebalancing also needs destination headroom, bounded copy bandwidth and independent failure domains.
- Restore across shards needs consistent application boundaries/log positions; unrelated snapshot times can break cross-shard invariants.
- Automate schema rollout across shards with compatibility windows and per-shard progress.

### 5.1 Ownership handoff without a double writer

- Give ownership metadata an epoch/version. Copy data while source epoch E remains authoritative.
- Catch up changes to a known boundary and gate/fence new writes to E before activating destination epoch E+1.
- Stale clients must be rejected, redirected or routed through a service enforcing the current epoch; cached maps alone cannot guarantee safety.
- Resolve in-flight transactions against their actual commit state; do not treat a dropped connection as rollback.
- Preserve tombstones/deletes during copy, or old rows can reappear after cutover.
- Keep source retirement conditional on successful validation and log/catch-up retention, not a fixed sleep.
- Directory, transaction coordinator, backup metadata and schema versions are distributed control state that also require HA and recovery.

## 6. Distributed SQL and Multi-Tenant Architecture

### 6.1 Typical architecture

```text
SQL gateway -> catalog/placement map -> query planning
-> owning ranges/tablets/shards
-> leader + replica group per placement
-> transaction coordinator for multi-placement work
-> merge results -> client
```

- CockroachDB and YugabyteDB integrate distributed transactional storage/replication; architectures differ.
- PostgreSQL with Citus distributes tables over workers and supports colocated/reference-table patterns; do not assume identical replication/isolation architecture to those systems.
- Multi-region transactions may require wide-area quorum/commit round trips. Place leaders and related data near authoritative writers.
- Compatibility with a SQL dialect does not imply identical plans, constraints, extensions or failure semantics.

### 6.2 SaaS placement options

| Model | Benefit | Cost |
|---|---|---|
| Shared tables with tenant key | Simple shared operation | Noisy neighbors and security discipline |
| Schema/database per tenant | Separate lifecycle and access scope | Many migrations/connections/backups |
| Hybrid | Share small tenants, dedicate large/regulated ones | Placement directory and migration tooling |

Choose from tenant-size distribution and isolation requirements, not merely tenant count.

## 7. Hard Gotchas

- Replicas copy data; shards divide ownership. A read replica is not a shard.
- Local partitions do not automatically distribute writes across servers.
- A hash function cannot fix a single hot account or product row.
- More shards complicate joins, constraints, backups, migrations and incident diagnosis.
- Range pruning helps only relevant predicates and supported optimizer paths.
- Sharding without a cutover/fencing protocol can create two conflicting owners.

## 8. Staff-Level Interview Sound Bites

- "Partition for pruning and lifecycle; shard when ownership and capacity must span machines."
- "A shard key is a transaction-locality decision as much as a distribution decision."
- "Stable placement limits movement; snapshot, catch-up and fencing make movement correct."
- "Distributed SQL preserves a relational interface, not single-machine latency."

## 9. Quick Reference

| Question | Start with |
|---|---|
| Scale-up or scale-out? | Actual CPU/I/O/lock/pool bottleneck and cost |
| Partition or shard? | Retention/pruning versus exhausted primary capacity |
| Shard method? | Equality/range locality, skew, tenancy and residency |
| Unique globally? | Scope visible to the enforcing constraint |
| Rebalance safely? | Snapshot boundary, change catch-up, versioned ownership, fencing |
| Capacity estimate? | Measured per-shard throughput x target utilization, then skew/failure headroom |
| Engine limits | Verify supported partition keys, constraints and distributed transaction semantics |
