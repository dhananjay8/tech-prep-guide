# Terraform Source Coverage

## Topic Coverage

| Concept | Destination | Disposition |
|---|---|---|
| IaC, components, lifecycle, plan/apply/destroy | [Fundamentals and HCL](./Terraform-Fundamentals-and-HCL.md), sections 1-3 | Covered; destroy is intentional teardown |
| HCL comments, interpolation, types, null, precedence | [Fundamentals and HCL](./Terraform-Fundamentals-and-HCL.md), sections 4, 20-21 | Expanded; type/precedence errors corrected |
| Expressions, locals, functions, splats, dynamic/conditional blocks | [Fundamentals and HCL](./Terraform-Fundamentals-and-HCL.md), sections 4-6, 20-22 | Expanded with worked examples |
| Core graph, provider schemas, aliases, versions, lock file | [Fundamentals and HCL](./Terraform-Fundamentals-and-HCL.md), sections 5, 7-14 | Covered; provider and state locks distinguished |
| Secrets, validation, conditions and checks | [Fundamentals and HCL](./Terraform-Fundamentals-and-HCL.md), sections 13-15, 22-23 | Corrected warning/non-persistence semantics |
| Installation on Windows/Linux/macOS and CLI/console | [Fundamentals and HCL](./Terraform-Fundamentals-and-HCL.md), sections 19, 21; [Interview Bank](./Terraform-Interview-Questions-and-Scenarios.md), common commands | Added; obsolete installation patterns not repeated |
| State metadata, backend selection, locking, partial apply | [State, Backends and Drift](./Terraform-State-Backends-and-Drift.md), sections 2-6, 17 | Expanded with native S3 and recovery semantics |
| Drift, normal refresh, refresh-only, lost/corrupt state | [State, Backends and Drift](./Terraform-State-Backends-and-Drift.md), sections 7-11 | Corrected; state recovery is not data rollback |
| Import/generation, moved/removed, cross-state handoff | [State, Backends and Drift](./Terraform-State-Backends-and-Drift.md), sections 9-10, 16 | Expanded; one-state moves versus ownership transfer |
| Cross-stack contracts and custom HTTP backend | [State, Backends and Drift](./Terraform-State-Backends-and-Drift.md), sections 12-13 | Covered with protocol/failure details |
| Root/child modules, abstraction, repository design, workspaces | [Modules and Repository Design](./Terraform-Modules-and-Repository-Design.md), sections 2-8 | Covered; workspace isolation qualified |
| Module sources, upgrades, tests and zero-downtime design | [Modules and Repository Design](./Terraform-Modules-and-Repository-Design.md), sections 9-11, 14-18 | Expanded with identity migration and native test |
| GitOps, plan integrity, OIDC, policy, state security | [GitOps, Security and Scale](./Terraform-GitOps-Security-and-Scale.md), sections 2-6, 18-19 | Expanded; untrusted-plan execution and unknowns qualified |
| Multi-team scale, concurrency, DR, SLOs, scheduling | [GitOps, Security and Scale](./Terraform-GitOps-Security-and-Scale.md), sections 7-14, 20-21 | Covered with capacity example |
| HCP Terraform, OpenTofu, provisioning, engine migration | [Platform and Ecosystem](./Terraform-Advanced-Platform-and-Ecosystem.md), sections 2-15 | Covered; licensing and encryption distinguished |
| Terraform, CDKTF, AWS CDK, Bicep/ARM, Pulumi | [Platform and Ecosystem](./Terraform-Advanced-Platform-and-Ecosystem.md), sections 16-21 | Deepened; CDKTF retirement explicit |
| Crossplane, Ansible/Puppet/Chef, Packer, Helm/Kustomize, Terragrunt | [Platform and Ecosystem](./Terraform-Advanced-Platform-and-Ecosystem.md), sections 22-24 | Roles and ownership boundaries distinguished |
| Staff architecture, incidents and behavioral questions | [Interview Bank](./Terraform-Interview-Questions-and-Scenarios.md), questions 1-133 | Merged into one flat sequence |
| Commands, definitions, trade-offs, sound bites, answer checklist | [Interview Bank](./Terraform-Interview-Questions-and-Scenarios.md), rapid-review sections | Both original appendices consolidated |

## Raw-Material Audit

| Current attachment | Inspected scope | Result |
|---|---|---|
| `Terraform.pdf` | All 37 pages, including cover, 50 questions, examples and tables | Concepts consolidated; unsafe/obsolete examples corrected |
| `Terraform (1).pdf` | All 50 pages; text extraction and visual check of low-text pages | Existing-guide duplication consolidated; extra module-download command retained; pages 49-50 blank |
| `Terraform Cheat Sheet.pdf` | All 26 pages; architecture image and page visuals inspected | Installation, CLI flags, HCL, functions, backends, modules and logging retained by concept |
| `10 Terraform Scenarios.pdf` | All 11 pages; all ten scenario diagrams inspected | All incidents retained; misleading drift/taint/locking/deletion advice corrected |

The 124 inspected pages contain overlapping material. Study content is rewritten rather than copied. Covers, promotional text, signatures, external links, and repeated passages are not Terraform concepts and are not reproduced. The original attachments remain unchanged.

## Original 50-Question Coverage

Numbers in the first column refer to `Terraform.pdf`; bank numbers refer to the merged interview file.

