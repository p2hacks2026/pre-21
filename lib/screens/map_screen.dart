import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/zone_data.dart';
import '../services/drive_monitor.dart';
import '../services/location_service.dart';
import '../services/risk_engine.dart';
import '../services/sightings_service.dart';
import '../services/zone_wording.dart';
import '../ui/glyphs.dart';
import '../ui/map_parts.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'heatmap_layer.dart';
import 'help_screen.dart';
import 'risk_style.dart';

enum _MapView { risk, kills, camera }

/// 地図 (F5)。危険度（通知の基準）、事故件数、カメラで見つけたシカを切り替えて表示する。
/// 縮小時はヒートマップ、拡大すると区域（約1km四方）ごとに表示する。
class MapScreen extends StatefulWidget {
  const MapScreen({super.key, required this.monitor, this.sightingsService});

  final DriveMonitor monitor;

  /// カメラで見つけたシカを取るサービス。テストで差し替える。省略したら本番のサーバーを使う。
  final SightingsService? sightingsService;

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

  /// カメラで見つけたシカ（サーバーの公開データ）。「カメラ」を選んだときに取る。
  static const _sightingDays = 90;
  static const _sightingsMaxAge = Duration(minutes: 5);
  late final _sightingsService = widget.sightingsService ?? SightingsService();
  Sightings? _sightings;
  bool _sightingsLoading = false;
  bool _sightingsFailed = false;

  @override
  void dispose() {
    if (widget.sightingsService == null) _sightingsService.close();
    super.dispose();
  }

  Future<void> _loadSightings() async {
    if (_sightingsLoading) return;
    setState(() {
      _sightingsLoading = true;
      _sightingsFailed = false;
    });
    try {
      final s = await _sightingsService.fetch(days: _sightingDays);
      if (!mounted) return;
      setState(() => _sightings = s);
    } catch (e) {
      debugPrint('sightings fetch failed: $e');
      if (!mounted) return;
      setState(() => _sightingsFailed = true);
    } finally {
      if (mounted) setState(() => _sightingsLoading = false);
    }
  }

  void _select(_MapView v) {
    setState(() => _view = v);
    final s = _sightings;
    if (v == _MapView.camera && (s == null || DateTime.now().difference(s.fetchedAt) > _sightingsMaxAge)) {
      _loadSightings();
    }
  }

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

