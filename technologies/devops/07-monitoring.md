# Monitoring & Observability — Interview Notes

## 1. Three Pillars of Observability

| Pillar | Answers | Data | Tools |
| -------- | --------- | ------ | ------- |
| **Metrics** | How is it performing? | Numeric time series | Prometheus, Grafana, Datadog, CloudWatch |
| **Logs** | What happened? | Discrete events | ELK/EFK, Loki, Graylog, Splunk |
| **Traces** | Where did the request go? | Spans across services | Jaeger, Zipkin, Tempo, AWS X-Ray |

Correlate logs and traces with trace/span IDs; use exemplars to associate
sampled traces with metrics. Never use request/trace IDs as unbounded
time-series labels.

---

## 2. Metrics — Prometheus + Grafana

### Prometheus data flow (text sequence)

App exposes `/metrics` → Prometheus scrapes → TSDB → PromQL/rule evaluation
→ Grafana dashboards; firing alerts → Alertmanager routing → on-call.
Scrape interval is configurable: upstream Prometheus defaults to 1 minute,
while many deployments configure 15 seconds.

**Pull vs push**: pulling integrates discovery and target-health detection.
Pushgateway is useful for selected short-lived service-level batch jobs,
not every ephemeral workload; explicitly delete stale series. Agent/OTLP
push pipelines need backpressure, delivery and loss monitoring.

### Prometheus Metric Types (Histogram vs Summary is a classic trap)

| Type | Behavior | PromQL Usage | Key Interview Nuance |
| --- | --- | --- | --- |
| **Counter** | Monotonically increasing (may reset on restart) | `rate(http_requests_total[5m])`, `increase()` | Apply rate before aggregating to preserve reset detection; alert on rates/changes when those express the symptom |
| **Gauge** | Goes up and down (current snapshot) | `node_memory_Active_bytes`, `queue_depth` | Use `avg_over_time()`, `max_over_time()` |
| **Classic histogram** | Observations in cumulative buckets, plus sum/count | `histogram_quantile(0.99, sum by (service, le) (rate(req_duration_bucket[5m])))` | Compatible buckets aggregate across Pods; choose boundaries around SLO thresholds and understand interpolation error |
| **Summary** | Optional client-computed quantiles, plus sum/count | Read configured quantile directly | Quantiles cannot be averaged into a fleet percentile; sum/count can be aggregated for count and mean |

### Golden Signals / USE / RED (favorite follow-up)

| Method | Scope | Signals |
| -------- | ------- | --------- |
| **Four Golden Signals** (SRE) | Any user-facing system | **Latency, Traffic, Errors, Saturation** |
| **RED** | Request-driven services | **Rate, Errors, Duration** (p50/p95/p99) |
| **USE** | Resources (host, disk, NIC) | **Utilization, Saturation, Errors** |

Percentile notes: p99 latency ≠ 99th-most-common — it's "99% of requests were faster than X ms." Alert on p95/p99, not averages (averages hide tail latency).

### Prometheus alerting rule

```yaml
groups:
  - name: app-alerts
    rules:
      - alert: HighErrorRate
        expr: |
          sum by (service) (rate(http_requests_total{status=~"5.."}[5m]))
          /
          sum by (service) (rate(http_requests_total[5m]))
          > 0.05
        for: 5m                       # sustained, avoids flapping
        labels: { severity: critical }
        annotations:
          summary: "Error rate >5% for 5m"
          runbook_id: "high-error-rate"
```

This is a simple illustrative threshold, not an SLO policy. Define eligible
requests and errors, expose zero-valued error series, and handle absent
telemetry/zero traffic separately. Label-wise division without aggregation
can produce empty or incorrect results.

---

## 3. Logging — ELK/EFK & Centralized Tools

Flow: app → stdout/file → collector (Fluent Bit/Fluentd/Logstash) → processor/indexer (Elasticsearch / Loki / CloudWatch) → UI (Kibana/Grafana).

| Tool | Model | Notes |
| ------ | ------- | ------- |
| **ELK** (ES+Logstash+Kibana) | Full-text indexed logs | Powerful queries; heavy (JVM, storage) |
| **EFK** | Fluentd/Fluent Bit collector instead of Logstash | K8s standard (DaemonSet) |
| **Loki** | Indexes **labels only**, not content | Cheap, pairs with Grafana; PromQL-like LogQL |
| **Graylog** | Centralized log mgmt + alerting | MongoDB+ES underneath |
| **Datadog/New Relic** | SaaS all-in-one | Fast to start, expensive at scale |
| **Splunk** | Enterprise log analytics | Powerful, pricey |

