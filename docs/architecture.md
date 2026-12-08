# Architecture

For business terminology and a Japanese explanation of the service roles, see
the [business and service guide](business-guide.ja.md).

## Purpose and boundaries

This project is a Kafka demo designed to make Datadog Data Streams
Monitoring, APM, logs, and business metrics easy to study together. It models
the order and buying-power (買付余力) flow of a retail online brokerage
(ネット証券) trading Japanese cash equities, so the events and failure modes
are recognizable to people who build such systems. It is not a trading
platform, an order management system, or a reference for exchange
connectivity.

All instruments, accounts, prices, quantities, orders, executions, and
notifications are generated and fictional:

- Five fictional instruments, `D101` to `D105`. `D105` (Demo Semiconductor,
  base price 12,500 yen) is the target of the sell-off scenario.
- 500 fictional accounts, `A00001` to `A00500`. The first 450 are regular
  accounts with cash and holdings. The last 50 (`A00451` to `A00500`) are
  cash-poor switch traders: they start with no cash, so they can buy only
  after the proceeds of a sale have been reflected in their buying power.
  `A00500` is reserved for the representative CLI journey and excluded from
  random switch-trade generation; it uses the same ledger and existing APIs.

There is no real market data, customer, exchange connection, or payment rail.

## System and observability flow

```mermaid
flowchart TB
    subgraph K8S["Kubernetes cluster"]
        direction TB

        subgraph FLOW["Application and event flow"]
            direction TB

            SIM["order-flow-simulator"]
            ORDER["order-service"]
            BP["buying-power-service"]
            EXCH["exchange-gateway-simulator"]
            HOLD["holdings-service"]
            TRADE["trade-report-service"]
            NOTIFY["notification-service"]
            PUSH["push-gateway-simulator"]
            STATE["order-state-service"]
            EXC["exception-management-service"]

            subgraph KAFKA["Kafka cluster (all records keyed by account_id)"]
                direction TB

                ACCEPTED[("brokerage.orders.accepted.v1")]
                EXECUTIONS[("brokerage.executions.v1")]
                EXPIRED[("brokerage.orders.expired.v1")]
                BPUPDATED[("brokerage.buying-power.updated.v1")]
                REPORTS[("brokerage.trade-reports.issued.v1")]
                DELIVERED[("brokerage.notifications.delivered.v1")]
                RETRY5[("brokerage.notifications.retry.5s.v1")]
                RETRY30[("brokerage.notifications.retry.30s.v1")]
                DLT[("brokerage.notifications.dlt.v1")]
            end

            POSTGRES[("PostgreSQL")]

            SIM -->|"Submit customer orders over HTTP"| ORDER
            SIM -->|"Poll quotes over HTTP"| EXCH
            ORDER -->|"Reserve buying power or sellable quantity over HTTP"| BP
            ORDER -->|"Publish accepted orders"| ACCEPTED
            ACCEPTED -->|"Book working orders"| EXCH

            EXCH -->|"Publish executions from the matching scheduler"| EXECUTIONS
            EXCH -->|"Publish expiries"| EXPIRED

            EXECUTIONS -->|"Reflect fills in buying power"| BP
            EXECUTIONS -->|"Update holdings"| HOLD
            EXECUTIONS -->|"Issue trade reports"| TRADE
            EXECUTIONS -->|"Notify customers"| NOTIFY
            EXPIRED -->|"Release reservations"| BP
            EXPIRED -->|"Notify customers"| NOTIFY

            BP -->|"Publish buying-power updates"| BPUPDATED
            TRADE -->|"Publish trade reports"| REPORTS
            NOTIFY -->|"Send push notifications over HTTP"| PUSH
            NOTIFY -->|"Publish delivered notifications"| DELIVERED

            NOTIFY -->|"Publish first retry"| RETRY5
            RETRY5 -->|"Consume first retry"| NOTIFY
            NOTIFY -->|"Publish second retry"| RETRY30
            RETRY30 -->|"Consume second retry"| NOTIFY
            NOTIFY -->|"Publish undeliverable notifications"| DLT
            DLT -->|"Persist undelivered notifications"| EXC
            EXC -->|"Redrive after provider recovery"| RETRY5

            KAFKA -.->|"Consume all nine topics"| STATE

            ORDER -->|"Store submissions and accepted-order outbox"| POSTGRES
            BP -->|"Store cash, reservations, sellable shares"| POSTGRES
            EXCH -->|"Store working orders"| POSTGRES
            HOLD -->|"Store holdings"| POSTGRES
            TRADE -->|"Store trade reports"| POSTGRES
            STATE -->|"Store order-inquiry projection"| POSTGRES
            EXC -->|"Store notification dead letters"| POSTGRES
        end

        INSTRUMENTATION["Datadog Java Tracer<br/>Micrometer"]
        AGENT["Datadog Agent"]
        KUBERNETES["Kubernetes API / kubelet"]

        AGENT -.->|"Inject the Java tracer"| INSTRUMENTATION
        INSTRUMENTATION -->|"Send traces and DSM stats over TCP 8126<br/>Send custom metrics over UDP 8125"| AGENT
        FLOW -.->|"Collect container stdout and stderr logs"| AGENT
        KUBERNETES -->|"Collect Kubernetes telemetry"| AGENT
    end

    INTAKE["Datadog intake endpoints<br/>DD_SITE / HTTPS 443"]
    DATADOG["Datadog"]

    AGENT -->|"Export telemetry over HTTPS"| INTAKE
    INTAKE -->|"Ingest telemetry"| DATADOG

    classDef service fill:#eee8ff,stroke:#632ca6,stroke-width:2px,color:#24113d
    classDef topic fill:#fff4d6,stroke:#b7791f,color:#3d2b00
    classDef platform fill:#e8f1fb,stroke:#2563a6,color:#102a43
    classDef instrumentation fill:#e8f5e9,stroke:#2e7d32,stroke-width:2px,color:#123d16
    classDef datadog fill:#f3e8ff,stroke:#7e22ce,stroke-width:2px,color:#3b0764

    class SIM,ORDER,BP,EXCH,HOLD,TRADE,NOTIFY,PUSH,STATE,EXC service
    class ACCEPTED,EXECUTIONS,EXPIRED,BPUPDATED,REPORTS,DELIVERED,RETRY5,RETRY30,DLT topic
    class POSTGRES,KUBERNETES platform
    class INSTRUMENTATION,AGENT instrumentation
    class INTAKE,DATADOG datadog
```

