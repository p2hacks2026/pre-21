import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../services/drive_monitor.dart';
import '../services/risk_engine.dart';
import 'risk_style.dart';

/// 場所ごとの危険度を地図に出す (F5)。
class MapScreen extends StatelessWidget {
  const MapScreen({super.key, required this.monitor});

  final DriveMonitor monitor;

  static const _hokkaido = LatLng(43.4, 143.0);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: monitor,
      builder: (context, _) {
        final risks = monitor.currentRisks()
          ..sort((a, b) => a.score.compareTo(b.score)); // 危険な区域を上に描く
        final pos = monitor.position;
        final now = DateTime.now();
        return Stack(
          children: [
            FlutterMap(
              options: const MapOptions(initialCenter: _hokkaido, initialZoom: 6.3),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.shikadoko',
                ),
                CircleLayer(circles: [
                  for (final r in risks)
                    CircleMarker(
                      point: LatLng(r.zone.lat, r.zone.lon),
                      radius: r.zone.radiusM,
                      useRadiusInMeter: true,
                      color: riskColor(r.level).withValues(alpha: 0.25),
                    ),
                ]),
                MarkerLayer(markers: [
                  for (final r in risks)
                    Marker(
                      point: LatLng(r.zone.lat, r.zone.lon),
                      width: 22,
                      height: 22,
                      child: GestureDetector(
                        onTap: () => _showZone(context, r),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: riskColor(r.level),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                        ),
                      ),
                    ),
                  if (pos != null)
                    Marker(
                      point: LatLng(pos.latitude, pos.longitude),
                      width: 28,
                      height: 28,
                      child: const Icon(Icons.navigation, color: Colors.blue, size: 28),
                    ),
                ]),
                SafeArea(
                  child: SimpleAttributionLayer.singleLink(text: '© OpenStreetMap contributors'),
                ),
              ],
            ),
            SafeArea(
              child: Column(
                children: [
                  if (monitor.data.isSample) const SampleDataBanner(),
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${now.month}/${now.day} ${now.hour}時台の危険度'
                              '（気象：${monitor.weather?.condition.label ?? '未取得'}）',
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 12,
                              children: [
                                for (final l in RiskLevel.values)
                                  Row(mainAxisSize: MainAxisSize.min, children: [
                                    Icon(Icons.circle, size: 12, color: riskColor(l)),
                                    const SizedBox(width: 4),
                                    Text(l.label),
                                  ]),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  void _showZone(BuildContext context, ZoneRisk r) {
    String f(double v) => '×${v.toStringAsFixed(2)}';
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(r.zone.name, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text('危険度：${r.level.label}（スコア ${r.score.toStringAsFixed(2)}）',
                  style: TextStyle(color: riskColor(r.level), fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text('ロードキル ${r.zone.kills}件（${monitor.data.period}）'),
              Text('時刻 ${f(r.hourFactor)} ／ 季節 ${f(r.monthFactor)} ／ '
                  '気象 ${f(r.weatherFactor)} ／ 交通量 ${f(r.trafficFactor)}'),
              if (r.zone.traffic == null)
                Text('※ 交通量データは未反映', style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}
