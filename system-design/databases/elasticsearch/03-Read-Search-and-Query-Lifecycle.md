# Elasticsearch: Read, Search, and Query Lifecycle

## 1. Mental Map: The Read Path at a Glance

Two different request shapes take two genuinely different paths through the cluster — keep them mentally separate.

```text
GET BY ID                                  SEARCH (_search)
==========                                 ================

Client                                     Client
  |  GET /index/_doc/id?routing=...          |  GET /index/_search {query, sort, aggs}
  v                                          v
Coordinating node                          Coordinating node
  |  hash(id or routing) -> target shard      |  resolve index/alias/data stream ->
  v                                           |  expand to every relevant shard group
One active copy of that shard                v
  |  checks translog (uncommitted ops)   For EACH shard group, pick ONE copy
  |   + in-memory buffer + segments        (adaptive replica selection, or `preference`)
  |  (realtime -- does not wait on refresh)      |
  v                                              v
Document (or 404) returned directly   +----------- QUERY PHASE (scatter) -----------+
                                       | Each picked shard searches its own segments  |
                                       | -> local top-N doc IDs + scores + partial    |
                                       | aggregation buckets                          |
                                       +--------------------+--------------------------+
                                                             v
                                       +----------- REDUCE PHASE --------------------+
                                       | Coordinator merges all per-shard results,     |
                                       | sorts, keeps the global top-N                 |
                                       +--------------------+--------------------------+
                                                             v
                                       +----------- FETCH PHASE (gather) -------------+
                                       | Coordinator asks only the owning shards for   |
                                       | _source/fields of the final top-N hits        |
                                       +--------------------+--------------------------+
                                                             v
                                                 Response (hits + aggregations)
```

- GET by ID touches exactly one shard copy, and it can see very recent data — even data not yet refreshed — through the translog. That makes it realtime, not just near-real-time.
- `_search` always fans out to one copy of every relevant shard group, and it only ever sees refreshed, searchable segments. That makes it near-real-time. Its latency is bounded by whichever shard responds slowest, plus the coordinator's own reduce and fetch work.
- Neither path goes through the elected master. The master's job is managing cluster metadata — which shard copies exist and where they live — not executing, forwarding, or merging an actual data request.

## 2. GET by ID

`Client -> coordinating node -> route using ID or custom routing -> one active shard copy -> document response`

1. The coordinator resolves the concrete target index and calculates which shard owns the document, from its ID or from the routing value you supply.
2. Elasticsearch picks one available copy of that shard and retrieves the document. GET by ID is realtime by default: it can read recent state — including the translog — and return a document that was indexed moments ago, even before the next refresh has made it searchable.
3. If you used custom routing on write, you must supply that same routing value on GET. For a single-document operation, the alias must also resolve to exactly one concrete index.
4. `_source` filtering trims what comes back in the response, but it does not necessarily skip loading and decompressing the stored source on the server side. Synthetic source can behave differently here.

A realtime GET is not a multi-document transaction, not a cluster-wide consistent snapshot, and not proof that a `_search` can already see the same write.

## 3. Distributed Search Path

`Client -> coordinator -> one selected copy of each relevant primary shard group -> local query -> global reduction -> fetch -> response`

1. The coordinator resolves the target indices, aliases, or data streams, checks permissions, and works out which shard groups are actually relevant. Where possible, it prefilters and skips shards that cannot contain a match.
2. The coordinator picks exactly one active copy — primary or replica — per shard group. By default it uses **adaptive replica selection**: every node keeps a running average of how fast each shard copy it has queried has responded recently, plus how many requests are currently queued for that copy. The coordinator sends the query to whichever copy looks fastest right now, instead of simply round-robining between copies. You can turn this off (`cluster.routing.use_adaptive_replica_selection`), and a search `preference` (such as `_local`, or a custom string) can override it — for example, to pin repeated searches to the same copy so they benefit from its cache.
3. **Query phase:** each selected shard executes against its own searchable segment readers. It finds local top hits, sort values, and partial aggregation results.
4. **Reduce phase:** the coordinator merges every shard's local top hits and intermediate aggregation results, picks the global winners, and computes whatever final reductions the aggregation supports. The exact behavior depends on the aggregation type and its distributed-execution model.
5. **Fetch phase:** the coordinator asks only the shards that own the final hits for their `_source`/fields, highlighting, and other fetch data.
6. The coordinator assembles the hits, aggregation results, per-shard status, timing, and timeout information into one response.

