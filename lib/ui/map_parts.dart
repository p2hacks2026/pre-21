import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart' hide Path;

import 'theme.dart';

/// OpenStreetMap のタイル。ダーク表示のときはデザインに合わせて暗くする。
TileLayer baseTiles(BuildContext context) => TileLayer(
      urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      userAgentPackageName: 'com.example.shikadoko',
      tileBuilder: Theme.of(context).brightness == Brightness.dark ? darkModeTileBuilder : null,
    );

/// 現在地のマーカー。走行中は進行方向の矢印、止まっているときは青い点。
Marker positionMarker(Position p, {required bool driving}) => Marker(
      point: LatLng(p.latitude, p.longitude),
      width: 52,
      height: 52,
      child: driving
          ? Transform.rotate(
              angle: (p.heading.isFinite ? p.heading : 0) * math.pi / 180,
              child: Stack(alignment: Alignment.center, children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0x38BFF286)),
                ),
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0xFFC7F78F),
                    border: Border.all(color: const Color(0xFF152119), width: 2),
                  ),
                  alignment: Alignment.center,
                  child: const CustomPaint(size: Size(24, 24), painter: _ArrowPainter()),
                ),
              ]),
            )
          : Stack(alignment: Alignment.center, children: [
              Container(
                width: 52,
                height: 52,
                decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0x2EA8E3FF)),
              ),
              Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFFA8E3FF),
                  border: Border.all(color: const Color(0xFFE6F8FF), width: 2.5),
                ),
              ),
            ]),
    );

/// 進行方向の矢印（デザインの m0-8 6 13-6-2-6 2z を 24×24 に置いたもの）。
class _ArrowPainter extends CustomPainter {
  const _ArrowPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    final path = Path()
      ..moveTo(12 * s, 4 * s)
      ..lineTo(18 * s, 17 * s)
      ..lineTo(12 * s, 15 * s)
      ..lineTo(6 * s, 17 * s)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0xFF19301D));
  }

  @override
  bool shouldRepaint(_ArrowPainter oldDelegate) => false;
}

/// 地図の出典表示（OpenStreetMap の利用条件）。
class OsmAttribution extends StatelessWidget {
  const OsmAttribution({super.key});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: context.shika.mapPanel.withValues(alpha: 0.8),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text('© OpenStreetMap contributors',
            style: TextStyle(fontSize: 10, color: context.shika.muted)),
      );
}
