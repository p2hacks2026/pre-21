"""build_zones.py の月係数と期間の数え方を確かめる（#11）。

    python3 -m unittest discover -s tools
"""
import unittest

import build_zones as bz


class MonthWeightsTest(unittest.TestCase):
    def test_period_from_april(self):
        window = bz.months_between((2019, 4), (2024, 12))
        self.assertEqual(len(window), 69)
        self.assertAlmostEqual(len(window) / 12, 5.75)

    def test_missing_months_are_not_penalized(self):
        # どの月も1年あたり同じ件数なら、1〜3月が1年少なくても係数はすべて1になる
        window = bz.months_between((2019, 4), (2024, 12))
        per_year = 50
        counts = [0.0] * 12
        for _, m in window:
            counts[m - 1] += per_year
        weights = bz.month_weights(counts, window)
        for w in weights:
            self.assertAlmostEqual(w, 1.0, delta=0.01)

    def test_old_way_would_be_low(self):
        # 補正前のやり方（全月を同じ年数で割る）だと1〜3月は約2割低くなることの確認
        window = bz.months_between((2019, 4), (2024, 12))
        counts = [0.0] * 12
        for _, m in window:
            counts[m - 1] += 100
        weights = bz.month_weights(counts, window)
        naive = [(c + 1) / (sum(counts) / 12 + 1) for c in counts]
        self.assertLess(naive[0], 0.9)
        self.assertAlmostEqual(weights[0], 1.0, delta=0.01)

    def test_month_outside_window_is_one(self):
        window = bz.months_between((2020, 1), (2020, 6))
        weights = bz.month_weights([10.0] * 6 + [0.0] * 6, window)
        self.assertEqual(weights[6:], [1.0] * 6)
        self.assertAlmostEqual(sum(weights[:6]) / 6, 1.0)


class ZoneLengthTest(unittest.TestCase):
    def test_default_is_one_km(self):
        self.assertEqual(bz.zone_length({}, "64414277", 0.2), 1.0)

    def test_uses_table_with_floor(self):
        table = {"a": 0.45, "b": 0.05}
        self.assertAlmostEqual(bz.zone_length(table, "a", 0.2), 0.45)
        self.assertAlmostEqual(bz.zone_length(table, "b", 0.2), 0.2)
        self.assertAlmostEqual(bz.zone_length(table, "missing", 0.2), 0.2)

    def test_cap(self):
        self.assertAlmostEqual(bz.zone_length({"a": 4.2}, "a", 0.2), 1.5)
        self.assertAlmostEqual(bz.zone_length({"a": 4.2}, "a", 0.2, 2.0), 2.0)


if __name__ == "__main__":
    unittest.main()
