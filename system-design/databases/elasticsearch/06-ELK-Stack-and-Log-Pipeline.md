# Elasticsearch: ELK Stack and Log Pipeline

## 1. Mental Model

- The "Elastic Stack" (ELK) is the operational pipeline built around Elasticsearch for collecting, shipping, transforming, storing, and visualizing machine data: logs, metrics, and traces. Beats/Elastic Agent collect; Logstash or ingest pipelines transform; Elasticsearch stores and indexes; Kibana visualizes and searches.
- None of these components change how Elasticsearch itself stores or searches a document once it arrives; they exist to get well-formed, parsed documents into an index reliably and at volume.

```text
Application / host logs
        |
        v
Elastic Agent or Beats   (lightweight per-host collectors: Filebeat, Metricbeat, ...)
        |  ship events directly, or via:
        v
Logstash (optional)      server-side pipeline: input -> filter -> output
        |
        v
Elasticsearch             ingest pipelines can also transform documents here, inline
        |                 (data stream + ILM-managed backing indices for append-heavy data)
        v
Kibana                    search, dashboards, alerting, analysis
```

## 2. Components

| Component | Role | Key distinction |
|---|---|---|
| Beats | Lightweight, single-purpose per-host shippers (Filebeat for logs, Metricbeat for metrics, Packetbeat for network, and others) | Minimal transformation by design; built for a small resource footprint, not heavy processing. |
| Elastic Agent | A single per-host agent managing multiple integrations/policies centrally | Reduces the per-host footprint of running many separate Beats; centrally managed through Fleet. |
| Logstash | Server-side data processing pipeline: input -> filter -> output | Heavier-weight than Beats or ingest pipelines; suited to complex multi-source transforms, enrichment lookups, and fan-out to multiple outputs. |
| Ingest pipeline | Transforms documents inside Elasticsearch itself before indexing, via `_ingest` processors | Needs no separate process to run or scale, but shares node CPU and heap with ordinary indexing and search work. |
| Elastic APM / OpenTelemetry | Captures distributed traces, service maps, and application performance metrics, then indexes them as Elasticsearch documents | Traces use the same storage/search engine as logs and metrics; correlating a trace with its logs is a shared `trace.id`/`span.id` field, not a different system. |
| Elasticsearch | Stores, indexes, and searches the resulting documents | The system of record for search; not itself a shipping or transformation tool. |
| Kibana | Browser-based search, visualization, dashboards, and alerting | Reads from Elasticsearch; does not ingest or transform data on its own. |

## 3. Designing a Production Log Pipeline

- Parse structured fields and timestamps at the edge (Beats, Logstash, or an ingest pipeline) rather than relying on dynamic mapping to guess types from raw strings.
- Redact or drop sensitive fields before indexing. Treat this as a correctness requirement, not an afterthought: replicas, snapshots, and any downstream consumer all inherit whatever was actually indexed.
- Constrain dynamic fields (`"dynamic": "strict"` or an explicit allow-list) so a malformed or adversarial log line cannot create unbounded new mapped fields.
- Buffer bursts durably — a queue or topic ahead of the pipeline, or a persistent queue inside Logstash — so a traffic spike or a slow Elasticsearch cluster degrades latency rather than data completeness.
- Send malformed or failed events to an observable, monitored failure path instead of silently dropping them; alert on its growth and age.
- Use a data stream with an ILM or data-stream lifecycle policy for append-oriented logs: roll over on measured size or age, move through hot/warm/cold/frozen tiers, and delete on a retention schedule. Do not rely on manually created daily indices at meaningful scale.
- For distributed tracing in a cloud-native/microservices environment, propagate a shared `trace.id` across every service a request touches (the usual mechanism is an OpenTelemetry- or W3C-compatible header passed hop to hop) and index spans alongside logs and metrics in Elasticsearch. That shared ID is what lets an investigation jump straight from a slow or failing trace to the exact log lines and host/pod metrics for the same request, instead of correlating by timestamp alone.

## 4. Hard Gotchas

- Logstash and an Elasticsearch ingest pipeline solve overlapping problems; running both for the same transform duplicates CPU cost and configuration surface for no benefit.
- An output configured to retry indefinitely without a bounded, durable queue in front of it can itself become a backpressure and durability problem instead of solving one.
- A Kibana dashboard that looks normal does not prove ingestion is complete. Alert directly on ingestion lag and parsing-failure counts; do not treat dashboard appearance as the completeness signal.
- Pointing many Beats or Logstash instances at Elasticsearch ingest pipelines shifts CPU and heap pressure onto nodes that are also trying to serve queries. Isolate ingest-heavy workloads on dedicated ingest-role nodes once volume is high enough to matter.

## 5. Staff-Level Interview Sound Bites

- "Beats and Logstash solve the shipping problem; Elasticsearch's own ingest pipelines solve light in-cluster transforms. Pick one path per transform, not both."
- "A log pipeline's correctness bar is durability and redaction before volume; losing or leaking logs is worse than losing some query speed."
- "ILM and data streams exist so retention and tiering are a declared policy, not a fleet of manually managed daily indices."

## 6. Quick Reference

| Item | Practical reference |
|---|---|
| Beats | Per-host, single-purpose, low-footprint shippers (Filebeat, Metricbeat, and others). |
| Elastic Agent | Single per-host agent managing multiple integrations through Fleet. |
| Logstash | Server-side pipeline: input -> filter -> output; heavier than Beats or ingest pipelines. |
| Ingest pipeline | In-cluster document transform via `_ingest` processors; shares node resources with indexing and search. |
| Kibana | Visualization, search, and alerting layer; does not ingest or transform data itself. |
| Log retention pattern | Data stream + ILM: rollover -> hot -> warm/cold/frozen -> delete. |
| Distributed tracing | Elastic APM / OpenTelemetry spans indexed in Elasticsearch; `trace.id` correlates a trace with its logs and metrics. |
