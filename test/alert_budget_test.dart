// 通知のしきい値と鳴らし方を変えたとき、10月にどれくらい鳴るかを数える (#8)。
//
//     flutter test test/alert_budget_test.dart --reporter expanded
//
// 結果は build/alert_budget.json にも書き出す。tools/backtest.py --alert-sim で読み込み、
// 「記録が入った割合（見逃しの少なさ）」と組み合わせて、条件を満たす中でいちばんよい
// しきい値と緊急度の目盛りを選ぶ。補正の強さ（#3）などで zones.json が変わったら走らせ直す。
//
// 鳴らし方
// - 一律：しきい値以上の区域に、通知距離（5km）まで近づいたら鳴らす（今のアプリ）
// - 緊急度：ApproachAlerter.urgencyBaseM と urgencyScaleM を使う。危険度が高い区域ほど早く鳴る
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

/// 調べる鳴らし方。null は一律（通知距離で鳴らす）。
/// (最低限の手前距離, 目盛り)（m）は緊急度で鳴らす（ApproachAlerter.urgencyBaseM と urgencyScaleM）。
const _styles = <(double, double)?>[
  null,
  (1000, 1000),
  (1000, 2000),
  (1000, 4000),
  (2000, 1000),
  (2000, 2000),
  (2000, 4000),
];

/// これより手前で鳴っていなければ「遅い」とみなす（m）。時速60kmで約1分。
const _lateM = 1000.0;

/// これより離れた区域へは走らずに飛ぶ（m）。
const _jumpM = 10000.0;

const _notifyM = 5000.0;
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

/// 走った結果の合計。
class _Tally {
  int alerts = 0;
  double meters = 0;
  double insideM = 0;

  /// 鳴ったときの、区間の縁までの距離（m）。
  final leads = <double>[];

  /// 入った危険区間の数と、そのうち [_lateM] より手前で鳴っていなかった数。
  int entered = 0;
  int late = 0;

  /// [late] のうち、入る前に一度も鳴らなかった区間（最短間隔で待たされた、など）。
  int silent = 0;

  double get per100km => meters > 0 ? alerts / meters * 1e5 : 0;
  double get insideShare => meters > 0 ? insideM / meters : 0;
  double get lateShare => entered > 0 ? late / entered : 0;
  double get medianLeadKm {
    if (leads.isEmpty) return double.nan;
    final s = [...leads]..sort();
    return s[s.length ~/ 2] / 1000;
  }
}

/// 1本のルートを走り、[tally] に足す。
void _drive(
  List<(double, double)> route,
  _Grid grid,
  DateTime when,
  double alertAt,
  (double, double)? style,
  _Tally tally,
) {
  final alerter = ApproachAlerter(
    waitForHeading: true,
    alertAt: alertAt,
    urgencyBaseM: style?.$1 ?? 1000,
    urgencyScaleM: style?.$2,
  );
  final tracker = HeadingTracker();
  final earlyIds = <String>{}; // _lateM より手前で鳴った区間の区域
  final alertedIds = <String>{}; // 鳴った区間の区域
  var insideIds = <String>{};
  var driven = 0.0;
  for (var i = 1; i < route.length; i++) {
    final (lat0, lon0) = route[i - 1];
    final (lat1, lon1) = route[i];
    final seg = distanceMeters(lat0, lon0, lat1, lon1);
    if (seg > _jumpM) {
      alerter.reset();
      tracker.reset();
      insideIds = {};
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
            distanceToEdgeM: math.max(
              0,
              distanceMeters(lat, lon, r.zone.lat, r.zone.lon) - r.zone.radiusM,
            ),
            bearingDeg: bearingDegrees(lat, lon, r.zone.lat, r.zone.lon),
          ),
      ];
      final heading = tracker.update(lat, lon, speedMps: _speedKmh / 3.6);
      final fresh = alerter.update(
        approaches,
        _notifyM,
        now: when.add(Duration(milliseconds: (pos / (_speedKmh / 3.6) * 1000).round())),
        minInterval: Duration(minutes: SettingsStore.defaultIntervalMin),
        heading: heading,
      );
      if (fresh.isNotEmpty) tally.alerts++;
      for (final s in fresh) {
        tally.leads.add(s.distanceToEdgeM);
        alertedIds.addAll(s.zones.map((z) => z.risk.zone.id));
        if (s.distanceToEdgeM >= _lateM) earlyIds.addAll(s.zones.map((z) => z.risk.zone.id));
      }
      final inside = alerter.currentStretch;
      if (inside != null) {
        tally.insideM += seg / steps;
        final ids = {for (final z in inside.zones) z.risk.zone.id};
        if (!ids.any(insideIds.contains)) {
          tally.entered++;
          if (!ids.any(earlyIds.contains)) {
            tally.late++;
            if (!ids.any(alertedIds.contains)) tally.silent++;
          }
        }
        insideIds = ids;
      } else {
        insideIds = {};
      }
    }
    driven += seg;
  }
  tally.meters += driven;
}

