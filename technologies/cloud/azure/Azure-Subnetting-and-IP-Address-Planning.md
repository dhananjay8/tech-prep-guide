# Azure Subnetting and IP Address Planning

## 1. Building blocks and packet path

| Building block | Scope / association | What it decides |
|---|---|---|
| IP address | One address assigned to an interface, frontend, or service | Source or destination of a packet; an address alone is not an authorization grant |
| CIDR prefix | A contiguous range with a network prefix and host bits | Which addresses belong to the range and how routes can be summarized |
| VNet address space | One or more address prefixes in a regional VNet | The address ranges from which its subnets are created |
| Subnet | A non-overlapping slice of a VNet prefix | Workload placement and a common scope for NSGs, UDRs, NAT Gateway, and service-specific settings |
| NIC / IP configuration | A VM's network interface and its address configuration | Which subnet and private IP a VM uses; a NIC can have multiple IP configurations |
| Public IP resource | An Azure-managed public address associated with a supported resource | Public-facing identity for inbound or outbound flows, not a slice taken from a private subnet |
| Route | Destination prefix plus next hop | Where a packet goes next; it does not itself permit traffic or provide SNAT |
| NSG | Stateful rules applied at subnet and/or NIC | Whether a flow is allowed; it does not create routing or internet access |

```text
VNet 10.40.0.0/16  (regional address space)
  ├── app subnet 10.40.1.0/24
  │     └── VM NIC / IP configuration 10.40.1.4
  ├── data subnet 10.40.2.0/24
  │     └── Private Endpoint 10.40.2.4
  └── remaining unallocated address space
```

- A VNet and its subnets span the Region, not one availability zone. Individual supported resources can be zonal. AWS VPC subnets, in contrast, belong to a single AZ.
- Subnet boundaries alone do not block traffic: Azure supplies system routes between subnets and default NSG rules can allow VNet traffic. Add explicit controls for the intended trust boundary.
- A name such as `PUBLIC_VNET_CIDR` or `PUBLIC_SUBNET_CIDR` is just a label. It does not allocate a public IP, create an ingress path, enable egress, or change the address's routing.
- A VNet prefix is an address pool, not an allocated set of NICs. Azure reserves addresses **per subnet**, not five additional addresses simply for declaring a VNet prefix.
- **Q: Does the private IP on a VM guarantee privacy?** **A:** No. A public IP, public load-balancer rule, proxy, peered network, or allowed hybrid route can expose it. Inspect the complete path and security rules.

## 2. IPv4 address classes that matter in cloud design

| Range / term | Meaning | Architectural implication |
|---|---|---|
| `10.0.0.0/8` | RFC 1918 private | Large pool; avoid reusing ranges needed by connected networks |
| `172.16.0.0/12` | RFC 1918 private: `172.16.0.0` through `172.31.255.255` | `172.15.x.x` and `172.32.x.x` are outside this private block |
| `192.168.0.0/16` | RFC 1918 private | Common in home/branch networks, so VPN-client overlap is frequent |
| `100.64.0.0/10` | RFC 6598 shared address space | Azure treats it as private; verify compatibility with corporate, carrier, and product routing |
| Public IPv4 | Globally assigned address | Public reachability requires an appropriate Azure public endpoint and rules; a public-looking VNet prefix alone does not publish it |
| `169.254.0.0/16` | Link-local | Not allowed as VNet address space; avoid collision with platform/host-local functions |
| `127.0.0.0/8`, `224.0.0.0/4`, `255.255.255.255/32` | Loopback, multicast, limited broadcast | Not VNet address space; Azure VNets are L3 overlays and do not provide general broadcast or multicast |
| `168.63.129.16/32` | Azure platform virtual address | Do not include it in VNet address space; used for platform functions including Azure-provided DNS and health probes |

- Azure recommends RFC 1918 and supports RFC 6598; it can also accept some publicly registered ranges as VNet address space. Such use does **not** make those addresses directly reachable from the internet and can shadow their actual public destinations. Check service-specific restrictions before choosing non-RFC 1918 ranges.
- Address classes are independent of **allocation**: a private address can be statically or dynamically allocated; a public IP is a separate Azure resource.
- **Q: Is `172.32.1.1` RFC 1918 private?** **A:** No. The RFC 1918 `172` range ends at `172.31.255.255`.

