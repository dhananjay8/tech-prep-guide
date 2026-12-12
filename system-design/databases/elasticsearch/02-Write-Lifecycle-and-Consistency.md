# Elasticsearch: Write Lifecycle and Consistency

## 1. Mental Map: The Write Path at a Glance

```text
Client
  |  index / create / update / delete / bulk
  v
Coordinating node  -- resolve index/alias/data stream, run ingest pipeline
  |
  |  route: hash(_id or custom routing) -> target primary shard
  v
+--------------------------- Primary shard ---------------------------+
| 1. Validate + analyze document (mapping checks)                     |
| 2. Append operation to the Translog (durable, append-only)          |
| 3. Add parsed doc to the in-memory Lucene buffer                    |
| 4. Assign sequence number + primary term                            |
+-----------------------------+--------------------------+------------+
                               | replicate the same operation
                               v
                  +--------------------------+
                  |  In-sync replica copy    |
                  |  (same translog write +  |
                  |   same buffer write)     |
                  +------------+-------------+
                               | ack per `index.translog.durability`
                               v
                 Coordinator acknowledges the client
            (write is durable + ordered -- NOT yet searchable)

  ------------------------ asynchronously, afterward ------------------------

  REFRESH (default every 1s, per shard copy)
     in-memory buffer -> new, searchable, in-memory segment; translog NOT cleared

  FLUSH (on translog size/time threshold, or explicitly)
     all open segments + buffer -> Lucene commit -> fsynced to disk;
     translog generation rotated, old generation can now be removed

  MERGE (continuous, background, TieredMergePolicy)
     many small segments -> fewer, larger segments; deleted docs reclaimed
```

- Acknowledgement, search visibility, and a durable Lucene commit are three separate milestones, not one event. They happen at different points in time. Section 5 covers what acknowledgement actually guarantees; Section 4 covers refresh, flush, and merge.
- A realtime GET can see data sitting in the translog or the in-memory buffer before any refresh has run. A `_search` cannot do this — it only ever sees data in refreshed, searchable segments.

### Three layers, one mental model

Everything in the diagram above collapses into three layers. Holding these three apart is the fastest way to reason about any write-path question:

1. **Indexing layer** — builds the searchable structure. A document goes into Lucene's `IndexWriter`, lands in the in-memory RAM buffer, and a refresh turns that buffer into a new, searchable Lucene segment.
2. **Recovery layer** — protects the write itself. The operation is appended to the translog, fsynced according to the durability setting, and then acknowledged. After a crash, replaying that same translog is exactly what restores anything that was durable but not yet folded into a Lucene commit.
3. **Storage-maintenance layer** — keeps the index efficient over time. A flush turns the current segments into a durable Lucene commit and rotates the translog generation; background merges then combine small segments into larger ones and reclaim deleted-document space.

### Is the translog "just a WAL"?

Close, but precise about it. The translog plays the same role a write-ahead log plays in a traditional database, but it sits next to a genuinely different indexing engine underneath:

| Elasticsearch component | Closest database equivalent | What it actually does |
|---|---|---|
| Translog | Write-ahead log / redo log | Protects acknowledged operations and replays them after a crash. |
| Lucene RAM buffer | In-memory write buffer | Accumulates parsed documents before they become a searchable segment. |
| Lucene segment | Persisted index / data structure | The actual searchable, immutable on-disk representation. |
| Elasticsearch flush | Checkpoint plus log-generation rotation | Turns the buffer and open segments into a durable Lucene commit and retires the old translog generation. |
| Refresh | No direct equivalent in a typical WAL-based database | Makes recent writes searchable; a visibility event, not a durability one. |

A WAL is fundamentally a recovery mechanism; "append-only" just describes how something is written. The translog happens to be both, but the two ideas are not interchangeable — Lucene segments are append-only too (a new segment is written once and never edited in place), yet a segment by itself gives zero crash-recovery guarantee. Recovery comes from the translog, not from the fact that segments happen to be immutable.

## 2. End-to-End Write Path

`Client -> coordinating node -> optional ingest pipeline -> target primary shard -> in-sync replica copies -> acknowledgement -> later search refresh`

