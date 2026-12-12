import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'approach_alerter.dart';
import 'caution_time.dart';
import 'distance_speaker.dart';
import 'notify_sound.dart';
import 'settings_store.dart' show formatKm;

/// 通知音つきのローカル通知を出す (F1)。
/// 画面が消えていても鳴るよう、OS の通知として出す (N2)。
class AlertService {
  AlertService({DistanceSpeaker? speaker}) : speaker = speaker ?? DistanceSpeaker();

  final _plugin = FlutterLocalNotificationsPlugin();

  /// 通知音のあとに距離を読み上げる。通知音がオフのときは読み上げない。
  final DistanceSpeaker speaker;
  int _nextId = 100;

  /// 通知音を鳴らすか（距離の読み上げも同じ設定に従う）。DriveMonitor が設定（[SettingsStore.notifySound]）につなぐ。
  bool Function() isSoundEnabled = () => true;

  /// `assets/notify_se/` の独自音声。置かれていなければ null で、端末の標準の通知音を使う（#42）。
  NotifySound? get customSound => _customSound;
  NotifySound? _customSound;

  /// Android の通知チャンネルは作ったあとで音を変えられないため、音ごとに ID を分ける。
  static const _defaultChannelId = 'deer_alert_default';
  static const _silentChannelId = 'deer_alert_silent';
  static const _channelName = 'エゾシカ危険区域の接近';
  static const _channelDescription = '危険度の高い区域に近づいたときに通知音でお知らせします';

  NotificationDetails _details() {
    final custom = _customSound;
    final play = isSoundEnabled();
    final (channelId, channelName) = !play
        ? (_silentChannelId, '$_channelName（音なし）')
        : custom == null
            ? (_defaultChannelId, _channelName)
            : (custom.channelId, '$_channelName（${custom.fileName}）');
    return NotificationDetails(
      android: AndroidNotificationDetails(
        channelId,
        channelName,
        channelDescription: _channelDescription,
        importance: Importance.max,
        priority: Priority.high,
        playSound: play,
        sound: play && custom != null ? RawResourceAndroidNotificationSound(custom.rawName) : null,
        enableVibration: true,
        category: AndroidNotificationCategory.navigation,
        ticker: 'エゾシカ注意',
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBanner: true,
        presentList: true,
        presentSound: play,
        interruptionLevel: InterruptionLevel.active,
      ),
    );
  }

  /// 独自音声の通知が出せなかったとき（res/raw に同期されていないなど）は標準の音で出し直す。
  Future<void> _showAlert({required int id, required String title, required String body}) async {
    try {
      await _plugin.show(id: id, title: title, body: body, notificationDetails: _details());
    } on PlatformException catch (e) {
      if (_customSound == null || !isSoundEnabled()) rethrow;
      debugPrint('独自の通知音で通知できませんでした。標準の音にします: $e');
      _customSound = null;
      await _plugin.show(id: id, title: title, body: body, notificationDetails: _details());
    }
  }

