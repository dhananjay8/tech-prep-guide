# SQL: Storage, Indexes and Query Execution

## 1. Mental Model: SQL to Pages

```text
Client / bounded connection pool
-> authentication, session settings and authorization
-> parse SQL -> resolve names/types -> rewrite views/policies
-> cost-based optimizer -> physical plan
-> executor: scans, filters, joins, sort, aggregate
-> transaction visibility / locks
-> access method -> cached page or storage read -> result
```

Permission checks are supporting controls, not an extra storage hop. MySQL separates the SQL layer from pluggable engines; PostgreSQL integrates heap storage and access methods more tightly.

### 1.1 Files, pages and buffers

- Engines read/write pages containing headers, slots, rows/index entries and free space.
- The buffer pool/shared buffers cache pages; OS cache can also help. A buffer miss does not necessarily imply a physical device read.
- Dirty pages contain changes not yet written to their final data files; WAL/redo makes deferred flushing recoverable.
- A slotted heap page keeps tuple locations through slots; free-space structures help find room for inserts.
- Page latches protect short internal operations. Transaction locks protect logical data across a transaction. They are not interchangeable.
- Wide rows and indexes consume more pages, reduce fan-out/cache density, and increase I/O and log traffic.
- Heap storage does not imply guaranteed insertion order; reused space, updates and maintenance change placement.

### 1.2 How bytes represent an actual table

```text
Logical table
-> one or more physical relations/tablespaces/files
-> fixed-size pages addressed by block number
-> page header + slot directory + free space + tuples/entries
-> row header + null bitmap/type metadata + encoded attribute values
```

- PostgreSQL heap tuple location is a block/slot pair, exposed through `ctid`; it can change on update and is not a stable business identifier.
- Its usual heap page has a 24-byte header and 4-byte item identifiers; tuple data and the slot directory grow toward each other.
- Tuple headers include transaction visibility information such as inserting/deleting transaction IDs. They are overhead in addition to application payload.
- Large variable values may be compressed or moved to PostgreSQL TOAST storage; selecting wide fields can add decompression and extra page reads.
- InnoDB clustered leaf records carry user fields plus transaction/undo information; secondary leaves carry the indexed value and clustering-key locator.
- InnoDB tablespaces allocate pages through internal space/extent structures. PostgreSQL has relation forks such as heap, free-space map and visibility map.
- SQL Server uses its own pages, allocation structures and heap/clustered-row formats. Do not transplant PostgreSQL byte offsets to another engine.
- Page order is logical. File systems/storage controllers may place physical blocks differently; “sorted index” does not mean contiguous disk sectors.
- Data, index, log and temporary-sort files have different access patterns and recovery roles.

Illustrative PostgreSQL sizing: an 8,192-byte page minus a 24-byte header leaves 8,168 bytes. At an assumed 100 bytes of tuple data/header plus a 4-byte slot, at most about 78 rows fit before alignment, reserved space and actual row variability. A million rows therefore need at least roughly 12,821 such pages, before indexes, versions and additional overhead.

### 1.3 Buffer-manager and process responsibilities

```text
Executor requests page -> buffer lookup
-> hit: pin page -> acquire needed latch -> inspect/update -> release
-> miss: select reusable buffer -> flush dirty victim safely if necessary
-> read required page -> pin/latch -> inspect/update -> release
```

- Pinning prevents eviction during use; latching protects short concurrent in-memory mutations.
- Replacement policies try to retain useful pages without allowing one huge scan to evict every hot page; exact policies differ.
- Flushing is separate from eviction. WAL ordering must hold before a dirty page reaches its durable data file.
- PostgreSQL commonly has a backend process per connection plus background writers/checkpointer/vacuum workers; MySQL uses a thread-based server with InnoDB background work.
- Catalog/statistics caches, plan memory, sort/hash memory, page cache, lock state and recovery logs compete for resources.
- A buffer hit saves storage access, not predicate evaluation, join CPU, locks, decompression or serialization.

### 1.4 Full query lifecycle: one customer-history request

```text
SELECT order_id, created_at FROM orders
WHERE customer_id = 42
ORDER BY created_at DESC, order_id DESC LIMIT 20

1. Parse -> recognize SELECT/filters/order/limit.
2. Bind -> resolve columns, data types, operators and authorization.
3. Rewrite -> expand any view and apply applicable policies.
4. Plan -> estimate customer 42's rows and compare scan/join/order costs.
5. Execute -> request visible entries through the chosen access method.
6. Storage -> pin index pages, seek customer prefix, follow leaf order.
7. Visibility -> inspect eligible tuple versions; fetch base rows if needed.
8. Return -> project/encode rows and send bounded results.
9. Finish -> release statement resources; transaction locks follow its rules.
```

