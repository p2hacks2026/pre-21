import 'package:flutter/material.dart';

import '../models/zone_data.dart';
import '../services/risk_engine.dart';
import 'risk_style.dart';

/// 危険度の決め方の説明（地図のヘルプボタン・設定から開く）。
class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key, required this.data});

  final ZoneDataset data;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    String x(double v) => '${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 1)}倍';
    final base = data.baselineRate;
    final period = data.period.replaceAll('-', '〜');
    return Scaffold(
      appBar: AppBar(title: const Text('危険度の決め方')),
      body: ListView(
        // 最後の行が Android のナビゲーションバーの裏に隠れないようにする（#39）
        padding: const EdgeInsets.all(16) + MediaQuery.paddingOf(context).copyWith(top: 0),
        children: [
          Text('通知と地図の「危険度」', style: t.titleMedium),
          const SizedBox(height: 8),
          const Text(
            '危険度は、その場所を車が1台通ったときのエゾシカとの衝突しやすさです。'
            '過去の衝突件数を、そこを通った車の量（交通量 × 距離 × 年数）で割って求め、'
            '北海道の国道全体の平均と比べて何倍かで表します。',
          ),
          if (base != null) ...[
            const SizedBox(height: 4),
            Text('道内国道の平均：1億台キロあたり ${base.toStringAsFixed(1)}件（$period年）',
                style: t.bodySmall),
          ],
          const SizedBox(height: 12),
          const Text('この倍率に、季節と天気による補正を掛けて区分を決めます。'),
          const SizedBox(height: 4),
          const Text('・季節：10〜11月は衝突が多く、冬は少なくなります（過去の月別件数から算出）\n'
              '・天気：雨 0.92倍、雪 0.76倍（過去の記録では雨や雪の日に衝突が少ないため）、霧などで見通しが悪いとき 1.3倍（仮の値）。天気は区域ごとに、いちばん近いアメダスの観測値を使います'),
          const SizedBox(height: 12),
          for (final (level, from) in [
            (RiskLevel.veryHigh, RiskEngine.veryHighAt),
            (RiskLevel.high, RiskEngine.highAt),
            (RiskLevel.medium, RiskEngine.mediumAt),
          ])
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(children: [
                Icon(Icons.circle, size: 14, color: riskColor(level)),
                const SizedBox(width: 8),
                Text('${level.label}：平均の ${x(from)}以上'),
              ]),
            ),
          const SizedBox(height: 4),
          Text(
            RiskEngine.alertAt == RiskEngine.highAt
                ? '「${RiskLevel.high.label}」以上の区域に近づくと通知します。'
                : '平均の ${x(RiskEngine.alertAt)}以上の区域に近づくと通知します。',
            style: t.bodyMedium,
          ),
          const SizedBox(height: 24),
          Text('夕方から夜の「シカが出やすい時間帯」', style: t.titleMedium),
          const SizedBox(height: 8),
          const Text(
            '走行モードでは、日の入りの1時間前から翌朝の日の出までを「シカが出やすい時間帯」として画面に表示します。'
            '走行中にこの時間帯に入ったときは、音を鳴らさずに1回だけ通知します。'
            'この時間帯でも、危険度の区分や、区域に近づいたときの通知の条件は変わりません。',
          ),
          const SizedBox(height: 4),
          const Text(
            '北海道警察の集計（令和7年）では、エゾシカが関係する事故の約半分が16〜20時に起きています。'
            'ただし、時刻ごとに危険度を何倍にすればよいかを決める根拠はまだないため、表示だけにしています。',
          ),
          const SizedBox(height: 4),
          Text(
            '日の出・日の入りの時刻は、通信を使わずに端末の中で、現在地と日付から太陽の位置を計算して求めています'
            '（アメリカ海洋大気庁 NOAA の計算式）。'
            '太陽の上端が地平線に接する時刻で、国立天文台の暦と同じ決め方です。'
            '山の陰や標高は考えていないため、実際の明るさとは数分ずれることがあります。',
            style: t.bodySmall,
          ),
          const SizedBox(height: 24),
          Text('「事故件数」の地図と違う理由', style: t.titleMedium),
          const SizedBox(height: 8),
          const Text(
            '交通量の多い道は、件数が多くても1台あたりでは当たりにくくなります。'
            'たとえば苫小牧市の国道36号と根室市の国道44号には、どちらも件数が40〜50件の区域があります。'
            'しかし1日の交通量は苫小牧市が約3万4千台、根室市が約3千7百台と、10倍近く違います。'
            'そのため1台あたりでは、苫小牧市は平均の約3倍、根室市は約13倍になります。\n'
            'このように、件数のヒートマップで色が濃い場所でも、通知が出ないことがあります。',
          ),
          const SizedBox(height: 24),
          Text('知っておいてほしいこと', style: t.titleMedium),
          const SizedBox(height: 8),
          const Text(
            '・対象は国道だけです。道道や市町村道は記録がないため、表示や通知がなくても安全とは限りません。\n'
            '・元データは道路管理者が回収したシカの記録です。ぶつかった後に走り去ったシカは含まれません。\n'
            '・件数の少ない区域は値がぶれやすいため、平均に近づける補正をしています。\n'
            '・衝突した時刻はほとんど記録されていないため、時間帯は危険度に含めていません（上の「シカが出やすい時間帯」の表示だけです）。\n'
            '・交通量は令和3年度（2021年）の調査値です。',
          ),
        ],
      ),
    );
  }
}
