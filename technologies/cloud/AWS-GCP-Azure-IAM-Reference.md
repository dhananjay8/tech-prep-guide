# AWS vs GCP vs Azure IAM

## 1. Executive summary

All three clouds answer **who can perform which operation on which resource, under which conditions?** They are not simply identical RBAC systems with different names.

| Area | AWS | Google Cloud (GCP) | Azure |
| --- | --- | --- | --- |
| Primary authorization model | Identity-based and resource-based policies, plus limiting policies | Roles granted to principals through resource allow policies; deny and boundary policies add restrictions | Azure RBAC role assignments: principal + role definition + scope, optionally with conditions |
| Meaning of "role" | An assumable identity with a trust policy; permissions come from policies | A collection of permissions, not an identity | An Azure RBAC role definition is a collection of permissions, not an identity |
| Typical workload identity | IAM role assumed through AWS STS | Service account or directly authorized federated workload principal | Managed identity or application service principal |
| Workforce access | IAM Identity Center and/or federation to IAM roles | Cloud Identity / Google Workspace or Workforce Identity Federation | Microsoft Entra ID, including external identity integration |
| Common environment boundary | AWS account | GCP project | Azure subscription |
| Resource governance | AWS Organizations, organizational units (OUs), SCPs and RCPs | Organization, folders, IAM deny policies, Organization Policy | Management groups, Azure Policy, RBAC and deployment stacks |

**Do not rank clouds as inherently "safe", "primitive", or "enterprise-ready".** Evaluate identity integration, service-specific authorization, operating model, governance requirements, and your team's ability to maintain least privilege.

## 2. Separate the layers before comparing products

1. **Identity and authentication:** Who is the human or workload, and how do they obtain a session or token?
2. **Authorization:** Which operations may that principal perform at the target scope?
3. **Guardrails:** Which operations or configurations remain prohibited even when someone has broad permissions?
4. **Network and data controls:** Is the endpoint reachable, and do encryption keys or service-specific controls permit the operation?
5. **Audit and lifecycle:** Can you explain access, detect changes, revoke privileges, and retain evidence?

An authenticated session is not an authorization grant. An IAM allow is not proof that a request will succeed: firewalls, service policies, encryption-key permissions, and other controls can still block it.

## 3. Terminology mapping: equivalent purpose, not equivalent semantics

| Concept | AWS | GCP | Azure | Important distinction |
| --- | --- | --- | --- | --- |
| Human principal | IAM user or federated role session | Google account or workforce-pool principal | Entra user, including an invited external user | Prefer federated workforce access over individual cloud-local credentials |
| Workload principal | IAM role session | Service account or workload-pool principal | Service principal; managed identity is a special type | These identities have different trust and lifecycle models |
| Human access grouping | Identity Center group; IAM group for IAM users | Google Group; federation-based principal sets where supported | Entra security group | AWS IAM groups are not principals and cannot be assumed or named as a resource-policy principal |
| Permission collection | Managed or inline IAM policy | Basic, predefined, or custom IAM role | Built-in or custom Azure RBAC role definition | An AWS IAM role is not the equivalent of a GCP/Azure permission role |
| Access grant | Identity-policy attachment or resource-policy statement | Role binding in an allow policy on a resource | Role assignment at a scope | Resource-side grants matter, especially for cross-boundary access |
| Delegation / trust | IAM role trust policy | Authorization to impersonate a service account, or federation configuration | Federated identity credential or supported managed-identity attachment | Trust determines who may obtain credentials; permissions determine what those credentials can do |

### Identity stores and SSO

