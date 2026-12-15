# Nginx, HAProxy, Envoy & Service Mesh

## 1. Proxy and Load-Balancing Mental Model

```text
L4: client TCP/UDP flow -> connection/flow selection -> backend
L7: client HTTP/gRPC -> TLS termination and protocol parsing -> route -> backend
```

L4 does not understand HTTP paths or individual gRPC calls. A long-lived
HTTP/2 connection can pin many streams to one backend. L7 balancing can
distribute new requests across upstreams; an established stream still
needs application-aware draining and reconnection.

| Component | Useful capability | Decision and limitation |
| --- | --- | --- |
| Nginx | Static content, HTTP proxying, TLS, caching, gRPC proxying | Good when web serving and proxying are both needed; dynamic discovery depends on configuration/version |
| HAProxy | TCP/HTTP balancing, ACLs, queues, stick-tables, runtime updates | Strong traffic-control primitives; peer synchronization is not a strongly consistent global limiter |
| Envoy | Dynamic xDS configuration, HTTP/2/gRPC, telemetry, outlier detection | Useful for dynamic service networking; adds configuration and operational complexity |
| ALB / NLB | Managed HTTP routing / connection-level balancing | Managed operations, but service-specific protocol, timeout and target-health semantics |

**Q:** Is L4 balancing broken for gRPC? **A:** No; it balances connections
as designed. The mismatch is expecting per-RPC balancing on one multiplexed
connection. Use appropriate L7 proxying or client-side balancing, and test
long-lived streams, endpoint discovery and connection reuse.

## 2. Nginx Internals and Configuration

- A master process validates configuration and manages workers; workers
  handle traffic with event loops, using `epoll` on Linux.
- Root is not required when unprivileged ports or appropriate capabilities
  are used. Worker count and CPU affinity should match the deployment's CPU
  allocation, not blindly the host's cores.
- `worker_connections` includes client and upstream connections.
  Proxying typically needs at least two sockets per active request path;
  idle pools, HTTP/2 streams, files and memory change the capacity model.
- Reload starts new workers while old workers drain. Long-lived connections
  can retain old workers; inspect reload frequency, memory and drain limits.
- `sendfile` helps eligible file transfers; TLS and buffering paths vary.
  An event loop is not a guarantee of fixed memory or unlimited concurrency.

### Socket and file-transfer settings

- `sendfile on` lets the operating system move eligible file data to the
  network without copying it through the Nginx worker's user-space buffer.
  It is useful for static-file serving, but may not help every TLS,
  compression, or proxying path.
- `tcp_nopush on` can group response headers and the beginning of a file
  into fewer packets when used with `sendfile`. `tcp_nodelay on` avoids
  waiting to combine small writes, which can help latency for interactive
  traffic. They solve different problems; do not enable settings by habit
  without testing the workload.
- `multi_accept` changes how workers accept queued connections. It may help
  in some high-connection-rate workloads, but can also affect fairness.
  Measure connection rate, CPU and request latency before tuning it.
- Keep file-descriptor limits, worker count and connection settings aligned
  with the container's actual CPU and file-descriptor limits. Host-wide
  capacity is not automatically available to a container.

Illustrative HTTP proxy configuration; provide the referenced certificate
and key, and size limits/timeouts from measured demand:

```nginx
worker_processes auto;
worker_rlimit_nofile 65535;
events {
    worker_connections 16384;
}
http {
    limit_req_zone $binary_remote_addr zone=api_limit:10m rate=20r/s;
    upstream backend_api {
        least_conn;
        server 10.0.1.10:8080 max_fails=3 fail_timeout=10s;
        server 10.0.1.11:8080 max_fails=3 fail_timeout=10s;
        keepalive 64;
        keepalive_timeout 30s;
    }
    server {
        listen 443 ssl;
        server_name api.example.com;
        ssl_certificate /etc/nginx/tls/site.crt;
        ssl_certificate_key /etc/nginx/tls/site.key;
        location /api/ {
            limit_req zone=api_limit burst=40 nodelay;
            limit_req_status 429;
            proxy_pass http://backend_api;
            proxy_http_version 1.1;
            proxy_set_header Connection "";
            proxy_set_header Host $host;
            proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto $scheme;
            proxy_connect_timeout 3s;
            proxy_read_timeout 30s;
            proxy_next_upstream error timeout http_502 http_503;
        }
    }
}
```

### Hard gotchas

