#!/usr/bin/env python3
"""危険度の評価式を数字で比べるバックテスト（Issue #9）。

    python3 tools/backtest.py data/raw/20261112_発生状況_北海道.csv --census data/raw/kasyo01.csv

過去の期間（学習期間）のデータだけで危険度を作り、その後の期間（検証期間）のシカの記録が
警告区域にどれだけ入ったかを測る。道内平均・月係数・寄せ補正の強さはすべて学習期間だけで決める。

物差し
- 危険度 s(z,m) = r_z × w_m（気象は 1.0）。警告区域 A_m(θ) = { z : s(z,m) ≥ θ }
- 捕捉率 C：検証期間の記録のうち、警告区域で起きた割合。学習期間に記録がなかった区域の
  記録も分母に入れる
- 警告の量 S：警告区域の台キロ ÷ 道内国道の台キロ（同じ期間）。区域の数ではなく台キロで数える
- リフト L = C ÷ S。でたらめなら L ≈ 1
- 同じ S で C を比べれば、倍率の目盛りが違う式どうしも比べられる（C@5% など）
- 件数の当てはまり：区域×月ごとの予想件数を検証期間の合計件数にそろえたうえでの
  ポアソン逸脱度（小さいほどよい）。しきい値を使わずに「どこに多く起きるか」の当たり方を比べる。
  同じ区域の集合どうしでしか比べられない（区間単位の式とは比べない）

区域の単位
- mesh：今のアプリと同じ約1kmのマス（JIS 3次メッシュ）。学習期間に記録があり、区間番号で
  交通量が分かるマスだけが警告の対象になる。道路長は1kmとみなす（--road-length を渡すと、
  実際の道路長を使う式も並べる。#12）
- section：交通調査基本区間（#12 の比較用）。延長と交通量はセンサスの値をそのまま使う

ロードキルの元データは再配布できないため、出力は集計値だけにしている。標準ライブラリだけで動く。
"""
from __future__ import annotations

import argparse
import bisect
import csv
import json
import math
import os
import random
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass, field

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_zones import SECTION, VKM, load_census, load_road_length, mesh3, months_between, zone_length  # noqa: E402
from build_zones import month_weights as observed_month_weights  # noqa: E402

DAYS = 365

# (年, 月, メッシュ, 区間番号)。区間番号はセンサスにない場合は ""。
Record = tuple[int, int, str, str]
Window = list[tuple[int, int]]  # (年, 月) の並び


DATA_START = (2019, 4)
DATA_END = (2024, 12)
ALL_MONTHS = months_between(DATA_START, DATA_END)


def load_records(path: str, census: dict, encoding: str, species: str, road_type: str) -> tuple[list[Record], int]:
    records: list[Record] = []
    skipped = 0
    with open(path, encoding=encoding, newline="") as fp:
        for row in csv.DictReader(fp):
            if species not in row["動物種"] or row["道路種別"] != road_type:
                continue
            try:
                lat, lon = float(row["緯度"]), float(row["経度"])
                year, month = int(row["年"]), int(row["月"])
            except ValueError:
                skipped += 1
                continue
            sec = row[SECTION].strip()
            records.append((year, month, mesh3(lat, lon), sec if sec in census else ""))
    return records, skipped


def in_window(records: list[Record], window: Window) -> list[Record]:
    keep = set(window)
    return [r for r in records if (r[0], r[1]) in keep]


# --------------------------------------------------------------------------- 式（モデル）


@dataclass(frozen=True)
class Config:
    name: str
    kind: str = "rate"  # rate=件数÷台キロ / count=件数だけ / random=でたらめ / oracle=検証期間の答え
    unit: str = "mesh"  # mesh / section
    prior: float = 2.0  # 平均に寄せる強さ（件）
    month_fix: bool = True  # 1〜3月の欠損を補正する（#11）。False は今の build_zones.py と同じ
    road_length: bool = False  # マスの道路延長に実際の長さ（--road-length）を使う（#12）
    seed: int = 0


@dataclass
class Model:
    config: Config
    scores: dict[str, float]  # 区域 → r_z（道内平均に対する倍率）
    vkm_year: dict[str, float]  # 区域 → 年間台キロ
    month_weights: list[float]
    rate_per_vkm: dict[str, float] = field(default_factory=dict)  # 区域 → 予想件数/台キロ（逸脱度用）


