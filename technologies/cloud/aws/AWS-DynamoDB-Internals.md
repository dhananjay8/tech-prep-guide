# DynamoDB Interview Notes

## 1. Service fit and core model

- Managed key-value/document database with service-managed partitioning and replication across AZs within a Region. Multi-AZ durability is not regional disaster recovery.
- **Table:** required primary-key schema; non-key attributes can vary between items.
- **Primary key:** partition key alone, or partition key + sort key. The complete key uniquely identifies an item.
- **Partition key:** controls distribution and the primary query boundary. **Sort key:** orders related items and supports range/prefix access.
- Key attributes use String, Number, or Binary values. Maximum item size is **400 KB**, including attribute names.
- No native joins or foreign-key enforcement. Model relationships, denormalization, and referential integrity explicitly.
- Fits known key/index access patterns and scalable operational workloads. Complex ad hoc joins, relational constraints, or analytical aggregation may justify another datastore.
- **Q: Must every partition-key value be unique?** **A:** Only for a partition-key-only table. With a sort key, multiple items may share a partition key; the partition-key/sort-key pair must be unique.
- **Q: DynamoDB or Aurora/PostgreSQL?** **A:** Choose from access patterns, transactional invariants, query flexibility, consistency, and operations. DynamoDB favors deliberate key-based access; relational databases favor joins and relational constraints. Neither is universally faster or cheaper.

### Choosing an AWS data service

| Workload need | Starting service | Decision point |
|---|---|---|
| Relational transactions and SQL | RDS or Aurora | Choose the engine and compatibility model; validate HA, scaling, and operational requirements |
| Key-value/document access with known query patterns | DynamoDB | Design partition keys, indexes, and transaction boundaries around access patterns |
| Low-latency cache or in-memory data structures | ElastiCache | Treat it as a cache or specialized in-memory tier; define eviction, staleness, and recovery behavior |
| Warehouse analytics | Redshift | Use for sustained analytical workloads where warehouse capacity and performance justify the cost |
| Ad hoc SQL over data in S3 | Athena | Optimize file formats, partitioning, and scanned bytes |
| Managed ETL and data cataloging | Glue | Account for job startup, data quality, schema evolution, and processing cost |
| Full-text search or search-oriented analytics | OpenSearch Service | Keep the source of truth elsewhere and plan indexing lag and cluster capacity |
| Graph traversal and relationship queries | Neptune | Validate graph model, query language, scale, and operational cost |

These are starting points, not mutually exclusive choices: a production system may combine a transactional store, cache, search index, and analytical platform, with explicit ownership and data synchronization.

## 2. Internal request processing: routing, replication, and CAP trade-offs

AWS has published a description of DynamoDB's internal architecture (its engineering design, not a customer SLA). The customer-facing contract is the consistency/capacity behavior documented elsewhere in this guide; this section explains the distributed-systems mechanics behind that contract, so treat specifics like replica counts or quorum size as documented design background, not a number to hard-code into an application.

### Request routing and admission control

```text
Client call (GetItem / PutItem / Query / ...)
    -> Stateless request router: authenticate (IAM) and authorize the action
    -> Router hashes the partition key and looks up the owning partition/replication group
       in a cached routing/metadata map (refreshed from a separate metadata service)
    -> Admission control checks the request against the table's available throughput
    -> If admitted, forwarded to a storage node hosting a replica of that partition
    -> If not admitted, rejected as a throttling exception before reaching storage
```

- Routing is a direct lookup, not a query planner: the partition key's hash determines which partition (and therefore which replication group) owns the item, so there is no "plan" to choose for a key-based operation.
- For admission control, AWS's published design uses a token-bucket model: each router holds a local bucket debited per request and periodically refilled from a service tracking the table's overall consumption, so routers can reject excess requests before they ever reach a storage node rather than letting an overloaded node reject them.
- **Q: Does the request router know the item's contents?** **A:** No. It only resolves identity/authorization and the physical location of the partition; the storage node that holds the data performs the actual read/write.

### Leader processing and quorum replication (the write path)

```text
Leader of the item's replication group
    -> Build a write-ahead log record for the write
    -> Send the record to peer replicas in the group
    -> Wait for a quorum (majority) of replicas to persist the record locally
    -> Acknowledge the write (and its consumed capacity) to the caller
```

