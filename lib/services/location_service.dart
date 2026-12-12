import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

/// 位置情報の取得元。本番は [GeolocatorSource]、テストでは偽物に差し替える。
abstract class LocationSource {
  Future<bool> isLocationServiceEnabled();
  Future<LocationPermission> checkPermission();
  Future<LocationPermission> requestPermission();
  Future<Position?> getLastKnownPosition();
  Future<Position> getCurrentPosition(LocationSettings settings);
  Stream<Position> getPositionStream(LocationSettings settings);
}

/// 端末の GPS（geolocator プラグイン）。
class GeolocatorSource implements LocationSource {
  const GeolocatorSource();

  @override
  Future<bool> isLocationServiceEnabled() => Geolocator.isLocationServiceEnabled();

  @override
  Future<LocationPermission> checkPermission() => Geolocator.checkPermission();

  @override
  Future<LocationPermission> requestPermission() => Geolocator.requestPermission();

  @override
  Future<Position?> getLastKnownPosition() =>
      Geolocator.getLastKnownPosition(forceAndroidLocationManager: true);

  @override
  Future<Position> getCurrentPosition(LocationSettings settings) =>
      Geolocator.getCurrentPosition(locationSettings: settings);

  @override
  Stream<Position> getPositionStream(LocationSettings settings) =>
      Geolocator.getPositionStream(locationSettings: settings);
}

/// 位置情報を取れない理由。画面に出す文言を持つ。
enum LocationProblem {
  serviceDisabled('端末の位置情報サービスをオンにしてください'),
  permissionDenied('位置情報の利用を許可してください（設定アプリから変更できます）'),
  failed('位置情報を取得できません');

  const LocationProblem(this.message);
  final String message;
}

/// アプリの起動から終了まで、GPS の現在地を取り続けて全画面に配る。
///
/// 画面ごとにストリームを開くと二重に測位したり、走行モードを開いてから測位を待ったりするので、
/// 位置のストリームはここで1本だけ開く。走行モード中は [driveMode] を true にし、
/// 画面を消しても測位を続ける設定（Android はフォアグラウンドサービス）に切り替える。
class LocationService extends ChangeNotifier {
  LocationService({LocationSource? source, this.firstFixTimeout = const Duration(seconds: 20)})
      : _source = source ?? const GeolocatorSource();

  final LocationSource _source;

  /// 起動直後の1回目の測位（getCurrentPosition）を待つ上限。
  final Duration firstFixTimeout;

  /// 位置を更新する距離の間隔（m）。
  static const distanceFilterM = 50;

  /// 最新の現在地。まだ取れていなければ null。
  Position? get position => _position;
  Position? _position;

  /// 取れていない理由。取れていれば（または取りに行っている途中なら）null。
  LocationProblem? get problem => _problem;
  LocationProblem? _problem;

  /// 位置のストリームを開いているか。
  bool get tracking => _sub != null;

  /// 走行モード用の設定（画面オフ・バックグラウンドでも測位）で取っているか。
  bool get driveMode => _driveMode;
  bool _driveMode = false;

  /// [start] が呼ばれてから [stop] されるまで true。
  bool get active => _active;
  bool _active = false;

  final _positions = StreamController<Position>.broadcast();
  final _errors = StreamController<Object>.broadcast();

  /// 新しい位置が届くたびに流す。
  Stream<Position> get positions => _positions.stream;

  /// 測位中のストリームが失敗したら、その例外を流す（そのあとストリームは閉じる）。
  Stream<Object> get errors => _errors.stream;

  StreamSubscription<Position>? _sub;
  Future<LocationProblem?>? _starting;
  bool _disposed = false;

  /// 権限を確かめて測位を始める。すでに測位中なら何もしない。
  ///
  /// [request] が true なら、権限がなければ許可を求める。アプリに戻ったときの再試行では
  /// false にする（許可のダイアログを閉じたときにも「戻った」が届き、出し続けてしまうため）。
  /// 取れない理由があればそれを返す。例外は投げない。
  Future<LocationProblem?> start({bool request = true}) {
    _active = true;
    if (tracking) return Future.value(null);
    return _starting ??= _start(request).whenComplete(() => _starting = null);
  }

  Future<LocationProblem?> _start(bool request) async {
    final problem = await _checkPermission(request);
    if (_disposed || !_active) return problem;
    if (problem != null) {
      _setProblem(problem);
      return problem;
    }
    _setProblem(null);
    _listen();
    unawaited(_quickFix());
    return null;
  }

