# Terraform GitOps, Security and Organizational Scale

## 1. First Response

> "For production Terraform, Git is the reviewed intent and CI is the only normal writer. Pull requests produce plans under read-oriented identity; policy and owners review risk; protected merge applies a saved or safely regenerated plan with short-lived credentials. State, credentials, stacks, and approvals are separated by blast radius, and scheduled drift detection closes the reconciliation loop."

## 2. GitOps Flow

```text
PR → affected-stack discovery → fmt/validate/lint/security
→ plan → policy/cost/destructive-change analysis
→ CODEOWNERS and risk approval
→ protected merge
→ apply saved plan or controlled re-plan
→ verify, audit, notify
→ scheduled drift detection
```

GitOps is incomplete without reconciliation: out-of-band changes must be detected and dispositioned.

## 3. Plan/Apply Integrity

The applied actions must correspond to reviewed code and assumptions.

Options:

- Apply a saved plan artifact produced for the exact commit/environment.
- Re-plan after merge with the same locked dependencies and explicit inputs; renew approval for changed actions or policy-relevant values.

Protect plan artifacts because they can contain sensitive values. Record commit, provider lockfile, module versions, target state, identity, approvals, and plan checksum.

A saved plan is not re-planned at apply. Terraform rejects some stale-state situations, but a remote console change need not update Terraform's state serial. Enforce a plan-age policy, serialize runs, and re-plan when remote assumptions may have changed. Reapproval must cover action/value changes, not only a similar action count.

### Applying on a different runner

- A saved plan can depend on the initialized working directory, local files, and absolute paths. Preserve the required working directory, including `.terraform`, and restore it at the same path where needed.
- Keep the Terraform version, operating system/CPU architecture, and provider binaries identical between plan and apply.
- Treat the working-directory archive and plan as sensitive, short-lived artifacts. This is a per-run transfer, not a shared `.terraform` cache between stacks.
- Plan and apply may use different short-lived roles, but verify that both select the same account, region, provider aliases, and backend. Terraform cannot prove that two different credential sets target the same cloud objects.
- A PR plan may no longer correspond to the final merge result. If the merge commit or relevant inputs differ, generate a new plan and approve its actions. Do not equate approval of source code with approval of a different plan.

## 4. Identity and Permissions

- Prefer CI workload identity/OIDC and short-lived cloud credentials.
- Separate plan/read identity from apply/write identity.
- Scope apply roles per stack/account/domain.
- Bind production write access to protected branches/environments and approval.
- Use session tags/claims for repo, workflow, commit, actor, and environment.
- Keep break-glass time-bound, audited, and followed by reconciliation.

A central runner simplifies policy; per-repository roles strengthen isolation. A common compromise is shared controlled runners with stack-specific assumed roles.

Read-oriented does not mean harmless: state can contain secrets and provider reads can expose sensitive cloud data. A plan executes provider plugins and can invoke external data programs. Do not give untrusted PR code privileged state access simply because it runs `plan` rather than `apply`.

Separate runner trust, backend identity, and workload-provider identity. The backend bucket may live in a security account while the provider operates in a workload account.

Read-only **workload** permissions do not necessarily mean read-only **backend** permissions. For example, an S3 plan that takes a lock needs the configured lock-object permissions. Scope those separately from state-object and workload permissions; do not disable locking just to make a plan role read-only.

## 5. Policy and Security Gates

Layer controls:

- Formatting, validation, linting.
- IaC security and secret scanning.
- Policy as code for encryption, public access, regions, tags, approved services, and destructive actions.
- Cost-diff thresholds.
- Provider/module source and version policy.
- Risk-based approval for delete, replace, IAM, network, and data-store changes.

Preventive policy does not replace cloud detective controls or runtime configuration/security monitoring.

Plan JSON includes action lists and unknown/sensitive markers. Policies must handle missing/unknown values explicitly. For a critical requirement such as public-access denial, "unknown" is not proof of compliance. Never publish raw `terraform show -json` output to an unrestricted PR comment.

### Policy exceptions

