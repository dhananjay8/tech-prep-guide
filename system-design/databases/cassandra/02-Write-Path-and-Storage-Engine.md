# Cassandra: Write Path and Storage Engine

## 1. Mental Model

Cassandra uses an LSM-tree-based storage engine designed to make writes fast by avoiding in-place updates to large on-disk structures.

A replica stores a mutation in two local places:

1. **CommitLog** — an append-only write-ahead log on disk, used to recover mutations after a crash.
2. **Memtable** — an in-memory, sorted structure for the table, serving recent writes without waiting for a flush.

When a memtable is flushed, Cassandra writes an immutable **SSTable** to disk. Over time many SSTables accumulate; **compaction** merges selected SSTables, resolves older values and tombstones, and writes new SSTables.

```text
Incoming mutation on one replica
             |
             +----------------------+
             |                      |
             v                      v
        CommitLog                 Memtable
      (append-only)            (in-memory, sorted)
             |                      |
             |                      | flush
             |                      v
             |                  SSTable files
             |                      |
             |                      | compaction
             |                      v
             |                New SSTable files
             |                      |
             +---- recovery         +---- read path
```

CommitLog = recovery log. Memtable = in-memory write structure. SSTables = durable, immutable table-storage files. They are related but not interchangeable.

### 1.1 LSM-tree mechanics: a worked example

"Log-structured merge-tree" means every change is appended as a new, immutable, sorted run, and a background process periodically merges those runs. Follow one partition (`user_id = 42`) through writes, a flush, a delete and a compaction to see exactly why:

1. **`T1`:** `INSERT INTO users (user_id, name, age) VALUES (42, 'Alice', 30)`. This is appended to the CommitLog and applied to the active memtable. Nothing is on disk as an SSTable yet — a crash right now recovers purely from the CommitLog.
2. **Flush:** the memtable fills up and flushes. Cassandra writes **SSTable-1** holding `user_id=42 -> {name='Alice'@T1, age=30@T1}`. The memtable is now empty; the matching CommitLog segment can eventually be recycled.
3. **`T2` (later):** `UPDATE users SET age = 31 WHERE user_id = 42`. This is a brand-new cell, not an in-place edit — it goes to the CommitLog and a fresh memtable. When that memtable flushes, Cassandra writes **SSTable-2** holding `user_id=42 -> {age=31@T2}`. SSTable-1 is untouched, still on disk, still saying `age=30`.
4. **`T3` (later still):** `DELETE name FROM users WHERE user_id = 42` writes a **tombstone** for the `name` cell. Once flushed, **SSTable-3** holds `user_id=42 -> {name=TOMBSTONE@T3}`.
5. **A read right now** for `user_id=42` must check all three SSTables (plus any current memtable content) and reconcile by timestamp: `age` resolves to `31` (T2 beats T1's `30`), `name` resolves to "deleted" (the T3 tombstone beats T1's `'Alice'`). One logical row, three files to check — this is **read amplification**, and it only grows as more SSTables accumulate for the same partition.
6. **Compaction** later merges SSTable-1, SSTable-2 and SSTable-3 into **SSTable-4**: it keeps `age=31@T2` and drops the superseded `age=30@T1` outright, and it keeps the tombstone (so a replica that missed the delete still learns about it) until `gc_grace_seconds` has passed, at which point the tombstone and the `name` value it hides are both dropped for good.

No existing SSTable is ever edited in place — every change is a new, immutable, sorted append, which is what makes writes cheap (no seek-and-overwrite) and reads progressively more expensive until compaction catches up and collapses the runs back down. That trade-off, stated exactly like this, is the core of what "LSM-tree storage engine" means in an interview answer.

---

## 2. End-to-End Write Lifecycle

### 2.1 Textual flow

