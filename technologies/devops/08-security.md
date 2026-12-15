# DevOps Security — Interview Notes

## 1. Security Layers

Lifecycle sequence: `code → dependencies → image → registry → pipeline → deployment → runtime → network`. Attack any layer; defend each independently (defense in depth).

---

## 2. Shift-Left — Code & Dependencies

| Layer | Controls | Tools |
| ------- | ---------- | ------- |
| Code (SAST) | Static AST/dataflow analysis, secret scanning, pre-commit hooks, signed commits | SonarQube, Semgrep, CodeQL, GitLeaks, TruffleHog |
| Dependencies (SCA) | Software Composition Analysis, lockfiles, reachability analysis | Snyk, Dependabot, Renovate, OWASP Dependency-Check |
| Image | OS + language CVE scanning, minimal/distroless base, non-root, SBOM | Trivy, Grype, Clair, syft/cyclonedx |
| Running App (DAST) | Black-box dynamic probing against staging/ephemeral env (XSS, SQLi, auth bypass) | OWASP ZAP, Burp Suite, Nuclei |

- **SAST vs SCA vs DAST**: **SAST** scans *your first-party source code* at rest (white-box); **SCA** scans *third-party open-source dependencies* + lockfiles against CVE databases; **DAST** attacks the *running application* over HTTP from the outside (black-box).
- **CVE** identifies a vulnerability; **CVSS** scores severity under a
  defined model. **EPSS** estimates exploitation probability; **CISA KEV**
  lists vulnerabilities known to have been exploited. **VEX** records a
  product's affected/exploitability status with justification, not just
  whether one function is reachable. Prioritize using exposure, business
  impact and credible evidence, not one score alone.

---

## 3. Secrets Management

| Tool | Use case | Note |
| ------ | ---------- | ------ |
| **AWS Secrets Manager** | Cloud-native, auto-rotation | Per-secret pricing; watch cost at volume |
| **HashiCorp Vault** | Dynamic secrets, PKI, transit and centralized policy | Requires availability, unseal, audit, renewal and recovery operations |
| **Kubernetes Secrets** | K8s-native config | **base64 ≠ encryption** — needs etcd encryption at rest |
| **Sealed Secrets** | GitOps-safe secrets in Git | kubeseal encrypts for one cluster's controller |
| **External Secrets Operator** | Sync Vault/AWS SM/GCP SM → K8s Secrets | Standard prod pattern |

### HashiCorp Vault Internals (Enterprise / Qualys Pattern)

```text
Unseal (Shamir keys or Cloud KMS auto-unseal)
  → Auth Method (AppRole: role_id + secret_id | K8s SA JWT | AWS IAM)
  → HCL Policy Check (capabilities = ["read"] on secret/etm-audit/<svc>/*)
  → Secrets Engine:
      ├─ KV v2 (versioned static secrets)
      ├─ Database Dynamic Secrets (leased credentials; configured renewal/revocation)
      ├─ PKI Engine (issues short-lived X.509 mTLS certs, eliminates manual cert rotation)
      └─ Transit Engine (encryption-as-a-service: encrypt/decrypt without exposing keys)
```

- **AppRole vs Kubernetes auth:** AppRole requires secure delivery of its
  SecretID, ideally response-wrapped and tightly scoped. Kubernetes auth
  validates a ServiceAccount token using TokenReview and a scoped Vault
  role. Bind namespace/account/audience explicitly; prefer projected,
  short-lived tokens. Test renewal and revocation failures as well as login.
- A Vault outage can affect new logins, lease renewal and credential
  rotation. Define safe caching and expiry behavior; never silently fall
  back to a broad static credential. PKI certificate expiry is not the same
  as immediate revocation of every issued certificate.

**Rules** (non-negotiable in interviews): never commit secrets to git · inject at runtime, never bake into image layers (`docker history` exposes them) · rotate regularly · prefer short-lived tokens/OIDC over static keys · encrypt at rest (KMS) · audit access.

---

### CI/CD identity — OIDC over stored keys (modern default)

```text
CI job → cloud OIDC token exchange → short-lived role creds (no AWS keys/secrets in CI)
GitHub Actions: id-token: write → aws-actions/configure-aws-credentials → assume role
K8s: ServiceAccount → IRSA (EKS) / Workload Identity (GKE) → cloud IAM role
```

OIDC removes a stored bootstrap key; it does not prevent misuse of issued
credentials. Restrict issuer, audience, repository, branch/environment and
subject claims; isolate untrusted pull-request jobs from privileged jobs.
Short-lived credentials still need least privilege and audit.

## 4. Container & Daemon Hardening (from source notes)

### Container-level

```dockerfile
USER appuser                     # non-root
# runtime flags:
# --cap-drop ALL --cap-add NET_BIND_SERVICE
# --read-only --security-opt no-new-privileges
```

- Minimal/distroless base → smaller CVE surface.
- `.dockerignore` + no `.env` in build context.
- Docker `HEALTHCHECK` reports health; it does not itself restart a
  container, and Kubernetes does not use it. Configure Kubernetes
  startup/readiness/liveness probes with distinct semantics.

