# Azure Networking and Connectivity

## 1. Mental model: a request's layered journey

A request answers a different question at each hop; staff-level answers keep these layers cleanly separated instead of collapsing them into one undifferentiated "network."

```text
Client
  │
  ▼  "Which IP/endpoint?"
Azure DNS / Traffic Manager (name -> address, or health-aware address selection)
  │
  ▼  "Can I serve this from the edge, and is it allowed?"
Azure Front Door + WAF (global HTTP routing, edge caching, attack filtering)
  │
  ▼  "Which regional backend, and is TLS terminated here?"
Application Gateway (regional L7 routing/WAF, optional L4 TCP/TLS proxy)
  │
  ▼  "Which path inside the VNet, and what's the next hop?"
Route Table / UDR (system routes, or an explicit override to an NVA/firewall)
  │
  ▼  "Is this specific flow allowed?"
NSG (stateful allow/deny at the subnet/NIC level)
  │
  ▼
Application / Database / Private Endpoint
```

Each layer is independently testable and independently bypassable if misconfigured; a request can resolve DNS correctly, pass WAF, and still fail at the NSG, and none of the earlier layers would show an error for that.

## 2. Virtual network fundamentals

- A **Virtual Network (VNet)** is a regional, isolated network; subnets partition its address space and host resources, NSGs, and route tables.
- **VNet peering** connects two VNets at the network layer (non-transitive, like most cloud VPC peering); hub-spoke designs use a central hub VNet for shared connectivity, inspection, and DNS rather than meshing every spoke to every other spoke.
- **Virtual WAN** provides a managed, any-to-any hub for larger multi-region/hybrid topologies, as an alternative to manually peering many hubs.
- **Q: Is VNet peering transitive?** **A:** No. Peering A-B and B-C does not grant A-C connectivity. A hub VNet needs a forwarding NVA/firewall and correctly configured routes; peering alone does not create transit. Virtual WAN provides managed transit.

### Azure networking mental models and AWS comparison

| Azure component | Mental model | Closest AWS concept / important difference |
|---|---|---|
| VNet / subnet / NIC | Regional network / address-space slice / interface | VPC / subnet / ENI; Azure subnets are regional, AWS subnets belong to one AZ |
| Route table / UDR | Select the packet's next hop | VPC route table; Azure adds UDRs to system and propagated routes |
| NSG | Stateful subnet/NIC filtering | Security group conceptually; AWS security groups attach to interfaces, and subnet NACLs are stateless |
| Azure Firewall | Central network/application inspection | AWS Network Firewall; insertion, rules, and SNAT behavior differ |
| NAT Gateway | Explicit outbound SNAT, not inspection | AWS NAT Gateway; Azure associates it with subnets, not as a UDR next hop |
| Azure Load Balancer | L4 TCP/UDP distribution | Network Load Balancer conceptually; capabilities and addressing differ |
| Application Gateway | Regional web reverse proxy | ALB conceptually; also supports TCP/TLS proxying, unlike ALB |
| Front Door | Global HTTP edge proxy, cache, routing, WAF | CloudFront plus global HTTP routing concepts; not an exact equivalent |
| Azure DNS / Traffic Manager | DNS hosting / health-aware DNS steering | Route 53 hosting / routing; separate Azure products |
| Azure WAF | HTTP attack filtering | AWS WAF; neither replaces L3/L4 segmentation |
| Private Link / Private Endpoint | Service-private connectivity / consumer private NIC | AWS PrivateLink / interface VPC endpoint |
| Service Endpoint | Subnet identity to supported PaaS public endpoints | No exact equivalent; S3/DynamoDB gateway endpoints are only a partial analogy |
| VNet peering | Network-to-network connectivity | VPC peering; both are non-transitive |
| Virtual WAN | Managed regional hubs and transit | Transit Gateway / Cloud WAN concepts |
| VPN Gateway / ExpressRoute | Encrypted hybrid tunnel / private circuit | Site-to-Site VPN / Direct Connect |
| Private DNS zone / Private Resolver | Private records / hybrid DNS forwarding | Route 53 private hosted zone / Resolver |
| Bastion / Network Watcher | Managed VM administration / network diagnostics | Managed-access and VPC diagnostic concepts, not one-to-one services |

