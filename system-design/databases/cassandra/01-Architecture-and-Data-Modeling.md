# Cassandra: Architecture and Data Modeling

## 1. Mental Model

Cassandra is a peer-to-peer, distributed, partitioned wide-column database built on an LSM-tree storage engine.

- It distributes rows across a cluster using a **partition key**.
- It replicates each partition across multiple nodes for availability.
- It is **query-first**: you design one table per access pattern instead of normalizing entities and joining them at read time.
- Writes go to a commit log and an in-memory memtable; memtables flush into immutable SSTables; compaction merges SSTables later.

Cassandra is not a columnar analytics database. The old term *column family* comes from its Bigtable-inspired history; modern CQL works with keyspaces, tables, rows and columns.

| Model | Basic idea | Typical use |
|---|---|---|
| Relational row store | A row contains the values for one record | OLTP systems such as relational databases |
| Columnar analytics store | Values are physically organized by column for efficient column scans | Analytical warehouses |
| Cassandra wide-column / partitioned-row model | Rows are grouped into partitions; rows in a partition are ordered by clustering columns | High-volume distributed operational workloads |

### 1.1 What Cassandra maps to in relational terms

| Cassandra concept | Relational equivalent | Notes |
|---|---|---|
| Keyspace | Database | Also holds the replication strategy and RF per data center |
| Table (column family) | Table | Rows identified by a primary key, not by relational constraints |
| Partition key | Sharding/distribution key | No relational equivalent that controls physical placement directly |
| Column name | Column name | Supports flexible, sparse columns per row |
| Column value | Column value | Same idea, different storage model underneath |

Internally, a table can be thought of as `Map<PartitionKey, SortedMap<ClusteringColumns, ColumnValue>>`: the partition key picks the map entry (and therefore the node), and the sorted inner map orders rows by clustering columns inside that partition.

### 1.2 When Cassandra fits and when it does not

Good fit:

- High write throughput across many machines.
- Horizontal scale by adding nodes.
- Replication across racks and data centers.
- Predictable, low-latency queries designed around known partition keys.
- Large event, activity, telemetry, messaging or time-series datasets.
- Availability during node/network failures, with consistency controlled by the chosen consistency level.

Poor fit:

- Arbitrary joins across normalized entities.
- Ad hoc queries not known when the schema is designed.
- Global transactions spanning many partitions.
- Complex relational constraints and foreign keys.
- Frequent large scans or broad filtering as the normal access pattern.
- Strongly consistent conditional updates for every hot-path write.

A common architecture keeps a relational/transactional database as the source of truth and projects data into Cassandra for high-scale access. Cassandra can also be the system of record when the application is explicitly designed around its consistency and transaction model.

### 1.3 Internal mechanisms at a glance

A staff-level answer can name every moving part end-to-end, from a membership change to a durably queryable row:

| Mechanism | What it does | Covered in depth |
|---|---|---|
| Gossip protocol | Peer-to-peer exchange of membership and state; feeds the Phi Accrual failure detector | This file — cluster architecture |
| Partitioner, token ring and vnodes | Hashes partition keys to tokens; splits ownership into many smaller ranges per node | This file — cluster architecture |
| Snitch | Reports each node's DC/rack so placement and routing stay failure-domain aware | This file — cluster architecture |
| Replication strategy (NTS) and RF | Places RF replicas per DC, skipping same-rack nodes where possible | This file — cluster architecture |
| CommitLog | Append-only write-ahead log used for crash recovery | Write path and storage engine |
| Memtable | In-memory, sorted write buffer per table | Write path and storage engine |
| SSTable (an LSM-tree run) | Immutable on-disk table written on memtable flush | Write path and storage engine |
| Compaction | Merges SSTables, resolves tombstones/versions, bounds read amplification | Write path and storage engine |
| Bloom filter, key cache, partition index | Skip SSTables that cannot match, then locate the right one fast | Read path and consistency |
| Hinted handoff | Coordinator-side temporary hint for an unavailable replica | Write path and storage engine |
| Read repair | Reconciles replicas contacted during one specific read | Read path and consistency |
| Anti-entropy repair (Merkle trees) | Operator-run comparison and sync of full replica data sets | Read path and consistency |
| Lightweight transactions (Paxos) | Linearizable compare-and-set for conditional writes | Write path and storage engine |

