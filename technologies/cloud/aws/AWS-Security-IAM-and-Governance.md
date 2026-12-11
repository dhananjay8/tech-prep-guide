# AWS Security, IAM & Governance — Staff/Principal Interview Deep Dive

## 1. AWS resource and identity building blocks

### Governance hierarchy: containers, not identities

```text
AWS Organization (optional; administered by its management account)
   -> Organization root
        -> OU(s), optionally nested
             -> AWS account(s)
                  -> Account-owned IAM identities and service resources

Accounts can sit directly under the root; standalone accounts need no Organization.
```

| Building block | Purpose | Association / boundary |
|---|---|---|
| Organization | Central account governance and consolidated billing | One management account; member accounts belong to at most one Organization |
| Organization root | Top container for OUs/accounts and policy attachments | One per Organization; **not** an AWS account root user |
| Organizational unit (OU) | Group accounts with shared controls | An OU has one parent root/OU; an account has one parent root/OU; OUs can nest |
| Management account | Administers the Organization and pays consolidated charges | Still an AWS account; keep workloads out because SCPs do not restrict its principals |
| Member account | Owns identities/resources and provides a security/billing isolation boundary | Includes workload, security, and delegated-administrator accounts; delegation does not exempt an account from SCPs |
| Service resource | A bucket, table, function, instance, key, and so on | Owned by an account; location, resource hierarchy, sharing, and authorization depend on the service |
| Region / Availability Zone | Physical placement and failure domains | Not OU/IAM containers: an account can operate in many Regions; a Region has multiple AZs |

- **Placement is a separate axis:** IAM users/roles are account-scoped and not recreated per Region. A VPC is regional; each subnet belongs to one VPC and one AZ. Other resources may be regional, zonal, or global.
- **AWS Resource Groups and tags are organizational tools, not Azure-style RBAC scopes.** Grouping resources does not automatically grant or inherit access; use supported resource ARNs and policy conditions.
- **Q: Is an AWS account the same thing as an IAM user?** **A:** No. The account owns resources, users, and roles; a user or role session is an identity acting within or across account boundaries.
- **Q: Does moving an account to another OU change its IAM roles or move its resources?** **A:** No. It changes inherited Organization controls, which can change effective access; account ownership and resource placement remain unchanged.

### Identity objects and their associations

| Object | What it is | Important association |
|---|---|---|
| Account root user | The privileged identity of an AWS account | Distinct from the Organization root; protect for exceptional account tasks, not daily use |
| IAM user | An account-local identity that can have long-lived credentials | Receives direct policies and policies from its IAM user groups |
| IAM user group | A collection of IAM users for shared policy attachments | Users can join multiple groups; groups cannot contain roles or other groups and cannot be a policy `Principal` |
| IAM role | A persistent account-local identity without standard long-lived credentials | Trust policy controls who may assume it; permissions policies control what its sessions may do |
| Role session | A temporary assumed-role principal | STS credentials contain an access key ID, secret access key, and session token; one role can have many sessions |
| AWS service principal | An AWS service identity, such as `lambda.amazonaws.com` | Can be trusted to assume a service role; not an Entra-style per-tenant service-principal object |
| Instance profile | A container that associates an IAM role with EC2 | Contains at most one role; the same role/profile can support multiple instances |
| Identity Center user/group | Workforce identity in Identity Center's identity source | Not an IAM user/group in every account; access uses account assignments and IAM role sessions |
| Permission set | A reusable template for workforce permissions | Assign **user/group + permission set + target account**; Identity Center provisions a corresponding IAM role in that account |

```text
Workforce:
IdP user/group -> Identity Center account assignment -> provisioned IAM role
              -> temporary role session -> AWS API

EC2 workload:
Instance -> instance profile -> IAM role (trusts EC2) -> temporary credentials
         -> resource API (authorized by policies, not by the profile itself)
```

