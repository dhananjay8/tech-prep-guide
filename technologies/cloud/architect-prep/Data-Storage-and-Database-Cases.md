# Data, Storage, and Databases: Architecture Cases

## 1. Azure data and messaging choices

Classify the workload before picking a product: OLTP (relational invariants, joins), analytical/OLAP, time-series, full-text/search, cache, graph, or event stream/log. Then decide strong versus eventual consistency — a workload that needs multi-region writes forces an explicit conflict-handling design regardless of which product you pick.

| Need | Azure option | Interview trade-off |
|---|---|---|
| Relational transactions and PostgreSQL compatibility | Azure Database for PostgreSQL Flexible Server | Zone-redundant HA is an in-Region primary/standby design; cross-Region read replicas are asynchronous and require a deliberate promotion/failback plan. |
| Managed SQL Server semantics | Azure SQL Database or Azure SQL Managed Instance | Select by compatibility, isolation, operational model, and required SQL Server features. |
| Globally distributed key/value or document data | Azure Cosmos DB | Choose partition key, consistency level, and multi-region write strategy together; multi-region writes require conflict and idempotency design. |
| Short-lived cache/session acceleration | Azure Managed Redis for new designs | Cache is not the system of record. Set TTLs, bound memory, tolerate cache loss, and validate clustering/client compatibility. |
| Durable commands/work queues | Azure Service Bus | Queues/topics, sessions, dead-lettering, duplicate detection, and transactions fit enterprise messaging; consumers must remain idempotent. |
| Lightweight event notification/routing | Azure Event Grid | Event delivery is not a durable ordered work queue; handle retries, dead-letter destinations, and duplicate events. |
| High-volume ordered event stream | Azure Event Hubs | Partition-key ordering is per partition; plan consumer checkpoints, retention, and partition capacity. |
| Object and backup storage | Azure Blob Storage | Choose redundancy, immutability, lifecycle, and restore tests from recovery and compliance needs. |

Azure Cache for Redis Basic, Standard, and Premium have a published retirement date of September 30, 2028. Prefer Azure Managed Redis for new designs and verify the current migration/support guidance before proposing a migration.

## 2. Banking and payment ledger

- **Requirements:** durable double-entry records, balanced postings, no duplicate charges, a full audit trail, data residency rules, and clear RTO/RPO targets.
- **Path:** authenticated payment command -> one authoritative ledger transaction -> outbox -> settlement/fraud/notification workers -> reconciliation.
- **Decision:** a relational ledger enforces transactional rules and supports reconciliation queries naturally. Use DynamoDB only if its same-Region transaction model and access patterns genuinely fit a ledger's needs.
- **Ownership:** route every account or ledger partition to exactly one writer, which you can fence off if needed. A transfer that spans two owners needs its own explicit coordination or settlement step.
- **Failure:** plan for duplicates, uncertain outcomes from an external system, a regional failover, and partially completed settlements. Strongly consistent reads alone do not stop two concurrent writes from silently overwriting each other — use transactional or conditional writes.
- **Security:** tokenizing card data reduces exposure, but it is not by itself PCI compliance. Enforce data residency in storage, replication, access, and processing — not just by routing traffic through a particular Region.
- **Audit/tamper-evidence:** write audit and ledger-event logs to object storage with object-lock/immutability (compliance mode) and MFA-protected deletion enabled, and enable data-plane audit logging (not just control-plane/management events) on the ledger's storage and database. None of these alone proves correctness — they establish that a record, once written, cannot be silently altered or deleted, which auditors and regulators specifically look for.
- **Prove:** check that postings balance, that replay is safe, that the old writer is fenced off, how much data a recovery would lose, audit log retention and access, and that reconciliation runs clean before writes resume.
- **Q: Can Global Tables in multi-Region eventual-consistency mode be your active-active source of truth for balances?** **A:** Not safely with plain last-writer-wins. Two conflicting balance updates can silently overwrite each other — use a single owning Region, or a conflict-resolution model built specifically for a ledger.
- **Q: Does multi-Region strong consistency solve a multi-item ledger transaction?** **A:** No. That mode does not support DynamoDB's transaction API — a strongly consistent read across Regions is not the same as an atomic multi-item write.
- **Q: What actually happens during a regional failover?** **A:** Fence the old writer, figure out exactly what data you can safely recover, promote and route to the new owner, reconcile any payment left in an ambiguous state, and only then reopen writes. Switching traffic over is not enough by itself.

## 3. Ride-hailing and location matching