An exception must identify scope, owner, rationale, compensating control, approver, expiry, and review evidence. Encode it narrowly and visibly; alert before expiry. Permanent broad exemptions become an ungoverned second policy system.

## 6. State Security

- Separate backend from managed workload where practical.
- Encrypt with restricted keys; enforce TLS.
- Enable versioning/backup and audit data access.
- Restrict state read as strongly as write—state may contain secrets.
- Deny public access and unmanaged deletion.
- Grant lock-object/table permissions required by the chosen backend.
- Test restoration and document RPO/RTO.

## 7. Scaling Across Teams and Repositories

Platform team provides:

- Standard workflow and reusable CI actions.
- Backend/bootstrap pattern.
- OIDC/role vending and policy library.
- Module registry/golden modules.
- Drift, cost, audit, and inventory views.
- Upgrade/deprecation playbooks.

Domain teams own stack intent, service SLOs, reviews, and outcomes. Use CODEOWNERS and a stack catalog mapping repository, state, owner, account, criticality, and dependencies.

Avoid planning every stack on every commit; compute affected roots conservatively and support explicit full-plan fallback.

## 8. Concurrency and Deployment Ordering

Backend locks serialize one state but not changes across states. For dependent stacks:

- Encode an explicit deployment DAG in orchestration.
- Keep interfaces backward compatible during staged rollout.
- Avoid globally serialized pipelines.
- Prevent two pipelines targeting the same state through deterministic stack identity.
- Bound provider/API concurrency to avoid throttling.

## 9. Drift Operating Model

Define:

- Detection frequency by criticality.
- Owner and response SLO.
- Severity rules for delete/replace/security drift.
- Expected-drift allowlist with expiration.
- Code-wins vs reality-wins decision authority.
- Evidence and audit retention.

If another controller owns an attribute, codify that ownership instead of repeatedly fighting drift with `ignore_changes`.

## 10. Supply Chain and Upgrade Management

- Pin and review provider/module sources and checksums.
- Commit lockfiles and use trusted registries/mirrors where required.
- Scan modules and generated plans.
- Test Terraform/provider/module upgrades on representative stacks.
- Roll out by cohort and retain old runner images/version pins for rollback.
- Track unsupported versions and emergency security upgrades.

## 11. Capacity and Throughput

Plan/apply throughput is constrained by runner slots, provider/API quotas, state locks, graph width, refresh volume, and approval queue—not repository count alone.

- Serialize by state key; parallelize independent stacks.
- Bound Terraform/provider parallelism when APIs throttle or dependencies are fragile.
- Prioritize emergency/critical stacks without starving routine changes.
- Track queue age and lock wait; adding runners cannot fix a hot state or provider quota.
- Cache plugins/modules safely, not state or live API assumptions.
- Stagger scheduled drift plans to avoid organization-wide API bursts.

Use measured P95 plan/apply duration and arrival rate to size runner concurrency, with failure/maintenance headroom. Split a stack only when the operational boundary improves more than the added coordination cost.

### Worked capacity estimate

Practice assumptions: 12 independent plans arrive per minute, average execution is 2 minutes, and the target runner utilization is at most 75%.

```text
average occupied slots = arrival rate × average service time
                       = 12/minute × 2 minutes = 24
initial slot estimate  = 24 / 0.75 = 32
```

This is a sizing example, not a promised throughput. Use average service time for average occupancy; validate burst/P95 queue delay with real measurements. Thirty-two runners still cannot run thirty-two writers for one state or bypass an account API limit. Include apply, drift-scan, policy, and incident workload in the capacity model.

## 12. Platform Product Scorecard

Measure the Terraform platform as an internal product:

- Time from PR to trustworthy plan and approved apply.
- Change failure, rollback, drift recurrence, and recovery time.
- Policy exception count/age and false-positive burden.
- Stack onboarding and module-upgrade lead time.
- Percentage using short-lived identity, protected apply, and recoverable state.
- Developer wait time/satisfaction and platform support load.

Fast applies with frequent unsafe bypasses are not success; strict controls that teams route around are not success either.

## 13. Disaster-Recovery Exercises