- A partition's data is held by a small set of storage replicas spread across the Region's Availability Zones. One replica is elected leader at a time (AWS describes a Paxos-based election) and keeps that role by periodically renewing a lease.
- Only the leader accepts writes and strongly consistent reads. Any replica, including followers, can serve an eventually consistent read, which is why an eventual read can return a slightly stale value: it may be reading a follower that has not yet applied the latest log entry.
- The write only needs a quorum of replicas to persist the log entry, not every replica, before it is durable and acknowledged; the remaining replica(s) catch up shortly after.
- If the leader becomes unreachable, a peer can trigger a new election, but the new leader does not serve writes or strong reads until the previous leader's lease has expired. That gap exists specifically to prevent two replicas from both believing they are leader and accepting conflicting writes at once.
- This is also why a transaction or conditional write is strongly consistent for the item(s) it touches: those operations are serialized through the same leader, not resolved after the fact.
- **Q: Why do strongly consistent reads cost more than eventual reads?** **A:** A strong read must be served by the leader (or a replica provably caught up to it), so it cannot be load-balanced across every replica the way an eventual read can; the extra coordination is the reason for the higher capacity cost and latency.
- **Q: Does a leader failover lose committed writes?** **A:** No, for writes that already reached quorum; those are durable on a majority of replicas and the new leader has them. Writes in flight at the moment of failover may need to be retried by the client.

### Asynchronous post-commit propagation

```text
Write committed and acknowledged in the base replication group
    -> (separately, after the ack) propagate to each affected Global Secondary Index's own replication group
    -> (separately, after the ack) emit the change to the table's Streams shard
    -> (separately, after the ack) replicate to other Regions for a Global Table
```

- A GSI is not an alternate view inside the same replication group; it has its own partitions and its own replicas. Propagating a base-table write into it is a separate step that happens after the base write is already durable, which is why it is asynchronous and only ever eventually consistent, regardless of how the base write was performed.
- Streams records and Global Tables replication are fed the same way: from the already-committed log, after the fact, not as part of the write's original quorum. This is the mechanical reason a Streams consumer or a remote Global Tables Region can briefly lag the table that accepted the write.
- **Q: Why can a transaction's stream records appear out of order relative to other writes?** **A:** Each affected item's propagation runs off its own replication group's committed log; there is no single global sequence number coordinating propagation across items or tables, so consumers must not assume a strict global order.

### Behavior under heavy load

- A single partition's replication group has a fixed throughput ceiling regardless of how much capacity the table has overall (see the per-partition limits earlier in this guide); routing and admission control cannot manufacture more capacity for one overloaded key.
- Token-bucket admission control and adaptive capacity/split-for-heat are complementary, not the same mechanism: admission control shapes how many requests routers let through against known table consumption, while adaptive capacity and partition splitting work underneath that to redistribute or divide hot partitions. Neither invents throughput for a key that is intrinsically too hot to split further.
- A leader election during heavy load creates a short window where that specific partition's writes and strong reads are unavailable until the new leader's lease takes effect, even though eventually consistent reads from a healthy follower can typically continue.
- **Q: If one item is overwhelmed, will adaptive capacity fix it automatically?** **A:** It can redistribute capacity and, where beneficial, split a hot key's item collection across more partitions, but a single, truly hot item cannot be divided further; the application still needs caching, write sharding, or a different access pattern for that key.

### CAP theorem, applied precisely

CAP forces a choice between consistency and availability only when the network is partitioned. DynamoDB does not pick one label for every situation; it offers two paths with different trade-offs, selected per request:

| Path | Mechanism | Behavior during a network partition | CAP leaning |
|---|---|---|---|
| Strongly consistent read / write | Must reach the leader and a quorum of the replication group | The side holding a quorum stays consistent and available; a minority side (for example, one isolated AZ) cannot serve these operations until it rejoins | Favors consistency; sacrifices availability for the minority side |
| Eventually consistent read | Any single reachable replica can answer, no quorum needed | Keeps answering from whatever replica is reachable, possibly with stale data | Favors availability over strict consistency |

