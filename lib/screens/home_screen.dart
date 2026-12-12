import 'package:flutter/material.dart';

import '../services/drive_monitor.dart';
import '../services/settings_store.dart';
import '../services/weather_preview.dart';
import '../ui/glyphs.dart';
import '../ui/theme.dart';
import '../ui/weather_art.dart';
import '../ui/widgets.dart';
import 'risk_style.dart';

/// 天気がまだ取れていないときの案内。現在地はアプリの起動時から取り続けている。
const waitingWeatherText = '現在地がわかると、近くのアメダスから取得します';

/// ホーム（走行前チェック）：天気、今日の注意度、通知距離、走行開始。
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.monitor});

  final DriveMonitor monitor;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(
          [monitor, monitor.location, monitor.settings, monitor.weatherPreview, monitor.cautionPreview]),
      builder: (context, _) {
        final m = monitor;
        final c = context.shika;
        final station = m.weather?.stationName;
        // 横向きは左右に SafeArea の余白がつくので、画面内の余白を少し詰める（#48）
        final side = MediaQuery.orientationOf(context) == Orientation.landscape ? 16.0 : 20.0;
        return Column(
          children: [
            if (m.data.isSample) const SampleDataBanner(),
            Expanded(
              // 縦向きでは「走行開始」を画面の下に置き、横向きなど高さが足りないときは
              // 全体をスクロールさせる（#40）。SliverFillRemaining は子の固有の高さで
              // 大きさを決めるが、注意度カードの高さを正しく測れずはみ出していた。
              child: LayoutBuilder(
                builder: (context, box) => SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(side, 23, side, 17),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: (box.maxHeight - 23 - 17).clamp(0, double.infinity)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(children: [
                                        Glyph(GlyphName.pin, size: 16, color: c.lime),
                                        const SizedBox(width: 6),
                                        Text(station == null ? '北海道' : '北海道・$station',
                                            style: TextStyle(
                                                fontSize: 14, fontWeight: FontWeight.w500, color: c.lime)),
                                      ]),
                                      const SizedBox(height: 4),
                                      const PageTitle('走行前チェック'),
                                    ],
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 2),
                                  child: Text(_date(DateTime.now()),
                                      style: TextStyle(fontSize: 14, color: c.muted)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 18),
                            _WeatherPanel(monitor: m),
                            const SizedBox(height: 14),
                            _RiskCard(monitor: m),
                            const SizedBox(height: 19),
                            _DistancePicker(settings: m.settings),
                            if (m.error != null) ...[
                              const SizedBox(height: 16),
                              _ErrorNote(message: m.error!),
                            ],
                            const SizedBox(height: 20),
                          ],
                        ),
                        PillButton(
                          label: '走行開始',
                          glyph: GlyphName.arrow,
                          primary: true,
                          height: 60,
                          fontSize: 20,
                          onPressed: m.start,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _WeatherPanel extends StatelessWidget {
  const _WeatherPanel({required this.monitor});

  final DriveMonitor monitor;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    final now = DateTime.now();
    final preset = weatherPreviewEnabled ? monitor.weatherPreview.value : null;
    final w = preset != null ? preset.snapshot(now) : monitor.weather;
    final scene = WeatherScene.of(w, night: preset?.night ?? isNightAt(now));
    final palette = WeatherPalette.of(scene, c);
    final temp = w?.tempC;
    final vis = w?.visibilityM;
    final precip = w?.precip1hMm;
    final waitingText = preset == WeatherPreset.waiting
        ? waitingWeatherText
        : monitor.weatherError ?? monitor.location.problem?.message ?? waitingWeatherText;

    final card = AnimatedContainer(
      duration: const Duration(milliseconds: 500),
      curve: Curves.easeOut,
      constraints: const BoxConstraints(minHeight: 142),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: palette.border),
        gradient: LinearGradient(
          begin: const Alignment(-1, -0.6),
          end: const Alignment(1, 0.6),
          colors: palette.gradient,
        ),
      ),
      child: WeatherAnimation(
        scene: scene,
        builder: (context, t) => Stack(
          children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: WeatherBackdropPainter(scene: scene, t: t, color: palette.accent),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              Text('現在地の天気', style: TextStyle(fontSize: 14, color: c.muted)),
                              if (preset != null) ...[
                                const SizedBox(width: 8),
                                _PreviewBadge(color: palette.accent),
                              ],
                            ]),
                            if (w == null)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                child: Text(
                                  waitingText,
                                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
                                ),
                              )
                            else
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.baseline,
                                textBaseline: TextBaseline.alphabetic,
                                children: [
                                  Text(temp == null ? '−' : '${temp.round()}°',
                                      style: const TextStyle(
                                          fontSize: 36, fontWeight: FontWeight.w700, height: 1.2, letterSpacing: -2)),
                                  const SizedBox(width: 10),
                                  Text(w.conditionLabel,
                                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                                ],
                              ),
                          ],
                        ),
                      ),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 350),
                        child: scene == WeatherScene.waiting
                            ? CloudArt(key: const ValueKey('waiting'), fill: c.cloudFill, stroke: c.cloudStroke)
                            : CustomPaint(
                                key: ValueKey(scene),
                                size: WeatherIconPainter.size,
                                painter: WeatherIconPainter(
                                  scene: scene,
                                  t: t,
                                  accent: palette.accent,
                                  cloudFill: c.cloudFill,
                                  cloudStroke: c.cloudStroke,
                                ),
                              ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.only(top: 10),
                    decoration: BoxDecoration(border: Border(top: BorderSide(color: c.edge))),
                    child: Row(children: [
                      Expanded(
                        child: _WeatherFact(
                          glyph: GlyphName.eye,
                          label: '視程',
                          value: vis == null ? '−' : '${(vis / 1000).toStringAsFixed(vis < 10000 ? 1 : 0)} km',
                        ),
                      ),
                      Container(width: 1, height: 22, color: c.edge),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _WeatherFact(
                          glyph: GlyphName.drop,
                          label: '降水',
                          value: precip == null ? '−' : '${precip.toStringAsFixed(1)} mm',
                        ),
                      ),
                    ]),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    final label = w == null ? '現在地の天気：未取得' : '現在地の天気：${w.conditionLabel}';
    if (!weatherPreviewEnabled) return Semantics(label: label, child: card);
    // 開発用：長押しで天気のプレビューを順に切り替える（晴れ → … → 未取得 → 実際の天気）
    return Semantics(
      label: label,
      child: GestureDetector(
        onLongPress: () => monitor.weatherPreview.value = WeatherPreset.next(monitor.weatherPreview.value),
        child: card,
      ),
    );
  }
}

