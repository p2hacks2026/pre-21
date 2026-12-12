#!/usr/bin/env python3
"""国交省のロードキルデータと道路交通センサスから assets/data/zones.json を作る。

    python3 tools/build_zones.py data/raw/20261112_発生状況_北海道.csv --census data/raw/kasyo01.csv

元データは data/raw/ に置く（ロードキルデータは再配布できないため Git の対象外）。

入力
- ロードキルデータ（国交省提供、北海道、CP932）。列名は実データのもの（緯度・経度・年・月・
  動物種・道路種別・路線番号・市町村・交通調査基本区間番号）を前提にしている。
- 令和3年度 道路交通センサス 一般交通量調査 箇所別基本表（北海道、kasyo01.csv、CP932）
  https://www.mlit.go.jp/road/census/r3/

出力（区域 = JIS 3次メッシュ、約1km四方）
- kills: 区域内のシカの件数（ヒートマップ用）
- traffic: 区域内で件数の最も多い交通調査基本区間の24時間交通量（台/日）
- rateRatio: 1台あたりの衝突しやすさの、道内国道平均に対する倍率（通知用）

1台あたりの衝突しやすさ = 件数 ÷ 台キロ（交通量 × 365日 × 年数 × 区域内の道路延長）。
年数はデータのある最初の月から最後の月までの月数 ÷ 12（2019年4月〜2024年12月なら 5.75年）。
月係数は月ごとに、その月が期間内に何回あるかで割ってから平均1にそろえる
（2019年1〜3月は記録がないので、1〜3月は5年分で平均する。#11）。
区域内の道路延長は --road-length（国土数値情報の道路中心線から road_length.py で測った値）を使う。
省略時は 1km とみなす。件数の少ない区域は値が大きくぶれるため、
ガンマ・ポアソンの経験ベイズで道内平均に寄せる（prior 件分の平均値を足す）。

標準ライブラリだけで動く。
"""
import argparse
import csv
import json
from collections import Counter, defaultdict

SECTION = "交通調査基本区間番号"
CENSUS_TRAFFIC = "２４時間自動車類交通量（上下合計）／合計（台）"
CENSUS_LENGTH = "区間延長（ｋｍ）"
CENSUS_ROAD_TYPE = "道路種別"
CENSUS_NATIONAL = "3"  # 一般国道
VKM = 1e8  # 率の単位：1億台キロあたり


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


def months_between(start: tuple[int, int], end: tuple[int, int]) -> list[tuple[int, int]]:
    """start〜end（両端を含む）の (年, 月)。"""
    out = []
    y, m = start
    while (y, m) <= end:
        out.append((y, m))
        y, m = (y + 1, 1) if m == 12 else (y, m + 1)
    return out


def month_weights(counts: list[float], window: list[tuple[int, int]]) -> list[float]:
    """月係数（観測できた月の平均が1）。

    月ごとの件数をその月が期間内に何回あるかで割ってから平均にそろえる。
    期間に一度も入っていない月は 1.0 にする。
    """
    observed = Counter(m for _, m in window)
    # +1 は件数 0 の月で係数が 0 にならないように
    per = [(counts[i] + 1) / observed[i + 1] if observed[i + 1] else 0.0 for i in range(12)]
    seen = [p for i, p in enumerate(per) if observed[i + 1]]
    mean = sum(seen) / len(seen)
    return [p / mean if observed[i + 1] else 1.0 for i, p in enumerate(per)]


def load_census(path: str, encoding: str) -> dict[str, tuple[float, float]]:
    """一般国道の区間番号（11桁）→（24時間交通量, 区間延長km）。

    センサスの区間番号は先頭の 0 が落ちた10桁なので11桁にそろえる。
    """
    out = {}
    with open(path, encoding=encoding, newline="") as fp:
        reader = csv.reader(fp)
        header = next(reader)
        i_traffic = header.index(CENSUS_TRAFFIC)
        i_length = header.index(CENSUS_LENGTH)
        i_type = header.index(CENSUS_ROAD_TYPE)
        for row in reader:
            if row[i_type] != CENSUS_NATIONAL or not row[i_traffic] or not row[i_length]:
                continue
            traffic, length = float(row[i_traffic]), float(row[i_length])
            if traffic > 0 and length > 0:
                out[row[0].zfill(11)] = (traffic, length)
    return out


def load_road_length(path: str | None) -> dict[str, float]:
    """road_length.py の出力（マス → 国道の長さkm）。path が None なら空。"""
    if not path:
        return {}
    with open(path, encoding="utf-8") as fp:
        return json.load(fp)["meshKm"]


def zone_length(lengths: dict[str, float], code: str, min_km: float, max_km: float = 1.5) -> float:
    """マスの中の道路延長（km）。長さの表がないときは 1km とみなす。

    - 下限 min_km：記録の位置はキロポストから出しているため、線から少しずれて隣のマスに
      入ることがある。長さが極端に短いと率が跳ねるので下限を置く（表にないマスも下限の値）
    - 上限 max_km：1本の道がマスを横切る長さは多くても1.5km程度。それより長いマスは
      別の国道の並走・上下線が別の線・ランプなどを足し込んでいて、交通量は1区間分しか
      掛けないため台キロが大きくなりすぎる（バックテストで上限1.5kmが最もよかった。#12）
    """
    if not lengths:
        return 1.0
    return min(max(lengths.get(code, 0.0), min_km), max_km)