- An executor often uses pull/iterator operators: parent requests the next row and child scans/joins provide it. Other engines use batches/vectorized or compiled pipelines.
- A LIMIT can stop an eligible ordered scan early. A blocking sort may still need its whole input before returning the first row.
- Statement start, snapshot establishment and transaction start are not necessarily the same moment.
- Prepared queries add parameter binding and cached/generic-plan choices; schema changes can invalidate cached plans.
- Cancellation must release resources according to engine transaction-abort rules. Client disconnect is not proof that a write never committed.

## 2. B-Trees and B+ Trees

### 2.1 Structure and why high fan-out matters

| Classic teaching structure | Internal pages | Leaf pages |
|---|---|---|
| B-tree | Search keys and potentially record entries/pointers | Record entries/pointers |
| B+ tree | Separator keys and child pointers | All record entries/locators; often linked for ranges |

- All leaves are at the same depth. Balance bounds search height.
- Separator keys guide searches; not every leaf key must appear again in an internal page.
- "B-tree index" is a vendor access-method name, not a promise of one exact textbook layout.
- A binary search tree can also be balanced, but its low fan-out usually requires many more page levels for disk-sized datasets.

```text
                     [30 | 60]
                    /    |    \
            [10,20] [30,40,50] [60,70,80]
               <------ linked leaf level ------>

Convention: separator belongs to the child on its right.
Find 40: root -> middle leaf -> matching entry.
Find 45: root -> middle leaf -> no matching entry.
Range [40,70): seek 40 -> 40,50 -> next leaf -> 60 -> stop before 70.
```

Leaf entries are row locators for a secondary index, or the data rows for a clustered table.

### 2.2 Worked page-capacity example

Assume usable internal-page space is 8,000 bytes and a separator/pointer entry averages 32 bytes.

- Approximate fan-out: `8,000 / 32 = 250`.
- Assume one leaf holds 200 entries; 10 million entries need about 50,000 leaf pages.
- 50,000 leaves need about 200 parent pages; one root can point to those parents.
- That is roughly three page levels: root -> internal -> leaf. This is illustrative, not a product guarantee.
- Upper levels are frequently cached; result fetching, leaf scanning and visibility checks may dominate actual latency.
- Point search is roughly `O(log_f N)` page levels. A range additionally reads matching leaf entries and any required table pages.

### 2.3 Insert, update and delete mechanics

```text
Insert -> locate leaf -> latch/check constraints
-> add entry if room
-> otherwise split page -> update parent separator
-> parent split may propagate -> possibly new root
```

- Random inserts can touch many leaves and trigger splits; sequential inserts improve locality but may create a hot rightmost page under high concurrency.
- An indexed-key update removes/invalidates the old entry and adds a new one, with engine-specific version handling.
- Deletes leave reclaimable space or obsolete versions; merges/reorganization depend on the engine.
- Lower fill factor reserves room but uses more pages. It is a trade-off, not a universal fix.
- Narrow, stable keys improve density; benchmark ordered IDs versus random IDs without promising either is always optimal.

### 2.4 Concurrent tree maintenance and key enforcement

- Search/insert latch coupling or related protocols protect changing pages; engines may use sibling links/high keys to navigate concurrent splits safely.
- A split changes local pages and parent routing, not the order of every row in the entire table.
- Recovery logs protect structural changes as well as logical row changes; a crashed split must not leave an unusable tree.
- Unique enforcement must coordinate conflicting uncommitted inserts, not merely test a snapshot and insert if absent.
- Example: two sessions insert the same email. One may wait for the other's transaction; committed duplication is rejected by the constraint rather than accepted because both initial snapshots were empty.
- Removing obsolete entries and merging sparse pages differ across implementations. MVCC visibility can delay physical cleanup.

## 3. Primary, Clustered and Secondary Indexes

### 3.1 Physical layouts differ by engine

| Engine | Table rows | Secondary lookup |
|---|---|---|
| MySQL/InnoDB | Clustered index leaf rows, normally ordered by primary key | Secondary key -> primary-key value -> clustered lookup |
| PostgreSQL | Heap tuples; indexes separate | Index entry -> heap tuple; check snapshot visibility |
| SQL Server rowstore | Clustered leaf rows or heap | Nonclustered entry -> clustering key or heap RID |

