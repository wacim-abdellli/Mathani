import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../../../data/services/word_timing_service.dart';
import '../../../domain/models/quran_models.dart' show CanonicalVerse;
import '../theme.dart';
import 'ayah_rosette.dart';
import 'word_sync_text.dart';

/// All 29 Surahs opening with Al-Huruf Al-Muqatta'ah (الحروف المقطّعة).
const Set<int> kMuqattaatSurahs = {
  2, 3, 7, 10, 11, 12, 13, 14, 15,
  19, 20, 26, 27, 28, 29, 30, 31, 32,
  36, 38, 40, 41, 42, 43, 44, 45, 46,
  50, 68,
};

/// Returns true when [surahNumber] opens with Al-Huruf Al-Muqatta'ah
/// and [verseMap] contains the canonical opening text.
bool isMuqattaatSurah(int surahNumber) => kMuqattaatSurahs.contains(surahNumber);

/// Ornate illuminated manuscript cartouche for the 29 Surahs that open with
/// Al-Huruf Al-Muqatta'ah (e.g., الم، المص، الر، المر، كهيعص، طه، يس، حم عسق، ق، ن).
///
/// Behaves as a first-class interactive ayah with full parity:
/// - **Tap cartouche** → plays recitation audio ([onTap]).
/// - **Long-press cartouche / tap rosette / tap «تفسير»** → opens Tafsir sheet ([onInspect]).
/// - **Hover / playing / highlighted glow** → animated rim & halo matching normal ayahs.
///
/// Always renders the EXACT canonical KFGQPC verse text from [verseMap]
/// with zero mutation or riwaya fallback.
class MuqattaatHubBadge extends StatefulWidget {
  const MuqattaatHubBadge({
    super.key,
    required this.surahNumber,
    required this.verseMap,
    required this.fontFamily,
    required this.palette,
    required this.isWarsh,
    this.onTap,
    this.onInspect,
    this.isPlaying = false,
    this.isAudioPaused = false,
    this.isHighlighted = false,
    this.isBookmarked = false,
    this.playingIndicator,
    this.activeWordSyncListenable,
    this.playingVerse,
  });

  final int surahNumber;
  final Map<int, CanonicalVerse> verseMap;
  final String fontFamily;
  final AtlasPalette palette;
  final bool isWarsh;

  /// Primary tap handler (plays recitation audio, matching every other ayah).
  final VoidCallback? onTap;

  /// Opens the Tafsir / Verse Study sheet (triggered by long-press, rosette tap,
  /// or the compact «تفسير» medallion).
  final VoidCallback? onInspect;

  final bool isPlaying;
  final bool isAudioPaused;
  final bool isHighlighted;
  final bool isBookmarked;

  /// Optional animated wave bars widget shown inside the live «يتلو» pill.
  final Widget? playingIndicator;

  /// Live millisecond word-sync state for audio word-highlight parity with normal ayahs.
  final ValueListenable<WordSyncState?>? activeWordSyncListenable;

  /// Currently playing verse number (distinguishes Surah 42:1 `حم` vs 42:2 `عسق`).
  final int? playingVerse;

  @override
  State<MuqattaatHubBadge> createState() => _MuqattaatHubBadgeState();
}

class _MuqattaatHubBadgeState extends State<MuqattaatHubBadge> {
  bool _hovered = false;
  bool _pressed = false;

  /// Removes trailing KFGQPC verse-end numeral marker inside the ornate hub
  /// ONLY (replaced visually by our matching octagonal [AyahRosette]).
  /// Canonical DB text and linear Mushaf view remain 100% untouched.
  String _stripTrailingVerseMarker(String raw) =>
      raw.replaceAll(RegExp(r'[\u06DD\u0660-\u0669\u06F0-\u06F9\s]+$'), '').trim();