| Trap | Mechanism and correction |
| --- | --- |
| Assuming old upstream defaults | Before 1.29.7, HTTP proxying defaulted to HTTP/1.0 and required explicit keepalive configuration. From 1.29.7, HTTP/1.1 and upstream keepalive are defaults; inspect the installed version and explicit overrides |
| Treating `keepalive 64` as a connection limit | It caches idle upstream connections per worker, not total active connections; enforce concurrency separately |
| Static upstream DNS | A literal hostname is commonly resolved at configuration load. Use supported upstream `resolve` with a shared-memory zone, or resolver plus variable-based proxying; test TTL changes and URI behavior |
| Wrong timeout hierarchy | Separate client idle, cached-upstream idle, connect, read inactivity and end-to-end deadlines. A peer may close a connection before the proxy reuses it |
| Retrying a write | A failed response does not prove the write was not applied. Respect method/retry semantics and use application idempotency keys for retriable writes |
| Trusting forwarded IPs | Accept forwarding headers only from configured trusted proxies; otherwise clients can spoof rate-limit and audit identities |
| Misreading `location` priority | Exact match wins; find the longest prefix, skip regex if that prefix has `^~`, otherwise test regex in configuration order before using the prefix |

For a simple HTTP proxy path, active-client capacity is roughly
`workers × min(worker_connections, available socket FDs) / 2`.
This is a planning approximation, not an HTTP/2 or memory-capacity guarantee.
Validate under representative TLS, payload, keepalive and connection churn.
For upstream keepalive, make the proxy's idle-cache lifetime shorter than
the backend's idle-close timeout by a safety margin. That lets the proxy
discard an idle connection before the backend closes it. Keep this
upstream connection setting separate from the client-facing idle timeout;
an ALB, Nginx, and the application can each have different timeout rules.

## 3. HAProxy: Routing, Queues and Drain Semantics

- Stick-tables track bounded per-key request/connection statistics in
  memory. Choose keys carefully: NATed clients share an IP; unauthenticated
  header keys can be forged.
- Peer synchronization supports redundancy but has propagation lag and
  failure semantics; do not promise a strict global rate bound.
- `maxconn` on a backend server caps connections HAProxy sends to that
  server. Excess work may wait in HAProxy's queue if a queue is allowed,
  until its limit or `timeout queue` is reached. Queues protect a backend
  from overload, but add waiting time and consume resources; set limits from
  safe backend capacity and the request's end-to-end deadline.
- `drain` removes normal load-balancing selection but may still allow
  persistence-bound traffic. `maint` excludes a server and stops health
  checks; it does not inherently kill all existing sessions.
- For a hard stop, explicitly manage sessions and verify completion.
  Do not confuse a health check, graceful drain and forced termination.
- With HTTP/2, one connection can carry multiple active requests. A
  connection cap is therefore not always a cap on active application work;
  monitor request concurrency and queue age as well.

Illustrative HTTP configuration; the certificate PEM must contain the
appropriate certificate/key material:

```haproxy
defaults
    mode http
    timeout connect 3s
    timeout client 30s
    timeout server 30s
    timeout http-request 10s
    timeout http-keep-alive 10s
    timeout queue 5s

frontend https_in
    bind *:443 ssl crt /etc/ssl/private/site.pem alpn h2,http/1.1
    stick-table type ip size 100k expire 30s store http_req_rate(10s),conn_cur
    http-request track-sc0 src
    http-request deny deny_status 429 if { sc_http_req_rate(0) gt 100 }
    acl is_api path_beg /api/
    use_backend api_pool if is_api
    default_backend api_pool

backend api_pool
    balance leastconn
    option httpchk GET /health/readiness
    http-check expect status 200
    default-server inter 3s fall 3 rise 2 maxconn 250
    server api1 10.0.3.11:8080 check
    server api2 10.0.3.12:8080 check
```

**Q:** Does a green backend health check prove safe capacity? **A:** No.
Validate queue age, concurrent work, dependency saturation, tail latency
and user journeys. A shallow endpoint can pass while the request path fails.

## 4. Mesh Architecture and Selection

```text
ISTIO SIDECAR DATA PATH
App A -> local Envoy -> network -> destination Envoy -> App B

ISTIO CONTROL PATH
Kubernetes discovery + policies -> istiod -> xDS configuration to Envoy
Workload identity / CA -> short-lived certificates -> proxy TLS

ISTIO AMBIENT
Enrolled workload -> node ztunnel (L4 identity/mTLS)
                 -> optional waypoint Envoy for applicable L7 policy
```

