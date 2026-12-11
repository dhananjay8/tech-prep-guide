# Azure Cosmos DB and Data Platform

## 1. Cosmos DB partitioning model

- Every item belongs to a **logical partition**, identified by the partition key value; logical partitions are mapped onto **physical partitions**, which Cosmos DB manages and splits automatically as data/throughput grow.
- For a standard full logical partition key, the storage limit is 20 GB; a physical partition supports up to 10,000 RU/s. Hierarchical partition-key prefixes can span full logical partitions; they do not remove the limit for one full key value.
- Pick a partition key with high cardinality and even access distribution (for example a composite/synthetic key) to avoid a hot partition; a low-cardinality key (for example tenant ID for a tenant with disproportionate traffic) can throttle long before the account-level RU budget is exhausted.
- Cross-partition (fan-out) queries work but cost more RU and add latency versus a single-partition query filtered on the partition key; design the most common query patterns to stay within one partition where possible.
- **Q: Why would a container throttle (429s) even though total provisioned RU/s looks sufficient?** **A:** Throughput is enforced per physical partition, not just at the account/container level. A skewed partition key concentrates requests on one physical partition, which throttles at its own RU ceiling even while other partitions, and the aggregate RU/s figure, have headroom.

## 2. Internal replication architecture: replica-sets, quorums, and partition-sets

Microsoft has published a description of Cosmos DB's internal replication design; treat this as documented engineering background, not a customer-facing SLA term.

- A **physical partition** is materialized as a **replica-set**: a self-managed, dynamically load-balanced group of replicas spread across fault domains within a region. The replica-set runs a replicated state-machine protocol to keep the partition's data highly available, durable, and consistent.
- Replica-set membership is **dynamic**, fluctuating between a minimum (`NMin`) and maximum (`NMax`) replica count as failures occur and recover; as membership changes, the protocol reconfigures the size of the read and write quorums needed to commit.
- A write is durably committed once it reaches a **majority quorum** of the replica-set — this is the same local-region majority-write mechanism referenced earlier for Session/Eventual/Consistent-Prefix levels ("replicated to a minimum of three replicas in a four-replica set").
- For a **multi-region-write** account, the set of replica-sets for the same logical partition across all write regions forms a **partition-set**. Cosmos DB runs a **two-level nested consensus protocol**: one level operates within a single replica-set to commit a write locally, and a second level operates across the partition-set to establish a global commit order across regions — this is the mechanism underlying the tentative-vs-confirmed write behavior and the `crts` conflict-resolution timestamp described earlier.
- **Q: Is a Cosmos DB "quorum write" the same mechanism regardless of consistency level?** **A:** The local-replica-set majority write happens for every write regardless of consistency level (even Eventual consistency writes durably to a majority of the four local replicas); what changes between consistency levels is the **read** path — whether a read consults one replica or a quorum of replicas — and, for multi-region-write accounts, how the partition-set-level consensus reconciles cross-region ordering.
- **Q: Why does replica-set membership matter for an availability conversation?** **A:** Because `NMin`/`NMax` is dynamic, the system can keep committing writes at a (temporarily smaller) majority quorum while a failed replica regenerates, rather than blocking entirely; this is the mechanism that lets Cosmos DB tolerate individual replica failures without an operator-visible outage, distinct from the account-level regional failover story.

## 3. Consistency levels and their RU cost

| Level | Guarantee | Read cost vs. baseline |
|---|---|---|
| Strong | Linearizable; reads always see the most recent committed write | Reads from a quorum of replicas (2 of 4) — roughly double the RU of a single-replica read |
| Bounded staleness | Reads lag writes by at most K versions or T time, configurable | Also reads from a quorum of replicas — roughly double the RU of a single-replica read |
| Session (default) | Within a single client session, read-your-writes, monotonic reads | Single-replica read |
| Consistent prefix | Preserves transactional-batch visibility/order while permitting lag; not a global ordering contract for unrelated single-item writes | Single-replica read |
| Eventual | No ordering guarantee; lowest latency | Single-replica read |

- Strong consistency supports accounts spanning multiple regions with **one write region**. Writes synchronously replicate across participating regions, increasing latency and potentially reducing availability; strong consistency is not supported with multi-region writes.
- Session is the default and the right choice for most applications: it gives the end user read-your-own-writes behavior without the quorum-read RU/latency cost of Strong or Bounded Staleness.
- **Q: Why does choosing Strong consistency roughly double read costs?** **A:** Strong and Bounded Staleness satisfy their guarantee by reading from a quorum of replicas (2 of 4) rather than one, so the RU charge for that read is correspondingly higher than Session/Consistent Prefix/Eventual, which read from a single replica.
- **Q: Is Session consistency safe for a multi-device user (same user, two devices)?** **A:** Session consistency guarantees read-your-writes within the same session token; two separate devices/sessions by default do not share a session token, so one device may not immediately observe a write from the other unless the session token is explicitly propagated between them.

