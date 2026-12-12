# Cassandra: Production Operations and Scalability

## 1. Mental Model

Operating Cassandra is a continuous process, not a one-time setup: repair, compaction, capacity and topology changes all need ongoing attention, because the storage engine's write-fast/merge-later design pushes real work into the background instead of the write path.

```text
Six terms to keep straight:
Partition key    -> placement and routing
Clustering cols  -> order within a partition
CommitLog        -> crash recovery
Memtable         -> in-memory write/read structure
SSTable          -> immutable on-disk table data
Compaction       -> merge SSTables, safely clean obsolete data
```

---

## 2. Recovery and Common Failure Scenarios

### 2.1 Node crashes after CommitLog append but before memtable flush

On restart, Cassandra replays the CommitLog to rebuild mutations not yet flushed to SSTables — this is why the CommitLog exists alongside the memtable. The amount of acknowledged data that can be lost depends on the CommitLog sync mode and whether the relevant log data reached durable storage.

### 2.2 A replica is down during a write

The coordinator still attempts the mutation against the full replica set; the client write can succeed if enough replicas acknowledge at the chosen CL. If a replica is unavailable, a hint may be stored for later delivery. If the replica misses writes beyond the hint window, repair is needed to reconcile it.

### 2.3 Write timeout

A write timeout means the coordinator did not receive enough acknowledgements in time — some replicas may already have applied the mutation. Do not assume the operation failed everywhere; use deterministic primary keys and idempotent mutation semantics where possible, avoid blind retries for non-idempotent counter increments, and reconcile business state if the outcome matters.

### 2.4 Delete followed by a long replica outage

If a replica misses a tombstone and stays down beyond `gc_grace_seconds`, the tombstone may be purged from other replicas before the stale node returns — old data can then reappear during repair. This is why tombstone retention and repair scheduling must be designed together (see [02-Write-Path-and-Storage-Engine](/Users/dhananjay.patil/Documents/dhananjay/tech-prep-guide/system-design/databases/cassandra/02-Write-Path-and-Storage-Engine.md)).

### 2.5 Snapshot and restore

Replication is not backup. Use snapshots and an appropriate backup policy, copy snapshots off the cluster/failure domain, and regularly test restores into a controlled environment — a snapshot only protects against operator mistakes and logical corruption if the backup is independent and restorable.

---

## 3. Performance and Capacity

### 3.1 Write performance depends on

- CommitLog device throughput and sync policy.
- Memtable allocation and flush pressure.
- Replica count and cross-node/DC network latency.
- Requested consistency level and time to required acknowledgements.
- Compaction I/O and pending compaction backlog.
- Partition skew and hot keys.
- Garbage collection, CPU and disk queue depth.

### 3.2 Read performance depends on

- Number of replicas contacted and consistency level.
- Data-center locality.
- Number of SSTables considered per partition.
- Bloom filter effectiveness.
- Key/row cache behavior and OS page cache.
- Tombstones and expired cells scanned.
- Partition size and result size.
- Disk and network latency.

### 3.3 Compaction pressure and bulk loads

A large backfill can create many SSTables quickly. Even after incoming writes stop, compaction can keep consuming CPU and disk I/O — do not call the cluster "idle" until compaction backlog and storage utilization return to normal. For planned bulk loads, change compaction/flush or replica settings only under a controlled, reversible plan; never disable replication without understanding the failure exposure and reload plan.

### 3.4 Partition sizing and hot partitions

A cluster can have evenly distributed token ownership while still having a hot partition — one customer or conversation can receive most of the traffic even if its hash is well distributed to one node. Mitigations:

- Add a time bucket or sub-partition key.
- Add a deterministic shard/bucket suffix for a very high-volume entity.
- Split oversized entities into multiple queryable partitions.
- Change the query model and merge results in the application.

Every mitigation changes read complexity — design and test the write/read trade-off rather than applying a bucket blindly.

---

## 4. Horizontal Scaling and Topology Changes

### 4.1 Adding nodes

Add nodes with the appropriate DC and rack configuration. Cassandra assigns token ranges and streams the required replica data to the new node. Monitor streaming, compaction, repair state and client latency during the operation. Capacity planning must include the temporary resource use of bootstrap/rebalance, not just steady-state storage. Adding nodes solves cluster-wide capacity needs — it does not fix a single hot partition without also changing the key design.

### 4.2 Decommissioning a node

The node streams its data to the nodes that will own the affected ranges/replicas, changing token ownership and replica placement. Ensure the remaining cluster has enough capacity and can still meet replication requirements. Monitor streaming and cluster health; prefer a planned decommission over abruptly terminating a node.

---

## 5. Operational Commands and Monitoring

### 5.1 Useful `nodetool` commands

```bash
nodetool status
nodetool tablestats keyspace_name table_name
nodetool compactionstats
nodetool tpstats
nodetool netstats
nodetool repair keyspace_name
nodetool flush keyspace_name table_name
nodetool drain
```