- **Path:** regional API -> matching service -> a Redis geospatial index of nearby drivers -> a durable, conditional assignment -> event/outbox -> notify the rider and driver.
- **Location path:** the driver's phone sends pings -> Kinesis -> updates the index and feeds analytics; durable snapshots let you rebuild the index if it's lost.
- **Decision:** partition drivers by geographic cell and query neighboring cells. Claim a driver and assign a ride with one durable, conditional state change — not just a Redis lock.
- **Failure:** watch for stale positions, duplicate pings, two requests racing to claim the same driver, losing Redis, and hot keys in the stream. A Redis lock alone does not guarantee the assignment is durable and correct.
- **Degrade:** fall back to a bounded, indexed, coarse-location search, or simply reject matching if location data is too stale to trust. Never fall back to a full table scan in this latency-sensitive path.
- **Prove:** test what happens at zone/cell boundaries, with stale or out-of-order updates, with two concurrent claims, during an index rebuild, and measure latency from location update to assignment.
- **Q: How do you avoid assigning the same driver to two rides?** **A:** Update the driver's state/version and the ride assignment atomically where you can, and reject any stale attempt. Send notifications only after the assignment is actually committed.
- **Q: Kinesis or SQS for location pings?** **A:** Kinesis fits well here because it supports replay and several independent consumers reading the same stream in order per shard. SQS is built for distributing work to one consumer, not replaying a shared stream. Either way, you still need your own sequence/freshness checks.

## 4. Gaming leaderboards

- **Requirements:** validated score writes, fast top-N/global/regional/friend queries, rankings that stay reasonably fresh, clear tie-breaking rules, and the ability to rebuild the board if it's lost.
- **Write path:** a trusted score service writes a durable score record and event, which then updates a Redis sorted-set projection. Avoid two unrelated services writing to Redis and DynamoDB independently.
- **Read path:** the leaderboard API serves a cached/versioned top-N snapshot or reads Redis directly; shard regional or per-competition boards and merge their local top-N lists for a global view.
- **Decision:** Redis serves the hot ranking queries; durable records and events let you rebuild it from scratch. Exact global rank and friend-specific queries need extra modeling beyond a simple top-N.
- **Failure:** a single sorted-set key lives on one Redis Cluster hash slot — adding more nodes will not split that one hot key. Cache a snapshot, or explicitly shard the ranking model instead.
- **Prove:** test throughput on the busiest board, how far the projection lags behind writes, a full rebuild, tie-breaking stability, anti-cheat checks, and numeric precision.
- **Q: How do you compute a global top-N across multiple shards?** **A:** Merge each shard's local top-N using the same ordering rules. Decide how stale a snapshot is allowed to be — getting the exact rank of every single player is a much more expensive, different query.
- **Q: Can you pack score and timestamp into a single floating-point number for tie-breaking?** **A:** Only if you've proven the range and precision are safe. Prefer explicit, deterministic tie-break rules instead — unbounded arithmetic can silently merge two genuinely different values.

## 5. Large-scale log analytics

- **Path:** raw logs -> S3 -> a bounded Glue or batch ETL job -> compact, partitioned Parquet files -> Glue catalog -> Athena.
- **Decision:** use Athena for historical and ad hoc queries. Reach for OpenSearch or CloudWatch Logs when you need fast operational search and the extra cost is justified.
- **Cost:** prune unneeded partitions and columns, compact small files, set a budget per query, and use partition projection where the layout is predictable. More partitions is not automatically better.
- **Worked tiering example:** a plausible lifecycle for this data is a short hot window in standard storage, an infrequent-access tier for roughly the following year, and a deep-archive tier for long-horizon retention beyond that — for example, 90 days in a standard/infrequent-access tier, migrating to an archive-instant-retrieval tier for up to a year, then to a deep-archive tier for multi-year compliance retention. Treat these day/duration boundaries as illustrative and confirm whether your policy measures object age cumulatively or per-tier before relying on the exact numbers.
- **Failure:** plan for delayed or missing logs, malformed schemas, a growing pile of small files, sensitive fields that shouldn't be queryable by everyone, and archived data that isn't immediately accessible.
- **Security:** protect the central log bucket, scope down who can query it and see results, encrypt it, and enforce retention or immutability where required.
- **Prove:** measure bytes scanned per query, query latency, storage and retrieval cost, how fresh the ETL output is, access controls, and that your expected log sources are all actually showing up.
- **Q: Are S3 server access logs a complete audit record?** **A:** No. Delivery is best-effort and can be delayed or dropped. Turn on CloudTrail data events where you need a real audit requirement, and define exactly what's covered and for how long.
- **Q: Can Athena query objects sitting in Glacier Deep Archive right away?** **A:** No. Restore the archived objects first, using a table/engine setup that actually supports it. Keep data you query often in a tier you can reach immediately.