### Daemon-level

- `/var/run/docker.sock` = host root — restrict; never expose unauthenticated TCP 2375 (use **TLS on 2376** with client certs).
- **`--userns-remap`** maps container root to unprivileged host UIDs.
- **Docker Content Trust** (`DOCKER_CONTENT_TRUST=1`) pulls only signed images; modern equivalent: **cosign** + admission-policy verification.
- Keep engine patched; run rootless where feasible.

### Runtime controls

seccomp profiles (filter syscalls), AppArmor/SELinux (MAC), Pod Security Standards (`restricted`), OPA/Gatekeeper or Kyverno (policy-as-code), Falco (runtime anomaly detection).

---

## 5. Network Security

- **Zero trust**: no implicit trust from network location; every request authenticated+authorized.
- **mTLS** between services via service mesh (Istio, Linkerd) or SPIFFE/SPIRE.
- **K8s NetworkPolicies**: default-deny ingress/egress per namespace; allow-list only needed flows (note: needs a CNI that enforces them — Calico/Cilium; Flannel doesn't).
- **WAF** at the edge (AWS WAF on ALB) for OWASP-class attacks (SQLi, XSS, bots).
- SG vs NACL (AWS): security groups enforce stateful allow rules at
  supported resource/network-interface boundaries; subnet NACLs are
  stateless allow/deny rules. Validate forward and return paths.

---

## 6. Supply-Chain Security (increasingly asked)

| Control | Purpose |
| --------- | --------- |
| **Signed images (cosign/Sigstore)** | Verify digest and signer identity; check trusted workflow identity and provenance separately |
| **Admission policy** | Enforce trusted digest/signature/provenance and explicit risk policy; a signature alone does not mean safe code |
| **SBOM** | Inventory of components → fast CVE impact answer |
| **SLSA Build track** | L1 provenance, L2 hosted/authenticated provenance, L3 hardened build platform; name the specification revision when claiming a level |
| **Pin dependencies by digest** | `image@sha256:…` defeats tag-mutation attacks |
| **Branch protection + required checks** | Stops direct-to-main tampering |

---

## 7. Interview Q&A

**Q: How do you handle secrets in CI/CD?** **A:** Use pipeline secret stores, inject at runtime, mask logs, sync from Vault/secret manager where needed, rotate regularly, and prefer OIDC workload identity over stored cloud keys.

**Q: Principle of least privilege?** **A:** Grant only what the task needs, at every layer: IAM roles, Kubernetes RBAC, Linux capabilities, and network policy. Audit and prune unused permissions.

**Q: Secure a Docker container?** **A:** Run as non-root, use read-only rootfs where possible, drop capabilities, set `no-new-privileges`, apply seccomp/AppArmor/SELinux controls, scan images, and keep secrets out of image layers.

**Q: Someone committed an AWS key to git. Response?** **A:** Revoke or rotate
first, verify dependent service access, and preserve evidence of scope and
misuse. Coordinate any history rewrite with repository owners; it cannot
recall clones, forks, caches or logs. Check relevant audit coverage, restore
least-privilege identities and add push protection/runtime secret retrieval.

---

## 8. Recall — Sound Bites

- "base64 is encoding, not encryption — say it before they ask."
- "Docker socket = root shell on the host."
- "Shift left: cheapest fix is before the image exists."
- "Rotation first, history-rewrite second."
- "Sign the artifact; verify at admission — trust the pipeline, not the registry listing."

## 9. Hard Gotchas and Verification

| Trap | Staff-level response |
| --- | --- |
| Image passed scans but was exploited | Scans see known/configured findings, not every runtime attack. Contain the workload/identity, preserve evidence, determine exposure and rebuild a trusted patch |
| Secret synchronized into Kubernetes | External Secrets still creates readable Secret objects; scope RBAC, encrypt etcd, protect backups and validate rotation/application reload |
| Read-only engineer can exec Pods | `exec`, logs, port-forward and secret reads can expose credentials/data; separate diagnostic permissions explicitly |
| Runtime identity is overbroad | Bind service account/task role to the workload; short-lived admin tokens are still admin |
| Emergency bypass weakens admission | Pre-test narrow, audited break-glass paths; preserve provenance/data controls and remove temporary grants |
| Scan exception never expires | Require an owner, compensating control, expiry and rescan; monitor deployment exposure |

**Prove:** test unauthorized identities, unsigned/wrong-signer images,
missing/expired credentials, secret rotation, admission failure and
break-glass expiry. Verify the user path as well as the denial logs.

## 10. Quick Reference

| Distinction | Recall |
| --- | --- |
| Encoding vs encryption | Base64 does not protect Kubernetes Secret values |
| Authentication vs authorization | Verified identity does not establish permission |
| Signature vs provenance vs scan | Signer/digest, build history, and vulnerability evidence are separate |
| EPSS vs KEV | Predicted exploitation probability vs observed exploitation listing |
| Static vs dynamic secret | Rotation cadence differs from lease expiry/renewal |
| Rootless vs userns-remap | Both reduce host privilege; they are different runtime configurations |