Every row in this table is a mechanism Cassandra runs continuously and automatically — none of it is optional middleware bolted on afterward. The rest of this section builds the cluster-level pieces (gossip through replication); the storage-engine and read-path files build the per-node pieces.

---

## 2. Cluster Architecture

### 2.1 Core terms

- **Cluster:** a collection of Cassandra nodes working together.
- **Node:** one Cassandra instance; it owns token ranges and stores replicas for many partitions.
- **Partition:** the group of rows sharing the same partition-key value; the basic unit Cassandra routes to replicas.
- **Token:** the partitioner's hash output; token ranges are assigned to nodes.
- **Replica:** a node storing a copy of a partition.
- **Replication factor (RF):** the configured number of replicas for a keyspace, per data center.
- **Coordinator:** the node handling one client request — it finds the replicas, dispatches the request, and assembles the response.

### 2.2 Peer-to-peer: no master node

Cassandra is masterless for normal data operations. Any node can become the coordinator for a request.

```text
Application / driver
        |
        v
Any Cassandra node becomes the coordinator
        |
        v
Hash partition key -> token
        |
        v
Find replica set from keyspace strategy + topology (snitch)
        |
        +------> Replica 1
        +------> Replica 2
        +------> Replica 3
        |
        v
Coordinator waits for the requested consistency level
        |
        v
Response to application
```

The coordinator can itself be one of the replicas. It is a per-request role, not a permanent node role. **Seed nodes are not master nodes** — they are initial contact points used when a node joins or discovers the cluster, to bootstrap gossip; they do not coordinate every data request.

### 2.3 Gossip and failure detection

- Nodes exchange membership and state information using the gossip protocol.
- Gossip lets nodes learn which peers are available and what state they report.
- Cassandra uses an accrual failure detector (Phi Accrual) to judge whether a node appears unreachable. A suspicion is not proof of permanent failure — a temporary network pause can make a healthy node look unavailable.

### 2.4 Token ring, consistent hashing and vnodes

Cassandra hashes a partition key into a token using a partitioner (commonly `Murmur3Partitioner`). Token ranges cover the entire token space and are assigned to nodes.

```text
partition key -> hash / token -> token range -> owning node(s)
```

Real clusters use token metadata and usually virtual nodes (vnodes), so each physical node owns multiple smaller token ranges instead of one large contiguous range. This helps balance data when nodes are added or removed, though rebalancing still consumes network and disk resources.

Do not describe replica placement as "the key always goes to one node and replicas are always the next machines clockwise" without qualification — placement is determined by the keyspace replication strategy plus the snitch's topology information.

### 2.5 Data centers, racks and snitches

- **Data center (DC):** a logical group of nodes, usually a geographic or cloud region.
- **Rack:** a failure domain inside a DC — a physical rack, availability zone, or similar boundary.
- **Snitch:** tells Cassandra which DC and rack each node belongs to, and helps route requests and place replicas across failure domains.
- **Dynamic snitching:** can prefer replicas that are responding faster, based on observed latency.

A snitch is not a replication strategy. It provides topology information; the keyspace's replication strategy uses that information to place replicas.

### 2.6 Replication strategies and a worked placement example

| Strategy | What it does | Appropriate use |
|---|---|---|
| `SimpleStrategy` | Places replicas around the ring without data-center awareness | Tests and simple single-DC experiments; avoid for production |
| `NetworkTopologyStrategy` (NTS) | Defines RF per data center and uses the snitch to spread replicas across racks | Recommended for production, including a single-DC cluster that may later expand |

```sql
CREATE KEYSPACE messaging
WITH replication = {
  'class': 'NetworkTopologyStrategy',
  'DC1': 3,
  'DC2': 3
};
```

This gives RF=3 in DC1 and RF=3 in DC2 — six total replica copies across the two DCs, subject to topology and available nodes.

A simplified worked example of how NTS picks replicas within one DC, rack-aware:

```text
Node 1 (Rack A) <- primary replica (token hash match)
        |
        v  walk the ring
Node 2 (Rack A) <- skipped: same rack as Node 1
        |
        v
Node 3 (Rack B) <- second replica accepted
        |
        v
Node 4 (Rack C) <- third replica accepted
```

Cassandra avoids placing every copy of a row on one rack: a rack-level power or switch failure would otherwise lose every copy of that data at once. Treat the "walk the ring and skip same-rack nodes" picture as a simplified mental model of NTS, not a literal fixed-distance rule for every topology.

