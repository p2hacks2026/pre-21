"""バックテストの物差しが正しく働くかを、正解を決めた架空データで確かめる。

    python3 -m unittest discover -s tools
"""
import math
import random
import unittest

import backtest as bt


def poisson(rng: random.Random, lam: float) -> int:
    if lam > 30:
        return max(0, round(rng.gauss(lam, math.sqrt(lam))))
    limit, k, p = math.exp(-lam), 0, 1.0
    while True:
        p *= rng.random()
        if p <= limit:
            return k
        k += 1


DEFAULT_SHAPE = [0.5, 0.4, 0.5, 0.7, 1.0, 1.2, 1.0, 1.0, 1.1, 1.8, 1.6, 1.2]


def synthetic(seed: int = 0, n: int = 400, month_shape=None, shape_b=None):
    """区間 = マス = 1km区間が1対1の架空の道内。1台あたりの衝突しやすさ r_z を正解として決めて記録を作る。

    区間番号が偶数なら地域 A、奇数なら地域 B。shape_b を渡すと地域 B だけ月の形を変える。
    """
    rng = random.Random(seed)
    census, truth = {}, {}
    for i in range(n):
        sec = f"{i:011d}"
        census[sec] = (rng.lognormvariate(math.log(6000), 0.8), 1.0)
        truth[sec] = rng.lognormvariate(0, 1.0)
    shape_a = month_shape or DEFAULT_SHAPE
    scale = 2.5e-5  # 件/（台・月）
    records = []
    for y, m in bt.ALL_MONTHS:
        for i, (sec, (traffic, _)) in enumerate(census.items()):
            region = "A" if i % 2 == 0 else "B"
            shape = shape_b if (shape_b and region == "B") else shape_a
            lam = truth[sec] * traffic * scale * shape[m - 1]
            for _ in range(poisson(rng, lam)):
                records.append(bt.Record(y, m, "M" + sec, sec, "1", i + rng.random() * 0.9,
                                         rng.randint(1, 28), 42 + i * 0.01, 141.0, region))
    return census, truth, records


class SyntheticTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.census, cls.truth, cls.records = synthetic()
        train_w, test_w = bt.splits()["main: 〜2022 → 2023-24"]
        cls.configs = [
            bt.Config("rate", prior=1.0),
            bt.Config("count", kind="count", prior=1.0),
            bt.Config("random", kind="random"),
            bt.Config("oracle", kind="oracle"),
            bt.Config("section", unit="section", prior=1.0),
            bt.Config("km", unit="km", prior=1.0),
        ]
        cls.evals = {ev.model.config.name: ev
                     for ev in bt.run_split(cls.records, cls.census, train_w, test_w, cls.configs)}

    def c5(self, name):
        return self.evals[name].curve.capture_at(0.05)

    def test_random_has_lift_near_one(self):
        lift = self.c5("random") / 0.05
        self.assertGreater(lift, 0.5)
        self.assertLess(lift, 1.6)

    def test_true_formula_wins(self):
        # 正解は「件数 ÷ 交通量」。交通量を使う式が、件数だけの式・でたらめより当たる
        self.assertGreater(self.c5("rate"), self.c5("count"))
        self.assertGreater(self.c5("rate"), 2 * self.c5("random"))
        self.assertLess(bt.deviance(self.evals["rate"]), bt.deviance(self.evals["count"]))

    def test_oracle_is_upper_bound(self):
        for name in ("rate", "count", "random", "section", "km"):
            for share in bt.SHARES:
                self.assertGreaterEqual(self.evals["oracle"].curve.capture_at(share) + 1e-12,
                                        self.evals[name].curve.capture_at(share))

    def test_curve_is_monotone_and_complete(self):
        for ev in self.evals.values():
            self.assertTrue(all(a <= b + 1e-12 for a, b in zip(ev.curve.s, ev.curve.s[1:])))
            self.assertTrue(all(a <= b + 1e-12 for a, b in zip(ev.curve.c, ev.curve.c[1:])))
            self.assertLessEqual(ev.curve.c[-1], 1 + 1e-9)

    def test_threshold_matches_curve(self):
        ev = self.evals["rate"]
        t = bt.at_threshold(ev, 3.0)
        # しきい値で切った点は曲線の上にある
        self.assertAlmostEqual(ev.curve.capture_at(t["S"]), t["C"], places=9)

    def test_bootstrap_ref_diff_is_zero(self):
        evs = list(self.evals.values())
        boot = bt.bootstrap(evs, 0.05, 50, ref=0)
        self.assertEqual(boot[0]["diffVsRef"], (0.0, 0.0))
        lo, hi = boot[0]["ci"]
        self.assertLessEqual(lo, self.c5("rate") + 1e-9)
        self.assertGreaterEqual(hi, self.c5("rate") - 1e-9)


    def test_km_unit_matches_mesh_when_one_to_one(self):
        # 1km区間とマスが1対1の架空データでは、どちらの単位でも同じ結果になる
        self.assertAlmostEqual(self.c5("km"), self.c5("rate"), places=9)

    def test_section_deviance_covers_all_records_and_prefers_truth(self):
        rate, count = self.evals["rate"], self.evals["count"]
        self.assertIsNotNone(rate.section_deviance)
        self.assertLessEqual(rate.section_deviance, count.section_deviance * 1.05)

    def test_stability_is_reported(self):
        ev = self.evals["rate"]
        self.assertGreater(ev.top_overlap, 0.3)
        self.assertGreater(ev.rank_corr, 0.3)


