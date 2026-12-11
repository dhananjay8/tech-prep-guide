# Azure Security, IAM, and Governance

## 1. Azure's resource and identity building blocks

### Resource hierarchy

```text
Identity plane:
Microsoft Entra tenant -> Users, groups, application objects, service principals

Resource governance plane associated with that tenant:
Tenant root management group
   -> Optional child management group(s), which may nest
        -> Subscription(s)
             -> Resource group(s)
                  -> Resource(s), including service-specific child resources

Subscriptions can sit directly under the tenant root management group.
```

| Level | What it actually is | Primary purpose |
|---|---|---|
| Tenant | A Microsoft Entra ID directory with a tenant/directory ID | Identity and authentication boundary; not itself one of the four ordinary Azure RBAC resource scopes |
| Tenant root management group | The single top management group for the directory's resource hierarchy; its group ID equals the tenant ID | All management groups/subscriptions roll up here; distinct from the directory object and from root scope `/` |
| Child management group | A policy/RBAC container above subscriptions | Govern descendants consistently; each management group/subscription has one parent in the tree |
| Subscription | A resource provisioning and cost/quota boundary associated with exactly one Entra tenant at a time | Holds resource groups; multiple subscriptions can trust the same tenant; billing ownership is a separate relationship |
| Resource group | A logical container and RBAC scope for related resource lifecycles | A resource-group-scoped resource belongs to one resource group at a time; supported resources can be moved subject to service restrictions |
| Resource | An individual deployed service (VM, Storage Account, Function App, VNet, and so on) | The actual unit of compute/storage/networking being billed and operated |

- A tenant can exist without Azure subscriptions. Each subscription trusts one tenant for identity; this does **not** mean the tenant is its billing account or that identities belong to a resource group.
- Child management groups are optional; the root management group anchors the management-group hierarchy. Configure the default placement and onboarding controls for new subscriptions rather than assuming they enter the workload branch automatically.
- Resource groups are real authorization scopes, but **not automatic network or tenant-isolation boundaries**. Resources in different groups can communicate when network and authorization rules permit it.
- Most workload resources live in resource groups; supported resource types such as policy definitions and role assignments can exist at higher scopes. Do not claim every ARM resource must be inside a resource group.
- **Placement is separate from governance:** a resource group has a metadata location, but its resources can span Regions. A VNet is regional; its subnets are not pinned to individual AZs. Zonal placement is configured on supported resources, not on the resource group.
- **Billing is separate:** an MCA billing account uses billing profiles/invoice sections to organize subscription charges; EA uses a different billing hierarchy. Billing roles and Azure RBAC roles do not automatically grant each other's privileges.
- **Q: Does deleting a subscription delete the tenant?** **A:** No. Cancellation/deletion follows the subscription's lifecycle; the directory and other associated subscriptions remain independent.
- **Q: Can a subscription belong to two management groups or two tenants at once?** **A:** No. It has one parent management group and one associated Entra tenant at a time. Changing directory is a migration, not merely an OU-style move.
- **Q: Does moving a subscription to another management group move VMs to another Region?** **A:** No. It changes inherited policy/RBAC, not resource placement; evaluate access and compliance impact before moving it.

### RBAC inheritance: access flows downward only

| Role assignment scope | Where its granted permissions apply |
|---|---|
| Management group, including tenant root group | That group and descendants, for the actions/data actions granted by the role |
| Subscription | That subscription and its resource groups/resources |
| Resource group | That group and its resources |
| Resource | That resource and applicable child-resource scopes |

- Assignments **inherit downward only**, not upward or to siblings. Their effect depends on the role's permissions; a Reader assignment is not permission to manage every descendant.
- The special root scope `/` is distinct from the tenant root management group's resource ID. An Entra Global Administrator can explicitly elevate to **User Access Administrator at `/`**, then assign Azure roles across the associated hierarchy; remove elevated access afterward.
- Common roles that grant role-assignment management are **Owner**, **User Access Administrator**, and **Role Based Access Control Administrator**. Specialized/custom roles can also grant it through `Microsoft.Authorization/roleAssignments/write`, subject to assignment conditions and scope.
- `Contributor` alone cannot assign Azure RBAC roles. It may still have powerful operations such as listing storage keys; lack of role-assignment permission is not equivalent to harmless access.
- **Q: A user is Contributor on the subscription and Reader on one resource group. Are they read-only in that group?** **A:** No. Grants are additive; the narrower Reader assignment cannot remove inherited Contributor permissions.
- **Q: Can a team with only Contributor grant another teammate access?** **A:** No. The acting principal needs a role permitting role-assignment management at the target scope or an ancestor; check conditions on delegated access-management roles too.