## 4. Multi-region writes and conflict resolution

- A **single-region-write** account has one write owner. Replication is asynchronous for weaker consistency levels; Strong requires synchronous cross-region replication, with dynamic quorum behavior for eligible configurations.
- A **multi-region-write** account accepts writes in every region you've added; each region commits locally with its own quorum, then asynchronously resolves conflicts for the same item written concurrently in different regions.
- Satellite-region writes are tentative until reconciled in the hub region; hub-region writes are immediately confirmed. The confirmation timestamp `crts` orders multi-write change-feed records; it is **not the default last-writer-wins field**. Default LWW uses `_ts`; the NoSQL API can use a configured numeric conflict-resolution path. Deletes win delete conflicts.
- Custom merge procedures/conflict feeds are NoSQL API options with configuration restrictions. A successful write or an immediate reread does not prove that an asynchronously conflicting write cannot later win.
- **Q: Does multi-region write mean every region is immediately consistent for the same item?** **A:** No. Concurrent versions reconcile asynchronously; an immediate reread can still see a tentative value. Model business-safe merging or single-writer ownership when losing one update is unacceptable.
- **Q: Why might last-writer-wins be the wrong default for a shopping cart?** **A:** It silently drops one side's update with no application-level merge; for additive/mergeable data (items in a cart), a custom conflict resolution procedure that merges both writers' changes is usually more correct than discarding one write entirely.

### Regional failover

- A single-write-region account changes its write region through manual failover or configured automatic failover priorities. An added read region cannot independently accept writes until promoted.
- Multi-region writes allow local writes in configured write regions, with asynchronous conflict handling; they do not support Strong consistency.
- SDK endpoint discovery and retries must handle the new write region. Treat a timed-out write as an uncertain outcome: check durable state and retry idempotently instead of assuming it never committed.
- Define recovery expectations from the consistency level, replication state, and failure scope. Do not promise zero data loss merely because another region exists.
- **Q: Does adding a read region guarantee writes continue during a primary-region outage?** **A:** No. The account needs a failover that promotes a write region, or multi-region writes configured in advance. Test SDK recovery and data correctness in either design.

## 5. Change feed and TTL

- **Latest-version change feed** exposes inserts and updates ordered per logical partition, but not every intermediate version or hard delete. Consumers checkpoint and handle duplicate processing.
- **All versions and deletes** mode captures intermediate changes and deletes within its retention window; verify continuous-backup prerequisites, API/SDK support, and release status before choosing it.
- **TTL** counts seconds from the item's last modification and requires container-level TTL to be enabled for item overrides. Expired items disappear from query results before physical background deletion finishes. Provisioned accounts use leftover RUs for deletion; serverless accounts are charged RUs for TTL deletes.
- **Q: Does the change feed capture deletes?** **A:** Latest-version mode does not. Use a soft-delete update or a supported all-versions-and-deletes configuration; explicitly validate TTL deletion handling and retention.

## 6. Request Units and capacity modes

| Mode | Billing | Fits |
|---|---|---|
| Provisioned throughput (standard) | Pay for RU/s provisioned per container/database, whether used or not | Predictable, steady workloads |
| Autoscale | Provisioned RU/s scales automatically between 10% and 100% of a configured max, billed for the highest RU/s used in each hour | Variable/unpredictable workloads where manual scaling would lag demand |
| Serverless | Pay only for RU actually consumed, no provisioned minimum | Spiky, low-average-utilization, or dev/test workloads |

- RU cost for an operation depends on item size, indexing policy, query complexity, and consistency level, not just operation type; a point read (by ID and partition key) is the cheapest common operation, while a cross-partition query with aggregates is one of the more expensive ones.
- Reducing the indexing policy to only the paths actually queried lowers both storage and the RU cost of writes, since every indexed path is updated on write.
- **Q: Is serverless always cheaper than provisioned throughput?** **A:** Only below the utilization level where provisioned capacity's flat-rate RU/s costs less than serverless's per-RU consumption pricing; for a steady, well-utilized workload, provisioned (ideally with reservations) is typically cheaper, while serverless fits intermittent or unpredictable usage.

