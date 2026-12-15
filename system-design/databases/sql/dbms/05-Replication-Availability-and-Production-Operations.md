# SQL: Replication, Availability and Production Operations

## 1. Mental Model: Copies Are Only One Part of HA

```text
Write -> authoritative primary -> local transaction/log
-> configured replication acknowledgement -> client

Replica -> receive log -> persist log -> replay/apply -> serve eligible reads

Primary failure -> detect -> select eligible replacement
-> fence old writer -> promote -> route/reconnect -> recover uncertain requests
```

HA also needs failure-domain separation, safe election, spare capacity, client retries and tested recovery. A healthy process is not the same as successful application requests.

## 2. Replication Mechanisms and Acknowledgements

| Strategy | Mechanism | Useful benefit | Cost/risk |
|---|---|---|---|
| Primary/replica | One writer, followers copy/replay | Simple ordering and read scale | Primary bottleneck; lag and failover |
| Asynchronous | Commit does not wait for replica progress | Lower latency, less coupling | Stale reads and acknowledged-write loss on failover |
| Synchronous | Commit waits for configured replica condition | Reduce data loss in stated failure model | Replica/network failure can block commits |
| Semi-synchronous | Wait for an intermediate acknowledgement | Middle ground | Receipt is not necessarily apply/read visibility |
| Multi-primary | Multiple accepted writers | Local write access | Conflicts, ordering and uniqueness coordination |
| Consensus-based | Quorum agrees on log/leadership | Strong ordered replication | Majority and network round trips required |

### 2.1 Receive, persist and apply are different positions

- Primary log position, replica receive position, durable flush position and replay position can differ.
- MySQL semi-sync acknowledgement indicates receipt and relay-log logging/flushing according to the documented protocol, not that the SQL applier completed the transaction.
- Semi-sync timeout/fallback policy matters: a system that falls back to async does not retain the same loss guarantee throughout an outage.
- PostgreSQL synchronous standby settings and `synchronous_commit` distinguish acknowledgement points; `remote_apply` additionally waits for replay.
- State replica count, placement, persistence/apply point, fallback policy and promotion policy before promising an RPO.
- Physical replication copies storage/log state; logical replication transports logical changes. Logical schema/DDL, sequence and dependency handling need explicit planning.

### 2.2 Replica lag and application freshness

```text
Order commits on primary at log position L.
Replica has replayed only L-100.
Client reads replica -> order missing, despite successful commit.
```

- Route correctness-sensitive confirmation/balance reads to the authoritative primary, or wait for a supported committed-position fence.
- Read-your-writes routing must survive pool changes, regional routing and failover.
- Track lag in time, bytes/log position and apply throughput; zero receive lag does not imply zero replay lag.
- Admission policy should reject or reroute replicas exceeding freshness limits explicitly, not silently serve success-shaped stale results.
- A frozen lag metric or idle primary can make simplistic “seconds behind” misleading.

### 2.3 Read-heavy versus write-heavy design

- Read-heavy: authoritative writer plus replicas/caches for stale-tolerant work; critical reads remain fenced.
- Write-heavy: reduce indexes/log amplification and hot-row contention; shard when single-primary capacity is genuinely exhausted.
- Multi-region: assign a home writer per entity if business rules permit; global strong ordering pays cross-region latency.
- Multi-primary does not eliminate conflicts; define resolution, identity allocation and consistency scope.

## 3. CAP, Consistency and Quorums

### 3.1 Correct CAP reasoning

- CAP concerns a distributed system **during a network partition**.
- C: linearizable/single-copy behavior respecting completed operations.
- A: every request to a nonfailed node receives a valid response.
- A partition can force affected operations to wait/fail to preserve C, or respond with weaker/stale data to preserve A.
- Partition tolerance is not a setting that removes network failures. “Pick any two forever” is an inaccurate design rule.
- Single-copy SQL avoids inter-replica coordination but can fail with its host/network; calling it CA is not an HA architecture.
- ACID consistency and transaction serializability do not automatically prove distributed linearizability.

### 3.2 Product comparison without permanent labels

| Deployment | State the actual contract |
|---|---|
| MySQL/PostgreSQL primary/replica | Primary write authority, sync/async commit, freshness and promotion policy |
| MongoDB replica set | Read concern, write concern, read preference, election and partition side |
| Cassandra | RF, read/write consistency level, local/global DC scope and repair |
| DynamoDB | API/table/index/region support and chosen consistency; global-table mode matters |
| Elasticsearch | Primary/replica durability, active copies and near-real-time search visibility separately |
| Distributed SQL | Per-range/tablet consensus plus transaction isolation/coordination |

Neither MongoDB majority writes alone nor an ACID label specifies every read's freshness. Elasticsearch refresh delay is not simply replication lag.

### 3.3 Consistency vocabulary

