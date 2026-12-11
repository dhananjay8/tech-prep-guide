# Azure System Integration and Messaging

## 1. Service Bus vs. Event Grid vs. Event Hubs

| | Azure Service Bus | Azure Event Grid | Azure Event Hubs |
|---|---|---|---|
| Model | Enterprise message broker: queues (point-to-point) and topics/subscriptions (pub/sub) | Reactive event routing (pub/sub) for discrete notifications | Big-data event/telemetry streaming (partitioned log) |
| Payload | The actual business message/command | A lightweight notification that something changed | High-volume raw data/telemetry stream |
| Delivery | PeekLock supports redelivery; ordered processing requires sessions and sequential handling | HTTP push retries; namespace topics support HTTP push/pull; MQTT is a separate broker path | Retained partition reads; checkpoint/retry can repeat processing |
| Retention | Until completed/expired; dead letters require explicit cleanup | Basic push retries within event TTL; namespace topics have configurable retention | Tier-dependent retained log with replay; Capture is a separate storage copy |
| Transactions | Supported broker/cross-entity transactions within a namespace; not an external database transaction | No Service Bus-style broker transactions | No general command-broker transaction; Kafka transactions depend on tier/release support |
| Duplicate detection | Yes (built-in, configurable window) | No application-effect deduplication | No general application-effect deduplication; Kafka features depend on tier/release |
| Dead-lettering | Built-in per queue/subscription | Basic push supports configured Blob Storage dead-letter destinations; not a Service Bus-style DLQ | Consumer-side handling; no per-event broker DLQ |
| Fits | Durable commands/work queues, ordered per-session processing, enterprise integration patterns | Infrastructure automation, reactive workflows (for example "blob uploaded" -> trigger processing), SaaS/CloudEvents integrations | Telemetry/log ingestion, clickstream analytics, IoT data, feeding analytics pipelines |

- **Q: Could Event Grid replace Service Bus for order processing?** **A:** Event Grid supports durable retries and optional dead-letter storage, but not Service Bus sessions or broker transactions. Use Service Bus when ordered commands and queue settlement are requirements; Event Grid can route notifications into that queue.
- **Q: Why not use Event Hubs for a simple "file uploaded" notification?** **A:** Event Hubs is built for high-throughput raw streaming with partition-based consumption, not lightweight discrete event routing with filtering; Event Grid's pub/sub model with declarative filters fits that notification pattern more directly and with less operational overhead.
- **Q: Can Event Grid and Event Hubs work together?** **A:** Yes. A common pattern uses Event Hubs Capture to write ingested telemetry to storage, which raises an Event Grid notification that triggers a function to process the newly written file, combining high-throughput ingestion with reactive routing.

### Queue Storage vs. Service Bus

| Need | Starting service | Why / trade-off |
|---|---|---|
| Simple storage-backed asynchronous work | Azure Queue Storage | HTTP queue API, visibility timeout, and explicit delete; no sessions, topics, or broker transactions |
| Ordered business commands or filtered durable fan-out | Service Bus queues/topics | Sessions, subscriptions, duplicate detection, DLQs, and supported transactions |
| Very small work item with a large document | Either queue plus Blob Storage | Claim-check pattern: message carries object identity/version, not the whole document |

- Queue Storage messages are at most **64 KB**; base64 encoding reduces usable raw payload. Default TTL is **7 days**; current APIs allow a positive TTL or `-1` for no expiry.
- Queue Storage does not guarantee FIFO. A failed handler leaves the message for redelivery; poison-message handling is application/framework behavior, not a native Service Bus DLQ.
- Workflow engines coordinate work; they do not replace the selected message transport.

## 2. Azure Service Bus details