## 7. Cosmos DB vs. other Azure data stores

| | Cosmos DB | Azure SQL Database | PostgreSQL Flexible Server | Azure Managed Redis |
|---|---|---|---|---|
| Model | Multi-model (SQL/document API most common; also Mongo, Cassandra, Gremlin, Table APIs) | Relational, T-SQL | Relational, PostgreSQL-compatible | In-memory key-value/cache |
| Scaling | Horizontal via partitioning, subject to key/throughput quotas | Tier-dependent compute/read scaling; elastic pools share resources | Vertical plus read replicas | SKU-dependent clustering/sharding |
| Consistency | Five tunable levels, global distribution built in | Strong (ACID, single region unless configured otherwise) | Strong (ACID, single-region primary) | No durable consistency guarantee by default (cache) |
| Multi-region writes | Yes, with asynchronous conflict resolution; no Strong | Geo-replication/failover groups use one writable primary | One writable primary; async cross-region replicas | Active geo-replication on supported configurations; conflict semantics matter |
| Fits | Globally distributed, high-scale, flexible-schema workloads needing low-latency multi-region access | Transactional workloads needing strong relational guarantees and SQL tooling | Transactional workloads wanting open-source/PostgreSQL compatibility | Caching, session state, leaderboards, rate limiting |

- **Q: When would you pick Cosmos DB over Azure SQL for a transactional workload?** **A:** When the workload needs horizontal scale beyond what vertical scaling and read replicas comfortably provide, global low-latency access from multiple regions with tunable consistency, or a flexible/evolving schema; keep Azure SQL/PostgreSQL when the workload fits a single-region relational model with complex joins/transactions across many tables, where Cosmos DB's partition-scoped transaction model is a worse fit.
- **Q: Can Cosmos DB fully replace a cache like Redis?** **A:** Not usually for the same purpose. Cosmos DB is a durable database with RU costs per operation; a cache exists specifically to avoid repeated database round-trips, so the two are typically used together (Redis in front of Cosmos DB or another database) rather than one replacing the other.

## 8. Workload-to-database decision framework

1. **Classify the workload:** transactional (OLTP), analytical (OLAP), caching/session, search, time-series/telemetry, or graph/relationship-heavy.
2. **Classify the consistency need:** does correctness require strong/linearizable reads, or is read-your-writes/eventual acceptable for better latency and cost?
3. **Classify the scale/distribution need:** single-region moderate scale, or global low-latency access and effectively unbounded horizontal scale?
4. **Map to a database family**, not a specific product, first: relational, document, key-value/cache, wide-column, search index, time-series, or graph; then select a service that matches the workload and access pattern.
5. **Validate against operational concerns:** backup/restore model, failover behavior, observed tail latency under the actual partition key distribution, and cost per operation at the expected scale, not just the advertised capability.
- **Q: Why classify by database family before naming a specific product?** **A:** It grounds the decision in the access pattern and consistency requirement, rather than choosing a product before understanding the workload.

### Azure data service selection

| Workload need | Starting service | Decision point |
|---|---|---|
| Managed SQL Server relational database | Azure SQL Database | Choose for database-scoped managed SQL when required features and compatibility fit |
| Broader SQL Server instance compatibility | Azure SQL Managed Instance | Use when instance-level features justify its larger operational and capacity footprint |
| Full SQL Server or OS control | SQL Server on Azure VMs | Choose only when compatibility or control needs outweigh VM-level operations |
| PostgreSQL relational workloads | Azure Database for PostgreSQL Flexible Server | Plan zone HA, read replicas, and cross-region recovery separately |
| Globally distributed NoSQL access | Azure Cosmos DB | Model partition key, consistency, RU budget, and conflict behavior together |
| Cache and in-memory data structures | Azure Managed Redis | Define cache loss, staleness, eviction, and failover behavior |
| Data warehouse and integrated analytics | Synapse Analytics or Microsoft Fabric | Compare workload model, supported SQL/Spark features, capacity model, and governance before standardizing |
| Managed Spark engineering and ML | Azure Databricks | Plan cluster/compute lifecycle, governance, and consumption costs |
| Time-series, logs, and interactive telemetry queries | Azure Data Explorer | Choose ingestion, retention, and query patterns; it is not an OLTP store |
| Full-text, vector, or hybrid search | Azure AI Search | Design index freshness, retrieval quality, access controls, and capacity |

Pick by workload and access pattern rather than by product breadth. A lake or warehouse does not replace the operational database, and a search index should be rebuildable from an authoritative source.

