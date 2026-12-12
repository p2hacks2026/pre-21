import 'dart:typed_data';

/// 通知に使う独自音声（#42）。
///
/// `assets/notify_se/` に置いた音声ファイルのうち、ファイル名順で最初の1つを使う。
/// Android ではビルド時に `android/app/build.gradle.kts` の `syncNotifySounds` タスクが
/// 同じ規則で選んだファイルを `res/raw/<rawName>` にコピーする。
/// 選び方と名前の付け方を変えるときは、Gradle 側も同じように変えること。
class NotifySound {
  const NotifySound({required this.assetPath, required this.hash});

  static const assetDir = 'assets/notify_se/';
  static const extensions = {'wav', 'mp3', 'ogg', 'm4a'};

  /// Android の res/raw に置くときの接頭辞。ほかの raw リソースと区別し、古いファイルの掃除に使う。
  static const rawPrefix = 'notify_se_';

  final String assetPath;

  /// 音声ファイルの中身から求めた値。差し替えたら通知チャンネルを作り直すために使う。
  final String hash;

  String get fileName => assetPath.substring(assetPath.lastIndexOf('/') + 1);

  /// `RawResourceAndroidNotificationSound` に渡す名前（拡張子なし）。
  String get rawName => rawResourceName(fileName);

  /// Android の通知チャンネル ID。音声ファイルの名前か中身が変わると別のチャンネルになる。
  String get channelId => 'deer_alert_${rawName}_$hash';

  /// アセットの一覧から通知音に使うファイルを選ぶ。なければ null。
  static String? pick(Iterable<String> assets) {
    final candidates = assets.where((a) {
      if (!a.startsWith(assetDir)) return false;
      final name = a.substring(assetDir.length);
      if (name.contains('/') || name.startsWith('.')) return false;
      final dot = name.lastIndexOf('.');
      return dot > 0 && extensions.contains(name.substring(dot + 1).toLowerCase());
    }).toList()
      ..sort();
    return candidates.isEmpty ? null : candidates.first;
  }

  /// Android のリソース名に使える形（英小文字・数字・_）にする。
  static String rawResourceName(String fileName) {
    final dot = fileName.lastIndexOf('.');
    final base = dot > 0 ? fileName.substring(0, dot) : fileName;
    return rawPrefix + base.toLowerCase().replaceAll(RegExp('[^a-z0-9_]'), '_');
  }

  /// FNV-1a（32bit）を16進8桁で返す。暗号用途ではなく、差し替えを見分けるだけ。
  static String fnv1a32(Uint8List bytes) {
    var h = 0x811c9dc5;
    for (final b in bytes) {
      h ^= b;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }
}
