# Scenario Question Bank

**Q: How should I structure my answer to a production or system-design question?**
**A:** Use this order for system questions:
- First clarify what users cannot do, how many users are affected, and how urgent the risk is.
- Reduce the impact before doing a deep investigation. Depending on the evidence, that may mean rolling back, shifting traffic, limiting load, or failing over.
- Use evidence—metrics, logs, traces, events, and recent changes—to narrow down the cause. State what is known separately from what is still a hypothesis.
- Choose the smallest safe action that can be reversed if it makes things worse.
- Confirm recovery from the user's point of view: check successful requests and latency, not just whether a pod or server is running.
- After service is stable, assign an owner and due date for the follow-up work. Agree on a measure that will show whether the fix prevents a repeat.

The short rule is: **reduce user impact first, then investigate deeply.**

---

**Q: What is DevOps?**
**A:** DevOps is a way for development and operations teams to share responsibility for building, releasing, and running software. They use automation, continuous integration and continuous delivery or deployment (CI/CD), infrastructure as code, and monitoring to get changes to users safely and learn from production. The goal is not simply to deploy faster; it is to improve delivery speed without sacrificing reliability or security.

---

**Q: What is the difference between continuous delivery and continuous deployment?**
**A:** With continuous delivery, each change is tested and kept ready to release, but a person may approve the production release. With continuous deployment, a change that passes the required checks is released to production automatically. Both depend on reliable tests and a safe way to detect and stop a bad release.

---

**Q: What is infrastructure as code?**
**A:** Infrastructure as code means describing infrastructure in version-controlled files and applying reviewed changes through automation. This makes changes repeatable and gives the team a history of what changed and why. It does not make changes automatically safe: plans still need review, production permissions should be limited, and important resources need recovery protections.

---

**Q: Explain your production pipeline.**
**A:** A code change runs tests and policy checks, then creates one versioned artifact, such as a container image. We scan it and record its identity, then promote that same artifact through environments using reviewed deployment settings. Production rollout is gradual where possible. We check real service health after each step and either continue, stop, or restore the last known-good version. This keeps the thing we tested the same as the thing we release.

---

**Q: Why "build once, deploy many"?**
**A:** Build the artifact once, then promote that exact artifact through test, staging, and production. If each environment builds separately, even from the same source, different dependency versions or build settings can produce different outputs. Keeping the artifact identity the same reduces that risk; environment-specific settings should be supplied separately and reviewed.

---

**Q: How do you keep pipeline secrets safe?**
**A:** Prefer short-lived workload identity, such as OpenID Connect (OIDC), so the pipeline can request limited access without storing a long-lived cloud key. Keep other secrets in an approved secret manager, give each job only the permissions it needs, and prevent values from being printed in logs or build artifacts. Log masking helps, but it is not a substitute for limiting access and rotating credentials.

---

**Q: What is a container technically?**
**A:** A container is an ordinary process running with isolation and resource controls. Linux namespaces separate views such as processes and networking; control groups (cgroups) limit or measure CPU and memory. The process still uses the host's operating-system kernel, so a container is not the same as a virtual machine with its own kernel.

---

**Q: Why does a container stop with code 137?**
**A:** Exit code 137 commonly means the process received `SIGKILL` (signal 9). The kernel may have killed it because it exceeded its memory limit, but 137 alone does not prove an out-of-memory event. Check the container's termination reason, pod events, node conditions, and shutdown timing to distinguish an OOM kill from a forced stop after a termination timeout or another cause.

---

**Q: How do rolling, blue-green, and canary deployments differ, and when would you use each?**
**A:** A rolling update replaces instances in batches, which is simple and uses capacity gradually; verify that old and new versions can safely run together. Blue-green runs a separate new environment and switches traffic when it is ready, which can make rollback quick but needs extra capacity and careful handling of data changes. A canary sends a small share of traffic to the new version first, then expands only if user-facing health stays good. Choose based on risk, capacity, state compatibility, and how quickly you need to reverse the change.

---

**Q: A pod is Running, but users get 503 or 504 errors. What could be wrong?**
**A:** `Running` means Kubernetes has started the pod's containers; it does not prove that the application can serve a request. Check whether the pod is Ready and included in the Service endpoints, whether selectors and ingress routing are correct, and where the request is waiting or failing. Compare ingress, application, and dependency timeouts, then trace one failed request through the service and its database or other upstreams.

---

**Q: What is Terraform state?**
**A:** Terraform state records which real resources correspond to the resources declared in configuration, along with information Terraform needs to plan changes. For a team, keep state in a protected remote backend with access control, encryption, and locking so two applies do not change it at the same time. Do not edit the state file by hand unless following a reviewed recovery procedure; an incorrect state change can make Terraform propose unsafe changes.

---

**Q: Terraform works in development but fails in production. What do you check first?**
**A:** Do not keep retrying `apply`. First confirm the target account, region, workspace, input variables, and role permissions so you know Terraform is looking at the intended environment. Then inspect the error and a reviewed plan for drift, quotas, or destructive replacements. Compare the production-specific assumptions with dev, and only apply after the failure cause and impact are understood.

---

**Q: How do you handle drift in a critical production stack?**
**A:** First find out what changed and why. Drift may be an approved emergency fix that should be captured in code, or an unintended change that should be reverted. Do not apply a plan just to make the diff disappear: check for replacements, downtime, and data loss. Agree on whether to adopt or revert the live change, review the plan with the service owner, and have a tested rollback or recovery path.

---

**Q: When should you use an AWS Internet Gateway instead of a NAT Gateway, or vice versa?**
**A:** An Internet Gateway (IGW) is attached to a Virtual Private Cloud (VPC) and provides a route between the VPC and the internet. Use it for resources that must be directly reachable from the internet, such as a public load balancer. A public IPv4 resource also needs a public or Elastic IP and permissive security-group and network ACL rules; an IGW route alone does not make it reachable.

A NAT Gateway lets resources in a private subnet initiate outbound IPv4 connections without accepting internet-initiated connections. Place it in a public subnet with a route to the IGW, and route private-subnet internet traffic through it. NAT Gateways are billed, and using one across Availability Zones adds a cross-AZ dependency and data-transfer cost; use one per AZ when zonal resilience is important. For private IPv6 outbound-only access, use an egress-only Internet Gateway rather than a NAT Gateway.

---

**Q: When should you use a CloudFront signed URL instead of an S3 pre-signed URL?**
**A:** Use a CloudFront signed URL when private content is delivered through a CloudFront distribution and should benefit from edge caching and global delivery. CloudFront trusted key groups and signed policies can control access; signed cookies are useful when one viewer needs access to multiple protected files.

Use an S3 pre-signed URL when a client needs temporary, direct access to one S3 object—for example, a browser upload or a short-lived download link—and a CDN (content delivery network) is not required. The URL grants only operations allowed to the signing AWS Identity and Access Management (IAM) identity and is limited by its expiry and the lifetime of the credentials used to create it. Keep the bucket private and grant only the needed object permissions.

---

**Q: What are the four golden signals, and what does each tell you?**
**A:** The four golden signals are latency, traffic, errors, and saturation. Together they show how long requests take, how much work is arriving, how much is failing, and whether a constrained resource—such as CPU, memory, or a connection pool—is near its limit. Track them for the user-facing service, not only for the machines underneath it.

---

**Q: What is an error budget?**
**A:** An error budget is the amount of unreliability allowed by a service-level objective (SLO) over a chosen period. For example, if an SLO allows a small percentage of requests to fail in a month, that permitted failure is the budget. Teams use how quickly it is being spent to guide release risk: when it is being consumed too fast, pause risky changes and focus on reliability.

