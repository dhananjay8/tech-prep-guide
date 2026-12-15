# AWS Networking, Edge & Content Delivery — Staff/Principal Interview Deep Dive

## 1. Mental Model: Traffic Flows in Layers

A single user request passes through several decisions before reaching your application:

```text
User
  │
  ▼  "Which IP/endpoint?"
Route 53 (DNS + routing policy)
  │
  ▼  "Can I serve from the edge?"
CloudFront / Global Accelerator
  │
  ▼  "Should I allow this request?"
AWS WAF / Shield
  │
  ▼  "Which backend target?"
API Gateway / ALB / NLB
  │
  ▼  "Which path inside the VPC?"
VPC Route Table / Subnet / NACL
  │
  ▼  "Is this connection allowed?"
Security Group / ENI
  │
  ▼
Application / Database / AWS Service
```

Each layer answers a different question. Staff-level answers separate these concerns cleanly.

---

## 2. VPC, Subnets, and Gateways

### VPC fundamentals

A VPC is an isolated software-defined network in an AWS Region. Inside it you define:
- **CIDR block** (IPv4/IPv6)
- **Subnets** (partitioned across Availability Zones)
- **Route tables** (decide next hop)
- **Internet gateways (IGW)**, **NAT gateways**, **VPC endpoints**

### Public vs private subnet

```text
Public Subnet
   Route Table:
      10.0.0.0/16  -> local
      0.0.0.0/0    -> igw-xxx
   Hosts: ALB, NAT Gateway, bastion, public-facing EC2

Private Subnet
   Route Table:
      10.0.0.0/16  -> local
      0.0.0.0/0    -> nat-xxx
   Hosts: app servers, databases, internal services
```

A subnet is **public only because its route table points 0.0.0.0/0 to an IGW**; the name alone means nothing.

### IGW vs NAT Gateway

| Feature | Internet Gateway | NAT Gateway |
|---|---|---|
| Direction | Bidirectional | Outbound only |
| Needs public IP on instance | Yes | No |
| Elastic IP | No | Yes |
| Typical use | Public ALB/EC2 | Private subnet updates/APIs |
| Cost | No hourly charge | Hourly + data processing charge |

### NAT capacity and operating limits

- A **public NAT gateway** uses an Elastic IP and a public-subnet route to an IGW; private workloads route `0.0.0.0/0` to the NAT gateway. A private NAT gateway is a different connectivity option, not an internet-egress replacement.
- A zonal NAT gateway starts at **5 Gbps**, scales to **100 Gbps**, and scales from **1 million to 10 million packets/second**. These are gateway limits, not a guaranteed application throughput.
- Each NAT IPv4 address supports up to **55,000 concurrent connections per destination IP, destination port, and protocol**. Connection reuse reduces pressure; extra NAT addresses or separate egress paths add capacity, subject to quotas and partner allowlists.
- Diagnose connection exhaustion with `ErrorPortAllocation`; correlate `PacketsDropCount`, connection counts, and downstream errors. Adding application replicas alone can increase NAT pressure.
- NAT gateways do not accept security groups. Apply workload SGs and appropriate subnet NACLs; public NAT incurs hourly, processing, and applicable transfer charges.

### Outbound-only IPv6 with Egress-Only IGW

IPv6 addresses are globally unique, but internet reachability depends on routes and security controls. Use an **Egress-Only Internet Gateway** route for outbound-only IPv6 access; it blocks internet-initiated connections.

---

## 3. Security Groups vs NACLs

| Feature | Security Group | NACL |
|---|---|---|
| Scope | ENI / resource | Subnet |
| Stateful | Yes | No |
| Default behavior | New SG: no inbound, outbound allowed; rules can change | Default NACL allows all; new custom NACL initially denies all |
| Rule type | Allow only | Allow + Deny |
| Evaluation | All rules evaluated together | Rules evaluated in number order |
| Return traffic | Automatically allowed | Must be explicitly allowed |

Production pattern:
- Use **Security Groups** as the primary firewall (fine-grained, least privilege).
- Use **NACLs** as coarse subnet-level guardrails (e.g., block known bad IP ranges).

### NACL evaluation trap

NACL rules are evaluated starting from the lowest rule number; the **first matching rule wins**, regardless of any higher-numbered rule that would otherwise contradict it. A broad `ALLOW` at a low rule number (for example, allow `0.0.0.0/0` on 443 at rule 100) silently defeats a `DENY` added afterward at a higher number (rule 200). Place explicit `DENY` rules at a lower number than any broad `ALLOW` they must override, and verify by rule number, not by creation order.

### Return ports and multiple interfaces

- For an external client connecting to HTTPS, the server subnet's NACL needs inbound destination port **443** and outbound access to the client's **ephemeral destination port**. For an outbound HTTPS client, the directions reverse.
- Ephemeral ranges depend on the client OS and intermediate services: a common Linux range is `32768-60999`, modern Windows commonly uses `49152-65535`, and NAT gateways use `1024-65535`. Verify the real range; do not assume every client uses one OS default.
- SGs automatically permit tracked response traffic; they do not need a separate ephemeral-port return rule. NACLs and OS firewalls still need correct bidirectional rules.
- With two EC2 ENIs in different subnets, Linux may reply through the wrong interface or drop ingress through strict reverse-path filtering (`rp_filter`). Inspect `ip rule`, `ip route`, and per-interface settings; use source-based policy routing with the correct subnet gateway. Do not blindly disable filtering globally.
- **Q: Does TGW Appliance Mode fix a two-ENI Linux host's return route?** **A:** No. Appliance Mode controls the inspection attachment's flow path; the host still needs correct OS routing and filtering.

---

## 4. VPC Connectivity Options

### VPC Peering

```text
VPC A (10.0.0.0/16)          VPC B (172.31.0.0/16)
      │                              │
      └──── VPC Peering Connection ──┘
```

- Direct, point-to-point Layer 3 connection.
- **Non-transitive**: A↔B and B↔C does **not** mean A↔C.
- **No overlapping CIDRs** between peered VPCs.
- Routes and Security Groups must be configured on both sides.
- **Q: Can two VPCs with identical CIDR blocks coexist in the same AWS account?** **A:** Yes. AWS does not block creating VPCs with overlapping or identical CIDRs; the conflict only surfaces when you attempt to connect them (peering, Transit Gateway attachment, or a shared VPN/Direct Connect path), all of which require non-overlapping routes. Plan non-overlapping ranges upfront if there is any realistic chance the VPCs will need to connect later, rather than assuming overlap is safe just because nothing has failed yet.

