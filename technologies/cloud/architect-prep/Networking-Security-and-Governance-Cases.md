# Networking, Security, and Governance: Architecture Cases

## 1. AWS networking service decisions

| Requirement | Default pattern | Critical caveat |
| --- | --- | --- |
| Public application | CloudFront/WAF -> internet-facing ALB -> private app | IGW and routes enable the VPC path; an IGW is not an application proxy |
| Private workload outbound internet | NAT gateway -> internet gateway | NAT is not an inbound access mechanism; per-AZ design avoids a single-AZ dependency at extra cost |
| Private S3/DynamoDB access | Gateway endpoint | Associate consuming subnet route tables; it cannot be extended through peering/TGW or to on-premises clients |
| Private AWS API or exposed service | Interface endpoint / PrivateLink | Endpoint ENIs, DNS, security groups, endpoint policies, and costs matter |
| Two networks, simple connectivity | VPC peering | Non-transitive; overlapping CIDRs and routes constrain it |
| Many VPCs and hybrid networks | Transit Gateway | Route tables, segmentation, propagation, and data-processing costs matter |
| Expose one service to another account | PrivateLink | Service access is narrower than network peering; app auth remains necessary |
| On-premises connectivity | Direct Connect plus independent backup as needed | Validate physical redundancy, BGP, return routes, and encryption requirements |
| Global HTTP caching | CloudFront | Cache behavior and origin health/security must be designed |
| Global optimized network path | Global Accelerator | It is not a CDN cache; validate supported endpoints and routing behavior |
| Workload versus subnet firewall | Security groups / network ACLs | SGs are stateful allow rules; NACLs are stateless and require return-path rules |
| Regional availability / regional DR | Multi-AZ / multi-region | Regional recovery requires independent data, traffic, and operational plans |

For centralized inspection, ensure symmetric routing through the stateful firewall; on Transit Gateway, enable Appliance Mode on the inspection attachment and configure routes and appliance capacity in the required AZs. Static or propagated routes can provide reachability; propagation is not an Appliance Mode prerequisite. Centralized egress can simplify policy but adds shared failure domains and transfer/processing costs. A VPC endpoint is not always cheaper: compare endpoint hourly/processing charges against NAT, routing, and traffic volume.

- **Q: How do you connect 100 VPCs?** **A:** Compare Transit Gateway with peering based on routing scale, segmentation, hybrid access, DNS, inspection, ownership, and cost. Do not create a mesh without a reason.
- **Q: Are endpoints always cheaper than NAT?** **A:** No. Gateway and interface endpoints have different cost models; compare hourly, processing, cross-AZ, and operational costs for the actual traffic.

## 2. AWS network troubleshooting

Trace the path in order: **DNS -> route table -> endpoint/NAT/IGW -> security group -> NACL -> target listener/health -> return route**. Confirm the source and destination addresses, protocol, port, subnet, AZ, and route table at each hop.

