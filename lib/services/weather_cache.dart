import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'weather_service.dart';

/// 最後に取ったアメダスの値と観測所一覧を端末に残す (#14)。
///
/// アプリを開き直したときに取り直さずに済ませ、気象庁への取得の回数を減らすため。
/// 保存するのは区域が使いうる観測所（北海道とその周り）の分だけ。
class WeatherCache {
  WeatherCache([Future<SharedPreferences> Function()? prefs])
      : _prefs = prefs ?? SharedPreferences.getInstance;

  final Future<SharedPreferences> Function() _prefs;

  static const _obsKey = 'amedasObservations';
  static const _fetchedKey = 'amedasFetchedAt';
  static const _stationsKey = 'amedasStations';
  static const _stationsAtKey = 'amedasStationsSavedAt';

  /// 観測所一覧はめったに変わらないが、この期間を過ぎたら取り直す。
  static const stationsMaxAge = Duration(days: 30);

  /// 前回の観測値と、それを取った時刻。無い・壊れていれば null。
  Future<({AmedasObservations observations, DateTime fetchedAt})?> loadObservations() async {
    try {
      final p = await _prefs();
      final raw = p.getString(_obsKey);
      final at = p.getString(_fetchedKey);
      if (raw == null || at == null) return null;
      return (
        observations: AmedasObservations.fromJson(jsonDecode(raw) as Map<String, dynamic>),
        fetchedAt: DateTime.parse(at),
      );
    } catch (_) {
      return null;
    }
  }

  /// 保存してある観測所一覧。古すぎる・無ければ null。
  Future<List<AmedasStation>?> loadStations({DateTime? now}) async {
    try {
      final p = await _prefs();
      final raw = p.getString(_stationsKey);
      final at = p.getString(_stationsAtKey);
      if (raw == null || at == null) return null;
      if ((now ?? DateTime.now()).difference(DateTime.parse(at)) > stationsMaxAge) return null;
      return [
        for (final s in jsonDecode(raw) as List) AmedasStation.fromJson(s as Map<String, dynamic>),
      ];
    } catch (_) {
      return null;
    }
  }

  Future<void> save(AmedasObservations obs, DateTime fetchedAt) async {
    final p = await _prefs();
    await p.setString(_obsKey, jsonEncode(obs.toJson()));
    await p.setString(_fetchedKey, fetchedAt.toIso8601String());
    final at = p.getString(_stationsAtKey);
    if (at == null || fetchedAt.difference(DateTime.parse(at)) > stationsMaxAge) {
      await p.setString(_stationsKey, jsonEncode([for (final s in obs.stations) s.toJson()]));
      await p.setString(_stationsAtKey, fetchedAt.toIso8601String());
    }
  }
}
