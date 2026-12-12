import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/weather.dart';
import 'risk_engine.dart' show distanceMeters;

/// 気象庁アメダスから現在地付近の最新の気象を取る (F4)。
///
/// 使うのは気象庁ホームページが配信している JSON：
/// - 観測所一覧 /bosai/amedas/const/amedastable.json
/// - 最新の観測時刻 /bosai/amedas/data/latest_time.txt
/// - 全観測所の最新値 /bosai/amedas/data/map/{yyyyMMddHHmmss}.json
class WeatherService {
  WeatherService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const _base = 'https://www.jma.go.jp/bosai/amedas';
  static const _timeout = Duration(seconds: 10);

  /// 観測所をこの距離（km）より遠くからは選ばない。
  static const maxStationKm = 60.0;
  static const maxVisibilityStationKm = 40.0;

  List<AmedasStation>? _stations;

  Future<WeatherSnapshot> fetch(double lat, double lon) async {
    final stations = _stations ??= await _loadStations();
    final latest = (await _get('$_base/data/latest_time.txt')).trim();
    final observedAt = DateTime.parse(latest).toLocal();
    final stamp = latest.substring(0, 19).replaceAll(RegExp(r'[-T:]'), '');
    final map = jsonDecode(await _get('$_base/data/map/$stamp.json')) as Map<String, dynamic>;
    return pickNearest(stations, map, lat, lon, observedAt);
  }

  Future<String> _get(String url) async {
    final res = await _client.get(Uri.parse(url)).timeout(_timeout);
    if (res.statusCode != 200) {
      throw WeatherUnavailable('HTTP ${res.statusCode}: $url');
    }
    return utf8.decode(res.bodyBytes);
  }

  Future<List<AmedasStation>> _loadStations() async {
    final table = jsonDecode(await _get('$_base/const/amedastable.json')) as Map<String, dynamic>;
    return parseStations(table);
  }

  static List<AmedasStation> parseStations(Map<String, dynamic> table) {
    double deg(List v) => (v[0] as num).toDouble() + (v[1] as num).toDouble() / 60;
    return [
      for (final e in table.entries)
        AmedasStation(
          e.key,
          (e.value as Map)['kjName'] as String? ?? e.key,
          deg((e.value as Map)['lat'] as List),
          deg((e.value as Map)['lon'] as List),
        ),
    ];
  }

  /// 降水量を観測している最寄りの観測所を基準にし、
  /// その観測所に無い要素（気温・視程・日照）は近くの別の観測所から補う。
  static WeatherSnapshot pickNearest(
    List<AmedasStation> stations,
    Map<String, dynamic> map,
    double lat,
    double lon,
    DateTime observedAt,
  ) {
    final sorted = [
      for (final s in stations) (s, distanceMeters(lat, lon, s.lat, s.lon) / 1000),
    ]..sort((a, b) => a.$2.compareTo(b.$2));

    double? value(String id, String elem) {
      final obs = map[id];
      if (obs is! Map) return null;
      final v = obs[elem];
      if (v is! List || v.length < 2 || v[0] == null) return null;
      if (v[1] != 0) return null; // 品質フラグが正常(0)の値だけ使う
      return (v[0] as num).toDouble();
    }

    (AmedasStation, double, double)? nearestWith(String elem, double maxKm) {
      for (final (s, km) in sorted) {
        if (km > maxKm) return null;
        final v = value(s.id, elem);
        if (v != null) return (s, km, v);
      }
      return null;
    }

    final precip = nearestWith('precipitation1h', maxStationKm);
    final temp = nearestWith('temp', maxStationKm);
    final vis = nearestWith('visibility', maxVisibilityStationKm);
    final sun = nearestWith('sun1h', maxStationKm);
    final base = precip ?? temp;
    if (base == null) {
      throw const WeatherUnavailable('近くに観測値のあるアメダス観測所がありません');
    }
    return WeatherSnapshot(
      observedAt: observedAt,
      stationName: base.$1.name,
      stationDistanceKm: base.$2,
      tempC: temp?.$3,
      precip1hMm: precip?.$3,
      visibilityM: vis?.$3,
      sunshine1hH: sun?.$3,
    );
  }
}

class AmedasStation {
  const AmedasStation(this.id, this.name, this.lat, this.lon);
  final String id;
  final String name;
  final double lat;
  final double lon;
}

class WeatherUnavailable implements Exception {
  const WeatherUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}