| Symptom | First checks |
|---|---|
| Public EC2/ALB is unreachable | Public IPv4/IPv6 addressing as applicable, subnet route to IGW, security-group ingress, NACL return ports, listener, and target health |
| Private instance cannot reach the internet | Private-subnet default route to NAT, NAT in a public subnet with route to IGW, NAT EIP for public NAT, DNS, security-group egress, and NACL return rules |
| Lambda in a VPC cannot call a public API | VPC attachment does not provide internet egress; check subnet routes/NAT or use the service's private endpoint |
| Private Fargate task cannot start or pull an image | Check `ecr.api`/`ecr.dkr` interface endpoints, S3 gateway-endpoint routes for image layers, `secretsmanager`/`logs` when used, TCP 443, execution-role permissions, or valid NAT egress |
| VPC peering traffic fails | Add routes in both VPCs, verify security rules and non-overlapping CIDRs; peering is non-transitive and does not provide edge-to-edge routing to another peer's VPN/DX |
| AWS service endpoint fails from a private subnet | Check `enableDnsSupport`, `enableDnsHostnames`, endpoint private DNS, and actual workload resolution; then endpoint ENIs/routes, TCP 443, endpoint policy, and service permissions |
| Cross-VPC/on-prem name lookup fails | Check Route 53 Resolver inbound/outbound endpoints, forwarding rules, private hosted-zone associations, and DNS return paths |
| Stateful inspection drops intermittent traffic | Confirm both directions traverse the same firewall path; inspect route tables, appliance health, and Flow Logs |
| CloudFront users can bypass edge controls | Restrict direct access to the origin with the appropriate origin access control; use OAC for S3 origins and network/application controls for custom origins |
| ALB target health fails or requests return 502 | Check app bind address, ALB-to-target SG rules, NACL return ports, target port/protocol, health path/Host header, and response matcher; distinguish target reset/malformed response/backend TLS from timeout |
| EKS cannot allocate pod IPs | Check VPC CNI/ENI limits, free addresses, warm pools, and rollout surge; add secondary CIDRs/new pod subnets or supported prefix delegation, which needs contiguous /28 blocks |
| Second EC2 ENI is unreachable despite correct AWS rules | Check Linux `rp_filter`, source-based `ip rule`/route tables, and the return interface/subnet gateway; TGW Appliance Mode does not fix host routing |
| Outbound calls fail only at high concurrency | Check NAT `ErrorPortAllocation` and packet drops, connection reuse, destination concentration, and downstream throttling; gateway bandwidth and connection limits are different constraints |

Use VPC Flow Logs to identify accepted/rejected flows and Reachability Analyzer to test supported network paths; neither replaces application, DNS, or target-health checks.

- **Q: Why does an assumed IAM role not fix a network timeout?** **A:** Authorization and reachability are independent. Verify DNS/routes/security controls and target health first; use the service's authorization response to diagnose permissions.

### RDS Proxy reconnects slowly after failover

- **Check:** confirm the app uses the **proxy endpoint**, not a cached database-instance address. Inspect actual DNS answers, runtime/OS DNS caches, connection-pool behavior, proxy target health, and database failover events.
- **Decision:** use bounded connection timeouts and reconnect/backoff; tune DNS caching to the service and runtime rather than copying a universal 1-5 second TTL. RDS Proxy can reduce disruption but does not preserve every transaction.
- **Failure:** replaying a write after a lost connection can duplicate an operation whose commit succeeded. Reconcile unknown outcomes and use business idempotency.
- **Prove:** trigger a controlled failover under load; measure reconnection and errors, verify endpoint use, and test ambiguous transaction outcomes.
- **Q: Is a 60-second outage proof that DNS is the cause?** **A:** No. Correlate DNS, pool, proxy, and database evidence; neither the duration nor a proxy's presence proves the root cause.

### CloudFront viewer IP and edge protection

- CloudFront appends its observed viewer IP to any existing `X-Forwarded-For`; user-supplied earlier entries are not trustworthy. Configure right-to-left parsing for the known proxy chain, or forward CloudFront-generated `CloudFront-Viewer-Address` through an origin request policy.
- Restrict public ALB origins with the CloudFront origin-facing prefix list plus an origin secret-header check; neither arbitrary forwarded headers nor the prefix list alone authenticates your distribution. Use supported private origins where appropriate.
- Apply WAF rate-based/bot rules at CloudFront to reduce malicious requests reaching the ALB. Shield Advanced cost protection has eligibility and claim conditions; it is not an unconditional refund for every traffic spike.
- **Prove:** spoof a forwarded IP, call the ALB directly, and test the actual edge rate rule. Verify client-IP logs/limits cannot be bypassed and healthy users still succeed.
- **Q: Which NACL ports allow an HTTPS response?** **A:** Inbound 443 for the server request, outbound to the client's ephemeral port for the response; verify actual client/service ranges rather than assuming one OS default.

## 3. AWS private SaaS access

