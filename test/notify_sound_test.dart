import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shikadoko/services/notify_sound.dart';

void main() {
  group('NotifySound.pick', () {
    test('音声ファイルがなければ null（標準の通知音）', () {
      expect(NotifySound.pick(['assets/data/zones.json', 'assets/notify_se/README.md']), isNull);
      expect(NotifySound.pick(const []), isNull);
    });

    test('対応する拡張子だけを、ファイル名順で選ぶ', () {
      expect(
        NotifySound.pick([
          'assets/notify_se/README.md',
          'assets/notify_se/b_alert.MP3',
          'assets/notify_se/a_alert.wav',
          'assets/notify_se/.hidden.wav',
          'assets/notify_se/sub/z.wav',
          'assets/fonts/x.ogg',
        ]),
        'assets/notify_se/a_alert.wav',
      );
      expect(NotifySound.pick(['assets/notify_se/Deer.OGG']), 'assets/notify_se/Deer.OGG');
    });
  });

  test('Android のリソース名に使える形にする', () {
    expect(NotifySound.rawResourceName('deer_alert.wav'), 'notify_se_deer_alert');
    expect(NotifySound.rawResourceName('Deer-Alert 2.mp3'), 'notify_se_deer_alert_2');
    expect(NotifySound.rawResourceName('1st.ogg'), 'notify_se_1st');
  });

  test('音声ファイルの名前か中身が変わるとチャンネル ID が変わる', () {
    final a = Uint8List.fromList(utf8.encode('sound-a'));
    final b = Uint8List.fromList(utf8.encode('sound-b'));
    final s1 = NotifySound(assetPath: 'assets/notify_se/x.wav', hash: NotifySound.fnv1a32(a));
    final s2 = NotifySound(assetPath: 'assets/notify_se/x.wav', hash: NotifySound.fnv1a32(b));
    final s3 = NotifySound(assetPath: 'assets/notify_se/y.wav', hash: NotifySound.fnv1a32(a));
    expect(s1.channelId, startsWith('deer_alert_notify_se_x_'));
    expect({s1.channelId, s2.channelId, s3.channelId}, hasLength(3));
    expect(NotifySound.fnv1a32(Uint8List(0)), '811c9dc5');
    expect(NotifySound.fnv1a32(Uint8List.fromList(utf8.encode('a'))), 'e40c292c');
  });
}