---

**Q: Why do teams need logs, metrics, and traces together?**
**A:** Metrics show a pattern, such as rising errors or latency. A trace follows one request across services and helps locate where it slowed down or failed. Logs explain what a component observed at a particular time. Link them with a request or trace ID so an engineer can move from an alert to the affected request and its detailed events.

---

**Q: A secret was committed to Git. What do you do first, and what follows?**
**A:** Revoke or rotate the exposed credential first; deleting the text from Git does not make the credential safe. Then check audit logs and dependent services for use during the exposure window, and coordinate any history cleanup with repository owners. History cleanup cannot remove copies already cloned or stored in forks, caches, or logs. Prevent repeats with secret scanning and push protection, and retrieve runtime secrets from a secret manager rather than committing them.

---

**Q: How do you enforce least privilege in production?**
**A:** Give each person and workload only the access needed for its job, and remove access that is no longer needed. Separate read-only diagnosis from permission to change production; route routine changes through reviewed, auditable pipelines. For emergencies, use short-lived break-glass access with an owner and an audit trail, then review and remove it afterward.

---

**Q: A deployment succeeded, but traffic still reaches the old version. Where do you start debugging?**
**A:** **What to check**
- Confirm which image digest is running in the new pods; a tag can point to a different image over time.
- Check that the Service selector matches the new pods and that they are Ready and appear in the Service's endpoint list.
- Check ingress or gateway routes, traffic weights, and destination labels. A healthy new deployment can receive no traffic if routing still points to the old version.
- Check whether a CDN cache or sticky sessions are keeping some users on old content or old connections.

**Action**
- Pause the rollout so the mismatch does not spread.
- Fix the routing or selector that is sending traffic to the old version.
- Confirm real requests reach the new version and user-facing health is good before continuing.

---

**Q: How do you make a deployment pipeline more reliable when it fails at random stages?**
**A:** **What to check**
- Group failures by stage, runner image, dependency source, and branch. This shows whether the failure follows the code or a shared part of the build environment.
- Separate flaky tests from network or runner failures and from builds that use changing, unpinned inputs.

**Action**
- Pin dependencies and base images so the same inputs produce the same build.
- Retry only operations that are safe to repeat, and use a limited number of retries with increasing delays.
- If a test is proven flaky, quarantine it with a named owner and an expiry date. Keep the rest of the quality checks in place and track the fix.

---

**Q: The CTO wants a 40-minute pipeline reduced to under 10 minutes without adding hardware. What do you optimize?**
**A:** **What to check**
- Measure how long each stage takes, including queue time, dependency installation, compilation, tests, security scans, and image builds.
- Look for work repeated unnecessarily and measure whether dependency and build caches are actually being used.
- Identify the critical path: parallel work helps only when stages do not depend on one another.

**Action**
- Run independent stages in parallel and key dependency caches to lockfiles so changed dependencies invalidate the right cache.
- Reuse image layers and run only tests affected by a change in a monorepo, while still running the full suite on a regular schedule.
- Keep checks that protect production. If a heavy check is not needed to decide whether to promote this build, run it later without silently removing the gate.
- Measure the end-to-end time again and watch failure rates; the goal is faster feedback, not merely a shorter pipeline with less protection.

---

**Q: A deployment is marked successful, but production is unhealthy. What do you check and do?**
**A:** **What to check**
- Confirm that production is running the approved image digest and the expected configuration and secret versions.
- Check whether readiness probes test only process startup while real user requests are failing.
- Compare user-facing success rate and latency with the pre-deployment baseline.

**Action**
- Reduce impact with the safest available action: roll back, shift traffic, or turn off the faulty feature.
- Preserve the failed version's logs, traces, events, and configuration details so the cause can be found after users are protected.
- Add a release check for the specific failure that escaped detection, then verify it catches a controlled test case.

---

**Q: The rollback script fails during an outage, and the service-level agreement (SLA) may be breached in five minutes. How do you respond?**
**A:** **What to do**
- Put one incident lead in charge of decisions and set a clear update cadence so responders and stakeholders know who is acting and when they will hear more.
- Stop the failing rollout. Choose the simplest tested mitigation that fits the failure: drain affected traffic, switch to a known-good version, disable a faulty feature, or fail over.
- Before switching versions, check whether a database or message-format change makes rollback unsafe. Prefer a reversible traffic or feature change if compatibility is uncertain.
- Do not improvise a complicated script in the middle of the outage. State the risk, choose one action, and verify whether it improves user-facing service.

**After**
- Replace the fragile rollback with a documented procedure that has been tested against partial failures, not just the happy path.
- Run recovery exercises and track the owners and due dates for any gaps found.

---

**Q: Kubernetes pods look healthy, but users report 504 errors. How do you investigate?**
**A:** **What to check**
- Follow a request from ingress or load balancer to the pod and then to its dependencies. Check which hop returned the timeout.
- Check that Ready pods are present in the Service endpoints and that application connection pools are not making requests wait in a queue.
- Compare the timeout settings at each hop and measure database, cache, or external API latency. A timeout at one layer should leave enough time for the caller to handle the failure.

**Action**
- Do not simply raise timeouts; that can make callers wait longer while consuming more resources. Change a timeout only when evidence shows it is too short and the upstream can finish safely within the new limit.
- Reduce unnecessary work, apply backpressure when a dependency is overloaded, and size connection pools against the dependency's capacity.
- Verify recovery using successful user transactions and p95/p99 latency
  (the 95th and 99th percentile response times), not only pod status.

---

**Q: Two pods use the same image, but one works and the other fails. How do you find the difference?**
**A:** **What to check**
- Compare the actual image digests, not just the image tags, and compare the pod specifications and recent events.
- Check whether the pods landed on different nodes or Availability Zones and whether one node has CPU, memory, or disk pressure.
- Compare configuration and secret references, including whether values are supplied as environment variables or mounted files.
- Check for CPU throttling, storage limits, permissions, and other workloads competing for the failing pod's resources.

**Action**
- Change only the proven difference, then confirm the failing pod becomes Ready and serves requests.
- Add a check or policy for the cause so future pods cannot silently receive a different environment.

---

**Q: A cluster upgrade works in staging but breaks CoreDNS in production. How do you restore service and proceed safely?**
**A:** **What to check**
- Stop the rollout and protect the remaining healthy DNS capacity before making more changes.
- Check CoreDNS pod health, logs, configuration, and Service endpoints; then check whether the target Kubernetes version is compatible with CoreDNS, the CNI, and other cluster add-ons.
- Check node-to-pod networking, DNS policy, and whether kube-proxy or the CNI is healthy. Compare production settings with staging rather than assuming the two clusters are identical.

**Action**
- Restore the last known-good CoreDNS or add-on configuration using the cluster's supported recovery path. Do not assume a managed control plane can be downgraded.
- Verify name resolution from affected workloads and check application health before resuming the upgrade.
- Test the exact Kubernetes and add-on versions in a production-like environment, then resume gradually with health checks between steps.

---

**Q: A Kubernetes cluster often runs out of resources. How do you diagnose and improve capacity?**
**A:** **What to check**
- Compare pod requests and limits with observed CPU and memory use. Requests affect scheduling; overly high requests can leave pods Pending, while overly low limits can cause throttling or out-of-memory kills.
- Check why pods are Pending and how much allocatable capacity remains on each node.
- Look for repeated CPU throttling, OOM kills, disk pressure, and sudden growth in demand.