### Identity objects: what they are and how they relate

Directory identities live in the **tenant**, not inside subscriptions/resource groups. A user-assigned managed identity additionally has an ARM resource representation.

| Object | What it is | Where it lives | Typically used for |
|---|---|---|---|
| User | A human security principal, including member/guest representations | Tenant | Interactive sign-in and role assignments |
| Group | A collection of members used for group-based access | Tenant | Assigning roles to a security group rather than individually |
| Application object (App Registration) | One app-identity blueprint: sign-in configuration, credentials/federation, requested API permissions | App's home tenant only | Defining an application's identity; not the direct Azure RBAC assignment target |
| Application service principal | Local representation of that application | Each tenant where the application is provisioned/consented | App authentication, local consent, and Azure RBAC assignments |
| Enterprise Application | Portal view used to manage service principals | Home or consuming tenant | SSO, consent, access, and sign-in configuration; not a second identity object |
| Managed identity | Azure-managed service principal with no associated application object | Tenant; user-assigned type also has a standalone ARM resource | Credential-free workload authentication; permissions still require authorization |
| Client ID (Application/App ID) | Identifies the app; shared by its service principals across tenants | Attribute, not a credential | Selecting the client in OAuth; a certificate, secret, or federated assertion proves identity |
| Object ID / principal ID | Identifies one directory object | Attribute of an application, user, group, or service principal | Azure RBAC targets the **service principal's** object ID, not the application object's ID |
| Tenant ID (Directory ID) | Identifies the directory | Attribute, not proof of identity | Selecting the tenant authority and identifying the token issuer's directory |

```text
Home tenant A:
Application object (client ID X; application object ID A1)
   -> Application service principal A (appId X; object ID A2)

Consuming tenant B, after provisioning/consent:
   -> Application service principal B (appId X; object ID B1)
        -> Local consent / Azure role assignments as required

An app has one application object and multiple tenant-local service principals.
Managed-identity and legacy service principals need not have an application object.
```

- Registering an app through the portal creates its application object and home service principal; creating an application through Microsoft Graph requires a separate service-principal creation step.
- Requested API permissions in an app registration are **not automatically granted**. Consent grants API permissions; Azure RBAC separately assigns resource roles. Microsoft Graph permissions do not imply access to a Storage Account.
- Deleting the application object also deletes its home service principal. Treat consuming-tenant consent/access cleanup explicitly rather than assuming all tenant-local objects and assignments share that lifecycle.
- **Q: Is Client ID the same as Object ID?** **A:** No. One app has a shared Client ID, while its application object and each tenant's service principal have different Object IDs. For Azure RBAC, use the target tenant's service-principal Object ID.
- **Q: Is Enterprise Application different from Service Principal?** **A:** No. It is the portal's service-principal management view, including for the home tenant; it is not limited to externally consumed apps.

### Managed identity: source association is not target authorization

| Property | System-assigned | User-assigned |
|---|---|---|
| Creation | Enabled on a supported Azure resource | Standalone `Microsoft.ManagedIdentity/userAssignedIdentities` ARM resource |
| Lifecycle | Tied to the source resource; deleting/recreating the source changes the identity | Independent; deleting a compute resource does not delete the identity |
| Sharing | Used by its one source resource | Can be associated with multiple supported resources; a resource may use multiple identities where supported |
| Directory object | Managed-identity service principal, no app registration | Managed-identity service principal, no app registration |
| Target permissions | Explicit role assignments or service-specific grants | Explicit role assignments or service-specific grants |

```text
Source VM/App Service -> associated managed identity -> Entra access token
                     -> target service checks identity + data role + network path
```

