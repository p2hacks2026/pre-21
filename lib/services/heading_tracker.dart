import 'risk_engine.dart';

/// 位置の移り変わりから進行方向を求める (#22)。
///
/// GPS の heading は、止まっているときや端末が方位を出さないときに 0 になり、
/// 「北向き」と区別できないため使わない。代わりに、前に方向を求めた地点から
/// [minMoveM] 以上動いたら、その2点を結ぶ向きを進行方向とする。
/// 止まっている間（[stoppedSpeedMps] 未満）は、GPS の揺れで向きが乱れないよう前の向きを保つ。
/// 端末によっては速度が取れず常に 0 になるため、一度でも速度が出たときだけ速度で判断する。
class HeadingTracker {
  /// この距離（m）以上動いたら進行方向を更新する。
  static const minMoveM = 30.0;

  /// これより遅ければ止まっているとみなす（m/s、約 5km/h）。
  static const stoppedSpeedMps = 1.4;

  /// これより大きく飛んだら GPS の飛びとみなし、向きを求め直す（m）。
  static const jumpM = 2000.0;

  double? _anchorLat;
  double? _anchorLon;
  bool _sawSpeed = false;

  /// 進行方向（度、北が 0、時計回り）。まだわからなければ null。
  double? heading;

  void reset() {
    _anchorLat = null;
    _anchorLon = null;
    heading = null;
    _sawSpeed = false;
  }

  /// 新しい位置を受け取り、進行方向を返す。[speedMps] は不明なら null か負の値。
  double? update(double lat, double lon, {double? speedMps}) {
    final aLat = _anchorLat;
    final aLon = _anchorLon;
    if (aLat == null || aLon == null) {
      _anchorLat = lat;
      _anchorLon = lon;
      return heading;
    }
    if (speedMps != null && speedMps >= stoppedSpeedMps) _sawSpeed = true;
    if (_sawSpeed && speedMps != null && speedMps >= 0 && speedMps < stoppedSpeedMps) {
      return heading;
    }
    final moved = distanceMeters(aLat, aLon, lat, lon);
    if (moved > jumpM) {
      _anchorLat = lat;
      _anchorLon = lon;
      return heading = null;
    }
    if (moved >= minMoveM) {
      heading = bearingDegrees(aLat, aLon, lat, lon);
      _anchorLat = lat;
      _anchorLon = lon;
    }
    return heading;
  }
}
