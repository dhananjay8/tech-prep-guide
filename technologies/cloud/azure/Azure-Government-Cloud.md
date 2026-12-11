# Azure Government Cloud

## 1. Isolation model and when to use it

- Azure Government is a separate Azure cloud instance for eligible U.S. government agencies, tribal entities, and their partners; it is not a setting on a commercial subscription.
- It uses physically isolated U.S. datacenters and networks, separate management endpoints, and Microsoft Entra Government for subscription administration.
- Microsoft makes contractual commitments about U.S. customer-data storage and limiting potential access to systems processing customer data to screened U.S. persons.
- Personnel able to access customer data for troubleshooting undergo additional U.S. citizenship verification and screening. This is not a rule that every customer user must be a U.S. citizen.
- Environment isolation does not mean every workload gets dedicated hardware or that internet connectivity is impossible. Customer identity, network, compute, and data controls still matter.

| Decision area | Azure Government | Azure public/commercial |
|---|---|---|
| Customer eligibility | Government agencies and eligible partners; validation required | General customer onboarding |
| Sovereignty | Additional U.S. data-storage and personnel commitments | Select regions and contractual commitments appropriate to the workload |
| FedRAMP High | Authorized services within the assessed Government boundary | Also has FedRAMP High-authorized services; High alone does not force Government |
| Administration | Government tenant, subscriptions, portal, and APIs | Public tenant, subscriptions, portal, and APIs |
| Product choice | Check Government region, SKU, features, and authorization scope | Broader catalog does not imply every feature is available in every region |

- **Q: When should I choose Azure Government?** **A:** When the agency's contract, mission, sovereignty, or authorization requirements call for its boundary and the organization is eligible; not simply because the workload is sensitive.

## 2. Regions and classification boundaries

| Region | Programmatic name | Use |
|---|---|---|
| US Gov Arizona | `usgovarizona` | General Government workloads; verify service and zone support |
| US Gov Texas | `usgovtexas` | General Government workloads and supported regional recovery |
| US Gov Virginia | `usgovvirginia` | General Government workloads; verify service and zone support |
| US DoD Central | `usdodcentral` | DoD-exclusive workloads with their own service/authorization scope |
| US DoD East | `usdodeast` | DoD-exclusive workloads with their own service/authorization scope |

- US Gov and US DoD regions use the same Government identity model and isolated network. DoD regions are reserved for DoD use; each region can host compute, storage, and networking services.
- **IL5 is supported in US Gov regions**, not only DoD regions. Some services need additional compute/storage isolation there; DoD-exclusive regions avoid those extra IL5 isolation steps for authorized services.
- Microsoft's current guidance favors US Gov regions for new IL5 deployments because of broader service scope, subject to mission-owner requirements.

| DoD impact/classification | Meaning | Appropriate boundary |
|---|---|---|
| IL2 | Non-CUI, unclassified information | An authorized cloud offering for the mission |
| IL4 | Controlled Unclassified Information (CUI) | Approved IL4 services and customer system configuration |
| IL5 | CUI requiring stronger protection and unclassified National Security Systems | Approved IL5 services, isolation configuration, and mission authorization |
| IL6 | Classified information up to Secret | Azure Government Secret, a separate classified cloud |
| Top Secret | Higher classified information | Azure Government Top Secret, separately procured and authorized |

- CUI is **not classified information**. Regular Azure Government, including its DoD-exclusive regions, is not Secret or Top Secret hosting.

## 3. Onboarding, subscriptions, and hierarchy

1. Confirm organization eligibility, data classification, contract requirements, and the intended authorization boundary.
2. Complete Microsoft eligibility validation through the appropriate account/partner channel. A Government trial can be requested; "no self-service of any kind" is too broad.
3. Establish or use a Microsoft Entra Government tenant for subscription administration; select cloud-only or supported hybrid administrator identities.
4. Obtain an approved Government subscription under the applicable offer/agreement, such as pay-as-you-go, Enterprise Agreement, or CSP. Confirm purchasing and support terms rather than assuming commercial terms transfer.
5. Establish landing-zone ownership, privileged access, allowed regions, network/DNS, key management, and audit collection before loading controlled data.
6. Deploy approved services, test security/recovery, complete the system assessment, and obtain the required authorization before production use.