Only enrolled and captured traffic receives mesh controls. Excluded ports,
host-network workloads, unsupported protocols and unenrolled endpoints
must be considered explicitly. The mesh does not replace application
authorization, input validation, trace propagation or idempotency.

| Choice | Data plane | Trade-off |
| --- | --- | --- |
| Istio sidecar | Envoy per Pod | Broad policy surface; per-Pod resource and lifecycle overhead |
| Istio ambient | ztunnel plus optional waypoints | Separates L4 and L7 deployment; check feature, protocol and topology support |
| Linkerd | Purpose-built Rust proxy | Different control APIs and feature set; not Envoy/xDS or Istio CRDs |
| Cilium | eBPF networking and Envoy for applicable L7 paths | CNI/kube-proxy replacement and mesh features are configuration-dependent; not Istio ztunnel |
| Consul / Kuma | Typically Envoy with their own control planes | Useful hybrid/multi-zone models; adds identity, discovery and control-plane operations |

AWS App Mesh reached its announced end of support on **30 September
2026**; treat it as a historical/migration topic, not a new deployment
recommendation.

### Service mesh and API gateway: related, different jobs

| Question | Service mesh | API gateway |
| --- | --- | --- |
| **Main traffic** | Service-to-service traffic inside an environment or mesh (east–west) | Requests entering from users or external clients (north–south) |
| **Main controls** | Workload identity, service-to-service mTLS, internal routing, and service-level telemetry | Public API authentication, request quotas, client-facing routes, and API lifecycle controls |
| **Where it runs** | Often proxies beside workloads or on nodes, managed by a mesh control plane | Usually an edge or ingress layer in front of services |

They can be used together: a gateway protects and routes incoming client
requests, while the mesh applies identity and traffic rules between
services. Their features can overlap, so assign one clear owner for each
policy to avoid applying conflicting retries, timeouts, or authorization
rules at multiple hops.

Choose a mesh because required identity, traffic policy and telemetry
justify the operational cost, not because the service count exceeds a
magic threshold. Compare with libraries and simpler gateways under the
same requirements. Benchmark CPU, memory and p99 overhead using actual
payloads, connection reuse, filters and concurrency; there is no universal
"2.5 ms mTLS cost."

### Hybrid and multi-network path

```text
Same reachable network:
source proxy -> destination proxy -> application

Separate networks:
source proxy -> east-west gateway -> remote workload proxy -> application

Supporting control:
VM agent / Kubernetes discovery -> control plane -> endpoints + identity
```

An east-west gateway bridges configured network reachability; it is not a
mandatory hop for every same-network call. Validate discovery, addresses,
firewall routes, trust roots, certificate rotation and remote API-server
access independently. Multiple clusters do not guarantee independent
failure domains or disaster recovery.

## 5. Istio APIs, Envoy Filters and Authentication

| API | Job | Important distinction |
| --- | --- | --- |
| `Gateway` | Listener/TLS settings for edge traffic | Istio Gateway and Kubernetes Gateway API are different APIs |
| `VirtualService` | Routing, weights, headers, timeouts, retries, fault injection | Route selection is not backend health or authorization |
| `DestinationRule` | Subsets, connection pools, TLS and outlier detection | Host ejection differs from capacity circuit breaking |
| `PeerAuthentication` | Workload mTLS acceptance mode | `STRICT` rejects plaintext on applicable paths; identity still needs authorization |
| `RequestAuthentication` | Validate presented JWTs | Missing JWT is accepted unless authorization requires a principal |
| `AuthorizationPolicy` | Allow/deny applicable workload requests | Verify interactions with other policies and port/protocol capture |
| `ServiceEntry` | Register external destinations in discovery | Registration alone does not enforce all egress restrictions |

```text
Listener filters (e.g. TLS inspector)
  -> selected filter chain
  -> TLS transport socket where configured
  -> network filters / HTTP connection manager
  -> ordered HTTP filters (JWT, authz, telemetry, extensions)
  -> router -> upstream cluster
```

TLS encryption and peer certificate validation belong to the TLS transport
socket, not a universal `client_ssl_auth` filter. Standard Istio policies
generate Envoy configuration without requiring an `EnvoyFilter` resource.
Use `EnvoyFilter` only when supported high-level APIs cannot express the
requirement; patch matching and upgrade compatibility are fragile.

For normal routed request-header insertion, prefer a `VirtualService`
over an invented `envoy.filters.http.header_to_add` extension:

