# Cassandra: Read Path and Consistency

## 1. Mental Model

A read is a funnel: the coordinator routes to replicas, and each replica narrows down which SSTables could possibly contain the partition before touching disk.

```text
Read partition
    |
    +--> Check in-memory/cache structures
    |
    +--> For each SSTable candidate:
           Bloom filter: definitely absent? -> skip file
           Key cache / summary / partition index -> locate offset
           Data file -> read relevant compressed block(s)
    |
    v
Merge with memtable and other SSTable fragments
```

Bloom filters and partition indexes exist specifically to avoid unnecessary disk reads. Do not memorize this as one fixed instruction order for every release — cache use, storage format and implementation details can change the exact sequence, but the funnel idea (skip what you can, then look up, then read) is stable.

---

## 2. End-to-End Read Lifecycle

### 2.1 Textual flow

```text
APPLICATION / DRIVER
       |
       | SELECT with partition key
       v
COORDINATOR NODE
       |
       | 1. Parse query and calculate partition token
       | 2. Determine replica set and required read CL
       | 3. Choose full-data and digest requests as appropriate
       v
REPLICA NODES
       |
       +--> Local row cache (if configured / applicable)
       +--> Memtable(s)
       +--> SSTables that may contain the partition
       |       +--> Bloom filter
       |       +--> Key cache / partition summary / index
       |       +--> Data file and compression blocks
       |
       v
Replica reconciles cells, timestamps, TTLs and tombstones
       |
       v
Coordinator compares data/digests as required
       |
       +--> Match: assemble and return result
       |
       +--> Mismatch: fetch full data as needed, reconcile,
                     perform configured blocking read repair
       |
       v
APPLICATION RESPONSE
```

### 2.2 Step 1: coordinator routes the read

The node that receives the query becomes the coordinator. It hashes the partition key to a token, uses token metadata and the replication strategy to identify the replica set, then chooses which replicas to contact based on consistency level, DC locality, latency and retry/speculative-read behavior. A token-aware driver can send the request directly to a replica node, which then performs the coordinator role itself.

Efficient reads specify the complete partition key. A query needing many partitions requires requests to multiple nodes and increases latency.

### 2.3 Step 2: data reads and digest reads

For consistency levels requiring multiple replicas, Cassandra can optimize network transfer:

- Request full data from one replica.
- Request a digest (a hash/check value) from the other replicas involved in the consistency check.
- If the digest matches, proceed without fetching every full row copy.
- If a digest differs, request full data from additional replicas, reconcile, and (per table configuration and CL) perform read repair.

This is an optimization, not a guarantee that every read is exactly "one full read plus N digest reads" — the exact requests depend on CL, release, retry behavior and replica responses.

### 2.4 Step 3: replica finds data locally

| Structure | Purpose |
|---|---|
| Memtable | Recent in-memory mutations for the table |
| Row cache (optional) | Caches complete partitions/rows for configured hot data; can use substantial memory, not beneficial for every workload |
| Bloom filter | Says a partition key is definitely absent from an SSTable, or might be present |
| Key cache | Caches the location of a partition in an SSTable index |
| Partition summary | Sampled structure narrowing the search in the partition index, in formats that use it |
| Partition index | Maps partition-key/token information to the data-file location |
| SSTable data file | The actual partition and row data |
| OS page cache | Recently read disk pages in memory, avoiding physical reads |

### 2.5 Bloom filters

A Bloom filter is a probabilistic in-memory structure per SSTable. It answers:

- **Definitely not present** — Cassandra skips that SSTable entirely.
- **Might be present** — Cassandra continues to the index/data lookup.

A Bloom filter has false positives but should have no false negatives for correctly represented keys. A false positive causes an unnecessary index/data check — it never returns incorrect data.

```sql
ALTER TABLE keyspace_name.users
WITH bloom_filter_fp_chance = 0.01;
```

