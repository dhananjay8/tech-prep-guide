# AWS System Integration & Asynchronous Messaging — Staff/Principal Interview Deep Dive

## 1. Messaging vs Streaming vs Event Bus

| Pattern | Characteristics | AWS Services |
|---|---|---|
| **Queue** | Point-to-point, durable buffer, pull model | SQS |
| **Pub/sub fan-out** | One message, many subscribers | SNS |
| **Event bus / routing** | Filtered delivery to targets/subscribers | EventBridge; distinguish Classic and newer Custom buses |
| **Stream / log** | Ordered, replayable, high throughput | Kinesis Data Streams, MSK |
| **Broker migration** | Preserve supported ActiveMQ/RabbitMQ protocols | Amazon MQ |
| **Buffered stream delivery** | Deliver batches to storage/analytics destinations | Amazon Data Firehose |
| **Stream processing** | Stateful windows, joins, and transformations | Amazon Managed Service for Apache Flink |
| **Application workflow** | Orchestrated multi-step processes | Step Functions, Lambda durable functions |
| **Data workflow** | Dependency-driven batch/data jobs | Amazon MWAA, AWS Glue workflows |

Name the required model first. A router, a retained log, a stream processor, and an orchestrator solve different problems and can be combined.

---

## 2. Amazon SQS

### Core model

```text
Producer
   │ SendMessage
   ▼
SQS Queue
   │
   ├── Message stored (up to 14 days)
   └── Consumer polls (ReceiveMessage)
          │
          ├── Message becomes invisible for VisibilityTimeout
          ├── Consumer processes and calls DeleteMessage
          └── If not deleted, message becomes visible again
```

### Queue types

| Type | Ordering | Duplication | Throughput | Use Case |
|---|---|---|---|---|
| **Standard** | Best-effort | At-least-once | Virtually unlimited | General decoupling |
| **FIFO** | Strict per message group | Deduplicates sends within its deduplication window; consumers still need idempotent side effects | Up to 3,000 messages/sec per partition with batching in supported high-throughput configurations; verify regional quotas | Order-sensitive workflows |

### Key concepts

- **Visibility timeout**: period a message is hidden after being received. If not deleted, it reappears for retry.
- **Dead-letter queue (DLQ)**: a source-queue redrive policy moves repeatedly received messages to a compatible DLQ for inspection.
- **Long polling**: `WaitTimeSeconds > 0` reduces empty responses and cost.
- **Batching**: `SendMessageBatch`, `ReceiveMessage` up to 10 messages per call.
- **Delay queues / message timers**: delay visibility up to 15 minutes; per-message timers are for Standard queues, not FIFO.
- **Standard fair queues**: use `MessageGroupId` to reduce noisy-neighbor impact between tenants; this does not make a Standard queue FIFO.

### SQS + Lambda event source mapping

```text
SQS Queue
   │
   ├── Lambda polls automatically
   ├── Sends batch of messages
   ├── Function processes
    └── On success: messages deleted
        On failure: retry; source queue redrive policy moves messages after maxReceiveCount
```

Best practices:
- For Lambda, AWS recommends visibility timeout **at least six times the function timeout**, plus the maximum batching window where configured.
- Use **partial batch responses** to retry only failed messages.
- Configure a source-queue redrive policy and a DLQ. Lambda asynchronous-invocation DLQs are separate and do not replace an SQS redrive policy for an event source mapping.

---

## 3. Amazon SNS

### Core model

```text
Publisher
   │ Publish
   ▼
SNS Topic
   │
   ├── Fan-out to subscribers
   │      ├── SQS queue
   │      ├── Lambda function
   │      ├── HTTP/S endpoint
   │      ├── Email / SMS / mobile push
   │      └── FIFO SQS queue (for FIFO SNS topic)
   │
   └── Subscribers receive in parallel
```

### Topic types

| Type | Ordering | Deduplication | Throughput | Subscribers |
|---|---|---|---|---|
| **Standard** | Best-effort | At-least-once | Very high | Supported SQS, Lambda, HTTP/S, email/SMS/mobile-push, Firehose subscriptions |
| **FIFO** | Per message group | Time-windowed send deduplication; consumers still need idempotency | Quota/configuration dependent | SQS FIFO or Standard; Standard destinations lose FIFO/deduplication guarantees |

- SNS FIFO does not directly deliver to Lambda, HTTP/S, email, SMS, or mobile push. For Lambda, subscribe an SQS queue and use its event source mapping.
- FIFO topic archive/replay is optional, with retention from **1 to 365 days**. SNS Standard does not offer the same topic archive.
- Filtering can intentionally exclude messages; FIFO transport guarantees do not mean every published message reaches every subscription.

### Filter policies

Subscriptions can define JSON filter policies so subscribers only receive matching messages.

```json
{
  "eventType": ["orderPlaced", "orderCancelled"],
  "region": ["us-east-1"]
}
```

### Delivery retries

| Protocol | Retry Behavior |
|---|---|
| Lambda / SQS | SNS-managed delivery policy: 100,015 attempts over about 23 days |
| HTTP/S | Configurable SNS delivery policy; total retry time cannot exceed 3,600 seconds |
| Email / SMS / mobile push | SNS-defined policy: 50 attempts over about 6 hours; downstream delivery is a separate concern |

Attach a subscription DLQ for exhausted delivery failures. For fragile critical HTTP targets, use **SNS -> SQS -> worker -> HTTP**, with a source-queue DLQ and idempotent HTTP calls.

---

## 4. Amazon EventBridge

### Classic event bus model

```text
Event source
   │ (AWS service, SaaS partner, custom app, schedule)
   ▼
EventBridge Event Bus
   │
   ├── Rules match event patterns
   │      ├── Target 1: Lambda
   │      ├── Target 2: SQS
   │      ├── Target 3: Step Functions
   │      ├── Target 4: API destination
   │      └── Target 5: Kinesis, SNS, etc.
   │
   └── Event delivered to targets
```

### Classic bus features

- **Event pattern matching**: any field in the JSON event.
- **Input transformation**: reshape payload per target.
- **Schema registry**: discover/version schemas and generate code bindings. Do not assume the event bus automatically rejects every invalid producer payload; validate contracts at the appropriate boundary.
- **Archive and replay**: store events and replay later.
- **EventBridge Scheduler**: schedule one-time or recurring events.
- **Pipes**: point-to-point integration with filtering, enrichment, and transformation.

### Classic vs. newer Custom Event Bus

