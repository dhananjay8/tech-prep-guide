# Terraform Interview Questions, Scenarios and Rapid Review

## Answer Framework

```text
scope, impact and owner
→ state, identity and blast-radius boundary
→ normal execution path and invariant
→ evidence, failure and recovery
→ decision and rejected alternative
→ validation, metrics and prevention
```

For incidents, contain competing writers and protect data first. Preserve state, logs, remote IDs, and recovery snapshots before making changes. A successful command is not proof that the service recovered.

| Questions | Practice focus |
|---|---|
| 1-20 | Execution, providers, state and backends |
| 21-40 | Modules, CI/CD, identity and policy |
| 41-60 | Scale, migrations and reliability |
| 61-80 | Drift, controllers and managed platforms |
| 81-93 | Language, commands and source-focused traps |
| 94-118 | Production scenarios with diagnosis and validation |
| 119-122 | Documented company cases with clearly separated practice extensions |
| 123 | Worked platform-capacity scenario |
| 124-133 | Leadership and behavioral answer structures |

## 1. Configuration, state and remote objects

**Q: Which source is authoritative for what?** **A:** Configuration declares desired management. State maps Terraform addresses to remote identities and records attributes. Provider reads describe current remote objects. A plan compares all three.

- Git governs reviewed intent; the cloud API describes current reality; state is operational bookkeeping.
- Refresh can update the working state view without changing HCL.
- A clean plan proves agreement for modeled properties, not application health or absence of unmanaged infrastructure.

## 2. Dependency graph

**Q: How does Terraform build and execute the graph?** **A:** Core derives edges from references, provider configuration, module expansion, lifecycle rules, and explicit `depends_on`. It runs ready nodes concurrently; file order is irrelevant.

- Graph width and provider/API limits determine useful parallelism.
- A dependency means ordering, not a cloud-wide transaction.
- Diagnose cycles and high-fan-out edges before adding more explicit dependencies.

## 3. Unknown values

**Q: Why do unknown values exist, and when do they block planning?** **A:** Some attributes are only available after a resource operation. Terraform keeps them unknown while preserving dependencies, but it must know instance identities during planning.

- `count` must be known; `for_each` map keys must be known, while ordinary map values may remain unknown.
- Provider configuration must be usable when the provider needs it; an unknown cluster endpoint can complicate Kubernetes planning.
- Sensitivity, null, and unknown are different properties. `try` does not turn an unknown into a known value.

## 4. `count` versus `for_each`

**Q: Which is safer for resource identity?** **A:** Use `count` for truly positional, interchangeable instances and `for_each` for independently meaningful instances with stable keys.

- Removing a list element can shift `count` indexes and change multiple instances.
- Changing a `for_each` key changes the Terraform address even if the cloud name stays the same.
- Choosing `for_each` is not enough: keys must be stable, known, non-sensitive identifiers.

## 5. Unexpected replacement

**Q: A plan replaces an important resource. How do you investigate?** **A:** Stop the apply and inspect the replacement reason, changed attributes, old/new addresses, lifecycle rules, and selected provider version.

- Separate an address-only refactor from an immutable provider property, taint, or explicit `-replace`.
- Check provider normalization/default changes and dependency fan-out.
- Use an address migration or a staged resource/data migration as appropriate. Verify no unintended replacement and test recovery before approval.

## 6. Provider aliases versus multiple roots

**Q: When should accounts or regions share one graph?** **A:** Use aliases when resources share a lifecycle and need direct coordination. Use separate roots when ownership, credentials, change frequency, or failure domains differ.

- One aliased graph can coordinate paired regions but broadens state permissions and blast radius.
- Root modules own provider configurations; children declare requirements and accept explicit alias wiring.
- A provider alias changes workload context, not the resource's backend.

## 7. Plan changes without HCL changes

**Q: Why can identical code produce a different plan?** **A:** State, remote drift, inputs, data-source results, credentials, CLI/provider/module selection, and remote API behavior can all change.

- Pin dependencies and record input origin, state identity, runner image, and execution context.
- Avoid unversioned "latest" lookups and time/random-driven identity.
- A reproducible toolchain reduces variability; it cannot freeze the cloud between plan and apply.

## 8. Validation succeeds, deployment fails

**Q: What did `terraform validate` actually prove?** **A:** It proved configuration and installed-schema consistency, not successful cloud deployment.

- Validation uses provider schemas but does not prove credentials, remote existence, quota, or API-write behavior.
- Plan adds state and provider reads; apply adds writes and race conditions.
- Diagnose the failing stage explicitly. Do not retry apply simply because static validation passed.

## 9. Explicit dependencies

**Q: When is `depends_on` justified?** **A:** Use it for a real ordering dependency that a value reference cannot express, such as a permission that must exist before another operation.

- Prefer references when data flow already captures the relationship.
- Broad module dependencies can defer data reads, propagate unknowns, and reduce parallelism.
- Adding `depends_on` does not break a cycle. Redesign the ownership or interface that created it.

## 10. Provisioners and escape hatches

**Q: How do providers, provisioners, `null_resource`, and `terraform_data` differ?** **A:** Providers model API-managed resources; provisioners run shell/bootstrap side effects. `null_resource` is a null-provider resource with triggers; built-in `terraform_data` can model values and replacement triggers.

- `local-exec` runs on the execution host; `remote-exec` connects to the target.
- Prefer images, cloud-init, configuration management, deployment tools, or provider resources.
- If unavoidable, require idempotency, bounded execution, least privilege, observability, and an independent repair path. A trigger does not make a script transactional.

## 11. State contents and sensitivity

**Q: What is in state, and why restrict read access?** **A:** State contains remote IDs, attributes, provider references, outputs, dependencies, lineage, and serial metadata. It may contain passwords or connection details.

- Backend encryption protects stored bytes; an authorized reader can still obtain the decoded values.
- Treat plans, local backups, exports, and recovery files as sensitive too.
- `sensitive = true` controls normal display, not ordinary state persistence.

## 12. State-lock guarantee

**Q: What does a lock prevent, and what does it not prevent?** **A:** A lock serializes cooperative writers using the same state and lock mechanism.

- It does not stop console changes, another state owning the same object, or APIs already processing a request.
- It does not make an apply transactional.
- Force-unlock only after proving the writer cannot continue; inspect remote operations before another apply.

## 13. Backend design

**Q: What belongs in a production backend design?** **A:** Durable storage, supported locking, encryption, least-privilege read/write identity, version history, audit, availability, and tested restoration.

- Separate storage and credentials by the stack's risk and ownership boundary.
- Define state RPO/RTO and deployment-control-plane RTO.
- Test contention, stale-lock recovery, denied permissions, corruption, and restoration; a storage bucket alone is not the full design.

## 14. Lineage and serial

**Q: What do they protect against?** **A:** Lineage identifies a logical state history; serial increases as the state changes. They help reject unrelated or stale snapshots.

- They are not backups, locks, or proof that remote objects match the snapshot.
- Preserve them when comparing recovery candidates and backend migrations.
- Overriding safeguards with a forced state push is break-glass work, not a normal migration shortcut.

## 15. API succeeded before state persisted

**Q: How do you avoid duplicating the remote object?** **A:** Freeze writers, preserve the failed run, identify the remote object and request outcome, then reconcile through supported state operations.

- A refresh can read a known ID; it cannot reliably discover an unrecorded arbitrary object.
- Import may be needed if the API committed but no usable mapping was persisted.
- Verify configuration, state, and remote identity before retrying; an API timeout is not proof of no side effect.

## 16. Deleted or corrupt state

**Q: What is the recovery order?** **A:** Stop writers, restore a known-good backend version, verify lineage/serial, and reconcile remote changes made after that snapshot.

- Without a usable backup, inventory remote objects, reconstruct configuration, and import deliberately.
- Require no unintended create/delete/replace actions before reopening automation.
- Restoring state does not restore deleted data; workload backups and data recovery are separate.

## 17. Backend migration

**Q: How do you migrate without creating an empty-state incident?** **A:** Freeze runs, back up both sides, use the supported `init -migrate-state` workflow, and verify inventory, outputs, lineage, and serial.

- `init -reconfigure` does not copy the old state.
- Test destination identity, locking, audit, versioning, and restoration.
- Switch all writers coherently and keep the source read-only during the rollback window.

## 18. State splitting

**Q: What is a good split boundary?** **A:** Ownership, permissions, lifecycle, deployment frequency, failure domain, lock contention, and measured plan cost.

- Keep tightly coordinated resources together when that simplifies their lifecycle.
- Avoid a mega-state with broad credentials and a single hot lock.
- Avoid one state per resource when it creates fragile cross-state interfaces and orchestration.

## 19. Cross-stack data without broad state reads

**Q: How should a consumer obtain a subnet ID or database endpoint?** **A:** Publish a minimal stable contract through a configuration registry, service API, DNS/discovery, or an explicitly authorized output interface.