def route_name(number: str) -> str:
    return f"国道{int(number)}号" if number.isdigit() else "国道"


def zone_name(route: str, city: str) -> str:
    """区域名「国道44号 厚岸町付近」。"""
    return f"{route_name(route)} {city}付近" if city else route_name(route)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("csv", help="ロードキルデータ")
    ap.add_argument("--census", required=True, help="センサス箇所別基本表（kasyo01.csv）")
    ap.add_argument("-o", "--out", default="assets/data/zones.json")
    ap.add_argument("--encoding", default="cp932")
    ap.add_argument("--species", default="シカ", help="動物種にこの文字を含む行だけ使う")
    ap.add_argument("--road-type", default="一般国道", help="この道路種別の行だけ使う")
    ap.add_argument("--prior", type=float, default=2.0, help="平均に寄せる強さ（件）")
    ap.add_argument("--road-length", help="マスごとの国道の長さ（road_length.py の出力）。省略時は1km")
    ap.add_argument("--min-length", type=float, default=0.2, help="道路延長の下限（km）")
    ap.add_argument("--max-length", type=float, default=1.5, help="道路延長の上限（km）")
    args = ap.parse_args()

    census = load_census(args.census, args.encoding)
    lengths = load_road_length(args.road_length)

    points: dict[str, list[tuple[float, float]]] = defaultdict(list)
    sections: dict[str, Counter] = defaultdict(Counter)
    names: dict[str, Counter] = defaultdict(Counter)
    section_kills: Counter = Counter()
    months = [0.0] * 12
    seen_months: set[tuple[int, int]] = set()
    used = skipped = 0

    with open(args.csv, encoding=args.encoding, newline="") as fp:
        for row in csv.DictReader(fp):
            if args.species not in row["動物種"] or row["道路種別"] != args.road_type:
                continue
            try:
                lat, lon = float(row["緯度"]), float(row["経度"])
                year, month = int(row["年"]), int(row["月"])
            except ValueError:
                skipped += 1
                continue
            used += 1
            code = mesh3(lat, lon)
            points[code].append((lat, lon))
            sec = row[SECTION].strip()
            if sec in census:
                sections[code][sec] += 1
                section_kills[sec] += 1
            names[code][zone_name(row["路線番号"].strip(), row["市町村"].strip())] += 1
            months[month - 1] += 1
            seen_months.add((year, month))

    if not points:
        raise SystemExit("有効な行がありません。動物種・道路種別の指定を確認してください。")

    window = months_between(min(seen_months), max(seen_months))
    n_years = len(window) / 12
    first, last = window[0], window[-1]
    # 道内国道の平均（件/1億台キロ）：件数0の区間も含めた全区間で計算する
    exposure = sum(t * 365 * n_years * length for t, length in census.values()) / VKM
    baseline = sum(section_kills.values()) / exposure

    zones = []
    for code, pts in sorted(points.items(), key=lambda kv: -len(kv[1])):
        kills = len(pts)
        traffic = ratio = None
        if sections[code]:
            traffic = census[sections[code].most_common(1)[0][0]][0]
            e = traffic * 365 * n_years * zone_length(lengths, code, args.min_length, args.max_length) / VKM
            rate = (kills + args.prior) / (e + args.prior / baseline)
            ratio = round(rate / baseline, 3)
        zones.append({
            "id": code,
            "name": names[code].most_common(1)[0][0],
            "lat": round(sum(p[0] for p in pts) / kills, 5),
            "lon": round(sum(p[1] for p in pts) / kills, 5),
            "radiusM": 700,  # 1km メッシュの外接円に近い値
            "kills": kills,
            "traffic": traffic,
            "rateRatio": ratio,
        })

    data = {
        "sample": False,
        "description": "国交省提供のロードキルデータ（シカ、一般国道）と令和3年度道路交通センサスを加工して作成",
        "period": f"{first[0]}-{last[0]}",
        "years": n_years,
        "baselineRate": round(baseline, 2),
        "monthWeights": [round(w, 3) for w in month_weights(months, window)],
        "zones": zones,
    }
    with open(args.out, "w", encoding="utf-8") as fp:
        json.dump(data, fp, ensure_ascii=False, separators=(",", ":"))
    no_traffic = sum(1 for z in zones if z["rateRatio"] is None)
    print(f"{used}件 → {len(zones)}区域を {args.out} に出力"
          f"（読めなかった行 {skipped}件、交通量なしの区域 {no_traffic}）")
    print(f"道内国道平均 {baseline:.1f}件/1億台キロ"
          f"（{first[0]}年{first[1]}月〜{last[0]}年{last[1]}月、{n_years:g}年）")


if __name__ == "__main__":
    main()