- A **queue** distributes messages among competing receivers. A **topic** adds subscriptions, each receiving a copy of messages matching its filter (SQL-like or correlation filters), enabling fan-out to multiple independent consumers.
- **Sessions** give an exclusive session receiver and ordered delivery for a `SessionId`; process that session sequentially when completion order matters. They do not provide global FIFO, exactly-once effects, or exemption from message expiry.
- **Duplicate detection** uses a configurable time window keyed by a message ID the sender supplies (default 10 minutes, minimum 20 seconds, maximum 7 days); it is a sender-side dedup aid, not a substitute for idempotent consumers, since redelivery after a successful-but-unacknowledged receive can still occur.
- **Dead-lettering** moves a message to a per-entity dead-letter sub-queue once it exceeds `MaxDeliveryCount` (default 10 deliveries) or is explicitly dead-lettered by the consumer, for inspection and safe redrive after the root cause is fixed.
- **Peek-lock** holds a received message invisible to other receivers for `LockDuration` (default 60 seconds, configurable up to 5 minutes); the receiver must call complete/abandon/dead-letter, or renew the lock before it expires, or the message becomes visible again for redelivery.
- Service Bus supports broker transactions, including supported cross-entity operations within the same namespace and with the required SDK configuration. They do not atomically include an external database or payment API.
- **Scheduled messages** delay availability; **deferred messages** require explicit retrieval by sequence number. Deferral is not an automatic retry schedule.
- **Basic** supports queues, not topics/subscriptions or the full advanced broker feature set. **Standard** adds enterprise broker features on shared resources. **Premium** adds dedicated capacity, Private Link, larger AMQP messages, and supported JMS 2.0 capabilities.
- **JMS compatibility** is useful for Java enterprise integration, but Service Bus is not an actual hosted ActiveMQ/RabbitMQ cluster. Validate required APIs and transaction behavior.
- Prefetch holds messages under lock before the handler starts. Excessive prefetch plus slow processing causes lock expiry and duplicates; tune it with concurrency and renewal.
- Reuse SDK clients/connections, bound concurrency to downstream capacity, and monitor active/dead-letter messages, oldest-work age, throttling, and lock loss.
- **Q: Does duplicate detection give exactly-once delivery?** **A:** No. It reduces duplicate *sends* within its configured window; consumer-side redelivery (for example after a crash between processing and completing a message) can still occur, so consumers must remain idempotent regardless.

### AMQP protocol mechanics underneath the SDK

- Service Bus uses **AMQP 1.0** link credit: the receiver grants credit, and the broker transfers available messages against it. Link credit/backpressure is not a global ordering guarantee.
- **PeekLock** leaves delivery unsettled until the receiver acts; **ReceiveAndDelete** settles on transfer and can lose work if the client crashes before processing.
- **Complete** accepts/removes the message; **Abandon** releases it for retry; **DeadLetter** explicitly moves it to the DLQ with rejection/reason metadata. Abandon and dead-letter are not the same disposition.
- Service Bus does **not support AMQP link recovery**. A dropped link invalidates in-flight settlement/lock state; reconnect and handle lock loss. An unsettled PeekLock delivery is not proof that the durable broker message was permanently lost.
- **Q: What's the practical risk of using ReceiveAndDelete instead of PeekLock?** **A:** The message is considered delivered the instant it's transferred to the client, before the client has done anything with it; if the client crashes immediately after receiving it (before processing), the message is gone with no way to redeliver it. PeekLock trades a small amount of throughput for the ability to retry on failure.
- **Q: Why did a completed database write run again after the connection dropped?** **A:** The broker might not have received settlement, so the message can return for redelivery. Commit the local effect and deduplication record atomically, then complete; reconcile external effects.

## 3. Azure Event Hubs details

- Event Hubs uses **partitions** for ordered logs and consumer parallelism. Namespace throughput/processing capacity is separate: adding partitions alone does not add ingestion capacity, and partition increases are tier-dependent.
- **Event Hubs Capture** can automatically write incoming data to Blob Storage/Data Lake on a time/size window, decoupling cold storage from the live stream.
- Consumers read via consumer groups, each maintaining its own position (checkpoint) in the stream; multiple independent consumer groups can read the same data at their own pace.
- Namespace capacity comes from **TUs** in Basic/Standard, **PUs** in Premium, and **CUs** in Dedicated. Partitions provide log distribution/consumer parallelism, not extra purchased namespace throughput.
- Within one traditional consumer group, processors coordinate partition ownership. More processors than partitions do not increase active partition readers.
- Checkpoint **after** the intended effect; checkpointing before it can lose work, while a crash before the checkpoint can repeat work. Use an idempotent sink.
- Partition increases are supported in Premium/Dedicated, not Basic/Standard. Changing partition count can remap keys; do not assume old and new per-key routing preserve application order.
- Capture provides a storage copy for lake processing/recovery, not automatic restoration of consumer state or unlimited live retention.
- Schema Registry helps compatible clients manage schemas; it does not automatically validate every publisher or replace application contract/version checks.
- Log compaction supports latest-value-by-key use cases; it is not an immutable history of every event.
- Kafka clients use the Kafka endpoint and consumer-group protocol; they do not need the same manual consumer-group resource setup as AMQP applications.
- **Q: What happens if a consumer falls behind retention?** **A:** Events older than the configured retention window are no longer available to read; a consumer that falls behind that far loses the ability to replay the missed events from the stream and must reconcile from another durable source if one exists.

## 4. Azure Event Grid details

- Event Grid supports **CloudEvents 1.0** for interoperable HTTP events. Schema support differs by resource model.

