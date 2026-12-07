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
