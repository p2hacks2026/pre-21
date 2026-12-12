import 'package:flutter/material.dart';

import 'glyphs.dart';
import 'theme.dart';

/// 地図の上に重ねるパネル。
class MapPanel extends StatelessWidget {
  const MapPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    this.radius = 22,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: c.mapPanel,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: c.mapPanelBorder),
        boxShadow: [BoxShadow(color: c.panelShadow, blurRadius: 14, offset: const Offset(0, 3))],
      ),
      child: DefaultTextStyle.merge(style: TextStyle(color: c.ink), child: child),
    );
  }
}

/// 地図に重ねるパネルの配置。[top]（見出しなど）を上、[bottom]（操作部）を下に置く。
///
/// 高さが足りないときもはみ出さないよう、それぞれスクロールできるようにする（#40）。
/// 横向きでは上下に積むと地図が見えなくなるので、[top] を左上、[bottom] を右下に分ける。
/// パネルのない部分は地図の操作をそのまま受ける。
class MapOverlayLayout extends StatelessWidget {
  const MapOverlayLayout({super.key, required this.top, required this.bottom, this.maxSideWidth = 440});

  final Widget top;
  final Widget bottom;

  /// 横向きで左右に分けたときの、それぞれのパネルの最大幅。
  final double maxSideWidth;

  static const _gap = 12.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth <= box.maxHeight) {
        return Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: SingleChildScrollView(child: top)),
            const SizedBox(height: _gap),
            bottom,
          ],
        );
      }
      final width = ((box.maxWidth - _gap) / 2).clamp(0.0, maxSideWidth);
      return Stack(children: [
        Align(
          alignment: Alignment.topLeft,
          child: SingleChildScrollView(child: SizedBox(width: width, child: top)),
        ),
        Align(
          alignment: Alignment.bottomRight,
          child: SingleChildScrollView(reverse: true, child: SizedBox(width: width, child: bottom)),
        ),
      ]);
    });
  }
}

/// アイコンつきの小見出し（「通知距離」など）。
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, required this.glyph});

  final String text;
  final GlyphName glyph;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(children: [
          Glyph(glyph, size: 20, color: context.shika.muted),
          const SizedBox(width: 8),
          Text(text, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        ]),
      );
}

/// 画面上部の大見出しと補足。
class PageTitle extends StatelessWidget {
  const PageTitle(this.title, {super.key, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700, letterSpacing: -1.1, height: 1.25)),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(subtitle!, style: TextStyle(fontSize: 14, color: context.shika.muted)),
          ],
        ],
      );
}

/// 枠線つきのカード（設定の項目群など）。
class OutlinedCard extends StatelessWidget {
  const OutlinedCard({super.key, required this.child, this.padding = EdgeInsets.zero});

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    return Container(
      padding: padding,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: c.edge),
      ),
      child: child,
    );
  }
}

/// 丸いピル型ボタン。[primary] なら黄緑の主ボタン、そうでなければ控えめなボタン。
class PillButton extends StatelessWidget {
  const PillButton({
    super.key,
    required this.label,
    required this.glyph,
    required this.onPressed,
    this.primary = false,
    this.height = 48,
    this.fontSize = 15,
  });

  final String label;
  final GlyphName glyph;
  final VoidCallback? onPressed;
  final bool primary;
  final double height;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final c = context.shika;
    final bg = primary ? c.primaryBg : c.softButtonBg;
    final fg = primary ? ShikaColors.primaryFg : c.selectedFg;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: Material(
        color: bg,
        shape: StadiumBorder(side: primary ? BorderSide.none : BorderSide(color: c.edge)),
        elevation: 0,
        shadowColor: const Color(0x20A9E772),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onPressed,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Glyph(glyph, size: fontSize + 3, color: fg),
              const SizedBox(width: 10),
              Text(label, style: TextStyle(color: fg, fontSize: fontSize, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }
}