- Lambda uses its execution role directly; ECS separates the **task role** (application AWS calls) from the **task execution role** (agent operations such as image pulls/log delivery). Do not grant application permissions to the host/node role by default.
- `iam:PassRole` lets an authorized deployer pass an eligible same-account role to a service; it is **not** permission to assume that role. Review pass-role privileges together with resource create/update privileges.
- **Q: Does a trust policy grant the role access to S3?** **A:** No. Trust grants a path to assuming the role; the role's permissions and applicable resource/guardrail policies authorize S3 actions afterward.
- **Q: Can an IAM group be trusted by a cross-account role?** **A:** No. Trust a supported principal; give group members an identity policy allowing the relevant `sts:AssumeRole` call.
- **Q: Is a permission set itself a temporary role?** **A:** No. It is a template; Identity Center manages persistent IAM roles in assigned accounts, and users receive temporary sessions of those roles.

### Identifiers: account, identity, and resource

| Identifier | Meaning | Example / trap |
|---|---|---|
| Account ID | 12-digit identifier for an AWS account | `111122223333`; not a credential |
| ARN | Identifies a resource or principal | `arn:partition:service:region:account-id:resource`; some services omit Region/account fields |
| Role ARN | Identifies the persistent IAM role | `arn:aws:iam::111122223333:role/AppRole` |
| Role session ARN | Identifies an assumed-role session | `arn:aws:sts::111122223333:assumed-role/AppRole/run-1`; resource-policy evaluation distinguishes it from the role ARN |
| Account principal | Delegates authority to an account in a resource/trust policy | `arn:aws:iam::111122223333:root` means the account principal, not only its root user |

### Authentication vs authorization

| Question | Authentication | Authorization |
|---|---|---|
| Answers | "Who are you?" | "What are you allowed to do?" |
| AWS services | IAM, STS, Cognito, Directory Service | IAM policies, SCPs, RCPs, resource policies, permissions boundaries |
| Tokens/credentials | Password, access key, SAML assertion, OIDC token, session token | Policy Allow/Deny decisions |

Staff answer: authentication proves identity; authorization evaluates policy.

---

## 2. IAM Policy Evaluation Logic

For IAM users and role sessions, access is denied by default unless an applicable granting path allows it and all relevant restrictions permit it. **Policy evaluation is not an AND of every identity and resource policy.** Same-account and cross-account paths differ; the account root user has default privileges but remains subject to applicable restrictions.

### Request flow

```text
Authenticated principal + action + resource + request context
   -> Any applicable explicit Deny?                         -> DENY
   -> Applicable SCP/RCP ceilings permit the action? No     -> DENY
   -> A valid granting path exists? No                     -> DENY
        Same account: identity OR eligible resource-policy grant
        Cross account: caller-side AND resource-owner-side authorization
   -> Boundary/session restrictions for that path pass? No -> DENY
   -> Service-specific and endpoint-policy checks pass? No -> DENY
   -> ALLOW (network reachability is still a separate requirement)
```

Key rules:
- **Explicit Deny always wins**.
- **SCPs and RCPs do not grant permissions**; they limit maximum permissions.
- **Same account:** for many services, either an identity or resource policy can grant access; a resource policy does not have to contain an Allow merely because one exists.
- **Cross account:** direct resource access generally needs the caller's identity Allow plus the owner's resource-policy Allow. AssumeRole is a separate path: after assumption, calls use the target role's identity.
- Same-account grants directly to an IAM user ARN or role-session ARN can bypass **implicit** denies in identity/boundary/session policies; they never override an applicable **explicit** Deny. Grants to a role ARN remain limited by applicable boundary/session policies.
- IAM role assumption requires trust-policy authorization. KMS key policy must directly authorize use, enable IAM delegation, or support the applicable grant; an IAM Allow alone is insufficient without key-policy support.
- Absent boundary/session/endpoint policies are not missing-Allow failures. Apply only policies relevant to the principal, resource, and request path.
- **Q: A bucket policy allows my role session, but an applicable SCP explicitly denies the action. What wins?** **A:** The Deny. A direct session grant is not an escape from Organization guardrails or any applicable explicit Deny.