1. The client sends a write request — index, create, update, delete, or bulk. Whichever node receives it becomes the coordinating node for that request. The coordinator resolves the target index, alias, or data stream, and runs any configured ingest pipeline on the document. A pipeline can change the document's content or send it somewhere else; pipeline failures need explicit handling.
2. Routing picks the target primary shard. By default, the document's `_id` decides the shard; custom routing can be used instead to keep related documents together on the same shard. The coordinator reads cluster state to find the current primary and forwards the write to it.
3. The primary validates the document against the mapping and analyzes any text fields. An "update" is not an in-place edit — Lucene segments are immutable, so internally Elasticsearch reads the current document, applies the change, and reindexes the whole document as a new version.
4. On the primary, Elasticsearch writes the operation to the translog (a disk-backed, append-only log) and adds the parsed document to Lucene's in-memory buffer. The primary assigns a sequence number and primary term for ordering, then forwards the same operation to every in-sync replica, which repeats the same two steps: write to its own translog, add to its own buffer.
5. By default (`index.translog.durability=request`), the primary waits until the translog is fsynced to disk on itself and on every in-sync replica before telling the client the write succeeded. With `async` durability, the translog is synced on a timer instead, so an already-acknowledged write made since the last sync can be lost if the node crashes.
6. If a replica fails partway through replication, the primary cannot just acknowledge and move on. It waits until the master confirms that replica has been removed from the in-sync set, or the write fails outright. The replica catches back up later through recovery.
7. Sometime later, on the next refresh, Elasticsearch opens a new searchable segment reader and the document becomes visible to `_search`. Before that refresh happens, a realtime GET can already retrieve the document directly — refresh/searchability is a separate milestone from durability and from GET.

This sequence is the contract for one request. In a bulk request, each item inside it is a separate operation — one item can fail while the rest succeed.
- Ingest processors can parse log lines, convert date formats, enrich documents with extra fields, or run scripts. Default/request pipelines and final pipelines are configured differently. Measure their CPU cost, and decide explicitly what should happen when a processor fails.

## 3. Routing and Shard Selection

Routing decides which primary shard owns a document. In plain steps, the default (non-partitioned) calculation works like this:

1. Take a routing value — the document's `_id` by default, or a custom value you supply on write.
2. Hash that value.
3. Compute `routing_factor = number_of_routing_shards / number_of_primary_shards`.
4. Compute `shard = (hash(routing) % number_of_routing_shards) / routing_factor`, using integer division.

This is why routing is **not** simply `hash(id) % primary_count` — the extra routing-shard factor exists so the primary shard count can later be split without having to rehash every document.

- Partitioned routing works similarly but also factors in the document ID within a routing partition. The exact behavior depends on index settings.
- Always send the same custom routing value on GET, update, and delete that you used on write. Forgetting it can send the request to the wrong shard, and it silently allows duplicate IDs to exist under different routing values.
- Routing by tenant ID can shrink how many shards a tenant's searches touch, but a large tenant pinned to one routing value creates a hot shard. Routing is a placement decision, not a security boundary — always enforce tenant access control and filtering at the application layer.

## 4. Refresh, Flush, Merge, and Recovery

| Operation | What it does | What it does not guarantee |
|---|---|---|
| Refresh | Opens a new reader so recent operations are searchable | It does not fsync the translog, clear it, or create a durable Lucene commit by itself. |
| Translog sync | Persists translog operations according to durability settings | It does not make them searchable. |
| Flush | Creates a Lucene commit and starts a new translog generation; old generations can be removed when no longer needed | It is not the same as refresh or a forced merge. |
| Merge | Rewrites selected segments into larger segments and eventually reclaims deleted space | It is not performed once per flush or guaranteed to leave one segment. |
| Recovery | Restores a usable shard from local state, a peer, or a snapshot as applicable; replays needed operations | It is not a substitute for a tested independent backup. |

