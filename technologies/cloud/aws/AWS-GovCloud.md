# AWS GovCloud (US)

## 1. Isolation model and when to choose GovCloud

- **AWS GovCloud (US)** is a physically and logically isolated U.S. cloud partition for sensitive **unclassified** workloads. AWS administrative operations are restricted to vetted U.S. citizens.
- **CUI** means Controlled Unclassified Information: information with required handling safeguards, not a classified security level.
- Partition `aws-us-gov` has its own accounts, IAM credentials, service endpoints, and authorization boundary. It is not a setting on a commercial account.
- Customer access, export restrictions, data handling, and application controls remain the customer's responsibility. AWS staffing restrictions do not automatically restrict every application user.

| Requirement | Starting decision | Important distinction |
|---|---|---|
| Ordinary public website or unrestricted business data | Evaluate commercial AWS first | Government ownership alone does not require GovCloud |
| FedRAMP High workload | Compare authorized service scope and agency requirements | Commercial AWS also has High-authorized services; High alone does not mandate GovCloud |
| CUI, defense-contract data, or export-controlled technical data | Evaluate GovCloud and the contract's required controls | CUI is not classified; export controls and CUI controls are different obligations |
| Unclassified DoD IL4/IL5 mission | Use applicable GovCloud services within the authorized boundary | Service authorization is not the application's Authority to Operate |
| Secret / IL6 information | AWS Secret Cloud through the classified procurement/access process | Ordinary GovCloud is not a Secret environment |
| Top Secret information | AWS Top Secret Cloud through its separate access process | Not enabled by changing a GovCloud account or Region |

- **Q: Is GovCloud a private cloud?** **A:** No. It is an isolated AWS partition used by eligible customers. A private VPC is a customer network inside that partition, not a dedicated physical cloud.

## 2. Regions, classification, and hierarchy

| Region | Region code | Design implication |
|---|---|---|
| AWS GovCloud (US-West) | `us-gov-west-1` | Hosts the GovCloud IAM and Route 53 control planes |
| AWS GovCloud (US-East) | `us-gov-east-1` | Independent regional workload deployment; useful for regional recovery |

```text
AWS GovCloud partition: aws-us-gov
  Organization -> Root -> Organizational units -> Accounts
  Account -> Regional resources in US-West and/or US-East
    Region -> Availability Zones
    VPC spans a Region -> Subnets belong to individual AZs
    Compute uses subnets; databases use supported subnet groups
    S3 buckets and KMS keys are regional, not placed inside VPC subnets
```

- Organizations roots/OUs are governance containers, not network containers. An account is an isolation, ownership, quota, and permissions boundary.
- IAM roles are account-scoped, not independently recreated in every Region. Regional resource permissions still depend on the policy and service.
- Multiple AZs protect against an AZ failure; a second GovCloud Region protects against a regional failure. Neither replaces backups.
- Check service, feature, instance family, engine version, and compliance scope **in each Region**. Do not assume the original Region always receives features first.

## 3. Eligibility, onboarding, and linked accounts

- AWS validates eligibility during signup. Direct-account requirements include a U.S.-based U.S. entity and a qualifying U.S. Person account holder, described by AWS as a U.S. citizen or active Green Card holder.
- Eligibility is not limited to federal agencies: qualifying contractors, businesses, educational institutions, and other eligible entities can use GovCloud.
- Each GovCloud account is linked **1:1** to a standard AWS account for billing, service, and support. The linkage does not grant cross-partition resource access.
- Prefer a dedicated, workload-free standard account for the pairing; this simplifies ownership transfer, billing, and eventual closure.

| Onboarding path | How it works | Follow-up |
|---|---|---|
| Direct standalone signup | Use the standard account's root account settings and complete GovCloud eligibility review | Secure bootstrap access; establish federation and governance |
| AWS Organizations account vending | Commercial management account calls `CreateGovCloudAccount`, creating a linked account pair asynchronously | Track creation status; govern/invite the GovCloud account in the separate GovCloud organization |
| Reseller / solution provider | Provider coordinates eligible signup and purchasing | Confirm account ownership, support access, and billing responsibilities |

- The commercial organization and GovCloud organization are **separate**. Commercial OUs, SCPs, and delegated administrators do not automatically govern the GovCloud side.
- Initial GovCloud access uses an Administrator IAM user or `OrganizationAccountAccessRole`, depending on signup. Replace routine bootstrap access with short-lived federation.
- **Q: Does `CreateGovCloudAccount` put both accounts in one organization?** **A:** No. It creates the pair and access roles, but each partition has its own organization and governance.

