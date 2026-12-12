import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../models/weather.dart';
import '../models/zone_data.dart';
import 'risk_engine.dart' show distanceMeters;

/// 気象庁アメダスから全観測所の最新の気象を取る (F4, #14)。
///
/// 使うのは気象庁ホームページが配信している JSON：
/// - 観測所一覧 /bosai/amedas/const/amedastable.json（一度取ったら使い回す）
/// - 最新の観測時刻 /bosai/amedas/data/latest_time.txt
/// - 全観測所の最新値 /bosai/amedas/data/map/{yyyyMMddHHmmss}.json
///
/// 最新値の JSON には全観測所の値が入っているので、区域ごとに別の観測所の値を
/// 使っても取得の回数は増えない。どの観測所を使うかは [StationIndex] と
/// [ZoneWeather] が決める。
class WeatherService {
  WeatherService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const _base = 'https://www.jma.go.jp/bosai/amedas';
  static const _timeout = Duration(seconds: 10);

  /// 観測所一覧。前回の保存分を入れておけば、一覧の取得を省ける。
  List<AmedasStation>? stations;

  Future<AmedasObservations> fetch() async {
    final list = stations ??= await _loadStations();
    final latest = (await _get('$_base/data/latest_time.txt')).trim();
    final observedAt = DateTime.parse(latest).toLocal();
    final stamp = latest.substring(0, 19).replaceAll(RegExp(r'[-T:]'), '');
    final map = jsonDecode(await _get('$_base/data/map/$stamp.json')) as Map<String, dynamic>;
    return AmedasObservations.fromMap(list, map, observedAt);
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
}

/// アメダスの観測要素（JSON のキー）。
enum AmedasElement {
  precipitation1h,
  temp,
  visibility,
  sun1h,
}

class AmedasStation {
  const AmedasStation(this.id, this.name, this.lat, this.lon);
  final String id;
  final String name;
  final double lat;
  final double lon;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'lat': lat, 'lon': lon};

  factory AmedasStation.fromJson(Map<String, dynamic> j) => AmedasStation(
        j['id'] as String,
        j['name'] as String,
        (j['lat'] as num).toDouble(),
        (j['lon'] as num).toDouble(),
      );
}

/// ある時刻の、全観測所の観測値。品質フラグが正常(0)の値だけを持つ。
class AmedasObservations {
  AmedasObservations({
    required this.observedAt,
    required this.stations,
    required this.values,
  });

  final DateTime observedAt;
  final List<AmedasStation> stations;

  /// 観測所 ID → 要素 → 値。値の無い要素は入れない。
  final Map<String, Map<AmedasElement, double>> values;

  factory AmedasObservations.fromMap(
    List<AmedasStation> stations,
    Map<String, dynamic> map,
    DateTime observedAt,
  ) {
    final values = <String, Map<AmedasElement, double>>{};
    for (final s in stations) {
      final obs = map[s.id];
      if (obs is! Map) continue;
      final row = <AmedasElement, double>{};
      for (final e in AmedasElement.values) {
        final v = obs[e.name];
        if (v is! List || v.length < 2 || v[0] == null) continue;
        if (v[1] != 0) continue; // 品質フラグが正常(0)の値だけ使う
        row[e] = (v[0] as num).toDouble();
      }
      if (row.isNotEmpty) values[s.id] = row;
    }
    return AmedasObservations(observedAt: observedAt, stations: stations, values: values);
  }

  double? value(String stationId, AmedasElement e) => values[stationId]?[e];

  /// 指定した観測所だけに絞る（端末に保存する量を減らすため）。
  AmedasObservations only(Set<String> ids) => AmedasObservations(
        observedAt: observedAt,
        stations: [for (final s in stations) if (ids.contains(s.id)) s],
        values: {for (final e in values.entries) if (ids.contains(e.key)) e.key: e.value},
      );

  Map<String, dynamic> toJson() => {
        'observedAt': observedAt.toIso8601String(),
        'stations': [for (final s in stations) s.toJson()],
        'values': {
          for (final e in values.entries) e.key: {for (final v in e.value.entries) v.key.name: v.value},
        },
      };

  factory AmedasObservations.fromJson(Map<String, dynamic> j) {
    final byName = {for (final e in AmedasElement.values) e.name: e};
    return AmedasObservations(
      observedAt: DateTime.parse(j['observedAt'] as String),
      stations: [
        for (final s in j['stations'] as List) AmedasStation.fromJson(s as Map<String, dynamic>),
      ],
      values: {
        for (final e in (j['values'] as Map<String, dynamic>).entries)
          e.key: {
            for (final v in (e.value as Map<String, dynamic>).entries)
              if (byName[v.key] != null) byName[v.key]!: (v.value as num).toDouble(),
          },
      },
    );
  }
}

