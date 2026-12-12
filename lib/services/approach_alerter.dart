import 'dart:math' as math;

import 'risk_engine.dart';

/// 現在地から見た区域の危険度と距離。
class ZoneApproach {
  ZoneApproach({
    required this.risk,
    required this.distanceToEdgeM,
    this.bearingDeg,
    double? centerDistanceM,
  }) : centerDistanceM = centerDistanceM ?? distanceToEdgeM + risk.zone.radiusM;

  final ZoneRisk risk;

  /// 区域の縁までの距離（m）。区域内なら 0。
  final double distanceToEdgeM;

  /// 現在地から区域の中心を見た方角（度、北が 0、時計回り）。わからなければ null。
  final double? bearingDeg;

  /// 区域の中心までの距離（m）。省略したら縁までの距離＋区域の半径とみなす。
  final double centerDistanceM;

  /// 進行方向 [headingDeg] から見て前方にあるか (#22)。
  ///
  /// 区域の中にいるとき、方角か進行方向がわからないときは前方とみなす（通知を取りこぼさないため）。
  /// 前方とみなす幅は、進行方向から左右 [ApproachAlerter.aheadHalfAngleDeg] 度に、
  /// 区域の見かけの大きさ（近いほど広い）を足したもの。
  bool isAhead(double? headingDeg) {
    final b = bearingDeg;
    if (headingDeg == null || b == null) return true;
    if (distanceToEdgeM < ApproachAlerter.insideM) return true;
    final center = centerDistanceM;
    final halfWidth = center <= 0 ? 90.0 : math.atan2(risk.zone.radiusM, center) * 180 / math.pi;
    return angleDiffDegrees(b, headingDeg) <= ApproachAlerter.aheadHalfAngleDeg + halfWidth;
  }
}

/// 隣り合う危険区域をまとめた「危険区間」。
///
/// 渋滞案内が「この先◯km渋滞」と区間で1回だけ知らせるのと同じく、
/// 通知は区域ごとではなく区間ごとに1回だけ出す。
class DangerStretch {
  DangerStretch(List<ZoneApproach> zones)
    : zones = List.unmodifiable(
        [...zones]..sort((x, y) => x.distanceToEdgeM.compareTo(y.distanceToEdgeM)),
      );

  /// 区間に含まれる区域（近い順）。
  final List<ZoneApproach> zones;

  /// いちばん近い区域。
  ZoneApproach get nearest => zones.first;

  /// 区間の縁までの距離（m）。区間内なら 0。
  double get distanceToEdgeM => nearest.distanceToEdgeM;

  /// 区間の中でいちばん高い危険度。
  RiskLevel get level => zones.map((z) => z.risk.level).reduce((a, b) => b.rank > a.rank ? b : a);

  /// 区間のおおよその長さ（m）。区域の中心どうしのいちばん遠い距離に、区域1つ分を足したもの。
  late final double lengthM = () {
    var span = 0.0;
    for (var i = 0; i < zones.length; i++) {
      final a = zones[i].risk.zone;
      for (var j = i + 1; j < zones.length; j++) {
        final b = zones[j].risk.zone;
        final d = distanceMeters(a.lat, a.lon, b.lat, b.lon);
        if (d > span) span = d;
      }
    }
    return span + ApproachAlerter.zoneSizeM;
  }();

  /// 区間の終わり（いちばん遠い区域の向こう側の縁）までのおおよその距離（m、直線距離）。
  /// 進行方向がわかっているときは区間に前方の区域しか入らないので、「残り」の目安になる。
  ///
  /// [heading] を渡すと、区域の中心までの距離を進行方向へ射影して測る。区域の中心を
  /// 過ぎたあとに残りが増えないようにするため（0 未満は 0）。
  double remainingM([double? heading]) => zones
      .map((z) {
        final b = z.bearingDeg;
        final along = heading == null || b == null
            ? z.centerDistanceM
            : z.centerDistanceM * math.cos(angleDiffDegrees(b, heading) * math.pi / 180);
        return math.max(0.0, along + z.risk.zone.radiusM);
      })
      .reduce(math.max);
}

/// 接近通知を出すかどうかを決める (F1)。
///
/// - 進行方向がわかっていれば、前方にある区域だけを扱う (#22)。通り過ぎた区域や、
///   横を通る別の道路の区域では通知しない。
/// - 隣り合う危険区域は1つの「危険区間」にまとめ、区間ごとに1回だけ通知する。
/// - 一度通知した区間は、通知距離より十分遠ざかるまで再通知しない。
/// - 通知どうしは最短でも [update] の minInterval だけあける。ただし前回より
///   危険度が高い区間の手前 [bypassWithinM] まで近づいたときは、
///   [levelUpBypassesInterval] が true なら待たずに通知する。
///   間隔をあけている間に近づいた区間は、間隔が過ぎた時点でまだ通知距離内なら通知する。
class ApproachAlerter {
  ApproachAlerter({
    this.urgencyScaleM,
    this.urgencyBaseM = 1000,
    this.alertAt = RiskEngine.alertAt,
    this.linkDistanceM = defaultLinkDistanceM,
    this.levelUpBypassesInterval = true,
    this.waitForHeading = false,
  });

