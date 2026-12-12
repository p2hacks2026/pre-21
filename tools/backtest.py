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
- 全区間の逸脱度：予想件数を交通調査基本区間ごとに足して比べる。学習期間に記録のない道路にも
  「学習期間の最後の12か月に新しく記録が出た割合」から見積もった件数を割り当てるので、
  検証期間の記録をすべて採点に入れられ、区域の単位が違う式どうしも比べられる
- 上位の重なり：学習期間の式で上位（台キロで5%）の区域のうち、検証期間のデータだけで同じ作り方を
  した式でも上位に入る割合。危険な場所が期間をまたいで同じかを見る
- 順位相関：同じ2つの式で、両方にある区域の倍率のスピアマン順位相関

区域の単位
- mesh：今のアプリと同じ約1kmのマス（JIS 3次メッシュ）。学習期間に記録があり、区間番号で
  交通量が分かるマスだけが警告の対象になる。道路長は1kmとみなす（--road-length を渡すと、
  実際の道路長を使う式も並べる。#12）
- km：路線番号＋キロポストの1km区間。キロポストは道路に沿った距離なので道路長は実際に1km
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
from typing import NamedTuple

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_zones import SECTION, VKM, load_census, load_road_length, mesh3, months_between, zone_length  # noqa: E402
from build_zones import month_weights as observed_month_weights  # noqa: E402

DAYS = 365



class Record(NamedTuple):
    """シカの記録1件。区間番号はセンサスにない場合は ""。"""
    year: int
    month: int
    mesh: str
    section: str
    route: str = ""  # 路線番号（数字）
    kp: float | None = None  # キロポスト（km）
    day: int = 0
    lat: float = 0.0
    lon: float = 0.0
    region: str = ""  # 開発建設部（事務所等）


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
            try:
                kp = float(row["kp"])
            except (KeyError, ValueError):
                kp = None
            route = row.get("路線番号", "").strip()
            day = int(row["日"]) if row.get("日", "").strip().isdigit() else 0
            records.append(Record(year, month, mesh3(lat, lon), sec if sec in census else "",
                                  str(int(route)) if route.isdigit() else "", kp, day, lat, lon,
                                  row.get("事務所等", "").strip()))
    return records, skipped


def in_window(records: list[Record], window: Window) -> list[Record]:
    keep = set(window)
    return [r for r in records if (r[0], r[1]) in keep]


# --------------------------------------------------------------------------- 式（モデル）


@dataclass(frozen=True)
class Config:
    name: str
    kind: str = "rate"  # rate=件数÷台キロ / count=件数だけ / random=でたらめ / oracle=検証期間の答え
    unit: str = "mesh"  # mesh=約1kmマス / km=路線＋キロポスト1km区間 / section=交通調査基本区間
    prior: float = 2.0  # 平均に寄せる強さ（件）
    month_fix: bool = True  # 1〜3月の欠損を補正する（#11）。False は #11 より前の build_zones.py と同じ
    region_months: bool = False  # 月係数を開発建設部ごとに出す（全道の係数に寄せる）
    dedup: bool = False  # 学習期間の、同じ日・同じ地点の記録を1件にまとめる（#18）
    road_length: bool = False  # マスの道路延長に実際の長さ（--road-length）を使う（#12）
    seed: int = 0


@dataclass
class Model:
    config: Config
    scores: dict[str, float]  # 区域 → r_z（道内平均に対する倍率）
    vkm_year: dict[str, float]  # 区域 → 年間台キロ
    month_weights: list[float]
    rate_per_vkm: dict[str, float] = field(default_factory=dict)  # 区域 → 予想件数/台キロ（逸脱度用）
    zone_weights: dict[str, list[float]] = field(default_factory=dict)  # 区域ごとの月係数（ないときは全道）
    zone_section: dict[str, str] = field(default_factory=dict)  # 区域 → 交通調査基本区間
    new_rate: float = 0.0  # 学習期間に記録のない道路での件数/台キロ（全区間の採点用）

    def weight(self, zone: str, month: int) -> float:
        return self.zone_weights.get(zone, self.month_weights)[month - 1]


def zone_of(record: Record, unit: str) -> str:
    if unit == "mesh":
        return record[2]
    if unit == "section":
        return record[3]
    if unit == "km":
        r = record if isinstance(record, Record) else Record(*record)
        return f"{r.route}:{int(r.kp)}" if r.route and r.kp is not None and r.kp >= 0 else ""
    raise ValueError(unit)