- `terraform_remote_state` exposes root outputs, but backend access can allow reading the full snapshot.
- Define allowed readers, owner, versioning, readiness, and removal rules.
- Use expand/migrate/contract for interface changes; locks do not coordinate multiple states.

## 20. Manual state JSON editing

**Q: Why prefer supported commands and declarative migrations?** **A:** Internal schemas, provider references, keys, dependencies, lineage, and serial are easy to corrupt.

- Prefer import, moved/removed blocks, and supported state commands under backup.
- Verify the exact backend/workspace before every operational state change.
- Raw editing is a last-resort reviewed recovery action with immediate plan verification.

## 21. Valuable module versus thin wrapper

**Q: When does a module earn its maintenance cost?** **A:** When it encodes a repeated approved capability with coherent lifecycle, safe defaults, typed inputs, tests, and a stable contract.

- A one-resource argument-renaming wrapper may add indirection without useful policy.
- Avoid universal modules with many unrelated flags and lifecycles.
- Prefer composition of focused modules; measure consumer clarity and upgrade safety, not lines removed.

## 22. Module compatibility

**Q: What is part of a module's public contract?** **A:** Input types/defaults/semantics, outputs, provider requirements, security behavior, operational effects, and resource addresses where migrations matter.

- Changing a default can alter infrastructure for callers that omitted the input.
- Replacement can be breaking even when types still validate.
- Version changes, publish upgrade notes/moved history, and test old-to-new plans.

## 23. Upgrade testing

**Q: What makes an upgrade test meaningful?** **A:** Start from a representative old deployed version, upgrade with the same inputs, and assert critical actions, outputs, and absence of unintended replacement.

- Cover supported prior versions, imported objects, optional features, and representative provider combinations.
- Include real integration for API semantics; mocks cannot prove IAM, quotas, or readiness.
- Canary a low-risk stack and retain a proven recovery path before broad promotion.

## 24. Secure defaults and flexibility

**Q: How do you avoid both unsafe options and an unusable module?** **A:** Make core security/reliability invariants mandatory and expose options backed by real use cases.

- Use narrow, governed exceptions with compensating controls.
- Offer composition or a reviewed lower-level path for legitimate requirements.
- Recurring exceptions may reveal a missing platform capability, not just a difficult consumer.

## 25. Widely used module deprecation

**Q: How do you retire it safely?** **A:** Inventory consumers and owners, publish a compatibility timeline, provide migration tooling, and roll out tested cohorts.

- Automate upgrade detection/PRs and track blockers.
- Fund ownership and escalate before the end date.
- Remove the old path after evidence of migration; indefinite parallel versions create operational debt.

## 26. Monorepo versus multiple repositories

**Q: Which model scales better?** **A:** Neither universally. Choose by ownership, permissions, release cadence, coordinated-review needs, and CI discovery.

- Monorepos simplify shared tools and cross-folder review but can centralize queues and approvals.
- Domain repositories isolate teams but add version/interface coordination.
- Repository boundaries do not automatically create safe state or credential boundaries.

## 27. CLI workspaces versus separate roots

**Q: Why not use workspaces as the only production isolation?** **A:** CLI workspaces separate state for the same root configuration; they do not inherently isolate code, credentials, or topology.

- Use them for intentionally homogeneous instances with controlled selection.
- Separate roots/backends/roles suit materially different environments or teams.
- Record selected workspace and canonical state identity in every run.

## 28. `count`-to-`for_each` migration

**Q: How do you preserve existing instances?** **A:** Map every old index to a stable semantic key using the real old input/state, then add moved blocks or controlled state moves.

- Separate address migration from functional changes.
- Keep migration history for consumers that may skip releases.
- Validate the old-to-new plan has no unintended recreation; arbitrary sorting can map the wrong objects.

## 29. Shared output used by 100 stacks

**Q: How do you change the interface without a flag day?** **A:** Add a backward-compatible new output/interface, migrate known consumers by cohort, observe old usage, and remove it in a later breaking release.

- Keep old and new contracts during transition.
- Validate each consumer's connectivity and behavior, not just its plan.
- Orchestration owns ordering and failure recovery across states.

## 30. Golden-module bottleneck

**Q: How do you prevent the platform team from owning every decision?** **A:** Centralize invariants and release quality, not every product topology choice.

- Keep contracts focused, delegate ownership, and automate tests/releases/upgrades.
- Publish support and upgrade SLOs with reviewed escape hatches.
- Track approval/support delay and recurring exceptions; improve the paved road rather than adding tickets.

## 31. Plan/apply identity separation

**Q: How should production CI authenticate?** **A:** Use short-lived workload federation/OIDC and stack-specific roles. Privileged apply is available only to protected, approved workflows.

- Bind trust to repository, branch, workflow, and environment claims; record actor/commit context.
- Plan identity is read-oriented but can still expose state and cloud secrets.
- A plan can need backend lock-object write/delete permissions even when workload-provider permissions are read-only.
- Keep runner trust, backend access, and provider permissions separate; do not grant privileged planning to untrusted code.

## 32. Saved plan versus re-plan

**Q: Which approach preserves review integrity?** **A:** A saved plan preserves reviewed actions; a re-plan uses fresher reality. Either requires exact commit, inputs, versions, state identity, and approval provenance.

- Saved plans are sensitive and time-bound; apply does not perform a new plan.
- Terraform detects some stale-state conditions, not every out-of-band remote change.
- Across runners, preserve the required working directory/paths and use the same Terraform version, OS/architecture, and provider binaries; confirm plan/apply identities target the same account.
- If merge changes the reviewed commit or inputs, re-plan and obtain approval for the resulting actions.
- Reapprove changed actions or policy-relevant values; equal action counts do not mean equivalent risk.

## 33. Untrusted PR execution

**Q: How do you prevent a plan job from exposing credentials?** **A:** Run untrusted contributions without privileged secrets/state, isolate execution, and require trusted review before privileged planning.

- Providers, external data programs, and package tooling execute code.
- Restrict approved sources, egress, filesystem access, and artifact visibility.
- Fork PRs need stricter boundaries; "read-only plan" is not a complete trust model.

## 34. Auto-apply candidates

**Q: Which changes could be automated without human approval?** **A:** Only narrowly classified low-risk, reversible changes with bounded blast radius, deterministic policy, audit, and recovery.

- Selected metadata changes may qualify; even tags can affect external policy.
- IAM, networking, stateful data, delete/replace, unknown values, and provider upgrades need stronger review.
- Measure change failure and bypass behavior; speed is not success if safety regresses.

## 35. Plan-risk classification

**Q: Why is resource count a poor risk score?** **A:** Risk depends on criticality, data, privilege, exposure, replacement reason, dependency fan-out, cost, environment, unknowns, and recovery.

- One database replacement can outweigh hundreds of sandbox creates.
- An in-place route or IAM update can still be dangerous.
- Use service ownership and recovery requirements alongside machine-readable actions.

## 36. Policy placement

**Q: Why use static, plan, apply, and runtime controls?** **A:** Each sees different evidence: declarations, resolved changes, actor/approval context, or actual cloud behavior.

- Static checks cannot always resolve all input/local/provider values.
- Plan policy must explicitly handle unknowns and exceptions.
- Inspect ordered actions: a replacement contains both delete and create, even though it is not the single action `["delete"]`. Treat data reads, imports, moves, and output changes separately.
- Runtime controls detect out-of-band changes and properties absent from the plan; no layer is complete alone.

## 37. Temporary policy exceptions

**Q: What makes an exception governed rather than a bypass?** **A:** Exact scope, owner, rationale, approver, compensating control, expiry, and review evidence.

- Encode it narrowly and visibly; alert before expiry and audit actual use.
- Track age, repetition, and false-positive causes.
- Broad permanent exemptions become an ungoverned second policy system.

## 38. Audit evidence

**Q: What evidence reconstructs an infrastructure change?** **A:** Commit/configuration digest, target stack/state, CLI/provider/module versions, non-secret input provenance, identity, approvals, policy results, plan checksum, and apply result.

- Include timestamps, replacement reasons, and incident/break-glass linkage.
- Restrict full plans/state; publish redacted summaries.
- Verify the real cloud change and service outcome where critical, not only the workflow's green status.

## 39. Third-party providers and modules

**Q: How do you manage the supply chain?** **A:** Approve sources, pin versions/immutable refs, verify provider lock checksums/provenance, review maintenance, and test upgrades.

- The provider lock file does not lock module versions.
- Use trusted registries/mirrors and isolate caches from untrusted writes.
- Retain known-good artifacts for outages and rollback; scans alone cannot guarantee benign behavior.

## 40. Break-glass with GitOps

**Q: How can an emergency path remain controlled?** **A:** Use time-bound elevated identity, named approval, narrow scope, audit, and incident linkage.