/// 観測所までの距離つきの候補。
typedef StationCandidate = (AmedasStation station, double km);

/// 地点ごとに、近くの観測所を近い順に並べたものを覚えておく。
///
/// 区域は動かないので、区域ごとの候補は観測所一覧が変わらない限り一度だけ求める。
class StationIndex {
  StationIndex(this.stations);

  final List<AmedasStation> stations;

  /// 観測所をこの距離（km）より遠くからは選ばない。
  static const maxStationKm = 60.0;

  /// 視程を観測している地点は少ない（北海道で約22地点）ので、別に上限を決める。
  static const maxVisibilityStationKm = 40.0;

  final _byZone = <String, List<StationCandidate>>{};

  /// (lat, lon) から [maxStationKm] 以内の観測所（近い順）。
  List<StationCandidate> near(double lat, double lon) {
    const kmPerDeg = 111.0;
    final dLatMax = maxStationKm / kmPerDeg;
    final dLonMax = maxStationKm / (kmPerDeg * math.cos(lat * math.pi / 180));
    final list = <StationCandidate>[];
    for (final s in stations) {
      if ((s.lat - lat).abs() > dLatMax || (s.lon - lon).abs() > dLonMax) continue;
      final km = distanceMeters(lat, lon, s.lat, s.lon) / 1000;
      if (km <= maxStationKm) list.add((s, km));
    }
    list.sort((a, b) => a.$2.compareTo(b.$2));
    return list;
  }

  List<StationCandidate> forZone(RiskZone z) => _byZone.putIfAbsent(z.id, () => near(z.lat, z.lon));

  /// 区域のどれかが使いうる観測所の ID（端末に保存する範囲）。
  Set<String> usedBy(Iterable<RiskZone> zones) => {
        for (final z in zones)
          for (final (s, _) in forZone(z)) s.id,
      };
}

/// 近い順の候補から、その地点の気象を組み立てる。
///
/// 降水量を観測している最寄りの観測所を基準にし、その観測所に無い要素
/// （気温・視程・日照）や、欠けている・品質が正常でない値は、次に近い観測所から補う。
/// 視程は視程を観測している地点のうち最寄りのものから取る。
/// 近くに値のある観測所が無ければ null（気象なし＝係数 1.0 で判定する）。
WeatherSnapshot? snapshotFrom(AmedasObservations obs, List<StationCandidate> candidates) {
  (AmedasStation, double, double)? nearestWith(AmedasElement e, double maxKm) {
    for (final (s, km) in candidates) {
      if (km > maxKm) return null;
      final v = obs.value(s.id, e);
      if (v != null) return (s, km, v);
    }
    return null;
  }

  final precip = nearestWith(AmedasElement.precipitation1h, StationIndex.maxStationKm);
  final temp = nearestWith(AmedasElement.temp, StationIndex.maxStationKm);
  final vis = nearestWith(AmedasElement.visibility, StationIndex.maxVisibilityStationKm);
  final sun = nearestWith(AmedasElement.sun1h, StationIndex.maxStationKm);
  final base = precip ?? temp;
  if (base == null) return null;
  return WeatherSnapshot(
    observedAt: obs.observedAt,
    stationName: base.$1.name,
    stationDistanceKm: base.$2,
    tempC: temp?.$3,
    precip1hMm: precip?.$3,
    visibilityM: vis?.$3,
    sunshine1hH: sun?.$3,
  );
}

/// 区域ごとの気象。区域ごとに最寄りの観測所の値を使う (#14)。
///
/// 以前は現在地の最寄り1地点の値を全区域に当てはめていたため、
/// 釧路で雪が降ると函館の区域の危険度まで変わっていた。
class ZoneWeather {
  ZoneWeather(this.observations, this.index);

  final AmedasObservations observations;
  final StationIndex index;
  final _cache = <String, WeatherSnapshot?>{};

  DateTime get observedAt => observations.observedAt;

  WeatherSnapshot? forZone(RiskZone z) =>
      _cache.putIfAbsent(z.id, () => snapshotFrom(observations, index.forZone(z)));

  /// 任意の地点（現在地など）の気象。
  WeatherSnapshot? at(double lat, double lon) => snapshotFrom(observations, index.near(lat, lon));
}

class WeatherUnavailable implements Exception {
  const WeatherUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}
