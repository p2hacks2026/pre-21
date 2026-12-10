import 'package:flutter/material.dart';

import '../services/drive_monitor.dart';
import '../services/settings_store.dart';
import 'help_screen.dart';
import 'sources_screen.dart';

/// 設定画面：通知距離 (F2)、テスト通知、データの出典 (N6)。
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.monitor});

  final DriveMonitor monitor;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _custom;
  late bool _customSelected;
  String? _customError;

  SettingsStore get _s => widget.monitor.settings;

  @override
  void initState() {
    super.initState();
    _customSelected = !_s.isPreset;
    _custom = TextEditingController(
      text: _customSelected ? _s.notifyDistanceKm.toString() : '',
    );
  }

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  void _applyCustom() {
    final km = SettingsStore.parseKm(_custom.text);
    setState(() {
      _customError = km == null
          ? '${SettingsStore.minKm}〜${SettingsStore.maxKm.toInt()}km の数値を入力してください'
          : null;
    });
    if (km != null) _s.setNotifyDistanceKm(km);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _s,
      builder: (context, _) {
        final current = _s.notifyDistanceKm;
        // ラジオの選択値：プリセットなら km、自由入力なら -1
        final selected = _customSelected ? -1.0 : current;
        return SafeArea(
          child: ListView(
            children: [
              const ListTile(
                title: Text('通知距離'),
                subtitle: Text('危険区域にこの距離まで近づいたら通知音を鳴らします'),
              ),
              RadioGroup<double>(
                groupValue: selected,
                onChanged: (v) {
                  if (v == null) return;
                  if (v < 0) {
                    setState(() => _customSelected = true);
                    if (_custom.text.isEmpty) _custom.text = current.toString();
                    _applyCustom();
                  } else {
                    setState(() {
                      _customSelected = false;
                      _customError = null;
                    });
                    _s.setNotifyDistanceKm(v);
                  }
                },
                child: Column(
                  children: [
                    for (final km in SettingsStore.presetsKm)
                      RadioListTile<double>(value: km, title: Text(formatKm(km))),
                    const RadioListTile<double>(value: -1, title: Text('距離を入力')),
                  ],
                ),
              ),
              if (_customSelected)
                Padding(
                  padding: const EdgeInsets.fromLTRB(72, 0, 16, 8),
                  child: TextField(
                    controller: _custom,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      suffixText: 'km',
                      errorText: _customError,
                      helperText: '現在：${formatKm(current)}',
                    ),
                    onChanged: (_) => _applyCustom(),
                  ),
                ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.volume_up),
                title: const Text('通知音をテスト'),
                subtitle: const Text('マナーモードや通知の設定で音が出ないことがあります'),
                onTap: () async {
                  await widget.monitor.alerts.requestPermission();
                  await widget.monitor.alerts.test();
                },
              ),
              ListTile(
                leading: const Icon(Icons.help_outline),
                title: const Text('危険度の決め方'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => HelpScreen(data: widget.monitor.data),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.source_outlined),
                title: const Text('データの出典'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SourcesScreen(isSample: widget.monitor.data.isSample),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