| Resource / path | Purpose | Do not confuse it with |
|---|---|---|
| System topic | Supported Azure resource events, such as blob creation | A retained Kafka stream |
| Custom topic | Application-published discrete events | A Service Bus queue |
| Domain/domain topics | Manage related topics, including multi-tenant event distribution | Automatic application-tenant authorization |
| Partner topic/events | Supported SaaS partner events | Arbitrary SaaS dataset movement |
| Namespace HTTP topic | HTTP push/pull with supported retention, filtering, and settlement | An MQTT topic string or Service Bus transaction/session |
| Namespace MQTT broker | MQTT client pub/sub, topic spaces, permissions, and routing | An HTTP topic resource or Apache Kafka broker |

- HTTP push delivery can duplicate or reorder events. Basic push defaults to a **24-hour TTL** and **30 maximum attempts**, with best-effort exponential backoff.
- Retryable failures, permanent errors, TTL, and attempt count determine delivery outcome. Some configuration/4xx errors are not retried.
- Configure a supported Blob Storage dead-letter destination; without it, exhausted/permanently failed events can be dropped. Dead-letter storage itself needs permissions, availability, and monitoring.
- Namespace HTTP pull lets a consumer receive, acknowledge, release, or reject events and use supported private consumption. That does not add Service Bus sessions or broker transactions.
- MQTT publication/subscription and HTTP event topics are **separate models inside a namespace**. Configure routing to bridge them; MQTT topics do not automatically become HTTP topics.
- **Q: Does Event Grid guarantee ordering?** **A:** No. It does not provide a strict ordering guarantee across events; design consumers to be order-independent or to use their own sequencing/version check when order matters.
- **Q: Is Event Grid only a push-delivery service?** **A:** No. Namespace HTTP topics support pull and supported push delivery; the namespace MQTT broker is a separate device/application pub-sub path.

## 5. Cross-subscription and cross-region event routing

| Boundary | Identity and destination setup | Main caveat |
|---|---|---|
| Different subscriptions, same tenant | Topic managed identity + scoped destination role, such as Azure Service Bus Data Sender | Destination type, firewall, and delivery mode must support the path |
| Different tenants | User-assigned identity federated to a multitenant Entra application; destination-tenant service principal gets the data-plane role; enable cross-tenant delivery | A source managed identity alone is insufficient; support/release status differs by destination and tier |
| Different regions | Apply the appropriate tenant model and test regional dependencies | Model latency, service/transfer charges, retry TTL, and recovery independently |

- Basic Event Grid push does not deliver through destination Private Endpoints. Use supported public service endpoints with identity/firewall controls, or redesign around a supported private consumption path.
- An Event Grid topic is not a Service Bus queue or Event Hubs retained log. A namespace topic is a distinct destination with its own support status; do not assume arbitrary topic-to-topic routing.
- **Q: Does a local forwarding hop automatically preserve an audit/DR copy?** **A:** No. Add explicit durable storage or a retained stream with retention and replay procedures; an extra transient router does not provide an archive.

## 6. Choreography vs. orchestration (Durable Functions and Service Bus)

- **Choreography:** services react independently to events (for example Service Bus/Event Grid messages) with no central coordinator; loose coupling, but the overall flow is implicit across event schemas and harder to trace end to end.
- **Orchestration:** a Durable Functions orchestrator (or a dedicated workflow engine) explicitly sequences steps, retries, and compensations; central visibility and easier debugging, at the cost of coupling services to the orchestrator's contract.
- Use choreography for simple, loosely coupled reactions to independent events; use orchestration for multi-step workflows needing explicit retries, branching, parallelism, or compensation (saga pattern).
- **Q: When does a saga need orchestration instead of choreography?** **A:** When a failure partway through a multi-step business process requires defined, ordered compensating actions (for example releasing a reservation after a payment failure); an orchestrator makes that sequence and its failure handling explicit and observable, whereas choreography leaves the failure-handling logic implicitly distributed across services.

### Workflow and connector decision matrix

| Offering | Choose when | Operating model / limitation |
|---|---|---|
| Durable Functions | Code-first stateful application workflows, timers, external events, fan-out/fan-in | Durable extension hosted in Azure Functions; deterministic orchestrator plus activities |
| Durable Task SDKs + Durable Task Scheduler | Durable application code needs another supported compute host | SDK workers can run outside Functions; Scheduler is a managed state/coordination backend, not the application compute host |
| Logic Apps Consumption | Connector-led workflows with consumption billing | Multitenant workflow model; connector limits/actions affect cost and latency |
| Logic Apps Standard | Multiple workflows, stateful/stateless choices, stronger hosting/network control | Single-tenant hosting with built-in/managed connector distinctions; capacity and connectivity still need design |
| Logic Apps B2B + Integration Account/artifacts | Trading partners, X12/EDIFACT, AS2, schemas/maps/certificates | Verify connector/plan-specific artifact requirements and business acknowledgements |
| Azure Data Factory / Synapse pipelines | Data movement and transformation-job dependencies | Data orchestration, not a low-latency order/payment saga engine |
| Ordinary Azure Functions | One bounded event-triggered transformation/task | Stateless compute alone is not a durable long-running orchestrator |