def zone_of(record: Record, unit: str) -> str:
    return record[2] if unit == "mesh" else record[3]


def mesh_traffic(train: list[Record], census: dict) -> dict[str, float]:
    """学習期間の記録から、マス → 24時間交通量（マス内で件数の最も多い区間の値）。"""
    sections: dict[str, Counter] = defaultdict(Counter)
    for _, _, mesh, sec in train:
        if sec:
            sections[mesh][sec] += 1
    return {mesh: census[c.most_common(1)[0][0]][0] for mesh, c in sections.items()}


def month_weights(train: list[Record], window: Window, fix: bool) -> list[float]:
    counts = [0.0] * 12
    for _, m, _, _ in train:
        counts[m - 1] += 1
    if fix:
        return observed_month_weights(counts, window)  # build_zones.py と同じ（#11）
    smoothed = [c + 1 for c in counts]
    mean = sum(smoothed) / 12
    return [c / mean for c in smoothed]


def period_years(window: Window, fix: bool) -> float:
    if fix:
        return len(window) / 12
    years = {y for y, _ in window}
    return max(years) - min(years) + 1  # 今の build_zones.py と同じ数え方


def fit(train: list[Record], window: Window, census: dict, cfg: Config,
        lengths: dict[str, float] | None = None, min_km: float = 0.2, max_km: float = 1.5) -> Model:
    """学習期間の記録だけから式を作る。検証期間のデータはここには渡さない。"""
    n_years = period_years(window, cfg.month_fix)
    weights = month_weights(train, window, cfg.month_fix)

    if cfg.unit == "mesh":
        traffic = mesh_traffic(train, census)
        table = lengths if cfg.road_length else {}
        vkm_year = {z: t * DAYS * zone_length(table or {}, z, min_km, max_km) for z, t in traffic.items()}
    else:
        vkm_year = {sec: t * length * DAYS for sec, (t, length) in census.items()}
    kills = Counter(zone_of(r, cfg.unit) for r in train)

    scores: dict[str, float] = {}
    rate_per_vkm: dict[str, float] = {}
    if cfg.kind == "rate":
        exposure = sum(t * length * DAYS * n_years for t, length in census.values())
        baseline = sum(1 for r in train if r[3]) / exposure  # 件/台キロ（道内国道平均）
        for z, v in vkm_year.items():
            e = v * n_years
            rate = (kills[z] + cfg.prior) / (e + cfg.prior / baseline)
            scores[z] = rate / baseline
            rate_per_vkm[z] = rate
    elif cfg.kind == "count":
        mean = sum(kills[z] for z in vkm_year) / (len(vkm_year) * n_years)  # 件/区域/年
        for z, v in vkm_year.items():
            per_year = (kills[z] + cfg.prior) / (n_years + cfg.prior / mean)
            scores[z] = per_year / mean
            rate_per_vkm[z] = per_year / v
    elif cfg.kind in ("random", "oracle"):
        pass  # evaluate() で区域×月ごとに作る
    else:
        raise ValueError(cfg.kind)
    return Model(cfg, scores, vkm_year, weights, rate_per_vkm)


# --------------------------------------------------------------------------- 評価


@dataclass
class Item:
    zone: str
    month: int
    score: float
    vkm: float  # 検証期間のこの月の台キロ（その月が何回あるか込み）
    y: int  # 検証期間の件数
    mu: float  # 予想件数（そろえる前）


@dataclass
class Curve:
    s: list[float]  # 警告の量（累積、0 始まり）
    c: list[float]  # 捕捉率（累積、0 始まり）
    scores: list[float]  # 各点を作ったしきい値

    def capture_at(self, share: float) -> float:
        """警告の量が share のときの捕捉率。同点の区域は順番がでたらめとして線形に補う。"""
        if share >= self.s[-1]:
            return self.c[-1]
        i = bisect.bisect_right(self.s, share)
        s0, s1, c0, c1 = self.s[i - 1], self.s[i], self.c[i - 1], self.c[i]
        return c0 + (c1 - c0) * (share - s0) / (s1 - s0) if s1 > s0 else c1


@dataclass
class Evaluation:
    model: Model
    items: list[Item]
    curve: Curve
    n_test: int
    total_vkm: float
    test_window: Window
    record_items: list[int | None]  # 検証期間の各記録 → items の添字（対象外は None）