- Search is near-real-time: what it sees is based on refreshed readers, not necessarily every write that has already been acknowledged. A distributed search is also not one atomic, cluster-wide snapshot taken at a single instant — different shards can reflect slightly different points in time.
- A search can return HTTP 200 and still be a partial answer. Always check `_shards.failed` and `timed_out`. Set `allow_partial_search_results=false` if an incomplete answer should fail outright instead of silently looking complete.
- More replicas can add read capacity and availability, but they do not automatically fix latency — cross-shard fan-out, coordinator work, data skew, CPU, and disk can still dominate how long a search takes.

## 4. Query Coordination Architecture

A cluster-level view of where a search physically travels, independent of the step-by-step phases above.

```text
                        +----------------------------+
                        |   Master-eligible nodes    |
                        |  (cluster state, alloc.)   |
                        |  NOT on the search path     |
                        +----------------------------+

      Client
        |  _search request (any node can coordinate)
        v
+-------------------------- Coordinating node --------------------------+
| resolves index/alias/data stream -> shard groups -> picks one copy    |
| each                                                                   |
+------+-------------+-------------+-------------+----------------------+
       | query        | query        | query        | query
       v              v              v              v
  +---------+    +---------+    +---------+    +---------+
  |Data Node|    |Data Node|    |Data Node|    |Data Node|
  | P0 / R0 |    | P1 / R1 |    | P2 / R2 |    | P3 / R3 |
  +----+----+    +----+----+    +----+----+    +----+----+
       | local top-N   | local top-N   | local top-N   | local top-N
       +-------+-------+-------+-------+-------+-------+
               v               v               v
                   Coordinating node -- reduce (merge + sort)
                             |
                             | fetch _source/fields from owning shards only
                             v
                      Merged response -> Client
```

- In the diagram, `Pn` is the primary copy of shard `n` and `Rn` is its replica copy. For any single search, the coordinator picks exactly one of `{Pn, Rn}` per shard group — never both. So replicas give you more read capacity and failover across *different* searches running at the same time; they do not parallelize a single query across both copies of the same shard.
- "Coordinating" is a role any request happens to trigger, not a fixed job assigned to one node. Any node — including an ordinary data node — can receive a client's `_search` request and act as its coordinator. A dedicated coordinating-only node (no master, data, or ingest role) is an optional design choice: it isolates the fan-out/reduce/fetch CPU and heap cost on large, high-QPS clusters so that work doesn't compete with indexing or storage.
- Current versions also support a **batched query phase**. Instead of sending one network request per shard, the coordinator sends one request per data node, covering every shard that node holds for this search. That data node then pre-reduces its own shards' results locally before sending back just one combined result. This cuts both network round trips and coordinator-side merge work on searches that fan out across many shards.
- The master node's only job here is publishing cluster state — which shard copies exist and which data nodes hold them — so the coordinator knows where to send the query. The master does not execute, forward, or merge the search itself. That is why a cluster can keep searching normally while a master election is happening, as long as the shard copies themselves stay available.

## 5. Query Construction

| Requirement | Common query | Important distinction |
|---|---|---|
| Analyzed full-text search | `match` on a `text` field | Query input is analyzed; relevance scoring is normally applied. |
| Exact status, tenant, or ID | `term` on a `keyword` field | Searches for an exact indexed term, not the original analyzed sentence. |
| Exact phrase or proximity | `match_phrase` | Position information and analyzer behavior matter. |
| Date or numeric constraints | `range` | Match field types and time-zone assumptions. |
| Required business filters | `bool.filter` | Filters restrict eligibility without affecting relevance score; caching is conditional. |
| Weighted text clauses | `bool.must` / `should` and boosts | Validate ranking with representative queries and labels. |
| Group or metric | Aggregations | High-cardinality buckets can consume substantial heap and coordinator resources. |

