# Messaging, Streaming, and Media: Architecture Cases

## 1. Slow external API and recoverable dispatch

- **Requirements:** keep API latency steady when a third-party API is slow or down. First decide: does the caller need an answer right now, or can the work finish later?
- **Path:** API -> one database transaction that writes both the job and an outbox row -> a relay process -> SQS -> a bounded pool of workers -> external API -> durable job status.
- **Decision:** return `202 Accepted` with a job ID only once the work is safely saved. The outbox pattern closes the gap between writing to the database and writing to the queue — SQS alone does not do this for you.
- **Failure:** give workers a deadline, a circuit breaker, bounded retries with jitter, the provider's idempotency key, and a dead-letter queue plus reconciliation. A timeout from the provider might mean it actually succeeded and you just never saw the response.
- **Degrade:** show a cached result (if the caller is authorized to see it) or a "pending" status. Reject new work once the backlog can no longer meet its deadline.
- **Prove:** test a slow dependency, a multi-hour outage, an ambiguous "did it complete?" case, how long the backlog takes to drain, the age of the oldest job, and duplicate side effects.
- **Q: How do you pick circuit-breaker thresholds?** **A:** From real latency/error data, a minimum sample size, your error budget, and a limited "half-open" probe — not an arbitrary percentage that trips on a handful of requests.
- **Q: Does adding more workers always drain the queue faster?** **A:** No. Too much concurrency can overwhelm the provider or hit its rate limit. Cap concurrency at what the downstream system can actually sustain, and scale using the age of the oldest message, not just queue depth.

## 2. Global e-commerce and order saga

- **Scale exercise:** 500,000 orders a minute is about 8,333 orders a second worldwide. Keep the checkout SLO separate from the slower, asynchronous work of payment and fulfillment.
- **Path:** DNS/edge -> regional entry point -> order service -> one database write (order + outbox) -> SNS/EventBridge -> separate SQS consumers for payment, inventory, fulfillment, and analytics.
- **Decision:** use DynamoDB if your access patterns map cleanly to known keys, or Aurora if you need relational queries and invariants. Every order and every inventory reservation needs exactly one owning service.
- **Saga:** reserve inventory -> charge the customer using the same idempotency key -> confirm the order -> send a confirmation event. If a step fails, you need a durable, explicit compensation and reconciliation path — you do not get an ACID transaction across services for free.
- **Failure:** watch for hot SKUs, payment-provider outages, duplicate messages, and keeping each region isolated. Global Tables in multi-Region eventual consistency mode replicate asynchronously; when the application uses single-region write ownership, fence the old owner before failing over.
- **Prove:** test skewed demand on one product, an ambiguous payment outcome, an expired reservation, a duplicate delivery, how much data you'd lose in a failover, and that reconciliation actually catches mismatches.
- **Q: How do you stop a customer being charged twice?** **A:** Keep one stable ID per payment attempt, track its state atomically, reuse the provider's own idempotency key, and reconcile any uncertain outcome before trying to charge again.
- **Q: Will SQS plus on-demand DynamoDB absorb any traffic spike?** **A:** No. A queue smooths out bursts for the consumer — it doesn't raise downstream throughput, fix hot keys, or get around service quotas and retention limits.
- **Q: Why not just add a random suffix to every order ID to spread the load?** **A:** Order IDs are already unique and well distributed. The real hot key is usually shared inventory for one popular item — fix that with bounded admission or properly sharded stock counts, not by randomly splitting keys in a way that breaks accurate stock counting.

## 3. Flash sale and hot inventory

