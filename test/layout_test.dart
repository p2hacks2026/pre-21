// 実機（Pixel 10 相当）の縦横サイズで各画面を描き、はみ出し（RenderFlex overflow）が
// 起きないことを確かめる（#40）。
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shikadoko/main.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/screens/drive_screen.dart';
import 'package:shikadoko/screens/help_screen.dart';
import 'package:shikadoko/screens/sources_screen.dart';
import 'package:shikadoko/services/alert_service.dart';
import 'package:shikadoko/services/drive_monitor.dart';
import 'package:shikadoko/services/settings_store.dart';
import 'package:shikadoko/services/weather_preview.dart';
import 'package:shikadoko/ui/theme.dart';
import 'package:shikadoko/ui/widgets.dart';

ZoneDataset _dataset() => ZoneDataset(
  isSample: true,
  period: '2019-2024',
  years: 6,
  baselineRate: 19.8,
  monthWeights: List.generate(12, (m) => 1.0),
  zones: [RiskZone(id: '64441234', name: 'A', lat: 43.0, lon: 144.0, radiusM: 700, kills: 10, rateRatio: 4)],
);

/// 論理サイズ（dp）と、ステータスバー・ナビゲーションバーのインセット。
const _portrait = (Size(412, 915), EdgeInsets.only(top: 24, bottom: 48));
const _landscape = (Size(915, 412), EdgeInsets.only(top: 24, bottom: 24));

/// 3ボタンナビゲーションで横向きにすると、操作ボタンが画面の左右どちらかの端に出る（#48）。
const _landscapeNavLeft = (Size(915, 412), EdgeInsets.only(left: 48, top: 24));
const _landscapeNavRight = (Size(915, 412), EdgeInsets.only(right: 48, top: 24));

Future<DriveMonitor> _monitor() async {
  SharedPreferences.setMockInitialValues({});
  final settings = await SettingsStore.load();
  return DriveMonitor(data: _dataset(), settings: settings, alerts: AlertService());
}

void _setView(WidgetTester tester, (Size, EdgeInsets) device) {
  final (size, insets) = device;
  const dpr = 2.625;
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = size * dpr;
  tester.view.padding = FakeViewPadding(
    left: insets.left * dpr,
    top: insets.top * dpr,
    right: insets.right * dpr,
    bottom: insets.bottom * dpr,
  );
  tester.view.viewPadding = tester.view.padding;
  addTearDown(tester.view.reset);
}

/// テスト既定の代替フォントではなく、同梱の Noto Sans JP の実際の字幅・行の高さで測る。
Future<void> _loadAppFont() async {
  final loader = FontLoader(appFontFamily);
  for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    final bytes = File('assets/fonts/NotoSansJP-$w.ttf').readAsBytesSync();
    loader.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
}

