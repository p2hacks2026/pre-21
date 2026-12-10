import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

/// ロードキル発生地点を集計した「区域」1つ分（JIS 3次メッシュ、約1km四方）。
class RiskZone {
  const RiskZone({
    required this.id,
    required this.name,
    required this.lat,
    required this.lon,
    required this.radiusM,
    required this.kills,
    this.traffic,
    this.rateRatio,
  });

  /// 3次メッシュコード（8桁）。
  final String id;
  final String name;
  final double lat;
  final double lon;

  /// 区域の半径（m）。接近距離は区域の縁から測る。
  final double radiusM;

  /// 集計期間中のシカの件数（ヒートマップ用）。
  final int kills;

  /// 24時間交通量（台/日、令和3年度センサス）。
  final double? traffic;

  /// 1台あたりの衝突しやすさの、道内国道平均に対する倍率（通知用）。
  /// 交通量がわからない区域は null で、通知しない。
  final double? rateRatio;

  factory RiskZone.fromJson(Map<String, dynamic> j) => RiskZone(
        id: j['id'] as String,
        name: j['name'] as String,
        lat: (j['lat'] as num).toDouble(),
        lon: (j['lon'] as num).toDouble(),
        radiusM: (j['radiusM'] as num? ?? 1000).toDouble(),
        kills: (j['kills'] as num).toInt(),
        traffic: (j['traffic'] as num?)?.toDouble(),
        rateRatio: (j['rateRatio'] as num?)?.toDouble(),
      );
}

/// 3次メッシュの南西の角と大きさ（度）。
class MeshBounds {
  const MeshBounds(this.south, this.west);

  static const latSize = 1 / 120; // 30秒
  static const lonSize = 1 / 80; // 45秒

  final double south;
  final double west;

  double get north => south + latSize;
  double get east => west + lonSize;

  /// メッシュコード（8桁）から範囲を求める。形式が違えば null。
  static MeshBounds? fromCode(String code) {
    if (code.length != 8 || int.tryParse(code) == null) return null;
    int d(int start, int end) => int.parse(code.substring(start, end));
    return MeshBounds(
      d(0, 2) / 1.5 + d(4, 5) / 12 + d(6, 7) / 120,
      d(2, 4) + 100 + d(5, 6) / 8 + d(7, 8) / 80,
    );
  }
}

/// 危険度判定に使うデータ一式（assets/data/zones.json）。
class ZoneDataset {
  const ZoneDataset({
    required this.isSample,
    required this.period,
    required this.years,
    required this.monthWeights,
    required this.zones,
    this.baselineRate,
  });

  /// true のときは動作確認用の架空データ。
  final bool isSample;
  final String period;
  final double years;

  /// 道内国道の平均（件/1億台キロ）。
  final double? baselineRate;

  /// 月別の発生しやすさ（1〜12月、平均がおよそ 1.0）。
  final List<double> monthWeights;

  final List<RiskZone> zones;

  factory ZoneDataset.fromJson(Map<String, dynamic> j) {
    final months = (j['monthWeights'] as List).map((e) => (e as num).toDouble()).toList();
    if (months.length != 12) {
      throw FormatException('monthWeights は 12 個の値が必要です（${months.length} 個）');
    }
    return ZoneDataset(
      isSample: j['sample'] as bool? ?? false,
      period: j['period'] as String? ?? '',
      years: (j['years'] as num? ?? 1).toDouble(),
      baselineRate: (j['baselineRate'] as num?)?.toDouble(),
      monthWeights: months,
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