- Calling DynamoDB simply "AP" is an oversimplification: the quorum-backed path behaves like a CP system for the side that loses the majority, while the single-replica eventual-read path is the AP-leaning option. The service lets the caller pick per request via the consistency setting.
- This mirrors the related PACELC extension to CAP: even with no partition at all, there is still a latency/consistency trade on every request. A strong read must wait on the leader (higher latency, higher cost); an eventual read can be answered by the nearest reachable replica (lower latency, lower cost).
- The same trade-off reappears across Regions in Global Tables. MREC keeps accepting local writes in every Region even if other Regions are unreachable and reconciles conflicts afterward with last-writer-wins: an availability-favoring (AP) choice at the multi-Region level. MRSC requires a write to be confirmed by a majority of the table's Regions/witness before it is acknowledged, so if enough of those become unreachable, writes block: a consistency-favoring choice that trades away availability in that scenario.
- **Q: Is DynamoDB CP or AP?** **A:** Neither exclusively. Its quorum-based write/strong-read path is consistency-favoring and partition-tolerant (unavailable only for the minority side of a partition); its eventually consistent read path is availability-favoring. Choose per operation with the consistency setting, and choose MREC or MRSC for the equivalent trade-off across Regions.
- **Q: How would you explain DynamoDB's scalability in distributed-systems terms?** **A:** Horizontal scale comes from partitioning (independent replication groups, each with its own leader, so unrelated keys scale in parallel); availability comes from multi-AZ quorum replication with leader lease-based failover; consistency is tunable per request by choosing which replica(s) must agree before answering.

## 3. Access-pattern design and a worked model

1. List reads/writes, key inputs, ordering, consistency, item size, frequency, skew, and growth.
2. Choose the authoritative lookup first; then add indexes for alternate access paths.
3. Group related items only when it benefits actual queries or transactional boundaries.
4. Include tenant scope in keys/authorization where required; model retention and unbounded collections.
5. Validate the hottest base-table and index keys, not just total traffic.

### Order example: base key = order ID; customer history = GSI

| Item | PK | SK | GSI1PK | GSI1SK |
|---|---|---|---|---|
| Order metadata | `ORDER#101` | `META` | `CUSTOMER#42` | `ORDER#2026-12-10T09:00:00Z#101` |
| Order line | `ORDER#101` | `LINE#0001` | Not present | Not present |
| Another order | `ORDER#102` | `META` | `CUSTOMER#42` | `ORDER#2026-12-11T09:00:00Z#102` |

- **Order lookup:** `GetItem` with the complete base key; strong reads are available.
- **Order lines:** `Query` for `PK=ORDER#101` and sort-key prefix `LINE#`.
- **Customer history:** `Query` GSI1; only metadata items enter this sparse index. Reads are eventually consistent.
- String sort keys use lexical byte order: use sortable timestamps and zero-pad numbers when numeric ordering is intended. Base-table primary-key changes require deleting/reinserting the item; GSI key attributes can be updated.

Low-level DynamoDB Query request for the customer's December history:

```json
{
  "TableName": "Orders",
  "IndexName": "GSI1",
  "KeyConditionExpression": "#pk = :customer AND begins_with(#sk, :month)",
  "ExpressionAttributeNames": {
    "#pk": "GSI1PK",
    "#sk": "GSI1SK"
  },
  "ExpressionAttributeValues": {
    ":customer": {"S": "CUSTOMER#42"},
    ":month": {"S": "ORDER#2026-12"}
  },
  "ScanIndexForward": false,
  "Limit": 20
}
```

- **Q: Is single-table design mandatory?** **A:** No. It can colocate related entities and reduce round trips, but complicates indexing, ownership, authorization, and evolution. Separate tables can fit independent lifecycles or operational boundaries.
- **Q: How do you model many-to-many or aggregates?** **A:** Use adjacency/membership items or an index for each needed direction. Maintain derived counters/read models with explicit idempotency and staleness; use analytical storage for broad aggregation.
- **Q: What if customer history must immediately show a new order?** **A:** A GSI cannot provide strong reads. Return the committed order/status directly, or redesign the authoritative key/read path; do not pretend a GSI consistency flag solves it.

### Second worked example: aggregation and rollups via GSI and Streams