The nine cylinder-shaped nodes are topics in one Kafka cluster. Solid arrows
show application data or telemetry movement. Dashed arrows show injection or
collection rather than a business event flow.

Executions and expiries are produced by the exchange simulator's matching
scheduler, not inside the consumer that books the order. A real exchange is an
external system whose execution reports arrive independently of the customer's
order request, so DSM pathways and APM traces for the execution fan-out start
at `exchange-gateway-simulator`. Correlation across that boundary uses
`order_id` and `account_id`, which every event carries and which appear in
logs and span attributes.

### Application components

| Component | Role |
|---|---|
| `order-flow-simulator` | Simulates customer app traffic: baseline orders, the opening rush, the `D105` sell-off, and switch trades (sell, then buy with the proceeds). Polls quotes from the exchange simulator so limit prices stay inside the daily price limit. |
| `order-service` | Customer order API (`POST /orders`). Validates symbol, 100-share trading unit, tick size, and daily price limit; synchronously reserves buying power or sellable quantity; publishes accepted orders. Rejections are returned to the caller and never reach Kafka. |
| `buying-power-service` | Owns cash, reservations, and sellable quantity per account. Serves the synchronous reservation API, applies executions and expiries from Kafka, and publishes buying-power updates. Hosts the reflection-delay control. |
| `exchange-gateway-simulator` | Stands in for the exchange. Keeps the working-order book, matches on a 250 ms scheduler with partial fills, runs the opening auction (板寄せ) and the news-driven sell-off down to limit-down (ストップ安), and expires unfilled orders. |
| `holdings-service` | Holdings projection: shares and average cost per account and symbol. |
| `trade-report-service` | Trade reports (取引報告書) with trade date and settlement date (T+2 JPX business days) and zero commission. |
| `notification-service` | Execution and expiry notifications to customers through the push gateway, with a 5-second retry topic, a 30-second retry topic, and a dead-letter topic (DLT). |
| `push-gateway-simulator` | Stub for an external push provider. Deduplicates by `notification_id` and has an outage control that returns HTTP 503. |
| `order-state-service` | Order-inquiry projection (accepted, partially filled, filled, expired) with the reflection status of every execution: buying power, trade report, and notification. Exposes the current-state gauges used by the dashboard. |
| `exception-management-service` | Persists undelivered notifications from the DLT and redrives all unresolved ones on request after the push provider recovers. |