- InnoDB chooses declared primary key, else first suitable all-NOT-NULL unique index, else a hidden increasing row ID.
- Wide InnoDB primary keys enlarge secondary indexes because their entries carry primary-key columns.
- SQL Server permits a nonclustered primary key and a separately chosen clustered key.
- PostgreSQL `CLUSTER` rewrites heap order once; later writes do not maintain that order.
- Textbook **primary index** can mean an index over physically ordered data, potentially sparse. It is not a portable synonym for a primary-key constraint.
- **Dense index:** entries cover each search-key value/record as required by the design. **Sparse index:** selected entries identify blocks/ranges and rely on ordered underlying data.
- Clustered leaf order is not a guarantee that disk sectors are contiguous or that SELECT returns sorted output.

### 3.2 Lookup example

```text
InnoDB car by ID 10:
clustered tree -> row {10, green, ...}

Cars by color green:
secondary tree -> (green,2), (green,10)
-> clustered lookup of row 2 and row 10 if other fields are needed

Covering query selecting only color + car_id:
secondary entries may suffice; visibility/engine rules still apply
```

A secondary lookup is not "exactly two disk reads." Tree height, cache hits, covering behavior and row count determine I/O.

### 3.3 InnoDB versus PostgreSQL read lifecycle

```text
InnoDB ordinary consistent read:
executor -> clustered/secondary index search
-> buffer-pool page or page read
-> secondary entry yields clustered key when needed
-> clustered row -> inspect transaction visibility
-> follow undo to older version if required -> predicate/output

PostgreSQL ordinary snapshot read:
executor -> index entry or heap scan
-> heap tuple from shared buffers / underlying file cache / storage
-> inspect tuple transaction visibility against snapshot
-> retain visible versions -> predicate/output
```

- In PostgreSQL, heap versions may be linked through update chains; HOT updates can avoid new index entries when eligible. Not every update is HOT.
- InnoDB locking reads use current/locking semantics rather than simply returning the same old snapshot version.
- Both engines can read their transaction's own earlier changes. Visibility is not merely “choose the newest timestamp.”
- Example: V1 balance 500, another transaction commits V2 balance 400. An older eligible snapshot still returns 500; a new snapshot can return 400. PostgreSQL stores tuple versions; InnoDB may reconstruct V1 from undo.
- Serializable, locking and index-only reads add engine-specific checks to these simplified paths.

## 4. Index Toolbox and Design

| Index/property | Suitable need | Important limitation |
|---|---|---|
| Unique | Enforce business-key uniqueness | NULL and collation semantics differ |
| Non-unique | Retrieve multiple matching rows | Low selectivity can make a scan cheaper |
| Composite | Combined equality/range/order predicates | Column order matters |
| Covering/included columns | Avoid extra table fetches | Wider index increases writes/cache use |
| Partial/filtered | Index only qualifying rows | Predicate must match/imply index condition; vendor support differs |
| Descending | Mixed-direction or newest-first order | Reverse scans may also help; verify plan |
| Hash | Equality lookup | Not general ordered range retrieval |
| Bitmap | Combine analytical filters | Persistent bitmap indexes differ from PostgreSQL bitmap scan plans |
| Full-text/inverted | Token-based text search | Different semantics from substring/prefix matching |
| Spatial/GiST | Geometry/nearest/overlap predicates | Bounding candidates usually need exact recheck |
| PostgreSQL GIN | Arrays, JSONB, full-text postings | Write/maintenance overhead |
| PostgreSQL BRIN | Summarize block ranges | Best with physical correlation; lossy recheck |

### 4.1 Composite index with a working query

```sql
CREATE INDEX ix_orders_customer_time
ON orders(customer_id, created_at DESC, order_id DESC);

SELECT order_id, created_at, total_amount
FROM orders
WHERE customer_id = 42
ORDER BY created_at DESC, order_id DESC
LIMIT 20;
```

- Seek to customer 42, read ordered entries, stop after 20 visible qualifying rows.
- Equality keys commonly come before range/order keys; design for the full WHERE/ORDER BY combination.
- `(customer_id,created_at)` generally cannot provide a globally ordered time seek equally well without customer restriction. Skip-scan or other optimizer features are exceptions, not the default design assumption.
- Adding `status` ahead of time helps `customer_id=? AND status=?`; it may harm an endpoint that needs all statuses in time order.
- PostgreSQL can use `INCLUDE(total_amount)` for a covering design. InnoDB has no equivalent general INCLUDE syntax; added key columns widen the tree.
- PostgreSQL index-only scans still need heap visibility checks unless visibility-map information makes them unnecessary.