### AWS Transit Gateway (TGW)

```text
                    ┌───────────────┐
    VPC-A  ────────▶│               │
    VPC-B  ────────▶│ Transit GW    │──── VPN / Direct Connect
    VPC-C  ────────▶│               │
    Shared-Svc ────▶│               │
                    └───────────────┘
```

TGW is a regional cloud router that supports transitive routing. Key capabilities:
- Attachments: VPC, VPN, Direct Connect Gateway, cross-Region peering.
- **Route tables per attachment**: implement segmentation (prod vs dev, shared services spoke model).
- Cross-Region peering uses AWS backbone with encrypted traffic.
- A VPC attachment routes only through subnets enabled in the same AZ; traffic to an AZ without an enabled subnet cannot reach the TGW from that AZ.

### TGW Appliance Mode and symmetric routing

By default, TGW keeps a flow's egress traffic in its originating AZ but does not guarantee the return path uses the same appliance instance when a multi-AZ inspection VPC is involved. Stateful appliances (firewalls, IDS/IPS) then see only one direction of a flow and drop it.

- **Appliance Mode**, enabled on the inspection VPC's attachment, pins both directions of a flow to the same AZ's appliance for the life of the flow, including internet-bound traffic.
- Correct VPC and TGW route-table associations and routes must steer both directions through inspection. Routes can be static or propagated; route propagation is not a prerequisite for Appliance Mode.
- Deploy an appliance instance in every AZ used by Appliance Mode; a single-AZ appliance reintroduces a cross-AZ dependency for flows originating elsewhere.

### AWS PrivateLink and VPC Endpoints

**PrivateLink** is the technology; **VPC endpoints** are the resource you create.

```text
Consumer VPC                          Provider VPC
   │                                      │
   ├── Interface Endpoint (ENI) ─────────┤
   │   (private IP in your subnet)        │
   │                                      │
   └── Traffic stays on AWS backbone; no public internet
```

Two endpoint types:

| Type | Targets | Mechanism | Notes |
|---|---|---|---|
| **Gateway Endpoint** | S3, DynamoDB | Route table target | Free, no ENI |
| **Interface Endpoint** | Most AWS services + PrivateLink SaaS | ENI in subnet | Hourly per ENI + data processing |

| Concern | Gateway endpoint | Interface endpoint |
|---|---|---|
| Traffic destination | Service's public address, reached through a service-prefix-list route | Endpoint ENI's private address, usually via private DNS |
| Cross-VPC / hybrid use | Cannot extend through peering, TGW, VPN, or Direct Connect; create an endpoint in each consuming VPC | Reachable through supported routed connectivity with correct DNS and security controls |
| Filtering | Workload SG, subnet NACL, endpoint policy, and service permissions | Endpoint SG on TCP 443, workload rules, endpoint policy where supported, and service permissions |
| Cost | No additional endpoint charge | Hourly per AZ and processing charges; cross-AZ transfer may also apply |

Gateway endpoints do **not** use PrivateLink. For same-Region S3/DynamoDB, their service-prefix-list route normally wins over the less-specific NAT/IGW default route; associate every required subnet route table.

### Private endpoint DNS and container dependencies

- Enable VPC `enableDnsSupport` and `enableDnsHostnames`, plus the interface endpoint's **private DNS**, when using the normal AWS service hostname. Custom DNS needs a correct forwarding/private-zone path; creating an endpoint does not rewrite arbitrary DNS servers.
- Resolve the hostname from the actual task/pod/instance. A private ENI answer proves DNS mapping, not successful routing or IAM authorization. Check endpoint SG ingress on TCP 443, workload egress, endpoint policy, resource policy, and execution-role permissions.

| Private Fargate dependency | Endpoint or path |
|---|---|
| ECR authentication/API and registry | Interface endpoints `com.amazonaws.<region>.ecr.api` and `com.amazonaws.<region>.ecr.dkr` |
| ECR image layers in S3 | S3 gateway endpoint associated with the task subnet route tables |
| Configured Secrets Manager secrets | `com.amazonaws.<region>.secretsmanager` |
| `awslogs` delivery | `com.amazonaws.<region>.logs` |
| Other registries or external APIs | Explicit NAT/other supported egress; ECR endpoints do not cover them |

For current Linux Fargate platform versions, plan both ECR endpoints plus S3 access. Fargate tasks do not require ECS control-plane interface endpoints merely to run; add service-specific paths for the features actually used. Image pulls and configured secrets/logging use the **execution role**, while application SDK calls use the **task role**.

PrivateLink advantages:
- Works even with **overlapping CIDRs** between consumer and provider.
- No need for VPC peering or Transit Gateway for service access.
- Unidirectional: consumer initiates, provider cannot initiate back.

### Centralized PrivateLink hub pattern

```text
Spoke VPCs (prod, dev, qa)
      │
      │ Transit Gateway or Cloud WAN
      ▼
Shared-Services VPC  ──► Interface Endpoints for S3, Lambda, Kinesis, Secrets Manager
      │
      └── Private Hosted Zones shared via Route 53 Profiles / Resolver
```

DNS is the tricky part: AWS-managed Private DNS for interface endpoints only works in the endpoint VPC. Use a **custom Private Hosted Zone** associated with spoke VPCs, or **Route 53 Profiles**, to resolve service names centrally.

---

## 5. Hybrid Connectivity: Direct Connect and VPN

### Site-to-Site VPN

```text
On-Prem Router
   │
   ├── IPSec tunnel over public internet
   ▼
Virtual Private Gateway (VGW) attached to VPC
   │
   ▼
VPC subnets
```

- Quick to set up; encrypted over internet.
- Latency/jitter depend on internet path.
- Supports static or BGP dynamic routing.

### Direct Connect (DX)

```text
On-Prem Data Center
   │
   ├── Dedicated fiber to AWS DX Location
   ▼
AWS Direct Connect
   │
   ├── Private VIF  -> VPC via VGW/DX Gateway
   └── Public VIF   -> public AWS services (S3, DynamoDB)
```

- Private, predictable, lower-latency path.
- Connections: 1/10/100/400 Gbps.
- DX Gateway aggregates multiple DX connections across Regions.

### Resilient hybrid design

```text
On-Prem
   │
   ├── Primary: Direct Connect (active)
   └── Backup: Site-to-Site VPN (failover)
          │
          ▼
   AWS VPC / Transit Gateway
```