## 3. CIDR and subnet masks

- IPv4 has **32 bits**. `/n` fixes the first `n` network bits; the remaining `32 - n` bits select addresses within that block.
- Total addresses = `2^(32 - prefix length)`. For a supported Azure IPv4 **subnet**, usable addresses = total minus **5** platform-reserved addresses. Do not apply that subtraction again at the parent VNet level.
- A shorter prefix is larger: `/23` has twice as many addresses as `/24`; `/25` has half as many as `/24`.
- A subnet's start must align to its block boundary. A prefix is not an arbitrary number of addresses beginning at the typed host address.

| Prefix | Dotted mask | Total IPv4 addresses | Azure usable per subnet | Increment |
|---|---|---:|---:|---|
| `/16` | `255.255.0.0` | 65,536 | 65,531 | Third octet spans 0-255 |
| `/20` | `255.255.240.0` | 4,096 | 4,091 | Third octet in blocks of 16 |
| `/22` | `255.255.252.0` | 1,024 | 1,019 | Third octet in blocks of 4 |
| `/23` | `255.255.254.0` | 512 | 507 | Third octet in blocks of 2 |
| `/24` | `255.255.255.0` | 256 | 251 | Fourth octet spans 0-255 |
| `/25` | `255.255.255.128` | 128 | 123 | Fourth octet in blocks of 128 |
| `/26` | `255.255.255.192` | 64 | 59 | Fourth octet in blocks of 64 |
| `/27` | `255.255.255.224` | 32 | 27 | Fourth octet in blocks of 32 |
| `/28` | `255.255.255.240` | 16 | 11 | Fourth octet in blocks of 16 |
| `/29` | `255.255.255.248` | 8 | 3 | Fourth octet in blocks of 8 |

`/16` in the usable column means **if the entire `/16` is one subnet**. A `/16` VNet divided into many subnets has five reserved addresses in each subnet, not just five in total.

### Worked example: find the network and range

Given `10.40.7.173/26`:

1. `/26` leaves 6 host bits: `2^6 = 64` addresses.
2. The last octet's block boundaries are `0`, `64`, `128`, and `192`. `173` falls in the `128-191` block.
3. Network prefix: `10.40.7.128/26`; complete range: `10.40.7.128-10.40.7.191`.
4. Azure reserves `.128-.131` and `.191`; assignable range is `10.40.7.132-10.40.7.190`, or **59** addresses.

- **Q: Is `10.40.7.173/26` the canonical subnet prefix?** **A:** No. It identifies an address in `10.40.7.128/26`; use the aligned network address to specify that subnet.
- **Q: Why not use textbook `total - 2`?** **A:** Azure reserves the first four and last IPv4 addresses of **each subnet**, so a `/24` has 251 assignable addresses, not 254.

## 4. Carving, variable sizes, and summarization

For equal-size subdivisions, child subnet count = `2^(child prefix - parent prefix)`.

```text
10.40.0.0/16
  ├── 10.40.0.0/24      10.40.0.0 - 10.40.0.255
  ├── 10.40.1.0/24      10.40.1.0 - 10.40.1.255
  ├── 10.40.2.0/24      10.40.2.0 - 10.40.2.255
  └── ... 10.40.255.0/24

256 /24 blocks; 256 addresses per block; 251 usable in each Azure subnet.
If all 256 blocks are created as subnets: 256 x 251 = 64,256 usable addresses.
```

### Variable-length subnet mask: one worked plan

| Purpose | CIDR | Complete address range | Azure usable |
|---|---|---|---:|
| VNet parent | `10.40.0.0/20` | `10.40.0.0-10.40.15.255` | Not a subnet; do not subtract five here |
| AKS nodes | `10.40.0.0/22` | `10.40.0.0-10.40.3.255` | 1,019 |
| App workloads | `10.40.4.0/23` | `10.40.4.0-10.40.5.255` | 507 |
| Application Gateway | `10.40.6.0/24` | `10.40.6.0-10.40.6.255` | 251 |
| Private Endpoints | `10.40.7.0/25` | `10.40.7.0-10.40.7.127` | 123 |
| Azure Firewall | `10.40.7.128/26` | `10.40.7.128-10.40.7.191` | 59 |
| GatewaySubnet | `10.40.7.192/27` | `10.40.7.192-10.40.7.223` | 27 |
| Reserved for future | `10.40.7.224/27` and `10.40.8.0/21` | `10.40.7.224-10.40.15.255` | Not yet allocated as subnets |