## Synchronous and asynchronous boundary

The most important design decision is where Kafka sits.

| Path | Style | Reason |
|---|---|---|
| Customer order → buying-power or sellable-quantity check and reservation | Synchronous HTTP, before the order is accepted | A real order management system checks buying power in line. The customer learns immediately whether the order was accepted or rejected, and an accepted order already holds its reservation. |
| Exchange execution reports → buying power, holdings, trade reports, notifications, order inquiry | Kafka | Fan-out of execution data is where online brokers use asynchronous messaging, and where consumer lag reaches customers: sale proceeds that are not yet reflected, stale order inquiry, late notifications. |
| Retry topics, DLT, and redrive | Customer notifications only | A notification is idempotent by `notification_id`. Recovery never creates a replacement financial order. Outbox transport retries preserve the original accepted event ID, payload, and acceptance time. |

`POST /orders` requires an `Idempotency-Key` header for one logical order.
`order-service` first persists the submission, its stable order/event IDs, and
a 30-second reservation deadline in its own PostgreSQL schema. It then calls
`POST /internal/buying-power/reservations` synchronously.

- `200 RESERVED`: acceptance and the exact serialized accepted-order event are
  committed atomically to the order-service database. The customer receives
  `202 ACCEPTED`; an outbox relay publishes the committed event to Kafka.
- `422 REJECTED`: the rejection is stored and returned. Nothing is published.
- An uncertain reservation response returns `503 RESERVATION_OUTCOME_PENDING`
  with the original `orderId`, `eventId`, and `statusUrl`. Query
  `GET /orders/{orderId}`; do not create a replacement order. Repeating the
  original request with the same key returns the original result; changing
  its terms under that key returns `409 IDEMPOTENCY_KEY_CONFLICT`.
- Recovery looks up the original reservation; it does not create a new trade.
  Before acceptance, a submission that passes its reservation deadline is
  cancelled using an idempotent cancellation tombstone in buying-power-service.
  The tombstone and reservation share a per-order database fence, preventing
  a late HTTP reservation from committing after cancellation. An unconfirmed
  cancellation remains durable and is retried after restart.
- Kafka acknowledgment uncertainty never releases an accepted order's hold.
  The relay retries only the exact committed event bytes and stable identity.

Input errors return `400 INVALID_ORDER`. Definitive financial rejections use a
bounded `reason` metric tag and an `ORDER_REJECTED` log. Pending submissions
and unpublished acceptances have count and oldest-age gauges under
`demo.brokerage.order_submissions.*`.

Each finite demo epoch admits at most 50,000 valid logical submissions,
including rejected financial requests. A transactional PostgreSQL trigger
counts actual inserts, so duplicate-key inquiries and concurrent retries do
not consume additional budget. Once exhausted, new requests return
`429 DEMO_EPOCH_LIMIT_REACHED` before any remote reservation. Existing requests
remain queryable. Use the documented offline epoch reset; never prune event
identities independently of Kafka replay state. Epoch usage and limit are
reported under `demo.brokerage.demo_epoch.*`.

