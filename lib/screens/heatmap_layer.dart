import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

/// ヒートマップの1点。
class HeatPoint {
  const HeatPoint(this.point, this.value);

  final LatLng point;

  /// [HeatmapMode.density] では重み（件数など）、[HeatmapMode.level] では区分（0 始まり）。
  final double value;
}

enum HeatmapMode {
  /// 近くの点の重みを足し合わせ、表示範囲内の最大値に対する割合で色を付ける。
  density,

  /// 近くにある点のうち区分が最も高いものの色で塗る（危険度用）。
  level,
}

/// 点のまわりをぼかして塗るヒートマップ。半径は画面上のピクセルで決まるので、
/// 縮小すると近くの点がまとまり、拡大すると分かれる。
class HeatmapLayer extends StatelessWidget {
  const HeatmapLayer({
    super.key,
    required this.points,
    required this.mode,
    required this.colors,
    this.radiusPx = 18,
    this.minRadiusM = 0,
    this.minMax = 1,
    this.opacity = 0.8,
  });

  final List<HeatPoint> points;
  final HeatmapMode mode;

  /// density：少ない→多いのグラデーション。level：区分ごとの色。
  final List<Color> colors;

  /// ぼかしの半径（px）。
  final double radiusPx;

  /// 拡大したときにぼかしがこの距離（m）より小さくならないようにする。
  final double minRadiusM;

  /// density で、表示範囲内の最大値がこれより小さくても、これを最大として扱う
  /// （点が1つだけのときに真っ赤にならないように）。
  final double minMax;

  final double opacity;

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    return MobileLayerTransformer(
      child: CustomPaint(
        size: camera.size,
        painter: _HeatmapPainter(layer: this, camera: camera),
      ),
    );
  }
}

class _HeatmapPainter extends CustomPainter {
  _HeatmapPainter({required this.layer, required this.camera});

  final HeatmapLayer layer;
  final MapCamera camera;

  static const _cell = 4.0; // 1マスの大きさ（px）
  static const _alphaSteps = 12;

  @override
  void paint(Canvas canvas, Size size) {
    if (layer.points.isEmpty) return;

    final metersPerPx =
        156543.03392 * math.cos(camera.center.latitude * math.pi / 180) / math.pow(2, camera.zoom);
    final radius = math.max(layer.radiusPx, layer.minRadiusM / metersPerPx);
    final r2 = radius * radius;

    final cols = (size.width / _cell).ceil() + 1;
    final rows = (size.height / _cell).ceil() + 1;
    final density = layer.mode == HeatmapMode.density;
    final value = Float32List(cols * rows); // density：合計、level：優先度
    final weight = density ? null : Float32List(cols * rows); // level：濃さ
    final level = density ? null : (Int8List(cols * rows)..fillRange(0, cols * rows, -1));

    final cr = (radius / _cell).ceil();
    for (final p in layer.points) {
      final o = camera.getOffsetFromOrigin(p.point);
      if (o.dx < -radius || o.dy < -radius || o.dx > size.width + radius || o.dy > size.height + radius) {
        continue;
      }
      final cx = (o.dx / _cell).floor();
      final cy = (o.dy / _cell).floor();
      for (var y = math.max(0, cy - cr); y <= math.min(rows - 1, cy + cr); y++) {
        final dy = (y + 0.5) * _cell - o.dy;
        for (var x = math.max(0, cx - cr); x <= math.min(cols - 1, cx + cr); x++) {
          final dx = (x + 0.5) * _cell - o.dx;
          final d2 = dx * dx + dy * dy;
          if (d2 >= r2) continue;
          final t = 1 - d2 / r2;
          final k = t * t; // 中心 1 → 縁 0 のなめらかな山
          final i = y * cols + x;
          if (density) {
            value[i] += p.value * k;
          } else {
            // 区分の高い点を優先しつつ、遠い縁が近くの中心を上書きしないようにする
            final priority = p.value * 0.5 + k;
            if (priority > value[i]) {
              value[i] = priority;
              weight![i] = k;
              level![i] = p.value.round();
            }
          }
        }
      }
    }

    // 色ごとにまとめて点（正方形）として描く
    final buckets = <int, List<double>>{};
    void add(int bucket, int i) {
      final list = buckets.putIfAbsent(bucket, () => <double>[]);
      list
        ..add((i % cols + 0.5) * _cell)
        ..add((i ~/ cols + 0.5) * _cell);
    }

    final colorSteps = density ? 24 : layer.colors.length;
    var max = layer.minMax;
    if (density) {
      for (final v in value) {
        if (v > max) max = v;
      }
    }
    for (var i = 0; i < value.length; i++) {
      if (density) {
        final n = math.min(1.0, value[i] / max);
        if (n < 0.02) continue;
        // 弱いところほど薄くするため、色と濃さを同じ値から決める
        final c = (math.sqrt(n) * (colorSteps - 1)).round();
        final a = (math.min(1.0, math.sqrt(n) * 1.6) * _alphaSteps).ceil();
        add(c * 100 + a, i);
      } else {
        final l = level![i];
        if (l < 0) continue;
        final a = (math.min(1.0, weight![i] * 1.3) * _alphaSteps).ceil();
        if (a == 0) continue;
        add(l.clamp(0, colorSteps - 1) * 100 + a, i);
      }
    }

    final paint = Paint()
      ..strokeWidth = _cell + 0.5 // すき間が出ないよう少し重ねる
      ..strokeCap = StrokeCap.square;
    for (final MapEntry(key: bucket, value: pts) in buckets.entries) {
      final c = bucket ~/ 100;
      final a = (bucket % 100) / _alphaSteps;
      final color = density ? _gradient(c / (colorSteps - 1)) : layer.colors[c];
      paint.color = color.withValues(alpha: a * layer.opacity);
      canvas.drawRawPoints(ui.PointMode.points, Float32List.fromList(pts), paint);
    }
  }

  Color _gradient(double t) {
    final colors = layer.colors;
    if (colors.length == 1) return colors.first;
    final pos = t * (colors.length - 1);
    final i = math.min(pos.floor(), colors.length - 2);
    return Color.lerp(colors[i], colors[i + 1], pos - i)!;
  }

  @override
  bool shouldRepaint(_HeatmapPainter old) => old.camera != camera || old.layer != layer;
}
