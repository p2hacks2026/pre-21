import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Figma デザインのアイコン（24×24、線 1.8）。
enum GlyphName {
  pin('<path d="M19 10c0 5-7 11-7 11S5 15 5 10a7 7 0 0 1 14 0Z"/><circle cx="12" cy="10" r="2.2"/>'),
  eye('<path d="M2 12s3.8-6 10-6 10 6 10 6-3.8 6-10 6-10-6-10-6Z"/><circle cx="12" cy="12" r="2.5"/>'),
  drop('<path d="M12 3s6 6.5 6 11a6 6 0 0 1-12 0c0-4.5 6-11 6-11Z"/>'),
  warning('<path d="M10.4 4.6a1.8 1.8 0 0 1 3.2 0l8 14A1.6 1.6 0 0 1 20 21H4a1.6 1.6 0 0 1-1.6-2.4zM12 9v4"/><path d="M12 17h.01" stroke-width="2.6"/>'),
  bell('<path d="M9 19a3 3 0 0 0 6 0m-9-3h12l-1.4-2.5V10a4.6 4.6 0 1 0-9.2 0v3.5L6 16Z"/>'),
  clock('<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>'),
  check('<path d="m4.5 12.5 4.7 4.7L19.5 7"/>'),
  plus('<path d="M12 5v14M5 12h14"/>'),
  arrow('<path d="m3 10.4 17.4-6.8-6.6 17.3-3-7.7-7.8-2.8Z" fill="currentColor"/>'),
  info('<circle cx="12" cy="12" r="9"/><path d="M12 11v5m0-8h.01"/>'),
  close('<path d="m6 6 12 12M18 6 6 18"/>'),
  route('<circle cx="5" cy="18" r="2"/><circle cx="19" cy="6" r="2"/><path d="M7 18h8a3 3 0 0 0 0-6H9a3 3 0 0 1 0-6h8"/>'),
  speaker('<path d="M3 9h4l5-4v14l-5-4H3zM16 9a4 4 0 0 1 0 6m2-9a8 8 0 0 1 0 12"/>'),
  stop('<rect x="5" y="5" width="14" height="14" rx="2" fill="currentColor"/>'),
  locate('<circle cx="12" cy="12" r="6.5"/><circle cx="12" cy="12" r="2.5" fill="currentColor"/><path d="M12 2v3m0 14v3M2 12h3m14 0h3"/>'),
  home('<path d="m3 10 9-7 9 7v10h-6v-6H9v6H3Z"/>'),
  map('<path d="m3 5 6-2 6 2 6-2v16l-6 2-6-2-6 2Zm6-2v16m6-14v16"/>'),
  settings('<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.6 1.6 0 0 0 .3 1.8l.1.1-2.9 2.9-.1-.1a1.6 1.6 0 0 0-1.8-.3 1.6 1.6 0 0 0-1 1.5V21H10v-.1a1.6 1.6 0 0 0-1-1.5 1.6 1.6 0 0 0-1.8.3l-.1.1-2.9-2.9.1-.1A1.6 1.6 0 0 0 4.6 15a1.6 1.6 0 0 0-1.5-1H3v-4h.1a1.6 1.6 0 0 0 1.5-1 1.6 1.6 0 0 0-.3-1.8l-.1-.1 2.9-2.9.1.1A1.6 1.6 0 0 0 9 4.6a1.6 1.6 0 0 0 1-1.5V3h4v.1a1.6 1.6 0 0 0 1 1.5 1.6 1.6 0 0 0 1.8-.3l.1-.1 2.9 2.9-.1.1a1.6 1.6 0 0 0-.3 1.8 1.6 1.6 0 0 0 1.5 1h.1v4h-.1a1.6 1.6 0 0 0-1.5 1Z"/>'),
  appearance('<path d="M12 3a9 9 0 1 0 9 9c0-1.1-.9-2-2-2h-1.5a1.5 1.5 0 0 1 0-3H18a3 3 0 0 0-2.3-2.9A9 9 0 0 0 12 3Zm-5 9h.01M9 7.5h.01M14 6h.01"/>'),
  sun('<circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M19 5l-1.5 1.5m-11 11L5 19"/>'),
  moon('<path d="M20 15.5A8 8 0 0 1 8.5 4 8.5 8.5 0 1 0 20 15.5Z"/>'),
  play('<path d="m8 5 11 7-11 7Z" fill="currentColor"/>');