- **Scale exercise:** baseline is 1,000 requests/second, peak is 10,000. Inventory is limited and checkout has a hard latency budget.
- **Path:** edge cache/WAF -> admission control -> checkout -> an authoritative, conditional inventory reservation -> durable order + outbox -> a bounded pool of payment workers.
- **Decision:** cache the catalog and "in stock" hints, but reserve stock with conditional updates or a transaction. A cache should never be the source of truth for stock.
- **Capacity:** pre-scale for the expected peak, check your service quotas ahead of time, keep headroom for failures, cap worker concurrency, and let checkout traffic win over lower-priority work.
- **Failure:** watch for stale cache data, one item selling out while others don't, retry storms, one hot FIFO message group, and a slow payment provider. Stop accepting new orders before the backlog exceeds what you can complete in time.
- **Prove:** test load on the single hottest SKU, that stock numbers stay correct, how rejected requests behave, throughput per message group, the age of the oldest job, and cost per completed order.
- **Q: Do you need FIFO queues to stop overselling?** **A:** No. Correctly guarded, conditional inventory updates already prevent overselling. Use FIFO only when the order of processing within a group genuinely matters — a single hot group will limit how much you can parallelize.
- **Q: Can you shard inventory with a random suffix?** **A:** Only if you also split the actual stock count across those shards, or coordinate some other way. Independent decrements with no real stock split can both oversell and strand inventory.

## 4. AWS media processing

- **Scale exercise:** 10,000 uploads an hour is roughly 2.78 uploads a second; at 1 GB each, that's up to 10 TB of data an hour. The size and duration of each file matter more here than raw request counts.
- **Data path:** client -> presigned, multipart S3 upload -> validation -> MediaConvert or a custom processor -> versioned S3 outputs -> CloudFront.
- **Workflow:** upload event -> SQS -> create a durable job record -> Step Functions -> processing -> validate the output -> mark complete + send a notification via an outbox.
- **Decision:** use MediaConvert for supported, managed transcoding; Fargate or Batch only when you genuinely need custom processing; Lambda for small, bounded image or metadata jobs.
- **Failure:** plan for duplicate or missing progress updates, corrupt input files, uncertainty over whether a job was submitted, a job that reports success but has stale state, and failed notifications. Reconcile your job records against the actual uploaded files and processor jobs.
- **Prove:** test the largest expected input, how long the queue backs up under a burst, duplicate submissions, a job that fails to finalize, your quarantine process, and cost per processed file.
- **Q: Why not add Fargate in front of MediaConvert "just in case"?** **A:** It adds cost and one more thing that can fail, unless it's doing real preprocessing work. Step Functions can submit to and wait on MediaConvert directly.
- **Q: Does one conditional insert guarantee a job runs exactly once?** **A:** No. A crash right after the insert but before dispatch can strand the job; a crash right after dispatch can cause a duplicate run. You still need recoverable dispatch state, an idempotent processor, and reconciliation.

## 5. AWS media processing lifecycle

### Size bytes, duration, and backlog

- **Exercise:** 10,000 uploads/hour = about 2.78 uploads/second. At the 1 GB maximum, ingress is 10 TB/hour, about 2.78 GB/second using decimal units.
- Estimate processing concurrency from arrival rate x average processing duration, then add burst/failure headroom. The maximum object size is not the average.
- Define accepted-upload limits, time-to-first-thumbnail, completion SLO, retention, and cost per processed asset.
- **Q: Why can modest upload RPS require a large system?** **A:** Large objects and long transformations dominate bandwidth, storage, concurrency, and cost even when request count is low.

### Keep media bytes out of the API path

```text
Client -> upload API: authenticate, authorize, create asset/upload session
Client -> S3: presigned multipart upload
S3 -> processors -> versioned output objects -> CloudFront -> authorized viewer
```

- Bind tenant, object key, upload ID, expiry, allowed size/type, and completion checks to the upload session. Abort abandoned multipart uploads and expire unused sessions.
- Treat presigned URLs as scoped bearer capabilities. Verify the completed object's identity, size, checksum, and ownership before expensive processing.
- **Q: Can you trust the client's MIME type or checksum alone?** **A:** No. Validate actual content and the completed object. A checksum proves integrity when verified; it does not prove authorization or that a file is safe.

### Quarantine and validate before processing

