import 'package:flutter/material.dart';

import '../models/weather.dart';
import '../services/drive_monitor.dart';
import '../services/risk_engine.dart';
import '../services/settings_store.dart';
import 'risk_style.dart';

/// 走行画面。運転中に一目でわかるよう、状態を大きく色で出す。
class DriveScreen extends StatelessWidget {
  const DriveScreen({super.key, required this.monitor});

  final DriveMonitor monitor;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([monitor, monitor.settings]),
      builder: (context, _) {
        final m = monitor;
        return SafeArea(
          child: Column(
            children: [
              if (m.data.isSample) const SampleDataBanner(),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _StatusCard(monitor: m),
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 64,
                      child: m.running
                          ? FilledButton.tonalIcon(
                              onPressed: m.stop,
                              icon: const Icon(Icons.stop),
                              label: const Text('走行モードを終了', style: TextStyle(fontSize: 18)),
                            )
                          : FilledButton.icon(
                              onPressed: m.start,
                              icon: const Icon(Icons.play_arrow),
                              label: const Text('走行モードを開始', style: TextStyle(fontSize: 18)),
                            ),
                    ),
                    if (m.error != null) ...[
                      const SizedBox(height: 12),
                      Text(m.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ],
                    const SizedBox(height: 16),
                    _InfoTile(
                      icon: Icons.social_distance,
                      title: '通知距離',
                      value: formatKm(m.settings.notifyDistanceKm),
                    ),
                    _WeatherTile(monitor: m),
                    if (m.lastAlertAt != null)
                      _InfoTile(
                        icon: Icons.notifications_active,
                        title: '最後の通知（${_hm(m.lastAlertAt!)}）',
                        value: m.lastAlertText ?? '',
                      ),
                    const SizedBox(height: 8),
                    Text(
                      '走行モード中は画面を消しても、危険度「高」以上の区域に通知距離まで近づくと通知音が鳴ります。',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.monitor});

  final DriveMonitor monitor;

  @override
  Widget build(BuildContext context) {
    final m = monitor;
    final danger = m.nearestDanger;
    final Color bg;
    final String headline;
    final String sub;
    if (!m.running) {
      bg = Colors.grey.shade600;
      headline = '停止中';
      sub = '走行前に「走行モードを開始」を押してください';
    } else if (m.position == null) {
      bg = Colors.blueGrey;
      headline = '現在地を取得中…';
      sub = '';
    } else if (danger != null) {
      bg = riskColor(danger.risk.level);
      headline = 'エゾシカ注意';
      final km = danger.distanceToEdgeM / 1000;
      sub = '${danger.distanceToEdgeM < 50 ? '区域内' : 'あと ${km.toStringAsFixed(1)}km'}'
          '\n${danger.risk.zone.name}\n危険度 ${danger.risk.level.label}';
    } else {
      bg = riskColor(RiskLevel.low);
      headline = '周辺に危険区域なし';
      sub = '通知距離 ${formatKm(m.settings.notifyDistanceKm)} 以内に危険度「高」以上の区域はありません';
    }
    return Card(
      color: bg,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 20),
        child: Column(
          children: [
            Text(headline,
                style: const TextStyle(
                    color: Colors.white, fontSize: 32, fontWeight: FontWeight.bold)),
            if (sub.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(sub,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 18)),
            ],
          ],
        ),
      ),
    );
  }
}

class _WeatherTile extends StatelessWidget {
  const _WeatherTile({required this.monitor});

  final DriveMonitor monitor;

  @override
  Widget build(BuildContext context) {
    final w = monitor.weather;
    if (w == null) {
      return _InfoTile(
        icon: Icons.cloud_off,
        title: '気象（アメダス）',
        value: monitor.weatherError ??
            (monitor.running ? '取得中…' : '走行モード中に取得します'),
      );
    }
    final parts = <String>[
      w.condition.label,
      if (w.tempC != null) '${w.tempC!.toStringAsFixed(1)}℃',
      if (w.precip1hMm != null) '降水 ${w.precip1hMm!.toStringAsFixed(1)}mm/h',
      if (w.visibilityM != null) '視程 ${(w.visibilityM! / 1000).toStringAsFixed(1)}km',
    ];
    return _InfoTile(
      icon: switch (w.condition) {
        WeatherCondition.rain => Icons.umbrella,
        WeatherCondition.snow => Icons.ac_unit,
        WeatherCondition.fog => Icons.foggy,
        _ => Icons.wb_cloudy_outlined,
      },
      title: '気象（${w.stationName} ${_hm(w.observedAt)}観測）',
      value: parts.join(' / ') + (monitor.weatherError != null ? '\n${monitor.weatherError}' : ''),
    );
  }
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({required this.icon, required this.title, required this.value});

  final IconData icon;
  final String title;
  final String value;

  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon),
        title: Text(title, style: Theme.of(context).textTheme.labelMedium),
        subtitle: Text(value, style: Theme.of(context).textTheme.bodyLarge),
      );
}

String _hm(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
