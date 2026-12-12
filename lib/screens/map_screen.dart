import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../models/zone_data.dart';
import '../services/drive_monitor.dart';
import '../services/risk_engine.dart';
import '../ui/glyphs.dart';
import '../ui/map_parts.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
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

  /// 「低」は数が多く地図が埋まるので描かない。
  static final _shownLevels = RiskLevel.values.where((l) => l >= RiskLevel.medium).toList();

  final _map = MapController();
  var _view = _MapView.risk;
  var _detail = false;
  Position? _lastKnown;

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

  void _openHelp() => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => HelpScreen(data: monitor.data)),
      );

  /// 現在地を中央に。走行中でなければ端末が覚えている最後の位置を使う。
  Future<void> _locate() async {
    var p = monitor.position;
    if (p == null) {
      try {
        p = await Geolocator.getLastKnownPosition();
      } catch (_) {
        p = null;
      }
    }
    if (!mounted) return;
    if (p == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('現在地がまだわかりません。走行を始めると表示します')),
      );
      return;
    }
    setState(() => _lastKnown = p);
    _map.move(LatLng(p.latitude, p.longitude), 12);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: monitor,
      builder: (context, _) {
        final risks = monitor.currentRisks().where((r) => r.level >= RiskLevel.medium).toList()
          ..sort((a, b) => a.score.compareTo(b.score)); // 危険な区域を上に描く
        final pos = monitor.position ?? _lastKnown;
        return Stack(
          children: [
            FlutterMap(
              mapController: _map,
              options: MapOptions(
                initialCenter: _hokkaido,
                initialZoom: 6.3,
                onPositionChanged: (camera, _) {
                  final detail = camera.zoom >= _detailZoom;
                  if (detail != _detail) setState(() => _detail = detail);
                },
              ),
              children: [
                baseTiles(context),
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
                        width: 48,
                        height: 48,
                        child: _ZoneDot(risk: r, onTap: () => _showZone(context, r)),
                      ),
                  ]),
                ],
                if (pos != null) MarkerLayer(markers: [positionMarker(pos, driving: false)]),
              ],
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: MapOverlayLayout(
                  top: Column(mainAxisSize: MainAxisSize.min, children: [
                    if (monitor.data.isSample) ...[
                      const ClipRRect(
                        borderRadius: BorderRadius.all(Radius.circular(12)),
                        child: SampleDataBanner(),
                      ),
                      const SizedBox(height: 8),
                    ],
                    _header(context),
                  ]),
                  bottom: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Align(alignment: Alignment.centerRight, child: OsmAttribution()),
                    const SizedBox(height: 6),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Flexible(
                          child: MapPanel(
                            radius: 18,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            child: _view == _MapView.risk ? _riskLegend() : _killLegend(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _LocateButton(onPressed: _locate),
                      ],
                    ),
                  ]),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _header(BuildContext context) {
    final c = context.shika;
    final now = DateTime.now();
    final subtitle = _view == _MapView.risk
        ? '${now.month}/${now.day}の危険度（気象：${monitor.weather?.condition.label ?? '未取得'}）'
        : 'シカの事故件数（${_detail ? '約1km四方、' : ''}${monitor.data.period.replaceAll('-', '〜')}年）';
    return MapPanel(
      padding: const EdgeInsets.fromLTRB(16, 12, 6, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Expanded(
              child: Text('衝突多発マップ', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            ),
            IconButton(
              onPressed: _openHelp,
              tooltip: '危険度の決め方',
              icon: Glyph(GlyphName.info, size: 22, color: c.muted),
            ),
          ]),
          Text(subtitle, style: TextStyle(fontSize: 14, color: c.muted)),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Row(children: [
              for (final (v, label) in const [(_MapView.risk, '危険度'), (_MapView.kills, '事故件数')]) ...[
                if (v == _MapView.kills) const SizedBox(width: 8),
                Expanded(
                  child: _ToggleChip(
                    label: label,
                    selected: _view == v,
                    onTap: () => setState(() => _view = v),
                  ),
                ),
              ],
            ]),
          ),
        ],
      ),
    );
  }

  Widget _riskLegend() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('危険度', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final (l, size) in const [
                (RiskLevel.medium, 8.0),
                (RiskLevel.high, 11.0),
                (RiskLevel.veryHigh, 14.0),
              ])
                _LegendItem(color: riskColor(l), label: l.label, size: size, round: true),
              Text('「高」以上で通知', style: TextStyle(fontSize: 12, color: context.shika.muted)),
            ],
          ),
          const SizedBox(height: 4),
          Text(_detail ? '区域をタップすると内訳を表示' : '拡大すると区域ごとに表示',
              style: TextStyle(fontSize: 12, color: context.shika.muted)),
        ],
      );

  Widget _killLegend() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('衝突件数', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          if (_detail)
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: [
                for (final (_, label, color) in killBins) _LegendItem(color: color, label: label, size: 11),
              ],
            )
          else
            Row(children: [
              const Text('少ない', style: TextStyle(fontSize: 14)),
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
              const Text('多い', style: TextStyle(fontSize: 14)),
            ]),
          const SizedBox(height: 4),
          Text(
            _detail ? '約1km四方の区域ごとの件数' : '表示中の範囲で比べた多さ。拡大すると区域ごとの件数を表示',
            style: TextStyle(fontSize: 12, color: context.shika.muted),
          ),
        ],
      );

  void _showZone(BuildContext context, ZoneRisk r) {
    String f(double v) => '×${v.toStringAsFixed(2)}';
    final traffic = r.zone.traffic;
    showModalBottomSheet<void>(
      context: context,
      builder: (context) {
        final c = context.shika;
        Widget fact(String label, String value) => Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: TextStyle(fontSize: 14, color: c.muted)),
                  const SizedBox(height: 4),
                  Text(value, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                ],
              ),
            );
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('危険度 ${r.level.label}',
                            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.amber)),
                        Text(r.zone.name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '詳細を閉じる',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Glyph(GlyphName.close, color: c.ink),
                  ),
                ]),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.only(top: 16),
                  decoration: BoxDecoration(border: Border(top: BorderSide(color: c.edge))),
                  child: Row(children: [
                    fact('衝突件数', '${r.zone.kills}件'),
                    fact('平均との比', '${r.score.toStringAsFixed(1)}倍'),
                    fact('交通量', traffic == null ? '−' : '約${traffic.round()}台/日'),
                  ]),
                ),
                const SizedBox(height: 16),
                Text(
                  '1台あたりの衝突しやすさ：平均の ${r.zone.rateRatio?.toStringAsFixed(1) ?? '−'}倍'
                  '（季節 ${f(r.monthFactor)} ／ 気象 ${f(r.weatherFactor)}）',
                  style: TextStyle(fontSize: 14, color: c.muted),
                ),
                Text(
                  '衝突件数は${monitor.data.period.replaceAll('-', '〜')}年、交通量は令和3年度',
                  style: TextStyle(fontSize: 14, color: c.muted),
                ),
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
        );
      },
    );
  }
}