def evaluate(model: Model, test: list[Record], window: Window, census: dict) -> Evaluation:
    cfg = model.config
    month_n = Counter(m for _, m in window)
    total_vkm = sum(t * length * DAYS for t, length in census.values()) * len(window) / 12

    y: Counter = Counter((zone_of(r, cfg.unit), r[1]) for r in test)
    items: list[Item] = []
    index: dict[tuple[str, int], int] = {}
    rng = random.Random(cfg.seed)
    for z, v_year in sorted(model.vkm_year.items()):
        for m, n in sorted(month_n.items()):
            vkm = v_year * n / 12
            count = y.get((z, m), 0)
            if cfg.kind == "oracle":
                score = count / vkm
            elif cfg.kind == "random":
                score = rng.random()
            else:
                score = model.scores[z] * model.month_weights[m - 1]
            mu = model.rate_per_vkm.get(z, 0.0) * vkm * model.month_weights[m - 1]
            index[(z, m)] = len(items)
            items.append(Item(z, m, score, vkm, count, mu))

    record_items = [index.get((zone_of(r, cfg.unit), r[1])) for r in test]
    curve = build_curve(items, len(test), total_vkm)
    return Evaluation(model, items, curve, len(test), total_vkm, window, record_items)


def build_curve(items: list[Item], n_test: int, total_vkm: float) -> Curve:
    groups: dict[float, list[float]] = defaultdict(lambda: [0.0, 0.0])
    for it in items:
        g = groups[it.score]
        g[0] += it.vkm
        g[1] += it.y
    s, c, th = [0.0], [0.0], [math.inf]
    for score in sorted(groups, reverse=True):
        vkm, yy = groups[score]
        s.append(s[-1] + vkm / total_vkm)
        c.append(c[-1] + (yy / n_test if n_test else 0.0))
        th.append(score)
    return Curve(s, c, th)


def at_threshold(ev: Evaluation, theta: float) -> dict:
    alerted = [it for it in ev.items if it.score >= theta]
    s = sum(it.vkm for it in alerted) / ev.total_vkm
    c = sum(it.y for it in alerted) / ev.n_test if ev.n_test else 0.0
    oct_zones = sum(1 for it in alerted if it.month == 10)
    return {"theta": theta, "S": s, "C": c, "L": c / s if s else None, "octZones": oct_zones}


def deviance(ev: Evaluation) -> float | None:
    """件数の合計をそろえたうえでのポアソン逸脱度（区域×月）。"""
    total_mu = sum(it.mu for it in ev.items)
    total_y = sum(it.y for it in ev.items)
    if total_mu <= 0 or total_y == 0:
        return None
    k = total_y / total_mu
    d = 0.0
    for it in ev.items:
        mu = it.mu * k
        if it.y:
            if mu <= 0:
                return math.inf
            d += it.y * math.log(it.y / mu) - (it.y - mu)
        else:
            d += mu
    return 2 * d


def capture_fractions(ev: Evaluation, share: float) -> list[float]:
    """警告の量 share のとき、各 item のうち警告に入る割合（境目の同点グループは按分）。"""
    curve = ev.curve
    i = bisect.bisect_right(curve.s, share)
    if share >= curve.s[-1]:
        cut, frac = -math.inf, 1.0
    else:
        s0, s1 = curve.s[i - 1], curve.s[i]
        cut = curve.scores[i]
        frac = (share - s0) / (s1 - s0) if s1 > s0 else 1.0
    return [1.0 if it.score > cut else (frac if it.score == cut else 0.0) for it in ev.items]


SHARES = (0.01, 0.02, 0.05, 0.10, 0.20)
THRESHOLDS = (3.0, 6.0, 12.0)


def summarize(ev: Evaluation) -> dict:
    cfg = ev.model.config
    out = {
        "name": cfg.name,
        "kind": cfg.kind,
        "unit": cfg.unit,
        "prior": cfg.prior,
        "monthFix": cfg.month_fix,
        "zones": len(ev.model.vkm_year),
        "nTest": ev.n_test,
        "capturable": sum(1 for i in ev.record_items if i is not None) / ev.n_test if ev.n_test else 0.0,
        "C@S": {f"{s:.0%}": ev.curve.capture_at(s) for s in SHARES},
        "deviance": deviance(ev) if cfg.kind in ("rate", "count") else None,
    }
    if cfg.kind == "rate":
        out["thresholds"] = [at_threshold(ev, t) for t in THRESHOLDS]
    return out


