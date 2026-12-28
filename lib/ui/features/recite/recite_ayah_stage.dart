import 'package:flutter/material.dart';

import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/fsrs_and_recall.dart';
import '../../../domain/use_cases/tajweed_phoneme_formatter.dart';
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

/// Focused ayah stage for Tasmee'a with unmistakable **Rubric Red** error
/// highlighting, **Madd Indigo** length notes, inline expected-vs-heard
/// comparisons, hands-free auto-retry countdown, and optional educational
/// Tajweed rule guide (sourced strictly from on-device `model.reference`).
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

    Widget compactPill(int idx, {required bool isPrev}) {
      final v = verses[idx];
      final res = ctrl.resultFor(v.verseNumber);
      final isPassed =
          res?.state == AyahState.passed || res?.state == AyahState.selfChecked || res?.dismissed == true;
      final isNoted = res?.isActiveNote == true;
      final isChecking = res?.state == AyahState.checking;
      final blocked = ctrl.isHoldingActiveAyah && !isPrev;
      final words = ctrl.displayWordsFor(v);
      final canTap = isNoted ? true : (!blocked && !ctrl.isListening && !ctrl.isEvaluating);
      final firstFlag = isNoted && res!.flags.isNotEmpty ? res.flags.first : null;
      final pillAccent = firstFlag != null ? TajweedColors.forFlag(p, firstFlag) : red;
      final prevDetail = firstFlag != null &&
              firstFlag.expectedArabic != null &&
              firstFlag.heardArabic != null
          ? '${firstFlag.expectedArabic} ← ${firstFlag.heardArabic}'
          : (isNoted && res!.heardArabic.isNotEmpty ? 'سمعتُ: ${res.heardArabic}' : null);

      return Opacity(
        opacity: isPrev ? 0.96 : (blocked ? 0.38 : 0.68),
        child: InkWell(
          borderRadius: AtlasRadii.mdBorder,
          onTap: canTap
              ? () {
                  if (isNoted) {
                    onInspectAyah(v);
                  } else {
                    ctrl.selectAyahIndex(idx);
                  }
                }
              : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: isNoted
                  ? pillAccent.withValues(alpha: p.isDark ? 0.14 : 0.09)
                  : isPassed
                      ? green.withValues(alpha: p.isDark ? 0.11 : 0.08)
                      : p.bgElevated.withValues(alpha: p.isDark ? 0.34 : 0.52),
              borderRadius: AtlasRadii.mdBorder,
              border: Border.all(
                color: isNoted
                    ? pillAccent.withValues(alpha: 0.60)
                    : isPassed
                        ? green.withValues(alpha: 0.38)
                        : p.borderSubtle,
              ),
            ),
            child: Row(
              children: [
                AyahRosette(
                  label: formatNum(v.verseNumber),
                  strokeColor: isNoted ? pillAccent : (isPassed ? green : p.textMuted),
                  fillColor: p.bgSurface,
                  textColor: isNoted ? pillAccent : (isPassed ? green : p.textMuted),
                  size: 21,
                ),
                const SizedBox(width: 8),
                if (isChecking) ...[
                  SizedBox(
                    width: 11,
                    height: 11,
                    child: CircularProgressIndicator(strokeWidth: 1.7, color: p.brandAccent),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'جارٍ الفحص...',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: p.brandAccent),
                  ),
                ] else if (isNoted) ...[
                  Icon(Icons.error_outline_rounded, size: 15, color: pillAccent),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${formatNum(res!.flags.length)} ملاحظة • اضغط للمراجعة',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10.8, fontWeight: FontWeight.w700, color: pillAccent),
                        ),
                        if (prevDetail != null)
                          Text(
                            prevDetail,
                            textDirection: TextDirection.rtl,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 10.2, color: p.textSecondary),
                          ),
                      ],
                    ),
                  ),
                ] else if (isPassed) ...[
                  Icon(Icons.check_circle_rounded, size: 13.5, color: green),
                  const SizedBox(width: 5),
                  Text(
                    res?.dismissed == true
                        ? 'مُعتمدة (تجاوز)'
                        : (res?.waslBoundary == true ? 'مقبولة (وصل)' : 'مقبولة'),
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: green),
                  ),
                ] else ...[
                  Text(
                    isPrev ? 'الآية السابقة' : 'الآية التالية',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: p.textMuted),
                  ),
                ],
                const Spacer(),
                if (!isNoted)
                  Text(
                    '${formatNum(words.length)} كلمات',
                    style: TextStyle(fontSize: 10.5, color: p.textMuted),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (prevIdx != null) ...[
            compactPill(prevIdx, isPrev: true),
            const SizedBox(height: 8),
          ],
          Expanded(
            child: SingleChildScrollView(
              controller: scrollController,
              padding: EdgeInsets.zero,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 120),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: KeyedSubtree(
                  key: ValueKey('recite-focus-${activeVerse.verseNumber}'),
                  child: _buildActiveCard(activeVerse, green, red),
                ),
              ),
            ),
          ),
          if (nextIdx != null) ...[
            const SizedBox(height: 6),
            compactPill(nextIdx, isPrev: false),
          ],
        ],
      ),
    );
  }

  Widget _buildActiveCard(CanonicalVerse verse, Color green, Color red) {
    final res = ctrl.resultFor(verse.verseNumber);
    final isChecking = res?.state == AyahState.checking;
    final isNoted = res?.isActiveNote == true;
    final isPassed =
        res?.state == AyahState.passed || res?.state == AyahState.selfChecked || res?.dismissed == true;
    final words = ctrl.displayWordsFor(verse);
    final flaggedIndices = res?.flaggedDisplayWordIndices ?? const <int>{};
    final peekedFlags = ctrl.peekedFlagWordsFor(verse.verseNumber);
    final hintWords = ctrl.hintWordCountFor(verse.verseNumber);
    final showCue = ctrl.isCueShownFor(verse.verseNumber);
    final cueText = showCue ? ctrl.activeThematicCue() : null;
    final isLongAyah = words.length >= 16;
    final amber = TajweedColors.experimentalAmber(p);
    final indigo = TajweedColors.maddIndigo(p);

    // Choose card accent based on highest-severity active flag
    final hasNonMaddError = isNoted && res!.flags.any((f) => !f.isMadd && !f.isExperimental);
    final hasMaddOnly = isNoted && !hasNonMaddError && res!.flags.any((f) => f.isMadd);
    final cardAccent = isNoted
        ? (hasNonMaddError ? red : (hasMaddOnly ? indigo : amber))
        : (res?.state == AyahState.heardOnly && ctrl.canJudge)
            ? amber
            : (isPassed ? green : p.brandAccent);

    final guideItems =
        ctrl.showTajweedGuide && !ctrl.isSelfReciteMode ? ctrl.tajweedGuideFor(verse.verseNumber) : const <TajweedRuleGuideItem>[];

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: isNoted
            ? cardAccent.withValues(alpha: p.isDark ? 0.11 : 0.065)
            : isPassed
                ? green.withValues(alpha: p.isDark ? 0.10 : 0.07)
                : p.brandAccent.withValues(alpha: p.isDark ? 0.08 : 0.055),
        borderRadius: AtlasRadii.lgBorder,
        border: Border.all(
          color: isNoted
              ? cardAccent.withValues(alpha: 0.78)
              : isPassed
                  ? green.withValues(alpha: 0.48)
                  : p.brandAccent.withValues(alpha: 0.46),
          width: isNoted ? 1.8 : 1.25,
        ),
        boxShadow: isNoted
            ? [
                BoxShadow(
                  color: cardAccent.withValues(alpha: p.isDark ? 0.22 : 0.14),
                  blurRadius: 12,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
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
              Expanded(
                child: Text(
                  isChecking
                      ? 'جارٍ الفحص السريع...'
                      : isNoted
                          ? (ctrl.pausedOnNote
                              ? 'خطأ في التلاوة — صحّح الكلمة المعلّمة للمتابعة'
                              : 'ملاحظة — اضغط على الكلمة للاستماع والمراجعة')
                          : (res?.state == AyahState.heardOnly && ctrl.canJudge)
                              ? 'لم يكتمل الفحص — أعد الآية'
                              : isPassed
                                  ? (res?.waslBoundary == true ? 'أحسنت • مقبولة (وصل)' : 'أحسنت • مقبولة')
                                  : ctrl.isSelfReciteMode
                                      ? 'اتلُ الآية غيبًا ثم قيّم نفسك بهدوء'
                                      : ctrl.isListening
                                          ? (ctrl.isOpening
                                              ? 'الاستعاذة / البسملة...'
                                              : 'أتابعك مباشرة...')
                                          : 'الآية الحالية — اضغط «ابدأ التسميع»',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: cardAccent,
                  ),
                ),
              ),
              IconButton(
                tooltip: ctrl.isQariPlayingVerse(verse.verseNumber)
                    ? 'إيقاف صوت القارئ'
                    : 'استمع للآية بصوت القارئ',
                visualDensity: VisualDensity.compact,
                onPressed: () => ctrl.playQariForAyah(verse.verseNumber),
                icon: Icon(
                  ctrl.isQariPlayingVerse(verse.verseNumber)
                      ? Icons.stop_circle_rounded
                      : Icons.volume_up_rounded,
                  size: 21,
                  color: ctrl.isQariPlayingVerse(verse.verseNumber)
                      ? TajweedColors.mistakeRed(p)
                      : cardAccent,
                ),
              ),
              if (ctrl.wavFor(verse.verseNumber) != null)
                IconButton(
                  tooltip: 'استمع لتسجيلك',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => ctrl.playOwnVoice(verse.verseNumber),
                  icon: Icon(
                    ctrl.replayingOwnVoice && ctrl.replayingVerse == verse.verseNumber
                        ? Icons.stop_circle_rounded
                        : Icons.play_circle_outline_rounded,
                    size: 21,
                    color: cardAccent,
                  ),
                ),
            ],
          ),
          // Auto-retry countdown banner (cancels immediately on any interaction!)
          if (ctrl.autoRetryActive && ctrl.pausedOnNote && isNoted) ...[
            const SizedBox(height: 8),
            InkWell(
              borderRadius: AtlasRadii.pillBorder,
              onTap: ctrl.cancelAutoRetry,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: red.withValues(alpha: p.isDark ? 0.22 : 0.12),
                  borderRadius: AtlasRadii.pillBorder,
                  border: Border.all(color: red.withValues(alpha: 0.55)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 1.8, color: red),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        'سيُعاد الاستماع تلقائيًا لتصحيح الآية... اضغط هنا للإيقاف',
                        style: TextStyle(fontSize: 10.8, fontWeight: FontWeight.w700, color: red),
                      ),
                    ),
                    Icon(Icons.pause_rounded, size: 15, color: red),
                  ],
                ),
              ),
            ),
          ],
          if (cueText != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: p.bgSurface.withValues(alpha: p.isDark ? 0.55 : 0.80),
                borderRadius: AtlasRadii.smBorder,
                border: Border.all(color: p.brandAccent.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.park_outlined, size: 15, color: p.brandAccent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      cueText,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: p.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            textDirection: TextDirection.rtl,
            spacing: 5,
            runSpacing: 9,
            children: [
              for (var wIdx = 0; wIdx < words.length; wIdx++) ...[
                _buildWordChip(
                  verse: verse,
                  word: words[wIdx],
                  wIdx: wIdx,
                  result: res,
                  isPassedAyah: isPassed,
                  isNotedAyah: isNoted,
                  isFlaggedWord: flaggedIndices.contains(wIdx),
                  isHintRevealed: wIdx < hintWords,
                  isPeekedFlag: peekedFlags.contains(wIdx),
                  green: green,
                ),
                if (isLongAyah &&
                    wIdx < words.length - 1 &&
                    TajweedPhonemeFormatter.endsWithPauseMark(words[wIdx]))
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 14),
                    child: Container(
                      width: 4,
                      height: 4,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: p.brandAccent.withValues(alpha: 0.55),
                      ),
                    ),
                  ),
              ],
            ],
          ),
          // Inline Mistake Comparison Strip (Rubric Red / Madd Indigo — zero extra taps!)
          if (isNoted && res!.flags.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final f in res.flags.take(6))
                  Builder(builder: (_) {
                    final fColor = TajweedColors.forFlag(p, f);
                    final wordRevealed = ctrl.hidePolicy == ReciteHidePolicy.visible ||
                        peekedFlags.contains(f.displayWordIndex);
                    final chipLabel = f.isMadd && f.measuredCount != null
                        ? '${f.maddClassLabelAr ?? f.labelAr} • ${formatNum(f.measuredCount!)} حركات'
                        : (wordRevealed && f.expectedArabic != null && f.heardArabic != null
                            ? '${f.labelAr} • ${f.expectedArabic} ← ${f.heardArabic}'
                            : '${f.labelAr} • كلمة ${formatNum(f.displayWordIndex + 1)} • اضغط للكشف');
                    return InkWell(
                      borderRadius: AtlasRadii.pillBorder,
                      onTap: () {
                        ctrl.cancelAutoRetry();
                        onInspectFlag(verse, f);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                        decoration: BoxDecoration(
                          color: fColor.withValues(alpha: p.isDark ? 0.22 : 0.12),
                          borderRadius: AtlasRadii.pillBorder,
                          border: Border.all(color: fColor.withValues(alpha: 0.72)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              chipLabel,
                              style: TextStyle(
                                fontSize: 10.8,
                                fontWeight: FontWeight.w800,
                                color: fColor,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(Icons.touch_app_rounded, size: 12, color: fColor),
                          ],
                        ),
                      ),
                    );
                  }),
              ],
            ),
            if (res.heardArabic.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: red.withValues(alpha: p.isDark ? 0.10 : 0.05),
                  borderRadius: AtlasRadii.smBorder,
                  border: Border.all(color: red.withValues(alpha: 0.28)),
                ),
                child: Text(
                  'ما سمعتُه منك: ${res.heardArabic}',
                  textDirection: TextDirection.rtl,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.0, height: 1.48, color: p.textPrimary),
                ),
              ),
            ],
          ],
          // Educational Tajweed Rule Guide (from on-device `model.reference.words()`, zero judging!)
          if (guideItems.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: p.bgSurface.withValues(alpha: p.isDark ? 0.55 : 0.80),
                borderRadius: AtlasRadii.smBorder,
                border: Border.all(color: p.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'دليل أحكام الآية (للمراجعة والتعلّم):',
                    style: TextStyle(fontSize: 10.0, fontWeight: FontWeight.w700, color: p.textMuted),
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: [
                      for (final g in guideItems)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                          decoration: BoxDecoration(
                            color: (g.kind == 'madd'
                                    ? indigo
                                    : (g.kind == 'qalqalah' ? amber : p.brandAccent))
                                .withValues(alpha: p.isDark ? 0.16 : 0.10),
                            borderRadius: AtlasRadii.pillBorder,
                            border: Border.all(
                              color: (g.kind == 'madd'
                                      ? indigo
                                      : (g.kind == 'qalqalah' ? amber : p.brandAccent))
                                  .withValues(alpha: 0.38),
                            ),
                          ),
                          child: Text(
                            '${g.labelAr} (${formatNum(g.count)})',
                            style: TextStyle(
                              fontSize: 10.0,
                              fontWeight: FontWeight.w700,
                              color: g.kind == 'madd'
                                  ? indigo
                                  : (g.kind == 'qalqalah' ? amber : p.textSecondary),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          // Pause-on-Note blocking action bar
          if (ctrl.pausedOnNote && isNoted) ...[
            const SizedBox(height: 12),
            Divider(height: 1, color: cardAccent.withValues(alpha: 0.32)),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: p.brandPrimary,
                    foregroundColor: p.brandPrimaryText,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => ctrl.retrySingleAyah(verse.verseNumber),
                  icon: const Icon(Icons.mic_rounded, size: 16),
                  label: const Text('أعد الآية للمتابعة', style: TextStyle(fontSize: 12)),
                ),
                if (ctrl.wavFor(verse.verseNumber) != null)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () => ctrl.playOwnVoice(verse.verseNumber),
                  icon: Icon(
                    ctrl.replayingOwnVoice && ctrl.replayingVerse == verse.verseNumber
                        ? Icons.stop_rounded
                        : Icons.headphones_rounded,
                    size: 16,
                  ),
                  label: Text(
                    ctrl.replayingOwnVoice && ctrl.replayingVerse == verse.verseNumber
                        ? 'إيقاف'
                        : (ctrl.wavDurationSeconds(verse.verseNumber) != null
                            ? 'استمع لتسجيلك (${formatNum(ctrl.wavDurationSeconds(verse.verseNumber)!)} ث)'
                            : 'استمع لتسجيلك'),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () => ctrl.playQariForAyah(verse.verseNumber),
                  icon: const Icon(Icons.volume_up_rounded, size: 16),
                  label: const Text('استمع للقارئ', style: TextStyle(fontSize: 12)),
                ),
                if (ctrl.hidePolicy != ReciteHidePolicy.visible &&
                    flaggedIndices.any((idx) => !peekedFlags.contains(idx)))
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: ctrl.triggerTieredHint,
                    icon: const Icon(Icons.visibility_rounded, size: 16),
                    label: const Text('كشف الكلمة', style: TextStyle(fontSize: 12)),
                  ),
                TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  onPressed: () => ctrl.dismissAyahNote(verse.verseNumber),
                  icon: const Icon(Icons.check_rounded, size: 15),
                  label: const Text('تلاوتي صحيحة', style: TextStyle(fontSize: 11.5)),
                ),
              ],
            ),
          ],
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
    required bool isFlaggedWord,
    required bool isHintRevealed,
    required bool isPeekedFlag,
    required Color green,
  }) {
    final policy = ctrl.hidePolicy;
    final isSettledRevealed =
        policy == ReciteHidePolicy.revealSettled &&
            ctrl.isListening &&
            wIdx < ctrl.liveSettledRevealCount;
    final isCursorWord =
        ctrl.isListening && wIdx == ctrl.liveCursorDisplayIdx;

    final isRevealed = policy == ReciteHidePolicy.visible ||
        isPassedAyah ||
        isSettledRevealed ||
        isHintRevealed ||
        isPeekedFlag ||
        (isNotedAyah && !isFlaggedWord);

    final hiddenPending = !isRevealed && !isFlaggedWord;
    final hiddenFlag = !isRevealed && isFlaggedWord;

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
      bg = flagColor.withValues(alpha: p.isDark ? 0.24 : 0.13);
      borderColor = flagColor.withValues(alpha: 0.88);
      borderWidth = 1.7;
      deco = isRevealed ? TextDecoration.underline : null;
    } else if (isPassedAyah || (isNotedAyah && !isFlaggedWord)) {
      fg = green;
      bg = green.withValues(alpha: p.isDark ? 0.11 : 0.07);
      borderColor = green.withValues(alpha: 0.24);
    } else if (isSettledRevealed) {
      fg = p.isDark ? p.brandAccent : const Color(0xFF5D3A07);
      bg = p.brandAccent.withValues(alpha: p.isDark ? 0.18 : 0.13);
      borderColor = p.brandAccent.withValues(alpha: 0.42);
    } else if (isCursorWord) {
      bg = p.brandAccent.withValues(alpha: p.isDark ? 0.15 : 0.11);
      borderColor = p.brandAccent.withValues(alpha: 0.78);
      borderWidth = 1.25;
    } else if (hiddenPending) {
      bg = p.textMuted.withValues(alpha: p.isDark ? 0.16 : 0.11);
      borderColor = p.borderSubtle.withValues(alpha: 0.55);
    }

    final chip = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: borderColor, width: borderWidth),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              AnimatedOpacity(
                opacity: isRevealed ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                child: Text(
                  word,
                  textDirection: TextDirection.rtl,
                  style: TextStyle(
                    fontFamily: ctrl.effectiveRiwaya.fontFamily,
                    fontSize: 22.5,
                    height: 1.58,
                    color: fg,
                    decoration: deco,
                    decorationColor: flagColor,
                  ),
                ),
              ),
              if (hiddenFlag) Icon(Icons.error_outline_rounded, size: 17, color: flagColor),
              if (hiddenPending && isCursorWord)
                Container(
                  width: 14,
                  height: 4,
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
                fontSize: 8.8,
                fontWeight: FontWeight.w800,
                color: flagColor,
                height: 1.1,
              ),
            ),
          ),
      ],
    );

    if (flagObj != null && isNotedAyah) {
      return GestureDetector(
        onTap: () {
          ctrl.cancelAutoRetry();
          onInspectFlag(verse, flagObj!);
        },
        child: chip,
      );
    }
    // Tarteel-style direct tap-to-peek on ANY hidden word without stopping the mic!
    if (hiddenPending) {
      return GestureDetector(
        onTap: () => ctrl.revealWord(verse.verseNumber, wIdx),
        child: chip,
      );
    }
    return chip;
  }
}