- **AWS:** IAM contains account-local users and roles. IAM Identity Center has an identity store and supports external identity providers; it centralizes workforce access across accounts. AWS does not lack native workforce identity management.
- **GCP:** Cloud Identity and Google Workspace manage Google-backed workforce identities. Workforce Identity Federation authorizes external IdP users without requiring synchronized Google accounts. IAM is the authorization layer, not a general-purpose directory.
- **Azure:** Microsoft Entra ID is the identity directory and token issuer. **Azure RBAC roles govern Azure resources; Entra roles govern directory resources.** Subscription Owner is not Entra Global Administrator, and Global Administrator does not automatically have access to every subscription. A Global Administrator can explicitly elevate access to manage Azure resource access.

Use the current name **Microsoft Entra ID**; "Azure AD" is the former name. SSO quality depends on provisioning, federation protocols, MFA, session controls, and licensing, not a universal cloud ranking.

## 4. Resource hierarchy and inheritance

```text
AWS:   Organization -> Root -> OU(s) -> Account -> Service resources
GCP:   Organization -> Folder(s) -> Project -> Service resources
Azure: Entra tenant (identity boundary)
         -> Tenant root management group -> Management group(s)
           -> Subscription -> Resource group -> Resource
```

OUs, folders, and intermediate management groups are optional. Standalone AWS accounts and GCP projects without an organization also exist. Azure management groups organize subscriptions within a tenant; the tenant itself is not an ordinary Azure RBAC assignment scope.

| Question | AWS | GCP | Azure |
| --- | --- | --- | --- |
| What propagates down the governance hierarchy? | Applicable SCP/RCP restrictions; ordinary IAM policy attachments do not inherit from OUs | Ancestor allow and deny policies affect descendant resources | RBAC assignments and applicable Azure Policy assignments inherit to child scopes |
| Can a child grant erase a parent restriction? | No, not an applicable explicit deny | No, not an applicable inherited deny | No, not an applicable inherited deny assignment |
| Can a child remove a parent's allow merely by omitting it locally? | Not the IAM attachment model | No; ancestor grants remain effective | No; ancestor role assignments remain effective |
| Typical environment / ownership boundary | Account | Project | Subscription |
| In-boundary grouping | Service-specific resource structures and tags | Service-specific resources and tags | Resource groups and service-specific resources |

**Boundary caveat:** Accounts, projects, and subscriptions are useful isolation and administration units, not identical guarantees. Shared directories, networks, keys, resource policies, and cross-boundary grants can connect them. Azure resource groups are lifecycle and authorization scopes, not independent identity boundaries.

Use separate accounts/projects/subscriptions when blast radius, ownership, billing, quotas, or compliance justify them. Multi-account AWS designs are intentional isolation patterns, not automatically "account sprawl".

## 5. Permissions and effective-access evaluation

### AWS: policies grant; other policies can limit

- **Identity-based policies** grant permissions to users, groups, and roles.
- **Resource-based policies** grant permissions from the resource side, for services that support them. A role trust policy is a resource-based policy governing role assumption.
- **Permissions boundaries** limit permissions available through identity-based policies for an IAM user or role; they do not grant permissions.
- **Session policies** limit a particular temporary session; they do not grant permissions.
- **SCPs** limit permissions of principals in member accounts. They do not grant permissions and do not apply to principals in the management account.
- **RCPs** limit permissions on supported resources in member accounts, including access by external principals. They do not grant permissions and are not universal across services.

For a typical request, access requires an applicable allow, no applicable explicit deny, and satisfaction of the applicable limiting policies.

**Do not turn this into a universal intersection formula.** Same-account resource-policy grants behave differently depending on whether they name a user ARN, role ARN, or session principal. A direct grant to certain user/session principals can bypass an *implicit* deny in an identity policy, boundary, or session policy; an applicable *explicit* deny still wins. Role trust and KMS key policies also require special attention. Root-user and service-linked-role behavior has additional exceptions.

### GCP: inherited grants, explicit denies, resource eligibility