- Durable orchestration uses persisted history and replay. Put network calls and side effects in activities; use durable time/random helpers instead of nondeterministic orchestrator code.
- **Durable Task Scheduler** works with Durable Functions and standalone Durable Task SDKs. It is not a generic calendar scheduler or a replacement message broker.
- Activities, external events, connector actions, and caller retries can repeat work. Durable state does not make external side effects exactly-once.
- Write compensation and reconciliation explicitly; a saga does not roll back every remote service automatically.
- Logic Apps connector permissions, throttling, retries, polling frequency, connection secrets, and stateful run-history data are production design inputs.

## 7. Idempotency and duplicate handling

PeekLock queues, HTTP event retries, stream checkpoint/replay, and workflow retries can repeat work. ReceiveAndDelete and realtime/device transports have different loss/acknowledgement semantics; do not call every offering at-least-once.

| Mechanism | Notes |
|---|---|
| Service Bus duplicate detection | Sender-side, time-windowed; reduces duplicate sends, does not replace idempotent processing |
| Service Bus sessions | Guarantee per-session order, not exactly-once processing |
| Event Hubs/Event Grid consumers | Transport features do not deduplicate arbitrary business effects; atomically commit the stable event ID and local effect |

- **Q: Is a message ID enough to guarantee idempotent processing?** **A:** No. Atomically commit the deduplication record and local business effect in one transaction, then settle the message. Recording "processed" before the effect creates a crash-induced loss window. External effects need a stable provider idempotency key and reconciliation.
- An "in-progress" record is not successful processing. Handle stale reservations/retries explicitly instead of acknowledging unfinished work.
- A **transactional outbox** commits local business state and the outbound event together; publication can retry, so downstream consumers still need deduplication.
- Carry event ID, correlation/causation ID, tenant/key, schema version, occurrence time, and optional entity sequence. Retain deduplication state for the actual retry/redrive/replay horizon.
- For claim-check messages, coordinate Blob permissions, object version, retention, expiry, and cleanup with message retries; do not delete the object while another valid delivery still needs it.

## 8. Service Bus and Event Hubs capacity planning

| Dimension | Service Bus Standard | Service Bus Premium | Event Hubs Standard | Event Hubs Premium/Dedicated |
|---|---|---|---|---|
| Max publication | 256 KB | AMQP single message up to configured 100 MB; default 1 MB | 1 MB | Premium 1 MB; Dedicated 20 MB |
| Scaling unit | Shared throughput/quotas | Messaging units; benchmark real workload | TUs: ingress 1 MB/s or 1,000 events/s; egress 2 MB/s or 4,096 events/s per TU | Premium PUs / Dedicated CUs; workload-dependent throughput |
| Isolation | Multitenant shared resources | Dedicated resource capacity | Multitenant | Premium resource isolation; Dedicated single-tenant cluster |
| Private endpoints | Not supported | Supported | Supported | Supported |
| Fits | Broker features without Premium-only requirements | Isolation/network/large-message requirements and measured capacity | Standard retained streaming/Kafka endpoint | Greater retention/capacity/isolation; verify tier-specific features |

- Premium Service Bus's **100 MB** ceiling is for a **single AMQP message** with the queue/topic limit increased. HTTP single messages and all protocol batches remain limited to **1 MB**.
- Payload properties/headers count toward limits. Prefer claim-check for large documents unless embedding them has a clear operational reason.
- Dedicated capacity does not guarantee a fixed application latency or throughput. Benchmark payloads, filters, transactions, concurrency, connections, and downstream dependencies.
- Event Hubs partitions and namespace capacity solve different limits; choose partitions for balanced keys/parallelism and TUs/PUs/CUs for measured ingress/egress/processing needs.

### Worked Event Hubs sizing example

- Ingress is **8 MB/s and 7,000 events/s**. Standard needs at least `max(ceil(8/1), ceil(7000/1000)) = 8 TUs`.
- Two independent groups reading the full stream need **16 MB/s** aggregate egress; `ceil(16/2) = 8 TUs`. Include the egress event-rate limit too.
- Eight TUs are a theoretical baseline, not a production recommendation; add measured headroom and test bursts. Auto-inflate raises TUs to its configured ceiling, not automatically back down.
- Twelve partitions allow at most twelve active partition owners in one traditional consumer group. Adding twenty-four workers or more partitions does not buy additional namespace throughput.