---

## 3. Policy Types Deep Dive

### Identity-based policies

Attached to users, groups, roles. Define what the principal can do.

- **Managed policy:** reusable policy object attachable to multiple users/groups/roles; AWS-managed and customer-managed policies differ in who maintains them.
- **Inline policy:** embedded in one user/group/role and shares that identity's lifecycle; not a reusable attachment.
- User grants combine direct policies with policies from all its IAM groups. A role has its own policies; assuming it does not inherit the caller's previous permission set.
- A role's trust policy is a separate resource-based policy, not one of its identity-based permissions policies.

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Action": ["s3:GetObject", "s3:PutObject"],
    "Resource": "arn:aws:s3:::example-bucket/*",
    "Condition": {
      "StringEquals": {"aws:RequestedRegion": "us-east-1"}
    }
  }]
}
```

### Resource-based policies

Attached to resources (S3 bucket, Lambda, SNS/SQS topic, KMS key, IAM role trust policy).

| Service | Resource Policy |
|---|---|
| S3 | Bucket policy |
| Lambda | Function policy |
| KMS | Key policy |
| SNS/SQS | Topic/Queue policy |
| API Gateway | Resource policy |

### Service Control Policies (SCPs)

- Attach to the Organization root, OUs, or accounts; require Organizations all-features mode and the SCP policy type enabled.
- Set a **principal-permissions ceiling**, distinct from an IAM permissions-boundary policy attached to a user/role.
- Restrict member-account IAM principals, including root users, but **not** management-account principals or service-linked roles. They do not constrain external principals merely because those principals access a member-account resource.
- Common uses: deny Regions, deny root actions, require MFA, enforce encryption.

### Resource Control Policies (RCPs)

- Attach to the Organization root, OUs, or accounts; require all-features mode and the RCP policy type enabled.
- Restrict access to supported **resources** in member accounts, including access by external principals; do not cover management-account resources.
- Complement SCPs (which constrain principals); service/action support must be checked, not assumed.

### Permissions boundaries

Attached to IAM users/roles to cap **identity-policy grants**, not to grant permissions. Same-account direct resource grants have the principal-specific exceptions described above.

```text
Identity-policy path = Identity policies ∩ Permissions boundary (if present)
```

### Session policies

Passed when assuming a role or federating, further restricting the resulting session.

```text
Role identity-policy path = Role policies ∩ Boundary (if present) ∩ Session policy (if passed)
```

Applicable SCPs/RCPs and explicit denies still constrain these paths.

---

## 4. Cross-Account Access and AssumeRole

```text
Account A (Caller)                          Account B (Target)
   │                                              │
   │  STS:AssumeRole(CrossAccountRole) ----------▶│
   │                                              │
   │                    Trust policy: allow Account A?
   │                    Caller identity policy: allow sts:AssumeRole?
   │◀──────────────── STS temp creds ─────────────│
   │
   │  Use temp creds to call services in Account B
   ▼
Actions evaluated as the target role session:
role permissions + applicable B SCPs + resource-owner RCPs + other applicable policies
```

### Trust policy vs IAM policy

| Policy | Where | Purpose |
|---|---|---|
| **IAM policy on caller** | Caller identity | Grants permission to call `sts:AssumeRole` |
| **Trust policy on target role** | Target role | Specifies who is allowed to assume the role |

For **cross-account AssumeRole**, both must align. In the same account, directly trusting an IAM user can grant assumption without a separate identity Allow, subject to applicable restrictions.

- The caller's original S3/DynamoDB permissions do not carry into the target role session. For a resource in a third account, re-evaluate cross-account authorization for that session and the third account.

### ExternalId for third-party access

```json
"Condition": {
  "StringEquals": {"sts:ExternalId": "vendor-123"}
}
```

Use `ExternalId` when a third party assumes a role in your account to prevent the **confused deputy problem**.

---

## 5. Federation Patterns

### SAML federation

```text
User -> Enterprise IdP (Okta/ADFS/Azure AD)
   │
   └── IdP authenticates user
   └── IdP sends SAML assertion to AWS STS
   └── STS:AssumeRoleWithSAML
   └── Temporary AWS credentials issued
