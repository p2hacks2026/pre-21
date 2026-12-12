import 'package:flutter_test/flutter_test.dart';
import 'package:shikadoko/services/caution_time.dart';
import 'package:shikadoko/services/sun_times.dart';

// 国立天文台 暦計算室「日の出入り」の根室（北緯43.3333°、東経145.5833°、標高0m）の値。
// https://eco.mtk.nao.ac.jp/koyomi/dni/2026/s0106.html ほか（6・10・12月）
const _lat = 43.3333;
const _lon = 145.5833;

/// 日本時間の時刻（UTC の DateTime）。
DateTime _jst(int m, int d, int h, int min) =>
    DateTime.utc(2026, m, d, h - 9, min);

void main() {
  group('日の出・日の入り', () {
    for (final (m, d, rise, set) in [
      (6, 21, (3, 37), (19, 2)),
      (10, 15, (5, 31), (16, 36)),
      (12, 22, (6, 47), (15, 45)),
    ]) {
      test('根室 2026-$m-$d は国立天文台の値と1分以内', () {
        final s = sunTimesOn(2026, m, d, _lat, _lon)!;
        final riseRef = _jst(m, d, rise.$1, rise.$2);
        final setRef = _jst(m, d, set.$1, set.$2);
        expect(
          s.sunrise.difference(riseRef).inSeconds.abs(),
          lessThanOrEqualTo(60),
        );
        expect(
          s.sunset.difference(setRef).inSeconds.abs(),
          lessThanOrEqualTo(60),
        );
      });
    }
  });

  group('警戒時間（日の入り1時間前〜日の出）', () {
    test('昼は警戒時間でない', () {
      expect(cautionPeriodAt(_jst(10, 15, 12, 0), _lat, _lon), isNull);
      expect(
        cautionPeriodAt(_jst(10, 15, 15, 30), _lat, _lon),
        isNull,
      ); // 日の入り 16:36 の約1時間前より前
    });

    test('日の入り1時間前から翌朝の日の出まで', () {
      final c = cautionPeriodAt(_jst(10, 15, 15, 40), _lat, _lon)!;
      expect(
        c.sunset.difference(_jst(10, 15, 16, 36)).inSeconds.abs(),
        lessThanOrEqualTo(60),
      );
      expect(c.start, c.sunset.subtract(cautionBeforeSunset));
      // 10/16 の日の出は 10/15 より約1分遅い
      expect(
        c.sunrise.isAfter(_jst(10, 16, 5, 30)) &&
            c.sunrise.isBefore(_jst(10, 16, 5, 34)),
        isTrue,
      );
    });

    test('夜中から日の出までは、前の日の日の入りから続く警戒時間', () {
      final c = cautionPeriodAt(_jst(10, 16, 2, 0), _lat, _lon)!;
      expect(
        c.sunset.difference(_jst(10, 15, 16, 36)).inSeconds.abs(),
        lessThanOrEqualTo(60),
      );
      expect(cautionPeriodAt(_jst(10, 16, 6, 0), _lat, _lon), isNull); // 日の出のあと
    });

    test('端末のタイムゾーンに関係なく同じ結果', () {
      final utc = _jst(12, 22, 23, 30);
      expect(
        cautionPeriodAt(utc, _lat, _lon)!.sunrise,
        cautionPeriodAt(utc.toLocal(), _lat, _lon)!.sunrise,
      );
    });
  });

  group('警戒時間に入ったときの通知', () {
    test('走行中に入ったら1回だけ。始めた時点で警戒時間なら通知しない', () {
      final w = CautionWatcher();
      expect(w.update(_jst(10, 15, 15, 0), _lat, _lon), isFalse);
      expect(w.update(_jst(10, 15, 15, 30), _lat, _lon), isFalse);
      expect(w.update(_jst(10, 15, 15, 40), _lat, _lon), isTrue);
      expect(w.update(_jst(10, 15, 15, 41), _lat, _lon), isFalse);
      expect(w.period, isNotNull);

      final late = CautionWatcher();
      expect(late.update(_jst(10, 15, 20, 0), _lat, _lon), isFalse);
      expect(late.period, isNotNull);
    });

    test('境目で出たり入ったりしても、続けて通知しない', () {
      final w = CautionWatcher();
      w.update(_jst(10, 15, 15, 0), _lat, _lon);
      expect(w.update(_jst(10, 15, 15, 40), _lat, _lon), isTrue);
      w.update(_jst(10, 15, 15, 0), _lat, _lon); // 西へ動いて日の入りが少し遅くなった場合など
      expect(w.update(_jst(10, 15, 15, 41), _lat, _lon), isFalse);
      // 翌日の夕方はまた通知する
      w.update(_jst(10, 16, 12, 0), _lat, _lon);
      expect(w.update(_jst(10, 16, 15, 40), _lat, _lon), isTrue);
    });
  });
}