- **Path:** consumer workload -> interface endpoint -> the provider's endpoint service -> NLB -> healthy service targets. If Layer 7 routing is needed, use a supported NLB-to-ALB target configuration.
- **Decision:** this exposes one service to another account without giving it broad routed access to your whole VPC. The two sides' CIDR ranges can even overlap, since you're not peering networks.
- **Security:** who can connect, TLS, network controls, and tenant-aware authorization inside the app are all separate checks — approving an endpoint connection does none of them for you.
- **Failure:** plan for an endpoint or AZ going down, a private-DNS mismatch, unhealthy targets, mistakes during tenant onboarding, and one tenant using up shared capacity.
- **Operate:** check AZ IDs match across accounts, that endpoints cover every AZ you need, DNS and certificates are correct, per-tenant quotas exist, and who's paying for what on each side.
- **Prove:** test that cross-tenant access is actually denied, losing an endpoint, onboarding a new tenant, revoking access, and one tenant overloading the shared service.
- **Q: Why not just use peering or Transit Gateway instead?** **A:** Those give routed network connectivity and need explicit routes and segmentation; peering is also non-transitive. PrivateLink exposes one narrow service, not a general network path.
- **Q: Does accepting an endpoint connection authenticate the caller?** **A:** No. It only authorizes network reachability — not what any individual user or tenant is allowed to do. Authenticate and authorize every request at the application layer.

## 4. Tenant quotas and rate limiting

- **Requirements:** a per-account or per-key request limit, fair behavior right at the edge of a time window, and a clear signal to the client when it's been throttled.
- **Path:** API Gateway/ALB -> a rate-limit check (a DynamoDB atomic counter or a token bucket) -> allow or reject -> the downstream service.
- **Decision:** a fixed-window counter needs one conditional `UpdateItem` per request (for example `attribute_not_exists(hits) OR hits < limit`, with a TTL per window), but it can let through roughly double the limit right at a window boundary. A token-bucket or sliding-window design smooths that out, at the cost of one extra read.
- **Failure:** one very active tenant can overload the rate-limit table itself — key your counters by tenant and window, not one shared global counter. Decide up front whether a failed rate-limit check should fail open or fail closed, based on the actual risk.
- **Prove:** test behavior right at a window boundary, that one tenant can't affect another, consistent remaining-quota/`Retry-After` responses, and that the limiter table itself holds up under your heaviest tenant.
- **Q: Fixed window or token bucket?** **A:** Fixed window is simpler and cheaper for coarse daily or monthly quotas. Use a token bucket or sliding window when per-second or per-minute fairness matters and boundary bursts are a real problem.
- **Q: Does API Gateway's built-in throttling replace this?** **A:** No. Gateway-level throttling protects the account or stage as a whole from overload. Per-tenant business quotas still need their own counter keyed by tenant, not just by where the request came from.

## 5. Tenant-isolation models

- **Requirements:** decide how much isolation each tenant needs between "fully shared" and "fully separate," driven by data-residency rules, blast-radius tolerance, per-tenant scaling, and operational cost.
- **Models:** **Silo** — one stack (and often one database) per tenant; strongest isolation and simplest reasoning, but the most operational overhead and cost per tenant. **Pool** — tenants share the same tables, separated by a `tenant_id` column plus row-level security or application-enforced filtering; cheapest to run, but the easiest to get wrong. **Bridge** — a shared application tier with per-tenant databases or schemas; a common middle ground for enterprise tenants who need stronger isolation without the full cost of a silo.
- **Decision:** let contractual, compliance, and scale requirements drive the choice per tenant tier, not a single blanket answer. It's common to run pooled infrastructure for small self-serve tenants and silo infrastructure for large enterprise tenants in the same product.
- **Failure:** a missing or poorly enforced `tenant_id` filter in a pooled model is a direct cross-tenant data leak — enforce it at the database layer (row-level security, a per-tenant IAM policy, or a query-building library), not only in application code. One oversized tenant in a pooled model can also starve every other tenant's performance ("noisy neighbor").
- **Prove:** test that a query without a tenant filter is rejected or returns nothing, that one tenant's load burst doesn't blow through another tenant's latency budget, and that you can actually produce the data residency boundaries you promised.
- **Trust boundary:** derive tenant context from the verified caller's identity, not an untrusted client-supplied tenant ID. Enforce it in cache keys, object access, async messages, exports, admin tools, and tenant-specific backup/restore.
- **Q: Isn't pooling with row-level security always good enough?** **A:** Only if you can prove — not just assume — that every access path enforces the tenant boundary, including migrations, admin tooling, analytics exports, and support access. Regulated or very large tenants often contractually require a silo or bridge model regardless of engineering convenience.
- **Q: How do you migrate one tenant from pooled to siloed without downtime?** **A:** Treat it like any zero-downtime data migration: dual-write to the new isolated store, backfill historical data, verify the two stay in sync, cut reads over, then stop writing to the old location and clean it up.

