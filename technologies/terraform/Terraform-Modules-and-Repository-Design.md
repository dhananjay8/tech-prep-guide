# Terraform Modules and Repository Design

## 1. First Response

> "I design Terraform around independently owned root modules and small versioned child modules. A root module is a deployment and state boundary; a child module is a reusable contract. I optimize for clear plans, stable addresses, least privilege, and safe evolution—not maximum abstraction."

## 2. Root vs Child Modules

- **Root module:** invoked by CLI/automation; owns backend, state, provider wiring, and deployment lifecycle.
- **Child module:** reusable resource composition with explicit inputs, outputs, constraints, and documentation.

Do not put backend configuration inside reusable child modules. Keep environment/account assumptions at the root.

## 3. Module Contract

A production module should define:

- Narrow typed inputs with validation.
- Stable minimal outputs.
- Required provider and Terraform constraints.
- Security/reliability defaults.
- Optional features without deeply nested conditionals.
- Examples and upgrade/migration notes.
- Automated format, validate, lint, security, and behavior tests.
- Ownership and version/deprecation policy.

Avoid exposing every provider argument. A module should encode an approved capability, not merely rename the provider schema.

## 4. Abstraction Judgment

Create a module when there is a repeated policy-bearing pattern, coherent lifecycle, or ownership boundary. Avoid modules that:

- Wrap one resource with no added invariant.
- Support every hypothetical option.
- Hide resource identities and plan impact.
- Couple unrelated resources with different lifecycles.
- Require consumers to understand internal implementation to use safely.

Prefer composition of focused modules over one universal platform module.

## 5. Repository Patterns

### Monorepo by stack

```text
modules/
  network/
  database/
live/
  dev/network/
  prod/network/
  prod/apps/
```

Benefits: shared tooling and atomic cross-folder review. Risks: broad CI, ownership contention, accidental blast radius.

### Repositories by platform domain

Network, data, and application infrastructure evolve independently. Benefits: ownership and permissions. Risks: cross-repo coordination and version management.

Choose based on ownership and deployment boundaries; no layout is universally correct.

## 6. Environments and Workspaces

Prefer distinct roots/backends/credentials for environments requiring different access, lifecycle, or blast radius. CLI workspaces provide separate state for the same configuration; they do not inherently provide strong account/credential/code isolation.

Use workspaces when instances are intentionally homogeneous and automation prevents accidental workspace selection. Avoid using them as the only production isolation mechanism.

## 7. State and Stack Decomposition

Split stacks by:

- Team ownership and IAM boundary.
- Change frequency and lifecycle.
- Failure/blast radius.
- Provider/account/region.
- Plan/apply performance and lock contention.

Do not split so finely that every change requires a fragile chain of cross-state dependencies. Treat outputs consumed by other stacks as versioned APIs.

## 8. Dependencies

- Prefer direct references inside one state.
- Across states, publish stable outputs through controlled interfaces.
- Avoid circular dependencies; merge ownership or introduce an external registry/event/process.
- Use `depends_on` only when semantic dependency is not represented by data flow.
- Diagnose cycles with `terraform graph` and redesign ownership rather than forcing ordering.

## 9. Module Versioning and Upgrades

- Pin module versions/commits for production consumers.
- Use semantic versioning based on consumer impact.
- Publish migration notes and `moved` blocks where possible.
- Test upgrade plans from supported prior versions.
- Canary a low-risk stack before broad rollout.
- Deprecate with an owner and date; avoid indefinite parallel variants.

A module change that causes replacement is breaking even if HCL types remain compatible.

### Source selection

| Source | How to make selection reproducible |
|---|---|
| Local directory | Versioned with the consuming repository; changes can affect every local caller |
| Registry module | Use the module `version` argument with an approved release |
| Git module | Pin an immutable commit with the source's `ref`; `version` does not select Git revisions |
| Downloaded archive | Use immutable approved artifacts and a verified distribution process |