| Dimension | Default / partner / Custom Event Bus - Classic | Newer Custom Event Bus |
|---|---|---|
| Routing ownership | Bus owner creates rules and targets | Consumers create subscribers; each has one target and its own filter/transformer |
| Retention/replay | Configure an archive for replay | Bus retention from 1-365 days, subscriber starting position, pause/resume with backlog |
| Ordering | No ordering guarantee | `UNORDERED` or `FIFO` subscriber; FIFO order is per publishing account/event group |
| Send deduplication | No equivalent built-in publish deduplication | Stable deduplication ID or content-based deduplication; 5-minute window |
| Payload | `PutEvents` JSON envelope | `PutEvents` plus `PutRawEvents` for supported non-JSON formats |
| Default delivery retries | Up to 24 hours / 185 attempts | 300 seconds / 5 retry attempts; explicitly configure longer recovery when needed |
| Invocation shape | Normally one event per rule-target invocation | Subscriber batching can deliver an array; validate consumer contract |
| Starting choice | Existing rule-based integrations and required compatibility | Evaluate for new applications needing consumer-owned subscriptions and retained replay |

- Check bus generation, regional availability, API client/endpoint, source integration, target support, and quotas. Existing Classic resources do not silently become newer Custom buses.
- A newer Custom FIFO subscriber can block **all its event groups** while retrying a failed target batch. It is not the same failure-isolation model as independent SQS FIFO message groups.
- For ordered Lambda processing from a newer Custom FIFO subscriber, use the supported request-response invocation path; asynchronous invocation preserves only hand-off order.
- Publish deduplication and ordered hand-off do not atomically commit an external database/payment effect. Keep consumers idempotent.
- Global endpoints are an additional supported regional-routing feature, not complete application/data DR; validate the bus type, replication behavior, and downstream recovery.

### Classic EventBridge vs SNS vs SQS

| Dimension | SQS | SNS | EventBridge Classic |
|---|---|---|---|
| Model | Queue (pull) | Pub/sub (push) | Event bus (push with rules) |
| Ordering | FIFO only | FIFO topic only | No ordering guarantee |
| Filtering | None (consumer filters) | Attribute/policy filters | Rich JSON pattern matching |
| Replay | No replay after deletion; DLQ redrive handles retained failures | FIFO archive/replay when enabled | Yes (with archive) |
| Schema registry | No | No | Yes (discovery/versioning; validation strategy is application-specific) |
| SaaS integrations | No | No | Native |
| Targets | Consumer apps | Many protocols | AWS services + HTTP destinations |

---

## 5. Amazon Kinesis Data Streams

### Core model

```text
Producer
   │ PutRecord / PutRecords
   ▼
Kinesis Stream
   │
   ├── Shards (ordered partitions)
   │
   └── Consumers
          ├── Shared-fan-out consumers (2 MB/s per shard across all)
          └── Enhanced fan-out consumers (2 MB/s per shard each)
```

### Key concepts

- **Shard**: partition unit; throughput 1 MB/s write, 2 MB/s read shared; 1,000 records/s write.
- **Partition key**: determines which shard receives the record.
- **Sequence number**: ordering within a shard.
- **Retention**: default 24 hours, up to 365 days.
- **Consumer types**: shared polling or enhanced fan-out over HTTP/2. KCL is a client framework for coordinating shard ownership/checkpoints, not another transport mode.

### When to use Kinesis

| Use case | Why Kinesis |
|---|---|
| Clickstream / logs | High throughput, durable stream |
| Real-time analytics | Managed Service for Apache Flink, Lambda, EMR |
| Replay | Consumer can restart from any point in retention window |
| Multi-consumer | Enhanced fan-out gives isolated throughput per consumer |

### Kinesis Data Streams vs Firehose

| Feature | Kinesis Data Streams | Amazon Data Firehose |
|---|---|---|
| Retention | Default/minimum 24 hours; maximum 365 days | Destination/source-specific delivery buffering and retry, not a replayable consumer log |
| Replay | Reread retained records | Recover from retained source or durable destination; not by rewinding a Firehose consumer offset |
| Consumers | Independent consumer applications | Managed delivery to supported S3, Redshift, OpenSearch, Splunk, HTTP, and other destinations |
| Ordering | Ordered shard log; concurrent/batched producer retries can change application order | Do not rely on strict delivery ordering |

### Capacity modes and newer delivery options

- **Provisioned:** choose shard count and manage resharding. **On-demand:** AWS manages capacity; current options include Standard and Advantage. Check mode-specific pricing, warm throughput, regional limits, and consumer quotas.
- Records default to **1 MiB** maximum; a stream can be configured for intermittent records up to **10 MiB**. Sustained per-shard write/read throughput does not increase; validate every downstream integration's payload limit.
- Traditional stream consumers checkpoint per shard. **Kinesis queues**, on supported On-demand streams, add per-record visibility, acknowledgement, competing consumers, and dead-letter handling without deleting records from the stream.
- Kinesis queue consumers do not preserve stream order; acknowledgement affects that queue's delivery state only. Unacknowledged records still expire with stream retention.
- On-demand streaming-table/S3 delivery features have their own format/destination constraints. Compare them with Firehose rather than assuming every storage-delivery path needs a separate consumer.

### Worked sizing example

- For **25 MB/s** and **20,000 records/s**, provisioned write capacity needs at least `max(ceil(25/1), ceil(20000/1000)) = 25 shards` before headroom.
- This assumes balanced keys. One hot partition key can throttle even when aggregate capacity is sufficient.
- Shared reads provide 2 MB/s per shard across consumers; enhanced fan-out isolates read capacity per registered consumer. Also size consumer CPU, downstream writes, and recovery headroom.

---

## 6. Amazon MSK (Managed Streaming for Apache Kafka)

MSK runs **Apache Kafka brokers**, with topics, partitions, replicated logs, consumer groups, and Kafka client APIs. Managed brokers do not mean every Kafka ecosystem tool is hosted automatically.

### MSK operating-model decision

