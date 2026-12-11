# Resilience, Disaster Recovery, and Operations: Architecture Cases

## 1. Availability, recovery, and failure domains

- **High availability (HA):** keep a service operating through component or zone failures using redundancy, health checks, and spare capacity.
- **Disaster recovery (DR):** restore an agreed service and data state after a broader incident, such as a regional outage, corruption, or ransomware. A recovery site alone is not DR.
- **AZ/zone:** an isolated failure domain in a region. An AWS Availability Zone contains one or more data centers. Multi-AZ resilience does not by itself protect against a region-wide failure.
- **RTO:** maximum acceptable time to restore a defined service after disruption. **RPO:** maximum acceptable age of data at recovery, expressed as time.
- **Recovery point:** what was actually recoverable in the incident; replication lag and the chosen promotion point determine possible loss. The actual recovery time includes detection, decision, restoration, validation, and traffic cutover.
- **Example:** RPO 15 minutes and RTO 1 hour mean losing at most 15 minutes of changes and restoring the agreed service within 1 hour. Test both separately; neither number follows automatically from a service choice.
- **Q: Is replication a backup?** **A:** No. Replication can propagate corruption, bad writes, or deletions. Protect independent backups and test recovery to a clean point.

## 2. Selecting a recovery strategy

| Strategy | Recovery footprint | Trade-off and validation |
|---|---|---|
| Backup and restore | Protected data, artifacts, and infrastructure definitions; rebuild in recovery location | Usually less standby cost but more restoration work. Time a full restore and verify usable data. |
| Pilot light | Essential services and replicated data run; other components are minimal or absent | Start and scale the remainder before serving traffic. Test provisioning, quotas, secrets, and data promotion. |
| Warm standby | A functional reduced-capacity stack runs in recovery location | Scale it and validate it can serve the required load. More cost; less rebuild work. |
| Multi-site active | Multiple sites serve useful production traffic | More cost and operational complexity; capacity, data ownership, consistency, and regional isolation still determine recovery. |

- No tier guarantees a fixed RTO or RPO. Compare measured recovery against business targets, regulation, data-loss tolerance, latency, operating skills, and cost.
- **Regulated workload case:** identify data residency and immutable retention requirements, select an allowed recovery location, protect keys and backups, and have an owner execute the complete recovery exercise.
- **Q: Why can a warm standby miss its RTO?** **A:** It may lack capacity, quotas, current secrets, a promoted database, dependency access, or a tested routing path. Measure the complete journey.

## 3. Multi-zone application failure

- **Scenario:** an application has instances and a database in one zone; a zone outage removes the entire service.
- **Path:** regional load balancer -> healthy app targets in at least two zones -> a supported multi-zone database deployment. Place enough healthy capacity in surviving zones and account for zonal networking and egress dependencies.
- **AWS:** spread an Auto Scaling group across AZs; use RDS Multi-AZ where suitable. An EBS volume is zonal, so recreate/restore or use an appropriate replicated data design.
- **Azure:** spread supported compute, ingress, and data services across availability zones; check service- and region-specific zone support.
- **Failure:** a shared NAT, cache, database, deployment dependency, or downstream service can still make a nominally multi-zone design fail. A database failover can drop connections or abort transactions.
- **Prove:** remove a zone's app capacity and test real traffic, headroom, database reconnection, retry safety, telemetry, and recovery. An RDS Proxy may reduce connection disruption, but does not guarantee every connection or transaction survives.
- **Q: Does multi-AZ cover region loss?** **A:** No. Design and test a separate regional recovery path if the business requires one.

## 4. Active application tiers across regions

- **Scenario:** users in two geographies need local application latency and a regional recovery option.
- **Path:** global edge/routing -> independent regional app tiers -> explicitly chosen regional data ownership, replication, and recovery paths.
- **AWS:** Route 53 or Global Accelerator can steer traffic to regional endpoints; Aurora Global Database has one primary writer and asynchronous secondaries. DynamoDB Global Tables behavior depends on its configured MREC or MRSC mode.
- **Azure:** Front Door can route HTTP traffic to regional origins; each AKS region has its own cluster and dependencies. PostgreSQL in-region HA is not cross-region recovery; cross-region replication and promotion have their own rules.
- **Azure AKS specifics:** prefer one independently operable AKS cluster per region over a single cluster stretched across regions — Kubernetes itself is not a cross-region control plane. Put Azure Front Door in front when routing HTTP(S) traffic globally (edge routing, WAF, health-probe-based failover); use Traffic Manager instead for DNS-based routing of non-HTTP traffic or simpler failover patterns. Decide active/active versus active/passive per system, not once for the whole platform, and set an explicit RPO/RTO for each before picking a database replication mode — a system that can safely partition writes by key is a different decision than one that needs a single owner. Connect the regional hub-spoke networks with global backbone connectivity (a virtual WAN or VNet peering, as the topology requires) and keep private DNS/private-endpoint configuration consistent across regions, not hand-maintained per region. Use GitOps/CI to converge cluster policies, add-ons, and Kubernetes versions across regions, and allow only a deliberately planned, time-boxed version skew during a rolling upgrade — not an indefinite drift between regional clusters.
- **Define failover per workload shape, not once for the whole system:** stateless services fail over by simply routing to healthy regional replicas; stateful services depend entirely on their data layer's replication/promotion model; background jobs and workers additionally need idempotency and leader-election/lease semantics so the same job doesn't run unowned in two regions at once during a split.
- **Decision:** two active app tiers do not make a single-writer database active-active. Choose a single writer, ownership by tenant/key, or a supported multi-writer model; define conflict handling and the behavior during partitions.
- **Failure:** regional traffic may be healthy while the database is stale or unwritable. A shared identity service, DNS, registry, secrets store, or control plane can undermine both regions.
- **Prove:** run a region evacuation under realistic load; measure replication lag and data loss, surviving-region capacity, endpoint health, user-visible errors, and worker behavior. Separately simulate an ingress-only failure (edge/routing healthy, origin unreachable) and a database-lag scenario (origin healthy, data stale) — they fail differently and need different detection.
- **Q: Does health-based traffic routing prevent split brain?** **A:** No. The data and application ownership mechanisms must fence unsafe writes; an HTTP or DNS probe does not establish a safe writer.