Staff point: **Do not rely on a single DX location.** Use diverse physical paths and two DX locations if needed.

---

## 6. DNS: Route 53

### Routing policies

| Policy | Use Case |
|---|---|
| **Simple** | Single record, no health checks |
| **Weighted** | Canary, A/B testing, migration |
| **Latency-based** | Route to lowest-latency Region |
| **Failover** | Primary/secondary with health checks |
| **Geolocation** | Compliance or localization |
| **Geoproximity** | Biased routing by geographic bias |
| **Multi-value** | Return multiple healthy IPs |

### Route 53 Resolver for hybrid DNS

```text
On-Prem DNS                              Route 53 (VPC)
   │                                          │
   │ Conditional forwarder for aws.example.com │
   └────────────────────────────────────────▶│
                                              │
                                              ▼
                                       Inbound Resolver Endpoint
                                              │
                                              ▼
                                       Private Hosted Zone
```

For VPC-to-VPC or on-prem-to-VPC name resolution, use:
- **Inbound endpoints**: on-prem DNS can query Route 53.
- **Outbound endpoints + resolver rules**: VPC can forward queries to on-prem DNS.
- **Private hosted zone associations**: share zones across accounts/VPCs.

### Cross-account private hosted zone association

A private hosted zone (PHZ) is associated with specific VPCs; association does not cross accounts automatically. To let a VPC in Account B resolve a PHZ owned by Account A:

1. In Account A (the PHZ owner), create a VPC association authorization naming Account B's VPC.
2. In Account B, associate that VPC with Account A's hosted zone; the authorization must exist first or the association request fails.
3. Repeat the authorization per VPC; one authorization does not cover every VPC in the consuming account.

For many spoke VPCs, prefer centrally shared PHZs or Route 53 Profiles over per-VPC authorization sprawl.

### Staff trap: DNS TTL and failover

DNS failover is **not instantaneous** because health detection and resolver/client caching affect timing. Low TTLs can help, but do not assume every client observes a change at the TTL boundary.

---

## 7. Edge and Content Delivery

### CloudFront

CloudFront is a global CDN with **edge locations** + **regional edge caches**.

```text
User in Berlin
   │
   ▼
Frankfurt Edge Location
   │
   ├── Cache hit: return object immediately
   └── Cache miss: fetch from Origin (ALB/S3/API Gateway)
```

Key behaviors:
- **Origins**: S3, ALB, EC2, API Gateway, custom HTTP servers. Lambda@Edge is a function associated with CloudFront events, not an origin.
- **Cache policies**: TTL, query string, headers, cookies.
- **Origin request policies**: what to forward to origin.
- **Field-level encryption / signed URLs**: protect private content.
- **WAF integration**: block attacks at the edge.

### Recovering the real viewer IP behind CloudFront

CloudFront terminates the viewer's TCP connection, so the origin's TCP peer is CloudFront, not the viewer:
- Without an existing `X-Forwarded-For`, CloudFront creates it from the viewer's connection IP. With an existing header, CloudFront **appends** the observed viewer IP; earlier entries can be viewer-supplied.
- An ALB in its default append mode then appends its observed CloudFront peer IP. Parse the chain **right to left**, trusting only the explicitly configured proxy path; never assume the left-most value is genuine.
- Example: a viewer sends a spoofed `192.0.2.10`; CloudFront observes `198.51.100.20`; ALB sees edge IP `203.0.113.30`. The app may receive `192.0.2.10, 198.51.100.20, 203.0.113.30`: the viewer is `198.51.100.20`, not the first entry.
- Alternatively, forward CloudFront-generated `CloudFront-Viewer-Address` through an origin request policy. Parse its IP/port safely, including IPv6, and accept it only on the protected CloudFront origin path.
- Restrict direct origin access independently. An arbitrary forwarded header is not authentication; test spoofed headers and alternate routes before using the value for access control or rate limiting.

### Restricting a custom origin to CloudFront only

An ALB or EC2 origin with a public listener can still be reached directly, bypassing CloudFront/WAF, unless access is restricted:
- Scope the origin's security group to the AWS-managed CloudFront origin-facing prefix list instead of `0.0.0.0/0`.
- Add a CloudFront origin custom header with a secret value, and reject requests at the origin (listener rule or application check) that lack it.
- For an S3 origin, use Origin Access Control instead; a prefix-list/secret-header pattern is for non-S3 custom origins.

### Global Accelerator

```text
User anywhere
   │
   ▼
Global Accelerator static Anycast IP
   │
   ▼
AWS backbone routes to nearest healthy endpoint
   │
   ▼
ALB/NLB/EC2 in chosen Region
```

Use Global Accelerator when:
- You need **static IP addresses**.
- You need **UDP** or non-HTTP traffic.
- You want deterministic regional failover independent of DNS caching.

### CloudFront vs Global Accelerator

| Dimension | CloudFront | Global Accelerator |
|---|---|---|
| Layer | HTTP/HTTPS (L7) | TCP/UDP (L4) |
| Caching | Yes | No |
| Static IPs | No | Yes |
| Protocols | HTTP/S, WebSocket | TCP, UDP, HTTP/S |
| Best for | Static/dynamic content caching | Real-time, gaming, VoIP, static-IP failover |

---

## 8. Load Balancers

### Application Load Balancer (ALB)

- Layer 7 (HTTP/HTTPS).
- Path-based, host-based routing, redirects, fixed responses.
- Targets: EC2, ECS, EKS pods, Lambda, IP addresses.
- Integrates with WAF, Cognito, OIDC.

### Network Load Balancer (NLB)

- Layer 4 (TCP/UDP/TLS).
- Designed for high-throughput, low-latency Layer 4 traffic; avoid assuming a fixed requests-per-second guarantee.
- Client IP preservation depends on target type, protocol, and target-group settings.
- Static IP per AZ.
- Targets: EC2, IP, ALB, ECS/EKS.

### Gateway Load Balancer (GWLB)

- Transparently routes traffic through third-party appliances (firewalls, IDS/IPS).
- GENEVE protocol encapsulation.
- Useful for centralized inspection with VPCs.

### ALB vs NLB vs API Gateway

| Concern | ALB | NLB | API Gateway |
|---|---|---|---|
| Layer | L7 | L4 | L7 + API management |
| Path routing | Yes | No | Yes |
| Throttling/auth | Basic | No | Built-in |
| Latency | Low | Ultra-low | Slightly higher |
| Use case | Microservices HTTP | TCP/VoIP/gaming | Serverless APIs, external developers |

