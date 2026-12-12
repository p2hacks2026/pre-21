// 通知のしきい値（RiskEngine.alertAt）を変えたとき、10月に100kmあたり何回鳴るかを数える (#8)。
//
// しきい値は「10月に100kmあたり5〜10回」に収まる値から逆算して決める方針なので、
// 補正の強さ（#3）などで zones.json が変わったら、このテストの出力を見て決め直す。
//
//     flutter test test/alert_budget_test.dart --reporter expanded
//
// 道路の形のデータは持っていないので、alert_simulation_test.dart と同じく、路線ごとに区域の中心を
// 端から順に近いものへたどった折れ線を道路とみなす。10kmより離れた区域へのつなぎは
// 走らずに飛ばす（走行モードを入れ直したのと同じ扱い）。両方向に走り、50m ごとに位置を更新し、
// 時速 50km で時刻を進める。通知の設定はアプリの初期値（通知距離 5km、最短間隔 10分、
// 区間まとめ 2km、進行方向あり）。気象は考えない（係数 1.0）。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/services/approach_alerter.dart';
import 'package:shikadoko/services/heading_tracker.dart';
import 'package:shikadoko/services/risk_engine.dart';
import 'package:shikadoko/services/settings_store.dart';

/// 走る路線（シカの記録が多い国道）。
const _routes = ['44', '38', '36', '272', '274', '40', '5', '238'];

/// 調べるしきい値（道内国道平均の何倍か）。
const _thresholds = [3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 10.0, 12.0];

/// これより離れた区域へは走らずに飛ぶ（m）。
const _jumpM = 10000.0;

const _stepM = 50.0;
const _speedKmh = 50.0;

/// 区域の中心を、端から順に近いものへたどる。端は路線の重心からいちばん遠い区域。
List<(double, double)> _route(ZoneDataset data, String number) {
  final pts = [
    for (final z in data.zones)
      if (z.name.startsWith('国道$number号')) (z.lat, z.lon),
  ];
  if (pts.length < 2) return pts;
  final cLat = pts.map((p) => p.$1).reduce((a, b) => a + b) / pts.length;
  final cLon = pts.map((p) => p.$2).reduce((a, b) => a + b) / pts.length;
  var start = 0;
  for (var i = 1; i < pts.length; i++) {
    if (distanceMeters(cLat, cLon, pts[i].$1, pts[i].$2) >
        distanceMeters(cLat, cLon, pts[start].$1, pts[start].$2)) {
      start = i;
    }
  }
  final route = [pts.removeAt(start)];
  while (pts.isNotEmpty) {
    final (lat, lon) = route.last;
    var best = 0;
    var bestD = double.infinity;
    for (var i = 0; i < pts.length; i++) {
      final d = distanceMeters(lat, lon, pts[i].$1, pts[i].$2);
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    route.add(pts.removeAt(best));
  }
  return route;
}

/// 近くの区域だけを調べるための格子。
class _Grid {
  _Grid(List<ZoneRisk> risks) {
    for (final r in risks) {
      _cells.putIfAbsent(_key(r.zone.lat, r.zone.lon), () => []).add(r);
    }
  }

  static const _cellLat = 0.1; // 約11km
  static const _cellLon = 0.14; // 北海道で約11km

  final _cells = <(int, int), List<ZoneRisk>>{};

  (int, int) _key(double lat, double lon) => ((lat / _cellLat).floor(), (lon / _cellLon).floor());

  Iterable<ZoneRisk> near(double lat, double lon) sync* {
    final (y, x) = _key(lat, lon);
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        yield* _cells[(y + dy, x + dx)] ?? const <ZoneRisk>[];
      }
    }
  }
}