Periodically restore a state version into an isolated recovery path, verify lineage/serial and access, run a non-destructive plan, and rehearse lock/break-glass procedures. Also test loss of CI runner, identity provider, registry/mirror, backend region, and critical module/provider version.

Define which stacks can wait, which have manual recovery, and the RPO/RTO for state and deployment capability. Preserve last-known-good runner images and dependency artifacts where outage requirements justify it.

## 14. Observability and SLOs

Track:

- Plan/apply success, duration, queue age, and lock wait.
- Destructive/replacement action counts.
- Drift count, age, severity, and recurrence.
- Policy/security/cost denials.
- Provider throttling/errors.
- State recovery and break-glass events.
- Change failure/rollback rate and time to remediate.

Redact secrets and store enough provenance to reconstruct who changed what, from which commit, using which plan and identity.

## 15. Staff Design Scenario

**Design Terraform GitOps for 50 repositories and 10 teams.**

1. Catalog independently deployable stacks and owners.
2. One state/least-privilege role per stack or coherent blast-radius boundary.
3. Shared CI templates with affected-stack planning and concurrency key per state.
4. OIDC → stack-specific plan/apply roles; no long-lived keys.
5. Store versioned encrypted state with locking and tested recovery.
6. PR plan plus policy/security/cost gates; risk-based CODEOWNERS approval.
7. Apply reviewed artifact or controlled re-plan from protected merge.
8. Central audit/inventory/drift dashboards; domain teams own remediation.
9. Canary shared module/provider upgrades by stack cohort.
10. Break-glass workflow with expiry, audit, and mandatory reconciliation.

Trade-off: central standards reduce inconsistency but can bottleneck teams; provide self-service paved roads and delegated ownership rather than ticket-based applies.

## 16. Interview Questions

**Why separate plan and apply roles?**
PRs need broad read to calculate plans but should not write production. Apply is restricted to approved protected workflows.

**How do you prevent plan/apply mismatch?**
Tie plan to commit, state, versions, and environment; apply saved artifact or re-plan under strict equivalence/risk checks.

**How do you handle emergency console changes?**
Use audited break-glass, then immediately reconcile through code/state and add prevention or an explicit ownership exception.

**Central runner or runner per repository?**
Central runners simplify controls; repository-specific identities reduce blast radius. Use shared runner infrastructure with per-stack assumed roles when possible.

**How do you govern policy exceptions without blocking teams?**
Use narrowly scoped, expiring exceptions with owners and compensating controls; measure approval latency and false positives; fix recurring exceptions in the policy or paved road.

**Would you auto-apply low-risk changes?**
Only with explicit risk classification, deterministic policy, bounded scope, strong rollback/recovery, and audit. Tags may be low risk; IAM, network, data, delete, and replace actions require stronger review.

**How do you avoid a central platform bottleneck?**
Provide self-service stack onboarding, reusable workflows/modules, delegated CODEOWNERS, transparent SLOs, and risk-based—not universal—central approval.

**How do you handle provider API throttling across hundreds of stacks?**
Global/account-aware concurrency limits, jittered scheduling, priority queues, bounded retries, observability by API/account, and stack decomposition only where it reduces contention.

## 17. Sound Bites

- "GitOps is review plus automated apply plus reconciliation—not Git storage alone."
- "The plan is a security-sensitive change artifact."
- "State locking is per state; orchestration across states is still your responsibility."
- "Centralize guardrails, delegate infrastructure ownership."

## 18. Secure Pipeline Boundaries

| Stage | Permitted behavior | Failure response |
|---|---|---|
| Untrusted contribution | Formatting, static checks, isolated tests without privileged secrets/state | Report failure; require trusted review before privileged planning |
| Trusted PR plan | Approved sources, constrained identity/network, restricted plan artifact | Fail visibly; do not turn provider/backend errors into a successful empty plan |
| Policy/review | Evaluate actions, unknowns, security, cost, and recovery | Deny critical violations; record scoped expiring exceptions |
| Protected apply | Exact approved artifact or newly approved re-plan; one writer per state | Preserve partial-progress evidence; stop competing runs |
| Verification | Full plan where appropriate, outputs, real service health, audit | Stop promotion and reconcile; do not claim success from exit status alone |
| Drift scan | Staggered read-oriented planning with restricted summaries | Route findings to owners; distinguish scan failure from "no drift" |

