# Elasticsearch: Architecture and Data Modeling

## 1. Mental Model

- Elasticsearch is a distributed search and analytics engine built on Apache Lucene. It stores JSON documents and supports full-text search, structured filters, aggregations, and near-real-time search.
- A cluster contains nodes. An index is a logical collection of documents, and it has primary shards plus optional replica copies. Each shard copy is an independent Lucene index, composed of immutable segments.
- A primary shard owns a subset of the index's documents. Its replicas hold the same logical shard data; other primary shards hold different document subsets entirely.
- An index is not a relational table with transactions, joins, and constraints. A common pattern keeps a transactional database as the source of truth and projects searchable documents into Elasticsearch.
- Elasticsearch 8 and later do not support mapping types. `_doc` in an API path is an endpoint name, not a document type.

## 2. Components and Responsibilities

| Component | Responsibility | Important distinction |
|---|---|---|
| Document | JSON object identified by `_id` within its index and routing context | An ID is not a global cross-index uniqueness constraint. |
| Mapping | Field types, analyzers, and indexing behavior | Mapping changes may require a new index and reindexing. |
| Primary shard | Accepts and orders writes for its shard | Primary count is fixed when an index is created. |
| Replica shard | Additional copy for availability and read capacity | Replicas add storage and write work; they are not backups. |
| Master-eligible node | Participates in election and cluster-state management | The elected master manages metadata and allocation, not every request. |
| Data node | Holds shard copies and executes shard operations | Disk, page cache, CPU, and heap jointly constrain performance. |
| Ingest node | Runs configured ingest pipelines before indexing | Pipeline work and failures affect ingest throughput. |
| Coordinating node | Routes requests and combines responses | Every node coordinates requests it receives; a coordinating-only node has no other assigned roles. |

- In production, isolate master-eligible nodes when workload size or contention warrants it. Role allocation depends on deployment and service tier.
- The elected master publishes cluster state: indices, mappings, shard allocations, aliases, and membership. Data requests go to relevant shard copies, not through the master as a mandatory hop.
- A shard copy and another copy of that same shard cannot be placed on the same node. Zone-aware allocation needs explicit configuration or a managed-service equivalent.

### Node roles in practice

- A node's roles are a configured list, not one fixed type. The available roles are `master`, `data` (or a more specific data-tier role: `data_content`, `data_hot`, `data_warm`, `data_cold`, `data_frozen`), `ingest`, `ml`, `transform`, `remote_cluster_client`, and `voting_only`. A node with an empty role list is coordinating-only.
- By default, a new node takes on every role unless configured otherwise. Good production design narrows this deliberately: keep master-eligible nodes away from heavy data/query load, give hot-tier nodes fast local disks, and add coordinating-only nodes to absorb fan-out/reduce work on large clusters.
- `voting_only` lets a master-eligible node act as a tie-breaker in elections without ever actually becoming the active master. It still sits on the critical path for publishing cluster state, so it needs reliable network connectivity, even though it can run on lighter hardware than a true master.
- `remote_cluster_client` is required on any node that originates cross-cluster search or replication traffic. `ingest` is required to run ingest pipelines. `transform` and `ml` each gate their own subsystem.

## 3. Document Modeling and Mappings

| Need | Modeling choice | Trap |
|---|---|---|
| Search a description | `text`, with a suitable analyzer | A term query does not analyze the input like a match query. |
| Exact ID, status, tag, sorting, or terms aggregation | `keyword` | Exact matching uses the indexed value, possibly changed by a configured normalizer. |
| Numeric range or arithmetic | Numeric type selected for the domain | Numeric-looking identifiers may be better as `keyword`. |
| Both full-text and exact title | `text` plus a `keyword` multi-field | Long keyword values may be omitted from indexing under `ignore_above`. |
| Arrays of related objects | `nested` when fields must match within the same array element | Ordinary object arrays are flattened; nested documents and queries have a cost. |
| Arbitrary keys | Constrain keys or consider `flattened` where suitable | Uncontrolled dynamic fields can cause mapping explosion. |
| Relationship data | Denormalize common read paths; use join only when justified | Updates can require fan-out; joins and nested data add query or indexing cost. |