## 9. Request Unit cost mechanics worked example

- A **1 RU** is defined relative to a concrete operation: a point read (fetch by ID and partition key) of a 1 KB item costs 1 RU. A write of that same 1 KB item costs roughly 5 RUs with indexing off, more with default automatic indexing enabled, since every indexed property adds write cost.
- Worked sizing: at 1,000 RU/s provisioned, that is 3.6 million RU available per hour. For 1 KB items, that supports roughly 3.6 million point reads per hour, or roughly 720,000 writes per hour (3.6M / 5), in the same provisioned capacity — reads and writes are not interchangeable 1:1 against a shared RU budget.
- Cross-partition queries, aggregates, and large result sets cost meaningfully more RU than a point read; a query that must fan out across many physical partitions and aggregate results can easily cost 10-100x a single point read for the same logical amount of data returned.
- **Q: If 1,000 RU/s supports 3.6 million point reads/hour, does it also support 3.6 million writes/hour?** **A:** No. Writes cost roughly 5x a same-size read (more with indexing), so the same 1,000 RU/s budget supports roughly 720,000 writes/hour, not 3.6 million; always compute read and write capacity separately against the RU budget, not interchangeably.

## 10. Hard Cosmos DB gotchas

- The free tier gives the first 1,000 RU/s and 25 GB storage free for the lifetime of the account (not a trial), but only on one account per subscription and only for provisioned/autoscale throughput; usage beyond that threshold bills at standard rates on the same account.
- Autoscale billing is based on the **highest RU/s the system scaled to within each hour**, not the average; a brief spike to the configured max for even a few minutes bills that entire hour at the higher rate.
- Changing the default consistency level on an account requires restarting application SDK instances to pick up the new default; an application that cached an old consistency setting at startup will not see the change until it is recycled.
- A logical partition key choice cannot be changed after container creation without a full data migration (create a new container with the new partition key and reload data); this is one of the most expensive mistakes to discover late in a project.
- The indexing policy default indexes every property; for write-heavy containers with many properties, explicitly excluding unqueried paths from the indexing policy is one of the highest-leverage RU optimizations available and is frequently skipped.

## 11. Staff-level interview sound bites

- "A Cosmos DB RU is a normalized currency for CPU, IOPS, and memory — the moment you see 429s with RU/s headroom at the account level, the question is never 'do I need more throughput,' it's 'which physical partition is actually hot.'"
- "Strong consistency isn't off the table for multi-region Cosmos DB — it's off the table for multi-region *writes*. A single-write-region account with Strong still works across regions; it just pays for synchronous cross-region replication on every write."
- "Last-writer-wins is the default conflict policy for a reason — it's safe for data where one version legitimately should overwrite another, and actively wrong for anything additive like a cart or a counter, which needs a custom merge procedure instead."
- "The partition key decision is the one Cosmos DB decision you don't get to revisit cheaply — everything else (consistency level, indexing policy, throughput mode) can be changed after the fact; the partition key effectively can't."
- "TTL deletion isn't instant and isn't free on serverless — items disappear from queries the moment they expire, but physical deletion is a background job that competes for RU just like any other write."

## 12. Quick reference: Cosmos DB limits and costs

| Fact | Value |
|---|---|
| Logical partition storage limit | 20 GB |
| Physical partition throughput limit | 10,000 RU/s |
| Free tier | First 1,000 RU/s and 25 GB, lifetime of the account, one account per subscription |
| 1 KB point read cost | 1 RU |
| 1 KB write cost (indexing off) | ~5 RU |
| Consistency levels | 5 (Strong, Bounded Staleness, Session, Consistent Prefix, Eventual) |
| Strong/Bounded Staleness read cost vs. others | Roughly 2x (quorum read vs. single-replica read) |
| Autoscale billing basis | Highest RU/s reached in each billing hour |
| Max TTL value | 2,147,483,647 seconds (~68 years) |

Treat these as interview-grade approximations; verify exact current values and pricing in Microsoft Learn documentation before quoting them in a production design.

## 13. PostgreSQL Flexible Server: HA, replicas, and geo-recovery

| Configuration | Protection | Recovery time | Data-loss boundary |
|---|---|---|---|
| Zone-redundant HA | Primary and synchronous standby in different zones of one region | Automatic failover; measure recovery and client reconnect time | Zero expected loss of committed data for covered failures |
| Same-zone HA | Primary and synchronous standby in one zone | Automatic recovery for covered server failures | Protects committed data for covered failures, not a full zone loss |
| Cross-region read replica | Asynchronous replica in another supported region | Detect failure, promote deliberately, reconnect clients | Writes not yet replicated/replayed can be lost |
| Geo-redundant backup | Backup data and transaction logs copied asynchronously to the paired region | Provision and restore a new server; includes regional capacity availability | Latest restorable data copied to the recovery region |