## 6. Azure private endpoint DNS

- **Requirements:** a workload calls Azure Storage or Key Vault over a configured Private Endpoint; traffic intermittently hits the service's public endpoint instead, and (if public access is disabled on the target) those calls fail.
- **Path:** confirm, from inside the workload's actual network context, what `nslookup`/DNS resolution returns for the service's FQDN, and compare it against the Private Endpoint's known private IP.
- **Decision:** investigate DNS and cached connections first when a client resolves the public address. Possible causes include a cached public answer, incorrect custom DNS forwarding, or a missing private-zone link or central resolver path. Also verify the actual network route, firewall, and service authorization.
- **Failure:** restricting the service's public network access *before* confirming correct private DNS resolution turns an intermittent problem into a hard outage, since every request that resolves to the public IP now fails outright instead of silently succeeding over the public path.
- **Prove:** resolve the FQDN from the workload's actual network context (not from a jump box or a different subnet) and confirm it returns the Private Endpoint's IP. Verify the Private DNS Zone is linked to every VNet (or resolved through a shared/central DNS architecture) that needs it. After fixing DNS, restart the app to clear any cached resolution or pooled connections. Only then disable public network access on the target resource.
- **Q: If DNS resolves correctly to the private IP and the connection is approved, but the call still returns 403, what's wrong?** **A:** Inspect the service's diagnostic reason, actual client path, network/firewall rules, caller identity, permission model, and required data-plane permission. A private DNS answer and approved endpoint do not by themselves prove the request used the expected path.
- **Q: Does fixing the DNS record immediately fix every client?** **A:** No. A client that already resolved and cached the public IP (or holds pooled connections established against it) keeps using that cached result until its DNS TTL or connection pool expires, or the process restarts. A DNS fix is necessary but not sufficient without also addressing already-cached state.

## 7. Azure private partner access

- **Requirements:** a partner in a different Azure tenant needs to call an internal microservice. Giving them a public IP, a shared VPN, or peering into their VNet are all unacceptable from a security/ownership standpoint.
- **Path:** put the service behind a Standard Load Balancer -> create a **Private Link Service** on that load balancer's frontend -> the partner creates a **Private Endpoint** in their own VNet/tenant that targets your Private Link Service alias -> approve their connection request, either manually or automatically via a subscription-ID allowlist.
- **Decision:** this is the same mechanism Azure's own PaaS Private Endpoints use internally, applied to your own service. It needs no public IP, no VPN/ExpressRoute, and no shared VNet. The partner's traffic reaches your service over the Microsoft backbone, via a private IP in their own VNet.
- **Failure:** a pending connection request that nobody approves silently blocks the partner indefinitely. Forgetting to restrict which subscription IDs can request a connection turns an intended two-party integration into an open invitation for any subscription to request access — even if you still have to approve each request manually, a missing allowlist means you can't easily tell a legitimate partner request from a stranger's.
- **Prove:** confirm the partner's Private Endpoint shows "Approved," not "Pending," before expecting traffic to flow. Confirm your Standard Load Balancer's health probes show the backing service as healthy. Test that a connection request from a subscription outside the allowlist gets rejected, if one is configured.
- **Q: Does the partner need to be peered with your VNet for this to work?** **A:** No. Private Link Service specifically avoids any VNet peering or shared address-space requirement between the two parties — the partner's Private Endpoint and your Private Link Service communicate over Private Link's platform connectivity, not a peered network path.
- **Q: What's the authorization model — does approving the connection grant the partner access to your whole service?** **A:** Approving the Private Link Service connection only grants network-layer reachability to the load balancer's frontend. Whatever authentication/authorization your service itself implements — API keys, OAuth tokens, mTLS — still applies on top. Network connectivity and application-level authorization remain two separate gates, exactly as with any other private-networking pattern.