```text
Microsoft Entra Government tenant: identities and directory roles
  -> Tenant root management group -> child management groups
     -> Government subscriptions: billing, quotas, and resource ownership
        -> Resource groups -> regional resources
```

- The directory is the identity boundary; management groups/subscriptions/resource groups are governance scopes. Resource groups are not network or datacenter boundaries.
- Subscription administration requires identities represented in its trusted Government directory. Azure RBAC grants resource access; billing roles and Entra directory roles are separate.
- Classified cloud procurement, access, and sponsorship follow separate processes; a regular Government subscription cannot be upgraded to IL6 by adding policies.

## 4. Identity, federation, and access

| Identity need | Design | Important distinction |
|---|---|---|
| Government subscription administration | Microsoft Entra Government identities plus Azure RBAC | A public-tenant administrator does not automatically receive Government access |
| Sign-in to an application hosted in Government | Choose Entra Government or Entra Public as the application's supported identity authority | Register the application in the chosen authority; application sign-in is not subscription administration |
| Existing on-premises workforce | Supported directory synchronization/federation; CAC/PIV authentication where required | Directory synchronization, token authentication, and resource authorization are different steps |
| Azure service-to-service access | Managed identity; AKS Workload ID where supported | Attaching an identity grants no permission; assign the target's required data-plane role |
| External organization collaboration | Explicit Entra B2B cross-tenant/cross-cloud configuration | Public-to-Government B2B is supported; both organizations must enable it and approve access |
| Citizen/customer identity | A supported customer-identity design approved for the boundary | Azure AD B2C is not available in Azure Government; workforce B2B is not a substitute for citizen identity |

- Configure MFA/Conditional Access, least-privilege RBAC, PIM, access reviews, and tested emergency-access accounts according to the agency's baseline.
- U.S.-person status is not inferred from a tenant domain, account location, or RBAC role. Validate personnel eligibility and data-access restrictions operationally.
- Cross-cloud B2B collaboration is not unrestricted federation; B2B direct connect is not supported across Microsoft clouds. Technical support does not imply regulatory approval.
- Microsoft 365 GCC, GCC High, and DoD are different offerings: GCC uses Entra Public; GCC High/DoD use Government identity infrastructure. Do not equate "GCC" with an Azure Government subscription.
- **Q: Can public-tenant users sign in to my Government-hosted app?** **A:** Yes, with a supported, deliberately chosen identity authority or B2B design. That does not move the subscription out of its Government directory or grant access to Azure resources.

## 5. Endpoints and developer configuration

| Surface | Government host or suffix |
|---|---|
| Portal | `portal.azure.us` |
| Azure Resource Manager | `management.usgovcloudapi.net` |
| Entra Government authentication | `login.microsoftonline.us` |
| Microsoft Graph, Government L4 / DoD L5 | `graph.microsoft.us` / `dod-graph.microsoft.us`; select by tenant deployment |
| Blob Storage | `<account>.blob.core.usgovcloudapi.net` |
| Key Vault | `<vault>.vault.usgovcloudapi.net` |
| Azure SQL | `<server>.database.usgovcloudapi.net` |
| Service Bus / Event Hubs | `<namespace>.servicebus.usgovcloudapi.net` |
| App Service / Functions | `<app>.azurewebsites.us` |
| Container Registry | `<registry>.azurecr.us` |
| Azure OpenAI | `<resource>.openai.azure.us` |

```bash
az cloud set --name AzureUSGovernment
az login --tenant <government-tenant-id>
az account set --subscription <government-subscription-id>
az cloud show --name AzureUSGovernment --query endpoints
```

- Configure SDK cloud/authority, service endpoints, API versions, and token audiences explicitly. Do not hardcode public-cloud hosts into Bicep, ARM templates, scripts, or application clients.
- ARM, Graph, Key Vault, and Storage require tokens for different audiences. A valid token for one API is not permission to call another.
- National-cloud tokens and app registrations do not automatically transfer between deployments. Also verify Graph API availability for the selected national cloud.
- Choose the Graph endpoint from the tenant's deployment, not merely from a VM's region or the application's DoD impact level.
- Discover service-specific endpoints, including telemetry ingestion and private DNS, from the selected cloud/service rather than mechanically replacing every `.com` with `.us`.

## 6. Compliance frameworks: meaning and customer duties

