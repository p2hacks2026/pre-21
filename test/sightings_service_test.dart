import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shikadoko/services/sightings_service.dart';

void main() {
  const body = {
    'days': 90,
    'since': '2026-09-13T08:00:00Z',
    'cellSize': 'JIS 3次メッシュ（約1km）',
    'total': 5,
    'cells': [
      {'lat': 44.10417, 'lon': 142.30625, 'count': 3, 'detections': 2},
      {'lat': 42.90417, 'lon': 143.20625, 'count': 2, 'detections': 1},
      {'lat': 'bad', 'lon': 143.0, 'count': 1}, // 形の違う行は読み飛ばす
    ],
  };

  test('公開 API の集計を読む', () async {
    late Uri requested;
    final client = MockClient((req) async {
      requested = req.url;
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
    });
    final s = await SightingsService(client: client, baseUrl: 'https://example.test').fetch(days: 30);
    expect(requested.toString(), 'https://example.test/api/public/sightings?days=30');
    expect(s.days, 90);
    expect(s.total, 5);
    expect(s.cells.length, 2);
    expect(s.cells.first.point.latitude, 44.10417);
    expect(s.cells.first.count, 3);
    expect(s.cells.first.detections, 2);
  });

  test('サーバーがエラーを返したら例外', () async {
    final client = MockClient((_) async => http.Response('oops', 503));
    expect(
      SightingsService(client: client, baseUrl: 'https://example.test').fetch(),
      throwsA(isA<SightingsUnavailable>()),
    );
  });
}
