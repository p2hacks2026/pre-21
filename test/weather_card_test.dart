// ホームの天気カードが、天気ごとに見た目を切り替えること（#41）。
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shikadoko/main.dart';
import 'package:shikadoko/models/weather.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/screens/home_screen.dart';
import 'package:shikadoko/services/alert_service.dart';
import 'package:shikadoko/services/drive_monitor.dart';
import 'package:shikadoko/services/location_service.dart';
import 'package:shikadoko/services/settings_store.dart';
import 'package:shikadoko/services/weather_preview.dart';
import 'package:shikadoko/services/weather_service.dart';
import 'package:shikadoko/ui/weather_art.dart';

import 'support/fake_location.dart';

WeatherSnapshot _at(int hour, {double precip = 0, double? sun}) => WeatherSnapshot(
      observedAt: DateTime(2026, 12, 12, hour),
      stationName: 'テスト',
      stationDistanceKm: 1,
      tempC: 3,
      precip1hMm: precip,
      sunshine1hH: sun,
    );

Future<DriveMonitor> _monitor() async {
  SharedPreferences.setMockInitialValues({});
  final settings = await SettingsStore.load();
  return DriveMonitor(
    data: ZoneDataset(
      isSample: true,
      period: '2019-2024',
      years: 6,
      baselineRate: 19.8,
      monthWeights: List.generate(12, (m) => 1.0),
      zones: const [],
    ),
    settings: settings,
    alerts: AlertService(),
    location: LocationService(source: FakeLocationSource()),
  );
}

