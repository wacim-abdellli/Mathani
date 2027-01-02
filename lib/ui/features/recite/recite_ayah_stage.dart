import 'package:flutter/material.dart';

import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/fsrs_and_recall.dart';
import '../../core/design_system/atlas_tokens.dart';
import '../../core/theme.dart';
import '../../core/widgets/ayah_rosette.dart';
import 'recite_controller.dart';
import 'recite_models.dart';

/// Shared dignified Tajweed feedback palette (Light & Dark).
class TajweedColors {
  TajweedColors._();

  static Color mistakeRed(AtlasPalette p) =>
      p.isDark ? const Color(0xFFF07167) : const Color(0xFFB92B27);

  static Color maddIndigo(AtlasPalette p) =>
      p.isDark ? const Color(0xFFA99AF0) : const Color(0xFF5B4B9E);

  static Color verifiedGreen(AtlasPalette p) =>
      p.isDark ? const Color(0xFF7FD1AE) : const Color(0xFF1E6B4B);

  static Color experimentalAmber(AtlasPalette p) =>
      p.isDark ? const Color(0xFFE6B566) : const Color(0xFFB56E18);

  static Color forFlag(AtlasPalette p, AyahFlagInfo flag) {
    if (flag.isExperimental) return experimentalAmber(p);
    if (flag.isMadd) return maddIndigo(p);
    return mistakeRed(p);
  }
}

/// Spacious, calm Mushaf-first recitation stage:
/// - Minimal single-line prev/next context cues (zero heavy stacked boxes).
/// - Large crisp KFGQPC Arabic text on an open surface.
/// - Zero false canonical reveal in hidden mode (`fullyHidden` shows soft pills
///   and a subtle cursor dot while reciting; words reveal on pass or tap-to-peek).
/// - **Persistent Rubric Red Correction Card** pinned beneath the ayah whenever
///   a mistake exists — NEVER auto-erased, stays visible even while re-recording
///   until the learner actually recites the ayah cleanly!
class ReciteAyahStage extends StatelessWidget {
  const ReciteAyahStage({
    super.key,
    required this.ctrl,
    required this.palette,
    required this.scrollController,
    required this.onInspectFlag,
    required this.onInspectAyah,
  });

  final ReciteController ctrl;
  final AtlasPalette palette;
  final ScrollController scrollController;
  final void Function(CanonicalVerse verse, AyahFlagInfo flag) onInspectFlag;
  final void Function(CanonicalVerse verse) onInspectAyah;

  AtlasPalette get p => palette;