| Offering | AWS manages | Customer still manages | Choose when |
|---|---|---|---|
| MSK Provisioned: Standard brokers | Broker infrastructure and supported service maintenance | Broker capacity, storage settings, supported Kafka configuration, topics/partitions, clients | Kafka control/configuration and predictable capacity matter |
| MSK Provisioned: Express brokers | Broker infrastructure plus managed storage and more opinionated configuration | Broker sizing/scaling, topics/partitions, client behavior | Lower storage/configuration overhead fits the supported Kafka workload |
| MSK Serverless | Broker capacity and storage scaling | Topics/partitions, clients, access, retention, quotas | Variable Kafka workloads fit Serverless configuration/authentication/throughput constraints |
| MSK Connect | Managed Kafka Connect workers | Connector/plugin compatibility, secrets, tasks, source/sink behavior | Move data between Kafka and supported systems without operating Connect workers |
| MSK Replicator | Managed replication for supported clusters | Replication scope, access, failover/failback, lag and conflict handling | Supported cross-cluster/region replication is needed |

- Standard and Express are **Provisioned broker types**, not separate streaming protocols. Changing between them requires a new cluster and migration, not an in-place broker-type flip.
- Kafka Streams runs in the consumer application. ksqlDB, Schema Registry, and other ecosystem products are separate components with their own deployment/licensing; MSK does not bundle them merely because Kafka is supported.
- MSK Connect and Replicator have their own cluster/type/Region support matrices. Do not assume every combination works.

### MSK vs. Kinesis vs. Amazon MQ

| Requirement | Starting choice | Why / trade-off |
|---|---|---|
| Preserve Kafka clients, topic/offset model, and ecosystem | MSK | Actual Kafka brokers; still validate supported versions/configuration |
| AWS-native retained streaming without broker configuration | Kinesis Data Streams | Shard/mode capacity and AWS APIs; not Kafka protocol compatibility |
| Existing ActiveMQ/JMS or RabbitMQ broker dependency | Amazon MQ | Broker/protocol compatibility, not a Kafka retained-log replacement |
| Independent analytics consumers and replay | MSK or Kinesis | Select by ecosystem, capacity, retention, cost, and operating skills |
| Simple stateless competing workers | SQS; evaluate Kinesis queues when the retained stream is already required | Avoid adopting a Kafka cluster just for basic task buffering |
| SQL/windowed streaming analytics | Managed Service for Apache Flink reading MSK/Kinesis | Processing engine is separate from the record transport |

### Kafka mechanics and production checks

- A topic contains partitions. A partition leader accepts writes; replicas provide failover. `acks=all`, replication factor, and `min.insync.replicas` jointly affect durability/availability.
- Records remain according to retention/compaction, not because every consumer finished. A slow consumer can lose replay access when records expire.
- In a traditional consumer group, one member owns a partition at a time. Additional members beyond partition count do not add parallelism; rebalances can interrupt processing.
- Commit offsets **after** the intended effect. A crash between effect and commit can redeliver records; committing first can lose work.
- Producer idempotence/transactions reduce duplicate Kafka writes. Kafka transactional consume-process-produce can atomically coordinate Kafka output and offsets; it does not include an external payment API or arbitrary database transaction.
- Compaction retains the latest value per key eventually; it is not an immutable audit history or immediate deletion guarantee.
- Monitor consumer lag, under-replicated partitions, broker CPU/network/storage, throttling, failed authentication, and connector errors.
- Replication is asynchronous unless the specific design proves otherwise. Test offset recovery, producer fencing, replay, duplicate handling, and regional failback; a replica cluster alone is not complete DR.

---

## 7. Service Comparison Matrix

| Feature | SQS | SNS | EventBridge Classic | Kinesis Data Streams | MSK |
|---|---|---|---|---|---|
| Model | Queue | Pub/sub | Event bus | Stream | Stream/log |
| Delivery | Pull | Push | Push | Pull | Pull |
| Ordering | FIFO only | FIFO topic only | No | Per shard | Per partition |
| Replay | No after deletion | FIFO archive when enabled | Archive replay | Yes | Yes |
| Retention | 4 days default; 14 days maximum | Standard: delivery retry only; FIFO archive: 1-365 days | Archive when configured | 24 hours-365 days | Configurable retention/compaction |
| Fan-out | 1:1 | 1:many | 1:many filtered | 1:many consumers | 1:many consumer groups |
| Max payload | 1 MiB | 256 KiB | `PutEvents` request: 1 MiB across up to 10 entries | 1 MiB default; configurable up to 10 MiB | Kafka/configuration dependent |
| Throughput | Queue/type/Region dependent | Topic/type/Region dependent | Regional quotas | Shard/capacity-mode dependent | Broker/Serverless quota dependent |
| Best for | Buffering | Notifications | Routing | Real-time streams | Kafka ecosystem |

### Amazon MQ decision

| Choose Amazon MQ when | Prefer an AWS-native service when | Trade-off |
|---|---|---|
| An application depends on ActiveMQ or RabbitMQ protocols/APIs and migration compatibility matters | You can design around SQS, SNS, EventBridge, or Kinesis based on the queue, routing, or streaming need | MQ preserves broker compatibility but retains broker-specific capacity and operational constraints |

---

## 8. Choreography vs Orchestration

### Choreography

```text
Order Service
   │ OrderCreated event
   ▼
EventBridge / SNS
   │
   ├──► Payment Service
   ├──► Shipping Service
   └──► Analytics Service
```

- No central coordinator.
- Services react to events independently.
- Loose coupling, but flow is implicit in event schemas.
- Harder to trace and debug.

### Orchestration

```text
Step Functions state machine
   │
   ├── Call Payment Service
   ├── On success: Call Shipping Service
   ├── On failure: Call Compensation
   └── Complete
```

- Central state machine controls the workflow.
- Built-in retries, branching, parallelism, error handling.
- Easier observability, but couples services to the orchestrator's contracts.

### When to use which

| Concern | Choreography | Orchestration |
|---|---|---|
| Coupling | Low | Higher |
| Visibility | Harder | Built-in |
| Error handling | Distributed responsibility | Centralized |
| Complex compensations | Difficult | Easier |
| Long-running workflows | Hard | Native |

---

## 9. Sagas and Compensation Patterns

A **saga** splits a long transaction into local transactions, each followed by an event or orchestration step. If a step fails, run **compensating transactions** to undo previous steps.

### Choreographed saga

```text
1. Order Service: create order -> emit OrderCreated
2. Payment Service: charge -> emit PaymentCompleted OR PaymentFailed
3. If PaymentFailed -> Order Service cancels order (compensation)
4. If PaymentCompleted -> Shipping Service ships -> emit OrderShipped
```

### Orchestrated saga

```text
Step Functions:
   1. Reserve inventory
   2. Charge payment
   3. If charge fails -> release inventory (compensation)
   4. If charge succeeds -> ship order
   5. If shipping fails -> refund payment + release inventory
```