def zone_sections(train: list[Record], unit: str) -> dict[str, str]:
    """学習期間の記録から、区域 → 区間番号（区域内で件数の最も多い区間）。"""
    if unit == "section":
        return {}
    sections: dict[str, Counter] = defaultdict(Counter)
    for r in train:
        z = zone_of(r, unit)
        if z and r[3]:
            sections[z][r[3]] += 1
    return {z: c.most_common(1)[0][0] for z, c in sections.items()}


def dedup(records: list[Record]) -> list[Record]:
    """同じ日・同じ地点（緯度経度）の記録を1件にまとめる。日のない記録はそのまま。"""
    seen, out = set(), []
    for r in records:
        r = r if isinstance(r, Record) else Record(*r)
        if r.day:
            key = (r.year, r.month, r.day, r.lat, r.lon)
            if key in seen:
                continue
            seen.add(key)
        out.append(r)
    return out


REGION_PSEUDO = 60.0  # 開発建設部ごとの月係数を全道の係数に寄せる強さ（件）


def region_weights(train: list[Record], window: Window, unit: str, fix: bool) -> dict[str, list[float]]:
    """区域 → その区域の開発建設部の月係数。件数の少ない開発建設部は全道の形に寄せる。"""
    total = [0.0] * 12
    by_region: dict[str, list[float]] = defaultdict(lambda: [0.0] * 12)
    zone_region: dict[str, Counter] = defaultdict(Counter)
    for r in train:
        r = r if isinstance(r, Record) else Record(*r)
        total[r.month - 1] += 1
        if r.region:
            by_region[r.region][r.month - 1] += 1
            zone_region[zone_of(r, unit)][r.region] += 1
    share = [t / sum(total) for t in total]
    weights = {}
    for region, counts in by_region.items():
        mixed = [c + REGION_PSEUDO * sh for c, sh in zip(counts, share)]
        weights[region] = month_weights_from(mixed, window, fix)
    return {z: weights[c.most_common(1)[0][0]] for z, c in zone_region.items() if z}


def month_weights_from(counts: list[float], window: Window, fix: bool) -> list[float]:
    if fix:
        return observed_month_weights(counts, window)  # build_zones.py と同じ（#11）
    smoothed = [c + 1 for c in counts]
    mean = sum(smoothed) / 12
    return [c / mean for c in smoothed]


def month_weights(train: list[Record], window: Window, fix: bool) -> list[float]:
    counts = [0.0] * 12
    for r in train:
        counts[r[1] - 1] += 1
    return month_weights_from(counts, window, fix)


def period_years(window: Window, fix: bool) -> float:
    if fix:
        return len(window) / 12
    years = {y for y, _ in window}
    return max(years) - min(years) + 1  # 今の build_zones.py と同じ数え方


def fit(train: list[Record], window: Window, census: dict, cfg: Config,
        lengths: dict[str, float] | None = None, min_km: float = 0.2, max_km: float = 1.5) -> Model:
    """学習期間の記録だけから式を作る。検証期間のデータはここには渡さない。"""
    if cfg.dedup:
        train = dedup(train)
    n_years = period_years(window, cfg.month_fix)
    weights = month_weights(train, window, cfg.month_fix)
    zweights = region_weights(train, window, cfg.unit, cfg.month_fix) if cfg.region_months else {}

    zsec = zone_sections(train, cfg.unit)
    if cfg.unit == "section":
        vkm_year = {sec: t * length * DAYS for sec, (t, length) in census.items()}
    else:
        # 1km区間はキロポストなので実際に 1km。マスは 1km とみなすか、road_length なら
        # --road-length の実際の長さを使う（#12。表がなければ zone_length は 1km を返す）
        table = lengths if (cfg.unit == "mesh" and cfg.road_length) else None
        vkm_year = {z: census[sec][0] * DAYS * zone_length(table or {}, z, min_km, max_km)
                    for z, sec in zsec.items()}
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
    return Model(cfg, scores, vkm_year, weights, rate_per_vkm, zweights, zsec,
                 new_road_rate(train, window, census, cfg.unit))


def uncovered_vkm(zsec: dict[str, str], vkm_year: dict[str, float], census: dict) -> dict[str, float]:
    """区間ごとの、どの区域にも入っていない道路の年間台キロ。"""
    covered: dict[str, float] = defaultdict(float)
    for z, sec in zsec.items():
        covered[sec] += vkm_year[z]
    return {sec: max(0.0, t * length * DAYS - covered[sec]) for sec, (t, length) in census.items()}


