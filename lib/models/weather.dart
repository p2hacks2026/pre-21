/// アメダスから取った、現在地付近の気象。
class WeatherSnapshot {
  const WeatherSnapshot({
    required this.observedAt,
    required this.stationName,
    required this.stationDistanceKm,
    this.tempC,
    this.precip1hMm,
    this.visibilityM,
  });

  final DateTime observedAt;
  final String stationName;
  final double stationDistanceKm;
  final double? tempC;
  final double? precip1hMm;

  /// 視程（m）。視程を観測している地点は少ないので null のことが多い。
  final double? visibilityM;

  WeatherCondition get condition {
    final p = precip1hMm;
    final v = visibilityM;
    if (v != null && v < 1000) return WeatherCondition.fog;
    if (p != null && p > 0) {
      final t = tempC;
      return (t != null && t <= 1.0) ? WeatherCondition.snow : WeatherCondition.rain;
    }
    if (p == null && v == null) return WeatherCondition.unknown;
    return WeatherCondition.clear;
  }
}

enum WeatherCondition {
  clear('降水なし'),
  rain('雨'),
  snow('雪'),
  fog('視界不良'),
  unknown('不明');

  const WeatherCondition(this.label);
  final String label;
}