```yaml
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata:
  name: api
spec:
  hosts: [api.default.svc.cluster.local]
  http:
    - headers:
        request:
          set:
            x-platform: interview-example
      route:
        - destination:
            host: api.default.svc.cluster.local
```

To require a JWT, combine validation and authorization. This example
assumes the selected HTTP workload is captured by Istio and the issuer's
JWKS is reachable:

```yaml
apiVersion: security.istio.io/v1
kind: RequestAuthentication
metadata:
  name: api-jwt
spec:
  selector:
    matchLabels: {app: api}
  jwtRules:
    - issuer: https://auth.example.com
      jwksUri: https://auth.example.com/.well-known/jwks.json
---
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: api-require-jwt
spec:
  selector:
    matchLabels: {app: api}
  action: ALLOW
  rules:
    - from:
        - source:
            requestPrincipals: ["*"]
```

Test missing, expired, bad-signature, wrong-issuer and valid tokens.
Additional allow policies can widen access; check the effective policy set.
mTLS workload identity and JWT end-user identity are separate.

Wasm extensions can implement custom proxy logic but still consume CPU,
memory and latency budget. Validate ABI/version compatibility, failure
policy and sandbox limits. Avoid moving core business transactions into
proxy filters.

```bash
istioctl analyze -n <namespace>
istioctl proxy-status
istioctl proxy-config routes <pod> -n <namespace>
istioctl proxy-config clusters <pod> -n <namespace>
kubectl logs <pod> -c istio-proxy -n <namespace> --tail=100
```

A synchronized proxy can still have the wrong route, endpoint, trust root
or policy. Inspect effective configuration; treat dumps as potentially
sensitive and redact before sharing.

## 6. Resilience: Different Controls Solve Different Failures

| Control | Mechanism | Failure or trade-off |
| --- | --- | --- |
| Application circuit breaker | Closed/open/half-open around dependency calls | Explicit thresholds and recovery probes; a fallback must preserve business semantics |
| Envoy capacity circuit breaker | Bounds connections, pending requests, requests or retries | Overflow can fail fast; not the application's three-state breaker |
| Outlier detection | Eject unhealthy upstream hosts temporarily | Ejecting too many hosts can overload survivors; not quorum/fencing |
| Timeout/deadline | Bounds waiting and propagates remaining budget | Read inactivity timeout is not always an end-to-end deadline |
| Retry | Repeat a safe transient operation | More load, duplicates and multiplied attempts across layers |
| Bulkhead | Separate pools/concurrency by dependency or tenant | Better containment, possibly lower pooled utilization |
| Rate limit / load shedding | Bound admitted work | Request-rate limits do not always control expensive-request concurrency |

An **application circuit breaker** usually wraps calls from a service to a
dependency. It has three common states:

- **Closed:** calls are allowed. The caller records failures or slow
  responses over a chosen window.
- **Open:** after the configured failure threshold is reached, the caller
  stops sending calls for a short period. It fails quickly or uses a safe
  fallback instead of waiting on a dependency that is already failing.
- **Half-open:** after the wait period, the caller allows a small number of
  test calls. If the dependency responds successfully, calls resume; if it
  still fails, the breaker opens again.

Choose the failure signal, window, threshold, and wait period from service
behavior and test them under load. A threshold copied from another system
can either let failures spread or block a dependency that has already
recovered. A fallback must keep the business meaning correct: showing
cached recommendations may be acceptable, but reporting a payment as
successful before it is durably accepted is not. Envoy outlier detection
ejects unhealthy hosts from a pool; it is useful but is not automatically
the same as an application-level, three-state breaker.

Three attempts at each of three retrying layers can create **27 backend
attempts** for one logical request. Assign retry ownership, cap attempts,
use backoff/jitter and enforce a common deadline. Reserve time for cleanup
and response propagation; do not spend the entire caller budget on one hop.

Serving stale recommendations may be acceptable; reporting a payment as
successful without durable acceptance is not. A queue fallback requires
durability, idempotency, bounded backlog and an honest asynchronous status.

## 7. Production Failure Cases

### Case 1: Intermittent 502 with no application errors

- **Q:** Where do you investigate? **A:** Identify the hop emitting 502;
  compare proxy upstream timing and resets with backend connection logs.
  Requests may never reach the handler.
- **Evidence:** idle-close/reuse races, malformed responses, TLS failures,
  connection refusal and drain termination are different hypotheses.
