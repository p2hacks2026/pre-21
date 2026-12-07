#!/usr/bin/env python3
"""国交省のロードキルデータ（CSV）から assets/data/zones.json を作る。

発生地点を約1km四方の区域（3次メッシュ）にまとめ、区域ごとの件数と、
全体の時刻別・月別の発生しやすさ（平均 1.0 に正規化）を出力する。

実データの列名はまだわからないので、列名は引数で指定する。例:

    python3 tools/build_zones.py roadkill.csv \
        --lat-col 緯度 --lon-col 経度 --time-col 発生日時 --route-col 路線名 \
        --time-format "%Y/%m/%d %H:%M" --encoding cp932

標準ライブラリだけで動く。
"""
import argparse
import csv
import json
import math
from collections import Counter, defaultdict
from datetime import datetime


def mesh3(lat: float, lon: float) -> str:
    """JIS 3次メッシュ（約1km）のコード。"""
    p = int(lat * 1.5)
    a = lat * 1.5 - p
    u = int(lon) - 100
    f = lon - int(lon)
    q = int(a * 8)
    v = int(f * 8)
    r = int((a * 8 - q) * 10)
    w = int((f * 8 - v) * 10)
    return f"{p:02d}{u:02d}{q}{v}{r}{w}"


def normalized(counts: list[float]) -> list[float]:
    smoothed = [c + 1 for c in counts]  # 件数 0 の時間帯で係数が 0 にならないように
    mean = sum(smoothed) / len(smoothed)
    return [round(c / mean, 3) for c in smoothed]


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("csv")
    ap.add_argument("-o", "--out", default="assets/data/zones.json")
    ap.add_argument("--lat-col", required=True)
    ap.add_argument("--lon-col", required=True)
    ap.add_argument("--time-col", required=True)
    ap.add_argument("--route-col", help="路線名の列（区域名に使う）")
    ap.add_argument("--time-format", default="%Y-%m-%d %H:%M")
    ap.add_argument("--encoding", default="utf-8-sig")
    ap.add_argument("--min-kills", type=int, default=2, help="これ未満の件数の区域は出力しない")
    args = ap.parse_args()

    cells: dict[str, list[tuple[float, float]]] = defaultdict(list)
    routes: dict[str, Counter] = defaultdict(Counter)
    hours = [0.0] * 24
    months = [0.0] * 12
    years: set[int] = set()
    skipped = 0

    with open(args.csv, encoding=args.encoding, newline="") as fp:
        for row in csv.DictReader(fp):
            try:
                lat = float(row[args.lat_col])
                lon = float(row[args.lon_col])
                t = datetime.strptime(row[args.time_col].strip(), args.time_format)
            except (KeyError, ValueError):
                skipped += 1
                continue
            code = mesh3(lat, lon)
            cells[code].append((lat, lon))
            if args.route_col and row.get(args.route_col):
                routes[code][row[args.route_col].strip()] += 1
            hours[t.hour] += 1
            months[t.month - 1] += 1
            years.add(t.year)

    if not cells:
        raise SystemExit("有効な行がありません。列名と --time-format を確認してください。")

    zones = []
    for code, pts in sorted(cells.items(), key=lambda kv: -len(kv[1])):
        if len(pts) < args.min_kills:
            continue
        lat = sum(p[0] for p in pts) / len(pts)
        lon = sum(p[1] for p in pts) / len(pts)
        route = routes[code].most_common(1)[0][0] if routes[code] else "区域"
        zones.append({
            "id": code,
            "name": f"{route}（メッシュ {code}）",
            "lat": round(lat, 5),
            "lon": round(lon, 5),
            "radiusM": 700,  # 1km メッシュの外接円に近い値
            "kills": len(pts),
            "traffic": None,
        })

    data = {
        "sample": False,
        "description": "国土交通省提供のロードキルデータを加工して作成",
        "period": f"{min(years)}-{max(years)}",
        "years": max(years) - min(years) + 1,
        "hourWeights": normalized(hours),
        "monthWeights": normalized(months),
        "zones": zones,
    }
    with open(args.out, "w", encoding="utf-8") as fp:
        json.dump(data, fp, ensure_ascii=False, indent=1)
    total = sum(len(p) for p in cells.values())
    print(f"{total}件 → {len(zones)}区域を {args.out} に出力（読めなかった行 {skipped}件）")


if __name__ == "__main__":
    main()
