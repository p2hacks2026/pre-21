// 実機（Pixel 10 相当）の縦横サイズで各画面を描き、はみ出し（RenderFlex overflow）が
// 起きないことを確かめる（#40）。
import 'dart:io';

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
import 'package:shikadoko/ui/theme.dart';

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
