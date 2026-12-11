// 国道44号（釧路〜根室）を10月に走ったと仮定して、通知の回数と間隔を比べる。
//
// 道路の形のデータは持っていないので、国道44号の区域の中心を西から順に
// 近いものへたどった折れ線を道路とみなす。50m ごとに位置を更新し、
// 時速 50km で走ったものとして時刻を進める。気象は考えない。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/services/approach_alerter.dart';
import 'package:shikadoko/services/risk_engine.dart';

class _Result {
  _Result(this.alertKm, this.levels);
  final List<double> alertKm;
  final List<RiskLevel> levels;

  int get count => alertKm.length;
  List<double> get gaps => [for (var i = 1; i < count; i++) alertKm[i] - alertKm[i - 1]]..sort();
  double get medianGap => gaps.isEmpty ? double.nan : gaps[gaps.length ~/ 2];
  double get minGap => gaps.isEmpty ? double.nan : gaps.first;
}

List<(double, double)> _route44(ZoneDataset data) {
  final pts = [
    for (final z in data.zones)
      if (z.name.startsWith('国道44号')) (z.lat, z.lon),
  ]..sort((a, b) => a.$2.compareTo(b.$2));
  final route = [pts.removeAt(0)];
  while (pts.isNotEmpty) {
    final (lat, lon) = route.last;
    var best = 0;
    for (var i = 1; i < pts.length; i++) {
      if (distanceMeters(lat, lon, pts[i].$1, pts[i].$2) <
          distanceMeters(lat, lon, pts[best].$1, pts[best].$2)) {
        best = i;
      }
    }
    route.add(pts.removeAt(best));
  }
  return route;
}

_Result _simulate(
  ZoneDataset data,
  List<(double, double)> route, {
  required double linkM,
  required int intervalMin,
  bool levelUp = true,
  double notifyKm = 5,
  double speedKmh = 50,
}) {
  final engine = RiskEngine(data);
  final when = DateTime(2026, 10, 15, 18);
  final risks = [for (final z in data.zones) engine.evaluate(z, when, null)];
  final alerter = ApproachAlerter(linkDistanceM: linkM, levelUpBypassesInterval: levelUp);
  final alertKm = <double>[];
  final levels = <RiskLevel>[];
  var traveled = 0.0;
  for (var i = 1; i < route.length; i++) {
    final (lat0, lon0) = route[i - 1];
    final (lat1, lon1) = route[i];
    final seg = distanceMeters(lat0, lon0, lat1, lon1);
    final steps = (seg / 50).ceil().clamp(1, 1 << 20);
    for (var k = 1; k <= steps; k++) {
      final f = k / steps;
      final lat = lat0 + (lat1 - lat0) * f;
      final lon = lon0 + (lon1 - lon0) * f;
      final pos = traveled + seg * f;
      final approaches = [
        for (final r in risks)
          if ((r.zone.lat - lat).abs() < 0.2 && (r.zone.lon - lon).abs() < 0.3)
            ZoneApproach(
              risk: r,
              distanceToEdgeM: (distanceMeters(lat, lon, r.zone.lat, r.zone.lon) - r.zone.radiusM)
                  .clamp(0, double.infinity)
                  .toDouble(),
            ),
      ];
      final now = when.add(Duration(milliseconds: (pos / (speedKmh / 3.6) * 1000).round()));
      final fresh = alerter.update(
        approaches,
        notifyKm * 1000,
        now: now,
        minInterval: Duration(minutes: intervalMin),
      );
      if (fresh.isNotEmpty) {
        alertKm.add(pos / 1000);
        levels.add(fresh.first.level);
      }
    }
    traveled += seg;
  }
  return _Result(alertKm, levels);
}

void main() {
  final data = ZoneDataset.fromJson(
    jsonDecode(File('assets/data/zones.json').readAsStringSync()) as Map<String, dynamic>,
  );
  final route = _route44(data);

  test('国道44号のシミュレーション：区間まとめと間隔で通知が減る', () {
    var length = 0.0;
    for (var i = 1; i < route.length; i++) {
      length += distanceMeters(route[i - 1].$1, route[i - 1].$2, route[i].$1, route[i].$2);
    }
    String row(String name, _Result r) =>
        '$name\t${r.count}回\t'
        '間隔の中央値 ${r.medianGap.toStringAsFixed(1)}km\t最短 ${r.minGap.toStringAsFixed(1)}km\t'
        '非常に高い ${r.levels.where((l) => l == RiskLevel.veryHigh).length}回';
    final lines = ['道のり 約${(length / 1000).toStringAsFixed(0)}km、通知距離 5km、時速 50km'];

    final before = _simulate(data, route, linkM: 0, intervalMin: 0);
    lines.add(row('今のまま', before));
    for (final n in [1, 3, 5, 10]) {
      lines.add(row('間隔 $n分だけ', _simulate(data, route, linkM: 0, intervalMin: n)));
    }
    for (final link in [1500.0, 2000.0, 3000.0]) {
      lines.add(
        row(
          '区間だけ(${link ~/ 1000 == link / 1000 ? link ~/ 1000 : link / 1000}km)',
          _simulate(data, route, linkM: link, intervalMin: 0),
        ),
      );
    }
    _Result? combined;
    for (final n in [3, 5, 10, 15]) {
      final r = _simulate(data, route, linkM: 2000, intervalMin: n);
      if (n == 3) combined = r;
      lines.add(row('区間+間隔 $n分', r));
      lines.add(
        row('区間+間隔 $n分(例外なし)', _simulate(data, route, linkM: 2000, intervalMin: n, levelUp: false)),
      );
    }
    // ignore: avoid_print
    print(lines.join('\n'));

    expect(before.count, greaterThan(0));
    expect(combined!.count, lessThan(before.count / 2));
  });
}