The dependency lock file does not lock remote module versions. `terraform init` installs modules; `terraform get` is the narrower module-download command, not a substitute for backend/provider initialization.

## 10. Testing Strategy

- **Static:** `fmt`, `validate`, lint, policy, security scans.
- **Contract:** input validation, outputs, provider constraints.
- **Plan:** inspect expected resources and destructive actions.
- **Integration:** deploy to an isolated account/project, assert behavior, destroy.
- **Upgrade:** old module version → new version with no unintended replacement.
- **Failure:** quota, permission, partial apply, deletion protection, and recovery.

Snapshotting whole plan text is brittle; assert important invariants and actions.

Native `terraform test` runs are separate from the production apply workflow. A run defaults to `command = apply` if no command is specified; real apply tests can create billable resources and require cleanup even after failure. `command = plan` avoids resource creation for that run, but real provider reads may still require credentials and access. Mock providers validate language/contracts, not IAM, quotas, retries, or cloud behavior.

Run real tests in an isolated account/project with limited permissions, unique names, budgets, and cleanup ownership. Terraform attempts teardown, but interruptions or API failures can leave resources behind; inspect the test result and use a separate leak-detection process.

## 11. Zero-Downtime Migration Design

Treat infrastructure migration as a compatibility sequence, not one apply:

```text
expand capacity/interface → migrate traffic/data/consumers
→ verify → contract old resources → remove compatibility path
```

Examples: create a new resource before routing traffic; publish old and new outputs during consumer migration; replicate/backfill data before cutover; separate schema/data migration from resource replacement.

Terraform can express resources and dependencies, but health checks, traffic shifting, data validation, and rollback may require deployment tooling or service APIs. `create_before_destroy` alone does not guarantee zero downtime.

Before migration, identify naming/quota conflicts, immutable attributes, data movement, DNS/cache propagation, dependent stacks, rollback point, and who owns each phase.

## 12. Interview Questions

**One state or many?**
Separate by ownership/lifecycle/blast radius, but avoid excessive cross-state coupling. Explain both failure containment and operational cost.

**When should you build a module?**
When repeated infrastructure carries shared policy or lifecycle. Not merely to remove duplicated lines.

**Why not use workspaces for dev/stage/prod?**
They isolate state but do not inherently isolate credentials, configuration, or blast radius; explicit roots are clearer for materially different environments.

**How do you evolve a module safely?**
Version the contract, test upgrade plans, preserve addresses with moved blocks, canary, document replacements, and retain rollback.

**When should two resources remain in one state?**
When they share ownership/lifecycle and need direct graph coordination. Split when permissions, failure domain, or deployment cadence differ enough to justify an explicit interface.

**How would you migrate a shared output used by 100 stacks?**
Add a backward-compatible output/interface, inventory consumers, migrate by cohort, observe usage, then remove the old contract in a later version. Avoid synchronized flag-day applies.

**What belongs outside Terraform?**
High-frequency reconciliation, application rollout logic, data-plane transactions, and imperative operations whose lifecycle is better owned by deployment/workflow tools.

## 13. Sound Bites

- "A root module is a deployment boundary; a child module is a reusable contract."
- "Optimize modules for safe consumption, not maximum configurability."
- "Cross-state outputs are APIs—keep them stable and minimal."
- "A syntactically compatible module change can still be operationally breaking."

## 14. Worked Upgrade: Keep Identity Stable

Suppose a module used `terraform_data.worker[0]` and `[1]`, and the new contract uses `"api"` and `"batch"`.

```hcl
moved {
  from = terraform_data.worker[0]
  to   = terraform_data.worker["api"]
}

moved {
  from = terraform_data.worker[1]
  to   = terraform_data.worker["batch"]
}
```

These are migration fragments for the module that owns the resources.

- Derive the mapping from actual old inputs/state, not from alphabetical order.
- Keep resource arguments unchanged in the address-only release.
- Test an old deployed version to the candidate and inspect actions and output contracts.
- Require no unintended create/delete/replace actions. A successful `validate` alone cannot prove this.
- Keep moved history while older supported consumers may still upgrade; deleting it can break a consumer that skipped releases.

