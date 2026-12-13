#!/usr/bin/env python3
"""リザバー計算（エコーステートネットワーク, ESN）で危険度を作れるかを試すバックテスト。

    python3 tools/reservoir.py data/raw/20261112_発生状況_北海道.csv --census data/raw/kasyo01.csv

backtest.py と同じ分割・同じ物差し（C@S、逸脱度、今の式とのブートストラップ差）で、
次の式を今の式と比べる。numpy が要る。

A. 区域ごとのESN：区域ごとの月次件数の系列を、全区域で共通のランダムなリザバーに流し、
   ある月までの状態から「その後12か月の件数」をポアソン回帰で読み出す（読み出しは全区域共通）。
   区域の倍率 r_z をこれで置き換え、月係数は今の式と同じ。
   - A1 純ESN：入力は件数の系列だけ（台キロは読み出しのオフセット）
   - A2 ESN＋累積率：読み出しに「その月までの件数÷台キロ（寄せ0.5件）」の対数も足す
   - A0 比較用：A2 からリザバーを抜いたもの（累積率と定数だけの読み出し）。
     A2 と A0 の差がリザバーの効き目
B. 道全体のESN：道全体の月次件数の系列をリザバーに流して次の月を予想し、
   検証期間の月係数をその予想で置き換える。区域の倍率は寄せ0.5件の式のまま。

学習の材料は学習期間の月だけ。検証期間の月はリザバーの入力から隠す（入力0＋隠しフラグ1）。
年のk分割では、検証年の直前の月の状態から読む（2019年が検証のときは前がないので、
データの最後の月の状態を使う）。出力は集計値だけ。
"""
from __future__ import annotations

import argparse
import math
import os
import sys
from collections import Counter
from dataclasses import dataclass

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import backtest as bt  # noqa: E402

PRIOR = 0.5
HORIZON = 12  # 読み出しで当てる先の月数
WARMUP = 12  # 読み出しの学習に使う最初の月（それより前は状態がまだ育っていない）


@dataclass(frozen=True)
class EsnSpec:
    name: str
    mode: str  # zone_pure / zone_cum / zone_none / global
    n: int = 100  # リザバーの大きさ
    rho: float = 0.9  # スペクトル半径
    leak: float = 0.3
    in_scale: float = 0.5
    ridge: float = 1.0
    seed: int = 0


def reservoir(spec: EsnSpec, n_in: int) -> tuple[np.ndarray, np.ndarray]:
    rng = np.random.default_rng(spec.seed)
    w = rng.normal(size=(spec.n, spec.n)) * (rng.random((spec.n, spec.n)) < 0.1)
    eig = max(abs(np.linalg.eigvals(w))) if spec.n else 1.0
    w = w * (spec.rho / eig) if eig else w
    w_in = rng.uniform(-spec.in_scale, spec.in_scale, size=(spec.n, n_in))
    return w, w_in


def run_reservoir(spec: EsnSpec, inputs: np.ndarray) -> np.ndarray:
    """inputs: (時刻, 系列, 入力) → 各時刻の状態 (時刻, 系列, n)。"""
    t_len, n_series, n_in = inputs.shape
    w, w_in = reservoir(spec, n_in)
    x = np.zeros((n_series, spec.n))
    out = np.zeros((t_len, n_series, spec.n))
    for t in range(t_len):
        pre = inputs[t] @ w_in.T + x @ w.T
        x = (1 - spec.leak) * x + spec.leak * np.tanh(pre)
        out[t] = x
    return out


def poisson_ridge(x: np.ndarray, y: np.ndarray, offset: np.ndarray, ridge: float, iters: int = 30) -> np.ndarray:
    """ポアソン回帰（対数リンク・オフセットつき）をリッジ付きのニュートン法で解く。1列目は定数で罰しない。"""
    p = x.shape[1]
    beta = np.zeros(p)
    beta[0] = math.log(max(y.sum(), 1e-9) / np.exp(offset).sum())
    pen = np.full(p, ridge)
    pen[0] = 0.0
    for _ in range(iters):
        eta = np.clip(x @ beta + offset, -30, 30)
        mu = np.exp(eta)
        grad = x.T @ (y - mu) - pen * beta
        hess = (x * mu[:, None]).T @ x + np.diag(pen)
        step = np.linalg.solve(hess, grad)
        beta += step
        if np.max(np.abs(step)) < 1e-6:
            break
    return beta


def month_index() -> dict[tuple[int, int], int]:
    return {ym: i for i, ym in enumerate(bt.ALL_MONTHS)}


def seasonal(t_len: int) -> np.ndarray:
    m = np.array([ym[1] for ym in bt.ALL_MONTHS[:t_len]])
    return np.stack([np.sin(2 * np.pi * m / 12), np.cos(2 * np.pi * m / 12)], axis=1)


def origin_for(window: bt.Window, test_w: bt.Window) -> int:
    """検証期間の予想に使う状態の時刻（検証期間の直前の月。なければデータの最後の月）。"""
    idx = month_index()
    first = idx[test_w[0]]
    return first - 1 if first > 0 else len(bt.ALL_MONTHS) - 1


