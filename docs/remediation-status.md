# Audit remediation status

Validation date: 2026-11-29. Release **v0.3.0** is deployed to the
`brokerage-demo` EKS cluster and reports to **sandbox-komoken**.
All ten applications are Ready with the release's attested, digest-pinned images.

## Issue coverage

Issue numbers refer to `komoken-dd/datadog-data-streams-monitoring-demo`.

| Issue | Implementation | Evidence |
|---|---|---|
| #19 | Stop a failing Kafka listener without advancing past the failed record | Actual Kafka: repeated failing restarts retain the committed offset; a healthy restart replays the failed and following records |
| #20 | Durable, idempotent order intake, reservation inquiry/cancellation fencing, and accepted-order outbox | PostgreSQL failure-window tests; HTTP idempotency contract; complete order pipeline |
| #21 | Immutable matching outbox, retained completed-order identities and persisted W3C trace parents | PostgreSQL transaction/replay tests, exact persisted wire payloads and parent restoration after relay recreation |
| #22 | Cumulative fill/expiry progress preserves remaining reservations | BUY/SELL reordering and PostgreSQL accounting tests |
| #23 | Bounded redrive with checked-exception rollback and row locking | Transaction and actual PostgreSQL rollback tests; outage/recovery pipeline |
| #24 | Environment-scoped Terraform state, saved-plan validation, locking and consumption | Six isolated local-provider tests, including cross-environment rejection |
| #25 | Inventory/cash preflight, confirmed SELL proceeds and bounded switch-trade coordination | Scenario tests and authenticated ten-service pipeline |
| #26 | Distinguish DLT history, unresolved work, queued redrive and actual delivery | Dashboard, monitor, workflow and runbook definitions reviewed |
| #27 | All ten services expose probes; stopped Kafka listeners fail readiness; smoke test requires holdings receipts | Ten-service health/authentication and BUY/SELL pipeline checks |
| #28 | Writer-schema fingerprint framing with immutable legacy-v1 readers | Actual Avro bytes, evolution, malformed/unknown writer rejection |
| #29 | Required reusable validation before image release | Java, PostgreSQL/Kafka, dependency/image, secret, Helm, CDK and Terraform checks defined in CI |
| #30 | Durable 50,000-submission epoch cap and explicit whole-epoch planning | Concurrent PostgreSQL cap/idempotency tests; read-only planning guards |
| #31 | Reconcile tags and retention on actual managed/indirect CloudWatch log groups | CDK tests and actual AWS tag/7-day retention verification, including nine managed log groups |

## Security changes

- Patched and SHA-256-pinned Java 21.0.13.1 runtimes for both architectures;
  updated Spring and resolved runtime dependencies; patched Strimzi operator
  and broker images without changing the Kafka protocol version.
- Independent operator/service credentials, incoming credential verifiers,
  restricted service API scopes, authenticated metrics and controls.
- Separate runtime and migration database roles for seven services; no shared
  administrator credential in application containers; migration history and
  epoch-budget privileges restricted.
- Default-deny network policies, restricted Strimzi listener peers, a policy
  enforcing CNI, and executable allowed/denied connectivity checks.
- Secret generation and transport through stdin or child-process environments,
  plus a mounted private-runner HTTP credential file.

See [security defaults and migration](security-and-migration.md) for the trust
boundary and coordinated upgrade procedure. See [dependency security](dependency-security.md)
for image construction, scanning and exception policy.

## Validation and remaining work

- Clean Maven verification: **261 tests, zero failures/errors/skips**, including
  actual PostgreSQL and Kafka integration tests.
- Python regression suite with disposable PostgreSQL: **46 tests passed**.
- All ten packaged applications passed an isolated real Kafka/PostgreSQL
  pipeline using schema-scoped runtime credentials. This covered BUY/SELL,
  idempotent inquiry/replay, holdings receipts, authentication rejection,
  notification failure, retry, DLT, recovery, redrive and redrive no-op.
- CDK build/tests and Terraform validation/mock-provider tests passed locally.
- A disposable Cilium-backed kind cluster passed actual allowed-source
  PostgreSQL/Kafka access and unrelated-namespace denial, with DNS checked
  independently. Node-local TCP 8126 and UDP 8125 telemetry paths also passed.
  The deployed EKS VPC CNI passed the same allowed-source and unrelated-namespace
  PostgreSQL/Kafka isolation check with DNS independently verified.
- Gitleaks found no secrets in publishable source files.
- The 102-component resolved runtime SBOM had no OSV advisory matches at scan
  time. The representative ARM64 runtime had no **fixable** HIGH/CRITICAL OS
  findings. Six vendor-unfixed HIGH findings remain visible in the scan;
  this does not establish exploitability or absence of other vulnerabilities.
- Actual patched application JVM/startup was verified on ARM64. AMD64 runtime
  construction/execution is gated in CI; it was not executed locally. Strimzi
  operator/broker JVMs were checked on both architectures.
- The exact checksum-verified Datadog Java agent 1.69.1 started with Boot 4.1.3
  and served authenticated Spring MVC/Jackson requests without linkage errors.
  Its agent destination was a closed loopback port; this did not validate
  Datadog ingestion, DSM pathways or automatic schema tracking.

The hosted release workflow passed and published both ARM64 and AMD64 images:
https://github.com/komoken-dd/datadog-data-streams-monitoring-demo/actions/runs/45776656836

## EKS deployment verification

- CloudFormation update completed; the ARM64 worker and managed VPC CNI are Ready.
- The explicitly approved whole-epoch replacement recreated Kafka and PostgreSQL
  together. Both new 50 GiB gp3 volumes are encrypted and carry the required
  creator/team tags; the two old volumes were deleted.
- Required tags were read back from new AWS resources, including worker root EBS,
  network interfaces, launch templates, instance profile and managed log groups.
- All ten applications run Java 21.0.13.1 and Datadog tracer 1.69.1 with the OTel
  bridge enabled. Readiness/liveness passed; missing/invalid API tokens returned
  401 and the operator credential returned 200. Tracer injection was verified
  through successful init containers, the active injector and startup records.
- All seven runtime database identities rejected an invalid password and passed
  valid TCP password authentication. Runtime roles have no elevated flags,
  schema creation, cross-service access or migration-history access; the durable
  50,000-submission epoch budget is read-only to the runtime identity.
- An authenticated order reached FILLED with buying power, holdings, trade report
  and notification reflected for every execution, both before and after tracer
  rollouts.
- From the Agent pod, all five control-service HTTP endpoints rejected requests
  without credentials and accepted the mounted runner credential. This verifies
  the credential and network route, not execution through a Workflow Connection.
- The Datadog API confirmed the selected organization is sandbox-komoken. Fresh
  post-deployment v0.3.0 order/execution metrics, unresolved-DLT gauge and APM
  request counts arrived. DSM lag and inbound latency arrived for all four
  execution consumers; observed lag was zero. DSM attribution uses fresh topic
  and consumer/service scopes, without assuming a version tag exists on DSM.
- The isolated brokerage Terraform plan has zero changes. The three gauges
  report a 10-second DogStatsD interval, now explicit in their metadata.

The five authenticated Private HTTP Connections are configured on the selected
Agent-based Private Action Runner. All seven workflows are published. Baseline,
opening-rush, buying-power delay and stop workflows were executed through the
runner successfully. The v0.3.0 multi-hop rehearsal preserved data during
recovery and reached zero execution-topic lag for all five consumer groups.
The operations-first dashboard and additional business-state metrics are
tracked in the [dashboard guide](dashboard-guide.ja.md).
