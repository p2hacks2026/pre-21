import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/screens/map_screen.dart';
import 'package:shikadoko/services/alert_service.dart';
import 'package:shikadoko/services/drive_monitor.dart';
import 'package:shikadoko/services/location_service.dart';
import 'package:shikadoko/services/settings_store.dart';
import 'package:shikadoko/services/sightings_service.dart';
import 'package:shikadoko/ui/theme.dart';

import 'support/fake_location.dart';

Future<DriveMonitor> _monitor() async {
  SharedPreferences.setMockInitialValues({});
  final settings = await SettingsStore.load();
  final data = ZoneDataset(
    isSample: true,
    period: '2019-2024',
    years: 6,
    baselineRate: 19.8,
    monthWeights: List.generate(12, (m) => 1.0),
    zones: [
      RiskZone(
        id: '64441234',
        name: 'A',
        lat: 43.0,
        lon: 144.0,
        radiusM: 700,
        kills: 10,
        rateRatio: 4,
      ),
    ],
  );
  return DriveMonitor(data: data, settings: settings, alerts: AlertService(), location: LocationService(source: FakeLocationSource()));
}

Widget _app(DriveMonitor m, SightingsService s) => MaterialApp(
  theme: buildTheme(Brightness.light),
  home: Scaffold(
    body: MapScreen(monitor: m, sightingsService: s),
  ),
);

void main() {
  testWidgets('「カメラ」を選ぶと、サーバーの集計を読んで件数を出す', (tester) async {
    final m = await _monitor();
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'days': 90,
            'total': 5,
            'cells': [
              {'lat': 44.10417, 'lon': 142.30625, 'count': 3, 'detections': 2},
              {'lat': 42.90417, 'lon': 143.20625, 'count': 2, 'detections': 1},
            ],
          }),
        ),
        200,
      );
    });
    await tester.pumpWidget(
      _app(
        m,
        SightingsService(client: client, baseUrl: 'https://example.test'),
      ),
    );
    expect(calls, 0); // 選ぶまでは取りに行かない
    await tester.tap(find.text('カメラ'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(calls, 1);
    // 凡例の下の灰色の補足（合計の頭数など）は出さない
    expect(find.textContaining('計5頭'), findsNothing);
    expect(find.textContaining('カメラで見つけたシカ（直近90日'), findsOneWidget);
  });

  testWidgets('縦向きでも、読めたときと取れなかったときの凡例がはみ出さない', (tester) async {
    _portrait(tester);
    final m = await _monitor();
    for (final ok in [true, false]) {
      final client = MockClient(
        (_) async => ok
            ? http.Response.bytes(
                utf8.encode(
                  jsonEncode({
                    'days': 90,
                    'total': 3,
                    'cells': [
                      {
                        'lat': 44.10417,
                        'lon': 142.30625,
                        'count': 3,
                        'detections': 2,
                      },
                    ],
                  }),
                ),
                200,
              )
            : http.Response('down', 503),
      );
      await tester.pumpWidget(
        _app(
          m,
          SightingsService(client: client, baseUrl: 'https://example.test'),
        ),
      );
      await tester.tap(find.text('カメラ'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      if (ok) {
        // 読めたときは目盛りだけを出し、合計の頭数などの補足は出さない
        expect(find.text('カメラで見つけたシカの数'), findsOneWidget);
        expect(find.textContaining('計3頭'), findsNothing);
      } else {
        expect(find.text('データを取得できませんでした'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('取れなかったら、そう出して再読み込みできる', (tester) async {
    final m = await _monitor();
    final client = MockClient((_) async => http.Response('down', 503));
    await tester.pumpWidget(
      _app(
        m,
        SightingsService(client: client, baseUrl: 'https://example.test'),
      ),
    );
    await tester.tap(find.text('カメラ'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('データを取得できませんでした'), findsOneWidget);
    expect(find.text('再読み込み'), findsOneWidget);
  });
}

void _portrait(WidgetTester tester) {
  tester.view.devicePixelRatio = 2.625;
  tester.view.physicalSize = const Size(412, 915) * 2.625;
  addTearDown(tester.view.reset);
}