## 4. Workforce identity, federation, and emergency access

- Use **IAM Identity Center** with the GovCloud organization for workforce access. Connect an approved external identity provider or use the Identity Center directory; grant permission sets per account.
- An external identity provider can serve both environments through **separate federation configurations**. That does not create IAM trust between partitions.
- GovCloud SAML uses `signin.amazonaws-us-gov.com/saml` and audience `urn:amazon:webservices:govcloud`; commercial SAML settings are not interchangeable.
- Use roles and temporary credentials for applications; IAM Roles Anywhere can support eligible workloads outside AWS. Its GovCloud CRL handling requires imported CRLs rather than automatic distribution-point checks.
- Require MFA, least privilege, separation of duties, periodic access reviews, and approved-person access wherever the workload's obligations require it.
- FIDO tokens and virtual authenticator apps are supported; hardware TOTP tokens must be compatible with GovCloud's separate authentication stack.
- There is one GovCloud IAM **control plane** in US-West, with an independent IAM **data plane** in each Region. Existing authorized regional workloads are not the same dependency as IAM configuration changes.
- GovCloud has no global STS endpoint. Use regional STS and explicitly test the recovery Region's federation path.
- The GovCloud root user exists, but ordinary root console sign-in is unavailable. Linked commercial root credentials cannot sign in to GovCloud.
- Root access keys require a special Support process through the linked standard root; they are not a normal emergency-access design. Use tested, tightly controlled GovCloud emergency roles/users and supported privileged-task procedures.
- Protect the linked standard root account too: billing/support ownership is still operationally important.
- **Q: Can a commercial CI/CD role assume a GovCloud deployment role?** **A:** No. Use independently authorized deployment identities in each partition, preferably with short-lived credentials and approved runners.

## 5. Endpoints, ARNs, and infrastructure as code

| Item | GovCloud example | Common mistake |
|---|---|---|
| Console | `console.amazonaws-us-gov.com` | Signing in through the commercial console with commercial credentials |
| ARN partition | `arn:aws-us-gov:iam::123456789012:role/AppRole` | Hard-coding `arn:aws:` |
| EC2 regional API | `ec2.us-gov-west-1.amazonaws.com` | Assuming every GovCloud DNS name has a new government-only suffix |
| S3 regional endpoint | `s3.us-gov-west-1.amazonaws.com` | Using a commercial bucket/Region in a migration template |
| Regional STS | `sts.us-gov-west-1.amazonaws.com` | Using the commercial/global STS endpoint |
| IAM dual-stack endpoint | `iam.us-gov.api.aws` | Reusing a commercial IAM endpoint |
| Identity Center access portal | Use the URL from the GovCloud instance settings | Constructing a commercial portal URL or confusing portal access with application authentication |

- AWS CLI/SDK configuration must select both the GovCloud Region and GovCloud credentials. Region selection alone does not convert credentials.
- CloudFormation should derive ARNs with `AWS::Partition` and DNS suffixes with `AWS::URLSuffix`; Terraform modules should derive partition and Region instead of hard-coding them.
- Validate AMI IDs, service principals, endpoint policies, container registries, certificates, SDK features, and deployment assets independently.
- IAM Access Analyzer is not wholly absent, but **policy generation** is unavailable in GovCloud. Check feature-level differences rather than assuming complete service parity.
- **FIPS** is about validated cryptographic modules and their approved use, not a stronger encryption checkbox. Select documented FIPS endpoints where required.
- API/control-plane cryptography does not prove every data plane is configured correctly. ALB TLS termination and database TLS have service/engine-specific FIPS requirements.
- Keep export-controlled content out of resource names, tags, IAM policy text, and other metadata documented as outside the service's protected-content boundary.

## 6. Frameworks: what each requirement actually means