```

### OIDC / web identity

```text
User -> Google/Auth0/Cognito
   │
   └── OIDC provider returns JWT
   └── AWS STS:AssumeRoleWithWebIdentity
   └── Temporary AWS credentials issued
```

### IAM Identity Center (successor to AWS SSO)

- Centralized portal for workforce access.
- External workforce IdP federation uses SAML 2.0; CLI sign-in uses Identity Center's OAuth/OIDC capabilities.
- Maps users/groups through permission-set/account assignments to Identity Center-managed IAM roles; sessions are temporary, the roles are not.

---

## 6. AWS KMS and Envelope Encryption

### KMS key types

| Type | Scope | Use |
|---|---|---|
| **AWS managed key** | Created automatically per service | aws/s3, aws/dynamodb, etc. |
| **Customer managed key (CMK)** | Created by you | Full control, cross-account, rotation |
| **AWS owned key** | AWS-managed, not in your account | Default for some services |
| **Multi-Region key** | Same key material across Regions | Global data encryption |

### Envelope encryption with S3 SSE-KMS

```text
1. S3 requests KMS GenerateDataKey
2. KMS creates:
      - Plaintext data key (DEK)
      - Encrypted data key (EDEK) sealed under KMS key
3. S3 encrypts object with DEK, then discards plaintext DEK
4. S3 stores object + EDEK as metadata

Decryption:
1. S3 sends EDEK to KMS Decrypt
2. KMS returns plaintext DEK
3. S3 decrypts object, discards DEK
```

Key policy best practice:
- Restrict `kms:Decrypt`/`GenerateDataKey` to specific services or roles.
- Use `aws:SourceArn` and `kms:EncryptionContext` conditions to avoid confused deputy.
- Enable automatic key rotation (annual) for CMKs.

### KMS grants

Grants are an alternate permission mechanism used by AWS services to use keys on your behalf (e.g., S3 replication, DynamoDB).

---

## 7. Encryption in AWS

| Layer | Service / Mechanism |
|---|---|
| Data at rest | S3 SSE-S3 / SSE-KMS / DSSE-KMS, EBS encryption, RDS/Aurora encryption, DynamoDB KMS |
| Data in transit | TLS 1.2+, AWS Certificate Manager, mTLS |
| Client-side | AWS Encryption SDK, client libraries |
| Application secrets | AWS Secrets Manager, Parameter Store SecureString |

### S3 encryption modes

| Mode | Key Management | Notes |
|---|---|---|
| **SSE-S3** | AWS-managed key | Default, no extra cost |
| **SSE-KMS** | AWS KMS key | Audit, key policy, rotation, extra cost |
| **DSSE-KMS** | AWS KMS key | Dual-layer encryption |
| **SSE-C** | Customer-provided key | You manage keys, HTTPS only |

---

## 8. AWS Organizations and Control Tower

### Organizations hierarchy

This is a landing-zone example of the containment model in Section 1; OU names are design choices, not AWS-required levels.

```text
AWS Organizations Root
   │
   ├── Management Account (organization administration / consolidated payer)
   │
   ├── Security OU
   │      ├── Log Archive Account
   │      └── Audit Account
   │
   ├── Infrastructure OU
   │      ├── Networking Account
   │      └── Shared Services Account
   │
   ├── Workload OU
   │      ├── Dev Account
   │      ├── QA Account
   │      └── Prod Account
   │
   └── Sandbox OU
          └── Sandbox Account