### Security, recovery, and operational checks

- Prefer managed identities/Entra data-plane RBAC, least-privilege send/listen roles, TLS, and supported Private Endpoints. Management-plane Contributor access is not automatically permission to send/receive.
- Service Bus/Event Hubs **Geo-DR metadata pairing** is not data replication. Evaluate the separately supported Premium/data geo-replication features and regional/tier limitations.
- Prove retained data, consumer checkpoints, authentication, DNS/private endpoints, keys, quotas, and producer/consumer failover. Asynchronous replication does not imply zero RPO.
- Monitor queue age/DLQ depth, Event Hubs consumer lag/retention headroom, Event Grid delivery/dead-letter failures, workflow failures, and downstream throttling.
- **Q: Why would a team hit Service Bus Standard's 256 KB limit in practice?** **A:** Payloads that embed full business documents, large JSON arrays, or base64-encoded attachments instead of references routinely exceed 256 KB; the fix is usually to pass a reference (Blob Storage URL) in the message rather than upgrading to Premium purely for message size.

## 9. Hard Azure messaging gotchas

- Service Bus duplicate detection defaults to only a **10-minute** window; a retry or redelivery that happens more than 10 minutes after the original send is not caught by duplicate detection at all unless the window is explicitly widened (up to 7 days) — a common root cause of "duplicate detection isn't working" reports when the real issue is a slow retry outside the default window.
- Service Bus **peek-lock** mode holds a message invisible to other receivers for `LockDuration` (default 60 seconds, max 5 minutes); a slow handler that doesn't renew the lock before it expires will see the message redelivered to another receiver mid-processing, risking duplicate side effects if the first handler eventually also completes its work.
- Event Grid's retry schedule backs off up to every 12 hours for as long as 24 hours by default (configurable via max attempts and event TTL); a destination outage lasting several hours can still recover without manual replay, but teams often assume Event Grid gives up much sooner and over-build their own retry logic on top.
- Event Hubs consumers cannot recover expired records from the live stream; queues also have expiry/retention rules, so neither is an indefinite archive.
- Service Bus topic filters determine whether a subscription receives a copy; unmatched events do not automatically go to its DLQ. Remove an unintended default true filter when adding restrictive rules.
- Event Grid custom topics and system topics are regional resources; an event published to a topic in one region does not automatically appear in another region's topic without an explicit cross-region subscription/routing design.
- Service Bus dead-letter messages require explicit repair/redrive and cleanup; normal queue TTL does not automatically purge the DLQ.
- Event Grid Basic push cannot use destination Private Endpoints; private pull/other supported paths require a different design.
- A Kafka-compatible endpoint does not promise every Kafka broker API, ecosystem feature, tier, or preview capability.
- Use current Service Bus SDKs and protocols; legacy libraries/SBMP retirement requires migration rather than copying old integration examples.

## 10. Staff-level interview sound bites

- "Service Bus, Event Grid, and Event Hubs aren't three flavors of the same thing — they're a queue/topic broker, a reactive router, and a streaming log, and most 'which one should I use' questions collapse once you name which of those three shapes the problem actually is."
- "Event Grid's retry schedule already goes out to 24 hours by default — before building custom retry-on-top-of-retry logic, check whether the platform's own backoff already covers the outage you're worried about."
- "Transport acknowledgement, workflow execution, and exactly-once business effects are separate guarantees."
- "Service Bus sessions buy you ordering within a key, not a global queue order — don't reach for sessions when what you actually need is total ordering across all messages."
- "A subscription filter that matches nothing isn't an error, it's a silent event sink — treat unmatched events as a first-class thing to monitor, not an edge case."
- "Event Hubs gives a Kafka endpoint; HDInsight runs Kafka; Confluent operates partner Kafka SaaS. I choose by required semantics and ownership, not by the word Kafka."
- "Partitions buy parallelism; throughput units buy namespace capacity."

## 11. Quick reference: messaging limits