- **Grouping by a non-key attribute:** create a GSI with `GSI2PK=Category`, `GSI2SK=OrderDate`. Query the GSI for one category, then sum `OrderTotal` in application code; DynamoDB has no server-side `GROUP BY`/`SUM`.
- **Range query:** combine a GSI partition-key match with a sort-key `BETWEEN` to scope the aggregation to a date range, for example all `Electronics` orders in one month.
- **Real-time rollup:** enable Streams on the base table, then use a Lambda consumer to apply each order's delta to a separate `CategorySales` item (`PK=Category`, attributes `TotalSales`, `LastUpdated`) with an atomic `ADD` update expression.
- A Streams-driven rollup is itself a derived read model: it can lag behind the source table and must be rebuilt (replay from a known baseline) if the consumer falls behind retention or double-applies a record.
- **Q: Why not just Scan and sum on demand?** **A:** A Scan reads every item and does not scale with table size; a GSI query/rollup bounds the work to the relevant category, and a Streams rollup avoids repeated aggregation entirely for read-heavy dashboards.

## 4. Reads, expressions, and pagination

### Read lifecycle (GetItem / Query / Scan)

```text
Client request (GetItem / Query / Scan)
    -> IAM authorization (table/index scope; can restrict specific attributes)
    -> Consistency selection: ConsistentRead=false (default) or true (tables/LSIs only)
    -> Optional DAX item/query cache checked for an eligible eventual-consistency request
    -> Key condition, filter, and projection expressions parsed
    -> Items evaluated up to 1 MB or Limit; capacity is calculated and rounded on the evaluated size
    -> FilterExpression applied to the evaluated items
    -> Results, Count/ScannedCount, and LastEvaluatedKey returned to the caller
```

- `GetItem` resolves exactly one item by its complete primary key. `Query`/`Scan` evaluate a key-condition range or the whole table/index and are paginated.
- `ConsistentRead=true` is honored only for the base table and its LSIs; GSIs and Streams always return eventually consistent data regardless of the flag, and requesting it there is rejected.
- DAX intercepts only eligible eventually consistent requests at the cache layer; strongly consistent and transactional reads always pass through to DynamoDB and are not cached.
- **Q: Does a Query go through different authorization than GetItem?** **A:** No. Both resolve IAM authorization and consistency the same way; the difference is that Query addresses a key-condition range (and can target a GSI/LSI) while GetItem addresses one item by full primary key.

| API | Required access path | Main caveat |
|---|---|---|
| `GetItem` | Complete base-table primary key | No index lookup or collection query |
| `Query` | Partition-key equality; optional sort-key condition | Cannot search arbitrary partition keys |
| `Scan` | Evaluates table/index items | Expensive request-path substitute for a missing access pattern |

- `KeyConditionExpression` narrows a Query before reading. `FilterExpression` is applied afterward and cannot replace key conditions.
- Query/Scan evaluate up to **1 MB per page**, or stop earlier at `Limit`; filtering happens after this boundary.
- `Limit` caps items **evaluated**, not matching items returned. `Count` is returned matches; `ScannedCount` is evaluated items before filtering.
- Pass the complete `LastEvaluatedKey` as the next `ExclusiveStartKey`. Continue until the key is absent/empty, even when a page returns zero items.
- A nonempty continuation key does not guarantee more matching results. Treat cursors as opaque; do not use offset pagination.
- Filter and projection expressions reduce returned data, **not** capacity consumed for evaluated items. PartiQL syntax does not turn a poorly keyed lookup into an efficient query.
- **Q: Query or Scan?** **A:** Query for a known key/index access pattern. Scan for controlled administrative work; for bulk analytics, consider PITR export to S3 rather than repeatedly scanning production.
- **Q: Why does a query return no items but still have a cursor?** **A:** The evaluated page was filtered out. Continue with the cursor; stopping on an empty result loses later matches.
- **Q: Can a projection expression lower my table read bill?** **A:** Not for the same evaluated items. A narrower index projection can reduce the size of index entries actually read, which is a different design decision.

## 5. GSI and LSI decisions

| Concern | GSI | LSI |
|---|---|---|
| Key schema | Independent schema; may reuse base-key attributes | Same partition key, alternate sort key |
| Consistency | Eventually consistent, including on MRSC tables | Eventual or strong |
| Lifecycle | Can be added/deleted after table creation | Defined at table creation; cannot be added/deleted independently afterward |
| Provisioned capacity | Own provisioned throughput | Shares table throughput |
| Non-projected attributes | Cannot fetch them from the base table through the index query | Can fetch from the base table at extra read cost/latency |
| Collection constraint | No LSI-style 10 GB collection limit | Base items + all LSI entries for one partition-key value must fit within 10 GB |