- Preserve the exact changes and why normal delivery could not meet the need.
- Codify valid emergency intent and reconcile state through the normal pipeline afterward.
- Do not turn break-glass into a permanent second delivery system.

## 41. Estate-wide Terraform platform

**Q: Design delivery for 500 repositories, 100 accounts, and 50 teams.** **A:** Catalog stacks/owners, align state and roles to blast radius, and provide shared workflows, backend bootstrap, policy, modules, and observability.

- Use OIDC to stack-specific identities, affected-stack discovery, and canonical per-state concurrency keys.
- Bound account/provider concurrency; stagger drift scans and canary upgrades.
- Delegate domain reviews/remediation and measure platform SLOs, onboarding, exceptions, and change failure.

## 42. Unit of tenancy

**Q: Is tenancy an account, workspace, state, or runner?** **A:** It is several distinct boundaries: governance organization/project, cloud account, stack/state, authorization role, and execution trust/network.

- Map them explicitly in the stack catalog.
- Do not assume a workspace name alone proves isolation.
- Test cross-tenant state access, credentials, agent-pool targeting, and cache/filesystem residue.

## 43. Drift-scan throttling

**Q: How do you scan hundreds of stacks without exhausting APIs?** **A:** Stagger with jitter, limit concurrency by account/region/provider, and prioritize critical stacks.

- Use bounded retries and observe quota saturation and scan failures.
- Avoid synchronized full-estate refreshes.
- Adding runners can worsen throttling; preserve refresh correctness rather than hiding drift.

## 44. Fair scheduling with incident priority

**Q: How do urgent changes avoid both delay and tenant starvation?** **A:** Use priority classes, fair tenant queues, queue aging, bounded concurrency, and reserved emergency capacity.

- Prioritize queued work rather than abruptly interrupting a state-writing apply.
- Serialize one state even when an incident has high priority.
- Measure queue age by criticality; global serialization wastes independent capacity.

## 45. Central versus team runners

**Q: Which model is safer and more efficient?** **A:** Shared runners simplify patching, audit, and cost; team runners improve isolation/autonomy but add operational sprawl.

- A useful compromise is controlled shared infrastructure with private pools and per-stack roles.
- Isolate tenants, erase residue, restrict egress, and pin artifacts.
- Separate execution placement from authorization; a central runner need not have a global cloud role.

## 46. Affected-stack discovery

**Q: How do you avoid missing a consumer after a module change?** **A:** Track changed files, local callers, selected remote module versions, and relevant transitive interface consumers in an explicit catalog/DAG.

- A remote module edit does not change a pinned consumer until its selected version changes.
- A local module edit can affect every caller immediately.
- When uncertain, visibly fall back to wider planning; provide an auditable full-plan path.

## 47. Dependencies across states

**Q: Who owns ordering and recovery?** **A:** External orchestration owns the deployment DAG; Terraform coordinates only the resources in one state's graph.

- Publish stable minimal interfaces and stage compatible changes.
- Remove circular dependencies through ownership/interface redesign.
- No backend lock gives a multi-state transaction. Define what happens when a producer succeeds and a consumer fails.

## 48. Platform SLOs

**Q: What should a staff engineer measure?** **A:** Trustworthy-plan lead time, queue age, plan/apply success and duration, lock wait, drift age/recurrence, recovery, change failure, onboarding, and upgrade completion.

- Segment by provider, tenant, and stack criticality.
- Include policy false positives, exception age, bypasses, and developer support load.
- Fast applies with unsafe local workarounds are not a healthy platform.

## 49. Guardrail effectiveness

**Q: How do you prove controls help rather than drive shadow pipelines?** **A:** Compare incident/violation reduction with approval latency, false positives, support burden, exceptions, and bypass behavior.

- Use representative cohorts and a clear baseline.
- Preserve mandatory safety invariants while fixing noisy implementation choices.
- Watch actual outcomes, not only the count of blocked plans.

## 50. Estate-wide upgrades

**Q: How do you upgrade Terraform/providers/modules across many teams?** **A:** Inventory versions and owners, establish support policy, test archetypes, publish migration findings, and canary cohorts.

- Automate upgrade PRs and track deadline/blocker ownership.
- Preserve known-good runner/dependency artifacts.
- A provider state-schema upgrade may prevent simple downgrade; prove rollback rather than assuming it.

## 51. Adopt manual infrastructure

**Q: How do you import without destabilizing production?** **A:** Inventory objects/dependencies, choose ownership/state boundaries, write configuration, and import in risk-based cohorts under backup.

- Import establishes address-to-object ownership, not complete configuration quality.
- Review generated HCL, defaults, secrets, lifecycle, and abstractions.
- Iterate to no unintended actions, then add controlled CI, identity, policy, recovery, and drift ownership.

## 52. Move resources between states

**Q: Why is this more than adding a moved block?** **A:** A moved block handles addresses within one state's history. A cross-state move is an ownership handoff.

- Freeze/back up both states and record IDs; prepare compatible destination configuration/providers.
- Release source ownership without deletion, import/adopt at the destination, and validate both plans.
- Handle the temporary management gap explicitly; never reopen competing owners after a failed import.

## 53. Zero-downtime replacement

**Q: Why is `create_before_destroy` not enough?** **A:** Parallel resource existence does not solve unique names, quota, data copying, health, routing, or consumer compatibility.

- Expand capacity/interface, migrate traffic/data, verify, then contract.
- Use service/deployment/data tooling for health gates, backfill, and controlled cutover.
- Test replication/data correctness, user-facing SLOs, and the last safe rollback point before retiring the old resource.

## 54. Engine or managed-platform migration

**Q: How do you migrate Terraform to OpenTofu or another control plane?** **A:** Inventory features, providers, backends, policies, identity, and integrations; pin both sides and test representative state/configuration.

- Freeze writers for cutover, canary, and validate registry/tooling/private execution.
- Export/retain state, policy, artifacts, catalog, and audit evidence.
- Prove rollback compatibility before changing state/features; never run two engines concurrently as a migration strategy.

## 55. Partial apply on a database

**Q: What is the safe response?** **A:** Stop competing runs, preserve state/logs, protect data/backups, and inspect the provider operation plus actual database health.

- Separate completed, pending, failed, and unknown outcomes.
- Refresh/plan before a deliberate repair; not every failed resource is tainted.
- There is no universal automatic rollback. Reject blind replacement and verify data and dependent services.

## 56. Unknown API outcome

**Q: A create request timed out. Should you retry?** **A:** First treat the outcome as unknown and query remote operations/objects using stable request and resource identity.

- Check idempotency-token support and provider retry semantics.
- If creation succeeded but state lacks the mapping, use supported adoption/repair.
- Retry only after understanding duplication/conflict risk; validate the final inventory and clean plan.

## 57. Provider defaults change at scale

**Q: An upgrade creates a large unexpected diff. What next?** **A:** Freeze broad rollout, verify the selected lockfile/provider, and compare changelog/schema/defaults with raw remote values.

- Classify replacement and security impact across representative stacks.
- Add explicit intended configuration or required migration; canary and promote by cohort.
- Downgrade only if state-schema compatibility allows it. Do not silence unknown changes with broad ignores.

## 58. Backend region or control plane unavailable

**Q: How do you handle an urgent incident?** **A:** Existing workloads should normally keep serving; freeze unsafe writers and decide whether the infrastructure change can wait.

- Separate workload outage from deployment-control-plane outage.
- Use only a rehearsed audited break-glass/failover path with coherent ownership.
- Do not fork state to an ad hoc backend. Reconcile emergency changes before resuming normal automation.

## 59. Two stacks own one object

**Q: How do you stop the ownership conflict?** **A:** Stop both pipelines, back up both states, and choose one authoritative owner.

- Align configuration, release the non-owner mapping without deletion, and import/move only if necessary.
- Verify both plans and external controllers.
- Add inventory/catalog controls; per-state locks cannot detect duplicate ownership elsewhere.

## 60. Disaster-recovery rehearsal

**Q: What proves a state backup is useful?** **A:** Restore it into an isolated recovery path, verify lineage/serial/access, and reconcile with a non-destructive plan.

- Use read-oriented workload access and prevent the exercise from becoming a production writer.
- Rehearse lock, identity, runner, registry, backend-region, and managed-platform failures.
- Measure achieved RPO/RTO and prove data recovery separately from state recovery.

## 61. Code versus emergency reality

**Q: Who decides whether a manual change stays?** **A:** The named service/resource owner decides under incident/change policy based on current safety.

- If valid, codify and review it; otherwise apply the approved code to revert it.
- Refresh-only can record reality but does not update intent.
- Preserve audit and close the repeated bypass path.

## 62. Drift prioritization

**Q: Which drift deserves immediate attention?** **A:** Security exposure, destructive/replacement risk, stateful data, criticality, dependency fan-out, age, and recurrence drive severity.