class _PreviewBadge extends StatelessWidget {
  const _PreviewBadge({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color),
        ),
        child: Text('プレビュー', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: context.shika.ink)),
      );
}

class _WeatherFact extends StatelessWidget {
  const _WeatherFact({required this.glyph, required this.label, required this.value});

  final GlyphName glyph;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final muted = context.shika.muted;
    return Row(children: [
      Glyph(glyph, size: 19, color: muted),
      const SizedBox(width: 8),
      Text(label, style: TextStyle(fontSize: 14, color: muted)),
      const SizedBox(width: 8),
      Text(value, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
    ]);
  }
}

/// 今日の注意度。今月の事故の起きやすさ（月係数）で決める。
class _RiskCard extends StatelessWidget {
  const _RiskCard({required this.monitor});

  final DriveMonitor monitor;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    final now = DateTime.now();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final preset = weatherPreviewEnabled ? monitor.cautionPreview.value : null;
    final actualWeight = monitor.data.monthWeights[now.month - 1];
    // プレビュー中は見本の係数で表示だけを切り替える（判定そのものには触れない）
    final weight = preset?.sampleWeight ?? actualWeight;
    final level = preset ?? CautionLevel.of(actualWeight);
    final p = _CautionPalette.of(level, c, dark: dark);
    final accent = p.accent;
    final glyph = switch (level) {
      CautionLevel.low => GlyphName.check,
      CautionLevel.medium => GlyphName.info,
      CautionLevel.high => GlyphName.warning,
    };
    String advice(CautionLevel l) => switch (l) {
          CautionLevel.low => '鹿は比較的少ない時期ですが、日没前後は油断せずに走りましょう',
          CautionLevel.medium => '日没前後は鹿が道路に出やすくなります',
          CautionLevel.high => '鹿が特に多い時期です。日没前後は速度を落として走りましょう',
        };
    final card = AnimatedContainer(
      key: const ValueKey('caution-card'),
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeOut,
      constraints: const BoxConstraints(minHeight: 147),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: p.border),
        gradient: LinearGradient(
          begin: const Alignment(-1, -0.4),
          end: const Alignment(1, 0.4),
          stops: const [0, 0.63, 1],
          colors: p.gradient,
        ),
      ),
      child: Stack(
        children: [
          // 右側の同心円と鹿
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, box) {
                final cy = box.maxHeight * 0.51;
                Widget ring(double size, double right) => Positioned(
                      right: right,
                      top: cy - size / 2,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 400),
                        width: size,
                        height: size,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: p.ring),
                        ),
                      ),
                    );
                return Stack(clipBehavior: Clip.hardEdge, children: [
                  ring(129, 8),
                  ring(163, -9),
                  ring(197, -26),
                  Positioned(right: 20, top: cy - 52, child: Deer(size: 104, color: p.art)),
                ]);
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  // 丸い i などが端で欠けないよう、少し大きい枠の中央に置く
                  SizedBox.square(
                    dimension: 20,
                    child: Center(child: Glyph(glyph, size: 18, color: accent)),
                  ),
                  const SizedBox(width: 5),
                  Text('今日の注意度',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: accent)),
                  if (preset != null) ...[
                    const SizedBox(width: 8),
                    _PreviewBadge(color: accent),
                  ],
                ]),
                const SizedBox(height: 4),
                Row(children: [
                  Text(level.label,
                      style: TextStyle(
                          fontSize: 31, height: 1.25, fontWeight: FontWeight.w700, color: accent)),
                  const SizedBox(width: 12),
                  for (var i = 0; i < CautionLevel.values.length; i++) ...[
                    AnimatedContainer(
                      key: ValueKey('caution-bar-$i'),
                      duration: const Duration(milliseconds: 300),
                      width: 20,
                      height: 6,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(3),
                        color: i < level.bars
                            ? accent.withValues(alpha: i == level.bars - 1 ? 1 : 0.6)
                            : p.ring.withValues(alpha: 0.4),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                ]),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 224),
                  // 3段階の説明文を同じ場所に重ねて置き、今の段階だけを見せる。
                  // 高さはいちばん長い説明文で決まるので、段階を切り替えてもカードの高さが変わらない
                  // （画面幅や文字サイズの設定で行数が変わっても揃う）。
                  child: Stack(
                    key: const ValueKey('caution-advice'),
                    children: [
                      for (final l in CautionLevel.values)
                        Visibility(
                          visible: l == level,
                          maintainSize: true,
                          maintainAnimation: true,
                          maintainState: true,
                          child: Text(
                            '${now.month}月の事故は年平均の${weight.toStringAsFixed(1)}倍。${advice(l)}',
                            style: TextStyle(fontSize: 14, height: 1.6, color: p.text),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    final semantics = '今日の注意度：${level.label}';
    if (!weatherPreviewEnabled) return Semantics(label: semantics, child: card);
    // 開発用：長押しで注意度のプレビューを順に切り替える（低 → 中 → 高 → 実際の判定）
    return Semantics(
      label: semantics,
      child: GestureDetector(
        onLongPress: () => monitor.cautionPreview.value = CautionLevel.next(monitor.cautionPreview.value),
        child: card,
      ),
    );
  }
}

/// 注意度カードの配色。「中」は Figma デザインどおりのテーマ色（茶・アンバー）、
/// 「低」は緑系、「高」は橙赤系にして、カード全体で段階を見分けられるようにする。
class _CautionPalette {
  const _CautionPalette({
    required this.accent,
    required this.border,
    required this.gradient,
    required this.ring,
    required this.art,
    required this.text,
  });

  final Color accent;
  final Color border;
  final List<Color> gradient;
  final Color ring;
  final Color art;
  final Color text;

  static _CautionPalette of(CautionLevel level, ShikaColors c, {required bool dark}) => switch ((level, dark)) {
        (CautionLevel.medium, _) => _CautionPalette(
            accent: c.amber,
            border: c.riskBorder,
            gradient: c.riskGradient,
            ring: c.riskRing,
            art: c.riskArt,
            text: c.riskText,
          ),
        (CautionLevel.low, true) => const _CautionPalette(
            accent: Color(0xFFB5DB8E),
            border: Color(0xFF4F7A45),
            gradient: [Color(0xFF1E3020), Color(0xFF213424), Color(0xFF2A4229)],
            ring: Color(0xFF557F48),
            art: Color(0xFF7FA868),
            text: Color(0xFFD5EBC4),
          ),
        (CautionLevel.low, false) => const _CautionPalette(
            accent: Color(0xFF4E7A2E),
            border: Color(0xFF8DBB6C),
            gradient: [Color(0xFFEEF7E4), Color(0xFFE3F0D5), Color(0xFFE3F0D5)],
            ring: Color(0x8C9CC77C),
            art: Color(0x8C6E9E4E),
            text: Color(0xFF3D5F25),
          ),
        (CautionLevel.high, true) => const _CautionPalette(
            accent: Color(0xFFFF9466),
            border: Color(0xFF8F4433),
            gradient: [Color(0xFF3F1F18), Color(0xFF43211A), Color(0xFF55271D)],
            ring: Color(0xFF9A4A36),
            art: Color(0xFFC8664A),
            text: Color(0xFFF6D0C2),
          ),
        (CautionLevel.high, false) => const _CautionPalette(
            accent: Color(0xFFB8441C),
            border: Color(0xFFE07F5E),
            gradient: [Color(0xFFFFE9E0), Color(0xFFFBDACD), Color(0xFFFBDACD)],
            ring: Color(0x8CE8906F),
            art: Color(0x8CD0603E),
            text: Color(0xFF7E2E14),
          ),
      };
}

class _DistancePicker extends StatelessWidget {
  const _DistancePicker({required this.settings});

  final SettingsStore settings;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    final current = settings.notifyDistanceKm;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionTitle('通知距離', glyph: GlyphName.bell),
        Row(
          children: [
            for (final (i, km) in SettingsStore.presetsKm.indexed) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(
                child: _DistanceChip(
                  km: km,
                  selected: km == current,
                  onTap: () => settings.setNotifyDistanceKm(km),
                ),
              ),
            ],
          ],
        ),
        if (!settings.isPreset)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('いまは ${formatKm(current)} 前に通知します（設定で変更できます）',
                style: TextStyle(fontSize: 13, color: c.muted)),
          ),
      ],
    );
  }
}

class _DistanceChip extends StatelessWidget {
  const _DistanceChip({required this.km, required this.selected, required this.onTap});

  final double km;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    final fg = selected ? c.selectedFg : c.muted;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? c.selectedBg : c.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: selected ? c.selectedBorder : c.edge),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(
            height: 48,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Glyph(selected ? GlyphName.check : GlyphName.plus, size: 17, color: fg),
                const SizedBox(width: 6),
                Text('${formatKm(km)}前',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: fg)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ErrorNote extends StatelessWidget {
  const _ErrorNote({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: c.alertBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.alertBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Glyph(GlyphName.warning, size: 20, color: c.alertFg),
          const SizedBox(width: 10),
          Expanded(
            child: Text(message, style: TextStyle(fontSize: 14, height: 1.5, color: c.alertFg)),
          ),
        ],
      ),
    );
  }
}

String _date(DateTime d) {
  const week = ['月', '火', '水', '木', '金', '土', '日'];
  return '${d.month}月${d.day}日(${week[d.weekday - 1]})';
}
