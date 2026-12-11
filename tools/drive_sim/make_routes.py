"""エミュレーターで再生する走行ルート（GPX）を作る (#22)。

道路の形のデータは持っていないので、test/alert_simulation_test.dart と同じく
国道44号の区域の中心を西から順に近いものへたどった折れ線を道路とみなす。
50m ごとに点を置く。

    python tools/drive_sim/make_routes.py
"""
import json
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = Path(__file__).resolve().parent / "routes"
STEP_M = 50.0
LENGTH_M = 20000.0  # 各ルートの長さ


def dist(a, b):
    r = 6371000.0
    la1, lo1, la2, lo2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin((lo2 - lo1) / 2) ** 2
    return 2 * r * math.asin(min(1, math.sqrt(h)))


def route44():
    zones = json.loads((ROOT / "assets/data/zones.json").read_text(encoding="utf-8"))["zones"]
    pts = sorted(((z["lat"], z["lon"]) for z in zones if z["name"].startswith("国道44号")), key=lambda p: p[1])
    route = [pts.pop(0)]
    while pts:
        i = min(range(len(pts)), key=lambda k: dist(route[-1], pts[k]))
        route.append(pts.pop(i))
    return route


def densify(route, length_m):
    out = [route[0]]
    total = 0.0
    for a, b in zip(route, route[1:]):
        seg = dist(a, b)
        n = max(1, math.ceil(seg / STEP_M))
        for k in range(1, n + 1):
            f = k / n
            out.append((a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f))
            total += seg / n
            if total >= length_m:
                return out
    return out


def write_gpx(name, pts):
    OUT.mkdir(exist_ok=True)
    body = "\n".join(f'      <trkpt lat="{la:.6f}" lon="{lo:.6f}"/>' for la, lo in pts)
    (OUT / f"{name}.gpx").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<gpx version="1.1" creator="shikadoko drive_sim" xmlns="http://www.topografix.com/GPX/1/1">\n'
        f"  <trk><name>{name}</name><trkseg>\n{body}\n  </trkseg></trk>\n</gpx>\n",
        encoding="utf-8",
    )
    print(f"{name}.gpx: {len(pts)} 点, 始点 {pts[0][0]:.5f},{pts[0][1]:.5f}")


def main():
    r = route44()
    mid = len(r) // 2
    write_gpx("r44_mid_east", densify(r[mid:], LENGTH_M))
    write_gpx("r44_mid_west", densify(list(reversed(r[: mid + 1])), LENGTH_M))


if __name__ == "__main__":
    main()