  Future<LocationProblem?> _checkPermission(bool request) async {
    try {
      if (!await _source.isLocationServiceEnabled()) return LocationProblem.serviceDisabled;
      var perm = await _source.checkPermission();
      if (perm == LocationPermission.denied && request) {
        perm = await _source.requestPermission();
      }
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
        return LocationProblem.permissionDenied;
      }
      return null;
    } catch (e) {
      debugPrint('location permission check failed: $e');
      return LocationProblem.failed;
    }
  }

  /// 起動直後の待ち時間を縮めるため、端末が覚えている位置と1回目の測位を先に使う。
  /// ストリームから新しい位置が届いていれば、それより古いものでは上書きしない。
  Future<void> _quickFix() async {
    try {
      final last = await _source.getLastKnownPosition();
      if (last != null) _accept(last);
    } catch (e) {
      debugPrint('last known position failed: $e');
    }
    try {
      final p = await _source.getCurrentPosition(_settings(drive: false)).timeout(firstFixTimeout);
      _accept(p);
    } catch (e) {
      debugPrint('first position fix failed: $e');
    }
  }

  void _listen() {
    final drive = _driveMode;
    _sub = _source.getPositionStream(_settings(drive: drive)).listen(
      _accept,
      onError: (Object e) => _onStreamError(e),
    );
  }

  void _accept(Position p) {
    if (_disposed || !_active) return;
    final cur = _position;
    if (cur != null && p.timestamp.isBefore(cur.timestamp)) return;
    _position = p;
    _problem = null;
    _positions.add(p);
    notifyListeners();
  }

  void _closeStream() {
    final sub = _sub;
    _sub = null;
    unawaited(sub?.cancel());
  }

  void _onStreamError(Object e) {
    debugPrint('position stream failed: $e');
    _closeStream();
    _problem = switch (e) {
      LocationServiceDisabledException() => LocationProblem.serviceDisabled,
      PermissionDeniedException() => LocationProblem.permissionDenied,
      _ => LocationProblem.failed,
    };
    if (_disposed) return;
    _errors.add(e);
    notifyListeners();
  }

  /// 走行モードの開始・終了で、測位の設定を切り替える（ストリームを開き直す）。
  Future<void> setDriveMode(bool drive) async {
    if (drive == _driveMode) return;
    _driveMode = drive;
    if (tracking) {
      // 閉じ終わるのは待たない。プラグインは閉じた時点で次のストリームを開ける状態になり、
      // チャンネルへの「閉じる」「開く」は順に届く
      _closeStream();
      if (!_disposed && _active) _listen();
    }
    if (!_disposed) notifyListeners();
  }

  /// 測位をやめる。覚えている位置は残す。
  Future<void> stop() async {
    _active = false;
    _driveMode = false;
    _closeStream();
    if (!_disposed) notifyListeners();
  }

  void _setProblem(LocationProblem? p) {
    if (_problem == p) return;
    _problem = p;
    notifyListeners();
  }

  LocationSettings _settings({required bool drive}) {
    if (kIsWeb) {
      return const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: distanceFilterM);
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: distanceFilterM,
          // Google Play 開発者サービスの位置情報（Fused）ではなく GPS を直接使う。
          // Fused は端末の「位置情報の精度」がオフだと位置情報が無効として失敗するため。
          forceLocationManager: true,
          intervalDuration: const Duration(seconds: 5),
          // 走行モード中はフォアグラウンドサービスで画面オフ中も位置を受け取る (N2)
          foregroundNotificationConfig: drive
              ? const ForegroundNotificationConfig(
                  notificationTitle: 'しかどこ 走行モード',
                  notificationText: 'エゾシカ危険区域への接近を見守っています',
                  notificationChannelName: '走行モード',
                  enableWakeLock: true,
                  setOngoing: true,
                )
              : null,
        );
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
        return AppleSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: distanceFilterM,
          activityType: drive ? ActivityType.automotiveNavigation : ActivityType.other,
          pauseLocationUpdatesAutomatically: !drive,
          allowBackgroundLocationUpdates: drive,
          showBackgroundLocationIndicator: drive,
        );
      default:
        return const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: distanceFilterM);
    }
  }

  /// テスト用：いま使う測位の設定。
  @visibleForTesting
  LocationSettings get debugSettings => _settings(drive: _driveMode);

  @override
  void dispose() {
    _disposed = true;
    _active = false;
    _closeStream();
    _positions.close();
    _errors.close();
    super.dispose();
  }
}