**Action**
- Set requests and limits from measured workload behavior, then check whether the nodes have enough capacity for normal peaks and safe failover.
- Use namespace quotas and LimitRanges as guardrails, not substitutes for capacity planning.
- Tune horizontal and cluster autoscaling together. Set workload priorities so critical services keep capacity during a shortage, and verify that scaling actually adds usable nodes.

---

**Q: What should I check before applying Kubernetes manifests to production?**
**A:** Never run `kubectl apply` blind against production. Use this checklist first:
- `kubectl diff -f manifest.yaml` — preview the proposed changes. A difference is expected; review whether each change is intended, especially deletes and replacements.
- `kubectl get all,cm,secret,ingress,pvc -n <namespace>` — full snapshot of
   the current state. Plain `get all` does not include ConfigMaps, Secrets,
   Ingress, or PVCs, so list those resource types explicitly.
- `kubectl get events -n <namespace> --sort-by=.metadata.creationTimestamp`
   — check existing warnings and errors so the change is not confused with an
   earlier problem.
- `kubectl apply -f manifest.yaml --dry-run=server` — validate against the
   live API server without changing the live resources.
- `kubectl apply --validate=strict -f manifest.yaml` — catch YAML schema
   mistakes before the change is applied.
- `kubectl describe configmap <name> -n <namespace>` — confirm required
   configuration values exist and match what the application expects.
- `kubectl get secret <name> -n <namespace> -o json | jq -r '.data | keys[]'`
   — confirm the Secret exists and see its key names without printing the
   secret values. Do not copy secret values into terminal logs or incident
   notes.
- `kubectl describe quota -n <namespace>` — check that namespace quotas leave
   room for the new or updated resources.

Wrap these checks into a `make precheck` target and make the deployment
workflow stop if a check fails. The goal is not to add ceremony: it is to
catch an unsafe change before it affects users. Measure the extra pipeline
time against the incidents and recovery work the checks prevent. Make the
precheck understand command outcomes: `kubectl diff` can return exit code
1 when it finds differences, which is not the same as a failed API request.
Review the diff rather than blindly treating every non-zero code as a
reason to stop or as permission to proceed.

---

**Q: How do you diagnose and recover a Kubernetes node that is NotReady?**
**A:** Start with `kubectl describe node <node>` and recent events to see which condition made the node NotReady. Then check whether the kubelet is running and can reach the Kubernetes API server, whether the node has CPU, memory, or disk pressure, and whether the Container Network Interface (CNI) can provide pod networking. Compare the failure with other nodes to determine whether it is one machine or a cluster-wide issue. If workloads are affected, protect capacity and move or reschedule them safely before attempting repair. Verify the node becomes Ready and its pods can communicate before returning it to normal service.

---

**Q: How do you diagnose and resolve Kubernetes node DiskPressure?**
**A:** DiskPressure means the node is running low on available disk or inodes, so Kubernetes may evict pods or refuse new work. Check node conditions and filesystem usage, then identify whether container images, logs, writable container layers, or application data are growing. Do not delete files blindly: confirm what owns the data and whether it is safe to remove. Recover space using supported image and log cleanup, then fix the cause with log rotation, storage limits, and image cleanup policies. Confirm pressure has cleared and evicted workloads recover.

---

**Q: How do you troubleshoot a pod in CreateContainerConfigError?**
**A:** Kubernetes could not build the container's runtime configuration, often because an environment variable refers to a missing ConfigMap or Secret, a required key is absent, or a volume reference is invalid. Read the pod events and compare the pod specification with the resource names and key names that actually exist in the same namespace. Fix the reference or restore the expected configuration. Avoid printing secret values while checking them, then confirm the pod starts with the intended configuration.

---

**Q: How do you troubleshoot a pod in CreateContainerError?**
**A:** The container runtime failed while creating the container. Check pod events for details about the image, command, security context, or volume mounts. Confirm the image entrypoint and command are valid, required files and permissions exist, and the node's container runtime is healthy. If several pods on one node have the same problem, investigate that node; if only one image or workload is affected, compare its configuration with a working pod.

---

**Q: How do you troubleshoot ImagePullBackOff?**
**A:** `ImagePullBackOff` means Kubernetes failed to download the image and is retrying with delays. Check the pod events for the underlying error, then confirm the image name and tag or digest are correct, the image exists, and the workload has valid registry credentials. Also check node-to-registry connectivity, certificate or DNS errors, and registry rate limits. Fix the actual cause and confirm the intended digest is pulled; avoid changing to an unverified tag as a quick workaround.

---

**Q: How do you troubleshoot RunContainerError?**
**A:** The container was created, but the process failed while starting or running. Check the termination reason, exit code, previous container logs, and pod events. Then verify the command and arguments, file permissions, required mounts, environment, and any dependency that must be available at startup. If logs are empty, the process may be exiting before its logger starts; use runtime and node events as additional evidence.

---

**Q: How do you investigate and prevent OOMKilled containers?**
**A:** `OOMKilled` means the operating system killed the container because memory use exceeded an available limit or the node came under memory pressure. Check the container's memory limit, working-set and peak usage, restart history, and node events. Compare normal traffic with the load at the time of the kill, and look for leaks, large bursts, or too much concurrency. Raise a limit only if the node has capacity and the workload needs it; also consider reducing memory use or limiting concurrency. Verify the change under representative load and watch for repeated kills elsewhere on the node.

---

**Q: Terraform detects drift and wants to change critical live infrastructure. How do you resolve it without causing downtime?**
**A:** **What to check**
- Stop before applying again. Inspect the plan to see exactly which live
  resources differ and whether the drift came from an approved emergency
  change or an unexpected manual change.
- Look for resource replacement, deletion, data loss, and downtime risk.
  Treat a plan that wants to replace a critical live resource as a stop signal,
  not as an instruction to proceed.

**Action**
- Agree with the service owner whether to update configuration to match the
  approved live state or restore the intended state. Import a resource only
  when it is genuinely missing from Terraform state, and review the plan
  afterward.
- Make the repair in a controlled change window with a recovery plan. Split
  unrelated resources into separate state only as a planned change; do not
  split state during the incident just to make the apply pass.
- Add drift detection and approval checks for destructive changes.

---

**Q: A junior engineer accidentally deletes critical infrastructure through infrastructure as code (IaC). How do you recover and prevent a repeat?**
**A:** **Action now**
- Stop further applies and revoke or narrow the permission path that allowed
  the deletion, without blocking emergency recovery access.
- Assess user impact and recover from a tested backup, replica, or
  infrastructure rebuild procedure. Preserve relevant audit logs and record
  what was deleted and when.
- Communicate the recovery status and avoid blaming the individual; also
  determine which process or guardrail failed.

**Prevention**
- Protect critical resources with controls such as Terraform
  `prevent_destroy` where appropriate and cloud-level deletion protection.
- Route production applies through reviewed CI, with least-privilege
  permissions and separate approval for destructive changes.
- Add policy checks and practice recovery. A code guard alone is not enough
  if a resource can still be deleted outside Terraform.

---

**Q: The AWS bill triples overnight even though there were no deployments. How do you investigate and limit the cost safely?**
**A:** **What to check**
- Break cost down by account, service, region, usage type, and owner tag to
  find what changed. Compare the increase with the same period in earlier
  days or weeks.
- Check traffic, retries, autoscaling, and data transfer. A retry storm or
  cross-region transfer can raise cost even when no one deployed.
