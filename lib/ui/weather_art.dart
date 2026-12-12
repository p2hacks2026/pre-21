import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../models/weather.dart';
import 'theme.dart';

/// ホームの天気カードで描き分ける天気（#41）。
enum WeatherScene {
  /// まだ取得していない・取得できない・不明。
  waiting,
  sunny,
  clearNight,
  cloudy,
  rain,
  snow,
  fog;

  static WeatherScene of(WeatherSnapshot? w, {required bool night}) => switch (w?.condition) {
        null || WeatherCondition.unknown => waiting,
        WeatherCondition.clear => night ? clearNight : sunny,
        WeatherCondition.cloudy => cloudy,
        WeatherCondition.rain => rain,
        WeatherCondition.snow => snow,
        WeatherCondition.fog => fog,
      };

  bool get animated => this != waiting;
}

/// 日の出・日の入りの目安（札幌、月ごと、時）。表示の昼夜を分けるだけなので大まかでよい。
const _sunrise = [7.0, 6.6, 5.9, 5.0, 4.3, 4.0, 4.2, 4.7, 5.3, 5.9, 6.4, 6.9];
const _sunset = [16.3, 17.0, 17.6, 18.2, 18.8, 19.2, 19.1, 18.5, 17.6, 16.8, 16.1, 16.0];

bool isNightAt(DateTime t) {
  final h = t.hour + t.minute / 60;
  return h < _sunrise[t.month - 1] || h >= _sunset[t.month - 1];
}

/// 天気ごとのカードの色。
@immutable
class WeatherPalette {
  const WeatherPalette({required this.gradient, required this.accent, required this.border});

  final List<Color> gradient;

  /// アイコンや雨粒・雪などの色。
  final Color accent;
  final Color border;

  static WeatherPalette of(WeatherScene scene, ShikaColors c) {
    final dark = identical(c, ShikaColors.dark);
    WeatherPalette p(List<Color> g, Color accent) =>
        WeatherPalette(gradient: g, accent: accent, border: Color.alphaBlend(accent.withValues(alpha: 0.28), c.edge));
    return switch ((scene, dark)) {
      (WeatherScene.waiting, _) => WeatherPalette(gradient: c.weatherGradient, accent: c.cloudStroke, border: c.edge),
      (WeatherScene.sunny, true) => p(const [Color(0xFF433A1E), Color(0xFF243023)], const Color(0xFFFFC94D)),
      (WeatherScene.sunny, false) => p(const [Color(0xFFFFF1C9), Color(0xFFF1F7E6)], const Color(0xFFE89A0C)),
      (WeatherScene.clearNight, true) => p(const [Color(0xFF1D2547), Color(0xFF1A2320)], const Color(0xFFF3E6AE)),
      (WeatherScene.clearNight, false) => p(const [Color(0xFFDCE1F6), Color(0xFFEFF2F0)], const Color(0xFFB08A1E)),
      (WeatherScene.cloudy, true) => p(const [Color(0xFF363D3E), Color(0xFF242A28)], const Color(0xFFA3AEAB)),
      (WeatherScene.cloudy, false) => p(const [Color(0xFFE6EBEC), Color(0xFFF4F6F3)], const Color(0xFF7D8886)),
      (WeatherScene.rain, true) => p(const [Color(0xFF1C2E40), Color(0xFF1C2725)], const Color(0xFF86BCEB)),
      (WeatherScene.rain, false) => p(const [Color(0xFFD8E8F6), Color(0xFFEEF4EF)], const Color(0xFF3F82C0)),
      (WeatherScene.snow, true) => p(const [Color(0xFF2D3A4A), Color(0xFF222B2E)], const Color(0xFFEAF3FF)),
      (WeatherScene.snow, false) => p(const [Color(0xFFE6F0FB), Color(0xFFF8FBFD)], const Color(0xFF7FA6D0)),
      (WeatherScene.fog, true) => p(const [Color(0xFF3A3F3C), Color(0xFF2A2F2C)], const Color(0xFFC4CCC7)),
      (WeatherScene.fog, false) => p(const [Color(0xFFE3E7E4), Color(0xFFF2F4F1)], const Color(0xFF9AA39E)),
    };
  }
}

