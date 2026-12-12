import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../models/weather.dart';
import '../models/zone_data.dart';
import 'alert_service.dart';
import 'approach_alerter.dart';
import 'caution_time.dart';
import 'heading_tracker.dart';
import 'risk_engine.dart';
import 'settings_store.dart';
import 'weather_preview.dart';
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
    _lastDistanceKm = settings.notifyDistanceKm;
    settings.addListener(_onSettingsChanged);
    alerts.isSoundEnabled = () => settings.notifySound;
  }

  late double _lastDistanceKm;

  final ZoneDataset data;
  final SettingsStore settings;
  final AlertService alerts;
  final RiskEngine engine;
  final WeatherService _weather;
  final _alerter = ApproachAlerter(waitForHeading: true);
  final _heading = HeadingTracker();
  final _caution = CautionWatcher();

  /// 進行方向（度、北が 0）。止まったまま走り出していないなどでわからなければ null。
  double? get heading => _heading.heading;

  static const weatherInterval = Duration(minutes: 10);

  /// これより古い気象は判定に使わない（気象係数 1.0 扱い）。
  static const weatherMaxAge = Duration(minutes: 60);

  StreamSubscription<Position>? _sub;
  Timer? _weatherTimer;

  bool get running => _sub != null;
  Position? position;
  List<ZoneApproach> approaches = const [];

  /// 危険度「高」以上の区域をまとめた危険区間（近い順）。走行画面の表示用。
  List<DangerStretch> get stretches => _alerter.stretches;
  WeatherSnapshot? _lastWeather;
  String? weatherError;

  /// 開発用：ホームの天気カードだけを決まった天気で表示する（判定には使わない）。
  final weatherPreview = ValueNotifier<WeatherPreset?>(null);

  /// 開発用：ホームの「今日の注意度」カードだけを決まった段階で表示する（判定には使わない）。
  final cautionPreview = ValueNotifier<CautionLevel?>(null);
  String? error;
  DateTime? lastAlertAt;
  String? lastAlertText;

  /// 警戒時間（日の入り1時間前〜日の出）なら、その時間帯。違えば null。
  /// 表示と通知だけに使い、危険度には影響しない。
  CautionPeriod? get caution => _caution.period;

  /// 判定に使える（古すぎない）気象。取れていなければ null (N5)。
  WeatherSnapshot? get weather {
    final w = _lastWeather;
    if (w == null) return null;
    if (DateTime.now().difference(w.observedAt) > weatherMaxAge) return null;
    return w;
  }

  /// 現在時刻・気象での全区域の危険度（地図表示用）。
  List<ZoneRisk> currentRisks() => engine.evaluateAll(DateTime.now(), weather);

  /// 通知距離内にある危険度「高」以上の区域のうち、前方で最も近いもの。
  ZoneApproach? get nearestDanger {
    final near = approaches
        .where((a) =>
            a.risk.level >= _alerter.minLevel &&
            a.isAhead(heading) &&
            a.distanceToEdgeM <= settings.notifyDistanceM)
        .toList()
      ..sort((x, y) => x.distanceToEdgeM.compareTo(y.distanceToEdgeM));
    return near.isEmpty ? null : near.first;
  }

  /// 周囲10km以内でいちばん近い危険区間（走行画面の「次の危険区域まで」）。
  /// 10km以内になければ null（「近くに危険区域はありません」）。
  DangerStretch? get nextStretch => _alerter.nextStretch;

  /// 周囲10km以内で、前方でいちばん近い危険度「高」以上の区域。
  ZoneApproach? get nextDanger {
    ZoneApproach? best;
    for (final a in approaches) {
      if (a.risk.level >= _alerter.minLevel &&
          a.isAhead(heading) &&
          a.distanceToEdgeM <= ApproachAlerter.nextRangeM &&
          (best == null || a.distanceToEdgeM < best.distanceToEdgeM)) {
        best = a;
      }
    }
    return best;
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
    _heading.reset();
    _caution.reset();
    // 前回の位置を残すと、取得できていないのに判定済みに見えるので消しておく
    position = null;
    approaches = const [];
    _sub = Geolocator.getPositionStream(locationSettings: _locationSettings()).listen(
      _onPosition,
      onError: _onLocationError,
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
        // Google Play 開発者サービスの位置情報（Fused）ではなく GPS を直接使う。
        // Fused は端末の「位置情報の精度」がオフだと位置情報が無効として失敗するため。
        forceLocationManager: true,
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
    _heading.update(p.latitude, p.longitude, speedMps: p.speed);
    error = null;
    if (first) unawaited(_refreshWeather());
    _evaluate();
  }

  /// 位置が取れなくなったら走行モードを止める。動いているように見えて
  /// 通知が鳴らない状態を避けるため。画面が消えていても気づけるよう通知も出す。
  Future<void> _onLocationError(Object e) async {
    if (!running) return;
    debugPrint('position stream failed: $e');
    error = switch (e) {
      LocationServiceDisabledException() =>
        '端末の位置情報がオフになったため、走行モードを止めました。オンにしてから、もう一度「走行モードを開始」を押してください',
      PermissionDeniedException() =>
        '位置情報の利用が許可されていないため、走行モードを止めました。設定アプリで許可してから、もう一度「走行モードを開始」を押してください',
      _ => '位置情報を取得できなくなったため、走行モードを止めました。もう一度「走行モードを開始」を押してください',
    };
    await stop();
    unawaited(alerts.notifyStopped());
  }

  void _onSettingsChanged() {
    // 通知距離を変えたら、今いる場所で改めて判定し直す。通知の間隔や表示モードの変更では何もしない
    final km = settings.notifyDistanceKm;
    if (km == _lastDistanceKm) return;
    _lastDistanceKm = km;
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
        _approach(p, z, engine.evaluate(z, now, w)),
    ];
    final fresh = _alerter.update(
      approaches,
      settings.notifyDistanceM,
      now: now,
      minInterval: settings.alertInterval,
      heading: heading,
    );
    if (fresh.isNotEmpty) {
      debugPrint('shikadoko alert: heading=${heading?.round()} '
          '${fresh.map((s) => '${s.nearest.risk.zone.name} ${s.distanceToEdgeM.round()}m').join(' / ')}');
      lastAlertAt = now;
      lastAlertText = '${AlertService.approachText(fresh.first)}（危険度 ${fresh.first.level.label}）';
      unawaited(alerts.notifyApproach(fresh));
    }
    if (_caution.update(now, p.latitude, p.longitude)) {
      debugPrint('shikadoko caution: until ${formatClock(_caution.period!.sunrise)}');
      unawaited(alerts.notifyCaution(_caution.period!));
    }
    if (_alerter.justExited) debugPrint('shikadoko exit');
    if (_alerter.justExited && settings.notifyOnExit) {
      unawaited(alerts.notifyExit());
    }
    notifyListeners();
  }

  static ZoneApproach _approach(Position p, RiskZone z, ZoneRisk risk) {
    final center = distanceMeters(p.latitude, p.longitude, z.lat, z.lon);
    return ZoneApproach(
      risk: risk,
      distanceToEdgeM: (center - z.radiusM).clamp(0, double.infinity).toDouble(),
      centerDistanceM: center,
      bearingDeg: bearingDegrees(p.latitude, p.longitude, z.lat, z.lon),
    );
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
    weatherPreview.dispose();
    cautionPreview.dispose();
    _sub?.cancel();
    _weatherTimer?.cancel();
    super.dispose();
  }
}

class _PermissionProblem implements Exception {
  const _PermissionProblem(this.message);
  final String message;
}