- Account for explicitly owned controller changes.
- Route critical findings immediately; aggregate low-risk metadata changes.
- Record owner and remediation SLO so alerts do not become permanent background noise.

## 63. Correct use of `ignore_changes`

**Q: When is ignoring an attribute legitimate?** **A:** When a named external controller owns that specific attribute and Terraform should manage the surrounding scaffolding.

- It affects updates, not initial creation.
- Document ownership, monitoring, and review/removal criteria.
- Broad ignores are not a repair for unexplained provider diffs or policy violations.

## 64. Autoscalers and operators

**Q: How can Terraform coexist with another reconciler?** **A:** Assign resource/field-level ownership explicitly.

- Terraform can create durable infrastructure and controller settings; an autoscaler owns high-frequency capacity.
- Avoid both tools writing the same replica/desired-capacity field.
- Observe controller health and define deletion/handoff behavior; ignored fields still need monitoring.

## 65. Limits of scheduled plans

**Q: Why are plans not a complete drift/security detector?** **A:** They are periodic and limited by provider coverage, known state identities, permissions, and API availability.

- Use inventory, cloud policy, audit events, and runtime monitoring for other properties or faster detection.
- Distinguish failed scans from no-drift scans.
- A plan does not discover every unmanaged object or prove live service behavior.

## 66. Prevent repeated drift

**Q: Why does reapplying HCL often fail to solve the root cause?** **A:** The source may be conflicting ownership, an inaccessible delivery path, a valid emergency need, or provider/configuration normalization.

- Restrict normal console writes while preserving audited emergency access.
- Codify valid changes and fix missing platform capabilities.
- Track recurrence and exception expiry by owner, not just total diff count.

## 67. Perpetual provider diff

**Q: How do you distinguish a provider bug from real drift?** **A:** Pin versions and compare configuration, state, and raw API representation.

- Check ordering/set semantics, omitted defaults, canonicalization, timestamps, and another controller.
- Create a minimal reproduction; canonicalize configuration or use a proven provider fix.
- Add an ownership-specific ignore only when justified, then verify repeated plans converge.

## 68. Refresh-only plan versus apply

**Q: What changes in each operation?** **A:** `plan -refresh-only` previews state updates; an approved refresh-only apply persists them without changing remote infrastructure.

- Neither updates HCL or decides that the drift is acceptable.
- Ordinary plans normally refresh managed objects too.
- Prefer a separately reviewed refresh-only plan over the legacy auto-accepted `refresh` path.

## 69. Orphan detection

**Q: How do you find resources absent from Terraform state?** **A:** Compare cloud inventory, ownership tags, configuration/asset records, and the stack catalog.

- State refresh reads known identities; it is not estate-wide discovery.
- Identify an owner before importing, deleting, or charging an orphan to a team.
- Include shared resources, retained resources, and objects created after an unknown API outcome.

## 70. Safe drift reporting

**Q: What should an unrestricted PR or dashboard display?** **A:** A redacted action summary, addresses/types, severity, owner, and approved metadata, not raw state or plan JSON.

- Store full evidence in access-controlled encrypted artifacts.
- Sensitive markers are not exhaustive; apply additional secret detection and review.
- Preserve enough provenance for incident analysis without publishing values.

## 71. HCP Terraform versus self-managed CI

**Q: When is the managed control plane worth it?** **A:** When managed runs/state, policy, registry, private agents, and audit remove enough operational burden to justify cost and coupling.

- Compare residency, connectivity, concurrency, availability, identity, customization, and staffing.
- Existing workload availability must not depend on a Terraform run queue.
- Test backup/export, outage procedures, and exit rather than only the happy-path UI.

## 72. HCP workspace versus CLI workspace

**Q: Why are the names misleading?** **A:** An HCP workspace is a managed run/configuration/state/variable boundary; a CLI workspace is a named state instance for one root configuration.

- Their isolation and execution semantics are not interchangeable.
- Choose platform workspace granularity by ownership and lifecycle.
- Map workspace, account, role, agent pool, and state in the catalog.

## 73. Private agents and runners

**Q: What trust boundary do they cross?** **A:** Platform-triggered code enters your private execution network and can reach permitted APIs and credentials.

- Isolate pools, use short-lived stack roles, and restrict workspace-to-pool targeting.
- Pin images/dependencies, erase residue, restrict egress/filesystem, and patch workers.
- Test that a different tenant cannot inherit state, tokens, or private connectivity.

## 74. Managed state/output sharing

**Q: How should sharing be authorized?** **A:** Use explicit producer-consumer permissions and minimal stable outputs; prefer a service/configuration registry for broad use.

- Do not assume output-only UI access implies output-only backend access.
- Stage output removal and version contracts.
- Verify sensitive value propagation and consumer failure when the producer is unavailable.

## 75. Managed-platform exit

**Q: What must the organization retain?** **A:** Configuration, state backups, dependency artifacts, identity mappings, policy source, run evidence, and the stack catalog.

- Test export and controlled CLI execution periodically.
- Identify proprietary workflow coupling and a replacement for queues/approvals/private agents.
- Sequence migration without dual writers and document operation during a platform outage.

## 76. Terraform versus OpenTofu

**Q: What matters beyond similar HCL and commands?** **A:** Exact-version feature/state/backend compatibility, licensing/governance, provider registry, signing, security response, release cadence, and integrations.

- Modern Terraform uses BUSL 1.1; OpenTofu uses MPL 2.0.
- OpenTofu native state/plan encryption adds payload protection and encryption-key recovery requirements.
- Prove forward and rollback plans on representative states; similar syntax does not promise permanent drop-in compatibility.

## 77. Terraform versus Pulumi, CDK, Bicep and Crossplane

**Q: What is the decisive comparison?** **A:** The execution engine, state/identity model, reconciliation frequency, provider coverage, governance, and team operating skill.

- AWS CDK synthesizes CloudFormation; retired CDKTF synthesized Terraform. They are different tools.
- Bicep targets ARM-native deployment; Pulumi owns its own engine/checkpoints even when a provider is Terraform-bridged.
- Crossplane uses Kubernetes controllers for ongoing reconciliation. Choose by lifecycle and failure semantics, not whether the language is TypeScript.

## 78. Public registry versus private registry/mirror

**Q: What does a private distribution system buy?** **A:** Approved artifacts, retained versions, provenance, controlled promotion, and reduced upstream-outage dependency.

- A registry catalogs/distributes modules/providers; a provider mirror controls installation sources.
- You must operate synchronization, patching, availability, and revocation.
- Pin versions/checksums or immutable refs regardless of distribution location.

## 79. Air-gapped operation

**Q: What must be available locally?** **A:** Approved CLI binaries, providers, modules, checksums/signatures, runner images, and any helper language dependencies.

- Configure installation methods/private distribution plus internal state, identity, API access, and audit.
- Test without public egress; include all transitive dependencies.
- Define controlled promotion and emergency security-update procedures, not a permanently frozen mirror.

## 80. Upstream outage resilience

**Q: How do you avoid losing delivery when a public registry is down?** **A:** Pin and retain required artifacts in trusted mirrors/caches and immutable runners.

- Validate mirror completeness and test installation with public access disabled.
- Do not depend on mutable `latest` versions.
- A dependency cache does not replace backend access, locking, or live provider reads.

## 81. Terraform component crash course and lifecycle

**Q: Explain the components and routine lifecycle in one minute.** **A:** CLI/Core evaluates configuration and walks the graph; providers read/write APIs; a backend stores state; roots define deployment units; children define reusable contracts.

- Routine flow: `init` → format/validate → plan → review/policy → apply → observe/drift.
- Destroy is intentional teardown, not the mandatory final phase of every deployment.
- Terraform is not a general application/data transaction engine or a permanent fast reconciler.

## 82. Dynamic blocks

**Q: When should you generate nested blocks?** **A:** When the provider schema requires repeated nested blocks and the mapping remains understandable.

- Use resource/module `for_each` for independent instances and `for` expressions for transformed values.
- Dynamic blocks cannot generate meta-arguments such as `lifecycle`.
- Avoid deep nesting that hides security defaults, omitted blocks, or plan impact.

## 83. Legacy S3 locking migration

**Q: How do you replace DynamoDB locks with native S3 lockfiles?** **A:** Inventory all clients/backends, verify native-lock support, update IAM/templates, and test contention before a cohort rollout.

- `use_lockfile = true` is opt-in; `.tflock` needs read/write/delete access.
- Move clients from DynamoDB-only to both locks first, then from both to S3-only. DynamoDB-only and S3-only writers must never overlap.
- Retire legacy locking only after every writer is compatible, then rehearse stale-lock recovery.

## 84. Sensitive values

**Q: Does `sensitive = true` secure a password?** **A:** It redacts normal display, but ordinary state/plans still store the value.

