#!/usr/bin/env python3
"""国土数値情報「道路中心線」（N13）から、約1kmのマスごとの国道の長さを測る（#12）。

    # まず属性名を確かめる
    python3 tools/road_length.py data/raw/n13/*.geojson --field N13_003 --inspect
    # マスごとの国道の長さ（km）を書き出す
    python3 tools/road_length.py data/raw/n13/*.geojson -o data/road_length.json

入力は N13 の GeoJSON（2次メッシュ単位の配布ファイル。複数まとめて渡してよい）。
道路分類（--field、2024年版の GeoJSON では N13_003）が 1（国道）の線だけを使う。
data/road_length_n13.json は次の指定で作った（通常部のみ、建設中を除く）：

    python3 tools/road_length.py N13-24_*.geojson --field N13_003 --require N13_002=1 \
        --exclude N13_004=5 -o data/road_length_n13.json

線はマス（JIS 3次メッシュ、緯度30秒×経度45秒）の境目で切り、切った各部分の中点が
入るマスにその長さを足す。長さは球面上の距離（半径 6,371.0088km）で測る。
上下線が別の線で描かれた区間は長さが約2倍になるので、--inspect の結果と
センサスの区間延長での検算で確かめてから使う。

出典表記：「国土数値情報（道路中心線データ）（国土交通省）を加工して作成」（CC BY 4.0）

標準ライブラリだけで動く。
"""
from __future__ import annotations

import argparse
import json
import math
import os
import sys
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_zones import mesh3  # noqa: E402

EARTH_KM = 6371.0088
LAT_STEP = 1 / 120  # 3次メッシュの緯度幅（30秒）
LON_STEP = 1 / 80  # 3次メッシュの経度幅（45秒）


def distance_km(lon1: float, lat1: float, lon2: float, lat2: float) -> float:
    """2点間の球面上の距離（haversine）。"""
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = p2 - p1, math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * EARTH_KM * math.asin(min(1.0, math.sqrt(a)))


def _crossings(a: float, b: float, step: float) -> list[float]:
    """a→b の間で格子線 k*step を横切る位置（0〜1 の比率）。"""
    if a == b:
        return []
    lo, hi = min(a, b), max(a, b)
    k = math.floor(lo / step) + 1
    out = []
    while k * step < hi:
        out.append((k * step - a) / (b - a))
        k += 1
    return out


def split_segment(lon1: float, lat1: float, lon2: float, lat2: float) -> list[tuple[str, float]]:
    """1本の線分をマスの境目で切り、[(マス, 長さkm)] を返す。

    マスの大きさに比べて線分は短いので、切る位置は経緯度の直線補間で求める。
    """
    ts = sorted({0.0, 1.0, *_crossings(lat1, lat2, LAT_STEP), *_crossings(lon1, lon2, LON_STEP)})
    out = []
    for t0, t1 in zip(ts, ts[1:]):
        if t1 <= t0:
            continue
        x0, y0 = lon1 + (lon2 - lon1) * t0, lat1 + (lat2 - lat1) * t0
        x1, y1 = lon1 + (lon2 - lon1) * t1, lat1 + (lat2 - lat1) * t1
        tm = (t0 + t1) / 2
        mesh = mesh3(lat1 + (lat2 - lat1) * tm, lon1 + (lon2 - lon1) * tm)
        out.append((mesh, distance_km(x0, y0, x1, y1)))
    return out


def lines_of(geometry: dict) -> list[list[list[float]]]:
    if not geometry:
        return []
    if geometry["type"] == "LineString":
        return [geometry["coordinates"]]
    if geometry["type"] == "MultiLineString":
        return geometry["coordinates"]
    return []


def parse_rules(rules: list[str]) -> list[tuple[str, set[str]]]:
    """["N13_002=1", "N13_004=5,6"] → [("N13_002", {"1"}), ("N13_004", {"5", "6"})]。"""
    out = []
    for r in rules:
        key, _, vals = r.partition("=")
        out.append((key, set(vals.split(","))))
    return out