def new_road_rate(train: list[Record], window: Window, census: dict, unit: str) -> float:
    """学習期間に記録のない道路で、1台キロあたり何件起きるか。

    学習期間の最後の12か月を取り分け、それより前に記録のなかった区域で
    最後の12か月に起きた件数 ÷ その道路の台キロ、で見積もる（検証期間は使わない）。
    """
    if unit == "section" or len(window) <= 12:
        return 0.0
    head, tail = set(window[:-12]), set(window[-12:])
    first = [r for r in train if (r[0], r[1]) in head]
    zsec = zone_sections(first, unit)
    vkm = {z: census[s][0] * DAYS for z, s in zsec.items()}
    gap = sum(uncovered_vkm(zsec, vkm, census).values())
    new = sum(1 for r in train if (r[0], r[1]) in tail and r[3] and zone_of(r, unit) not in zsec)
    return new / gap if gap else 0.0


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
    section_deviance: float | None = None  # 記録のない道路も含めた、区間ごとの逸脱度
    top_overlap: float | None = None  # 上位5%の区域が検証期間の式でも上位5%に入る割合（台キロ）
    rank_corr: float | None = None  # 学習期間の式と検証期間の式の順位相関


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
                score = model.scores[z] * model.weight(z, m)
            mu = model.rate_per_vkm.get(z, 0.0) * vkm * model.weight(z, m)
            index[(z, m)] = len(items)
            items.append(Item(z, m, score, vkm, count, mu))

    record_items = [index.get((zone_of(r, cfg.unit), r[1])) for r in test]
    curve = build_curve(items, len(test), total_vkm)
    ev = Evaluation(model, items, curve, len(test), total_vkm, window, record_items)
    if cfg.kind in ("rate", "count"):
        ev.section_deviance = section_deviance(ev, test, census)
    return ev


def poisson_deviance(pairs: list[tuple[float, float]]) -> float | None:
    """(実際の件数, 予想件数) の組から、予想の合計を実際の合計にそろえたうえでの逸脱度。"""
    total_mu = sum(mu for _, mu in pairs)
    total_y = sum(y for y, _ in pairs)
    if total_mu <= 0 or total_y == 0:
        return None
    k = total_y / total_mu
    d = 0.0
    for y, mu in pairs:
        mu *= k
        if y:
            if mu <= 0:
                return math.inf
            d += y * math.log(y / mu) - (y - mu)
        else:
            d += mu
    return 2 * d


def section_deviance(ev: Evaluation, test: list[Record], census: dict) -> float | None:
    """記録のない道路も含めて、交通調査基本区間ごとに予想件数と実際の件数を比べる。

    区域の予想件数を区間ごとに足し、どの区域にも入っていない道路には
    「学習期間に記録のない道路での件数/台キロ」× 台キロを足す。区域の単位が違う式どうしも比べられる。
    """
    m = ev.model
    years = len(ev.test_window) / 12
    mu: dict[str, float] = defaultdict(float)
    for it in ev.items:
        sec = it.zone if m.config.unit == "section" else m.zone_section.get(it.zone)
        if sec:
            mu[sec] += it.mu
    if m.config.unit != "section":
        for sec, v in uncovered_vkm(m.zone_section, m.vkm_year, census).items():
            mu[sec] += m.new_rate * v * years
    y = Counter(r[3] for r in test if r[3])
    return poisson_deviance([(y.get(sec, 0), mu.get(sec, 0.0)) for sec in census])


def top_zones(model: Model, share: float) -> set[str]:
    """年間の倍率 r_z の上位から、台キロの合計が全区域の share になるまでの区域。"""
    order = sorted(model.scores, key=lambda z: (-model.scores[z], z))
    limit = share * sum(model.vkm_year.values())
    out, acc = set(), 0.0
    for z in order:
        if acc >= limit:
            break
        out.add(z)
        acc += model.vkm_year[z]
    return out


def spearman(xs: list[float], ys: list[float]) -> float | None:
    def ranks(v: list[float]) -> list[float]:
        order = sorted(range(len(v)), key=lambda i: v[i])
        r = [0.0] * len(v)
        i = 0
        while i < len(order):
            j = i
            while j + 1 < len(order) and v[order[j + 1]] == v[order[i]]:
                j += 1
            for k in range(i, j + 1):
                r[order[k]] = (i + j) / 2
            i = j + 1
        return r
    if len(xs) < 3:
        return None
    rx, ry = ranks(xs), ranks(ys)
    mx, my = sum(rx) / len(rx), sum(ry) / len(ry)
    cov = sum((a - mx) * (b - my) for a, b in zip(rx, ry))
    sx = math.sqrt(sum((a - mx) ** 2 for a in rx))
    sy = math.sqrt(sum((b - my) ** 2 for b in ry))
    return cov / (sx * sy) if sx and sy else None