- Check less visible sources such as log ingestion and retention, snapshots,
  NAT Gateway processing, and unattached resources.

**Action**
- First stop avoidable spend without taking down a critical service—for
  example, pause a runaway job or cap unsafe autoscaling after checking the
  availability impact.
- Fix the measured cause, then check performance and SLOs to ensure the
  change did not shift the cost problem into an outage.
- Add anomaly alerts and ownership tags so the next increase can be routed
  to the team that can act on it.

---

**Q: How would you move manually managed infrastructure into Terraform without disrupting production?**
**A:** **Plan**
- Inventory the resources, owners, dependencies, and criticality. Identify
  which systems cannot tolerate interruption and which resources are already
  managed by another tool.
- Write Terraform configuration that matches the live resources, then
  import them into state. Import does not make the infrastructure safe by
  itself: review a plan and aim for no unintended changes before applying.
- Migrate one bounded group at a time, beginning with a low-risk stack.
  Keep state remote and locked, and retain the existing recovery path until
  the new workflow is proven.
- Use change windows and rollback or restore procedures for higher-risk
  systems. Confirm the team can make a small safe change before migrating
  the next group.

---

**Q: How would you reduce infrastructure cost by 30–40% without harming performance or reliability?**
**A:** **What to optimize**
- Start with cost by service and workload, then identify waste rather than
  applying the same cut everywhere.
- Right-size compute and storage using actual usage and peak demand. Use
  commitment discounts only for a well-understood, steady baseline.
- Use Spot or other interruptible capacity only for work that can tolerate
  interruption and recover safely.
- Review storage lifecycle, log retention, idle resources, and data-transfer
  paths such as cross-AZ or internet egress.

**Validation**
- Change one area at a time and compare cost, latency, errors, and SLO
  performance before and after. Keep the change only if reliability remains
  within its agreed target.

---

**Q: A service goes down at 2 AM and nobody is paged. What do you fix in monitoring and alerting?**
**A:** **What to check**
- Check whether the service-level indicator (SLI) really measures the user
  journey that failed. A healthy server metric can hide a broken checkout
  or login flow.
- Follow the alert path end to end: did the rule evaluate, did it fire, was
  it routed to the right team, and did the paging integration deliver it?
- Check alert thresholds, evaluation delays, quiet hours, ownership, and
  escalation rules. Confirm that someone is expected to respond at night.

**Action**
- Page on meaningful user impact, such as a fast error-budget burn, rather
  than every possible machine-level cause.
- Add a synthetic check that regularly exercises a key user journey, and
  alert if the check itself stops reporting.
- Test the full paging path, including acknowledgement and escalation, and
  review it after changes to monitoring or team ownership.

---

**Q: You have metrics, logs, and traces but still cannot diagnose outages. What may be missing?**
**A:** **What to check**
- Check whether one request can be followed across services and queues.
  Missing trace context or inconsistent request IDs can leave each system
  with data that cannot be joined.
- Check that dashboards show deployments and configuration changes beside
  service health; otherwise responders may miss the event that started the
  incident.
- Check whether telemetry is missing, delayed, sampled too heavily, or
  filtered by cardinality and retention settings.

**Action**
- Agree on a small shared set of fields and propagate trace context through
  HTTP calls and message queues.
- Make alerts point to an owner and a useful runbook, then test the runbook
  during an exercise instead of waiting for an outage.

---

**Q: Dashboards are green, but users say the system is slow. What do you check next?**
**A:** **What to check**
- Do not assume the users are wrong or that the dashboards prove the service
  is healthy. First confirm the affected region, user group, device, and
  request path.
- Check p95 and p99 latency, queue wait, and resource saturation. Averages
  can look normal while a smaller group has very slow requests.
- Separate browser and edge time—such as DNS, TLS, and page rendering—from
  backend processing time.

**Action**
- Trace a real affected request or reproduce the journey with a synthetic
  check from the affected region.
- Add dashboards by route and user group, and agree on an SLI that reflects
  the experience users report.

---

**Q: Developers have more production access than they need. How do you reduce it safely?**
**A:** **Action**
- First list effective access, including inherited cloud roles, Kubernetes
  role-based access control (RBAC), and permissions to read secrets or
  execute into pods. Compare that
  access with what people actually need for support.
- Remove broad standing write permissions while keeping a safe,
  read-only diagnostic path.
- Route routine changes through reviewed deployment pipelines. For urgent
  cases, provide short-lived break-glass access with a clear approver and
  audit trail, then review and remove it.

---

**Q: A secret was exposed in a Git commit and the repository has already been cloned. What are your next steps?**
**A:** **Action now**
- Revoke or rotate the secret immediately and check which systems or
  identities depended on it. If needed, issue a replacement through the
  approved secret-management path.
- Review audit logs for use during the exposure window and identify which
  repositories, forks, mirrors, build logs, or artifacts may contain it.
- Coordinate history cleanup with repository owners, but do not treat it as
  containment: existing clones and copies cannot be recalled.

**Prevention**
- Enable secret scanning and push protection, and scan build artifacts and
  logs where relevant.
- Use short-lived workload identity or runtime secret retrieval instead of
  static credentials in source code.

---

**Q: A container image passed security scans but was still exploited. What might the scans have missed?**
**A:** **Why it happens**
- An image scan finds known issues that its database and rules can detect.
  It cannot prove the application is safe from every new vulnerability,
  runtime weakness, or stolen credential.
- The exploit may have used excessive permissions, a writable filesystem,
  an exposed secret, an unsafe network path, or a flaw that scanning could
  not identify.

**Response**
- Contain the affected workload and its credentials without destroying
  evidence. Check what data and identities it could reach.
- Rebuild from a trusted source with a fix, then verify the new artifact
  before redeploying.
- Close the specific gap with least-privilege access, runtime controls, and
  admission policies. Keep scanning, but do not treat a passing scan as a
  guarantee of safety.

---

**Q: A production deployment fails halfway, leaving different service versions running. How do you recover with minimal customer impact?**
**A:** **Action**
- Pause the rollout and find which versions are serving traffic. Stabilize
  traffic routing and stop new versions from spreading while you assess
  impact.
- Check whether the old and new application versions can both use the
  current database schema and message formats. Do not roll back blindly if
  the new version has made an incompatible data change.
- Choose a safe recovery: continue forward with a fix, shift traffic to a
  compatible version, or roll back after confirming compatibility. Verify
  user transactions succeed before declaring recovery.
- For the next release, use a canary or blue-green rollout with explicit
  health checks and a tested recovery trigger.

---

**Q: How do you design a zero-downtime Kubernetes deployment for a stateful application?**
**A:** True zero downtime cannot be guaranteed in every failure, so first define the availability target and the user impact the design must prevent. Then build and test for continuity:
- Keep enough replicas available and use readiness checks so new pods
  receive traffic only after they can serve it.
- Give old pods time to stop accepting new requests and finish in-flight
  work. Configure graceful shutdown and a suitable termination period.
- Use a PodDisruptionBudget (PDB) to limit voluntary disruption, but remember
  it does not prevent every outage or replace sufficient replicas and
  capacity.
- Make database changes backward compatible: add new fields first, deploy
  code that supports both shapes, migrate data, and remove old fields only
  after old code is gone.
- Order the rollout and migration so either application version can safely
  run during the transition. Test interruption and rollback paths before
  production.

---