  String? _canonicalLetters() {
    if (!kMuqattaatSurahs.contains(widget.surahNumber)) return null;
    final raw1 = widget.verseMap[1]?.textUthmani.trim();
    if (raw1 == null || raw1.isEmpty) return null;
    final v1 = _stripTrailingVerseMarker(raw1);
    if (v1.isEmpty) return null;
    // In Surah Ash-Shura (42), Hafs splits حم (v1) and عسق (v2),
    // while Warsh/Qalun combine them in v1.
    if (widget.surahNumber == 42 && !widget.isWarsh) {
      final raw2 = widget.verseMap[2]?.textUthmani.trim();
      final v2 = raw2 != null ? _stripTrailingVerseMarker(raw2) : '';
      if (v2.isNotEmpty) {
        return '$v1  ·  $v2';
      }
    }
    return v1;
  }

  @override
  Widget build(BuildContext context) {
    final letters = _canonicalLetters();
    if (letters == null) return const SizedBox.shrink();

    final p = widget.palette;
    final gold = p.brandAccent;
    final isPlaying = widget.isPlaying;
    final isLit = isPlaying || widget.isHighlighted || _hovered || _pressed;
    final borderAccent = isPlaying ? p.playingGlow : gold;
    final rosetteLabel = widget.surahNumber == 42 && !widget.isWarsh ? '1-2' : '1';

    final topGrad = isPlaying
        ? (p.isDark ? const Color(0xFF1F2B2E) : const Color(0xFFF1F8F6))
        : (p.isDark
            ? (_hovered ? const Color(0xFF282D38) : const Color(0xFF222732))
            : (_hovered ? const Color(0xFFFFFDF4) : const Color(0xFFFFFEFA)));
    final botGrad = isPlaying
        ? (p.isDark ? const Color(0xFF162024) : const Color(0xFFE5F1EE))
        : (p.isDark
            ? (_hovered ? const Color(0xFF1F242D) : const Color(0xFF181C24))
            : (_hovered ? const Color(0xFFFDF5DF) : const Color(0xFFFCF6E6)));
    final innerBorder = borderAccent.withValues(
      alpha: isPlaying ? 0.62 : (_hovered ? 0.68 : (p.isDark ? 0.40 : 0.48)),
    );
    final letterColor = isPlaying
        ? (p.isDark ? const Color(0xFFE3F5F0) : const Color(0xFF133B34))
        : (p.isDark ? const Color(0xFFF6E6BC) : const Color(0xFF473314));

    final isShuraSplit = widget.surahNumber == 42 && !widget.isWarsh;
    final words = letters.split(RegExp(r'[\s\u00A0]+')).where((w) => w.isNotEmpty).toList();
    final isMultiWordAyah = !isShuraSplit && words.length > 2;
    final openingWord = isMultiWordAyah ? words.first : letters;
    final restText = isMultiWordAyah ? words.sublist(1).join(' ') : '';

    String? shuraV1;
    String? shuraV2;
    if (isShuraSplit) {
      final raw1 = widget.verseMap[1]?.textUthmani.trim();
      final raw2 = widget.verseMap[2]?.textUthmani.trim();
      shuraV1 = raw1 != null ? _stripTrailingVerseMarker(raw1) : null;
      shuraV2 = raw2 != null ? _stripTrailingVerseMarker(raw2) : null;
    }

    Widget buildStaticMultiWord() => Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: openingWord,
                style: TextStyle(
                  fontFamily: widget.fontFamily,
                  fontSize: 25,
                  height: 1.7,
                  fontWeight: FontWeight.w500,
                  color: isPlaying ? p.playingGlow : gold,
                ),
              ),
              TextSpan(
                text: ' $restText',
                style: TextStyle(
                  fontFamily: widget.fontFamily,
                  fontSize: 22,
                  height: 1.85,
                  fontWeight: FontWeight.w500,
                  color: letterColor,
                ),
              ),
            ],
          ),
          textAlign: TextAlign.center,
        );

    Widget buildMultiWordContent() {
      final syncListenable = widget.activeWordSyncListenable;
      if (isPlaying && syncListenable != null) {
        return ValueListenableBuilder<WordSyncState?>(
          valueListenable: syncListenable,
          builder: (_, sync, _) {
            if (sync == null) return buildStaticMultiWord();
            return WordSyncText(
              text: letters,
              sync: sync,
              palette: p,
              fontFamily: widget.fontFamily,
              fontSize: 22,
              textColor: letterColor,
              fontWeight: FontWeight.w600,
              wordOffset: 0,
            );
          },
        );
      }
      return buildStaticMultiWord();
    }

    Widget buildSingleWordContent() {
      final baseSize = letters.length > 14 ? 22.0 : 27.0;
      Widget buildStaticSingle() => Text(
            letters,
            textAlign: TextAlign.center,
            textDirection: TextDirection.rtl,
            style: TextStyle(
              fontFamily: widget.fontFamily,
              fontSize: baseSize,
              height: 1.52,
              fontWeight: FontWeight.w500,
              color: letterColor,
            ),
          );

      final syncListenable = widget.activeWordSyncListenable;
      if (isPlaying && syncListenable != null) {
        return ValueListenableBuilder<WordSyncState?>(
          valueListenable: syncListenable,
          builder: (_, sync, _) {
            if (sync == null) return buildStaticSingle();
            if (isShuraSplit &&
                shuraV1 != null &&
                shuraV1.isNotEmpty &&
                shuraV2 != null &&
                shuraV2.isNotEmpty) {
              final highlightV1 = widget.playingVerse == null || widget.playingVerse == 1;
              final highlightV2 = widget.playingVerse == 2;
              return Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                textDirection: TextDirection.rtl,
                spacing: 2,
                runSpacing: 2,
                children: [
                  highlightV1
                      ? WordSyncText(
                          text: shuraV1,
                          sync: sync,
                          palette: p,
                          fontFamily: widget.fontFamily,
                          fontSize: baseSize,
                          textColor: letterColor,
                          fontWeight: FontWeight.w500,
                        )
                      : Text(
                          shuraV1,
                          textDirection: TextDirection.rtl,
                          style: TextStyle(
                            fontFamily: widget.fontFamily,
                            fontSize: baseSize,
                            height: 1.52,
                            fontWeight: FontWeight.w500,
                            color: letterColor.withValues(alpha: 0.65),
                          ),
                        ),
                  Text(
                    ' · ',
                    textDirection: TextDirection.rtl,
                    style: TextStyle(
                      fontFamily: widget.fontFamily,
                      fontSize: baseSize,
                      height: 1.52,
                      color: letterColor.withValues(alpha: 0.55),
                    ),
                  ),
                  highlightV2
                      ? WordSyncText(
                          text: shuraV2,
                          sync: sync,
                          palette: p,
                          fontFamily: widget.fontFamily,
                          fontSize: baseSize,
                          textColor: letterColor,
                          fontWeight: FontWeight.w500,
                        )
                      : Text(
                          shuraV2,
                          textDirection: TextDirection.rtl,
                          style: TextStyle(
                            fontFamily: widget.fontFamily,
                            fontSize: baseSize,
                            height: 1.52,
                            fontWeight: FontWeight.w500,
                            color: letterColor.withValues(alpha: 0.65),
                          ),
                        ),
                ],
              );
            }
            return WordSyncText(
              text: letters,
              sync: sync,
              palette: p,
              fontFamily: widget.fontFamily,
              fontSize: baseSize,
              textColor: letterColor,
              fontWeight: FontWeight.w500,
            );
          },
        );
      }
      return buildStaticSingle();
    }

    return MouseRegion(
      cursor: (widget.onTap != null || widget.onInspect != null)
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isMultiWordAyah)
              // Full-width illuminated manuscript opening card for Qalun/Warsh
              // (all 29 Surahs) and the 10 multi-word Hafs Muqatta'ah ayahs.
              // Zero cramped oval pill; exact canonical KFGQPC text preserved!
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        width: double.infinity,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topRight,
                            end: Alignment.bottomLeft,
                            colors: [topGrad, botGrad],
                          ),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: borderAccent,
                            width: isPlaying ? 2.2 : (isLit ? 1.85 : 1.45),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: borderAccent.withValues(
                                alpha: isPlaying
                                    ? 0.40
                                    : (_hovered ? 0.30 : (p.isDark ? 0.18 : 0.16)),
                              ),
                              blurRadius: isPlaying ? 16 : (_hovered ? 14 : 10),
                              spreadRadius: isPlaying ? 1.5 : 0.3,
                              offset: Offset(0, _hovered && !_pressed ? 3 : 2),
                            ),
                          ],
                        ),
                        child: Material(
                          color: Colors.transparent,
                          borderRadius: BorderRadius.circular(22),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(22),
                            splashColor: borderAccent.withValues(alpha: 0.18),
                            highlightColor: borderAccent.withValues(alpha: 0.10),
                            onHighlightChanged: (v) {
                              if (_pressed != v) setState(() => _pressed = v);
                            },
                            onTap: widget.onTap ?? widget.onInspect,
                            onLongPress: widget.onInspect,
                            child: Container(
                              margin: const EdgeInsets.all(3.2),
                              padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(19),
                                border: Border.all(color: innerBorder, width: 0.9),
                              ),
                              child: Directionality(
                                textDirection: TextDirection.rtl,
                                child: buildMultiWordContent(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 1,
                      right: 18,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: p.bgSurface,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: borderAccent.withValues(alpha: isLit ? 0.85 : 0.55),
                            width: 0.9,
                          ),
                        ),
                        child: Text(
                          'الحروف المقطّعة',
                          style: TextStyle(
                            fontSize: 9.0,
                            fontWeight: FontWeight.w800,
                            color: isPlaying ? p.playingGlow : gold,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 0,
                      left: 14,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Tooltip(
                            message: 'اضغط لعرض التفسير',
                            child: GestureDetector(
                              onTap: widget.onInspect ?? widget.onTap,
                              child: AyahRosette(
                                label: rosetteLabel,
                                strokeColor: borderAccent,
                                fillColor: p.bgSurface,
                                textColor: borderAccent,
                                size: 25,
                              ),
                            ),
                          ),
                          if (widget.isBookmarked) ...[
                            const SizedBox(width: 3),
                            Container(
                              width: 19,
                              height: 19,
                              decoration: BoxDecoration(
                                color: p.brandPrimary,
                                shape: BoxShape.circle,
                                border: Border.all(color: p.bgSurface, width: 1.4),
                              ),
                              child: Icon(
                                Icons.bookmark_rounded,
                                size: 11,
                                color: p.brandPrimaryText,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              )
            else
              Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Right arabesque flourish (RTL start side)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: SizedBox(
                    width: 38,
                    height: 40,
                    child: CustomPaint(
                      painter: _ArabesqueFlourishPainter(
                        color: borderAccent,
                        mirror: false,
                        glowing: isLit,
                      ),
                    ),
                  ),
                ),
                // Illuminated double-bordered manuscript cartouche.
                // Top padding sits INSIDE the Stack so the rosette and crown
                // remain 100% within the Stack's hit-test bounds.
                Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        constraints: const BoxConstraints(minWidth: 136, maxWidth: 272),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topRight,
                            end: Alignment.bottomLeft,
                            colors: [topGrad, botGrad],
                          ),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: borderAccent,
                            width: isPlaying ? 2.2 : (isLit ? 1.85 : 1.5),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: borderAccent.withValues(
                                alpha: isPlaying
                                    ? 0.42
                                    : (_hovered ? 0.34 : (p.isDark ? 0.22 : 0.20)),
                              ),
                              blurRadius: isPlaying ? 18 : (_hovered ? 16 : 12),
                              spreadRadius: isPlaying ? 1.8 : (_hovered ? 1.0 : 0.4),
                              offset: Offset(0, _hovered && !_pressed ? 3 : 2),
                            ),
                          ],
                        ),
                        child: Material(
                          color: Colors.transparent,
                          borderRadius: BorderRadius.circular(999),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            splashColor: borderAccent.withValues(alpha: 0.18),
                            highlightColor: borderAccent.withValues(alpha: 0.10),
                            onHighlightChanged: (v) {
                              if (_pressed != v) setState(() => _pressed = v);
                            },
                            onTap: widget.onTap ?? widget.onInspect,
                            onLongPress: widget.onInspect,
                            child: Container(
                              margin: const EdgeInsets.all(3.2),
                              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 9),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: innerBorder, width: 0.9),
                              ),
                              child: buildSingleWordContent(),
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Subtle crown label identifying Huruf Muqatta'ah
                    Positioned(
                      top: 1,
                      right: 18,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: p.bgSurface,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: borderAccent.withValues(alpha: isLit ? 0.85 : 0.55),
                            width: 0.9,
                          ),
                        ),
                        child: Text(
                          'الحروف المقطّعة',
                          style: TextStyle(
                            fontSize: 9.0,
                            fontWeight: FontWeight.w800,
                            color: isPlaying ? p.playingGlow : gold,
                            letterSpacing: 0.1,
                          ),
                        ),
                      ),
                    ),
                    // Tappable octagonal Ayah Rosette (opens Tafsir sheet) + bookmark dot
                    Positioned(
                      top: 0,
                      left: 12,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Tooltip(
                            message: 'اضغط لعرض التفسير',
                            child: GestureDetector(
                              onTap: widget.onInspect ?? widget.onTap,
                              child: AyahRosette(
                                label: rosetteLabel,
                                strokeColor: borderAccent,
                                fillColor: p.bgSurface,
                                textColor: borderAccent,
                                size: 25,
                              ),
                            ),
                          ),
                          if (widget.isBookmarked) ...[
                            const SizedBox(width: 3),
                            Container(
                              width: 19,
                              height: 19,
                              decoration: BoxDecoration(
                                color: p.brandPrimary,
                                shape: BoxShape.circle,
                                border: Border.all(color: p.bgSurface, width: 1.4),
                              ),
                              child: Icon(
                                Icons.bookmark_rounded,
                                size: 11,
                                color: p.brandPrimaryText,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                // Left arabesque flourish (RTL end side)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: SizedBox(
                    width: 38,
                    height: 40,
                    child: CustomPaint(
                      painter: _ArabesqueFlourishPainter(
                        color: borderAccent,
                        mirror: true,
                        glowing: isLit,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            // Quick-access action pills in normal layout bounds (100% hit-testable!)
            if (widget.onTap != null || widget.onInspect != null) ...[
              const SizedBox(height: 6),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.onTap != null)
                    _ActionMicroPill(
                      label: isPlaying
                          ? (widget.isAudioPaused ? 'متوقف' : 'يتلو')
                          : 'استمع',
                      icon: isPlaying ? null : Icons.volume_up_rounded,
                      leadingWidget: isPlaying ? widget.playingIndicator : null,
                      active: isPlaying,
                      color: isPlaying ? p.brandPrimary : borderAccent,
                      textColor: isPlaying
                          ? p.brandPrimaryText
                          : (p.isDark ? const Color(0xFFF3E2B8) : const Color(0xFF4B3719)),
                      bgColor: isPlaying ? p.brandPrimary : p.bgSurface,
                      onTap: widget.onTap!,
                    ),
                  if (widget.onTap != null && widget.onInspect != null)
                    const SizedBox(width: 8),
                  if (widget.onInspect != null)
                    _ActionMicroPill(
                      label: 'تفسير',
                      icon: Icons.menu_book_rounded,
                      active: false,
                      color: borderAccent,
                      textColor: p.isDark
                          ? const Color(0xFFF3E2B8)
                          : const Color(0xFF4B3719),
                      bgColor: p.bgSurface,
                      onTap: widget.onInspect!,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ActionMicroPill extends StatelessWidget {
  const _ActionMicroPill({
    required this.label,
    required this.active,
    required this.color,
    required this.textColor,
    required this.bgColor,
    required this.onTap,
    this.icon,
    this.leadingWidget,
  });

  final String label;
  final IconData? icon;
  final Widget? leadingWidget;
  final bool active;
  final Color color;
  final Color textColor;
  final Color bgColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 2.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: color.withValues(alpha: active ? 1.0 : 0.62),
              width: active ? 1.2 : 0.9,
            ),
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: active ? 0.30 : 0.12),
                blurRadius: active ? 6 : 3,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (leadingWidget != null) ...[
                leadingWidget!,
                const SizedBox(width: 4),
              ] else if (icon != null) ...[
                Icon(icon, size: 11.5, color: active ? textColor : color),
                const SizedBox(width: 3.5),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                  color: textColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ArabesqueFlourishPainter extends CustomPainter {
  const _ArabesqueFlourishPainter({
    required this.color,
    required this.mirror,
    this.glowing = false,
  });

  final Color color;
  final bool mirror;
  final bool glowing;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    if (mirror) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }

    final w = size.width;
    final h = size.height;
    final cy = h / 2;

    final stroke = Paint()
      ..color = color.withValues(alpha: glowing ? 1.0 : 0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = glowing ? 1.45 : 1.25
      ..strokeCap = StrokeCap.round;

    final softStroke = Paint()
      ..color = color.withValues(alpha: glowing ? 0.70 : 0.48)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.95
      ..strokeCap = StrokeCap.round;

    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    // Central connecting stem into the cartouche edge
    canvas.drawLine(Offset(w * 0.22, cy), Offset(w, cy), stroke);

    // Upper graceful scroll curl
    final top = Path()
      ..moveTo(w * 0.96, cy - 3)
      ..cubicTo(w * 0.72, cy - 16, w * 0.42, cy - 16, w * 0.36, cy - 6.5)
      ..cubicTo(w * 0.33, cy - 2, w * 0.43, cy - 1, w * 0.47, cy - 4);
    canvas.drawPath(top, stroke);

    // Lower graceful scroll curl
    final bot = Path()
      ..moveTo(w * 0.96, cy + 3)
      ..cubicTo(w * 0.72, cy + 16, w * 0.42, cy + 16, w * 0.36, cy + 6.5)
      ..cubicTo(w * 0.33, cy + 2, w * 0.43, cy + 1, w * 0.47, cy + 4);
    canvas.drawPath(bot, stroke);

    // Subtle inner echo arcs
    canvas.drawArc(
      Rect.fromCenter(center: Offset(w * 0.76, cy), width: w * 0.36, height: h * 0.38),
      math.pi * 0.6,
      math.pi * 0.8,
      false,
      softStroke,
    );

    // Ornamental diamond finial at tip
    final tip = Path()
      ..moveTo(w * 0.10, cy)
      ..lineTo(w * 0.21, cy - 4.0)
      ..lineTo(w * 0.32, cy)
      ..lineTo(w * 0.21, cy + 4.0)
      ..close();
    canvas.drawPath(tip, fill);

    // Accent dots above & below
    canvas.drawCircle(Offset(w * 0.62, cy - 10.5), glowing ? 1.7 : 1.4, fill);
    canvas.drawCircle(Offset(w * 0.62, cy + 10.5), glowing ? 1.7 : 1.4, fill);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ArabesqueFlourishPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.mirror != mirror ||
      oldDelegate.glowing != glowing;
}
