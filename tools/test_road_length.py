"""road_length.py の切り分けと測り方を確かめる（#12）。

    python3 -m unittest discover -s tools
"""
import unittest

import road_length as rl
from build_zones import mesh3


def feature(coords, ctg="1"):
    return {"properties": {"rdCtg": ctg}, "geometry": {"type": "LineString", "coordinates": coords}}


class SplitTest(unittest.TestCase):
    def test_inside_one_mesh(self):
        pieces = rl.split_segment(141.3001, 43.0601, 141.3010, 43.0605)
        self.assertEqual(len(pieces), 1)
        self.assertEqual(pieces[0][0], mesh3(43.0603, 141.3005))

    def test_east_west_line_crosses_meshes(self):
        # 経度 1/80 度ずつ4マス分を東西に横切る。両端はマスの中ほど
        lat = 43.0625 + 1 / 240
        lon0 = 141.0 + 0.5 / 80
        pieces = rl.split_segment(lon0, lat, lon0 + 4 / 80, lat)
        self.assertEqual(len(pieces), 5)
        self.assertEqual(len({m for m, _ in pieces}), 5)
        total = sum(km for _, km in pieces)
        self.assertAlmostEqual(total, rl.distance_km(lon0, lat, lon0 + 4 / 80, lat), places=6)
        # 真ん中の3マスはマスの幅（約1.0km）ずつ
        width = rl.distance_km(141.0, lat, 141.0 + 1 / 80, lat)
        for _, km in pieces[1:-1]:
            self.assertAlmostEqual(km, width, places=4)

    def test_lengths_add_up_for_diagonal(self):
        a, b = (141.301, 43.051), (141.352, 43.093)
        pieces = rl.split_segment(*a, *b)
        self.assertGreater(len(pieces), 4)
        self.assertAlmostEqual(sum(km for _, km in pieces), rl.distance_km(*a, *b), places=6)


class MeasureTest(unittest.TestCase):
    def test_only_selected_class(self):
        feats = [
            feature([[141.30, 43.06], [141.31, 43.06]], "1"),
            feature([[141.30, 43.06], [141.31, 43.06]], "3"),
        ]
        per_mesh, total = rl.measure(feats, "rdCtg", {"1"})
        self.assertAlmostEqual(total, rl.distance_km(141.30, 43.06, 141.31, 43.06), places=6)
        self.assertAlmostEqual(sum(per_mesh.values()), total, places=9)

    def test_require_and_exclude(self):
        def f(t, st):
            return {"properties": {"rdCtg": "1", "t": t, "s": st},
                    "geometry": {"type": "LineString", "coordinates": [[141.30, 43.06], [141.31, 43.06]]}}
        feats = [f("1", "1"), f("3", "1"), f("1", "5")]
        _, total = rl.measure(feats, "rdCtg", {"1"}, rl.parse_rules(["t=1"]), rl.parse_rules(["s=5"]))
        self.assertAlmostEqual(total, rl.distance_km(141.30, 43.06, 141.31, 43.06), places=6)

    def test_multilinestring_and_z(self):
        feats = [{"properties": {"rdCtg": 1}, "geometry": {"type": "MultiLineString", "coordinates": [
            [[141.30, 43.06, 0], [141.30, 43.07, 0]], [[141.40, 43.06], [141.40, 43.07]]]}}]
        _, total = rl.measure(feats, "rdCtg", {"1"})
        self.assertAlmostEqual(total, 2 * rl.distance_km(141.30, 43.06, 141.30, 43.07), places=6)


if __name__ == "__main__":
    unittest.main()