## 6. URL shortener and redirects

- **Requirements:** fast redirects at a very high read-to-write ratio, unique short codes, and resistance to someone guessing or scanning through codes.
- **Path (write):** generate a code -> a conditional DynamoDB put (code -> destination URL) -> return the short URL. **Path (read):** `GET /{code}` -> cache -> DynamoDB -> redirect.
- **Decision:** a simple, monotonically increasing counter (encoded, e.g. base62) is easy to reason about and collision-free. A random code resists scanning better, but needs a conditional write with a collision check and retry.
- **Caching:** cache popular redirects at the CDN or in memory, since reads vastly outnumber writes. Cache invalidation only matters for the rare edit or delete.
- **Failure:** plan for write collisions on a random code (retry with a new code), one single key getting hammered with reads, and an expired or deleted link — give it a clear, consistent "not found" response.
- **Prove:** measure the write collision rate, read latency and cache hit ratio, how resistant the system is to code scanning, and what happens on an expired link.
- **Q: 301 or 302 redirect?** **A:** Use 302 whenever the destination can change or expire and every request must recheck it. Use 301 only for a genuinely permanent mapping — browsers and CDNs cache it aggressively, making it much harder to walk back later.
- **Q: How do you stop someone scanning through every possible short code?** **A:** Make the code space large enough that scanning is impractical, rate-limit lookups, and return the exact same response for a missing code as for a deleted one, so nobody can tell the difference.

## 7. Online database schema migration

- **Requirements:** change a production database's schema (add a column, split a table, change a type) without taking the application offline or losing data.
- **Pattern — expand, migrate, contract:** **Expand** — add the new column/table alongside the old one; deploy application code that writes to both. **Migrate** — backfill historical data in bounded batches, and verify the old and new data match. **Contract** — once every reader has switched to the new shape and the backfill is verified, stop writing to the old column/table and remove it.
- **Decision:** never ship a change that both adds a column and makes the application require it in the same deployment — that forces a single atomic cutover and loses your rollback path. Keep each step independently deployable and independently reversible.
- **Failure:** a long-running backfill can lock rows or saturate IOPS — run it in small batches, off peak if needed, and monitor replica lag. A rollback mid-migration must not silently reintroduce data written only to the new shape.
- **Prove:** test that the app works correctly while both the old and new shapes exist at once, that the backfill is idempotent (safe to rerun), and that you can roll back any single step without losing data written during that step.
- **Q: Why not just run the migration in one maintenance-window transaction?** **A:** A single large transaction holds locks for the whole duration, which does not scale to a large table and still has to go offline for the window. Expand/migrate/contract keeps the system online and each step small and reversible, at the cost of more deployments.
- **Q: What's the biggest real-world mistake in this pattern?** **A:** Treating "the backfill job finished" as proof the data is fully consistent. Always verify old and new data actually match (via a checksum or sampled comparison) before the contract step removes your only way back.

## 8. Azure data-store choice

- **Requirements:** a team is picking a primary database for a new service and the honest answer is "it depends on the access pattern," not a single universal recommendation.
- **Decision:** choose **Cosmos DB** when you need single-digit-millisecond latency at very high, globally distributed scale, a flexible/schema-less document or key-value model, and multi-region writes — a classic fit is high-velocity IoT telemetry ingestion or a global, low-latency API. Choose **Azure SQL Database** when you need strong relational guarantees, complex joins/transactions, and your team already knows T-SQL — a classic fit is an internal line-of-business app or anything with real relational invariants. Choose **PostgreSQL Flexible Server** for the same relational needs when you want open-source portability, specific Postgres extensions, or you're migrating an existing Postgres workload.
- **Trade-off:** Cosmos DB's throughput model is provisioned (or billed) per physical partition, so a poorly chosen partition key can throttle one hot tenant/key even while the account-level graph looks fine — plan the partition key around your actual access pattern, not convenience. Relational databases give you strong consistency and rich queries by default, but don't scale writes horizontally the way Cosmos DB does without extra work (read replicas, sharding).
- **Failure:** picking Cosmos DB for a workload that's fundamentally relational (deep joins, ad hoc reporting queries, strict multi-row transactions) usually means reimplementing relational logic in application code. Picking a relational database for a workload that needs massive, globally distributed, low-latency writes usually means fighting the database's natural scaling model.
- **Prove:** validate the choice against your actual query patterns (not a simplified demo), your real latency SLO, and your real write-distribution/locality needs — not just a generic "NoSQL is for scale" rule of thumb.
- **Q: Can you just default to Cosmos DB for everything since it scales so well?** **A:** No. If your workload needs relational joins, ad hoc analytical queries, or strict multi-row transactional invariants, a relational engine is usually the better fit, and Cosmos DB's scaling strengths won't offset the cost of reimplementing relational behavior yourself.
- **Q: Azure SQL or PostgreSQL Flexible Server — how do you actually decide?** **A:** Existing team skills (T-SQL vs. Postgres), licensing preference, specific extension needs (Postgres has a richer open-source extension ecosystem), and whether you're migrating an existing workload from one engine or the other usually settle it faster than a feature-by-feature comparison.

