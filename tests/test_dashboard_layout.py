"""Check native dashboard geometry and separation of customer/demo concerns."""
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]


class DashboardLayoutTest(unittest.TestCase):
    def setUp(self):
        raw = (ROOT / "infra/datadog-terraform/dashboards/operations.json.tftpl").read_text()
        self.dashboard = json.loads(raw)

    def test_business_context_precedes_pathway_diagnosis_and_recovery(self):
        groups = self.dashboard["widgets"][1:]
        self.assertEqual(len(groups), 5)
        self.assertIn("反映", groups[0]["definition"]["title"])
        self.assertIn("配信先", groups[1]["definition"]["title"])
        self.assertIn("区間", groups[2]["definition"]["title"])
        self.assertIn("解消", groups[3]["definition"]["title"])
        self.assertNotIn("tabs", self.dashboard)
        self.assertNotIn('"run_workflow"', json.dumps(self.dashboard))

    def test_widgets_fit_the_grid_without_overlapping(self):
        def check(widgets, height=None):
            for i, widget in enumerate(widgets):
                a = widget["layout"]
                self.assertGreaterEqual(a["x"], 0)
                self.assertGreaterEqual(a["y"], 0)
                self.assertLessEqual(a["x"] + a["width"], 12)
                if height is not None:
                    self.assertLessEqual(a["y"] + a["height"], height)
                for other in widgets[i + 1:]:
                    b = other["layout"]
                    overlap = (a["x"] < b["x"] + b["width"] and b["x"] < a["x"] + a["width"]
                               and a["y"] < b["y"] + b["height"] and b["y"] < a["y"] + a["height"])
                    self.assertFalse(overlap, (widget["definition"].get("title"), other["definition"].get("title")))
                if widget["definition"]["type"] == "group":
                    check(widget["definition"]["widgets"], a["height"] - 2)
        check(self.dashboard["widgets"])

    def test_current_backlog_and_historical_rejections_use_distinct_time_semantics(self):
        impact = self.dashboard["widgets"][1]["definition"]["widgets"]
        current_cards = [impact[0], impact[1], impact[3]]
        for widget in current_cards:
            definition = widget["definition"]
            self.assertEqual(definition["time"]["live_span"], "1m")
            self.assertEqual(definition["requests"][0]["aggregator"], "last")
            self.assertIn(".fill(null)", definition["requests"][0]["q"])

        rejected = impact[2]["definition"]
        self.assertIn("自動乗り換え", rejected["title"])
        self.assertIn("選択期間", rejected["description"])
        self.assertIn("代表口座CLI", rejected["description"])
        self.assertNotIn("time", rejected)
        self.assertEqual(rejected["requests"][0]["aggregator"], "sum")
        self.assertIn("simulator.switch_trades", rejected["requests"][0]["q"])
        self.assertIn("result:rejected_buying_power", rejected["requests"][0]["q"])
        self.assertTrue(rejected["requests"][0]["q"].endswith(".as_count()"))

    def test_other_business_outcomes_remain_in_recipient_comparison(self):
        impact = json.dumps(self.dashboard["widgets"][1], ensure_ascii=False)
        comparison = json.dumps(self.dashboard["widgets"][2], ensure_ascii=False)
        self.assertNotIn("stage:trade_report", impact)
        self.assertNotIn("stage:notification", impact)
        for stage in ("trade_report", "notification"):
            self.assertIn("stage:" + stage, comparison)
        self.assertIn("Kafkaからの取り込み鮮度は示しません", impact)
        self.assertIn("注文照会consumer lag", impact)

    def test_no_unique_order_ids_in_metric_dimensions_or_missing_data_as_zero(self):
        raw = json.dumps(self.dashboard)
        self.assertNotIn("default_zero", raw)
        self.assertNotIn(".fill(zero)", raw)
        def visit(value):
            if isinstance(value, dict):
                for key, item in value.items():
                    if key in ("q", "query") and isinstance(item, str):
                        self.assertNotIn("$order_id", item)
                        self.assertNotIn("$account_id", item)
                    visit(item)
            elif isinstance(value, list):
                for item in value:
                    visit(item)
        visit(self.dashboard)


if __name__ == "__main__":
    unittest.main()
