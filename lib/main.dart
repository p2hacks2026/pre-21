import 'package:flutter/material.dart';

import 'models/zone_data.dart';
import 'screens/drive_screen.dart';
import 'screens/map_screen.dart';
import 'screens/settings_screen.dart';
import 'services/alert_service.dart';
import 'services/drive_monitor.dart';
import 'services/settings_store.dart';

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
    return MaterialApp(
      title: 'しかどこ',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF8D5A2B)),
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF8D5A2B),
          brightness: Brightness.dark,
        ),
      ),
      home: HomeShell(monitor: monitor),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.monitor});

  final DriveMonitor monitor;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final m = widget.monitor;
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          DriveScreen(monitor: m),
          MapScreen(monitor: m),
          SettingsScreen(monitor: m),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.directions_car), label: '走行'),
          NavigationDestination(icon: Icon(Icons.map_outlined), label: '地図'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), label: '設定'),
        ],
      ),
    );
  }
}