Compensation design principles:
- Compensations must be **idempotent**.
- Compensations may fail; design for retry and observability.
- Not all actions can be undone (e.g., email sent); use **semantic undo** where possible.

---

## 10. Idempotency and Message Handling

Every message-based system must handle duplicates. Common patterns:

### Idempotency key table

```text
Consumer receives message with idempotencyKey
   │
   ▼
Look up the stable idempotency key
   │
   ├── Completed -> return stored result / safely acknowledge
   ├── In progress -> retry or reconcile; do not treat as completed
   └── New -> atomically commit local business effect + dedup record
                -> acknowledge only after commit
```

- If the business data is in DynamoDB, use a supported transaction for the effect and deduplication item. If it is in another database, keep those local changes in that database's transaction.
- A DynamoDB reservation written before an external effect is not an atomic transaction. Recover stale in-progress work using a stable provider idempotency key and reconciliation.
- Retain deduplication state long enough for retries, retention, DLQ redrive, and replay. A replay policy may intentionally require a new processing version/key.
- Use a **transactional outbox** to commit business data and its outbound event together locally; the publisher can retry, so downstream consumers still deduplicate.
### SQS FIFO deduplication

- Provide `MessageDeduplicationId` (or enable content-based deduplication).
- Deduplication window: 5 minutes.

### SNS FIFO deduplication

- Supply `MessageDeduplicationId` or enable content-based deduplication; understand topic/message-group deduplication scope.
- Use SQS FIFO destinations for per-group FIFO semantics; Standard destinations are supported but remain best-effort/at-least-once.

---

## 11. End-to-End Textual Sequence Diagrams

### Fan-out with SNS + SQS

```text
Producer
   │
   ▼
SNS Topic
   │
   ├──► SQS Queue A ──► Worker A
   ├──► SQS Queue B ──► Worker B
   └──► Lambda Function C
```

### EventBridge routing

```text
AWS Service / Custom App
   │
   ▼
EventBridge Bus
   │
   ├── Rule: eventType = "userSignedUp"
   │      └──► Lambda: send welcome email
   │
   ├── Rule: eventType = "orderPlaced" AND amount > 100
   │      └──► SQS -> Fraud Check
   │
   └── Rule: schedule every hour
          └──► Step Functions: report generation
```

### SQS + Lambda with DLQ

```text
SQS Queue
   │
   ├── Lambda event source polls batch
   │
   ├── Success -> DeleteMessage batch
   │
   └── Failure -> retry (visibility timeout)
          │
          └── After MaxReceiveCount -> DLQ
                 │
                 └── Alarm -> manual / automated replay
```

---

## 12. Hard AWS Gotchas

### SQS
- **Visibility timeout must exceed processing time**, including Lambda timeout.
- FIFO throughput depends on Region, partitioning, batching, and whether high-throughput mode is enabled. In supported Regions, high-throughput FIFO can reach up to 3,000 messages/sec per partition with batching; verify the current quota and spread work across message groups.
- **SQS does not fan out**; use SNS in front for multiple consumers.
- **DLQs must be of the same type** (Standard DLQ for standard queue, FIFO DLQ for FIFO queue).

### SNS
- **SNS Standard does not guarantee order or exactly-once**; use FIFO for ordering.
- **HTTP/S subscriptions are not durable work queues**; for fragile critical endpoints, use SNS -> SQS -> worker -> HTTP and subscription/source-queue DLQs.
- **SMS delivery depends on carrier**; not guaranteed.
- **SNS message size limit is 256 KB**.

### EventBridge
- **Classic buses have no ordering guarantee**; newer Custom buses have a separately configured FIFO subscriber mode.
- **Classic targets per rule:** 5, not adjustable. Use additional rules or a supported different routing design.
- **EventBridge API destinations** can be throttled by downstream; use SQS buffering if needed.
- **Archive replay** redelivers stored events; use idempotency and an explicit processing version when intentional reprocessing is required.
- A newer Custom subscriber's default retry window is 5 minutes, not Classic's 24 hours; retained replay and retry exhaustion are different mechanisms.

### Kinesis
- **Resharding splits or merges shards; data is not redistributed** immediately.
- **Hot shards** happen with bad partition keys; use high-cardinality keys.
- **Enhanced fan-out pricing is capacity-mode dependent**; include consumer/read costs rather than assuming all fan-out is free or identically billed.
- **Kinesis consumers must checkpoint** to avoid reprocessing.

### MSK
- **Broker upgrades and patching** require maintenance windows; plan for rolling restarts.
- **Topic replication factor** affects durability and availability.
- **MSK Serverless** has throughput limits and may not fit very large workloads.

### Step Functions
- **Standard workflows** have a 1-year execution limit; **Express workflows** up to 5 minutes.
- **State machine payload size limit** is 256 KB; use S3 for large data.
- **Cross-service error handling** requires `Catch` and `Retry` configuration.

---

## 13. Staff-Level Interview Sound Bites

- "SQS is a durable buffer; SNS is fan-out; EventBridge is a router with schema and replay; Kinesis/MSK are replayable streams."
- "If you need one event to reach many independent consumers, put SNS in front of SQS queues."
- "EventBridge is for content-based routing; SNS is for simple fan-out; don't use EventBridge just because it is newer."
- "Sagas split distributed transactions into local steps plus compensations; Step Functions makes compensations explicit and observable."
- "Idempotency is non-negotiable in message-based systems; assume every message can be delivered more than once."

---

## 14. Quick Reference Tables

### Message service selection

| Need | Service |
|---|---|
| Buffer between producer and consumer | SQS |
| Fan-out to many consumers | SNS |
| Content-based routing, SaaS events | EventBridge |
| Replayable ordered stream | Kinesis / MSK |
| Scheduled tasks | EventBridge Scheduler |
| Workflow orchestration + compensation | Step Functions |

### Delivery semantics

| Service | Default | Ordered Option |
|---|---|---|
| SQS Standard | At-least-once | FIFO |
| SNS Standard | At-least-once | FIFO topic |
| EventBridge Classic | At-least-once target delivery within policy | None |
| EventBridge newer Custom | Retained subscriber delivery with configured retries/deduplication | FIFO subscriber per account/event group |
| Kinesis traditional consumers | Replay/checkpoint-based; processing can repeat | Per shard; application producer/consumer sequencing matters |
| Kinesis queues | At-least-once per-record delivery | No stream-order guarantee |
| MSK | At-least-once (configurable) | Per partition |

