import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/zone_data.dart';
import '../services/drive_monitor.dart';
import '../services/risk_engine.dart';
import 'heatmap_layer.dart';
import 'help_screen.dart';
import 'risk_style.dart';

enum _MapView { risk, kills }

/// 地図 (F5)。危険度（通知の基準）と事故件数を切り替えて表示する。
/// 縮小時はヒートマップ、拡大すると区域（約1km四方）ごとに表示する。
class MapScreen extends StatefulWidget {
  const MapScreen({super.key, required this.monitor});

  final DriveMonitor monitor;

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  static const _hokkaido = LatLng(43.4, 143.0);

  /// これ以上拡大したら、ヒートマップをやめて区域ごとに描く。
  static const _detailZoom = 11.0;

  var _view = _MapView.risk;
  var _detail = false;

  late final List<HeatPoint> _killPoints = [
    for (final z in monitor.data.zones) HeatPoint(LatLng(z.lat, z.lon), z.kills.toDouble()),
  ];

  /// 件数は変わらないので、メッシュの四角形は一度だけ作る。
  late final List<Polygon> _killCells = [
    for (final z in widget.monitor.data.zones)
      if (MeshBounds.fromCode(z.id) case final b?)
        Polygon(
          points: [
            LatLng(b.south, b.west),
            LatLng(b.north, b.west),
            LatLng(b.north, b.east),
            LatLng(b.south, b.east),
          ],
          color: killColor(z.kills).withValues(alpha: 0.8),
        ),
  ];

  DriveMonitor get monitor => widget.monitor;

  /// 「低」は数が多く地図が埋まるので描かない。
  static final _shownLevels = RiskLevel.values.where((l) => l >= RiskLevel.medium).toList();

  void _openHelp() => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => HelpScreen(data: monitor.data)),
      );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: monitor,
      builder: (context, _) {
        final risks = monitor.currentRisks().where((r) => r.level >= RiskLevel.medium).toList()
          ..sort((a, b) => a.score.compareTo(b.score)); // 危険な区域を上に描く
        final pos = monitor.position;
        return Stack(
          children: [
            FlutterMap(
              options: MapOptions(
                initialCenter: _hokkaido,
                initialZoom: 6.3,
                onPositionChanged: (camera, _) {
                  final detail = camera.zoom >= _detailZoom;
                  if (detail != _detail) setState(() => _detail = detail);
                },
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.shikadoko',
                ),
                if (_view == _MapView.kills && !_detail)
                  HeatmapLayer(
                    points: _killPoints,
                    mode: HeatmapMode.density,
                    colors: [for (final (_, _, c) in killBins) c],
                    minRadiusM: 700,
                    minMax: 20,
                  ),
                if (_view == _MapView.kills && _detail) PolygonLayer(polygons: _killCells),
                if (_view == _MapView.risk && !_detail)
                  HeatmapLayer(
                    points: [
                      for (final r in risks)
                        HeatPoint(LatLng(r.zone.lat, r.zone.lon), (r.level.rank - RiskLevel.medium.rank).toDouble()),
                    ],
                    mode: HeatmapMode.level,
                    colors: [for (final l in _shownLevels) riskColor(l)],
                    radiusPx: 14,
                    minRadiusM: 700,
                    opacity: 0.7,
                  ),
                if (_view == _MapView.risk && _detail) ...[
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
                  ]),
                ],
                if (pos != null)
                  MarkerLayer(markers: [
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
                        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              Expanded(
                                child: SegmentedButton<_MapView>(
                                  segments: const [
                                    ButtonSegment(value: _MapView.risk, label: Text('危険度')),
                                    ButtonSegment(value: _MapView.kills, label: Text('事故件数')),
                                  ],
                                  selected: {_view},
                                  showSelectedIcon: false,
                                  onSelectionChanged: (s) => setState(() => _view = s.first),
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.help_outline),
                                tooltip: '危険度の決め方',
                                onPressed: _openHelp,
                              ),
                            ]),
                            const SizedBox(height: 6),
                            if (_view == _MapView.risk) _riskLegend(context) else _killLegend(context),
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

  Widget _riskLegend(BuildContext context) {
    final now = DateTime.now();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${now.month}/${now.day}の危険度（気象：${monitor.weather?.condition.label ?? '未取得'}）',
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 12,
          children: [
            for (final l in _shownLevels)
              _LegendItem(color: riskColor(l), label: l.label, icon: Icons.circle),
            Text('「高」以上で通知', style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        Text(
          _detail ? '区域をタップすると内訳を表示' : '拡大すると区域ごとに表示',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  Widget _killLegend(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'シカの事故件数（${_detail ? '約1km四方ごと、' : ''}${monitor.data.period.replaceAll('-', '〜')}年）',
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: 4),
        if (_detail)
          Wrap(
            spacing: 12,
            children: [
              for (final (_, label, color) in killBins) _LegendItem(color: color, label: label),
            ],
          )
        else ...[
          Row(children: [
            const Text('少ない'),
            const SizedBox(width: 6),
            Expanded(
              child: Container(
                height: 10,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(5),
                  gradient: LinearGradient(colors: [for (final (_, _, c) in killBins) c]),
                ),
              ),
            ),
            const SizedBox(width: 6),
            const Text('多い'),
            const SizedBox(width: 8),
          ]),
          Text('表示中の範囲で比べた多さ。拡大すると区域ごとの件数を表示',
              style: Theme.of(context).textTheme.bodySmall),
        ],
      ],
    );
  }

  void _showZone(BuildContext context, ZoneRisk r) {
    String f(double v) => '×${v.toStringAsFixed(2)}';
    final traffic = r.zone.traffic;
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
              Text('危険度：${r.level.label}（道内国道平均の ${r.score.toStringAsFixed(1)}倍）',
                  style: TextStyle(color: riskColor(r.level), fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text('1台あたりの衝突しやすさ：平均の ${r.zone.rateRatio?.toStringAsFixed(1) ?? '−'}倍'),
              Text('季節 ${f(r.monthFactor)} ／ 気象 ${f(r.weatherFactor)}'),
              if (traffic != null) Text('交通量：約${traffic.round()}台/日（令和3年度）'),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () {
                    Navigator.of(context).pop();
                    _openHelp();
                  },
                  child: const Text('危険度の決め方'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.color, required this.label, this.icon = Icons.square});

  final Color color;
  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Text(label),
      ]);
}