| Requirement | What it governs | Customer work that remains |
|---|---|---|
| FISMA | Federal Information Security Modernization Act: federal agency information-security obligations | Categorize system impact, manage risk, assess controls, authorize, and continuously monitor |
| NIST SP 800-53 | Federal security/privacy control catalog used in applicable baselines | Select and tailor controls; document implementation, ownership, and evidence |
| FedRAMP | Federal Risk and Authorization Management Program: cloud-service assessment/authorization using NIST SP 800-53 | Select in-scope services; document inherited, shared, and customer controls; obtain agency authorization |
| DoD Cloud Computing SRG | Mission impact level and authorized cloud-service boundary | Meet mission-specific access, connectivity, monitoring, and ATO requirements |
| CUI / NIST SP 800-171 | Protection of applicable controlled information in nonfederal systems | Define the CUI boundary, implement required controls, and maintain evidence |
| DFARS / CMMC | Contractual safeguarding, reporting, and assessment obligations for defense contractors | Meet applicable clauses and assessment level; provider certification is not contractor certification |
| ITAR / EAR | Export, access, transfer, and handling of controlled technical data/items | Classify data, restrict access appropriately, review exports and support/partner access |
| CJIS | Criminal Justice Information protection and agency requirements | Apply the governing agreement/addendum, personnel checks, access controls, and audit requirements |
| IRS Publication 1075 | Safeguards for Federal Tax Information | Meet agency/cloud safeguards, encryption/key controls, access restrictions, notification, and assessment obligations |
| FIPS 140-3 | Validation of cryptographic modules | Use applicable validated modules/endpoints/configurations across required paths |
| HIPAA | Protection of applicable health information | Use eligible services with the required BAA, application safeguards, and operating procedures |

- There is no universal **"ITAR-certified Region"**. FedRAMP evidence does not replace export classification, licensing, or access-control obligations.
- FISMA, NIST controls, and FedRAMP are related, not interchangeable certifications. Control counts depend on revision, baseline, and tailoring; do not memorize a single fixed "FedRAMP High control count."
- **DFARS:** Defense Federal Acquisition Regulation Supplement. **CMMC:** Cybersecurity Maturity Model Certification. **ITAR/EAR:** International Traffic in Arms Regulations / Export Administration Regulations.
- Do not translate IRS 1075 into a generic "double encryption" rule. Map the actual FTI safeguards, key ownership, and authorized access requirements.
- An AWS compliance package covers its defined service boundary, not every Marketplace product, connector, external identity provider, or customer workload.
- **Q: Is all CUI required to run in GovCloud?** **A:** No. The governing contract, data restrictions, required authorization, and service boundary drive that decision; CUI is not a blanket Region-selection rule.

## 7. Controls for a regulated landing zone

| Control area | AWS mechanisms to evaluate | Verification |
|---|---|---|
| Account isolation | Separate production, development, security, and log-archive accounts; OUs/SCPs | Verify boundaries and deny paths; an SCP limits permissions but does not grant access |
| Workforce/workload access | Identity Center, IAM roles, MFA, permissions boundaries | Test approved and denied identities; review emergency access |
| Private access | VPC endpoints/PrivateLink, security groups, approved ingress and egress | Verify routes, DNS, endpoint permissions, and external paths |
| Encryption/key control | KMS customer-managed keys where required; TLS/FIPS configuration | Test key policy, grants, rotation, recovery, and revocation |
| Audit evidence | Organization CloudTrail, AWS Config, CloudWatch, immutable S3 archives | Enable required data events explicitly; prove collection and retention |
| Detection and response | Supported GuardDuty, Security Hub, Inspector, incident automation | Verify regional scope and a tested response process |
| Recovery | Supported AWS Backup policies, cross-account copies, S3 versioning/Object Lock | Perform isolated restores; verify dependency and key recovery |
| Delivery controls | Approved CI/CD runners, artifact scanning/signing, policy checks | Inspect source, build, artifact, secret, and log flows |

- Logs, traces, dead-letter messages, support attachments, and backups may contain CUI/FTI/export-controlled data. Include them in the boundary.
- Customer-managed keys control key use; they do not prevent an authorized application or administrator from seeing plaintext during processing.
- Private networking does not replace IAM authorization, and encryption does not replace access control.

## 8. Evidence, authorization, and continuous compliance

```text
Classify data and mission
  -> Define system boundary and required controls
  -> Select authorized services/features
  -> Map inherited/shared/customer controls
  -> Implement and assess the system
  -> Obtain required agency/mission authorization
  -> Monitor, remediate, and reassess material changes
```

- Maintain the System Security Plan (SSP), control implementation statements, network/data-flow diagrams, asset inventory, assessments, and Plan of Action and Milestones (POA&M).
- Obtain applicable AWS assurance packages through the approved Artifact/support process; confirm the relevant services, Regions, and authorization dates.
- Config rules, Security Hub findings, and policy checks provide **technical evidence**, not a complete ATO or legal determination.
- Evidence needs an owner, collection cadence, retention rule, and traceability to a control. Screenshots without reproducible checks become stale quickly.
- Material changes include new external integrations, identity providers, data types, Regions, AI models, and operator populations.
- **Q: Does a compliant landing-zone template give the application an ATO?** **A:** No. It accelerates controls, but the system boundary, customer controls, assessment, and authorizing official still matter.

## 9. Networking and commercial-boundary integration

