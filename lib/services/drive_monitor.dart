import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../models/weather.dart';
import '../models/zone_data.dart';
import 'alert_service.dart';
import 'approach_alerter.dart';
import 'risk_engine.dart';
import 'settings_store.dart';
import 'weather_service.dart';

/// 走行モード：位置を追い、危険区域に近づいたら通知する。
class DriveMonitor extends ChangeNotifier {
  DriveMonitor({
    required this.data,
    required this.settings,
    required this.alerts,
    WeatherService? weather,
  })  : engine = RiskEngine(data),
        _weather = weather ?? WeatherService() {
    settings.addListener(_onSettingsChanged);
  }

  final ZoneDataset data;
  final SettingsStore settings;
  final AlertService alerts;
  final RiskEngine engine;
  final WeatherService _weather;
  final _alerter = ApproachAlerter();

  static const weatherInterval = Duration(minutes: 10);

  /// これより古い気象は判定に使わない（気象係数 1.0 扱い）。
  static const weatherMaxAge = Duration(minutes: 60);

  StreamSubscription<Position>? _sub;
  Timer? _weatherTimer;

  bool get running => _sub != null;
  Position? position;
  List<ZoneApproach> approaches = const [];
  WeatherSnapshot? _lastWeather;
  String? weatherError;
  String? error;
  DateTime? lastAlertAt;
  String? lastAlertText;

  /// 判定に使える（古すぎない）気象。取れていなければ null (N5)。
  WeatherSnapshot? get weather {
    final w = _lastWeather;
    if (w == null) return null;
    if (DateTime.now().difference(w.observedAt) > weatherMaxAge) return null;
    return w;
  }

  /// 現在時刻・気象での全区域の危険度（地図表示用）。
  List<ZoneRisk> currentRisks() => engine.evaluateAll(DateTime.now(), weather);

  /// 通知距離内にある危険度「高」以上の区域のうち最も近いもの。
  ZoneApproach? get nearestDanger {
    final near = approaches
        .where((a) =>
            a.risk.level >= _alerter.minLevel &&
            a.distanceToEdgeM <= settings.notifyDistanceM)
        .toList()
      ..sort((x, y) => x.distanceToEdgeM.compareTo(y.distanceToEdgeM));
    return near.isEmpty ? null : near.first;
  }

  Future<void> start() async {
    if (running) return;
    error = null;
    notifyListeners();
    try {
      await _ensurePermissions();
    } on _PermissionProblem catch (e) {
      error = e.message;
      notifyListeners();
      return;
    }

    _alerter.reset();
    _sub = Geolocator.getPositionStream(locationSettings: _locationSettings()).listen(
      _onPosition,
      onError: (Object e) {
        error = '位置情報を取得できません：$e';
        notifyListeners();
      },
    );
    _weatherTimer = Timer.periodic(weatherInterval, (_) => _refreshWeather());
    notifyListeners();
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    _weatherTimer?.cancel();
    _weatherTimer = null;
    notifyListeners();
  }

  Future<void> _ensurePermissions() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw const _PermissionProblem('端末の位置情報サービスをオンにしてください');
    }
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
      throw const _PermissionProblem('位置情報の利用を許可してください（設定アプリから変更できます）');
    }
    if (!await alerts.requestPermission()) {
      throw const _PermissionProblem('通知を許可してください。許可がないと通知音を鳴らせません');
    }
  }

  LocationSettings _locationSettings() {
    const distanceFilter = 50; // m ごとに更新
    if (Platform.isAndroid) {
      // フォアグラウンドサービスで画面オフ中も位置を受け取る (N2)
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilter,
        intervalDuration: const Duration(seconds: 5),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'しかどこ 走行モード',
          notificationText: 'エゾシカ危険区域への接近を見守っています',
          notificationChannelName: '走行モード',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    }
    if (Platform.isIOS) {
      return AppleSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilter,
        activityType: ActivityType.automotiveNavigation,
        pauseLocationUpdatesAutomatically: false,
        allowBackgroundLocationUpdates: true,
        showBackgroundLocationIndicator: true,
      );
    }
    return const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: distanceFilter,
    );
  }

  Future<void> _onPosition(Position p) async {
    final first = position == null;
    position = p;
    error = null;
    if (first) unawaited(_refreshWeather());
    _evaluate();
  }

  void _onSettingsChanged() {
    // 通知距離を変えたら、今いる場所で改めて判定し直す
    _alerter.reset();
    if (running) _evaluate();
  }

  void _evaluate() {
    final p = position;
    if (p == null) return;
    final now = DateTime.now();
    final w = weather;
    approaches = [
      for (final z in data.zones)
        ZoneApproach(
          risk: engine.evaluate(z, now, w),
          distanceToEdgeM: (distanceMeters(p.latitude, p.longitude, z.lat, z.lon) - z.radiusM)
              .clamp(0, double.infinity)
              .toDouble(),
        ),
    ];
    final fresh = _alerter.update(approaches, settings.notifyDistanceM);
    if (fresh.isNotEmpty) {
      lastAlertAt = now;
      lastAlertText = '${fresh.first.risk.zone.name}（危険度 ${fresh.first.risk.level.label}）';
      unawaited(alerts.notifyApproach(fresh));
    }
    notifyListeners();
  }

  /// 気象が取れなくても止まらずに続ける (N5)。
  Future<void> _refreshWeather() async {
    final p = position;
    if (p == null) return;
    try {
      _lastWeather = await _weather.fetch(p.latitude, p.longitude);
      weatherError = null;
    } catch (e) {
      weatherError = '気象データを取得できません（気象なしで判定中）';
      debugPrint('weather fetch failed: $e');
    }
    _evaluate();
  }

  @override
  void dispose() {
    settings.removeListener(_onSettingsChanged);
    _sub?.cancel();
    _weatherTimer?.cancel();
    super.dispose();
  }
}

class _PermissionProblem implements Exception {
  const _PermissionProblem(this.message);
  final String message;
}
