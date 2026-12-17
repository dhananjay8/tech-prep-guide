# Terraform Fundamentals and HCL

## 1. First Response

> "Terraform is a declarative infrastructure-provisioning tool. Configuration expresses desired resources; providers translate them to API operations; Terraform builds a dependency graph, compares configuration, state, and refreshed remote objects, then proposes an execution plan. Its key operational concern is safe state and change management—not only writing HCL."

## 2. Lifecycle

```text
init → fmt/validate → plan → review/policy → apply → observe/drift-check
```

- **`init`:** initialize the backend and install modules/providers. Module selection follows its source/version; provider selection also uses the provider lock file.
- **`fmt`:** normalize formatting.
- **`validate`:** check configuration/schema consistency; does not prove deployment success.
- **`plan`:** refresh/read state and propose actions; inspect replacements/deletes/unknowns.
- **`apply`:** execute a saved or freshly approved plan and persist state.
- **`destroy`:** plan/apply deletion; not a routine lifecycle phase for persistent production stacks.

A plan is time-sensitive: remote objects, data sources, credentials, and provider behavior can change before apply.

## 3. HCL Building Blocks

| Block | Purpose |
|---|---|
| `terraform` | CLI/provider constraints and backend declaration |
| `provider` | Provider configuration/aliases |
| `resource` | Managed object with lifecycle |
| `data` | Read-only lookup evaluated during planning/apply |
| `module` | Reusable child configuration |
| `variable` | Input contract |
| `locals` | Derived internal values |
| `output` | Published root/module interface |
| `moved` | Declarative resource-address migration |
| `import` | Declarative adoption of existing object |
| `removed` | Reviewed removal from management, optionally without destroying the object |
| `ephemeral` | Temporary provider-managed value, where supported |
| `check` / pre/postcondition | Assert infrastructure assumptions/invariants |

Terraform loads the `.tf` and `.tf.json` files in one directory as a single module. Filenames help people organize code; they do not define execution order. Subdirectories are separate modules, not automatically included.

## 4. Expressions and Collections

- Prefer `for_each` when instances have stable semantic keys.
- Use `count` for truly positional, interchangeable instances; removing an item can shift indexes.
- Normalize complex inputs in `locals` before resource blocks.
- Use `dynamic` only when provider schema requires repeated nested blocks.
- Avoid clever HCL that makes plans difficult to review.

### `for_each` vs `count`

```hcl
variable "items_by_name" {
  type = map(string)
}

resource "terraform_data" "item" {
  for_each = var.items_by_name
  input    = each.value
}
```

`terraform_data` is built into Terraform; this example needs no cloud credentials. Stable keys preserve addresses during list reordering. Changing a `for_each` key changes resource identity unless accompanied by a `moved` block/state migration.

### Type and value semantics

- Prefer precise object, map, set, tuple, and optional-attribute types over `any`.
- `null` is a value, not a separate primitive type. It means omitted/absent where the receiving schema permits it; an empty string or collection is still a concrete value.
- Defaults apply according to the variable/optional-attribute contract; do not use `null` and empty values interchangeably without defining semantics.
- Sets remove ordering and duplicates; converting a list to a set can change instance identity if values are used as `for_each` keys.
- Marking a value `sensitive` propagates display redaction through expressions but does not keep it out of state.

### Input precedence

For ordinary CLI runs, precedence from lowest to highest is:

```text
variable default
→ TF_VAR_name environment variable
→ terraform.tfvars
→ terraform.tfvars.json
→ *.auto.tfvars / *.auto.tfvars.json in lexical order
→ -var / -var-file options in command-line order
```

An arbitrary file such as `prod.tfvars` is not loaded automatically: pass `-var-file=prod.tfvars`. Higher-precedence values replace a variable's value; maps are not automatically deep-merged. HCP Terraform variable sets and workspace values have their own precedence rules. Keep production inputs explicit and record their origin without logging secrets.

## 5. Dependency Graph

Terraform infers edges from references:

```hcl
subnet_id = aws_subnet.app.id
```

Use `depends_on` only for dependencies Terraform cannot infer. Overuse reduces parallelism and creates unnecessary unknown values. `terraform graph` helps diagnose cycles and unexpected coupling.

Terraform parallelizes graph nodes whose dependencies are satisfied; ordering is not file order.

## 6. Expressions, Functions and Evaluation

Terraform expressions are declarative value construction, not a general-purpose workflow language.

