import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../models/weather.dart';
import '../models/zone_data.dart';
import 'alert_service.dart';
import 'approach_alerter.dart';
import 'caution_time.dart';
import 'heading_tracker.dart';
import 'location_service.dart';
import 'risk_engine.dart';
import 'settings_store.dart';
import 'weather_cache.dart';
import 'weather_preview.dart';
import 'weather_service.dart';

/// 走行モード：位置を追い、危険区域に近づいたら通知する。
class DriveMonitor extends ChangeNotifier {
  DriveMonitor({
    required this.data,
    required this.settings,
    required this.alerts,
    LocationService? location,
    WeatherService? weather,
    WeatherCache? weatherCache,
  })  : engine = RiskEngine(data),
        location = location ?? LocationService(),
        _ownsLocation = location == null,
        _weather = weather ?? WeatherService(),
        _weatherCache = weatherCache ?? WeatherCache() {
    _lastDistanceKm = settings.notifyDistanceKm;
    settings.addListener(_onSettingsChanged);
    alerts.isSoundEnabled = () => settings.notifySound;
    _positionSub = this.location.positions.listen(_onPosition);
    _errorSub = this.location.errors.listen(_onLocationError);
  }

  /// アプリ全体で共有する現在地。起動から終了まで測位し続ける（[LocationService]）。
  final LocationService location;
  final bool _ownsLocation;
  late final StreamSubscription<Position> _positionSub;
  late final StreamSubscription<Object> _errorSub;

  late double _lastDistanceKm;

  final ZoneDataset data;
  final SettingsStore settings;
  final AlertService alerts;
  final RiskEngine engine;
  final WeatherService _weather;
  final WeatherCache _weatherCache;
  final _alerter = ApproachAlerter(waitForHeading: true);
  final _heading = HeadingTracker();
  final _caution = CautionWatcher();

  /// 進行方向（度、北が 0）。止まったまま走り出していないなどでわからなければ null。
  double? get heading => _heading.heading;

  /// 気象を取りに行く間隔。気象庁は定期的な自動収集を控えるよう求めているので、
  /// 10分ごとだったのを30分ごとにした。アプリを開き直しても、この間隔より新しい
  /// 保存分があれば取りに行かない (#14)。
  static const weatherInterval = Duration(minutes: 30);

  /// 取得に失敗したあと、この時間は取り直さない。
  static const weatherRetryAfter = Duration(minutes: 10);

  /// これより古い気象は判定に使わない（気象係数 1.0 扱い）。
  static const weatherMaxAge = Duration(minutes: 60);

  Timer? _weatherTimer;
  bool _running = false;

  /// 走行モード中か。
  bool get running => _running;

  /// 最新の現在地（走行モードかどうかによらず、アプリ全体で共有）。まだ取れていなければ null。
  Position? get position => location.position;
  List<ZoneApproach> approaches = const [];

  /// 「周囲の事故件数」を数える範囲（m）。ドライバーから「周りでどれくらい事故が
  /// 起きているかを、走りながらいつも見たい」と聞いたので、走行画面に出す。
  static const nearbyRadiusM = 10000.0;

  /// 現在地から [nearbyRadiusM] 以内にある区域の、集計期間中のシカの事故件数の合計。
  /// 現在地がまだ取れていなければ null。
  int? nearbyKills;

  /// [lat], [lon] から [radiusM] 以内に中心がある区域の件数（[RiskZone.kills]）を足す。
  static int killsWithin(Iterable<RiskZone> zones, double lat, double lon, double radiusM) {
    var total = 0;
    for (final z in zones) {
      if (distanceMeters(lat, lon, z.lat, z.lon) <= radiusM) total += z.kills;
    }
    return total;
  }

  /// 通知対象（[ZoneRisk.alert]）の区域をまとめた危険区間（近い順）。走行画面の表示用。
  List<DangerStretch> get stretches => _alerter.stretches;
  StationIndex? _stationIndex;
  ZoneWeather? _zoneWeather;
  DateTime? _weatherFetchedAt;
  DateTime? _weatherFailedAt;
  bool _weatherCacheLoaded = false;
  bool _weatherFetching = false;