```text
APPLICATION / DRIVER
      |
      | INSERT / UPDATE / DELETE
      v
COORDINATOR NODE
      |
      | 1. Parse request and determine the partition key
      | 2. Hash partition key -> token
      | 3. Find replica set using keyspace strategy + snitch
      v
SEND MUTATION TO REPLICAS
      |
      +--------------------+--------------------+
      |                    |                    |
      v                    v                    v
   REPLICA 1            REPLICA 2            REPLICA 3
      |                    |                    |
      v                    v                    v
  Append to            Append to            Append to
  CommitLog            CommitLog            CommitLog
      |                    |                    |
      v                    v                    v
  Apply to             Apply to             Apply to
  Memtable             Memtable             Memtable
      |                    |                    |
      v                    v                    v
  Send ACK             Send ACK             Send ACK
      \                    |                    /
       \                   |                   /
        +------------------+------------------+
                           |
                           v
                COORDINATOR CHECKS CL
                           |
                           v
                  CLIENT SUCCESS / ERROR

     Asynchronously, on each replica:
       Memtable flush -> immutable SSTables
       Compaction -> merged SSTables
```

### 2.2 Step by step

1. **Client sends a CQL mutation.** A token-aware, DC-aware driver may send the request directly to a node owning one of the target replicas; any other node can still act as coordinator.
2. **Coordinator identifies replicas.** It reads the partition key, hashes it to a token (commonly via `Murmur3Partitioner`), uses token metadata and the keyspace replication strategy to find the replica set, and uses snitch topology to respect DC/rack placement. There is no single "master" replica — Cassandra is peer-to-peer.
3. **Each replica writes to CommitLog and memtable.**
   - **CommitLog append:** sequential, shared across tables on that node (not one log per table); protects writes not yet flushed to SSTables.
   - **Memtable update:** in-memory, sorted; holds inserts, updates and tombstones; local to the replica — the coordinator does not write all replica data into its own memtable.
4. **Replica acknowledges** once its local write conditions are met.
5. **Coordinator checks the consistency level** and returns success once enough acknowledgements arrive — it does not wait for every replica unless the CL requires it.
6. **Background work** (flush, compaction) happens later and does not block the client response.

### 2.3 What makes a write durable: `commitlog_sync`

| Mode | Meaning | Trade-off |
|---|---|---|
| `periodic` | CommitLog is fsynced on a timer; writes can be acknowledged before the next sync | Lower latency; a crash can lose recently acknowledged writes not yet synced |
| `batch` | Cassandra waits for CommitLog fsync before acknowledging | Stronger local durability, more latency and I/O |
| `group` | Available in some releases/configurations; groups writes around a sync window | Amortizes fsync cost; verify support for the deployed release |

`periodic` is commonly the default, often with a sync period around 10 seconds — verify the actual `cassandra.yaml` for the deployed release rather than hard-coding this assumption.

Keep these distinct:

- **Replica accepted the mutation** — appended to CommitLog and applied to memtable.
- **CommitLog durable on local disk** — depends on the fsync policy.
- **Client write succeeded** — coordinator received enough acknowledgements for the requested CL.
- **SSTable created** — happens later during flush.
- **Compaction completed** — happens later still.

A client acknowledgement does not mean flush and compaction have completed.

### 2.4 Coordinator consistency check

```text
RF=3, write CL=QUORUM

Replica 1 ACK  -----+
Replica 2 ACK  -----+----> 2 of 3 ACKs -> coordinator returns success
Replica 3 ACK  -----+       (third replica may still be completing)
```

A write timeout means the coordinator did not get enough acknowledgements in time — it does **not** prove no replica applied the mutation. The outcome can be unknown to the client; design retries around idempotency and timestamps rather than blind retries.

### 2.5 Hinted handoff

If a replica is unavailable during a write, the coordinator may store a hint (when hinting is enabled and storable) — a temporary record of the mutation to replay when the target returns.

- Hints are best-effort and time-bounded.
- Hints reduce the inconsistency window but do not replace anti-entropy repair.
- Hints belong to the write path, not the normal read path.
- An outage longer than the configured hint window leaves missed data that requires repair.

