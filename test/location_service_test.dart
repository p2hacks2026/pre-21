// アプリの起動から終了まで現在地を取り続け、全画面で共有すること。
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shikadoko/main.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/screens/drive_screen.dart';
import 'package:shikadoko/services/alert_service.dart';
import 'package:shikadoko/services/drive_monitor.dart';
import 'package:shikadoko/services/location_service.dart';
import 'package:shikadoko/services/settings_store.dart';
import 'package:shikadoko/services/weather_service.dart';

import 'support/fake_location.dart';

final _dataset = ZoneDataset(
  isSample: true,
  period: '2019-2024',
  years: 6,
  baselineRate: 19.8,
  monthWeights: List.generate(12, (m) => 1.0),
  zones: [RiskZone(id: '64441234', name: 'A', lat: 43.0, lon: 144.0, radiusM: 700, kills: 10, rateRatio: 4)],
);

class _CountingAlerts extends AlertService {
  int stopped = 0;

  @override
  Future<void> notifyStopped() async => stopped++;
}

Future<DriveMonitor> _monitor(LocationService location, {AlertService? alerts}) async {
  SharedPreferences.setMockInitialValues({});
  final settings = await SettingsStore.load();
  return DriveMonitor(
    data: _dataset,
    settings: settings,
    alerts: alerts ?? AlertService(),
    location: location,
    // 気象庁には取りに行かない
    weather: WeatherService(client: MockClient((_) async => http.Response('down', 503))),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LocationService', () {
    test('開始するとすぐ端末の覚えている位置を使い、ストリームの位置で更新し続ける', () async {
      final last = fakePosition(43.0, 144.0, at: DateTime(2026, 12, 12, 9));
      final src = FakeLocationSource(lastKnown: last);
      final loc = LocationService(source: src);
      addTearDown(loc.dispose);

      expect(await loc.start(), isNull);
      expect(loc.tracking, isTrue);
      expect(src.streamSettings, hasLength(1));
      await pumpEventQueue();
      expect(loc.position, same(last));
      // 1回目の測位も試す
      expect(src.currentCount, 1);

      final seen = <Position>[];
      loc.positions.listen(seen.add);
      final next = fakePosition(43.01, 144.0, at: DateTime(2026, 12, 12, 9, 1));
      src.emit(next);
      await pumpEventQueue();
      expect(loc.position, same(next));
      expect(seen, [next]);

      // ストリームの新しい位置より古いものでは上書きしない
      src.emit(last);
      await pumpEventQueue();
      expect(loc.position, same(next));
    });

    test('二重に開始してもストリームは1本だけ', () async {
      final src = FakeLocationSource();
      final loc = LocationService(source: src);
      addTearDown(loc.dispose);
      await Future.wait([loc.start(), loc.start(), loc.start()]);
      await loc.start();
      expect(src.streamSettings, hasLength(1));
    });

    test('権限が拒否されていてもクラッシュせず理由を返し、許可されたら再試行で始められる', () async {
      final src = FakeLocationSource(permission: LocationPermission.denied);
      final loc = LocationService(source: src);
      addTearDown(loc.dispose);

      expect(await loc.start(), LocationProblem.permissionDenied);
      expect(src.requestCount, 1);
      expect(loc.tracking, isFalse);
      expect(loc.problem, LocationProblem.permissionDenied);

      // アプリに戻ったときの再試行では許可のダイアログを出し直さない
      expect(await loc.start(request: false), LocationProblem.permissionDenied);
      expect(src.requestCount, 1);

      src.permission = LocationPermission.whileInUse;
      expect(await loc.start(request: false), isNull);
      expect(loc.tracking, isTrue);
      expect(loc.problem, isNull);
    });

    test('位置情報サービスがオフ・プラグインが例外を投げても理由を返す', () async {
      final off = LocationService(source: FakeLocationSource(serviceEnabled: false));
      addTearDown(off.dispose);
      expect(await off.start(), LocationProblem.serviceDisabled);
      expect(off.tracking, isFalse);

      // テスト環境などで実機のプラグインがないとき
      final missing = LocationService();
      addTearDown(missing.dispose);
      expect(await missing.start(), LocationProblem.failed);
      expect(missing.tracking, isFalse);
    });

    test('ストリームが失敗したら閉じて、理由とエラーを伝える', () async {
      final src = FakeLocationSource();
      final loc = LocationService(source: src);
      addTearDown(loc.dispose);
      await loc.start();
      final errors = <Object>[];
      loc.errors.listen(errors.add);

      src.fail(const LocationServiceDisabledException());
      await pumpEventQueue();
      expect(loc.tracking, isFalse);
      expect(loc.problem, LocationProblem.serviceDisabled);
      expect(errors.single, isA<LocationServiceDisabledException>());
    });

    test('走行モードではフォアグラウンドサービスの設定でストリームを開き直し、終われば通常に戻す', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final src = FakeLocationSource();
      final loc = LocationService(source: src);
      addTearDown(loc.dispose);
      await loc.start();

      await loc.setDriveMode(true);
      await loc.setDriveMode(false);
      final configs = [for (final s in src.streamSettings) (s as AndroidSettings).foregroundNotificationConfig];
      expect(configs, hasLength(3));
      expect(configs[0], isNull);
      expect(configs[1], isNotNull);
      expect(configs[2], isNull);
      expect(src.listening, isTrue);
    });

    test('止める・破棄するとストリームを閉じる', () async {
      final src = FakeLocationSource();
      final loc = LocationService(source: src);
      await loc.start();
      expect(src.listening, isTrue);
      await loc.stop();
      expect(src.listening, isFalse);
      expect(loc.tracking, isFalse);

      await loc.start();
      expect(src.listening, isTrue);
      loc.dispose();
      expect(src.listening, isFalse);
    });
  });

  group('DriveMonitor', () {
    test('走行開始の時点で現在地があれば、測位を待たずにその場所で始める', () async {
      final src = FakeLocationSource();
      final loc = LocationService(source: src);
      final m = await _monitor(loc);
      addTearDown(() {
        m.dispose();
        loc.dispose();
      });
      await loc.start();
      src.emit(fakePosition(43.0, 144.01));
      await pumpEventQueue();
      expect(m.position, isNotNull);

      await m.start();
      expect(m.running, isTrue);
      expect(loc.driveMode, isTrue);
      expect(m.approaches, isNotEmpty);
      // ストリームは走行モードの設定で開き直しただけ
      expect(src.streamSettings, hasLength(2));

      await m.stop();
      expect(m.running, isFalse);
      expect(loc.driveMode, isFalse);
      // 走行を終えても測位は続け、現在地は残る
      expect(loc.tracking, isTrue);
      expect(m.position, isNotNull);
    });

    test('権限がないと走行を始めず、これまでどおりのメッセージを出す', () async {
      final src = FakeLocationSource(permission: LocationPermission.deniedForever);
      final loc = LocationService(source: src);
      final m = await _monitor(loc);
      addTearDown(() {
        m.dispose();
        loc.dispose();
      });
      await m.start();
      expect(m.running, isFalse);
      expect(m.error, '位置情報の利用を許可してください（設定アプリから変更できます）');
    });

    test('走行中に位置が取れなくなったら走行を止めて知らせる', () async {
      final src = FakeLocationSource();
      final loc = LocationService(source: src);
      final alerts = _CountingAlerts();
      final m = await _monitor(loc, alerts: alerts);
      addTearDown(() {
        m.dispose();
        loc.dispose();
      });
      await m.start();
      expect(m.running, isTrue);
      src.fail(const PermissionDeniedException('denied'));
      await pumpEventQueue();
      expect(m.running, isFalse);
      expect(m.error, contains('走行モードを止めました'));
      expect(alerts.stopped, 1);
    });
  });

  group('アプリ全体', () {
    testWidgets('起動した時点で測位を始め、位置の更新を画面に配り、アプリを破棄したら止める', (tester) async {
      tester.view.physicalSize = const Size(412, 915) * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final src = FakeLocationSource();
      final loc = LocationService(source: src);
      final m = await _monitor(loc);

      await tester.pumpWidget(ShikadokoApp(monitor: m));
      await tester.pump();
      expect(loc.active, isTrue);
      expect(loc.tracking, isTrue);
      expect(src.listening, isTrue);

      src.emit(fakePosition(43.0, 144.01));
      await tester.pump();
      expect(m.position?.longitude, 144.01);

      // 走行開始を押した瞬間から、現在地を標準の倍率で映す
      await tester.tap(find.text('走行開始'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(DriveScreen), findsOneWidget);
      final options = tester.widget<FlutterMap>(find.byType(FlutterMap)).options;
      expect(options.initialZoom, 15.5);
      expect(options.initialCenter, const LatLng(43.0, 144.01));
      expect(loc.driveMode, isTrue);
      expect(src.streamSettings, hasLength(2));

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(loc.active, isFalse);
      expect(loc.tracking, isFalse);
      expect(src.listening, isFalse);
      expect(m.running, isFalse);

      m.dispose();
      loc.dispose();
    });

    testWidgets('許可されていなくても起動でき、アプリに戻ったら許可を求めずに測位をやり直す', (tester) async {
      final src = FakeLocationSource(permission: LocationPermission.denied);
      final loc = LocationService(source: src);
      final m = await _monitor(loc);

      await tester.pumpWidget(ShikadokoApp(monitor: m));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(loc.tracking, isFalse);
      expect(src.requestCount, 1);

      // 設定アプリで許可して戻ってきた
      src.permission = LocationPermission.whileInUse;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(loc.tracking, isTrue);
      expect(src.requestCount, 1);

      await tester.pumpWidget(const SizedBox());
      m.dispose();
      loc.dispose();
    });
  });
}