| Original questions | Concept | Current destination |
|---|---|---|
| 1, 35 | Features and limitations | Fundamentals sections 1-2; Platform sections 17, 22; bank 1, 65, 81, 118 |
| 2 | Terraform versus configuration management | Platform section 22; bank 118 |
| 3 | State purpose | State section 2; bank 11 |
| 4, 28 | Environments/workspaces | Modules section 6; bank 27, 72 |
| 5, 26, 46 | Providers/version constraints | Fundamentals sections 7-9, 14; bank 6-8, 39 |
| 6, 23, 49 | Resources/modules/shared sources | Modules sections 2-4, 9; bank 21-30 |
| 7, 42 | Import | State section 9; bank 51, 97 |
| 8, 37 | Inputs, outputs and locals | Fundamentals sections 4, 20-21; bank 86-88 |
| 9, 30, 44 | Secrets and sensitive outputs | Fundamentals section 15; Platform section 11; bank 84, 88, 113 |
| 10, 19 | Initialization and formatting | Fundamentals sections 2, 19; bank common commands |
| 11, 27 | Dependencies/cycles | Fundamentals section 5; bank 2, 9, 101 |
| 12, 29, 36, 41 | Backends/remote state/locking | State sections 3-5, 17; bank 12-17, 83, 110 |
| 13 | Data sources | Fundamentals sections 3, 20; Platform section 6; bank 7 |
| 14, 45 | Plan/apply/validate | Fundamentals section 2; bank 8, 32 |
| 15 | Count/for_each | Fundamentals section 4; bank 4, 28, 107 |
| 16 | Debugging | Bank 89; Fundamentals section 22 |
| 17, 18, 48 | Provisioners/null resource/provider distinction | Platform section 5; bank 10, 118 |
| 20, 40 | Taint/untaint/replacement | Bank 90 and common commands |
| 21 | Destroy versus apply-destroy | Bank 117 and common commands |
| 22 | Rollback/recovery | State sections 6, 11; GitOps section 19; bank 55-60, 100 |
| 24, 34 | Drift/refresh | State sections 7-8; bank 61-70, 96 |
| 25 | State operations | State sections 10, 16; bank common commands |
| 31 | Output command | Fundamentals sections 15, 20; bank 88 and common commands |
| 32 | Concurrent operations | State section 5; bank 94-95 |
| 33 | Dynamic blocks | Fundamentals sections 4, 21; bank 82 |
| 38 | Conditional creation | Fundamentals section 20; bank 91 |
| 39 | Console | Fundamentals section 21; bank 89 and common commands |
| 43, 47 | Lifecycle/zero downtime | Fundamentals section 12; Modules section 11; bank 53, 92 |
| 50 | Terraform Cloud/HCP versus CLI | Platform sections 2-3; bank 71-75 |

## Ten Scenario Coverage

| Original scenario | Merged bank question | Correction or qualification |
|---|---|---|
| 1. Deleted state | 16, 100 | Verify backend identity; restore/import rather than apply an empty-state plan |
| 2. Concurrent applies | 94 | Local locking exists; shared state/lock identity and one owner matter |
| 3. Failed apply halfway | 55-56, 100 | Not every failure taints; completed/unknown outcomes need reconciliation |
| 4. API rate limits | 43, 99 | Bound concurrency/retries; preserve partial progress |
| 5. Manual drift with no changes | 96 | Normal plan refreshes; inspect flags, ownership, provider coverage and target |
| 6. Removed resource configuration | 92, 117 | Removing the block removes prevent-destroy; distinguish delete from handoff |
| 7. Provider/API changes | 57 | Pin/test defaults, schema, replacements and rollback compatibility |
| 8. Circular module dependencies | 101 | Cycle error, not infinite execution; redesign edges rather than add depends-on |
| 9. Service quotas | 93 | Planning does not reserve capacity; include replacement surge |
| 10. Backend access loss | 58, 100, 110 | Restore coherent access/ownership; no ad hoc competing backend |

## Previous Markdown Consolidation

| Original content | Preserved destination |
|---|---|
| Question-bank sections 1-8: 80 execution, state, module, CI, scale, reliability, drift and ecosystem prompts | Bank questions 1-80, retaining their topic order |
| Question-bank source follow-ups: components/lifecycle, dynamic, S3 locking, sensitivity, graph, repository design, selection, safe state, emergency reality, generated imports, deleted objects | Bank 81-85 and existing 13, 26, 51, 61, 77, 97; duplicates consolidated |
| Question-bank leadership section: ten answer structures | Bank 124-133 |
| Question-bank rapid trade-offs and answer-quality checklist | Bank rapid-review/checklist sections |
| Scenario file: answer framework and all 15 incident topics | Bank framework and incident questions 16, 28, 51, 55-59, 61, 67, 94-100, 113 |
| Scenario file: commands, definitions, high-frequency answers and ten sound bites | Bank common commands, rapid definitions/trade-offs and staff sound bites |
| Existing five topic guides: all original numbered sections and substantive subsections | Same guides; expanded in place with gotchas, examples and reference tables |
| Existing README navigation and source map | Updated for the single merged bank; obsolete file links removed |

## Added Expert-Level Depth

- Language versus engine, identity versus cloud name, and state locking versus API transactions.
- Terraform/OpenTofu compatibility, payload encryption, and key recovery.
- CDKTF retirement/export migration; AWS CDK logical IDs/bootstrap/rollback.
- Bicep incremental property/deletion behavior and deployment-stack ownership.
- Pulumi registration, Outputs, URNs/aliases, encrypted marked secrets, and refresh.
- Native test defaults, a runnable module-address migration, backend-write failure, custom HTTP contract, untrusted PR execution, plan JSON policy review, saved-plan portability, and fair scheduling.
- Four documented company architectures: Wayfair, Toyota, Helvetia, and Duke Energy. Hypothetical failure/validation extensions are explicitly labeled in the bank.