## Kafka topics and partitioning

| Topic | Producer | Consumer groups |
|---|---|---|
| `brokerage.orders.accepted.v1` | `order-service` | `exchange-gateway-simulator-v1`, `order-state-service-v1` |
| `brokerage.executions.v1` | `exchange-gateway-simulator` | `buying-power-service-v1`, `holdings-service-v1`, `trade-report-service-v1`, `notification-service-v1`, `order-state-service-v1` |
| `brokerage.orders.expired.v1` | `exchange-gateway-simulator` | `buying-power-service-v1`, `notification-service-v1`, `order-state-service-v1` |
| `brokerage.buying-power.updated.v1` | `buying-power-service` | `order-state-service-v1` |
| `brokerage.trade-reports.issued.v1` | `trade-report-service` | `order-state-service-v1` |
| `brokerage.notifications.delivered.v1` | `notification-service` | `order-state-service-v1` |
| `brokerage.notifications.retry.5s.v1` | `notification-service`, `exception-management-service` (redrive) | `notification-service-retry-5s-v1`, `order-state-service-v1` |
| `brokerage.notifications.retry.30s.v1` | `notification-service` | `notification-service-retry-30s-v1`, `order-state-service-v1` |
| `brokerage.notifications.dlt.v1` | `notification-service` | `exception-management-service-v1`, `order-state-service-v1` |

Every record on every topic is keyed by `account_id`.

- Buying power is per account. Account keys preserve order within each topic
  partition. They do not order independent execution and expiry topics or
  synchronous HTTP requests. Buying-power reflection therefore tracks locally
  applied fill quantity and expired quantity separately and keeps the hold for
  any already-executed but not yet reflected fills.
- Keying by symbol would put every `D105` event on one partition during the
  sell-off and create a hot partition exactly when the system is under the
  most load. Account keys spread the same burst across partitions.
- Keying by order would lose per-account ordering between different orders of
  the same account, such as a switch trade's sell and the buy that depends on
  its proceeds.

## Order lifecycle and buying-power rules

- `ACCEPTED`: the order holds its reservation and is booked as a working order.
- `PARTIALLY_FILLED`: one or more fills have occurred. Each execution report
  carries `executedQuantity` for this fill and `cumulativeQuantity` and
  `leavesQuantity` after it. `executionSequence` starts at 1.
- `FILLED`: the last fill completes the order.
- `EXPIRED`: the remaining quantity expired. Reasons are `LIMIT_DOWN_UNFILLED`
  (sell orders left at the end of the sell-off) and `SESSION_CLOSE` (safety
  expiry of any order still working after 10 minutes).

Buying power is `cash - reserved`.

- A BUY reserves `price × quantity`, where the price is the limit price, or the
  daily upper limit for a market order.
- On each BUY fill, `buying-power-service` advances the cumulative settled
  proportion of the reservation (rounded down, with an exact terminal remainder),
  debits the executed amount, and adds the shares to sellable quantity so they
  can be resold the same day.
- A SELL reserves sellable shares. A SELL fill removes the shares and credits
  the executed amount to cash immediately, so sale proceeds can be reused the
  same day.
- An expiry releases only the expired portion. Any executed quantity not yet
  reflected locally remains reserved until its execution events are applied.

`order-state-service` records, for every execution, when buying power was
reflected, when the trade report was issued, and when the customer
notification was delivered. `GET /internal/orders/{orderId}` returns that
view, and the smoke test uses it to confirm end-to-end reflection.

## Telemetry paths

- The Datadog Admission Controller injects the pinned Java tracer into the
  Java application workloads. The tracer automatically instruments HTTP and
  Kafka.
- DSM is enabled for every service, including `order-state-service`, so
  execution → buying-power update → projection can be observed as a multi-hop
  pathway. `BROKERAGE_DEMO_DSM_FULL_TOPOLOGY=false` omits the projection if needed.
