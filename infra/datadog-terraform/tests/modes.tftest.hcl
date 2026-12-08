mock_provider "datadog" {}

run "workflows_disabled" {
  command = plan

  variables {
    datadog_site        = "datadoghq.com"
    datadog_ui_base_url = "https://app.datadoghq.com"
    environment         = "local"
    enable_workflows    = false
  }

  assert {
    condition = (
      length(datadog_workflow_automation.single_step) == 0 &&
      length(datadog_workflow_automation.reset_baseline) == 0 &&
      length(datadog_workflow_automation.redrive) == 0
    )
    error_message = "Workflow resources must not be planned when workflows are disabled."
  }

  assert {
    condition     = local.demo_control_widget_count == 1
    error_message = "The Operator Controls tab must show only the CLI guidance when workflows are disabled."
  }

  assert {
    condition     = datadog_apm_retention_filter.brokerage_demo_orders.filter.query == "env:local AND @order_id:* AND service:(${local.lifecycle_services})"
    error_message = "The APM retention filter must use the selected environment and only Brokerage lifecycle services."
  }
  assert {
    condition = alltrue([
      datadog_metric_metadata.notification_dead_letter_oldest_unresolved_age.statsd_interval == 10,
      datadog_metric_metadata.orders_working.statsd_interval == 10,
      datadog_metric_metadata.orders_unfilled_quantity.statsd_interval == 10,
    ])
    error_message = "DogStatsD gauge metadata must preserve the observed 10-second flush interval."
  }


}

run "workflows_enabled" {
  command = plan

  variables {
    datadog_site               = "datadoghq.com"
    datadog_ui_base_url        = "https://app.datadoghq.com"
    environment                = "demo"
    enable_workflows           = true
    simulator_connection_id    = "11111111-1111-4111-8111-111111111111"
    exchange_connection_id     = "22222222-2222-4222-8222-222222222222"
    buying_power_connection_id = "33333333-3333-4333-8333-333333333333"
    push_gateway_connection_id = "44444444-4444-4444-8444-444444444444"
    exception_connection_id    = "55555555-5555-4555-8555-555555555555"
  }

  assert {
    condition = (
      length(datadog_workflow_automation.single_step) == 5 &&
      length(datadog_workflow_automation.reset_baseline) == 1 &&
      length(datadog_workflow_automation.redrive) == 1
    )
    error_message = "All seven Workflow resources must be planned when workflows are enabled."
  }

  assert {
    condition     = local.demo_control_widget_count == 8
    error_message = "The Operator Controls tab must show its introduction and seven buttons when workflows are enabled."
  }

  assert {
    condition     = length(local.demo_control_widget_layouts) == local.demo_control_widget_count
    error_message = "Every Operator Controls widget must have a layout."
  }

  assert {
    condition     = datadog_apm_retention_filter.brokerage_demo_orders.filter.query == "env:demo AND @order_id:* AND service:(${local.lifecycle_services})"
    error_message = "The APM retention filter must use the selected environment and only Brokerage lifecycle services."
  }

}

run "workflows_enabled_requires_connections" {
  command = plan

  variables {
    datadog_site            = "datadoghq.com"
    datadog_ui_base_url     = "https://app.datadoghq.com"
    environment             = "demo"
    enable_workflows        = true
    simulator_connection_id = "11111111-1111-4111-8111-111111111111"
  }

  expect_failures = [
    var.exchange_connection_id,
    var.buying_power_connection_id,
    var.push_gateway_connection_id,
    var.exception_connection_id,
  ]
}

run "operations_dashboard_contract" {
  command = plan
  variables {
    datadog_site        = "datadoghq.com"
    datadog_ui_base_url = "https://app.datadoghq.com"
    environment         = "local"
    enable_workflows    = false
  }
  assert {
    condition = (
      !can(local.customer_dashboard.tabs) &&
      length(local.customer_dashboard.widgets) == 6 &&
      local.customer_dashboard.template_variables[0].defaults == ["local"] &&
      !strcontains(jsonencode(local.customer_dashboard), "run_workflow")
    )
    error_message = "The customer dashboard must provide a single operational reading order, with environment-scoped metrics and no demo controls."
  }
  assert {
    condition = alltrue([
      for term in ["pathway_type:full", "start:exchange-gateway-simulator", "end:order-state-service", "visited_queues:brokerage.buying-power.updated.v1", "post_execution.overdue", "projection.snapshot_age"] :
      strcontains(jsonencode(local.customer_dashboard), term)
    ])
    error_message = "Impact, freshness, and the complete buying-power pathway must be available together in the main operational dashboard."
  }
  assert {
    condition = alltrue([
      for index in [0, 1, 3] :
      local.customer_dashboard.widgets[1].definition.widgets[index].definition.time.live_span == "1m" &&
      strcontains(local.customer_dashboard.widgets[1].definition.widgets[index].definition.requests[0].q, ".fill(null)")
    ])
    error_message = "Current business-state cards must use recent, uninterpolated data rather than historical samples or synthetic zeros."
  }
  assert {
    condition = (
      local.customer_dashboard.widgets[1].definition.widgets[2].definition.requests[0].q == "sum:demo.brokerage.simulator.switch_trades{env:$env.value,result:rejected_buying_power}.as_count()" &&
      local.customer_dashboard.widgets[1].definition.widgets[2].definition.requests[0].aggregator == "sum" &&
      !can(local.customer_dashboard.widgets[1].definition.widgets[2].definition.time)
    )
    error_message = "Observed automated switch-trade rejections must be summed across the selected period, separately from the current-state cards."
  }
}

run "operator_dashboard_workflow_bindings" {
  command = apply
  variables {
    datadog_site               = "datadoghq.com"
    datadog_ui_base_url        = "https://app.datadoghq.com"
    environment                = "demo"
    enable_workflows           = true
    simulator_connection_id    = "11111111-1111-4111-8111-111111111111"
    exchange_connection_id     = "22222222-2222-4222-8222-222222222222"
    buying_power_connection_id = "33333333-3333-4333-8333-333333333333"
    push_gateway_connection_id = "44444444-4444-4444-8444-444444444444"
    exception_connection_id    = "55555555-5555-4555-8555-555555555555"
  }
  assert {
    condition = (
      local.demo_operations_widgets[1].definition.widgets[1].definition.workflow_id == datadog_workflow_automation.reset_baseline[0].id &&
      length(local.demo_operations_widgets[1].definition.widgets) == 8 &&
      length(local.dashboard_tabs) == 2 &&
      local.dashboard_tabs[0].name == "業務監視" &&
      local.dashboard_tabs[1].name == "デモ操作" &&
      local.dashboard_tabs[0].widget_ids == [for index in range(6) : "@${index + 1}"] &&
      local.dashboard_tabs[1].widget_ids == [for index in range(4) : "@${index + 7}"]
    )
    error_message = "A single dashboard must retain all seven controls in the demo tab and assign every top-level widget to exactly one tab."
  }
}
