import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 通知距離 (F2) と表示モードの設定。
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