- The example is an address-planning exercise: place resources in the topology and subnet required by their service. A dedicated Private Endpoint subnet is an operational choice, not a platform requirement.
- `10.40.0.0/20` summarizes the whole example, including the reserved space. Advertise a summary only when the receiving side can route every address in that summary safely; unused space may be blackholed. More-specific routes can still override the summary.
- **Q: How many `/26` subnets fit in a `/24`?** **A:** Four: offsets `.0`, `.64`, `.128`, and `.192`. Four Azure subnets provide `4 x 59 = 236` usable addresses, not the 251 usable in one `/24`.
- **Q: Can I create `10.40.4.0/24` and `10.40.4.128/25` as separate subnets in the same VNet?** **A:** No. The second is contained in the first, so the ranges overlap.

## 5. Azure IPv4 reservations and private IP allocation

For `10.40.1.0/24`:

| Address | Azure reservation |
|---|---|
| `10.40.1.0` | Network address |
| `10.40.1.1` | Azure default gateway |
| `10.40.1.2`, `10.40.1.3` | Azure DNS mappings |
| `10.40.1.255` | Last address, reserved for broadcast convention |
| `10.40.1.4-10.40.1.254` | Assignable to supported resources: 251 addresses |

- Azure does not provide general L2 broadcast even though it reserves the last IPv4 address. Do not design discovery around broadcast or assume the gateway responds to ping.
- **Dynamic private IP:** Azure selects an available address; allocation is not guaranteed to be sequential. On an ARM VM NIC it generally persists through stop/deallocation; deleting the NIC or moving it to another subnet releases/changes the address.
- **Static private IP:** select an available, unreserved subnet address on the Azure IP configuration. Azure reserves it while assigned; a move to a different subnet requires an address in the new subnet.
- Do not configure a conflicting static address only inside the guest OS. Keep the Azure NIC configuration and OS networking consistent; use DHCP in the guest where supported.
- **Q: Does dynamic mean the VM's private IP changes on every reboot?** **A:** No. For an ARM NIC it normally stays assigned across reboot and VM deallocation; it can change when the NIC is deleted, reassigned, or moved.
- **Q: Can I reserve `.10` for an unspecified future VM simply by naming it?** **A:** Not as a free-standing Azure private-IP reservation. Record the intent in IPAM and coordinate allocation; an address is actually held by a supported resource/IP configuration.

## 6. Sizing for peak, growth, and failure

1. Identify the service, SKU, required dedicated/delegated subnet, and service-specific minimum.
2. Count **peak concurrently allocated IPs**, not just current VMs: NIC IP configurations, internal load-balancer frontends, endpoints, service instances, and platform-specific allocations.
3. Add autoscale maximum, rolling-deployment/upgrade surge, replacement overlap, HA/failover and expected growth. Avoid counting the same resource twice.
4. Choose an aligned subnet with `2^(32-prefix) - 5 >= required usable IPs`; leave headroom and record the assumptions. Unused parent space is **not** automatically usable by a full subnet.
5. Validate subnet and VNet quotas, downstream service restrictions, deployment behavior, and IP utilization alarms. Address capacity alone does not prove service capacity.

### Worked VM/subnet example

| Requirement | Simultaneously needed addresses |
|---|---:|
| Peak VM instances | 80 |
| Rolling replacement / scale-out surge | 20 |
| Internal load-balancer frontend | 1 |
| Other planned IP configurations/endpoints | 4 |
| Additional growth reserve | 20 |
| **Total required** | **125** |

- `/25` gives 123 usable: **too small** even though it contains 128 total addresses.
- `/24` gives 251 usable: meets this estimate, leaving `251 - 125 = 126` assignable addresses. It is not a guarantee of other service quotas or future fit.
- If 20 extra IPs are intended as **20% headroom**, first state the denominator and round upward; a fixed `+20` and a percentage are not interchangeable.
- **Q: Why can deployment fail when average utilization is low?** **A:** Scale-out, rolling replacement, platform allocations, or an upgrade surge can consume the remaining contiguous or individual addresses at the same time.

