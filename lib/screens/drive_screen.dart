import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../services/caution_time.dart';
import '../services/drive_monitor.dart';
import '../services/risk_engine.dart';
import '../services/weather_preview.dart';
import '../ui/glyphs.dart';
import '../ui/map_parts.dart';
import '../ui/theme.dart';
import '../ui/weather_art.dart';
import '../ui/widgets.dart';
import 'risk_style.dart';

/// 走行画面（走行モード中は全画面）。現在地を追う地図に、次の危険区域までの距離と警告を重ねる。
class DriveScreen extends StatefulWidget {
  const DriveScreen({super.key, required this.monitor});

  final DriveMonitor monitor;

  @override
  State<DriveScreen> createState() => _DriveScreenState();
}

class _DriveScreenState extends State<DriveScreen> {
  /// 警告を大きく出しておく時間。過ぎたら小さくして地図を見やすくする。
  static const _expandedFor = Duration(milliseconds: 3600);
  static const _followZoom = 13.0;

  final _map = MapController();
  bool _mapReady = false;
  Position? _followed;
  Timer? _shrink;
  DateTime? _seenAlertAt;

  DriveMonitor get m => widget.monitor;

  @override
  void initState() {
    super.initState();
    m.addListener(_onMonitor);
  }

  @override
  void dispose() {
    m.removeListener(_onMonitor);
    _shrink?.cancel();
    super.dispose();
  }

  void _onMonitor() {
    final p = m.position;
    if (_mapReady && p != null && !identical(p, _followed)) {
      _followed = p;
      _map.move(LatLng(p.latitude, p.longitude), _map.camera.zoom);
    }
    if (m.lastAlertAt != _seenAlertAt) {
      _seenAlertAt = m.lastAlertAt;
      _shrink?.cancel();
      _shrink = Timer(_expandedFor, () {
        if (mounted) setState(() {});
      });
    }
  }