```json
GET /products-v1/_search
{
  "_source": ["name", "price"],
  "query": {
    "bool": {
      "must": [{ "match": { "name": "blue mouse" } }],
      "filter": [
        { "term": { "tenant_id": "t-7" } },
        { "range": { "price": { "lte": 50 } } }
      ]
    }
  },
  "sort": [{ "_score": "desc" }, { "updated_at": "desc" }]
}
```

The tenant filter is necessary but is not itself a complete security boundary; apply authenticated tenant authorization and appropriate index or document-level controls.

## 6. Fetching and Aggregations

- `_source` filtering limits the JSON that comes back, but stored `_source` is kept as a single field internally and may still need to be loaded and parsed off disk. Measure fetch time and response size separately — trimming the response doesn't automatically mean less server-side work.
- `docvalue_fields` efficiently retrieves supported column-oriented fields, such as keyword, numeric, and date fields. It cannot reconstruct arbitrary analyzed full text or the original nested JSON structure.
- `stored_fields` only works for fields explicitly marked as stored in the mapping. Don't change source/storage settings casually — check the impact on updates, reindexing, recovery, and anything downstream that reads `_source`.
- A terms aggregation returns the top buckets, not necessarily every unique value, and the distributed bucket-selection process can introduce some count error. Check the error indicators the response provides. If you genuinely need every bucket, use a composite aggregation with pagination instead.
- Keyword terms aggregations often rely on global ordinals — a structure that maps each segment's local terms to one shard-wide numbering. High cardinality and frequent refreshes make this structure expensive to build and hold in memory. Loading it eagerly just moves that cost onto refresh instead of eliminating it.
- Always set `size: 0` on an aggregation-only request, so you don't pay for fetching hits you don't need. Separately bound time ranges, bucket cardinality, shard fan-out, and the number of concurrent expensive queries.
- `search.max_buckets` (default 65,536) is a dedicated, cluster-wide guard on total bucket count per request — separate from the memory circuit breakers covered in the write-lifecycle notes. It commonly trips first, before memory pressure is severe enough to hit a breaker, and fails the request with a `too_many_buckets_exception` naming the actual bucket count. A deep `date_histogram`/`terms` nesting is the usual cause: each level multiplies the bucket count of the level below it, so three nested terms aggregations with 100 buckets each can reach a million buckets long before any single level looks large on its own.
- A cardinality aggregation never counts exactly at scale — it uses HyperLogLog++ (HLL++), a probabilistic sketch, not an exact count. `precision_threshold` (default 3000, capped at 40000) is the unique-value level below which results stay very close to exact; above that threshold, the aggregation trades accuracy for memory, at roughly `precision_threshold x 8` bytes per metric. The response gives you no visible flag that the number is approximate, so treat any high-cardinality distinct-count as an estimate by default.
- A percentiles aggregation defaults to the t-digest algorithm (tunable via `compression`), which favors accuracy at the tails while using modest memory. HDR Histogram is an alternative: it gives a fixed, known worst-case error (expressed in significant digits) and merges faster, at the cost of a larger, pre-allocated memory footprint. Reach for HDR Histogram when you're tracking latency SLOs and a guaranteed error bound matters more than peak memory efficiency.

| Cache | What it helps | Limitation |
|---|---|---|
| Node query cache | Eligible repeated filter-context results on segments | Not every filter is cached; eligibility and segment changes matter. |
| Shard request cache | Repeated eligible shard-level search responses, especially aggregation-only requests | Normally caches `size: 0` requests by default; refresh or mapping changes can invalidate entries. |
| OS page cache | Repeated reads of Lucene segment files | Competes for machine memory with the JVM and other processes. |