```

### Policy inheritance and account associations

- An account is under one root/OU, not several; nested OUs add inherited controls rather than duplicating account membership.
- **SCP Allow:** an action needs an Allow at every level on the root -> OU(s) -> account path. Multiple policies at one level contribute their Allows; any applicable Deny on the path wins.
- **No upward or sibling inheritance:** an account/child OU cannot override a parent SCP Deny by attaching `AdministratorAccess` or another Allow.
- Organizations membership is **not** cross-account IAM trust and does not create network connectivity. Explicitly configure role trust/resource sharing and VPC connectivity where needed.
- **Q: Do users inherit S3 permissions because their account is in a "Developers" OU?** **A:** No. OUs inherit guardrails, not grants; identity/resource policies or role sessions still supply the actual permission.

### Service Control Policy examples

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Deny",
    "Action": "*",
    "Resource": "*",
    "Condition": {
      "StringNotEquals": {"aws:RequestedRegion": ["us-east-1", "eu-west-1"]}
    }
  }]
}
```

### AWS Control Tower

- Automates multi-account landing zone setup.
- Provides **guardrails** (preventive and detective).
- Integrates Organizations, SSO/Identity Center, Config, CloudTrail.

Guardrail types:
- **Preventive**: enforced via SCPs (e.g., disallow public S3 buckets).
- **Detective**: monitored via AWS Config rules (e.g., identify untagged resources).

---

## 9. Threat Detection and Data Protection

### Amazon GuardDuty

- Continuous threat detection using ML + threat intelligence.
- Analyzes independent streams of CloudTrail management events, VPC flow data, and Route 53 Resolver DNS queries; additional protection plans cover other supported sources.
- Finds compromised instances, reconnaissance, data exfiltration, crypto-mining.
- Detection produces findings, not an automatic guarantee of blocking or remediation. Configure response actions, ownership, and investigation separately.

### Amazon Macie

- Discovers and classifies sensitive data, such as PII, in S3; access controls and encryption must still be configured separately.
- Automated discovery, classification, risk scoring.
- Integrates with EventBridge for alerting.

### AWS Security Hub

- Aggregates findings from GuardDuty, Macie, Config, Inspector, Firewall Manager, partner products.
- Provides CIS AWS Foundations and AWS Foundational Security Best Practices standards.

### AWS Config and Conformance Packs

- Records resource configuration changes over time.
- Config rules evaluate compliance.
- Conformance packs deploy a set of rules and remediation templates.

### Operational monitoring, audit, and security decisions

| Service | Question answered | Important boundary |
|---|---|---|
| CloudWatch | Is the workload healthy and meeting its SLO? | Collects metrics, logs, and alarms; guest memory requires an agent or other instrumentation |
| CloudTrail | Who performed a supported AWS action, when, and from where? | Management events and configured data events differ; it is not a record of every application action |
| AWS Config | What was the resource configuration, and does it match a rule? | Records supported configured resource types; compliance evaluation is not the same as preventing a change |
| GuardDuty | Does observed activity look suspicious? | Findings require triage; foundational telemetry is consumed independently of customer-created trails and flow logs |
| Inspector | Which supported workloads have vulnerabilities or network exposure findings? | Coverage depends on enabled scanning, resource type, and service support; it does not fix application vulnerabilities automatically |
| Macie | Where might sensitive data exist in S3? | Discovery and classification are not substitutes for S3 access controls |
| Security Hub | Which security findings and control results need centralized review? | Aggregation is not the same as detection, containment, or remediation |
| Detective | How are identities, resources, and related activities connected during an investigation? | Investigation context supports analysts; it does not establish root cause by itself |

- **Audit trap:** CloudTrail Event history provides recent management-event history; object-level S3 access and other supported data events need explicit selection and can incur charges. Configure an organization trail, protected retention, and selectors for the actual audit requirement.
- **Example:** a public-bucket incident calls for CloudTrail to investigate the change, Config to examine recorded configuration/compliance, GuardDuty to surface suspicious behavior, and Security Hub to consolidate findings. CloudWatch measures operational impact; none alone proves the full cause.
- **Q: Does GuardDuty require a customer-created CloudTrail trail or VPC Flow Log?** **A:** No for its foundational data sources. Create and retain your own logs separately when audit, querying, or retention requires them.
- **Q: Does CloudTrail record every S3 object read by default?** **A:** No. Select the required S3 data events; default management-event logging is not an object-access audit.