- Attaching an identity does not grant it Key Vault/Storage permissions. Grant the identity's principal ID the required target role at the narrowest supported scope.
- A same-tenant identity can access authorized targets in other subscriptions/Regions; subscription, Region, and tenant are different boundaries.
- Any code running on a source resource can potentially use that resource's managed identity. Control who can deploy code or attach a privileged user-assigned identity; sharing an identity also shares its effective privileges.
- **Q: Can a managed identity directly access another tenant's resource?** **A:** Not as that managed identity. Supported cross-tenant federation can exchange its token for a multitenant application's token; the destination then authorizes the application's local service principal, not the original identity.
- **Q: Recreating a VM leaves it unable to read Key Vault. Why?** **A:** A new system-assigned identity has a new principal ID; old role assignments do not authorize it. Re-grant access or deliberately use a separately managed user-assigned identity.

### The authorization association: principal + role + scope

- **Role definition:** reusable collection of permissions expressed as `Actions`, `NotActions`, `DataActions`, and `NotDataActions`. `AssignableScopes` controls where a role can be assigned; it grants nothing by itself.
- **Role assignment:** connects a principal Object ID to a role definition at a scope, optionally with a supported condition. One principal can have many assignments; one role definition can be reused for many principals/scopes.
- **Group association:** Azure RBAC grants can reach users through transitive security-group membership, unlike non-nestable AWS IAM groups. Microsoft Entra role-assignable groups have separate restrictions; do not assume every group type works identically.
- **Scope identifier:** use the ARM resource ID, such as `/subscriptions/{id}/resourceGroups/{name}`; it is not a tenant ID, client ID, or directory Object ID.
- **Control plane vs data plane:** Reader/Contributor/Owner do not automatically supply Blob or Key Vault data actions. Owner can assign a data role to itself, and some management roles can obtain service keys; account for these indirect access paths.
- **Q: A VM's managed identity is attached and has Reader on Storage. Why can't it read blobs?** **A:** Reader grants management-plane visibility, not Blob read data actions. Assign Storage Blob Data Reader at the required scope and verify network access.

### AWS mapping: useful analogies, not identical models

| Azure | Closest AWS concept | Important difference |
|---|---|---|
| Entra tenant | No single direct equivalent | AWS Organizations groups accounts; it is not a shared identity directory |
| Management group | Organization root / OU | Azure can inherit RBAC grants and Policy; AWS SCP/RCP inheritance supplies guardrails, not grants |
| Subscription | AWS account | AWS accounts also own their IAM users/roles; Azure principals live in the associated tenant |
| Resource group | AWS Resource Groups, as an organizational analogy only | Azure resource groups are lifecycle/RBAC scopes; AWS resource groups do not supply equivalent permission inheritance |
| Managed identity / service principal | IAM workload role / role session, as an access-pattern analogy | An AWS role includes trust and permission policies; Azure separates the directory principal from role-definition/scope assignments |

## 2. Authorization evaluation order and token acquisition internals

### The authorization decision, step by step

Use this as a troubleshooting model, **not a universal evaluation order**. ARM management requests and service data-plane requests follow different paths:

```text
Management request:
Client -> ARM -> token validation + applicable RBAC/deny checks
              -> applicable Policy effects / management locks
              -> resource provider

Data request:
Client -> service endpoint -> network rules + service authentication/authorization
                          -> Azure RBAC DataActions where supported,
                             or the service's configured authorization model
```

- Token validation checks the issuer, audience, expiry, and signature; successfully obtaining a token does not prove the principal has the target permission.
- For RBAC-integrated operations, a matching deny assignment blocks access; otherwise an applicable assignment must grant the action and satisfy its condition. A failed condition on one assignment does not cancel another valid grant.
- Azure Policy governs supported configuration/admission and service-specific policy modes; an ordinary ARM Policy `deny` is not a per-request authorization gate for every Blob/Key Vault data read.
- Resource locks protect management operations, not data-plane reads/writes. Network access is independent; blocked requests may time out or receive service-level errors such as HTTP 403, not only fail at transport.
- **Q: A deployment passes RBAC but fails Policy. Is the role wrong?** **A:** Not necessarily. The principal may be authorized to deploy while the requested configuration violates an inherited Policy assignment; fix the configuration or use the approved exemption process.