### TLS, health checks, and legacy load balancers

| Concern | ALB | NLB |
|---|---|---|
| TLS | HTTPS listener terminates TLS; HTTPS targets create a separate encrypted backend connection | TLS listener terminates TLS; TCP listener on 443 can pass encrypted traffic through for termination at the target |
| Health checks | HTTP/HTTPS path and configurable response-code matcher; gRPC uses its own health-check settings | TCP, HTTP, or HTTPS checks; a TCP success alone does not prove an HTTP business operation works |
| Client address | Reverse proxy; use a validated forwarded-header chain | Preservation depends on target type, protocol, and target-group settings; Proxy Protocol v2 requires target support |
| Addressing | DNS endpoint; do not hardcode changing node IPs | Static address per enabled AZ; use EIPs where supported for internet-facing IPv4 |

- **Classic Load Balancer (CLB)** is the previous-generation option with HTTP/HTTPS and TCP/SSL listeners. Recognize it in legacy migrations; prefer ALB or NLB for new designs based on routing/protocol needs.
- Do not claim NLB is always cheaper: compare load-balancer hours, LCU/NLCU dimensions, TLS processing, traffic, and transfer costs.
- For fixed inbound IPs in front of an ALB, use Global Accelerator or a supported NLB-to-ALB target configuration. This is different from fixing outbound API-call source IPs with NAT.

### ALB health-check and HTTP-error diagnosis

1. Verify target registration, enabled AZ, application bind address (`0.0.0.0` or the appropriate interface), target port, and health-check protocol/path.
2. Permit **ALB SG -> target SG** on application/health ports and ALB SG egress to targets; allow NACL return ports on both sides.
3. Test the health URL from the VPC using the actual target address and health-check Host header. Default HTTP success is **200**; a login or HTTPS redirect commonly fails unless deliberately included in the matcher. Prefer a dedicated, unauthenticated health endpoint.
4. Separate **timeout** from **502**: timeouts suggest reachability or a slow target; ALB-generated 502 can indicate a target reset, malformed response, or backend TLS handshake failure. Compare `elb_status_code` and `target_status_code` in access logs.
5. Use target-health reason codes and `HTTPCode_ELB_5XX_Count` versus target 5xx metrics; do not hide a protocol/configuration error by simply extending timeouts.

### Tiered load balancers: public-facing vs internal

Not every load balancer belongs on the internet. A common pattern puts an internet-facing load balancer in front of an edge/API tier, then a second, internal (no public IP, resolved only inside the VPC) load balancer in front of a backend tier that only the edge tier should reach:

```text
Internet -> public ALB -> frontend/API service -> internal ALB -> backend services
```

- The internal ALB's security group allows traffic only from the frontend tier's security group, not from the internet or the public ALB's listener directly.
- This differs from a CloudFront VPC-origin design: here the internal load balancer fronts a private backend tier reached only from inside the VPC, not from the edge.

---

## 9. Network Security Services

### AWS WAF

Sits in front of CloudFront, ALB, API Gateway, AppSync.

Capabilities:
- Managed rule groups (core, known bad inputs, bot control).
- Rate-based rules (IP blocking).
- Custom rules on URI, headers, query strings, body, geo.
- CAPTCHA and challenge actions.

### AWS Network Firewall

Stateful L3–7 firewall inside VPC.

```text
Private Subnet App
   │
   ▼
Route Table: 0.0.0.0/0 -> Firewall Endpoint
   │
   ▼
AWS Network Firewall
   │
   ▼
NAT Gateway / Internet / Transit Gateway
```

Use cases:
- Centralized egress filtering.
- Domain-based allow/deny lists.
- Deep packet inspection between VPCs.

### AWS Shield

- **Shield Standard**: free, protects against common DDoS.
- **Shield Advanced**: 24/7 DRT, cost protection, detailed visibility.

---

## 10. Cross-Region and Global Network Design

### Multi-Region Transit Gateway peering

```text
        ┌──────────────────┐                ┌──────────────────┐
        │ TGW us-east-1    │◄──────────────►│ TGW eu-west-1    │
        │  ├── VPC-A       │   TGW peering  │  ├── VPC-C       │
        │  ├── VPC-B       │   (encrypted   │  └── VPC-D       │
        │  └── VPN/DX      │    backbone)   │     VPN/DX        │
        └──────────────────┘                └──────────────────┘
```

- TGW peering is **regional-to-regional**; not transitive through a third Region.
- Route tables on each TGW control what each attachment can reach.

### AWS Cloud WAN

A managed WAN service that simplifies global network:
- Core network spans Regions.
- Attachments are VPCs, TGWs, VPN, DX.
- Centralized segment-based policies.

Use Cloud WAN when you need a **single global network fabric** rather than per-Region TGW peering.

### VPC endpoint centralization at scale

```text
Spoke VPCs
   │
   │ Transit Gateway / Cloud WAN
   ▼
Shared Services VPC
   ├── Interface endpoints (Kinesis, Lambda, SQS, etc.)
   └── Custom Private Hosted Zones
   │
   └── Route 53 Profiles shared via RAM
```

Best practices:
- Deploy endpoints in **two or more AZs** for HA.
- Share PHZs across accounts using Route 53 Profiles or cross-account associations.
- Use **endpoint policies** to restrict which principals can use the endpoint.

---

## 11. IPv6 Considerations

- IPv6 addresses are globally unique; routes, security groups, and NACLs determine reachability. Use an egress-only IGW route for outbound-only access.
- Dual-stack VPCs use both IPv4 and IPv6.
- IPv6 CIDRs are /56 from AWS; subnets are /64.
- Security Groups and NACLs can have separate IPv6 rules.

---

## 12. VPC Observability and Security Inspection

### VPC Flow Logs

VPC Flow Logs capture IP-level metadata (5-tuple, bytes, action) for traffic on ENIs.

```text
ENI (EC2, ALB, RDS, etc.)
   │
   ├── Accepted traffic
   └── Rejected traffic
   │
   ▼
VPC Flow Logs
   │
   ├── CloudWatch Logs (near real-time, search)
   └── S3 (cheap long-term, Athena analysis)
```

- Do **not** capture packet payload.
- Use for troubleshooting, audit, anomaly detection, and cost attribution.
- Mirror flow logs to S3 and query with Athena/Glue for large-scale analysis.

### Traffic Mirroring