### 2.7 Replication factor

RF is configured at the keyspace level.

- RF=3 in one DC means three replicas per partition in that DC.
- With NTS, RF is specified separately per DC.
- More replicas improve availability and read capacity but add disk usage and write work.
- A mutation is normally sent to all replicas; the consistency level determines how many acknowledgements the coordinator needs before replying.

**Replication is not backup.** A delete or logical corruption replicates to every replica. Use snapshots and tested restore procedures for backup and disaster recovery.

A small worked example — a 6-node, single-DC cluster with `RF=3`:

```text
Ring (6 nodes, simplified — ignore vnodes for this picture):
Node1 -> Node2 -> Node3 -> Node4 -> Node5 -> Node6 -> (back to Node1)

Partition key "order-9001" hashes to a token owned by Node3.
RF=3, rack-aware placement picks Node3, Node4, Node5 as the replica set.

Node1, Node2 and Node6 hold zero copies of "order-9001".
```

- This one partition is only ever durable on Node3/4/5 — RF does not mean "every node has a copy of everything"; it means "exactly RF nodes hold each partition."
- Adding Node7 to the ring changes token ownership for some ranges (and triggers streaming during bootstrap), but it does not retroactively add a fourth replica anywhere — RF is still 3 unless the keyspace is explicitly altered.
- Losing Node4 still leaves "order-9001" on Node3 and Node5 — readable/writable at `CL=ONE`/`QUORUM` depending on what else is available, but the cluster now has only RF-1 copies of that partition until Node4 recovers or is replaced and repaired.

---

## 3. CQL Data Model

### 3.1 Keyspace, table, row, column

A **keyspace** is a namespace/container for tables; its most important setting is the replication strategy and RF per DC. A **table** defines named, typed columns; a **row** is uniquely identified by its primary key. Cassandra has no relational foreign-key model connecting rows across tables.

Native CQL types include:

- Text: `text`, `varchar`, `ascii`.
- Numeric: `int`, `bigint`, `smallint`, `tinyint`, `varint`, `float`, `double`, `decimal`.
- Identifiers: `uuid`, `timeuuid`.
- Time: `date`, `time`, `timestamp`, `duration`.
- Other: `boolean`, `blob`, `inet`, `counter`, and in newer releases `vector`.
- Collections: `list`, `set`, `map`.
- Structured: user-defined types (UDTs) and tuples.

Choose types by query and value semantics — a phone number or postal code is usually `text`, not an integer, because arithmetic is not needed and leading zeros may matter.

### 3.2 Primary key, partition key and clustering columns

A primary key has two parts:

1. **Partition key** — determines where the partition is placed (which node/replica set).
2. **Clustering columns** — if present, determine row uniqueness and sort order inside that partition.

```sql
-- Simple primary key: user_id is the partition key.
CREATE TABLE users (
    user_id uuid PRIMARY KEY,
    name text,
    email text
);
```

```sql
-- user_id is the partition key; created_at and event_id are clustering columns.
CREATE TABLE user_events (
    user_id uuid,
    created_at timestamp,
    event_id timeuuid,
    event_type text,
    PRIMARY KEY ((user_id), created_at, event_id)
) WITH CLUSTERING ORDER BY (created_at DESC, event_id DESC);
```

```sql
-- Composite partition key: (country_code, city) is hashed together.
-- gym_name is a clustering column.
CREATE TABLE gyms_by_city (
    country_code text,
    city text,
    gym_name text,
    address text,
    PRIMARY KEY ((country_code, city), gym_name)
);
```

### 3.3 Simple, composite and compound key terminology

This terminology is a frequent interview trap because teams use the words loosely. Reason from the actual CQL syntax:

| Syntax | Meaning |
|---|---|
| `PRIMARY KEY (a)` | Simple partition key: `a` alone, no clustering columns |
| `PRIMARY KEY (a, b, c)` | Compound primary key: `a` is the partition key, `b` and `c` are clustering columns |
| `PRIMARY KEY ((a, b), c)` | Composite partition key: `(a, b)` together form the partition key, hashed as one unit; `c` is a clustering column |

- A **composite partition key** is specifically about multiple columns grouped in parentheses to form the partition key.
- A **compound primary key** is the general case of a primary key with more than one column, whether or not the partition-key part itself is composite.
- The full primary key uniquely identifies a row; only the partition-key portion decides placement.