## 7. Service-specific subnet decisions

| Service | Subnet requirement / sizing | Design trap |
|---|---|---|
| Azure Firewall | Dedicated `AzureFirewallSubnet`, at least `/26` | Do not place application VMs there; reserve for service growth |
| Azure Bastion | Dedicated `AzureBastionSubnet`, `/26` for current Basic/Standard/Premium deployments | Developer SKU does not require this subnet; do not confuse it with a VM jump-host subnet |
| VPN Gateway | Dedicated `GatewaySubnet`; `/27` or larger for non-Basic VPN SKUs | Basic can use `/29`; coexistence and future configurations may require larger; gateway-subnet NSGs and `0.0.0.0/0` UDRs are unsupported |
| Application Gateway v2 | Dedicated subnet; `/24` recommended, not universally mandatory | Count maximum instances plus private frontend IPs and five Azure reservations; multiple gateways in the subnet share capacity |
| Azure Route Server | Dedicated `RouteServerSubnet`, `/26` | Reserve its prefix separately from Firewall and GatewaySubnet |
| DNS Private Resolver | Separate delegated inbound and outbound endpoint subnets, at least `/28` each | Inbound endpoint has a subnet IP; outbound endpoint uses a dedicated subnet but not an equivalent inbound VIP |
| Private Endpoint | Private IP configuration(s) from a suitable subnet; no dedicated subnet required | Plan per target/subresource and IP configuration, not blindly one address per entire PaaS account |
| NAT Gateway | Associated with one or more eligible workload subnets; public IPs/prefixes attach to the NAT Gateway | No dedicated NAT Gateway subnet and no subnet-private IP are required for the gateway itself |
| Delegated PaaS | A subnet delegated to the service type, sized per service/SKU | Delegation grants the service specific subnet operations; sharing, NSG, routing, and minimum size depend on that service |

- Private Endpoints cannot be deployed in a delegated subnet. Plan separate endpoint and delegated-service subnets when both are needed.
- **Application Gateway example:** 30 maximum instances + 1 private frontend + 5 reserved = 36 total addresses. `/27` has only 32 total and cannot fit this estimate; `/26` has 64, but `/24` is recommended for v2 autoscale and maintenance.
- **Q: Does NAT Gateway create a public subnet or permit inbound connections?** **A:** No. It supplies outbound SNAT for supported flows from associated subnets; unsolicited inbound connections are not enabled by the NAT association.
- **Q: Does subnet delegation grant an application access to a PaaS database?** **A:** No. It allows service-specific subnet integration; database identity, authorization, DNS, and firewall rules remain separate.

## 8. AKS IP planning: node, pod, and service ranges

| Model | Node IPs | Pod IPs | Consequence |
|---|---|---|---|
| Azure CNI Overlay | VNet node subnet | Separate overlay CIDR; each node receives a `/24` pod block | Conserves VNet IPs; off-cluster pod egress is translated to node IP; direct external pod-IP access is not the normal model |
| Azure CNI Pod Subnet | VNet node subnet | Separate VNet pod subnet, dynamic allocation or static blocks | Pods can be directly reachable from connected networks; size node and pod subnets independently |
| Azure CNI Node Subnet, legacy | VNet node subnet | Same VNet subnet as nodes | Address demand is tied to node count and configured pod capacity; external source-IP behavior differs from Pod Subnet |
| Kubernetes Service CIDR | Virtual cluster service IPs, not Azure subnet IPs | Separate from node/pod allocation | Must not overlap the VNet or connected network ranges; cluster DNS service IP is within this CIDR |

### Worked overlay example

- Assume maximum **100 nodes** and an upgrade surge of **5**: plan at least **105 node IPs**, plus any other subnet consumers and growth. A `/25` provides 123 usable and fits the 105 nodes alone, but verify additional allocations and headroom.
- Overlay pod CIDR must have at least **105 `/24` blocks**. A `/18` contains 64 blocks and fails; a `/17` contains 128 blocks and fits this node/surge count. Check CIDR restrictions, all node pools, and any simultaneous upgrades.
- The overlay pod CIDR is not an Azure subnet: do not subtract five for every per-node overlay `/24`.

