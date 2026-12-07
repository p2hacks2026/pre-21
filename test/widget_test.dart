import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shikadoko/models/weather.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/services/approach_alerter.dart';
import 'package:shikadoko/services/risk_engine.dart';
import 'package:shikadoko/services/settings_store.dart';
import 'package:shikadoko/services/weather_service.dart';

ZoneDataset _dataset({int kills = 60}) => ZoneDataset(
      isSample: true,
      period: '2019-2024',
      years: 6,
      hourWeights: List.generate(24, (h) => h == 18 ? 2.0 : 0.5),
      monthWeights: List.generate(12, (m) => m == 10 ? 2.0 : 0.5),
      zones: [
        RiskZone(id: 'a', name: 'A', lat: 43.0, lon: 144.0, radiusM: 1000, kills: kills),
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
    test('件数・時刻・月を掛け合わせる', () {
      final e = RiskEngine(_dataset());
      final z = e.data.zones.first;
      // 60件/6年 = 10/年
      final dusk = e.evaluate(z, DateTime(2026, 11, 1, 18), null);
      expect(dusk.score, closeTo(10 * 2.0 * 2.0, 1e-9));
      expect(dusk.level, RiskLevel.veryHigh);
      final noon = e.evaluate(z, DateTime(2026, 3, 1, 12), null);
      expect(noon.score, closeTo(10 * 0.5 * 0.5, 1e-9));
      expect(noon.level, RiskLevel.medium);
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
          hourFactor: 1,
          monthFactor: 1,
          weatherFactor: 1,
          trafficFactor: 1,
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

  test('同梱データが読める', () {
    final j = jsonDecode(File('assets/data/zones.json').readAsStringSync());
    final d = ZoneDataset.fromJson(j as Map<String, dynamic>);
    expect(d.zones, isNotEmpty);
    expect(d.isSample, isFalse); // 国交省ロードキルデータから生成したもの
  });
}