**Q: After you add Kafka partitions, messages for a customer are processed out of order. Why, and how do you prevent it?**
**A:** **Why**
- Kafka preserves order within a partition, not across the whole topic.
- Increasing the partition count can change which partition a key maps to,
  so messages for one customer may be processed by different consumers
  during the change. A changed partition key has the same risk.

**Fix**
- Keep the customer ID as a stable key if the customer is the ordering
  boundary. If strict ordering is essential, plan how old and new
  partitions will be drained or reconciled during a repartition.
- Test consumer behavior and ordering assumptions before changing the
  partition count; do not assume adding partitions is a behavior-free
  capacity change.

---

**Q: Redis reaches its memory limit and starts rejecting writes. What setting controls this, and what do you check?**
**A:** **Which setting decides this**
`maxmemory-policy` controls what Redis does after it reaches `maxmemory`.
The default `noeviction` policy rejects writes rather than removing data.
Policies such as `allkeys-lru` or `volatile-lru` evict keys, so use them
only when the workload can tolerate those keys disappearing.

**What to check**
- Check the configured policy, memory headroom, key TTLs, and whether the
  data is a disposable cache or state the application must not lose.
- Look for hot keys, unexpected key growth, and memory fragmentation.

**Action**
- Choose a policy that matches the data's purpose; do not put durable state
  on an instance that can evict it unexpectedly.
- Set a key-expiry and capacity plan, then monitor evictions and rejected
  writes so the team sees pressure before users do.

---

**Q: A user's JWT still works after logout. Why does this happen, and how can you address it?**
**A:** **Why**
Most JWT access tokens are validated without looking up server-side session
state. Logging out of the client therefore does not invalidate a token that
has already been issued; it remains usable until its expiry unless the
system has a revocation check.

**Fix**
- Keep access-token lifetime short and use refresh-token rotation with a
  server-side revocation path.
- For high-risk actions, consider a denylist or token-version check, while
  accounting for its storage, availability, and latency cost.

---

**Q: A Spring or Node application starts slowly, and Kubernetes keeps restarting it. What do you check and change?**
**A:** **What to check**
- Check whether the liveness probe starts before the application has had
  time to initialize. Liveness failure makes Kubernetes restart the
  container; readiness failure only keeps it out of service traffic.
- Find what makes startup slow, such as dependency calls, database
  migrations, or cache warm-up, and check whether those operations need to
  happen before the process can start serving.

**Fix**
- Use a startup probe to give slow initialization a bounded period, then
  keep readiness and liveness probes focused on their separate jobs.
- Make startup work bounded and avoid repeating nonessential work on every
  restart. Confirm the pod starts and becomes Ready under realistic load.

---

**Q: A container keeps restarting, but there are no application errors in the logs. What do you investigate next?**
**A:** First determine whether the process is crashing, being killed, or being restarted by Kubernetes:
- Run `kubectl describe pod <pod> -n <namespace>` and inspect Events, probe failures, mount errors, and container state transitions.
- Check the previous container instance with `kubectl logs <pod> -n <namespace> --previous`; the current instance may have started after the useful logs were lost.
- Inspect `lastState.terminated.reason`, `exitCode`, and timestamps. `OOMKilled` points to a memory limit or usage spike; exit code 137 means SIGKILL but does not by itself prove an OOM kill.
- Review startup and liveness probe configuration. A liveness probe that starts before initialization finishes can repeatedly kill an otherwise healthy, slow-starting process; use a startup probe to protect that initialization period.
- Check node and container-runtime events, resource pressure, permissions, entrypoint/arguments, and volume mounts. A process can exit before the application logger initializes, so empty application logs do not rule out a startup or environment failure.

Mitigate based on evidence: correct probe timing, restore a missing dependency or mount, adjust a justified resource limit, or roll back a recent change. Verify the restart count stops increasing and the service passes a real user-facing health check.

---

**Q: S3 calls time out when they pass through a corporate proxy. How do you find the slow part and fix it?**
**A:** **What to check**
- Split the total request time into DNS lookup, TCP connection, TLS setup,
  proxy handling, and time to receive the response. This shows which part of
  the path is slow.
- Check proxy logs and policy, DNS results, certificate trust, and whether
  the proxy can reach the S3 endpoint.
- Check that the application reuses its AWS SDK client. Creating a new
  client per request can repeatedly open connections and exhaust local or
  proxy connection limits.

**Fix**
- Reuse clients, set separate bounded connection and request timeouts, and
  limit concurrency so a slow proxy does not create an unbounded queue.
- If policy and network design allow it, compare the proxy path with a
  private VPC endpoint. Change one part of the path at a time and verify
  request success and latency.

---

**Q: The application appears healthy, but users get intermittent timeouts. How do you tell whether the cause is the application, network, infrastructure, or load balancer?**
**A:** **What to check**
- Compare what the client experienced with server logs for the same request
  ID. If the server never received it, start outside the application.
- Split request timing into DNS lookup, connection setup, Transport Layer
  Security (TLS) handshake, and
  time spent waiting for the response. Check for packet loss and TCP
  retransmissions.
- Check whether load balancer idle timeouts and application keepalive
  settings disagree, whether backend health is flapping, or whether
  connections are being closed during scaling.
- Check node CPU throttling, network capacity, and cross-AZ traffic. In the
  application, check garbage-collection pauses, thread or connection-pool
  queues, and slow dependency calls.

**Action**
- Follow one affected request using its trace ID through the load balancer,
  service, and dependencies.
- Compare a request through the public path with one sent directly to the
  service from inside the cluster. This helps establish whether the edge
  network is involved.
- Make the smallest change supported by evidence, then confirm that the
  same user path no longer times out. Avoid changing several layers at once;
  that makes the cause harder to prove.

---

**Q: After a deployment, response time rises from 200 ms to 3 seconds. How do you investigate and reduce the impact?**
**A:** **What to check**
- Compare traces for the same endpoint before and after the release. Look
  for a slower database query, cache miss, larger response, new blocking
  call, or a call that is now made one at a time instead of in parallel.
- Check whether the new code increased demand on a database or other
  dependency until its connection pool or service limit became saturated.
- Check for cold caches or newly opened connection pools. A deploy can make
  requests slower temporarily even if the steady-state code path is fine.

**Action**
- If users are affected, stop the rollout and roll back when compatibility
  allows. Preserve one isolated instance for diagnosis rather than
  experimenting across the whole fleet.
- Fix the measured cause—for example, add a missing index, remove repeated
  per-row queries, or make safe independent calls concurrently.
- Add a test or release check for the specific latency regression, then
  verify recovery using p95/p99 latency and successful user requests.

---

**Q: A pipeline that was stable for months suddenly starts failing, although its code did not change. How do you isolate the cause?**
**A:** **What to check**
- Compare the actual inputs and environment, not only the repository diff.
  An unpinned package or a base-image tag may have changed without a code
  commit.
- Check credential expiry or rotation, and whether the runner image or
  bundled tools update automatically.
- Check for outages or rate limits at registries, artifact stores, package
  repositories, and test dependencies.

**Action**
- Compare a failing run with the last successful run, including runner
  versions, dependency versions, permissions, and external-service status.
- Pin dependencies and base images where practical so an upstream change
  cannot silently alter a production build.
- Add a scheduled pipeline health check and alert on expiring credentials
  or dependency changes before they block a release.

---

**Q: Terraform state is 200 MB and `plan` takes 12 minutes. How do you improve it safely?**
**A:** **What to check**
- Find out whether one state file contains unrelated systems or multiple
  environments. A larger state means more resources for Terraform and
  providers to inspect on each plan.
