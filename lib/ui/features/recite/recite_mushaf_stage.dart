import 'package:flutter/material.dart';

import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/fsrs_and_recall.dart';
import '../../core/design_system/atlas_tokens.dart';
import '../../core/theme.dart';
import '../../core/widgets/ayah_rosette.dart';
import '../../core/widgets/mushaf_surah_ornament.dart';
import 'recite_ayah_stage.dart' show TajweedColors;
import 'recite_controller.dart';
import 'recite_models.dart';

/// Tarteel-inspired continuous flowing Mushaf page (`مصحف متصل`) rendered in
/// Mathani's warm Kairouan Parchment (Light) / Royal Obsidian Gold (Dark) aesthetic:
/// - Classical Surah header banner + Basmalah (when ayah 1 is in scope).
/// - **Full previous ayahs** naturally visible right above (never truncated!).
/// - **Active ayah** seamlessly embedded with zero-shift inline word unveiling,
///   emerald verified prefix clauses, warm antique-gold cursor bar, Rubric Red
///   underlines on mistakes, subtle breath-checkpoint dots on long ayahs, and
///   **Hold-to-Peek** temporary 4-word gold preview.
/// - **Upcoming ayahs** flowing naturally below (zero spoilers in hidden mode).
/// - Smooth auto-scroll keeping the active ayah anchored comfortably in view.
class ReciteMushafStage extends StatefulWidget {
  const ReciteMushafStage({
    super.key,
    required this.ctrl,
    required this.palette,
    required this.scrollController,
    required this.onInspectFlag,
    required this.onInspectAyah,
    this.onLongPressAyah,
    this.pastMistakeVerses = const {},
  });

  final ReciteController ctrl;
  final AtlasPalette palette;
  final ScrollController scrollController;
  final void Function(CanonicalVerse verse, AyahFlagInfo flag) onInspectFlag;
  final void Function(CanonicalVerse verse) onInspectAyah;
  final void Function(CanonicalVerse verse, int index)? onLongPressAyah;
  final Set<int> pastMistakeVerses;

  @override
  State<ReciteMushafStage> createState() => _ReciteMushafStageState();
}

class _ReciteMushafStageState extends State<ReciteMushafStage> {
  final Map<int, GlobalKey> _ayahKeys = {};
  final GlobalKey _viewportKey = GlobalKey(debugLabel: 'mushaf-viewport');
  int _lastScrolledVerse = -1;
  int _lastScrolledCursor = -1;

  AtlasPalette get p => widget.palette;
  ReciteController get ctrl => widget.ctrl;

  GlobalKey _keyFor(int verseNumber) =>
      _ayahKeys.putIfAbsent(verseNumber, () => GlobalKey(debugLabel: 'mushaf-v$verseNumber'));

  @override
  void initState() {
    super.initState();
    _lastScrolledVerse = ctrl.activeVerse?.verseNumber ?? -1;
    _lastScrolledCursor = ctrl.liveCursorDisplayIdx;
    ctrl.addListener(_maybeAutoScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToActive(animate: false));
  }