| Framework | What it governs | What the customer must do |
|---|---|---|
| FISMA: Federal Information Security Modernization Act | Federal agencies' information-security obligations | Categorize system impact, apply risk management, assess controls, authorize, and continuously monitor |
| NIST SP 800-53 | Security/privacy control catalog used in federal baselines | Select and tailor applicable controls; document implementation and responsibility |
| FedRAMP: Federal Risk and Authorization Management Program | Assessment, authorization, and monitoring of cloud offerings; High is an impact baseline | Use services in the assessed scope and close customer/shared-control gaps; platform authorization is not the application's ATO |
| DoD Cloud Computing SRG | DoD impact-level requirements; Government has IL2/IL4/IL5 authorizations | Verify service scope, isolation, connectivity, and mission-owner authorization |
| CJIS Security Policy | Protection of Criminal Justice Information (CJI) | Apply agency/state requirements, personnel controls, encryption, logging, incident response, and applicable security addenda |
| ITAR / EAR: International Traffic in Arms Regulations / Export Administration Regulations | Export controls for specified defense/dual-use articles, technology, and technical data | Identify controlled data and approved people, locations, transfers, and exceptions; there is no "ITAR-certified region" |
| IRS Publication 1075 | Safeguarding Federal Tax Information (FTI) throughout its lifecycle | Meet cloud-use/notification requirements, retain key control, restrict access, and support Safeguards reviews |
| DFARS: Defense Federal Acquisition Regulation Supplement / NIST SP 800-171 | Applicable defense-contractor requirements for covered information/CUI | Satisfy contractual controls and reporting duties; hosting in Government is not sufficient |
| HIPAA | Protected health information and covered business relationships | Confirm the BAA and covered services; configure and operate the application appropriately |

- FedRAMP is built on NIST controls, but the framework names are not interchangeable. Do not memorize a fixed control count without the applicable revision and tailored baseline.
- Service **availability**, SKU/feature support, **authorization scope**, and compliant customer configuration are four separate checks.

## 7. Regulated-workload deployment checklist

| Area | Required design work |
|---|---|
| Identity | Strong authentication; scoped RBAC/PIM; managed/workload identities; governed guests; personnel/access reviews |
| Encryption | Protect data in transit and at rest; use validated cryptographic modules and approved configurations where required |
| Key management | Apply CMK/HSM requirements for the actual framework/service; separate key administration from data access; test rotation, revocation, and recovery |
| Network | Controlled ingress/egress, NSGs, supported Private Endpoints, correct private DNS, firewall inspection where required |
| Workload protection | Harden images/runtimes, patch, scan dependencies/images, restrict privileged workloads, and use supported Microsoft Defender for Cloud plans |
| Audit | Collect Entra sign-ins/audit, Activity Logs, service data-plane logs, and relevant network/application telemetry through Azure Monitor/Log Analytics; set retention and access explicitly |
| Governance | Assign applicable Government FedRAMP High, DoD IL4/IL5, and IRS 1075 Policy initiatives; review exemptions/remediation identities and separate audit from enforcement |
| Data lifecycle | Classify data, define owners and retention/legal holds, use supported immutability, and validate deletion/backup behavior |
| Resilience | Zone/region design matched to RTO/RPO; recoverable backups, keys, identity, DNS, and sufficient failover capacity |
| Incident response | Named responders, escalation/reporting obligations, evidence preservation, exercises, and controlled support access |

### Framework-specific nuances

- **IL5 in US Gov regions:** follow service-specific compute and storage isolation guidance. VMs/VM Scale Sets may require Dedicated Host or isolated VM options; applicable shared data services require approved cryptographic separation and customer-controlled keys.
- **IRS 1075:** FTI requires FIPS-validated encryption in transit/at rest and agency control of encryption keys under the applicable cloud requirements. "Enable double encryption" is not a universal substitute for those requirements.
- **CJIS:** evaluate who can access unencrypted CJI, including during processing. Encryption at rest alone does not remove personnel-screening responsibilities; confidential-computing/key-control approaches require a complete approved design.
- **ITAR:** include support personnel, subcontractors, exports, telemetry, and metadata in the handling model. Government residency commitments do not authorize every transfer or access.
- CMKs, blanket guest bans, dedicated hosts, and dual-layer encryption are not mandatory for every Government workload. Apply the actual framework and service requirements.
- A FIPS requirement concerns validated cryptographic modules and approved use, not just an algorithm name, TLS checkbox, or an assumed universal "FIPS endpoint" suffix.