Do not cache `.terraform` backend metadata or state across unrelated stacks. Provider caches must be keyed and verified by source/version/checksum and isolated from untrusted writes.

### Reading a plan for policy

`terraform show -json tfplan` exposes structured changes, but the JSON can include secrets in cleartext. Inspect it only inside a protected environment.

| Field | Interview meaning |
|---|---|
| `resource_changes[].address` | Address of the instance; `previous_address` can identify a move |
| `change.actions` | Ordered operations, such as `["update"]` or `["delete", "create"]` |
| `change.before` / `change.after` | Values before and after the planned operation; `after` can be incomplete |
| `change.after_unknown` | Marks values not yet known; missing or null in `after` alone is not proof of a safe value |
| `change.before_sensitive` / `change.after_sensitive` | Masks that identify marked sensitive values; raw values still need protection |
| `change.importing` | Import information when an existing object is being adopted |
| `resource_drift` | Detected changes outside Terraform, separate from proposed resource actions |
| `output_changes` | Changes to root outputs, including possible downstream contract effects |

For managed resources, `["delete", "create"]` is destroy-before-create and `["create", "delete"]` is create-before-destroy. A rule that blocks only `actions == ["delete"]` misses both replacements. Conversely, do not treat a data-source `["read"]` as a destructive resource change.

Policy should check `mode`, resource type, action ordering, relevant attributes and unknown masks, not just totals. Handle imports, moved addresses, and resource/output changes deliberately. Fail safely on malformed plans, unsupported JSON major versions, unexpected actions, and unknown values required for a critical decision; accept documented backward-compatible minor additions. `action_reason` is a diagnostic hint, not a stable allowlist.

## 19. Risk and Rollback

Classify the effect, not just the number of resources:

- One database replacement can require a data migration; many creates in an empty sandbox may be routine.
- IAM changes can expand privilege even when Terraform shows an in-place update.
- Security-group or routing changes can cause outages without replacing anything.
- A secret rotation can break consumers even if every resource update succeeds.
- A provider upgrade can change schema and persisted state, making a binary downgrade unsafe.

Define the recovery mechanism before approval: configuration revert, traffic rollback, backup restore, resource import, state repair, or forward fix. These are different operations, and none is a universal Terraform rollback.

## 20. Fair Scheduling and Affected-Stack Discovery

```text
changed file/module
→ explicit root consumers
→ transitive interface consumers when affected
→ account/provider-aware queue
→ per-state serialization
→ risk-based execution and validation
```

Pin remote modules: editing a module repository does not change a consumer until its selected version changes. Local modules require direct caller tracking. When discovery is uncertain, run a conservative wider plan and make that fallback visible.

Use tenant fairness, queue aging, and reserved incident capacity. Prioritize a queued emergency change rather than terminating a live state-writing apply. Bound concurrency globally and per account/region/provider.

## 21. Hard Gotchas and Quick Reference

| Gotcha | Why it matters |
|---|---|
| "Plan cannot change anything" | Provider/external code can have side effects and can read privileged data |
| Same Git SHA, different plan | Variables, state, data, credentials, providers, or remote APIs changed |
| Same action count, different risk | Values, identities, or stateful resources may differ |
| Runner scaling fixes everything | Hot state locks and API quotas remain bottlenecks |
| All drift scans exit successfully | Exit code `2` with detailed exit codes means changes; `1` means scan failure |
| CI failure implies no deployment | Some API operations may already have completed |
| Restore test against production with write credentials | The test itself can become a competing writer |
| Shared runner means shared role | Execution infrastructure and stack authorization are separate boundaries |

**Q: What proves a good platform?** **A:** Trustworthy-plan lead time, change failure, drift recurrence, recovery time, policy false positives, onboarding/upgrade completion, and fewer unsafe bypasses. Segment results by criticality; do not optimize speed by removing safety controls.
