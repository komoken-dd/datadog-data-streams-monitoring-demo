# Demo scenarios and presentation steps

The primary story is **寄付き・相場急変時の処理滞留**. The audience sees
**注文・約定モニタリング**, an operational dashboard for the brokerage's on-call
engineer. The presenter uses the separate **注文フローデモ · 操作・準備** dashboard.
See the [Japanese dashboard guide](dashboard-guide.ja.md) for each section's
question, decision, and measurement boundary, and the
[business guide](business-guide.ja.md) for terminology and service roles.

## Prepare

1. Confirm all ten applications, Kafka, PostgreSQL and Datadog are Ready.
2. In the presenter dashboard, check the remaining order budget. The epoch
   admits up to 50,000 unique submissions. Rotate the complete Kafka/DB epoch
   before the session if necessary; follow the [runbook](demo-runbook.md#resetting-a-demo-epoch).
3. Run **通常運転に戻す**. This restores the exchange, buying-power processing
   and push provider and starts normal order generation. It preserves history.
4. Open the customer dashboard with the intended `env` and a recent 15-minute
   window. The current-state cards explicitly use the latest one-minute window;
   charts and logs follow the selected time range.
5. Wait for fresh business snapshots, low pending counts and low pathway latency.
   Missing data is not zero. Do not present a stopped or uninstrumented pipeline
   as healthy simply because it has no errors.

## Main demonstration: about eight minutes

| Step | Operator action | Customer dashboard | Explanation |
|---|---|---|---|
| Normal state | 通常運転に戻す | Section 1: fresh snapshot, no sustained overdue work. Section 2: incoming flow and consumer progress | The question is whether confirmed executions reach downstream business processing promptly |
| Build backlog | 買付余力の反映遅延, then 寄付き集中 · 60秒 | Section 2: intake during pre-open, then a burst of executions | Pre-open unfilled orders are expected auction waiting, distinct from post-execution processing backlog |
| Identify impact | After the auction, wait for metrics | Section 1: overdue buying-power reflections and oldest pending age. Section 2: compare recipients | Identify the affected business function before selecting a technical service |
| Locate delay | No additional fault injection | Section 3: full pathway, its segments, APM handler time, final topic lag | The final queue can have zero lag while the information arriving there is already delayed upstream |
| Investigate | Open a graph's trace/log link or DSM | Section 3 and order history in section 5 | Carry the affected time range and target service into detailed investigation |
| Recover | 通常運転に戻す | Section 4: pending counts and oldest ages drain; newly received messages have low pathway latency | Prove recovery by processing the remaining work, preserving the data |
| Finish | 注文フロー停止 | Remaining accepted orders continue to complete | Conserve the admission budget between demonstrations |

The opening auction occurs after 60 seconds of pre-open intake. The buying-power
slowdown remains enabled until recovery even after intake returns to baseline.
Collecting screenshots is additional to the presentation time.

### What DSM adds in this demonstration

```text
exchange-gateway-simulator → brokerage.executions.v1 → buying-power-service
  → brokerage.buying-power.updated.v1 → order-state-service
```

The full-path query filters on `visited_queues:brokerage.buying-power.updated.v1`
to distinguish this route from executions sent directly to order inquiry.
Compare elapsed time across the route with the delivery edges, internal service
processing and queue-specific progress. Kafka Consumer Integration can expose
lag; APM can expose the deliberately injected slow handler. The demonstration
shows how these observations relate along a multi-hop business pathway.

The injected delay is 2.5 seconds per execution or expiry. Do not claim the APM
handler latency stays normal in this combined scenario. Individual p95 values
cannot be added to compute full-path p95. The DSM endpoint is the projection's
consume checkpoint, not its database commit.

The business-state cards count executions for which the projection has not yet
received an outcome. Buying-power reflection, report issuance and notification
provider acceptance are distinct outcomes; notifications do not imply customer
viewing. The five-second criterion is a demonstration value, not a financial
industry standard or customer contractual SLO. Holdings completion is checked
by smoke receipts; its consumer progress is shown in section 2.

### Screenshot sequence for sales material

Capture the same execution session and preserve the affected time range when
comparing charts:

1. Normal: business-state cards, snapshot freshness and incoming flow.
2. Impact: overdue work and its oldest age, alongside recipient progress.
3. Attribution: full pathway, delivery segments, handler time and final lag.
4. Detailed investigation: responsible service's trace or logs.
5. Recovery: pending work drains and new pathway samples return to low latency.

The history list includes resolved work. It is not a live list of all pending
executions. Order/account filters apply to that history, not aggregate metrics.

## Other scenarios

The presenter dashboard retains all seven controls and supplementary charts.
The CLI equivalents use the same authenticated ClusterIP endpoints:

```bash
scripts/demo-control <kind|eks> <baseline|stop|opening-rush|sell-off|buying-power-delay|push-outage|redrive>
```

| Control | Behavior | Recovery |
|---|---|---|
| 通常運転に戻す / `baseline` | Restores providers and starts baseline intake | Preserves history and the used budget |
| 注文フロー停止 / `stop` | Stops new generation; accepted work continues | `baseline` resumes generation |
| 寄付き集中 · 60秒 / `opening-rush` | 25 orders/s during a 60-second pre-open, followed by auction matching | Intake returns to baseline automatically |
| 買付余力の反映遅延 / `buying-power-delay` | Adds 2.5 seconds to each execution/expiry consumed by buying power | `baseline` |
| 材料による売り殺到 · D105 / `sell-off` | Sell pressure for 120 seconds; unmatched orders can expire at the lower limit | Intake returns to baseline automatically |
| プッシュ通知事業者の障害 / `push-outage` | Provider returns 503 after about 800 ms; retry after 5 seconds, then 30 seconds, then DLT | `baseline`, followed by `redrive` |
| 未達通知の再送 / `redrive` | Requeues up to 100 unresolved notifications per bounded batch | Repeat while `remainingCount > 0`, then confirm delivery |

Sell-off demonstrates market-related unfilled orders. Do not describe a lack of
buyers at the price limit as Kafka backlog. A switch-trade BUY can be rejected
while sale proceeds await buying-power reflection; use order logs to explain the
specific rejection rather than treating every rejection as a system failure.

During a push outage, trading remains separate from customer notification.
Restore the provider before redrive. DLT decreases when work is queued for retry,
before delivery is confirmed. Check the delivery outcome and pending metrics;
execution-only pending metrics do not cover expiry notifications. Concurrent
redrive batches use disjoint rows, and retries preserve notification identity.
For the bounded send/transaction budgets and replay behavior, see the
[architecture](architecture.md) and [security guide](security-and-migration.md).