String _x(double v) => v.toStringAsFixed(v == v.roundToDouble() ? 0 : 1);

void main() {
  final data = ZoneDataset.fromJson(
    jsonDecode(File('assets/data/zones.json').readAsStringSync()) as Map<String, dynamic>,
  );
  final engine = RiskEngine(data);
  final routes = {for (final n in _routes) n: _route(data, n)};

  test('しきい値と鳴らし方ごとの、10月の通知の量 (#8)', () {
    final when = DateTime(2026, 10, 15, 18);
    final base = [for (final z in data.zones) engine.evaluate(z, when, null)];
    final totalKills = data.zones.fold<int>(0, (s, z) => s + z.kills);
    var oneWayKm = 0.0;
    for (final r in routes.values) {
      for (var i = 1; i < r.length; i++) {
        final d = distanceMeters(r[i - 1].$1, r[i - 1].$2, r[i].$1, r[i].$2);
        if (d <= _jumpM) oneWayKm += d / 1000;
      }
    }
    final lines = [
      '路線 ${_routes.map((n) => '$n号').join('・')}（片道 約${oneWayKm.round()}km）、両方向。'
          '通知距離 ${_x(_notifyM / 1000)}km、最短間隔 ${SettingsStore.defaultIntervalMin}分、'
          '時速 ${_speedKmh.round()}km、気象なし',
      'しきい値\t鳴らし方\t10月の対象区域\t対象区域の記録の割合\t100kmあたりの通知\t'
          '危険区間の中を走った割合\t鳴った距離の中央値\t${_x(_lateM / 1000)}kmより手前で鳴らずに入った区間',
    ];
    final rows = <Map<String, Object?>>[];
    final fixedPer100 = <double>[];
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
      final flagged = risks.where((r) => r.alert).toList();
      final killShare = flagged.fold<int>(0, (s, r) => s + r.zone.kills) / totalKills;
      for (final style in _styles) {
        final tally = _Tally();
        for (final r in routes.values) {
          _drive(r, grid, when, t, style, tally);
          _drive(r.reversed.toList(), grid, when, t, style, tally);
        }
        if (style == null) fixedPer100.add(tally.per100km);
        rows.add({
          'threshold': t,
          'urgencyBaseM': style?.$1,
          'urgencyScaleM': style?.$2,
          'octZones': flagged.length,
          'killShare': killShare,
          'alertsPer100km': tally.per100km,
          'insideShare': tally.insideShare,
          'medianLeadKm': tally.leads.isEmpty ? null : tally.medianLeadKm,
          'lateShare': tally.lateShare,
          'entered': tally.entered,
          'silentShare': tally.entered > 0 ? tally.silent / tally.entered : 0,
        });
        lines.add(
          '${_x(t)}倍\t${style == null ? '一律' : '緊急度 ${_x(style.$1 / 1000)}+${_x(style.$2 / 1000)}km'}\t${flagged.length}\t'
          '${(killShare * 100).toStringAsFixed(1)}%\t${tally.per100km.toStringAsFixed(1)}回\t'
          '${(tally.insideShare * 100).toStringAsFixed(0)}%\t'
          '${tally.leads.isEmpty ? '-' : '${tally.medianLeadKm.toStringAsFixed(1)}km'}\t'
          '${(tally.lateShare * 100).toStringAsFixed(0)}%（うち鳴らず'
          '${(tally.entered > 0 ? tally.silent / tally.entered * 100 : 0).toStringAsFixed(0)}%、${tally.entered}区間中）',
        );
      }
    }
    // ignore: avoid_print
    print(lines.join('\n'));

    Directory('build').createSync(recursive: true);
    File('build/alert_budget.json').writeAsStringSync(
      const JsonEncoder.withIndent(' ').convert({
        'month': 10,
        'notifyDistanceM': _notifyM,
        'minIntervalMin': SettingsStore.defaultIntervalMin,
        'speedKmh': _speedKmh,
        'lateM': _lateM,
        'routes': _routes,
        'oneWayKm': oneWayKm,
        'rows': rows,
      }),
    );

    // しきい値をいちばん上げれば、いちばん下げたときより通知は少ない
    // （最短間隔があるので、途中のしきい値どうしでは前後することがある）
    expect(fixedPer100.last, lessThan(fixedPer100.first));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
