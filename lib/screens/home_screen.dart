import 'package:flutter/material.dart';

import '../services/drive_monitor.dart';
import '../services/settings_store.dart';
import '../ui/glyphs.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'risk_style.dart';

/// ホーム（走行前チェック）：天気、今日の注意度、通知距離、走行開始。
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.monitor});

  final DriveMonitor monitor;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([monitor, monitor.settings]),
      builder: (context, _) {
        final m = monitor;
        final c = context.shika;
        final station = m.weather?.stationName;
        return Column(
          children: [
            if (m.data.isSample) const SampleDataBanner(),
            Expanded(
              // 縦向きでは「走行開始」を画面の下に置き、横向きなど高さが足りないときは
              // 全体をスクロールさせる（#40）。SliverFillRemaining は子の固有の高さで
              // 大きさを決めるが、注意度カードの高さを正しく測れずはみ出していた。
              child: LayoutBuilder(
                builder: (context, box) => SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 23, 20, 17),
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
    final w = monitor.weather;
    final temp = w?.tempC;
    final vis = w?.visibilityM;
    final precip = w?.precip1hMm;
    return Container(
      constraints: const BoxConstraints(minHeight: 142),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: c.edge),
        gradient: LinearGradient(
          begin: const Alignment(-1, -0.6),
          end: const Alignment(1, 0.6),
          colors: c.weatherGradient,
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('現在地の天気', style: TextStyle(fontSize: 14, color: c.muted)),
                    if (w == null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          monitor.weatherError ?? '走行を始めると、近くのアメダスから取得します',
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
                          Text(w.condition.label,
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                        ],
                      ),
                  ],
                ),
              ),
              CloudArt(fill: c.cloudFill, stroke: c.cloudStroke),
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
    );
  }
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
    final weight = monitor.data.monthWeights[now.month - 1];
    final (level, label) = switch (weight) {
      >= 1.5 => (3, '高'),
      >= 1.0 => (2, '中'),
      _ => (1, '低'),
    };
    const bars = [Color(0xFF76542F), Color(0xFFAB7942)];
    return Container(
      constraints: const BoxConstraints(minHeight: 147),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: c.riskBorder),
        gradient: LinearGradient(
          begin: const Alignment(-1, -0.4),
          end: const Alignment(1, 0.4),
          stops: const [0, 0.63, 1],
          colors: c.riskGradient,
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
                      child: Container(
                        width: size,
                        height: size,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: c.riskRing),
                        ),
                      ),
                    );
                return Stack(clipBehavior: Clip.hardEdge, children: [
                  ring(129, 8),
                  ring(163, -9),
                  ring(197, -26),
                  Positioned(right: 20, top: cy - 52, child: Deer(size: 104, color: c.riskArt)),
                ]);
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Glyph(GlyphName.warning, size: 17, color: c.amber),
                  const SizedBox(width: 6),
                  Text('今日の注意度',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.amber)),
                ]),
                const SizedBox(height: 4),
                Row(children: [
                  Text(label,
                      style: TextStyle(
                          fontSize: 31, height: 1.25, fontWeight: FontWeight.w700, color: c.amber)),
                  const SizedBox(width: 12),
                  for (var i = 0; i < 3; i++) ...[
                    Container(
                      width: 20,
                      height: 6,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(3),
                        color: i < level ? (i < 2 ? bars[i] : c.amber) : c.riskRing.withValues(alpha: 0.4),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                ]),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 224),
                  child: Text(
                    '${now.month}月の事故は年平均の${weight.toStringAsFixed(1)}倍。'
                    '日没前後は鹿が道路に出やすくなります',
                    style: TextStyle(fontSize: 14, height: 1.6, color: c.riskText),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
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