| Need | Design | Important caveat |
|---|---|---|
| Private service access inside GovCloud | Supported VPC endpoints/PrivateLink plus private DNS | Not every GovCloud endpoint supports an endpoint policy |
| Hybrid connectivity | Resilient Direct Connect and/or Site-to-Site VPN paths | Direct Connect is not encrypted by default; export-controlled GovCloud guidance requires VPN encryption over it |
| Internal DNS | GovCloud Route 53 private hosted zones and supported Resolver features | Check regional/control-plane and feature limitations |
| Public DNS for a GovCloud application | GovCloud Route 53 public hosted zones and supported health checks | Public DNS is available; labels and health-check endpoints must not expose protected information |
| Connectivity to commercial/on-premises systems | Explicitly approved network/application path with separate identities | Network reachability does not provide cross-partition IAM trust |
| Internet-facing application | Regional ALB/API ingress and applicable WAF controls | A commercial CloudFront distribution is not automatically inside the GovCloud authorization boundary |

- Direct Connect has documented gateway connectivity between a GovCloud account and its linked commercial account. Isolation does not mean every physical connection across environments is impossible.
- Do not assume ordinary cross-partition VPC peering/PrivateLink or role assumption will bridge the environments. Review the supported connectivity pattern and every data crossing.
- Route 53 public DNS is supported in GovCloud; its control plane is in US-West. Some alias targets/routing features differ from commercial AWS.
- Standard Route 53 endpoint health checks use public Internet reachability. For private services, use supported alarm-based health evaluation and an explicitly designed failover path.
- External SaaS, SMS/email, telemetry, identity, or CDN integrations need a data-flow and authorization review; an endpoint being reachable is not permission to export content.

## 10. Production architecture and service decisions

| Production case | Starting design | Key trade-off / failure test |
|---|---|---|
| Regulated case-management API | Regional ingress -> private ECS/EKS/EC2 or Lambda -> RDS/DynamoDB | Choose compute by workload; test least privilege and loss of an AZ |
| Sensitive document processing | Encrypted S3 -> SQS -> idempotent workers -> database | Enable required S3 data events; protect DLQs and large-payload references |
| Enterprise broker migration | Amazon MQ when supported protocol compatibility is required | Validate broker engine/version and recovery; do not assume SQS is a drop-in JMS broker |
| High-volume mission telemetry | Authorized Kinesis/MSK ingestion -> processing -> approved storage | Validate both Regions, consumer lag, retention, and replay |
| Ordered business workflow | SQS FIFO and/or Step Functions with compensations | Ordering is per key; retries still require idempotent external effects |
| Regional recovery | Second GovCloud Region with replicated state and rebuilt infrastructure | Prove data RPO, application RTO, quotas, keys, DNS, and federation |
| AI-assisted processing | In-scope service/model only after a data-flow review | Availability of a service does not authorize every model, feature, or external tool |

```text
GovCloud Region / production account
  Approved user/network -> Regional ingress -> Application across AZs
  Application -> Private database and encrypted object storage
  Events -> Durable queue/stream -> Idempotent workers

Supporting controls
  Identity Center/IAM + KMS + monitoring
  Separate security/log-archive account + immutable evidence
  Second GovCloud Region + tested backups/replication
```

- Pick managed services when their authorized features fit. Self-managed software may close a feature gap but adds patching, security, evidence, and recovery responsibilities.
- Availability, authorization, and operational suitability are three separate checks.

## 11. Migration, recovery, procurement, and cost

- **Migration:** inventory resources, data classes, dependencies, identity, licenses, and external endpoints; recreate accounts/IAM/IaC in GovCloud; transfer data through approved encrypted mechanisms using separate credentials.
- Commercial AMI IDs, ECR artifacts, KMS keys, snapshots, and infrastructure identifiers do not become GovCloud resources by changing the Region string.
- Plan approved artifact/data copying and re-encryption; do not assume managed snapshot sharing or replication crosses partitions.
- **Recovery:** keep the recovery data and operations inside the approved boundary. Commercial AWS is not automatically an acceptable DR destination for a GovCloud mission.
- Multi-AZ databases protect against an AZ failure; regional DR additionally needs data replication/restoration and application failover.
- Define RPO/RTO from mission needs. Asynchronous replication has a loss window; failover may create duplicate events and requires reconciliation.
- Test recovery from immutable backups, an unavailable key/identity path, a primary-Region failure, and a malicious or accidental deletion.
- **Procurement:** validate eligible purchasing paths, Marketplace product availability, vendor/operator access, licenses, support coverage, and authorization scope.
- **Cost:** model both GovCloud Regions, standby compute, private endpoints, connectivity, replicated storage, logs, evidence retention, and operational staffing. Do not assume commercial pricing or discounts carry over unchanged.
- Billing is presented through the linked standard account; review billing metadata and access separately from the protected workload.