- Check whether resource boundaries match how teams own and change the
  infrastructure. Splitting state only helps when it creates sensible,
  independently managed groups.
- Measure provider refresh time and backend latency before changing
  configuration; the state file may not be the only bottleneck.

**Action**
- If the state combines independent systems, split it by clear ownership
  boundaries, such as network, data, and application infrastructure. Plan
  the migration carefully and use data sources or outputs to share required
  values.
- Do not use `-target` as a routine speed fix; it can leave related
  resources out of sync. `-refresh=false` may help a local investigation,
  but it is not a substitute for a full, current plan before production
  changes.
- Measure the remote backend and provider calls, then optimize the proven
  bottleneck. Keep locking and access controls intact.

---

**Q: How do you manage secrets for more than 50 services without giving every service broad Vault access?**
**A:** **What to check**
- Identify which workloads can read which secrets today and what a stolen
  credential could access.
- Avoid one shared Vault token for all services: a leak from one service
  should not expose credentials for every other service.

**Action**
- Let each pod authenticate to Vault using its Kubernetes service-account
  identity, rather than distributing one long-lived token.
- Use a Vault Agent Injector or External Secrets Operator when appropriate
  to deliver only the secrets a workload needs. Restrict access by service
  identity and namespace.
- Prefer short-lived, dynamically issued database or cloud credentials
  where supported. Audit access and test how rotation reaches the running
  application.
- Be clear about the trade-off: syncing a secret into a Kubernetes Secret
  improves delivery integration, but still requires protecting Kubernetes
  Kubernetes role-based access control (RBAC), etcd (the cluster's
  configuration data store), and backups.

---

**Q: How would you design GitOps so multiple teams can release independently and remain within platform guardrails?**
**A:** **What to check**
- Find where teams share a repository, deployment pipeline, cluster
  permissions, or release window. Those shared points can make one team's
  change block or affect another team's service.
- Decide which platform settings must remain centrally controlled and which
  application settings teams can safely own.

**Action**
- With Argo CD, use an ApplicationSet or App-of-Apps pattern to manage many
  team applications consistently, while each team owns its application
  configuration.
- Keep platform infrastructure changes separate from application releases.
  The platform team defines safe defaults and reviews changes at the
  boundary rather than approving every routine release.
- Give each team an appropriate namespace, role, and sync policy. Keep
  changes auditable and define how to pause or roll back a bad sync.

---

**Q: CI builds 40 Docker images in 18 minutes. How do you make the builds faster without weakening checks?**
**A:** **What to check**
- Check whether every commit rebuilds all images, even when only one
  service's source changed.
- Measure layer-cache hits and see whether independent image builds run
  one after another.

**Action**
- Use BuildKit with a shared registry cache so unchanged layers can be
  reused across commits and runners.
- In a monorepo, build images only for services whose source or shared
  dependencies changed. Make the dependency rules explicit so a shared
  library change still rebuilds the images that use it.
- Build independent images in parallel, but keep concurrency within runner
  and registry capacity.
- Reduce unnecessary build context and dependencies. Caching and parallel
  work reduce waiting, but the build itself still needs to be efficient.

---

**Q: How do you upgrade a Kubernetes cluster while keeping services available?**
**A:** **What to check**
- Find APIs that are removed in the target version and update manifests
  before upgrading.
- Confirm that the CNI, DNS, storage, ingress, and other add-ons support the
  target Kubernetes version.
- Check that critical workloads have multiple healthy replicas, enough spare
  capacity, and disruption budgets that match their real availability needs.

**Action**
- Test the target version and add-ons in a production-like environment.
  Upgrade the control plane and worker nodes using the cloud provider's
  supported sequence.
- For each node, cordon it to stop new pods from landing there, then drain
  it so pods move elsewhere while disruption budgets are respected. Upgrade
  or replace the node, check that workloads recover, and only then continue.
- Keep spare capacity and a recovery plan. A PodDisruptionBudget cannot
  guarantee zero downtime if workloads lack replicas or the cluster has no
  room to reschedule them.

---

**Q: A critical vulnerability is found in a production image, but there is no known exploit. What do you do now and afterward?**
**A:** **What to check**
- Find which running workloads use the affected image digest and whether
  the vulnerable component is enabled and reachable in those workloads.
- Check severity, exposure, available fixes, and whether there is evidence
  of active exploitation. Presence in an image alone does not tell the full
  risk, but it should be investigated promptly.

**Action now**
- If a fix is available, rebuild a trusted image and release it through the
  normal checks, using an expedited review if the risk justifies it.
- If there is no fix yet, reduce exposure with a suitable temporary
  control—for example, disable the vulnerable feature or restrict access.
  Record an owner and expiry so the temporary exception is revisited.

**Long term**
- Prevent the affected version from being reintroduced and scan the
  workloads that are actually deployed, not only new builds.
- Find why the issue was missed, such as an old base image, a scan coverage
  gap, or no rebuild when a dependency received a fix. Improve that process
  and confirm the new control works.

---

**Q: The SRE team says infrastructure is stable, developers say the system is slow, and dashboards are green. What do you believe and check first?**
**A:** **What to check**
- Do not decide based on job titles or green dashboards. Check whether the
  dashboards measure the user journey the developers and customers are
  concerned about, or only infrastructure health.
- Look for slow requests in a particular region, route, or customer group.
  Averages can hide poor p95/p99 latency (the 95th and 99th percentile
  response times) or a small but important set of
  failing users.
- Check time spent in the browser and at the edge—DNS, TLS, and page
  rendering may not appear in backend dashboards.

**Action**
- Treat the disagreement as a signal that the team lacks shared evidence.
  Follow one affected request or reproduce one affected user journey.
- Add the missing user-facing measure and useful breakdowns, then agree on
  which SLI the teams will use during future incidents.
- Fix the gap in instrumentation or ownership that allowed the system to
  look healthy while users had a problem.

---

**Q: How do you design SLO-based alerts that catch real user impact without causing alert fatigue?**
**A:** **What to check**
- Count how many pages people receive and how many lead to a useful action.
  Repeated pages that do not change a decision create fatigue.
- Check that the SLO measures a user-facing service or journey, rather than
  only a low-level machine metric.

**Action**
- Page when user impact is consuming the error budget quickly, not for
  every possible cause. Keep diagnostic alerts available, but route
  non-urgent signals to a ticket or review queue.
- Use burn-rate alerts over both a short and a longer time window. Requiring
  both windows to breach helps avoid paging on a brief spike while still
  catching a serious incident quickly.
- Review pages with the service team and remove or redesign alerts that
  repeatedly produce no action.

For example, the alert might evaluate a `5m` window and a `1h` window
together. The exact windows and burn-rate thresholds depend on the SLO and
how quickly the team must respond; choose and test them rather than copying
numbers without understanding the service.

---

**Q: Developers and operations blame each other while a release is stuck. How do you restore alignment and make a safe decision?**
**A:** **Action**
- Appoint one release lead who can gather the facts and make sure the team
  agrees on the next decision. Do not let the outage become a debate about
  which team is at fault.
- Check the same release evidence together: what changed, which users are
  affected, whether the health checks pass, and what the rollback risks are.
- Agree on a clear health gate and a rollback trigger before changing
  traffic. Communicate the decision, owner, and next update time to everyone
  involved.
- After recovery, hold a blameless review focused on system and process
  gaps. Give each follow-up action an owner and due date across development
  and operations.

---