### Saga pattern choices

| Scenario | Pattern |
|---|---|
| Simple, event-driven, loosely coupled services | Choreography |
| Complex workflows with retries/compensations | Orchestration (Step Functions) |
| Long-running human approval steps | Orchestration |
| High throughput, many simple steps | Choreography + idempotency |

### Payload, retention, and retry defaults

| Item | Verified limit / default |
|---|---|
| SQS message | 1 MiB; retention 4 days default, 14 days maximum |
| SQS visibility / delay | Visibility 30 seconds default, up to 12 hours; delay up to 15 minutes |
| SQS/SNS FIFO send deduplication | 5-minute window; not exactly-once business effects |
| SNS message / FIFO archive | 256 KiB; optional FIFO archive retention 1-365 days |
| SNS HTTP/S retry policy | Total retry time up to 3,600 seconds |
| Classic EventBridge `PutEvents` | Up to 10 entries sharing a 1 MiB request limit |
| Newer Custom EventBridge publish | Up to 100 entries sharing a 1 MiB request limit |
| Classic / newer Custom default target retries | Classic: up to 24 hours/185 attempts; newer Custom: 300 seconds/5 retry attempts |
| Kinesis record | 1 MiB default; configurable up to 10 MiB for intermittent large records |
| Kinesis retained log | 24 hours default/minimum; up to 365 days |
| Provisioned Kinesis shard | Write 1 MB/s or 1,000 records/s; shared read 2 MB/s |
| Step Functions | 256 KiB payload; Standard up to 1 year, Express up to 5 minutes |

---

## 15. Step Functions Deep Dive

Step Functions orchestrates workflows as state machines. Two workflow types:

| Type | Max Duration | Use Case | Cost |
|---|---|---|---|
| **Standard** | Up to 1 year | Durable, auditable workflows; exactly-once workflow execution unless configured retries rerun work | Per state transition |
| **Asynchronous Express** | Up to 5 minutes | High-volume, short-lived; at-least-once workflow execution | Requests + duration/memory |
| **Synchronous Express** | Up to 5 minutes | Caller waits for result; at-most-once workflow execution per invocation | Requests + duration/memory |

- Workflow execution guarantees are not end-to-end business-effect guarantees. Client retries can start another execution; ambiguous remote outcomes still require idempotency/reconciliation.
- Express does not support `.sync` job-run or `.waitForTaskToken` callback integration patterns. A **Synchronous Express invocation** is not the same thing as a `.sync` service integration.
- Standard retains API execution history after completion; Express relies on configured CloudWatch logging. Select retention and protect sensitive payloads.

### State types

| State | Purpose |
|---|---|
| **Task** | Call Lambda, ECS, SNS, SQS, DynamoDB, another Step Functions workflow, etc. |
| **Choice** | Branch based on input |
| **Wait** | Delay until a time or for a duration |
| **Parallel** | Run branches concurrently |
| **Map** | Iterate over a list (supports concurrency) |
| **Pass** | Transform input/output without calling a service |
| **Succeed / Fail** | End states |

### Error handling

```text
Task
   │
   ├── Retry: define error equals, interval, max attempts, backoff rate
   │
   └── Catch: on specific errors, transition to fallback state
          │
          └── Compensation logic
```

- Configure `Retry` for retryable failures and `Catch` for handled failures; error handling is not automatically a business compensation.
- `Catch` can route to a cleanup/compensation state.
- State machine payload limit: 256 KiB; pass references to S3 for larger data.

---

## 16. SQS Advanced Topics

### Visibility timeout in detail

```text
[Message in SQS Queue]
   │
   ▼
[Consumer receives message]
   │
   ▼
[Visibility timeout starts, e.g. 30s]
   │
   ▼
[Message is invisible to other consumers]
   │
   ├── Success -> DeleteMessage -> message gone
   │
   └── Timeout expires without delete
          │
          ▼
   [Message becomes visible again -> retry by same or another consumer]
```

- Default: 30 seconds.
- Range: 0 seconds to 12 hours.
- For long-running tasks, call `ChangeMessageVisibility` to extend.
- With Lambda, use AWS's recommended visibility timeout of at least **6 x function timeout + maximum batching window**, and monitor duplicate/redrive behavior.

### Delay queues and message timers

- **Queue-level delay**: applies to all messages (up to 15 minutes).
- **Per-message delay**: `DelaySeconds` on Standard `SendMessage` (up to 15 minutes); not supported on FIFO messages.
- For longer one-time delays or calendar scheduling, use EventBridge Scheduler rather than holding work in a Lambda invocation.

### DLQ / dead-letter queue and redrive

```text
SQS Queue
   │
   └── Message is received repeatedly without successful deletion
          │
          ▼
   DLQ (same queue type: Standard->Standard, FIFO->FIFO)
          │
          ▼
   Alarm triggers investigation
          │
          ▼
   Fix consumer -> redrive messages back to source queue
```

- Redrive (console, CLI, or a custom Lambda) only after the underlying consumer bug is fixed; otherwise messages loop back to the DLQ.
- `maxReceiveCount` counts receives, not a precisely measured number of application failures.
- A FIFO DLQ can break business ordering when a later message proceeds before the failed one is repaired. Redrive retains group identity but can interleave old and new messages; reconcile sequence/version explicitly.
- For large DLQs, redrive in batches and watch source-queue depth/age metrics rather than redriving everything at once.

### Extended payloads (large messages)

SQS messages are limited to 1 MiB. For larger payloads:
- Store the actual payload in S3; send an SQS message containing a pointer (bucket/key).
- The consumer reads the pointer, fetches from S3, processes, and deletes both the S3 object and the SQS message.
- This adds S3 latency/cost and requires aligning the S3 object's lifecycle with the message's processing; use it only when the payload genuinely exceeds the SQS limit, not as a default pattern.

### SQS resource policies

Like S3, SQS queues can have resource policies for cross-account producers/consumers.

```json
{
  "Effect": "Allow",
  "Principal": { "AWS": "arn:aws:iam::<account-id>:role/MyAppRole" },
  "Action": "sqs:SendMessage",
  "Resource": "arn:aws:sqs:<region>:<account-id>:MyQueue"
}
```

### Key CloudWatch metrics

