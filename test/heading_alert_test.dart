// 進行方向を考えた通知 (#22) のテスト。
import 'package:flutter_test/flutter_test.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/services/approach_alerter.dart';
import 'package:shikadoko/services/heading_tracker.dart';
import 'package:shikadoko/services/risk_engine.dart';

const _lat = 43.0;
const _degLon1km = 0.0123; // 北緯43度で経度 0.0123度 ≒ 1km
const _degLat1km = 0.009;

RiskZone _zone(String id, double lat, double lon) =>
    RiskZone(id: id, name: id, lat: lat, lon: lon, radiusM: 500, kills: 1, rateRatio: 8);

/// 現在地 (lat, lon) から見た区域。
ZoneApproach _seen(RiskZone z, double lat, double lon, {RiskLevel level = RiskLevel.high}) {
  final center = distanceMeters(lat, lon, z.lat, z.lon);
  return ZoneApproach(
    risk: ZoneRisk(zone: z, score: 0, level: level, monthFactor: 1, weatherFactor: 1),
    distanceToEdgeM: (center - z.radiusM).clamp(0, double.infinity).toDouble(),
    centerDistanceM: center,
    bearingDeg: bearingDegrees(lat, lon, z.lat, z.lon),
  );
}

void main() {
  group('方角', () {
    test('東は 90度、北は 0度', () {
      expect(bearingDegrees(_lat, 144, _lat, 144.1), closeTo(90, 0.1));
      expect(bearingDegrees(_lat, 144, _lat + 0.1, 144), closeTo(0, 0.1));
      expect(bearingDegrees(_lat, 144, _lat, 143.9), closeTo(270, 0.1));
    });

    test('方角の差は 0〜180度', () {
      expect(angleDiffDegrees(350, 10), 20);
      expect(angleDiffDegrees(10, 350), 20);
      expect(angleDiffDegrees(0, 180), 180);
    });
  });

  group('HeadingTracker', () {
    test('動き出すまでは null、30m 以上動いたら向きがわかる', () {
      final t = HeadingTracker();
      expect(t.update(_lat, 144), isNull);
      expect(t.update(_lat, 144 + 0.0001), isNull); // 約8m
      expect(t.update(_lat, 144 + 0.0006, speedMps: 14), closeTo(90, 1)); // 約49m 東へ
    });

    test('止まっている間は前の向きを保つ', () {
      final t = HeadingTracker();
      t.update(_lat, 144);
      t.update(_lat, 144 + 0.001, speedMps: 14);
      // 信号待ち中に GPS が北へ 40m 揺れても向きは東のまま
      expect(t.update(_lat + 0.00036, 144 + 0.001, speedMps: 0), closeTo(90, 1));
    });

    test('速度が取れない端末（常に 0）でも、動けば向きがわかる', () {
      final t = HeadingTracker();
      t.update(_lat, 144, speedMps: 0);
      expect(t.update(_lat, 144 + 0.001, speedMps: 0), closeTo(90, 1));
    });

    test('大きく飛んだら向きを求め直す', () {
      final t = HeadingTracker();
      t.update(_lat, 144);
      t.update(_lat, 144 + 0.001, speedMps: 14);
      expect(t.update(_lat + 0.1, 144, speedMps: 14), isNull);
    });
  });

  group('前方の区域だけ通知する', () {
    // 現在地 (43.0, 144.0) から東へ走っている
    const lon0 = 144.0;
    final ahead = _zone('ahead', _lat, lon0 + 3 * _degLon1km); // 東 3km
    final behind = _zone('behind', _lat, lon0 - 3 * _degLon1km); // 西 3km
    final side = _zone('side', _lat + 3 * _degLat1km, lon0); // 北 3km（別の道路）
    final diagonal = _zone('diag', _lat + 1.5 * _degLat1km, lon0 + 3 * _degLon1km); // 東北東

    test('東へ走っていれば、東の区域だけ通知する', () {
      final a = ApproachAlerter(linkDistanceM: 0);
      final fresh = a.update(
        [for (final z in [ahead, behind, side]) _seen(z, _lat, lon0)],
        5000,
        heading: 90,
      );
      expect(fresh.map((s) => s.nearest.risk.zone.id), ['ahead']);
    });

    test('前方から少しずれた区域（道路の曲がり）は通知する', () {
      final a = ApproachAlerter(linkDistanceM: 0);
      expect(a.update([_seen(diagonal, _lat, lon0)], 5000, heading: 90), hasLength(1));
    });

    test('進行方向がわからなければ、これまでどおり全方向を通知する', () {
      final a = ApproachAlerter(linkDistanceM: 0);
      final fresh = a.update(
        [for (final z in [ahead, behind, side]) _seen(z, _lat, lon0)],
        5000,
      );
      expect(fresh, hasLength(3));
    });

    test('区域の中にいれば、向きによらず区間内とみなす', () {
      final here = _zone('here', _lat, lon0 + 0.002);
      final a = ApproachAlerter();
      a.update([_seen(here, _lat, lon0)], 5000, heading: 270);
      expect(a.currentStretch, isNotNull);
    });

    test('waitForHeading なら、方向がわかるまで前後の区域で鳴らさない', () {
      final a = ApproachAlerter(linkDistanceM: 0, waitForHeading: true);
      final seen = [for (final z in [ahead, behind]) _seen(z, _lat, lon0)];
      expect(a.update(seen, 5000), isEmpty);
      expect(a.stretches, hasLength(2)); // 表示は全方向のまま
      expect(a.update(seen, 5000, heading: 90).map((s) => s.nearest.risk.zone.id), ['ahead']);
    });

    test('通り過ぎた区域では通知しない', () {
      final a = ApproachAlerter(linkDistanceM: 0);
      // 西へ走ってきて、東の区域を通り過ぎた直後に走行モードを始めた
      expect(a.update([_seen(ahead, _lat, lon0)], 5000, heading: 270), isEmpty);
    });

    test('区間の残りは、前方の区域の向こう側の縁まで', () {
      // 東へ 1km おきに並ぶ区域の真ん中（2つ目の中心）にいる
      final zones = [for (var i = 0; i < 4; i++) _zone('z$i', _lat, lon0 + i * _degLon1km)];
      final here = (_lat, lon0 + _degLon1km);
      final a = ApproachAlerter();
      a.update([for (final z in zones) _seen(z, here.$1, here.$2)], 5000, heading: 90);
      final s = a.currentStretch!;
      // 通り過ぎた z0 は入らない。残りは z3 の中心 2km ＋ 半径 0.5km
      expect(s.zones.map((z) => z.risk.zone.id), isNot(contains('z0')));
      expect(s.remainingM(90), closeTo(2500, 50));
    });

    test('最後の区域の中心を過ぎたら、残りは減り続ける', () {
      final last = _zone('last', _lat, lon0);
      double remainingAt(double dLon) {
        final a = ApproachAlerter();
        a.update([_seen(last, _lat, lon0 + dLon)], 5000, heading: 90);
        return a.currentStretch!.remainingM(90);
      }

      // 中心の 200m 手前 → 中心 → 200m 先（区域の半径は 500m）
      final before = remainingAt(-0.2 * _degLon1km);
      final center = remainingAt(0);
      final after = remainingAt(0.2 * _degLon1km);
      expect(before, closeTo(700, 20));
      expect(center, closeTo(500, 20));
      expect(after, closeTo(300, 20));
    });
  });

  group('次の危険区域は周囲10km以内だけ', () {
    const lon0 = 144.0;

    test('10km より遠い区間しかなければ、次の危険区域はない', () {
      // 函館で走り始め、苫小牧の区域（約150km先）しかない状況の縮小版
      final far = _zone('far', _lat, lon0 + 30 * _degLon1km);
      final a = ApproachAlerter();
      a.update([_seen(far, _lat, lon0)], 5000);
      expect(a.stretches, isNotEmpty);
      expect(a.nextStretch, isNull);
    });

    test('10km 以内にあれば、いちばん近い区間を示す', () {
      final near = _zone('near', _lat, lon0 + 8 * _degLon1km); // 縁まで約7.5km
      final far = _zone('far', _lat, lon0 + 30 * _degLon1km);
      final a = ApproachAlerter();
      a.update([_seen(near, _lat, lon0), _seen(far, _lat, lon0)], 5000);
      expect(a.nextStretch?.nearest.risk.zone.id, 'near');
    });

    test('通知対象より低い危険度の区域は、10km 以内でも示さない', () {
      final low = _zone('low', _lat, lon0 + 3 * _degLon1km);
      final a = ApproachAlerter();
      a.update([_seen(low, _lat, lon0, level: RiskLevel.medium)], 5000);
      expect(a.nextStretch, isNull);
    });

    test('近づいて 10km を切ったら示す', () {
      final z = _zone('z', _lat, lon0);
      final a = ApproachAlerter();
      a.update([_seen(z, _lat, lon0 - 12 * _degLon1km)], 5000, heading: 90);
      expect(a.nextStretch, isNull);
      a.update([_seen(z, _lat, lon0 - 9 * _degLon1km)], 5000, heading: 90);
      expect(a.nextStretch?.nearest.risk.zone.id, 'z');
    });
  });
}