def fit_zone_esn(train: list[bt.Record], window: bt.Window, test_w: bt.Window, census: dict,
                 spec: EsnSpec) -> bt.Model:
    base = bt.fit(train, window, census, bt.Config("base", prior=PRIOR))
    zones = sorted(base.vkm_year)
    zpos = {z: i for i, z in enumerate(zones)}
    idx = month_index()
    t_len = len(bt.ALL_MONTHS)
    observed = np.zeros(t_len, dtype=bool)
    for ym in window:
        observed[idx[ym]] = True

    counts = np.zeros((t_len, len(zones)))
    for r in train:
        z = bt.zone_of(r, "mesh")
        if z in zpos:
            counts[idx[(r[0], r[1])], zpos[z]] += 1
    vkm_month = np.array([base.vkm_year[z] for z in zones]) / 12  # 区域ごとの月の台キロ
    exposure = sum(t * length * bt.DAYS for t, length in census.values())  # 道内国道の年間台キロ
    n_obs_total = sum(1 for r in train if r[3])
    baseline = n_obs_total / (exposure * len(window) / 12)

    # 累積率（その月までに観測できた月だけで）
    obs_f = observed.astype(float)
    cum_k = np.cumsum(counts, axis=0)
    cum_e = np.cumsum(obs_f)[:, None] * vkm_month[None, :]
    cum_rate = np.log((cum_k + PRIOR) / (cum_e + PRIOR / baseline) / baseline)

    # 入力：log1p(件数)、件数>0、季節(sin,cos)、隠しフラグ、定数
    season = seasonal(t_len)
    mask = (~observed).astype(float)
    inp = np.zeros((t_len, len(zones), 6))
    inp[:, :, 0] = np.log1p(counts) * obs_f[:, None]
    inp[:, :, 1] = (counts > 0) * obs_f[:, None]
    inp[:, :, 2] = season[:, 0:1]
    inp[:, :, 3] = season[:, 1:2]
    inp[:, :, 4] = mask[:, None]
    inp[:, :, 5] = 1.0
    states = run_reservoir(spec, inp) if spec.mode != "zone_none" else np.zeros((t_len, len(zones), 0))

    def features(t: int) -> np.ndarray:
        cols = [np.ones((len(zones), 1)), states[t]]
        if spec.mode in ("zone_cum", "zone_none"):
            cols.append(cum_rate[t][:, None])
        return np.concatenate(cols, axis=1)

    # 学習の行：時刻 t（観測月）から先 HORIZON か月がすべて観測月のもの
    xs, ys, offs = [], [], []
    for t in range(WARMUP, t_len - HORIZON):
        if not observed[t] or not observed[t + 1:t + 1 + HORIZON].all():
            continue
        xs.append(features(t))
        ys.append(counts[t + 1:t + 1 + HORIZON].sum(axis=0))
        offs.append(np.log(vkm_month * HORIZON))
    if not xs:  # 学習期間が短すぎる
        return base
    x, y, off = np.concatenate(xs), np.concatenate(ys), np.concatenate(offs)
    sd = x.std(axis=0)
    sd[0] = 1.0
    sd[sd == 0] = 1.0
    beta = poisson_ridge(x / sd, y, off, spec.ridge * len(y) / 1000)

    t0 = origin_for(window, test_w)
    rate = np.exp(np.clip((features(t0) / sd) @ beta, -30, 30))  # 件/台キロ（年平均の月係数1として）
    scores = {z: float(rate[i] / baseline) for i, z in enumerate(zones)}
    rate_per_vkm = {z: float(rate[i]) for i, z in enumerate(zones)}
    return bt.Model(bt.Config(spec.name, prior=PRIOR), scores, base.vkm_year, base.month_weights,
                    rate_per_vkm, {}, base.zone_section, base.new_rate)