## 5. Safe regional evacuation and failback

1. Declare the incident using independent symptoms and appoint an incident commander. Confirm affected customers and the permitted data-loss boundary.
2. Stop or fence unsafe writes and job ownership in the old region. Drain in-flight work only where feasible; if fencing cannot be proved, do not promote a conflicting writer.
3. Assess replica state, lag, recovery point, and known missing work. Record the decision to accept any potential data loss.
4. Promote or restore each data store under its supported runbook. Establish a single authoritative writer where the model requires it.
5. Recover sufficient compute, quotas, queues, DNS, identities, certificates, keys, secrets, and dependent services in the target region.
6. Smoke-test data correctness and application readiness. Then shift traffic and deliberately re-enable writes and workers; monitor user journeys, errors, backlog, and capacity.
7. Reconcile failed, duplicated, and missing operations using durable IDs and business records. Restore redundancy.
8. Treat failback as a separate migration: re-establish replication, reconcile, fence the former writer as needed, test, and move ownership and traffic deliberately.

- **AWS:** distinguish Route 53 DNS policies/health checks, ARC routing controls, ARC Region switch, and Global Accelerator. They have different roles; none promotes every data store or removes DNS caching and client reconnect behavior.
- **Azure:** Front Door health routing and Traffic Manager DNS routing do not promote databases. A PostgreSQL replica needs supported promotion; Blob read-access secondary is read-only until account failover. Cosmos DB recovery depends on account configuration and consistency.
- **Q: Why fence before promoting?** **A:** Otherwise an isolated old writer and the new writer can both commit incompatible updates. If reliable fencing is unavailable, favor a safe write outage over silent corruption.
- **Q: Is returning traffic when the old region looks healthy safe?** **A:** Not automatically. First reconcile, restore replication, and explicitly decide the authoritative writer and failback sequence.

## 6. Aurora global database recovery

- **Normal:** a primary region owns writes; secondary regions receive asynchronous replication and can serve supported reads. Write forwarding still sends writes to the primary.
- **Planned switchover:** use the supported planned process when regions are healthy and data can be synchronized. **Unplanned failover:** choose a viable secondary and accept that writes not yet replicated can be lost.
- **Operate:** fence competing writes, check lag and promotion status, reconnect clients to the current writer, recover dependent jobs, and reconcile missing or duplicate transactions.
- **Prove:** rehearse both planned and unplanned paths, including client DNS/connection behavior, backups, RTO, and measured data loss. Database promotion alone is not application recovery.
- **Q: Does Aurora's typical low replication lag guarantee zero RPO?** **A:** No. It is asynchronous; actual lag and lost writes depend on conditions and the failover point.

## 7. Failure containment and graceful degradation

| Failure | Containment | Check |
|---|---|---|
| Slow dependency | Timeouts, bounded retries with jitter, circuit breaker, bulkhead | Avoid retries at every layer multiplying load. |
| Traffic spike | Rate limits, bounded queues, backpressure, load shedding | Queue age, saturation, and user-facing errors. |
| Cache loss or expiry | Jittered TTL, request coalescing, bounded database fallback | Prevent a cache stampede and protect the source of truth. |
| Poison message | Bounded attempts, dead-letter path, alert, safe redrive | Preserve context and ensure replays are idempotent. |
| Downstream outage | Degrade optional features; serve safe stale/read-only data where permitted | Never present stale or partial data as a completed financial action. |
| Data corruption | Stop propagation, identify a clean point, restore isolated backups | Replication is not protection against shared logical errors. |

**Cell design:** assign a subset of tenants or shards to independently operated cells with separate capacity and failure boundaries. It limits blast radius only if shared routing, identity, data, and control-plane dependencies are isolated or bounded. Test cell routing, onboarding, noisy-neighbor behavior, and recovery; balance isolation against operating complexity.

## 8. SLOs, error budgets, and operations