---

## 10. IAM Best Practices and Anti-Patterns

### Do
- Use IAM roles, not long-lived access keys.
- Require MFA for sensitive operations.
- Use least-privilege policies with specific actions and resources.
- Use ABAC (tags) for dynamic authorization at scale.
- Use SCPs as guardrails, not as permission grants.
- Audit all access with CloudTrail.

### Don't
- Use root account for daily operations.
- Put `*:*` in identity policies without conditions.
- Share access keys across applications.
- Confuse an **implicit deny** with an **explicit Deny**: eligible same-account resource grants can overcome the former, never the latter.
- Rely on SCPs alone for resource-level access control.

---

## 11. Hard AWS Gotchas

### IAM
- **SCPs do not apply to the management account** or service-linked roles.
- **Direct resource-policy grants to IAM role ARNs** are limited by implicit denies in applicable permissions boundaries/session policies.
- **Same-account direct grants to IAM user or role-session ARNs** bypass applicable implicit identity/boundary/session denies, never explicit Deny. A wildcard `Principal` with an `aws:PrincipalArn` condition has different boundary/session semantics; do not treat it as a direct role-ARN grant.
- **Role chaining**: assuming a role with another role's credentials caps the new CLI/API session at one hour, even when the target role allows a longer session.

### KMS
- **Key policy controls authorization** for customer-managed keys. KMS has lockout safety checks, but unsafe policy changes can still lock you out; preserve an administration/recovery path.
- **Deleting a KMS key** is destructive; use key disabling and waiting period.
- **AWS managed keys** cannot have their key policy edited.
- **KMS API calls cost money and can throttle**; large-scale systems must account for `kms:Decrypt` latency.

### Organizations
- **Account removal from Organization** requires a supported payment method and email update.
- **Consolidated billing** can accidentally reserve capacity across accounts; use billing alerts.
- **Tag policies** do not enforce tags at API level unless combined with SCP condition keys.

---

## 12. Staff-Level Interview Sound Bites

- "In IAM, explicit Deny always wins; SCPs and RCPs set the ceiling of what is possible, but they never grant permissions."
- "Cross-account access requires both sides: the caller needs sts:AssumeRole, and the target role's trust policy must trust the caller."
- "Use envelope encryption: KMS protects the data key; the data key protects the data."
- "Same-account direct resource grants can overcome implicit identity-policy denies for IAM users and role sessions; explicit Deny always wins."
- "GuardDuty is anomaly detection; Macie is sensitive-data discovery; Security Hub is the aggregation layer."
- "Control Tower is an opinionated landing-zone orchestrator on top of Organizations and Config."

---

## 13. Quick Reference Tables

### Policy type summary

| Policy | Attached To | Grants? | Limits? |
|---|---|---|---|
| Identity-based policy | User/Group/Role | Yes | Can explicitly deny |
| Resource-based policy | Resource | Yes (same/cross-account, service-dependent) | Can explicitly deny |
| Permissions boundary | User/Role | No | Yes (identity-policy ceiling; direct-grant exceptions) |
| SCP | Root/OU/Account | No | Yes (member-account principal ceiling; exceptions apply) |
| RCP | Root/OU/Account | No | Yes (supported member-account resource ceiling) |
| Session policy | Assumed role/federation session | No | Yes |
| VPC endpoint policy | VPC endpoint | No | Yes (network path) |

### Common condition keys

| Condition Key | Use |
|---|---|
| `aws:RequestedRegion` | Restrict Region |
| `aws:SourceIp` | Restrict source IP |
| `aws:VpcSourceIp` | Restrict VPC source IP |
| `aws:MultiFactorAuthPresent` | Require MFA |
| `aws:RequestTag/` | Enforce tagging |
| `aws:PrincipalTag/` | ABAC authorization |
| `kms:EncryptionContext:` | Tie KMS access to specific resource |
| `aws:SourceArn` | Avoid confused deputy |