- Use `for` expressions for deterministic transformations and filtering.
- Use splats only when they remain readable; explicit `for` expressions handle complex shapes better.
- Use `try` for normalization of expected shape variants, not to suppress arbitrary errors.
- Use `can` mainly in validation when testing whether an expression is valid.
- Use `coalesce`/`coalescelist` only when null/empty fallback semantics are intended.
- Use `jsonencode`/`yamlencode` instead of assembling structured payloads with string concatenation.
- Use `templatefile` for readable templates; files must exist before the run because filesystem functions do not participate in resource dependency scheduling.
- Keep filesystem, timestamp, UUID, and external lookups out of resource identity when reproducibility matters.
- Normalize inputs once in `locals`; do not duplicate nested conditional logic across resources.

Values can be known, null, sensitive, or unknown. These properties are distinct: an unknown sensitive value remains both unknown and sensitive. Locals are named expressions, not mutable variables; they can change when their inputs change between runs.

## 7. Providers and Versions

- Pin Terraform CLI and provider constraints intentionally.
- Commit the dependency lock file for reproducible provider selection.
- Upgrade providers through reviewed plans and provider changelogs.
- Use provider aliases for explicit region/account contexts.
- Pass provider configurations deliberately into modules; avoid hidden assumptions.

Provider schema or behavior changes can alter plans without HCL changes, so provider version is part of the deployment artifact.

Put version constraints in `terraform.required_providers`, not in the `provider` configuration block. The local name `aws`, source address `hashicorp/aws`, selected version, and configuration alias are different things.

| Constraint | Allowed versions |
|---|---|
| `= 5.2.0` | Exactly 5.2.0 |
| `>= 5.2, < 6.0` | From 5.2 up to, but not including, 6.0 |
| `~> 5.2` | From 5.2 up to, but not including, 6.0 |
| `~> 5.2.0` | From 5.2.0 up to, but not including, 5.3.0 |

These numbers illustrate constraint syntax, not a recommendation to use an old provider. Shared modules usually declare compatible minimums; roots control the organization's approved range.

## 8. Provider Configuration and Inheritance

A root module owns provider configurations. Child modules declare provider requirements and normally receive default configurations from callers; aliases must be declared and passed explicitly when a child uses multiple configurations.

```hcl
module "replica" {
  source = "./modules/database"
  providers = {
    aws = aws.secondary
  }
}
```

Do not configure providers inside reusable child modules: it couples credentials/regions to implementation and complicates `for_each`, migration, and testing. Provider aliases coordinate resources in one graph, but one state then spans every account/region permission involved.

A child declares aliases it accepts through `configuration_aliases` in its provider requirements. Aliased configurations are not inherited automatically. If every root configuration for a provider has an alias, a resource that forgets its `provider` selection can use an empty default configuration and fail or target an unintended default context.

## 9. Provider Execution Model

Terraform Core evaluates configuration and graph semantics; provider plugins implement resource/data-source schemas and CRUD/read behavior over remote APIs. During refresh/plan/apply, providers can introduce computed values, defaults, replacement requirements, retries, eventual-consistency behavior, and diagnostics.

Staff implications:

- A stable CLI version does not guarantee a stable plan if provider version or remote API behavior changes.
- Provider reads must converge after writes; eventual consistency can produce transient diffs.
- Provider-level retries do not replace pipeline deadlines or API quota management.
- Import IDs, replacement rules, and update semantics are resource-specific provider contracts.
- Diagnose unexpected plans by separating Core graph/address behavior from provider schema/read behavior.

## 10. Unknown Values and Plan Determinism

Unknown values preserve dependency correctness when an attribute is available only after apply. They become risky when they affect instance identity or control flow: `count` and `for_each` instance keys must be known during planning. For a map, keys must be known, but ordinary map values can remain unknown. Sensitive values cannot be used directly as `for_each` identity because keys are displayed in addresses.

For reproducible plans, pin CLI/providers/modules, use the same state and variable inputs, minimize time-varying data sources, record execution identity/environment, and avoid applying stale plans. Even then, remote APIs can reject or invalidate assumptions between plan and apply.

## 11. Resource Identity and Change Semantics

A resource instance is identified by its full address: module path, resource name, and `count` index or `for_each` key. Remote names/IDs do not preserve Terraform identity when the address changes.

Plan actions:

- **Create:** address is declared but not mapped to an existing object.
- **Update:** provider supports changing the differing attributes in place.
- **Replace:** an immutable/force-new attribute, lifecycle rule, explicit replacement, or identity change requires destroy/create semantics.
- **Destroy:** address is removed from configuration while still managed in state.
- **No-op/read:** refreshed remote values already satisfy the declared configuration.