def stability(past: Model, future: Model, share: float = 0.05) -> tuple[float | None, float | None]:
    """学習期間で作った式と、検証期間だけで同じ作り方をした式がどれだけ同じか。

    - 上位の重なり：学習期間の上位（台キロで share）のうち、検証期間の式でも上位に入る割合（台キロ）
    - 順位相関：両方にある区域の r_z のスピアマン順位相関
    """
    a, b = top_zones(past, share), top_zones(future, share)
    va = sum(past.vkm_year[z] for z in a)
    overlap = sum(past.vkm_year[z] for z in a & b) / va if va else None
    common = sorted(set(past.scores) & set(future.scores))
    corr = spearman([past.scores[z] for z in common], [future.scores[z] for z in common])
    return overlap, corr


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
    """件数の合計をそろえたうえでのポアソン逸脱度（区域×月、学習期間に記録のある区域だけ）。"""
    return poisson_deviance([(it.y, it.mu) for it in ev.items])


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
        "sectionDeviance": ev.section_deviance,
        "topOverlap": ev.top_overlap,
        "rankCorr": ev.rank_corr,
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
    out = []
    for cfg in configs:
        ev = evaluate(fit(train, train_w, census, cfg, lengths, min_km, max_km), test, test_w, census)
        if cfg.kind in ("rate", "count"):
            later = fit(test, test_w, census, cfg, lengths, min_km, max_km)
            ev.top_overlap, ev.rank_corr = stability(ev.model, later)
        out.append(ev)
    return out