Traffic Mirroring copies raw packets from a source ENI to a target ENI for deep packet inspection.

```text
App ENI
   │
   └── Traffic Mirror Session
          │
          ▼
   Monitoring ENI (IDS/IPS, packet analyzer)
```

Use cases:
- Intrusion detection.
- Malware analysis.
- Network forensics.
- Compliance capture when flow logs are insufficient.

### GuardDuty

GuardDuty analyzes CloudTrail, VPC Flow Logs, and DNS logs using ML + threat intelligence.

```text
VPC Flow Log / CloudTrail / DNS Log
   │
   ▼
GuardDuty
   │
   ├── Reconnaissance (port scans)
   ├── Instance compromise (crypto-mining, backdoor)
   ├── Data exfiltration
   └── Account credential misuse
   │
   ▼
Security Hub / SNS / EventBridge
```

---

## 13. Centralized Security VPC and SaaS Isolation

### Centralized security VPC with Transit Gateway

```text
                    ┌────────────────────┐
                    │  Security / Shared   │
                    │      Services VPC    │
                    │  ├── Network Firewall│
                    │  ├── NAT Gateways    │
                    │  └── VPC Endpoints   │
                    └──────────┬───────────┘
                               │
              ┌────────────────┼────────────────┐
              │                │                │
              ▼                ▼                ▼
         Spoke VPC-A     Spoke VPC-B      Spoke VPC-C
         (Prod)           (Dev)            (DB)
```

Benefits:
- Single egress path for inspection and logging.
- Shared services (endpoints, DNS, NAT) reduce cost and complexity.
- Spoke VPCs cannot reach the internet directly.

### B2B SaaS / multi-tenant isolation

| Isolation Model | Mechanism | Use Case |
|---|---|---|
| **VPC per tenant** | Separate account/VPC per customer | High-security, regulated tenants |
| **Shared VPC with per-tenant SG/ENI** | Security groups + IAM boundaries | Cost-efficient, lower isolation |
| **PrivateLink-based service** | Expose only the service endpoint | Vendor SaaS model, no CIDR coordination |

Staff point: VPC-per-tenant limits blast radius but increases operational overhead. Use PrivateLink to avoid CIDR conflicts between tenant VPCs and your service VPC.

---

## 14. Hybrid and Zero-Trust Networking

### Zero-trust, least-privilege VPC segmentation

"Inside the VPC" is not an implicit trust boundary. Chain security groups so each hop allows only the specific caller and port it needs, with everything else denied by the default-deny posture:

```text
Internet -> WAF -> ALB (SG: 443 from internet)
         -> App tier (SG: 8080 from ALB's SG only)
         -> DB tier (SG: 5432 from App tier's SG only)
```

- Reference source/destination by **security group ID**, not CIDR ranges, so the rule still holds as instances scale or move across subnets.
- The internet can reach only the ALB's listener port; the app tier is unreachable directly from the internet, and the DB tier is unreachable from anything but the app tier.
- This is a VPC-internal segmentation pattern; it complements, and is distinct from, SASE-style zero trust for external/remote-worker access below.

### SASE / Zero Trust hybrid access

```text
Corporate Users / Remote Workers
   │
   ▼
Secure Web Gateway (Zscaler / SASE)
   │
   ▼
IPSec VPN or PrivateLink
   │
   ▼
AWS Landing Zone VPCs
```

- No implicit trust based on network location.
- Identity-aware proxy controls access.
- Useful when enterprises mandate SASE before cloud access.

### Direct Connect resiliency

```text
On-Prem DC
   │
   ├── DX Location A (primary)
   │       └── VIF -> DX Gateway -> VPC / TGW
   │
   └── DX Location B (secondary)
           └── VIF -> DX Gateway -> VPC / TGW
```

Always plan dual DX locations and use BGP for automatic failover.

---

## 15. CIDR Planning and IP Address Management

### IPv4 CIDR rules

- VPC CIDR: `/16` to `/28`.
- Subnet CIDR: same range as VPC.
- AWS reserves **5 IP addresses** per subnet: the first four (network address, `.1` VPC router, `.2` DNS server, `.3` reserved for future use) plus the last address in the range (network broadcast, not supported in a VPC but still reserved).
- A `/24` subnet has only **251 usable IP addresses**.

### IPAM (IP Address Manager)

- Plan CIDRs across accounts and Regions.
- Avoid overlapping ranges that break peering.
- Allocate pools by environment/Region.

### EKS / container networking gotcha

With the default IPv4 VPC CNI, pods consume VPC IPs. Diagnose `InsufficientFreeAddressesInSubnet` and CNI allocation errors using subnet free addresses, node ENI limits, warm pools, and peak rollout demand.

- Existing subnets cannot simply be resized in place. Add a non-overlapping **secondary VPC CIDR**, create larger subnets, and migrate/recreate node capacity; adding a CIDR alone does not move pods. Ranges such as `100.64.0.0/16` are examples, not universal defaults: check corporate, VPN, carrier, and service overlap.
- **VPC CNI custom networking** can allocate pods from separate pod subnets using `ENIConfig`; plan AZ mapping, routes, and security groups. It conserves the original node-subnet range but still consumes VPC addresses.
- **IPv4 prefix delegation** uses `ENABLE_PREFIX_DELEGATION=true` and `/28` blocks, each containing 16 addresses. Use a supported VPC CNI version and instance type; adjust kubelet `max-pods` appropriately.
- Prefix allocation needs **contiguous aligned /28 blocks**, not just enough scattered free IPs. `InsufficientCidrBlocks` can occur in a fragmented subnet; use new subnets or subnet CIDR reservations. Tune `WARM_PREFIX_TARGET`, `WARM_IP_TARGET`, and `MINIMUM_IP_TARGET` to balance startup speed and address use.
- IPv6 clusters or a deliberately chosen alternative networking model can reduce IPv4 pressure; do not equate VPC CNI custom networking with a non-VPC overlay.
- Size for nodes, pods, platform ENIs, warm capacity, rolling-update surge, and a lost AZ. **Prove:** a scale-out plus rollout succeeds at peak load without IP allocation errors.

---

## 16. Hard AWS Gotchas