  /// 現在地を中央に。現在地はアプリの起動時から取り続けている（[DriveMonitor.location]）。
  /// 権限がないなどで測位が止まっていたら、ここで改めて許可を求めて測位をやり直す。
  Future<void> _locate() async {
    final location = monitor.location;
    var p = monitor.position;
    LocationProblem? problem;
    if (p == null && !location.tracking) {
      problem = await location.start();
      p = monitor.position;
    }
    if (!mounted) return;
    if (p == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(problem?.message ?? '現在地を取得中です。少し待ってからもう一度押してください')),
      );
      return;
    }
    _map.move(LatLng(p.latitude, p.longitude), 12);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([monitor, monitor.location]),
      builder: (context, _) {
        final risks = monitor.currentRisks().where((r) => r.level >= RiskLevel.medium).toList()
          ..sort((a, b) => a.score.compareTo(b.score)); // 危険な区域を上に描く
        final pos = monitor.position;
        // 横向きは高さが足りず、縦向きの大きさのパネルでは地図が半分近く隠れる。
        // パネルを細く・小さくして凡例は1行にまとめ、走行画面と同じく左側に寄せて右の地図を空ける（#48）。
        final compact = MediaQuery.orientationOf(context) == Orientation.landscape;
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
                // カメラの検出は約1kmのマスの中心に丸めてあるので、拡大してもヒートマップのまま
                if (_view == _MapView.camera && _sightings != null)
                  HeatmapLayer(
                    points: [
                      for (final c in _sightings!.cells) HeatPoint(c.point, c.count.toDouble()),
                    ],
                    mode: HeatmapMode.density,
                    colors: cameraColors,
                    minRadiusM: 700,
                    minMax: 5,
                  ),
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
                padding: EdgeInsets.all(compact ? _landscapePad : 14),
                child: compact
                    ? _landscapeOverlay(context)
                    : MapOverlayLayout(
                        top: _top(context, compact: false),
                        // 凡例・現在地ボタン・出典を最下部の1行に揃え、地図の中央を空ける
                        bottom: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Expanded(child: _legend(compact: false)),
                            const SizedBox(width: 8),
                            _LocateButton(onPressed: _locate),
                            const SizedBox(width: 6),
                            const OsmAttribution(stacked: true),
                          ],
                        ),
                      ),
              ),
            ),
          ],
        );
      },
    );
  }

  static const _landscapePad = 10.0;
  static const _landscapeGap = 6.0;

  /// 横向きの左パネルの幅。走行画面と同じく画面の4割弱、狭い端末でも半分まで。
  static double _panelWidth(double available) =>
      math.min((available * 0.38).clamp(300.0, 360.0), available / 2);

  /// 見出し（サンプルデータの注意と「衝突多発マップ」カード）。
  Widget _top(BuildContext context, {required bool compact}) => Column(mainAxisSize: MainAxisSize.min, children: [
        if (monitor.data.isSample) ...[
          ClipRRect(
            borderRadius: const BorderRadius.all(Radius.circular(12)),
            child: SampleDataBanner(compact: compact),
          ),
          SizedBox(height: compact ? _landscapeGap : 8),
        ],
        _header(context, compact: compact),
      ]);

  /// 表示中のモードの凡例のカード。
  Widget _legend({required bool compact}) => MapPanel(
        key: const ValueKey('map-legend'),
        radius: compact ? 14 : 18,
        padding: compact
            ? const EdgeInsets.symmetric(horizontal: 10, vertical: 4)
            : const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: switch (_view) {
          _MapView.risk => _riskLegend(compact: compact),
          _MapView.kills => _killLegend(compact: compact),
          _MapView.camera => _cameraLegend(compact: compact),
        },
      );

  /// 横向き：走行画面と同じく左に情報・操作をまとめ、右は地図を広く見せる。
  /// 左上に見出し、そのすぐ下に凡例と現在地ボタン、左下に出典。
  /// 高さが足りないときは見出しの部分だけをスクロールし、凡例・現在地ボタン・出典は見えたままにする。
  Widget _landscapeOverlay(BuildContext context) => LayoutBuilder(builder: (context, box) {
        return Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            key: const ValueKey('map-side-panel'),
            width: _panelWidth(box.maxWidth),
            height: box.maxHeight,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      // 凡例と現在地ボタンは常に見えるよう、足りないときは見出しの側だけをスクロールする
                      Flexible(child: SingleChildScrollView(child: _top(context, compact: true))),
                      const SizedBox(height: _landscapeGap),
                      Row(children: [
                        Expanded(child: _legend(compact: true)),
                        const SizedBox(width: _landscapeGap),
                        _LocateButton(onPressed: _locate),
                      ]),
                    ]),
                  ),
                ),
                const SizedBox(height: _landscapeGap),
                const OsmAttribution(),
              ],
            ),
          ),
        );
      });

  Widget _header(BuildContext context, {required bool compact}) {
    final c = context.shika;
    final now = DateTime.now();
    final subtitle = switch (_view) {
      _MapView.risk => '${now.month}/${now.day}の危険度（気象：${monitor.zoneWeather != null ? '区域ごとの最寄りのアメダス' : '未取得'}）',
      _MapView.kills => 'シカの事故件数（${_detail ? '約1km四方、' : ''}${monitor.data.period.replaceAll('-', '〜')}年）',
      _MapView.camera => 'カメラで見つけたシカ（直近$_sightingDays日、約1km四方ごと）',
    };
    return MapPanel(
      radius: compact ? 16 : 22,
      padding: compact ? const EdgeInsets.fromLTRB(12, 4, 2, 8) : const EdgeInsets.fromLTRB(16, 12, 6, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(
              child: Text('衝突多発マップ',
                  style: TextStyle(fontSize: compact ? 16 : 22, fontWeight: FontWeight.w700)),
            ),
            IconButton(
              onPressed: _openHelp,
              tooltip: '危険度の決め方',
              visualDensity: compact ? VisualDensity.compact : null,
              icon: Glyph(GlyphName.info, size: compact ? 18 : 22, color: c.muted),
            ),
          ]),
          Text(subtitle, style: TextStyle(fontSize: compact ? 12 : 14, color: c.muted)),
          SizedBox(height: compact ? 6 : 10),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Row(children: [
              for (final (v, label) in const [
                (_MapView.risk, '危険度'),
                (_MapView.kills, '事故件数'),
                (_MapView.camera, 'カメラ'),
              ]) ...[
                if (v != _MapView.risk) const SizedBox(width: 8),
                Expanded(
                  child: _ToggleChip(
                    label: label,
                    compact: compact,
                    selected: _view == v,
                    onTap: () => _select(v),
                  ),
                ),
              ],
            ]),
          ),
        ],
      ),
    );
  }

  Widget _riskLegend({required bool compact}) {
    final muted = context.shika.muted;
    final items = [
      for (final (l, size) in const [
        (RiskLevel.medium, 8.0),
        (RiskLevel.high, 11.0),
        (RiskLevel.veryHigh, 14.0),
      ])
        _LegendItem(color: riskColor(l), label: l.label, size: compact ? size - 2 : size, round: true, compact: compact),
    ];
    if (compact) {
      // 横向きは見出しと印を1行に並べ、補足は短くして地図を広く見せる
      return Wrap(
        spacing: 8,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('危険度', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
          ...items,
          Text(RiskEngine.alertRuleLabel, style: TextStyle(fontSize: 11, color: muted)),
        ],
      );
    }
    return Column(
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
            ...items,
            Text(RiskEngine.alertRuleLabel, style: TextStyle(fontSize: 12, color: muted)),
          ],
        ),
        const SizedBox(height: 4),
        Text(_detail ? '区域をタップすると内訳を表示' : '拡大すると区域ごとに表示',
            style: TextStyle(fontSize: 12, color: muted)),
      ],
    );
  }

  Widget _killLegend({required bool compact}) {
    final muted = context.shika.muted;
    final scaleFont = compact ? 12.0 : 14.0;
    final scale = _detail
        ? Wrap(
            spacing: compact ? 8 : 10,
            runSpacing: compact ? 2 : 4,
            children: [
              for (final (_, label, color) in killBins)
                _LegendItem(color: color, label: label, size: compact ? 9 : 11, compact: compact),
            ],
          )
        : Row(children: [
            Text('少ない', style: TextStyle(fontSize: scaleFont)),
            const SizedBox(width: 6),
            Expanded(
              child: Container(
                height: compact ? 8 : 10,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(5),
                  gradient: LinearGradient(colors: [for (final (_, _, c) in killBins) c]),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text('多い', style: TextStyle(fontSize: scaleFont)),
          ]);
    if (compact) {
      // 横向きは見出しと目盛りを1行に並べ、補足の文は省く
      return Row(children: [
        const Text('衝突件数', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(width: 8),
        Expanded(child: scale),
      ]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('衝突件数', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        scale,
        const SizedBox(height: 4),
        Text(
          _detail ? '約1km四方の区域ごとの件数' : '表示中の範囲で比べた多さ。拡大すると区域ごとの件数を表示',
          style: TextStyle(fontSize: 12, color: muted),
        ),
      ],
    );
  }

  Widget _cameraLegend({required bool compact}) {
    final muted = context.shika.muted;
    final scaleFont = compact ? 12.0 : 14.0;
    final s = _sightings;
    final String status;
    if (_sightingsLoading) {
      status = '読み込み中…（サーバーの起動に数十秒かかることがあります）';
    } else if (_sightingsFailed) {
      status = 'データを取得できませんでした';
    } else if (s == null || s.cells.isEmpty) {
      status = 'まだ検出がありません';
    } else {
      status = '計${s.total}頭・${s.cells.length}か所。カメラの ID や正確な位置は表示しません';
    }
    final scale = Row(children: [
      Text('少ない', style: TextStyle(fontSize: scaleFont)),
      const SizedBox(width: 6),
      Expanded(
        child: Container(
          height: compact ? 8 : 10,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(5),
            gradient: const LinearGradient(colors: cameraColors),
          ),
        ),
      ),
      const SizedBox(width: 6),
      Text('多い', style: TextStyle(fontSize: scaleFont)),
    ]);
    final retry = _sightingsFailed && !_sightingsLoading
        ? TextButton(
            onPressed: _loadSightings,
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            child: const Text('再読み込み'),
          )
        : null;
    if (compact) {
      // 横向きは1行にまとめる。読めたときは目盛りと合計、そうでなければ状態を出す
      final hasData = !_sightingsLoading && !_sightingsFailed && s != null && s.cells.isNotEmpty;
      return Row(children: [
        const Text('カメラの検出', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(width: 8),
        Expanded(
          child: hasData
              ? Container(
                  height: 8,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    gradient: const LinearGradient(colors: cameraColors),
                  ),
                )
              : Text(status, style: TextStyle(fontSize: 11, color: muted)),
        ),
        if (hasData) ...[
          const SizedBox(width: 8),
          Text('計${s.total}頭・${s.cells.length}か所', style: TextStyle(fontSize: 11, color: muted)),
        ],
        ?retry,
      ]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('カメラで見つけたシカの数', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        scale,
        const SizedBox(height: 4),
        Row(children: [
          Expanded(child: Text(status, style: TextStyle(fontSize: 12, color: muted))),
          ?retry,
        ]),
      ],
    );
  }

  void _showZone(BuildContext context, ZoneRisk r) {
    final words = ZoneWording(monitor.data);
    final traffic = r.zone.traffic;
    // 天気は区域ごとに、その区域の最寄りのアメダスの値で判定している (#14)
    final weatherText = words.weather(r, conditionLabel: r.weather?.condition.label);
    final w = r.weather;
    final stationText = w == null
        ? 'まだ天気を取得できていないため、天気は考えずに判定しています'
        : '天気は、この区域からいちばん近いアメダス（${w.stationName}、約${w.stationDistanceKm.round()}km）の観測です';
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
                    fact('シカとの事故', words.yearlyCount(r.zone)),
                    fact('道内での順位', words.rankLabel(r.zone)),
                    fact('交通量', traffic == null ? '−' : '約${traffic.round()}台/日'),
                  ]),
                ),
                const SizedBox(height: 16),
                Text(ZoneWording.action(r.level),
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.amber)),
                const SizedBox(height: 8),
                Text(words.season(r), style: const TextStyle(fontSize: 14)),
                if (weatherText != null) Text(weatherText, style: const TextStyle(fontSize: 14)),
                Text(stationText, style: TextStyle(fontSize: 14, color: c.muted)),
                const SizedBox(height: 8),
                Text(
                  '${words.rankNote(r.zone)}。事故は${words.periodNote}、交通量は令和3年度',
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
  const _ToggleChip({required this.label, required this.selected, required this.onTap, this.compact = false});

  final String label;
  final bool selected;
  final bool compact;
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
            height: compact ? 32 : 40,
            child: Center(
              child: Text(label,
                  style: TextStyle(
                      fontSize: compact ? 13 : 15,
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
  const _LegendItem({
    required this.color,
    required this.label,
    required this.size,
    this.round = false,
    this.compact = false,
  });

  final Color color;
  final String label;
  final double size;
  final bool round;
  final bool compact;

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
        SizedBox(width: compact ? 3 : 4),
        Text(label, style: TextStyle(fontSize: compact ? 12 : 14)),
      ]);
}