  @override
  void didUpdateWidget(covariant ReciteMushafStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ctrl != widget.ctrl) {
      oldWidget.ctrl.removeListener(_maybeAutoScroll);
      widget.ctrl.addListener(_maybeAutoScroll);
    }
  }

  @override
  void dispose() {
    ctrl.removeListener(_maybeAutoScroll);
    super.dispose();
  }

  void _maybeAutoScroll() {
    final active = ctrl.activeVerse;
    if (active == null) return;
    final cursor = ctrl.liveCursorDisplayIdx;
    final ayahChanged = active.verseNumber != _lastScrolledVerse;
    final cursorJumped = cursor != _lastScrolledCursor && (cursor - _lastScrolledCursor).abs() >= 6;
    if (!ayahChanged && !cursorJumped) return;
    _lastScrolledVerse = active.verseNumber;
    _lastScrolledCursor = cursor;
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToActive(animate: true));
  }

  void _scrollToActive({required bool animate}) {
    if (!mounted) return;
    final active = ctrl.activeVerse;
    if (active == null) return;
    final ctx = _ayahKeys[active.verseNumber]?.currentContext;
    if (ctx == null) return;
    if (animate) {
      final vpCtx = _viewportKey.currentContext;
      final ayahObj = ctx.findRenderObject();
      final vpObj = vpCtx?.findRenderObject();
      if (ayahObj is RenderBox && vpObj is RenderBox && ayahObj.hasSize && vpObj.hasSize) {
        final top = ayahObj.localToGlobal(Offset.zero, ancestor: vpObj).dy;
        final bottom = top + ayahObj.size.height;
        if (top >= vpObj.size.height * 0.14 && bottom <= vpObj.size.height * 0.72) {
          return;
        }
      }
    }
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.32,
      duration: animate ? const Duration(milliseconds: 280) : Duration.zero,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final verses = ctrl.activeVerses;
    if (verses.isEmpty) return const SizedBox.shrink();

    final safeIdx = ctrl.activeIdx.clamp(0, verses.length - 1);
    final green = TajweedColors.verifiedGreen(p);
    final red = TajweedColors.mistakeRed(p);
    final showSurahHeader = verses.first.verseNumber == 1;
    final showBasmalah = showSurahHeader &&
        ctrl.currentSpec.surahNumber != 1 &&
        ctrl.currentSpec.surahNumber != 9;
    final mistakeSet = widget.pastMistakeVerses;
    final pageBg = p.isDark ? const Color(0xFF100F13) : const Color(0xFFFFFCF5);
    final pageBorder = p.brandAccent.withValues(alpha: p.isDark ? 0.24 : 0.30);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (ctrl.availableResumeVerse != null)
          Container(
            margin: const EdgeInsets.fromLTRB(14, 8, 14, 4),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: p.brandAccent.withValues(alpha: p.isDark ? 0.16 : 0.10),
              borderRadius: AtlasRadii.mdBorder,
              border: Border.all(color: p.brandAccent.withValues(alpha: 0.45)),
            ),
            child: Row(
              children: [
                Icon(Icons.history_rounded, size: 16, color: p.brandAccent),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    'توقّفت سابقًا عند الآية ${formatNum(ctrl.availableResumeVerse!)}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: p.textPrimary,
                    ),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    foregroundColor: p.isDark ? p.brandAccent : p.brandPrimary,
                  ),
                  onPressed: ctrl.jumpToSavedResumeVerse,
                  child: Text(
                    'متابعة من الآية ${formatNum(ctrl.availableResumeVerse!)}',
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            key: _viewportKey,
            controller: widget.scrollController,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
            child: RepaintBoundary(
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: pageBg,
                  borderRadius: BorderRadius.circular(AtlasRadii.xl),
                  border: Border.all(color: pageBorder, width: 1.25),
                  boxShadow: p.isDark
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.32),
                            blurRadius: 16,
                            offset: const Offset(0, 6),
                          ),
                        ]
                      : [
                          BoxShadow(
                            color: const Color(0xFF4A311E).withValues(alpha: 0.065),
                            blurRadius: 18,
                            offset: const Offset(0, 5),
                          ),
                        ],
                ),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 26),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AtlasRadii.lg),
                    border: Border.all(
                      color: p.brandAccent.withValues(alpha: p.isDark ? 0.14 : 0.16),
                      width: 0.8,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (showSurahHeader) _buildSurahBanner(showBasmalah: showBasmalah),
                      // Flowing centered Mushaf verses — each ayah flows inline-wrapped
                      // with full KFGQPC ligature fidelity and balanced symmetry.
                      for (var i = 0; i < verses.length; i++)
                        _buildAyahBand(
                          verse: verses[i],
                          index: i,
                          activeIdx: safeIdx,
                          green: green,
                          red: red,
                          hasPastMistake: mistakeSet.contains(verses[i].verseNumber),
                        ),
                      // Bottom breathing cushion so the last ayah can scroll to center.
                      const SizedBox(height: 110),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSurahBanner({required bool showBasmalah}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        children: [
          MushafSurahHeaderCartouche(
            surahNameAr: ctrl.currentSpec.nameAr,
            fontFamily: ctrl.effectiveRiwaya.fontFamily,
            fontScale: ctrl.mushafFontScale,
            palette: p,
          ),
          if (showBasmalah) ...[
            const SizedBox(height: 10),
            Text(
              'بِسْمِ ٱللَّهِ ٱلرَّحْمَٰنِ ٱلرَّحِيمِ',
              textDirection: TextDirection.rtl,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: ctrl.effectiveRiwaya.fontFamily,
                fontSize: 21 * ctrl.mushafFontScale,
                height: 1.7,
                color: p.textPrimary.withValues(alpha: 0.90),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(child: Divider(color: p.brandAccent.withValues(alpha: 0.25), height: 1)),
              Container(
                width: 6,
                height: 6,
                margin: const EdgeInsets.symmetric(horizontal: 10),
                transform: Matrix4.rotationZ(0.785398),
                transformAlignment: Alignment.center,
                decoration: BoxDecoration(
                  color: p.brandAccent.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
              Expanded(child: Divider(color: p.brandAccent.withValues(alpha: 0.25), height: 1)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAyahBand({
    required CanonicalVerse verse,
    required int index,
    required int activeIdx,
    required Color green,
    required Color red,
    required bool hasPastMistake,
  }) {
    final isActive = index == activeIdx;
    final isPrevious = index < activeIdx;
    final isUpcoming = index > activeIdx;
    final res = ctrl.resultFor(verse.verseNumber);
    final isNoted = res?.isActiveNote == true;
    final isPassed =
        res?.state == AyahState.passed || res?.state == AyahState.selfChecked || res?.dismissed == true;
    final words = ctrl.displayWordsFor(verse);
    final checkpointWords = ctrl.longAyahCheckpoints
        ? ctrl.clauseCheckpointDisplayWordsFor(verse)
        : const <int>{};
    final flaggedIndices = res?.flaggedDisplayWordIndices ?? const <int>{};
    final hasWholeAyahFlag = isNoted && res!.flags.any((f) => f.isWholeAyah);
    final peekedFlags = ctrl.peekedFlagWordsFor(verse.verseNumber);
    final hintWords = ctrl.hintWordCountFor(verse.verseNumber);
    final fontSize = 23.5 * ctrl.mushafFontScale;
    final canTapAyah = isNoted || (!ctrl.isListening && !ctrl.isEvaluating && !isActive);

    final amber = TajweedColors.experimentalAmber(p);
    final indigo = TajweedColors.maddIndigo(p);
    final hasNonMaddError = isNoted && res!.flags.any((f) => !f.isMadd && !f.isExperimental);
    final hasMaddOnly = isNoted && !hasNonMaddError && res!.flags.any((f) => f.isMadd);
    final accent = isNoted
        ? (hasNonMaddError ? red : (hasMaddOnly ? indigo : amber))
        : (isPassed ? green : p.brandAccent);

    final bandBg = isActive
        ? (isNoted
            ? accent.withValues(alpha: p.isDark ? 0.11 : 0.06)
            : p.brandAccent.withValues(alpha: p.isDark ? 0.075 : 0.055))
        : (isNoted ? accent.withValues(alpha: p.isDark ? 0.08 : 0.04) : Colors.transparent);

    final content = AnimatedContainer(
      key: _keyFor(verse.verseNumber),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      width: double.infinity,
      margin: EdgeInsets.symmetric(vertical: isActive ? 6 : 3),
      padding: EdgeInsets.symmetric(horizontal: isActive ? 12 : 6, vertical: isActive ? 11 : 5),
      decoration: BoxDecoration(
        color: bandBg,
        borderRadius: BorderRadius.circular(14),
        border: isActive
            ? Border.all(
                color: accent.withValues(alpha: isNoted ? 0.58 : 0.38),
                width: isNoted ? 1.35 : 1.05,
              )
            : null,
        boxShadow: (isActive && !p.isDark)
            ? [
                BoxShadow(
                  color: accent.withValues(alpha: 0.08),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Wrap(
        textDirection: TextDirection.rtl,
        alignment: WrapAlignment.center,
        runAlignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 5,
        runSpacing: 7,
        children: [
          for (var wIdx = 0; wIdx < words.length; wIdx++) ...[
            _buildInlineWord(
              verse: verse,
              word: words[wIdx],
              wIdx: wIdx,
              fontSize: fontSize,
              isActiveAyah: isActive,
              isPreviousAyah: isPrevious,
              isUpcomingAyah: isUpcoming,
              result: res,
              isPassedAyah: isPassed,
              isNotedAyah: isNoted,
              isFlaggedWord: !hasWholeAyahFlag && flaggedIndices.contains(wIdx),
              isHintRevealed: wIdx < hintWords,
              isPeekedFlag: peekedFlags.contains(wIdx),
              green: green,
              red: red,
            ),
            if (isActive && checkpointWords.contains(wIdx))
              Tooltip(
                message: 'وقفة تنفّس — يتم التحقّق تلقائيًا هنا',
                child: Container(
                  width: 5,
                  height: 5,
                  margin: const EdgeInsets.symmetric(horizontal: 1),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: p.brandAccent.withValues(alpha: 0.65),
                  ),
                ),
              ),
          ],
          // Inline Mushaf Ayah Rosette
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: AyahRosette(
              label: formatNum(verse.verseNumber),
              strokeColor: isNoted
                  ? accent
                  : (isPassed
                      ? green
                      : (hasPastMistake
                          ? amber.withValues(alpha: 0.60)
                          : (isActive ? p.brandAccent : p.textMuted.withValues(alpha: 0.55)))),
              fillColor: p.bgSurface,
              textColor: isNoted
                  ? accent
                  : (isPassed ? green : (isActive ? p.textPrimary : p.textMuted)),
              size: isActive ? 25 : 21,
            ),
          ),
        ],
      ),
    );

    final guideItems = (isActive && ctrl.showTajweedGuide && !ctrl.isSelfReciteMode)
        ? ctrl.tajweedGuideFor(verse.verseNumber)
        : const <TajweedRuleGuideItem>[];
    final bandWithGuide = guideItems.isEmpty
        ? content
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              content,
              _buildActiveTajweedGuide(guideItems),
            ],
          );

    final hasLongPress = widget.onLongPressAyah != null;
    if (!canTapAyah && !hasLongPress) return bandWithGuide;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: canTapAyah
          ? () {
              if (isNoted) {
                widget.onInspectAyah(verse);
              } else {
                ctrl.selectAyahIndex(index);
              }
            }
          : null,
      onLongPress: hasLongPress ? () => widget.onLongPressAyah!(verse, index) : null,
      child: bandWithGuide,
    );
  }

  Widget _buildActiveTajweedGuide(List<TajweedRuleGuideItem> guideItems) {
    final indigo = TajweedColors.maddIndigo(p);
    final amber = TajweedColors.experimentalAmber(p);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: p.bgElevated.withValues(alpha: p.isDark ? 0.45 : 0.65),
        borderRadius: AtlasRadii.mdBorder,
      ),
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final g in guideItems)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: (g.kind == 'madd' ? indigo : (g.kind == 'qalqalah' ? amber : p.brandAccent))
                    .withValues(alpha: 0.12),
                borderRadius: AtlasRadii.pillBorder,
              ),
              child: Text(
                '${g.labelAr} (${formatNum(g.count)})',
                style: TextStyle(
                  fontSize: 10.2,
                  fontWeight: FontWeight.w700,
                  color: g.kind == 'madd' ? indigo : (g.kind == 'qalqalah' ? amber : p.textSecondary),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildInlineWord({
    required CanonicalVerse verse,
    required String word,
    required int wIdx,
    required double fontSize,
    required bool isActiveAyah,
    required bool isPreviousAyah,
    required bool isUpcomingAyah,
    required AyahTakeResult? result,
    required bool isPassedAyah,
    required bool isNotedAyah,
    required bool isFlaggedWord,
    required bool isHintRevealed,
    required bool isPeekedFlag,
    required Color green,
    required Color red,
  }) {
    final policy = ctrl.hidePolicy;
    final isVerifiedPrefixWord = isActiveAyah && wIdx < ctrl.passedPrefixDisplayCount;
    final isResumeStartWord =
        isActiveAyah && ctrl.hasMidAyahResume && wIdx == ctrl.ayahResumeDisplayWord && !isPassedAyah;
    final isSettledRevealed = isActiveAyah &&
        policy == ReciteHidePolicy.revealSettled &&
        ctrl.isListening &&
        wIdx < ctrl.liveSettledRevealCount;
    final isHoldPeeked = ctrl.isWordTemporarilyPeeked(verse.verseNumber, wIdx);
    final isCursorWord =
        isActiveAyah && ((ctrl.isListening && wIdx == ctrl.liveCursorDisplayIdx) || isResumeStartWord);

    // Previous ayahs stay fully readable in calm Mushaf ink (true Tarteel context!).
    // Active ayah obeys `hidePolicy` strictly with zero false spoilers.
    // Upcoming ayahs stay hidden in hidden/word-by-word mode so memory is tested fairly.
    final isRevealed = isPreviousAyah ||
        policy == ReciteHidePolicy.visible ||
        isPassedAyah ||
        isVerifiedPrefixWord ||
        isSettledRevealed ||
        isHintRevealed ||
        isPeekedFlag ||
        isFlaggedWord ||
        isHoldPeeked;

    AyahFlagInfo? flagObj;
    if (isFlaggedWord && result != null) {
      for (final f in result.flags) {
        if (f.displayWordIndex == wIdx) {
          flagObj = f;
          break;
        }
      }
    }
    final flagColor = flagObj != null ? TajweedColors.forFlag(p, flagObj) : red;

    Color fg = isPreviousAyah
        ? (isPassedAyah ? p.textPrimary.withValues(alpha: 0.85) : p.textSecondary)
        : (isUpcomingAyah ? p.textSecondary.withValues(alpha: 0.65) : p.textPrimary);
    Color bg = Colors.transparent;
    Border? border;
    TextDecoration? deco;

    if (isFlaggedWord && isNotedAyah) {
      fg = flagColor;
      bg = flagColor.withValues(alpha: p.isDark ? 0.24 : 0.12);
      deco = TextDecoration.underline;
    } else if (isHoldPeeked && !isPassedAyah) {
      fg = p.brandAccent;
      bg = p.brandAccent.withValues(alpha: p.isDark ? 0.18 : 0.12);
    } else if (isPassedAyah && isActiveAyah) {
      fg = green;
    } else if (isVerifiedPrefixWord) {
      fg = green;
      bg = green.withValues(alpha: p.isDark ? 0.11 : 0.055);
    } else if (isSettledRevealed) {
      fg = p.textPrimary;
      bg = p.brandAccent.withValues(alpha: p.isDark ? 0.12 : 0.075);
    } else if (!isRevealed) {
      bg = isCursorWord
          ? p.brandAccent.withValues(alpha: p.isDark ? 0.20 : 0.13)
          : p.textMuted.withValues(alpha: isUpcomingAyah ? (p.isDark ? 0.09 : 0.055) : (p.isDark ? 0.14 : 0.085));
      if (isCursorWord) {
        border = Border(bottom: BorderSide(color: p.brandAccent, width: 2.2));
      }
    }

    final wordBox = AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      padding: EdgeInsets.symmetric(horizontal: isRevealed ? 2.5 : 4, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: border,
      ),
      child: AnimatedOpacity(
        opacity: isRevealed ? (isHoldPeeked ? 0.88 : 1.0) : 0.0,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        child: Text(
          word,
          textDirection: TextDirection.rtl,
          style: TextStyle(
            fontFamily: ctrl.effectiveRiwaya.fontFamily,
            fontSize: fontSize,
            height: 1.85,
            color: fg,
            decoration: deco,
            decorationColor: flagColor,
            decorationThickness: 2.0,
          ),
        ),
      ),
    );

    if (flagObj != null && isNotedAyah) {
      return GestureDetector(
        onTap: () => widget.onInspectFlag(verse, flagObj!),
        child: wordBox,
      );
    }
    if (!isRevealed && isActiveAyah) {
      return GestureDetector(
        onTap: () => ctrl.revealWord(verse.verseNumber, wIdx),
        child: wordBox,
      );
    }
    return wordBox;
  }
}