def bootstrap(evals: list[Evaluation], share: float, b: int, ref: int, seed: int = 1) -> list[dict]:
    """検証期間の記録を復元抽出して、C@share の 95% 区間と、基準の式との差の 95% 区間を出す。"""
    n = evals[0].n_test
    per_record = []
    for ev in evals:
        frac = capture_fractions(ev, share)
        per_record.append([frac[i] if i is not None else 0.0 for i in ev.record_items])
    rng = random.Random(seed)
    samples = [[0.0] * b for _ in evals]
    for k in range(b):
        idx = [rng.randrange(n) for _ in range(n)]
        for j, pr in enumerate(per_record):
            samples[j][k] = sum(pr[i] for i in idx) / n

    def ci(xs: list[float]) -> tuple[float, float]:
        xs = sorted(xs)
        return xs[int(0.025 * (b - 1))], xs[int(0.975 * (b - 1))]

    out = []
    for j, ev in enumerate(evals):
        diff = [samples[j][k] - samples[ref][k] for k in range(b)]
        out.append({"name": ev.model.config.name, "ci": ci(samples[j]), "diffVsRef": ci(diff)})
    return out


# --------------------------------------------------------------------------- 実行


def run_split(records: list[Record], census: dict, train_w: Window, test_w: Window,
              configs: list[Config], lengths: dict[str, float] | None = None,
              min_km: float = 0.2, max_km: float = 1.5) -> list[Evaluation]:
    train = in_window(records, train_w)
    test = in_window(records, test_w)
    return [evaluate(fit(train, train_w, census, cfg, lengths, min_km, max_km), test, test_w, census) for cfg in configs]


def default_configs(with_length: bool = False) -> list[Config]:
    extra = [
        Config("実際の道路長（寄せ1件）", prior=1.0, road_length=True),
        Config("実際の道路長（寄せ0.5件）", prior=0.5, road_length=True),
    ] if with_length else []
    return [
        Config("今の式（寄せ2件・欠損補正なし）", prior=2.0, month_fix=False),
        Config("寄せ0.5件", prior=0.5),
        Config("寄せ1件", prior=1.0),
        Config("寄せ2件", prior=2.0),
        Config("寄せ4件", prior=4.0),
        Config("交通量なし（寄せ1件）", kind="count", prior=1.0),
        *extra,
        Config("区間単位（寄せ1件）", unit="section", prior=1.0),
        Config("前の期間の件数そのまま", kind="count", prior=0.0),
        Config("でたらめ（区間単位）", kind="random", unit="section"),
        Config("満点（検証期間の答え）", kind="oracle"),
    ]


def splits() -> dict[str, tuple[Window, Window]]:
    out = {"main: 〜2022 → 2023-24": (months_between(DATA_START, (2022, 12)), months_between((2023, 1), DATA_END))}
    for last in (2021, 2022, 2023):
        out[f"roll: 〜{last} → {last + 1}"] = (months_between(DATA_START, (last, 12)),
                                               months_between((last + 1, 1), (last + 1, 12)))
    return out


def kfold_splits() -> dict[str, tuple[Window, Window]]:
    out = {}
    for year in range(DATA_START[0], DATA_END[0] + 1):
        test = [ym for ym in ALL_MONTHS if ym[0] == year]
        train = [ym for ym in ALL_MONTHS if ym[0] != year]
        out[f"kfold: {year}"] = (train, test)
    return out


def pct(x: float | None) -> str:
    return "-" if x is None else f"{x * 100:.1f}%"