### Token acquisition mechanics

- **Managed identity:** use the Azure Identity SDK and the hosting platform's token endpoint. VMs use IMDS; App Service/Functions expose a platform-specific local endpoint. **AKS Workload ID uses projected service-account tokens and federation**, not the VM IMDS flow. Access tokens are short-lived, with no refresh token; cache them and renew through the supported platform/SDK.
- **Client credentials flow (service-to-service with a registered app):** the app authenticates to Entra's token endpoint with its client ID and a secret or certificate, requesting `.default` scope; Entra returns an access token with application permissions, again with no user context.
- **Authorization code flow with PKCE:** redirect the user to Entra, then exchange the authorization code with the PKCE verifier. Public clients do not use a client secret; confidential clients also authenticate themselves. Request `openid` for an ID token and `offline_access` for a refresh token. Refresh-token lifetime is normally 24 hours for SPAs and 90 days for most other scenarios; revocation and sign-in policies can require earlier reauthentication.
- **Workload identity federation (CI/CD, Kubernetes):** the external system's own short-lived OIDC token is exchanged for an Entra access token via a federated credential trust relationship, with no client secret stored on either side.
- **Q: Why doesn't a managed identity get a refresh token?** **A:** The platform handles its credentials. The workload renews access tokens through the hosting platform or federation flow rather than storing a separate refresh credential.
- **Q: What's the practical difference between an access token and an ID token?** **A:** The access token authorizes calls to a specific API/resource (its audience is that API); the ID token establishes who the user is for the calling application itself (its audience is the client app). Sending an ID token to an API as if it were an access token is a common, incorrect shortcut that happens to work by accident on some APIs and fails unpredictably on others.

## 3. Microsoft Entra ID vs. Azure RBAC vs. Azure Policy

| Mechanism | Governs | Scope | Grants access? |
|---|---|---|---|
| Microsoft Entra roles | The directory itself: users, groups, domains, app registrations | Tenant, administrative unit, or an individual object | Yes, over directory objects |
| Azure RBAC | Azure resources (VMs, storage, Key Vault, and so on) | Management group, subscription, resource group, or resource | Yes, over resources at the assigned scope |
| Azure Policy | What configurations resources are allowed to have, regardless of who made the change | Management group, subscription, or resource group | No; it audits, denies, or remediates configurations |

- Azure and Microsoft Entra roles do not automatically span each other: a Global Administrator does not get Azure resource access by default. Elevating "Access management for Azure resources" grants that administrator **User Access Administrator at root scope `/`**, an explicit, auditable bridge into resource access management.
- Azure Policy complements RBAC rather than substituting for it: RBAC decides who can act; Policy decides what is allowed to exist, independent of who made the change. Start new policy assignments in audit mode before moving to deny/enforce.
- **Q: Can Azure Policy replace authorization?** **A:** No. RBAC grants resource permissions; Policy evaluates configuration. A remediation template can deploy role assignments if its identity is authorized, so review remediation privileges too. Some services also have their own data-plane authorization models.
- **Q: Why can a Global Administrator still lack Azure resource access?** **A:** Entra roles and Azure RBAC are separate systems. The administrator needs an appropriate Azure role assignment; if none exists, explicit elevation can grant User Access Administrator at `/` to recover access. The Entra role alone does not supply resource permissions.

## 4. Privileged Identity Management (PIM)

- PIM provides just-in-time, time-bound role activation (for Entra roles, Azure resource roles, and PIM for Groups) with approval workflows, MFA enforcement, justification capture, and access reviews, instead of standing privileged access.
- Make privileged Entra and Azure roles PIM-eligible rather than permanently assigned; alert on elevation events and review eligible-role membership periodically.
- **Q: Does PIM replace the need for Conditional Access?** **A:** No. PIM controls when and how a privileged role becomes active; Conditional Access controls the conditions (device, location, risk signal) under which sign-in and resource access are allowed. They are complementary controls, not substitutes.

## 5. Management groups and landing zones

```text
Tenant root management group
   -> Platform management group (identity, connectivity, management subscriptions)
   -> Landing zone management group
         -> Archetype management groups (for example "corp", "online")
               -> Workload subscriptions
   -> Sandbox management group
```