  bool get _expanded {
    final at = m.lastAlertAt;
    return at != null && DateTime.now().difference(at) < _expandedFor;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      // 設定画面の天気プレビューを切り替えたら、走行中のカードの天気アイコンにも反映する
      listenable: Listenable.merge([m, m.weatherPreview]),
      builder: (context, _) {
        final p = m.position;
        final dangers = m.currentRisks().where((r) => r.level >= RiskLevel.high).toList();
        return Scaffold(
          body: Stack(
            children: [
              FlutterMap(
                mapController: _map,
                options: MapOptions(
                  initialCenter: p == null ? const LatLng(43.4, 143.0) : LatLng(p.latitude, p.longitude),
                  initialZoom: p == null ? 6.3 : _followZoom,
                  onMapReady: () {
                    _mapReady = true;
                    final p = m.position;
                    if (p != null) _map.move(LatLng(p.latitude, p.longitude), _followZoom);
                  },
                ),
                children: [
                  baseTiles(context),
                  CircleLayer(circles: [
                    for (final r in dangers)
                      CircleMarker(
                        point: LatLng(r.zone.lat, r.zone.lon),
                        radius: r.zone.radiusM,
                        useRadiusInMeter: true,
                        color: riskColor(r.level).withValues(alpha: 0.3),
                        borderColor: riskColor(r.level),
                        borderStrokeWidth: 2,
                      ),
                  ]),
                  if (p != null) MarkerLayer(markers: [positionMarker(p, driving: true)]),
                ],
              ),
              SafeArea(
                child: Padding(
                  // 横向きは SafeArea の左右の余白と重なるので詰める（#48）
                  padding: EdgeInsets.all(
                      MediaQuery.orientationOf(context) == Orientation.landscape ? 10 : 14),
                  child: MapOverlayLayout(
                    top: Column(mainAxisSize: MainAxisSize.min, children: [
                      _DistancePanel(monitor: m),
                      if (m.caution != null) _CautionBadge(period: m.caution!),
                      _AlertBanner(monitor: m, expanded: _expanded),
                    ]),
                    bottom: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Align(alignment: Alignment.centerRight, child: OsmAttribution()),
                      const SizedBox(height: 6),
                      _StopButton(onPressed: m.stop),
                    ]),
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

class _DistancePanel extends StatelessWidget {
  const _DistancePanel({required this.monitor});

  final DriveMonitor monitor;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    final next = monitor.nextStretch;
    final String title;
    String? km;
    var unit = 'km';
    final String note;
    if (monitor.position == null) {
      title = '現在地を取得中…';
      note = '空が開けた場所のほうが早く取得できます';
    } else if (next == null) {
      title = '近くに危険区域はありません';
      note = '引き続き安全運転を心がけましょう。';
    } else if (next.distanceToEdgeM < 50) {
      title = '危険区間を走行中';
      if (monitor.heading != null) {
        // 進行方向がわかれば、区間には前方の区域だけが入るので残りの距離を出す (#22)
        km = '残り約${_km(next.remainingM(monitor.heading))}';
        unit = 'km';
      } else {
        // 進行方向がまだわからないときは、区間全体の長さを出す
        km = _km(next.lengthM);
        unit = 'km の区間';
      }
      note = '${next.nearest.risk.zone.name}（危険度 ${next.level.label}）';
    } else {
      title = '次の危険区域まで';
      km = _km(next.distanceToEdgeM);
      final length = next.zones.length > 1 ? '・約${_km(next.lengthM)}kmの区間' : '';
      note = '${next.nearest.risk.zone.name}（危険度 ${next.level.label}$length）';
    }
    return MapPanel(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: SizedBox(
        width: double.infinity,
        // 右上に天気アイコンを置く。文字はアイコンの幅を空けて折り返すので重ならない。
        // アイコンは文字の列の高さに収まるよう縮むので、カードは高くならない
        child: Stack(
          children: [
            Padding(
              padding: EdgeInsets.only(right: _WeatherIcon.widthOf(context) + 8),
              child: _distanceColumn(c, title, km, unit, note),
            ),
            Positioned(
              top: 0,
              right: 0,
              bottom: 0,
              width: _WeatherIcon.widthOf(context),
              child: _WeatherIcon(monitor: monitor),
            ),
          ],
        ),
      ),
    );
  }

  Widget _distanceColumn(ShikaColors c, String title, String? km, String unit, String note) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Glyph(GlyphName.route, size: 18, color: c.muted),
          const SizedBox(width: 8),
          Flexible(
            child: Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: c.muted)),
          ),
        ]),
        if (km != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(km, style: const TextStyle(fontSize: 44, height: 1, fontWeight: FontWeight.w700)),
                const SizedBox(width: 8),
                Text(unit, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(note, style: const TextStyle(fontSize: 15)),
        ),
        if (monitor.weatherError != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(monitor.weatherError!, style: TextStyle(fontSize: 13, color: c.muted)),
          ),
      ],
    );
  }
}

/// 上部カード右上の、現在の天気だけを表すアイコン。ホームの天気カードと同じ 6 種類の絵と色を使う。
///
/// 運転中に目を引きすぎないよう動かさず、未取得のときは雲の線画を薄く出す。
/// 与えられた枠（幅は [widthOf]、高さはカードの文字の列）に収まるいちばん大きな大きさで右上に描く。
class _WeatherIcon extends StatelessWidget {
  const _WeatherIcon({required this.monitor});

  final DriveMonitor monitor;