def fit_global_esn(train: list[bt.Record], window: bt.Window, test_w: bt.Window, census: dict,
                   spec: EsnSpec) -> bt.Model:
    base = bt.fit(train, window, census, bt.Config("base", prior=PRIOR))
    idx = month_index()
    t_len = len(bt.ALL_MONTHS)
    observed = np.zeros(t_len, dtype=bool)
    for ym in window:
        observed[idx[ym]] = True
    g = np.zeros(t_len)
    for r in train:
        g[idx[(r[0], r[1])]] += 1
    lg = np.log1p(g)
    mu, sd = lg[observed].mean(), lg[observed].std() or 1.0
    z = (lg - mu) / sd
    season = seasonal(t_len)

    # 1つの系列。観測月は実際の値、隠した月は自分の予想を入力に戻す（自走）
    w, w_in = reservoir(spec, 4)
    feats, preds = [], np.zeros(t_len)
    x = np.zeros(spec.n)
    # まず観測月だけで読み出しを学習（教師強制）
    states = np.zeros((t_len, spec.n))
    for t in range(t_len):
        u = np.array([z[t] if observed[t] else 0.0, season[t, 0], season[t, 1], 0.0 if observed[t] else 1.0])
        x = (1 - spec.leak) * x + spec.leak * np.tanh(w_in @ u + w @ x)
        states[t] = x
    rows = [t for t in range(WARMUP, t_len - 1) if observed[t] and observed[t + 1]]
    target_season = season[[t + 1 for t in rows]]
    a = np.concatenate([np.ones((len(rows), 1)), states[rows], target_season], axis=1)
    b = z[[t + 1 for t in rows]]
    pen = np.eye(a.shape[1]) * spec.ridge
    pen[0, 0] = 0
    wout = np.linalg.solve(a.T @ a + pen, a.T @ b)

    # 次に、隠した月は予想を入力に戻して走らせ直す
    x = np.zeros(spec.n)
    prev = 0.0
    for t in range(t_len):
        if t > 0:
            f = np.concatenate([[1.0], x, season[t]])
            preds[t] = f @ wout
        val = z[t] if observed[t] else preds[t]
        u = np.array([val, season[t, 0], season[t, 1], 0.0])
        x = (1 - spec.leak) * x + spec.leak * np.tanh(w_in @ u + w @ x)
        prev = val
    del prev, feats

    # 検証期間の月ごとの予想件数 → 月係数（平均1）
    level = np.expm1(preds * sd + mu).clip(min=0.1)
    per_month = [0.0] * 12
    n_month = Counter()
    for ym in test_w:
        per_month[ym[1] - 1] += level[idx[ym]]
        n_month[ym[1]] += 1
    vals = [per_month[m] / n_month[m + 1] if n_month[m + 1] else None for m in range(12)]
    seen = [v for v in vals if v is not None]
    mean = sum(seen) / len(seen)
    weights = [v / mean if v is not None else 1.0 for v in vals]
    # 逸脱度の合計は件数を合わせるので、月係数の平均が1でも問題ない
    return bt.Model(bt.Config(spec.name, prior=PRIOR), base.scores, base.vkm_year, weights,
                    base.rate_per_vkm, {}, base.zone_section, base.new_rate)


def esn_specs() -> list[EsnSpec]:
    return [
        EsnSpec("A1 純ESN（区域の件数の系列だけ）", "zone_pure"),
        EsnSpec("A2 ESN＋累積率", "zone_cum"),
        EsnSpec("A2 ESN＋累積率（別の乱数）", "zone_cum", seed=1),
        EsnSpec("A2 ESN＋累積率（記憶長め leak0.1）", "zone_cum", leak=0.1),
        EsnSpec("A0 累積率だけ（リザバーなし）", "zone_none", n=0),
        EsnSpec("B 道全体ESNで月係数", "global", n=50),
    ]


def baseline_configs() -> list[bt.Config]:
    return [
        bt.Config("今の式（寄せ2件）", prior=2.0),
        bt.Config("寄せ0.5件", prior=0.5),
        bt.Config("国道1km区間（寄せ0.5件）", unit="km", prior=0.5),
        bt.Config("でたらめ（区間単位）", kind="random", unit="section"),
        bt.Config("満点（検証期間の答え）", kind="oracle"),
    ]


def run_split(records, census, train_w, test_w) -> list[bt.Evaluation]:
    train = bt.in_window(records, train_w)
    test = bt.in_window(records, test_w)
    evals = bt.run_split(records, census, train_w, test_w, baseline_configs())
    for spec in esn_specs():
        fitter = fit_global_esn if spec.mode == "global" else fit_zone_esn
        evals.append(bt.evaluate(fitter(train, train_w, test_w, census, spec), test, test_w, census))
    return evals


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("csv")
    ap.add_argument("--census", required=True)
    ap.add_argument("--encoding", default="cp932")
    ap.add_argument("--species", default="シカ")
    ap.add_argument("--road-type", default="一般国道")
    ap.add_argument("--bootstrap", type=int, default=300)
    args = ap.parse_args()
    census = bt.load_census(args.census, args.encoding)
    records, skipped = bt.load_records(args.csv, census, args.encoding, args.species, args.road_type)
    print(f"# リザバー計算のバックテスト\n\nシカ・一般国道 {len(records)}件（読めなかった行 {skipped}件）")
    configs = baseline_configs() + [bt.Config(s.name) for s in esn_specs()]
    roll = {}
    for name, (train_w, test_w) in bt.splits().items():
        evals = run_split(records, census, train_w, test_w)
        if name.startswith("main"):
            boot = bt.bootstrap(evals, 0.05, args.bootstrap, 0) if args.bootstrap else None
            bt.print_main(name, evals, boot)
        else:
            roll[name] = evals
    bt.print_compact("期間をずらした検証（過去 → 次の1年）", roll, configs)
    kfold = {name: run_split(records, census, tr, te) for name, (tr, te) in bt.kfold_splits().items()}
    bt.print_compact("補助：年ごとのk分割", kfold, configs)


if __name__ == "__main__":
    main()