Lower false-positive probability generally consumes more filter memory and reduces unnecessary SSTable checks; higher probability saves memory but increases false-positive checks. Documented defaults commonly differ by strategy (for example, around 0.1 for LCS and 0.01 for other common strategies) — verify the current default for the deployed release. Bloom filters are stored off-heap in current implementations, so do not treat all Bloom-filter memory as JVM heap, and do not assume `1.0` is automatically "free" or correct for a write-only table — measure false positives, disk reads and memory before changing it.

### 2.6 Replica reconciliation

The same partition can have cells in the active memtable, one or more older SSTables, and a tombstone from a delete or TTL expiration. Cassandra merges the relevant fragments and reconciles using timestamps and deletion metadata:

- A newer cell timestamp normally wins over an older one.
- A tombstone can hide older values.
- Different columns in the same logical row may have come from different mutations, so the final row can combine values that never appeared together in one application-level request.
- TTL-expired cells are treated as tombstoned data.

Avoid supplying client-side timestamps casually — a future or incorrectly large timestamp can make later, legitimate updates with smaller timestamps lose during reconciliation.

### 2.7 Coordinator checks consistency and returns data

The coordinator waits for enough replica responses for the requested read CL, reconciling full data after a digest mismatch if needed. In Cassandra 4.0+, the table-level `read_repair` option can be `BLOCKING` (commonly the documented default) or `NONE` — with blocking read repair, the client response waits for the relevant repair to finish; verify the actual table setting and release.

Read repair only touches the replicas involved in that specific read — it does not replace regular anti-entropy repair.

---

## 3. Consistency Levels and Consistency Math

### 3.1 Common consistency levels

| Consistency level | Write/read meaning (simplified) |
|---|---|
| `ONE` | One replica response is enough |
| `TWO` / `THREE` | Two / three replica responses are required |
| `QUORUM` | A majority of the relevant replica set is required |
| `ALL` | All replicas in the relevant replica set are required |
| `LOCAL_ONE` | One replica in the coordinator's local DC |
| `LOCAL_QUORUM` | A majority of replicas in the local DC |
| `EACH_QUORUM` | A quorum in every DC, for a write |
| `ANY` | A write can succeed if a replica applies it or a hint is safely stored; availability-oriented, does not mean a replica has already applied the mutation |
| `SERIAL` / `LOCAL_SERIAL` | Used for the Paxos/LWT phase, not ordinary reads/writes |

Verify the exact set of available CLs and write-versus-read details for the specific CQL operation and release.

### 3.2 Quorum formula

```text
QUORUM = floor(N / 2) + 1      (for a single replica set of size N)

For RF=3: QUORUM = floor(3 / 2) + 1 = 2
```

Read/write quorum overlap:

```text
R + W > N
```

Where `R` = replica responses required for a read, `W` = replica acknowledgements required for a write, `N` = replication factor. If RF=3 and both reads and writes use `QUORUM`, then R=2, W=2, R+W=4>3 — read and write quorums must overlap by at least one replica, supporting read-your-latest-quorum-write behavior under normal assumptions. This is a useful interview rule, not a guarantee against every failure, timestamp mistake or multi-DC nuance.

### 3.3 Multi-DC consistency example

```text
NTS with RF=3 in each of three DCs:
DC1 RF=3, DC2 RF=3, DC3 RF=3
Total replicas for a partition = 9
```

- `QUORUM` is a majority of the total replica set: 5 of 9.
- `LOCAL_QUORUM` in DC1 requires 2 of the 3 replicas in DC1.
- `EACH_QUORUM` requires a quorum in every DC: 2 in DC1, 2 in DC2, 2 in DC3.

Do **not** say global `QUORUM` requires two nodes in every DC — that is `EACH_QUORUM`'s definition, not `QUORUM`'s.

### 3.4 Choosing a consistency level

| Goal | Common starting point | Trade-off |
|---|---|---|
| Lowest latency, highest availability | `ONE` / `LOCAL_ONE` | Can read a stale replica if replicas have diverged |
| Stronger local read/write overlap | `LOCAL_QUORUM` for both, within one DC | Needs a local majority; not a global cross-DC quorum |
| Global quorum overlap | `QUORUM` for reads and writes | More cross-DC/network dependency in multi-DC deployments |
| Require all replicas | `ALL` | Lowest availability during replica failures |
| Conditional uniqueness / compare-and-set | LWT with `SERIAL`/`LOCAL_SERIAL` | Paxos coordination adds latency |