## 8. Control mapping, evidence, and authorization

These are illustrative control-family mappings, not proof that a service satisfies an entire control.

| NIST family / examples | Azure implementation support | Evidence to retain |
|---|---|---|
| Access Control: AC-2, AC-3, AC-6 | Entra groups, RBAC, PIM, access reviews | Approved access, role assignments, activation/review records |
| Identification and Authentication: IA-2, IA-5 | MFA/Conditional Access, managed identities, credential lifecycle | Authentication policies, sign-in evidence, credential exceptions |
| Audit and Accountability: AU-2, AU-6, AU-9, AU-12 | Diagnostic settings, Monitor/Log Analytics, protected log storage | Collection configuration, retained events, integrity/access controls |
| System and Communications Protection: SC-7, SC-12, SC-13, SC-28 | Network boundaries, TLS, Key Vault/HSM, storage encryption | Network paths, crypto configuration, key ownership and access |
| Configuration Management: CM-2, CM-3, CM-6 | Reviewed IaC, Policy, image/configuration baselines | Change approvals, deployment records, drift and exemption reports |
| Contingency Planning: CP-9, CP-10 | Backup, replication, recovery runbooks | Restore/failover results, measured RTO/RPO, recovery dependencies |
| Incident Response: IR-4, IR-5 | Defender for Cloud, supported Microsoft Sentinel/SIEM playbooks, response processes | Alert handling, incident timelines, reporting/exercise records |
| Assessment, Authorization, and Monitoring: CA-2, CA-7 | Assessments and continuous monitoring | Assessment reports, remediation plans, ongoing control evidence |

```text
Categorize system and define boundary
  -> Select/tailor controls and allocate responsibilities
     -> Implement and collect evidence
        -> Independent assessment and remediation
           -> Authorizing official's risk decision / ATO
              -> Continuous monitoring and change reassessment
```

- Maintain a System Security Plan (SSP), customer responsibility matrix, assessment results, Plan of Action and Milestones (POA&M), and applicable agreements.
- Obtain Microsoft assessment/authorization reports through the Service Trust Portal or approved compliance channels; verify the services and boundary they actually cover.
- A Policy compliance percentage is only a partial technical view. It does not prove personnel controls, incident response, application security, or an Authority to Operate (ATO).
- Activity Logs cover management activity, not every data read/write. Configure the relevant service's data-plane diagnostics and preserve evidence for the required retention period.

## 9. Reference architecture and deployment flows

```text
Request: Agency network -> approved VPN/ExpressRoute connection
         -> internal Application Gateway/WAF -> application
         -> private Azure SQL / Blob Storage
Async:   Application -> durable state/outbox -> Service Bus -> workers
Identity: Workload -> managed identity / AKS Workload ID -> Entra token
          -> target service's authorization check
Secrets: Application -> authorized Key Vault access
Observe: Service/identity/application logs -> Government monitoring/SIEM
         -> protected evidence storage and incident response
Deploy:  Approved source -> scan/sign artifact -> Government registry
         -> network-connected deployment runner -> target platform
```

- These are separate flows: Key Vault, Policy, identity, and monitoring are supporting controls, not sequential proxies in every user request.
- Use App Service/Functions or VMs when they meet requirements; introduce AKS only for Kubernetes-specific needs and operational ownership.
- Private Endpoints require correct DNS and authorization. Disable unnecessary public service access separately; endpoint creation does not do that automatically.
- VNet peering is not transitive and does not span public Azure and Government as ordinary cross-cloud peering. Approved external connections still require routing, encryption, and data-flow review.
- ExpressRoute is private connectivity, not encryption by default. Select approved encryption separately; VPN uses encrypted tunnels.
- Deploy policy and logging foundations before controlled data arrives. Then deploy workloads, test controls and recovery, assess the system, and enable production use.

## 10. Government use cases and service decisions

Every row assumes the selected service, region, SKU, and features are within the required authorization scope.