  /// `assets/notify_se/` を調べて、通知に使う独自音声を決める。
  Future<void> _loadCustomSound() async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final path = NotifySound.pick(manifest.listAssets());
      if (path == null) return;
      final bytes = await rootBundle.load(path);
      _customSound = NotifySound(
        assetPath: path,
        hash: NotifySound.fnv1a32(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)),
      );
    } catch (e) {
      debugPrint('通知音のファイルを読めませんでした: $e');
    }
  }

  /// 使わなくなった接近通知のチャンネル（音声ファイルを差し替える前のものなど）を消す。
  Future<void> _deleteStaleChannels() async {
    if (!Platform.isAndroid) return;
    final android =
        _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) return;
    final keep = {_silentChannelId, _customSound?.channelId ?? _defaultChannelId};
    for (final ch in await android.getNotificationChannels() ?? const <AndroidNotificationChannel>[]) {
      if (ch.id.startsWith('deer_alert') && !keep.contains(ch.id)) {
        await android.deleteNotificationChannel(channelId: ch.id);
      }
    }
  }

  Future<void> init() async {
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
          defaultPresentAlert: true,
          defaultPresentBanner: true,
          defaultPresentSound: true,
        ),
      ),
    );
    await _loadCustomSound();
    try {
      await _deleteStaleChannels();
    } catch (e) {
      debugPrint('古い通知チャンネルを消せませんでした: $e');
    }
  }

  /// 通知の許可を求める。拒否されたら false。
  Future<bool> requestPermission() async {
    if (Platform.isAndroid) {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      return await android?.requestNotificationsPermission() ?? true;
    }
    if (Platform.isIOS) {
      final ios = _plugin
          .resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
      return await ios?.requestPermissions(alert: true, sound: true) ?? false;
    }
    return true;
  }

  Future<void> notifyApproach(List<DangerStretch> fresh) async {
    if (fresh.isEmpty) return;
    final first = fresh.first;
    final more = fresh.length > 1 ? '（ほか${fresh.length - 1}区間）' : '';
    await _showAlert(
      id: _nextId++,
      title: 'エゾシカ注意：危険度 ${first.level.label}',
      body: '${approachText(first)}$more。速度を落として走行してください。',
    );
    _speakAfterSound(DistanceSpeaker.approachSpeech(first.distanceToEdgeM));
  }

  /// 通知音が鳴る設定なら、通知音と重ならないよう少し待ってから読み上げる。
  void _speakAfterSound(String text) {
    if (!isSoundEnabled()) return;
    speaker.speakAfterDelay(text);
  }

  /// 「この先 約2km、約5kmの危険区間（国道44号 厚岸町付近）」のような文。
  static String approachText(DangerStretch s) {
    String km(double m) => formatKm(double.parse((m / 1000).toStringAsFixed(1)));
    final where = s.distanceToEdgeM < 50 ? '危険区間を走行中' : 'この先 約${km(s.distanceToEdgeM)}';
    final length = s.zones.length > 1 ? '約${km(s.lengthM)}の危険区間' : '危険区域';
    return '$where、$length（${s.nearest.risk.zone.name}）';
  }

  /// 危険区間を抜けたことを知らせる。音は鳴らさない。
  Future<void> notifyExit() => _plugin.show(
        id: 3,
        title: '危険区間を抜けました',
        body: '引き続き安全運転を心がけましょう。',
        notificationDetails: _quietDetails,
      );

  static const _quietDetails = NotificationDetails(
    android: AndroidNotificationDetails(
      'deer_exit',
      '危険区間の通過',
      channelDescription: '危険区間を抜けたときに音を鳴らさずにお知らせします',
      importance: Importance.low,
      priority: Priority.low,
      playSound: false,
      enableVibration: false,
      category: AndroidNotificationCategory.navigation,
    ),
    iOS: DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentSound: false,
      interruptionLevel: InterruptionLevel.passive,
    ),
  );

  /// 警戒時間（日の入り1時間前〜日の出）に入ったことを知らせる。区域の通知と区別するため音は鳴らさない。
  Future<void> notifyCaution(CautionPeriod c) => _plugin.show(
        id: 4,
        title: 'シカが道路に出やすい時間帯です',
        body: '日の入りは${formatClock(c.sunset)}。日の出（${formatClock(c.sunrise)}）まで、速度を控えめに走行してください。',
        notificationDetails: _cautionDetails,
      );

  static const _cautionDetails = NotificationDetails(
    android: AndroidNotificationDetails(
      'deer_caution',
      '薄暮・夜間の注意',
      channelDescription: 'エゾシカが道路に出やすい日の入り前から日の出までの時間帯に入ったときに、音を鳴らさずにお知らせします',
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      playSound: false,
      enableVibration: false,
      category: AndroidNotificationCategory.navigation,
    ),
    iOS: DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentSound: false,
      interruptionLevel: InterruptionLevel.passive,
    ),
  );

  /// 走行モードが位置情報の問題で止まったことを知らせる。
  Future<void> notifyStopped() => _showAlert(
        id: 2,
        title: 'しかどこ：走行モードが止まりました',
        body: '位置情報を取得できないため、危険区域への接近を通知できません。アプリを開いて確認してください。',
      );

  /// 走行中と同じ設定（音・チャンネル）でテスト通知を出し、通知音のあとにサンプルの距離を読み上げる。
  Future<void> test() async {
    await _showAlert(
      id: 1,
      title: 'しかどこ：テスト通知',
      body: switch ((isSoundEnabled(), _customSound)) {
        (false, _) => '通知音はオフです。走行中は音を鳴らさずにお知らせします。',
        (true, null) => '走行中はこの音（端末の標準の通知音）と距離の読み上げでお知らせします。',
        (true, final s?) => '走行中はこの音（${s.fileName}）と距離の読み上げでお知らせします。',
      },
    );
    _speakAfterSound(DistanceSpeaker.approachSpeech(DistanceSpeaker.sampleDistanceM));
  }
}