Consistency level is not a schema-wide setting — the application/driver chooses it per operation or via a configured default.

### 3.5 Putting it together: a concrete RF=3, QUORUM example

Take a keyspace with `RF=3` in one DC. Every partition in table `orders` has exactly three replicas — call this partition's replica set **Node A**, **Node B** and **Node C** (a different partition would likely land on a different set of three nodes, but one partition's set is fixed by its token).

1. **Write, `CL=QUORUM`:** the application updates `order_status` for `order_id=555`. `QUORUM` for `RF=3` is `floor(3/2)+1 = 2`. The coordinator sends the mutation to all three replicas but only needs 2 acknowledgements to report success. Node A and Node B ack quickly; Node C is mid-GC-pause and slow. The write succeeds on A+B — Node C still receives and will apply the same mutation once it catches up (or gets a hint replayed if it was briefly unreachable).
2. **Read, `CL=QUORUM`, immediately after:** a different request reads `order_id=555`. The coordinator only needs 2 of the 3 replicas, and it is free to pick a different pair — say Node B and Node C this time. Node B already has the new status (it acknowledged the write); Node C has not applied it yet. The coordinator compares the two responses, keeps the cell with the newer timestamp (Node B's), returns that to the client, and — because the two replicas disagreed — triggers read repair to push the newer value to Node C.
3. **Why this works:** `W=2` and `R=2` against the same `N=3` replica set means any 2-of-3 write set and any 2-of-3 read set must share at least one replica (`R+W=4 > N=3`). The shared replica is guaranteed to have seen the latest acknowledged write, so the read is guaranteed to observe it (or something newer).
4. **What RF alone does not guarantee:** RF=3 by itself does not make the read above safe — `CL=ONE` on both sides could easily land on Node C before it catches up and return the stale status. RF controls how many copies exist; CL controls how many of those copies must agree before the coordinator answers. They are two separate dials, and "RF=3 means strong consistency" is a common and incorrect simplification to avoid in an interview.

---

## 4. Replica Convergence: Hints, Read Repair, Anti-Entropy Repair

| Mechanism | When it runs | Purpose | Limitation |
|---|---|---|---|
| Hinted handoff | Write path, when a replica is unavailable | Store a temporary hint, replay missed mutations when the replica returns | Best-effort, time-bounded |
| Read repair | During an eligible read, when contacted replicas disagree | Bring replicas involved in that read toward the reconciled result | Does not necessarily repair every replica in the cluster |
| Anti-entropy repair (`nodetool repair`) | Operator-scheduled | Compares replica data for token ranges using Merkle trees and streams differences | Consumes network/disk I/O; must be scheduled and monitored |

Regular repair is operationally essential — hints alone do not guarantee convergence after long outages, hint expiry, data loss or tombstone-grace complications. Full repair compares and reconciles the complete token range each run; incremental repair tracks already-repaired data so subsequent runs cover less ground, at the cost of additional bookkeeping.

A small worked example of why Merkle trees make this efficient: to compare a token range holding millions of rows across Node A and Node B, Cassandra does not send every row over the network. Each side builds a Merkle tree — a tree of hashes where each leaf hashes a small chunk of the range and each parent hashes its children — and only the small top-level hashes are exchanged first. If a parent hash matches on both sides, every row underneath it is assumed identical and is skipped entirely; only the branches whose hashes differ are compared further down, and only the actual rows under a mismatched leaf are streamed. A few megabytes of hash comparison can confirm agreement (or pinpoint the exact divergent rows) for a range that would otherwise take a full data transfer to verify.

---

## 5. Query Tracing and Read Troubleshooting

### 5.1 Enable tracing

```sql
TRACING ON;

SELECT *
FROM users_keyspace.profiles
WHERE user_id = 'usr_98745';

TRACING OFF;
```

Important trace fields commonly include `activity` (what the node was doing), `source` (which node), `source_elapsed` (elapsed time from trace start) and `timestamp`. Exact event names differ by release. Tracing is diagnostic, not free — use it for targeted queries; it adds overhead and should not be enabled indiscriminately for all production traffic.

### 5.2 What to inspect in a trace

- **Coordinator phase** — query parsing/preparation, token calculation, replica selection, time waiting on replica responses.
- **Replica storage phase** — row/key cache hits and misses, number of candidate SSTables, Bloom-filter decisions and false positives, partition index lookups and data-file reads, decompression and page-cache behavior.
- **Reconciliation phase** — how many SSTables/memtables contributed data, live rows/cells and tombstones scanned, whether a digest mismatch and read repair occurred.
- **Network phase** — replica response delays, time waiting for required CL responses, cross-DC latency and speculative retries.

A trace "time jump" identifies where to investigate — it does not by itself prove one single cause. Correlate with node metrics, GC logs, disk latency, network latency, compaction backlog and workload patterns.

### 5.3 Why reads become slow

| Symptom | Possible cause | What to investigate |
|---|---|---|
| Many SSTables checked | Compaction falling behind, update-heavy data, poor partition pattern | SSTables per read, compaction backlog, strategy suitability |
| Many tombstones scanned | Heavy deletes/TTL, wide partitions, unsafe retention design | Tombstones scanned, TTL patterns, `gc_grace_seconds`, repair schedule |
| Bloom-filter false positives | Filter target/memory trade-off, many SSTables | False-positive metrics, per-table `bloom_filter_fp_chance` |
| Hot partition | Skewed partition key, one very active entity | Per-partition request rate, partition size, key distribution |
| Cross-DC latency | Read CL or routing requires remote replicas | Driver DC awareness, `LOCAL_QUORUM` suitability, network health |
| Slow replica | Disk/CPU/GC/network issue on one replica | Per-node latency, disk service time, GC pauses, compaction and thread pools |
| Large result set | Query reads too many rows/partitions | Pagination, clustering bounds, query access pattern |

Do not treat hard-coded thresholds ("more than 10 tombstones per live row always fails") as universal rules — they are diagnostic clues. Measure the actual workload and use Cassandra's warnings, histograms and trace data.

---

## 6. Hard Gotchas

- Bloom filters are not exact indexes — "definitely not present" is certain, but "maybe present" can still be a false positive requiring a real lookup.
- Not every read is a full-data-plus-digest read — digest reads are an optimization used according to CL and execution path, not a fixed pattern for every request.
- Read repair is not purely a background courtesy — Cassandra 4.0+ defaults table-level `read_repair` to `BLOCKING` for eligible reads, meaning the client response can wait on it; check the actual table setting and release.
- Read repair only converges the replicas touched by that one read — it is not a substitute for scheduled anti-entropy repair.
- `QUORUM` is based on total RF across the keyspace, not "a quorum in every DC" — that is `EACH_QUORUM`.
- Hinted handoff belongs to the write path, not the read path, and is best-effort, not guaranteed repair.

## 7. Staff-Level Interview Sound Bites

- "The coordinator hashes the partition key, finds the replica set, and depending on the consistency level may request full data from one replica and digests from the rest — then reconciles and, if configured, runs blocking read repair on a mismatch."
- "Bloom filters only ever give you 'definitely not here' for free; 'maybe here' still costs an index/data lookup."
- "`R + W > N` is the interview shorthand for quorum overlap, but it assumes correct timestamps, healthy replicas and no topology surprises — it is not a correctness guarantee on its own."
- "Read repair fixes what one read touched; anti-entropy repair is what actually keeps the whole cluster converged over time."

## 8. Quick Reference

| Item | Practical reference |
|---|---|
| Quorum formula | `floor(N / 2) + 1` for RF=N |
| Read/write overlap rule | `R + W > N` |
| `read_repair` table option (4.0+) | `BLOCKING` (commonly default) or `NONE` — verify per table/release |
| Bloom filter false-positive defaults | Commonly ~0.1 (LCS) / ~0.01 (other strategies) — verify per release |
| Repair tool | `nodetool repair` (full or incremental), using Merkle trees |
| Hint scope | Best-effort, time-bounded write-path catch-up only |