### Structured logging (from source notes)

```json
{"timestamp":"2024-01-15T10:30:00Z","level":"ERROR","service":"payment",
 "trace_id":"abc-123","message":"Payment failed","user_id":"u-456",
 "error":"insufficient_funds","duration_ms":234}
```

Rules: JSON everywhere · `trace_id` for correlation · levels DEBUG<INFO<WARN<ERROR<FATAL · **never log PII/secrets** (passwords, card numbers, tokens — mask or drop).

---

## 4. Tracing — OpenTelemetry & Friends

```text
App (OTel SDK/agent) → spans → Collector (OTLP) → backend (Jaeger/Tempo/X-Ray)
                     ↘ context propagation: traceparent header across HTTP/messaging
```

| Concept | What it is | Interview note |
| --- | --- | --- |
| **Span** | One unit of work (name, start/end, attrs, status) | "DB query took 40ms of the 120ms request" |
| **Trace** | Tree of spans sharing a `trace_id` | Links services hop-by-hop |
| **Context propagation** | `traceparent`/`tracestate` headers (W3C) or B3 | No propagation = orphaned spans |
| **Sampling** | Head (decide at start, cheap) vs tail (decide after, keeps errors) | 100% head sampling at scale = storage meltdown |
| **Exemplars** | A metric observation associated with sampled trace context | Navigate to a representative trace, not necessarily the exact p99 request |
| **Collector** | Receive → process (batch/filter/sample) → export | Run as agent DaemonSet or central gateway |

Tracing helps multi-hop latency and dependency analysis, including slow
database work inside one service. Head sampling can miss rare failures;
tail sampling needs bounded buffers and consistent trace routing. Monitor
Collector queue depth, rejected spans, export failures and telemetry loss.

---

## 5. Alerting & Alert Fatigue (interview favorite)

### Good alert properties

**Actionable** (someone must do something) · **Urgent** (page = wake-up worthy) · **No duplicates** (group related symptoms) · **Has a runbook** (link to fix).

### Fighting alert fatigue (from source notes)

1. **Prioritize by severity** — critical pages a human; warnings go to a channel; info goes to a dashboard. Symptom alerts (5xx rate) over cause alerts (CPU high).
2. **Tune thresholds** — use `for:` duration and hysteresis so transient blips don't page.
3. **Aggregate** — collapse related incidents (one pod down in 50 replicas ≠ one alert per replica).
4. **Runbooks** — every page links an actionable playbook; cuts MTTR and tribal knowledge.
5. **Escalation policies** — PagerDuty rotations; non-critical waits for business hours.
6. **Periodic review** — audit alerts monthly; delete or demote ones that never caused action. If an alert fired 50× and was ignored 50×, it's noise.

**Sound bite**: *"Every alert that doesn't demand action teaches the team to ignore the ones that do."*

---

## 6. SRE Concepts — SLI / SLO / SLA / Error Budget

| Term | What | Example |
| ------ | ------ | --------- |
| **SLI** | Measured indicator | Latency = good eligible requests / eligible requests; availability = successful eligible requests / eligible requests |
| **SLO** | Internal target for the SLI | 99.9% monthly availability |
| **SLA** | Contract w/ consequences | 99.95% or service credits |

Availability math (monthly, 30d = 43,200 min): 99.9% → **43.2 min** budget · 99.95% → 21.6 min · 99.99% → **4.32 min**.

**Error budget:** `(1 - SLO) × eligible events` for event-based SLIs.
The minute equivalents above apply only to a time-based availability SLI.
For 10 million eligible requests at 99.9%, the budget is 10,000 bad
requests. Define release restrictions with owners and exceptions; unused
budget is not permission to ignore known data/security risks.

### Multi-Window, Multi-Burn-Rate Alerting (Google SRE Standard)

Why simple threshold alerts (`5xx > 0.1% for 5m`) fail: either they page on brief spikes that barely touch the 30-day budget, or they miss slow leaks that burn 100% of the budget over 3 days, or they stay firing for hours after recovery.

