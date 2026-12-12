import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

/// カメラで見つけたシカの、約1km四方のマス（JIS 3次メッシュ）1つ分。
class SightingCell {
  const SightingCell({required this.point, required this.count, required this.detections});

  /// マスの中心（元の検出の位置ではない）。
  final LatLng point;

  /// このマスで見つかったシカの数の合計。
  final int count;

  /// このマスでの検出の回数。
  final int detections;
}

/// カメラで見つけたシカの集計。
class Sightings {
  const Sightings({required this.days, required this.total, required this.cells, required this.fetchedAt});

  /// 直近何日分か。
  final int days;

  /// シカの数の合計。
  final int total;
  final List<SightingCell> cells;
  final DateTime fetchedAt;
}

/// 車のダッシュボードのカメラ（hardware/）が見つけたシカを、サーバー（shikadoko-backend）の
/// 公開 API（GET /api/public/sightings）から取る。API キーは要らない。
///
/// サーバーは、カメラの ID・画像・正確な時刻と位置を返さず、位置を約1kmのマスの中心に丸めて返す。
class SightingsService {
  SightingsService({http.Client? client, String? baseUrl})
      : _client = client ?? http.Client(),
        _baseUrl = baseUrl ?? defaultBaseUrl;

  /// サーバーの URL。`--dart-define=SHIKADOKO_API=https://...` で変えられる。
  static const defaultBaseUrl =
      String.fromEnvironment('SHIKADOKO_API', defaultValue: 'https://shikadoko-backend-qczn.onrender.com');

  /// Render の無料プランは、しばらく使われないと止まり、起動に数十秒かかる。
  static const timeout = Duration(seconds: 60);

  final http.Client _client;
  final String _baseUrl;

  Future<Sightings> fetch({int days = 90}) async {
    final url = Uri.parse('$_baseUrl/api/public/sightings?days=$days');
    final res = await _client.get(url).timeout(timeout);
    if (res.statusCode != 200) {
      throw SightingsUnavailable('HTTP ${res.statusCode}');
    }
    return parse(jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>, DateTime.now());
  }

  static Sightings parse(Map<String, dynamic> json, DateTime fetchedAt) {
    final cells = [
      for (final c in (json['cells'] as List? ?? const []))
        if (c is Map && c['lat'] is num && c['lon'] is num && c['count'] is num)
          SightingCell(
            point: LatLng((c['lat'] as num).toDouble(), (c['lon'] as num).toDouble()),
            count: (c['count'] as num).toInt(),
            detections: (c['detections'] as num?)?.toInt() ?? 0,
          ),
    ];
    return Sightings(
      days: (json['days'] as num?)?.toInt() ?? 0,
      total: (json['total'] as num?)?.toInt() ?? cells.fold(0, (s, c) => s + c.count),
      cells: cells,
      fetchedAt: fetchedAt,
    );
  }

  void close() => _client.close();
}

class SightingsUnavailable implements Exception {
  const SightingsUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}