## 12. Scenario-based interview questions

- **Q: A team needs FedRAMP High. Must it move to GovCloud?** **A:** Not automatically. Compare the authorized commercial/GovCloud services and agency requirements, including export/personnel and mission constraints.
- **Q: A Secret document was uploaded to a GovCloud bucket. Is KMS encryption enough?** **A:** No. GovCloud is unclassified. Treat this as a security incident, contain access, follow the classified-spillage process, and use the authorized classified environment.
- **Q: A commercial deployment pipeline gets `AccessDenied` when assuming a GovCloud role. What changes?** **A:** Remove the cross-partition role assumption. Run approved deployment tooling with a separate GovCloud identity and validate the artifact/data transfer boundary.
- **Q: The company uses one external identity provider. Must it deploy a second IdP?** **A:** Not necessarily. Configure separate approved GovCloud federation/Identity Center trust and lifecycle management; the account identities and IAM permissions remain separate.
- **Q: A Terraform module works commercially but fails in GovCloud. What do you inspect?** **A:** Partition/ARNs, Region, credentials, service principals, AMIs, endpoint/DNS assumptions, feature availability, and deployment assets.
- **Q: A vendor claims its product is compliant because it runs on GovCloud. Is that sufficient?** **A:** No. Assess the vendor's application boundary, personnel, subprocessors, data flows, authorization, and customer responsibilities.
- **Q: The primary Region fails. Can traffic simply move to the other GovCloud Region?** **A:** Only if that Region has the required capacity, services, identity/network paths, keys, data, and tested application deployment. DNS alone does not restore state.
- **Q: Can a contractor's overseas support engineer troubleshoot an ITAR workload?** **A:** Do not assume access is permitted. Apply export classification, approved-person and licensing rules; use authorized support staff and controlled diagnostics.
- **Q: Must GovCloud public DNS be hosted commercially?** **A:** No. GovCloud Route 53 supports public hosted zones. Check its feature limitations and keep protected information out of names and metadata.
- **Q: Does Direct Connect make the data path compliant and encrypted?** **A:** No. It provides connectivity; configure the required VPN/TLS and validated cryptographic path, access controls, and evidence.

## 13. Hard GovCloud gotchas and staff-level sound bites

- **Identity:** linked billing accounts are not a trust relationship; no cross-partition `AssumeRole`. A shared external IdP is a separate federation design.
- **Emergency access:** do not build a runbook around routine GovCloud root console access or unrequested root keys.
- **Crypto:** an API FIPS endpoint does not configure ALB/database data-plane TLS or protect plaintext during application execution.
- **Data boundary:** names, tags, build logs, support uploads, CDN content, and vendor connectors can leak information even when the main database stays in GovCloud.
- **Recovery:** an authorized primary service does not prove feature parity, authorization, capacity, or key recoverability in the secondary Region.
- **Compliance:** a provider authorization, Config pass, or contractor's template is not the customer's ATO or CMMC assessment.

### Interview sound bites

- "GovCloud changes the partition and operating boundary, not the shared-responsibility model."
- "Billing linkage is not identity trust, and network reachability is not export authorization."
- "I check availability, authorization, and workload fit separately for every critical feature."
- "Multi-AZ is availability; a tested second Region and recoverable state are regional DR."
- "Encryption protects a path or stored data; it does not decide who is legally allowed to access it."

## 14. Quick reference

| Fact | Value |
|---|---|
| Partition | `aws-us-gov` |
| Regions | `us-gov-west-1`, `us-gov-east-1` |
| Classification boundary | Sensitive unclassified workloads; Secret/Top Secret use separate classified clouds |
| Account pairing | One GovCloud account to one standard account |
| Organizations | Separate organization and governance in each partition |
| IAM control plane | US-West; independent regional IAM data planes |
| STS | Regional endpoints; no GovCloud global STS endpoint |
| Root console access | Ordinary root sign-in unavailable; normal access uses GovCloud federation/IAM |
| Cross-partition IAM trust | No role delegation/assumption between commercial and GovCloud |
| Public DNS | GovCloud Route 53 public hosted zones supported |
| Provider authorization | Applies to its defined services/features/boundary, not automatically to the customer system |

Verify current service/feature availability, authorized scope, endpoint guidance, and contractual requirements before finalizing a production design.