  /// 緊急度で鳴らすときの距離の目盛り（m） (#8)。null なら今までどおり、通知距離に入ったら鳴らす。
  ///
  /// 区域ごとに、縁から [urgencyBaseM] + [urgencyScaleM] × (score ÷ [alertAt] − 1) の距離
  /// （通知距離が上限）まで近づいたら鳴らす。危険度が高い区域ほど早く、しきい値すれすれの区域は
  /// [urgencyBaseM] まで近づいてから知らせる。区間の中では、いちばん早く鳴る区域に合わせる。
  ///
  /// 緊急度 = (score ÷ [alertAt]) ÷ (1 + (縁までの距離 − [urgencyBaseM]) ÷ [urgencyScaleM]) が
  /// 1 以上になったら鳴らす、と言い換えられる。
  final double? urgencyScaleM;

  /// 緊急度で鳴らすときに、どの区域でも最低限これだけ手前で鳴らす距離（m）。
  final double urgencyBaseM;

  /// 通知のしきい値（score）。[ZoneRisk.alert] を決めたのと同じ値を渡す。
  final double alertAt;

  /// 区域 [a] で鳴らす距離（縁から、m）。
  double triggerDistanceM(ZoneApproach a, double notifyDistanceM) {
    final scale = urgencyScaleM;
    if (scale == null) return notifyDistanceM;
    return math.min(notifyDistanceM, urgencyBaseM + scale * (a.risk.score / alertAt - 1));
  }

  /// true なら、進行方向がわかるまでは区間の中にいるときしか通知しない。
  /// 走行モードを道の途中で始めたとき、後ろの区域で鳴らないようにする (#22)。
  /// 区間の表示は、方向がわからない間も全方向で続ける。
  final bool waitForHeading;

  /// 区域の中心どうしがこの距離以内なら同じ区間にまとめる（m）。
  /// 約1kmメッシュで、斜め隣（約1.3km）と、1区域分の切れ目（約1.9km）までをつなぐ。
  final double linkDistanceM;

  /// 前回の通知より危険度が高い区間の手前 [bypassWithinM] まで来たら、通知の間隔を待たずに通知する。
  final bool levelUpBypassesInterval;

  /// 間隔を待たずに通知する距離（m）。遠くの区間で間隔を破らないよう、手前 2km に限る。
  static const bypassWithinM = 2000.0;

  static const defaultLinkDistanceM = 2000.0;

  /// 進行方向から左右この角度（度）以内を前方とみなす。道路の曲がりを見込んで広めにとる。
  static const aheadHalfAngleDeg = 60.0;

  /// 区域1つ分の大きさ（m、3次メッシュの1辺のおよそ）。
  static const zoneSizeM = 1000.0;

  /// 再通知を許可する距離 = 通知距離 × [rearmRatio] + [rearmMarginM]
  static const rearmRatio = 1.2;
  static const rearmMarginM = 300.0;

  /// この距離（m）より近ければ区間の中にいるとみなす。
  static const insideM = 50.0;

  /// 「次の危険区域」として示すのは、縁までこの距離（m）以内の区間だけ。
  /// 遠く離れた区域（函館で走り始めて苫小牧の区域など）を出さないため。
  static const nextRangeM = 10000.0;

  /// 区間のどの区域からもこの距離（m）より離れたら、区間を抜けたとみなす。
  /// GPS の揺れで「抜けた」「入った」を繰り返さないよう、[insideM] より大きくする。
  static const exitMarginM = 300.0;

  /// 通知済みの区域（区間のどれか1つでも入っていれば、その区間は通知済み）。
  final Set<String> _alerted = {};

  /// 今いる（直前までいた）区間の区域。
  Set<String> _insideIds = {};

  /// 直近の [update] で危険区間を抜けたら true。
  bool justExited = false;

  DateTime? lastAlertAt;
  RiskLevel? lastAlertLevel;

  /// 直近の [update] でまとめた危険区間（近い順）。
  List<DangerStretch> stretches = const [];

  /// 直近の [update] で使った進行方向。わからなければ null。
  double? headingDeg;

  void reset() {
    _alerted.clear();
    _insideIds = {};
    justExited = false;
    lastAlertAt = null;
    lastAlertLevel = null;
    stretches = const [];
    headingDeg = null;
  }