- Keep raw/quarantine and published output access separate. Validate container, codec, duration, dimensions, size, malformed structures, and decompression/resource limits.
- Use malware scanning and business-required moderation as distinct stages; image/video moderation is not an antivirus guarantee.
- **Q: Why validate before transcoding?** **A:** Invalid or malicious inputs can consume expensive processor capacity. Early rejection limits cost amplification and protects published outputs.

### Buffer events and recover missed progress

```text
S3 event -> direct SQS or EventBridge/SNS routing -> SQS + DLQ
        -> initializer -> durable job -> workflow dispatch
```

- Choose direct queuing for one simple consumer; add routing/fan-out only when needed. Events can be duplicated or arrive out of order.
- Reconcile completed uploads without a job and stalled dispatches. An event archive is useful only for events that reached the archive; it does not reconstruct an event never captured.
- **Q: Why retain an ingestion queue if MediaConvert has a queue?** **A:** Ingestion validation and dispatch need their own retry/backpressure boundary. MediaConvert's queue controls processor jobs, not upstream job initialization.

### Make dispatch recoverable, not merely duplicate-resistant

- Key work by `tenantId + assetId + objectVersion + processingVersion + profile`; use conditional state transitions and bounded leases with fencing.
- Persist dispatch state and the processor job ID. Use a stable processor request token where supported, respecting its documented idempotency window.
- Recover both crash gaps: job recorded but not submitted; processor accepted submission but the response/job-ID write was lost.
- **Q: Should every duplicate event be ignored?** **A:** No. An existing record might be undispatched or stuck. Check its state/lease, safely resume recoverable work, and reconcile uncertain submissions before creating another job.

### Use the appropriate transformation engine

| Work | Default candidate | Qualification |
|---|---|---|
| Supported video transcoding | MediaConvert | Validate codecs, output profiles, queue capacity, and pricing |
| Custom FFmpeg/proprietary processing | Fargate/Batch/EC2 | Model CPU/GPU, storage, duration, checkpoints, and interruption |
| Bounded image resize | Lambda + image library | Test maximum dimensions, memory, temporary storage, and duration |
| Metadata extraction | Lambda or container task | Depends on resource/duration bounds and required tooling |

- Generate HLS/DASH when adaptive streaming is required; choose renditions from playback requirements rather than producing every resolution.
- **Q: Should Fargate always submit MediaConvert jobs?** **A:** No. Introduce it only for meaningful custom work; otherwise Step Functions can submit directly.

### Orchestrate completion correctly

```text
Validate -> extract required metadata -> submit transformation
         -> wait for completion -> validate outputs -> finalize job
```

- Step Functions Standard supports MediaConvert `createJob.sync`; it submits and waits through the optimized integration. The `.sync` integration may use events and polling internally.
- A custom EventBridge completion/callback design needs explicit job/execution correlation, durable task-token handling, timeouts, and recovery. MediaConvert does not automatically callback to any waiting state.
- Parallelize only independent work; codec/profile selection may depend on metadata. Bound retries and total workflow duration.
- **Q: Why not write a tight polling Lambda?** **A:** It wastes compute and creates timeout/recovery complexity. Prefer the supported integration; use custom callbacks only when their extra control is needed.

### Version durable state and outputs

- Store input identity, processing version, stage status, attempt/lease, processor IDs, timestamps, error category, and output references in DynamoDB; media bytes remain in S3.
- Use validated transitions such as `UPLOADING -> VALIDATING -> READY -> RUNNING -> COMPLETED`, with retryable/permanent failure states.
- Write outputs to version-specific paths and validate them before publishing a manifest. Treat reprocessing as a new version, not an overwrite of the old successful job.
- **Q: Why does a deterministic output key not guarantee exactly-once effects?** **A:** Duplicate attempts can still incur charges, race on writes, or send duplicate notifications. Conditional publication, fenced attempts, and downstream idempotency remain necessary.

### Bound retries, prioritize, and apply admission control