### VPC / Subnet
- **CIDR overlap** blocks peering; plan with IPAM.
- **Subnet size**: a `/24` gives only 251 usable IPs; EKS clusters can exhaust IPs fast.
- **Implicit router**: the VPC router handles all routing; you do not manage it directly.
- **NACL return traffic**: stateless, so ephemeral port ranges must be allowed.
- **NAT Gateway per AZ**: routing multiple AZs through one NAT creates a cross-AZ dependency and transfer cost. Use per-AZ NAT gateways when zonal egress resilience is required.
- **Fixed outbound source IP**: a per-AZ NAT design means each AZ egresses with a different Elastic IP, which breaks a downstream allowlist expecting one static IP. When a third party requires a single fixed source IP for outbound calls, route that traffic through one NAT gateway (with its Elastic IP) or a dedicated egress path instead of per-AZ NAT, accepting the single-AZ dependency it reintroduces for that path.

### Connectivity
- **VPC Peering is not transitive**; do not build a large mesh.
- **TGW cross-Region peering** incurs data-transfer charges.
- **Interface endpoint AZs**: provide endpoint ENIs in the workload AZs where practical; cross-AZ endpoint traffic can add cost and a zonal dependency. Compare AZ IDs across accounts.
- **Direct Connect** does not provide automatic redundancy; plan for dual locations.
- **Unused Elastic IPs** are charged if not attached.

### DNS
- **Route 53 private DNS** only works inside associated VPCs; use Resolver/PHZ sharing for cross-VPC.
- **TTL** determines failover speed; balancing TTL with query cost is key.

### Edge
- **CloudFront cache invalidations** can incur charges above the included allowance; design cache keys and TTLs carefully.
- **CloudFront origin failover** requires origin groups.
- **Global Accelerator** routes by health check; still consider data sovereignty.
- **WAF rate-based rules** use a configurable evaluation window and request threshold; they are not a precise per-second limiter.

---

## 17. Staff-Level Interview Sound Bites

- "A subnet is public because its route table points 0.0.0.0/0 to an IGW, not because of its name."
- "VPC peering is point-to-point and non-transitive; Transit Gateway is the cloud router for transitive hub-and-spoke."
- "PrivateLink exposes a service, not a whole VPC, and works across overlapping CIDRs."
- "Security Groups are stateful resource firewalls; NACLs are stateless subnet firewalls."
- "CloudFront caches at the edge; Global Accelerator routes over the AWS backbone to the nearest healthy endpoint."
- "For global networks, TGW peering works, but Cloud WAN gives you a single core network with segment policies."
- "Plan CIDRs with IPAM; overlapping ranges kill peering."
- "One NAT Gateway per AZ; otherwise a single AZ outage takes down cross-AZ egress."

---

## 18. Textual Mind Map: Network Request Journey

```text
User Request
   │
   ├── DNS Layer (Route 53)
   │      ├── Which endpoint? -> Latency / Geo / Failover / Weighted
   │      └── TTL affects failover speed
   │
   ├── Edge Layer
   │      ├── CloudFront: cache / WAF / signed URLs
   │      └── Global Accelerator: static IP / UDP / L4 failover
   │
   ├── Security Layer
   │      ├── WAF: L7 rules, bot control
   │      ├── Shield: DDoS
   │      └── Network Firewall: L3–L7 VPC egress
   │
   ├── Load Balancing Layer
   │      ├── ALB: L7 path/host routing
   │      ├── NLB: L4 high throughput, static IP
   │      └── API Gateway: throttling, auth, usage plans
   │
   ├── Routing Layer
   │      ├── VPC Route Table -> subnet -> NACL
   │      └── Transit Gateway / Cloud WAN / Peering / VPN / DX
   │
   ├── Enforcement Layer
   │      ├── Security Group (stateful)
   │      └── ENI -> instance/pod
   │
   └── Application / Data Layer
          ├── Compute: EC2 / ECS / EKS / Lambda
          ├── Storage: S3 / EBS / EFS
          └── Database: RDS / Aurora / DynamoDB
```

---

## 19. Quick Reference Tables

### Network service selection

| Need | Service |
|---|---|
| Expose REST/HTTP API | API Gateway / ALB |
| Private VPC-to-VPC (2–10) | VPC Peering |
| Many VPCs + on-prem hub-and-spoke | Transit Gateway / Cloud WAN |
| Access AWS service privately from VPC | VPC Endpoint / PrivateLink |
| Dedicated on-prem connection | Direct Connect |
| Cheap encrypted backup path | Site-to-Site VPN |
| CDN / caching | CloudFront |
| Static IP + ultra-low-latency global routing | Global Accelerator |
| L7 web firewall | AWS WAF |
| VPC intrusion/egress firewall | AWS Network Firewall |

### Routing policy selection

| Goal | Route 53 Policy |
|---|---|
| Simple single target | Simple |
| 90/10 canary | Weighted |
| Lowest latency per user | Latency-based |
| Automatic failover | Failover |
| Country-level compliance | Geolocation |
| Return multiple IPs | Multi-value |

---

## 20. VPC Lattice — Cross-VPC Service Networking

VPC Lattice provides application-layer (HTTP/HTTPS) service networking across accounts and VPCs with built-in routing and IAM-based authorization.

Key points:
- Define services with friendly names and expose them across accounts/VPCs.
- Path and header-based routing; integrates with TLS and AWS WAF.
- Backends: ALB/NLB, IP/instance, Lambda, ECS/EKS services.
- Central access policies with IAM; avoid peering/security group sprawl.

When to use which:
- Use VPC Lattice for cross-account, cross-VPC HTTP(S) routing with IAM auth.
- Use PrivateLink (interface endpoints) to expose a single service privately without routing (works with overlapping CIDRs; unidirectional consumer->provider).
- Use Transit Gateway/Cloud WAN for L3 routing between many networks; combine with Lattice or PrivateLink for L7 access.
- Use Cloud Map for service discovery only (no policy or L7 routing).

---

## 21. Networking Pricing Gotchas

| Charge | Watch out for |
|---|---|
| NAT Gateway | Hourly per gateway + per-GB data processing; one per AZ for HA |
| PrivateLink / Interface endpoints | Hourly per ENI + per-GB data processing |
| Transit Gateway | Hourly per attachment + per-GB processed |
| Cross-AZ traffic | Service/path-specific charges and exemptions; do not assume a universal per-GB price |
| Direct Connect | Port hourly + data transfer out; no free egress |
| CloudFront | Cache misses can add origin requests/compute and origin-specific transfer costs; AWS-origin transfer to CloudFront is generally waived |

---

## 22. Networking Deep-Dive Additions

### Route 53 record types

