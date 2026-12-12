import 'package:flutter_test/flutter_test.dart';
import 'package:shikadoko/services/distance_speaker.dart';

void main() {
  group('読み上げの距離', () {
    test('1km 未満は 100m 単位のメートル', () {
      expect(DistanceSpeaker.spokenDistance(800), 'およそ 800メートル');
      expect(DistanceSpeaker.spokenDistance(830), 'およそ 800メートル');
      expect(DistanceSpeaker.spokenDistance(60), 'およそ 100メートル');
    });

    test('1km 以上は 0.1km 単位のキロ（整数なら小数を付けない）', () {
      expect(DistanceSpeaker.spokenDistance(1500), 'およそ 1.5キロ');
      expect(DistanceSpeaker.spokenDistance(2000), 'およそ 2キロ');
      expect(DistanceSpeaker.spokenDistance(970), 'およそ 1キロ');
    });

    test('文言（句点・読点で間を空ける）', () {
      expect(
        DistanceSpeaker.approachSpeech(800),
        'この先。およそ 800メートル先、エゾシカ注意区域です。注意して走行してください。',
      );
      expect(
        DistanceSpeaker.approachSpeech(1500),
        'この先。およそ 1.5キロ先、エゾシカ注意区域です。注意して走行してください。',
      );
      expect(DistanceSpeaker.approachSpeech(10), 'まもなく、エゾシカ注意区域です。注意して走行してください。');
    });
  });

  group('読み上げのタイミング', () {
    test('間を置いてから読み上げ、続けて呼ばれたら新しい文だけ読む', () async {
      final spoken = <String>[];
      final speaker = DistanceSpeaker(
        delay: const Duration(milliseconds: 20),
        enabled: true,
        speak: (t) async => spoken.add(t),
      );
      speaker.speakAfterDelay('古い');
      speaker.speakAfterDelay('新しい');
      expect(spoken, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(spoken, ['新しい']);
    });

    test('読み上げに失敗してもアプリは止まらない', () async {
      final speaker = DistanceSpeaker(enabled: true, speak: (_) async => throw Exception('no engine'));
      await speaker.speakNow('テスト');
    });

    test('flutter test では既定で読み上げない', () {
      expect(DistanceSpeaker().enabled, isFalse);
    });
  });
}