- `order-state-service` consumes `brokerage.buying-power.updated.v1`,
  `brokerage.trade-reports.issued.v1`, and `brokerage.notifications.delivered.v1`.
  DSM measures arrival at its consumer checkpoint, not database commit.
- APM traces follow the synchronous path from `order-flow-simulator` through
  `order-service` and `buying-power-service`. Outboxes persist the append-time
  W3C trace parent and restore it on `outbox.publish`, including after restart.
  Rows created without an active parent (including scheduled reconciliation)
  start a fresh trace; business IDs correlate those boundaries. Executions
  originate independently at the exchange simulator's matching scheduler.
- The Java tracer sends APM traces and DSM stats to the node-local Agent on TCP
  port 8126. Micrometer sends custom metrics through DogStatsD on UDP port 8125.
- Applications write structured logs to standard output. The node Agent tails
  the container log files and correlates them with injected trace and span IDs.
- The Agent sends telemetry over HTTPS port 443 to the intake endpoints selected
  by `DD_SITE`.

## Event contracts

- Avro schemas live in `apps/schemas/src/main/avro`. Maven generates
  SpecificRecord classes during the build.
- Every event carries `eventId`, `eventType`, `eventVersion`, `occurredAt`,
  `accountId`, `orderId`, `symbol`, `side`, and `demoScenarioId`.
- Prices are decimals with one fractional digit, yen amounts are decimals with
  no fractional digits, and quantities are share counts.
- Event timestamps are UTC instants. Trade dates are derived in `Asia/Tokyo`.
- Unique business identifiers appear in logs and spans, not metric tags.

New messages use Avro single-object encoding: the standard `C3 01` marker,
little-endian CRC-64-AVRO writer-schema fingerprint, then the binary datum.
Consumers resolve the writer from immutable schemas bundled in
`apps/schemas/src/main/resources/avro/writer-schemas.txt` and use their current
generated schema as the reader. Unframed messages retained from the original
demo are decoded only with the frozen `avro/v1` writer, never by guessing the
writer layout from the current reader. Unknown fingerprints and malformed or
trailing bytes fail visibly under the listener's failure policy.

Before publishing an evolved writer, preserve its immutable schema in the
catalog and roll out readers that recognize its fingerprint. Do not change
decimal/logical-type semantics while retaining the same canonical fingerprint.
The first framing upgrade requires stopping and draining application traffic,
including retry and outbox work, upgrading all readers, then resuming traffic.
Earlier binaries cannot decode framed records, so a rollback must retain a
reader supporting this envelope. These migration requirements are independent
of a schema-level backward-compatibility check; wire-format regression tests
exercise retained raw v1, framed v1, and an evolved writer's actual bytes.

## Delivery and idempotency

The demo uses at-least-once Kafka delivery.

- Consumers that publish derived events synchronously wait for send completion
  before their listener returns. Outbox relays instead wait for broker acknowledgment
  after the source business transaction has already committed.
- Derived event IDs are deterministic from the input event ID and output type.
  A redelivered input therefore produces the same downstream event ID, and the
  same `notification_id` for the same execution or expiry.
- Consumers that persist side effects claim the input `event_id` in their
  schema's `processed_events` table inside the same database transaction, so a
  redelivered execution is not applied to buying power or holdings twice.
- The push gateway deduplicates by `notification_id`, so a notification that
  the provider already accepted is not shown to the customer twice, even when
  it is retried or redriven.
- Redrive creates a new event ID while preserving the original `order_id` and
  `notification_id`, and marks the record with the `brokerage-redriven` header.

Order acceptance and exchange matching use transactional outboxes. The matching
transaction fences overlapping schedulers, advances the book, and stores exact
serialized output bytes before any Kafka publication. A broker timeout or a
database failure after acknowledgment can duplicate the same stored event;
it cannot cause a different fill to be recomputed under that event ID. Relays
serialize publication, bound their batches, and preserve committed bytes across
application upgrades. Completed exchange order IDs retain compact deduplication
tombstones after detailed book rows are purged.