| Record | Purpose |
|---|---|
| **A** | Map a domain to an IPv4 address |
| **AAAA** | Map a domain to an IPv6 address |
| **CNAME** | Alias one domain to another (cannot be used at zone apex) |
| **MX** | Mail exchange / email routing |
| **TXT** | Verification, SPF, DKIM, general records |
| **NS** | Delegates DNS to nameservers |
| **Alias** | AWS-specific; maps an apex/domain to an AWS resource (ELB, CloudFront, S3 website) |

Staff note: Alias records can be used at the zone apex. Queries for aliases to supported AWS resources are not charged; target health affects routing only when supported and configured.

### Route 53 Resolver endpoints and rules

For hybrid DNS, Route 53 Resolver bridges on-premises and VPC name resolution.

- **Inbound endpoints**: let on-prem DNS servers query private Route 53 hosted zones.
- **Outbound endpoints + resolver rules**: forward VPC DNS queries to on-prem DNS.
- **Conditional forwarding**: forward only specific domains (e.g., `corp.local`) while resolving AWS names locally.

```text
On-Prem DNS                          VPC / Route 53
   │                                          │
   │  Query aws.example.com                    │
   ├─────────────────────────────────────────►│ Inbound endpoint
   │                                          │ Private hosted zone
   │◄─────────────────────────────────────────┤
   │
   │  Query corp.local
   │
   VPC outbound endpoint with resolver rule
   │
   ▼
On-Prem DNS forwarder
```

### CloudFront cache behaviors, origin groups, and access control

- **Cache behavior**: per-path-pattern rules for TTL, query strings, headers, cookies, compression, and viewer protocol.
- **Origin group**: primary + secondary origin for failover on timeout/5xx.
- **Origin Access Control (OAC) / OAI**: restrict S3 bucket access to CloudFront only.
- **Field-level encryption**: encrypt sensitive fields at the edge with a public key; only the origin can decrypt with its private key.
- **Signed URLs / signed cookies**: time-limited, IP-restricted access to private content.

### CloudFront signed URL vs S3 pre-signed URL

Both grant time-limited access to a private object, but they solve
different problems:

| | CloudFront signed URL | S3 pre-signed URL |
|---|---|---|
| **Where it's enforced** | At the CDN edge, in front of CloudFront | Directly against S3, no CDN involved |
| **Needs CloudFront in front of the bucket** | Yes | No |
| **Caching and global edge delivery** | Yes — benefits from CDN caching | No — every request hits S3 directly |
| **Extra controls available** | Can combine with signed cookies, custom policies (IP range, date range), field-level encryption | Limited to the IAM signer's permissions and expiry |
| **Typical use case** | Private video/static content served at scale through a CDN | One-off authenticated access to a specific object (upload/download links), no CDN needed |

Rule of thumb: if CloudFront already fronts the content, use CloudFront
signed URLs/cookies so you get edge caching and policy controls together.
If clients talk to S3 directly (for example, direct browser upload or a
short-lived download link with no CDN), a pre-signed URL is simpler and
avoids standing up a distribution just for one access pattern.

### CloudFront Functions vs Lambda@Edge

| Feature | CloudFront Functions | Lambda@Edge |
|---|---|---|
| Runtime | Lightweight JavaScript | Node.js / Python |
| Execution | Lightweight logic at CloudFront edge | More complex logic at CloudFront edge |
| Use case | Header manipulation, URL rewrites, cache-key changes | Complex logic, body transforms, external service calls |

### AWS WAF rule types and WebACL structure

- **Managed rule groups**: AWS Managed Rules (baseline, known bad inputs, SQLi, LFI/RFI), partner rules.
- **Rate-based rules**: count matching requests over a configurable evaluation window and apply the configured action after the threshold is exceeded; not a precise per-second limiter.
- **Custom rules**: match URI, query string, body, headers, geo-location, IP sets.
- **Bot Control / Account Takeover Prevention**: managed rules for bot mitigation.
- **WebACL capacity units (WCU)**: each rule consumes capacity; WebACL has a hard capacity limit.

### AWS Network Firewall rule groups

A firewall policy is a collection of rule groups attached to VPC subnets.

| Rule Group Type | What It Does |
|---|---|
| **Stateful** | Inspects traffic bidirectionally; supports 5-tuple, domain/URL, Suricata IPS rules |
| **Stateless** | Simple allow/deny by 5-tuple |
| **Domain list** | Allow/deny outbound traffic to specific domains |
| **Suricata-compatible IPS** | Intrusion-prevention signatures |

### Direct Connect details

- **Dedicated connection**: 1 / 10 / 100 / 400 Gbps physical port provisioned by AWS.
- **Hosted connection**: sub-1 Gbps to 10 Gbps via an AWS Direct Connect Partner.
- **LAG (Link Aggregation Group)**: bundle multiple ports for higher throughput and redundancy.
- **Virtual Interfaces (VIF)**:
  - **Private VIF**: reach a VPC via VGW or DX Gateway.
  - **Public VIF**: reach public AWS services (S3, DynamoDB) with public IPs.
  - **Transit VIF**: connect to a Transit Gateway for many VPCs.
- **DX Gateway**: spans Regions; connect on-prem to VPCs in multiple Regions.
- **Resilience**: use dual DX locations and a VPN backup path.

### Site-to-Site VPN components and patterns

Components:

- **Customer Gateway (CGW)**: the on-prem router/device represented in AWS.
- **Virtual Private Gateway (VGW)**: AWS-side VPN concentrator attached to a VPC.
- **Transit Gateway VPN**: terminate VPN on a Transit Gateway to serve many VPCs.

Routing patterns:

- **Static routing**: simple, single tunnel.
- **BGP dynamic routing**: multiple paths, automatic failover, route advertisement.
- **VPN CloudHub**: connect multiple on-prem sites through a single VGW using BGP.

### Gateway Load Balancer (GWLB) deep dive

GWLB transparently inserts third-party network appliances into the traffic path.

```text
Client
   │
   ▼
GWLB
   │ GENEVE encapsulation
   ▼
Security Appliance (EC2 ENI)
   │
   ▼
GWLB
   │
   ▼
Destination
```

- Operates at Layer 3/4 transparently.
- Uses **GENEVE** protocol to preserve original packet metadata.
- Appliances can live in a separate inspection VPC.
- Common with centralized security VPCs for firewall/IDS/IPS inspection.

### VPC Flow Log key fields

Flow logs capture metadata, not payload. Useful fields:

