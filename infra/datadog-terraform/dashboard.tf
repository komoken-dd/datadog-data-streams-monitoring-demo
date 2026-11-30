locals {
  lifecycle_services = join(" OR ", [
    "order-flow-simulator", "order-service", "buying-power-service",
    "exchange-gateway-simulator", "holdings-service", "trade-report-service",
    "notification-service", "push-gateway-simulator", "order-state-service",
    "exception-management-service",
  ])
  workflow_control_widgets = concat(
    [{
      definition = {
        type             = "note"
        content          = "## 証券シナリオの実行\nシナリオの前に **通常運転に戻す** を実行すると、取引所・買付余力サービス・プッシュ通知事業者が正常な状態で、通常の注文フロー（毎秒 3 件）が開始または再開します。**寄付き集中** と **材料による売り殺到** は自動でベースラインに戻ります。**買付余力の反映遅延** と **プッシュ通知事業者の障害** はリセットするまで継続します。操作後は **業務監視画面**に戻るか **Data Streams Monitoring** を開いてください。反映まで数十秒かかることがあります。銘柄・口座・金額はすべて架空です。"
        background_color = "blue"
        font_size        = "16"
        text_align       = "left"
        show_tick        = false
      }
    }],
    [for workflow in datadog_workflow_automation.reset_baseline : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "通常運転に戻す"
        description = "業務影響: 通常の注文フローが再開し、取引所は基準価格でのザラバ（継続売買）に戻り、買付余力は即時に反映され、プッシュ通知も再び配信されます。確認先: 業務監視画面 → 約定後の反映待ち。未反映約定と DSM のコンシューマ lag がほぼゼロに戻ります。"
      }
    }],
    [for name, workflow in datadog_workflow_automation.single_step : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "注文フロー停止"
        description = "業務影響: 新規注文の発注が止まります。受付済みの注文は引き続き約定し、買付余力を更新し、お客様に通知されます。確認先: 業務監視画面 → 受付注文の増加が止まり、未約定注文が減っていきます。パイプラインが空になるにつれて DSM のスループットも低下します。"
      }
    } if name == "stop_generation"],
    [for name, workflow in datadog_workflow_automation.single_step : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "寄付き集中 · 60秒"
        description = "業務影響: 寄付き前の注文が毎秒 25 件で 60 秒間たまり、板寄せで一斉に約定します。確認先: 未約定注文が増えた後に急減し、発注から初回約定までの p95 が跳ね上がり、brokerage.executions.v1 の DSM lag が 5 つのコンシューマすべてで急増します。"
      }
    } if name == "opening_rush"],
    [for name, workflow in datadog_workflow_automation.single_step : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "材料による売り殺到 · D105"
        description = "業務影響: 架空銘柄 D105 に 120 秒間売り注文が殺到して株価がストップ安まで下落し、約定しない売り注文が積み上がって最終的に失効します。確認先: 株価とストップ安フラグ、売り未約定数量、失効注文。"
      }
    } if name == "sell_off"],
    [for name, workflow in datadog_workflow_automation.single_step : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "買付余力の反映遅延"
        description = "業務影響: 売却代金の買付余力への反映が遅れ、売却直後に買付しようとするお客様の注文が拒否されます（「売ったのに買えない」）。確認先: 未反映約定、反映遅延 p95、INSUFFICIENT_BUYING_POWER による拒否。buying-power-service-v1 の DSM lag が増加します。"
      }
    } if name == "buying_power_delay"],
    [for name, workflow in datadog_workflow_automation.single_step : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "プッシュ通知事業者の障害"
        description = "業務影響: 約定は記帳されますが、約定通知・失効通知がお客様に届かなくなります。通知は 5 秒後と 30 秒後に再試行され、その後 DLT に移ります。確認先: プッシュゲートウェイの結果、通知配信遅延、未解決の通知デッドレター。DSM には再試行と DLT のトラフィックが表示されます。"
      }
    } if name == "push_outage"],
    [for workflow in datadog_workflow_automation.redrive : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "未達通知の再送 (Redrive)"
        description = "業務影響: 未解決の通知を再試行トピックへ戻します。**通常運転に戻す** でプッシュ通知事業者が復旧してから実行してください。DLT がゼロになっても配信完了ではありません。配信済み通知の増加と約定通知の未配信件数を確認し、失効通知も含む最終結果は注文ログで追跡してください。"
      }
    }],
  )

  cli_control_widgets = [{
    definition = {
      type             = "note"
      content          = "## この環境ではデモ操作に CLI を使用します\nWorkflow Automation は無効です。リポジトリで `scripts/demo-control <kind|eks> <action>` を実行し、action には `baseline`、`stop`、`opening-rush`、`sell-off`、`buying-power-delay`、`push-outage`、`redrive` のいずれかを指定します。スクリプトは Kubernetes コンテキストを確認したうえで、一時的な port-forward 経由で ClusterIP のみのエンドポイントにアクセスします。各操作後は **業務監視画面**または **Data Streams Monitoring** に戻ってください。反映まで数十秒かかることがあります。ここにボタンを追加するには `docs/private-action-runner.md` の手順で Private Action Runner を設定し、`enable_workflows = true` を指定してください。"
      background_color = "blue"
      font_size        = "16"
      text_align       = "left"
      show_tick        = false
    }
  }]

  # Encode each branch before selection so Terraform does not coerce the note
  # widget's boolean fields while unifying the two collection types.
  demo_control_widgets = jsondecode(
    var.enable_workflows ? jsonencode(local.workflow_control_widgets) : jsonencode(local.cli_control_widgets)
  )
  demo_control_widget_count = var.enable_workflows ? length(local.workflow_control_widgets) : length(local.cli_control_widgets)

  epoch_budget_y = var.enable_workflows ? 14 : 5
  epoch_budget_widgets = [
    {
      definition = {
        type             = "note"
        content          = "## 実演前の残量確認\n注文の累計が 50,000 件に達すると新規受付を停止します。**残り件数** を確認してから開始し、実演後は **注文フロー停止** を実行してください。残量不足の場合は実演前に Kafka と DB を一組として初期化します。**通常運転に戻す** は設定の復旧と注文生成の再開であり、データの初期化ではありません。表示は収集・集計のため遅れることがあります。"
        background_color = "yellow"
        font_size        = "14"
        text_align       = "left"
        show_tick        = false
      }
      layout = { x = 0, y = local.epoch_budget_y, width = 12, height = 3 }
    },
    {
      definition = {
        type        = "query_value"
        title       = "注文上限の使用件数 · 現在"
        description = "受け付けを試みた注文の累計。約定件数ではありません。"
        requests = [{
          q          = "max:demo.brokerage.demo_epoch.submissions{env:$env.value}"
          aggregator = "last"
        }]
        autoscale = true
        precision = 0
      }
      layout = { x = 0, y = local.epoch_budget_y + 3, width = 6, height = 2 }
    },
    {
      definition = {
        type        = "query_value"
        title       = "注文上限までの残り件数 · 現在"
        description = "設定された上限から使用件数を減算。実演前の準備判断に使います。"
        requests = [{
          response_format = "scalar"
          formulas        = [{ formula = "limit - used" }]
          queries = [
            { data_source = "metrics", name = "limit", query = "max:demo.brokerage.demo_epoch.limit{env:$env.value}", aggregator = "last" },
            { data_source = "metrics", name = "used", query = "max:demo.brokerage.demo_epoch.submissions{env:$env.value}", aggregator = "last" },
          ]
          conditional_formats = [
            { comparator = "<=", value = 5000, palette = "white_on_red" },
            { comparator = ">", value = 5000, palette = "white_on_green" },
          ]
        }]
        autoscale = true
        precision = 0
      }
      layout = { x = 6, y = local.epoch_budget_y + 3, width = 6, height = 2 }
    },
  ]


  workflow_control_widget_layouts = [
    { x = 0, y = 0, width = 12, height = 2 },
    { x = 0, y = 2, width = 6, height = 3 },
    { x = 6, y = 2, width = 6, height = 3 },
    { x = 0, y = 5, width = 6, height = 3 },
    { x = 6, y = 5, width = 6, height = 3 },
    { x = 0, y = 8, width = 6, height = 3 },
    { x = 6, y = 8, width = 6, height = 3 },
    { x = 0, y = 11, width = 6, height = 3 },
  ]
  cli_control_widget_layouts  = [{ x = 0, y = 0, width = 12, height = 5 }]
  demo_control_widget_layouts = var.enable_workflows ? local.workflow_control_widget_layouts : local.cli_control_widget_layouts
  fixed_demo_control_widgets  = [for i, widget in local.demo_control_widgets : merge(widget, { layout = local.demo_control_widget_layouts[i] })]
  support_widgets             = jsondecode(templatefile("${path.module}/dashboards/support.json.tftpl", { ui_base = var.datadog_ui_base_url }))
  customer_dashboard = jsondecode(templatefile("${path.module}/dashboards/operations.json.tftpl", {
    ui_base            = var.datadog_ui_base_url
    environment        = var.environment
    lifecycle_services = local.lifecycle_services
  }))
}

