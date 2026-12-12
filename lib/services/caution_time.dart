import 'sun_times.dart';

/// 警戒時間：エゾシカが道路に出やすい、日の入り前から日の出までの時間帯。
///
/// 危険度の計算には使わず、走行画面の表示と、入ったときの通知だけに使う。
/// 時刻ごとの倍率は根拠が足りないため使わない（Issue #7）。
/// 道警の令和7年の集計では、16〜20時に事故の51%が集中している（交通量は24%）。
class CautionPeriod {
  const CautionPeriod({
    required this.start,
    required this.sunset,
    required this.sunrise,
  });

  /// 警戒時間の始まり（日の入りの [cautionBeforeSunset] 前）。
  final DateTime start;

  /// 日の入り。
  final DateTime sunset;

  /// 日の出（警戒時間の終わり）。
  final DateTime sunrise;

  DateTime get end => sunrise;
}

/// 日の入りのどれだけ前から警戒時間にするか。
const cautionBeforeSunset = Duration(hours: 1);

/// [now] に、緯度 [lat]・経度 [lon] の地点が警戒時間なら、その時間帯を返す。違えば null。
///
/// 「今日」は、その地点の太陽の動きに合わせた日付（UTC ＋ 経度 × 4分）で決める。
/// 端末のタイムゾーン設定に左右されないようにするため。北海道では日本時間とほぼ同じ。
CautionPeriod? cautionPeriodAt(DateTime now, double lat, double lon) {
  final solar = now.toUtc().add(Duration(minutes: (lon * 4).round()));
  final (y, m, d) = (solar.year, solar.month, solar.day);
  final today = sunTimesOn(y, m, d, lat, lon);
  if (today == null) return null;
  if (now.isBefore(today.sunrise)) {
    final prev = DateTime.utc(y, m, d - 1);
    final yesterday = sunTimesOn(prev.year, prev.month, prev.day, lat, lon);
    if (yesterday == null) return null;
    return CautionPeriod(
      start: yesterday.sunset.subtract(cautionBeforeSunset),
      sunset: yesterday.sunset,
      sunrise: today.sunrise,
    );
  }
  final start = today.sunset.subtract(cautionBeforeSunset);
  if (now.isBefore(start)) return null;
  final next = DateTime.utc(y, m, d + 1);
  final tomorrow = sunTimesOn(next.year, next.month, next.day, lat, lon);
  if (tomorrow == null) return null;
  return CautionPeriod(
    start: start,
    sunset: today.sunset,
    sunrise: tomorrow.sunrise,
  );
}

/// 走行中に警戒時間へ入ったかを見張る。
///
/// 走行モードを始めた時点ですでに警戒時間なら、画面の表示だけで通知はしない。
/// 位置が東西に動くと日の入りの時刻が数秒ずれ、境目で入ったり出たりして見えることがあるので、
/// 一度通知したら [renotifyAfter] が過ぎるまでは通知しない。
class CautionWatcher {
  static const renotifyAfter = Duration(hours: 12);

  CautionPeriod? period;
  bool _started = false;
  DateTime? _notifiedAt;

  void reset() {
    period = null;
    _started = false;
  }

  /// 判定し直す。警戒時間に入ったばかりで通知すべきなら true。
  bool update(DateTime now, double lat, double lon) {
    final before = period;
    period = cautionPeriodAt(now, lat, lon);
    final wasStarted = _started;
    _started = true;
    if (!wasStarted || before != null || period == null) return false;
    final last = _notifiedAt;
    if (last != null && now.difference(last) < renotifyAfter) return false;
    _notifiedAt = now;
    return true;
  }
}

/// 端末の時刻での「16:05」のような表示。
String formatClock(DateTime t) {
  final l = t.toLocal();
  return '${l.hour}:${l.minute.toString().padLeft(2, '0')}';
}
