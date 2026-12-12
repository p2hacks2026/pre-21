import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

/// 接近通知の通知音のあとに、距離と注意を日本語で読み上げる。
///
/// 端末に日本語の音声エンジンがない、プラグインが使えない（テスト・Web など）といった場合は
/// 何もせずに戻り、アプリは止めない。
class DistanceSpeaker {
  DistanceSpeaker({this.delay = defaultDelay, bool? enabled, Future<void> Function(String text)? speak})
    : enabled = enabled ?? _platformSupported,
      _speakOverride = speak;

  /// 通知音と重なりすぎないよう、通知を出してから読み上げるまでの間。
  static const defaultDelay = Duration(milliseconds: 1000);

  /// 読み上げ文に使う区域の呼び名。
  static const zoneLabel = 'エゾシカ注意区域';

  /// 話す速さ。flutter_tts では 0.5 が標準（Android は内部で 2 倍して渡す）。
  /// 運転中でも数字が聞き取れるよう、標準より少しゆっくりにする。
  static const speechRate = 0.43;

  /// 設定画面のテストで読み上げる距離（m）。
  static const sampleDistanceM = 500.0;

  final Duration delay;

  /// false なら読み上げない。`flutter test` 実行中と Web では既定で false。
  final bool enabled;

  /// テスト用。指定すると FlutterTts を使わずにこれを呼ぶ。
  final Future<void> Function(String text)? _speakOverride;

  FlutterTts? _tts;
  Future<bool>? _ready;
  Timer? _pending;

  static bool get _platformSupported {
    if (kIsWeb) return false;
    // flutter test ではプラットフォームチャネルが実装されていないため読み上げない。
    if (Platform.environment.containsKey('FLUTTER_TEST')) return false;
    return Platform.isAndroid || Platform.isIOS;
  }

  /// [delay] のあとに [text] を読み上げる。続けて呼ばれたら、まだ読んでいない古い文は捨てる。
  void speakAfterDelay(String text) {
    if (!enabled) return;
    _pending?.cancel();
    _pending = Timer(delay, () {
      _pending = null;
      unawaited(speakNow(text));
    });
  }

  /// すぐに読み上げる。失敗しても例外は投げない。
  Future<void> speakNow(String text) async {
    if (!enabled) return;
    try {
      final override = _speakOverride;
      if (override != null) {
        await override(text);
        return;
      }
      if (!await (_ready ??= _init())) {
        // 音声データのダウンロード後などに使えるようになるので、次の通知でもう一度試す。
        _ready = null;
        return;
      }
      final tts = _tts!;
      await tts.stop();
      await tts.speak(text);
    } catch (e) {
      debugPrint('距離の読み上げに失敗しました: $e');
    }
  }

  /// 日本語・自然な速度と音量で初期化する。日本語が使えなければ false（以降は読み上げない）。
  Future<bool> _init() async {
    try {
      final tts = FlutterTts();
      tts.setErrorHandler((msg) => debugPrint('読み上げエラー: $msg'));
      if (Platform.isIOS) {
        await tts.setSharedInstance(true);
        // マナーモードでも読み上げ、音楽は止めずに音量だけ下げる。
        await tts.setIosAudioCategory(IosTextToSpeechAudioCategory.playback, [
          IosTextToSpeechAudioCategoryOptions.duckOthers,
          IosTextToSpeechAudioCategoryOptions.interruptSpokenAudioAndMixWithOthers,
        ], IosTextToSpeechAudioMode.voicePrompt);
      } else if (Platform.isAndroid) {
        // ナビの音声案内と同じ扱いにして、音楽の音量を一時的に下げる。
        await tts.setAudioAttributesForNavigation();
      }
      final available = await tts.isLanguageAvailable('ja-JP');
      if (available != true) {
        debugPrint('日本語の読み上げ音声がないため、距離の読み上げはしません');
        return false;
      }
      await tts.setLanguage('ja-JP');
      await tts.setSpeechRate(speechRate);
      await tts.setVolume(1.0);
      await tts.setPitch(1.0);
      _tts = tts;
      return true;
    } catch (e) {
      debugPrint('読み上げを初期化できませんでした: $e');
      return false;
    }
  }

  void dispose() {
    _pending?.cancel();
    _pending = null;
    unawaited(_tts?.stop().catchError((_) => null));
  }

  /// 読み上げ用の距離。「およそ 800メートル」「およそ 1.5キロ」「およそ 2キロ」。
  ///
  /// 1km 未満は 100m 単位、1km 以上は [AlertService.approachText] と同じく 0.1km 単位で丸める。
  static String spokenDistance(double meters) {
    final km = double.parse((meters / 1000).toStringAsFixed(1));
    if (km >= 1) {
      final k = km == km.roundToDouble() ? '${km.toInt()}' : km.toStringAsFixed(1);
      return 'およそ $kキロ';
    }
    final m = ((meters / 100).round() * 100).clamp(100, 900);
    return 'およそ $mメートル';
  }

  /// 「この先。およそ 800メートル先、エゾシカ注意区域です。注意して走行してください。」
  /// 句点・読点で間を空け、距離と注意が分かれて聞こえるようにする。
  /// 区域の手前 [insideM] 未満なら「まもなく、エゾシカ注意区域です。…」。
  static String approachSpeech(double distanceToEdgeM, {double insideM = 50}) {
    if (distanceToEdgeM < insideM) {
      return 'まもなく、$zoneLabelです。注意して走行してください。';
    }
    return 'この先。${spokenDistance(distanceToEdgeM)}先、$zoneLabelです。注意して走行してください。';
  }
}