| Limit | Value |
|---|---|
| Service Bus Standard max message size | 256 KB |
| Service Bus Premium max message size | Default 1 MB; configurable up to 100 MB for a single AMQP message |
| Service Bus Premium HTTP / batch maximum | 1 MB single HTTP message; 1 MB batch for all protocols |
| Service Bus default lock duration | 60 seconds, configurable up to 5 minutes |
| Service Bus default max delivery count | 10 (then dead-lettered) |
| Service Bus duplicate detection window | 10 minutes default, 20 seconds min, 7 days max |
| Queue Storage payload / default TTL | 64 KB; 7 days; current APIs can configure no expiry |
| Event Hubs publication maximum | Basic 256 KB; Standard/Premium 1 MB; Dedicated 20 MB; applies to event or batch |
| Event Hubs maximum retention | Basic 1 day; Standard 7 days; Premium/Dedicated 90 days |
| Event Hubs Standard throughput unit | Ingress 1 MB/s or 1,000 events/s; egress 2 MB/s or 4,096 events/s |
| Event Hubs Kafka endpoint tiers | Standard, Premium, Dedicated; not Basic |
| Event Grid Basic default retry schedule | Best-effort backoff up to every 12 hours within the configured policy |
| Event Grid Basic default max attempts / TTL | 30 attempts; 1,440 minutes (24 hours) |

## 12. Managed Kafka on Azure: comparison and decisions

| Offering | What actually runs | Operator / customer responsibility | Choose when |
|---|---|---|---|
| Event Hubs Kafka endpoint | Azure's managed partitioned-log service exposing Kafka protocol | Microsoft operates service; customer sizes namespace/partitions, access, retention, and clients | Supported Kafka clients need low-operations ingestion/replay, not unrestricted Kafka broker behavior |
| Apache Kafka on HDInsight | Actual Apache Kafka in a Microsoft-supported managed cluster configuration | Customer still plans broker VMs/disks, replicas, partitions, monitoring, and rebalancing | Native Kafka behavior fits a supported HDInsight version and its operational model |
| Apache Kafka & Apache Flink on Confluent Cloud | Fully managed partner SaaS | Confluent operates Kafka/Flink/connectors; customer owns application/access/data design | Confluent ecosystem, managed connectors, schema tooling, or managed Flink fits the required plan |
| Kafka on AKS/VMs | Customer-operated Kafka software | Customer owns broker lifecycle, storage, quorum, patching, security, and recovery | Required control/unsupported features justify the operational burden; this is not managed Kafka merely because AKS is managed |

### Event Hubs Kafka compatibility

- An Event Hubs namespace maps conceptually to a Kafka cluster, an event hub to a topic, with partitions/groups/offsets. This mapping is **not** an actual Kafka broker deployment.
- Supported clients can often migrate by changing connection/authentication settings, but validate admin APIs, topic configuration, consumer behavior, retention/compaction, and message limits.
- Kafka access uses TLS/SASL with supported Entra OAuth or SAS credentials. Existing Kafka ACL/authentication settings do not automatically map to Azure RBAC.
- **Kafka Streams and Kafka transactions are public preview in Premium/Dedicated**. Do not call them universally absent or universally GA.
- Documented Kafka compression support is **gzip in Premium/Dedicated**. Validate tier and client features before a migration.
- Kafka/AMQP/HTTP access the underlying Event Hubs streams; they do not create independent transport capacity.
- A Kafka transaction's scope is Kafka processing, not atomic settlement of an external database/payment API.

### HDInsight and Confluent gotchas

- HDInsight Kafka supports broker-count scale-up, **not scale-down**; rebalance partition replicas after expansion. Review current supported HDInsight/Kafka versions and Region availability before a new deployment.
- **HDInsight on AKS retired on January 31, 2025.** It is a different offering from Kafka on HDInsight; old Flink-on-HDInsight-on-AKS examples are not a current managed-service choice.
- Confluent's Azure Native Integration uses `Microsoft.Confluent` for the integrated resource/organization mapping. Confluent owns/runs the SaaS environments, clusters, topics, API keys, and connectors.
- Azure billing and Entra portal SSO do not turn Confluent into Microsoft-operated first-party Kafka or automatically authorize cluster data-plane access.
- Compare feature compatibility, private connectivity, throughput, retention, migration/replication, regional availability, support ownership, and total operational cost.

## 13. API, realtime, device, hybrid, and notification offerings