resource "datadog_dashboard_json" "brokerage_demo" {
  dashboard = jsonencode(local.customer_dashboard)
}

resource "datadog_dashboard_json" "demo_operations" {
  dashboard = jsonencode({
    title              = "注文フローデモ · 操作・準備"
    description        = "デモ実施者用。シナリオ操作、注文上限の残量確認、補助シナリオの診断。顧客向けの業務監視画面は別ダッシュボード。"
    layout_type        = "ordered"
    reflow_type        = "fixed"
    template_variables = [{ name = "env", prefix = "env", available_values = [var.environment], defaults = [var.environment] }]
    widgets = concat([
      { definition = {
        type             = "note"
        content          = "## 寄付き・相場急変時の処理滞留\n[業務監視画面を開く](${var.datadog_ui_base_url}/dashboard/${datadog_dashboard_json.brokerage_demo.id})\n① 通常運転に戻す → ② 買付余力の反映遅延 → ③ 寄付き集中 → 業務監視画面で確認 → ④ 通常運転に戻す → 滞留解消を確認 → ⑤ 注文フロー停止。初期化は実演前の保守作業です。"
        background_color = "blue", font_size = "16", text_align = "left", show_tick = false
      }, layout = { x = 0, y = 0, width = 12, height = 3 } },
      { definition = { type = "group", title = "シナリオ操作", layout_type = "ordered", show_title = true, widgets = local.fixed_demo_control_widgets }, layout = { x = 0, y = 3, width = 12, height = 16 } },
      { definition = { type = "group", title = "実演前の残量確認", layout_type = "ordered", show_title = true, widgets = [for w in local.epoch_budget_widgets : merge(w, { layout = merge(w.layout, { y = w.layout.y - local.epoch_budget_y }) })] }, layout = { x = 0, y = 19, width = 12, height = 7 } },
      { definition = { type = "group", title = "補助シナリオ・基盤の調査", layout_type = "ordered", show_title = true, widgets = local.support_widgets }, layout = { x = 0, y = 26, width = 12, height = 2 + ceil(length(local.support_widgets) / 2) * 4 } },
    ])
  })
}