| Scenario | Starting design | Key decision / validation |
|---|---|---|
| Criminal-justice records | Private web/API tier + Azure SQL + Key Vault + protected audit logs | Relational record integrity; validate CJI access, personnel controls, and agency agreements |
| ITAR aerospace engineering | VMs or approved application platform + private storage + controlled keys/access | Choose from software/hardware needs; review all technical-data transfers and support access |
| State tax / FTI processing | App Service or required container platform + SQL/Blob + approved key control | Verify IRS cloud requirements, restricted roles, cryptography, retention, and evidence |
| DoD IL5 mission application | Authorized services in US Gov regions with required isolation, or approved DoD-region design | DoD-exclusive regions are not automatically the only or most capable choice |
| State-wide recovery hub | Azure Site Recovery for supported VMs; database replication and Azure Backup for other tiers | VM replication does not recover every PaaS dependency; measure whole-application RTO/RPO |
| Citizen-facing service | Approved public ingress + supported customer identity + private application/data tier | Separate public users from privileged administrators; validate identity authority and data boundary |
| AI over controlled documents | Authorized Azure OpenAI deployment + approved storage/search and private access | Check model/deployment type, scope, data handling, logging, and retrieval permissions |

- Azure DNS, Azure OpenAI, and Azure Maps have Government offerings; old blanket statements that they are unavailable are incorrect.
- For Front Door/CDN, verify the specific generation/SKU, features, origin path, lifecycle, and authorization. An older product's support does not establish Standard/Premium parity.
- Marketplace listing, product GA, and FedRAMP/DoD authorization are different signals. Review vendor personnel, support paths, licenses, and outbound dependencies.

## 11. Migration, recovery, cost, and operations

### Public Azure to Government migration

1. Inventory service/SKU/API dependencies, data classification, identities, endpoints, third-party agents, and licensing.
2. Rebuild the landing zone and resources in Government using parameterized IaC; recreate role assignments, registrations, registry artifacts, and key arrangements.
3. Transfer data through an approved encrypted path; validate checksums/record counts, schema compatibility, and handling of changes during cutover.
4. Test authentication, DNS/private access, observability, backup/restore, and performance in the target cloud.
5. Perform controlled cutover with writer ownership, reconciliation, rollback criteria, and evidence; retire the source according to retention and disposal rules.

- There is no ordinary in-place resource/subscription move from commercial Azure into Government. Reusing IaC is not the same as reusing resource IDs or authorization.
- A commercial CI/SaaS service may receive code, logs, dumps, artifacts, or secrets. Approve its data flow and use an appropriately located/network-connected runner where required.

### Regional recovery

- Use supported replication/backups between approved Government regions. Region pairing is service-specific and does not automatically create an application failover plan.
- Availability zones cover in-region failures only; region/SKU support varies. Test surviving-zone capacity instead of assuming every Government region has identical zone support.
- Recover keys, identity, DNS, ingress, registry artifacts, and data together. A backup encrypted with an unavailable key may be unusable.
- For a single-writer database, fence the former writer before promotion, verify replication/restore state, redirect traffic, reconcile, and plan failback.
- Set log/backup retention, legal holds, restore testing, and incident exercises from policy; do not use invented universal retention or RTO/RPO values.

### Cost and operating model

- Price the actual Government region/SKU/agreement. Do not assume commercial rates, trial credits, discounts, quotas, or free allowances apply unchanged.
- Include isolated compute, idle recovery capacity, keys/HSMs, firewalls, Private Endpoints, transfer, monitoring/retention, licensing, and support in total cost.
- Assign budget alerts, resource owners, patching/rotation schedules, access reviews, exception expiry, and continuous compliance evidence collection.

## 12. Scenario-based interview questions

