# Architecture Diagram Scenarios and Talking Points

## How to describe an architecture

1. State the workload, users, traffic, SLO, recovery targets, and constraints.
2. Draw the normal request path; label trust boundaries, identity, data flow, and synchronous versus asynchronous calls.
3. Describe one failure, the recovery mechanism, its limitations, and how to prove it.
4. Close with the main latency, consistency, cost, security, and operational trade-offs.

## Compute and delivery

| Scenario | Draw this path | Discussion |
|---|---|---|
| AWS EC2 HA | DNS/edge -> regional load balancer -> instances in multiple AZs -> regional database | Explain failed health checks, session state, surviving capacity, database recovery, and deployment rollback. |
| AWS EKS | Edge -> ALB -> pods across zones -> database; deployment runner -> private cluster API | Distinguish pod and node autoscaling, readiness, IP capacity, zone placement, runtime identity, and control-plane access. |
| AWS serverless | CDN -> object storage; API -> function; queue -> worker | Separate static, request, and background paths; cover concurrency, duplicate messages, retries, and DLQ recovery. |
| Azure private AKS | Front Door Premium/WAF -> supported Private Link origin -> internal ingress -> zone-spread pods -> private database | Explain workload and kubelet identities, private DNS, deployment access, ingress, capacity, and database failure behavior. |

## Networking and private connectivity

| Scenario | Draw this path | Discussion |
|---|---|---|
| AWS hybrid | Data center -> Direct Connect -> gateway/transit hub -> VPC; independent VPN backup | Show BGP preference, redundant physical paths, encryption, route propagation, and failover capacity. |
| AWS private SaaS | Consumer -> interface endpoint -> provider endpoint service -> NLB -> API | CIDR overlap may be acceptable; endpoint acceptance is not user authentication or tenant authorization. |
| Azure hub-spoke DNS | Spoke/hybrid caller -> DNS forwarder/private resolver -> private zone; caller -> private endpoint -> service | DNS and packet routing are separate. Check zone links, routes, firewall rules, endpoint approval, and return traffic. |
| Regional egress | Private workload -> zonal or regional egress path -> external service | Show NAT/firewall placement, return routing, SNAT capacity, cost, and impact of losing a shared egress component. |

## Reliability and data

| Scenario | Draw this path | Discussion |
|---|---|---|
| Multi-region application | Global routing -> independent regional app tiers -> explicitly owned data writes and replicas | Distinguish traffic failover from data promotion; fence a former writer before promoting another, validate data and capacity, then route traffic. |
| Aurora regional recovery | Primary writer -> asynchronous global database secondary; clients reconnect after promotion | Describe replication lag, possible loss, planned switchover versus unplanned failover, backup restore, and reconciliation. |
| Azure regional recovery | Front Door -> regional origins; each region -> data and identity dependencies | A healthy origin does not establish a safe data writer. Test recovery, failback, private DNS, secrets, and client behavior. |
| AWS data lake | Producers -> S3 zones -> Glue catalog/Lake Formation -> Athena and authorized consumers | Separate catalog visibility, data authorization, KMS access, query results, schema evolution, and restore. |

## Identity, governance, and integration

| Scenario | Draw this path | Discussion |
|---|---|---|
| AWS landing zone | Organization/OUs -> production, nonproduction, security, and shared-service accounts -> centralized audit | Distinguish guardrails from grants; test emergency access, account ownership, audit delivery, and exception handling. |
| Azure landing zone | Management groups -> subscriptions -> resource groups/resources, with Policy and centralized logging | Show policy scope, RBAC, network ownership, private connectivity, budget visibility, and operational exceptions. |
| Workload identity and secrets | Human federation or CI federation -> scoped role; workload identity -> secret/key service -> encrypted data | Separate human, deployment, runtime, and key-administration permissions; test rotation, revocation, and break-glass recovery. |
| Tenant isolation | Authenticated tenant context -> tenant-scoped service -> isolated or tenant-filtered data | Explain pooled, bridge, and silo models; test cache keys, jobs, exports, backups, and noisy-neighbor limits. |
| Event-driven orders | Command -> transactional business record + outbox -> relay -> event/queue -> idempotent consumer | Show retries, duplicate delivery, ordering boundary, DLQ, replay, and local versus external side-effect idempotency. |
| Azure Service Bus | Outbox -> topic -> subscriptions -> peek-lock consumers -> durable effects -> completion | Show lock renewal, sessions if needed, poison-message handling, replay, and why duplicate detection is not exactly-once business processing. |

## Interview questions

- **How does the system survive an AZ failure?** Show surviving compute and data capacity, dependencies, reconnects, and an actual failure test.
- **How does a private service stay private?** Trace DNS and route, restrict public access where supported, and separately enforce workload identity and authorization.
- **What happens when the writer region fails?** Fence unsafe writers, assess the replication point, promote or restore, verify, redirect traffic, and reconcile.
- **How does a message avoid duplicate side effects?** Commit local effect and deduplication together, or use a stable external idempotency key and reconciliation.
- **What changes at 10x traffic?** Identify the measured first bottleneck, its scaling limit, backpressure, failure impact, and cost.