- Base-table primary keys are always projected. Choose `KEYS_ONLY`, `INCLUDE`, or `ALL` based on the index's actual consumers.
- GSI keys are not unique. Missing required index-key attributes keep an item out of the index: useful for sparse views such as open orders.
- GSIs also support multi-attribute keys: up to four partition-key attributes and four sort-key attributes. All partition attributes need equality; sort conditions follow the defined left-to-right order without gaps.
- Extra indexes amplify storage/write cost. A hot or under-capacity GSI can backpressure base-table writes, even when the table itself has spare capacity.
- During online GSI creation, check backfill progress, index write consumption/throttling, and key validity before switching traffic. Backfill is not a reason to blindly increase base-table capacity.
- **Q: GSI or LSI for an alternate sort order?** **A:** LSI offers strong reads but must be planned at creation and constrains collection size/splitting. GSI is more flexible but asynchronous and adds independent capacity/cost.
- **Q: Why can the table write succeed but the GSI query miss the item?** **A:** Index propagation is asynchronous, or required index-key attributes are absent. Read the authoritative base item when immediate confirmation is required.

## 6. Read consistency and isolation

- Eventually consistent reads are the default and may be stale. Strong reads reflect prior successful writes at the authoritative consistency scope.
- Tables and LSIs support strong reads; GSIs and Streams do not support `ConsistentRead=true`.
- In MREC Global Tables, a local strong read does not prove remote writes have arrived. MRSC supports strong cross-Region item reads.
- Standard reads are read-committed: no uncommitted item values, but an item can change immediately afterward.
- Strong Query/Scan reads are **not** an atomic multi-item snapshot. Pages and concurrent reads can observe different committed moments.
- Use `TransactGetItems` for an atomic read of a known, bounded set of items where transactional APIs are supported.
- **Q: Does a strong read prevent lost updates?** **A:** No. Another writer can change the item between read and write. Use an atomic update, version condition, or transaction for the required invariant.
- **Q: Can a strongly consistent Scan serve as a point-in-time backup?** **A:** Not by itself. It does not provide snapshot isolation; use supported backup/export mechanisms or a carefully coordinated copy/change-capture process.

## 7. Capacity units and interview calculations

Provisioned capacity is throughput: **1 RCU supports one read unit/second; 1 WCU supports one write unit/second**. On-demand bills read/write request units for consumed work.

| Work | Units consumed |
|---|---|
| Strong read | 1 read unit per 4 KB |
| Eventual read | 0.5 read units per 4 KB |
| Transactional read | 2 read units per 4 KB |
| Standard write | 1 write unit per 1 KB |
| Transactional write | 2 write units per 1 KB |

- Round up at the operation's boundary. `GetItem` rounds its item; `BatchGetItem` rounds each item separately; Query rounds the aggregate size evaluated in that request.
- `BatchWriteItem` rounds each write separately. `UpdateItem` uses the larger of before/after item size, not just the changed attributes.
- Empty reads have a minimum charge. Failed conditional writes can consume capacity without changing state.
- Include GSI writes, transactions, replicas, retry amplification, skew, and headroom—not just base-table average requests.

| Calculation | Result, excluding indexes/replicas/headroom |
|---|---|
| 100 strong reads/s, 6 KB per item | `100 x ceil(6/4) = 200 RCUs` |
| Same workload, eventual reads | `100 x 2 x 0.5 = 100 RCUs` |
| Same workload, transactional reads | `100 x 2 x 2 = 400 RCUs` |
| 100 writes/s, 1.1 KB per item | `100 x ceil(1.1/1) = 200 WCUs` |
| Strong Query reading two 1.5 KB items | Aggregate 3 KB -> 1 read unit |
| Strong BatchGet reading those two items | Each rounds to 4 KB -> 2 read units |

- **Q: Why did a small attribute update cost many WCUs?** **A:** Writes charge for the relevant full item size, not the delta. Split large, independently updated data when the access pattern justifies it.
- **Q: Does filtering 99% of results save 99% of RCUs?** **A:** No. The filtered items were already read. Fix the key/index pattern or use a smaller materialized view.

## 8. Billing modes and warm throughput

| Mode | Fits | Main operational concern |
|---|---|---|
| Provisioned + auto scaling | Predictable demand with measurable utilization | Scaling reacts with delay; reserve burst and failure headroom |
| On-demand | Uncertain/irregular demand or simpler capacity management | Quotas, configured maximums, abrupt peaks, and skew can still throttle |

