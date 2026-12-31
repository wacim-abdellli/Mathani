import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme.dart';

/// Crisp miniature open Holy Quran resting on a wooden Rahle stand, designed to
/// sit cleanly beside the Surah name in Tasmee'a headers and badges.
class MushafMiniQuranIcon extends StatelessWidget {
  const MushafMiniQuranIcon({
    super.key,
    this.size = 20,
    required this.primaryColor,
    required this.accentColor,
    required this.pageColor,
  });

  final double size;
  final Color primaryColor;
  final Color accentColor;
  final Color pageColor;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _MiniQuranPainter(
            primaryColor: primaryColor,
            accentColor: accentColor,
            pageColor: pageColor,
          ),
        ),
      ),
    );
  }
}

class _MiniQuranPainter extends CustomPainter {
  const _MiniQuranPainter({
    required this.primaryColor,
    required this.accentColor,
    required this.pageColor,
  });

  final Color primaryColor;
  final Color accentColor;
  final Color pageColor;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w * 0.5;

    final standPaint = Paint()
      ..color = primaryColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = (w * 0.095).clamp(1.3, 2.6)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final coverPaint = Paint()
      ..color = accentColor
      ..style = PaintingStyle.fill;

    final pageFill = Paint()
      ..color = pageColor
      ..style = PaintingStyle.fill;

    final borderPaint = Paint()
      ..color = accentColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = (w * 0.055).clamp(0.8, 1.5)
      ..strokeJoin = StrokeJoin.round;

    // Rahle cross-stand base
    canvas.drawLine(Offset(w * 0.24, h * 0.90), Offset(w * 0.62, h * 0.58), standPaint);
    canvas.drawLine(Offset(w * 0.76, h * 0.90), Offset(w * 0.38, h * 0.58), standPaint);

    // Outer gilt binding resting in the Rahle cradle
    final coverPath = Path()
      ..moveTo(w * 0.09, h * 0.27)
      ..quadraticBezierTo(w * 0.30, h * 0.16, cx, h * 0.32)
      ..quadraticBezierTo(w * 0.70, h * 0.16, w * 0.91, h * 0.27)
      ..lineTo(w * 0.85, h * 0.66)
      ..quadraticBezierTo(w * 0.67, h * 0.57, cx, h * 0.70)
      ..quadraticBezierTo(w * 0.33, h * 0.57, w * 0.15, h * 0.66)
      ..close();
    canvas.drawPath(coverPath, coverPaint);

    // Left parchment page
    final leftPage = Path()
      ..moveTo(w * 0.14, h * 0.29)
      ..quadraticBezierTo(w * 0.32, h * 0.21, cx, h * 0.33)
      ..lineTo(cx, h * 0.66)
      ..quadraticBezierTo(w * 0.33, h * 0.55, w * 0.19, h * 0.62)
      ..close();
    canvas.drawPath(leftPage, pageFill);
    canvas.drawPath(leftPage, borderPaint);

    // Right parchment page
    final rightPage = Path()
      ..moveTo(w * 0.86, h * 0.29)
      ..quadraticBezierTo(w * 0.68, h * 0.21, cx, h * 0.33)
      ..lineTo(cx, h * 0.66)
      ..quadraticBezierTo(w * 0.67, h * 0.55, w * 0.81, h * 0.62)
      ..close();
    canvas.drawPath(rightPage, pageFill);
    canvas.drawPath(rightPage, borderPaint);

    // Delicate spine crease & calligraphic lines
    final linePaint = Paint()
      ..color = accentColor.withValues(alpha: 0.72)
      ..strokeWidth = (w * 0.04).clamp(0.6, 1.0)
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(Offset(cx, h * 0.33), Offset(cx, h * 0.66), linePaint);
    for (var i = 0; i < 3; i++) {
      final dy = i * h * 0.095;
      canvas.drawLine(
        Offset(w * 0.24, h * 0.38 + dy),
        Offset(w * 0.43, h * 0.41 + dy),
        linePaint,
      );
      canvas.drawLine(
        Offset(w * 0.57, h * 0.41 + dy),
        Offset(w * 0.76, h * 0.38 + dy),
        linePaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MiniQuranPainter oldDelegate) =>
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.accentColor != accentColor ||
      oldDelegate.pageColor != pageColor;
}

/// Authentic illuminated Madani Mushaf Surah header cartouche (`زخرفة رأس السورة`)
/// with double gilt borders, twin symmetrical scalloped medallions, and a crisp
/// centered Surah title in the active KFGQPC script.
class MushafSurahHeaderCartouche extends StatelessWidget {
  const MushafSurahHeaderCartouche({
    super.key,
    required this.surahNameAr,
    required this.fontFamily,
    required this.fontScale,
    required this.palette,
  });