## 8. Azure outbound SNAT exhaustion

- **Requirements:** an application's outbound calls to external HTTPS APIs fail intermittently, but only during traffic spikes. The same code path works reliably at low traffic.
- **Path:** intermittent failures under load suggest **SNAT port exhaustion**, but downstream throttling, DNS, and TLS are also possible. Check NAT Gateway/Load Balancer SNAT connection and allocated-port metrics for the failure window; correlate network diagnostics, application errors, and downstream responses.
- **Decision:** migrate outbound connectivity to a **NAT Gateway** — tens of thousands of SNAT ports per public IP, allocated dynamically across the whole subnet — instead of relying on a Standard Load Balancer's smaller, per-instance-allocated outbound port pool, which shrinks further as the backend pool grows. Separately, check whether the application opens one new outbound connection per request instead of pooling/reusing connections. Fixing connection reuse often resolves the symptom even without infrastructure changes, and is worth doing anyway since it reduces the SNAT pressure that caused the problem in the first place.
- **Failure:** adding more application replicas without fixing the underlying SNAT allocation or connection-reuse behavior multiplies the number of outbound connections contending for the same finite SNAT pool, making the symptom worse under load, not better.
- **Prove:** load test at the traffic level that previously triggered failures and confirm the error disappears. Confirm SNAT port utilization stays well under the ceiling during the same test. Separately verify the fix isn't masking a real downstream rate limit, by checking the external API's own throttling responses during the same window.
- **Q: Why does this only happen under load and not during normal testing?** **A:** SNAT port exhaustion depends on how many outbound connections are open concurrently, which scales with traffic. A test at low concurrency never gets close to the per-instance or per-subnet SNAT ceiling, so the problem stays invisible until production traffic — or a load test at realistic concurrency — actually stresses that ceiling.
- **Q: Is increasing the number of public IPs on the Load Balancer a valid fix?** **A:** It can help — more public IPs means more total SNAT ports available — but NAT Gateway is purpose-built for this and gives you a much larger, dynamically shared pool with less tuning required. Treat adding Load Balancer public IPs as a partial, more fragile workaround rather than the primary fix.

## 9. Azure Key Vault 403 troubleshooting

- **Requirements:** a workload using a managed identity to read Key Vault secrets gets `403 Forbidden` responses, but only some of the time, and the role assignment was confirmed present in the portal.
- **Path:** check Key Vault diagnostic logs, the actual caller and operation, network/firewall rules, and private DNS from the workload's network context. A request using an unexpected public path can return 403; a correctly routed request can also be denied by data-plane authorization.
- **Decision:** check **RBAC propagation timing** — a newly granted role assignment can take up to a few minutes to actually take effect. A 403 right after granting access is frequently just this propagation delay, not a misconfigured assignment. Also confirm the vault uses the **RBAC permission model**, not the legacy vault access-policy model, if the role was granted via Azure RBAC — granting an RBAC role on a vault still using the access-policy model does nothing, and vice versa. The two models aren't interchangeable on the same vault without explicitly choosing one.
- **Failure:** a team that "fixes" an intermittent 403 by re-granting the same role repeatedly, without waiting for propagation or checking which permission model the vault uses, can mask the real root cause and leave behind duplicate/orphaned role assignments that complicate a later audit.
- **Prove:** account for role-assignment propagation after a grant. Confirm from Key Vault diagnostics which identity and operation was denied and why. Test the exact failing operation, since read/list/certificate-management permissions can differ.
- **Q: Is "it worked five minutes ago and now it doesn't" evidence of an Azure outage?** **A:** Usually not. Check first whether a role assignment, network rule, or firewall configuration changed in that window, including an automated policy remediation or a teammate's unrelated change. RBAC/network changes propagating with a short delay, or ordinary configuration drift, are far more common explanations than a platform incident.
- **Q: Does enabling a Private Endpoint on Key Vault remove the need for RBAC?** **A:** No. Network reachability and data-plane authorization are independent. A caller reachable only over a Private Endpoint still needs a valid RBAC role (or access-policy entry) to actually read a secret — the same two-gates distinction that governs every Azure private-networking scenario.

