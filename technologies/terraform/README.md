# Terraform — Staff Interview Guide

## Start Here

- **Core interview:** [Fundamentals and HCL](./Terraform-Fundamentals-and-HCL.md) → [State and Backends](./Terraform-State-Backends-and-Drift.md)
- **System design:** [Modules and Repository Design](./Terraform-Modules-and-Repository-Design.md) → [GitOps, Security and Scale](./Terraform-GitOps-Security-and-Scale.md)
- **Advanced/platform:** [Platform and Ecosystem](./Terraform-Advanced-Platform-and-Ecosystem.md)
- **Mock interview, scenarios and rapid revision:** [Interview Questions and Scenarios](./Terraform-Interview-Questions-and-Scenarios.md)
- **Source audit:** [Source Coverage](./Source-Coverage.md)

### Recommended sequence

1. Read this mental model and invariants.
2. Study fundamentals, then state/backends.
3. Practice modules and GitOps as system-design topics.
4. Review advanced platform trade-offs.
5. Practice the flat question bank: explain the normal path, failure, decision, and validation aloud.

## Mental Model

```text
HCL desired state + provider schemas
→ dependency graph
→ read state and refresh known remote objects
→ plan proposed actions
→ policy/review gate
→ apply through provider APIs
→ persist new state
→ drift detection and reconciliation
```

Terraform has three distinct truths:

- **Configuration:** declared desired state.
- **State:** Terraform's mapping and last recorded attributes.
- **Remote objects:** infrastructure currently reported by provider APIs.

A plan reconciles these views; state alone is not the desired configuration or the live infrastructure.

## Staff Answer Framework

```text
scope and ownership → state/blast-radius boundary
→ identity and backend → plan/apply workflow
→ policy and approvals → failure/recovery
→ drift, observability, and operating model
```

State assumptions, identify destructive/replacement risk, preserve a rollback/recovery path, and explain how concurrent or out-of-band changes are controlled.

### Plain-language terms

- **Invariant:** a rule that must always hold, such as one live writer per state.
- **Blast radius:** the resources, teams, and users a failed change can affect.
- **Reconciliation:** bring intended configuration and actual infrastructure back into agreement.
- **Paved road:** a supported self-service workflow that makes the safe path easy.
- **Cohort:** a small group of stacks upgraded together before wider rollout.

## Core Invariants

- One independently operated stack has one explicit state and ownership boundary.
- Only one writer changes a state at a time.
- Production applies use reviewed code, controlled identity, and the reviewed/safely regenerated plan.
- State is encrypted, versioned, access-controlled, audited, and recoverable.
- Resource address changes are migrations, not cosmetic refactors.
- Drift has an explicit owner and remediation policy.
- Secrets marked `sensitive` are hidden from normal output, not removed from state.

## Version and Tool Traps

- Terraform, OpenTofu, Pulumi, AWS CDK, Bicep, Crossplane, and wrappers have different state, identity, and reconciliation models.
- CDK for Terraform is retired and unsupported since December 10, 2025; AWS CDK is a separate CloudFormation-based tool.
- Modern S3 locking is opt-in; legacy DynamoDB locking is deprecated.
- Failed `check` assertions warn; mandatory security needs blocking controls.
- Removing a resource block also removes its `prevent_destroy` rule.
- A sensitive value can remain in state and machine-readable artifacts.
- A clean plan does not prove application health, safe data migration, or the absence of unmanaged resources.

The question bank includes documented Wayfair, Toyota, Helvetia, and Duke Energy cases. Their reported architecture is separated from hypothetical interview extensions; no invented incident or personal-experience claim is presented as fact.
