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
import 'package:shikadoko/services/heading_tracker.dart';
import 'package:shikadoko/services/risk_engine.dart';

class _Result {
  _Result(this.alertKm, this.levels, [this.offRoute = 0, this.missed = 0]);
  final List<double> alertKm;
  final List<RiskLevel> levels;

  /// そのあと入らなかった区間への通知（別の道路・通り過ぎた区域）。
  final int offRoute;

  /// 通知なしで入った区間。
  final int missed;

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
  bool useHeading = false,
  double? alertAt,
}) {
  final engine = RiskEngine(data);
  final when = DateTime(2026, 10, 15, 18);
  final risks = [
    for (final z in data.zones)
      if (engine.evaluate(z, when, null) case final r)
        ZoneRisk(
          zone: r.zone,
          score: r.score,
          level: r.level,
          monthFactor: r.monthFactor,
          weatherFactor: r.weatherFactor,
          alert: r.score >= (alertAt ?? RiskEngine.alertAt),
        ),
  ];
  final alerter = ApproachAlerter(
    linkDistanceM: linkM,
    levelUpBypassesInterval: levelUp,
    waitForHeading: useHeading,
  );
  final alertKm = <double>[];
  final levels = <RiskLevel>[];
  final tracker = HeadingTracker();
  final onRoute = <String>{};
  final alertedIds = <String>{};
  final alertedSets = <Set<String>>[];
  var missed = 0;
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
              bearingDeg: bearingDegrees(lat, lon, r.zone.lat, r.zone.lon),
            ),
      ];
      final heading = tracker.update(lat, lon, speedMps: speedKmh / 3.6);
      final now = when.add(Duration(milliseconds: (pos / (speedKmh / 3.6) * 1000).round()));
      final fresh = alerter.update(
        approaches,
        notifyKm * 1000,
        now: now,
        minInterval: Duration(minutes: intervalMin),
        heading: useHeading ? heading : null,
      );
      if (fresh.isNotEmpty) {
        alertKm.add(pos / 1000);
        levels.add(fresh.first.level);
      }
      for (final s in fresh) {
        alertedIds.addAll(s.zones.map((z) => z.risk.zone.id));
        alertedSets.add({for (final z in s.zones) z.risk.zone.id});
      }
      final inside = alerter.currentStretch;
      if (inside != null) {
        final ids = inside.zones.map((z) => z.risk.zone.id).toSet();
        if (!ids.any(alertedIds.contains) && !ids.any(onRoute.contains)) missed++;
        onRoute.addAll(ids);
      }
    }
    traveled += seg;
  }
  final offRoute = alertedSets.where((ids) => !ids.any(onRoute.contains)).length;
  return _Result(alertKm, levels, offRoute, missed);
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

  test('国道44号のシミュレーション：進行方向を考えると、通り過ぎた区域や脇の区域で鳴らなくなる (#22)', () {
    // 進行方向の効果を確かめたときの通知のしきい値（平均の6倍）に固定して比べる。
    // しきい値を下げると区域が増えて区間がつながり、脇の区域との差が出にくくなるため (#8)。
    const t = 6.0;
    String row(String name, _Result r) =>
        '$name\t${r.count}回\t入らなかった区間への通知 ${r.offRoute}回\t通知なしで入った区間 ${r.missed}回';
    final lines = <String>[];
    _Result? without;
    _Result? withHeading;
    // 途中（中ほど）から走行モードを始めた場合も比べる
    final mid = route.length ~/ 2;
    final cases = {
      '西→東': route,
      '東→西': route.reversed.toList(),
      '中ほどから東へ': route.sublist(mid),
      '中ほどから西へ': route.sublist(0, mid + 1).reversed.toList(),
    };
    for (final MapEntry(key: dir, value: r) in cases.entries) {
      final a = _simulate(data, r, linkM: 2000, intervalMin: 3, alertAt: t);
      final b = _simulate(data, r, linkM: 2000, intervalMin: 3, useHeading: true, alertAt: t);
      if (dir == '西→東') {
        without = a;
        withHeading = b;
      }
      lines.add(row('$dir 方向なし', a));
      lines.add(row('$dir 方向あり', b));
    }
    // ignore: avoid_print
    print(lines.join('\n'));

    expect(withHeading!.offRoute, lessThanOrEqualTo(without!.offRoute));
    expect(withHeading.missed, lessThanOrEqualTo(without.missed));
    final midEast = (
      _simulate(data, cases['中ほどから東へ']!, linkM: 2000, intervalMin: 3, alertAt: t),
      _simulate(data, cases['中ほどから東へ']!, linkM: 2000, intervalMin: 3, useHeading: true, alertAt: t),
    );
    expect(midEast.$2.offRoute, lessThan(midEast.$1.offRoute));
  });
}