  /// アイコンの最大幅。縦向きは 72×57、横向きは地図を広く見せるため 56×44 まで。
  static double widthOf(BuildContext context) =>
      MediaQuery.orientationOf(context) == Orientation.landscape ? 56 : 72;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    final now = DateTime.now();
    final preset = weatherPreviewEnabled ? monitor.weatherPreview.value : null;
    final w = preset != null ? preset.snapshot(now) : monitor.weather;
    final scene = WeatherScene.of(w, night: preset?.night ?? isNightAt(now));
    final palette = WeatherPalette.of(scene, c);
    final waiting = scene == WeatherScene.waiting;
    const size = WeatherIconPainter.size;
    return Semantics(
      label: w == null ? '現在の天気：未取得' : '現在の天気：${w.conditionLabel}',
      child: ExcludeSemantics(
        child: Opacity(
          opacity: waiting ? 0.45 : 1,
          child: FittedBox(
            alignment: Alignment.topRight,
            child: CustomPaint(
              key: ValueKey('drive-weather-${scene.name}'),
              size: size,
              painter: WeatherIconPainter(
                scene: scene,
                t: 0.3, // 「アニメーションを減らす」のときと同じ止め絵
                accent: palette.accent,
                cloudFill: waiting ? c.mapPanel : c.cloudFill,
                cloudStroke: c.cloudStroke,
                strokeScale: 1.4,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _km(double m) {
  final d = m / 1000;
  return d < 10 ? d.toStringAsFixed(1) : d.round().toString();
}

/// 警戒時間（日の入り1時間前〜日の出）の表示。危険度とは別に、時間帯としての注意を出す。
class _CautionBadge extends StatelessWidget {
  const _CautionBadge({required this.period});

  final CautionPeriod period;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: MapPanel(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        radius: 18,
        child: Row(
          children: [
            Glyph(GlyphName.moon, size: 20, color: c.muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text.rich(
                TextSpan(children: [
                  const TextSpan(text: 'シカが出やすい時間帯', style: TextStyle(fontWeight: FontWeight.w700)),
                  TextSpan(
                    text: '  日の出 ${formatClock(period.sunrise)} まで',
                    style: TextStyle(color: c.muted),
                  ),
                ]),
                style: const TextStyle(fontSize: 15),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 通知距離内に危険区域があるときの警告。1km 以内は強い色にする。
class _AlertBanner extends StatelessWidget {
  const _AlertBanner({required this.monitor, required this.expanded});

  final DriveMonitor monitor;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final danger = monitor.nearestDanger;
    if (danger == null) return const SizedBox.shrink();
    final c = context.shika;
    final urgent = danger.distanceToEdgeM <= 1000;
    final bg = urgent ? ShikaColors.urgentBg : c.alertBg;
    final border = urgent ? ShikaColors.urgentBorder : c.alertBorder;
    final fg = urgent ? ShikaColors.urgentFg : c.alertFg;
    final d = danger.distanceToEdgeM;
    final rest = d < 50 ? '区域内' : '残り ${(d / 1000).toStringAsFixed(1)} km';
    return Semantics(
      liveRegion: true,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        margin: const EdgeInsets.only(top: 8),
        padding: expanded
            ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
            : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: border),
          boxShadow: urgent
              ? const [BoxShadow(color: Color(0x85201307), blurRadius: 24, offset: Offset(0, 4))]
              : null,
        ),
        child: Row(
          children: [
            Deer(size: expanded ? 42 : 24, color: fg),
            const SizedBox(width: 10),
            Expanded(
              child: expanded
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('鹿に注意',
                            style: TextStyle(
                                fontSize: 24, height: 1.25, fontWeight: FontWeight.w700, color: fg)),
                        Text(rest, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: fg)),
                      ],
                    )
                  : Text.rich(
                      TextSpan(children: [
                        TextSpan(
                            text: '鹿に注意',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: fg)),
                        TextSpan(text: '  $rest', style: TextStyle(fontSize: 14, color: fg)),
                      ]),
                    ),
            ),
            Semantics(label: '通知音でお知らせ', child: Glyph(GlyphName.speaker, size: 24, color: fg)),
          ],
        ),
      ),
    );
  }
}

class _StopButton extends StatelessWidget {
  const _StopButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    return Material(
      color: c.mapPanel,
      shape: StadiumBorder(side: BorderSide(color: c.mapPanelBorder)),
      elevation: 3,
      shadowColor: c.panelShadow,
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onPressed,
        child: SizedBox(
          height: 58,
          width: double.infinity,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Glyph(GlyphName.stop, size: 19, color: c.ink),
              const SizedBox(width: 8),
              Text('走行終了', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: c.ink)),
            ],
          ),
        ),
      ),
    );
  }
}