- Retry transient throttling/service faults with jitter and a budget. Corrupt/unsupported inputs need a terminal error; permission/configuration failures require alerts and remediation, not endless retries.
- Separate interactive, standard, and batch work when completion objectives differ; preserve fairness so one tenant or reprocessing batch cannot starve others.
- Monitor queue age, processing rate, DLQs, and processor concurrency. When backlog cannot meet the acceptance promise, throttle or reject new uploads/work with a clear response.
- **Q: Can a queue absorb an unlimited burst?** **A:** No. Retention, storage cost, completion deadlines, and sustainable processing rate bound the backlog. Drain time is approximately backlog / (processing rate - arrival rate), only when processing is faster.

### Separate finalization from notification

- Validate processor completion and outputs, then atomically record completion + notification outbox. Publish through a separate notification queue/worker.
- An email/webhook failure must not change a successful transformation to `FAILED`. Deduplicate notification effects and retain a recovery path.
- Reconcile processor `COMPLETE` with database `RUNNING`, missing outputs, and unsent notifications; events alone are insufficient.
- **Q: What if processing succeeds but the database update fails?** **A:** Retry idempotent finalization and reconcile using the persisted processor job/input identity. Do not automatically pay to transcode again.

### Deduplicate safely and observe the whole asset

- Reuse outputs only when tenant authorization, verified content identity, processing version, and requested profile match. A multipart S3 ETag is not generally a full-file MD5.
- Hash asynchronously when full-content fingerprinting is required; do not proxy a large object through the upload API just to hash it.
- Track upload success/bytes, queue age, jobs/attempts, stage duration, output validity, completion SLO, and cost per asset/GB. Attach `assetId`, job ID, and attempt to logs/events; propagate trace context or span links where supported.
- **Q: Is `assetId` the trace ID?** **A:** It is a business correlation key. Separate trace/span IDs identify executions; retries and asynchronous jobs can have different traces linked by the same asset ID.

### Secure, optimize, and recover regionally

- Use scoped workload roles, bucket/prefix policies, Block Public Access, appropriate KMS permissions, private output access, and authorized delivery. Separate processor identity from workflow/deployment identity.
- Price input retention, output renditions, processor minutes, retries, transfer, logs, and workflow transitions. Spot fits interruption-tolerant custom workers—not MediaConvert processing merely preceded by a Fargate task.
- Regional recovery needs usable input/output objects, durable job state, keys/permissions, processor capacity, routing, and rebuilt workflows. SQS queues and Step Functions executions do not automatically migrate to another Region.
- **Q: Is replicated job metadata enough for DR?** **A:** No. The recovery Region must also have accessible media objects and dependencies. Fence attempts, reconstruct unfinished work from durable state, and test RTO/RPO and reconciliation.

## 6. IoT telemetry and commands

- **Scale exercise:** 1 million messages a second at 1 KB each is roughly 1 GB/second before overhead. Size for both message count and raw bytes, how many consumers read each message, uneven device activity, and bursts.
- **Path:** a certificate-authenticated device -> IoT Core rules -> Kinesis -> a latest-state projection, Managed Service for Apache Flink, and Firehose/S3 for analytics.
- **Decision:** sequence telemetry per device, accept a clearly bounded amount of staleness, and use timestamps/versions to reject updates that arrive out of order. Partitioning your stream better cannot fix one device sending data too fast on its own.
- **Commands:** use Device Shadows to track desired vs. reported state. For anything that needs a full execution history, use durable command IDs, expiry, and explicit device acknowledgments instead.
- **Failure:** plan for offline devices, replayed messages, throttling, a rule action that fails, and a device losing its regional connection. Buffer and retry on the device side, and build a reconciliation path for anything critical.
- **Prove:** test a reconnect storm, a revoked certificate, how long an offline device buffers data, out-of-order telemetry, duplicate commands, and alert latency.
- **Q: Does a Device Shadow queue up every command sent to a device?** **A:** No. It stores the current desired/reported state, not an ordered history of actions. Use a separate command store or protocol whenever every command must actually execute and be acknowledged.
- **Q: How do you size stream capacity?** **A:** Model message count, total bytes, how skewed traffic is across devices, how many consumers read it, and your safety margin — then confirm with a real load test. There's no one universal shard count that fits every workload.

