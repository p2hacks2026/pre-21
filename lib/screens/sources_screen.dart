import 'package:flutter/material.dart';

/// 使用データの出典 (N6)。
class SourcesScreen extends StatelessWidget {
  const SourcesScreen({super.key, required this.isSample});

  final bool isSample;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return Scaffold(
      appBar: AppBar(title: const Text('データの出典')),
      body: ListView(
        // 最後の行が Android のナビゲーションバーの裏に隠れないようにする（#39）
        padding: const EdgeInsets.all(16) + MediaQuery.paddingOf(context).copyWith(top: 0),
        children: [
          if (isSample)
            Card(
              color: Theme.of(context).colorScheme.tertiaryContainer,
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Text('現在アプリに入っている危険区域は動作確認用のサンプルで、'
                    '下記のロードキルデータはまだ反映されていません。'),
              ),
            ),
          const _Source(
            title: 'ロードキルデータ',
            body: '国土交通省 提供「国道のロードキルデータ」（北海道内、2019〜2024年）のうち'
                'シカ・一般国道の記録を加工して作成',
          ),
          const _Source(
            title: '交通量データ',
            body: '出典：国土交通省「令和3年度 全国道路・街路交通情勢調査 一般交通量調査 '
                '箇所別基本表」（https://www.mlit.go.jp/road/census/r3/）\n'
                '24時間交通量を、1台あたりの衝突しやすさの計算に使うため加工しています',
          ),
          const _Source(
            title: '道路の長さ',
            body: '「国土数値情報（道路中心線データ）」（国土交通省）を加工して作成'
                '（https://nlftp.mlit.go.jp/ksj/、CC BY 4.0）\n'
                '区域ごとの国道の長さを、1台あたりの衝突しやすさの計算に使っています',
          ),
          const _Source(
            title: '気象データ',
            body: '出典：気象庁ホームページ（https://www.jma.go.jp/）\n'
                'アメダスの最新観測値を取得し、危険度の判定に使うため加工しています',
          ),
          const _Source(
            title: '地図',
            body: '© OpenStreetMap contributors',
          ),
          const SizedBox(height: 16),
          Text(
            '危険度は過去の発生傾向からの目安です。表示や通知がない場所でもエゾシカが'
            '飛び出すことがあります。運転中は画面を操作せず、安全運転を心がけてください。',
            style: small,
          ),
        ],
      ),
    );
  }
}

class _Source extends StatelessWidget {
  const _Source({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        subtitle: Text(body),
      );
}