## 9. Azure Cosmos DB hot partition

- **Requirements:** a multi-tenant SaaS container is provisioned at 20,000 RU/s and still returns 429 (throttled) responses during peak hours for a subset of tenants, while overall account-level RU consumption graphs show headroom.
- **Path:** identify the partition key (commonly tenant ID). Confirm that RU/s is enforced per *physical* partition, not just at the container/account level, and that a handful of large tenants are concentrated on the same physical partition(s).
- **Decision:** redesign the partition key to a higher-cardinality, more evenly distributed value — for example, a composite of tenant ID plus a sub-entity or hash suffix — so no single tenant's traffic can saturate one physical partition. This needs a new container and a data migration, since you can't change a partition key in place.
- **Trade-off:** splitting one tenant across keys can increase query fan-out and change the scope of atomic transactions. Validate access patterns and invariants before migration.
- **Interim mitigation:** apply a per-tenant rate limit to protect fairness. Increasing provisioned RU/s may temporarily help if the physical partition has unused capacity, but a single hot key remains bounded by its partition's limit.
- **Failure:** simply raising the container's RU/s as a "fixed it" response adds cost without solving anything — the hot tenant's traffic is still bound to the same physical partition's 10,000 RU/s ceiling.
- **Prove:** reproduce the hot-partition pattern in a test environment with synthetic tenant load, confirm per-partition RU metrics (not just the container aggregate) show the imbalance, and validate the new partition key's distribution against production-representative tenant traffic before migrating.
- **Q: Why does the account-level RU graph look fine while a tenant is being throttled?** **A:** Account/container RU metrics are summed across every physical partition. One hot partition can be fully saturated and throttling while every other, under-used partition keeps the aggregate number looking healthy. Always check per-partition metrics when investigating throttling, not just the aggregate.
- **Q: Is doubling RU/s ever a legitimate short-term fix for this?** **A:** It can buy a little time by raising the hot partition's share of a larger pool in some autoscale configurations, but it does not raise the fixed 10,000 RU/s ceiling of the one physical partition serving the hot key. It's a stopgap, not a fix — the partition-key redesign is still required.

## 10. Governed AWS data lake

- **Path:** producers -> S3 data zones -> Glue catalog/Lake Formation governance -> Athena query -> consumer results.
- **Security:** grant required Lake Formation, IAM, resource-sharing, and encryption permissions; scope access to datasets and supported fine-grained policies.
- **Failure:** validate data quality, schema evolution, query/result-bucket access, restore, and replay.
- **Trap:** shared metadata alone is not data authorization; audit the actual query and storage access.
- **Q: A consumer sees a table but cannot query it—why?** **A:** Catalog sharing, Lake Formation permissions, IAM, S3/result-bucket access, and KMS authorization must all align for the actual caller.

## 11. Data replication semantics

### Synchronous replication

- The write is acknowledged after the configured synchronous replicas confirm it.
- Can provide zero-RPO behavior for a defined failure scope, but does not imply zero RTO or protect against every logical/correlated failure.
- Adds latency; limited by distance.
- Examples: RDS Multi-AZ synchronous standby within a Region; DynamoDB MRSC Global Tables in supported configurations.
- Aurora Global Database write forwarding is not synchronous cross-Region replication: writes are forwarded to the primary Region, which remains the source of truth.

### Asynchronous replication

- Primary acknowledges after local write; replica catches up.
- Lower latency for writes.
- Risk of some data loss on failover.
- Examples: RDS cross-Region read replicas, S3 Cross-Region Replication, DynamoDB MREC Global Tables, and Aurora Global Database replication.

For DynamoDB Global Tables, MREC is the default asynchronous mode; MRSC has distinct topology and service constraints. Do not describe all Global Tables as having identical last-writer-wins or strong-consistency behavior.

### Snapshot / point-in-time

- Periodic backups restored in DR Region.
- Simplest, oldest data.

---

## 12. Multi-region data ownership

### Partitioning user traffic

