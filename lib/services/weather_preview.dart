import 'package:flutter/foundation.dart';

import '../models/weather.dart';

/// 開発・実機確認用：ホームの天気カードを、実際の天気によらず決まった天気で表示する（#41）。
///
/// デバッグ／プロファイルビルドでは常に使える。リリースビルドでも
/// `--dart-define=WEATHER_PREVIEW=true` を付けてビルドすれば使える。
/// 表示だけを切り替え、危険度の判定には使わない。
const weatherPreviewEnabled = !kReleaseMode || bool.fromEnvironment('WEATHER_PREVIEW');

enum WeatherPreset {
  sunny('晴れ'),
  clearNight('夜（晴れ）'),
  cloudy('曇り'),
  rain('雨'),
  snow('雪'),
  fog('霧'),
  waiting('未取得');

  const WeatherPreset(this.label);
  final String label;

  /// 夜として描くか。
  bool get night => this == clearNight;

  /// この天気になる見本の観測値。未取得は null。
  WeatherSnapshot? snapshot(DateTime now) {
    final noon = DateTime(now.year, now.month, now.day, 12);
    WeatherSnapshot s({
      DateTime? at,
      required double temp,
      required double precip,
      required double vis,
      double? sun,
    }) =>
        WeatherSnapshot(
          observedAt: at ?? noon,
          stationName: 'プレビュー',
          stationDistanceKm: 0,
          tempC: temp,
          precip1hMm: precip,
          visibilityM: vis,
          sunshine1hH: sun,
        );
    return switch (this) {
      sunny => s(temp: 18, precip: 0, vis: 20000, sun: 1.0),
      clearNight => s(at: DateTime(now.year, now.month, now.day, 21), temp: 8, precip: 0, vis: 20000, sun: 0),
      cloudy => s(temp: 12, precip: 0, vis: 15000, sun: 0),
      rain => s(temp: 9, precip: 3.5, vis: 6000, sun: 0),
      snow => s(temp: -3, precip: 1.5, vis: 2500, sun: 0),
      fog => s(temp: 6, precip: 0, vis: 400, sun: 0),
      waiting => null,
    };
  }

  /// 長押しで次の天気へ（未取得の次は実際の天気＝null に戻る）。
  static WeatherPreset? next(WeatherPreset? current) {
    if (current == null) return values.first;
    final i = current.index + 1;
    return i < values.length ? values[i] : null;
  }
}

/// ホームの「今日の注意度」の3段階。今月の事故の起きやすさ（月係数）で決める。
enum CautionLevel {
  low('低', 1, 0.7),
  medium('中', 2, 1.2),
  high('高', 3, 1.8);

  const CautionLevel(this.label, this.bars, this.sampleWeight);
  final String label;

  /// カードに点ける棒の本数。
  final int bars;

  /// プレビューで説明文に使う見本の月係数。
  final double sampleWeight;

  static CautionLevel of(double monthWeight) => switch (monthWeight) {
        >= 1.5 => high,
        >= 1.0 => medium,
        _ => low,
      };

  /// 長押しで次の段階へ（低 → 中 → 高 → 実際の判定＝null）。
  static CautionLevel? next(CautionLevel? current) {
    if (current == null) return values.first;
    final i = current.index + 1;
    return i < values.length ? values[i] : null;
  }
}