/// 天気カードの背景の動き（雨粒・雪・霧など）とアイコンを、1 つのアニメーションで描く。
///
/// 端末の「アニメーションを減らす」設定がオンなら止めた絵を描く。
class WeatherAnimation extends StatefulWidget {
  const WeatherAnimation({super.key, required this.scene, required this.builder});

  final WeatherScene scene;

  /// t は 0〜1 を繰り返す時間。
  final Widget Function(BuildContext context, double t) builder;

  /// 1 周の長さ。粒の動きはこの整数分の 1 で回るので、つなぎ目が見えない。
  static const period = Duration(seconds: 6);

  @override
  State<WeatherAnimation> createState() => _WeatherAnimationState();
}

class _WeatherAnimationState extends State<WeatherAnimation> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: WeatherAnimation.period);

  void _sync() {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (widget.scene.animated && !reduce) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller
        ..stop()
        ..value = 0.3;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(WeatherAnimation old) {
    super.didUpdateWidget(old);
    if (old.scene != widget.scene) _sync();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _controller,
        builder: (context, _) => widget.builder(context, _controller.value),
      );
}

/// カード全体に敷く背景の動き。
class WeatherBackdropPainter extends CustomPainter {
  WeatherBackdropPainter({required this.scene, required this.t, required this.color});

  final WeatherScene scene;
  final double t;
  final Color color;

  static final _rng = math.Random(41);
  static final List<(double, double, double, double)> _seeds =
      List.generate(40, (_) => (_rng.nextDouble(), _rng.nextDouble(), _rng.nextDouble(), _rng.nextDouble()));

  static double _wave(double t, int k, double phase) => math.sin(2 * math.pi * (t * k + phase));

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    switch (scene) {
      case WeatherScene.waiting:
        return;
      case WeatherScene.sunny:
        final glow = 0.22 + 0.06 * _wave(t, 1, 0);
        final center = Offset(w - 46, 40);
        canvas.drawCircle(
          center,
          h * 1.1,
          Paint()
            ..shader = RadialGradient(colors: [color.withValues(alpha: glow), color.withValues(alpha: 0)])
                .createShader(Rect.fromCircle(center: center, radius: h * 1.1)),
        );
      case WeatherScene.clearNight:
        for (final (x, y, r, ph) in _seeds.take(22)) {
          final a = (0.25 + 0.45 * (0.5 + 0.5 * _wave(t, 1 + (r * 2).floor(), ph))).clamp(0.0, 1.0);
          canvas.drawCircle(Offset(x * w, y * h * 0.75), 0.7 + r * 1.1, Paint()..color = color.withValues(alpha: a));
        }
      case WeatherScene.cloudy:
        final paint = Paint()..color = color.withValues(alpha: 0.10);
        for (final (i, (_, y, r, ph)) in _seeds.take(3).indexed) {
          final x = ((ph + t * (i.isEven ? 1 : -1)) % 1.0) * (w + 160) - 80;
          _cloud(canvas, Offset(x, 20 + y * h * 0.6), 34 + r * 22, paint);
        }
      case WeatherScene.rain:
        final paint = Paint()
          ..color = color.withValues(alpha: 0.38)
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round;
        for (final (x, y, r, _) in _seeds.take(32)) {
          final speed = 4 + (r * 3).floor(); // 6 秒で 4〜6 回落ちる
          final p = (y + t * speed) % 1.0;
          final len = 9 + r * 7;
          final top = Offset(x * (w + 30) - 15 + p * 12, p * (h + len * 2) - len);
          canvas.drawLine(top, top + Offset(len * 0.28, len), paint);
        }
      case WeatherScene.snow:
        for (final (x, y, r, ph) in _seeds.take(30)) {
          final speed = 1 + (r * 2).floor(); // 6 秒で 1〜2 回落ちる
          final p = (y + t * speed) % 1.0;
          final radius = 1.3 + r * 2.0;
          final dx = 7 * _wave(t, speed, ph);
          canvas.drawCircle(
            Offset(x * w + dx, p * (h + radius * 4) - radius * 2),
            radius,
            Paint()..color = color.withValues(alpha: 0.45 + r * 0.35),
          );
        }
      case WeatherScene.fog:
        for (final (i, (_, y, r, ph)) in _seeds.take(4).indexed) {
          final shift = ((ph + t * (i.isEven ? 1 : -1)) % 1.0) * w;
          final bandH = 14 + r * 10;
          final top = h * (0.18 + 0.2 * i) + y * 6;
          final paint = Paint()
            ..shader = LinearGradient(
              colors: [color.withValues(alpha: 0), color.withValues(alpha: 0.22), color.withValues(alpha: 0)],
            ).createShader(Rect.fromLTWH(0, top, w, bandH));
          for (final dx in [shift - w, shift]) {
            canvas.drawRRect(
              RRect.fromRectAndRadius(Rect.fromLTWH(dx, top, w, bandH), Radius.circular(bandH / 2)),
              paint,
            );
          }
        }
    }
  }

  @override
  bool shouldRepaint(WeatherBackdropPainter old) => old.t != t || old.scene != scene || old.color != color;
}