- Warm throughput describes immediately supportable table/GSI read/write throughput, not a latency guarantee or unlimited capacity.
- For planned peaks, inspect base-table and GSI warm throughput and pre-warm where needed. Proactive increases can incur charges and require time to complete.
- In provisioned mode, warm capacity does not override the provisioned setting. In on-demand mode, configured maximum throughput and account/table quotas can still cap requests.
- **Q: Is on-demand always cheaper?** **A:** No. Compare measured request-unit spend with provisioned utilization and operational effort; item size, consistency, indexes, and replicas dominate the calculation.
- **Q: Can on-demand instantly absorb a 100x spike?** **A:** Do not assume so. Check warm throughput, limits, skew, and downstream capacity; pre-warm or smooth predictable bursts and test the actual traffic shape.

## 9. Physical partitions, hot keys, and throttling

- A logical partition-key value is not the same thing as a physical partition. DynamoDB manages physical placement/splitting.
- Documented physical-partition ceilings are **3,000 read units/s and 1,000 write units/s**; item size/consistency determine request rate. More table capacity cannot make one hot item infinitely scalable.
- Adaptive capacity and split-for-heat can help distribute load. Without LSIs, an item collection can be split by sort-key ranges; LSIs prevent that within-collection split.
- A single hot item cannot be divided. An ever-increasing sort-key write tail can keep new traffic concentrated even after a possible split.
- Shard only when necessary: random shards require read fan-out; calculated shards can target reads but must distribute traffic. Bucket time-series data and plan merges/pagination.
- Diagnose the exception's throttling reason and resource ARN: hot key range, provisioned exhaustion, configured on-demand maximum, or account quota. Check the base table **and every affected GSI**.
- Use CloudWatch capacity/throttle metrics, Contributor Insights where enabled, application tail latency/retries, and online-index metrics during backfill.
- **Q: Why throttle while aggregate capacity is unused?** **A:** Traffic may be concentrated on one item/key range, a GSI may be constrained, or another limit may apply. Identify the resource/reason before raising capacity.
- **Q: How do you handle a hot inventory SKU?** **A:** Use bounded admission and an authoritative conditional reservation. Sharding needs disjoint stock allocations or coordination; random suffixes alone can break stock accounting.

## 10. Writes, concurrency, and transactions

### Write lifecycle (PutItem / UpdateItem / DeleteItem)

```text
Client request (PutItem / UpdateItem / DeleteItem)
    -> IAM authorization (table/index scope; optional attribute/key conditions)
    -> Request validation (primary-key schema, attribute types, item size <= 400 KB)
    -> ConditionExpression evaluated against the current item
    -> Write applied atomically to the item
    -> Synchronous update to any Local Secondary Index entries (same partition as the base item)
    -> Asynchronous propagation to Global Secondary Indexes
    -> Asynchronous Streams record emitted (if Streams is enabled)
    -> Asynchronous replication to Global Tables replicas (if configured)
    -> Consumed capacity and requested ReturnValues returned to the caller
```

- A false `ConditionExpression` raises `ConditionalCheckFailedException`. A conditional write that fails can still consume write capacity, based on the size of the existing or new item.
- `ReturnValues` (`NONE`, `ALL_OLD`, `UPDATED_OLD`, `ALL_NEW`, `UPDATED_NEW`) only controls what is echoed back to the caller; it does not change what is written or its capacity cost.
- LSI entries live in the same physical partition as the base item, so they update as part of the same write and support strongly consistent reads. GSI entries live in independent partitions, so propagation is asynchronous and only ever eventually consistent.
- A successful write response does not guarantee GSIs, Streams, or Global Tables replicas have observed the change yet; design read-after-write paths against the base table, not a derived index or replica.
- **Q: Why can an LSI query see a new item immediately but a GSI query might not?** **A:** The LSI entry is written synchronously in the same partition as the base item. The GSI entry is propagated asynchronously to a separate partition, so there is a short, variable propagation window.

### Single-item correctness

- `PutItem` replaces an existing item with the same key unless guarded by a condition.
- `UpdateItem` can create a missing item; require an existence condition when that is not intended.
- Conditions and updates on an item are atomic. Store/check a version attribute for read-modify-write concurrency; the service does not automatically version every item.
- Atomic counters avoid a separate read, but increment retries are not inherently idempotent.
- **Q: How do you prevent two clients overwriting each other's changes?** **A:** Conditionally update the expected version and advance it atomically. Treat condition failure as a conflict: refresh/recompute or reject, rather than blindly replaying stale state.

