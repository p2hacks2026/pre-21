import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shikadoko/models/weather.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/screens/heatmap_layer.dart';
import 'package:shikadoko/services/alert_service.dart';
import 'package:shikadoko/services/approach_alerter.dart';
import 'package:shikadoko/services/drive_monitor.dart';
import 'package:shikadoko/services/location_service.dart';
import 'package:shikadoko/screens/settings_screen.dart';
import 'package:shikadoko/ui/theme.dart';
import 'package:flutter/material.dart' show Icons, InkWell, MaterialApp, Scaffold, Switch, TextField;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shikadoko/services/risk_engine.dart';
import 'package:shikadoko/services/settings_store.dart';
import 'package:shikadoko/services/weather_service.dart';

import 'support/fake_location.dart';

ZoneDataset _dataset({double? rateRatio = 4.0}) => ZoneDataset(
      isSample: true,
      period: '2019-2024',
      years: 6,
      baselineRate: 19.8,
      monthWeights: List.generate(12, (m) => m == 9 ? 2.0 : 0.5),
      zones: [
        RiskZone(
            id: '64441234',
            name: 'A',
            lat: 43.0,
            lon: 144.0,
            radiusM: 700,
            kills: 10,
            rateRatio: rateRatio),
      ],
    );

WeatherSnapshot _weather({double? temp, double? precip, double? vis}) => WeatherSnapshot(
      observedAt: DateTime(2026, 11, 1, 18),
      stationName: 'テスト',
      stationDistanceKm: 1,
      tempC: temp,
      precip1hMm: precip,
      visibilityM: vis,
    );