  /// 今回新たに通知すべき区間を近い順に返す。
  ///
  /// [heading] は進行方向（度）。null なら方向を考えず、全方向の区域を扱う。
  List<DangerStretch> update(
    List<ZoneApproach> approaches,
    double notifyDistanceM, {
    DateTime? now,
    Duration minInterval = Duration.zero,
    double? heading,
  }) {
    headingDeg = heading;
    final t = now ?? DateTime.now();
    final rearmAt = notifyDistanceM * rearmRatio + rearmMarginM;

    // 十分離れた区域は通知済みから外す
    final distance = {for (final a in approaches) a.risk.zone.id: a.distanceToEdgeM};
    _alerted.removeWhere((id) => (distance[id] ?? double.infinity) > rearmAt);

    stretches = groupStretches([
      for (final a in approaches)
        if (a.risk.alert && a.isAhead(heading)) a,
    ], linkDistanceM);

    _trackInside(distance);

    final pending = <DangerStretch>[];
    for (final s in stretches) {
      if (s.zones.any((z) => _alerted.contains(z.risk.zone.id))) {
        // 通知済みの区間が先へ延びても、新しい区間として鳴らさない
        _alerted.addAll(s.zones.map((z) => z.risk.zone.id));
      } else if (s.zones.any((z) => z.distanceToEdgeM <= triggerDistanceM(z, notifyDistanceM)) &&
          (heading != null || !waitForHeading || s.distanceToEdgeM < insideM)) {
        pending.add(s);
      }
    }
    if (pending.isEmpty) return const [];

    final last = lastAlertAt;
    final intervalPassed = last == null || t.difference(last) >= minInterval;
    final fresh = intervalPassed
        ? pending
        : [
            if (levelUpBypassesInterval)
              for (final s in pending)
                if ((lastAlertLevel == null || s.level.rank > lastAlertLevel!.rank) &&
                    s.distanceToEdgeM <= bypassWithinM)
                  s,
          ];
    if (fresh.isEmpty) return const []; // 間隔が過ぎるまで待つ

    for (final s in fresh) {
      _alerted.addAll(s.zones.map((z) => z.risk.zone.id));
    }
    lastAlertAt = t;
    lastAlertLevel = fresh.map((s) => s.level).reduce((a, b) => b.rank > a.rank ? b : a);
    return fresh;
  }

  /// 今いる区間を覚えておき、そこから十分離れたら [justExited] を立てる。
  void _trackInside(Map<String, double> distance) {
    justExited = false;
    final inside = stretches.where((s) => s.distanceToEdgeM < insideM).firstOrNull;
    if (inside != null) {
      _insideIds = {for (final z in inside.zones) z.risk.zone.id};
    } else if (_insideIds.isNotEmpty &&
        _insideIds.every((id) => (distance[id] ?? double.infinity) > exitMarginM)) {
      _insideIds = {};
      justExited = true;
    }
  }

  /// 走行画面に「次の危険区域」として示す区間。周囲 [nextRangeM] 以内に
  /// 通知対象（[ZoneRisk.alert]）の区間がなければ null。
  DangerStretch? get nextStretch =>
      stretches.where((s) => s.distanceToEdgeM <= nextRangeM).firstOrNull;

  /// 今いる危険区間。区間の外なら null。
  DangerStretch? get currentStretch =>
      stretches.where((s) => s.distanceToEdgeM < insideM).firstOrNull;
}

/// 中心どうしが [linkDistanceM] 以内の区域をつなげて区間にまとめる（近い順）。
List<DangerStretch> groupStretches(List<ZoneApproach> zones, double linkDistanceM) {
  if (zones.isEmpty) return const [];
  final parent = List<int>.generate(zones.length, (i) => i);
  int find(int i) {
    while (parent[i] != i) {
      parent[i] = parent[parent[i]];
      i = parent[i];
    }
    return i;
  }

  // 近くの区域だけを比べるよう、緯度経度の格子に振り分ける
  const mPerDegLat = 111000.0;
  final cellLat = (linkDistanceM < 1 ? 1.0 : linkDistanceM) / mPerDegLat;
  final cellLon = cellLat * 1.5; // 北海道（緯度 42〜45度）では経度1度 ≒ 緯度1度 × 0.7
  final grid = <(int, int), List<int>>{};
  (int, int) cellOf(int i) {
    final z = zones[i].risk.zone;
    return ((z.lat / cellLat).floor(), (z.lon / cellLon).floor());
  }

  for (var i = 0; i < zones.length; i++) {
    grid.putIfAbsent(cellOf(i), () => []).add(i);
  }
  for (var i = 0; i < zones.length; i++) {
    final (cy, cx) = cellOf(i);
    final a = zones[i].risk.zone;
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        for (final j in grid[(cy + dy, cx + dx)] ?? const <int>[]) {
          if (j <= i) continue;
          final b = zones[j].risk.zone;
          if (distanceMeters(a.lat, a.lon, b.lat, b.lon) <= linkDistanceM) {
            parent[find(j)] = find(i);
          }
        }
      }
    }
  }

  final groups = <int, List<ZoneApproach>>{};
  for (var i = 0; i < zones.length; i++) {
    groups.putIfAbsent(find(i), () => []).add(zones[i]);
  }
  return [for (final g in groups.values) DangerStretch(g)]
    ..sort((x, y) => x.distanceToEdgeM.compareTo(y.distanceToEdgeM));
}