## 3. CIDR and subnet planning

### VNet CIDR vs. subnet CIDR

```text
VNet address space (e.g., 10.0.0.0/16)   <- defines total private IP space for the VNet
   -> Subnet A CIDR (e.g., 10.0.1.0/24)  <- carved out of the VNet space, assigned to one subnet
   -> Subnet B CIDR (e.g., 10.0.2.0/24)
   -> Subnet C CIDR (e.g., 10.0.3.0/24)
        -> Individual resource IPs (VM NIC, Private Endpoint, Azure Firewall instance, etc.)
```

| | VNet address space | Subnet CIDR |
|---|---|---|
| Scope | The entire virtual network | One subnet within that VNet |
| Relationship | Parent | Child; a subset of the VNet's address space |
| Typical size | Larger (commonly `/16`-`/22`) | Smaller (commonly `/24`-`/27`), sized to the workload it hosts |
| Set at | VNet creation (can add additional address spaces later) | Subnet creation within the VNet |
| Overlap rule | Full-VNet peering requires non-overlapping VNet ranges; hybrid translation has supported exceptions | Must not overlap with another subnet **within the same VNet** |

- Azure recommends RFC 1918 private ranges and also supports RFC 6598 and some public address ranges with routing caveats. Naming a CIDR "public" does not allocate a public IP or create an internet-facing endpoint.

### Basic CIDR math