- Recovery after a restart works like this: Elasticsearch loads the last Lucene commit from disk, then replays every translog operation recorded after that commit. This replay is exactly what recovers writes that were already durable but not yet folded into a commit. How much actually recovers still depends on which shard copies are available and on the shard's recovery history.
- `index.refresh_interval` defaults to `1s` on an index that is actively being searched. That one-second delay is exactly why Elasticsearch is called near-real-time, not real-time. If an index gets no search traffic for a while, Elasticsearch stops refreshing it automatically and only resumes once a search actually arrives. Exact refresh behavior can vary by version; a longer interval trades freshness for indexing throughput.
- Merges follow a `TieredMergePolicy`, controlled by two defaults worth remembering: `index.merge.policy.floor_segment` (2 MB) treats small, just-flushed segments as one size tier so they don't each force their own merge decision, and `index.merge.policy.max_merged_segment` (5 GB) caps how large a normal merge can make one segment. In practice this means a shard holding many gigabytes of data still ends up with several large segments, not one — that is expected, and it is part of why search latency on a big shard does not keep improving forever as more data merges in.
- The `refresh` parameter on a write controls when you find out the write is searchable: `refresh=false` (the default) returns right away without waiting; `refresh=wait_for` waits for the next scheduled refresh to happen; `refresh=true` forces an extra refresh immediately, which can create small segments if it is used too often.
- If automatic refresh has been disabled on an index, `refresh=wait_for` can block indefinitely, since no refresh is scheduled to happen on its own. If too many requests end up waiting at once (refresh-listener capacity runs out), Elasticsearch forces a refresh instead of leaving them all blocked.

## 5. Acknowledgement and Failure Semantics

| Situation | Outcome and design response |
|---|---|
| Primary and replicas healthy | Writes are replicated to the in-sync copies; request durability determines sync behavior before acknowledgement. |
| Replica fails mid-write | Failure handling updates the in-sync set before a safe acknowledgement; inspect errors and degraded health. |
| No replica currently in sync | A primary-only acknowledgement can be possible in a degraded cluster. Loss of that remaining copy can lose data. |
| Primary fails | An eligible in-sync replica may be promoted; clients must retry transient failures safely. |
| Client times out | The outcome is unknown: the write may have succeeded. Reconcile or retry with an idempotency and ordering strategy. |
| Availability check fails | `wait_for_active_shards` can wait or fail before executing the write; it is not a write quorum or a guarantee copies survive the operation. |

- `wait_for_active_shards=all` checks that the required shard copies are active before the write even starts. Think of it as an admission check, not a write guarantee — it cannot stop a copy from failing after the write is already underway.
- Spreading replicas across independent failure domains (racks, zones) lowers the odds that one failure takes out every copy at once. But replicas do not protect against an accidental delete or data corruption — only tested snapshots and restores do that.
- Keep five different guarantees separate in your head: the write is searchable, the write was acknowledged, the write is durably stored, the business source system has committed, and the data can survive a disaster. None of these implies the others.

## 6. APIs and Optimistic Concurrency

```json
PUT /products-v1/_doc/p-42?routing=t-7&refresh=wait_for
{ "tenant_id": "t-7", "name": "Blue mouse", "price": 25.99, "updated_at": "2025-01-01T10:00:00Z" }
```

```text
GET /products-v1/_doc/p-42?routing=t-7
```

```json
POST /products-v1/_update/p-42?routing=t-7&if_seq_no=10&if_primary_term=2
{ "doc": { "price": 27.99 } }
```

- The `_seq_no` and `_primary_term` values in the example above are illustrative. Always read the real values from the document's GET response before using them. If they don't match on write, Elasticsearch rejects the write as a conflict — reread the document, resolve the conflict, and retry, rather than blindly overwriting someone else's write.
- `create` fails if the ID already exists in that index and routing context; `index` creates the document if it is new, or replaces it if it already exists. Update and delete can also use `if_seq_no`/`if_primary_term` for the same conditional check.
- An update with `doc_as_upsert` inserts the given partial document if it does not exist yet, and merges it in if it does. A full `index` request always replaces the whole document instead. Note that `doc_as_upsert` does not run through ingest pipelines.
- Letting Elasticsearch auto-generate the ID is convenient for independent, append-only events. But if a write's outcome is unknown — for example after a timeout — and you retry it with a brand-new auto-generated ID, you risk creating a duplicate document. Use a stable, deterministic ID plus an ordering strategy whenever duplicates matter.
- `_seq_no`/`_primary_term` only protect Elasticsearch's own internal read-modify-write cycle. They say nothing about ordering in an upstream change-data-capture (CDC) feed. For CDC, preserve the source system's event order, or attach a monotonically increasing source version and check it explicitly on write.
- A stable ID prevents duplicates only within the same concrete index and routing value. It does not stop an old, delayed event from overwriting a document that a newer event already updated — that is an ordering problem, not a deduplication problem.
- When deletes must be ordered correctly relative to other events, keep a tombstone or another durable version record for the full replay window. Without one, a late-arriving old "create" event can resurrect a document that a newer event already deleted.