/// 雲の形（CloudArt と同じ輪郭）。bottomLeft は左下、size 32 で幅およそ 53。
void _cloud(Canvas canvas, Offset bottomLeft, double size, Paint paint) {
  final s = size / 32;
  final path = Path()
    ..moveTo(bottomLeft.dx + 10 * s, bottomLeft.dy)
    ..arcToPoint(Offset(bottomLeft.dx + 10 * s, bottomLeft.dy - 20 * s), radius: Radius.circular(10 * s))
    ..lineTo(bottomLeft.dx + 12 * s, bottomLeft.dy - 20 * s)
    ..arcToPoint(Offset(bottomLeft.dx + 41 * s, bottomLeft.dy - 23 * s), radius: Radius.circular(15 * s))
    ..arcToPoint(Offset(bottomLeft.dx + 46 * s, bottomLeft.dy), radius: Radius.circular(12 * s), largeArc: true)
    ..close();
  canvas.drawPath(path, paint);
}

/// 天気アイコン（66×52）。
class WeatherIconPainter extends CustomPainter {
  WeatherIconPainter({
    required this.scene,
    required this.t,
    required this.accent,
    required this.cloudFill,
    required this.cloudStroke,
    this.strokeScale = 1,
  });

  final WeatherScene scene;
  final double t;
  final Color accent;
  final Color cloudFill;
  final Color cloudStroke;

  /// 線の太さの倍率。小さく描いても線がはっきり見えるよう、走行画面では太くする。
  final double strokeScale;

  static const size = Size(66, 52);

  static double _wave(double t, int k, [double phase = 0]) => math.sin(2 * math.pi * (t * k + phase));