- **Burn rate** = how fast you consume the 30-day error budget relative to sustainable pace (`1×` = consumes 100% in 30 days; `14.4×` = consumes **2% of monthly budget in 1 hour**).
- **Multi-window rule**: require **both** a long window (e.g., `1h`) AND a short window (`5m`) to exceed the burn rate simultaneously — `1h` prevents false positives, `5m` ensures the alert resolves within minutes once the incident ends:

| Severity | Budget Consumed | Long Window | Short Window | Burn Rate Factor (for 99.9% SLO) | Action |
| --- | --- | --- | --- | --- | --- |
| **Page (Fast burn)** | 2% in 1 hour | `1h` | `5m` | **14.4×** (`error_rate > 1.44%`) | Wake on-call immediately |
| **Page (Medium burn)** | 5% in 6 hours | `6h` | `30m` | **6×** (`error_rate > 0.6%`) | Wake on-call |
| **Ticket (Slow burn)** | 10% in 3 days | `3d` | `6h` | **1×** (`error_rate > 0.1%`) | Create a tracked reliability ticket |

---

Burn rate is `observed bad-event ratio / (1 - SLO)`. The burn factors
depend on the budget window and chosen consumption fraction, not on the
SLO percentage; the corresponding error-ratio thresholds do depend on SLO.
For a 30-day window, `14.4 × 1 hour / 720 hours = 2%`.
Adapt windows for low traffic, seasonality and detection cost, and test
both alert firing and recovery. Native histograms use different query
shapes from classic `_bucket` histograms.

## 7. Troubleshooting Playbooks

### Spike in 5xx errors

1. Metrics — when did the rate move? Which endpoint/pod/version?
2. Deploys — correlate with the last release (rollback candidate).
3. Logs — stack traces, error fingerprints, affected endpoints.
4. Dependencies — DB errors/latency, cache misses, third-party API failures.
5. Saturation — CPU/memory/disk-full, connection-pool exhaustion.
6. Traffic — sudden spike or attack; check ingress/LB counts.

### Prometheus vs Datadog vs CloudWatch

| | Prometheus | Datadog | CloudWatch |
| --- | ----------- | --------- | ------------ |
| Model | Pull, self-hosted OSS | SaaS agent-based | AWS-native service |
| Cost | Storage/compute plus operations | Metered by product/usage | Metered ingestion, retention, queries and metrics; model actual volume |
| K8s fit | Native (ServiceMonitor, kube-state-metrics) | Good | Needs Container Insights |
| Query | PromQL | App queries | Metrics Insights |

---

## 8. Recall — Sound Bites

- "Metrics for dashboards, logs for root cause, traces for latency breakdown."
- "Alert on symptoms (user pain), investigate causes (system metrics)."
- "p99 is where users feel it; the average hides it."
- "Every page needs an action; otherwise it's a dashboard item."
- "Error budget = permission to ship fast, paid in reliability."
- "Telemetry must survive the failure it is supposed to explain."

## 9. Hard Gotchas and Failure Drills

| Failure | Distinguishing evidence | Prevention and validation |
| --- | --- | --- |
| Dashboards green, users slow | Edge/synthetic latency by cohort, dependency wait, sampling gaps | Instrument full journeys and external vantage points; compare against user impact |
| No page during outage | SLI measurement, rule evaluation, routing, receiver and escalation state | Test the entire delivery chain and independent heartbeat monitoring |
| Telemetry backend fails | Collector buffers, drops, export error rate and scrape freshness | Bound buffers, choose loss policy, avoid blocking application work |
| Cardinality explodes | Active series growth, label values, TSDB memory/churn | Budget bounded labels; put controlled-access detail in logs/traces |
| Autoscaling hides saturation | Queue wait, CPU throttling, pool usage, downstream limits | Measure headroom at every bottleneck, not just average CPU |

## 10. Quick Reference

| Quantity | Formula or precise distinction |
| --- | --- |
| Availability SLI | Good eligible events / all eligible events |
| Error budget | `(1 - SLO) × eligible events` |
| Burn rate | Bad-event ratio / allowed bad-event ratio |
| Budget spent in duration `t` | `burn rate × t / SLO window` |
| Mean latency | Aggregated histogram/summary sum rate divided by count rate |
| Fleet p99 | Aggregate compatible histograms; never average Pod p99s |
| Alert verification | Trigger, route, page, acknowledge and resolve under a controlled drill |