Use `moved` blocks for address-only refactors and import blocks/commands to establish ownership of existing objects. Review `-/+` versus `+/-` ordering and data-loss/downtime implications; `create_before_destroy` cannot overcome unique-name, quota, or data-migration constraints.

| Human plan symbol | Meaning | What to check |
|---|---|---|
| `+` | Create | Is the object truly new, or was state/ownership lost? |
| `~` | Update in place | Could the change still interrupt traffic, access, or data? |
| `-` | Destroy | Is deletion intended, protected, and recoverable? |
| `-/+` | Destroy, then create | Is downtime acceptable, and can data be restored? |
| `+/-` | Create, then destroy | Can both objects coexist without name or quota conflicts? |
| `<=` | Read a data source | Is the result deferred, and could it alter downstream values? |

An in-place update is not automatically low risk. A moved address can appear without replacement; verify both the old-to-new mapping and the planned resource actions.

## 12. Lifecycle Meta-Arguments

- **`create_before_destroy`:** reduce downtime when parallel existence is supported; may fail on unique names/quotas.
- **`prevent_destroy`:** rejects a planned destruction/replacement while the rule remains in configuration. Removing the resource block removes this protection.
- **`ignore_changes`:** ignores selected attributes when planning updates, not when first creating the resource. Use only when another declared owner controls an attribute; broad ignores hide real drift.
- **`replace_triggered_by`:** requests replacement based on changes to referenced managed resources or their attributes. Use `terraform_data` to give a plain value a managed lifecycle if necessary; this is not a generic string-expression trigger.

Every ignored attribute needs an owner and documented reconciliation path. `create_before_destroy` may propagate to dependencies and affect destroy-time provisioners; inspect the resulting graph, not just one block.

## 13. Validation, Preconditions, Postconditions and Checks

| Mechanism | Use |
|---|---|
| Variable validation | Reject invalid input; a failed condition blocks the operation |
| Resource precondition | Block an operation when a required assumption is false |
| Resource postcondition | Check a guarantee; failure blocks dependent work but does not roll back completed writes |
| `check` block | Report a failed assertion as a warning; it is not a blocking security gate |

Conditions with unknown inputs may be evaluated later at apply. Use deterministic policy/security controls for organization-wide invariants; local assertions improve module contracts but are not a complete governance system. Design failure messages to state the violated invariant and remediation.

## 14. Dependency Lock File

`.terraform.lock.hcl` records selected provider versions and checksums, not module versions, backend locks, or Terraform state locks. Commit it for root configurations and CI reproducibility. Version constraints define allowed upgrades; the lock file records the current selection. Review lockfile changes, use trusted mirrors where required, and run controlled `init -upgrade` rather than deleting it casually.

## 15. Sensitive Values

`sensitive = true` redacts normal CLI/UI display; it does **not** guarantee the value is absent from state. Controls:

- Fetch secrets at runtime where possible rather than generating/storing them in Terraform.
- Encrypt and restrict backend access.
- Prevent state and plans from leaking into logs/artifacts.
- Use short-lived CI credentials.
- Separate secret rotation lifecycle when Terraform state exposure is unacceptable.

`terraform output NAME`, `terraform output -raw NAME`, `terraform output -json`, and machine-readable plan/state exports can reveal sensitive values. Reading a secret through Vault, Secrets Manager, or Key Vault does not by itself prevent Terraform from storing the result.

## 16. Terraform vs Other Tools

| Tool | Execution and ownership model |
|---|---|
| Terraform / OpenTofu | HCL configuration, provider graph executor, explicit state |
| CDK for Terraform (CDKTF) | Programming language generates Terraform configuration; Terraform still executes and owns state; retired |
| AWS CDK | Programming language generates CloudFormation templates; CloudFormation owns stack deployment |
| Bicep / ARM templates | Bicep compiles to ARM JSON; Azure Resource Manager owns native deployment |
| Pulumi | Language program registers resources with Pulumi's engine; Pulumi owns checkpoint state |
| Ansible / Puppet / Chef | Commonly manage host software and configuration; capabilities and reconciliation modes differ |
| Helm / Kustomize | Package/render Kubernetes application configuration; not substitutes for Terraform state management |
| Crossplane | Kubernetes controllers continuously reconcile external infrastructure through platform APIs |
| Terragrunt | Wrapper/orchestrator for Terraform/OpenTofu; not a replacement resource engine |

Choose based on lifecycle ownership, ecosystem, state model, governance, team skill, testing, and operations, not syntax preference. Terraform's common workflow does not make an AWS VPC module portable to Azure.

