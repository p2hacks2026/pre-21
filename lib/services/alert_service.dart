import 'dart:io' show Platform;

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'approach_alerter.dart';
import 'caution_time.dart';
import 'settings_store.dart' show formatKm;

/// 通知音つきのローカル通知を出す (F1)。
/// 画面が消えていても鳴るよう、OS の通知として出す (N2)。
class AlertService {
  final _plugin = FlutterLocalNotificationsPlugin();
  int _nextId = 100;

  static const _channelId = 'deer_alert';

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      _channelId,
      'エゾシカ危険区域の接近',
      channelDescription: '危険度の高い区域に近づいたときに通知音でお知らせします',
      importance: Importance.max,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      category: AndroidNotificationCategory.navigation,
      ticker: 'エゾシカ注意',
    ),
    iOS: DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentSound: true,
      interruptionLevel: InterruptionLevel.active,
    ),
  );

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
    await _plugin.show(
      id: _nextId++,
      title: 'エゾシカ注意：危険度 ${first.level.label}',
      body: '${approachText(first)}$more。速度を落として走行してください。',
      notificationDetails: _details,
    );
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
  Future<void> notifyStopped() => _plugin.show(
        id: 2,
        title: 'しかどこ：走行モードが止まりました',
        body: '位置情報を取得できないため、危険区域への接近を通知できません。アプリを開いて確認してください。',
        notificationDetails: _details,
      );

  Future<void> test() => _plugin.show(
        id: 1,
        title: 'しかどこ：テスト通知',
        body: '走行中はこの音でお知らせします。',
        notificationDetails: _details,
      );
}
