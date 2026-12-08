resource "datadog_monitor" "unresolved_notification_dead_letters" {
  name    = "[証券デモ] 未解決の通知デッドレター"
  type    = "query alert"
  query   = "avg(last_5m):avg:demo.brokerage.notifications.dead_letter.unresolved{env:${var.environment}} > 0"
  message = <<-EOT
    約定通知・失効通知が 5 秒・30 秒の再試行トピックを使い切り、`brokerage.notifications.dlt.v1` に滞留しています。通知事業者の受付成功が確認できていない通知があります。約定の成立、買付余力・残高への反映、注文照会の状態はそれぞれ別に確認してください。

    確認事項:
    - 「デモ操作」タブの補助シナリオ で、影響を受けた注文と失敗カテゴリを確認する。このリストは解決済みを含む履歴で、現在の未解決一覧ではありません。
    - プッシュゲートウェイの結果（`demo.brokerage.push_gateway.requests` の result 別）で、プッシュ通知事業者が復旧していることを確認する。
    - DSM で通知 Pathway の再試行トピックと DLT のスループットを確認する。

    事業者の復旧後、**未達通知の再送 (Redrive)** を実行してください（または `scripts/demo-control <kind|eks> redrive`）。DLT の減少は再試行トピックへの再投入を示します。配信完了は配信済み通知の増加と注文ログで確認してください。事業者が停止したままだと再び DLT に入ります。
  EOT

  monitor_thresholds {
    critical = 0
  }

  include_tags        = true
  require_full_window = false
  notify_no_data      = false
  tags                = ["env:${var.environment}", "service:exception-management-service", "purpose:learning-demo"]
}

resource "datadog_monitor" "buying_power_reflection_lag" {
  name    = "[証券デモ] 買付余力反映のコンシューマ lag"
  type    = "query alert"
  query   = "max(last_5m):max:data_streams.kafka.lag_messages{env:${var.environment},topic:brokerage.executions.v1,consumer_group:buying-power-service-v1} > 100"
  message = <<-EOT
    `buying-power-service` が `brokerage.executions.v1` の処理に遅れています。売却代金などの反映が遅れ、その代金を必要とする次の買付が買付余力不足で拒否される可能性があります。lagだけでは買付拒否の発生や影響口座数は判断できません。

    確認事項:
    - 主画面「注文・約定モニタリング」の 1（買付余力の反映待ちと観測した買付拒否）、2（配信先比較）、3（遅延区間）の順に確認する。
    - 自動乗り換えの買付拒否件数と注文ログで実際の結果を確認する。この件数は選択期間内の自動シミュレーターの観測履歴であり、代表口座CLIの注文や現在の影響口座数を表さない。
    - `buying-power-service-v1` の DSM Consumer lag と Pathway レイテンシー、続いて `buying-power-service` の APM トレースで遅いスパンを確認する。
    - 寄付き集中による一時的な急増（自然に解消）か、注入された遅延（**通常運転に戻す** が必要）かを見極める。
  EOT

  monitor_thresholds {
    critical = 100
  }

  include_tags        = true
  require_full_window = false
  notify_no_data      = false
  tags                = ["env:${var.environment}", "service:buying-power-service", "purpose:learning-demo"]
}

resource "datadog_monitor" "buying_power_reflection_delay" {
  name    = "[証券デモ] 買付余力 反映遅延 p95"
  type    = "query alert"
  query   = "percentile(last_5m):p95:demo.brokerage.buying_power.reflection_delay{env:${var.environment}} > 5000"
  message = <<-EOT
    観測された買付余力反映処理の遅延の 95 パーセンタイルが 5 秒を超えました。反映が遅れた売却代金を必要とする買付は、買付余力不足で拒否される可能性があります。完了済み処理のp95だけでは、現在の反映待ちや実際の買付拒否は判断できません。

    確認事項:
    - 主画面「注文・約定モニタリング」の 1（5秒超の反映待ちと最古時間）、3（経路・区間別遅延）、4（復旧の推移）を確認する。
    - 自動乗り換えの買付拒否件数と注文ログで、観測できた買付への影響を確認する。通常の資金不足による拒否と区別する。
    - `buying-power-service-v1` の `brokerage.executions.v1` における DSM lag で、キュー待ち時間と処理時間を切り分ける。
    - `buying-power-service` の APM レイテンシーと PostgreSQL スパンを確認する。
  EOT

  monitor_thresholds {
    critical = 5000
  }

  include_tags        = true
  require_full_window = false
  notify_no_data      = false
  tags                = ["env:${var.environment}", "service:buying-power-service", "purpose:learning-demo"]
}

resource "datadog_monitor" "projection_freshness" {
  name    = "[証券デモ] 業務集計の鮮度"
  type    = "query alert"
  query   = "max(last_1m):max:demo.brokerage.projection.snapshot_age{env:${var.environment}} > 30"
  message = <<-EOT
    業務集計が30秒以上更新されていないか、直近のデータを確認できません。
    反映待ち0件を正常の根拠にせず、order-state-service の稼働、DB集計のエラー、Datadogへの収集を確認してください。
    主画面「注文・約定モニタリング」の業務集計の更新間隔と、対象サービスのログを調査してください。この指標はDB集計の鮮度です。集計が新しくても、取り込みが遅れた約定は反映待ち件数に入らないため、注文照会のconsumer lagも確認してください。
  EOT
  monitor_thresholds {
    critical = 30
  }
  include_tags        = true
  require_full_window = false
  notify_no_data      = true
  no_data_timeframe   = 2
  tags                = ["env:${var.environment}", "service:order-state-service", "purpose:learning-demo"]
}