| Command | Answers |
|---|---|
| `status` | Which nodes are up, normal, joining, leaving or moving |
| `tablestats` | Partition, SSTable, read/write and table-level statistics |
| `compactionstats` | Is compaction pending or actively running |
| `tpstats` | Are thread pools backed up or rejecting work |
| `netstats` | Is streaming or inter-node traffic active |
| `repair` | Reconcile replicas for token ranges |
| `flush` | Flush memtables to SSTables |
| `drain` | Prepare a node for shutdown by stopping native transport and flushing relevant state |

Confirm command availability and exact output for the installed release.

### 5.2 Metrics to monitor in production

- Read/write latency percentiles and timeout rates.
- Per-node CPU, heap, GC pause time, memory pressure.
- Disk space, disk latency, throughput, SSTable count.
- Pending compactions and compaction throughput.
- CommitLog sync latency and pending flushes.
- Dropped messages, thread-pool pending tasks, rejected work.
- Hints pending/age, repair progress, node availability.
- Tombstones scanned, Bloom-filter false positives, cache hit rates.
- Per-tenant/per-partition traffic skew where measurable.

### 5.3 Garbage collection impact

Long GC pauses can delay replica responses and make a node appear unavailable to peers. Large heaps can increase pause times depending on the collector and workload, and memory pressure affects memtables, caches and request handling. Use the supported JVM configuration for the release, inspect GC logs, and correlate pauses with node timeout events. Do not blindly increase heap — leave memory for the OS page cache and off-heap structures (Bloom filters, for example, are off-heap in current implementations).

### 5.4 Disk space during compaction

Compaction reads old SSTables and writes new ones before the obsolete files can be deleted; for some compactions, temporary disk usage can approach or exceed the size of the inputs being compacted. Low disk space can stop compaction and put a node at risk. Keep free-space headroom based on the compaction strategy and largest SSTables, not just current data size.

---

## 6. Driver-Side Concerns

### 6.1 Pagination

Use clustering columns to define a stable order within a partition, and use the driver's paging state rather than reading an unbounded partition into application memory. Treat paging state as opaque and bind it to the query and authorization context. For cross-bucket pagination, the application may need to merge results from multiple partitions. Avoid offset-style pagination patterns that require scanning and discarding earlier rows — Cassandra has no efficient `OFFSET` equivalent.

### 6.2 Prepared statements

Prepared statements let Cassandra parse and prepare a CQL statement once and reuse it with different bind values, reducing repeated parsing and making parameter binding safer. Drivers generally cache prepared statements, but an application should prepare once rather than re-preparing on every request. Use bind markers for values — never build CQL by concatenating user input.

### 6.3 Speculative execution

A driver may send an extra request to another eligible replica if the first request appears slow, reducing tail latency when one replica is unusually slow — at the cost of extra work, since more than one replica may execute the read. Use it selectively and tune it based on the observed latency distribution and cluster capacity; it does not fix hot partitions, poor query design, or consistently overloaded nodes.

---

## 7. Hard Gotchas

- Adding nodes rebalances cluster-wide capacity; it does not fix one hot partition without a key-design change.
- Compaction backlog from a bulk load can outlast the load itself — "writes stopped" does not mean "cluster is idle."
- Low disk headroom is a compaction risk, not just a storage-capacity concern — some compactions need temporary space close to the input size.
- Cassandra has no efficient offset-based pagination; always page via driver paging state and clustering order, never by skip-and-discard.
- Speculative execution trades extra replica work for lower tail latency — it masks a slow replica, it does not fix the underlying cause.
- A graceful `nodetool drain` (stop accepting work, flush, then shut down) is different from a sudden crash, which relies on CommitLog replay on restart.

## 8. Staff-Level Interview Sound Bites

- "Scaling Cassandra horizontally rebalances cluster-wide capacity via token streaming — it is not a fix for a single hot partition; that needs a key-design change."
- "Disk headroom during compaction is a correctness and availability concern, not just a cost line item — running out of space mid-compaction can stall a node."
- "GC pauses in Cassandra are a distributed-systems problem, not just a JVM tuning problem — a long pause on one replica makes peers think it is unavailable."
- "Prepared statements plus bind markers are the baseline; speculative execution is the tail-latency safety net on top, not a substitute for good data modeling."

## 9. Quick Reference

| Item | Practical reference |
|---|---|
| Most common cluster-wide scaling action | Add nodes -> token range reassignment -> streaming |
| Decommission effect | Streams owned data out, changes token/replica ownership |
| Key `nodetool` commands | `status`, `tablestats`, `compactionstats`, `tpstats`, `netstats`, `repair`, `flush`, `drain` |
| Pagination mechanism | Driver paging state + clustering order, never offset/skip |
| Query-plan safety | Prepared statements with bind markers, never string-concatenated CQL |
| Tail-latency tool | Speculative execution (extra request to another replica on a slow first response) |