CDKTF has been unsupported since December 10, 2025; do not recommend it for new systems as though it were an active alternative. Detailed selection and migration trade-offs are in [Platform and Ecosystem](./Terraform-Advanced-Platform-and-Ecosystem.md).

## 17. Interview Questions

**Why does Terraform need state?**
It maps resource addresses to remote identities, stores attributes/dependencies, and enables lifecycle decisions. It is sensitive operational metadata, not the desired-state source.

**Why can plan show `known after apply`?**
The value depends on an operation/data result unavailable during planning. Excessive unknowns may indicate unnecessary dependencies.

**Why avoid excessive dynamic blocks?**
They obscure intent, complicate review/debugging, and often replace clearer resource/module `for_each` patterns.

**Can Terraform manage mutable systems?**
Yes, but define ownership carefully. If another controller continuously manages the same attributes, Terraform can create drift wars.

**Why must `for_each` keys be known during planning?**
Keys define resource addresses and therefore graph shape. Terraform can defer attribute values, but it cannot plan instances whose identities do not yet exist.

**Does the lock file lock Terraform state?**
No. `.terraform.lock.hcl` pins provider selections/checksums; backend locking serializes state-changing operations.

**Precondition or policy as code?**
Use preconditions for local module/resource contracts. Use centrally owned policy for cross-repository security, compliance, identity, cost, and approval rules.

**Why can provider aliases increase risk?**
They let one graph/state operate across accounts or regions, which simplifies coordination but broadens credentials and failure blast radius.

## 18. Sound Bites

- "Terraform reconciles configuration, state, and remote objects; those are three different truths."
- "File order does not control apply order—the dependency graph does."
- "Stable resource addresses are part of your infrastructure API."
- "Sensitive output is redaction, not secret removal from state."
- "Unknown values can defer attributes, but resource identity must be known at plan time."
- "The dependency lock file pins providers; the backend lock serializes state writers."

## 19. Installation and Reproducible Setup

- **Windows:** use an approved package manager or a verified binary for the correct architecture; place it on `PATH`.
- **Ubuntu/Linux:** use the official signed package repository or a verified binary. Use keyrings and `signed-by`, not obsolete `apt-key` examples.
- **macOS:** use the approved HashiCorp Homebrew package or a verified binary for Intel/Apple Silicon.
- Run `terraform version` and `terraform -help`; check that the local and CI versions match the root's `required_version`.
- Pin the runner image, provider lock file, module sources, and language/package dependencies used by helper tools.
- `terraform -install-autocomplete` is a local convenience, not part of provisioning.
- `init` is repeatable, but `init -upgrade` and `init -migrate-state` deliberately change dependency selection or state location.

## 20. Inputs, Locals, Outputs and Conditional Resources

| Value | Scope and purpose | Common trap |
|---|---|---|
| Input variable | Caller-supplied module contract | Root inputs are not automatically passed to children |
| Local | Named expression inside one module | A local is not constant across all future runs |
| Output | Public module result | A child output must be re-exported to become a root output |
| Data source | Provider read of existing information | A lookup does not take ownership of the object |

```hcl
variable "services" {
  type = map(object({
    enabled  = optional(bool, true)
    replicas = optional(number, 2)
  }))
  default = {}

  validation {
    condition = alltrue([
      for service in values(var.services) :
      service.replicas >= 1 && floor(service.replicas) == service.replicas
    ])
    error_message = "Each service needs a positive whole-number replica count."
  }
}

locals {
  enabled_services = {
    for name, service in var.services : name => service if service.enabled
  }
}

resource "terraform_data" "service" {
  for_each = local.enabled_services
  input    = each.value.replicas
}

output "replicas_by_service" {
  value = {
    for name, service in terraform_data.service : name => service.output
  }
}
```

This is a language/identity example, not a service deployment. Filtering out a previously managed key plans its destruction; a feature flag is a lifecycle change, not just a display setting.

For a single optional resource, `count = var.enabled ? 1 : 0` is reasonable. Consumers must handle the zero-instance case. `for_each` resources are a map: use a `for` expression or `values(...)`, not a list-style splat directly on the map.

## 21. HCL and Function Quick Practice

- Comments: `#` and `//` for one line; `/* ... */` for a block.
- `"app-${var.environment}"` interpolates a value; `"$${literal}"` emits a literal `${literal}`.
- `list(T)`, `set(T)`, and `map(T)` have a common element type; `tuple([...])` and `object({...})` describe a fixed structure.
- Terraform has built-in and provider-defined functions where supported; ordinary HCL modules do not define arbitrary user functions.
- `dynamic` creates provider-schema nested blocks, not independent resources or meta-arguments such as `lifecycle`.

