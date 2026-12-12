import 'dart:async';

import 'package:geolocator/geolocator.dart';
import 'package:shikadoko/services/location_service.dart';

/// テスト用の位置情報の取得元。実機の geolocator プラグインを呼ばない。
///
/// 既定では権限があり、位置はまだ届かない。[emit] で位置を流し、[fail] でストリームを失敗させる。
class FakeLocationSource implements LocationSource {
  FakeLocationSource({
    this.serviceEnabled = true,
    this.permission = LocationPermission.whileInUse,
    this.permissionAfterRequest,
    this.lastKnown,
    this.current,
  });

  bool serviceEnabled;
  LocationPermission permission;

  /// 許可を求めたときに返す権限。null なら [permission] のまま。
  LocationPermission? permissionAfterRequest;
  Position? lastKnown;

  /// 1回目の測位の結果。null なら失敗する。
  Position? current;

  int requestCount = 0;
  int currentCount = 0;

  /// 開いたストリームの設定（開き直すたびに増える）。
  final streamSettings = <LocationSettings>[];
  StreamController<Position>? _controller;

  /// ストリームを開いていて、まだ購読されているか。
  bool get listening => _controller?.hasListener ?? false;

  @override
  Future<bool> isLocationServiceEnabled() async => serviceEnabled;

  @override
  Future<LocationPermission> checkPermission() async => permission;

  @override
  Future<LocationPermission> requestPermission() async {
    requestCount++;
    final after = permissionAfterRequest;
    if (after != null) permission = after;
    return permission;
  }

  @override
  Future<Position?> getLastKnownPosition() async => lastKnown;

  @override
  Future<Position> getCurrentPosition(LocationSettings settings) async {
    currentCount++;
    final p = current;
    if (p == null) throw StateError('no fix');
    return p;
  }

  @override
  Stream<Position> getPositionStream(LocationSettings settings) {
    streamSettings.add(settings);
    final c = StreamController<Position>();
    _controller = c;
    return c.stream;
  }

  void emit(Position p) => _controller!.add(p);

  void fail(Object e) => _controller!.addError(e);
}

/// テスト用の位置。
Position fakePosition(double lat, double lon, {DateTime? at, double speed = 0}) => Position(
      latitude: lat,
      longitude: lon,
      timestamp: at ?? DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: speed,
      speedAccuracy: 0,
    );
