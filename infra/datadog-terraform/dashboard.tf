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
        content          = "主な実演：通常運転 → 買付余力の低速化 → 寄付き集中 → 通常運転へ復旧 → 注文フロー停止。障害・低速化は復旧操作まで継続します。"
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
        description = "取引所・買付余力・通知を通常状態へ戻し、通常注文を再開します。履歴と使用済み件数は保持します。"
      }
    }],
    [for name, workflow in datadog_workflow_automation.single_step : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "買付余力の反映遅延"
        description = "買付余力の後続処理を低速化します。低速化は「通常運転に戻す」まで継続します。"
      }
    } if name == "buying_power_delay"],
    [for name, workflow in datadog_workflow_automation.single_step : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "寄付き集中 · 60秒"
        description = "60秒間の寄付き前に注文を集め、一斉約定を発生させます。注文生成は通常状態へ自動復帰します。"
      }
    } if name == "opening_rush"],
    [for name, workflow in datadog_workflow_automation.single_step : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "注文フロー停止"
        description = "新規の注文生成を止めます。受付済みの処理は継続します。実演後に実行してください。"
      }
    } if name == "stop_generation"],
    [for name, workflow in datadog_workflow_automation.single_step : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "材料による売り殺到 · D105"
        description = "120秒間、D105に売り注文を集中させます。市場要因の未約定と処理滞留を区別する補助シナリオです。"
      }
    } if name == "sell_off"],
    [for name, workflow in datadog_workflow_automation.single_step : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "プッシュ通知事業者の障害"
        description = "通知事業者を障害状態にし、再試行・DLTを発生させます。通常運転への復旧後に再送します。"
      }
    } if name == "push_outage"],
    [for workflow in datadog_workflow_automation.redrive : {
      definition = {
        type        = "run_workflow"
        workflow_id = workflow.id
        title       = "未達通知の再送 (Redrive)"
        description = "復旧した通知事業者へ、未達通知を最大100件再送します。残件があれば繰り返します。"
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
  demo_operations_widgets = concat([
    { definition = {
      type             = "note"
      content          = "## 寄付き・相場急変時の処理滞留\n**業務監視** タブで処理状況を確認します。\n① 通常運転に戻す → ② 買付余力の反映遅延 → ③ 寄付き集中 → 業務監視画面で確認 → ④ 通常運転に戻す → 滞留解消を確認 → ⑤ 注文フロー停止。初期化は実演前の保守作業です。"
      background_color = "blue", font_size = "16", text_align = "left", show_tick = false
    }, layout = { x = 0, y = 0, width = 12, height = 3 } },
    { definition = { type = "group", title = "シナリオ操作", layout_type = "ordered", show_title = true, widgets = local.fixed_demo_control_widgets }, layout = { x = 0, y = 3, width = 12, height = 16 } },
    { definition = { type = "group", title = "実演前の残量確認", layout_type = "ordered", show_title = true, widgets = [for w in local.epoch_budget_widgets : merge(w, { layout = merge(w.layout, { y = w.layout.y - local.epoch_budget_y }) })] }, layout = { x = 0, y = 19, width = 12, height = 7 } },
    { definition = { type = "group", title = "補助シナリオ・基盤の調査", layout_type = "ordered", show_title = true, widgets = local.support_widgets }, layout = { x = 0, y = 26, width = 12, height = 2 + ceil(length(local.support_widgets) / 2) * 4 } },
  ])
  dashboard_widgets = concat(local.customer_dashboard.widgets, local.demo_operations_widgets)
  dashboard_tabs = [
    {
      id         = "614099eb-6e19-4f93-a2db-45eb0bf48d3d"
      name       = "業務監視"
      widget_ids = [for index in range(length(local.customer_dashboard.widgets)) : "@${index + 1}"]
    },
    {
      id         = "1f40d12a-f88f-49e2-b04e-f90fe96daf50"
      name       = "デモ操作"
      widget_ids = [for index in range(length(local.demo_operations_widgets)) : "@${length(local.customer_dashboard.widgets) + index + 1}"]
    },
  ]
}

resource "datadog_dashboard_json" "brokerage_demo" {
  # The API returns notify_list = null even when the field was omitted.
  dashboard = jsonencode(merge(local.customer_dashboard, {
    notify_list = null
    tabs        = local.dashboard_tabs
    widgets     = local.dashboard_widgets
  }))
}