### Worked flat-network example

- Legacy Node Subnet with 20 peak nodes, 2 surge nodes, and `maxPods = 30`: `(20 + 2) x (1 node IP + 30 pod IPs) = 682` planned IPs, **before** other subnet consumers.
- `/23` has 507 usable and fails; `/22` has 1,019 usable and covers 682 plus 337 other/growth IPs. Recalculate for additional node pools, independent surge settings, and service-specific allocation behavior.
- Pod Subnet **dynamic** mode allocates pod addresses in batches of 16 per node and replenishes when its free pool is low. Count system pods, allocation slack, churn, and separate node-subnet capacity.
- Pod Subnet **static-block** mode assigns `/28` blocks to each node. Example: `maxPods=30` needs two blocks (32 addresses); one is reserved per node, leaving 31 pod addresses. `maxPods=32` needs three blocks, leaving 47 pod addresses.
- The overlay pod CIDR must not overlap the cluster subnet or directly connected networks, and the Service CIDR must not overlap the pod, node, or connected ranges. Otherwise a destination may be mistaken for an internal pod or service.
- **Q: The node subnet has free IPs, but new pods remain in `ContainerCreating`. Why?** **A:** In Pod Subnet mode the separate pod subnet or node's allocation pool can be exhausted. Inspect pod events, subnet usage, allocation batches, and CNI errors.
- **Q: Do all AKS CNI configurations consume one VNet IP for every pod?** **A:** No. Overlay uses a separate pod CIDR; flat options use VNet IPs and have different allocation and source-IP behavior.

## 9. Public IP, private subnet, NAT, and internet reachability

| Mechanism | Association | Inbound | Outbound |
|---|---|---|---|
| Public IP on a VM NIC | Public IP resource on NIC IP configuration | Possible with route, NSG, and host/service permission | Can provide explicit outbound connectivity |
| Public Load Balancer | Public frontend, rule, healthy backend | Distributes matching incoming flows | Requires supported explicit outbound configuration when outbound is needed |
| NAT Gateway | Attached to eligible subnet; uses public IPs/prefixes | Does not accept unsolicited inbound flows | Provides explicit SNAT; no application-layer inspection |
| Firewall/NVA | Workload UDR points to the appliance; appliance has its own egress path | Depends on service, rules, and destination NAT design | Can inspect and forward egress; return path must be symmetric |
| Private Endpoint | Private NIC/IP in consumer VNet | Clients initiate connections to a specific private-link target | Not a generic internet-egress device |

- **Azure `private subnet` is a specific setting:** `defaultOutboundAccess = false` disables the implicit default outbound method for VMs in the subnet. It does **not** forbid a VM public IP, public load-balancer ingress, explicit NAT Gateway, or firewall egress.
- For API versions released after **March 31, 2026**, new VNets default to private subnets; the portal also defaults to private subnets. Older API versions retain their earlier default, and existing VNets are not automatically changed. Explicitly configure and test required egress.
- Azure's system `0.0.0.0/0 -> Internet` route by itself is **not** a public IP or proof that internet access works. Egress still needs a supported outbound method plus appropriate network rules.
- A UDR directing `0.0.0.0/0` to a firewall/NVA sends matching traffic to that next hop instead of using a subnet NAT Gateway directly. Plan the firewall's own onward connectivity and return path.
- In existing nonprivate subnets, default outbound IPs may still be assigned even with explicit egress. Changing the subnet to private requires existing VMs to be stopped/deallocated for the change to take effect on their NICs.
- **Q: Can a VM in an Azure private subnet reach the internet?** **A:** Yes, through an explicitly configured method such as NAT Gateway, a public IP, configured Standard Load Balancer outbound rules, or an appropriately routed firewall/NVA.
- **Q: Why does a new VM fail to download OS updates?** **A:** Check the subnet's default outbound setting, explicit egress, route, NSG/firewall, DNS, and destination. An Internet next hop alone is insufficient.

## 10. Routing, peering, and overlap

