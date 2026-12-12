import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shikadoko/models/weather.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/services/risk_engine.dart';
import 'package:shikadoko/services/weather_cache.dart';
import 'package:shikadoko/services/weather_service.dart';

// 区域ごとに最寄りのアメダスの値を使うことを確かめる (#14)。

RiskZone _zone(String id, String name, double lat, double lon) => RiskZone(
      id: id,
      name: name,
      lat: lat,
      lon: lon,
      radiusM: 700,
      kills: 10,
      rateRatio: 4.0,
    );

// 函館・釧路・その間（どの観測所からも 60km より遠い）の3区域
final _hakodate = _zone('62406000', '函館の区域', 41.80, 140.75);
final _kushiro = _zone('64440000', '釧路の区域', 43.00, 144.40);
final _middle = _zone('64410000', 'どこからも遠い区域', 42.50, 142.50);

final _stations = WeatherService.parseStations({
  'hako': {'kjName': '函館', 'lat': [41, 48.0], 'lon': [140, 45.0]},
  'kushi': {'kjName': '釧路', 'lat': [43, 0.0], 'lon': [144, 24.0]},
  // 釧路の区域から約30km。視程だけを観測している
  'kvis': {'kjName': '釧路の視程地点', 'lat': [43, 16.0], 'lon': [144, 24.0]},
  // 函館の区域から約50km。視程を観測しているが 40km より遠い
  'hvis': {'kjName': '函館の遠い視程地点', 'lat': [42, 15.0], 'lon': [140, 45.0]},
});

AmedasObservations _obs(Map<String, dynamic> map) =>
    AmedasObservations.fromMap(_stations, map, DateTime(2026, 12, 12, 12));

void main() {
  test('釧路で雪が降っても、函館の区域の気象係数は変わらない', () {
    final zw = ZoneWeather(
      _obs({
        'hako': {'temp': [3.0, 0], 'precipitation1h': [0.0, 0]},
        'kushi': {'temp': [-3.0, 0], 'precipitation1h': [1.5, 0]},
      }),
      StationIndex(_stations),
    );
    final engine = RiskEngine(ZoneDataset(
      isSample: true,
      period: '2019-2024',
      years: 6,
      baselineRate: 19.8,
      monthWeights: List.filled(12, 1.0),
      zones: [_hakodate, _kushiro, _middle],
    ));
    final risks = {
      for (final r in engine.evaluateAll(DateTime(2026, 12, 12), zw.forZone)) r.zone.id: r,
    };

    expect(risks[_kushiro.id]!.weather!.stationName, '釧路');
    expect(risks[_kushiro.id]!.weather!.condition, WeatherCondition.snow);
    expect(risks[_kushiro.id]!.weatherFactor, RiskEngine.snowFactor);

    expect(risks[_hakodate.id]!.weather!.stationName, '函館');
    expect(risks[_hakodate.id]!.weatherFactor, 1.0);

    // 60km 以内に観測所が無い区域は気象なし（係数 1.0）
    expect(risks[_middle.id]!.weather, isNull);
    expect(risks[_middle.id]!.weatherFactor, 1.0);
  });

  test('視程は、視程を観測している地点のうち 40km 以内で最寄りのものから取る', () {
    final zw = ZoneWeather(
      _obs({
        'hako': {'temp': [5.0, 0], 'precipitation1h': [0.0, 0]},
        'kushi': {'temp': [5.0, 0], 'precipitation1h': [0.0, 0]},
        'kvis': {'visibility': [600.0, 0]},
        'hvis': {'visibility': [300.0, 0]},
      }),
      StationIndex(_stations),
    );
    final k = zw.forZone(_kushiro)!;
    expect(k.stationName, '釧路'); // 基準は降水を観測している最寄りの地点
    expect(k.visibilityM, 600.0);
    expect(k.condition, WeatherCondition.fog);

    final h = zw.forZone(_hakodate)!;
    expect(h.visibilityM, isNull); // 50km 先の視程は使わない
    expect(h.condition, WeatherCondition.clear);
  });

  test('最寄りの地点の値が欠けている・品質が正常でなければ、次に近い地点で補う', () {
    final stations = WeatherService.parseStations({
      'a': {'kjName': 'A', 'lat': [43, 0.0], 'lon': [144, 0.0]},
      'b': {'kjName': 'B', 'lat': [43, 6.0], 'lon': [144, 0.0]},
    });
    final obs = AmedasObservations.fromMap(
      stations,
      {
        'a': {'temp': [-2.0, 0], 'precipitation1h': [9.9, 1]}, // 品質フラグが正常でない
        'b': {'temp': [-1.0, 0], 'precipitation1h': [0.5, 0]},
      },
      DateTime(2026, 12, 12, 12),
    );
    final w = ZoneWeather(obs, StationIndex(stations)).at(43.0, 144.0)!;
    expect(w.stationName, 'B');
    expect(w.precip1hMm, 0.5);
    expect(w.tempC, -2.0); // 気温は最寄りの A の値
    expect(w.condition, WeatherCondition.snow);
  });

  test('区域が使う観測所だけを保存し、保存したものを読み戻せる', () async {
    SharedPreferences.setMockInitialValues({});
    final obs = _obs({
      'hako': {'temp': [3.0, 0], 'precipitation1h': [0.0, 0]},
      'kushi': {'temp': [-3.0, 0], 'precipitation1h': [1.5, 0]},
    });
    final index = StationIndex(_stations);
    final used = index.usedBy([_kushiro]);
    expect(used, {'kushi', 'kvis'});

    final cache = WeatherCache();
    final fetchedAt = DateTime(2026, 12, 12, 12, 5);
    await cache.save(obs.only(used), fetchedAt);

    final back = (await cache.loadObservations())!;
    expect(back.fetchedAt, fetchedAt);
    expect(back.observations.observedAt, obs.observedAt);
    expect(back.observations.value('kushi', AmedasElement.precipitation1h), 1.5);
    expect(back.observations.value('hako', AmedasElement.temp), isNull);

    final stations = (await cache.loadStations(now: fetchedAt))!;
    expect(stations.map((s) => s.id).toSet(), {'kushi', 'kvis'});
    // 観測所一覧は30日を過ぎたら使わない
    expect(await cache.loadStations(now: fetchedAt.add(const Duration(days: 31))), isNull);
  });
}