  /// 現在地付近の気象（ホームの天気カード用）。
  WeatherSnapshot? _hereWeather;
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

  /// テスト用：警戒時間帯を決めて表示させる。
  @visibleForTesting
  set debugCaution(CautionPeriod? period) => _caution.period = period;

  /// 現在地付近の気象（古すぎない分）。取れていなければ null (N5)。
  WeatherSnapshot? get weather {
    final w = _hereWeather;
    if (w == null) return null;
    if (DateTime.now().difference(w.observedAt) > weatherMaxAge) return null;
    return w;
  }

  /// 判定に使える（古すぎない）区域ごとの気象。取れていなければ null (N5)。
  ZoneWeather? get zoneWeather {
    final zw = _zoneWeather;
    if (zw == null) return null;
    if (DateTime.now().difference(zw.observedAt) > weatherMaxAge) return null;
    return zw;
  }

  /// 現在時刻での全区域の危険度（地図表示用）。気象は区域ごとの最寄りのアメダス。
  List<ZoneRisk> currentRisks() => engine.evaluateAll(DateTime.now(), zoneWeather?.forZone);

  /// 通知距離内にある通知対象の区域のうち、前方で最も近いもの。
  ZoneApproach? get nearestDanger {
    final near = approaches
        .where((a) =>
            a.risk.alert &&
            a.isAhead(heading) &&
            a.distanceToEdgeM <= settings.notifyDistanceM)
        .toList()
      ..sort((x, y) => x.distanceToEdgeM.compareTo(y.distanceToEdgeM));
    return near.isEmpty ? null : near.first;
  }

  /// 周囲10km以内でいちばん近い危険区間（走行画面の「次の危険区域まで」）。
  /// 10km以内になければ null（「近くに危険区域はありません」）。
  DangerStretch? get nextStretch => _alerter.nextStretch;