- Explicit mappings and index templates prevent accidental field-type conflicts. Dynamic mapping is convenient for exploration but can create inconsistent types and excessive fields.
- `_source` normally stores the submitted document for retrieval, updates, and reindexing. Synthetic source modes may reconstruct it differently. Disabling or pruning source limits recovery and update options.
- An index alias decouples applications from physical index names. A data stream groups append-oriented, timestamped documents across rollover-managed backing indices.
- Data streams only accept append-style writes. A targeted document update or delete needs the correct backing index, and rollover means a stable ID alone does not deduplicate across all backing indices.
- A parent/child join field can keep independently updated children separate from a parent, but queries incur join overhead and related documents must use routing that places them on the same shard. Prefer denormalization when its update fan-out is acceptable.

### Example mapping

```json
PUT /products-v1
{
  "settings": { "number_of_shards": 2, "number_of_replicas": 1 },
  "mappings": {
    "dynamic": "strict",
    "properties": {
      "tenant_id": { "type": "keyword" },
      "name": {
        "type": "text",
        "fields": { "exact": { "type": "keyword", "ignore_above": 256 } }
      },
      "price": { "type": "scaled_float", "scaling_factor": 100 },
      "updated_at": { "type": "date" }
    }
  }
}
```

`scaled_float` rounds to the configured scaling factor; choose precision and representation deliberately for financial data.

## 4. Lucene Analysis and Inverted Index

1. A field's analyzer applies character filters, a tokenizer, and token filters. For example, an analyzer may tokenize, lowercase, remove stop words, stem, or expand synonyms.
2. The inverted index maps each term to postings: documents containing that term and, depending on field options, frequency, positions, and offsets.
3. A query finds candidate documents from postings; positions enable phrase/proximity matching. Exact terms and analyzed full text use different query semantics.
4. Doc values provide an on-disk column-oriented representation for supported fields, useful for sorting and aggregations. They are separate from `_source` and the inverted index.
5. Segment merges consolidate immutable segments and eventually reclaim deleted-document space. Merges consume I/O and CPU; they are not required for every write.

**Example:** `blue -> [doc1, doc2, doc3]`; `mouse -> [doc1]`. An AND query intersects postings; an OR query combines them. Actual analysis and index options determine the resulting terms. See Section 5 for a complete worked example across multiple segments and a merge.

## 5. Lucene Index Internals: A Worked Example

A shard copy is one Lucene index. This walks four documents through segments, postings, a soft delete, and a merge, to make "a shard is actually many segments" concrete.

**Setup:** a `text` field analyzed with a lowercase/whitespace analyzer; two documents are indexed, then a refresh runs, then two more are indexed and refreshed again.

**Segment `_0`** (created by the first refresh):

| Segment-local doc ID | Document text |
|---|---|
| 0 | "Blue Mouse" |
| 1 | "Blue Keyboard" |

Resulting postings, `term -> [(docID, term frequency), ...]`:

```text
blue     -> [(0,1), (1,1)]
mouse    -> [(0,1)]
keyboard -> [(1,1)]
```

**Segment `_1`** (created by the second refresh):

| Segment-local doc ID | Document text |
|---|---|
| 0 | "Red Mouse" |
| 1 | "Blue Monitor" |

```text
red      -> [(0,1)]
mouse    -> [(0,1)]
blue     -> [(1,1)]
monitor  -> [(1,1)]
```

- Segment-local doc IDs are only unique *within* their own segment. Lucene gives each segment a base offset to convert a local ID to a shard-wide external ID — for example, segment `_0` covers external IDs 0-1 and segment `_1` covers external IDs 2-3. At this point the shard holds two independent, immutable segments, each separately searchable; a query's results are the union/intersection of per-segment results, combined by the coordinating code before being returned.