Azure merges system routes, gateway-propagated routes, and subnet UDRs. Route lookup generally uses the **longest matching prefix**; for equal prefixes, UDRs take precedence over BGP, then ordinary system routes, subject to documented exceptions.

| Destination | Effective route candidates | Selected path |
|---|---|---|
| `10.50.2.10` | `10.50.2.0/24 -> appliance`; `10.50.0.0/16 -> gateway`; `0.0.0.0/0 -> internet` | `/24 -> appliance` |
| `10.50.9.10` | `10.50.0.0/16 -> gateway`; `0.0.0.0/0 -> appliance` | `/16 -> gateway`; a default UDR does not beat a more-specific route |
| `8.8.8.8` | `0.0.0.0/0 -> appliance` UDR; `0.0.0.0/0 -> Internet` system | UDR wins for this equal prefix |

- The table assumes no competing special-purpose routes. VNet, peering, and service-endpoint system routes are preferred over BGP routes even when the BGP prefix is more specific. Service endpoints and Private Endpoints also have special override rules: inspect effective routes rather than extrapolating ordinary precedence.
- Separate unconnected VNets may reuse or overlap address ranges, even in the same Region or subscription. Ordinary full-VNet peering requires non-overlapping address spaces; peering is not transitive.
- Hybrid and cross-cloud routing generally requires unique, non-overlapping **effective** prefixes. If readdressing is not immediately possible, supported **VPN Gateway NAT** can translate overlapping on-premises-to-Azure site-to-site IPsec ranges on eligible route-based SKUs. Configure unique translated prefixes, rules, and BGP route translation where applicable.
- VPN Gateway NAT is **not** Azure NAT Gateway: it is not internet egress, and VPN Gateway NAT does not support VNet-to-VNet or point-to-site connections. Private Link can expose a specific service between overlapping networks without peering, but it does not provide general network transit.
- Peering a hub to two spokes does not make spoke-to-spoke transit automatic. Configure supported forwarding, routing, firewall policy, and return routes, or use a transit design such as Virtual WAN.
- **Q: Can a `/0` UDR force all traffic through a firewall?** **A:** Not necessarily. A more-specific VNet, peering, gateway, service-endpoint, or Private Endpoint route can take precedence; design specific routes and verify actual effective paths.
- **Q: Two branches and Azure all use `10.0.1.0/24`. Can they connect unchanged?** **A:** Not as ordinary routed networks. Readdress or use supported cross-premises VPN NAT with distinct translated prefixes and verify both directions, DNS, and BGP.

## 11. Private Endpoint IPs and DNS

```text
Client in spoke or on-premises
  -> DNS resolves service hostname to the Private Endpoint IP
  -> permitted route and network controls to endpoint subnet
  -> approved Private Endpoint -> specific service resource/subresource
  -> service authenticates and authorizes request
```

- DNS records normally map the service's **standard hostname** to a private endpoint address via a private DNS zone or correctly configured custom forwarding. The client must use a resolver that can see the right private zone.
- DNS resolution is not connectivity: VNet links/forwarders and records solve the name; routing, Private Endpoint network policies, firewall, and service authorization solve different problems.
- A Private Endpoint does not automatically disable public access. Restrict or disable the target service's public network access separately when required.
- Endpoint consumption depends on target service and subresources; for example, Storage Blob and File use distinct subresources. Include private endpoint IP configurations, additional regional endpoints, and failover in the IP budget.
- Enabling NSG/UDR policy for Private Endpoints is a **subnet setting** with specific route-override rules. Do not assume a generic `0.0.0.0/0` UDR automatically overrides a Private Endpoint path.
- **Q: Why does a private endpoint exist but the application still reaches the public endpoint?** **A:** The application's resolver may still return the public IP. Check DNS server/forwarding, private zone records and links, client caching, and the actual resolved address before checking network policy.
- **Q: Does a successful DNS lookup prove the application can read a private Storage account?** **A:** No. Check endpoint approval, TCP reachability, service firewall, correct Storage subresource, and data-plane authorization independently.

## 12. IPv6 and dual-stack design