### Multi-item invariants and business idempotency

- `TransactWriteItems` / `TransactGetItems`: up to **100 actions and 4 MB**, within one account and Region, where supported.
- A write transaction commits all actions or none. No two actions can target the same item; put the condition on its Update/Put/Delete rather than adding a separate ConditionCheck for that item.
- Transactions have higher capacity cost and can fail on conflicts, conditions, capacity, or invalid inputs. Classify the cause; do not retry a permanent business rejection.
- `TransactWriteItems` client tokens provide **10-minute** retry idempotency after completion; changing parameters with the same token in that window is invalid.
- Longer-lived business idempotency requires a durable operation ID/result record atomically tied to local effects. External payments still need provider idempotency and ambiguous-outcome reconciliation.
- **Q: How do you make a counter/payment command effectively once?** **A:** Record a stable command ID with the local update in a transaction/conditional design; a duplicate returns the recorded outcome. For external effects, reuse the provider key and reconcile timeouts.
- **Q: Should every write use a transaction?** **A:** No. Use an atomic conditional single-item write when it covers the invariant. Transactions are for genuinely multi-item atomicity, not a universal wrapper.

## 11. Batch APIs and retries

| API | Limits | Semantics |
|---|---|---|
| `BatchGetItem` | Up to 100 items, 16 MB response; per-partition limits can also produce partial results | Known base keys; unordered results; not an atomic snapshot |
| `BatchWriteItem` | Up to 25 Put/Delete operations, 16 MB request | No Update or per-item conditions; batch is not all-or-nothing |

- A successful response can contain `UnprocessedKeys` / `UnprocessedItems`; those operations are unfinished.
- Retry only the unprocessed subset with bounded exponential backoff and jitter. Handle full request failures through the SDK/application retry policy as well.
- Include primary keys in projected batch reads so unordered results can be associated with requests. Batch APIs do not query indexes.
- **Q: BatchWrite or TransactWrite?** **A:** BatchWrite for independent bulk Put/Delete operations with partial retries; TransactWrite for atomic, conditional multi-item changes within its limits.
- **Q: Does HTTP success mean a batch completed?** **A:** No. Inspect unprocessed entries and track retry exhaustion explicitly; do not report business success while work remains.

## 12. Streams and the transactional outbox

- Streams captures item-level changes for **24 hours**; choose keys, new image, old image, or both according to consumer needs.
- Records for an item preserve modification order; there is no global cross-shard order. Lambda consumption/retries can process a record more than once.
- Transaction updates propagate gradually to GSIs and Streams. Records from one transaction can interleave with others; do not infer an atomic transaction batch from the stream.

```text
Business items + outbox event in one database transaction
    -> DynamoDB Streams
    -> relay/publisher
    -> idempotent downstream consumer
```

- The outbox removes the local database/publish dual-write gap, not end-to-end exactly-once effects. Use stable event IDs, correct event filtering, and recoverable relay state.
- Monitor iterator age, failures, and discarded records; configure partial batch failure handling, retry age/count, and a recoverable failure destination. Retention bounds the replay window.
- **Q: What if the publisher succeeds then crashes before checkpointing?** **A:** It may publish again. Deduplicate downstream using the event ID and atomically record consumer-local effects.
- **Q: What if consumers fall behind beyond 24 hours?** **A:** Trimmed records are not replayable from Streams. Rebuild/reconcile from durable state or an independently retained event history; prevent gaps during snapshot/change-capture handoff.

## 13. Global Tables and regional recovery

| Concern | MREC | MRSC |
|---|---|---|
| Replication | Asynchronous | Synchronous cross-Region coordination for writes |
| Strong read | Latest local committed state; remote writes may lag | Latest committed item state across replicas |
| Conflicting writes | Last-writer-wins resolution | Evaluated against latest item state; concurrent writes can conflict |
| Topology | Supported replica configurations | Exactly three eligible Regions: three replicas, or two replicas + one witness |
| Transactions | Atomic only in source Region; replicated items may arrive separately | Transaction APIs unsupported |
| TTL / LSI | Available subject to table configuration | Unsupported; GSIs remain eventual |