### Encryption decision tree

| Requirement | Solution |
|---|---|
| Default S3 encryption | SSE-S3 |
| Audit + access control | SSE-KMS with CMK |
| Compliance multi-layer | DSSE-KMS |
| Customer holds keys | SSE-C or client-side |
| Shared secrets | Secrets Manager |
| Non-secret config | Parameter Store (standard or SecureString) |

---

## 14. Control Plane vs Data Plane in AWS Security

| Plane | What It Controls | Examples |
|---|---|---|
| **Control Plane** | Who can create, modify, or delete resources | IAM, Organizations, SCPs, CloudTrail (management events) |
| **Data Plane** | Who can access the actual data inside resources | S3 object operations, DynamoDB item reads, KMS decrypt, EBS volumes |

Staff point: securing the control plane with SCPs and IAM is necessary but not sufficient. Lock down the data plane with resource policies, encryption, VPC endpoints, and least-privilege IAM.

```text
Admin Action
   │
   ├── Create S3 bucket -> Control Plane (IAM/SCP)
   │
   └── Read object from bucket -> Data Plane (Bucket policy + IAM identity policy)
```

---

## 15. ABAC: Attribute-Based Access Control

ABAC uses tags to make authorization decisions dynamic and scalable.

```json
{
  "Effect": "Allow",
  "Action": "ec2:*",
  "Resource": "*",
  "Condition": {
    "StringEquals": {
      "ec2:ResourceTag/Project": "${aws:PrincipalTag/Project}"
    }
  }
}
```

Benefits:
- Reduces the number of policies needed.
- Automatically follows resources as teams change.
- Works well with federated identity attributes from IdP.

Gotchas:
- Tagging discipline must be enforced (use SCP conditions or AWS Config rules).
- Not all AWS resources support tags in policy conditions.

---

## 16. SCPs vs Resource-Based Policies Detailed Comparison

| Feature | Service Control Policy (SCP) | Resource-Based Policy (RBP) |
|---|---|---|
| Scope | Organization-level (root/OU/account) | Individual resource |
| Attachment | Root, OU, or account | Specific resource |
| Grants access? | No (only limits) | Yes |
| Cross-account use | Indirect (limits what accounts can do) | Direct (allows external principals) |
| Inheritance | Cascades root → OU → account | No inheritance |
| Enforced on | Member-account principals, including root; management-account/service-linked-role exceptions | Principals covered by its statements when accessing the resource |
| Typical example | Deny `s3:DeleteBucket` across an OU | Allow Account B to read an S3 bucket |

Key rule: **An applicable granting path must exist and all applicable restrictions must permit it.** Same-account identity and resource Allows are not universally both required; cross-account direct access generally requires both sides.

---

## 17. IAM Identity Center Deep Dive

Identity Center is the modern way to manage workforce access to AWS accounts and cloud applications.

```text
Corporate IdP (Azure AD / Okta / Google)
   │
   ├── SCIM provisioning -> users and groups sync
   └── SAML federation from external IdP
   │
   ▼
IAM Identity Center
   │
   ├── Permission Sets (reusable permission templates)
   └── Account Assignments (user/group + permission set + account)
          │
          └── Provisions persistent IAM role in target account
   │
   ▼
Temporary STS credentials for Console / CLI / SDK
```

### Identity sources

| Source | Use Case |
|---|---|
| AWS Identity Center directory | Small test setups |
| Active Directory Connector | Existing on-prem AD |
| External IdP (Azure AD, Okta) | Modern enterprise with SCIM/SAML |

### Best practices
- Assign permissions to **groups**, not individuals.
- Use **least-privilege permission sets**.
- Audit assumptions via CloudTrail.
- Use short session durations.

---