def print_main(name: str, evals: list[Evaluation], boot: list[dict] | None) -> None:
    print(f"\n## {name}\n")
    sums = [summarize(ev) for ev in evals]
    print(f"検証期間の記録 {sums[0]['nTest']}件\n")
    head = "| 式 | 対象区域 | 入りうる記録 | " + " | ".join(f"C@{k}" for k in sums[0]["C@S"]) + " | L@5% | 逸脱度 |"
    if boot:
        head += " C@5% 95%区間 | 今の式との差 95%区間 |"
    print(head)
    print("|" + "---|" * (head.count("|") - 1))
    for j, s in enumerate(sums):
        row = (f"| {s['name']} | {s['zones']} | {pct(s['capturable'])} | "
               + " | ".join(pct(v) for v in s["C@S"].values())
               + f" | {s['C@S']['5%'] / 0.05:.2f} | "
               + ("-" if s["deviance"] is None else f"{s['deviance']:.0f}") + " |")
        if boot:
            lo, hi = boot[j]["ci"]
            dlo, dhi = boot[j]["diffVsRef"]
            row += f" {pct(lo)}〜{pct(hi)} | {dlo * 100:+.1f}〜{dhi * 100:+.1f}pt |"
        print(row)
    print("\nしきい値ごと（倍率の式のみ。区域数は10月に警告対象になる区域の数）\n")
    print("| 式 | θ | 警告の量 S | 捕捉率 C | L | 10月の区域数 |")
    print("|---|---|---|---|---|---|")
    for s in sums:
        for t in s.get("thresholds", []):
            lift = "-" if t["L"] is None else f"{t['L']:.2f}"
            print(f"| {s['name']} | {t['theta']:g} | {pct(t['S'])} | {pct(t['C'])} | {lift} | {t['octZones']} |")


def print_compact(title: str, results: dict[str, list[Evaluation]], configs: list[Config]) -> None:
    print(f"\n## {title}\n")
    names = list(results)
    print("C@5% / 逸脱度（同じ単位の式の中で比べる）\n")
    print("| 式 | " + " | ".join(names) + " |")
    print("|---|" + "---|" * len(names))
    for j, cfg in enumerate(configs):
        cells = []
        for n in names:
            s = summarize(results[n][j])
            dev = "" if s["deviance"] is None else f" / {s['deviance']:.0f}"
            cells.append(f"{pct(s['C@S']['5%'])}{dev}")
        print(f"| {cfg.name} | " + " | ".join(cells) + " |")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("csv", help="ロードキルデータ")
    ap.add_argument("--census", required=True, help="センサス箇所別基本表（kasyo01.csv）")
    ap.add_argument("--encoding", default="cp932")
    ap.add_argument("--species", default="シカ")
    ap.add_argument("--road-type", default="一般国道")
    ap.add_argument("--bootstrap", type=int, default=300, help="ブートストラップの回数（0で省略）")
    ap.add_argument("--json", help="集計値を JSON でも書き出す")
    ap.add_argument("--road-length", help="マスごとの国道の長さ（road_length.py の出力、#12）")
    ap.add_argument("--min-length", type=float, default=0.2, help="道路延長の下限（km）")
    ap.add_argument("--max-length", type=float, default=1.5, help="道路延長の上限（km）")
    args = ap.parse_args()
    lengths = load_road_length(args.road_length)

    census = load_census(args.census, args.encoding)
    records, skipped = load_records(args.csv, census, args.encoding, args.species, args.road_type)
    print(f"# バックテスト結果\n\nシカ・一般国道 {len(records)}件（読めなかった行 {skipped}件）、"
          f"センサス一般国道 {len(census)}区間")

    configs = default_configs(bool(lengths))
    ref = 0
    out_json: dict = {}
    roll: dict[str, list[Evaluation]] = {}
    for name, (train_w, test_w) in splits().items():
        evals = run_split(records, census, train_w, test_w, configs, lengths, args.min_length, args.max_length)
        if name.startswith("main"):
            boot = bootstrap(evals, 0.05, args.bootstrap, ref) if args.bootstrap else None
            print_main(name, evals, boot)
            out_json[name] = {"summary": [summarize(ev) for ev in evals], "bootstrap": boot}
        else:
            roll[name] = evals
            out_json[name] = {"summary": [summarize(ev) for ev in evals]}
    print_compact("期間をずらした検証（過去 → 次の1年）", roll, configs)

    kfold: dict[str, list[Evaluation]] = {}
    for name, (train_w, test_w) in kfold_splits().items():
        kfold[name] = run_split(records, census, train_w, test_w, configs, lengths, args.min_length, args.max_length)
        out_json[name] = {"summary": [summarize(ev) for ev in kfold[name]]}
    print_compact("補助：年ごとのk分割（1年をテスト、残り5年で作る）", kfold, configs)

    if args.json:
        with open(args.json, "w", encoding="utf-8") as fp:
            json.dump(out_json, fp, ensure_ascii=False, indent=1)


if __name__ == "__main__":
    main()