```text
User in Europe           User in North America
   │                            │
   ▼                            ▼
Route 53 geolocation / latency routing
   │                            │
   ▼                            ▼
eu-west-1                   us-east-1
```

### Conflict resolution

When the same record can be written in two Regions, choose:

| Strategy | How |
|---|---|
| **Partitioned ownership** | Each Region owns a subset of entities/users |
| **Last writer wins** | DynamoDB Global Tables MREC mode; verify suitability for the data model |
| **Operational conflict queue** | Manual review of divergent writes |
| **CRDT / merge functions** | Domain-specific resolution (rare) |

Staff point: **Active-active is not free.** It requires conflict handling, idempotency, and often data model changes.

---

## 13. AWS data and storage replication

| Service | Single AZ | Multi-AZ | Cross-Region |
|---|---|---|---|
| **EC2** | User-managed | Auto Scaling across AZs | AMI/backup replication |
| **EBS** | Internal replication within one AZ | No native cross-AZ | Snapshots copied to another Region |
| **S3** | One Zone-IA and other single-AZ classes | Regional storage classes span AZs | Cross-Region Replication (CRR) |
| **RDS** | Optional | Multi-AZ synchronous standby | Read replicas or snapshots |
| **Aurora** | Six storage copies across three AZs | Native | Aurora Global Database |
| **DynamoDB** | AWS-managed multi-AZ durability | Native | Global Tables (MREC or MRSC) |
| **EFS** | One Zone file systems | Regional file systems span AZs | EFS replication, AWS Backup, or DataSync as appropriate |
| **ElastiCache** | Optional | Multi-AZ with replicas | Global Datastore (Redis) |
| **ALB** | Deployed in enabled AZs | Cross-zone routing enabled by default | Pair with Route 53 / Global Accelerator |
| **NLB** | Deployed in enabled AZs | Cross-zone routing is configurable; check its default and per-target-group settings | Pair with Route 53 / Global Accelerator |

---

## 14. AWS service-specific backups

| Service | Backup Mechanism | Notes |
|---|---|---|
| **EBS** | Snapshots (incremental, stored in S3) | Cross-Region copy for DR |
| **RDS** | Automated backups + snapshots | PITR within retention window |
| **Aurora** | Automated backups + snapshots | Copy or configure backups for cross-Region recovery and test restore duration |
| **DynamoDB** | On-demand/PITR backups | Configure the supported point-in-time recovery window |
| **S3** | Versioning, protected backups, optional replication | Replication is not backup; delete-marker replication is not enabled by default |
| **EFS** | AWS Backup | Incremental backups to another Region |
| **EC2** | AMIs + EBS snapshots | Rebuild in another AZ/Region |
| **Multi-service** | AWS Backup | Centralized backup policies across accounts/Regions |

---

## 15. Aurora data internals and recovery

Aurora separates compute from storage. Its storage layer replicates across **six copies in three AZs** automatically.

```text
Compute (Primary + up to 15 Read Replicas)
   │
   ├── Write requests go to storage layer
   │
   └── Storage layer (6 copies, 3 AZs)
          ├── 4/6 write quorum
          └── 3/6 read quorum
```

- **Aurora Global Database**: one writable primary Region and up to 10 read-only secondary Regions (subject to engine/version limits). Replication is asynchronous and typically under one second, but lag and failover data loss are workload-dependent.
- Regional failover promotes a secondary; actual RPO and RTO depend on replication lag and the tested end-to-end recovery process.
- **Aurora Serverless v2**: on-demand scaling of compute; storage layer remains distributed.

### Aurora vs RDS vs DynamoDB

| Concern | Aurora | RDS | DynamoDB |
|---|---|---|---|
| Engine | MySQL/PostgreSQL compatible | MySQL/PostgreSQL/Oracle/SQL Server/MariaDB | Proprietary NoSQL |
| Storage replication | 6 copies across 3 AZs | Depends on engine; Multi-AZ for standby | 3 copies across 3 AZs |
| Scaling | Read replicas, Serverless v2 | Vertical + read replicas | Horizontal, pay-per-request |
| Cross-Region | Global Database (async) | Read replicas / snapshots | Global Tables |
| Best for | Relational workloads needing high throughput | Traditional managed relational | Key-value / document at scale |

---

## 16. Data residency and recovery

- Some data must remain within a specific country/Region.
- Use region-restricting SCPs and other applicable controls to limit resource creation; geolocation routing selects traffic destinations, not where data is stored.
- Store backups in the same jurisdiction; avoid accidental cross-Region replication.
- Audit with CloudTrail and AWS Config to detect resources created outside approved Regions.

---