### 4.2 When cardinality alone picks the wrong leading column

The common heuristic — put the highest-cardinality (most selective) column first — is a reasonable default, but three real cases override it.

- **Equality before range, even when the range column is more selective:** `WHERE status=? AND created_at>?` wants `(status,created_at)`, not `(created_at,status)`. Reversing it forces a scan across every status value within the date range instead of a contiguous seek into one status followed by an ordered range scan.
- **A `GROUP BY`/`ORDER BY` column that should eliminate a sort:** `SELECT status, COUNT(DISTINCT user_id) FROM orders GROUP BY status` wants `status` leading regardless of its cardinality, because a matching leading column lets the executor consume pre-grouped entries instead of running a blocking sort/hash-aggregate step.
- **Skew changes what "low cardinality" means:** a boolean column with 99% of rows `true` has only two distinct values, but the rare `false` value is highly selective. `WHERE is_archived=false` on such a column benefits more from a partial/filtered index (`... WHERE is_archived=false`) than from leading a composite index with a column assumed to be uniformly low-cardinality.
- Verify with the actual plan: compare `(status,created_at)` against `(created_at,status)` on the real predicate mix with `EXPLAIN (ANALYZE, BUFFERS)` rather than assuming cardinality alone decides column order.

### 4.3 Point, range, prefix and spatial access

- **Point:** unique ID -> one matching key, then visible row.
- **Range:** timestamp interval -> ordered seek and scan. Prefer half-open intervals to avoid boundary overlap.
- **Prefix:** `name LIKE 'sam%'` may use B-tree with compatible collation/operator class; `LIKE '%sam%'` usually cannot use an ordinary B-tree seek.
- **Autocomplete:** trie/prefix tree or search index can retrieve candidates; popularity ranking is another cost and may need precomputation.
- **Spatial:** grid/geohash/S2/H3 cells narrow candidates, then exact distance/geometry checks enforce correctness. Search neighboring cells near borders; one prefix does not cover every point within a radius.
- Avoid wrapping an indexed column in a function unless the engine can rewrite it or an appropriate expression/generated-column index exists.

## 5. Query Evaluation and Optimization

### 5.1 Access methods and joins

| Operator | Mechanism | Suitable case |
|---|---|---|
| Sequential/table scan | Read pages and test rows | Small table or large fraction required |
| Index scan | Seek keys, fetch matching rows | Selective lookup |
| Bitmap scan | Combine locators and visit table pages | Moderate selectivity across predicates |
| Nested-loop join | For each outer row, find inner matches | Small outer plus indexed inner |
| Hash join | Build hash table on one input, probe with other | Large equality joins |
| Merge join | Merge ordered inputs | Inputs ordered by join key or cheap to sort |

- Join syntax does not usually force the physical algorithm.
- Hash joins/aggregates and sorts may spill when memory is insufficient; external merge sorting writes sorted runs then merges them.
- Index nested loops can become expensive when a cardinality mistake makes the outer input huge.
- Predicate pushdown and partition pruning reduce work early; join reordering must preserve outer-join semantics.
- Statistics include row counts, distinct counts, histograms and correlations where supported. Skew and correlated columns can invalidate independence assumptions.
- Prepared statements may select generic or parameter-sensitive plans differently by engine. A plan good for a tiny tenant may be bad for a huge tenant.

### 5.2 Operator cost: pages, cardinality and memory

- For an illustrative equijoin of 1,000 outer rows to 100,000 inner rows, unindexed row-wise nested loops can examine roughly 100 million pairs.
- An indexed nested loop replaces full inner scans with seeks, but still pays repeated lookups and matches. A hash join can process each input approximately once if hashing fits memory and skew is controlled.
- Cardinality estimates depend on selectivity, distinct counts, histograms and column dependence. A tenfold early error can propagate into join-order and memory mistakes.
- External merge sort forms sorted runs in memory, writes overflow runs, then merges them. Extra merge passes add reads/writes.
- Grace hash join partitions both inputs when the build side cannot fit; a hot key can cause a partition to remain oversized.
- Hash aggregation reduces rows by grouping; sorted aggregation exploits input order. DISTINCT needs equivalent duplicate-elimination work.
- Cost models estimate resources; they do not perfectly predict wall-clock latency or lock contention.
- Read estimated/actual rows at each node and its loop count. Improve the earliest consequential error rather than tuning the last visible slow operator.