Outboxes also store bounded W3C `traceparent`/`tracestate` metadata separately
from the exact payload bytes. A relay uses that original parent rather than an
unrelated scheduler span; duplicate appends and publication retries cannot
replace it. Baggage and arbitrary HTTP headers are not persisted. Existing rows
without metadata start fresh traces. This preserves the append-time APM parent,
not Datadog's separate DSM pathway context; no end-to-end DSM continuity across
an outbox is asserted. Broker acknowledgments and PostgreSQL fault tests do not
prove telemetry delivery to Datadog.

Other derived-event producers still combine a local database transaction with
a synchronous Kafka send. Their database and broker commits are not a single
atomic transaction, so this demo is not a universal exactly-once processing
reference. Test and extend those boundaries before applying the pattern to
production systems.

Unexpected listener/deserialization failures use an explicit container-stopping
error handler. The affected container stops rather than logging and skipping
its failed business record. Investigate and recover it; restarting replays the
unprocessed record. Notification provider failures still follow their explicit
retry/DLT policy.

## Notification retry, DLT, and redrive

When the push gateway fails, `notification-service` routes the notification:

```text
brokerage.executions.v1 or brokerage.orders.expired.v1
  -> brokerage.notifications.retry.5s.v1
  -> brokerage.notifications.retry.30s.v1
  -> brokerage.notifications.dlt.v1
```

The retry listeners hold each record until its topic delay has elapsed since
the record was written. This blocking wait makes the 5-second and 30-second
hops visible on the demo timeline. It occupies consumer threads and is not a
production retry-scheduling pattern.

`exception-management-service` persists each DLT record. Redrive republishes a
bounded batch to the 5-second retry topic with its retry count reset to 0, and
marks rows resolved only after Kafka acknowledges the write. Defaults are 100
rows and a five-second Kafka send budget (`demo.notification-redrive.batch-size`
and `demo.notification-redrive.max-duration`). The response reports
`redrivenCount` and `remainingCount`; repeat while work remains. Concurrent
requests select separate batches with `FOR UPDATE SKIP LOCKED`; each database
transaction also has a 15-second timeout. Checked send
failures, acknowledgment timeouts, and interruption roll back that batch's DB
changes. Kafka writes already acknowledged cannot be undone by this rollback;
retries preserve `notification_id` for the simulated provider's dedupe window.
Calling it with no available rows is a successful no-op. A resolved DLT row
means queued for retry, not confirmed delivered to the customer.

Orders, executions, and buying-power updates have no retry topic or DLT. A
failure on those paths is visible as consumer lag and errors in DSM and APM,
not as an automatic re-send.

## Runtime boundaries

| Layer | Responsibility |
|---|---|
| AWS CDK | Optional VPC, EKS, managed nodes, EBS CSI, and IAM access |
| Helm | Strimzi Kafka, PostgreSQL, Datadog Agent resource, and applications |
| Terraform | Datadog dashboard, monitors, metric configuration, APM retention filter, and Workflow Automation |
| kind | Local Kafka/PostgreSQL integration with Datadog export |

EKS and kind each use one KRaft broker/controller node, replication factor 1,
and minimum ISR 1. EKS topics have six partitions; kind uses three partitions
for local feedback. The `buying-power-service` and `notification-service`
listeners use consumer concurrency 3, so partition-level lag can differ
between targets.

## Market realism and deliberate simplifications

What follows the real Japanese market:

- Daily price limits (制限値幅) follow the TSE table of limit widths by base
  price. For `D105` at 12,500 yen the width is 3,000 yen, so the limit-down
  price is 9,500 yen.
- Limit prices must be on the standard TSE tick size (呼値の単位) for the
  price band.
- Orders are in the 100-share trading unit (単元株).
- A market BUY is reserved at the daily upper limit price, as online brokers do
  for market orders.
- Sale proceeds are reflected in buying power on the fill and can be reused the
  same day.
- Commission is zero, matching the domestic cash-equity pricing of major
  online brokers. `trade-report-service` reads it from `COMMISSION_JPY`
  (default `0`).