- Restrict artifacts/backend access and avoid hardcoding; use short-lived credentials.
- Ephemeral/write-only mechanisms can avoid persistence in supported contexts; they do not protect all logs or target systems.
- An ephemeral resource can be reopened and return different values during plan and apply; use a stable secret-manager handoff when multiple consumers need the same secret.
- Root outputs cannot be ephemeral. Reading a secret manager does not automatically avoid state storage.

## 85. `terraform graph` in an incident

**Q: What can the DOT graph tell you?** **A:** Dependencies, cycles, provider edges, unexpected serialization, and high-fan-out nodes.

- It is not a runtime request-path or application-health diagram.
- Cross-state orchestration is outside the single-root graph.
- Fix ownership/data flow; do not add arbitrary edges to force source-code order.

## 86. Variable precedence

**Q: Why did a production variable differ from the checked-in file?** **A:** Ordinary CLI precedence rises from defaults to `TF_VAR_`, standard tfvars, lexical auto-tfvars, then `-var`/`-var-file` in command order.

- An arbitrary `prod.tfvars` file needs explicit selection.
- Higher-precedence maps replace the value rather than automatically deep-merging it.
- HCP workspace/variable-set precedence is distinct. Record the effective non-secret inputs and their origin.

## 87. Types, locals and functions

**Q: How do you keep HCL understandable and predictable?** **A:** Use precise types, normalize inputs once in locals, and apply simple deterministic transformations.

- `null` is a value, not a primitive type; empty strings/collections have different meanings.
- Locals are expressions and can change when their inputs change.
- Prefer `jsonencode`, `templatefile`, and built-in functions to handcrafted payloads; inspect expressions with `terraform console`.

## 88. Output behavior

**Q: Why did an output command reveal a sensitive value?** **A:** Explicit named output and raw/JSON output modes can reveal values that normal summaries redact.

- Root output reads come from state; they do not prove a fresh provider read.
- Child outputs need explicit root re-export for external consumers.
- Restrict output/export access and avoid using outputs to distribute passwords broadly.

## 89. Debugging and logging

**Q: How do you get evidence without making the incident worse?** **A:** Confirm target/versions, read diagnostics, use validate/plan/console/graph, and enable scoped logs only when needed.

- `TF_LOG`, `TF_LOG_CORE`, and `TF_LOG_PROVIDER` control logging; levels include TRACE, DEBUG, INFO, WARN, and ERROR.
- `TF_LOG_PATH` selects an appendable log file; it does not enable logging by itself.
- Logs can contain credentials and payloads. Restrict them and turn logging off after diagnosis; do not debug by repeatedly applying.

## 90. Taint, untaint and explicit replacement

**Q: How should you request replacement today?** **A:** Prefer a reviewed `plan -replace=ADDRESS -out=tfplan` over legacy manual taint.

- Taint marks an instance for replacement in state; untaint clears that marker, not the underlying defect.
- Not every failed operation produces a tainted instance.
- Review dependent effects, data/unique-name constraints, and replacement order before applying.

## 91. Conditional creation

**Q: What does setting `count` to zero or filtering a map actually do?** **A:** It removes those instances from desired management; existing managed instances can then be destroyed.

- Keys/count must be known during planning.
- Consumers must handle absent instances without invalid indexing.
- Test enable → disable and disable → enable behavior; a feature flag can be a destructive lifecycle control.

## 92. Resource removal and `prevent_destroy`

**Q: Will `prevent_destroy` preserve an object after its resource block is deleted?** **A:** No. The rule must remain in configuration to reject a planned destruction.

- If decommissioning is intended, review dependencies, retention, data backup, and cloud deletion protection.
- If handing off management, use a reviewed removed block with `destroy = false` or controlled state removal.
- Remove/align the old configuration too; otherwise Terraform can try to create the object again.

## 93. Service quota planning

**Q: Why can a valid plan fail on service quota?** **A:** Planning does not reserve cloud capacity or prove every write is permitted.

- Check current usage, requested quota, region/account, and replacement surge before rollout.
- Distinguish throttling from hard quota/capacity exhaustion.
- Obtain approved increases or reduce/stage the deployment, then reconcile any partial progress.

## 94. Two engineers apply at the same time

**Q: What happens on the normal path, and how do you investigate a collision?** **A:** A correctly configured shared lock lets one writer proceed while the other waits or fails to acquire the lock.

- **Diagnose:** confirm the same canonical state, workspace, lock mode, and client version. Local backends also lock; independent local files are not a shared ownership system.
- **Contain:** stop unauthorized/competing runs without disrupting the known valid writer.
- **Decision:** repair backend/CI serialization, not disable locking.
- **Trap:** two states managing one object can collide even though each state is individually locked.
- **Validate:** a controlled contention test blocks the second writer and subsequent plans show no unintended actions.

## 95. Stale lock after a CI crash

**Q: What do you do before force-unlocking?** **A:** Identify the lock holder, run/operation, state, and process; prove the old writer cannot resume.

- **Diagnose:** inspect CI status and remote API operations, which may continue after the runner disappears.
- **Contain:** freeze new writers and preserve logs/recovery state.
- **Decision:** use the supported force-unlock path only after ownership is resolved.
- **Trap:** removing a lock does not roll back partial changes or stop a remote operation.
- **Validate:** refresh/plan, reconcile partial outcomes, and verify one-writer behavior before resuming.

## 96. Manual change but the plan says no changes

**Q: Is `terraform refresh` always the missing step?** **A:** No. Ordinary planning normally refreshes managed objects.

- **Diagnose:** check account/region/state/workspace, refresh flags, ignored/computed attributes, provider read coverage, and whether reality already matches HCL.
- **Decision:** let the owner choose whether code or the manual change wins.
- **Failure:** expired credentials or a failed scan must not be reported as no drift.
- **Trap:** refresh-only updates state, not desired configuration.
- **Validate:** a normal reviewed plan detects modeled differences or explains precisely why the changed field is not managed.

## 97. Managed resource deleted out of band

**Q: Can Terraform safely recreate it automatically?** **A:** It generally proposes creation if the provider reports a known object absent and configuration still declares it, but safety depends on the resource.

- **Diagnose:** confirm deletion rather than wrong identity/permission; inspect data, generated IDs, dependents, and external consumers.
- **Decision:** restore data and recreate deliberately, or remove desired management if the object should stay absent.
- **Failure:** a new database or bucket does not contain the deleted data.
- **Trap:** recreation can alter endpoints, quotas, and dependent resources.
- **Validate:** data integrity, consumer connectivity, service health, and no unintended plan actions.

## 98. Refactor proposes destroy/create

**Q: A bucket moved into a child module. How do you preserve it?** **A:** Map the old full address to the new full address with a moved block or controlled state move.

- **Diagnose:** compare addresses and immutable properties; separate refactor from behavior change.
- **Decision:** keep the remote ID and resource arguments unchanged in the migration release.
- **Failure:** missing/incorrect mapping can recreate the wrong object.
- **Trap:** `moved` does not transfer between separate remote states.
- **Validate:** old-to-new upgrade plan has no unintended create/delete/replace; outputs and consumers remain compatible.

## 99. Mega-state is slow and contentious

**Q: How do you improve it without hiding drift?** **A:** Measure refresh calls, graph size, lock wait, runner queue, provider throttling, and ownership coupling.

- **Decision:** split by genuine lifecycle/permission/failure boundaries and remove unnecessary dependencies/lookups.
- **Path:** migrate ownership under backup, publish stable outputs, and model deployment order.
- **Failure:** too many micro-states can replace one bottleneck with many coupled pipelines.
- **Trap:** routine `-refresh=false` or `-target` can produce misleading incomplete plans.
- **Validate:** lower end-to-end plan/queue time with unchanged drift coverage and no migration replacements.

## 100. Backend write fails after cloud changes

**Q: CI failed, but resources exist. What is the recovery path?** **A:** Preserve the run and any local recovery snapshot, such as `errored.tfstate`, and freeze writers.

- **Diagnose:** compare remote operations, persisted backend history, and the recovery snapshot's lineage/serial/IDs.
- **Decision:** restore backend access and follow the supported recovery/push path under review.
- **Failure:** restarting from older backend state can duplicate or mismanage already-created objects.
- **Trap:** neither Git revert nor an older state snapshot reverses cloud operations.
- **Validate:** complete mappings, a clean reviewed plan, backend locking, and actual workload health.

## 101. Modules have a circular dependency

**Q: How do you break the cycle?** **A:** Identify the actual value/ownership edges and redesign one interface or lifecycle boundary.

- **Path:** a valid graph orders dependencies before consumers; a cycle has no valid order.
- **Diagnose:** use diagnostics/graph and inspect module outputs, data reads, and broad explicit dependencies.
- **Decision:** introduce a stable independent registry/identity, compose coupled resources, or stage bootstrap intentionally.
- **Trap:** Terraform reports a cycle, not an infinite execution loop; adding another `depends_on` does not fix it.
- **Validate:** the full plan builds a DAG and both initial deployment and updates work without routine targeting.

