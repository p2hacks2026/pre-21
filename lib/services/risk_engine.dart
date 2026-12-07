import 'dart:math' as math;

import '../models/weather.dart';
import '../models/zone_data.dart';

enum RiskLevel {
  low('低', 0),
  medium('中', 1),
  high('高', 2),
  veryHigh('非常に高い', 3);

  const RiskLevel(this.label, this.rank);
  final String label;
  final int rank;

  bool operator >=(RiskLevel other) => rank >= other.rank;
}

/// ある区域の、ある時点での危険度。
class ZoneRisk {
  const ZoneRisk({
    required this.zone,
    required this.score,
    required this.level,
    required this.hourFactor,
    required this.monthFactor,
    required this.weatherFactor,
    required this.trafficFactor,
  });

  final RiskZone zone;
  final double score;
  final RiskLevel level;
  final double hourFactor;
  final double monthFactor;
  final double weatherFactor;
  final double trafficFactor;
}

/// 危険度の判定 (F3)。
///
/// score = 年あたりロードキル件数 × 時刻係数 × 月係数 × 気象係数 × 交通量係数
///
/// 時刻係数・月係数はロードキルデータの発生時刻から作った分布（平均 1.0）。
/// 交通量係数はデータ請求中のため今は常に 1.0。
class RiskEngine {
  const RiskEngine(this.data);

  final ZoneDataset data;

  /// 区分のしきい値（score がこの値以上ならそのレベル）。
  static const mediumAt = 1.0;
  static const highAt = 3.0;
  static const veryHighAt = 6.0;

  static RiskLevel levelFor(double score) {
    if (score >= veryHighAt) return RiskLevel.veryHigh;
    if (score >= highAt) return RiskLevel.high;
    if (score >= mediumAt) return RiskLevel.medium;
    return RiskLevel.low;
  }

  /// 気象係数。気象が取れないとき（null / unknown）は 1.0 で判定を続ける (N5)。
  static double weatherFactor(WeatherSnapshot? w) {
    switch (w?.condition) {
      case WeatherCondition.fog:
        return 1.3;
      case WeatherCondition.snow:
        return 1.3;
      case WeatherCondition.rain:
        return 1.2;
      case WeatherCondition.clear:
      case WeatherCondition.unknown:
      case null:
        return 1.0;
    }
  }

  ZoneRisk evaluate(RiskZone zone, DateTime now, WeatherSnapshot? weather) {
    final perYear = zone.kills / (data.years <= 0 ? 1 : data.years);
    final hour = data.hourWeights[now.hour];
    final month = data.monthWeights[now.month - 1];
    final wf = weatherFactor(weather);
    const tf = 1.0; // TODO: 交通量データが届いたら zone.traffic から算出する
    final score = perYear * hour * month * wf * tf;
    return ZoneRisk(
      zone: zone,
      score: score,
      level: levelFor(score),
      hourFactor: hour,
      monthFactor: month,
      weatherFactor: wf,
      trafficFactor: tf,
    );
  }

  List<ZoneRisk> evaluateAll(DateTime now, WeatherSnapshot? weather) =>
      [for (final z in data.zones) evaluate(z, now, weather)];
}

/// 2点間の距離（m、球面近似）。
double distanceMeters(double lat1, double lon1, double lat2, double lon2) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(lat2 - lat1);
  final dLon = rad(lon2 - lon1);
  final a = math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.pow(math.sin(dLon / 2), 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(a)));
}
