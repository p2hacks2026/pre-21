import 'risk_engine.dart';

/// 現在地から見た区域の危険度と距離。
class ZoneApproach {
  const ZoneApproach({required this.risk, required this.distanceToEdgeM});

  final ZoneRisk risk;

  /// 区域の縁までの距離（m）。区域内なら 0。
  final double distanceToEdgeM;
}

/// 接近通知を出すかどうかを決める (F1)。
///
/// 一度通知した区域は、通知距離より十分遠ざかるまで再通知しない。
/// 区域の近くを走り続けても通知音が鳴り続けないようにするため。
class ApproachAlerter {
  ApproachAlerter({this.minLevel = RiskLevel.high});

  /// この危険度以上の区域だけ通知する。
  final RiskLevel minLevel;

  final Set<String> _alerted = {};

  /// 再通知を許可する距離 = 通知距離 × [rearmRatio] + [rearmMarginM]
  static const rearmRatio = 1.2;
  static const rearmMarginM = 300.0;

  void reset() => _alerted.clear();

  /// 今回新たに通知すべき区域を近い順に返す。
  List<ZoneApproach> update(List<ZoneApproach> approaches, double notifyDistanceM) {
    final rearmAt = notifyDistanceM * rearmRatio + rearmMarginM;
    final fresh = <ZoneApproach>[];
    for (final a in approaches) {
      final id = a.risk.zone.id;
      if (_alerted.contains(id)) {
        if (a.distanceToEdgeM > rearmAt) _alerted.remove(id);
        continue;
      }
      if (a.risk.level >= minLevel && a.distanceToEdgeM <= notifyDistanceM) {
        _alerted.add(id);
        fresh.add(a);
      }
    }
    fresh.sort((x, y) => x.distanceToEdgeM.compareTo(y.distanceToEdgeM));
    return fresh;
  }
}
