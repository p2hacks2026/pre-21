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
    required this.monthFactor,
    required this.weatherFactor,
    this.timeFactor = 1.0,
  });

  final RiskZone zone;

  /// 道内国道平均に対する倍率（季節・気象込み）。
  final double score;
  final RiskLevel level;
  final double monthFactor;
  final double weatherFactor;

  /// 時間帯係数。根拠となるデータがそろうまでは常に 1.0。
  final double timeFactor;
}

/// 危険度の判定 (F3)。
///
/// score = 1台あたりの衝突しやすさ（道内国道平均に対する倍率）× 月係数 × 気象係数 × 時間帯係数
///
/// 倍率は tools/build_zones.py が件数 ÷ 台キロから求める。
/// 時間帯係数は枠だけ用意している。元データの発生時刻がほぼ記録されておらず
/// 根拠が足りないため、既定の係数表はすべて 1.0（＝時刻を使わない）。
class RiskEngine {
  const RiskEngine(this.data, {this.hourlyFactors = defaultHourlyFactors});

  final ZoneDataset data;

  /// 0〜23時の時間帯係数（長さ24）。根拠のある値が出るまでは差し替えない。
  final List<double> hourlyFactors;

  /// 既定の時間帯係数：すべて 1.0。
  static const List<double> defaultHourlyFactors = [
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, //
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
  ];

  /// 時間帯係数の案（既定では使わない）。
  ///
  /// 係数 = 時間帯別の事故割合 ÷ 時間帯別の交通量割合（2時間区間の値を1時間ずつに割り当て）。
  /// ・事故割合：北海道警察「エゾシカが関係する交通事故の発生状況（令和７年中）」の時間別 6,705件
  ///   （全道路・回避事故を含む）
  /// ・交通量割合：令和3年度道路交通センサス 時間帯別交通量表（北海道）、一般国道の24時間観測
  ///   430地点、平日・上下合計・小型＋大型の全地点合計
  /// 交通量で重みづけた平均がちょうど1になるため、日平均の倍率（rateRatio）にそのまま掛けられる。
  /// 年平均の値で、季節による日の出・日の入りのずれは反映していない（Issue #7）。
  static const List<double> policeR7HourlyFactors = [
    3.79, 3.79, 3.85, 3.85, 2.30, 2.30, // 0〜5時
    0.34, 0.34, 0.19, 0.19, 0.16, 0.16, // 6〜11時
    0.16, 0.16, 0.21, 0.21, 1.54, 1.54, // 12〜17時
    3.05, 3.05, 3.06, 3.06, 3.70, 3.70, // 18〜23時
  ];

  /// 時間帯係数。表の長さが24でなければ 1.0 で判定を続ける。
  double timeOfDayFactor(DateTime now) {
    if (hourlyFactors.length != 24) return 1.0;
    return hourlyFactors[now.hour];
  }

  /// 区分のしきい値（score がこの値以上ならそのレベル）。道内国道平均の何倍か。
  static const mediumAt = 3.0;
  static const highAt = 6.0;
  static const veryHighAt = 12.0;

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
    final month = data.monthWeights[now.month - 1];
    final wf = weatherFactor(weather);
    final tf = timeOfDayFactor(now);
    final score = (zone.rateRatio ?? 0) * month * wf * tf; // 交通量のない区域は通知しない
    return ZoneRisk(
      zone: zone,
      score: score,
      level: levelFor(score),
      monthFactor: month,
      weatherFactor: wf,
      timeFactor: tf,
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
