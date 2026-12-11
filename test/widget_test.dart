import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shikadoko/models/weather.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/screens/heatmap_layer.dart';
import 'package:shikadoko/services/approach_alerter.dart';
import 'package:shikadoko/services/risk_engine.dart';
import 'package:shikadoko/services/settings_store.dart';
import 'package:shikadoko/services/weather_service.dart';

ZoneDataset _dataset({double? rateRatio = 4.0}) => ZoneDataset(
      isSample: true,
      period: '2019-2024',
      years: 6,
      baselineRate: 19.8,
      monthWeights: List.generate(12, (m) => m == 9 ? 2.0 : 0.5),
      zones: [
        RiskZone(
            id: '64441234',
            name: 'A',
            lat: 43.0,
            lon: 144.0,
            radiusM: 700,
            kills: 10,
            rateRatio: rateRatio),
      ],
    );

WeatherSnapshot _weather({double? temp, double? precip, double? vis}) => WeatherSnapshot(
      observedAt: DateTime(2026, 11, 1, 18),
      stationName: 'テスト',
      stationDistanceKm: 1,
      tempC: temp,
      precip1hMm: precip,
      visibilityM: vis,
    );

void main() {
  group('RiskEngine', () {
    test('平均に対する倍率に月・気象を掛け、時刻は使わない', () {
      final e = RiskEngine(_dataset());
      final z = e.data.zones.first;
      final oct = e.evaluate(z, DateTime(2026, 10, 1, 18), null);
      expect(oct.score, closeTo(4.0 * 2.0, 1e-9));
      expect(oct.level, RiskLevel.high);
      final octNoon = e.evaluate(z, DateTime(2026, 10, 1, 12), null);
      expect(octNoon.score, oct.score);
      final snowyOct = e.evaluate(z, DateTime(2026, 10, 1), _weather(temp: -2, precip: 1));
      expect(snowyOct.score, closeTo(4.0 * 2.0 * 1.3, 1e-9));
      final mar = e.evaluate(z, DateTime(2026, 3, 1), null);
      expect(mar.score, closeTo(4.0 * 0.5, 1e-9));
      expect(mar.level, RiskLevel.low);
    });

    test('時間帯係数は枠だけあり、既定では 1.0', () {
      final e = RiskEngine(_dataset());
      final z = e.data.zones.first;
      expect(e.evaluate(z, DateTime(2026, 10, 1, 3), null).timeFactor, 1.0);
      final night = [for (var h = 0; h < 24; h++) (h >= 19 || h < 7) ? 1.5 : 1.0];
      final e2 = RiskEngine(_dataset(), hourlyFactors: night);
      expect(e2.evaluate(z, DateTime(2026, 10, 1, 22), null).score, closeTo(4.0 * 2.0 * 1.5, 1e-9));
      expect(e2.evaluate(z, DateTime(2026, 10, 1, 12), null).score, closeTo(4.0 * 2.0, 1e-9));
      expect(RiskEngine.policeR7HourlyFactors.length, 24);
      final e3 = RiskEngine(_dataset(), hourlyFactors: RiskEngine.policeR7HourlyFactors);
      expect(e3.evaluate(z, DateTime(2026, 10, 1, 19), null).timeFactor, 3.05);
      expect(e3.evaluate(z, DateTime(2026, 10, 1, 10), null).timeFactor, 0.16);
      final bad = RiskEngine(_dataset(), hourlyFactors: const [2.0]);
      expect(bad.evaluate(z, DateTime(2026, 10, 1, 22), null).timeFactor, 1.0);
    });

    test('交通量のない区域は通知の対象にしない', () {
      final e = RiskEngine(_dataset(rateRatio: null));
      final r = e.evaluate(e.data.zones.first, DateTime(2026, 10, 1), null);
      expect(r.level, RiskLevel.low);
    });

    test('しきい値は平均の3倍・6倍・12倍', () {
      expect(RiskEngine.levelFor(2.99), RiskLevel.low);
      expect(RiskEngine.levelFor(3), RiskLevel.medium);
      expect(RiskEngine.levelFor(6), RiskLevel.high);
      expect(RiskEngine.levelFor(12), RiskLevel.veryHigh);
    });

    test('気象が取れなくても判定できる (N5)', () {
      expect(RiskEngine.weatherFactor(null), 1.0);
      expect(RiskEngine.weatherFactor(_weather()), 1.0);
    });

    test('雪・雨・視界不良で危険度が上がる', () {
      expect(_weather(temp: -2, precip: 1).condition, WeatherCondition.snow);
      expect(_weather(temp: 10, precip: 1).condition, WeatherCondition.rain);
      expect(_weather(precip: 0, vis: 500).condition, WeatherCondition.fog);
      expect(_weather(temp: 5, precip: 0).condition, WeatherCondition.clear);
      expect(RiskEngine.weatherFactor(_weather(temp: -2, precip: 1)), greaterThan(1));
    });
  });

  group('ApproachAlerter', () {
    ZoneApproach at(double m, {RiskLevel level = RiskLevel.high}) {
      final zone = _dataset().zones.first;
      return ZoneApproach(
        risk: ZoneRisk(
          zone: zone,
          score: 0,
          level: level,
          monthFactor: 1,
          weatherFactor: 1,
        ),
        distanceToEdgeM: m,
      );
    }

    test('通知距離に入ったら1回だけ通知し、離れたら再び通知できる', () {
      final a = ApproachAlerter();
      expect(a.update([at(6000)], 5000), isEmpty);
      expect(a.update([at(4900)], 5000), hasLength(1));
      expect(a.update([at(3000)], 5000), isEmpty); // 近づき続けても鳴らさない
      expect(a.update([at(5500)], 5000), isEmpty); // 少し離れた程度では再通知しない
      expect(a.update([at(6400)], 5000), isEmpty); // 5000*1.2+300=6300 を超えて再武装
      expect(a.update([at(4000)], 5000), hasLength(1));
    });

    test('危険度が低い区域は通知しない', () {
      final a = ApproachAlerter();
      expect(a.update([at(100, level: RiskLevel.medium)], 5000), isEmpty);
    });
  });

  test('距離計算', () {
    // 緯度1度 ≒ 111km
    expect(distanceMeters(43, 144, 44, 144), closeTo(111195, 200));
  });

  test('通知距離の入力', () {
    expect(SettingsStore.parseKm('3.5'), 3.5);
    expect(SettingsStore.parseKm('2,5'), 2.5);
    expect(SettingsStore.parseKm('0'), isNull);
    expect(SettingsStore.parseKm('abc'), isNull);
    expect(SettingsStore.parseKm('100'), isNull);
    expect(formatKm(5), '5km');
    expect(formatKm(2.5), '2.5km');
  });

  test('アメダス：最寄りの観測所を選び、欠けた要素は近くの別観測所で補う', () {
    final stations = WeatherService.parseStations({
      'near': {'kjName': '近い', 'lat': [43, 0.0], 'lon': [144, 0.0]},
      'vis': {'kjName': '視程あり', 'lat': [43, 6.0], 'lon': [144, 0.0]},
      'far': {'kjName': '遠い', 'lat': [45, 0.0], 'lon': [144, 0.0]},
    });
    final map = {
      'near': {'temp': [-1.0, 0], 'precipitation1h': [0.5, 0]},
      'vis': {'visibility': [800.0, 0], 'precipitation1h': [0.0, 0]},
      'far': {'visibility': [20000.0, 0]},
    };
    final w = WeatherService.pickNearest(stations, map, 43.0, 144.0, DateTime(2026));
    expect(w.stationName, '近い');
    expect(w.tempC, -1.0);
    expect(w.precip1hMm, 0.5);
    expect(w.visibilityM, 800.0);
    expect(w.condition, WeatherCondition.fog);
  });

  test('3次メッシュコードから範囲を求める', () {
    // 札幌駅付近（43.0687, 141.3508）は 64414288
    final b = MeshBounds.fromCode('64414288')!;
    expect(b.south, closeTo(43.0667, 1e-3));
    expect(b.west, closeTo(141.35, 1e-9));
    expect(43.0687, inInclusiveRange(b.south, b.north));
    expect(141.3508, inInclusiveRange(b.west, b.east));
    expect(MeshBounds.fromCode('r44-kushiro'), isNull);
  });

  test('同梱データが読め、各区域のメッシュに中心点が入る', () {
    final j = jsonDecode(File('assets/data/zones.json').readAsStringSync());
    final d = ZoneDataset.fromJson(j as Map<String, dynamic>);
    expect(d.zones, isNotEmpty);
    expect(d.isSample, isFalse); // 国交省ロードキルデータから生成したもの
    expect(d.baselineRate, isNotNull);
    for (final z in d.zones) {
      final b = MeshBounds.fromCode(z.id)!;
      const eps = 1e-5; // 座標は小数5桁に丸めてある
      expect(z.lat, inInclusiveRange(b.south - eps, b.north + eps), reason: z.id);
      expect(z.lon, inInclusiveRange(b.west - eps, b.east + eps), reason: z.id);
    }
  });

  for (final mode in HeatmapMode.values) {
    testWidgets('ヒートマップ（${mode.name}）を描ける', (tester) async {
      final j = jsonDecode(File('assets/data/zones.json').readAsStringSync());
      final d = ZoneDataset.fromJson(j as Map<String, dynamic>);
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterMap(
          options: const MapOptions(initialCenter: LatLng(43.4, 143.0), initialZoom: 6.3),
          children: [
            HeatmapLayer(
              points: [
                for (final z in d.zones)
                  HeatPoint(LatLng(z.lat, z.lon),
                      mode == HeatmapMode.density ? z.kills.toDouble() : (z.kills % 3).toDouble()),
              ],
              mode: mode,
              colors: const [Color(0xFFF9A825), Color(0xFFEF6C00), Color(0xFFC62828)],
              minRadiusM: 700,
            ),
          ],
        ),
      ));
      await tester.pump();
      expect(find.byType(HeatmapLayer), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