def default_configs(with_length: bool = False) -> list[Config]:
    extra = [
        Config("実際の道路長（寄せ1件）", prior=1.0, road_length=True),
        Config("実際の道路長（寄せ0.5件）", prior=0.5, road_length=True),
    ] if with_length else []
    return [
        Config("今の式（寄せ2件）", prior=2.0),  # 基準（ブートストラップの差はこれとの差）
        Config("#11より前（寄せ2件・欠損補正なし）", prior=2.0, month_fix=False),
        Config("寄せ0.5件", prior=0.5),
        Config("寄せ1件", prior=1.0),
        Config("寄せ4件", prior=4.0),
        Config("国道1km区間（寄せ0.5件）", unit="km", prior=0.5),
        Config("区間単位（寄せ0.5件）", unit="section", prior=0.5),
        Config("地域ごとの月係数（寄せ0.5件）", prior=0.5, region_months=True),
        Config("同じ日・同じ場所を1件に（寄せ0.5件）", prior=0.5, dedup=True),
        Config("交通量なし（寄せ1件）", kind="count", prior=1.0),
        *extra,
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
    head = ("| 式 | 対象区域 | 入りうる記録 | " + " | ".join(f"C@{k}" for k in sums[0]["C@S"])
            + " | L@5% | 逸脱度 | 全区間の逸脱度 | 上位の重なり | 順位相関 |")
    if boot:
        head += " C@5% 95%区間 | 今の式との差 95%区間 |"
    print(head)
    print("|" + "---|" * (head.count("|") - 1))
    for j, s in enumerate(sums):
        row = (f"| {s['name']} | {s['zones']} | {pct(s['capturable'])} | "
               + " | ".join(pct(v) for v in s["C@S"].values())
               + f" | {s['C@S']['5%'] / 0.05:.2f} | "
               + ("-" if s["deviance"] is None else f"{s['deviance']:.0f}") + " | "
               + ("-" if s["sectionDeviance"] is None else f"{s['sectionDeviance']:.0f}") + " | "
               + pct(s["topOverlap"]) + " | "
               + ("-" if s["rankCorr"] is None else f"{s['rankCorr']:.2f}") + " |")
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


def optimize_alerts(ev: Evaluation, sim_path: str, caps: list[float], max_alerts: float,
                    max_late: float | None) -> list[dict]:
    """通知のしきい値と鳴らし方を、条件つきで選ぶ（#8）。

    走行シミュレーション（test/alert_budget_test.dart が書く build/alert_budget.json）から
    10月の通知回数・危険区間の中を走った割合・遅れた区間の割合を、バックテストから捕捉率 C を取り、
    「100kmあたりの通知 ≤ max_alerts」「危険区間の中を走った割合 ≤ 上限」（「遅れ ≤ max_late」）を
    満たす組み合わせのうち C が最大のものを選ぶ。同じ C なら遅れが少なく、通知が少ない方。
    シミュレーションは今の zones.json（全期間）で走らせたもの、C は学習期間だけで作った式の値。
    """
    with open(sim_path, encoding="utf-8") as fp:
        sim = json.load(fp)
    capture = {t: at_threshold(ev, t) for t in sorted({r["threshold"] for r in sim["rows"]})}
    picks = []
    for cap in caps:
        ok = [r for r in sim["rows"]
              if r["alertsPer100km"] <= max_alerts and r["insideShare"] <= cap
              and (max_late is None or r["lateShare"] <= max_late)]
        best = max(ok, key=lambda r: (capture[r["threshold"]]["C"], -r["lateShare"], -r["alertsPer100km"]),
                   default=None)
        picks.append({"insideCap": cap, "best": best, "C": capture[best["threshold"]]["C"] if best else None,
                      "S": capture[best["threshold"]]["S"] if best else None})
    return picks


def style_name(row: dict) -> str:
    if row.get("urgencyScaleM") is None:
        return "一律"
    return f"緊急度 {row['urgencyBaseM'] / 1000:g}+{row['urgencyScaleM'] / 1000:g}km"


def print_alert_pick(name: str, picks: list[dict], max_alerts: float, max_late: float | None) -> None:
    cond = f"100kmあたりの通知 ≤ {max_alerts:g}回" + ("" if max_late is None else f"、遅れ ≤ {max_late:.0%}")
    print(f"\n## 通知のしきい値と鳴らし方の選択（#8、{name}、{cond}）\n")
    print("| 危険区間の中を走る割合の上限 | しきい値 | 鳴らし方 | 捕捉率 C | 警告の量 S | 10月の通知/100km | 危険区間の中 | 遅れ（うち鳴らず） |")
    print("|---|---|---|---|---|---|---|---|")
    for p in picks:
        b = p["best"]
        if b is None:
            print(f"| {p['insideCap']:.0%} | 条件を満たす組み合わせなし | | | | | | |")
            continue
        print(f"| {p['insideCap']:.0%} | {b['threshold']:g}倍 | {style_name(b)} | {pct(p['C'])} | {pct(p['S'])} | "
              f"{b['alertsPer100km']:.1f} | {b['insideShare']:.0%} | {b['lateShare']:.0%}（{b.get('silentShare', 0):.0%}） |")


def print_compact(title: str, results: dict[str, list[Evaluation]], configs: list[Config]) -> None:
    print(f"\n## {title}\n")
    names = list(results)
    print("C@5% / 全区間の逸脱度 / 上位の重なり\n")
    print("| 式 | " + " | ".join(names) + " |")
    print("|---|" + "---|" * len(names))
    for j, cfg in enumerate(configs):
        cells = []
        for n in names:
            s = summarize(results[n][j])
            dev = "" if s["sectionDeviance"] is None else f" / {s['sectionDeviance']:.0f}"
            top = "" if s["topOverlap"] is None else f" / {pct(s['topOverlap'])}"
            cells.append(f"{pct(s['C@S']['5%'])}{dev}{top}")
        print(f"| {cfg.name} | " + " | ".join(cells) + " |")


def main() -> None:
    global THRESHOLDS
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
    ap.add_argument("--thresholds", type=float, nargs="+", default=list(THRESHOLDS),
                    help="しきい値ごとの表に並べる θ（#8 の通知しきい値の検討用）")
    ap.add_argument("--alert-sim", help="走行シミュレーションの結果（build/alert_budget.json、#8）。"
                    "渡すと、条件を満たす中で捕捉率が最大のしきい値と鳴らし方を選ぶ")
    ap.add_argument("--inside-caps", type=float, nargs="+", default=[0.2, 0.3],
                    help="危険区間の中を走る割合の上限（--alert-sim と使う）")
    ap.add_argument("--max-alerts", type=float, default=10.0, help="10月の100kmあたりの通知回数の上限")
    ap.add_argument("--max-late", type=float, help="1km手前までに鳴らずに入った区間の割合の上限（省略で条件なし）")
    args = ap.parse_args()
    THRESHOLDS = tuple(args.thresholds)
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
            if args.alert_sim:
                picks = optimize_alerts(evals[ref], args.alert_sim, args.inside_caps, args.max_alerts, args.max_late)
                print_alert_pick(f"{configs[ref].name}、{name}", picks, args.max_alerts, args.max_late)
                out_json[name]["alertPicks"] = picks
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
