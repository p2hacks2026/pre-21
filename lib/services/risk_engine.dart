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
  ZoneRisk({
    required this.zone,
    required this.score,
    required this.level,
    required this.monthFactor,
    required this.weatherFactor,
    this.weather,
    bool? alert,
  }) : alert = alert ?? level >= RiskLevel.high;

  final RiskZone zone;

  /// 道内国道平均に対する倍率（季節・気象込み）。
  final double score;
  final RiskLevel level;
  final double monthFactor;
  final double weatherFactor;

  /// この区域の判定に使った気象（区域の最寄りのアメダス）。取れていなければ null。
  final WeatherSnapshot? weather;

  /// 通知の対象か (#8)。地図の色分け（[level]）とは別の基準 [RiskEngine.alertAt] で決める。
  /// 省略したときは、危険度が「高」以上なら対象とする。
  final bool alert;
}

/// 危険度の判定 (F3)。
///
/// score = 1台あたりの衝突しやすさ（道内国道平均に対する倍率）× 月係数 × 気象係数
///
/// 倍率は tools/build_zones.py が件数 ÷ 台キロから求める。時刻は元データの
/// 発生時刻がほぼ記録されていないため使わない。
class RiskEngine {
  const RiskEngine(this.data);

  final ZoneDataset data;

  /// 区分のしきい値（score がこの値以上ならそのレベル）。道内国道平均の何倍か。
  static const mediumAt = 3.0;
  static const highAt = 6.0;
  static const veryHighAt = 12.0;

  /// 通知のしきい値 (#8)。score がこの値以上の区域に近づいたら通知する。
  ///
  /// 地図の色分け（[mediumAt]・[highAt]・[veryHighAt]）とは目的が違うので分けている。
  /// 地図は「どこがどのくらい危ないか」を見せる。通知は回数が多すぎると慣れて効かなくなるため、
  /// 10月に100kmあたり5〜10回に収まり、走る距離のうち「危険区間」の中が3割までになる値にする。
  /// チームで決めた平均の4倍（#75）。test/alert_budget_test.dart の結果で、10月に100kmあたり約7.5回、
  /// 危険区間の中を走る割合が約30%。補正の強さ（#3）で倍率が変わったら、同じテストで確かめ直す。
  static const alertAt = 4.0;

  /// 地図の凡例に出す、通知の基準の説明。
  static String get alertRuleLabel {
    if (alertAt == highAt) return '「${RiskLevel.high.label}」以上で通知';
    final v = alertAt == alertAt.roundToDouble() ? alertAt.toStringAsFixed(0) : alertAt.toStringAsFixed(1);
    return '平均の$v倍以上で通知';
  }

  static RiskLevel levelFor(double score) {
    if (score >= veryHighAt) return RiskLevel.veryHigh;
    if (score >= highAt) return RiskLevel.high;
    if (score >= mediumAt) return RiskLevel.medium;
    return RiskLevel.low;
  }

  /// 雨の気象係数。ロードキル記録（シカ、2019〜2024年）とアメダス日別値の
  /// ケースクロスオーバー分析で、雨の日の記録は 0.92 倍（95%信頼区間 0.89〜0.96）。
  /// 詳細は docs/data_notes/weather_coefficients.md (#13)。
  static const rainFactor = 0.92;

  /// 雪の気象係数。同じ分析で 0.76 倍（95%信頼区間 0.71〜0.82）。
  static const snowFactor = 0.76;

  /// 視界不良（視程1km未満）の気象係数。データで確かめられていない仮の値 (#13)。
  static const fogFactor = 1.3;

  /// 気象係数。気象が取れないとき（null / unknown）は 1.0 で判定を続ける (N5)。
  static double weatherFactor(WeatherSnapshot? w) {
    switch (w?.condition) {
      case WeatherCondition.fog:
        return fogFactor;
      case WeatherCondition.snow:
        return snowFactor;
      case WeatherCondition.rain:
        return rainFactor;
      case WeatherCondition.clear:
      case WeatherCondition.cloudy:
      case WeatherCondition.unknown:
      case null:
        return 1.0;
    }
  }

  ZoneRisk evaluate(RiskZone zone, DateTime now, WeatherSnapshot? weather) {
    final month = data.monthWeights[now.month - 1];
    final wf = weatherFactor(weather);
    final score = (zone.rateRatio ?? 0) * month * wf; // 交通量のない区域は通知しない
    return ZoneRisk(
      zone: zone,
      score: score,
      level: levelFor(score),
      monthFactor: month,
      weatherFactor: wf,
      weather: weather,
      alert: score >= alertAt,
    );
  }

  /// 全区域の危険度。気象は区域ごとに [weatherFor] で引く（null なら気象なし）。
  List<ZoneRisk> evaluateAll(DateTime now, WeatherSnapshot? Function(RiskZone zone)? weatherFor) =>
      [for (final z in data.zones) evaluate(z, now, weatherFor?.call(z))];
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

/// 点1から点2を見た方角（度、北が 0、時計回り、0〜360）。
double bearingDegrees(double lat1, double lon1, double lat2, double lon2) {
  double rad(double d) => d * math.pi / 180;
  final p1 = rad(lat1);
  final p2 = rad(lat2);
  final dLon = rad(lon2 - lon1);
  final y = math.sin(dLon) * math.cos(p2);
  final x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dLon);
  return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
}

/// 2つの方角の差（度、0〜180）。
double angleDiffDegrees(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}
