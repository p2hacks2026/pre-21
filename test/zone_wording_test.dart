import 'package:flutter_test/flutter_test.dart';
import 'package:shikadoko/models/zone_data.dart';
import 'package:shikadoko/services/risk_engine.dart';
import 'package:shikadoko/services/zone_wording.dart';

RiskZone _zone(String id, {int kills = 10, double? rate}) => RiskZone(
    id: id, name: id, lat: 43, lon: 144, radiusM: 700, kills: kills, rateRatio: rate);

ZoneDataset _data(List<RiskZone> zones, {List<double>? months}) => ZoneDataset(
      isSample: true,
      period: '2019-2024',
      years: 5.75,
      monthWeights: months ??
          [0.64, 0.49, 0.76, 0.93, 0.73, 0.85, 0.91, 0.78, 1.07, 2.15, 1.78, 0.91],
      zones: zones,
    );

ZoneRisk _risk(RiskZone z, {double month = 1.0, double weather = 1.0}) => ZoneRisk(
    zone: z, score: (z.rateRatio ?? 0) * month * weather, level: RiskLevel.high,
    monthFactor: month, weatherFactor: weather);

void main() {
  test('件数は1年あたりで言う', () {
    final w = ZoneWording(_data([]));
    expect(w.yearlyCount(_zone('a', kills: 51)), '年に約9件');
    expect(w.yearlyCount(_zone('a', kills: 3)), '2年に1件ほど');
    expect(w.yearlyCount(_zone('a', kills: 0)), '記録なし');
    expect(w.periodNote, '2019〜2024年の記録から');
  });

  test('順位は上位◯%、下半分は下位◯%で言う', () {
    final zones = [for (var i = 1; i <= 100; i++) _zone('z$i', rate: i.toDouble())];
    final w = ZoneWording(_data([...zones, _zone('none')]));
    expect(w.topPercent(zones.last), 1);
    expect(w.rankLabel(zones.last), '上位1%');
    expect(w.rankLabel(zones[89]), '上位11%');
    expect(w.rankLabel(zones.first), '下位1%（低いほう）');
    expect(w.rankLabel(_zone('none')), '比べられません');
    expect(w.rankNote(zones.last), contains('100区域'));
  });

  test('季節は今の時期とピークの月で言う', () {
    final w = ZoneWording(_data([]));
    expect(w.peakMonths, '10〜11月');
    expect(w.season(_risk(_zone('a'), month: 2.15)), '今は事故が特に多い時期です（多いのは10〜11月）');
    expect(w.season(_risk(_zone('a'), month: 0.49)), startsWith('今は事故が少なめの時期です'));
    expect(w.season(_risk(_zone('a'), month: 0.93)), startsWith('今は事故がふつうの時期です'));
    final split = ZoneWording(_data([], months: [2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2]));
    expect(split.peakMonths, '1月・12月');
  });

  test('天気は係数が1より小さいと下げる、大きいと上げる、1なら出さない', () {
    final w = ZoneWording(_data([]));
    expect(w.weather(_risk(_zone('a'))), isNull);
    expect(w.weather(_risk(_zone('a'), weather: RiskEngine.rainFactor), conditionLabel: '雨'),
        '雨の日は事故の記録が少なめなので、危険度を少し下げています');
    expect(w.weather(_risk(_zone('a'), weather: RiskEngine.fogFactor), conditionLabel: '視界不良'),
        '視界不良のため、危険度を少し上げています');
  });

  test('段階ごとに取るべき行動がある', () {
    final texts = {for (final l in RiskLevel.values) ZoneWording.action(l)};
    expect(texts.length, RiskLevel.values.length);
  });
}