class StabilityTest(unittest.TestCase):
    def test_same_data_is_perfectly_stable(self):
        census, _, records = synthetic(seed=3, n=150)
        w = bt.ALL_MONTHS
        m = bt.fit(records, w, census, bt.Config("rate", prior=1.0))
        overlap, corr = bt.stability(m, m)
        self.assertEqual(overlap, 1.0)
        self.assertAlmostEqual(corr, 1.0)

    def test_spearman(self):
        self.assertAlmostEqual(bt.spearman([1, 2, 3, 4], [10, 20, 30, 40]), 1.0)
        self.assertAlmostEqual(bt.spearman([1, 2, 3, 4], [4, 3, 2, 1]), -1.0)


class NewRoadTest(unittest.TestCase):
    def test_new_road_rate_uses_only_training(self):
        census, _, records = synthetic(seed=4, n=200)
        train_w, _ = bt.splits()["main: 〜2022 → 2023-24"]
        train = bt.in_window(records, train_w)
        rate = bt.new_road_rate(train, train_w, census, "mesh")
        self.assertGreaterEqual(rate, 0.0)
        self.assertEqual(bt.new_road_rate(train, train_w, census, "section"), 0.0)


class DedupTest(unittest.TestCase):
    def test_same_day_same_place_becomes_one(self):
        a = bt.Record(2023, 10, "M", "S", "1", 5.0, 3, 42.0, 141.0, "A")
        b = a._replace(day=4)
        c = a._replace(lat=42.1)
        self.assertEqual(len(bt.dedup([a, a, a, b, c])), 3)
        no_day = a._replace(day=0)
        self.assertEqual(len(bt.dedup([no_day, no_day])), 2)


class RegionMonthTest(unittest.TestCase):
    def test_region_weights_follow_each_region(self):
        # 地域 B だけ冬に多い架空データ。地域ごとの月係数は B の1月を A より高く出す
        winter = [1.8, 1.6, 1.2, 0.8, 0.7, 0.7, 0.7, 0.7, 0.8, 1.0, 1.2, 1.6]
        census, _, records = synthetic(seed=5, n=300, shape_b=winter)
        w = bt.ALL_MONTHS
        zw = bt.region_weights(records, w, "mesh", True)
        a_zone = "M" + f"{0:011d}"
        b_zone = "M" + f"{1:011d}"
        self.assertGreater(zw[b_zone][0], 1.3 * zw[a_zone][0])
        # 地域ごとの月係数のほうが件数の当てはまりがよい
        train_w, test_w = bt.splits()["main: 〜2022 → 2023-24"]
        g, r = bt.run_split(records, census, train_w, test_w,
                            [bt.Config("global", prior=1.0), bt.Config("region", prior=1.0, region_months=True)])
        self.assertLess(bt.deviance(r), bt.deviance(g))


class LeakTest(unittest.TestCase):
    def test_test_period_does_not_change_fit(self):
        census, _, records = synthetic(seed=1, n=100)
        train_w, _ = bt.splits()["main: 〜2022 → 2023-24"]
        # 検証期間に大量の記録を足しても、学習期間だけで作った式は変わらない
        extra = [bt.Record(2023, 10, "M" + sec, sec) for sec in list(census)[:20] for _ in range(50)]
        for cfg in (bt.Config("rate", prior=1.0), bt.Config("count", kind="count", prior=1.0),
                    bt.Config("section", unit="section")):
            a = bt.fit(bt.in_window(records, train_w), train_w, census, cfg)
            b = bt.fit(bt.in_window(records + extra, train_w), train_w, census, cfg)
            self.assertEqual(a.scores, b.scores)
            self.assertEqual(a.month_weights, b.month_weights)

    def test_windows_do_not_overlap(self):
        for train_w, test_w in list(bt.splits().values()) + list(bt.kfold_splits().values()):
            self.assertFalse(set(train_w) & set(test_w))


class MonthFixTest(unittest.TestCase):
    def test_missing_jan_to_mar_is_corrected(self):
        # 月による差がない架空データ。2019年1〜3月の欠損を補正すれば1〜3月の係数も 1 前後になる
        census, _, records = synthetic(seed=2, n=300, month_shape=[1.0] * 12)
        w = bt.ALL_MONTHS
        fixed = bt.month_weights(records, w, fix=True)
        raw = bt.month_weights(records, w, fix=False)
        self.assertAlmostEqual(fixed[1], 1.0, delta=0.08)
        self.assertLess(raw[1], 0.9)


if __name__ == "__main__":
    unittest.main()