## 7. Realtime chat and WebSockets

- **Path:** client -> API Gateway WebSocket API `$connect` -> save the connection ID (plus user/route) in DynamoDB -> on a new message, look up the recipient's connections -> the API Gateway Management API posts the message back to each one.
- **Decision:** authenticate the connection at `$connect`; authorize each operation and target resource in the message handler. Enforce expiry and revocation as appropriate instead of assuming connection-time authorization remains valid indefinitely.
- **Failure:** `$disconnect` is best-effort and can be missed entirely on an abrupt network failure. Clean up stale connection records when a post comes back saying the connection is gone or invalid — don't rely on `$disconnect` alone.
- **Scale:** sending a message to many recipients means posting to many connections. Do these posts in parallel, and treat each one's failure independently so one dead connection doesn't hold up delivery to everyone else.
- **Prove:** test reconnect/resume behavior, that stale connections actually get cleaned up, message ordering within one conversation, and fan-out latency at your target recipient count.
- **Q: How do you know whether a user is still connected?** **A:** Keep a connection record and prune it on `$disconnect` or a confirmed gone/invalid connection response. A missing `$disconnect` event does not prove that the connection is still alive.
- **Q: How do you scale to millions of concurrent connections?** **A:** The managed WebSocket API and your connection table carry that scale — not one server holding every socket in memory. Design the connection table's key and throughput for per-user lookups and fan-out, never a full-table scan per message.

## 8. Mobile push notifications

- **Path:** the app registers a device token -> create or update an SNS platform endpoint -> store the endpoint ARN -> publish to that endpoint (or to a topic that fans out to many endpoints) -> APNs/FCM attempts delivery to the device.
- **Decision:** registering a device token can be idempotent, but still track each endpoint ARN explicitly — a reused or changed token can otherwise leave you with duplicate or disabled endpoints.
- **Failure:** an uninstalled app or a stale token causes a delivery failure, which disables the endpoint. Subscribe to the platform application's delivery-failure notifications to find and prune those, instead of retrying forever.
- **Fan-out:** for a broadcast to many devices, publish to a topic with per-device subscriptions, or batch the publishes — don't loop a single-endpoint publish call synchronously inside the request path.
- **Prove:** test how fast stale tokens get cleaned up, delivery-failure handling, fan-out latency and cost for a broadcast, and that you're not creating duplicate endpoints.
- **Q: Does a successful publish mean the user actually saw the notification?** **A:** No. SNS accepting a publish does not guarantee successful handoff, device delivery, or display. Check delivery status and handle failures; the device, OS settings, and push provider also affect the outcome.
- **Q: Should every failed push be retried?** **A:** No. An invalid or unregistered token means you should prune that endpoint, not retry it. A transient provider error is worth retrying, with bounded backoff.

## 9. Azure cross-tenant event routing