## 102. Existing CDKTF platform needs a future path

**Q: What do you recommend after CDKTF retirement?** **A:** Preserve the working pinned toolchain and fund migration; CDKTF has been unsupported since December 10, 2025.

- **Path:** language constructs synthesize Terraform configuration; Terraform still owns providers/state.
- **Decision:** export/synthesize where supported, retain initial addresses, then refactor to maintainable HCL/modules with migrations.
- **Failure:** construct-path changes or regenerated bindings can change identity/configuration.
- **Trap:** switching to Pulumi or AWS CDK changes the engine; exporting code does not transfer ownership.
- **Validate:** equivalent representative plans, preserved remote IDs, canary deployment, and one writer after cutover.

## 103. Azure team chooses Terraform or Bicep

**Q: How do you compare them for an Azure-only platform?** **A:** Compare ARM-native lifecycle/API integration against Terraform's explicit state and shared multi-provider operating model.

- **Path:** Bicep compiles to ARM JSON; Resource Manager deploys it. Terraform uses providers and its own state.
- **Decision:** Bicep fits native deployments without external Terraform state; Terraform fits existing shared modules/controls and non-ARM providers.
- **Failure:** incremental ARM deployment can preserve omitted whole resources but reset omitted properties on declared resources.
- **Trap:** Bicep `existing` is a reference, not Terraform import; no external state does not eliminate concurrency/security design.
- **Validate:** realistic what-if/plan, deletion/retention behavior, provider/API coverage, private execution, and migration ownership.

## 104. Pulumi platform preview differs from Terraform

**Q: What should an HCL-experienced team learn first?** **A:** Pulumi owns its own engine/checkpoint, URN identity, Output dependency semantics, and refresh workflow.

- **Path:** the language host registers desired resources; providers execute API operations.
- **Diagnose:** verify refresh settings, package/provider versions, Output callbacks, secret marking, and URN/parent changes.
- **Decision:** use components and aliases with deterministic inputs; secure checkpoint and encryption-key recovery.
- **Trap:** a Terraform-bridged provider does not mean Terraform Core/state; general-purpose syntax does not imply source-order deployment.
- **Validate:** repeatable previews, aliases preserving IDs, encrypted marked secrets, and real integration/restore tests.

## 105. Terraform and a native stack manage the same resource

**Q: Can Terraform manage it while CloudFormation or Bicep also updates it?** **A:** Not safely as independent owners of the same lifecycle/fields.

- **Path:** references can cross systems; management ownership should not.
- **Diagnose:** identify stack/resource IDs, Terraform addresses, declared fields, retention, and deletion policies.
- **Decision:** keep one owner or perform a frozen, reviewed release/adoption handoff.
- **Failure:** each system can revert the other's changes or delete the object during cleanup.
- **Validate:** the old owner no longer proposes updates/deletion and the new owner plans no unintended recreation.

## 106. A `check` warns on a security violation

**Q: Why did apply continue, and how do you enforce the invariant?** **A:** Failed `check` assertions warn; they are not blocking security gates.

- **Path:** variable validation/preconditions can block local invalid operations; central policy can block unsafe plans.
- **Diagnose:** identify assertion timing, unknown values, and the control actually used.
- **Decision:** put mandatory security requirements in the appropriate blocking policy/contract.
- **Trap:** a postcondition can fail after an operation completed; it does not roll back the write.
- **Validate:** a negative test fails the required pipeline gate before the unsafe action.

## 107. `for_each` keys are known after apply

**Q: How do you fix a map keyed by generated subnet IDs?** **A:** Use stable configuration keys and put generated IDs in the map values.

- **Path:** known keys establish instance addresses; unknown values can be resolved through dependencies.
- **Diagnose:** separate unknown keys from unknown ordinary arguments.
- **Decision:** model names such as `"app-a"` as identity; avoid routine two-pass `-target` workflows.
- **Trap:** converting unknown IDs to a set still leaves instance identity unknown.
- **Validate:** a fresh initial plan succeeds and later ID changes do not unexpectedly change the consumer keys.

## 108. Works in development, fails in production

**Q: What do you check first?** **A:** Confirm the target account/subscription/project, region, workspace/state key, variables, CLI/provider versions, and assumed role.

- **Diagnose:** read the exact failure and compare production permissions, quotas, topology, and policies.
- **Decision:** make the smallest reviewed fix, not repeated full applies.
- **Failure:** the apparent failure can be a partially successful operation in the wrong context.
- **Trap:** the same HCL does not imply the same execution environment.
- **Validate:** identity/target evidence, approved plan, correct remote inventory, and production service health.

## 109. Approved plan is old

**Q: Can you apply it because the Git commit is unchanged?** **A:** Not without checking its age, state history, remote changes, and current execution assumptions.

- **Path:** saved-plan apply executes approved planned actions without making a fresh plan.
- **Decision:** expire/re-plan when assumptions changed; renew approval for changed actions/values.
- **Failure:** console changes need not increment the Terraform state serial.
- **Trap:** Terraform's stale-state rejection is not a universal remote-drift guarantee.
- **Validate:** artifact checksum/provenance, current ownership/identity, appropriate new review, and post-change health.

## 110. S3 state writes work, unlock fails

**Q: Which permission is commonly missing?** **A:** Native locking needs delete access on the `.tflock` object in addition to read/write.

- **Diagnose:** distinguish state-object permissions, lock-object permissions, bucket listing, KMS access, and the actual held lock.
- **Decision:** repair narrow backend IAM rather than grant broad bucket deletion.
- **Failure:** a live writer can still hold the lock after another client's permission failure.
- **Trap:** backend access and AWS provider permissions are separate.
- **Validate:** controlled acquire/update/release and contention tests, plus a clean plan under the intended role.

## 111. Provider registry unavailable during deployment

**Q: What can continue, and what must wait?** **A:** A correctly pinned trusted cache/mirror may satisfy installation; missing approved artifacts must fail visibly.

- **Diagnose:** identify required binary/provider/module versions and cache completeness.
- **Decision:** use the rehearsed mirror path or wait; do not silently upgrade or bypass provenance.
- **Failure:** installation readiness does not prove backend, identity, or provider API access.
- **Trap:** cached state/API assumptions are not a safe substitute for current planning.
- **Validate:** installation without public egress and a normal trustworthy plan with the same selected dependencies.

## 112. Cluster and Kubernetes resources in one fresh apply

**Q: Why can planning fail before the cluster exists?** **A:** The Kubernetes provider may need a usable endpoint, credentials, or API schema during planning.

- **Diagnose:** inspect unknown provider settings, cluster readiness, network path, and CRD availability.
- **Decision:** separate platform bootstrap and workloads when their lifecycle/readiness boundaries justify it.
- **Failure:** a created endpoint may not yet be reachable or authorized; CRDs may be absent.
- **Trap:** `depends_on` cannot make an unknown provider endpoint available earlier.
- **Validate:** clean initial bootstrap followed by workload planning, API access, and real readiness without routine targeting.

## 113. Secret appears in state and artifacts

**Q: How do you respond?** **A:** Restrict access immediately, rotate/revoke the credential, and assess exposure in state history, logs, plans, backups, and replicas.

- **Decision:** redesign for runtime secret retrieval or supported ephemeral/write-only arguments.
- **Failure:** deleting one artifact or adding `sensitive` does not invalidate the leaked credential.
- **Trap:** secret-manager data reads can still persist the result; authorized runtimes can expose decrypted secrets.
- **Validate:** rotation across consumers, audit review, a controlled scan of new artifacts, and documented retention/cleanup.

## 114. An external policy adds Azure tags every day

**Q: How do you stop a tag drift war?** **A:** Compare actual tags, HCL, provider normalization, and the policy's field ownership.

- **Path:** one system should own each managed tag/key or an explicit shared contract must describe the merge.
- **Decision:** codify approved tags or narrowly delegate the externally owned keys.
- **Failure:** broad `ignore_changes = [tags]` can hide required-tag and security-related changes.
- **Trap:** Bicep incremental redeployment is not a property-level merge either.
- **Validate:** repeated plans converge while runtime policy still detects missing mandatory metadata.

## 115. Custom HTTP backend review

**Q: What must be correct beyond storing JSON?** **A:** The HTTP contract, authenticated lock ownership, atomic durable writes, version history, recovery, and explicit error behavior.

- **Path:** GET/POST/DELETE state; configured LOCK/UNLOCK; lock conflicts return 409/423 with holder information.
- **Failure:** acknowledge-before-durability or unsafe lock expiry can lose state; reject stale/unauthorized writes.
- **Decision:** prefer a supported backend when it meets requirements.
- **Trap:** Terraform does not supply a universal generic ETag/CAS protocol for your server.
- **Validate:** contention, stale writers, crash/retry, corruption, auth denial, outage, and restore against the pinned client's protocol.