  /// 周囲10km以内で、前方でいちばん近い通知対象の区域。
  ZoneApproach? get nextDanger {
    ZoneApproach? best;
    for (final a in approaches) {
      if (a.risk.alert &&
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
    // 測位はアプリの起動時から続いている。止まっていれば（権限がなかったなど）ここで改めて許可を求める
    final problem = await location.start();
    if (problem != null) {
      error = problem.message;
      notifyListeners();
      return;
    }
    try {
      if (!await alerts.requestPermission()) {
        error = '通知を許可してください。許可がないと通知音を鳴らせません';
        notifyListeners();
        return;
      }
    } catch (e) {
      debugPrint('notification permission failed: $e');
    }
    if (running) return;

    _alerter.reset();
    _heading.reset();
    _caution.reset();
    approaches = const [];
    nearbyKills = null;
    _running = true;
    // 画面を消しても測位を続ける設定に切り替える（Android はフォアグラウンドサービス）
    await location.setDriveMode(true);
    // すでに現在地があれば、測位を待たずにその場所で判定を始める
    final p = position;
    if (p != null) {
      _heading.update(p.latitude, p.longitude, speedMps: p.speed);
      unawaited(_refreshWeather());
    }
    _evaluate();
    notifyListeners();
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    approaches = const [];
    nearbyKills = null;
    await location.setDriveMode(false);
    notifyListeners();
  }

  void _onPosition(Position p) {
    if (_weatherTimer == null) {
      // 最初の現在地が届いたら、走行モードでなくてもホームの天気のために気象を取りに行く
      _weatherTimer = Timer.periodic(weatherInterval, (_) => _refreshWeather());
      unawaited(_refreshWeather());
    }
    if (_running) {
      _heading.update(p.latitude, p.longitude, speedMps: p.speed);
      error = null;
    }
    _evaluate();
  }

  /// 位置が取れなくなったら走行モードを止める。動いているように見えて
  /// 通知が鳴らない状態を避けるため。画面が消えていても気づけるよう通知も出す。
  Future<void> _onLocationError(Object e) async {
    if (!running) {
      notifyListeners();
      return;
    }
    error = switch (e) {
      LocationServiceDisabledException() =>
        '端末の位置情報がオフになったため、走行モードを止めました。オンにしてから、もう一度「走行モードを開始」を押してください',
      PermissionDeniedException() =>
        '位置情報の利用が許可されていないため、走行モードを止めました。設定アプリで許可してから、もう一度「走行モードを開始」を押してください',
      _ => '位置情報を取得できなくなったため、走行モードを止めました。もう一度「走行モードを開始」を押してください',
    };
    await stop();
    unawaited(alerts.notifyStopped().catchError((Object e) => debugPrint('stop notification failed: $e')));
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
    final zw = zoneWeather;
    if (zw != null) _hereWeather = zw.at(p.latitude, p.longitude);
    if (!_running) {
      // 走行モード外では現在地付近の気象だけを更新する（判定・通知はしない）
      notifyListeners();
      return;
    }
    approaches = [
      for (final z in data.zones)
        _approach(p, z, engine.evaluate(z, now, zw?.forZone(z))),
    ];
    nearbyKills = killsWithin(data.zones, p.latitude, p.longitude, nearbyRadiusM);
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
  ///
  /// 前回の取得から [weatherInterval] たっていなければ取りに行かない。
  /// 失敗したら [weatherRetryAfter] のあいだは取り直さない。
  Future<void> _refreshWeather() async {
    if (position == null || _weatherFetching) return;
    _weatherFetching = true;
    try {
      await _loadWeatherCache();
      final now = DateTime.now();
      final fetched = _weatherFetchedAt;
      final failed = _weatherFailedAt;
      // タイマーの揺れで取りこぼさないよう、1分の余裕を見る
      final fresh = fetched != null && now.difference(fetched) < weatherInterval - const Duration(minutes: 1);
      final waiting = failed != null && now.difference(failed) < weatherRetryAfter;
      if (!fresh && !waiting) {
        try {
          final obs = await _weather.fetch();
          _useObservations(obs, now);
          weatherError = null;
          _weatherFailedAt = null;
          unawaited(_weatherCache
              .save(obs.only(_stationIndex!.usedBy(data.zones)), now)
              .catchError((Object e) => debugPrint('weather cache save failed: $e')));
        } catch (e) {
          _weatherFailedAt = now;
          weatherError = '気象データを取得できません（気象なしで判定中）';
          debugPrint('weather fetch failed: $e');
        }
      }
    } finally {
      _weatherFetching = false;
    }
    _evaluate();
  }

  /// 保存してある観測所一覧と前回の観測値を、起動後に一度だけ読む。
  Future<void> _loadWeatherCache() async {
    if (_weatherCacheLoaded) return;
    _weatherCacheLoaded = true;
    try {
      _weather.stations ??= await _weatherCache.loadStations();
      final saved = await _weatherCache.loadObservations();
      if (saved != null && _zoneWeather == null) {
        _useObservations(saved.observations, saved.fetchedAt);
      }
    } catch (e) {
      debugPrint('weather cache load failed: $e');
    }
  }

  void _useObservations(AmedasObservations obs, DateTime fetchedAt) {
    final index = _stationIndex;
    if (index == null || !identical(index.stations, obs.stations)) {
      _stationIndex = StationIndex(obs.stations);
    }
    _zoneWeather = ZoneWeather(obs, _stationIndex!);
    _weatherFetchedAt = fetchedAt;
  }

  @override
  void dispose() {
    settings.removeListener(_onSettingsChanged);
    weatherPreview.dispose();
    cautionPreview.dispose();
    _positionSub.cancel();
    _errorSub.cancel();
    _weatherTimer?.cancel();
    if (_ownsLocation) location.dispose();
    super.dispose();
  }
}