  void _drawCloud(Canvas canvas, Offset bottomLeft, double s) {
    _cloud(canvas, bottomLeft, s, Paint()..color = cloudFill);
    _cloud(
      canvas,
      bottomLeft,
      s,
      Paint()
        ..color = cloudStroke
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2 * strokeScale
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  void paint(Canvas canvas, Size _) {
    switch (scene) {
      case WeatherScene.waiting:
        _drawCloud(canvas, const Offset(5, 44), 32);
      case WeatherScene.sunny:
        const c = Offset(36, 26);
        final rays = Paint()
          ..color = accent
          ..strokeWidth = 2.6 * strokeScale
          ..strokeCap = StrokeCap.round;
        canvas.save();
        canvas.translate(c.dx, c.dy);
        canvas.rotate(t * 2 * math.pi / 4); // 6 秒で 1/4 回転（光線 8 本なので 1/8 周期でつながる）
        final len = 5.5 + 1.5 * _wave(t, 2);
        for (var i = 0; i < 8; i++) {
          final a = i * math.pi / 4;
          final dir = Offset(math.cos(a), math.sin(a));
          canvas.drawLine(dir * 16, dir * (16 + len), rays);
        }
        canvas.restore();
        canvas.drawCircle(c, 11.5, Paint()..color = accent);
      case WeatherScene.clearNight:
        final moon = Path()
          ..addOval(Rect.fromCircle(center: const Offset(34, 26), radius: 15))
          ..fillType = PathFillType.evenOdd;
        final cut = Path()..addOval(Rect.fromCircle(center: const Offset(42, 20), radius: 13));
        canvas.drawPath(Path.combine(PathOperation.difference, moon, cut), Paint()..color = accent);
        for (final (i, p) in const [Offset(52, 10), Offset(58, 30), Offset(14, 12)].indexed) {
          final a = 0.35 + 0.65 * (0.5 + 0.5 * _wave(t, 1 + i, i / 3));
          _star(canvas, p, 2.2 + (i == 0 ? 1.0 : 0), Paint()..color = accent.withValues(alpha: a));
        }
      case WeatherScene.cloudy:
        final dx = 2.5 * _wave(t, 1);
        canvas.save();
        canvas.translate(-dx, 0);
        _cloud(canvas, const Offset(22, 26), 20, Paint()..color = cloudStroke.withValues(alpha: 0.45));
        canvas.restore();
        canvas.save();
        canvas.translate(dx, 0);
        _drawCloud(canvas, const Offset(5, 46), 30);
        canvas.restore();
      case WeatherScene.rain:
        final paint = Paint()
          ..color = accent
          ..strokeWidth = 2.2 * strokeScale
          ..strokeCap = StrokeCap.round;
        for (var i = 0; i < 3; i++) {
          final p = (t * 4 + i / 3) % 1.0;
          final x = 18.0 + i * 12;
          final y = 34 + p * 12;
          paint.color = accent.withValues(alpha: 1 - p);
          canvas.drawLine(Offset(x - p * 2, y), Offset(x - p * 2 - 2, y + 6), paint);
        }
        _drawCloud(canvas, const Offset(5, 36), 28);
      case WeatherScene.snow:
        for (var i = 0; i < 3; i++) {
          final p = (t * 2 + i / 3) % 1.0;
          final x = 18.0 + i * 12 + 2 * _wave(t, 2, i / 3);
          final y = 36 + p * 11;
          _flake(canvas, Offset(x, y), 3.4, Paint()
            ..color = accent.withValues(alpha: 1 - p * 0.7)
            ..strokeWidth = 1.5 * strokeScale
            ..strokeCap = StrokeCap.round);
        }
        _drawCloud(canvas, const Offset(5, 36), 28);
      case WeatherScene.fog:
        final paint = Paint()
          ..color = accent
          ..strokeWidth = 3 * strokeScale
          ..strokeCap = StrokeCap.round;
        for (var i = 0; i < 4; i++) {
          final dx = 4 * _wave(t, 1, i / 4);
          final y = 12.0 + i * 9;
          final inset = i.isEven ? 6.0 : 14.0;
          paint.color = accent.withValues(alpha: 0.55 + 0.15 * i);
          canvas.drawLine(Offset(inset + dx, y), Offset(66 - (20 - inset) + dx, y), paint);
        }
    }
  }

  static void _star(Canvas canvas, Offset c, double r, Paint paint) {
    final path = Path();
    for (var i = 0; i < 8; i++) {
      final a = i * math.pi / 4 - math.pi / 2;
      final rr = i.isEven ? r * 1.6 : r * 0.45;
      final p = c + Offset(math.cos(a), math.sin(a)) * rr;
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(path..close(), paint);
  }

  static void _flake(Canvas canvas, Offset c, double r, Paint paint) {
    for (var i = 0; i < 3; i++) {
      final a = i * math.pi / 3;
      final d = Offset(math.cos(a), math.sin(a)) * r;
      canvas.drawLine(c - d, c + d, paint);
    }
  }

  @override
  bool shouldRepaint(WeatherIconPainter old) =>
      old.t != t || old.scene != scene || old.accent != accent || old.cloudFill != cloudFill ||
      old.strokeScale != strokeScale;
}