## 116. Cross-state import fails after source release

**Q: How do you avoid resuming with no trustworthy owner?** **A:** Keep both writers frozen and preserve the remote object plus both snapshots.

- **Diagnose:** destination address, provider configuration, import ID/schema, and permissions.
- **Decision:** finish the import or restore the source mapping and configuration through the reviewed rollback path.
- **Failure:** a resumed source can recreate/reclaim while the destination is still adopting.
- **Trap:** a moved block cannot turn this into a cross-backend transaction.
- **Validate:** exactly one owner, both plans clean for intended changes, and consumer interfaces unchanged.

## 117. Intentional decommission

**Q: How do `destroy` and `apply -destroy` differ?** **A:** `terraform destroy` is a convenience form of destroy-mode apply; both perform destructive infrastructure operations.

- **Path:** inventory dependencies/retention, create a destroy-mode plan, review, then apply intentionally.
- **Decision:** use `plan -destroy -out=destroy.tfplan` when a separately reviewed artifact is needed.
- **Failure:** data and external consumers can outlive or be broken by deletion.
- **Trap:** the command name does not bypass lifecycle/cloud deletion protection or create a safe rollback.
- **Validate:** intended inventory removal, retained backups, consumer retirement, and ownership/audit closure.

## 118. Terraform or another automation tool

**Q: A team wants infrastructure, server setup, and application releases in one Terraform apply. What do you recommend?** **A:** Separate lifecycle ownership while retaining a coordinated delivery workflow.

- **Path:** Terraform provisions durable resources; Packer/cloud-init/Ansible/Puppet/Chef handle images/configuration; deployment tooling handles rollout.
- **Decision:** use Helm/Kustomize for appropriate Kubernetes packaging/rendering and a controller for fast reconciliation where needed.
- **Failure:** provisioner scripts mix infrastructure recovery with package/application side effects.
- **Trap:** Terragrunt reduces/orchestrates Terraform/OpenTofu configuration; it is not a replacement resource engine.
- **Validate:** each stage has an artifact, owner, health gate, and recovery path without co-owning fields.

## 119. Documented case: Wayfair's decentralized infrastructure

**Q: What can you learn from Wayfair's 2023 Terraform Enterprise presentation?** **A:** Wayfair described moving from a growing Terraform monorepo/custom pipeline toward smaller decoupled repositories and team workspaces, using Google Cloud project/folder modules and standardized provisioning.

- **Documented path:** provisioning modules set up Google Cloud boundaries and Terraform Enterprise workspaces; a Buildkite plugin translated workspace YAML; templates gave teams an integrated starting point.
- **Decision:** separate team ownership while retaining platform-provided modules/workflow controls.
- **Practice extension — failure:** a shared module update changes many team plans. Identify selected versions and affected callers, canary, and bound rollout.
- **Trade-off:** decentralized repositories reduce central coordination but require version catalogs, interfaces, and consistent guardrails.
- **Prove:** measure team onboarding, review/queue delay, upgrade adoption, and change failure. These are proposed evaluation measures, not claimed Wayfair results.

## 120. Documented case: Toyota's TORO and account vending

**Q: What is the useful architecture lesson from Toyota's public TORO/AFT case?** **A:** Toyota used HCP Terraform and AWS Account Factory for Terraform in an internal platform, with GitOps account customization and shared secure modules through a private registry.

- **Documented path:** a versioned account request drives account provisioning/customization through the platform rather than a series of manual infrastructure tasks.
- **Decision:** standardize the account baseline and let product teams consume approved capabilities.
- **Practice extension — failure:** an account exists but customization fails. Check request/account identity, phase status, permissions, and completed baseline controls before a bounded retry.
- **Trade-off:** account vending is a multi-step cloud workflow, not an atomic transaction; incomplete accounts need an owner and recovery policy.
- **Prove:** validate account identity, baseline policy/logging/access, downstream workspace readiness, and idempotent recovery. Do not quote unverified savings or invent an incident at Toyota.

## 121. Documented case: Helvetia's multi-cloud landing zones

**Q: What makes Helvetia's public landing-zone design useful for a staff interview?** **A:** Its account-factory workspace created AWS accounts or Azure subscriptions and downstream HCP Terraform workspaces; per-account configuration used YAML to deploy landing-zone assets.

- **Documented path:** factory → account/subscription and placement → downstream workspace → account-specific network/baseline assets.
- **Documented constraint:** broad updates could trigger many simultaneous runs and create queue pressure.
- **Practice extension — failure:** a baseline change queues the estate during an incident. Bound concurrency, reserve emergency capacity, and roll out compatible cohorts.
- **Trade-off:** centralized standardization improves consistency but creates shared-module and run-queue dependencies.
- **Prove:** validate placement, network/policy baseline, queue-age SLO, compatibility, and tenant fairness. Proposed controls are interview reasoning, not claims that Helvetia implemented them.

## 122. Documented case: Duke Energy's plan-time governance

**Q: Why did Duke Energy add Terraform Enterprise/Sentinel and hardened modules?** **A:** Its public account described limitations in a prior static tool's evaluation of Terraform inputs/locals, leading to plan-time policy and standardized/no-code modules; Vault supported moving away from long-lived credentials.

- **Documented path:** approved module inputs → Terraform plan → Sentinel evaluation → approved infrastructure deployment.
- **Decision:** place governance where resolved plan evidence is available while lowering consumer complexity.
- **Practice extension — failure:** a property's value is unknown at plan time. Handle that uncertainty explicitly and retain cloud runtime controls. A sensitive marker alone does not mean the value is unknown.
- **Trade-off:** stronger central policy can increase false positives and exceptions; modules and usable diagnostics reduce friction.
- **Prove:** negative policy tests, scoped exception expiry, short-lived identity, and runtime compliance. Future ambitions mentioned in a case are not completed features.

## 123. Practice case: Terraform platform capacity

**Q: Twelve independent plans arrive per minute and average two minutes. How many slots are a reasonable starting point at 75% utilization?** **A:** Average occupied slots are `12 × 2 = 24`; the initial estimate is `24 / 0.75 = 32`.

- **Path:** affected-stack queue → tenant/account-aware admission → per-state serialization → execution → policy/review.
- **Diagnose:** separate queue time, execution time, lock wait, API throttling, and approval delay.
- **Decision:** use 32 as an initial capacity estimate, then measure burst/P95 queue delay and mixed apply/drift workload.
- **Failure/trade-off:** more runners cannot accelerate one hot state or exceed API quota; priority without fairness can starve teams.
- **Prove:** load-test representative arrival bursts and failures, verify queue-age targets and unchanged change/drift safety. These are synthetic assumptions, not a company benchmark.

## 124. Introducing a Terraform standard

**Q: How would you explain a standard you introduced?** **A:** Use real experience: establish the fragmented baseline and business risk, involve representative teams, define a minimal paved road, pilot, measure, and expand.

- Explain the rejected alternative and legitimate exception path.
- Show adoption, lead time, incidents/compliance, and continuing ownership.
- Do not turn a public case study into a claim that you personally delivered it.

## 125. Infrastructure change incident

**Q: What makes a strong behavioral incident answer?** **A:** State impact/timeline, identify the missing invariant rather than blaming a person, then explain containment, reconciliation, prevention, and validation.

- Include what was known versus uncertain at each decision.
- Explain data/state recovery and the safest rejected alternative.
- Use defensible recovery/recurrence metrics from your actual experience.

## 126. Security versus delivery disagreement

**Q: How do you show staff-level influence?** **A:** Clarify shared risk and decision rights, separate non-negotiable invariants from implementation choices, and pilot a lower-friction control.

- Use evidence, not authority or preference.
- Measure false positives, lead time, and actual violations.
- Document exception/appeal ownership and how the decision remained sustainable.

## 127. An abstraction you chose not to build

**Q: How do you defend intentional duplication?** **A:** Explain demonstrated consumers, hidden variation, and maintenance/migration cost; compare a universal module with focused composition or temporary duplication.

- Name the coupling you avoided.
- State the evidence that would justify revisiting the choice.
- Show a real delivery/operating outcome rather than claiming all abstraction is bad.

## 128. Ending unsafe local production applies

**Q: How do you change behavior without blocking legitimate delivery?** **A:** Inventory current paths, provide CI/OIDC/backend paved roads first, and progressively restrict normal local-write credentials.

- Preserve a time-bound audited emergency path and reconcile exceptions.
- Train teams and automate onboarding rather than simply banning commands.
- Measure local-write decline, delivery time, bypasses, and incidents.

## 129. Mandatory versus team-owned controls

**Q: Which decisions should the platform centralize?** **A:** Centralize cross-tenant security, state recovery, identity, audit, and policy invariants; delegate domain topology and service outcomes inside those boundaries.

- Define risk classification, decision rights, and exceptions.
- Provide transparent platform SLOs and feedback.
- Show how teams retain autonomy without making every apply a central ticket.