def measure(features, field: str, values: set[str], require: list[tuple[str, set[str]]] = (),
            exclude: list[tuple[str, set[str]]] = ()) -> tuple[dict[str, float], float]:
    """対象の線をマスごとに測る。戻り値は（マス → km、対象の線の総延長km）。

    require の条件をすべて満たし、exclude のどれにも当たらない線だけを使う。
    """
    per_mesh: dict[str, float] = defaultdict(float)
    total = 0.0
    for feat in features:
        props = feat.get("properties") or {}
        if str(props.get(field)) not in values:
            continue
        if any(str(props.get(k)) not in v for k, v in require):
            continue
        if any(str(props.get(k)) in v for k, v in exclude):
            continue
        for line in lines_of(feat.get("geometry")):
            for (x1, y1, *_), (x2, y2, *_) in zip(line, line[1:]):
                for mesh, km in split_segment(x1, y1, x2, y2):
                    per_mesh[mesh] += km
                    total += km
    return dict(per_mesh), total


def read_features(paths: list[str]):
    for path in paths:
        with open(path, encoding="utf-8") as fp:
            yield from json.load(fp).get("features", [])


def inspect(paths: list[str], field: str) -> None:
    """属性名と、道路分類ごとの線の数・延長を表示する。"""
    keys: Counter = Counter()
    classes: Counter = Counter()
    lengths: dict[str, float] = defaultdict(float)
    sample = None
    for feat in read_features(paths):
        props = feat.get("properties") or {}
        keys.update(props.keys())
        sample = sample or props
        c = str(props.get(field))
        classes[c] += 1
        for line in lines_of(feat.get("geometry")):
            for (x1, y1, *_), (x2, y2, *_) in zip(line, line[1:]):
                lengths[c] += distance_km(x1, y1, x2, y2)
    print("属性名と出現数:", dict(keys))
    print("1件目の属性:", sample)
    for c, n in sorted(classes.items()):
        print(f"{field}={c}: {n}本 {lengths[c]:.1f}km")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("geojson", nargs="+", help="N13 の GeoJSON")
    ap.add_argument("-o", "--out", default="data/road_length.json")
    ap.add_argument("--field", default="rdCtg", help="道路分類の属性名")
    ap.add_argument("--values", default="1", help="使う道路分類（カンマ区切り）")
    ap.add_argument("--require", action="append", default=[], help="さらに満たす条件（例 N13_002=1）")
    ap.add_argument("--exclude", action="append", default=[], help="除く条件（例 N13_004=5）")
    ap.add_argument("--inspect", action="store_true", help="属性を表示するだけ")
    args = ap.parse_args()

    if args.inspect:
        inspect(args.geojson, args.field)
        return
    per_mesh, total = measure(read_features(args.geojson), args.field, set(args.values.split(",")),
                              parse_rules(args.require), parse_rules(args.exclude))
    if not per_mesh:
        raise SystemExit(f"{args.field} が {args.values} の線がありません。--inspect で属性名を確かめてください。")
    data = {
        "source": "国土数値情報（道路中心線データ）（国土交通省）を加工して作成",
        "license": "CC BY 4.0",
        "field": args.field,
        "values": args.values,
        "require": args.require,
        "exclude": args.exclude,
        "totalKm": round(total, 1),
        "meshKm": {m: round(km, 4) for m, km in sorted(per_mesh.items())},
    }
    with open(args.out, "w", encoding="utf-8") as fp:
        json.dump(data, fp, ensure_ascii=False, separators=(",", ":"))
    kms = sorted(per_mesh.values())
    print(f"{len(per_mesh)}マス、総延長 {total:.1f}km を {args.out} に出力"
          f"（マスあたり 中央値 {kms[len(kms) // 2]:.2f}km、最大 {kms[-1]:.2f}km）")


if __name__ == "__main__":
    main()