void main() {
  group('晴れと曇り', () {
    test('昼は日照時間で晴れ・曇りを見分ける', () {
      expect(_at(12, sun: 0.8).condition, WeatherCondition.clear);
      expect(_at(12, sun: 0.8).conditionLabel, '晴れ');
      expect(_at(12, sun: 0.0).condition, WeatherCondition.cloudy);
      expect(_at(12, sun: 0.0).conditionLabel, '曇り');
    });

    test('夜や日照の観測がないときは「降水なし」とし、曇りと決めつけない', () {
      expect(_at(21, sun: 0.0).condition, WeatherCondition.clear);
      expect(_at(21, sun: 0.0).conditionLabel, '降水なし');
      expect(_at(12).conditionLabel, '降水なし');
    });

    test('降水があれば日照によらず雨', () {
      expect(_at(12, precip: 2, sun: 0.9).condition, WeatherCondition.rain);
    });

    test('アメダスの日照時間を近くの観測所から取る', () {
      final stations = WeatherService.parseStations({
        'a': {'kjName': 'A', 'lat': [43, 0.0], 'lon': [144, 0.0]},
        'b': {'kjName': 'B', 'lat': [43, 3.0], 'lon': [144, 0.0]},
      });
      final obs = AmedasObservations.fromMap(
        stations,
        {
          'a': {'temp': [5.0, 0], 'precipitation1h': [0.0, 0]},
          'b': {'sun1h': [0.0, 0]},
        },
        DateTime(2026, 12, 12, 12),
      );
      final w = ZoneWeather(obs, StationIndex(stations)).at(43.0, 144.0)!;
      expect(w.sunshine1hH, 0.0);
      expect(w.condition, WeatherCondition.cloudy);
    });
  });

  test('天気から描き分ける場面を決める', () {
    expect(WeatherScene.of(null, night: false), WeatherScene.waiting);
    expect(WeatherScene.of(_at(12, sun: 1), night: false), WeatherScene.sunny);
    expect(WeatherScene.of(_at(21, sun: 0), night: true), WeatherScene.clearNight);
    for (final p in WeatherPreset.values) {
      final scene = WeatherScene.of(p.snapshot(DateTime(2026, 12, 12)), night: p.night);
      expect(scene.name, p == WeatherPreset.waiting ? 'waiting' : p.name, reason: '$p');
    }
  });

  test('日の出・日の入りの目安で昼夜を分ける', () {
    expect(isNightAt(DateTime(2026, 12, 12, 12)), isFalse);
    expect(isNightAt(DateTime(2026, 12, 12, 17)), isTrue);
    expect(isNightAt(DateTime(2026, 6, 21, 18)), isFalse);
  });

  test('長押しで プレビュー → … → 未取得 → 実際の天気 と一巡する', () {
    WeatherPreset? p;
    final seen = <WeatherPreset?>[];
    for (var i = 0; i <= WeatherPreset.values.length; i++) {
      p = WeatherPreset.next(p);
      seen.add(p);
    }
    expect(seen, [...WeatherPreset.values, null]);
  });

  for (final dark in [false, true]) {
    testWidgets('${dark ? 'ダーク' : 'ライト'}：天気ごとのカードを描いてもエラーが出ない', (tester) async {
      final m = await _monitor();
      addTearDown(m.dispose);
      await m.settings.setDarkTheme(dark);
      await tester.pumpWidget(ShikadokoApp(monitor: m));
      expect(find.text(waitingWeatherText), findsOneWidget);

      for (final p in WeatherPreset.values) {
        m.weatherPreview.value = p;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.takeException(), isNull, reason: '$p');
        expect(find.text('プレビュー'), findsOneWidget);
        final label = p.snapshot(DateTime.now())?.conditionLabel;
        if (label != null) expect(find.text(label), findsOneWidget, reason: '$p');
      }

      m.weatherPreview.value = null;
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text('プレビュー'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  group('今日の注意度のプレビュー', () {
    test('月係数から段階を決める', () {
      expect(CautionLevel.of(0.5), CautionLevel.low);
      expect(CautionLevel.of(1.0), CautionLevel.medium);
      expect(CautionLevel.of(1.49), CautionLevel.medium);
      expect(CautionLevel.of(1.5), CautionLevel.high);
      for (final l in CautionLevel.values) {
        expect(CautionLevel.of(l.sampleWeight), l, reason: '見本の係数は自分の段階に入る');
      }
    });

    test('長押しで 低 → 中 → 高 → 実際の判定 と一巡する', () {
      CautionLevel? l;
      final seen = <CautionLevel?>[];
      for (var i = 0; i <= CautionLevel.values.length; i++) {
        l = CautionLevel.next(l);
        seen.add(l);
      }
      expect(seen, [CautionLevel.low, CautionLevel.medium, CautionLevel.high, null]);
    });

    for (final dark in [false, true]) {
      testWidgets('${dark ? 'ダーク' : 'ライト'}：カードを長押しすると段階が切り替わり、判定には影響しない',
          (tester) async {
        final m = await _monitor(); // 月係数はすべて 1.0（実際の判定は「中」）
        addTearDown(m.dispose);
        await m.settings.setDarkTheme(dark);
        await tester.pumpWidget(ShikadokoApp(monitor: m));
        final title = find.text('今日の注意度');
        await tester.ensureVisible(title);
        expect(find.text('中'), findsOneWidget);
        expect(find.text('プレビュー'), findsNothing);
        final risksBefore = m.approaches;

        BoxDecoration cardDecoration() =>
            tester.widget<AnimatedContainer>(find.byKey(const ValueKey('caution-card'))).decoration! as BoxDecoration;
        final backgrounds = <String, (List<Color>, Color)>{};
        final heights = <double>{tester.getSize(find.byKey(const ValueKey('caution-card'))).height};
        for (final expected in ['低', '中', '高']) {
          await tester.longPress(title);
          await tester.pump(const Duration(milliseconds: 500));
          expect(tester.takeException(), isNull, reason: expected);
          expect(find.text(expected), findsOneWidget, reason: expected);
          expect(find.text('プレビュー'), findsOneWidget, reason: expected);
          final d = cardDecoration();
          backgrounds[expected] = ((d.gradient! as LinearGradient).colors, (d.border! as Border).top.color);
          heights.add(tester.getSize(find.byKey(const ValueKey('caution-card'))).height);
        }
        // どの段階でもカードの高さが同じ（切り替えてもガタつかない）
        expect(heights, hasLength(1), reason: '$heights');
        // 段階ごとにカード全体の背景（グラデーション）と枠線の色が変わる
        expect(backgrounds['低']!.$1, isNot(backgrounds['中']!.$1));
        expect(backgrounds['高']!.$1, isNot(backgrounds['中']!.$1));
        expect(backgrounds['低']!.$1, isNot(backgrounds['高']!.$1));
        expect({for (final b in backgrounds.values) b.$2}.length, 3);
        expect(m.cautionPreview.value, CautionLevel.high);
        expect(find.textContaining('年平均の1.8倍。鹿が特に多い時期です'), findsOneWidget);
        expect(m.data.monthWeights, everyElement(1.0));
        expect(m.approaches, same(risksBefore));

        await tester.longPress(title);
        await tester.pump(const Duration(milliseconds: 500));
        expect(m.cautionPreview.value, isNull);
        expect(find.text('中'), findsOneWidget);
        expect(find.text('プレビュー'), findsNothing);
        expect(find.textContaining('年平均の1.0倍。日没前後は鹿が道路に出やすくなります'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });
}