- **Requirements:** a platform team's event source needs to notify a separate business unit's system living in a different subscription — sometimes a different tenant entirely — without sharing long-lived credentials and without unnecessary cross-region cost or latency.
- **Path:** Event Grid topic -> a supported event subscription -> a Service Bus queue/topic or Event Hubs destination -> an idempotent consumer. Same-tenant, cross-subscription delivery uses a scoped managed identity; cross-tenant delivery additionally needs a user-assigned identity federated to a multitenant Entra app and the destination tenant's service principal.
- **Same region, different tenant/subscription:** the source resource's Event Grid system topic routes to a destination namespace topic or Event Hub in the other subscription/tenant; the source's identity needs the destination's data-sender role (for example, Event Grid Data Sender on a namespace topic, or Service Bus Data Sender on a queue/topic). This path avoids extra cross-region networking charges and only incurs standard Event Grid operation charges.
- **Different regions:** capture events in region A and forward to a destination in region B over the cloud provider's global backbone, either directly or by hopping through a local destination that mirrors the data into the target region. Cross-region forwarding incurs standard outbound data-transfer charges; mirroring into a second region can double as a DR copy, not only a routing hop.
- **Decision:** use the destination's exact sender role, such as Azure Service Bus Data Sender. Verify the cross-tenant destination/tier is supported and check network restrictions — a basic push destination Private Endpoint is not a supported delivery path here. Use explicit retained storage for audit/DR, not an extra transient topic hop.
- **Failure:** using a shared access key instead of a managed identity creates a long-lived secret that's hard to audit per caller and has to be rotated by hand. Granting a broad role "just to make it work" quietly expands that identity's blast radius far beyond the one integration it was created for.
- **Prove:** test destination authorization and tenant federation, that out-of-scope actions are actually denied, a destination outage, retry expiry/dead-letter storage, duplicates, and replay. Managed identities don't have a customer-rotated shared secret — validate token renewal and any separate credential dependency.
- **Q: Why does this matter more at "staff" scope than a single-team integration?** **A:** Cross-tenant/cross-subscription integrations are exactly the boundaries where governance — who approved the access, what scope was granted, how it's audited — tends to erode under delivery pressure. Getting the identity/scope/routing decision right here is a governance control, not just technical wiring, and it's exactly the kind of design choice a staff-level review is expected to catch.
- **Q: Should every cross-boundary integration go through a central event router/hub?** **A:** Not necessarily. A central hub adds a coordination point that can simplify auditing and reuse, but a direct, narrowly scoped point-to-point integration is fine when only two parties are involved and there's no real need for broader fan-out. Decide based on how many consumers/producers actually exist today and are credibly expected — not speculative future fan-out.

## 10. Azure Service Bus backlog

- **Requirements:** a Service Bus queue's message count keeps climbing. The consumer application's health checks, connections, and logs all look normal, with no visible errors.
- **Path:** check the consumer's **`PrefetchCount`** relative to its **`MaxConcurrentCalls`**, or an equivalent thread-pool/concurrency setting. `PrefetchCount` bounds how many messages the client pulls into a local in-memory buffer ahead of processing. If `PrefetchCount` is set higher than what the consumer can actually process concurrently — `MaxConcurrentCalls`, or constrained further by a too-small thread pool — messages sit in that buffer without being actively worked.
- **Decision:** if a prefetched message's lock silently expires while it's still sitting unprocessed in the buffer, it's treated as abandoned and becomes available again. The client then re-fetches it into the (still full) prefetch buffer, repeating the cycle without ever successfully completing it, until it eventually exceeds `MaxDeliveryCount` and is dead-lettered. The visible symptom is queue depth climbing — and eventually the dead-letter queue filling — while the consumer's connection and basic health checks report "fine," since the consumer genuinely is connected and receiving — it just can't keep up with its own prefetch buffer.
- **Failure:** this is a particularly common trap in containerized/AKS environments, where the application's effective thread pool is smaller than expected — for example, capped by a container CPU limit — relative to a `PrefetchCount`/`MaxConcurrentCalls` value tuned on a developer's larger local machine.
- **Prove:** size `PrefetchCount` relative to `MaxConcurrentCalls` and the actual available concurrency, not an arbitrarily large prefetch value "for throughput." Confirm the queue/subscription's `LockDuration` comfortably covers the expected processing time for the full prefetch buffer, not just one message. After tuning, confirm queue depth stabilizes and dead-letter growth stops under realistic load, not just that it looks better briefly.
- **Q: Why might disabling prefetch (`PrefetchCount = 0`) help?** **A:** It avoids an ahead-of-processing prefetch buffer where locks can age out. It can reduce throughput; actual receiving and batching depend on the SDK. Processing locks can still expire, so tune concurrency, lock duration, and renewal.
- **Q: Is a growing dead-letter queue always evidence of bad messages?** **A:** No. A message that looked fine and simply kept lock-expiring due to a prefetch/concurrency mismatch ends up dead-lettered after `MaxDeliveryCount` retries, purely from this buffering problem, with nothing actually wrong with the message's content. Inspect dead-lettered messages for this specific lock-expiry pattern before assuming they represent bad data.