### Practice: verify a move without cloud resources

Use an empty scratch directory and a local backend. `terraform_data` is built into Terraform and does not create a cloud object.

1. Save this first configuration as `main.tf`, then run `terraform init` and `terraform apply`. It creates two local-state instances.

```hcl
locals {
  names = ["api", "batch"]
}

resource "terraform_data" "worker" {
  count = length(local.names)
  input = local.names[count.index]
}
```

2. Replace the configuration in that scratch directory with the following and run `terraform plan`.

```hcl
resource "terraform_data" "worker" {
  for_each = toset(["api", "batch"])
  input    = each.key
}

moved {
  from = terraform_data.worker[0]
  to   = terraform_data.worker["api"]
}

moved {
  from = terraform_data.worker[1]
  to   = terraform_data.worker["batch"]
}
```

3. Check that the plan maps both old addresses to the intended keys and proposes **zero adds, changes, or destroys**. Apply the move, then run another full plan and verify no changes.

Removing the `moved` blocks before step 2 makes the address changes appear as deletions and creations. The example demonstrates address mapping only; a real provider can still require replacement when resource arguments also change. Clean up the scratch directory and its local state after practice.

## 15. Worked Native Plan Test

For a small root/module under test:

```hcl
variable "replicas" {
  type    = number
  default = 2
}

resource "terraform_data" "capacity" {
  input = var.replicas
}

output "replicas" {
  value = terraform_data.capacity.input
}
```

Its `.tftest.hcl` test:

```hcl
run "approved_capacity" {
  command = plan

  variables {
    replicas = 3
  }

  assert {
    condition     = output.replicas == 3
    error_message = "The module must preserve the requested replica count."
  }
}
```

This proves a small contract without touching a cloud. Real module tests should also reject invalid inputs, check security defaults, and verify migrations that could cause replacement. Do not treat this language-only test as proof of deployed capacity.

## 16. Stack Interface and Deployment Design

An output contract needs a named owner, stable meaning, allowed readers, compatibility policy, and a failure path.

```text
network publishes subnet IDs
→ application consumes the approved interface
→ database publishes endpoint/secret reference
→ application rollout verifies real connectivity and health
```

Creation order is not sufficient: a known endpoint may not yet be reachable, DNS may be cached, or authorization may lag. Orchestration must handle readiness and retry without creating a circular infrastructure dependency.

For a database endpoint migration, publish both old and new interfaces, migrate consumers by cohort, verify usage and replication/data correctness, then remove the old interface. Terraform does not coordinate multiple states transactionally.

## 17. Hard Gotchas

- **Every directory is not a stack:** a reusable child module has no independent state when called by a root.
- **Every resource need not be a module:** abstraction is justified by a stable capability or invariant, not a universal DRY rule.
- **Local module change is not version-isolated:** affected-stack discovery must include its callers.
- **Provider blocks in children are legacy coupling:** credentials/regions belong at the root; pass aliases explicitly.
- **Changing defaults can be breaking:** old consumers that omitted an input can now plan different infrastructure.
- **Feature removal can be destructive:** `enabled = false` may destroy existing resources.
- **Workspace selection is operational identity:** protect it like the account and backend key.
- **Many small states are not automatically safer:** dependency fan-out can make ordinary changes require a fragile coordinated rollout.

## 18. Quick Reference

| Review item | What to verify |
|---|---|
| Deployment unit | Independently executable root, backend key, owner, and identity |
| Reuse unit | Child module input/output/behavior contract |
| Provider selection | Root configuration and explicit alias wiring |
| Registry version | Approved module version; not the provider lock file |
| Upgrade safety | Old-to-new plan plus representative real integration |
| Identity migration | Moved history within a state; reviewed handoff between states |
| Application readiness | Health/traffic/data verification outside mere resource creation |

Version-dependent native-test and migration features must match the pinned Terraform CLI.