- HA uses a synchronous standby, not a DynamoDB-style quorum with an extra voting replica. Clients use the same server name after HA failover, but existing connections and transactions can be interrupted.
- Planned HA failover also causes a brief interruption. Use bounded retries with jitter, sensible connection pools, and idempotent handling of uncertain transaction outcomes. Failover can exceed 120 seconds; do not treat that number as an upper bound.
- Cross-region replicas are not automatically promoted. Plan promotion, connection routing or supported virtual endpoints, writer fencing, reconciliation, and failback.
- Configure geo-redundant backup at server creation where supported. Geo-restore creates a new server; recovery depends on asynchronously copied backups and logs, not only backup frequency.
- **Q: What is the RPO if the entire region fails?** **A:** In-region HA does not cover that failure. Use the cross-region replica's recoverable state or the geo-backup's restore boundary, and agree who accepts any data loss before recovery.
- **Q: Does HA remove the need to handle broken database connections?** **A:** No. The hostname can stay the same while connections break. Reconnect, retry only safe operations, and check uncertain outcomes before repeating a write.

## 14. Blob Storage redundancy and account failover

| Option | Copies and replication | Failure protection / access | Annual durability floor |
|---|---|---|---|
| LRS | Three copies in one datacenter | Drive/node/rack failures; not full datacenter loss | 11 nines |
| ZRS | Synchronous copies across three availability zones | Zone failure without changing the account's primary region | 12 nines |
| GRS | LRS primary; asynchronous copy to an LRS secondary in the paired region | Regional recovery through account failover; no direct secondary reads | 16 nines |
| GZRS | ZRS primary; asynchronous copy to an LRS secondary | Zone availability plus regional recovery through failover | 16 nines |
| RA-GRS / RA-GZRS | Same replication as GRS/GZRS | Adds read-only access through the secondary endpoint before failover | 16 nines |

- Durability measures protection against data loss, not application availability or recovery time. Check region, account, and feature support; the geo-replication destination is service-defined, not an arbitrary region choice.
- RA- secondary reads can be stale; an object missing there may simply not have replicated yet. Writes still target the primary until account failover changes the primary region.
- Supported planned failover waits for synchronization while both regions are available. Unplanned failover can lose unreplicated writes; inspect Last Sync Time and obtain approval for the recovery boundary.
- Account failover updates service endpoint DNS. Clients must tolerate interrupted requests and refresh connections; failback and re-establishing geo-redundancy are separate steps whose behavior depends on the failover type.
- Replication is not a backup against accidental deletion or corrupt writes. Add appropriate versioning, soft delete, immutability, or backups, and test recovery.
- **Q: Is GZRS always the right choice over GRS?** **A:** Choose it when availability during a primary-region zone failure matters enough to justify the cost. Both provide asynchronous geo-replication; neither alone guarantees zero-loss regional recovery.
- **Q: Does RA-GRS let the application write to the secondary?** **A:** No. It adds secondary reads only. Writes require the primary or an account failover that changes the primary.
- **Q: Are geo-redundant copies usable without any recovery action?** **A:** RA- variants support direct secondary reads. Other designs need failover or restore for regional recovery; having a copy is not proof that the application's recovery target is met.

## 15. Azure storage and data-transfer choices

| Need | Starting service | Decision point |
|---|---|---|
| Object storage, media, backups, and data lake files | Blob Storage; use Data Lake Storage Gen2 features when hierarchical namespace is needed | Choose tier, redundancy, lifecycle, access controls, and restore strategy |
| Persistent VM block storage | Azure Disk Storage | Match performance and zone support to the workload |
| Managed SMB/NFS file shares | Azure Files | Verify protocol, identity, network, and tier support |
| High-performance enterprise NFS/SMB | Azure NetApp Files | Validate capacity, performance tier, and cost against workload needs |
| Centralized backup and restore | Azure Backup | A successful backup is not proof of a tested restore or achieved RTO |
| Large offline data migration | Azure Data Box | Plan device logistics, service availability, and final synchronization |
| Scripted transfer to or within Azure Storage | AzCopy | Treat it as a transfer utility; orchestrate consistency, retries, and cutover separately |
