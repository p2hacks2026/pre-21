import 'package:flutter/material.dart';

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
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 62,
            titleSpacing: 20,
            title: const Row(children: [
              BrandMark(),
              SizedBox(width: 10),
              Text('しかどこ',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.8)),
            ]),
          ),
          body: IndexedStack(
            index: _tab,
            children: [
              HomeScreen(monitor: m),
              MapScreen(monitor: m),
              SettingsScreen(monitor: m),
            ],
          ),
          bottomNavigationBar: DecoratedBox(
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.edge))),
            child: NavigationBar(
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