- Choose the consistency mode at creation; it cannot be changed in place. A witness does not serve application reads/writes.
- MREC local version checks/conditional writes are not global locks. Define ownership or conflict handling before accepting writes in multiple Regions.
- MRSC adds coordination latency and availability dependencies; stronger item consistency is not a multi-item distributed transaction.
- Replication is not a backup against bad writes/deletes. Recovery needs traffic routing, usable replicas, keys/permissions, capacity, writer fencing where relevant, and reconciliation.
- **Q: Which mode should you choose?** **A:** MREC for local-write latency/availability when replication lag and conflict handling are acceptable; MRSC when strong cross-Region item consistency justifies its constraints and coordination cost.
- **Q: Can regional failover promise no lost/double payments?** **A:** Not from routing/replication alone. Account for the selected mode's recoverable data boundary, fence competing writers, reuse payment IDs, and reconcile uncertain external outcomes.

## 14. TTL and DAX caching

### TTL

- TTL uses a Number containing Unix epoch **seconds**, not milliseconds. Expiration makes an item eligible for asynchronous deletion, typically within a few days.
- Until deleted, expired items can still be read/updated. Enforce business expiry in application logic; filtering does not save read capacity.
- The originating TTL deletion does not consume write capacity; MREC replica deletes consume replicated write units. MRSC does not support TTL.
- Handle TTL removals in stream consumers; replica records need not carry the originating TTL service identity.
- **Q: Can TTL enforce an exact session or idempotency deadline?** **A:** No. Check the expiration timestamp before using the item. TTL cleans storage asynchronously; it is not an authorization decision or exact-time scheduler.

### DAX

- Managed cache for repeated DynamoDB reads; item and query caches have distinct behavior. Cache TTL is separate from table TTL.
- Strong/transactional reads pass through to DynamoDB and are not cached.
- Writes through DAX update the item cache after database success; direct table/replicated writes can leave it stale. Item writes do not invalidate cached Query/Scan result sets.
- **Q: DAX or better keys/indexes?** **A:** Fix inefficient access patterns first. DAX helps repeat-read latency/load when staleness and cluster cost are acceptable; it cannot make GSI reads strong or cure write hot spots.

## 15. Security, backup, and migration

- Use workload roles and least-privilege table/index/resource access. Authorization and VPC endpoint reachability are independent.
- At-rest encryption is always enabled: AWS owned key by default, or AWS managed/customer managed KMS keys for the required control model. TLS protects data in transit; KMS permissions and key lifecycle also affect access.
- Validate tenant context at every data boundary; an IAM condition is not an arbitrary row filter for otherwise broad reads.
- PITR provides a configurable **1-35 day** recovery window within available retained history and restores to a **new table**, not an in-place rollback. Check the restorable time bounds; use an appropriate backup strategy for longer retention.
- Recreate/validate IAM access, Streams consumers, TTL/PITR, autoscaling, alarms, and application routing before using a restored table.
- PITR export to S3 avoids consuming table RCUs, but requires PITR and has export/storage costs. It is not a free substitute for operational reads.
- For migrations/read-model rebuilds, establish a snapshot/change-capture boundary, capture concurrent writes, validate counts/checksums/invariants, and cut over with a rollback/reconciliation plan.
- **Q: Are Global Tables enough protection from accidental deletion?** **A:** No. Replication can propagate the error. Maintain backups/PITR and exercise restoration, configuration recovery, and application cutover.
- **Q: How do you store large images/documents?** **A:** Put bytes in S3 and store authorized metadata/object references in DynamoDB. Handle the cross-service write gap with a recoverable workflow; deleting a metadata item does not atomically delete its object.
- **Q: Why can a valid workload role still get AccessDenied?** **A:** Check the actual principal, table/index permissions, resource policies, applicable denies, endpoint policy, and KMS authorization. Authentication alone does not grant access.

## 16. Design and validation checklist

1. State key/index access patterns, rates, skew, item sizes, consistency, and growth.
2. Identify the source of truth, tenant boundary, write owner, and atomic invariant.
3. Calculate base/index/transaction/replication capacity and unit cost.
4. Verify pagination, empty/partial results, concurrency conflicts, and retry idempotency.
5. Test hot items/keys, monotonic tails, GSI pressure, bursts, and replica impairment.
6. Prove stream replay limits, reconciliation, backup restore, and regional recovery.
7. Measure application tail latency, throttling reasons, retry load, iterator age, and cost.
