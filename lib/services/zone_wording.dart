import '../models/zone_data.dart';
import 'risk_engine.dart';

/// 区域の詳細に出す文言 (#24)。
///
/// 係数（「季節 ×1.20」など）や「平均の◯倍」をそのまま見せず、件数・順位・
/// 時期・天気・取るべき行動を、ふつうの言葉にする。値はすべて [RiskEngine] の
/// 出力とデータから作るので、評価式や係数が変わっても文言はそれに追従する。
class ZoneWording {
  ZoneWording(this.data);

  final ZoneDataset data;

  /// 順位を出すための、1台あたりの衝突しやすさの昇順リスト。データごとに1回だけ作る。
  static final _sortedRates = Expando<List<double>>();

  List<double> get _rates => _sortedRates[data] ??= ([
        for (final z in data.zones)
          if (z.rateRatio != null) z.rateRatio!,
      ]..sort());

  /// 月の重みのうち、最大値に対してこの割合以上の月を「ピーク」とする。
  static const peakShare = 0.75;

  /// 今月の重みがこれ以上なら「特に多い時期」、[busyAt] 以上なら「多い時期」、
  /// [quietBelow] 未満なら「少なめの時期」。
  static const peakAt = 1.5;
  static const busyAt = 1.1;
  static const quietBelow = 0.85;

  /// 事故の多さを1年あたりで言う。例：「年に約9件」。
  String yearlyCount(RiskZone zone) {
    if (zone.kills == 0) return '記録なし';
    final perYear = zone.kills / data.years;
    if (perYear < 1) {
      final everyYears = (data.years / zone.kills).round();
      return everyYears <= 1 ? '年に1件ほど' : '$everyYears年に1件ほど';
    }
    return '年に約${perYear.round()}件';
  }

  /// 件数の期間。例：「2019〜2024年の記録から」。
  String get periodNote => '${data.period.replaceAll('-', '〜')}年の記録から';

  /// 道内の区域のなかでの順位（上位何%か、1〜100）。比べられないときは null。
  ///
  /// 季節・気象の係数はどの区域にも同じようにかかるので、順位は 1台あたりの
  /// 衝突しやすさだけで決まる。
  int? topPercent(RiskZone zone) {
    final r = zone.rateRatio;
    final rates = _rates;
    if (r == null || rates.isEmpty) return null;
    // r より大きい区域の数（昇順リストで r を超える最初の位置から数える）。
    var lo = 0, hi = rates.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (rates[mid] <= r) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final above = rates.length - lo;
    final p = ((above + 1) / rates.length * 100).ceil();
    return p.clamp(1, 100);
  }

  /// 順位の言い方。例：「上位3%」「下位20%（低いほう）」。
  String rankLabel(RiskZone zone) {
    final p = topPercent(zone);
    if (p == null) return '比べられません';
    if (p <= 50) return '上位$p%';
    return '下位${101 - p}%（低いほう）';
  }

  /// 順位の補足。
  String rankNote(RiskZone zone) {
    if (topPercent(zone) == null) return '交通量のデータがないため、ほかの区域と比べられません';
    return '道内の${_rates.length}区域のうち、通る車1台あたりの事故の起きやすさで比べた順位';
  }

  /// 事故が特に多い月。例：「10〜11月」。
  String get peakMonths {
    final w = data.monthWeights;
    final top = w.reduce((a, b) => a > b ? a : b);
    final months = [
      for (var m = 0; m < 12; m++)
        if (w[m] >= top * peakShare) m + 1,
    ];
    final parts = <String>[];
    var start = months.first, prev = months.first;
    for (final m in [...months.skip(1), -1]) {
      if (m == prev + 1) {
        prev = m;
        continue;
      }
      parts.add(start == prev ? '$start月' : '$start〜$prev月');
      start = prev = m;
    }
    return parts.join('・');
  }

  /// 今の時期の言い方。例：「今は事故が特に多い時期です（多いのは10〜11月）」。
  String season(ZoneRisk r) {
    final w = r.monthFactor;
    final now = w >= peakAt
        ? '今は事故が特に多い時期です'
        : w >= busyAt
            ? '今は事故が多い時期です'
            : w < quietBelow
                ? '今は事故が少なめの時期です'
                : '今は事故がふつうの時期です';
    return '$now（多いのは$peakMonths）';
  }

  /// 天気でどう変えているか。係数が 1.0 のときは何も出さない (null)。
  String? weather(ZoneRisk r, {String? conditionLabel}) {
    final f = r.weatherFactor;
    if (f == 1.0) return null;
    final what = conditionLabel ?? '今の天気';
    if (f < 1.0) return '$whatの日は事故の記録が少なめなので、危険度を少し下げています';
    return '$whatのため、危険度を少し上げています';
  }

  /// 段階ごとの、取るべき行動。
  static String action(RiskLevel level) => switch (level) {
        RiskLevel.low => 'いつもどおり安全運転で',
        RiskLevel.medium => 'シカの飛び出しに気をつけて走りましょう',
        RiskLevel.high => '速度を落とし、路肩の動きに注意しましょう',
        RiskLevel.veryHigh => '速度を十分に落とし、すぐ止まれるように走りましょう',
      };
}
