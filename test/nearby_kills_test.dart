import 'package:flutter_test/flutter_test.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/screens/drive_screen.dart';
import 'package:shikadoko/services/drive_monitor.dart';

RiskZone _zone(String id, double lat, double lon, int kills) =>
    RiskZone(id: id, name: id, lat: lat, lon: lon, radiusM: 700, kills: kills);

void main() {
  // 緯度1度は約111km。北へ 0.05度 ≒ 5.6km、0.1度 ≒ 11.1km
  const lat = 43.0, lon = 144.0;

  test('10km以内に中心がある区域の件数だけを足す', () {
    final zones = [
      _zone('here', lat, lon, 12),
      _zone('5km', lat + 0.05, lon, 30),
      _zone('11km', lat + 0.1, lon, 100),
    ];
    expect(DriveMonitor.killsWithin(zones, lat, lon, DriveMonitor.nearbyRadiusM), 42);
  });

  test('近くに区域がなければ0件', () {
    final zones = [_zone('far', lat + 1, lon, 50)];
    expect(DriveMonitor.killsWithin(zones, lat, lon, DriveMonitor.nearbyRadiusM), 0);
  });

  test('走行画面の1行は、範囲・件数・集計期間を出す', () {
    expect(nearbyKillsText(128, '2019-2024'), '周囲10kmのシカの事故 128件（2019〜2024年）');
  });
}