## 130. Coordinating a broad deprecation

**Q: How do you get many teams to finish a migration?** **A:** Build a consumer/owner inventory, publish the timeline and tested path, automate migration PRs, and canary cohorts.

- Fund blockers and escalate before the deadline.
- Track actual adoption and removal of the old path.
- Explain compatibility/rollback and measurable operational improvement using real evidence.

## 131. Reducing infrastructure delivery toil

**Q: How do you prove an automation effort helped?** **A:** Baseline queue delay, failed plans, review rework, onboarding, support load, and developer feedback; address the dominant constraint.

- Compare cohorts before/after without removing critical checks.
- Track defect/security rates and bypasses.
- Assign continuing ownership and SLOs so the improvement survives the initial project.

## 132. Repeated policy exceptions

**Q: What do recurring exceptions tell you?** **A:** They may indicate legitimate missing capability, noisy policy, poor delivery ergonomics, or unsafe behavior.

- Diagnose with usage/incident evidence before tightening every rule.
- Fix the module/platform/policy where appropriate; retain scoped expiring exceptions.
- Escalate unmanaged risk to the named decision owner and measure recurrence.

## 133. Reversing an architectural decision

**Q: How do you explain changing your mind?** **A:** State the original reasonable assumptions, the evidence that invalidated them, the alternatives, and the migration risk.

- Use staged change and a tested rollback/forward-fix path.
- Report measurable results and remaining trade-offs.
- Describe the reusable lesson without hindsight blame or invented certainty.

## Common Commands and Safe Use

| Purpose | Command / caution |
|---|---|
| Version/help | `terraform version`, `terraform -help` |
| Local autocomplete | `terraform -install-autocomplete`; local convenience only |
| Initialize | `terraform init`; configures backend and installs dependencies |
| Upgrade dependencies | `terraform init -upgrade`; changes selections within constraints |
| Initialize without backend | `terraform init -backend=false`; useful for isolated validation, not proof of backend access |
| Migrate state | `terraform init -migrate-state`; freeze/back up writers first |
| Reconfigure backend | `terraform init -reconfigure`; does not migrate old state |
| Format/check recursively | `terraform fmt -check -recursive` |
| Validate | `terraform validate`; requires installed schemas/modules |
| Download modules only | `terraform get`; narrower than `init` |
| Inspect provider requirements | `terraform providers` |
| Inspect provider schemas | `terraform providers schema -json`; schema, not live health |
| Prepare provider checksums | `terraform providers lock`; review selected versions/platforms |
| Console | `terraform console`; inspect expressions without applying |
| Plan | `terraform plan -input=false -out=tfplan` |
| Explicit input file | `terraform plan -var-file=prod.tfvars -out=tfplan` |
| Detailed exit codes | `terraform plan -detailed-exitcode`; 0 no change, 1 error, 2 changes |
| Inspect saved plan | `terraform show tfplan`; restrict sensitive artifact access |
| Machine-readable plan | `terraform show -json tfplan`; can expose sensitive values |
| Apply reviewed plan | `terraform apply tfplan`; no new interactive approval or re-plan |
| Refresh-only preview | `terraform plan -refresh-only -out=refresh.tfplan` |
| Record reviewed refresh | `terraform apply refresh.tfplan`; no remote resource changes |
| Explicit replacement | `terraform plan -replace=ADDRESS -out=tfplan` |
| Destroy preview | `terraform plan -destroy -out=destroy.tfplan` |
| Teardown | `terraform destroy` or `terraform apply -destroy`; destructive |
| Legacy taint/untaint | `terraform taint ADDRESS`, `terraform untaint ADDRESS`; prefer reviewed replacement |
| Legacy refresh | `terraform refresh`; prefer separately reviewed refresh-only flow |
| State list/show | `terraform state list`, `terraform state show ADDRESS` |
| Address move | `terraform state mv OLD NEW`; use correct quoting and backup |
| Release management | `terraform state rm ADDRESS`; does not delete remote object |
| State export/push | `terraform state pull`, `terraform state push SNAPSHOT`; sensitive / break-glass write |
| Provider namespace migration | `terraform state replace-provider OLD NEW`; review compatibility |
| CLI import | `terraform import ADDRESS REMOTE_ID`; provider-specific ID, direct state update |
| Outputs | `terraform output`, `terraform output NAME`; explicit/raw/JSON modes can reveal secrets |
| Graph | `terraform graph`; DOT graph, not runtime topology |
| Workspace operations | `terraform workspace list/new/select/show/delete`; verify target and deletion risk |
| Hosted CLI authentication | `terraform login`, `terraform logout`; protect stored token and use CI-appropriate identity |
| Native tests | `terraform test`; real apply tests require budget and cleanup |
| Wait for state lock | `terraform plan -lock-timeout=5m`; do not routinely disable locking |
| Bound graph concurrency | `terraform plan -parallelism=5`; not an API-rate guarantee |
| Exceptional targeting | `terraform plan -target=ADDRESS`; follow repair with a full plan |

Use backend-supported `terraform force-unlock LOCK_ID` only after verifying the old writer cannot continue. Never add blind force-unlock or unrestricted `-auto-approve` to a production recovery loop.

## Rapid Definitions

| Concept | Interview-ready definition |
|---|---|
| Provider | Plugin modeling resource/data operations against an external API |
| Provisioner | Imperative side effect outside a complete provider-managed lifecycle |
| State | Address/remote-identity mapping and operational metadata |
| Backend | State storage and related behavior such as supported locking |
| Root module | CLI/automation entry point and deployment/state unit |
| Child module | Reusable configuration instantiated inside the caller's state |
| Drift | Divergence among desired configuration, state, and remote objects |
| Refresh | Read known remote objects into Terraform's working state view |
| Import | Associate an existing remote object with a Terraform address |
| Moved block | Declarative address migration within state history |
| Removed block | Reviewed release/deletion of managed ownership |
| Taint / replacement | Mark/request recreation; not automatic general failure recovery |
| Data source | Provider read; does not establish management ownership |
| CLI workspace | Named state instance for one root configuration |
| Lock file | Provider selections/checksums, not the backend's writer lock |
| Policy as code | Automated constraints over declarations, plans, and change context |
| Invariant | Safety rule that must always hold |
| Blast radius | Resources, teams and users affected by a failed change |
| Paved road | Supported self-service path with built-in guardrails |
| Cohort | Small rollout group used before wider promotion |
| URN | Pulumi's logical resource identity, distinct from its cloud ID |
| RPO / RTO | Acceptable recovery-point loss / time to restore the required capability |

## Rapid Trade-Offs

| Choice | Main trade-off |
|---|---|
| One large state / many states | Direct graph coordination versus ownership, permission and blast-radius isolation |
| Saved plan / re-plan | Reviewed artifact integrity versus freshness and renewed approval |
| Central / team runners | Consistency/economy versus isolation/autonomy and operating burden |
| Strict / flexible modules | Approved safe capability versus legitimate consumer variation |
| Preventive / detective policy | Early blocking versus runtime truth and broader coverage |
| CLI CI / managed platform | Control/portability versus reduced control-plane operations |
| Remote-state outputs / registry/API | Convenience versus state-access coupling and contract lifecycle |
| Create-before-destroy / staged migration | Simple ordering versus explicit traffic/data/compatibility control |
| Terraform / continuous reconciler | Reviewable change-driven runs versus frequent convergence |
| Auto-apply / human review | Speed versus judgment, criticality, and recovery risk |
| HCL / general-purpose language | Constrained reviewable intent versus language-native composition and dependency complexity |

## Staff Sound Bites

- "Configuration, state, and remote infrastructure are three different truths."
- "A plan is a proposed migration, not a permanent guarantee that apply is safe."
- "State boundaries define permissions, ownership, lock contention, and blast radius."
- "A state lock serializes writers; it does not provide cloud transactions."
- "Resource addresses are persistent identities, so refactors need migrations."
- "Import establishes ownership; a clean plan checks modeled configuration, not service health."
- "GitOps requires reconciliation, not only PR-driven apply."
- "Short-lived CI identity reduces credential lifetime, not all execution risk."
- "Policy must handle unknowns before approval fatigue becomes the control."
- "Two controllers need explicit ownership, not a drift war."
- "Language describes intent; the engine determines state and failure semantics."

## Answer Quality Checklist

- Scope, scale, owner, criticality, and user/data impact are explicit.
- State, identity, and execution boundaries are named separately.
- One normal path, one invariant, and one rejected alternative are clear.
- Diagnosis uses evidence and distinguishes unknown outcomes from failure.
- Concurrency, partial progress, drift, security, and supply chain are addressed.
- Migration, compatibility, and rollback/forward recovery are realistic.
- Validation checks actual actions, data, connectivity, and service health where relevant.
- Metrics, incident ownership, adoption, and expiring exceptions close the loop.