Worked example: RF=3 (Node A, Node B, Node C), write at `CL=QUORUM`. Node C is down. The coordinator writes to Node A and Node B (2 acks, QUORUM satisfied, client gets success) and stores a hint locally for Node C. Node C comes back 10 minutes later — the coordinator (or any node holding the hint) replays the stored mutation to Node C, and Node C catches up without needing a full repair. If Node C had instead stayed down for longer than the hint window, the hint is discarded and only `nodetool repair` can bring Node C's copy of that partition current again.

### 2.6 Memtable flush to SSTable

A memtable flushes when memory/flush thresholds are reached, when CommitLog space pressure requires it, or on an operator-triggered maintenance command.

```text
Active memtable
      |
      | becomes immutable / queued for flush
      v
Write sorted data and supporting metadata
      |
      v
Create immutable SSTable files
      |
      v
SSTable is added to the table's read set
      |
      v
CommitLog segments can be recycled only when all relevant
mutations in those segments are safe in SSTables
```

A flush creates a new SSTable; it never rewrites an existing one in place. CommitLog segments are shared across tables, so a segment can only be recycled once every table that depends on it has flushed — one table's flush does not immediately free the whole segment.

### 2.7 What is inside an SSTable

An SSTable is a set of immutable data and metadata components, not one plain file. Names vary by format/release; typical classic Big-format components:

| Component | Purpose |
|---|---|
| `Data.db` | Stored partition and row data |
| `Index.db` | Maps partition keys to positions in the data file |
| `Summary.db` | Sampled entries from the partition index; narrows the index lookup |
| `Filter.db` | Bloom filter for partition-key membership checks |
| `CompressionInfo.db` | Compression chunk offsets/lengths, when compression is used |
| `Statistics.db` | Timestamps, tombstones, clustering ranges, TTL, compaction metadata |
| `TOC.txt` | Lists the components belonging to this SSTable |
| `Digest.crc32` | Integrity digest/checksum metadata |
| `SAI*.db` | SAI index components, when Storage-Attached Indexing is used |

Cassandra 5.0's newer Trie-indexed SSTable formats can use `Partitions.db`/`Rows.db` instead of `Index.db`/`Summary.db` — do not assume every node's disk layout has identical component names. Inside an SSTable, partitions are stored in token order and rows inside a partition in clustering order; SSTables can use block-based compression.

---

## 3. Compaction

### 3.1 Why compaction is necessary

SSTables are immutable, so an insert/update/delete after an SSTable exists writes a newer version or tombstone into a new memtable and later a new SSTable. A partition can have data spread across several SSTables:

```text
SSTable A: user-10 -> name = Alice, city = Pune
SSTable B: user-10 -> city = Mumbai        (newer cell)
SSTable C: user-10 -> email = alice@...    (another update)

Read reconciliation combines the relevant pieces.
```

As SSTables accumulate, reads examine more files — this is **read amplification**.

### 3.2 What compaction does

Compaction selects SSTables per the configured strategy, reads their sorted contents, reconciles versions/tombstones, and writes new SSTables:

```text
SSTable A + SSTable B + SSTable C
                 |
                 v
           Compaction
                 |
                 +--> Keep the winning cell versions
                 +--> Preserve tombstones until safe to purge
                 +--> Drop obsolete data when rules allow
                 v
           New SSTable(s)
                 |
                 v
   Old SSTables become obsolete and are removed
   after the replacement is safely installed
```

Compaction reduces read amplification and reclaims disk space, but consumes disk I/O, CPU, temporary disk space and write bandwidth — this repeated rewriting is **write amplification**.

### 3.3 Compaction strategies

