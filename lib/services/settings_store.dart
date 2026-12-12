import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 通知距離 (F2)・通知の間隔・通知音・表示モードの設定。
class SettingsStore extends ChangeNotifier {
  SettingsStore._(this._prefs);

  final SharedPreferences _prefs;

  static const presetsKm = [1.0, 5.0, 10.0];
  static const minKm = 0.1;
  static const maxKm = 50.0;
  static const _key = 'notifyDistanceKm';

  static Future<SettingsStore> load() async =>
      SettingsStore._(await SharedPreferences.getInstance());

  double get notifyDistanceKm => _prefs.getDouble(_key) ?? 5.0;
  double get notifyDistanceM => notifyDistanceKm * 1000;
  bool get isPreset => presetsKm.contains(notifyDistanceKm);

  /// 通知どうしの最短の間隔（分）の選択肢。0 は制限なし。
  static const intervalPresetsMin = [3, 5, 10, 15, 0];
  static const defaultIntervalMin = 10;
  static const _intervalKey = 'alertIntervalMin';

  int get alertIntervalMin => _prefs.getInt(_intervalKey) ?? defaultIntervalMin;
  Duration get alertInterval => Duration(minutes: alertIntervalMin);

  Future<void> setAlertIntervalMin(int minutes) async {
    await _prefs.setInt(_intervalKey, minutes.clamp(0, 60));
    notifyListeners();
  }

  static const _exitKey = 'notifyOnExit';

  /// 危険区間を抜けたときに知らせるか。音は鳴らさず、通知だけを出す。
  bool get notifyOnExit => _prefs.getBool(_exitKey) ?? true;

  Future<void> setNotifyOnExit(bool on) async {
    await _prefs.setBool(_exitKey, on);
    notifyListeners();
  }

  static const _soundKey = 'notifySound';

  /// 接近の通知で音を鳴らすか（#42）。オフでも通知とバイブレーションは出す。
  bool get notifySound => _prefs.getBool(_soundKey) ?? true;

  Future<void> setNotifySound(bool on) async {
    await _prefs.setBool(_soundKey, on);
    notifyListeners();
  }

  static const _darkKey = 'darkTheme';

  /// 表示モード。初期値はダーク（夜間の運転でまぶしくないように）。
  bool get darkTheme => _prefs.getBool(_darkKey) ?? true;

  Future<void> setDarkTheme(bool dark) async {
    await _prefs.setBool(_darkKey, dark);
    notifyListeners();
  }

  Future<void> setNotifyDistanceKm(double km) async {
    await _prefs.setDouble(_key, km.clamp(minKm, maxKm).toDouble());
    notifyListeners();
  }

  /// 入力欄の文字列を km に変換する。範囲外や数値でなければ null。
  static double? parseKm(String text) {
    final v = double.tryParse(text.trim().replaceAll('，', '.').replaceAll(',', '.'));
    if (v == null || v.isNaN || v < minKm || v > maxKm) return null;
    return v;
  }
}

String formatKm(double km) =>
    km == km.roundToDouble() ? '${km.toInt()}km' : '${km.toStringAsFixed(1)}km';