  @override
  Widget build(BuildContext context) {
    final verses = ctrl.activeVerses;
    if (verses.isEmpty) return const SizedBox.shrink();

    final safeIdx = ctrl.activeIdx.clamp(0, verses.length - 1);
    final activeVerse = verses[safeIdx];
    final prevIdx = safeIdx > 0 ? safeIdx - 1 : null;
    final nextIdx = safeIdx + 1 < verses.length ? safeIdx + 1 : null;

    final green = TajweedColors.verifiedGreen(p);
    final red = TajweedColors.mistakeRed(p);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (ctrl.availableResumeVerse != null)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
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
          if (prevIdx != null) _contextRow(verses[prevIdx], prevIdx, isPrev: true, green: green, red: red),
          Expanded(
            child: SingleChildScrollView(
              controller: scrollController,
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: RepaintBoundary(
                child: KeyedSubtree(
                  key: ValueKey('recite-mushaf-${activeVerse.verseNumber}'),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildActiveCanvas(activeVerse, green, red),
                      _buildPersistentCorrectionCard(activeVerse, green, red),
                      _buildOptionalTajweedGuide(activeVerse),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (nextIdx != null) _contextRow(verses[nextIdx], nextIdx, isPrev: false, green: green, red: red),
        ],
      ),
    );
  }

  Widget _contextRow(
    CanonicalVerse v,
    int idx, {
    required bool isPrev,
    required Color green,
    required Color red,
  }) {
    final res = ctrl.resultFor(v.verseNumber);
    final isNoted = res?.isActiveNote == true;
    final isPassed =
        res?.state == AyahState.passed || res?.state == AyahState.selfChecked || res?.dismissed == true;
    final isChecking = res?.state == AyahState.checking;
    final blocked = ctrl.isHoldingActiveAyah && !isPrev;
    final canTap = isNoted || (!blocked && !ctrl.isListening && !ctrl.isEvaluating);
    final showPrevAnchor = isPrev && (isPassed || ctrl.activeIdx > 0);
    String? prevAnchorText;
    if (showPrevAnchor) {
      final prevWords = ctrl.displayWordsFor(v);
      if (prevWords.isNotEmpty) {
        final tail = prevWords.length > 6 ? prevWords.sublist(prevWords.length - 6) : prevWords;
        prevAnchorText = prevWords.length > 6 ? '... ${tail.join(' ')}' : tail.join(' ');
      }
    }

    return Opacity(
      opacity: canTap ? (isPrev ? 0.90 : 0.62) : 0.35,
      child: InkWell(
        borderRadius: AtlasRadii.pillBorder,
        onTap: canTap
            ? () {
                if (isNoted) {
                  onInspectAyah(v);
                } else {
                  ctrl.selectAyahIndex(idx);
                }
              }
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  AyahRosette(
                    label: formatNum(v.verseNumber),
                    strokeColor: isNoted ? red : (isPassed ? green : p.textMuted),
                    fillColor: p.bgSurface,
                    textColor: isNoted ? red : (isPassed ? green : p.textMuted),
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  if (isChecking)
                    Text('جارٍ الفحص...', style: TextStyle(fontSize: 11, color: p.brandAccent, fontWeight: FontWeight.w700))
                  else if (isNoted)
                    Flexible(
                      child: Text(
                        'ملاحظة للمراجعة (${formatNum(res!.flags.length)}) • اضغط للعرض',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: red),
                      ),
                    )
                  else if (isPassed)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.check_circle_rounded, size: 13.5, color: green),
                        const SizedBox(width: 4),
                        Text(
                          res?.dismissed == true ? 'مُعتمدة' : 'متقنة',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: green),
                        ),
                      ],
                    )
                  else
                    Text(
                      isPrev ? 'الآية السابقة' : 'الآية التالية',
                      style: TextStyle(fontSize: 11, color: p.textMuted, fontWeight: FontWeight.w600),
                    ),
                  const Spacer(),
                  Icon(
                    isPrev ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                    size: 13.5,
                    color: p.textMuted.withValues(alpha: 0.7),
                  ),
                ],
              ),
              if (prevAnchorText != null) ...[
                const SizedBox(height: 3),
                Padding(
                  padding: const EdgeInsets.only(right: 28),
                  child: Text(
                    prevAnchorText,
                    textDirection: TextDirection.rtl,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: ctrl.effectiveRiwaya.fontFamily,
                      fontSize: 15.5 * ctrl.mushafFontScale.clamp(0.9, 1.15),
                      height: 1.45,
                      color: p.textMuted.withValues(alpha: 0.85),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActiveCanvas(CanonicalVerse verse, Color green, Color red) {
    final res = ctrl.resultFor(verse.verseNumber);
    final isChecking = res?.state == AyahState.checking;
    final isNoted = res?.isActiveNote == true;
    final isPassed =
        res?.state == AyahState.passed || res?.state == AyahState.selfChecked || res?.dismissed == true;
    final words = ctrl.displayWordsFor(verse);
    final flaggedIndices = res?.flaggedDisplayWordIndices ?? const <int>{};
    final hasWholeAyahFlag = isNoted && res!.flags.any((f) => f.isWholeAyah);
    final peekedFlags = ctrl.peekedFlagWordsFor(verse.verseNumber);
    final hintWords = ctrl.hintWordCountFor(verse.verseNumber);
    final showCue = ctrl.isCueShownFor(verse.verseNumber);
    final cueText = showCue ? ctrl.activeThematicCue() : null;
    final checkpointWords = ctrl.longAyahCheckpoints
        ? ctrl.clauseCheckpointDisplayWordsFor(verse)
        : const <int>{};
    final amber = TajweedColors.experimentalAmber(p);
    final indigo = TajweedColors.maddIndigo(p);

    final hasNonMaddError = isNoted && res!.flags.any((f) => !f.isMadd && !f.isExperimental);
    final hasMaddOnly = isNoted && !hasNonMaddError && res!.flags.any((f) => f.isMadd);
    final cardAccent = isNoted
        ? (hasNonMaddError ? red : (hasMaddOnly ? indigo : amber))
        : (isPassed ? green : p.brandAccent);

    final qariPlaying = ctrl.isQariPlayingVerse(verse.verseNumber);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 18),
      decoration: BoxDecoration(
        color: isNoted
            ? cardAccent.withValues(alpha: p.isDark ? 0.11 : 0.055)
            : isPassed
                ? green.withValues(alpha: p.isDark ? 0.08 : 0.05)
                : Colors.transparent,
        borderRadius: BorderRadius.circular(AtlasRadii.xl),
        border: (isNoted || isPassed)
            ? Border.all(
                color: cardAccent.withValues(alpha: isNoted ? 0.65 : 0.32),
                width: isNoted ? 1.5 : 1.0,
              )
            : Border.all(color: p.borderSubtle.withValues(alpha: 0.40)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Integrated smooth deterministic analyzing bar (zero layout jump!).
          SizedBox(
            height: 4.5,
            child: AnimatedOpacity(
              opacity: ctrl.isEvaluating ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              child: ClipRRect(
                borderRadius: AtlasRadii.pillBorder,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.0, end: ctrl.isEvaluating ? ctrl.evalProgress.clamp(0.08, 1.0) : 0.0),
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  builder: (_, val, _) => LinearProgressIndicator(
                    value: val,
                    minHeight: 4.5,
                    backgroundColor: p.brandAccent.withValues(alpha: p.isDark ? 0.18 : 0.12),
                    valueColor: AlwaysStoppedAnimation(p.brandAccent),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          // Minimal active ayah header
          Row(
            children: [
              AyahRosette(
                label: formatNum(verse.verseNumber),
                strokeColor: cardAccent,
                fillColor: p.bgSurface,
                textColor: cardAccent,
                size: 26,
              ),
              const SizedBox(width: 8),
              if (isChecking)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 1.8, color: p.brandAccent),
                    ),
                    const SizedBox(width: 6),
                    Text('جارٍ الفحص...', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: p.brandAccent)),
                  ],
                )
              else if (isNoted)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: cardAccent.withValues(alpha: p.isDark ? 0.24 : 0.13),
                    borderRadius: AtlasRadii.pillBorder,
                  ),
                  child: Text(
                    hasWholeAyahFlag ? 'آية مختلفة' : '${formatNum(res!.flags.length)} ملاحظة',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: cardAccent),
                  ),
                )
              else if (isPassed)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.check_circle_rounded, size: 15, color: green),
                    const SizedBox(width: 4),
                    Text(
                      res?.dismissed == true ? 'مُعتمدة' : 'أحسنت',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: green),
                    ),
                  ],
                )
              else
                Text(
                  'الآية ${formatNum(verse.verseNumber)}',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.textSecondary),
                ),
              const Spacer(),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: qariPlaying ? 'إيقاف القارئ' : 'استمع للقارئ',
                onPressed: () => ctrl.playQariForAyah(verse.verseNumber),
                icon: Icon(
                  qariPlaying ? Icons.stop_circle_rounded : Icons.volume_up_rounded,
                  size: 21,
                  color: qariPlaying ? red : p.brandAccent,
                ),
              ),
            ],
          ),
          if (cueText != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: p.bgElevated.withValues(alpha: p.isDark ? 0.55 : 0.78),
                borderRadius: AtlasRadii.smBorder,
              ),
              child: Text(
                cueText,
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: p.textSecondary),
              ),
            ),
          ],
          const SizedBox(height: 18),
          Wrap(
            textDirection: TextDirection.rtl,
            alignment: WrapAlignment.center,
            spacing: 6,
            runSpacing: 12,
            children: [
              for (var wIdx = 0; wIdx < words.length; wIdx++) ...[
                _buildWordChip(
                  verse: verse,
                  word: words[wIdx],
                  wIdx: wIdx,
                  result: res,
                  isPassedAyah: isPassed,
                  isNotedAyah: isNoted,
                  hasWholeAyahFlag: hasWholeAyahFlag,
                  isFlaggedWord: !hasWholeAyahFlag && flaggedIndices.contains(wIdx),
                  isHintRevealed: wIdx < hintWords,
                  isPeekedFlag: peekedFlags.contains(wIdx),
                  green: green,
                ),
                if (checkpointWords.contains(wIdx))
                  Tooltip(
                    message: 'وقفة تنفّس — يتم التحقّق تلقائيًا هنا',
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 16),
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: p.brandAccent.withValues(alpha: 0.65),
                        ),
                      ),
                    ),
                  ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          if (ctrl.hidePolicy == ReciteHidePolicy.fullyHidden && !isPassed && !isNoted)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                'اضغط على أي كلمة مخفية لكشفها',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 10.5, color: p.textMuted),
              ),
            ),
        ],
      ),
    );
  }

  /// Persistent Rubric Red (or Madd Indigo) correction card pinned right under
  /// the ayah whenever `isNoted == true` — stays visible until the user passes!
  Widget _buildPersistentCorrectionCard(CanonicalVerse verse, Color green, Color red) {
    final res = ctrl.resultFor(verse.verseNumber);
    if (res == null || !res.isActiveNote) return const SizedBox.shrink();

    final primaryFlag = res.flags.first;
    final words = ctrl.displayWordsFor(verse);
    final quranWord = (!primaryFlag.isWholeAyah &&
            primaryFlag.displayWordIndex >= 0 &&
            primaryFlag.displayWordIndex < words.length)
        ? words[primaryFlag.displayWordIndex]
        : null;
    final accent = TajweedColors.forFlag(p, primaryFlag);
    final hasWav = ctrl.wavFor(verse.verseNumber) != null;
    final isPlayingOwn = ctrl.replayingOwnVoice &&
        !ctrl.isReplayingWordClip &&
        ctrl.replayingVerse == verse.verseNumber;
    final isPlayingWordClip = ctrl.replayingOwnVoice &&
        ctrl.isReplayingWordClip &&
        ctrl.replayingVerse == verse.verseNumber;
    final qariPlaying = ctrl.isQariPlayingVerse(verse.verseNumber);
    final canPlayWordSlice = !primaryFlag.isWholeAyah &&
        primaryFlag.wordStartMs != null &&
        primaryFlag.wordEndMs != null &&
        hasWav;
    final canRevealAyah = primaryFlag.isWholeAyah &&
        ctrl.hidePolicy != ReciteHidePolicy.visible &&
        ctrl.hintWordCountFor(verse.verseNumber) < words.length;

    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: p.isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(AtlasRadii.lg),
        border: Border.all(color: accent.withValues(alpha: 0.58), width: 1.3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: AtlasRadii.smBorder,
            onTap: () => onInspectFlag(verse, primaryFlag),
            child: Row(
              children: [
                Icon(Icons.error_rounded, size: 19, color: accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    primaryFlag.labelAr,
                    style: TextStyle(fontSize: 13.2, fontWeight: FontWeight.w800, color: accent),
                  ),
                ),
                Icon(Icons.chevron_left_rounded, size: 18, color: accent.withValues(alpha: 0.8)),
              ],
            ),
          ),
          if (primaryFlag.expectedCueAr != null || primaryFlag.heardCueAr != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: p.bgSurface.withValues(alpha: p.isDark ? 0.55 : 0.90),
                borderRadius: AtlasRadii.smBorder,
                border: Border.all(color: accent.withValues(alpha: 0.25)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'المطلوب:',
                        style: TextStyle(
                          fontSize: 11.0,
                          fontWeight: FontWeight.w800,
                          color: green,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              if (quranWord != null)
                                TextSpan(
                                  text: quranWord,
                                  style: TextStyle(
                                    fontFamily: ctrl.effectiveRiwaya.fontFamily,
                                    fontSize: 16.0,
                                    height: 1.35,
                                    color: p.textPrimary,
                                  ),
                                ),
                              if (quranWord != null && primaryFlag.expectedCueAr != null)
                                TextSpan(
                                  text: ' • ',
                                  style: TextStyle(fontSize: 11.0, color: p.textMuted),
                                ),
                              if (primaryFlag.expectedCueAr != null)
                                TextSpan(
                                  text: primaryFlag.expectedCueAr!,
                                  style: TextStyle(
                                    fontSize: 11.6,
                                    fontWeight: FontWeight.w700,
                                    color: p.textPrimary,
                                  ),
                                ),
                            ],
                          ),
                          textDirection: TextDirection.rtl,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ما التقطه الميكروفون:',
                        style: TextStyle(
                          fontSize: 11.0,
                          fontWeight: FontWeight.w800,
                          color: accent,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          primaryFlag.heardCueAr ?? primaryFlag.explanationAr ?? '',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.6,
                            fontWeight: FontWeight.w700,
                            color: p.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ] else if (primaryFlag.explanationAr != null &&
              primaryFlag.explanationAr!.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              primaryFlag.explanationAr!,
              style: TextStyle(
                fontSize: 11.8,
                height: 1.4,
                fontWeight: FontWeight.w600,
                color: p.textSecondary,
              ),
            ),
          ],
          // Inline mistake chips (100% canonical Uthmani Quran script)
          if (!primaryFlag.isWholeAyah && res.flags.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final f in res.flags.take(6))
                  Builder(builder: (_) {
                    final fColor = TajweedColors.forFlag(p, f);
                    final words = ctrl.displayWordsFor(verse);
                    final quranWord = (f.displayWordIndex >= 0 &&
                            f.displayWordIndex < words.length)
                        ? words[f.displayWordIndex]
                        : null;
                    final label = f.isMadd && f.measuredCount != null
                        ? '${f.maddClassLabelAr ?? f.labelAr} • ${formatNum(f.measuredCount!)} حركات'
                        : (quranWord != null
                            ? '$quranWord • ${f.shortTagAr}'
                            : '${f.shortTagAr} • كلمة ${formatNum(f.displayWordIndex + 1)}');
                    return InkWell(
                      borderRadius: AtlasRadii.pillBorder,
                      onTap: () => onInspectFlag(verse, f),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: fColor.withValues(alpha: p.isDark ? 0.24 : 0.12),
                          borderRadius: AtlasRadii.pillBorder,
                          border: Border.all(color: fColor.withValues(alpha: 0.55)),
                        ),
                        child: Text(
                          label,
                          textDirection: TextDirection.rtl,
                          style: TextStyle(
                            fontFamily: quranWord != null && !(f.isMadd && f.measuredCount != null)
                                ? ctrl.effectiveRiwaya.fontFamily
                                : null,
                            fontSize: quranWord != null && !(f.isMadd && f.measuredCount != null)
                                ? 15.5
                                : 12.0,
                            fontWeight: FontWeight.w700,
                            color: fColor,
                          ),
                        ),
                      ),
                    );
                  }),
              ],
            ),
          ],
          if (primaryFlag.isWholeAyah && primaryFlag.detailArabic != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: p.bgSurface.withValues(alpha: p.isDark ? 0.50 : 0.85),
                borderRadius: AtlasRadii.smBorder,
              ),
              child: Text(
                'الآية المسموعة: ${primaryFlag.detailArabic}',
                textDirection: TextDirection.rtl,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: ctrl.effectiveRiwaya.fontFamily,
                  fontSize: 17.5,
                  height: 1.55,
                  color: p.textPrimary,
                ),
              ),
            ),
          ],
          if (ctrl.isListening && ctrl.pausedOnNote) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: green.withValues(alpha: p.isDark ? 0.18 : 0.10),
                borderRadius: AtlasRadii.pillBorder,
                border: Border.all(color: green.withValues(alpha: 0.45)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: green),
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      ctrl.hasMidAyahResume
                          ? 'الميكروفون يستمع — أكمل من الكلمة ${formatNum(ctrl.ayahResumeDisplayWord + 1)} مباشرة'
                          : 'الميكروفون يستمع — أعد الآن مباشرة',
                      style: TextStyle(fontSize: 11.4, fontWeight: FontWeight.w800, color: green),
                    ),
                  ),
                ],
              ),
            ),
          ] else if (ctrl.hasMidAyahResume) ...[
            const SizedBox(height: 8),
            Text(
              'تقدّمك محفوظ — اضغط الميكروفون وأكمل من الكلمة ${formatNum(ctrl.ayahResumeDisplayWord + 1)}',
              style: TextStyle(fontSize: 11.4, fontWeight: FontWeight.w700, color: green),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: p.textPrimary,
                ),
                onPressed: () => ctrl.playQariForAyah(verse.verseNumber),
                icon: Icon(qariPlaying ? Icons.stop_rounded : Icons.volume_up_rounded, size: 17),
                label: Text(qariPlaying ? 'إيقاف' : 'القارئ', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
              ),
              if (canPlayWordSlice)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: isPlayingWordClip ? accent : p.brandPrimary,
                  ),
                  onPressed: () => ctrl.playOwnWordClip(
                    verse.verseNumber,
                    startMs: primaryFlag.wordStartMs!,
                    endMs: primaryFlag.wordEndMs!,
                  ),
                  icon: Icon(
                    isPlayingWordClip ? Icons.stop_rounded : Icons.graphic_eq_rounded,
                    size: 17,
                  ),
                  label: Text(
                    isPlayingWordClip ? 'إيقاف' : 'اسمع الكلمة',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              if (hasWav)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: accent,
                  ),
                  onPressed: () => ctrl.playOwnVoice(verse.verseNumber),
                  icon: Icon(isPlayingOwn ? Icons.stop_rounded : Icons.headphones_rounded, size: 17),
                  label: Text(
                    isPlayingOwn
                        ? 'إيقاف'
                        : (ctrl.wavDurationSeconds(verse.verseNumber) != null
                            ? 'تسجيلك (${formatNum(ctrl.wavDurationSeconds(verse.verseNumber)!)}ث)'
                            : 'تسجيلك'),
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              if (canRevealAyah)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: p.brandPrimary,
                  ),
                  onPressed: () => ctrl.revealEntireAyah(verse.verseNumber),
                  icon: const Icon(Icons.visibility_rounded, size: 16),
                  label: const Text('اكشف الآية', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                ),
              if (ctrl.hasMidAyahResume)
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: p.textSecondary,
                  ),
                  onPressed: () => ctrl.restartAyahFromBeginning(verse.verseNumber),
                  child: const Text('من أول الآية', style: TextStyle(fontSize: 11.4, fontWeight: FontWeight.w700)),
                ),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: green,
                ),
                onPressed: () => ctrl.dismissAyahNote(verse.verseNumber),
                child: const Text('تلاوتي صحيحة', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildOptionalTajweedGuide(CanonicalVerse verse) {
    if (!ctrl.showTajweedGuide || ctrl.isSelfReciteMode) return const SizedBox.shrink();
    final guideItems = ctrl.tajweedGuideFor(verse.verseNumber);
    if (guideItems.isEmpty) return const SizedBox.shrink();
    final indigo = TajweedColors.maddIndigo(p);
    final amber = TajweedColors.experimentalAmber(p);

    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: p.bgElevated.withValues(alpha: p.isDark ? 0.45 : 0.65),
        borderRadius: AtlasRadii.mdBorder,
      ),
      child: Wrap(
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

  Widget _buildWordChip({
    required CanonicalVerse verse,
    required String word,
    required int wIdx,
    required AyahTakeResult? result,
    required bool isPassedAyah,
    required bool isNotedAyah,
    required bool hasWholeAyahFlag,
    required bool isFlaggedWord,
    required bool isHintRevealed,
    required bool isPeekedFlag,
    required Color green,
  }) {
    final policy = ctrl.hidePolicy;
    final isVerifiedPrefixWord = wIdx < ctrl.passedPrefixDisplayCount;
    final isResumeStartWord =
        ctrl.hasMidAyahResume && wIdx == ctrl.ayahResumeDisplayWord && !isPassedAyah;
    // In `revealSettled` (default): words appear smoothly one by one as settled
    // matched tokens pass through them; unrecited words stay hidden!
    final isSettledRevealed =
        policy == ReciteHidePolicy.revealSettled &&
            ctrl.isListening &&
            wIdx < ctrl.liveSettledRevealCount;
    final isHoldPeeked = ctrl.isWordTemporarilyPeeked(verse.verseNumber, wIdx);
    final isCursorWord =
        (ctrl.isListening && wIdx == ctrl.liveCursorDisplayIdx) || isResumeStartWord;

    // Never reveal unrecited words after a mistake! Show verified prefix (green),
    // spoken words (word-by-word), tapped peeks, hold-peek, hints, and the red flagged word.
    final isRevealed = policy == ReciteHidePolicy.visible ||
        isPassedAyah ||
        isVerifiedPrefixWord ||
        isSettledRevealed ||
        isHintRevealed ||
        isPeekedFlag ||
        isFlaggedWord ||
        isHoldPeeked;

    final hiddenPending = !isRevealed;

    AyahFlagInfo? flagObj;
    if (isFlaggedWord && result != null) {
      for (final f in result.flags) {
        if (f.displayWordIndex == wIdx) {
          flagObj = f;
          break;
        }
      }
    }
    final flagColor = flagObj != null
        ? TajweedColors.forFlag(p, flagObj)
        : TajweedColors.mistakeRed(p);

    Color fg = p.textPrimary;
    Color bg = Colors.transparent;
    Color borderColor = Colors.transparent;
    double borderWidth = 1.0;
    TextDecoration? deco;

    if (isFlaggedWord && isNotedAyah) {
      fg = flagColor;
      bg = flagColor.withValues(alpha: p.isDark ? 0.25 : 0.13);
      borderColor = flagColor.withValues(alpha: 0.90);
      borderWidth = 1.7;
      deco = TextDecoration.underline;
    } else if (isHoldPeeked && !isPassedAyah) {
      fg = p.brandAccent;
      bg = p.brandAccent.withValues(alpha: p.isDark ? 0.20 : 0.12);
      borderColor = p.brandAccent.withValues(alpha: 0.45);
      borderWidth = 1.0;
    } else if (isPassedAyah || isVerifiedPrefixWord) {
      fg = green;
      bg = isVerifiedPrefixWord && !isPassedAyah
          ? green.withValues(alpha: p.isDark ? 0.12 : 0.06)
          : Colors.transparent;
    } else if (isSettledRevealed) {
      fg = p.textPrimary;
      bg = p.brandAccent.withValues(alpha: p.isDark ? 0.14 : 0.09);
      borderColor = p.brandAccent.withValues(alpha: 0.28);
      borderWidth = 0.8;
    } else if (hiddenPending) {
      bg = isCursorWord
          ? p.brandAccent.withValues(alpha: p.isDark ? 0.18 : 0.12)
          : p.textMuted.withValues(alpha: p.isDark ? 0.15 : 0.10);
      borderColor = isCursorWord
          ? p.brandAccent.withValues(alpha: 0.65)
          : p.borderSubtle.withValues(alpha: 0.35);
      borderWidth = isCursorWord ? 1.2 : 0.8;
    }

    final chip = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderColor, width: borderWidth),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              AnimatedOpacity(
                opacity: isRevealed ? (isHoldPeeked ? 0.90 : 1.0) : 0.0,
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                child: Text(
                  word,
                  textDirection: TextDirection.rtl,
                  style: TextStyle(
                    fontFamily: ctrl.effectiveRiwaya.fontFamily,
                    fontSize: 25.0 * ctrl.mushafFontScale,
                    height: 1.72,
                    color: fg,
                    decoration: deco,
                    decorationColor: flagColor,
                  ),
                ),
              ),
              if (hiddenPending && isCursorWord)
                Container(
                  width: 16,
                  height: 3.5,
                  decoration: BoxDecoration(
                    color: p.brandAccent,
                    borderRadius: AtlasRadii.pillBorder,
                  ),
                ),
            ],
          ),
        ),
        if (isFlaggedWord && isNotedAyah && flagObj != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              flagObj.shortTagAr,
              style: TextStyle(
                fontSize: 9.2,
                fontWeight: FontWeight.w800,
                color: flagColor,
                height: 1.15,
              ),
            ),
          ),
      ],
    );

    if (flagObj != null && isNotedAyah) {
      return GestureDetector(
        onTap: () => onInspectFlag(verse, flagObj!),
        child: chip,
      );
    }
    if (hiddenPending) {
      return GestureDetector(
        onTap: () => ctrl.revealWord(verse.verseNumber, wIdx),
        child: chip,
      );
    }
    return chip;
  }
}