| Strategy | Main behavior | Typical fit | Main trade-off |
|---|---|---|---|
| STCS (Size-Tiered) | Merges SSTables of similar size | Write-heavy/mixed workloads; common legacy default | Overlapping SSTables can increase read amplification and space amplification |
| LCS (Leveled) | Organizes SSTables into levels with controlled overlap | Read-heavy workloads needing predictable read amplification | More compaction I/O and write amplification |
| TWCS (Time-Window) | Groups SSTables by time windows | Mostly time-ordered, TTL-heavy time-series data | Works best with in-order arrival; late writes/mixed TTL need careful design |
| UCS (Unified) | Flexible, tunable toward tiered or leveled behavior | Cassandra 5.0+; recommended by current docs for many workloads | Still requires workload testing and configuration understanding |

TWCS's main edge over STCS/LCS for time-series data: once every row inside a whole time-windowed SSTable has passed its TTL, Cassandra can drop that entire SSTable directly instead of individually compacting out each expired cell — avoiding the cost of accumulating and later scanning past large numbers of per-row tombstones. This clean-drop behavior only holds when writes mostly land in-order into the current window; late-arriving writes or long-lived, non-TTL'd rows mixed into an otherwise TTL'd time-series table break it and fall back to ordinary tombstone handling.

Do not force-compact large production tables as a generic performance fix — compaction can create heavy I/O and needs temporary disk headroom. Choose and tune a strategy from measured write/read patterns, not from the strategy's name alone.

---

## 4. Tombstones, Deletes and TTL

### 4.1 What is a tombstone

A delete does not immediately remove data from every SSTable — it writes a timestamped deletion marker called a **tombstone**, because:

- The old value may still exist in an SSTable on another replica.
- A replica may have been offline when the delete happened.
- Removing data only locally could let an older copy reappear during repair/reconciliation.

Tombstones are stored and propagated like data mutations, then removed later once it is safe.

### 4.2 TTL creates tombstones too

A time-to-live (TTL) causes a value to expire; once expired, Cassandra treats it as deleted and applies tombstone semantics. TTL does not mean the bytes vanish from every SSTable the instant the TTL elapses.

```sql
INSERT INTO sessions (session_id, payload)
VALUES (?, ?)
USING TTL 3600;
```

### 4.3 `gc_grace_seconds` and repair safety

`gc_grace_seconds` is the grace period before a tombstone becomes eligible for garbage collection during compaction. A commonly documented default is 10 days — verify the table's actual setting.

A tombstone must not be dropped merely because the timer elapsed; compaction must also be able to prove the data it shadows cannot remain in other relevant SSTables. If a replica misses a delete and stays down beyond the grace period, the tombstone could be purged elsewhere before that replica learns about it — when it returns, repair can resurrect the stale "zombie" row.

Operational rules:

- Run repair on a schedule compatible with `gc_grace_seconds` and expected node-outage duration.
- Do not casually lower `gc_grace_seconds` to "fix tombstones."
- Investigate large tombstone scans, TTL patterns, partition design and repair health together — tombstone removal is a compaction safety decision, not a simple timer-only deletion.

### 4.4 Why tombstones slow reads

A read may inspect tombstones and live cells across memtables and SSTables, then reconcile which values are visible — a query returning a few live rows but scanning thousands of tombstones does far more work than the result size suggests.

Avoid:

- Large ranges crossing many expired/deleted values.
- Frequent delete-and-reinsert on the same wide partition.
- Short TTLs over large, mixed-age partitions without matching compaction/bucketing design.
- Row-by-row deletion of large volumes when a bounded time-series retention strategy would be better.

---

## 5. Special Write Cases

### 5.1 Counters

Counter columns are special 64-bit values supporting increment/decrement:

- The value cannot be directly set like a normal numeric column.
- A table with counter columns has restrictions on its non-key columns.
- Counters do not support TTL.
- Counter updates are **not idempotent** — a client that times out and retries without knowing whether the first update applied can over-count.
- Counter deletion has additional limitations.

Use counters only when their retry semantics fit the requirement; for exact business totals, a durable event-driven aggregation with idempotency may be safer.