| Offering | Choose when | Main boundary / trade-off |
|---|---|---|
| API Management | Secure, publish, version, and throttle APIs; apply supported policies | API gateway, not durable work storage; plan/gateway features differ |
| Azure Relay: Hybrid Connections / WCF Relay | Reach supported on-premises services through outbound relay connections | Live connectivity/tunnelling, not a retained message queue |
| Azure SignalR Service | ASP.NET Core SignalR/hub-based realtime applications | Managed client connections; application data recovery and durable work need another layer |
| Azure Web PubSub | Generic WebSocket pub/sub and client groups | Suitable for dashboards/chat/fan-out; supported reliable protocols are not a permanent business-event archive |
| Azure Notification Hubs | Mobile push through supported platform notification systems | Device registrations/templates and platform delivery, not backend queue settlement |
| Azure Communication Services | Application chat, SMS/email, voice/video and supported communications | User-communication APIs with channel-specific quotas/delivery, not a Kafka or command broker |
| IoT Hub + Device Provisioning Service | Device identity/provisioning, telemetry routing, twins, device commands/methods | Purpose-built device semantics; IoT Hub is not unrestricted general MQTT pub/sub |
| Event Grid namespace MQTT broker | Generic MQTT application/device pub/sub and cloud routing | Topic permissions, client/session/QoS behavior; separate from namespace HTTP topics |
| Azure IoT Operations MQTT broker | Industrial/edge messaging on Arc-enabled Kubernetes | Edge broker and edge/cloud integration, not an Azure-hosted managed Kafka cluster |
| Logic Apps B2B/EDI | Trading-partner formats, maps, acknowledgements, AS2 workflows | Combine integration artifacts, connector transport, secrets/certificates, and business workflow |

- For MQTT, distinguish QoS, session expiry, retained last-value messages, and routing from a durable replayable event log. A broker acknowledgement does not prove an application effect.
- For browser/mobile realtime, persist the business state separately and provide reconnect/snapshot/catch-up. A connected client is not a durable queue consumer.
- If an API returns **202 Accepted**, durably record the accepted job before returning. API Management, Relay, SignalR, and Web PubSub do not provide that storage by themselves.
- Authorize API operations, MQTT topics, WebSocket groups, and device identities independently. Possessing a connection is not permission to access every tenant's messages.

## 14. Data integration and stream-processing offerings

| Offering | Role | Choose when / limitation |
|---|---|---|
| Azure Data Factory | Managed data movement, connectors, pipelines, transformation orchestration | Scheduled/event-triggered ingestion and ETL/ELT; not a low-latency transactional saga |
| Azure Synapse pipelines | Data orchestration integrated with Synapse | Existing Synapse analytics workspace; supported connectors/features may differ from Data Factory |
| Data Factory in Microsoft Fabric | Fabric SaaS data-integration experience | Fabric pipelines/Dataflow capabilities and capacity/governance fit; not an Azure message broker |
| Apache Airflow jobs in Microsoft Fabric | Airflow DAG data orchestration | Python DAG dependencies/backfills in the supported Fabric model |
| Azure Stream Analytics | Managed SQL-oriented streaming analytics | Event-time windows, joins, and supported Event Hubs/IoT inputs and output sinks |
| Azure Databricks Structured Streaming | Managed Spark platform for programmable streaming/lakehouse pipelines | Complex transformations, state, and lakehouse integration; compute/checkpoints/sink behavior still need design |
| Apache Flink on Confluent Cloud | Partner-managed stateful stream processing | Supported Flink SQL/streaming over Confluent data; partner plan and feature scope |
| Microsoft Fabric Eventstream | SaaS streaming ingestion, routing, and transformations | Fabric Real-Time Intelligence integration; not an actual hosted Kafka cluster |
| Azure Data Explorer / Fabric Eventhouse | Analytical ingestion and query stores | Query high-volume telemetry; not a task queue or general replay broker |
| Event Hubs Capture | Buffered stream copy to supported storage | Lake/archive delivery; does not itself execute analytics or restore consumer checkpoints |

- Streaming transport, buffered storage delivery, computation, and analytical storage are separate layers. Do not compare all four as interchangeable brokers.
- For windows/joins, define event time, watermarks, late/out-of-order events, state retention, checkpoints, and sink idempotency.
- Data pipelines need incremental-watermark handling, schema drift, connector quotas, partial-failure recovery, and safe reruns.
- Data Factory's **Workflow Orchestration Manager** stopped allowing new Airflow instances on January 1, 2026; use the supported Fabric Airflow migration path instead of new deployments based on old examples.

## 15. Production-grade decision matrix