- Keep the management group hierarchy reasonably flat (roughly three to four levels); use it to apply Azure Policy and RBAC consistently to groups of subscriptions with the same security/compliance/connectivity needs, not to mirror your org chart.
- A platform management group centralizes common platform policy and role assignments (identity, connectivity, management/monitoring); landing zone management groups group workload subscriptions by the archetype of connectivity, compliance, and feature requirements they share.
- A sandbox management group gives teams an unstructured space (prototypes, personal subscriptions) without exposing landing zone-governed environments to that experimentation.
- Subscription democratization (letting workload teams own and operate their subscription within platform-set guardrails) relies on policy and RBAC inherited from the management group hierarchy, not on the workload team re-implementing governance per subscription.
- **Q: Should management groups map directly to the company's org chart?** **A:** No. Map them to shared policy/compliance/connectivity requirements; a deep hierarchy mirroring org structure makes policy assignment and auditing harder, not easier.

## 6. Key Vault and secrets

- Key Vault stores secrets, keys, and certificates; access is authorized through Azure RBAC (or the older access-policy model) plus network controls (firewall rules, Private Endpoint).
- Workloads should authenticate to Key Vault using a managed identity or Workload ID (AKS), not an embedded client secret; retrieve secrets at startup/refresh time rather than baking them into images or source control.
- Plan rotation deliberately: who rotates a secret, how dependent services pick up the new version, and what the fallback is if rotation fails partway through.
- **Q: Does deleting a Key Vault immediately destroy its secrets?** **A:** With soft-delete (the default/required behavior for most new vaults) and optional purge protection, a deleted vault or secret is recoverable for a retention period rather than destroyed immediately; purge protection prevents permanent deletion before that period elapses.

## 7. Defender for Cloud vs. Microsoft Sentinel

| | Microsoft Defender for Cloud | Microsoft Sentinel |
|---|---|---|
| Role | Cloud security posture management (CSPM) plus workload protection | Cloud-native SIEM/SOAR |
| What it does | Continuously assesses configuration against a benchmark, produces a Secure Score, and detects threats on protected workloads (VMs, storage, SQL, containers, and more) | Ingests and correlates signal from many sources (identity, endpoint, network, Defender for Cloud, custom) into incidents for investigation and automated response |
| Scope | Per-workload/per-resource posture and threat detection | Cross-source correlation and investigation |

- They are complementary: Sentinel can ingest supported Defender for Cloud security alerts and correlate them with identity/network signals. Posture recommendations and Secure Score do not automatically become incidents merely by enabling the alert connector.
- Defender for Cloud does not replace a SIEM's cross-source correlation; Sentinel does not scan workloads for misconfigurations itself. State both roles explicitly rather than treating either as a complete security operations answer alone.
- **Q: If Defender for Cloud is enabled, is a SIEM still needed?** **A:** For centralized correlation across identity, network, endpoint, and multi-cloud signals, plus a durable investigation workflow and automated playbooks, yes. Defender for Cloud alone does not correlate across those other signal sources.

## 8. Azure Policy effects and initiatives

| Effect | Behavior |
|---|---|
| `audit` / `auditIfNotExists` | Flags non-compliant resources without blocking them |
| `deny` | Blocks a non-compliant resource from being created/updated |
| `modify` | Adds, updates, or removes a property on a resource during creation/update |
| `deployIfNotExists` | Deploys a related resource (for example a diagnostic setting) if one does not already exist |
| `denyAction` | Blocks a specific action (for example deletion) on existing resources |

- Group definitions into an **initiative** and assign at the required scope. Assignment applicability inherits downward, subject to exclusions/exemptions; a definition alone enforces nothing.
- Start enforcement with `audit`/`auditIfNotExists` to understand impact before moving to `deny`, especially for a new initiative applied broadly.
- **Q: Does `deployIfNotExists` run as the requesting user?** **A:** No. It runs using the policy assignment's own managed identity, which must be granted the permissions needed to create the remediation resource; this is a common reason a remediation task fails with an authorization error even though the triggering user has sufficient rights.

## 9. Network and identity perimeter together

