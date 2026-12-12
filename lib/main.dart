import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'models/zone_data.dart';
import 'screens/drive_screen.dart';
import 'screens/home_screen.dart';
import 'screens/map_screen.dart';
import 'screens/settings_screen.dart';
import 'services/alert_service.dart';
import 'services/drive_monitor.dart';
import 'services/settings_store.dart';
import 'ui/glyphs.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['Noto Sans JP'], await rootBundle.loadString('assets/fonts/OFL.txt'));
  });
  final alerts = AlertService();
  await alerts.init();
  final settings = await SettingsStore.load();
  final data = await ZoneDataset.loadAsset();
  final monitor = DriveMonitor(data: data, settings: settings, alerts: alerts);
  runApp(ShikadokoApp(monitor: monitor));
}

class ShikadokoApp extends StatelessWidget {
  const ShikadokoApp({super.key, required this.monitor});

  final DriveMonitor monitor;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: monitor.settings,
      builder: (context, _) => MaterialApp(
        title: 'しかどこ',
        debugShowCheckedModeBanner: false,
        // 同梱フォントにない文字を端末のフォントで出すときも日本語の字形を選ばせる（#38）
        locale: const Locale('ja', 'JP'),
        supportedLocales: const [Locale('ja', 'JP')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeMode: monitor.settings.darkTheme ? ThemeMode.dark : ThemeMode.light,
        home: HomeShell(monitor: monitor),
      ),
    );
  }
}

/// ホーム・マップ・設定のタブ。走行モード中はタブを隠して走行画面だけを出す。
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.monitor});

  final DriveMonitor monitor;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;

  static const _tabs = [
    (GlyphName.home, 'ホーム'),
    (GlyphName.map, 'マップ'),
    (GlyphName.settings, '設定'),
  ];

  @override
  Widget build(BuildContext context) {
    final m = widget.monitor;
    return ListenableBuilder(
      listenable: m,
      builder: (context, _) {
        if (m.running) return DriveScreen(monitor: m);
        final c = context.shika;
        // 横向きは高さが限られるので、ヘッダーとタブを詰めて地図や本文の領域を広く取る（#48）
        final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: landscape ? 48 : 62,
            titleSpacing: landscape ? 16 : 20,
            title: const Row(children: [
              BrandMark(),
              SizedBox(width: 10),
              Text('しかどこ',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.8)),
            ]),
          ),
          // 横向きでは端末のナビゲーションバーが左右に出るので、その分を避ける（#48）。
          // マップは地図を端まで敷き、重ねるパネルだけを画面内の SafeArea で避ける。
          body: IndexedStack(
            index: _tab,
            children: [
              SafeArea(top: false, bottom: false, child: HomeScreen(monitor: m)),
              MapScreen(monitor: m),
              SafeArea(top: false, bottom: false, child: SettingsScreen(monitor: m)),
            ],
          ),
          bottomNavigationBar: DecoratedBox(
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.edge))),
            child: NavigationBar(
              // 56 まで詰めると選択中のインジケーターの上端がバーの上辺に触れ、
              // 実機の字の高さでは上の地図にはみ出す。64 にしてラベルとの間を詰め、上下に余白を残す。
              height: landscape ? 64 : null,
              labelPadding: landscape ? const EdgeInsets.only(top: 2) : null,
              selectedIndex: _tab,
              onDestinationSelected: (i) => setState(() => _tab = i),
              destinations: [
                for (final (glyph, label) in _tabs)
                  NavigationDestination(icon: Glyph(glyph, size: 21), label: label),
              ],
            ),
          ),
        );
      },
    );
  }
}
