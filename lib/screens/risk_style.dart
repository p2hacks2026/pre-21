import 'package:flutter/material.dart';

import '../services/risk_engine.dart';

Color riskColor(RiskLevel level) => switch (level) {
      RiskLevel.low => const Color(0xFF2E7D32),
      RiskLevel.medium => const Color(0xFFF9A825),
      RiskLevel.high => const Color(0xFFEF6C00),
      RiskLevel.veryHigh => const Color(0xFFC62828),
    };

/// データがサンプルのときに出す帯。
class SampleDataBanner extends StatelessWidget {
  const SampleDataBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.tertiaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Text(
        '※ 危険区域は動作確認用のサンプルデータです（実際のロードキル件数ではありません）',
        style: TextStyle(color: scheme.onTertiaryContainer, fontSize: 12),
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

Color killColor(int kills) {
  var color = killBins.first.$3;
  for (final (from, _, c) in killBins) {
    if (kills >= from) color = c;
  }
  return color;
}