  final String surahNameAr;
  final String fontFamily;
  final double fontScale;
  final AtlasPalette palette;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final height = (52.0 * fontScale).clamp(48.0, 68.0);
    return RepaintBoundary(
      child: SizedBox(
        width: double.infinity,
        height: height,
        child: CustomPaint(
          painter: _SurahCartouchePainter(
            accentColor: p.brandAccent,
            primaryColor: p.brandPrimary,
            bgColor: p.isDark ? const Color(0xFF1A1610) : const Color(0xFFFAF2E1),
            isDark: p.isDark,
          ),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 52),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  MushafMiniQuranIcon(
                    size: (19.0 * fontScale).clamp(17.0, 24.0),
                    primaryColor: p.brandPrimary,
                    accentColor: p.brandAccent,
                    pageColor: p.bgSurface,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      surahNameAr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textDirection: TextDirection.rtl,
                      style: TextStyle(
                        fontFamily: fontFamily,
                        fontSize: (22.0 * fontScale).clamp(19.0, 28.0),
                        height: 1.15,
                        color: p.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SurahCartouchePainter extends CustomPainter {
  const _SurahCartouchePainter({
    required this.accentColor,
    required this.primaryColor,
    required this.bgColor,
    required this.isDark,
  });

  final Color accentColor;
  final Color primaryColor;
  final Color bgColor;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cy = h / 2;
    const insetX = 8.0;
    const insetY = 4.0;
    final rect = RRect.fromRectAndRadius(
      Rect.fromLTRB(insetX, insetY, w - insetX, h - insetY),
      const Radius.circular(10),
    );
    final innerRect = RRect.fromRectAndRadius(
      Rect.fromLTRB(insetX + 4, insetY + 4, w - insetX - 4, h - insetY - 4),
      const Radius.circular(7),
    );

    // Subtle warm manuscript background wash
    canvas.drawRRect(rect, Paint()..color = bgColor);

    // Inner medallion tint bands near left/right edges
    final bandPaint = Paint()
      ..color = accentColor.withValues(alpha: isDark ? 0.16 : 0.13);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(insetX + 4, insetY + 4, insetX + 36, h - insetY - 4),
        const Radius.circular(7),
      ),
      bandPaint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(w - insetX - 36, insetY + 4, w - insetX - 4, h - insetY - 4),
        const Radius.circular(7),
      ),
      bandPaint,
    );

    // Double gilt frame
    canvas.drawRRect(
      rect,
      Paint()
        ..color = accentColor.withValues(alpha: isDark ? 0.72 : 0.78)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );
    canvas.drawRRect(
      innerRect,
      Paint()
        ..color = accentColor.withValues(alpha: isDark ? 0.42 : 0.48)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.85,
    );

    // Twin symmetrical scalloped rosettes flanking the Surah title
    _drawMedallion(canvas, Offset(insetX + 20, cy), h * 0.25);
    _drawMedallion(canvas, Offset(w - insetX - 20, cy), h * 0.25);
  }

  void _drawMedallion(Canvas canvas, Offset center, double radius) {
    final path = Path();
    const lobes = 8;
    for (var i = 0; i < lobes * 2; i++) {
      final angle = i * math.pi / lobes;
      final r = i.isEven ? radius : radius * 0.76;
      final x = center.dx + math.cos(angle) * r;
      final y = center.dy + math.sin(angle) * r;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    path.close();

    canvas.drawPath(
      path,
      Paint()
        ..color = accentColor.withValues(alpha: isDark ? 0.26 : 0.22)
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = accentColor.withValues(alpha: isDark ? 0.85 : 0.90)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
    canvas.drawCircle(
      center,
      radius * 0.28,
      Paint()..color = primaryColor.withValues(alpha: 0.85),
    );
  }

  @override
  bool shouldRepaint(covariant _SurahCartouchePainter oldDelegate) =>
      oldDelegate.accentColor != accentColor ||
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.bgColor != bgColor ||
      oldDelegate.isDark != isDark;
}