| Field | Meaning |
|---|---|
| `srcaddr` / `dstaddr` | Source and destination IP |
| `srcport` / `dstport` | Source and destination port |
| `protocol` | IANA protocol number |
| `packets` / `bytes` | Transfer volume |
| `start` / `end` | Time window |
| `action` | ACCEPT or REJECT |
| `log-status` | OK, NODATA, SKIPDATA |

Use cases:
- Troubleshoot connectivity (find REJECT entries due to SG/NACL).
- Security analysis and anomaly detection.
- Cost attribution by source/destination.

### AWS Network Manager

- Global dashboard for Transit Gateway and Cloud WAN networks.
- Visualize topology, monitor events, and automate route updates.
- Useful for large multi-Region or multi-account network operations.

---

## 23. Seven-Component Connectivity Matrix

These seven services solve completely different problems. Choosing correctly depends on **what you are connecting** (public internet, VPCs, SaaS, physical offices) and **at which OSI layer** the connection happens.

| Service | Primary Use Case | OSI Layer | Key Characteristic |
|---|---|---|---|
| **API Gateway** | Expose, secure, and manage REST/HTTP APIs | L7 (Application) | Rate limiting, auth, API routing |
| **NAT Gateway** | Private subnet resources get outbound-only internet access | L4 (Transport) | Outbound only; blocks internet-initiated inbound |
| **VPC Peering** | Connect two VPCs point-to-point | L3 (Network) | Free; non-transitive; no CIDR overlap |
| **Transit Gateway** | Interconnect thousands of VPCs + on-prem via central hub | L3 (Network) | Transitive routing; cloud router |
| **PrivateLink** | Unidirectionally expose one service to other VPCs | L4 (Transport) | Powers Interface Endpoints; allows overlapping CIDRs |
| **VPC Endpoint** | Privately reach AWS services or PrivateLink services | L3/L4 | Gateway (S3/DynamoDB, free) or Interface (ENI) |
| **Direct Connect** | Dedicated physical fiber from on-prem to AWS | L1/L2 (Physical) | Bypasses public internet entirely |

### Decision cheat sheet

- Expose a REST API with auth + rate limiting → **API Gateway**
- Private DB needs outbound updates but no inbound → **NAT Gateway**
- Connect 2–3 VPCs cheaply → **VPC Peering**
- Hub-and-spoke for dozens/hundreds of VPCs + on-prem → **Transit Gateway**
- Reach S3 or a SaaS app privately without opening the network → **VPC Endpoint / PrivateLink**
- Physical, ultra-stable, high-speed on-prem link → **Direct Connect**

---

## 24. One-Line Service Map

```text
Route 53       -> DNS
Route Table    -> where packets go
SG             -> stateful resource firewall
NACL           -> stateless subnet firewall
IGW            -> VPC internet connectivity
NAT Gateway    -> private-resource outbound internet
ALB            -> L7 HTTP routing
NLB            -> L4 TCP/UDP/TLS
VPC Peering    -> VPC <-> VPC
TGW            -> network hub
PrivateLink    -> private service exposure
VPC Endpoint   -> private access to services
Direct Connect -> dedicated hybrid connectivity
VPN            -> encrypted hybrid connectivity
```

---

## 25. Packet-Flow Mental Models

### Public inbound request

```text
1. DNS              -> Route 53        "Where?"
2. Global edge      -> CloudFront      "Edge / caching?"
3. HTTP security    -> WAF             "Allow request?"
4. Entry point      -> ALB / API Gateway
5. Network routing  -> Route Table
6. Network security -> NACL + Security Group
7. Compute          -> Node.js / Lambda / ECS
8. Dependencies     -> Redis / RDS / S3
```

### Private subnet -> internet (outbound)

```text
Node.js app
   │
   ▼
Security Group
   │
   ▼
Private subnet Route Table -> 0.0.0.0/0
   │
   ▼
NAT Gateway (public subnet)
   │
   ▼
Internet Gateway
   │
   ▼
Vendor API / Internet
```

### Private subnet -> AWS service

```text
Application
   │
   ▼
VPC Endpoint / PrivateLink
   │
   ▼
S3 / DynamoDB / other AWS service
```

### Large enterprise hub-and-spoke

```text
VPC ─┐
VPC ─┼──> Transit Gateway ──> On-Prem
VPC ─┘                        │
                        Direct Connect / VPN
```

### Full-stack request path (multi-AZ)

```text
                    INTERNET / USERS
                          │
                       Route 53
                        "Where?"
                          │
                       CloudFront
                     "Edge / caching?"
                          │
                          WAF
                      "Allow request?"
                          │
              ┌───────────┴───────────┐
              │                       │
         API Gateway                ALB
         Serverless               HTTP / L7
              │                       │
           Lambda                 ECS/EC2
              │                       │
              └───────────┬───────────┘
                          │
══════════════════════════ VPC ══════════════════════════

        AZ-A                            AZ-B
   ┌────────────────┐            ┌────────────────┐
   │ Public Subnet  │            │ Public Subnet  │
   │ ALB / NAT-A    │            │ ALB / NAT-B    │
   └───────┬────────┘            └───────┬────────┘
           │                             │
   ┌───────▼────────┐            ┌───────▼────────┐
   │ Private Subnet │            │ Private Subnet │
   │ App / Lambda   │            │ App / Lambda   │
   └───────┬────────┘            └───────┬────────┘
           │                             │
           └────────────┬────────────────┘
                        │
              ┌─────────▼─────────┐
              │ DB Private Subnet │
              │ Aurora/RDS/Redis  │
              └───────────────────┘
```

---

## 26. Comparisons Interviewers Love

| Pair | Answer |
|---|---|
| **SG vs NACL** | SG = stateful + resource-level. NACL = stateless + subnet-level. |
| **NAT vs IGW** | IGW = internet connectivity for public resources. NAT = outbound-only internet for private resources. |
| **ALB vs NLB** | ALB = Layer 7 HTTP. NLB = Layer 4 TCP/UDP. |
| **Route 53 vs ALB** | Route 53 = which endpoint/Region? ALB = which backend target? |
| **Peering vs TGW** | Peering = direct VPC-to-VPC. TGW = hub for many networks. |
| **Peering vs PrivateLink** | Peering = network-to-network connectivity. PrivateLink = expose one specific service privately. |
| **NAT vs VPC Endpoint** | NAT = reach external/public endpoints. VPC Endpoint = private access to AWS services. |
| **VPN vs Direct Connect** | VPN = encrypted tunnel over internet. Direct Connect = dedicated physical connection. |