Caches do not compensate for unbounded fan-out or high-cardinality queries.

## 7. Autocomplete, Percolation, and Index Sorting

| Need | Approach | Trade-off |
|---|---|---|
| Sub-millisecond prefix autocomplete | `completion` field, queried via the dedicated suggest API | Backed by an in-memory FST kept off the normal query path; extremely fast, but vocabulary changes need reindexing and it combines poorly with arbitrary filters. |
| Flexible prefix search combined with filters/boosts | `search_as_you_type` / edge n-gram fields, queried as an ordinary `multi_match` with `bool_prefix` | Pre-generated prefix subwords live in the normal inverted index, so it composes with filters and scoring like any query; larger index size and reindex needed to change tokenization. |
| "Does this new document match any saved query/alert?" | `percolate` query against a `percolator`-typed field | Reverses the usual direction: stored queries are matched against an incoming document using a temporary in-memory Lucene index per request; built for alerting/classification, not bulk full-text search. |
| Faster top-N sorted queries, smaller disk footprint for sort-adjacent data | Index sorting (`index.sort.field`) | Pre-sorted segments let a sort-matching query terminate early and can let compound filters skip whole document blocks; indexing throughput can drop roughly 40-50%, so it suits read-heavy, lower-ingest-rate workloads rather than high-volume log/metric ingestion. |

- Completion suggester, `search_as_you_type`, and index sorting are all specialization trade-offs between indexing cost/flexibility and query-time latency; the right choice depends on whether the vocabulary changes often, whether filters must combine with the suggestion, and whether the workload is ingest-heavy or query-heavy.

## 8. Pagination and Stable Views

| Approach | Use | Cost or limitation |
|---|---|---|
| `from` + `size` | Small, shallow user pages | Each shard must collect and discard earlier hits; the result window is limited. |
| Point in time (PIT) + `search_after` | Deep sequential pages or exports requiring a stable search view | Keep the PIT alive, use a stable sort and the most recently returned PIT ID, and close it promptly. |
| Scroll | Some batch-processing workflows | Holds search contexts and resources; PIT plus `search_after` is generally preferred for deep pagination. |

1. Open a PIT against the target index or alias, choosing a bounded keep-alive.
2. Search using that PIT and a stable sort order. Take the complete `sort` array from the last hit in the response and use it as the next request's `search_after` value — preserve every value and its type exactly.
3. Use the latest PIT ID that Elasticsearch returned for the next page. Only renew it when actually needed, and close the PIT as soon as you're done.
4. Handle PIT expiration, shard failures, and interrupted exports explicitly. A PIT holds a stable search view, not a backup and not an indefinitely available transaction.

Any update made after the PIT opens is simply not part of that existing view. Without a PIT (or another stable snapshot), refreshes happening between pages can cause missing or duplicated hits.

### PIT example

```text
POST /products-v1/_pit?keep_alive=1m
```

Use the returned PIT ID in the first search:

```json
POST /_search
{
  "size": 100,
  "pit": { "id": "PIT_ID", "keep_alive": "1m" },
  "sort": [{ "updated_at": "asc" }, { "_shard_doc": "asc" }],
  "query": { "match_all": {} }
}
```

For the next page, retain the query and sort, replace the PIT ID with the latest returned ID, and add `"search_after": ["2025-01-01T10:00:00.000Z", 12345]`. Replace this illustrative array with the actual last hit's complete `sort` array, preserving value types.

```json
DELETE /_pit
{ "id": "LATEST_PIT_ID" }
```

`search_after` without a PIT is possible when a changing view is acceptable; it does not freeze results across refreshes.

## 9. Relevance, Vectors, and Hybrid Search