- **Allow policies** contain role bindings: a role, members, and an optional condition. A resource's effective grants include applicable ancestor grants.
- **Deny policies** explicitly prevent supported permissions, even when a role grants them. Attach them to organizations, folders, or projects; descendants inherit them. They support exceptions and conditions, with a restricted permission/attribute surface.
- **Principal Access Boundary (PAB) policies** constrain which resources a principal set is eligible to access for supported permissions. They do not grant access. Verify enforcement-version and permission coverage before relying on them as an exfiltration boundary.

For the established allow/deny/PAB model: access requires an applicable allow, no applicable deny, and eligibility under applicable PAB policies for permissions they enforce. A deny exception only removes that deny's restriction; it does not create an allow.

**Current feature note:** Unified Access Policies (UAPs) combine reusable allow and deny rules and are **Preview** in the reviewed documentation. Their coverage and tooling differ from established allow/deny policies. Google recommends continuing existing allow/deny policies for existing deployments; do not assume preview UAPs are the production baseline.

### Azure: additive role assignments, separate deny assignments

- A **role assignment** links a principal to a role definition at a scope.
- Applicable assignments, including inherited assignments and group membership, are additive.
- `Actions` / `NotActions` define control-plane permissions; `DataActions` / `NotDataActions` define data-plane permissions.
- **`NotActions` and `NotDataActions` are subtractions within a role, not explicit denies.** Another role can still grant the excluded operation.
- An applicable **deny assignment** blocks an operation even when RBAC grants it.
- In generally available scenarios, **Azure creates and manages deny assignments**, for example through deployment-stack protection. They are not arbitrary customer-authored deny policies like AWS policy statements or GCP deny policies. Customer-managed deny assignments are **private preview** in the reviewed documentation.
- Role-assignment conditions filter that assignment's grant for supported actions; another assignment may still grant the operation.

Azure Policy's `deny` effect is a separate resource-governance mechanism, not an RBAC deny assignment.

### Deny-model cheat sheet

| Property | AWS | GCP | Azure |
| --- | --- | --- | --- |
| No applicable grant | Implicit deny for ordinary IAM principals | No access | No access through RBAC |
| Explicit authorization deny | Policy `Deny` statements | IAM deny policies for supported permissions | Deny assignments |
| General customer-authored deny mechanism | Yes, subject to policy type/service support | Yes, subject to supported permissions and attachment points | Not generally available as arbitrary deny assignments |
| Does a broad admin grant bypass applicable deny? | No | No | No |

Broad administration may let a principal modify some controls or grant new privileges. Separate guardrail administration from workload administration; do not confuse evaluation-time denial with protection against a sufficiently privileged policy administrator.

## 6. Control plane is not the data plane

| Goal | AWS | GCP | Azure |
| --- | --- | --- | --- |
| Read stored objects | `s3:GetObject` on object ARNs | `roles/storage.objectViewer` at bucket scope | `Storage Blob Data Reader` at container scope |
| Manage storage configuration | Separate S3 administration permissions | Separate bucket administration permissions | Management-plane role, such as an appropriately scoped storage management role |
| Grant others access | Policy-management permissions | Permissions such as resource-specific `setIamPolicy` | `Microsoft.Authorization/roleAssignments/write`, for example through an access-administration role |

**Azure Reader does not grant blob-data read access.** Owner and Contributor do not directly grant blob `DataActions` either, but may allow indirect access through role assignment, storage keys, or configuration changes. Consider disabling Shared Key authorization where supported and account for service-specific behavior.

GCP basic roles and AWS broad managed policies can mix administrative and data permissions. Inspect the actual role/policy definition rather than inferring access from "Viewer", "Reader", or "Admin". Encryption can add another authorization layer, for example AWS KMS permissions for SSE-KMS objects.

## 7. Scoped example: read and list objects in one storage boundary

These examples illustrate similar intent, **not identical permission sets or executable deployment scripts**. Replace identifiers and apply through your IaC or cloud tooling. Existing inherited grants, encryption permissions, and non-IAM controls still apply.