| Expression | Result / useful caveat |
|---|---|
| `min(5, 12)`, `max(5, 12)` | `5`, `12` |
| `concat(["a"], ["b"])` | `["a", "b"]`; does not remove duplicates |
| `join(",", ["a", "b"])` | `"a,b"` |
| `split(",", "a,b")` | `["a", "b"]` |
| `format("replicas=%d", 3)` | `"replicas=3"` |
| `replace("prod-api", "prod", "stage")` | `"stage-api"` |
| `substr("hello", 1, 3)` | `"ell"`; offsets start at zero |
| `slice(["a", "b", "c"], 0, 2)` | `["a", "b"]`; end index is excluded |
| `element(["a", "b"], 2)` | `"a"`; wraps around, unlike ordinary indexing |
| `index(["a", "b"], "b")` | `1`; missing value is an error |
| `lookup({a = "x"}, "b", "fallback")` | `"fallback"`; use only when missing-key fallback is intended |
| `cidrhost("10.0.0.0/24", 10)` | `"10.0.0.10"`; cloud-reserved addresses still matter |
| `cidrsubnet("10.0.0.0/16", 8, 2)` | `"10.0.2.0/24"` |
| `timestamp()`, `formatdate(...)` | Current time / formatted time; avoid time-driven perpetual diffs |
| `file(...)`, `templatefile(...)` | Read existing local files; not files scheduled to be created later |

Use `terraform console` to check types, transformations, conditionals, and CIDR calculations. It evaluates configuration/state context; do not paste secrets into logs or a shared transcript.

### Worked dynamic block

This fragment assumes an initialized AWS provider and a VPC supplied by the caller. Use a dedicated managed security group, not an example that opens many default-group ports to the internet.

```hcl
variable "vpc_id" {
  type = string
}

variable "ingress_rules" {
  type = map(object({
    port  = number
    cidrs = set(string)
  }))
  default = {
    internal_https = {
      port  = 443
      cidrs = ["10.20.0.0/16"]
    }
  }
}

resource "aws_security_group" "app" {
  name_prefix = "app-"
  vpc_id      = var.vpc_id

  dynamic "ingress" {
    for_each = var.ingress_rules
    content {
      from_port   = ingress.value.port
      to_port     = ingress.value.port
      protocol    = "tcp"
      cidr_blocks = ingress.value.cidrs
    }
  }
}
```

`ingress` is a provider-schema nested block, not an independently addressed Terraform resource. When using standalone security-group rule resources, give each rule a stable key and do not co-manage the same rules through inline blocks.

## 22. Hard Gotchas

- **Plan is not a cloud dry run:** providers can reject writes because quotas, permissions, names, or remote conditions changed.
- **A successful no-op plan is not proof of health:** it checks modeled configuration, not successful application requests.
- **`depends_on` does not fix a cycle:** adding another edge cannot break the existing circular dependency.
- **`try` does not make unknown values known:** it handles dynamic evaluation errors, not every future value or malformed reference.
- **Boolean guards are not a safe substitute for normalization:** expressions involving nullable objects still need valid attribute access.
- **Provider credentials are separate from backend credentials:** configuring an AWS provider does not automatically configure access to the S3 backend.
- **Sensitivity is not encryption:** redact display, protect state/artifacts, and avoid persistence where the provider supports it.
- **`-target` narrows a graph:** it can leave dependents unreconciled; use only for exceptional repair and follow with a full plan.

## 23. Quick Reference

| Item | Concrete behavior |
|---|---|
| Default graph parallelism | `10`; not an API requests-per-second limit |
| `count` identity | Zero-based integer index |
| `for_each` identity | Map key or set-of-strings member; must be known and suitable for display |
| `plan -detailed-exitcode` | `0` = no changes, `1` = error, `2` = changes |
| Provider lock file | Provider versions/checksums only; no module version pinning |
| Preconditions/postconditions | Terraform 1.2+ |
| `check` blocks | Terraform 1.5+; failed assertions warn rather than block |
| Native `terraform test` | Terraform 1.6+; each run defaults to `apply` |
| Mock providers in tests | Terraform 1.7+; mocks do not prove cloud API behavior |
| Ephemeral values | Terraform 1.10+ plus relevant provider support |
| Managed-resource write-only arguments | Terraform 1.11+ plus provider support |

Check the pinned CLI/provider documentation before quoting version-dependent behavior in an interview or using it in production.