/// 1本のルートを走り、通知の回数・走った距離（m）・危険区間の中を走った距離（m）を返す。
(int, double, double) _drive(List<(double, double)> route, _Grid grid, DateTime when) {
  final alerter = ApproachAlerter(waitForHeading: true);
  final tracker = HeadingTracker();
  var alerts = 0;
  var driven = 0.0;
  var inside = 0.0;
  for (var i = 1; i < route.length; i++) {
    final (lat0, lon0) = route[i - 1];
    final (lat1, lon1) = route[i];
    final seg = distanceMeters(lat0, lon0, lat1, lon1);
    if (seg > _jumpM) {
      alerter.reset();
      tracker.reset();
      continue;
    }
    final steps = math.max(1, (seg / _stepM).ceil());
    for (var k = 1; k <= steps; k++) {
      final f = k / steps;
      final lat = lat0 + (lat1 - lat0) * f;
      final lon = lon0 + (lon1 - lon0) * f;
      final pos = driven + seg * f;
      final approaches = [
        for (final r in grid.near(lat, lon))
          ZoneApproach(
            risk: r,
            distanceToEdgeM: math.max(0, distanceMeters(lat, lon, r.zone.lat, r.zone.lon) - r.zone.radiusM),
            bearingDeg: bearingDegrees(lat, lon, r.zone.lat, r.zone.lon),
          ),
      ];
      final heading = tracker.update(lat, lon, speedMps: _speedKmh / 3.6);
      final fresh = alerter.update(
        approaches,
        5000,
        now: when.add(Duration(milliseconds: (pos / (_speedKmh / 3.6) * 1000).round())),
        minInterval: Duration(minutes: SettingsStore.defaultIntervalMin),
        heading: heading,
      );
      if (fresh.isNotEmpty) alerts++;
      if (alerter.currentStretch != null) inside += seg / steps;
    }
    driven += seg;
  }
  return (alerts, driven, inside);
}

void main() {
  final data = ZoneDataset.fromJson(
    jsonDecode(File('assets/data/zones.json').readAsStringSync()) as Map<String, dynamic>,
  );
  final engine = RiskEngine(data);
  final routes = {for (final n in _routes) n: _route(data, n)};

  test('しきい値ごとの、10月の100kmあたりの通知回数 (#8)', () {
    final when = DateTime(2026, 10, 15, 18);
    final base = [for (final z in data.zones) engine.evaluate(z, when, null)];
    final totalKills = data.zones.fold<int>(0, (s, z) => s + z.kills);
    final lines = [
      '路線 ${_routes.map((n) => '$n号').join('・')}、両方向。通知距離 5km、最短間隔 '
          '${SettingsStore.defaultIntervalMin}分、時速 ${_speedKmh.round()}km、気象なし',
      'しきい値\t10月の対象区域\t対象区域の記録の割合\t100kmあたりの通知\t危険区間の中を走った割合\t路線別の通知（往復の平均）',
    ];
    final per100 = <double>[];
    for (final t in _thresholds) {
      final risks = [
        for (final r in base)
          ZoneRisk(
            zone: r.zone,
            score: r.score,
            level: r.level,
            monthFactor: r.monthFactor,
            weatherFactor: r.weatherFactor,
            alert: r.score >= t,
          ),
      ];
      final grid = _Grid(risks);
      var alerts = 0;
      var meters = 0.0;
      var insideM = 0.0;
      final byRoute = <String>[];
      for (final MapEntry(key: n, value: r) in routes.entries) {
        final (a1, m1, i1) = _drive(r, grid, when);
        final (a2, m2, i2) = _drive(r.reversed.toList(), grid, when);
        alerts += a1 + a2;
        meters += m1 + m2;
        insideM += i1 + i2;
        byRoute.add('$n号 ${m1 + m2 > 0 ? ((a1 + a2) / (m1 + m2) * 1e5).toStringAsFixed(1) : '-'}');
      }
      final flagged = risks.where((r) => r.alert).toList();
      final killShare = flagged.fold<int>(0, (s, r) => s + r.zone.kills) / totalKills;
      final rate = alerts / meters * 1e5;
      per100.add(rate);
      lines.add('${t.toStringAsFixed(t == t.roundToDouble() ? 0 : 1)}倍\t${flagged.length}\t'
          '${(killShare * 100).toStringAsFixed(1)}%\t${rate.toStringAsFixed(1)}回\t'
          '${(insideM / meters * 100).toStringAsFixed(0)}%\t${byRoute.join(' / ')}');
    }
    lines.add('走った距離（片道の合計）約${(routes.values.fold<double>(0, (s, r) {
          var m = 0.0;
          for (var i = 1; i < r.length; i++) {
            final d = distanceMeters(r[i - 1].$1, r[i - 1].$2, r[i].$1, r[i].$2);
            if (d <= _jumpM) m += d;
          }
          return s + m;
        }) / 1000).round()}km');
    // ignore: avoid_print
    print(lines.join('\n'));

    // しきい値をいちばん上げれば、いちばん下げたときより通知は少ない
    // （最短間隔があるので、途中のしきい値どうしでは前後することがある）
    expect(per100.last, lessThan(per100.first));
  }, timeout: const Timeout(Duration(minutes: 5)));
}