### 3.4 Partition Key vs Clustering Key vs Primary Key

| Aspect | Partition key | Clustering key | Primary key |
|---|---|---|---|
| Primary purpose | Decide data placement/routing | Decide row order and range access within a partition | Uniquely identify a row |
| Uniqueness | Not unique by itself (many rows share one partition) | Unique in combination with the partition key | Unique across the table |
| Composition | One or more columns, grouped in `(...)` | Zero or more columns, in declared order | Partition key + clustering columns |
| Data distribution | Hashed to a token; determines the node/replica set | No effect on placement | Placement comes from the partition-key part only |
| Usage in queries | Must normally be fully specified for an efficient query | Supports range/ordering predicates, generally left-to-right | Full key needed for a point lookup |
| Indexing | Implicit via the token ring | Implicit via on-disk sort order within the partition | N/A — it is the access path itself |
| Example use case | `user_id` for a per-user table | `created_at` for time-ordered events | `(user_id, created_at, event_id)` |
| Impact on performance | Skew here creates hot/oversized partitions | Wide, unbounded clustering ranges hurt read latency | Wrong choice forces scatter-gather or `ALLOW FILTERING` |

### 3.5 Clustering order and query rules

Clustering columns define sort order inside a partition and support range access.

```sql
SELECT * FROM user_events
WHERE user_id = ?
LIMIT 50;
```

Cassandra reads one partition and returns rows newest-first if ordered that way.

- Design the query to supply the complete partition key.
- Clustering restrictions generally follow clustering-column order — restrict one before moving to the next.
- `ORDER BY` cannot request arbitrary global sorting; it is constrained by the table's clustering order and the partition being queried.
- Cassandra does not perform a cluster-wide sort across arbitrary partitions.

### 3.6 Static columns

A static column stores one value per partition, shared by all clustering rows in that partition.

```sql
CREATE TABLE user_activity (
    user_id uuid,
    event_time timeuuid,
    event_type text,
    user_display_name text STATIC,
    PRIMARY KEY ((user_id), event_time)
);
```

Use static columns for small metadata shared within one partition, not for data shared across multiple partition keys.

### 3.7 Collections and large values

Use `list`, `set`, `map` for small, bounded values naturally part of one row (a handful of tags/settings). Avoid using a collection as an ever-growing event log or unbounded child table because:

- Large collections produce large cells and expensive reads/writes.
- Collection updates and deletions can generate tombstones.
- List ordering/update behavior can be more expensive than a separate table.

If an element needs its own paging, filtering, retention or update lifecycle, model it as rows in a separate table with its own partition and clustering columns.

### 3.8 User-defined types and frozen values

A **user-defined type (UDT)** groups related fields under one named structure, embeddable inside a table — useful for a naturally cohesive value such as an address or money amount that the application always reads/writes as a unit.

```sql
CREATE TYPE address (
    street text,
    city text,
    postal_code text
);

CREATE TABLE customers (
    customer_id uuid PRIMARY KEY,
    name text,
    home_address frozen<address>
);
```

**Frozen** means the collection or UDT is serialized and stored as one opaque value:

- A frozen value must be replaced as a whole — you cannot update a single field/element in place.
- A non-frozen (multi-cell) collection or UDT allows updating individual elements/fields without rewriting the whole value, at the cost of generating more fine-grained tombstones on deletes/updates.
- Frozen types are required in some contexts (for example, as part of a primary key) because the whole value must be comparable/hashable as a unit.

Choose frozen when the value is always read/written together and rarely partially updated; choose non-frozen when individual fields/elements genuinely need independent updates.

### 3.9 Materialized views

A materialized view (MV) maintains another query-oriented representation derived from a base table. It can add an access pattern without application-managed duplication, but it adds write-path and operational complexity, and behavior/maturity differ by release. Check the target version's documentation and test failure/recovery scenarios before relying on it in production.