- Settlement is T+2 JPX business days. The cycle is `SETTLEMENT_CYCLE_DAYS`
  (default `2`, Helm value `tradeReport.settlementCycleDays`). The holiday list
  is `DEMO_MARKET_HOLIDAYS` (comma-separated ISO dates, Helm value
  `tradeReport.holidays`); when unset, a built-in
  calendar covers weekends, the Dec 31 to Jan 3 market holidays, and Japanese
  national holidays for 2026 and 2027.
- The opening auction (板寄せ) matches all pre-open orders at one price, and
  orders fill partially as well as fully.

What is deliberately simplified:

- Everything is fictional: instruments `D101` to `D105`, accounts, prices, and
  quantities.
- The demo trades continuously, regardless of the real TSE sessions
  (9:00–11:30 and 12:30–15:30 JST). There is no lunch break and no closing
  auction; the opening auction runs only when the opening-rush scenario
  triggers it. Session hours are not modeled at all, while holidays and the
  settlement cycle are configuration rather than code.
- An execution on a non-business day is booked to the next business day.
- Orders still working after 10 minutes expire with `SESSION_CLOSE` as a
  stand-in for the end of the trading day.
- At limit-down, sell orders do not fill until the sell-off window ends, and
  the remainder then expires with `LIMIT_DOWN_UNFILLED`. There is no
  proportional allocation (比例配分) at the close.
- There is no margin trading, no smart order routing (SOR), no FIX
  connectivity, and no order amendment or cancellation by customers.
- Retry delays use dedicated consumers and blocking waits for visible demo
  timing, not high-volume retry scheduling.
- One PostgreSQL instance is shared across service-owned schemas.
- There is no Schema Registry; Avro compatibility is checked in the build.
- The traffic seed reproduces the generated order sequence by emission count,
  not wall-clock scheduling or action timing.
- Local Terraform state is supported by default. Multiple operators should use
  encrypted, access-controlled remote state with locking.

## Datadog instrumentation

- Unified tags `env`, `service`, and `version` are applied to workloads,
  traces, logs, and custom metrics.
- The Datadog Admission Controller injects the pinned Java tracer.
- DSM is enabled on the primary business flow and the complete
  notification retry/DLT/redrive path. The state projection alone is disabled
  by default.
- Structured logs carry account, order, event, symbol, scenario, and retry
  context.
- Current-state gauges expose working orders, unreflected executions, and
  unresolved dead letters; distributions expose reflection delay, delivery
  delay, order-to-first-execution time, and fictional executed amounts in yen.
- Private Action Runner calls ClusterIP-only control services. The chart creates
  no Ingress or public LoadBalancer for demo-control endpoints.

See [Reading the demo in Datadog](datadog-learning-guide.md) for the
instrumentation matrix, DSM metric tags, default/full topology comparison, and
retry-header propagation behavior. See
[Agent-based Private Action Runner setup](private-action-runner.md) for why the
DatadogAgent resource configures both node and Cluster Agent runners.

## Security boundaries

- Datadog and PostgreSQL credentials are read from Kubernetes Secrets.
- Secret values are not accepted through Helm values or Terraform variables.
- The deployment script can construct Secrets from its process environment or
  verify Secrets provisioned by an external secret manager.
- The EKS public API endpoint requires an explicit administrator CIDR.
- The EKS administrator IAM role is supplied at deployment time.
- Application containers run as non-root, use the runtime-default seccomp profile,
  disallow privilege escalation, and drop Linux capabilities. PostgreSQL uses the
  vendor entrypoint for volume initialization before its server drops privileges.
- API access uses separate operator/service credentials, with incoming SHA-256
  verifiers rather than plaintext operator tokens in application containers.
- Runtime database roles are isolated per schema; separate init-container identities
  run migrations. Namespace default-deny policies require an enforcing CNI.

See [security defaults and migration](security-and-migration.md) for credentials,
network enforcement checks, database ownership, and coordinated upgrades.