- **SLI:** a measured user-relevant indicator, such as successful eligible requests divided by eligible requests, p99 latency, or event freshness. Specify population, time window, and measurement method.
- **SLO:** target for the SLI. **SLA:** contractual commitment and terms; it is not automatically identical to the internal SLO.
- **Error budget:** allowed unreliability in the window. Define deployment and escalation actions before exhaustion; exclusions require an explicit policy.
- **Example:** 99.99% time availability over a 365-day year permits approximately 52.56 minutes of unavailability; request-based budgets must instead use eligible request counts.
- Alert on multi-window burn rate and symptoms customers experience, then use traces, metrics, and logs to find the cause. Track queue age, replication lag, data freshness, capacity, and recovery time.
- **Q: Should every alert page someone?** **A:** No. Page for actionable, urgent user-impact or imminent budget-burn risks; route diagnostic and low-urgency signals appropriately.

## 9. Chaos experiments and recovery drills

- Define a hypothesis, owner, experiment scope, expected user impact, observable SLOs, explicit stop conditions, and rollback before injecting faults.
- Begin in a safe environment and increase scope only with approval and adequate safeguards. AWS Fault Injection Service supports specific actions and targets; verify the exact supported action rather than assuming it can stop an entire real AZ.
- Exercises: terminate a selected instance, simulate supported zonal or network impairment, test a database failover, slow a dependency, and exercise queue replay. Verify supported tools and service combinations.
- Record detection time, recovery time, actual data loss, retries, customer impact, and follow-up owner. Verify that stop conditions and the recovery plan work.
- **Q: Is running an experiment proof of resilience?** **A:** No. A controlled experiment must validate the original hypothesis and business outcomes; fix failures and repeat it.

## 10. Regional recovery readiness checklist

- Infrastructure definitions, application artifacts, compatible versions, deployment pipeline, and independent access to the recovery region.
- Replicated data and queues, recovery point, backups, retention, clean restore, encryption keys, secrets, and cross-account permissions.
- Regional quotas, reserved capacity where justified, routing, network connectivity, private DNS, certificates, and dependency endpoints.
- Single-writer/worker fencing, idempotency, job leases, reconciliation, and safe degraded-mode behavior.
- Named owners, escalation and communication, measurable recovery targets, tested rollback/failback, and repeatable drills.
- **Q: Are geo-redundant backups alone enough?** **A:** No. They must be accessible, protected, restorable within the target time, and integrated into a tested application recovery plan.

## 11. Observability and recovery ownership

- **AWS:** use CloudWatch metrics/logs/alarms and distributed tracing appropriate to the workload. Separate service health, client impact, queue age, replica lag, and security/audit signals.
- **Azure:** use Azure Monitor and Log Analytics for scoped metrics, logs, alerts, and dashboards; Application Insights and OpenTelemetry provide application/dependency tracing. Export Azure Activity Log for required control-plane audit retention; it is not application data-plane logging.
- Propagate trace context where supported and use stable business IDs across asynchronous retries. Decide retention, access, ingestion cost, alert ownership, and an actionable runbook.
- **Q: Why can a healthy platform dashboard hide an outage?** **A:** Platform availability is not the application's end-to-end SLO. Measure the actual user journey and its dependencies.

### Distributed tracing across services and queues

- **Path:** ingress extracts valid incoming trace context or starts a trace -> each service creates spans for work and dependencies -> producer injects context into message headers -> consumer extracts it and creates a processing span -> collector exports telemetry to the chosen backend.
- Use standard W3C `traceparent`/`tracestate` propagation where supported. Trace ID correlates a trace; each operation has its own span ID and parent or link. Keep a separate durable business/job ID across retries and independent traces.
- For delayed, batched, fan-out, or retried messages, preserve relevant message context and use span links when one parent cannot represent the relationship. Include attempt and message IDs in structured logs; handle duplicates independently with idempotency.
- Correlate logs with trace/span IDs and use bounded, low-cardinality metric labels. A trace ID is not a metric dimension: one label per request makes metrics expensive and hard to aggregate.
- **Baggage** propagates selected key/value context but is not automatically a span attribute. Allowlist and validate values, enforce size limits, strip unneeded entries at trust boundaries, and never put credentials or unapproved personal data in it. Incoming baggage is untrusted and must not drive authorization.
- **Collection:** an agent/sidecar or node collector can batch and export asynchronously; a gateway collector can centralize processing. Direct SDK export is simpler for small deployments. Sidecars add per-workload overhead; shared collectors add a shared failure and scaling domain.
- **Failure:** collector queues can fill and sampled or dropped spans leave incomplete traces. Set bounded memory/queues, retry limits, backpressure/drop policy, sampling, health monitoring, and sensitive-data redaction; never block critical requests indefinitely to export telemetry.
- **Prove:** trace one request across a queue and retry; confirm log correlation, spans/links, sampling visibility, absence of secrets, collector failure behavior, and acceptable telemetry overhead and cost.
- **Q: Does one trace ID guarantee a complete request history?** **A:** No. Context can be lost, spans sampled or dropped, and retries may form separate linked traces; use business IDs and delivery metrics too.