### AWS: policy attached to the application's IAM role

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "ListApplicationBucket",
      "Effect": "Allow",
      "Action": "s3:ListBucket",
      "Resource": "arn:aws:s3:::example-app-data"
    },
    {
      "Sid": "ReadApplicationObjects",
      "Effect": "Allow",
      "Action": "s3:GetObject",
      "Resource": "arn:aws:s3:::example-app-data/*"
    }
  ]
}
```

`ListBucket` uses the bucket ARN; `GetObject` uses object ARNs. The role also needs a separately configured trust policy. Object versions or SSE-KMS data may require additional permissions.

### GCP: binding in the bucket's allow policy

```json
{
  "role": "roles/storage.objectViewer",
  "members": [
    "serviceAccount:app-reader@example-project.iam.gserviceaccount.com"
  ]
}
```

This is a **binding fragment**, not a complete `setIamPolicy` request. Merge it with the existing policy and preserve concurrency metadata such as `etag`; do not overwrite unrelated grants. Use uniform bucket-level access when standardizing Cloud Storage authorization on IAM rather than object ACLs.

### Azure: role-assignment specification

```text
Principal:  Application managed identity's principal/object ID
Role:       Storage Blob Data Reader
Scope:      /subscriptions/<subscription-id>/resourceGroups/<resource-group>
            /providers/Microsoft.Storage/storageAccounts/<storage-account>
            /blobServices/default/containers/<container>