  const GlyphName(this.body);
  final String body;
}

class Glyph extends StatelessWidget {
  const Glyph(this.name, {super.key, this.size = 24, this.color});

  final GlyphName name;
  final double size;

  /// 省略時は周りの IconTheme の色。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? IconTheme.of(context).color ?? DefaultTextStyle.of(context).style.color!;
    return SvgPicture.string(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" '
      'stroke="currentColor" stroke-width="1.8" stroke-linecap="round" '
      'stroke-linejoin="round">${name.body}</svg>',
      width: size,
      height: size,
      theme: SvgTheme(currentColor: c),
    );
  }
}

/// 鹿のマーク（ロゴ・警告で使う）。
class Deer extends StatelessWidget {
  const Deer({super.key, required this.size, this.color});

  final double size;
  final Color? color;

  static const _svg =
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 88 88" fill="none">'
      '<path d="M35 43C25 36 15 33 13 22L12 9m4 20C9 27 6 20 5 16m20 19c-3-8-2-16 1-22m-4 14c-5-3-7-7-8-12m20 26c-2-5-1-11 1-17m18 19c10-7 20-10 22-21l1-13m-4 20c7-2 10-9 11-13M63 35c3-8 2-16-1-22m4 14c5-3 7-7 8-12M54 41c2-5 1-11-1-17" stroke="currentColor" stroke-width="3.4" stroke-linecap="round" stroke-linejoin="round"/>'
      '<path d="M29 49c-7-8-14-8-21-6 3 9 9 13 20 13l3 8 5 7 3 8c2 4 8 4 10 0l3-8 5-7 3-8c11 0 17-4 20-13-7-2-14-2-21 6l-6-7H35Z" fill="currentColor"/>'
      '<path d="m31 55 6 3m20-3-6 3m-10 15h6" stroke="#39291c" stroke-width="2.6" stroke-linecap="round"/>'
      '</svg>';

  @override
  Widget build(BuildContext context) => SvgPicture.string(
        _svg,
        width: size,
        height: size,
        theme: SvgTheme(
          currentColor:
              color ?? IconTheme.of(context).color ?? DefaultTextStyle.of(context).style.color!,
        ),
      );
}

/// 天気カードのくもりの絵。
class CloudArt extends StatelessWidget {
  const CloudArt({super.key, required this.fill, required this.stroke});

  final Color fill;
  final Color stroke;

  static String _hex(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  @override
  Widget build(BuildContext context) => SvgPicture.string(
        '<svg xmlns="http://www.w3.org/2000/svg" width="66" height="49" viewBox="0 0 66 49" fill="none">'
        '<path d="M41 6a13 13 0 0 1 15 18" stroke="#9AA78E" stroke-width="2" stroke-linecap="round" stroke-dasharray="5 5"/>'
        '<path d="M15 43a10 10 0 0 1 0-20h2a15 15 0 0 1 29-3 12 12 0 1 1 5 23Z" fill="${_hex(fill)}" stroke="${_hex(stroke)}" stroke-width="2.2" stroke-linejoin="round"/>'
        '<path d="M52 8l4-4m5 12 4-1" stroke="#9AA78E" stroke-width="2" stroke-linecap="round"/>'
        '</svg>',
        width: 66,
        height: 49,
      );
}

/// ヘッダーのロゴ（黄緑の角丸に鹿）。
class BrandMark extends StatelessWidget {
  const BrandMark({super.key});

  @override
  Widget build(BuildContext context) => Container(
        width: 37,
        height: 37,
        decoration: BoxDecoration(
          color: const Color(0xFFC4EF88),
          borderRadius: BorderRadius.circular(12),
        ),
        alignment: Alignment.center,
        child: const Deer(size: 27, color: Color(0xFF1C301C)),
      );
}