- **Q: The agency asks for FedRAMP High. Must we use Government?** **A:** No. Both Azure public and Government have High-authorized services. Confirm contractual sovereignty, personnel, mission, and service-scope requirements before choosing the boundary.
- **Q: Must a new IL5 application run in US DoD East?** **A:** No. US Gov regions support IL5 with applicable isolation controls and often a broader service scope. Validate the exact services and obtain mission-owner approval.
- **Q: Can we put Secret documents in a DoD-exclusive Government region?** **A:** No. Regular Government supports unclassified workloads through IL5. Use the separately authorized Azure Government Secret environment for Secret/IL6 data.
- **Q: A commercial administrator cannot open Government resources. What should we check?** **A:** Verify cloud selection, Government tenant identity or approved guest representation, subscription, token audience, and RBAC. Matching email addresses do not create matching identities or permissions.
- **Q: A partner with a public Entra tenant needs access. Is that impossible?** **A:** No. Supported B2B requires explicit cloud/partner configuration on both sides and scoped access. Also approve the personnel and data-access implications; do not just enable every guest.
- **Q: The portal works, but the app cannot read Key Vault. Why?** **A:** Portal access does not prove the workload has data-plane permission. Check its identity, token audience, Key Vault role/access model, endpoint DNS, firewall, and public-access settings.
- **Q: How would you migrate a state tax application?** **A:** Rebuild the approved Government platform, establish FTI key/access/audit controls, move data through an approved encrypted path, reconcile changes, and cut over with a tested rollback plan.
- **Q: Policy shows 100% compliance. Are we authorized to operate?** **A:** No. Policy measures selected technical settings. The system still needs documented controls, evidence, assessment, remediation, and the authorizing official's decision.
- **Q: The primary region fails. Can Site Recovery recover everything?** **A:** No. It covers supported VM replication scenarios. Recover databases, storage, keys, identity, DNS, and routing through their own tested mechanisms and verify whole-system RTO/RPO.
- **Q: Can we send a production dump to a commercial support tool?** **A:** Only after approving the classified/controlled data and personnel implications. Minimize/redact data and use the approved support channel; a U.S.-hosted service alone does not authorize the transfer.
- **Q: Does enabling CMK remove Microsoft's access to every plaintext value?** **A:** No. At-rest key control does not itself protect plaintext during application processing or every support path. Evaluate in-use protection and actual access capabilities.
- **Q: A required feature is GA but not authorized at IL5. What now?** **A:** Do not treat GA as authorization. Use an approved alternative, change the design, or follow the mission's formal risk/authorization process before processing IL5 data.

## 13. Hard Azure Government gotchas

- **Wrong region names:** use US DoD Central/East, not "DoD West"; do not plan against "US Gov Iowa" from old notes without current availability.
- **Wrong cloud defaults:** public SDK authorities, storage suffixes, registry hosts, telemetry endpoints, or token audiences can break a Government deployment even when the code compiles.
- **Overstated isolation:** a separate Government cloud is still a multi-tenant platform; a private subnet or tenant does not automatically meet IL5 compute/storage isolation.
- **Metadata leakage:** keep controlled data out of resource names, tags, URLs, build logs, traces, support tickets, and screenshots. Data residency must include the actual exported data flows.
- **Key revocation outage:** disabling/deleting a CMK can stop storage/database access or recovery. Validate key lifecycle, soft delete/purge protection, and recovery ownership.
- **False audit completeness:** sign-in logs, Activity Logs, application logs, and service data-plane diagnostics cover different events; collect and protect the required set.
- **False compliance shortcuts:** an ITAR "certification," universal guest ban, fixed FedRAMP control count, or IRS "double encryption" checkbox is not a complete compliance model.
- **Product-name assumptions:** Azure Government, Microsoft 365 GCC/GCC High/DoD, Government Secret, and Top Secret are not one interchangeable offering.

## 14. Staff-level interview sound bites

- "Choose the authorization boundary first, then the services; sensitive data alone is not a cloud-selection rule."
- "Government subscription administration and Government-hosted application sign-in are separate identity decisions."
- "IL5 is unclassified and can run in US Gov regions with the required isolation; Secret belongs in a different cloud."
- "A service being available, being authorized, and being configured compliantly are three different claims."
- "Policy can measure settings; an authorizing official accepts the system's residual risk."
- "Regional recovery includes keys, identity, DNS, and capacity, not just a replicated database."

## 15. Quick reference

| Fact | Remember |
|---|---|
| General Government regions | US Gov Arizona, US Gov Texas, US Gov Virginia |
| DoD-exclusive regions | US DoD Central, US DoD East; same Government identity/network model |
| Regular Government classification ceiling | Unclassified through IL5 for authorized services/configurations |
| Secret / Top Secret | Separate classified clouds; not tiers of a regular subscription |
| Administration identity | Microsoft Entra Government |
| Application identity | Deliberately chosen supported authority; can differ from administration |
| CLI cloud | `AzureUSGovernment` |
| Platform authorization | Does not grant the customer application an ATO |
| Key design gate | Region + service + SKU/feature + audit scope + required customer controls |

Verify current region/zone support, product/SKU availability, authorization scope, endpoints, and contractual requirements before committing to a production design.