## 10. Kubernetes platform guardrails

- **Requirements:** several application teams share one container platform. Security needs a default-deny baseline — no privileged pods, no arbitrary registries, mandatory resource limits — without every team having to relearn policy from scratch, and without a strict baseline causing weeks of onboarding friction.
- **Path:** Entra-integrated cluster authorization with namespace-scoped roles by default, using workload-identity federation (OIDC) for pod-to-cloud access instead of legacy pod-managed identity -> a policy-as-code baseline (deny privileged pods and `hostNetwork`/`hostPID`/`hostIPC`, require non-root and read-only root filesystem, mandatory resource requests/limits, restrict `hostPath` and other risky volume types, allow only approved registries, require ownership/data-classification/cost-center labels) enforced in CI before deploy, not only at runtime -> default-deny network policy (via the cluster's CNI network-policy engine) with explicit allow rules per service, plus explicit egress control through a firewall/NAT path and FQDN allow-lists for required external destinations -> signed, scanned images on an immutable tag, with a registry vulnerability gate that fails production promotion on Critical/High findings, plus an SBOM artifact retained for each image -> centralized audit logging (cluster API audit logs) with alerts on privileged pods, new elevated role/cluster-role bindings, untrusted image pulls, and unexpected egress spikes.
- **Decision:** keep the enforced baseline small — roughly 10-15 rules — and give every new team a standard namespace starter template (RBAC, quotas, a default network policy), so they start out compliant instead of retrofitting later. Enforce the baseline in non-production first, so friction shows up before it blocks a production deploy. Retrieve secrets through the cloud key-management service's CSI driver or an external-secrets operator rather than native Kubernetes Secrets alone, and enable secret encryption at rest where the platform requires it. Introduce egress restriction in stages — monitor actual egress first, then restrict to the observed allow-list — rather than cutting off outbound traffic on day one and firefighting every broken integration.
- **Failure:** rolling out a strict policy cluster-wide with no soft-launch period blocks legitimate deployments and erodes trust in the whole guardrail system. A private cluster with no thought given to how CI/CD actually reaches the API server leaves pipelines unable to deploy at all. Tight policies and egress restriction can meaningfully slow a team's first few weeks on the platform — budget for that friction rather than treating it as a bug in the guardrails.
- **Prove:** try deploying a privileged pod and confirm it's blocked at admission, not just flagged afterward. Try a cross-namespace network call that isn't explicitly allowed and confirm it's denied. Confirm a break-glass elevated-access path exists, is time-bound, and is logged. Confirm the same immutable image digest is promoted unchanged from the lowest to the highest environment, with policy and schema checks and infrastructure-drift detection run at each stage.
- **Q: Does a strict policy baseline guarantee security by itself?** **A:** No. It closes one specific, known set of misconfiguration classes — it doesn't replace image/dependency scanning, secret management, network segmentation, or monitoring. Treat it as one layer of a broader guardrail set, not a complete answer.
- **Q: How do you stop the guardrails from becoming something teams quietly work around?** **A:** Keep the baseline small and clearly justified, provide a fast, logged break-glass path for genuine exceptions, and fix root causes — a legitimately needed capability — by deliberately adjusting the policy, rather than leaving teams to find their own workarounds.

## 11. Azure security and governance controls

- Organize management groups, subscriptions, and resource groups around ownership, policy, billing, and blast radius—not arbitrary service categories.
- Use Microsoft Entra ID, managed identities, and workload federation instead of long-lived service-principal secrets. Apply Azure RBAC at the narrowest practical scope and use privileged access workflows for administrators.
- Apply Azure Policy for preventive/audit controls, Defender for Cloud for posture and workload protection, and Microsoft Sentinel where centralized SIEM operations are required.
- Encrypt in transit and at rest. Use Key Vault for secrets/keys, managed identities for access, rotation procedures, and audit logging. State who can administer keys and recover from accidental disablement.
- Restrict public access, approve private endpoint connections, control egress, and monitor denied/allowed flows. Network controls complement—not replace—identity authorization.
- Secure the supply chain: protected branches, reviewed IaC, secret scanning, dependency/container scanning, image signing/provenance, and admission policy.

## 12. AWS hybrid connectivity

- **Path:** data center -> Direct Connect transit VIF -> Direct Connect gateway -> Transit Gateway -> VPCs; Site-to-Site VPN is a separate backup path.
- **Decision:** dedicated connectivity can improve predictability; VPN adds an encrypted, independently routed option.
- **Failure:** test BGP preference, propagation, return routes, convergence, bandwidth, and redundant physical paths.
- **Trap:** Direct Connect is not encrypted by default; add an appropriate encryption mechanism if required. One circuit is not an HA design.
- **Q: Is a VPN backup enough?** **A:** Only if it is independently reachable and sized for critical traffic. Test routing preference, convergence, encryption, and return paths under circuit/device/location failure.

## 13. Azure hub-spoke private DNS

- **Path:** spoke -> peering/routes -> private endpoint -> PaaS service. Hybrid DNS resolves through a conditional forwarder and DNS Private Resolver to a private DNS zone.
- **Decision:** centralize shared connectivity and DNS when operational benefits justify the hub dependency.
- **Failure:** separately test name resolution, private IP reachability, routes, firewall policy, and return traffic.
- **Trap:** DNS resolution is not routing; a private endpoint does not itself disable the service's public endpoint.
- **Q: Why does a hostname resolve privately but the request time out?** **A:** Check routes, firewall/NSG rules, endpoint approval, service configuration, and return traffic. Successful DNS is only one prerequisite.

## 14. AWS multi-account landing zone

- **Shape:** AWS Organizations/OUs -> separate security, infrastructure, production, and nonproduction accounts as justified.
- **Controls:** Control Tower where suitable, central logs, federated access, guardrails, network ownership, and account vending.
- **Failure:** test log delivery, emergency access, account recovery, and guardrail exceptions.
- **Trap:** SCPs constrain applicable permissions; they do not grant them. OU membership does not create network routes.
- **Q: Can an SCP grant S3 access?** **A:** No. Applicable SCPs set permission ceilings; IAM/resource policies must grant access and other denies/controls still apply.

## 15. AWS identity and secrets

- **Path:** human IdP -> IAM Identity Center -> role session; CI OIDC -> STS role; workload role -> named secret -> KMS authorization.
- **Decision:** use distinct identities for humans, deployment, runtime, and secret rotation; avoid sharing long-lived credentials.
- **Failure:** test token refresh, key-policy access, rotation rollback, secret-version refresh, and audit alerts.
- **Trap:** trusting a federated identity is separate from granting its permissions; constrain issuer, audience, and subject.
- **Q: Why can a role be assumed but secret retrieval fail?** **A:** Trust permits assumption; role/resource policies and KMS authorization govern retrieval. Inspect the actual session and each required permission.
- **Q: How do you rotate secrets without downtime?** **A:** Support a tested overlap/version transition, refresh clients safely, validate the new credential, and keep rollback/reconciliation for failed rotation.

## 16. Azure landing zone

- **Shape:** tenant root management group -> management groups -> platform and workload subscriptions -> resource groups/resources.
- **Controls:** Entra groups, scoped Azure RBAC, PIM, Azure Policy, subscription vending, central diagnostics, and budgets.
- **Failure:** validate policy exemptions, emergency access, diagnostic delivery, and workload-team ownership.
- **Trap:** Azure Policy can audit or deny supported configurations; it does not grant resource access. Azure RBAC and Entra directory roles are distinct.
- **Q: Azure RBAC, Entra roles, or Azure Policy?** **A:** Azure RBAC controls resource actions; Entra roles administer directory objects; Azure Policy enforces supported resource configurations. Use the appropriate scope and do not treat them as interchangeable.

## 17. IPv4 versus IPv6 capacity planning

- **Problem:** IPv4 is 32-bit (about 4.3 billion addresses) and is already scarce inside large private networks; a big Kubernetes cluster can exhaust a planned IPv4 range purely from node and pod allocation, long before compute capacity is the limit.
- **IPv4 default:** plan VPC/VNet and subnet CIDRs up front for peak node count x max pods-per-node, keep headroom for growth, and expect NAT at most egress points. Undersized CIDRs force a disruptive re-IP or a secondary/overlay range later.
- **IPv6/dual-stack:** 128-bit addressing removes the address-exhaustion problem and reduces reliance on NAT for outbound reachability, but tooling maturity varies — verify load balancer, ingress controller, DNS, firewall, observability agent, and third-party SaaS/VPN support before committing, since legacy appliances and some SaaS integrations are IPv4-only. Dual-stack adds its own operational complexity (two address families to secure, route, and monitor) rather than simply removing the old one.
- **Decision:** for IPv4-only estates, prioritize disciplined CIDR planning, overlay/prefix-delegation CNI modes that conserve IPs, and egress/NAT capacity management. Only adopt IPv6/dual-stack after validating the full chain of dependent tooling, not merely the cluster networking layer itself.
- **Q: Does enabling IPv6 remove the need for firewalling?** **A:** No. An IPv6 address is still directly reachable in principle; exposed services need the same security-group/NSG and firewall discipline as an IPv4 design — IPv6 only changes address scarcity and NAT dependency, not the access-control requirement.
- **Q: Is running out of pod IPs a compute capacity problem?** **A:** No. It is an address-planning problem. Check CIDR size, CNI IP-allocation mode (for example prefix delegation or an overlay network), and `maxPods` before concluding you need bigger or more nodes.

## 18. DNS routing policy selection

| Policy | Fits | Caveat |
|---|---|---|
| Simple / single record | One endpoint, no failover | No automatic health-based rerouting |
| Weighted | Gradual rollout or canary traffic shifting | TTL and resolver/client caching mean a weight change is not instant |
| Failover / priority | Active/passive DR, a designated primary and secondary | Only as fast and safe as the health check and the secondary's actual readiness |
| Latency-based | Route each user to the lowest-latency healthy region | Reflects network latency, not necessarily the least-loaded or cheapest region |
| Geolocation / geofencing | Data-residency or content-licensing rules by user location | Resolver/VPN exit points make source-location mapping imperfect; do not rely on it alone for compliance |
| Multi-value answer | Simple client-side load spreading with basic health checks | The client picks among returned IPs; you get little operator control over which one is actually used |

- **Health checks must test reachability and application readiness, not just an open port.** A shallow check (TCP connect only) can route users to a process that is up but broken; an overly strict check can flap traffic between regions under normal jitter.
- **Decision:** use DNS-level routing for global failover, coarse steering, and regional bootstrapping. Use an HTTP-aware global service (CloudFront-style CDN plus WAF, or an HTTP global load balancer) when you need request-level routing, caching, or WAF control — DNS has no visibility into the HTTP request itself.
- **Q: Why did traffic keep hitting a region after you changed its DNS weight to zero?** **A:** DNS answers are cached by resolvers and clients for up to their TTL, and some clients cache beyond it. A DNS change is a request to shift new lookups, not an instant cutover — pair it with connection draining and a health-check-based failover for anything time-sensitive.
- **Q: Does a passing health check prove the region is safe to receive traffic?** **A:** No. It proves the checked endpoint responded as expected. It says nothing about downstream database writability, replica lag, or dependency health unless those are explicitly part of the check.