**Q: Your team spends most of its time firefighting. How do you build more automation and stability?**
**A:** **Action**
- Use incident records and team feedback to find the recurring failures
  and manual tasks that consume the most time. Prioritize by user impact
  and frequency, not by which task is easiest to automate.
- Reserve planned engineering time for reliability work; otherwise urgent
  feature work can consume all capacity and the same incidents keep
  returning.
- Automate repeatable, well-understood actions with safeguards and a
  documented manual fallback. Remove or tune alerts that do not lead to
  useful action, while keeping coverage for real user impact.
- Track incident follow-ups to completion and measure whether the repeat
  rate, recovery time, or manual effort has gone down.

---

**Q: Tell me about a time you introduced a failure in infrastructure. What happened, what did you learn, and what changed afterward?**
**A:** Give a real story in this format:
- **Decision:** Explain what change you made, what you expected, and what
  information you used to make the decision.
- **Impact:** State what failed, who was affected, and how you measured the
  impact. Be direct about your part without blaming a teammate.
- **Response:** Explain how the problem was detected, how you reduced user
  impact, and how you kept others informed.
- **Cause and learning:** Separate the immediate technical cause from the
  missing test, review, alert, or safety control that allowed it through.
- **Lasting change:** Describe what you changed—such as a test, rollout
  guardrail, alert, or runbook—and how you confirmed it worked.

Use an honest example and focus on accountability and measurable learning,
not on presenting yourself as someone who never makes mistakes.

---

**Q: Describe the most challenging production incident you have handled. How did you troubleshoot, communicate, and prevent it from happening again?**
**A:** Use a real incident from your own experience; do not claim a story that did not happen. Keep the answer evidence-based and cover:
- **Context and impact:** What service or user journey failed, who was affected, and how severe or widespread was the impact?
- **Your role:** What decisions and actions were yours, and who was leading the wider response?
- **Troubleshooting:** What signals narrowed the fault domain? Explain the key evidence, how you tested hypotheses, and what you ruled out.
- **Mitigation and communication:** What reversible action restored service? How did you keep incident updates clear, timely, and audience-appropriate?
- **Root cause and prevention:** What technical and contributing conditions allowed the incident? What changed afterward—such as tests, alerts, capacity limits, rollout controls, or ownership—and how did you verify those changes worked?

Finish with one measurable outcome, such as lower time to detect, lower time to restore, fewer repeat incidents, or a tested recovery path. If you have not led a severe outage, use a smaller real production incident and be transparent about its scope.

---

**Q: Why should a staff-level DevOps or SRE engineer understand application and data-layer behavior?**
**A:** Production problems often cross team and technology boundaries. For
example, a service can show healthy CPU while requests wait for database
connections, or a network timeout can be caused by an application retry
storm. A staff-level engineer should be able to follow the request across
the application, infrastructure, and data layers, bring the right owners
together, and help choose a safe system-wide fix. You do not need to be the
deepest expert in every layer, but you should know what evidence to ask for
and how a change in one layer can affect the others.

---

**Q: A thread pool has a core size of 10, a maximum of 50, and an unbounded queue. Traffic increases tenfold. How many threads run, and why?**
**A:** Still 10. A `ThreadPoolExecutor` only creates threads beyond the core
size when the queue is full and rejects a new task. With an unbounded queue,
`offer()` never fails, so the pool never grows past core size — the
`maximumPoolSize` of 50 is effectively dead configuration. Extra work just
queues up and latency climbs. Fix: use a bounded queue if you actually want
the pool to scale toward `maximumPoolSize` under load.

---

**Q: Two transfers, A to B and B to A, hang forever. How do you prove what
happened from a thread dump?**
**A:** This is a deadlock caused by taking the same two locks in opposite
orders. One thread holds the lock for account A and waits for B; the other
holds B and waits for A. Capture a thread dump with `jstack` and look for
both threads in `BLOCKED` state. Each will be waiting for a lock held by
the other, and the JVM may report the cycle as a Java-level deadlock.

Prevent it by taking locks in one consistent order—for example, always lock
the lower account ID first. A timed `tryLock` can also let a thread give up
and retry instead of waiting forever. A staff-level answer should include
how to confirm the deadlock and how to reduce the chance of repeating it,
not just name the problem.

---

**Q: A `@Transactional` method catches the exception and logs it. The
half-finished writes still commit. Why?**
**A:** Spring usually decides whether to roll back at the transaction
boundary. If the method catches the exception and returns normally, the
transaction proxy sees a successful return and commits the writes already
made. Either let the exception propagate or explicitly mark the transaction
rollback-only before handling the error. Also check whether the work runs
through the Spring proxy; self-invocation can bypass `@Transactional`
behavior.

---

**Q: A `@Transactional` method throws a checked exception. Does it roll
back?**
**A:** Not by default. Spring's usual rule is to roll back for unchecked
exceptions such as `RuntimeException` and for `Error`, but not for a checked
exception. If that checked exception means the operation must be undone,
declare it with `rollbackFor` (prefer the specific exception when possible)
and verify the behavior in a test.

---

**Q: You scale from 5 pods to 20 and Postgres starts refusing connections.
Why?**
**A:** Each pod may create its own database connection pool. If 20 pods can
each open 10 connections, that is up to 200 connections—before counting
other applications, monitoring, and administration. The database may have
a lower connection limit.

Calculate the total possible connections across the maximum number of pods,
then leave room for other clients and database operations. Set a sensible
per-pod pool size and, where useful, use a pooler such as PgBouncer or RDS
Proxy. Do not solve this only by raising the database limit; too many
connections can also consume database memory and reduce performance.

---

**Q: You add partitions to a Kafka topic and per-customer ordering breaks.
Why?**
**A:** Kafka guarantees message order within one partition, not across the
whole topic. When the partition count changes, the key-to-partition mapping
may change. New messages for a customer can then go to a different
partition, where another consumer may process them at the same time as
older messages.

Use a stable key that matches the ordering requirement, such as customer
ID when each customer's messages must remain ordered. Before changing the
partition count, plan how to handle messages already in flight and test
consumer behavior. Adding partitions is a capacity change that can also
change ordering behavior.

---

**Q: Redis hits its memory limit and writes start failing. Which setting
decides that?**
**A:** The setting is `maxmemory-policy`. With the default `noeviction`
policy, Redis rejects writes after it reaches `maxmemory`; it does not
remove keys to make room. Policies such as `allkeys-lru` or `volatile-lru`
evict keys instead. Choose based on whether the data can safely disappear:
eviction may suit a cache, but it can break an application that treats
Redis as durable storage. Also check memory growth, TTLs, and rejected-write
metrics so you can address the cause, not only change the policy.

---

**Q: A user logs out, but their JWT keeps working for 30 more minutes. Why,
and what do you change?**
**A:** A typical JWT is checked using its signature and expiry, without
looking up a server-side session. Logging out of the browser therefore does
not invalidate a token that has already been issued. Keep access tokens
short-lived and use rotating refresh tokens that the server can revoke.
For high-risk actions, a denylist or token-version check can revoke access
sooner, but it adds a server-side lookup and must remain available.

---

**Q: Your Spring Boot app takes 90 seconds to start and Kubernetes keeps
restarting it. What's wrong?**
**A:** The liveness probe may be killing the container before the app has
finished its 90-second startup. Kubernetes then restarts it, and the app
never gets enough time to become ready. Add a `startupProbe` whose
`failureThreshold × periodSeconds` gives initialization enough time. While
that probe is failing, Kubernetes waits before using liveness checks.
Keep readiness separate: it controls whether the pod receives traffic, not
whether it should be restarted. Set the timings from measured startup
behavior and verify them during a slow-start test.