- IPv6 addresses have **128 bits** and use hexadecimal groups; `::` compresses consecutive zero groups. DNS `AAAA` records resolve IPv6 addresses; `A` records resolve IPv4.
- Azure supports IPv4-only and dual-stack VNets; an Azure IPv6 subnet prefix must be exactly `/64`. Dual-stack gives supported resources distinct IPv4 and IPv6 configurations; it is not automatic protocol translation.
- A public IPv6 address is not made safe by its prefix alone: design IPv6 NSG rules, routing, exposure, monitoring, and application behavior independently from IPv4.
- Check the entire path for current SKU/region support. Azure Firewall, Virtual WAN, and Route Server have important IPv6 limitations; a dual-stack edge does not imply the internal inspection path is dual-stack.
- StandardV2 NAT Gateway supports IPv6 outbound where available; do not assume an IPv4-only NAT Gateway or an IPv6-capable Load Balancer performs NAT64.
- **Q: Can I use a `/80` for an Azure VNet IPv6 subnet to conserve addresses?** **A:** No. Azure IPv6 subnets use `/64`; plan a sufficiently large VNet IPv6 space to allocate the required `/64` subnets.
- **Q: An IPv4 firewall policy exists; is IPv6 equally protected?** **A:** Not automatically. Check IPv6 routes and compatible inspection/security controls end to end; otherwise IPv6 may bypass the intended IPv4 path.

## 13. Enterprise IPAM, expansion, and migration

### Allocation workflow

1. Inventory on-premises, VPN clients, branch networks, existing cloud VNets/VPCs, Kubernetes pod/service CIDRs, and planned partner/DR connectivity.
2. Reserve non-overlapping parent blocks per organization/region/environment and allocate aligned child blocks per VNet and subnet. Reserve platform ranges and verify product-specific prohibited ranges.
3. Record owner, environment, Region, CIDR, purpose, lifecycle, route domain, and dependencies in an authoritative IPAM system. Azure Virtual Network Manager IPAM supports nested pools and automated non-overlapping allocations within a pool.
4. Represent external/on-premises allocations in the same planning process; automatic allocation cannot detect ranges absent from its inventory. Enforce allocation through IaC, reviews, and policy.
5. Monitor free individual addresses **and** free contiguous blocks; available capacity can be fragmented. Reconcile deployed resources against IPAM and alert before planned scale/upgrade peaks.

### When a subnet fills up

- First identify the constrained pool: node subnet, pod subnet, Private Endpoint subnet, gateway subnet, or SNAT ports. Free IPs elsewhere in the VNet do not fix that subnet.
- Remove only verified unused allocations. Preserve required endpoints, services, and rollback capacity.
- Create a new non-overlapping subnet in available VNet space and migrate/redeploy according to the resource's supported movement and outage model. If the VNet has no space, add an approved non-overlapping VNet address prefix, then create the subnet.
- Changing an in-use subnet's IPv4 range generally requires moving/removing its resources first; service-specific restrictions apply. Expanding a VNet address space does **not** automatically expand an existing subnet.
- If the VNet is peered, validate the new range against peers and connected networks, then synchronize peering after the address-space change. Update UDRs, BGP/on-prem routes, firewall allowlists, DNS, monitoring, and IaC as appropriate.
- Roll out in stages, test both directions and failover, and retain a tested rollback; moving a NIC or recreating a managed service can change its private IP and dependencies.
- **Q: A `/24` subnet is full but its VNet has an unused `/16` address space. Can the workload automatically use the rest?** **A:** No. IPs must be allocated from a subnet. Add a suitable subnet and migrate/scale using service-supported methods, or resize only when permitted.

## 14. Troubleshooting and staff-level scenarios

| Symptom | Investigate | Fix / prove |
|---|---|---|
| VM scale-out or gateway deployment fails | Subnet available IPs, maximum instance count, surge, resource quotas, service minimum | Allocate capacity; repeat a peak-scale or deployment-surge test |
| Peering creation fails | Entire VNet CIDR ranges, peer status and permissions | Select non-overlapping ranges or redesign; verify both peering directions and effective routes |
| Private service resolves to public IP | Client resolver, DNS forwarding, private zone links and record | Correct DNS; run the lookup from the failing client, then test TCP and authorization |
| Private IP resolves but connection times out | Route, NSG, endpoint policies, destination firewall, port and return path | Use effective routes and Network Watcher; prove the actual source-to-destination flow |
| Traffic bypasses inspection | More-specific system/BGP/endpoint route, wrong source subnet, missing forwarding or asymmetric return path | Add a supported route/inspection design; validate next hop and firewall logs for both directions |
| Outbound connections fail under concurrency despite free subnet IPs | SNAT-port usage, connection lifetime/retries, destinations, NAT/firewall metrics | Reuse connections, reduce churn, or scale supported egress capacity; load-test to the target concurrency |
| New subnet has no internet access | Private-subnet setting, explicit egress, UDR, DNS, NSG/firewall | Configure the intended outbound path and test from the workload |
| Regional failover cannot connect to dependencies | DR address overlap, missing peering/route/DNS, stale allowlists, exhausted standby capacity | Reserve non-overlapping DR space and rehearse failover under representative load |