| Metric | Meaning |
|---|---|
| `ApproximateNumberOfMessagesVisible` | Backlog waiting to be processed |
| `ApproximateNumberOfMessagesNotVisible` | Messages currently in flight |
| `ApproximateNumberOfMessagesDelayed` | Messages delayed by a timer or queue-level delay |
| `NumberOfMessagesReceived` | Consumer poll rate |
| `NumberOfMessagesDeleted` | Successful processing rate |
| `ApproximateAgeOfOldestMessage` | Oldest unprocessed message age; a strong SLO signal |
| `SentMessageSize` | Average message size |

Set alarms on `ApproximateAgeOfOldestMessage` and DLQ depth.

---

## 17. EventBridge Pipes and Scheduler

### EventBridge Pipes

Pipes provide point-to-point integration with filtering, enrichment, and transformation.

```text
Source (DynamoDB Stream, SQS, Kinesis, Kafka, MQ)
   │
   ├── Filter (optional): drop unwanted events
   │
   ├── Enrichment (optional): call Lambda/API/Step Functions
   │
   ├── Target transformation
   │
   ▼
Target (SQS, Lambda, Step Functions, API destination, etc.)
```

### EventBridge Scheduler

- Schedule one-time or recurring events.
- Prefer it for new scheduling; existing EventBridge/CloudWatch Events scheduled rules remain a separate supported mechanism.
- Supports time zones, flexible windows, and target retries.
- Configure retry age/count and an SQS DLQ; target throttling and retry can cause duplicate work.

### Pipes concurrency and backpressure

- Pipes have configurable batch size and concurrency limits per source.
- Downstream throttling can cause Pipe failures; place an SQS buffer after the Pipe if the target is fragile.
- Use enrichment only when needed; each enrichment call adds latency and cost to every event.

---

## 18. Message Handling Patterns and Gotchas

### Poison messages

A message that repeatedly fails processing and loops between queue and DLQ.

Mitigations:
- Validate message schema before processing.
- Catch business exceptions and send to DLQ immediately.
- Use `MaxReceiveCount` threshold that matches retry policy.
- Inspect DLQ and replay only after fix.

### Duplicate handling summary

| Mechanism | Window | Notes |
|---|---|---|
| SQS FIFO dedup | 5 minutes | Content-based or explicit ID |
| SNS FIFO dedup | 5 minutes | Explicit `MessageDeduplicationId` |
| EventBridge | At-least-once | Consumers must be idempotent |
| Kinesis | At-least-once | Checkpointing + idempotency |
| Custom idempotency table | Configurable (TTL) | DynamoDB/Redis with conditional write |

### Monitoring stack for messaging

| Service | Key Metrics / Tools |
|---|---|
| SQS | CloudWatch queue metrics + DLQ alarms |
| SNS | NumberOfNotificationsDelivered, NumberOfNotificationsFailed |
| EventBridge | FailedInvocations, InvocationAttempts, ThrottledRules |
| Kinesis | IncomingRecords, GetRecords.IteratorAgeMilliseconds, Read/WriteProvisionedThroughputExceeded |
| MSK | Kafka metrics via CloudWatch/Prometheus; consumer lag |
| Step Functions | ExecutionFailed, ExecutionThrottled, StateTransition count |

---

## 19. Textual Mind Map: AWS Messaging Decision Tree

```text
Need to move data between components?
   │
   ├── Point-to-point durable buffer
   │      └── SQS
   │           ├── Need ordering? -> SQS FIFO
   │           └── Multiple consumers? -> Add SNS in front
   │
   ├── One event -> many consumers
   │      └── SNS
   │           ├── Need filtering? -> SNS filter policies
   │           └── Need ordering? -> SNS FIFO + SQS FIFO
   │
   ├── Route/filter/schedule events
   │      └── EventBridge
   │           ├── SaaS events -> EventBridge partner integrations
   │           ├── Scheduled -> EventBridge Scheduler
   │           └── Stream + transform -> EventBridge Pipes
   │
   ├── High-throughput replayable stream
   │      └── Kinesis Data Streams or MSK
   │           ├── Many independent consumers -> Kinesis enhanced fan-out / MSK consumer groups
   │           └── Analytics -> Managed Service for Apache Flink
   │
   └── Long-running multi-step business process
          └── Step Functions
               ├── Up to 1 year -> Standard workflow
               └── High-volume short -> Express workflow
```

---

## 20. Additional Staff-Level Sound Bites

- "SQS FIFO deduplication window is five minutes; anything longer needs a custom idempotency store."
- "Visibility timeout is a temporary lock; set it longer than your longest expected processing time."
- "Step Functions Standard workflows are durable for up to a year; Express is for short, high-volume workflows."
- "EventBridge Pipes remove polling boilerplate by connecting a source directly to a target with optional filtering and enrichment."
- "Poison messages and retry loops are operational risks; use schema validation, DLQs, and idempotency together."

---

## 21. SQS Production Patterns and Edge Cases

### Message attributes

SQS messages can carry metadata separate from the body. Use `MessageAttributes` for routing, filtering, or tracing without parsing the payload.

```json
{
  "eventType": {
    "DataType": "String",
    "StringValue": "orderPlaced"
  },
  "userId": {
    "DataType": "String",
    "StringValue": "u-12345"
  }
}
```

### Encryption

- **SSE-SQS**: server-side encryption using AWS-managed keys; no KMS throttling.
- **SSE-KMS**: use customer-managed keys for compliance; watch KMS API quotas at very high throughput.
- In transit: always use HTTPS endpoints.

### SQS best-practices checklist

| Practice | Why |
|---|---|
| Use long polling (`WaitTimeSeconds > 0`) | Reduces empty responses and API cost |
| Attach a DLQ | Isolates persistent failures for repair before retained messages expire |
| Batch up to 10 messages | Saves API calls and cost |
| Size/renew visibility timeout | Reduces concurrent redelivery; does not guarantee exactly-once effects |
| Enable encryption (SSE-SQS/SSE-KMS) | Security / compliance |
| CloudWatch alarms on backlog/DLQ | Drives auto-scaling and incident response |

### SQS + EC2 Worker pattern (manual pull)

Use EC2 workers when tasks are long-running, stateful, or need custom runtime control.

```text
Producer
   │ SendMessage
   ▼
SQS Queue
   │
   └── EC2 Worker polls (ReceiveMessage)
          │
          ├── Process message
          ├── On success -> DeleteMessage
          └── On failure -> leave for retry or DLQ
```

