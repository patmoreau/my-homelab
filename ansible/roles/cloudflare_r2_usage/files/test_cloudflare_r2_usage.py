"""Tests for the R2 cost math. Run: python3 -m unittest test_cloudflare_r2_usage"""
import importlib.machinery
import importlib.util
import os
import unittest

_path = os.path.join(os.path.dirname(__file__), "cloudflare-r2-usage.py")
_loader = importlib.machinery.SourceFileLoader("r2usage", _path)
_spec = importlib.util.spec_from_loader("r2usage", _loader)
r2 = importlib.util.module_from_spec(_spec)
_loader.exec_module(r2)

PRICES = r2.Prices(
    storage_gb_month=0.015,
    class_a_million=4.50,
    class_b_million=0.36,
    free_storage_gb_month=10,
    free_class_a=1_000_000,
    free_class_b=10_000_000,
)


class GbMonthsTest(unittest.TestCase):
    def test_should_average_daily_peak_over_thirty_days(self):
        # Cloudflare's own example: 1 GB for 5 days then 3 GB for 25 days = 2.66 GB-month.
        daily = {f"d{i}": 1e9 for i in range(5)} | {f"e{i}": 3e9 for i in range(25)}
        self.assertAlmostEqual(r2.gb_months(daily), 80 / 30, places=6)

    def test_should_be_zero_with_no_days(self):
        self.assertEqual(r2.gb_months({}), 0)


class ClassifyTest(unittest.TestCase):
    def test_should_split_operations_into_billing_classes(self):
        ops = {"PutObject": 5739, "ListObjects": 167, "GetObject": 26907,
               "HeadBucket": 4, "DeleteObject": 505, "SomethingNew": 3}
        self.assertEqual(r2.classify(ops),
                         {"a": 5906, "b": 26911, "free": 505, "unknown": 3})


class CostTest(unittest.TestCase):
    def test_should_charge_nothing_inside_the_free_tier(self):
        self.assertEqual(r2.cost(9.9, {"a": 999_999, "b": 9_999_999}, PRICES), 0)

    def test_should_charge_storage_above_the_free_tier(self):
        self.assertAlmostEqual(r2.cost(34.0, {"a": 0, "b": 0}, PRICES), 24 * 0.015)

    def test_should_charge_operations_above_the_free_tier(self):
        ops = {"a": 3_000_000, "b": 15_000_000}
        self.assertAlmostEqual(r2.cost(0, ops, PRICES), 2 * 4.50 + 5 * 0.36)


class RenderTest(unittest.TestCase):
    def test_should_render_cost_and_usage_metrics(self):
        text = r2.render(gbm=1.5, stored_bytes=34e9,
                         classes={"a": 10, "b": 20, "free": 1, "unknown": 0},
                         cost_usd=0.36, success=1, now=1700000000)
        self.assertIn("cloudflare_r2_cost_usd 0.36\n", text)
        self.assertIn("cloudflare_r2_storage_bytes 34000000000\n", text)
        self.assertIn('cloudflare_r2_operations{class="a"} 10\n', text)
        self.assertIn("cloudflare_r2_usage_success 1\n", text)

    def test_should_render_only_status_on_failure(self):
        text = r2.render(success=0, now=1700000000)
        self.assertIn("cloudflare_r2_usage_success 0\n", text)
        self.assertNotIn("cloudflare_r2_cost_usd", text)


if __name__ == "__main__":
    unittest.main()
