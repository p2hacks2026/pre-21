import 'package:flutter/material.dart';

import '../services/risk_engine.dart';

/// 危険度の色（Figma デザインの黄〜橙の3段階）。上に載せる文字は [riskOnColor]。
Color riskColor(RiskLevel level) => switch (level) {
      RiskLevel.low => const Color(0xFF9DC97A),
      RiskLevel.medium => const Color(0xFFF5CF73),
      RiskLevel.high => const Color(0xFFFFB35F),
      RiskLevel.veryHigh => const Color(0xFFFA8D60),
    };

const riskOnColor = Color(0xFF281C13);

/// データがサンプルのときに出す帯。
class SampleDataBanner extends StatelessWidget {
  const SampleDataBanner({super.key, this.compact = false});

  /// 横向きのマップ画面のように高さが限られるところで、余白と字を詰める。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.tertiaryContainer,
      padding: compact
          ? const EdgeInsets.symmetric(horizontal: 10, vertical: 4)
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Text(
        '※ 危険区域は動作確認用のサンプルデータです（実際のロードキル件数ではありません）',
        style: TextStyle(color: scheme.onTertiaryContainer, fontSize: compact ? 11 : 12),
      ),
    );
  }
}

/// 件数ヒートマップの区分（集計期間中の件数）と色。危険度と混同しないよう青の濃淡にする。
const killBins = <(int, String, Color)>[
  (1, '1件', Color(0xFF84B9F3)),
  (2, '2〜4件', Color(0xFF519CED)),
  (5, '5〜9件', Color(0xFF257DE0)),
  (10, '10〜19件', Color(0xFF1B64BE)),
  (20, '20件以上', Color(0xFF0E3D7E)),
];

/// カメラで見つけたシカのヒートマップの色（少ない→多い）。危険度・事故件数と混同しないよう紫の濃淡にする。
const cameraColors = <Color>[
  Color(0xFFD7BDF2),
  Color(0xFFB88BE8),
  Color(0xFF955CD8),
  Color(0xFF7135BA),
  Color(0xFF4B1D86),
];

Color killColor(int kills) {
  var color = killBins.first.$3;
  for (final (from, _, c) in killBins) {
    if (kills >= from) color = c;
  }
  return color;
}