### 5.3 `EXPLAIN` investigation

PostgreSQL:

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, created_at
FROM orders
WHERE customer_id = 42
ORDER BY created_at DESC, order_id DESC
LIMIT 20;
```

MySQL 8: `EXPLAIN ANALYZE SELECT ...` reports actual execution information.

- Compare estimated versus actual rows, loops and filtering; do not sum nested node timings as independent durations.
- Inspect access path, join order, sort/hash spills, buffers/reads and partition pruning.
- Separate execution CPU/I/O from lock waits, pool waits, network serialization and result transfer.
- `EXPLAIN ANALYZE` executes the statement. Do not run it casually on production writes; rollback does not undo every possible external side effect.
- A scan can be correct when most rows qualify, the table is small, or random table fetches exceed sequential-read cost.

### 5.4 Stable pagination

```sql
SELECT order_id, created_at
FROM orders
WHERE customer_id = 42
  AND (created_at, order_id) < ('2026-01-10 10:00:00', 900)
ORDER BY created_at DESC, order_id DESC
LIMIT 20;
```

- Cursor uses the last returned unique ordering tuple. Matching composite index avoids deep OFFSET skipping.
- `OFFSET 1000000 LIMIT 20` can process/discard over a million entries.
- A cursor is not a snapshot: concurrent inserts/deletes/updates can change results between pages. Define acceptable consistency or use a bounded snapshot/export method.

## 6. B-Tree vs LSM and Row vs Column Storage

```text
LSM write -> WAL where used -> memtable -> flush immutable sorted run
LSM read -> memtable + relevant runs -> filter/index -> reconcile versions
Compaction -> merge runs -> remove obsolete versions/tombstones when safe
```

- Bloom filter: definitely absent or possibly present; a correct filter has no false negatives. A positive is not proof of existence.
- LSM secondary indexing may use a separate value-to-key LSM, attached SSTable indexes, or another design. Base/index updates require a consistency protocol.
- LSM absorbs bursts but compaction later consumes CPU, I/O and temporary space. Read, write and space amplification trade off.

| Choice | Strength | Cost |
|---|---|---|
| B-tree-family | Shallow point/range access; mixed OLTP | Page updates/splits and random I/O |
| LSM | Buffered writes and sequential sorted-run creation | Multiple runs, compaction and tombstones |
| Row-oriented | Fetch/update a business record together | Large column-subset scans read unnecessary fields |
| Column-oriented | Compression, column pruning, vectorized aggregation | Row updates/transactional access may cost more |

Last ten customer orders favors indexed row access. Average revenue by region across hundreds of millions of rows often favors a columnar warehouse.

## 7. Hard Gotchas

- A B+ tree does not store every key twice; separator copies are only routing metadata.
- Balanced does not mean every operation has identical latency: cache, locks, splits and result size matter.
- More indexes increase log volume, replication traffic, storage and write maintenance.
- An index cannot fix lock contention, an exhausted pool or a massive result transfer.
- PostgreSQL heap layout and InnoDB clustered layout need different row-fetch explanations.
- A geohash prefilter is not an exact radius test.
- Columnar, wide-column and column-family are not equivalent architectures.
- Composite index column order is not simply "most selective column first": predicate type (equality versus range), sort elimination and data skew can make a low-cardinality column the correct leading column.

## 8. Staff-Level Interview Sound Bites

- "The B+ tree is valuable because high fan-out minimizes page levels and ordered leaves support bounded ranges."
- "I optimize total rows/pages processed, not the presence of an index scan."
- "Covering indexes exchange fewer table fetches for larger indexes and more write work."
- "An LSM moves work off the immediate write path into flushing, reconciliation and compaction."

## 9. Quick Reference

| Concept | Recall |
|---|---|
| Point/range cost | Tree seek plus matching entries and necessary row fetches |
| Logical versus physical | Primary key constraint is not a universal clustered layout |
| PostgreSQL common page size | Normally 8 KiB; build-dependent |
| InnoDB default page size | Normally 16 KiB; configurable at instance creation |
| Slow-plan evidence | Actual rows, loops, buffers, spills, waits and end-to-end latency |
| Composite design | Equality, range, ordering, projections and tie-breaker together |
| Leading column choice | Not pure cardinality — equality-vs-range, sort elimination and skew can override it |
| Defaults | Verify deployed version/configuration before quoting page sizes or optimizer features |