## 11. Transactional outbox and events

- **Path:** command -> business row + outbox row in one database transaction -> relay -> EventBridge -> independent consumer queues.
- **Decision:** outbox avoids the database/event dual-write gap; a read model can be built asynchronously.
- **Failure:** relay or consumer retries can duplicate delivery; use stable event IDs, idempotent handlers, backoff, DLQs, and replay.
- **Trap:** outbox does not guarantee end-to-end exactly-once side effects. Specify ordering and read-model staleness.
- **Q: Why not write the database and publish directly?** **A:** Either operation can succeed while the other fails. Commit state and outbox atomically, then retry publication and deduplicate consumers.
- **Q: Can the read model lag after a successful command?** **A:** Yes. Define acceptable staleness and provide a read-your-write/status path when the user journey requires it.

## 12. Azure Service Bus workflow

- **Path:** transactional outbox -> Service Bus topic -> subscription -> peek-lock consumer -> durable effect -> complete message.
- **Failure:** a crash after the effect but before completion causes redelivery. Atomically record idempotency with local effects, or use downstream idempotency keys for external effects.
- **Operate:** manage lock renewal, bounded retries, delivery count, DLQ investigation, and safe redrive.
- **Trade-off:** sessions can support ordered processing per session, but reduce concurrency for a hot session.
- **Q: Does duplicate detection eliminate duplicate business effects?** **A:** No. Broker send deduplication and consumer redelivery are different. Make effects idempotent even when duplicate detection or sessions are enabled.

## 13. Durable orchestration patterns (Azure Durable Functions / Step Functions equivalents)

- **Building blocks:** a deterministic orchestrator function that only calls activity functions and durable timers (no direct random values, current-time reads, or network calls inside the orchestrator itself, since its history is replayed); side-effecting activity functions that do the actual I/O; keyed stateful entities for per-key state; and durable timers for delays/timeouts.
- **Chaining:** run a strict sequence of activities (for example, an ETL or onboarding flow) where each step depends on the previous one's output.
- **Fan-out/fan-in:** dispatch many activities in parallel (batch processing, parallel API calls) and wait for all/most to complete before continuing — the same shape as the parallel-rendition transcoding or multi-service saga steps covered elsewhere in this file, implemented with the platform's native orchestration primitive instead of a hand-rolled Step Functions/queue combination.
- **Async HTTP / polling:** accept a request, return `202 Accepted` plus a status URL immediately, and let the orchestrator run in the background — the same pattern as the outbox/job-ID approach used for the slow external API case, but with the orchestrator managing state instead of a database row.
- **Human interaction / external event:** pause the orchestration on a durable timer plus an external-event wait (for example, an approval step) rather than polling a table for a status change.
- **Saga with compensation:** run a sequence of steps where a later failure triggers explicit compensating activities (refund, release, rollback) in reverse order — the orchestrator becomes the saga coordinator instead of a bespoke state machine.
- **Monitor:** poll an external system on a durable timer until a condition is met or a timeout expires, without holding a blocked thread or a cron job per instance.
- **Operate:** activities must be idempotent, since the orchestrator can replay history and re-invoke them after a process restart; manage throughput and concurrency through host/runtime concurrency settings and partitioning so one hot orchestration instance doesn't starve others; keep orchestrator logging/side effects behind replay-safe guards so replay doesn't double-log or double-trigger non-idempotent work.
- **Q: Why can't an orchestrator function just call an external API directly?** **A:** The orchestrator's code is replayed from history to rebuild its state after any restart — a direct network call or a `Random`/current-time read would behave differently on each replay. Push every side effect into an activity function, which runs exactly once and whose recorded result is what gets replayed.
- **Q: Is this a replacement for a message queue?** **A:** No. It replaces hand-written state-machine/polling code for one logical workflow instance. You still need a durable queue or event source to trigger orchestrations reliably and to decouple producers from orchestration capacity.