- **Change:** for a proven reuse race, expire the proxy's cached upstream
  connection before the backend closes it, with a margin. For ALB/backend
  paths, check their specific idle semantics. Do not confuse this with
  request/header timeouts or blindly raise every timeout.
- **Prove:** test idle periods, bursts and graceful backend shutdown;
  verify error rate, connection churn and p99 latency.

### Case 2: Rollouts disconnect WebSockets or gRPC streams

- **Q:** What distinguishes reload churn from normal draining? **A:**
  Correlate disconnects with reloads, old-worker lifetime, memory, endpoint
  changes and termination events. Some controller versions update
  endpoints dynamically; not every endpoint change causes a reload.
- **Change:** tune bounded drain behavior, client reconnect/backoff and
  termination handling. Validate stream duration and endpoint removal.
- **Lifecycle:** community **ingress-nginx retired in March 2026**.
  Plan migration to a maintained controller or Gateway API implementation;
  Gateway API itself is not a running proxy. F5 NGINX Ingress Controller
  is a different product.

### Case 3: Application starts before proxy; Jobs never finish

- **Q:** What is the lifecycle issue? **A:** An application may need a
  ready proxy at startup, while a traditional long-running sidecar can
  prevent a Job Pod from completing after the main container exits.
- **Change:** use supported Istio startup ordering or native Kubernetes
  sidecars, first available in 1.28 and stable in 1.33. Native sidecars
  are restartable init containers (`restartPolicy: Always`); readiness
  requires the appropriate probes, not just process creation.
- **Prove:** validate application dependency startup, successful and
  failed Job completion, Pod termination and cleanup on the deployed
  Kubernetes/Istio versions. Legacy proxy-shutdown hooks need an explicit
  tested lifecycle contract.

### Case 4: Envoy returns 503

| Flag | What it narrows down | Next evidence |
| --- | --- | --- |
| `UF` | Upstream connection failure | TCP reachability, TLS trust/SNI, endpoint port and policy |
| `UC` | Upstream connection termination | Backend resets, shutdown, idle-close and process events |
| `UO` | Upstream overflow | Pool/concurrency/retry limits and saturation |
| `UH` | No healthy upstream | Endpoint health, readiness and ejection |
| `NR` | No route | Listener/host/path match and effective route config |
| `NC` | Cluster not found | Referenced cluster/subset and generated cluster config |
| `UT` | Upstream request timeout | Dependency latency, queue wait and timeout budget |

Flags describe a proxy failure category, not an exact root cause. Include
response-code details, route/cluster names and timing in the investigation.

## 8. Staff-Level Sound Bites

- "A mesh standardizes transport policy; the application still owns correctness."
- "Node replacement is not storage or membership recovery."
- "Capacity circuit breaking, unhealthy-host ejection and application breakers are different."
- "I budget deadlines and retries across the path, not independently per proxy."
- "A transport identity proves who called; authorization decides what they may do."
- "Benchmark mesh overhead; never quote a universal mTLS latency."

## 9. Telemetry and Control-Plane Failure

```text
Proxy counters/histograms -> Prometheus -> Grafana
Proxy/app spans -> OpenTelemetry Collector -> trace backend -> trace UI
Proxy/app structured access logs -> collector -> log backend -> search UI
Alert evaluation -> Alertmanager -> independent on-call notification
```

Kiali visualizes service topology; it is not a substitute for trace storage.
OpenSearch is a possible backend, not a mandatory hop for all telemetry.
Applications must propagate context across calls and queues; mesh spans
alone do not reveal database internals or explain business correctness.

If `istiod` is unavailable, existing Envoy proxies can continue with their
last accepted configuration. New discovery/configuration and certificate
issuance/rotation may fail; success depends on cached state and certificate
lifetime. Test prolonged outages, new Pods, endpoint churn and restoration.

## 10. Quick Reference

| Item | Recall precisely |
| --- | --- |
| Nginx `proxy_http_version` | Default changed to 1.1 in 1.29.7 |
| Nginx upstream `keepalive` | Idle connection cache per worker; not total capacity |
| Nginx `proxy_read_timeout` | Inactivity between reads, not a whole-response time limit |
| Kubernetes native sidecars | Stable since 1.33; restartable init containers |
| Istio JWT validation | Pair `RequestAuthentication` with authorization to require a token |
| MQTT / storage failure | Transport QoS and healthy compute do not establish distributed-state recovery |
| Maintenance lifecycle | Community ingress-nginx retired March 2026; App Mesh end of support September 2026 |

Check installed versions and effective configuration before relying on a
default or lifecycle feature.