## 7. Bulk Ingestion and Backpressure

```text
POST /_bulk
{ "index": { "_index": "products-v1", "_id": "p-1", "routing": "t-7" } }
{ "tenant_id": "t-7", "name": "Blue mouse", "price": 25.99, "updated_at": "2025-01-01T10:00:00Z" }
{ "delete": { "_index": "products-v1", "_id": "p-2", "routing": "t-7" } }
```

- The bulk request body is newline-delimited JSON — one action line, one source line, repeated — ending with a final newline. Send it as `application/x-ndjson`. A bulk request can return HTTP 200 and still have individual items that failed. Always check the top-level `errors` flag and every item's own status.
- Handle three kinds of bulk failures differently: retry overload-type failures (like rejections) with bounded exponential backoff plus jitter; treat version conflicts as something to reconcile, not blindly retry; send permanent failures (bad mapping, failed validation) to a monitored dead-letter path instead of retrying forever.
- A transport-level timeout means you genuinely do not know which items succeeded. Make retries safe for that case: use deterministic IDs, check source versions, and prefer idempotent operations. A scripted increment (`ctx._source.counter += 1`) is not idempotent — retrying it double-counts.
- Tune two knobs by measuring, not guessing: batch size in bytes, and the number of concurrent bulk requests. Watch actual throughput, p95/p99 latency, CPU, disk, rejection rate, and queue depth as you change them. Past a certain point, bigger batches or more concurrent workers make throughput worse, not better, because the cluster is already saturated.
- Apply backpressure as far upstream as possible. Keep any input that has not been acknowledged in a durable queue, and alert on that queue's age and on dead-letter growth.

## 8. Circuit Breakers and Memory Protection

Circuit breakers protect JVM heap memory, not disk space. Elasticsearch estimates how much memory an operation would use, and if that would push the node too close to running out of heap, it rejects the operation with a `circuit_breaking_exception` instead of letting the node crash with an out-of-memory error. A rejected request is a far better outcome than a dead node.

There is a hierarchy of breakers, each guarding a different pool of memory:

1. **Parent breaker** — caps the total memory tracked across every child breaker combined. Default is roughly 70% of heap if `indices.breaker.total.use_real_memory` is `false` (estimated accounting), or roughly 95% of heap if it is `true` (real-memory accounting — the common current default, since it measures actual JVM memory instead of adding up estimates).
2. **Request breaker** (commonly 60% of heap) — covers memory built to answer a single request, such as aggregation buckets and sort/script data.
3. **Fielddata breaker** (commonly 40% of heap) — covers in-heap fielddata built for `text` fields that lack doc values.
4. **In-flight-requests breaker** (commonly 100% of heap, so really capped by the parent) — covers the raw bytes of every transport/HTTP request currently in flight on the node.

A circuit-breaker rejection during a heavy bulk load or a large aggregation is the safety net doing its job. Just raising the configured limit — without fixing what is generating the memory pressure, such as an oversized aggregation, too many distinct field values, or too many large concurrent requests — only pushes the node closer to a real crash. Treat the rejection as a signal to shrink or redesign the offending work first.

Painless scripts, used in scripted bulk updates or ingest pipelines, are compiled once and the compiled form is cached (`script.cache.max_size`, `script.cache.expire`). A stored script, or an inline script that uses `params` instead of baking literal values into the script text, reuses that cached compiled form every time. But if every document's script text embeds different literal values directly, each one looks like a brand-new script to the cache, forcing recompilation on every single document — a hidden CPU cost that is easy to miss in a high-throughput scripted write path.