- **Q: Is IP exhaustion the same as SNAT-port exhaustion?** **A:** No. Subnet exhaustion prevents private address allocation; SNAT-port exhaustion prevents new outbound connections despite available private IPs. Monitor and size both independently.
- **Q: Why does `10.40.0.0/16` in two disconnected VNets work but fail when peered?** **A:** Isolated routing domains can reuse addresses; full-VNet peering needs non-overlapping address spaces to route to an unambiguous destination.
- **Q: Is an NSG a firewall appliance or a route?** **A:** Neither. It is a stateful filter; effective routes choose the path, and an NVA/Azure Firewall supplies separate centralized inspection when configured.

## 15. Hard gotchas and interview sound bites

### Gotchas

- Five reserved addresses apply **per Azure IPv4 subnet**; a parent VNet's capacity is reduced again each time it is partitioned.
- A subnet with 100 free addresses can still lack a contiguous block required by a service that allocates prefixes.
- A `0.0.0.0/0` route does not override more-specific routes, create SNAT, or prove that a private subnet can reach the internet.
- Default NSG rules can allow VNet-to-VNet traffic; separate subnets do not automatically establish a zero-trust boundary.
- Private DNS zone linkage does not create peering or network reachability; peering does not automatically create correct private DNS records.
- `GatewaySubnet`, `AzureFirewallSubnet`, and `AzureBastionSubnet` have distinct service requirements; NAT Gateway does not need its own subnet.
- A VNet address range and its in-use subnets have different resize constraints. Peering synchronization is a separate step after a VNet address-space change.
- A `/24` overlay block per AKS node is not 251 Azure-subnet usable IPs; overlay pod blocks and VNet subnets are different allocation domains.

### Sound bites

- \"Allocate address space for failure and change, not just today's VM count.\"
- \"CIDR answers which addresses; routes answer where; NSGs answer whether; NAT answers what source the destination sees.\"
- \"Private Endpoint is a private path to a service, not a substitute for DNS, identity, or public-access controls.\"
- \"Subnet IP exhaustion and SNAT exhaustion are different capacity problems with different remedies.\"
- \"Azure private subnet disables default outbound access; it does not prohibit explicitly configured inbound or outbound connectivity.\"

## 16. Quick reference

| Item | Interview value / rule |
|---|---|
| Azure IPv4 subnet size | `/29` smallest; `/2` largest, subject to service constraints |
| Azure IPv4 reserved per subnet | First four and last address |
| `/24`, `/26`, `/27`, `/28`, `/29` usable IPv4 | 251, 59, 27, 11, 3 respectively |
| Equal-size child blocks | `2^(child prefix - parent prefix)` |
| Azure IPv6 subnet size | Exactly `/64` |
| Firewall / dedicated Bastion / Route Server subnet | `/26`, with each service's required name; Bastion Developer differs |
| Non-Basic VPN Gateway subnet | `/27` or larger; verify topology/SKU |
| Application Gateway v2 | `/24` recommended; instance/frontend sizing still applies |
| AKS Overlay | One `/24` pod block per node, including surge nodes |
| AKS Pod Subnet dynamic mode | Pod IPs allocated to nodes in batches of 16 |
| VNet peering | Non-transitive; full-VNet peering requires non-overlapping address space |
| Default outbound for new VNets | Private-subnet default for API versions released after March 31, 2026; older APIs/existing VNets differ |

Verify service-specific limits, SKU/region availability, and deployment API behavior before production use.