void main() {
  setUpAll(_loadAppFont);

  for (final (name, device) in [
    ('縦', _portrait),
    ('横', _landscape),
    ('横・ナビ左', _landscapeNavLeft),
    ('横・ナビ右', _landscapeNavRight),
  ]) {
    group('$name画面', () {
      for (final tab in ['ホーム', 'マップ', '設定']) {
        testWidgets('$tab タブがはみ出さない', (tester) async {
          _setView(tester, device);
          final m = await _monitor();
          addTearDown(m.dispose);
          await tester.pumpWidget(ShikadokoApp(monitor: m));
          await tester.tap(find.text(tab).last);
          await tester.pump();
          expect(tester.takeException(), isNull);
        });
      }

      testWidgets('選択中タブのインジケーターがナビゲーションバーの枠内に収まる', (tester) async {
        _setView(tester, device);
        final m = await _monitor();
        addTearDown(m.dispose);
        await tester.pumpWidget(ShikadokoApp(monitor: m));
        await tester.pumpAndSettle();
        final bar = tester.getRect(find.byType(NavigationBar));
        for (final e in find.byType(NavigationIndicator).evaluate()) {
          final r = tester.getRect(find.byWidget(e.widget));
          expect(r.top, greaterThanOrEqualTo(bar.top + 4), reason: 'indicator $r / bar $bar');
          expect(r.bottom, lessThanOrEqualTo(bar.bottom), reason: 'indicator $r / bar $bar');
        }
      });

      testWidgets('走行画面がはみ出さない', (tester) async {
        _setView(tester, device);
        final m = await _monitor();
        addTearDown(m.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: DriveScreen(monitor: m),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      });

      testWidgets('走行画面の上部カード右上に天気アイコンが大きく収まり、どの天気でもカードの高さが変わらない', (tester) async {
        _setView(tester, device);
        final m = await _monitor();
        addTearDown(m.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: DriveScreen(monitor: m),
          ),
        );
        final (size, insets) = device;
        final landscape = size.width > size.height;
        // アイコンの最大の大きさ（66:52 の絵を縦は幅 72、横は幅 56 まで広げる）
        final maxW = landscape ? 56.0 : 72.0;
        final maxH = maxW * 52 / 66;
        final safe = Rect.fromLTRB(insets.left, insets.top, size.width - insets.right, size.height - insets.bottom);

        // 文字の列が低いカード（見出しと説明だけ）と、行が増えて高いカードの両方で確かめる
        for (final error in [null, '気象データを取得できません（気象なしで判定中）']) {
          m.weatherError = error;
          double? panelHeight;
          // null は実際の天気（テストでは未取得）
          for (final preset in <WeatherPreset?>[null, ...WeatherPreset.values]) {
            m.weatherPreview.value = preset;
            await tester.pump();
            final why = '$preset / error: ${error != null}';
            expect(tester.takeException(), isNull, reason: why);

            final icon = find.byWidgetPredicate(
                (w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('drive-weather-'));
            expect(icon, findsOneWidget, reason: why);
            final scene = (tester.widget(icon).key! as ValueKey<String>).value;
            final expected = switch (preset) {
              null || WeatherPreset.waiting => 'waiting',
              _ => preset.name,
            };
            expect(scene, 'drive-weather-$expected');

            final panel = find.ancestor(of: icon, matching: find.byType(MapPanel)).first;
            final p = tester.getRect(panel);
            final r = tester.getRect(icon);
            // カードの内側（余白は左右 16・上下 14、枠線 1）の右上に置き、システムのナビゲーションバーにかからない
            final inner = Rect.fromLTRB(p.left + 17, p.top + 15, p.right - 17, p.bottom - 15);
            expect(r.right, moreOrLessEquals(inner.right), reason: '$why icon $r / panel $p');
            expect(r.top, moreOrLessEquals(inner.top), reason: '$why icon $r / panel $p');
            expect(r.bottom, lessThanOrEqualTo(inner.bottom + 0.01), reason: '$why icon $r / panel $p');
            expect(safe.contains(r.topLeft) && safe.contains(r.bottomRight), isTrue, reason: '$why icon $r / safe $safe');
            // 内側の高さいっぱい（最大の大きさまで）に描く
            expect(r.height, moreOrLessEquals(math.min(inner.height, maxH)), reason: '$why icon $r / panel $p');
            expect(r.width, lessThanOrEqualTo(maxW + 0.01), reason: '$why icon $r');
            if (error != null) {
              // 文字の列が高ければ最大の大きさになる
              expect(r.width, moreOrLessEquals(maxW), reason: '$why icon $r');
            }
            // カードの文字とは重ならない
            for (final e in find.descendant(of: panel, matching: find.byType(Text)).evaluate()) {
              final t = tester.getRect(find.byWidget(e.widget));
              expect(t.overlaps(r), isFalse, reason: '$why text $t / icon $r');
            }
            // 天気を変えてもカードの高さは同じ
            panelHeight ??= p.height;
            expect(p.height, panelHeight, reason: why);
          }
        }
      });

      testWidgets('説明画面の最後の行がナビゲーションバーに隠れない', (tester) async {
        _setView(tester, device);
        final data = _dataset();
        for (final page in [HelpScreen(data: data), SourcesScreen(isSample: data.isSample)]) {
          await tester.pumpWidget(MaterialApp(theme: buildTheme(Brightness.light), home: page));
          final list = find.byType(Scrollable).first;
          // ListView は見えるところから組み立てるので、全体の長さは最初は見積もり。
          // 1回のスクロールでは見積もりの位置で止まることがあるので、最後に届くまで繰り返す
          final position = tester.state<ScrollableState>(list).position;
          for (var i = 0; i < 10; i++) {
            await tester.drag(list, const Offset(0, -5000));
            await tester.pumpAndSettle();
            if (position.pixels >= position.maxScrollExtent) break;
          }
          final viewBottom =
              tester.view.physicalSize.height / tester.view.devicePixelRatio -
              tester.view.padding.bottom / tester.view.devicePixelRatio;
          final texts = find.descendant(of: list, matching: find.byType(Text));
          final lastBottom = texts
              .evaluate()
              .map((e) => tester.getRect(find.byWidget(e.widget)).bottom)
              .reduce((a, b) => a > b ? a : b);
          expect(lastBottom, lessThanOrEqualTo(viewBottom), reason: '$page');
        }
      });
    });
  }

  group('横向きで端末のナビゲーションバーに隠れない（#48）', () {
    for (final (side, device) in [('左', _landscapeNavLeft), ('右', _landscapeNavRight)]) {
      testWidgets('ナビ$side：各タブの見出しがナビゲーションバーの外にある', (tester) async {
        _setView(tester, device);
        final m = await _monitor();
        addTearDown(m.dispose);
        await tester.pumpWidget(ShikadokoApp(monitor: m));
        const width = 915.0, bar = 48.0;
        for (final (tab, title) in [('ホーム', '走行前チェック'), ('マップ', '衝突多発マップ'), ('設定', '設定')]) {
          await tester.tap(find.text(tab).last);
          await tester.pump();
          final rect = tester.getRect(find.text(title).first);
          expect(rect.left, greaterThanOrEqualTo(device.$2.left > 0 ? bar : 0), reason: tab);
          expect(rect.right, lessThanOrEqualTo(device.$2.right > 0 ? width - bar : width), reason: tab);
        }
      });
    }
  });
}