## 9. Safe Reindex and Schema Evolution

1. Create a new, versioned destination index with the updated mapping, shard settings, and template. Confirm you have the disk and recovery capacity to run both the old and new index at once.
2. Record a durable checkpoint on the source (or on the CDC stream), backfill the new index from that point, and keep replaying new changes — including deletes — as they happen. Apply ordering/version rules so a slow backfill cannot overwrite an update that arrived later.
3. Validate the new index: compare document counts, spot-check specific IDs, confirm mappings, check freshness, and test real queries for relevance. Handle any partial reindex failures explicitly rather than assuming everything succeeded.
4. Once the new index has caught up to an agreed watermark, switch the read and write aliases to it in a single atomic alias-update call. Check the response and confirm the alias membership now matches what you expect.
5. Keep monitoring after cutover, and keep a tested rollback plan ready — including a plan for how writes that land after cutover would reach the old index if you ever have to switch back. The alias swap itself is atomic only for routing metadata; it is not a transaction with the upstream writes, and it does not replace the catch-up step.

You cannot change a primary shard count in place. Reindexing into a new index is the general-purpose fix. The supported `split` and `shrink` operations also create new indices and have their own prerequisites and shard-count restrictions.

## 10. Hard Gotchas

Five concept pairs come up constantly in interviews and get blurred together. Keep each pair distinct:

| Concept A | Concept B | The actual difference |
|---|---|---|
| Translog | Lucene segment | An operation log for recovery vs. the indexed, searchable data structure itself. |
| Refresh | Flush | Makes recent writes searchable vs. creates a durable Lucene commit and rotates the translog. |
| GET | `_search` | Realtime single-document retrieval by ID vs. near-real-time distributed search across shards. |
| Primary replication | Search fan-out | Copying one write to every in-sync replica vs. picking just one copy per shard group to read from. |
| Idempotency | Ordering | Preventing a duplicate effect from a retried operation vs. preventing a stale/out-of-order operation from overwriting a newer one. |

- A refresh is a search visibility event, not the durability boundary, and does not erase the translog.
- Replica count is not a quorum. Active-shard admission, the current in-sync set, and durability are separate controls.
- Stable IDs alone do not ensure exactly-once processing, ordered updates, cross-rollover deduplication, or safe replay of non-idempotent scripts.
- Elasticsearch is typically a derived search projection: a database commit and an index write are not one distributed transaction. Use an outbox or equivalent durable event mechanism and reconciliation.
- A circuit-breaker rejection is a heap-protection signal, not a tunable annoyance; raising the limit without reducing the generating workload trades a clean rejection for a slower path to an eventual OOM.

## 11. Staff-Level Interview Sound Bites

- "An acknowledgement, a searchable document, and a recoverable backup are three different milestones."
- "A timeout means unknown outcome; make retries safe before increasing retry counts."
- "Replicas improve availability, but an outbox, ordered replay, and restore tests close different failure gaps."
- "A circuit breaker rejecting a request is cheaper than a node dying from an out-of-memory error."

## 12. Quick Reference

| Item | Practical reference |
|---|---|
| Translog durability | `request` is the standard default; `async` trades durability for less frequent syncing. |
| Default refresh interval | `1s` on an actively searched index; suppressed on idle indices until a search arrives. |
| Default write admission | Usually one active shard copy: the primary. |
| `refresh=wait_for` | Waits for search visibility; it is not an immediate refresh under normal listener capacity. |
| Bulk response | Evaluate each operation even if the HTTP status is successful. |
| Document concurrency | Use actual `_seq_no` and `_primary_term` values for conditional writes. |
| Parent circuit breaker | Roughly 70% of heap (estimated accounting) or roughly 95% of heap (real-memory accounting), version-dependent. |
| Request / fielddata breakers | Commonly 60% / 40% of heap respectively; verify current defaults for the running version. |
| Merge policy defaults | `floor_segment` 2 MB, `max_merged_segment` 5 GB. |

Verify version, deployment, effective settings, and failure policy before relying on defaults.