| Guarantee | Meaning |
|---|---|
| Eventual | With updates stopped and communication/reconciliation working, replicas converge |
| Read-your-writes | A client sees its own successful changes |
| Monotonic reads | A client does not move back to older versions |
| Causal | Dependencies appear in causally valid order |
| Linearizable | Each operation appears atomic between call and response, respecting real time |
| Serializable | Transactions have an equivalent serial execution |
| Strict serializable | Serializable transactions also respect real-time order |

DNS propagation/cache expiry is a familiar eventual example, not a promise of a universal maximum lag. Eventual consistency alone supplies no fixed staleness bound.

### 3.4 Quorum working example

For a simple fixed replica set, `N=3`, `W=2`, `R=2`: every write set and read set intersects because `R+W>N`.

- Write A+B; read B+C -> B is common.
- A majority is `floor(N/2)+1`.
- Intersection alone does not prove linearizability: membership, version ordering, read protocol, conflicts and acknowledgement meaning also matter.
- Raft/Paxos majority agreement is not merely reading any R values and choosing the largest timestamp.
- Typical SQL HA does not expose Cassandra-like per-statement R/W knobs.

## 4. High Availability, Failover and Disaster Recovery

### 4.1 Failure-domain design

- Spread copies across independent hosts/racks/zones, while considering correlated network/storage/control-plane failures.
- Consensus needs majority placement: three voting members across three zones can tolerate one unavailable member/zone under the assumed independence.
- Two copies alone do not supply safe automatic quorum election during arbitrary partitions.
- Surviving nodes need capacity to handle failure traffic plus replay/recovery.
- Fencing ensures the old primary cannot write. DNS/proxy changes alone leave direct or stale connections dangerous.
- Failback needs catch-up and role/ownership checks; do not reconnect an old divergent primary as authoritative.

### 4.2 RPO/RTO and complete recovery time

| Term | Meaning |
|---|---|
| RPO | Maximum business-acceptable loss of committed data |
| RTO | Maximum acceptable recovery/service-restoration time |
| HA | Continue/recover service through expected component failures |
| DR | Recover from major site/region/media/logical-data loss |
| PITR | Restore base backup plus logs to a target point |

Illustrative RTO budget: detection 20 s + eligibility/fencing/promotion 30 s + reconnect/retry 20 s = 70 s before additional recovery/backlog delays. Measure the full application path, not only promotion.

- Synchronous replication can target no acknowledged-write loss for specified failures; it does not guarantee this for arbitrary correlated loss or unsafe promotion.
- Async regional replication accepts a tail-loss risk. Document eligible failover lag and business reconciliation.
- Availability SLO measures successful, correct requests within latency targets; read freshness can be part of correctness.

### 4.3 Backups and PITR

```text
Take engine-consistent base backup + record log boundary
-> archive continuous WAL/binlog without gaps
-> store protected, encrypted off-host copies
-> restore to isolated system
-> replay to target time/position before bad change
-> validate invariants/data -> controlled cutover
```

- Replicas also replay accidental deletes and corrupt business writes; they are not historical backups.
- Include full/incremental backups where supported, retention, keys, access controls and off-region/residency policy.
- Test restores and log continuity regularly. A successful backup job is not proof of recoverability.
- Point-in-time recovery can require reconciling legitimate writes after the bad event.
- Back up schema, roles/configuration and recovery-critical metadata as appropriate.

## 5. MySQL and PostgreSQL Deployment Choices

| Technology | Core mechanism | Not the same as |
|---|---|---|
| MySQL traditional replication | Source binlog -> relay log -> replica apply; usually async | Automatic sharding |
| MySQL Group Replication | Group membership, ordered delivery/certification; single/multi-primary modes | NDB storage |
| MySQL InnoDB Cluster | InnoDB + Group Replication + MySQL Shell administration, commonly Router | Horizontal partitioning of one dataset |
| MySQL NDB Cluster | Distributed data nodes, management nodes, SQL/API nodes | Ordinary InnoDB primary/replica |
| PostgreSQL physical streaming | WAL stream to standbys | Splitting a table into subsets |
| PostgreSQL logical replication | Logical row changes/publications/subscriptions | Automatically replicating every DDL/schema dependency |
| PostgreSQL table partitioning | Local physical child tables/rules | Replication or automatic sharding |

### 5.1 NDB architecture

```text
Application -> SQL/API node -> distributed data-node partitions/replicas
Management nodes -> configuration and cluster administration
```

- NDB is a shared-nothing storage engine with partitioned and replicated data; replica groups synchronize writes within its protocol.
- SQL/API nodes execute/access data; management nodes are not the normal data-storage hop.
- Evaluate transaction patterns, SQL/DDL feature support, memory/disk requirements, network latency and operational model.
- InnoDB's clustered B-tree/redo/undo explanation is not an explanation of NDB internals.
- NDB, Group Replication and ordinary async replication have different acknowledgement, recovery and scaling contracts.