void main() {
  group('RiskEngine', () {
    test('平均に対する倍率に月・気象を掛け、時刻は使わない', () {
      final e = RiskEngine(_dataset());
      final z = e.data.zones.first;
      final oct = e.evaluate(z, DateTime(2026, 10, 1, 18), null);
      expect(oct.score, closeTo(4.0 * 2.0, 1e-9));
      expect(oct.level, RiskLevel.high);
      final octNoon = e.evaluate(z, DateTime(2026, 10, 1, 12), null);
      expect(octNoon.score, oct.score);
      final snowyOct = e.evaluate(z, DateTime(2026, 10, 1), _weather(temp: -2, precip: 1));
      expect(snowyOct.score, closeTo(4.0 * 2.0 * 0.76, 1e-9));
      final mar = e.evaluate(z, DateTime(2026, 3, 1), null);
      expect(mar.score, closeTo(4.0 * 0.5, 1e-9));
      expect(mar.level, RiskLevel.low);
    });

    test('交通量のない区域は通知の対象にしない', () {
      final e = RiskEngine(_dataset(rateRatio: null));
      final r = e.evaluate(e.data.zones.first, DateTime(2026, 10, 1), null);
      expect(r.level, RiskLevel.low);
    });

    test('しきい値は平均の3倍・6倍・12倍', () {
      expect(RiskEngine.levelFor(2.99), RiskLevel.low);
      expect(RiskEngine.levelFor(3), RiskLevel.medium);
      expect(RiskEngine.levelFor(6), RiskLevel.high);
      expect(RiskEngine.levelFor(12), RiskLevel.veryHigh);
    });

    test('気象が取れなくても判定できる (N5)', () {
      expect(RiskEngine.weatherFactor(null), 1.0);
      expect(RiskEngine.weatherFactor(_weather()), 1.0);
    });

    test('雪・雨で危険度が下がり、視界不良で上がる', () {
      expect(_weather(temp: -2, precip: 1).condition, WeatherCondition.snow);
      expect(_weather(temp: 10, precip: 1).condition, WeatherCondition.rain);
      expect(_weather(precip: 0, vis: 500).condition, WeatherCondition.fog);
      expect(_weather(temp: 5, precip: 0).condition, WeatherCondition.clear);
      expect(RiskEngine.weatherFactor(_weather(temp: -2, precip: 1)), lessThan(1));
      expect(RiskEngine.weatherFactor(_weather(temp: 10, precip: 1)), lessThan(1));
      expect(RiskEngine.weatherFactor(_weather(precip: 0, vis: 500)), greaterThan(1));
    });
  });

  group('ApproachAlerter', () {
    ZoneApproach at(double m, {RiskLevel level = RiskLevel.high}) {
      final zone = _dataset().zones.first;
      return ZoneApproach(
        risk: ZoneRisk(
          zone: zone,
          score: 0,
          level: level,
          monthFactor: 1,
          weatherFactor: 1,
        ),
        distanceToEdgeM: m,
      );
    }

    test('通知距離に入ったら1回だけ通知し、離れたら再び通知できる', () {
      final a = ApproachAlerter();
      expect(a.update([at(6000)], 5000), isEmpty);
      expect(a.update([at(4900)], 5000), hasLength(1));
      expect(a.update([at(3000)], 5000), isEmpty); // 近づき続けても鳴らさない
      expect(a.update([at(5500)], 5000), isEmpty); // 少し離れた程度では再通知しない
      expect(a.update([at(6400)], 5000), isEmpty); // 5000*1.2+300=6300 を超えて再武装
      expect(a.update([at(4000)], 5000), hasLength(1));
    });

    test('危険度が低い区域は通知しない', () {
      final a = ApproachAlerter();
      expect(a.update([at(100, level: RiskLevel.medium)], 5000), isEmpty);
    });

    // 東西に並ぶ区域。経度 0.0125度 ≒ 1km（北緯43度）
    ZoneApproach zone(String id, double lon, double m, {RiskLevel level = RiskLevel.high}) =>
        ZoneApproach(
          risk: ZoneRisk(
            zone: RiskZone(
              id: id,
              name: id,
              lat: 43.0,
              lon: lon,
              radiusM: 700,
              kills: 1,
              rateRatio: 8,
            ),
            score: 0,
            level: level,
            monthFactor: 1,
            weatherFactor: 1,
          ),
          distanceToEdgeM: m,
        );
    final t0 = DateTime(2026, 10, 1, 18);

    test('隣り合う区域は1つの区間として1回だけ通知する', () {
      final a = ApproachAlerter();
      final fresh = a.update(
        [zone('a', 144.0, 4000), zone('b', 144.0125, 4900), zone('c', 144.025, 5800)],
        5000,
        now: t0,
      );
      expect(fresh, hasLength(1));
      expect(fresh.first.zones, hasLength(3));
      expect(fresh.first.lengthM, closeTo(3000, 100));
      // 区間の先の区域に近づいても鳴らさない
      expect(
        a.update(
          [zone('a', 144.0, 0), zone('b', 144.0125, 300), zone('c', 144.025, 1300)],
          5000,
          now: t0.add(const Duration(minutes: 1)),
        ),
        isEmpty,
      );
    });

    test('離れた区域は別の区間になる', () {
      final s = groupStretches([zone('a', 144.0, 0), zone('b', 144.1, 0)], 2000);
      expect(s, hasLength(2));
    });

    test('間隔があくまで待ち、まだ近ければそのあと通知する', () {
      final a = ApproachAlerter();
      const gap = Duration(minutes: 3);
      expect(a.update([zone('a', 144.0, 1000)], 5000, now: t0, minInterval: gap), hasLength(1));
      final far = zone('b', 144.1, 4000);
      expect(
        a.update(
          [zone('a', 144.0, 0), far],
          5000,
          now: t0.add(const Duration(minutes: 1)),
          minInterval: gap,
        ),
        isEmpty,
      );
      expect(
        a.update(
          [zone('a', 144.0, 2000), zone('b', 144.1, 2000)],
          5000,
          now: t0.add(const Duration(minutes: 3)),
          minInterval: gap,
        ),
        hasLength(1),
      );
    });

    test('危険区間を抜けたら1回だけ知らせる', () {
      final a = ApproachAlerter();
      a.update([zone('a', 144.0, 0), zone('b', 144.0125, 300)], 5000, now: t0);
      expect(a.currentStretch, isNotNull);
      expect(a.justExited, isFalse);
      // 少し離れた程度（GPS の揺れ）では抜けたとみなさない
      a.update([zone('a', 144.0, 200), zone('b', 144.0125, 1200)], 5000, now: t0);
      expect(a.justExited, isFalse);
      a.update([zone('a', 144.0, 400), zone('b', 144.0125, 1400)], 5000, now: t0);
      expect(a.justExited, isTrue);
      expect(a.currentStretch, isNull);
      a.update([zone('a', 144.0, 600), zone('b', 144.0125, 1600)], 5000, now: t0);
      expect(a.justExited, isFalse);
    });

    test('前回より危険度が高い区間の手前2kmまで来たら間隔を待たずに通知する', () {
      const gap = Duration(minutes: 10);
      final soon = t0.add(const Duration(minutes: 1));
      final higher = zone('b', 144.1, 1500, level: RiskLevel.veryHigh);

      final a = ApproachAlerter();
      a.update([zone('a', 144.0, 1000)], 5000, now: t0, minInterval: gap);
      // 手前 3km ではまだ待つ
      expect(
          a.update([zone('b', 144.1, 3000, level: RiskLevel.veryHigh)], 5000,
              now: soon, minInterval: gap),
          isEmpty);
      expect(a.update([higher], 5000, now: soon, minInterval: gap), hasLength(1));

      final strict = ApproachAlerter(levelUpBypassesInterval: false);
      strict.update([zone('a', 144.0, 1000)], 5000, now: t0, minInterval: gap);
      expect(strict.update([higher], 5000, now: soon, minInterval: gap), isEmpty);
    });
  });

  test('距離計算', () {
    // 緯度1度 ≒ 111km
    expect(distanceMeters(43, 144, 44, 144), closeTo(111195, 200));
  });

  test('通知距離の入力', () {
    expect(SettingsStore.parseKm('3.5'), 3.5);
    expect(SettingsStore.parseKm('2,5'), 2.5);
    expect(SettingsStore.parseKm('0'), isNull);
    expect(SettingsStore.parseKm('abc'), isNull);
    expect(SettingsStore.parseKm('100'), isNull);
    expect(formatKm(5), '5km');
    expect(formatKm(2.5), '2.5km');
  });

  test('アメダス：最寄りの観測所を選び、欠けた要素は近くの別観測所で補う', () {
    final stations = WeatherService.parseStations({
      'near': {'kjName': '近い', 'lat': [43, 0.0], 'lon': [144, 0.0]},
      'vis': {'kjName': '視程あり', 'lat': [43, 6.0], 'lon': [144, 0.0]},
      'far': {'kjName': '遠い', 'lat': [45, 0.0], 'lon': [144, 0.0]},
    });
    final map = {
      'near': {'temp': [-1.0, 0], 'precipitation1h': [0.5, 0]},
      'vis': {'visibility': [800.0, 0], 'precipitation1h': [0.0, 0]},
      'far': {'visibility': [20000.0, 0]},
    };
    final obs = AmedasObservations.fromMap(stations, map, DateTime(2026));
    final w = ZoneWeather(obs, StationIndex(stations)).at(43.0, 144.0)!;
    expect(w.stationName, '近い');
    expect(w.tempC, -1.0);
    expect(w.precip1hMm, 0.5);
    expect(w.visibilityM, 800.0);
    expect(w.condition, WeatherCondition.fog);
  });

  test('3次メッシュコードから範囲を求める', () {
    // 札幌駅付近（43.0687, 141.3508）は 64414288
    final b = MeshBounds.fromCode('64414288')!;
    expect(b.south, closeTo(43.0667, 1e-3));
    expect(b.west, closeTo(141.35, 1e-9));
    expect(43.0687, inInclusiveRange(b.south, b.north));
    expect(141.3508, inInclusiveRange(b.west, b.east));
    expect(MeshBounds.fromCode('r44-kushiro'), isNull);
  });

  test('同梱データが読め、各区域のメッシュに中心点が入る', () {
    final j = jsonDecode(File('assets/data/zones.json').readAsStringSync());
    final d = ZoneDataset.fromJson(j as Map<String, dynamic>);
    expect(d.zones, isNotEmpty);
    expect(d.isSample, isFalse); // 国交省ロードキルデータから生成したもの
    expect(d.baselineRate, isNotNull);
    for (final z in d.zones) {
      final b = MeshBounds.fromCode(z.id)!;
      const eps = 1e-5; // 座標は小数5桁に丸めてある
      expect(z.lat, inInclusiveRange(b.south - eps, b.north + eps), reason: z.id);
      expect(z.lon, inInclusiveRange(b.west - eps, b.east + eps), reason: z.id);
    }
  });

  for (final mode in HeatmapMode.values) {
    testWidgets('ヒートマップ（${mode.name}）を描ける', (tester) async {
      final j = jsonDecode(File('assets/data/zones.json').readAsStringSync());
      final d = ZoneDataset.fromJson(j as Map<String, dynamic>);
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterMap(
          options: const MapOptions(initialCenter: LatLng(43.4, 143.0), initialZoom: 6.3),
          children: [
            HeatmapLayer(
              points: [
                for (final z in d.zones)
                  HeatPoint(LatLng(z.lat, z.lon),
                      mode == HeatmapMode.density ? z.kills.toDouble() : (z.kills % 3).toDouble()),
              ],
              mode: mode,
              colors: const [Color(0xFFF9A825), Color(0xFFEF6C00), Color(0xFFC62828)],
              minRadiusM: 700,
            ),
          ],
        ),
      ));
      await tester.pump();
      expect(find.byType(HeatmapLayer), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('設定画面で通知の間隔と区間を抜けたときの通知を変えられる', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsStore.load();
    final monitor = DriveMonitor(data: _dataset(), settings: settings, alerts: AlertService(), location: LocationService(source: FakeLocationSource()));
    addTearDown(monitor.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      home: Scaffold(body: SettingsScreen(monitor: monitor)),
    ));
    expect(settings.alertIntervalMin, SettingsStore.defaultIntervalMin);
    expect(settings.notifyOnExit, isTrue);

    // 選択肢は折りたたまれているので、見出し行をタップして開いてから選ぶ
    await tester.tap(find.text('通知の間隔'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('最短 5分ごと'));
    await tester.pumpAndSettle();
    expect(settings.alertIntervalMin, 5);
    expect(settings.alertInterval, const Duration(minutes: 5));

    Finder switchIn(String title) => find.descendant(
          of: find.ancestor(of: find.text(title), matching: find.byType(InkWell)).first,
          matching: find.byType(Switch),
        );

    await tester.tap(switchIn('危険区間を抜けたら知らせる'));
    await tester.pump();
    expect(settings.notifyOnExit, isFalse);

    // 通知音（#42）：音声ファイルがなければ標準の音、オフにすると「鳴らさない」と表示する
    expect(settings.notifySound, isTrue);
    expect(find.text('端末の標準の通知音'), findsOneWidget);
    await tester.tap(switchIn('通知音を鳴らす'));
    await tester.pump();
    expect(settings.notifySound, isFalse);
    expect(monitor.alerts.isSoundEnabled(), isFalse);
    expect(find.text('鳴らさない'), findsOneWidget);
    expect(find.text('通知のテスト再生'), findsOneWidget);
  });

  group('設定画面の折りたたみ', () {
    Future<SettingsStore> pumpSettings(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final settings = await SettingsStore.load();
      final monitor = DriveMonitor(data: _dataset(), settings: settings, alerts: AlertService(), location: LocationService(source: FakeLocationSource()));
      addTearDown(monitor.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: SettingsScreen(monitor: monitor)),
      ));
      return settings;
    }

    testWidgets('初期状態では閉じていて、現在の設定値を見出しに出す', (tester) async {
      final settings = await pumpSettings(tester);
      expect(find.text('通知距離'), findsOneWidget);
      expect(find.text('通知の間隔'), findsOneWidget);
      // 現在値は見出しの1か所だけに出て、選択肢は出ていない
      expect(find.text('${formatKm(settings.notifyDistanceKm)}前'), findsOneWidget);
      expect(find.text('距離を入力'), findsNothing);
      expect(find.text('最短 ${settings.alertIntervalMin}分ごと'), findsOneWidget);
      expect(find.text('制限なし'), findsNothing);
      expect(find.textContaining('続いている危険区域'), findsNothing);
    });

    testWidgets('通知距離：矢印で開閉し、選んでも開いたまま', (tester) async {
      final settings = await pumpSettings(tester);
      final arrow = find.byIcon(Icons.expand_more).first;
      await tester.tap(arrow);
      await tester.pumpAndSettle();
      expect(find.text('距離を入力'), findsOneWidget);
      for (final km in SettingsStore.presetsKm) {
        expect(find.text('${formatKm(km)}前'), findsWidgets);
      }

      final other = SettingsStore.presetsKm.firstWhere((km) => km != settings.notifyDistanceKm);
      await tester.tap(find.text('${formatKm(other)}前').last);
      await tester.pumpAndSettle();
      expect(settings.notifyDistanceKm, other);
      // 選んでも閉じず、見出しにも新しい値が出る（見出しと選択肢の2か所）
      expect(find.text('距離を入力'), findsOneWidget);
      expect(find.text('${formatKm(other)}前'), findsNWidgets(2));

      await tester.tap(arrow);
      await tester.pumpAndSettle();
      expect(find.text('距離を入力'), findsNothing);
      expect(find.text('${formatKm(other)}前'), findsOneWidget);
    });

    testWidgets('通知距離：「距離を入力」は開いたままにして入力でき、見出しに距離を出す', (tester) async {
      final settings = await pumpSettings(tester);
      await tester.tap(find.text('通知距離'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('距離を入力'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      await tester.enterText(find.byType(TextField), '2.5');
      await tester.pumpAndSettle();
      expect(settings.notifyDistanceKm, 2.5);
      expect(find.text('距離を入力'), findsOneWidget);
      expect(find.text('2.5km'), findsOneWidget);

      await tester.tap(find.text('通知距離'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('2.5km'), findsOneWidget);
    });

    testWidgets('通知の間隔：開くと補足も出て、選んでも開いたまま', (tester) async {
      final settings = await pumpSettings(tester);
      final arrow = find.byIcon(Icons.expand_more).last;
      await tester.tap(arrow);
      await tester.pumpAndSettle();
      expect(find.text('制限なし'), findsOneWidget);
      expect(find.textContaining('続いている危険区域'), findsOneWidget);

      await tester.tap(find.text('制限なし'));
      await tester.pumpAndSettle();
      expect(settings.alertIntervalMin, 0);
      // 選んでも閉じない（見出しの現在値と選択肢の2か所）
      expect(find.text('制限なし'), findsNWidgets(2));
      expect(find.text('最短 3分ごと'), findsOneWidget);

      await tester.tap(arrow);
      await tester.pumpAndSettle();
      expect(find.text('制限なし'), findsOneWidget); // 見出しの現在値
      expect(find.textContaining('続いている危険区域'), findsNothing);
      expect(find.text('最短 3分ごと'), findsNothing);
    });
  });
}