Key details:
- Use **long polling** (`WaitTimeSeconds` > 0) to reduce empty responses.
- Use **multi-threaded consumers** and pull up to 10 messages per call.
- Implement **exponential backoff + jitter** for application-level retries.
- Scale with **Auto Scaling based on queue depth** (`ApproximateNumberOfMessagesVisible`).
- You own logging, metrics, and retry logic.

### SQS + Lambda vs SQS + EC2 Worker

| Concern | SQS + Lambda | SQS + EC2 Worker |
|---|---|---|
| Scaling | Automatic | Auto Scaling by queue depth |
| Cost model | Per invocation | Per EC2 uptime |
| Retry logic | Built-in | Manual |
| Best for | Short/medium stateless tasks | Long-running, stateful, complex jobs |
| Cold starts | Possible | None once warm |
| Infrastructure mgmt | None | OS, patches, app deployment |
| Throughput control | Batch size + max concurrency | Worker count + polling loop |

### FIFO + Lambda edge cases

- Ordering is **per `MessageGroupId`**; a single group is processed sequentially.
- To preserve strict ordering, keep **batch size small** (often 1) and ensure consumers do not process messages from the same group in parallel.
- FIFO throughput is capped; verify it matches Lambda concurrency and expected message rate.
- Use `MessageDeduplicationId` or enable content-based deduplication.

### Custom retry logic for EC2 workers

Visibility timeout alone may not give you backoff. Implement application-level retry:

```text
retry_delay = min(base * 2^attempt + random_jitter, max_delay)
```

- Cap the maximum delay to avoid runaway timers.
- After `maxReceiveCount` is reached, SQS automatically moves the message to the DLQ.

### Multi-queue architecture

Split work by type to avoid head-of-line blocking and let each queue scale independently.

```text
SQS-ResizeImage
SQS-SendEmail
SQS-GenerateInvoice
   │
   └── Worker pools poll only their own queue
```

Each queue gets its own visibility timeout, DLQ, and scaling policy.

### SQS IAM least-privilege example

Producer:

```json
{
  "Effect": "Allow",
  "Action": "sqs:SendMessage",
  "Resource": "arn:aws:sqs:<region>:<account-id>:MyQueue"
}
```

Consumer (Lambda or EC2):

```json
{
  "Effect": "Allow",
  "Action": [
    "sqs:ReceiveMessage",
    "sqs:DeleteMessage",
    "sqs:ChangeMessageVisibility"
  ],
  "Resource": "arn:aws:sqs:<region>:<account-id>:MyQueue"
}
```

For cross-account access, use an SQS resource policy on the queue.

---

## 22. Integration Offerings Beyond the Core Brokers

| Offering | Role | Choose it when / boundary |
|---|---|---|
| Amazon Data Firehose | Buffered delivery to supported storage/analytics destinations | You want delivery, transformation, and format/partition options without writing a consumer; not an independent replay log |
| Amazon Managed Service for Apache Flink | Managed stateful stream processing | Windows, joins, event-time/watermarks, and recoverable state over MSK/Kinesis; processing is separate from transport |
| Amazon MWAA / MWAA Serverless | Managed Apache Airflow data orchestration | DAG dependencies, scheduling, backfills, and data-job operators; not a low-latency command broker |
| AWS Step Functions | Graph/state-machine application orchestration | Explicit multi-service control flow, supported integrations, callbacks, and compensation |
| Lambda durable functions | Code-first durable execution in Lambda | Checkpointed steps/waits integrated with Lambda application code |
| Amazon SWF | Managed workflow state/task coordination | Existing SWF integrations or a specific worker/decider model; customer code owns coordination logic |
| Amazon AppFlow | Managed SaaS-to-AWS data flows | Supported connector-based scheduled/on-demand/event-triggered movement; not arbitrary API orchestration |
| AWS Glue jobs/workflows/triggers | ETL execution and dependency orchestration | Data preparation and coordinated Glue jobs/crawlers; not a business-message transport |
| AWS DMS | Database migration and supported CDC | Replicate database changes to supported targets; not a general event router |
| DynamoDB Streams | Table-change stream | React to item changes with supported consumers; 24-hour retention, not a general-purpose event archive |
| AWS AppSync GraphQL | GraphQL API, resolvers, and subscriptions | GraphQL application data and subscription updates; not a durable backend work queue |
| AWS AppSync Events | Managed WebSocket pub/sub channels | Broadcast application events to connected clients without a GraphQL schema; design reconnect/catch-up separately |
| Amazon API Gateway | REST/HTTP/WebSocket API front door | Authentication, throttling, and API integration; synchronous/WebSocket delivery is not durable queue processing |
| AWS IoT Core | Device MQTT connectivity and rules-based integration | Device identities, topic permissions, QoS 0/1, and routing to supported services; not Kafka |
| AWS B2B Data Interchange | EDI transformation/integration | Supported trading-partner EDI documents and mappings; combine with workflow and file transport |
| AWS Transfer Family | Managed file/AS2 transport | SFTP/FTPS/FTP/AS2 exchanges with supported storage; not a message broker |
| Amazon SES / AWS End User Messaging | Email and customer communications | Transactional email, SMS/voice/mobile/other supported channels; provider/carrier delivery differs from business processing |

- **EventBridge API destinations/connections:** invoke supported authenticated HTTP APIs. Use AppFlow for supported SaaS **data movement**, not merely because an endpoint is SaaS.
- **MSK Connect** moves Kafka records; **MSK Replicator** replicates supported Kafka clusters; **Firehose** delivers records to destinations; **Flink** computes over streams. They are different layers, not interchangeable Kafka offerings.
- Glue Schema Registry is a serialization/schema-governance component for supported streaming clients. It is not a broker and is different from EventBridge schema discovery.
- Distinguish first-party AWS services from partner-managed Kafka/Flink/SaaS subscriptions. Marketplace billing does not make a partner product AWS-operated or automatically GovCloud-authorized.

### Amazon MQ: ActiveMQ vs. RabbitMQ

| Need | Starting choice | Trade-off |
|---|---|---|
| Existing JMS/ActiveMQ integration or supported OpenWire/STOMP/MQTT/AMQP behavior | MQ for ActiveMQ | Validate supported engine/plugins/protocol semantics; choose appropriate single or active/standby deployment |
| Existing RabbitMQ AMQP 0-9-1 exchanges/routing/queues | MQ for RabbitMQ | Validate supported queue type, engine, single/cluster deployment, and replication behavior |
| New serverless worker buffer | SQS | Less broker operation; AWS queue API instead of a drop-in broker protocol |
| Retained Kafka topic/offset ecosystem | MSK | Kafka log semantics, not MQ queue semantics |