| CIDR | Network bits | Host bits | Total addresses | Azure usable addresses (5 reserved) |
|---|---|---|---|---|
| `/16` | 16 | 16 | 65,536 | 65,531 |
| `/24` | 24 | 8 | 256 | 251 |
| `/27` | 27 | 5 | 32 | 27 |
| `/29` (Azure's minimum subnet size) | 29 | 3 | 8 | 3 |

- Total addresses = 2^(host bits). Textbook "usable" subtracts 2 (network and broadcast addresses) — but **Azure (like AWS) reserves 5 addresses per subnet, not 2**: the first four addresses in the range plus the last one. For a `/24` such as `10.0.1.0/24`, the reserved addresses are `10.0.1.0`-`10.0.1.3` and `10.0.1.255`, leaving 251 usable, not 254.
- The `/16` usable count in the table applies only if that whole `/16` is one subnet; a VNet divided into many subnets reserves five addresses in each subnet.
- A `/16` VNet can be carved into up to 256 `/24` subnets (65,536 ÷ 256 = 256), or fewer, larger/smaller subnets as the workload requires; subnet sizes do not need to be uniform within one VNet.
- **Q: How many usable IPs does a `/24` Azure subnet actually have?** **A:** 251, not the textbook 254. Azure reserves 5 addresses per subnet (the first four and the last one), not the generic 2 (network and broadcast) that basic subnetting math assumes — a detail that trips up IP capacity planning if overlooked, especially for small subnets where 5 reserved addresses is a large fraction of the total.
- **Q: Does declaring a VNet as `10.0.0.0/16` reserve or allocate any IPs by itself?** **A:** No. The VNet address space only defines the total available range; no IPs are actually assigned to anything until subnets are created within it and resources are deployed into those subnets.

### Correcting two common misconceptions

- **Misconception: "Two VNets can never have overlapping CIDR blocks."** Unconnected VNets can overlap, including in the same Region. Full-VNet peering requires non-overlapping address spaces; supported cross-premises VPN Gateway NAT can translate overlaps for eligible site-to-site IPsec connections.
- **Misconception: "A NAT Gateway makes an Azure subnet public."** NAT Gateway supplies explicit outbound SNAT and does not permit unsolicited inbound connections. Azure's **private subnet** setting specifically disables default outbound access for VMs; it does not prohibit explicit NAT, public IPs, or public load-balancer ingress.
- **Q: Can an Azure private subnet reach the internet?** **A:** Yes, with an explicit supported outbound method and the required routes and security rules. A system Internet route alone does not provide SNAT or prove egress.

### Subnet sizing in production

| Tier example | Typical CIDR | Rationale |
|---|---|---|
| Application Gateway v2 subnet | `/24` recommended | Dedicated subnet; size for peak instances, private frontend IPs, and platform reservations |
| Application tier | `/24` | Room for autoscaled replicas plus headroom for redeploys |
| Data tier (Private Endpoints) | Size from endpoint IP configurations | Endpoint/subresource requirements differ; include headroom for additions |
| AKS subnets | Size from nodes, pods, network mode, and surge | Overlay uses a separate pod CIDR; flat CNI may use a separate VNet pod subnet |
| Reserved/unused | N/A | Leave room in the VNet address space for a subnet you haven't designed yet; resizing an in-use subnet is disruptive |

- Reserve dedicated subnets for platform components with their own sizing requirements (Azure Firewall, dedicated Azure Bastion SKUs, VPN/ExpressRoute gateways) rather than squeezing them into an application subnet; verify each service and SKU's minimum size. Bastion Developer does not require `AzureBastionSubnet`.
- Plan subnet sizing from **peak replica/pod count**, not steady-state count; autoscaling and rolling deployments can transiently need more IPs than the steady-state workload does, and IP exhaustion in an undersized subnet manifests as resources failing to schedule or deploy with no obvious error pointing at IP space.
- **Q: Why would an AKS deployment start failing to schedule new pods with no application-level error?** **A:** A common cause with flat Azure CNI is subnet IP exhaustion — every pod consumes a real VNet IP, and once the subnet's available addresses run out, new pods cannot be scheduled; the failure surfaces as a scheduling/networking error, not an application error, and is easy to misdiagnose without checking subnet IP utilization directly.
- For worked CIDR math, service sizing, IPAM, IPv6, routing, and interview scenarios, see [Subnetting and IP Address Planning](./Azure-Subnetting-and-IP-Address-Planning.md).

## 4. Private Link and Private Endpoints

- **Private Link** is the underlying platform; a **Private Endpoint** is the network interface with a private IP in your VNet that connects to a Private Link-enabled resource (an Azure PaaS service, or a service provider's own **Private Link Service**).
- A Private Endpoint maps to a specific resource instance, not the whole service, which limits data-exfiltration risk versus a broad network-level allow rule.
- One Private Link Service can accept connections from many consumer Private Endpoints; one Private Endpoint connects to exactly one Private Link Service/resource.
- Traffic stays on the Microsoft backbone and does not traverse the public internet; Private Link can also connect across Microsoft Entra tenants, with the provider approving the connection.
- A **Service Endpoint** (older mechanism) keeps the destination's public IP but restricts it to traffic that originates from the configured VNet/subnet; a Private Endpoint instead gives the destination a private IP inside your VNet. Prefer Private Endpoints for new designs needing the strongest isolation.
- **Q: What is the practical difference between Private Link and a Private Endpoint?** **A:** Private Link is the platform/service that enables private connectivity; the Private Endpoint is the actual network interface you provision in your VNet to consume a specific Private Link-enabled resource.
- **Q: Does a Private Endpoint automatically disable the service's public endpoint?** **A:** No. Disabling public network access on the target resource is a separate, explicit setting; adding a Private Endpoint alone does not turn off the public endpoint.

### Private Endpoint vs. Service Endpoint vs. peering

| Dimension | Private Endpoint | Service Endpoint | VNet peering |
|---|---|---|---|
| Connects | Consumer to one service resource/subresource | Subnet to a supported PaaS service | Two networks |
| Destination address | Private IP in consumer subnet | Service's public IP | Destination resource's private IP |
| Traffic path | Microsoft backbone via Private Link | Microsoft backbone, not public internet transit | Microsoft backbone |
| Hybrid access | Yes, with routed reachability and correct DNS | Does not extend subnet identity to on-premises clients | With a deliberately configured gateway/transit design |
| Public access | Can separately disable it where supported | Public endpoint remains; enforce service VNet firewall rules | Does not control PaaS public access |
| DNS | Private zone or equivalent custom DNS required | Usually existing public DNS | Private zone links/forwarding remain separate |
| Cross-tenant | Supported with provider approval and service support | Service-specific scope restrictions; not a universal same-tenant rule | Supported with permissions on both VNets |
| Cost | Endpoint and data-processing charges | No endpoint fee; service/transfer charges can remain | Peering traffic charges |
| Main trap | Private IP does not grant data authorization | Enabling the endpoint alone does not restrict the service | Neither transitive routing nor automatic DNS sharing |

- **Private Link Service** is the provider-side resource for exposing your own service behind a Standard Load Balancer. A partner creates a consumer Private Endpoint and you approve the connection; overlapping consumer/provider CIDRs need not be peered.

## 5. Egress: Azure Firewall vs. NAT Gateway

| | NAT Gateway | Azure Firewall |
|---|---|---|
| Role | Managed, scalable outbound-only SNAT | Stateful L3-L7 inspection and policy enforcement |
| Inspection | None | Full network/application rules and threat intelligence |
| SNAT ports | High (tens of thousands per public IP, multiple IPs) | Lower per-instance SNAT capacity unless paired with NAT Gateway |
| Typical fit | Simple, low-cost, high-scale egress (for example many AKS pods calling external APIs) | Egress that requires a security/compliance boundary, FQDN allow-lists, audit logs |

- A common production pattern pairs them: **NAT Gateway attached to the firewall's subnet** provides scalable SNAT for the firewall's own outbound connections, while the firewall still inspects every flow once; this avoids SNAT-port exhaustion without double-NATing traffic.
- A user-defined route pointing `0.0.0.0/0` to a network virtual appliance (such as Azure Firewall) takes precedence over a subnet's NAT Gateway association for that traffic; this is expected when combining the two.
- NAT Gateway takes precedence over Load Balancer outbound SNAT for new outbound flows from associated subnets; the Load Balancer can still serve inbound traffic.
- Standard NAT Gateway is zonal; StandardV2 is zone-redundant and supports IPv6. Match the SKU and regional support to the failure scope instead of assuming every NAT gateway is zone-redundant.
- **Q: When is NAT Gateway alone sufficient?** **A:** When the requirement is scalable, predictable outbound connectivity without content inspection, such as dev/test egress or high-connection-count workloads that do not need a security policy boundary.
- **Q: Does Azure Firewall replace the need for NSGs?** **A:** No. NSGs provide stateful allow/deny at the NIC/subnet level; Azure Firewall adds centralized, policy-driven L3-L7 inspection, FQDN filtering, and threat intelligence as an additional layer, not a replacement for network segmentation.

## 6. Global and regional load balancing/edge

| Service | Scope | Layer | Fit |
|---|---|---|---|
| Azure Front Door | Global | L7 (HTTP/HTTPS) | Global web app distribution, edge WAF, caching; origins must be public or reachable via Private Link (Premium tier) |
| Application Gateway | Regional | L7 (plus L4 TCP/TLS as a terminating load balancer) | Regional path/host-based routing, WAF, TLS offload; bridges public traffic into a private backend within a Region |
| Application Gateway for Containers | Regional | L7 | Kubernetes-native ingress using Gateway API concepts, an alternative to AGIC for new AKS ingress designs |
| Traffic Manager | Global | DNS-based | Non-HTTP workloads or simple global routing; fails over slower than Front Door because it operates at the DNS layer |
| Azure Load Balancer | Regional | L4 (TCP/UDP) | Distributing traffic across VMs/VM Scale Sets/NVAs within a Region |
| Cross-region Load Balancer | Global | L4 (TCP/UDP) | Global public frontend over supported regional Standard Load Balancers; no HTTP routing, WAF, or TLS termination |

- A common layered pattern: **Front Door for global routing and edge WAF**, connecting through **Private Link to a regional Application Gateway** for URL-path routing and backend-pool management, which in turn reaches an internal Load Balancer in front of compute.
- Front Door and Application Gateway are not interchangeable: Front Door is global and HTTP/HTTPS-only; Application Gateway is regional and can also do L4 TCP/TLS termination. Avoid stacking multiple L7 proxies without a specific regional, protocol, policy, or ownership reason.
- Because Traffic Manager is DNS-based, client/resolver caching means its failover is slower and less deterministic than Front Door's edge-level health routing.
- If every origin in a Front Door origin group is unhealthy, Front Door treats them as eligible and continues attempting to route traffic. It does not guarantee a successful response or automatically stop unsafe application writes. Test this case and keep write fencing in the application/data recovery plan.
- **Q: Front Door or Traffic Manager for a global application?** **A:** Front Door for global HTTP/HTTPS applications needing edge termination, WAF, and fast failover. Traffic Manager for non-HTTP protocols or when only coarse DNS-based routing is required.
- **Q: Does Front Door's health probe prove the application is actually healthy?** **A:** No. It tests the origin's configured HTTP endpoint; a backend that returns a healthy response while a downstream dependency (such as a database) is failing will still be routed to until the application's own health check reflects that failure.

| Comparison | Choose the first when | Choose the second when | Interview trap |
|---|---|---|---|
| Load Balancer vs. Application Gateway | TCP/UDP pass-through distribution | HTTP routing/WAF or TCP/TLS terminating proxy | WAF does not inspect arbitrary L4 payloads |
| Front Door vs. Application Gateway | Global HTTP edge routing/cache/WAF | Regional routing and backend control | Additional L7 layers need a specific purpose |
| Front Door vs. Traffic Manager | HTTP reverse proxy in the request path | DNS steering, including non-HTTP clients | Traffic Manager does not proxy or terminate TLS |
| Front Door vs. cross-region Load Balancer | Global HTTP application features | Global L4 distribution | Neither guarantees instantaneous recovery of existing connections |
| NSG vs. Azure Firewall | Distributed IP/port segmentation | Central application/network inspection | An NSG is not a proxy; a firewall is not a substitute for subnet controls |
| NAT Gateway vs. Azure Firewall | Scalable outbound SNAT | Inspection, FQDN policy, threat signals | NAT Gateway alone cannot enforce an FQDN allowlist |

### Azure Load Balancer internals

- Azure Load Balancer is the **single point of contact** for a flow: it operates at L4 (TCP/UDP), distributing inbound flows arriving at a frontend IP to backend pool instances (VMs or VM Scale Set instances) according to a load-balancing rule and health-probe results; it is not a proxy that terminates and re-establishes the connection.
- A **public Load Balancer** provides both inbound distribution and outbound SNAT connectivity for the VMs behind it. An **internal Load Balancer** has a private frontend IP and serves traffic that stays inside the VNet (or arrives via peering/VPN/ExpressRoute).
- A Standard Load Balancer can be zone-redundant (a single frontend IP that survives the loss of one zone) or zone-pinned (collocated with VMs in a single zone for lowest latency); the choice is explicit, not automatic.
- **Q: Does Azure Load Balancer decrypt or inspect HTTP traffic?** **A:** No. It operates at L4 and has no visibility into HTTP semantics, headers, or payload; path-based routing, WAF, and TLS termination require Application Gateway or Front Door layered in front of or behind it as appropriate.
- **Q: Can a public Load Balancer and a NAT Gateway coexist on the same subnet for outbound traffic?** **A:** NAT Gateway takes precedence for outbound SNAT when both are present on the same subnet; architects should pick one explicit outbound path rather than relying on undocumented precedence behavior for a production design.

## 7. DNS routing policies

DNS routes clients to endpoints; it is not instantaneous (client/resolver TTL caching delays propagation) and it only verifies what a configured health check actually tests, not full application correctness.

| Policy | Behavior | Caveat |
|---|---|---|
| Azure DNS record | Hosts static DNS records | Azure DNS itself does not provide health-based steering |
| Traffic Manager Weighted | Selects endpoints according to relative weights | DNS-query distribution, not exact request percentages |
| Traffic Manager Priority | Highest-priority healthy endpoint | Active/passive; probe detection and DNS caches delay switching |
| Traffic Manager Performance | Lowest expected network latency for the resolver's location | Provider latency measurements, not a live per-request test |
| Traffic Manager Geographic | Maps resolver geography to an endpoint | Not a residency/security enforcement boundary; use nested profiles for regional redundancy |
| Traffic Manager Multivalue | Returns multiple healthy IP endpoints | Clients select/retry; not HTTP load balancing |
| Traffic Manager Subnet | Maps source resolver IP ranges to endpoints | Explicit CIDR mapping; not VNet subnet routing |

- Health checks must validate application readiness, not just port reachability; a too-shallow check routes to a broken app, and a too-strict check can flap traffic during minor blips.
- Use Front Door/Application Gateway/WAF for HTTP apps needing real L7 control; reserve DNS-level routing mainly for global failover, coarse traffic steering, or bootstrapping users to a region.
- **Q: Why didn't traffic shift immediately after a weighted DNS record change?** **A:** Resolvers and clients cache records for the configured TTL; a change is not observed by every client until their cached record expires, so weighted/failover DNS changes are gradual, not instantaneous.

## 8. IPv4 vs. IPv6 in cloud/Kubernetes

- IPv4's 32-bit space is scarce and relies heavily on NAT; IPv6's 128-bit space is designed to reduce NAT dependency, at the cost of broader tooling/appliance maturity variance.
- Large AKS clusters can exhaust IPv4 address space quickly once pod IPs, node IPs, and reserved addresses are counted; see the CNI model comparison below for how to avoid this.
- IPv6 does not remove the need for firewalling: an improperly exposed IPv6 service is just as reachable as an improperly exposed IPv4 one.
- If staying IPv4-only, focus on clean CIDR planning, egress control, and IP address management (IPAM). If adopting dual-stack, validate load balancers, ingress controllers, DNS, firewalls, observability tooling, and third-party service support before committing, since legacy appliances and SaaS integrations can block IPv6 adoption.

## 9. AKS networking models

| Model | Pod IP source | Scale characteristic |
|---|---|---|
| Azure CNI (flat/node subnet, legacy) | Node's VNet subnet, one IP per pod | Simple but can exhaust VNet IP space quickly at scale |
| Azure CNI Pod Subnet | A separate subnet reserved for pods | Still flat VNet IP consumption, but isolated planning from node subnet |
| Azure CNI Overlay | A private, non-VNet-routable CIDR; only nodes get VNet IPs | Conserves VNet IP space; each node gets a fixed-size block from the overlay CIDR; supports significantly larger node counts |
| kubenet | Node's VNet subnet for nodes; pods get IPs from a separate, routed CIDR via user-defined routes | Lower VNet IP consumption than flat CNI, but more complex routing and generally lower scale ceiling; treat as a legacy option for new clusters |

- With Azure CNI Overlay, pods are not directly addressable from outside the cluster without translation; traffic leaving the cluster with a pod-CIDR source address needs SNAT to a non-overlapping IP.
- Choose Azure CNI Overlay for most new, large AKS deployments where direct external routability to individual pod IPs is not required; choose a flat/pod-subnet CNI model when pods must be directly reachable on the VNet.
- **Q: Why would a large AKS cluster hit IP exhaustion with flat Azure CNI?** **A:** Flat Azure CNI assigns a real, routable VNet IP to every node and every pod; at scale, that consumes VNet address space quickly. Azure CNI Overlay (or prefix-delegation-style approaches) assigns pod IPs from a separate, non-VNet-routed range, so VNet IP consumption is bounded mainly by node count.

## 10. Hub-spoke private DNS for hybrid workloads

- On-premises DNS servers cannot resolve Azure private DNS zones directly; a DNS forwarding/resolver mechanism (an inbound endpoint pattern) must sit in the VNet to accept and answer on-prem queries.
- Hybrid name resolution for Azure-to-on-prem domains uses the reverse pattern: a conditional forwarder plus an outbound-capable resolver sends matching queries from Azure out to on-premises DNS.
- Private DNS zones are linked to specific VNets; a spoke VNet in a hub-spoke design needs an explicit link (or a shared/central DNS pattern) to resolve private endpoint names consistently across the estate.
- **Q: Does VNet peering automatically share private DNS zone resolution between VNets?** **A:** No. Peering provides network reachability; the private DNS zone must be separately linked to each VNet that needs to resolve its records, or resolved centrally through a shared DNS architecture.

| Query direction | Resolution path | Required configuration |
|---|---|---|
| Azure workload -> Private Endpoint | Service FQDN -> private-link DNS mapping -> private IP | Correct private zone records and VNet link, or a central custom resolver |
| On-premises -> Azure private name | On-prem DNS -> Private Resolver inbound endpoint -> linked private zone | Conditional forwarding, VPN/ExpressRoute reachability, DNS port access |
| Azure -> on-premises name | Azure resolver -> forwarding ruleset/outbound endpoint -> on-prem DNS | Matching suffix rule, VNet/ruleset association, reachable target DNS |
| Spoke -> shared private zone | Linked zone or configured central resolver | Peering alone does not make the zone visible |

- Forward the service's public DNS suffix as required by its resolution chain; merely forwarding a `privatelink` suffix can miss the public-name lookup. Azure's platform DNS IP is not directly reachable as a resolver from on-premises.
- **Q: Why does a Private Endpoint app still reach the public IP?** **A:** Check DNS from the actual pod/VM, zone links, custom forwarders, cached answers, and existing pooled connections. Fix resolution and disable public access separately; do not mask the fault with a hosts-file entry.

## 11. Network security layering

```text
DNS (separate): client resolver -> Azure DNS -> Front Door hostname
HTTP: client -> Front Door/WAF -> approved private origin -> ingress -> app
Data: app -> private database or Private Endpoint, with independent authorization
Egress without inspection: app -> subnet internet route + NAT Gateway -> external API
Inspected egress: app -> UDR next hop Azure Firewall -> optional NAT on firewall subnet -> API
```

- Treat "inside the VNet" as no implicit trust. NSGs evaluate traffic at NIC/subnet boundaries; they are not request hops. Use application security groups/service tags where supported.
- Azure Load Balancer generally preserves the client source IP. An NSG rule allowing only the load balancer subnet does not authorize application traffic; distinguish client traffic from `AzureLoadBalancer` health probes. Front Door public origins need origin restrictions and Front Door identifier validation.
- NSGs are stateful (return traffic is automatically allowed); this differs from some other clouds' stateless subnet-level constructs, so document which layer enforces which rule when comparing architectures across providers.
- **Q: Is a private subnet alone sufficient isolation?** **A:** No. Routing, NSGs, Private Endpoints, and firewall rules together determine reachability; a "private" subnet with an open NSG and a route to the internet is not actually isolated.

## 12. Routes, transit, and hybrid connectivity

| Mechanism | Purpose | Important boundary |
|---|---|---|
| System routes | Built-in VNet/internet/peering reachability | Inspect effective routes instead of assuming a UDR replaces all system routes |
| UDR | Override next hop for matching prefixes | Longest prefix first; for equal prefixes generally UDR > BGP > system, with service-specific exceptions |
| BGP route | Learn prefixes from gateways or routing appliances | Propagation and route preference must be planned |
| NVA/firewall transit | Forward spoke-to-spoke or inspected egress | Requires routes in both directions, forwarding settings, and symmetric stateful paths |
| Azure Route Server | Exchange BGP routes with compatible NVAs | Control plane only; does not forward packets or make peering inherently transitive |
| Virtual WAN | Managed hub routing among VNets and branches | Plan regional hubs, route-table associations, and inspection policy |

- Gateway transit lets spokes use a hub's VPN/ExpressRoute gateway for hybrid connectivity; it is not generic spoke-to-spoke transit by itself.
- A UDR selects a next hop such as an NVA or gateway; **NAT Gateway is not a UDR next-hop type**. Attach it to the subnet whose internet egress it translates.

| Dimension | VPN Gateway | ExpressRoute |
|---|---|---|
| Path | IPsec/IKE tunnel, normally over public internet | Private provider connectivity to Microsoft |
| Encryption | Tunnel encryption | Private does not mean encrypted; add TLS/IPsec or supported MACsec when required |
| Fit | Fast hybrid setup, smaller workloads, backup path | Predictable private hybrid connectivity and sustained traffic |
| Resilience | Active-active/tunnel and gateway-zone design | Redundant circuits/peering locations and gateways; one circuit is not a complete DR design |
| Cost/operations | Gateway charges and internet-path variability | Provider/circuit/gateway charges and longer provisioning |

## 13. Network diagnostics and overload

| Symptom / question | Tool or evidence | What it proves |
|---|---|---|
| Wrong private/public destination IP | DNS query inside the workload network | Actual resolution and forwarding behavior |
| Which NSG rule blocks this flow? | Network Watcher IP Flow Verify, effective security rules | IP/port allow/deny, not application authorization |
| Which next hop is selected? | Next Hop, effective routes | Routing decision and accidental gateway bypass |
| Does connectivity degrade over time? | Connection Monitor | Synthetic reachability and latency history |
| What exchanged traffic? | Virtual network flow logs + Traffic Analytics | Flow history; not decrypted application content |
| Outbound failures at peak | NAT/LB/Firewall SNAT metrics, connection reuse, packet capture | Test SNAT exhaustion alongside DNS, CPU, downstream limits, and socket exhaustion |

- Use **virtual network flow logs** for new designs. New NSG flow logs cannot be created; existing NSG flow logs retire September 30, 2027.
- Reuse outbound connections, bound concurrency, and tune idle timeouts before adding SNAT capacity. A network symptom alone does not establish SNAT exhaustion.
- **Q: How do 50 spokes across several regions change the design?** **A:** Use regional hubs with consistent inspection/DNS and planned CIDRs; consider Virtual WAN when routing operations justify it. Hub-spoke peering grows linearly with spokes, whereas a full mesh grows quadratically. Avoid one distant global egress choke point.

## 14. Hard Azure networking gotchas

- A VNet supports up to roughly 65,536 assigned private IPs regardless of how large the declared CIDR block is; declaring a huge supernet does not itself raise this per-VNet assigned-address ceiling.
- VNet peering limits (commonly cited around 500-650 peering connections per VNet, verify the current figure) can become the binding constraint before any bandwidth or routing limit in a large hub-spoke design with many spokes connected directly to one hub.
- Changing an in-use subnet's IPv4 range generally requires moving/removing its resources first; service-specific restrictions apply. Expanding the VNet does not automatically expand an existing subnet.
- NSG flow logs (the original, non-VNet version) can no longer be newly created and retire entirely on September 30, 2027; any design work starting now should go directly to virtual network flow logs instead.
- Standard NAT Gateway is zonal (bound to one availability zone); if that zone experiences an outage, outbound connectivity through that NAT Gateway fails even though the rest of the region is healthy. StandardV2 is zone-redundant and avoids this specific trap.
- A Private Endpoint approval request can sit in a "Pending" state indefinitely if the resource owner doesn't act on it; this silently blocks connectivity in a way that looks identical to a DNS or routing failure until someone checks the Private Endpoint connection status specifically.

## 15. Staff-level interview sound bites

- "Peering gives you reachability, not transit — two directly peered VNets can talk to each other, but peering A-to-hub and hub-to-B never gives A a path to B without an NVA or Route Server in the middle."
- "Private Endpoint and Private Link solve different problems — Private Link is the platform capability, the Private Endpoint is the actual NIC you provision; conflating the two is the single most common vocabulary mistake in an Azure networking interview."
- "DNS resolving to the right private IP doesn't mean the request will succeed — routing, NSGs, and resource-level authorization are three more independent gates after name resolution."
- "NAT Gateway and Azure Firewall solve different problems that look similar — one is scalable SNAT, the other is inspection and policy; most production egress designs need both, not one instead of the other."
- "If you're reaching for a UDR to fix 'spoke A can't reach spoke B,' you've already diagnosed it correctly — that's non-transitive peering, not a routing bug."

## 16. Quick reference: networking limits

| Limit | Value |
|---|---|
| Assigned private IPs per VNet | ~65,536 regardless of declared CIDR size |
| VNet peerings per VNet | Roughly 500-650 (verify current published value) |
| Subnets per VNet | Up to 3,000 |
| NAT Gateway Standard SKU | Zonal; StandardV2 is zone-redundant |
| NAT Gateway SNAT ports per public IP | Up to 64,512, up to 16 public IPs |
| Azure Firewall SNAT ports per public IP | 2,496 per backend instance, up to 250 public IPs |
| NSG flow logs retirement | September 30, 2027 (migrate to virtual network flow logs) |

Treat these as interview-grade approximations; verify exact current values in Microsoft Learn service-limits documentation before quoting them in a production design.
