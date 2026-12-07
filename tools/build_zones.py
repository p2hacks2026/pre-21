#!/usr/bin/env python3
"""国交省のロードキルデータ（CSV）から assets/data/zones.json を作る。

発生地点を約1km四方の区域（3次メッシュ）にまとめ、区域ごとの件数と、
全体の時刻別・月別の発生しやすさ（平均 1.0 に正規化）を出力する。

列名は引数で指定する。日時が1列にまとまっている場合:

    python3 tools/build_zones.py roadkill.csv \
        --lat-col 緯度 --lon-col 経度 --time-col 発生日時 --route-col 路線名 \
        --time-format "%Y/%m/%d %H:%M" --encoding cp932

年・月・時刻が別々の列の場合（国交省ロードキルデータの形式）:

    python3 tools/build_zones.py data/raw/20261112__.csv --encoding cp932 \
        --filter 動物種=シカ --lat-col 緯度 --lon-col 経度 \
        --year-col 年 --month-col 月 --hour-col 時間 \
        --route-col 路線番号 --city-col 市町村

時刻のわかる行が --min-hour-samples より少ないときは、偏った分布を避けるため
時刻係数をすべて 1.0 にする。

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


def parse_hour(text: str) -> int | None:
    """"9:05" や "21" から時（0〜23）を取り出す。"不明" などは None。"""
    head = text.strip().split(":")[0]
    if not head.isdigit():
        return None
    h = int(head)
    return h if 0 <= h <= 23 else None


def route_label(text: str) -> str:
    """路線番号 "0044" → "国道44号"、"E038" → "E38"。それ以外はそのまま。"""
    t = text.strip()
    if t.isdigit():
        return f"国道{int(t)}号"
    if t[:1].isalpha() and t[1:].isdigit():
        return f"{t[0]}{int(t[1:])}"
    return t


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("csv")
    ap.add_argument("-o", "--out", default="assets/data/zones.json")
    ap.add_argument("--lat-col", required=True)
    ap.add_argument("--lon-col", required=True)
    ap.add_argument("--time-col", help="発生日時の列（日時が1列にまとまっている場合）")
    ap.add_argument("--time-format", default="%Y-%m-%d %H:%M")
    ap.add_argument("--year-col", help="年の列（--time-col を使わない場合）")
    ap.add_argument("--month-col", help="月の列（--time-col を使わない場合）")
    ap.add_argument("--hour-col", help="時刻の列（例 9:05。不明な行は時刻係数に使わない）")
    ap.add_argument("--route-col", help="路線名・路線番号の列（区域名に使う）")
    ap.add_argument("--city-col", help="市町村の列（区域名に使う）")
    ap.add_argument("--filter", action="append", default=[], metavar="列=値",
                    help="この条件に合う行だけ使う（例 動物種=シカ）。複数指定できる")
    ap.add_argument("--encoding", default="utf-8-sig")
    ap.add_argument("--min-kills", type=int, default=2, help="これ未満の件数の区域は出力しない")
    ap.add_argument("--min-hour-samples", type=int, default=1000,
                    help="時刻のわかる行がこれ未満なら時刻係数をすべて 1.0 にする")
    args = ap.parse_args()

    if not args.time_col and not (args.year_col and args.month_col):
        ap.error("--time-col か、--year-col と --month-col の両方を指定してください")
    filters = []
    for f in args.filter:
        col, sep, val = f.partition("=")
        if not sep:
            ap.error(f"--filter は 列=値 の形で指定してください: {f}")
        filters.append((col, val))

    cells: dict[str, list[tuple[float, float]]] = defaultdict(list)
    names: dict[str, Counter] = defaultdict(Counter)
    hours = [0.0] * 24
    hour_samples = 0
    months = [0.0] * 12
    years: set[int] = set()
    skipped = 0
    filtered_out = 0

    with open(args.csv, encoding=args.encoding, newline="") as fp:
        for row in csv.DictReader(fp):
            if any(row.get(col, "").strip() != val for col, val in filters):
                filtered_out += 1
                continue
            try:
                lat = float(row[args.lat_col])
                lon = float(row[args.lon_col])
                if args.time_col:
                    t = datetime.strptime(row[args.time_col].strip(), args.time_format)
                    year, month, hour = t.year, t.month, t.hour
                else:
                    year = int(row[args.year_col])
                    month = int(row[args.month_col])
                    hour = parse_hour(row[args.hour_col]) if args.hour_col else None
                    if not 1 <= month <= 12:
                        raise ValueError(month)
            except (KeyError, ValueError):
                skipped += 1
                continue
            code = mesh3(lat, lon)
            cells[code].append((lat, lon))
            parts = []
            if args.route_col and row.get(args.route_col, "").strip():
                parts.append(route_label(row[args.route_col]))
            if args.city_col and row.get(args.city_col, "").strip():
                parts.append(f"{row[args.city_col].strip()}付近")
            if parts:
                names[code][" ".join(parts)] += 1
            if hour is not None:
                hours[hour] += 1
                hour_samples += 1
            months[month - 1] += 1
            years.add(year)

    if not cells:
        raise SystemExit("有効な行がありません。列名・--filter・日時の指定を確認してください。")

    if hour_samples >= args.min_hour_samples:
        hour_weights = normalized(hours)
    else:
        hour_weights = [1.0] * 24
        print(f"時刻のわかる行が {hour_samples}件（{args.min_hour_samples}件未満）なので、時刻係数はすべて 1.0 にします")

    zones = []
    for code, pts in sorted(cells.items(), key=lambda kv: -len(kv[1])):
        if len(pts) < args.min_kills:
            continue
        lat = sum(p[0] for p in pts) / len(pts)
        lon = sum(p[1] for p in pts) / len(pts)
        name = names[code].most_common(1)[0][0] if names[code] else f"区域 {code}"
        zones.append({
            "id": code,
            "name": name,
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
        "hourWeights": hour_weights,
        "monthWeights": normalized(months),
        "zones": zones,
    }
    with open(args.out, "w", encoding="utf-8") as fp:
        json.dump(data, fp, ensure_ascii=False, indent=1)
    total = sum(len(p) for p in cells.values())
    print(f"{total}件 → {len(zones)}区域を {args.out} に出力"
          f"（条件外 {filtered_out}件、読めなかった行 {skipped}件）")


if __name__ == "__main__":
    main()