- Size connections, producers/consumers, storage, queue depth, and broker memory. A managed broker can still be overloaded.
- Broker HA requires the supported HA deployment; a single broker is not made multi-AZ by its managed-service label.
- Define acknowledgement, retry, poison-message, and failover behavior with the selected engine. RabbitMQ AMQP 0-9-1 and ActiveMQ's supported AMQP behavior are not identical protocols.

## 23. Workflow, SaaS, and Data-Pipeline Decision Matrix

| Requirement | Starting choice | Why / limitation |
|---|---|---|
| Visible multi-service business workflow | Step Functions Standard | Durable history, supported callbacks/job waits, explicit compensations |
| Short high-volume asynchronous processing | Step Functions Asynchronous Express | At-least-once execution; use idempotent tasks and configured logging |
| Short API orchestration returning the result | Step Functions Synchronous Express | At-most-once per invocation; caller retry/timeout still needs reconciliation |
| Durable workflow tightly coupled to Lambda code | Lambda durable functions | Code-first checkpoint/replay, steps and suspended waits; not a single year-long Lambda invocation |
| Existing Python Airflow DAGs, full UI/custom operators | Provisioned Amazon MWAA | Managed always-on environment; verify Airflow/version and dependency compatibility |
| Intermittent supported Airflow workflows without an always-on environment | Amazon MWAA Serverless | Per-run resources; YAML/DAG-factory definition and supported UI/operator model differ from provisioned MWAA |
| ETL jobs/crawlers and their dependencies | AWS Glue workflows | Data-oriented orchestration, not a transactional saga engine |
| Supported SaaS record movement | Amazon AppFlow | Connector mapping/filtering/validation and flow triggers |
| One source -> filter/enrich -> one target | EventBridge Pipes | Avoid custom polling code; check source acknowledgement/retry and target support |
| Calendar or long one-time scheduling | EventBridge Scheduler | Time zones, flexible windows, retries, and DLQ |
| Existing custom worker/decider workflow | Amazon SWF | Managed state/task coordination; compare ongoing coordination effort with newer workflow options |
| EDI business exchange | B2B Data Interchange + supported file/AS2 transport + workflow | Transformation, transport, and business acknowledgement are separate responsibilities |

### Durable workflow mechanics

- Lambda durable functions checkpoint completed operations and replay code after interruption, skipping completed steps. Keep uncheckpointed replay paths deterministic and wrap external work in durable steps.
- Durable execution can span up to one year, while individual Lambda invocations remain bounded. Waits suspend execution instead of holding compute idle.
- Write retry policies, business compensations, and timeout/reconciliation rules explicitly. Durable progress tracking is not an automatic rollback of remote side effects.
- Airflow schedules dependency graphs and supports reruns/backfills. It does not make a batch job's database writes atomic or exactly-once.
- AppFlow/connector credentials, API quotas, incremental-watermark behavior, schema drift, and partial failures need monitoring; a successful flow start is not proof every destination record is correct.

### Lifecycle corrections

- **Amazon Data Firehose** is the current name, not "Kinesis Data Firehose."
- **Amazon Managed Service for Apache Flink** is the current managed Flink service. The separate **Kinesis Data Analytics for SQL** offering was discontinued on January 27, 2026; do not select it for a new system.
- AWS IoT Analytics and IoT Events reached end of support in December 2025 and May 2026 respectively. Use current supported ingestion/processing services instead.
- Amazon Pinpoint reached end of support on October 30, 2026; use the appropriate current SES/End User Messaging capabilities rather than a new Pinpoint design.

## 24. Production Scenarios and Interview Answers

- **Q: We already use Kafka and need a managed AWS option. Which service?** **A:** Start with MSK. Compare Standard, Express, and Serverless against required Kafka configuration, throughput, authentication, cost, and team skills; add Connect/Replicator only for their specific jobs.
- **Q: We need to archive every record in S3, but nobody needs a custom live consumer.** **A:** Evaluate Firehose or a supported native Kinesis delivery path. Do not operate Kafka/Flink solely to buffer and deliver files.
- **Q: A telemetry stream needs five-minute windows and joins. Is Firehose enough?** **A:** No. Use a stream processor such as Managed Service for Apache Flink; transport through Kinesis/MSK and deliver the output to the required sink.
- **Q: Twelve Kafka partitions have twenty-four consumers in one traditional group. Do all consumers work?** **A:** No. At most twelve members actively own partitions. More workers need more partitions or another appropriate processing model; another group independently reads the stream.
- **Q: Kafka says exactly-once. Can we stop protecting payment calls?** **A:** No. Kafka transactions cover Kafka records/offsets, not a payment provider. Use provider idempotency keys and reconcile ambiguous outcomes.
- **Q: A slow Kafka consumer missed a day of data. What decides whether it can recover?** **A:** Actual retained records, compaction, offsets, and a recoverable external copy. Adding workers cannot recover expired records.
- **Q: A Standard Step Functions task times out after charging a card. Can it retry?** **A:** Only with a stable payment idempotency key and outcome reconciliation; the workflow's execution guarantee does not settle an ambiguous remote effect.
- **Q: A nightly data pipeline has backfills and dependencies. Step Functions or MWAA?** **A:** Use MWAA when the Airflow DAG/operator/backfill model is the requirement. Use Step Functions when AWS application-service orchestration and explicit state-machine control flow fit better.
- **Q: Our SaaS exposes both records and events. AppFlow or EventBridge?** **A:** AppFlow moves supported SaaS datasets; EventBridge routes supported events. They can coexist, but neither should be chosen just because the source is SaaS.
- **Q: Why did SNS FIFO still produce duplicate business effects?** **A:** Send deduplication has a finite window, Standard subscriptions remain at-least-once, and SQS consumer redelivery can repeat effects. Deduplicate the local effect atomically.
- **Q: A migration from Classic to newer Custom EventBridge loses delayed deliveries. Why?** **A:** Inspect subscriber retry defaults: 5 minutes/5 retries differs from Classic's 24 hours/185 attempts. Configure retry/DLQ and retained replay deliberately.
- **Q: Do API Gateway or AppSync Events replace a queue for reliable background work?** **A:** No. They provide API/client delivery. Persist accepted work in a queue/log and offer reconnect/status recovery separately.

Verify current Region, service generation, engine/version, protocol, and quota support before using these selections in a production design.