| Production requirement | Starting design | Failure / trade-off to test |
|---|---|---|
| Simple asynchronous thumbnail/job processing | Queue Storage + Functions/workers + Blob references | Visibility/TTL, poison handling, idempotent output |
| Ordered order/payment commands | Service Bus sessions + sequential idempotent consumer | Hot-session throughput, lock loss, redelivery, external payment outcome |
| Independent durable business subscribers | Service Bus topic + filtered subscriptions | Filter defaults, slow subscription backlog, DLQ and expiry |
| Blob/resource-change automation | Event Grid system topic -> supported handler or Service Bus buffer | Duplicate/out-of-order events, delivery TTL, permanent errors |
| High-volume retained telemetry | Event Hubs -> independent groups -> analytics/storage | TU/PU/CU sizing, hot keys, retention headroom, checkpoints |
| Migrate Kafka clients with low broker operations | Event Hubs Kafka endpoint after compatibility proof | Tier/API/preview gaps; not broker-configuration parity |
| Managed Kafka ecosystem/connectors/Flink | Confluent Cloud; evaluate supported HDInsight for native-cluster needs | Partner ownership versus customer cluster operations, version/private-network support |
| Connector-led ERP/SaaS/EDI workflow | Logic Apps with appropriate plan/connectors/artifacts | Connector quotas, retries, credentials, external effect reconciliation |
| Stateful code-first saga or human approval | Durable Functions or Durable Task SDKs + Scheduler | Deterministic replay, versioning, compensation, durable timers |
| API-to-on-premises integration | API Management + supported Relay/Logic Apps path | Backend availability; add a queue for asynchronous acceptance |
| Live dashboard/chat/mobile updates | SignalR/Web PubSub; Notification Hubs for mobile push | Reconnect/catch-up, client permissions, channel delivery |
| Device fleet ingestion/control | IoT Hub/DPS; Event Grid MQTT for generic MQTT needs | Device identity/session behavior, routing and device/cloud acknowledgements |
| Scheduled data ingestion and analytics dependencies | Data Factory/Synapse/Fabric pipelines or supported Airflow jobs | Backfills, schema drift, partial writes, capacity and connector costs |

## 16. Scenario-based interview answers

- **Q: Does Azure have managed Kafka?** **A:** Yes, but distinguish the offerings: Event Hubs exposes Kafka protocol, HDInsight runs actual Kafka in a managed cluster configuration, and Confluent provides fully managed partner Kafka SaaS.
- **Q: Can we migrate Kafka to Event Hubs by changing only the bootstrap server?** **A:** Sometimes, for supported APIs/features. Also validate authentication, tier, retention, compression, admin operations, transactions/Streams status, and consumer behavior.
- **Q: Our Java application needs JMS 2.0. Should it use Event Hubs Kafka?** **A:** No. Evaluate Service Bus Premium's supported JMS features; JMS messaging and Kafka's retained-log API are different requirements.
- **Q: Twelve Event Hubs partitions have twenty-four processors, but throughput is unchanged. Why?** **A:** One traditional group has at most twelve active partition owners. Extra partitions/workers do not increase purchased namespace capacity; inspect TUs/PUs, keys, CPU, and downstream throttling.
- **Q: An order message is redelivered after the database commit. How do we avoid charging twice?** **A:** Atomically commit local deduplication/business state, then complete the message. Use a stable provider idempotency key and reconciliation for the external charge.
- **Q: Does Service Bus Premium always accept a 50 MB message?** **A:** No. Use a single AMQP message with the entity limit increased; HTTP/batches remain 1 MB. Often a Blob reference is the cleaner design.
- **Q: Event Grid's destination is down for two days. Will every event arrive later?** **A:** Not with Basic's default 24-hour policy. Configure dead-lettering and an appropriate durable buffer/archive/recovery path; check permanent errors and storage availability too.
- **Q: Is an Event Grid namespace topic the MQTT topic?** **A:** No. HTTP topics are Azure resources; MQTT topics are broker topic names with permissions. Routing joins the two models explicitly.
- **Q: Must every workflow use Durable Functions?** **A:** No. Logic Apps fits connector-led integration, Durable Functions/Task fits stateful code, and Data Factory/Fabric pipelines fit data-job orchestration.
- **Q: Does Durable Task Scheduler run our container application?** **A:** No. It stores/coordinates durable state. Your supported SDK workers still run on Functions or the chosen compute host.
- **Q: Will Geo-DR pairing preserve all Service Bus/Event Hubs messages?** **A:** Metadata pairing does not. Evaluate supported data geo-replication or another recovery design, then prove actual RPO and consumer failover.
- **Q: Can Web PubSub be the only store for order events?** **A:** No. Persist business state/events separately and use Web PubSub for connected-client delivery and a deliberate reconnect/catch-up protocol.
- **Q: A telemetry pipeline needs five-minute averages and late-event handling. Which layer does that?** **A:** Stream Analytics, Databricks streaming, or an appropriate Flink/Fabric processing option. Event Hubs transports/retains data; it does not execute those analytics by itself.
- **Q: Kafka transactions are enabled. Can an arbitrary database sink stop deduplicating?** **A:** No. Transactional Kafka processing does not automatically include that database's transaction or a remote API effect.

Verify current Region, cloud, plan/tier, protocol, lifecycle, preview status, and quota support before using these selections in a production design.
