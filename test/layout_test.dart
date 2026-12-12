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
import 'package:shikadoko/services/approach_alerter.dart';
import 'package:shikadoko/services/caution_time.dart';
import 'package:shikadoko/services/drive_monitor.dart';
import 'package:shikadoko/services/location_service.dart';
import 'package:shikadoko/services/risk_engine.dart';
import 'package:shikadoko/services/settings_store.dart';
import 'package:shikadoko/services/weather_preview.dart';
import 'package:shikadoko/ui/theme.dart';
import 'package:shikadoko/ui/widgets.dart';

import 'support/fake_location.dart';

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
  return DriveMonitor(data: _dataset(), settings: settings, alerts: AlertService(), location: LocationService(source: FakeLocationSource()));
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

      testWidgets('マップの凡例・現在地ボタン・出典が、縦は最下部の1行に、横は左側にまとまる', (tester) async {
        _setView(tester, device);
        final m = await _monitor();
        addTearDown(m.dispose);
        await tester.pumpWidget(ShikadokoApp(monitor: m));
        await tester.tap(find.text('マップ').last);
        await tester.pump();
        final (size, insets) = device;
        final landscape = size.width > size.height;
        final safeLeft = insets.left, safeRight = size.width - insets.right;
        for (final tab in ['危険度', '事故件数', 'カメラ']) {
          await tester.tap(find.text(tab).first);
          await tester.pump();
          expect(tester.takeException(), isNull, reason: tab);

          final header = tester.getRect(find.ancestor(of: find.text('衝突多発マップ'), matching: find.byType(MapPanel)));
          final legend = tester.getRect(find.byKey(const ValueKey('map-legend')));
          final locate = tester.getRect(find.byTooltip('現在地を中央に表示'));
          final attribution = tester.getRect(find.ancestor(
              of: find.text('© OpenStreetMap contributors'), matching: find.byType(Container)).first);
          final nav = tester.getRect(find.byType(NavigationBar));
          final why = '$tab legend $legend locate $locate attribution $attribution header $header nav $nav';

          // どれも画面の左右の安全な範囲内で、ナビゲーションバーより上
          for (final r in [header, legend, locate, attribution]) {
            expect(r.left, greaterThanOrEqualTo(safeLeft), reason: why);
            expect(r.right, lessThanOrEqualTo(safeRight), reason: why);
            expect(r.bottom, lessThanOrEqualTo(nav.top), reason: why);
          }
          expect(legend.top, greaterThanOrEqualTo(header.bottom), reason: why);
          expect(locate.left, greaterThanOrEqualTo(legend.right), reason: why);

          if (!landscape) {
            // 縦：凡例・現在地ボタン・出典の下端を揃え、出典は現在地ボタンの右
            expect(find.byKey(const ValueKey('map-side-panel')), findsNothing);
            expect(locate.bottom, moreOrLessEquals(legend.bottom), reason: why);
            expect(attribution.bottom, moreOrLessEquals(legend.bottom), reason: why);
            expect(attribution.left, greaterThanOrEqualTo(locate.right), reason: why);
            expect(nav.top - legend.bottom, lessThanOrEqualTo(20), reason: why);
            continue;
          }
          // 横：左のパネルに 見出し → 凡例と現在地ボタン → 出典（左下）の順。右の地図にはかからない
          final panel = tester.getRect(find.byKey(const ValueKey('map-side-panel')));
          expect(panel.right, lessThanOrEqualTo(safeLeft + (safeRight - safeLeft) / 2), reason: why);
          for (final r in [header, legend, locate, attribution]) {
            expect(r.left, greaterThanOrEqualTo(panel.left - 0.01), reason: why);
            expect(r.right, lessThanOrEqualTo(panel.right + 0.01), reason: why);
          }
          expect(header.left, moreOrLessEquals(panel.left), reason: why);
          expect(locate.right, moreOrLessEquals(panel.right), reason: why);
          expect(attribution.left, moreOrLessEquals(panel.left), reason: why);
          expect(attribution.bottom, moreOrLessEquals(panel.bottom), reason: why);
          expect(attribution.top, greaterThanOrEqualTo(math.max(legend.bottom, locate.bottom)), reason: why);
          expect(nav.top - attribution.bottom, lessThanOrEqualTo(20), reason: why);
        }
      });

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

      testWidgets('走行画面に警戒時間帯・警告・気象エラーが全部出ても、どの天気でもはみ出さず、横向きは左の縦長パネルにまとまる', (tester) async {
        _setView(tester, device);
        final m = await _monitor();
        addTearDown(m.dispose);
        final now = DateTime.now();
        m.debugCaution = CautionPeriod(
          start: now.subtract(const Duration(hours: 2)),
          sunset: now.subtract(const Duration(hours: 1)),
          sunrise: now.add(const Duration(hours: 8)),
        );
        final zone = _dataset().zones.first;
        m.approaches = [
          ZoneApproach(
            risk: ZoneRisk(zone: zone, score: 4, level: RiskLevel.veryHigh, monthFactor: 1, weatherFactor: 1),
            distanceToEdgeM: 800,
          ),
        ];
        m.weatherError = '気象データを取得できません（気象なしで判定中）';
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: DriveScreen(monitor: m),
          ),
        );
        final (size, insets) = device;
        final landscape = size.width > size.height;
        final safe = Rect.fromLTRB(insets.left, insets.top, size.width - insets.right, size.height - insets.bottom);

        // 警告は出た直後の大きい表示と、時間がたって小さくなった表示の両方
        for (final alertAt in [now, null]) {
          m.lastAlertAt = alertAt;
          for (final preset in <WeatherPreset?>[null, ...WeatherPreset.values]) {
            m.weatherPreview.value = preset;
            await tester.pump();
            final why = '$preset / alert: ${alertAt != null}';
            expect(tester.takeException(), isNull, reason: why);

            final card = tester.getRect(find.ancestor(of: find.text('現在地を取得中…'), matching: find.byType(MapPanel)).first);
            final caution = tester.getRect(find.ancestor(of: find.textContaining('シカが出やすい時間帯'), matching: find.byType(MapPanel)).first);
            final alert = tester.getRect(find.ancestor(of: find.textContaining('鹿に注意'), matching: find.byType(AnimatedContainer)).first);
            final stop = tester.getRect(find.ancestor(of: find.text('走行終了'), matching: find.byType(Material)).first);
            final attribution = tester.getRect(find.text('© OpenStreetMap contributors'));
            final side = find.byKey(const ValueKey('drive-side-panel'));

            // 上から 距離のカード → 警戒時間帯 → 警告 の順
            expect(card.bottom, lessThanOrEqualTo(caution.top), reason: why);
            expect(caution.bottom, lessThanOrEqualTo(alert.top), reason: why);
            for (final r in [stop, attribution]) {
              expect(safe.contains(r.topLeft) && safe.contains(r.bottomRight), isTrue, reason: '$why $r / safe $safe');
            }
            if (!landscape) {
              // 縦向きは従来どおり：上にカード、下に画面幅いっぱいの走行終了
              expect(side, findsNothing);
              expect(stop.width, moreOrLessEquals(size.width - 28), reason: why);
              expect(alert.bottom, lessThanOrEqualTo(stop.top), reason: why);
              continue;
            }
            // 横向きは左の縦長パネル（SafeArea の内側、幅 300〜360）にまとめる
            expect(side, findsOneWidget);
            final panel = tester.getRect(side);
            expect(panel.left, moreOrLessEquals(safe.left + 10), reason: why);
            expect(panel.width, inInclusiveRange(300, 360), reason: why);
            expect(panel.width / size.width, inInclusiveRange(0.30, 0.42), reason: why);
            expect(panel.top, moreOrLessEquals(safe.top + 10), reason: why);
            expect(panel.bottom, moreOrLessEquals(safe.bottom - 10), reason: why);
            // 上のカードは見えている範囲ではパネルの幅に収まる（はみ出した分はパネル内でスクロール）
            for (final r in [card, caution, alert]) {
              expect(r.left, moreOrLessEquals(panel.left), reason: '$why $r / panel $panel');
              expect(r.right, moreOrLessEquals(panel.right), reason: '$why $r / panel $panel');
            }
            // 走行終了はパネルの下端に、パネルと同じ幅で置く
            expect(stop.left, moreOrLessEquals(panel.left), reason: why);
            expect(stop.right, moreOrLessEquals(panel.right), reason: why);
            expect(stop.bottom, moreOrLessEquals(panel.bottom), reason: why);
            // 出典は右の地図側の右下に置き、パネルと重ならない
            expect(attribution.left, greaterThan(panel.right), reason: why);
            expect(attribution.right, moreOrLessEquals(safe.right - 16), reason: why); // 出典の枠の内側の余白 6
          }
        }
        m.lastAlertAt = null;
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