```

The wrapped scope is one resource ID. Assign at container scope rather than resource-group scope when only one container is needed. The application must use Entra-token authorization; this RBAC grant does not restrict someone using an independently authorized Shared Key or SAS.

## 8. Workload identity, federation, and delegation

| Scenario | AWS | GCP | Azure |
| --- | --- | --- | --- |
| Native VM identity | EC2 instance-profile role | Attached service account | System-assigned or user-assigned managed identity |
| Kubernetes workload | EKS Pod Identity or IAM roles for service accounts (IRSA) | Workload Identity Federation for GKE | Microsoft Entra Workload ID for AKS |
| External CI/CD or multicloud workload | OIDC federation to an IAM role through STS | Workload Identity Federation: direct resource access or service-account impersonation | Federated identity credentials on a supported app or user-assigned managed identity |
| Temporary delegation | STS `AssumeRole` | Service-account impersonation and short-lived credentials | Supported token issuance/federation flows; not a general `AssumeRole` clone |

### Trust is a separate security review

- **AWS:** Constrain the role trust policy; for cross-account assumption, the caller generally needs permission to call `sts:AssumeRole` and the target role must trust it. Use external IDs where appropriate for third-party confused-deputy protection.
- **GCP:** `roles/iam.serviceAccountUser` permits acting as/attaching a service account in supported workflows; it is not equivalent to `roles/iam.serviceAccountTokenCreator`, which permits token creation. Workload federation commonly uses `roles/iam.workloadIdentityUser` for the impersonation path. Prefer direct federated resource access where supported and suitable.
- **Azure:** A managed identity is a service principal whose credentials Azure manages. System-assigned identities follow the resource lifecycle; user-assigned identities have an independent lifecycle and can be shared. Sharing one identity also shares its privileges.
- **All:** Restrict federation issuer, audience, subject, and mapped attributes to the intended tenant/repository/workload/environment. An unconstrained trust relationship defeats an otherwise narrow permissions policy.

**Prefer short-lived, automatically refreshed credentials.** Keyless authentication removes static-secret handling, not credential theft risk: stolen tokens remain useful until expiry or effective revocation. If a legacy integration requires long-lived credentials, document the exception, store them securely, rotate them, monitor use, and plan removal.

## 9. Conditions, ABAC, and sign-in controls are different tools

| Control | AWS | GCP | Azure |
| --- | --- | --- | --- |
| Request-time authorization conditions | Policy `Condition` with service/global condition keys | IAM Conditions using CEL on supported bindings and attributes | Role-assignment conditions for supported actions |
| Attribute-based authorization | Principal/session/resource tags, where supported | Resource tags and supported request/resource attributes | Azure ABAC attributes, where supported |
| Human authentication/session controls | IdP and IAM Identity Center controls; IAM MFA conditions where applicable | IdP controls; context-aware access for supported access paths | Entra Conditional Access |
| Network restrictions | Service/network controls and supported IAM context keys | Service/network controls, Access Context Manager and VPC Service Controls where applicable | Service firewalls/private endpoints and applicable Conditional Access controls |

**Entra Conditional Access is not the Azure equivalent of an AWS IAM `Condition`.** It evaluates identity, device, risk, and other signals for supported authentication/access scenarios; it does not replace resource authorization. Workload coverage differs from human coverage.

There is no universal "time/IP restrictions: yes" equivalence. Verify the action, service, principal type, attribute availability, private-endpoint behavior, and licensing. Protect tags/attributes used in ABAC so a principal cannot relabel itself or a resource to gain access.

## 10. Cross-boundary access

| Cloud | Common patterns | Design caution |
| --- | --- | --- |
| AWS | Assume a target-account role; supported resource-policy grants for direct cross-account access | Evaluate caller-side permissions and target-side trust/resource authorization; SCPs, RCPs, and KMS policies can still matter |
| GCP | Bind a principal from another project or an external identity pool to the target resource | A service account's home project does not automatically grant target-project permissions; organization constraints can restrict external principals |
| Azure | Assign a same-tenant principal across subscriptions; use B2B/external-identity or Azure Lighthouse patterns for supported cross-tenant scenarios | A foreign-tenant object ID is not automatically a valid principal in the resource tenant; directory and resource authorization must both be designed |

Federation establishes trust and credentials, not blanket authorization. Record the owner, intended scope, expiry/review date, and revocation procedure for every external trust relationship.

## 11. Governance and privileged access

| Objective | AWS | GCP | Azure |
| --- | --- | --- | --- |
| Restrict broad administration | SCPs, supported RCPs, permissions boundaries | IAM deny policies and supported PAB policies | RBAC separation, Azure Policy, supported deny assignments |
| Restrict resource configurations | Relevant SCP conditions; AWS Config detection/remediation | Organization Policy constraints | Azure Policy effects such as deny, audit, and remediation |
| Time-bound elevated access | Federated temporary roles plus an approval/broker workflow | Privileged Access Manager entitlements | Entra Privileged Identity Management (PIM) eligible roles |

These are **not one-to-one policy translations**. Organization Policy and Azure Policy govern supported resource configurations; they are not substitutes for every IAM deny requirement. AWS Config detection is not synchronous authorization enforcement.

Do not use Azure Blueprints for new designs. The reviewed documentation schedules retirement for **January 31, 2027**, with phased retirement beginning July 31, 2026. Prefer Azure Policy, IaC, deployment stacks, and template specs as appropriate.

## 12. Audit logging: defaults do not mean full coverage

| Evidence | AWS | GCP | Azure |
| --- | --- | --- | --- |
| Resource-management changes | CloudTrail management events | Cloud Audit Logs Admin Activity | Azure Activity Log |
| Stored-data access | CloudTrail data events for supported resources | Cloud Audit Logs Data Access | Service-specific resource logs |
| Identity sign-in / directory changes | IdP / Identity Center and relevant CloudTrail records | IdP / Cloud Identity / Workspace and federation-specific records | Entra sign-in and audit logs, separate from Activity Log |
| Important defaults | Event history provides 90 days of regional management events; trails/event data stores default to management, not data events | Admin Activity and System Event logs are always generated; Data Access is disabled by default except BigQuery | Activity Log is collected by default and retained 90 days; resource logs require diagnostic settings |

**Coverage caveats:**

- Configure AWS trails or event data stores for durable centralized coverage and explicitly select required data events.
- GCP Data Access includes data operations and some metadata/configuration reads. Public/unauthenticated access has documented logging limitations; do not assume every object read is recorded.
- Azure Activity Log typically records changes/actions, not read operations. It is **not a comprehensive authentication/authorization audit log**; ARM requests rejected before an operation starts can produce no Activity Log entry.
- Verify each service's supported event categories, logging destination, retention, redaction, ingestion delays, and cost. Separate log administration from workload administration and protect exported evidence.

## 13. Approximate role mapping: validate permissions, not names

| Intent | AWS | GCP | Azure | Caveat |
| --- | --- | --- | --- | --- |
| Broad administration | `AdministratorAccess` managed policy attached to an identity | Basic `roles/owner` | Azure RBAC `Owner` | None is an organization-wide/root/directory-admin equivalent; applicable guardrails still constrain access |
| Broad read-only access | `ReadOnlyAccess` managed policy | Basic `roles/viewer` | Azure RBAC `Reader` | Data access differs substantially; read-only can expose sensitive information |
| Compute administration | `AmazonEC2FullAccess` managed policy | `roles/compute.admin` | `Virtual Machine Contributor` | Dependencies such as networking, identity attachment, disks, and keys differ |
| Object read/list | Scoped S3 policy; `AmazonS3ReadOnlyAccess` is broader | `roles/storage.objectViewer` | `Storage Blob Data Reader` | Apply at the narrow resource scope and check encryption/service-specific requirements |

AWS examples are **policies**, GCP examples are **roles**, and Azure examples are **RBAC role definitions**. GCP basic Owner/Editor/Viewer roles are broad; prefer predefined or carefully maintained custom roles. Built-in/managed roles can evolve, so review definitions and permission drift rather than assuming they are frozen.

## 14. Staff-engineer design and validation checklist

1. **Define boundaries first:** production/nonproduction, ownership, compliance, shared services, and blast radius; then choose hierarchy and assignment scopes.
2. **Centralize workforce identity:** use IdP-managed groups, federation, MFA, joiner/mover/leaver automation, and separately protected emergency-access identities.
3. **Use workload-specific identities:** avoid shared identities across unrelated applications; prefer managed/federated, short-lived credentials.
4. **Separate permissions from delegation:** review policy grants and the ability to assume, impersonate, attach, or modify a privileged identity.
5. **Start narrow:** assign at bucket/container/resource scope when possible. Use groups for human access; do not assume AWS IAM groups work for federated role sessions.
6. **Control escalation paths:** permission to edit policies, assign roles, pass/attach identities, obtain keys, or change federation can be more powerful than the apparent application role.
7. **Add independently administered guardrails:** cover public exposure, external trust, static credentials, sensitive regions, and log protection using mechanisms supported by each service.
8. **Manage policies as code:** peer review, concurrency-safe updates, ownership, drift detection, and explicit expiry/approval for exceptions.
9. **Validate effective access, not just configuration:**
   - Positive: the workload can read/list the intended bucket or container.
   - Negative: it cannot write/delete, read another boundary, or assign itself more access.
   - Trust: an unintended repository, tenant, subject, or workload cannot exchange credentials.
   - Inheritance: an ancestor grant or secondary role has not defeated the intended restriction.
   - Guardrails: the operation stays blocked despite a broad grant where that is the requirement.
10. **Operate the lifecycle:** inspect actual audit records, exercise revocation and emergency access, review unused privileges, and account for eventual consistency and token/cache lifetimes.

Use AWS IAM Access Analyzer and policy simulation where supported; GCP Policy Troubleshooter / Policy Analyzer; and Azure Check access / role-assignment inspection. These tools have coverage limits and do not replace real positive and negative API tests.

**Bottom line:** Carry security objectives across clouds, not role names or policy syntax. The correct design combines narrow grants, constrained trust, independent guardrails, and verified operational evidence.
