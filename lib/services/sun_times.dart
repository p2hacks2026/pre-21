import 'dart:math' as math;

/// 日の出・日の入り（日没）の時刻を端末の中で計算する。通信は使わない。
///
/// ## 計算のしかた
/// アメリカ海洋大気庁（NOAA）の Solar Calculator と同じ式で、太陽の位置から求める。
///
/// 1. 日付からユリウス世紀 T（2000年1月1日12時からの経過、100年単位）を出す
/// 2. T から太陽の平均黄経・平均近点角・地球の軌道離心率を出し、中心差を足して
///    太陽の視黄経を求める（章動による補正を含む）
/// 3. 黄道傾斜角を使って、太陽の赤緯 δ（天の赤道からの角度）を出す
/// 4. 均時差 E（実際の太陽と、一定の速さで動くと仮定した太陽とのずれ。年に±16分ほど）を出す
/// 5. 南中時刻（UTC、分）＝ 720 − 4 × 経度 − E
/// 6. 太陽が「沈む高さ」になる時角 H を次の式で求める
///    cos H ＝ cos 90.833° ÷ (cos φ × cos δ) − tan φ × tan δ　（φ は緯度）
/// 7. 日の出 ＝ 南中 − 4H 分、日の入り ＝ 南中 ＋ 4H 分
///
/// 90.833° は「太陽の上端が地平線に接する」ときの天頂からの角度で、
/// 地平線付近の大気による浮き上がり（大気差）34′ と太陽の見かけの半径 16′ を足したもの。
/// 国立天文台の暦と同じ定義。
///
/// 太陽の位置は時刻によって少しずつ変わるので、5〜7 を日の出・日の入りのおよその時刻で
/// もう一度計算し直す。標高（山の上は早く日が昇る）と地形（山に隠れる）は考えない。
/// 北海道ではこの2つを除けば、国立天文台の値との差は1〜2分以内。
class SunTimes {
  const SunTimes({required this.sunrise, required this.sunset});

  /// 日の出（UTC）。
  final DateTime sunrise;

  /// 日の入り＝日没（UTC）。
  final DateTime sunset;
}

/// 太陽の上端が地平線に接するときの天頂距離（度）。90° ＋ 大気差 34′ ＋ 視半径 16′。
const sunZenithDeg = 90.833;

/// [year]年[month]月[day]日の、緯度 [lat]・経度 [lon]（東経が正）での日の出・日の入り。
///
/// 日付は、その地点での暦の日付（日本なら日本時間の日付）として扱う。
/// 白夜・極夜で太陽が昇らない・沈まない日は null（北海道では起きない）。
SunTimes? sunTimesOn(int year, int month, int day, double lat, double lon) {
  final midnightUtc = DateTime.utc(year, month, day);
  final rise = _eventMinutes(midnightUtc, lat, lon, rising: true);
  final set = _eventMinutes(midnightUtc, lat, lon, rising: false);
  if (rise == null || set == null) return null;
  return SunTimes(
    sunrise: midnightUtc.add(Duration(milliseconds: (rise * 60000).round())),
    sunset: midnightUtc.add(Duration(milliseconds: (set * 60000).round())),
  );
}

/// [midnightUtc]（その日の 0時 UTC）から数えた、日の出・日の入りの時刻（分）。
/// 日本では日の出が前日の UTC になるので、負の値になることがある。
double? _eventMinutes(
  DateTime midnightUtc,
  double lat,
  double lon, {
  required bool rising,
}) {
  final jd0 = midnightUtc.millisecondsSinceEpoch / 86400000 + 2440587.5;
  // まず南中のころで計算し、求めた時刻でもう一度計算し直す
  var minutes = 720 - 4 * lon;
  for (var i = 0; i < 3; i++) {
    final sun = _sunAt(jd0 + minutes / 1440);
    final cosH =
        math.cos(_rad(sunZenithDeg)) /
            (math.cos(_rad(lat)) * math.cos(sun.declRad)) -
        math.tan(_rad(lat)) * math.tan(sun.declRad);
    if (cosH < -1 || cosH > 1) return null;
    final hourAngleDeg = _deg(math.acos(cosH));
    final noon = 720 - 4 * lon - sun.eqTimeMin;
    minutes = rising ? noon - 4 * hourAngleDeg : noon + 4 * hourAngleDeg;
  }
  return minutes;
}

/// ユリウス日 [jd] での太陽の赤緯（ラジアン）と均時差（分）。NOAA の式そのまま。
({double declRad, double eqTimeMin}) _sunAt(double jd) {
  final t = (jd - 2451545) / 36525; // ユリウス世紀
  final l0 = (280.46646 + t * (36000.76983 + t * 0.0003032)) % 360; // 平均黄経
  final m = 357.52911 + t * (35999.05029 - 0.0001537 * t); // 平均近点角
  final e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t); // 軌道離心率
  final mr = _rad(m);
  final center =
      math.sin(mr) * (1.914602 - t * (0.004817 + 0.000014 * t)) +
      math.sin(2 * mr) * (0.019993 - 0.000101 * t) +
      math.sin(3 * mr) * 0.000289; // 中心差
  final omega = _rad(125.04 - 1934.136 * t);
  final apparentLong = l0 + center - 0.00569 - 0.00478 * math.sin(omega); // 視黄経
  final meanObliq =
      23 +
      (26 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60) / 60;
  final obliq = _rad(meanObliq + 0.00256 * math.cos(omega)); // 黄道傾斜角
  final decl = math.asin(math.sin(obliq) * math.sin(_rad(apparentLong)));

  final y = math.pow(math.tan(obliq / 2), 2).toDouble();
  final l0r = _rad(l0);
  final eqTime =
      4 *
      _deg(
        y * math.sin(2 * l0r) -
            2 * e * math.sin(mr) +
            4 * e * y * math.sin(mr) * math.cos(2 * l0r) -
            0.5 * y * y * math.sin(4 * l0r) -
            1.25 * e * e * math.sin(2 * mr),
      );
  return (declRad: decl, eqTimeMin: eqTime);
}

double _rad(double d) => d * math.pi / 180;
double _deg(double r) => r * 180 / math.pi;