Two risks matter most in practice: **write amplification** (every base-table mutation also updates the view, on top of whatever the view's own replicas must do) and **silent drift** — if a replica misses the base-table write or an MV update during an outage, the view can disagree with the base table without either side raising an obvious application-level error. Manual denormalization (4.4) or SAI are the more common production defaults specifically because the application or the index controls recovery, instead of relying on internal MV repair behavior.

### 3.10 Indexing: primary key, 2i, SASI and SAI

Primary-key access is the normal Cassandra query path — a query with the full partition key routes directly to the owning replica set. Everything else below is a way to support a query that does not start from the partition key, and each option trades off differently.

| Approach | Availability | What it does | Practical guidance |
|---|---|---|---|
| Primary indexing | All releases | Partition key is the main lookup path; clustering columns locate rows | Prefer this for core, high-volume queries |
| Secondary index (2i) | Long-standing | Maintains a hidden index table per node, local to that node's own data | Only safe for low-cardinality columns queried alongside a known partition key; high write amplification and poor, costly cluster-wide scans on high-cardinality columns |
| SASI | Deprecated in Cassandra 5.0 | Secondary index built during memtable flushes; supported prefix/contains (`LIKE`) string search | Avoid in new designs — superseded by SAI; carried a high memory/disk footprint during compaction where still in use |
| Storage-Attached Indexing (SAI) | Cassandra 5.0+ | Attaches lightweight index structures directly to the SSTable lifecycle; one shared metadata structure can cover several indexed columns on a table | Supports equality, numeric ranges, `AND`/`OR` combinations, collection `CONTAINS`, and vector search, with low disk overhead; usually the best starting point for supported non-primary-key filters in 5.0+ |
| Query-Driven Tables (manual denormalization) | All releases | A second table, written explicitly by the application, pre-shaped for one exact query (see 4.4) | Fastest possible read — single partition, no fan-out — at the cost of extra storage and application-managed writes/sync |

```sql
-- Older-style secondary index:
CREATE INDEX products_category_idx ON products (category);

-- SAI on Cassandra 5.0+:
CREATE INDEX products_category_sai ON products (category) USING 'sai';
```

None of these replace query-first data modeling, and none make a query free: **any index — 2i or SAI — still fans out to every node in the cluster if the query omits the partition key**; only a query that supplies the partition key stays a single-replica-set operation. Confirm the index supports the exact predicate, cardinality, result size and concurrency the application needs, and move to a query-driven table once an index-backed query becomes a high-volume production hot path.

### 3.11 `ALLOW FILTERING`

`ALLOW FILTERING` permits queries that may need to inspect more data than a normal partition-key query. It is not a performance feature — it can cause large scans and unpredictable latency. Use it for controlled diagnostics or small datasets, not as the default production design. If a query matters and needs filtering, build a table or index designed for that access pattern.

---

## 4. Data-Modeling Workflow

Follow this process before writing CQL:

1. **List the queries** — filters, sort order, pagination, expected result size, read frequency.
2. **Identify the partition key** — route to a small number of partitions, distribute load evenly.
3. **Estimate partition size** — worst-case rows, cells and bytes per partition over its lifetime.
4. **Choose clustering columns** — for uniqueness, ordering and range access.
5. **Define one table per important access pattern** — duplicate the fields each query needs.
6. **Plan writes to all projections** — idempotency, ordering, retries, reconciliation, delete handling.
7. **Choose indexes only where they fit** — check 2i/SAI support and real query selectivity.
8. **Test the extremes** — largest tenant, hottest partition, largest result set, full retention period.
9. **Review repair and TTL** — tombstones must not be purged before the cluster had a safe chance to converge.

### 4.1 Partition-key design and sizing

A good partition key:

- Distributes traffic and data reasonably evenly.
- Matches the application's main lookup pattern.
- Avoids one key receiving a disproportionate share of writes.
- Keeps each partition bounded in size and row/cell count.
- Avoids forcing a query to visit many partitions when a single one would do.

High cardinality helps distribution but is not sufficient by itself — one customer or device can still generate far more events than others, creating a hot partition even with a well-distributed hash. Measure both partition size and request rate per partition.

A useful starting guideline is to keep partitions below roughly 100 MB and, where practical, below roughly 100,000 values. These are guidelines, not hard limits — actual safe sizes depend on row width, cell count, access pattern, hardware and latency targets.

Cassandra itself warns at a configurable size: `compaction_large_partition_warning_threshold` commonly defaults to 100 MB and logs a warning whenever compaction writes out a partition larger than that. Treat a recurring warning as a signal to add a bucket to that partition key (4.2), not as noise to silence.

```text
expected partition bytes
  = expected rows per partition x average bytes per row
    + partition / cell metadata overhead
```

A wide partition hurts in several compounding ways, not just one:

- **Storage and load imbalance** — one hot key can push its replica set's disk use and request load far above peers holding smaller partitions, even on an otherwise well-distributed hash.
- **Compaction and repair strain** — rewriting or Merkle-tree-comparing a huge partition takes longer and consumes more temporary disk/CPU per cycle than the equivalent data spread across many smaller partitions.
- **Read latency and heap pressure** — a read touching a wide partition scans more index and row data per request. Cassandra 4.0/5.0 stream large partitions more efficiently off-heap than older versions, but the underlying disk-seek and index-size cost does not disappear just because the release is newer.

Test the worst-case partition (largest tenant/entity/time range), not only the average. `nodetool tablehistograms` (per-table partition-size and row-count percentiles) and `nodetool tablestats` (the modern name for the legacy `cfstats` — max partition size, SSTable counts) are the fastest way to find an already-wide partition in a running cluster, rather than guessing from the schema alone.

### 4.2 Bucketing

If a partition grows forever, add a bucket to the partition key:

```sql
CREATE TABLE events_by_user_month (
    user_id uuid,
    month text,
    event_time timeuuid,
    event_type text,
    payload text,
    PRIMARY KEY ((user_id, month), event_time)
) WITH CLUSTERING ORDER BY (event_time DESC);
```

Benefits: bounds partition growth, limits data per partition, keeps time-ordered reads efficient inside a bucket. Trade-off: a query spanning several buckets must read multiple partitions and merge results in the application. Choose bucket size (day/week/month/hash) from expected event rate and row size, not a fixed default.

Three bucketing strategies cover most real designs:

| Strategy | Partition key shape | How it behaves | Main trade-off |
|---|---|---|---|
| Time bucketing | `(entity_id, year_month)` | Groups rows into a fixed calendar window | A query spanning several windows must read multiple partitions — in parallel — and merge in the application |
| Synthetic hash bucketing | `(tenant_id, shard_id)`, `shard_id` a hash/modulo of some attribute | Spreads one logical entity's rows across a fixed number of shards | Reading "all of this entity's data" means querying every shard and merging — good for spreading hot writes, worse when full-entity reads are common |
| Dynamic / size-based bucketing | `(account_id, bucket_num)`, `bucket_num` incremented via a small metadata table once a size/row threshold is approached | Keeps every physical partition close to a target size regardless of how unevenly one entity's volume grows | The most uniform partition sizes, at the cost of an extra lookup/metadata table and slightly more write-path logic |

Size a time bucket from measured volume, not a guess: estimate rows per day and average bytes per row, then pick a window (hour/day/week/month) that keeps the resulting partition in roughly the 10 MB-100 MB range.

Pairing a time bucket with a TTL and TWCS (see [02-Write-Path-and-Storage-Engine](/Users/dhananjay.patil/Documents/dhananjay/tech-prep-guide/system-design/databases/cassandra/02-Write-Path-and-Storage-Engine.md)) lets Cassandra drop whole expired SSTables directly once every row inside is past its TTL, instead of accumulating and later scanning past large numbers of individual tombstones — a key reason TWCS is paired with bucketed, TTL'd time-series tables rather than used as a general-purpose default.

### 4.3 Time-series pattern

- Entity identifier plus time bucket as the partition key.
- Timestamp or `timeuuid` as a clustering column.
- Descending clustering order when the main query wants newest-first.
- TTL only when the retention policy allows expiration semantics.
- A compaction strategy chosen for the actual time-series workload (see [02-Write-Path-and-Storage-Engine](/Users/dhananjay.patil/Documents/dhananjay/tech-prep-guide/system-design/databases/cassandra/02-Write-Path-and-Storage-Engine.md)).

Avoid a single global partition for all events, and avoid a single unbounded partition for all history of one hot device/tenant.

### 4.4 Denormalization: one table per access pattern

Cassandra is query-first. Instead of normalizing and joining at read time, model the exact data each read query needs and duplicate selected fields into separate tables — for example `orders_by_customer`, `order_by_id`, `orders_by_status_and_day`.

Trade-off: more writes and duplicated data, but faster and more predictable reads. The application or a stream-processing layer must keep projections aligned; use a durable event/outbox mechanism when multiple denormalized tables must stay consistent.

### 4.5 Modeling relationships: one-to-one, one-to-many, many-to-many

Cassandra has no join engine, so every relationship between entities is modeled by choosing which side's key becomes the partition key, then duplicating whatever data the query needs onto that partition.

- **One-to-one** (a user and their single profile record): store both sides' attributes together as columns on the same partition, keyed by the shared identifier (for example `user_id`). A separate table is only worth it when the two sides are read at very different rates or have different lifecycles — otherwise splitting them just adds an avoidable extra read.
- **One-to-many** (a user has many orders): partition the "many" side by the "one" side's key, with the child's own identifier or timestamp as a clustering column — an `orders_by_user` table partitioned by `user_id` and clustered by `order_time` descending turns "get this user's orders" into one single-partition read. Repeating a rarely changing parent attribute (`user_email`) on every order row would bloat the partition; marking it `STATIC` instead stores it once per partition, not once per order.
- **One-to-many at unbounded scale**: once one parent could plausibly accumulate enough children to create a wide partition (a power user with millions of orders, a device streaming telemetry for years), add a bucket to the partition key (4.2) — the relationship is still one-to-many, only the physical partitioning grows a second dimension.
- **Many-to-many** (students enroll in many classes, classes contain many students): build two separate denormalized tables, one owned by each side — a `classes_by_student` table partitioned by `student_id` listing each enrolled class (with the class name duplicated in), and a `students_by_class` table partitioned by `class_id` listing each enrolled student (with the student name duplicated in). Every enrollment touches both tables; neither table alone answers both "this student's classes" and "this class's students" efficiently.
- **Keeping both sides of a many-to-many in sync**: either write both tables as concurrent, idempotent, retryable application calls, or use a logged batch only when both writes must succeed or fail together as one atomic unit for a small, same-event group of tables. Logged batches write a batch log to two extra nodes before the real mutations, which adds latency — never reach for a batch purely to group bulk or high-throughput writes across many unrelated partitions.
- **The underlying question is always the same**: not "how many tables does the entity-relationship diagram have," but "which side initiates the query, and what does that side's partition need to already contain to answer it in one read."

### 4.6 Good design considerations (quick checklist)

| # | Consideration | Why it matters |
|---|---|---|
| 1 | Model data around query patterns | Cassandra has no ad hoc join engine; the schema must match the read |
| 2 | Choose the right partition key | Controls both placement and how much data one query reads |
| 3 | Keep partition size reasonable (roughly under 100 MB as a guideline) | Oversized partitions slow reads, compaction and repair |
| 4 | Use clustering keys for ordering | Gives predictable, efficient range access inside a partition |
| 5 | Avoid joins; denormalize | There is no cross-partition join; duplicate data into query-specific tables |
| 6 | Use composite keys deliberately | Groups related data and avoids hot single-column keys |
| 7 | Plan for sparse data | Rows can have unset non-key columns; do not assume every column is populated |
| 8 | Use materialized views / secondary indexes carefully | Both add write-path cost and have scaling limits |
| 9 | Optimize for the dominant write/read pattern | Cassandra trades write amplification for read predictability |
| 10 | Use TTL for naturally expiring data | Keeps bounded retention without manual batch deletes |
| 11 | Minimize unnecessary writes | Fewer mutations mean less compaction, fewer tombstones, less repair work |
| 12 | Monitor and tune with `nodetool` | Partition/hot-key/compaction problems surface operationally, not just in the schema |

### 4.7 Common anti-patterns

- One partition for all users, all events or all messages.
- Low-cardinality partition keys that create huge or hot partitions.
- A monotonically increasing partition key that concentrates writes.
- An unbounded collection used as a child table.
- Arbitrary filtering with `ALLOW FILTERING` on a large dataset.
- Treating Cassandra like a relational database and expecting joins, foreign keys and cross-table transactions.
- Relying on a secondary index for every new query instead of designing the correct partition key.
- Updating many denormalized tables without a durable retry/reconciliation strategy.
- Storing a time-series history in one unbounded partition.
- Treating a counter as an exactly-once event count.
- **Using Cassandra as a FIFO queue** — inserting then deleting each item as it is consumed turns every "pop" into a tombstone; polling reads must scan past an ever-growing pile of tombstones until compaction and `gc_grace_seconds` catch up, which degrades the very read path the queue depends on.
- **Overusing multi-value `IN` queries on the partition key** — a large `IN` list fans one logical query out to many partitions and replica sets at once, multiplying coordinator and network work; keep `IN` lists small, or redesign the partition key so the common case is a single-partition read.
- **Defaulting to a materialized view for every new read pattern** — an MV adds write-path cost on every base-table mutation and can silently drift from the base table across node failures or missed repairs (3.9); manual denormalization or SAI is the safer production default once the access pattern matters.
- **Picking a bucket or shard count without measuring real volume** — too few buckets recreates the wide-partition problem; too many forces every read to scatter-gather across more partitions than necessary. Size buckets from measured rows/bytes per entity (4.2), not a guessed default.

---

## 5. ACID and CAP in Cassandra

### 5.1 Cassandra and ACID — the precise explanation

Do not say simply "Cassandra has no transactions or consistency." The accurate explanation:

- Cassandra provides atomicity and isolation for mutations within a single partition.
- It does not provide general ACID transactions spanning arbitrary partitions/tables like a relational transaction manager.
- Tunable consistency levels control how many replicas must respond to a read or write.
- Lightweight Transactions (LWT) provide conditional compare-and-set semantics using Paxos, giving linearizable behavior at extra latency and coordination cost.
- Multi-partition batches have specific logged/unlogged semantics; they are not a general replacement for relational transactions.

### 5.2 CAP theorem and Cassandra

Cassandra is designed to stay available across node failures and network partitions, but the actual CAP trade-off depends on the chosen consistency level and which replicas can communicate.

A precise interview answer: "Cassandra is commonly described as AP-oriented because availability and partition tolerance are major design priorities. It also offers tunable consistency, so the application can require more replica acknowledgements and trade some availability/latency for stronger consistency during normal operation. During an actual network partition, no distributed system can guarantee both full availability and the latest globally consistent value on every side of the partition."

Do not describe Cassandra as "always available" or "always eventually consistent" without stating the failure model, consistency level and repair assumptions.

---

## 6. Hard Gotchas

- Cassandra is not a columnar analytics store — it is a partitioned wide-column database; *column family* is historical Bigtable-era naming.
- A high-cardinality partition key is not automatically good — data skew, hot partitions and request rate per partition matter just as much as cardinality.
- A partition-size target like 100 MB is a guideline, not a universal hard limit — estimate actual bytes/cells and test the worst case.
- `QUORUM` is not "a quorum in every data center" — it is a majority of the total RF across the keyspace; `LOCAL_QUORUM` is local to the coordinator's DC, and `EACH_QUORUM` is the one that requires a quorum in every DC.
- Secondary indexes are not all equivalent — SAI (5.0+) and legacy 2i have different behavior, cost and limitations.
- An index — SAI or legacy 2i — makes an unsupported query *possible*, not cheap: both still fan out to every node when the query omits the partition key.
- A materialized view can drift silently from its base table after a missed write or an outage — nothing raises an application-level error when that happens, so MVs need the same repair discipline as base tables, not less.
- A composite partition key and a compound primary key are different concepts: composite is about multiple columns forming the partition key; compound is the general multi-column primary key case.
- Replication is not backup — deletes and bad writes replicate to every copy; only snapshots with tested restores protect against that.

## 7. Staff-Level Interview Sound Bites

- "Cassandra is a peer-to-peer distributed wide-column database. The partition key hashes to a token that places the partition on a replica set; clustering columns order rows inside that partition."
- "Data modeling is query-first: list the access patterns, design one bounded partition per major query, denormalize to avoid distributed joins, and own the reconciliation of those projections."
- "Cassandra gives atomicity and isolation at the single-partition level, tunable consistency across replicas, and LWT for compare-and-set — not general cross-partition ACID transactions."
- "It is AP-leaning with tunable consistency, not 'always available' or 'always eventually consistent' without qualification."

## 8. Quick Reference

| Item | Practical reference |
|---|---|
| Default partitioner | `Murmur3Partitioner` |
| Partition-size guideline | Roughly under 100 MB and under ~100,000 values — guideline, not a hard cap; verify current defaults for the deployed release |
| Large-partition warning | `compaction_large_partition_warning_threshold`, commonly 100 MB by default — a logged warning from compaction, not an enforced limit |
| Quorum formula (single replica set) | `floor(N / 2) + 1` for RF=N |
| Recommended production replication strategy | `NetworkTopologyStrategy` with explicit RF per DC |
| SAI availability | Cassandra 5.0+ |
| Table construction (conceptual) | `Map<PartitionKey, SortedMap<ClusteringColumns, ColumnValue>>` |
| ACID scope | Single-partition atomicity/isolation; LWT for compare-and-set; no general cross-partition transactions |
