# Sequence Diagram Guide

Explain **runtime behavior**, **deployment flow**, and **failure handling** as ordered interactions.

## Role-Based Interview Tracks

### Staff Cloud Engineer
- Start with Azure AKS or AWS EKS sequences.
- Emphasize deployment safety gates, observability hooks, and rollback automation.
- Deep dive into runtime bottlenecks (cache/database/concurrency/queue lag).

### Cloud Architect
- Start with a multi-region or event-processing sequence.
- Add one workload-specific runtime flow (Azure AKS, AWS serverless, etc.).
- Emphasize isolation boundaries, RTO/RPO trade-offs, and governance controls.

## How to Present in Interviews

1. Start with the deployment pipeline path.
2. Show runtime request path from edge to data layer.
3. Call out one failure mode and recovery behavior.
4. Mention one scale bottleneck and mitigation.
5. Close with one explicit trade-off and a phased simplification path.

## Azure AKS: deployment and runtime

1. CI authenticates by federation, builds and scans an image, signs it, and publishes an immutable digest.
2. A private-network-connected runner or in-cluster reconciler applies a reviewed deployment to the AKS API. Admission policies and readiness checks gate rollout.
3. Client -> Front Door/WAF -> supported Private Link origin -> internal ingress -> ready pod -> private database. The pod uses its workload identity; the kubelet's registry-pull identity is separate.
4. Monitor latency, errors, saturation, and deployment health. Stop or roll back an unhealthy release; database migrations must remain compatible with both versions.

## Event processing: delivery and failure

1. A producer commits its business update and an outbox event in one transaction.
2. A relay publishes the event; a queue or stream delivers it to consumers.
3. A consumer validates and processes the event, atomically recording local deduplication with local effects, then acknowledges it.
4. A crash before acknowledgment can cause redelivery. Retry with bounds, quarantine poison events, and replay using stable IDs. For external effects, use provider idempotency keys and reconciliation.

## Regional recovery sequence

1. Detect impairment and fence unsafe writes and workers in the old region.
2. Assess replica lag and accepted loss; promote or restore data, then validate the authoritative writer.
3. Verify target-region capacity, identities, network, and application health. Shift traffic and re-enable writes deliberately.
4. Reconcile missing or duplicate work. Fail back only as a separate tested migration.

## Staff-Level Prompt Checklist

- What is the first bottleneck under 10x traffic?
- Which failures are isolated vs customer-visible?
- Where is idempotency enforced?
- What telemetry gates block unsafe rollout?
- Which controls are mandatory Day 1 vs scale-triggered?