## 18. AWS Access Analyzer and External Access

- **IAM Access Analyzer**: identifies resources shared with external principals.
- Helps find S3 buckets, IAM roles, KMS keys, Lambda functions, SQS queues, etc., accessible outside your account or Organization.
- **External access findings** should be reviewed regularly as part of least-privilege hygiene.
- Generates **IAM policy based on CloudTrail access** to tighten policies automatically.

---

## 19. Billing and Cost Governance

Security and governance also mean controlling spend.

| Mechanism | Purpose |
|---|---|
| **AWS Organizations** | Consolidated billing, account isolation |
| **AWS Budgets** | Alert when spend or forecast exceeds threshold |
| **Cost & Usage Report (CUR)** | Detailed line-item billing data |
| **Cost Explorer / Data Exports** | Visualize and attribute costs |
| **Tagging + SCPs** | Enforce cost-center/project tags |

---

## 20. Worked hierarchy and authorization examples

| Scenario | Result / reasoning |
|---|---|
| Same-account role has `s3:GetObject`; bucket policy has no matching Allow or Deny | Identity-policy path can grant access; check boundary/session/Organization restrictions and object encryption |
| Identity Center group receives an admin permission set in Dev only | Members can obtain the provisioned Dev role's sessions, not automatically access Prod |
| Prod account attaches an Allow below an OU's explicit `ec2:RunInstances` Deny | Still denied: a child cannot override the inherited SCP Deny |
| Account A role reads Account B's bucket without assuming a B role | Generally needs A's identity Allow and B's bucket-policy Allow; evaluate A principal SCPs and B resource RCPs |
| EC2 and a bucket share an account, Region, or resource-group tag | No implicit grant: the instance's role session still needs authorization and a working network path |

- **Q: My Lambda role can read an SSE-KMS object in S3; why does the read still fail?** **A:** S3 authorization and KMS authorization are separate. Check `kms:Decrypt`, key-policy/grant support, applicable Denies, and the encryption context rather than adding broader S3 access.

---

## 21. Additional Staff-Level Sound Bites

- "Control plane policies decide who can create resources; data plane policies decide who can read the data."
- "ABAC scales authorization through tags, but it only works if tagging is enforced."
- "IAM Identity Center replaces one-off IAM users with federated groups and reusable permission sets."
- "Access Analyzer continuously audits external access to resources before it becomes an incident."

---

## 22. S3 Block Public Access and Object Ownership

- **S3 Block Public Access (BPA)**: account- and bucket-level guardrails to prevent accidental public buckets. Staff-level: turn on at account level and make exceptions explicit.
- **Object Ownership (Bucket owner enforced)**: disables ACLs; bucket owner owns all objects regardless of uploader. Reduces ACL-based leakage.
- Combine BPA + Object Ownership + bucket policy least privilege for defense-in-depth.

---

## 23. Data Perimeter Guardrails

Use IAM conditions to enforce network and organizational boundaries.

| Condition Key | Purpose |
|---|---|
| `aws:PrincipalOrgID` | Allow/deny based on owning Organization ID |
| `aws:ResourceOrgID` | Restrict access to resources in same Organization |
| `aws:SourceIp` | Restrict source IP for internet-facing calls |
| `aws:VpcSourceIp` | Restrict source IP inside a VPC |
| `aws:SourceVpce` | Restrict to a specific VPC endpoint |

Pair these with SCPs, VPC endpoint policies, and resource policies to build a data perimeter.

---

## 24. VPC Endpoint Policy as a Network Guardrail

For services/endpoints that support endpoint policies, these policies restrict the requests using that endpoint. Example: restrict S3 access to only approved buckets.

```json
{
  "Statement": [{
    "Effect": "Allow",
    "Principal": "*",
    "Action": "s3:GetObject",
    "Resource": "arn:aws:s3:::approved-bucket/*"
  }]
}
```

Staff note: Endpoint policies are an additional layer; they do not grant permissions by themselves.