---

**Q: `CompletableFuture.supplyAsync()` with no executor argument. Which
threads run your task?**
**A:** It normally runs on the JVM-wide `ForkJoinPool.commonPool()`, which
is shared with other code such as parallel streams. This pool is intended
mainly for tasks that do not block. If a task waits on network or database
I/O, it can occupy a shared worker while doing no useful computation, and
other tasks may wait for a worker.

For blocking work, pass an explicit executor with a deliberate thread and
queue limit. Size it for the downstream service and apply timeouts and
backpressure so the application cannot create unlimited waiting work.

---

**Q: A shared static `SimpleDateFormat` starts returning wrong dates under
load. Why?**
**A:** `SimpleDateFormat` keeps mutable date-parsing state inside the
instance, so it is not safe for multiple threads to use at the same time.
Concurrent calls to `parse()` or `format()` can interfere and produce
incorrect results or errors.

Prefer `java.time.DateTimeFormatter`, which is designed to be
thread-safe. If legacy code requires `SimpleDateFormat`, create a separate
instance per thread rather than sharing one static instance.

---

**Q: You switch to `Stream.toList()` and a later `list.add()` throws. Why?**
**A:** Since Java 16, `Stream.toList()` returns an unmodifiable list. That
means operations such as `add`, `remove`, or `sort` throw
`UnsupportedOperationException`.

If the result must be changed, collect into a collection whose mutability
you choose explicitly, for example
`.collect(Collectors.toCollection(ArrayList::new))`. Do not rely on
`Collectors.toList()` always returning a mutable `ArrayList`; its contract
does not promise that.

---

**Q: Two `Long` ids compare equal with `==` in tests and not in production.
Why?**
**A:** `Long` is an object wrapper around a number. The `==` operator
compares whether two references point to the same object, not whether the
numbers inside them are equal. Java reuses wrapper objects for small values
in the range −128 to 127, so tests using small IDs can accidentally pass.
Larger production IDs may be separate objects and fail the same comparison.

Compare boxed numeric values with `.equals()` (after handling possible
`null` values), or convert them to a primitive value when that is safe.

---

**Q: After a Spring Boot upgrade, startup fails on a circular dependency
that worked before. What changed?**
**A:** Starting with Spring Boot 2.6, circular bean references are disabled
by default. A circular dependency happens when bean A needs bean B while
bean B also needs bean A. Earlier versions could sometimes create these
beans through early references, but that can be fragile, especially when
Spring wraps a bean with features such as `@Transactional` or `@Async`.

The durable fix is to change the design so the dependency goes in one
direction or move shared work into another component. Constructor
injection makes the cycle visible at startup. Enabling
`allow-circular-references` may be a temporary migration step, but should
not hide the design problem permanently.

---

**Q: Your `@Value` field is null inside the constructor. Why?**
**A:** Spring creates the object by running its constructor before it fills
in fields marked for injection. The constructor therefore sees the field's
initial value, which is `null` for an object field.

If the value is needed during construction, pass it through a constructor
parameter and bind it there, or use a configuration-properties object.
Constructor injection also makes the bean's required settings clear and
easier to test.

---

**Q: `list.remove()` inside a for-each loop throws
`ConcurrentModificationException` on one thread. How?**
**A:** Despite its name, this exception does not require multiple threads.
A for-each loop uses an iterator behind the scenes. If code removes an item
directly from an `ArrayList` while that iterator is active, the list records
that it changed. The iterator notices the unexpected change on a later
step and throws `ConcurrentModificationException`.

Remove through the iterator's own `iterator.remove()` method, use
`Collection.removeIf()` when its condition fits, or iterate over a copy.
This keeps the collection and iterator in agreement.

---

**Q: In try-with-resources, the body throws and `close()` throws too. Which
exception do you get?**
**A:** The exception from the try block is the main exception because it
usually explains why the operation failed. The exception thrown by
`close()` is attached to it as a **suppressed exception** and can be read
with `getSuppressed()`. This preserves both failures instead of letting the
cleanup error hide the original problem.

---

**Q: `saveAll()` on 10,000 entities sends 10,000 separate INSERTs. Why?**
**A:** Calling `saveAll()` does not guarantee that the database receives one
batched statement. Hibernate needs JDBC batching to be enabled, for example
with `hibernate.jdbc.batch_size`, and the identifier strategy must support
batching.

With an `IDENTITY` key, the database generates the ID during each insert.
Hibernate needs that ID before it can continue, so it cannot group those
inserts into a normal JDBC batch. Where the database and application allow
it, use a sequence-based strategy, configure a batch size, and confirm the
actual SQL behavior in a test. Also flush and clear in chunks for very
large jobs so the persistence context does not grow without limit.

---

**Q: You turn off `open-in-view` and get `LazyInitializationException`.
Why, and what's the fix?**
**A:** With Open Session in View enabled, Hibernate may keep a database
session open while the web response is being prepared. That lets the
controller or serializer load a lazy relationship later, but it can hide
database calls in the response path and keep resources open longer.

When Open Session in View is disabled, the session normally closes when the
service transaction ends. Accessing an unloaded relationship after that
causes `LazyInitializationException`. Load the required data inside the
service transaction instead—for example with `JOIN FETCH`, a DTO
projection, or `@EntityGraph`—and return a response object that does not
need further database access.

---

**Q: One Redis Cluster node sits at 100% CPU while the others are idle.
What's going on?**
**A:** Redis Cluster distributes hash slots across nodes, but it does not
automatically split the traffic for one very popular key. If most requests
hit that key, the node that owns its slot can be overloaded while other
nodes are mostly idle.

Find the hot key using command statistics, latency data, or tools such as
`redis-cli --hotkeys` where appropriate. Then reduce the load by caching
read-heavy data in clients, splitting the key's data or work across keys,
or changing the access pattern. Use hash tags only when related keys must
be kept on the same slot; they can worsen a hot spot if used broadly.

---

**Q: What is a safe troubleshooting sequence for a deployment issue?**
**A:** First confirm what changed: the artifact, configuration, or
infrastructure. Find out which users and services are affected, then stop
the rollout or apply the safest reversible mitigation. Preserve useful
evidence before it disappears. Once service is stable, decide whether to fix
forward or roll back, checking data and schema compatibility before
reverting. Verify recovery with successful user requests.

---

**Q: What is a safe troubleshooting sequence for a performance issue?**
**A:** Determine whether the slowdown affects everyone or only a region,
route, or customer group. Break down the time spent in the client, network,
application, and dependencies. Check queues and resource saturation, since
work may be waiting even when average CPU looks normal. Make one small,
reversible change based on evidence, then verify both tail latency such as
p95/p99 (95th and 99th percentile latency) and the user's successful
business action.

---

**Q: What is a safe response sequence for a security incident?**
**A:** Contain the affected identity or access path first, while preserving
evidence needed to understand what happened. Revoke or rotate exposed
credentials and review audit logs for misuse during the exposure window.
Remove the weakness, restore service safely, and verify that the exposed
path no longer works. Add a preventive control and assign an owner to
confirm it remains effective.

---

**Q: What habits demonstrate staff-level engineering in an interview?**
**A:** Explain what you know and what you still need to verify. Reduce user
impact before doing a deep investigation, and describe why you chose one
action over another. Include the risks, rollback plan, and evidence you
would use to confirm recovery. Connect technical health to user impact and
service objectives, then finish with an owner and a measurable follow-up so
the same problem is less likely to return.
