import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

/// ロードキル発生地点を集計した「区域」1つ分。
class RiskZone {
  const RiskZone({
    required this.id,
    required this.name,
    required this.lat,
    required this.lon,
    required this.radiusM,
    required this.kills,
    this.traffic,
  });

  final String id;
  final String name;
  final double lat;
  final double lon;

  /// 区域の半径（m）。接近距離は区域の縁から測る。
  final double radiusM;

  /// 集計期間中のロードキル件数。
  final int kills;

  /// 交通量（台/日）。国交省データ請求中のため、今は null。
  final double? traffic;

  factory RiskZone.fromJson(Map<String, dynamic> j) => RiskZone(
        id: j['id'] as String,
        name: j['name'] as String,
        lat: (j['lat'] as num).toDouble(),
        lon: (j['lon'] as num).toDouble(),
        radiusM: (j['radiusM'] as num? ?? 1000).toDouble(),
        kills: (j['kills'] as num).toInt(),
        traffic: (j['traffic'] as num?)?.toDouble(),
      );
}

/// 危険度判定に使うデータ一式（assets/data/zones.json）。
class ZoneDataset {
  const ZoneDataset({
    required this.isSample,
    required this.period,
    required this.years,
    required this.hourWeights,
    required this.monthWeights,
    required this.zones,
  });

  /// true のときは動作確認用の架空データ。
  final bool isSample;
  final String period;
  final double years;

  /// 時刻別の発生しやすさ（0〜23時、平均がおよそ 1.0）。
  final List<double> hourWeights;

  /// 月別の発生しやすさ（1〜12月、平均がおよそ 1.0）。
  final List<double> monthWeights;

  final List<RiskZone> zones;

  factory ZoneDataset.fromJson(Map<String, dynamic> j) {
    List<double> nums(String key, int len) {
      final list = (j[key] as List).map((e) => (e as num).toDouble()).toList();
      if (list.length != len) {
        throw FormatException('$key は $len 個の値が必要です（${list.length} 個）');
      }
      return list;
    }

    return ZoneDataset(
      isSample: j['sample'] as bool? ?? false,
      period: j['period'] as String? ?? '',
      years: (j['years'] as num? ?? 1).toDouble(),
      hourWeights: nums('hourWeights', 24),
      monthWeights: nums('monthWeights', 12),
      zones: (j['zones'] as List)
          .map((e) => RiskZone.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  static Future<ZoneDataset> loadAsset() async {
    final text = await rootBundle.loadString('assets/data/zones.json');
    return ZoneDataset.fromJson(jsonDecode(text) as Map<String, dynamic>);
  }
}
