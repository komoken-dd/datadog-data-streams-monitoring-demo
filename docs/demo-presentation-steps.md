# Demo scenarios and presentation steps

The primary story is **売ったのに買えない：寄付き後の買付余力反映遅延**. The audience sees
**注文・約定モニタリング**, an operational dashboard for the brokerage's on-call
engineer. The presenter uses the **デモ操作** tab in the same dashboard.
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
6. Keep one terminal beside the dashboard for representative account `A00500`.
   Deploy application images built from the same revision as the CLI so this
   seeded account is excluded from random traffic; use the runbook's
   [self-built kind setup](demo-runbook.md#2-run-locally-with-kind) when
   running source changes. Create a private journey
   directory with `journey_dir="$(mktemp -d)"`; reuse its `journey.json` throughout
   the presentation. Check the command in rehearsal against the actual environment;
   existing balances and shares are preserved between runs.
   Use only one active representative journey per namespace; all journey files
   operate on the same account.

## Main demonstration: about eight minutes

| Step | Operator action | Customer dashboard | Explanation |
|---|---|---|---|
| Normal state | 通常運転に戻す | Section 1: buying-power pending age/count and observed switch-trade rejections. Section 2: intake freshness and consumer progress | An investor wants to sell one stock and buy another with the proceeds |
| Build backlog | 買付余力の反映遅延, then 寄付き集中 · 60秒 | Section 2: intake during pre-open, then a burst of executions | Pre-open unfilled orders are expected auction waiting, distinct from post-execution processing backlog |
| Identify impact | After the auction has built buying-power backlog, run `scripts/switch-trade-demo kind start "${journey_dir}/journey.json"` while metrics arrive | Section 1: overdue reflections, oldest pending age and observed background switch-trade rejections. CLI: one confirmed sale and its rejected follow-up buy | The sale filled, but its proceeds have not reached buying power; show this customer's actual response |
| Locate delay | No additional fault injection | Section 3: full pathway, its segments, APM handler time, final topic lag | The final queue can have zero lag while the information arriving there is already delayed upstream |
| Investigate | Open a graph's trace/log link or DSM | Section 3 and order history in section 5 | Carry the affected time range and target service into detailed investigation |
| Recover | 通常運転に戻す, then `scripts/switch-trade-demo kind buy "${journey_dir}/journey.json"` | Section 4: pending work drains. CLI: sale reflection completes and an explicitly new purchase fills | Prove that this customer can trade again, preserving the earlier rejected order and all history |
| Finish | 注文フロー停止 | Remaining accepted orders continue to complete | Conserve the admission budget between demonstrations |

The opening auction occurs after 60 seconds of pre-open intake. The buying-power
slowdown remains enabled until recovery even after intake returns to baseline.
Collecting screenshots is additional to the presentation time.
Keep these existing stages within approximately eight minutes: normal state one
minute, backlog/impact two minutes, investigation three minutes, recovery/finish
two minutes. The terminal replaces part of the impact/recovery explanation; it
does not introduce a second scenario. This is a presentation budget, not a
guaranteed runtime; rehearse once on the chosen environment.

### Representative account commands

`start` submits a real fictional sale, waits for its confirmed fills and attempts
a purchase of another symbol whose amount requires those proceeds. `status` reads
the same journey without submitting an order. After recovery, `buy` is an
explicit new purchase permitted only after the previous purchase was definitively
rejected and the sale reflection is observed.

```bash
scripts/switch-trade-demo kind status "${journey_dir}/journey.json"
scripts/switch-trade-demo kind buy "${journey_dir}/journey.json"
```

Replace `kind` with `eks` and set `BROKERAGE_DEMO_EKS_CONTEXT` for EKS. Keep the
same state file after a timeout or interrupted command: it preserves the original
order identities for inquiry. Never create another journey to replace an uncertain
order. The CLI does not inject faults, recover services, reset balances or promise
a rejection: if the sale is already reflected, report what actually happened.
Busy/depleted accounts or an unobserved outcome are reasons to investigate during
rehearsal, rather than reset customer state during the presentation.

The top-row rejection counter covers observed **background simulator** switch-trade
attempts in the selected period; the representative CLI's order response is
individual evidence and does not increment that simulator counter. Do not describe
either value as a count of affected customers. The period's rejection count remains
after recovery; current pending counts and the new purchase demonstrate recovery.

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
Report and notification pending cards are comparison evidence in section 2.
Snapshot age measures successful reads of the projection database, not source
event intake freshness. Check the order-inquiry consumer lag as well: executions
not yet ingested are absent from its pending counts.

### Screenshot sequence for sales material

Capture the same execution session and preserve the affected time range when
comparing charts:

1. Normal: business-state cards, snapshot freshness and incoming flow.
2. Impact: overdue work, oldest age and observed rejection count, alongside
   recipient progress and the representative sale/buy response.
3. Attribution: full pathway, delivery segments, handler time and final lag.
4. Detailed investigation: responsible service's trace or logs.
5. Recovery: pending work drains, new pathway samples return to low latency and
   the representative customer's explicit new purchase completes.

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