- Public access restriction, approved Private Endpoint connections, controlled egress, and flow monitoring are network controls; they complement identity authorization and do not replace it. A resource reachable only over a Private Endpoint still needs correct RBAC/resource-policy authorization for the caller.
- Secure the software supply chain alongside infrastructure controls: protected branches, reviewed IaC, secret scanning, dependency/container scanning, image signing/provenance, and admission policy at deploy time.
- **Q: If a resource is only reachable via Private Endpoint, is authorization still required?** **A:** Yes. Network reachability and resource authorization are independent; a caller on the private network still needs a valid identity and sufficient RBAC/resource-level permission to access the resource's data plane.

## 10. Tenant and subscription isolation for cross-boundary workloads

- **Subscription is not tenant:** subscriptions bound resource ownership/billing; a Microsoft Entra tenant bounds identity. Same-tenant cross-subscription role assignments do not automatically establish cross-tenant trust.
- **Same tenant:** grant the workload identity a narrowly scoped destination data-plane role; separately validate network reachability and destination-service support.
- **Cross-tenant Event Grid delivery:** configure a user-assigned identity, federation to a multitenant Entra application, and the application's service principal/role in the destination tenant. Enable the supported cross-tenant delivery mode; a source managed identity alone is insufficient.
- **Cross-region:** evaluate latency, residency, transfer/service charges, and recovery independently. Add explicit durable storage if replay is required; an extra topic hop is not a DR copy.
- **Q: Why use a managed identity instead of a shared access key for cross-subscription delivery?** **A:** A managed identity is scoped, auditable through Entra sign-in/role-assignment logs, and avoids a long-lived secret that must be stored and rotated manually; a shared key grants broad access to anyone who holds it and is harder to audit per caller.

## 11. Azure RBAC evaluation logic

- Azure RBAC grants are **additive** across applicable scopes and group memberships. Each assignment contributes its granted actions only when its conditions are satisfied; a narrower role cannot subtract an ancestor's grant.
- `NotActions` and `NotDataActions` subtract permissions from **that role definition**, not from other roles. They are not explicit Deny statements.
- **Azure deny assignments** are a separate mechanism used by managed applications and deployment stacks. They override matching grants; generally available scenarios use platform-managed assignments, not freely authored customer Deny roles. Blob immutability is a separate service data-protection mechanism.
- **Azure ABAC (attribute-based access control)** adds conditions to a role assignment, scoped currently to Blob Storage, Data Lake Storage Gen2, and Queues: a condition can reference principal attributes (custom security attributes on the caller), resource attributes (container name, blob path, encryption scope), request attributes, or environment attributes, narrowing when an otherwise-granted role actually applies.
- For troubleshooting, enumerate the principal/group assignments at the resource and ancestors, inspect matching deny assignments, then check the correct management/data action and assignment conditions. Separately check Policy, locks, and network controls on the paths where they apply.
- **Q: Can you explicitly deny a user access with a standard Azure RBAC role assignment?** **A:** No. Remove/restructure the inherited grant or use a supported platform deny-assignment feature where appropriate; adding Reader or `NotActions` in another role does not revoke existing access.
- **Q: One Blob role assignment has a failing ABAC condition, but another grants the same read without a condition. Is the read blocked?** **A:** No, not by that failed condition. The unconditional assignment can still grant access unless a separate applicable restriction blocks it.
- **Q: What does an ABAC condition actually add that plain RBAC can't do?** **A:** It lets the same role (for example Storage Blob Data Reader) apply differently depending on runtime context — for example, granting read access only to blobs tagged with a matching project attribute — without creating a separate custom role per project.

## 12. Federation and workload identity patterns

| Pattern | Use case | Mechanism |
|---|---|---|
| Workload identity federation | CI/CD pipeline or external workload needs Azure access without a stored secret | OIDC token from the external IdP (GitHub Actions, GitLab, Kubernetes service account) exchanged for an Entra token via a federated credential on an app registration/managed identity |
| Workload ID (AKS) | Pod needs Azure access | Kubernetes service-account token federated to an Entra app/user-assigned managed identity |
| B2B guest access | External partner user needs access to specific resources | Entra ID invites the external identity as a guest, scoped via Conditional Access and RBAC |
| Multitenant app federation | Cross-tenant automated delivery (for example Event Grid cross-tenant) | Multitenant Entra app with a federated credential trust relationship between tenants |

