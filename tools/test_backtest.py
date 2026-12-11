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


def synthetic(seed: int = 0, n: int = 400, month_shape=None):
    """区間 = マスが1対1の架空の道内。1台あたりの衝突しやすさ r_z を正解として決めて記録を作る。"""
    rng = random.Random(seed)
    census, truth = {}, {}
    for i in range(n):
        sec = f"{i:011d}"
        census[sec] = (rng.lognormvariate(math.log(6000), 0.8), 1.0)
        truth[sec] = rng.lognormvariate(0, 1.0)
    shape = month_shape or [0.5, 0.4, 0.5, 0.7, 1.0, 1.2, 1.0, 1.0, 1.1, 1.8, 1.6, 1.2]
    scale = 2.5e-5  # 件/（台・月）
    records = []
    for y, m in bt.ALL_MONTHS:
        for sec, (traffic, _) in census.items():
            lam = truth[sec] * traffic * scale * shape[m - 1]
            for _ in range(poisson(rng, lam)):
                records.append((y, m, "M" + sec, sec))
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
        for name in ("rate", "count", "random", "section"):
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


class LeakTest(unittest.TestCase):
    def test_test_period_does_not_change_fit(self):
        census, _, records = synthetic(seed=1, n=100)
        train_w, _ = bt.splits()["main: 〜2022 → 2023-24"]
        # 検証期間に大量の記録を足しても、学習期間だけで作った式は変わらない
        extra = [(2023, 10, "M" + sec, sec) for sec in list(census)[:20] for _ in range(50)]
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