**A delete happens:** the document at local doc 1 in segment `_0` ("Blue Keyboard") is deleted.

- Lucene does not rewrite `_0`. It flips a bit in that segment's *live docs* bitset for local doc 1. The segment file and its postings referencing doc 1 are untouched until a merge actually runs.
- A search immediately after this delete still has to consult the live-docs bitset to filter out doc 1 on every relevant term — correct results, but the dead posting keeps costing a small amount of read overhead until it is physically removed.

**Merge:** `TieredMergePolicy` selects `_0` and `_1` to merge into a new segment `_2`.

- Deleted documents are dropped *during* the merge, not before it — merging is the only operation that reclaims their space. Only the 3 live documents carry over: "Blue Mouse", "Red Mouse", "Blue Monitor".
- The merged segment gets new, sequential local doc IDs: 0 = Blue Mouse, 1 = Red Mouse, 2 = Blue Monitor.
- Merged postings:

```text
blue     -> [(0,1), (2,1)]
mouse    -> [(0,1), (1,1)]
red      -> [(1,1)]
monitor  -> [(2,1)]
keyboard -> (absent — its only document was deleted and dropped by the merge)
```

- This is the concrete mechanism behind two facts used elsewhere in these notes: a refresh creates a new *searchable* segment without touching the translog at all, and only a merge — not a refresh, not a flush by itself — actually reclaims the disk and heap cost of deleted documents. A shard that deletes and re-indexes heavily without merging keeps paying for dead postings it can already ignore but has not yet discarded.
- The term dictionary (FST), points (BKD tree), and doc values described in Section 6 are rebuilt per segment at write time, and then re-encoded for the surviving documents during a merge exactly as the postings above were. A merge is a full rewrite of every per-segment structure for the documents that survive it, not just a postings-list concatenation — which is why large merges are genuinely I/O- and CPU-heavy.

## 6. Lucene Internals: Term Dictionaries, Points, and Codecs

- The term dictionary is not a flat, sorted list of terms. Lucene stores it as an FST (finite state transducer) — a compact graph that shares common prefixes and suffixes across terms, and maps each term straight to its postings location. A lookup costs roughly the length of the term you're searching for, not `O(log(term count))` over a huge list. It is also small enough to stay effectively resident in memory, unlike the deprecated in-heap fielddata it replaced for text lookups.
- Numeric, date, and geo-point fields don't use the inverted index at all. They use a separate structure called points: a block K-D tree (BKD tree) that sorts values into leaf blocks — commonly around 512 values each — and can prune away whole subtrees that can't match a range. This is exactly why range and geo-distance queries on properly typed numeric/date fields are fast without ever touching postings.
- Doc values are yet another on-disk structure: a per-field, per-segment columnar store, written at flush time, used for sorting, aggregations, and scripts. They are memory-mapped and friendly to the OS page cache, which is why doc-value-backed sorting and aggregation beat the old heap-resident fielddata approach. Fielddata is still used only for analyzed `text` fields that lack doc values, and it is costly enough that it is generally avoided.
- Stored fields (`_source`) are compressed using a codec. The default favors faster indexing and retrieval; `best_compression` trades extra CPU for a smaller footprint. This choice matters most for colder, rarely queried data, where disk cost outweighs CPU cost.
- Segment merges run under a `TieredMergePolicy`. Two defaults shape its behavior: `index.merge.policy.floor_segment` (2 MB) treats small segments as equal-sized, so indexing doesn't leave behind an ever-growing tail of tiny segments; `index.merge.policy.max_merged_segment` (5 GB) caps how large a normal, non-forced merge can make one segment. A shard holding many gigabytes of data can therefore still end up with several large segments — that is expected, not a sign the merge policy is misconfigured.

## 7. Relevance and Ranking