- Federated credentials remove the need to store and rotate a client secret for machine-to-machine or CI/CD authentication: the external system proves its identity via a short-lived OIDC token, and Entra exchanges that for a scoped Azure access token.
- Scope federated credential trust narrowly (specific repository, branch/environment, or subject claim), not to an entire organization; an overly broad subject claim lets any workflow in that scope impersonate the identity.
- **Q: Why prefer workload identity federation over a client secret for a CI/CD pipeline?** **A:** A client secret is a long-lived credential that must be stored, rotated, and can leak; federation exchanges a short-lived, narrowly-scoped token per run with no secret to store, and the trust relationship itself is auditable and revocable independent of any secret rotation schedule.

## 13. Hard Azure security and governance gotchas

### RBAC and Entra
- Role assignments are capped at 5,000 per subscription (including subscription/resource-group/resource scopes, excluding management-group-scope and eligible/future-scheduled assignments) and 500 per management group; a platform that assigns roles per-resource per-team can hit this ceiling faster than expected at scale.
- Custom roles are capped at 5,000 per tenant; sprawling one-off custom roles per team is a common way to approach this limit unnecessarily instead of reusing parameterized roles or ABAC conditions.
- PIM role activation duration is bounded to 1-24 hours per policy; a "permanent" eligible assignment still requires activation each time, and reauthentication (MFA) is commonly required within a 10-minute window of activation.

### Policy and management groups
- Azure Policy assignments at management group scope cover descendants subject to exclusions/exemptions, but propagation and compliance evaluation are not instantaneous. Test in `audit` mode at a narrow scope before broadening.
- Management group hierarchy depth is capped at the root level plus 6 levels (not counting the subscription level itself); a hierarchy that tries to mirror a deep org chart will hit this ceiling.
- A policy `deployIfNotExists` remediation task uses the assignment's managed identity; missing target permissions produce failed remediation/deployment operations. Inspect those errors and compliance results rather than treating successful assignment creation as successful remediation.

### Key Vault and secrets
- A Key Vault access policy (the older model) grants vault-wide permissions per principal; Azure RBAC for Key Vault data plane allows finer scoping (per key/secret/certificate) but the two models should not be mixed on the same vault without understanding which one is authoritative.
- Soft-deleted vaults/secrets still count toward naming uniqueness; a quick delete-and-recreate of a vault with the same name can fail until the soft-delete retention period elapses or the vault is purged.

## 14. Staff-level interview sound bites

- "Azure RBAC grants are additive; conditions narrow an assignment, not other grants. Deny assignments, Policy, locks, and network rules are distinct controls."
- "The tenant owns identities; the management-group tree governs resources. A role assignment connects a principal, role definition, and scope."
- "Attaching a managed identity supplies a credential-free authentication path, not permission to read the target service."
- "PIM doesn't replace Conditional Access — PIM is about *when* a privileged role is active, Conditional Access is about the *conditions* under which any sign-in is allowed at all."
- "Management groups exist to apply Policy and RBAC consistently, not to mirror the org chart — if you're going past four or five levels, you're probably modeling reporting lines instead of governance boundaries."
- "ABAC on Blob Storage lets one role definition behave differently per request context — it's the difference between 'can read blobs' and 'can read blobs tagged for their own project.'"
- "A Key Vault reachable only over a Private Endpoint is not automatically authorized — network reachability and RBAC are two separate gates that both have to open."

## 15. Quick reference: IAM and governance limits

| Limit | Value |
|---|---|
| Role assignments per subscription | 5,000 (excludes management-group scope and eligible/future assignments) |
| Role assignments per management group | 500 |
| Custom roles per tenant | 5,000 |
| Management group hierarchy depth | Root + 6 levels (subscription level excluded) |
| Management groups per tenant | 10,000 |
| PIM activation duration | 1-24 hours, configurable per role policy |

Treat these as interview-grade approximations; verify exact current values in Microsoft Learn service-limits documentation before quoting them in a production design.