- BM25 is the default scoring approach for `text` fields. It matches analyzed terms, and its score is sensitive to how rare a term is, how often it repeats in a document (with diminishing returns), and the document's length.
- Vector search compares embeddings to find semantically similar documents, not just exact keyword matches. Approximate k-nearest-neighbor search trades off recall against latency and resource use, and the embedding model has to stay compatible with how the index was built.
- Hybrid search combines a lexical candidate list and a vector candidate list, often using a rank-fusion method where one is available. Lexical and vector scores are not automatically on the same scale, so evaluate any fusion or reranking step against labeled queries rather than assuming it just works.
- Apply the same tenant and authorization constraints to every retrieval path, including vector search and reranking. Measure recall, relevance, tail latency, and cost against the actual corpus, not a small sample.

## 10. Diagnosing Slow or Incorrect Searches

| Symptom | Investigate | Likely intervention |
|---|---|---|
| Recent write missing | GET with correct routing, refresh state, alias and filters | Adjust freshness requirement; selectively use `refresh=wait_for`. |
| High p99, low average | Slow shard, hot node, GC, queue, disk, fan-out | Fix skew or expensive query; add capacity only after locating the bottleneck. |
| Correct documents, poor rank | Analyze tokens, explain scores, inspect shard-local statistics and labels | Tune analyzers, boosts, synonyms, or ranking; test relevance. |
| High fetch time | `_source` size, highlights, large result pages, network | Return fewer hits or fields; test suitable doc values and payload limits. |
| High aggregation memory | Bucket cardinality, shard count, nested/expensive fields | Bound query, use composite pagination, redesign aggregation or capacity. |
| Missing or misleading results | Shard failures, timeout, PIT expiration, incorrect routing/filter | Surface partial failures; reconcile against a trusted baseline. |

- Use query profiling, slow logs, hot threads, and node/shard metrics together with controlled load tests. Keep in mind profiling itself adds overhead, so its numbers are not the same as end-to-end client latency.
- Tail latency is generally set by whichever participating shard is slowest, plus coordinator and network overhead on top. More shards can increase parallelism, but they also increase fan-out and coordination work — it's a trade-off, not a free win.

## 11. Hard Gotchas

- `term` on an analyzed `text` field may not find the original sentence at all. Check how the field was analyzed, and use `match` (or the field's `keyword` sub-field) instead.
- A fresh realtime GET does not mean `_search` is fresh too, and an HTTP 200 search response does not mean every shard actually succeeded.
- Deep offset paging multiplies the work every shard has to do. Use a stable sort and a PIT — it matters even if a small test with few documents looks fine without one.
- Trimming `_source` in the response reduces what comes back, but it does not necessarily reduce disk reads on the source. Adding replicas does not fix a bad query or a hot, skewed shard.
- A cardinality or percentiles result that looks like an exact number is still a probabilistic estimate. A low `precision_threshold`/`compression` setting, or very high cardinality, can widen the real error — even while the response keeps showing one clean-looking number.

## 12. Staff-Level Interview Sound Bites

- "Search latency is a distributed fan-out problem: the slowest shard and the coordinator both matter."
- "I treat partial results as an explicit product decision, not a successful HTTP status."
- "For deep pagination, I preserve a stable view and cursor instead of repeatedly discarding earlier hits."
- "Cardinality and percentiles aggregations are sketches, not exact counts; I size `precision_threshold` and `compression` to the error the product can tolerate."

## 13. Quick Reference

| Item | Practical reference |
|---|---|
| Document GET | Realtime by default; custom routing must match the write. |
| Search visibility | Near-real-time after refresh, subject to effective settings. |
| Default result window | Commonly 10,000 for `from + size`; configurable per index. |
| Search copies | Normally one active copy per relevant shard group per search, chosen via adaptive replica selection by default. |
| Deep paging | PIT plus `search_after`, with the latest PIT ID and full last-hit sort values. |
| Cardinality aggregation | HyperLogLog++; `precision_threshold` default 3000, capped at 40000. |
| Percentiles aggregation | t-digest by default (`compression` tunable); HDR Histogram as a fixed-error alternative. |
| Bucket count guard | `search.max_buckets` default 65,536; trips `too_many_buckets_exception` independent of circuit breakers. |

Verify version, effective settings, query behavior, and application completeness requirements.