### 5.2 Batches

**Logged batch:** uses a batch log so mutations can be replayed if the coordinator fails partway through — helps ensure the batch's mutations eventually complete, at a cost especially when spanning partitions.

**Unlogged batch:** skips the batch log; can leave a partially applied batch on failure.

Rules:

- A batch is not a general SQL transaction.
- Same-partition mutations can be applied atomically and in isolation; cross-partition logged-batch guarantees are not a general multi-partition ACID transaction.
- Do not use a batch merely to increase bulk write throughput — cross-partition batches add coordination and batch-log cost instead of helping.

### 5.3 Lightweight Transactions (LWT)

```sql
INSERT INTO users (user_id, email)
VALUES (?, ?)
IF NOT EXISTS;

UPDATE inventory
SET quantity = ?
WHERE sku = ?
IF quantity = ?;
```

LWT uses Paxos-based conditional coordination. Use it when correctness requires compare-and-set semantics: enforcing uniqueness, updating only if the old value matches, or preventing concurrent state transitions from both succeeding.

Trade-offs: more coordination/network round trips, higher latency and lower throughput for hot keys — not suitable as the default for every write. The serial consistency level (`SERIAL`/`LOCAL_SERIAL`) applies to the Paxos phase; the regular consistency level still applies to the commit phase.

---

## 6. Hard Gotchas

- The coordinator does not write to its own memtable on behalf of every replica — each replica appends to its own CommitLog and applies to its own memtable.
- A write is not durable just because it reached the CommitLog — durability depends on `commitlog_sync` and storage fsync behavior.
- The client never waits for SSTable flush or compaction — only for the consistency-level acknowledgements; flush/compaction are background work.
- A CommitLog segment is not deleted the moment one table flushes — segments are shared across tables and recycle only once every dependent table has flushed.
- Hinted handoff is a best-effort, time-bounded write-path mechanism, not guaranteed repair and not part of the normal read path.
- A regular integer column is not a counter — counters have special, non-idempotent semantics.
- Do not purge tombstones merely because `gc_grace_seconds` elapsed — compaction must also prove it is safe, which depends on repair cadence.
- Batches are not a throughput feature — logged batches add batch-log overhead, unlogged batches can partially apply, and neither is a general cross-partition transaction.
- Compaction strategy behavior is version-dependent — Cassandra 5.0 adds UCS and new SSTable formats; verify the configured strategy and format for the deployed release.

## 7. Staff-Level Interview Sound Bites

- "Cassandra is peer-to-peer: any node can coordinate a write. The coordinator hashes the partition key to a token, finds the replica set via the replication strategy and snitch, and dispatches the mutation. Each replica appends to its own CommitLog and applies it to its own memtable, then acknowledges. The coordinator returns success once the requested consistency level is met — flush and compaction happen later, in the background."
- "Durability is a CommitLog sync question, not an acknowledgement question — `periodic` trades some durability for lower latency, `batch` trades latency for stronger local durability."
- "Tombstones exist because a delete must propagate correctly to every replica, including ones that were offline at the time; purging one too early resurrects stale data on the replica that missed it."
- "Compaction is the mechanism that turns write amplification (many small SSTables) into read amplification control (fewer, merged SSTables) — you cannot avoid one without paying for the other somewhere."

## 8. Quick Reference

| Item | Practical reference |
|---|---|
| Durability knob | `commitlog_sync`: `periodic` (default in common configurations), `batch`, `group` |
| Default `gc_grace_seconds` | Commonly documented as 10 days — verify per table/release |
| Counter semantics | Non-idempotent increments; no TTL support; restricted non-key columns |
| LWT mechanism | Paxos-based compare-and-set via `IF [NOT] EXISTS` / `IF column = value` |
| Compaction strategies | STCS, LCS, TWCS, UCS (5.0+) |
| Batch types | Logged (batch-log replay safety) vs. unlogged (no replay safety) |