/// 区域の印。危険度が高いほど大きく、大きいものには件数を出す。
class _ZoneDot extends StatelessWidget {
  const _ZoneDot({required this.risk, required this.onTap});

  final ZoneRisk risk;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final size = switch (risk.level) {
      RiskLevel.veryHigh => 32.0,
      RiskLevel.high => 26.0,
      _ => 18.0,
    };
    return Semantics(
      button: true,
      label: '${risk.zone.name}、危険度${risk.level.label}の詳細',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Center(
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: riskColor(risk.level),
              shape: BoxShape.circle,
              boxShadow: const [
                BoxShadow(color: Color(0xFF222B23), spreadRadius: 2),
                BoxShadow(color: Color(0x26FCB06B), spreadRadius: 6),
              ],
            ),
            child: size >= 26
                ? FittedBox(
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: Text('${risk.zone.kills}',
                          style: const TextStyle(
                              color: riskOnColor, fontSize: 14, fontWeight: FontWeight.w700)),
                    ),
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

class _ToggleChip extends StatelessWidget {
  const _ToggleChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? c.selectedBg : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: selected ? c.selectedBorder : c.edge),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(
            height: 40,
            child: Center(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: selected ? c.selectedFg : c.muted)),
            ),
          ),
        ),
      ),
    );
  }
}

class _LocateButton extends StatelessWidget {
  const _LocateButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    return Tooltip(
      message: '現在地を中央に表示',
      child: Material(
        color: c.mapPanel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: c.mapPanelBorder),
        ),
        elevation: 3,
        shadowColor: c.panelShadow,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onPressed,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Center(child: Glyph(GlyphName.locate, color: c.lime)),
          ),
        ),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.color, required this.label, required this.size, this.round = false});

  final Color color;
  final String label;
  final double size;
  final bool round;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: color,
            borderRadius: round ? null : BorderRadius.circular(2),
            shape: round ? BoxShape.circle : BoxShape.rectangle,
          ),
        ),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 14)),
      ]);
}