- Term frequency (TF) counts how often a term appears in one document. Document frequency (DF) counts how many documents contain that term at all. Inverse document frequency (IDF) is derived from DF, so a term that is common in this document but rare across the whole index scores as more relevant than a term that is common everywhere.
- **Worked TF-IDF illustration** (teaching intuition, not Elasticsearch's exact formula): five single-field documents — `"Blue Mouse"`, `"Painting of a Blue Mountain under a Blue Sky"`, `"Blue Smartphone"`, `"Red Keyboard"`, `"Black Smartphone"` — searched for the term `blue`.

  | Document | TF(`blue`) | Contains `blue`? |
  |---|---|---|
  | Blue Mouse | 1 | Yes |
  | Painting of a Blue Mountain under a Blue Sky | 2 | Yes |
  | Blue Smartphone | 1 | Yes |
  | Red Keyboard | 0 | No |
  | Black Smartphone | 0 | No |

  `blue` appears in 3 of 5 documents, so `IDF = ln(5/3) ≈ 0.51`. `relevance_score = TF x IDF` gives: Blue Mouse `1 x 0.51 = 0.51`; the painting doc `2 x 0.51 = 1.02`; Blue Smartphone `1 x 0.51 = 0.51`; Red Keyboard and Black Smartphone `0`. The painting document ranks highest purely because it repeats the term, which is exactly the raw-TF-IDF weakness BM25's frequency saturation and length normalization correct for.
- The default text similarity is BM25 (Okapi BM25): it keeps IDF's rarity signal but applies diminishing returns for repeated terms (so the painting document above would not dominate by three times) and document-length normalization. Field boosts and query structure also affect scores.
- By default, distributed scoring uses each shard's own local term statistics, so relevance can shift depending on how documents happen to be distributed across shards. `dfs_query_then_fetch` gathers global statistics first, at extra cost — benchmark whether that accuracy improvement is actually worth it for your workload.
- Judge relevance with representative labeled queries and metrics, not only a plausible individual result. Search analyzers, synonyms, filters, and business ranking signals are product decisions.

## 8. Hard Gotchas

- An Elasticsearch index is a logical collection; a Lucene index is one shard copy. Conflating them obscures distributed fan-out and replica costs.
- Indexing a JSON field does not imply it is suitable for full-text search, exact matching, sorting, and aggregations simultaneously.
- A replicated search index is not a relational transaction coordinator, unique constraint across indices, or backup.
- A coordinator merges shard results; an elected master is not inherently a search or indexing gateway. A node may perform several roles.
- Term dictionary (FST), points (BKD tree), and doc values are three distinct on-disk structures. A field indexed for full-text search is not automatically efficient to sort, range-filter, or aggregate on; each access pattern depends on the structure actually built for that field.

## 9. Staff-Level Interview Sound Bites

- "Model the query and update patterns first; the mapping and shard plan follow."
- "Denormalization buys fast reads by moving relationship maintenance into the write pipeline."
- "Relevance is a measured product outcome; BM25 is a baseline, not a guarantee of business relevance."
- "Postings, points, and doc values are different storage structures for different access patterns; the mapping decides which ones exist for a field."

## 10. Quick Reference

| Item | Practical reference |
|---|---|
| Default index primary shards | 1 in current standard index settings; templates or deployment settings can override it. |
| Default index replicas | 1 in current standard index settings; allocation requires another eligible node. |
| Copy count | Primary shard count multiplied by `(1 + replica count)`. |
| Default text relevance | BM25, unless mapping or query configuration changes it. |
| Mapping types | Removed in Elasticsearch 8; `_doc` is an API endpoint component. |
| Term dictionary structure | FST (finite state transducer); shares prefixes/suffixes across terms. |
| Numeric/date/geo index structure | Points (BKD tree), separate from the inverted index and doc values. |
| Merge policy defaults | `floor_segment` 2 MB, `max_merged_segment` 5 GB under `TieredMergePolicy`. |

Verify version, deployment, settings, and measured workload before quoting defaults or sizing.