## 6. Production Tuning and Operational Safety

### 6.1 Diagnose before changing capacity

| Symptom | Investigate | High-value response |
|---|---|---|
| CPU spike | Expensive SQL, scans/joins, plan change, concurrency | Reduce work, fix statistics/indexes, bound admitted work |
| Memory spike | Per-query sorts/hashes, connections, old snapshots | Bound concurrency, tune per-operation budget, fix long transactions |
| Disk I/O spike | Cache misses, checkpoints, compaction/rebuild, large scans | Separate workloads, tune flushing/maintenance, improve access path |
| Network spike | Replication/CDC/backups, fan-out, huge rows/results | Bound transfer/query volume and background bandwidth |
| Lock waits | Long holders, hot rows, DDL and deadlocks | Shorten transactions, consistent order, avoid hot invariants |
| Pool exhaustion | Slow transactions, idle sessions, request retries | Bounded pools/timeouts/backpressure; fix occupancy cause |
| Replica lag | Generation rate versus receive/apply capacity | Remove competing work, improve replay, enforce freshness policy |
| Disk growth | WAL slots/binlogs, bloat, undo, temporary files | Fix retention consumer/cleanup safely; reserve recovery space |

- Per-operation memory multiplies: 100 concurrent queries x two 64 MiB sort/hash operations is roughly 12.5 GiB before other memory and parallel-worker effects. It is an illustration, not a hard engine budget.
- Larger connection pools can increase contention/context switching and worsen latency.
- Use deadlines, bounded retries/backoff with jitter, priority/admission control and load shedding with explicit errors.
- More timeout duration can increase queues; shorter timeout without bounded retries can create a retry storm.
- Latency after the burst may remain high while maintenance and replication catch up.

### 6.2 Online migrations and maintenance

- Expand -> backfill in bounded batches -> validate -> switch reads/writes -> contract after compatibility window.
- Check metadata/DDL locks, index-build disk/headroom, replication lag and rollback requirements.
- “Online” does not mean zero blocking or zero I/O. PostgreSQL concurrent index creation has restrictions and failure cleanup; MySQL online DDL capability depends on operation.
- Update statistics after material data changes; monitor autovacuum/purge, oldest transactions, checkpoints and log retention.
- Use workload isolation for batch exports, analytics, backups and rebuilds.
- Alert on end-to-end error/latency, lock/pool occupancy and restore readiness, not merely process health.

## 7. CDC, Outbox, Read Models and Analytics

```text
Business transaction -> business rows + outbox event in same commit
-> log/CDC or publisher -> broker -> idempotent consumer
-> search/cache/warehouse/projection -> freshness monitoring
```

- Outbox prevents the database-commit/message-publish dual-write gap. It does not guarantee one-time delivery to every downstream system.
- Publisher crash after send but before marking can duplicate delivery; consumers deduplicate by event ID and enforce version/order rules.
- CDC needs offsets/LSNs/binlog positions, delete semantics, schema evolution, log retention, lag alerts and rebuild procedures.
- Backfill and change-stream boundaries must prevent stale snapshots overwriting newer events.
- Materialized views/read models need refresh consistency, staleness policy and reconciliation; they are not maintenance-free caches.
- OLTP primary owns authoritative state; columnar warehouse often serves large reports via CDC.
- A read replica can isolate some queries but is not automatically a warehouse; heavy reports can hurt apply/HA readiness.

## 8. Hard Gotchas

- Receipt, durable persistence, apply and client-visible freshness are different milestones.
- A promoted replica with an unknown log tail can lose acknowledged async commits.
- Changing DNS does not fence an old primary.
- Replication is neither backup nor independent write scale.
- "Up" database with exhausted pools/locks can still violate availability SLOs.
- More memory per query may exhaust the host when concurrency multiplies.
- CDC/outbox does not imply end-to-end exactly-once execution.

## 9. Staff-Level Interview Sound Bites

- "HA is safe authority transfer plus recovery capacity and client behavior, not just a replica count."
- "I state the acknowledged log position and failure model before quoting RPO."
- "Read scale requires an explicit freshness contract."
- "Backups protect history; replication protects some current-copy failures."

## 10. Quick Reference

| Need | Recall |
|---|---|
| Failover safety | Eligible copy, fencing, promotion, reconnect, unknown-outcome handling |
| Replica freshness | Receive/flush/apply positions plus application fence |
| Recovery proof | Restore drill, continuous logs, validated invariants and measured RTO |
| Consensus majority | `floor(N/2)+1`; placement matters |
| PostgreSQL maintenance | VACUUM, ANALYZE, oldest snapshots/XID age and slot-retained WAL |
| InnoDB maintenance | Undo purge, checkpoint/redo pressure, binlog retention and replica apply |
| Product configuration | Verify acknowledgement/fallback, DDL capability and feature defaults for deployed version |
