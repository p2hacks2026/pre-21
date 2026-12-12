/// アメダスから取った、現在地付近の気象。
class WeatherSnapshot {
  const WeatherSnapshot({
    required this.observedAt,
    required this.stationName,
    required this.stationDistanceKm,
    this.tempC,
    this.precip1hMm,
    this.visibilityM,
    this.sunshine1hH,
  });

  final DateTime observedAt;
  final String stationName;
  final double stationDistanceKm;
  final double? tempC;
  final double? precip1hMm;

  /// 視程（m）。視程を観測している地点は少ないので null のことが多い。
  final double? visibilityM;

  /// 前1時間の日照時間（時間、0〜1）。晴れと曇りの見分けに使う。夜は常に 0。
  final double? sunshine1hH;

  /// 日照時間で晴れ・曇りを見分ける時間帯（観測時刻の時）。北海道の冬でも
  /// 日が十分に高い時間だけにして、朝夕の低い日差しを「曇り」と取り違えないようにする。
  static const daylightHours = (start: 9, end: 15);

  /// 前1時間の日照がこれ以上なら晴れ、未満なら曇り。
  static const sunnyThresholdH = 0.2;

  bool get _sunshineUsable {
    final h = observedAt.hour;
    return sunshine1hH != null && h >= daylightHours.start && h <= daylightHours.end;
  }

  WeatherCondition get condition {
    final p = precip1hMm;
    final v = visibilityM;
    if (v != null && v < 1000) return WeatherCondition.fog;
    if (p != null && p > 0) {
      final t = tempC;
      return (t != null && t <= 1.0) ? WeatherCondition.snow : WeatherCondition.rain;
    }
    if (p == null && v == null) return WeatherCondition.unknown;
    if (_sunshineUsable && sunshine1hH! < sunnyThresholdH) return WeatherCondition.cloudy;
    return WeatherCondition.clear;
  }

  /// 画面に出す天気の名前。日照で晴れと確かめられないとき（夜・日照の観測なし）は
  /// 「晴れ」と言い切らずに「降水なし」とする。
  String get conditionLabel {
    final c = condition;
    if (c == WeatherCondition.clear && !_sunshineUsable) return '降水なし';
    return c.label;
  }
}

enum WeatherCondition {
  clear('晴れ'),
  cloudy('曇り'),
  rain('雨'),
  snow('雪'),
  fog('視界不良'),
  unknown('不明');

  const WeatherCondition(this.label);
  final String label;
}
