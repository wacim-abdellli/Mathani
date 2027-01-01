import 'package:flutter/material.dart';

import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/fsrs_and_recall.dart';
import '../../core/design_system/atlas_tokens.dart';
import '../../core/design_system/atlas_typography.dart';
import '../../core/theme.dart';
import '../../core/widgets/ayah_rosette.dart';
import 'recite_ayah_stage.dart' show TajweedColors;
import 'recite_controller.dart';
import 'recite_models.dart';

/// Instant-Trust Word Inspector bottom sheet with Rubric Red / Madd Indigo
/// comparison pills, a visual **`٢ | ٤ | ٦` Madd Harakat Gauge**, and verified
/// **Classical Tajweed Book Citations** (`ref/engine.md`).
Future<void> showReciteWordInspector({
  required BuildContext context,
  required ReciteController ctrl,
  required AtlasPalette palette,
  required CanonicalVerse verse,
  AyahFlagInfo? flag,
}) {
  ctrl.cancelAutoRetry();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: palette.bgSurface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AtlasRadii.xl)),
    ),
    builder: (ctx) => ListenableBuilder(
      listenable: Listenable.merge([ctrl, ctrl.vm]),
      builder: (_, _) => _WordInspectorBody(
        ctrl: ctrl,
        p: palette,
        verse: verse,
        flag: flag,
      ),
    ),
  );
}

class _WordInspectorBody extends StatelessWidget {
  const _WordInspectorBody({
    required this.ctrl,
    required this.p,
    required this.verse,
    this.flag,
  });

  final ReciteController ctrl;
  final AtlasPalette p;
  final CanonicalVerse verse;
  final AyahFlagInfo? flag;

  @override
  Widget build(BuildContext context) {
    final res = ctrl.resultFor(verse.verseNumber);
    final words = ctrl.displayWordsFor(verse);
    final displayWord = (flag != null &&
            flag!.displayWordIndex >= 0 &&
            flag!.displayWordIndex < words.length)
        ? words[flag!.displayWordIndex]
        : null;
    final hasWav = ctrl.wavFor(verse.verseNumber) != null;
    final isPlayingOwn =
        ctrl.replayingOwnVoice && !ctrl.isReplayingWordClip && ctrl.replayingVerse == verse.verseNumber;
    final accent = flag != null ? TajweedColors.forFlag(p, flag!) : TajweedColors.mistakeRed(p);
    final green = TajweedColors.verifiedGreen(p);

    return Directionality(
      textDirection: TextDirection.rtl,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: p.borderSubtle,
                  borderRadius: AtlasRadii.pillBorder,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                AyahRosette(
                  label: formatNum(verse.verseNumber),
                  strokeColor: accent,
                  fillColor: p.bgSurface,
                  textColor: accent,
                  size: 28,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        flag != null
                            ? (flag!.isWholeAyah
                                ? flag!.labelAr
                                : '${flag!.labelAr} • كلمة ${formatNum(flag!.displayWordIndex + 1)}')
                            : 'مراجعة الآية ${formatNum(verse.verseNumber)}',
                        style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 15.5),
                      ),
                      Text(
                        flag?.isExperimental == true
                            ? 'تنبيه تجريبي غير مُتحقَّق بعد — قد يخطئ على صوت الهاتف.'
                            : 'قراءة آلية مساعدة وليست حكمًا، تحقّق بسماع صوتك أو القارئ.',
                        style: AtlasTypography.caption(p.textMuted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (displayWord != null && flag?.isWholeAyah != true)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: p.isDark ? 0.12 : 0.06),
                  borderRadius: AtlasRadii.mdBorder,
                  border: Border.all(color: accent.withValues(alpha: 0.42)),
                ),
                child: Column(
                  children: [
                    Text(
                      displayWord,
                      textDirection: TextDirection.rtl,
                      style: TextStyle(
                        fontFamily: ctrl.effectiveRiwaya.fontFamily,
                        fontSize: 28,
                        height: 1.6,
                        color: p.textPrimary,
                      ),
                    ),
                    if (flag?.isMadd == true && flag?.measuredCount != null) ...[
                      const SizedBox(height: 10),
                      Divider(height: 1, color: accent.withValues(alpha: 0.28)),
                      const SizedBox(height: 10),
                      _MaddHarakatGauge(
                        p: p,
                        flag: flag!,
                        accent: accent,
                        green: green,
                      ),
                      if (flag?.expectedCueAr != null || flag?.heardCueAr != null) ...[
                        const SizedBox(height: 8),
                        _HeardVsExpectedBox(
                          p: p,
                          expectedAr: flag!.expectedCueAr ?? displayWord,
                          heardAr: flag!.heardCueAr ?? flag!.explanationAr ?? '—',
                          green: green,
                          accent: accent,
                        ),
                      ] else if (flag?.explanationAr != null &&
                          flag!.explanationAr!.trim().isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          flag!.explanationAr!,
                          textAlign: TextAlign.center,
                          style: AtlasTypography.caption(p.textSecondary),
                        ),
                      ],
                    ] else if (flag != null && !flag!.isWholeAyah) ...[
                      const SizedBox(height: 8),
                      Divider(height: 1, color: accent.withValues(alpha: 0.28)),
                      const SizedBox(height: 8),
                      if (flag!.expectedCueAr != null || flag!.heardCueAr != null)
                        _HeardVsExpectedBox(
                          p: p,
                          expectedAr: flag!.expectedCueAr ?? displayWord,
                          heardAr: flag!.heardCueAr ?? flag!.explanationAr ?? '—',
                          green: green,
                          accent: accent,
                        )
                      else
                        Text(
                          (flag!.explanationAr != null && flag!.explanationAr!.trim().isNotEmpty)
                              ? flag!.explanationAr!
                              : 'ملاحظة في ${flag!.shortTagAr} — استمع لتسجيلك ثم للقارئ لمقارنة النطق.',
                          textAlign: TextAlign.center,
                          style: AtlasTypography.caption(p.textSecondary),
                        ),
                    ] else if (res != null && res.heardArabic.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        'احتمال اختلاف في نطق الكلمة — استمع لتسجيلك للتأكّد.',
                        textAlign: TextAlign.center,
                        style: AtlasTypography.caption(p.textSecondary),
                      ),
                    ],
                    if (flag != null &&
                        !flag!.isWholeAyah &&
                        flag!.wordStartMs != null &&
                        flag!.wordEndMs != null &&
                        hasWav) ...[
                      const SizedBox(height: 10),
                      Builder(builder: (_) {
                        final isThisWordPlaying =
                            ctrl.replayingOwnVoice &&
                                ctrl.isReplayingWordClip &&
                                ctrl.replayingVerse == verse.verseNumber;
                        return OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            foregroundColor: isThisWordPlaying ? accent : p.brandPrimary,
                            side: BorderSide(
                              color: (isThisWordPlaying ? accent : p.brandAccent)
                                  .withValues(alpha: 0.55),
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                            shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
                          ),
                          onPressed: () => ctrl.playOwnWordClip(
                            verse.verseNumber,
                            startMs: flag!.wordStartMs!,
                            endMs: flag!.wordEndMs!,
                          ),
                          icon: Icon(
                            isThisWordPlaying ? Icons.stop_rounded : Icons.graphic_eq_rounded,
                            size: 16,
                          ),
                          label: Text(
                            isThisWordPlaying ? 'إيقاف المقطع' : 'اسمع هذه الكلمة بصوتك',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                          ),
                        );
                      }),
                    ],
                  ],
                ),
              ),
            if (flag?.isWholeAyah == true) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: p.isDark ? 0.12 : 0.06),
                  borderRadius: AtlasRadii.mdBorder,
                  border: Border.all(color: accent.withValues(alpha: 0.42)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (flag?.expectedCueAr != null || flag?.heardCueAr != null) ...[
                      _HeardVsExpectedBox(
                        p: p,
                        expectedAr: flag!.expectedCueAr ?? 'الآية ${formatNum(verse.verseNumber)}',
                        heardAr: flag!.heardCueAr ?? flag!.explanationAr ?? '—',
                        green: green,
                        accent: accent,
                      ),
                      const SizedBox(height: 10),
                      Divider(height: 1, color: accent.withValues(alpha: 0.28)),
                      const SizedBox(height: 10),
                    ] else if (flag?.explanationAr != null && flag!.explanationAr!.trim().isNotEmpty) ...[
                      Text(
                        flag!.explanationAr!,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12.6,
                          height: 1.45,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Divider(height: 1, color: accent.withValues(alpha: 0.28)),
                      const SizedBox(height: 10),
                    ],
                    Text(
                      'الآية المطلوبة:',
                      textAlign: TextAlign.center,
                      style: AtlasTypography.caption(p.textMuted),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      verse.textUthmani,
                      textDirection: TextDirection.rtl,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: ctrl.effectiveRiwaya.fontFamily,
                        fontSize: 22,
                        height: 1.75,
                        color: p.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (flag?.ruleId != null) ...[
              const SizedBox(height: 10),
              _CitationCard(ruleId: flag!.ruleId!, p: p),
            ],
            if (ctrl.isHafs) ...[
              const SizedBox(height: 10),
              _MutashabihatSlipCard(
                ctrl: ctrl,
                verseNumber: verse.verseNumber,
                p: p,
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                if (hasWav)
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(44),
                        shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                      ),
                      onPressed: () => ctrl.playOwnVoice(verse.verseNumber),
                      icon: Icon(
                        isPlayingOwn ? Icons.stop_rounded : Icons.headphones_rounded,
                        size: 18,
                      ),
                      label: Text(
                        isPlayingOwn ? 'إيقاف' : 'استمع لتسجيلك',
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                if (hasWav) const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                      foregroundColor: ctrl.isQariPlayingVerse(verse.verseNumber)
                          ? TajweedColors.mistakeRed(p)
                          : null,
                      side: ctrl.isQariPlayingVerse(verse.verseNumber)
                          ? BorderSide(color: TajweedColors.mistakeRed(p).withValues(alpha: 0.65))
                          : null,
                      shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                    ),
                    onPressed: () => ctrl.playQariForAyah(verse.verseNumber),
                    icon: Icon(
                      ctrl.isQariPlayingVerse(verse.verseNumber)
                          ? Icons.stop_rounded
                          : Icons.volume_up_rounded,
                      size: 18,
                    ),
                    label: Text(
                      ctrl.isQariPlayingVerse(verse.verseNumber)
                          ? 'إيقاف القارئ'
                          : 'استمع للقارئ',
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                      foregroundColor: green,
                      side: BorderSide(color: green.withValues(alpha: 0.55)),
                      shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                    ),
                    onPressed: () {
                      if (flag != null) {
                        ctrl.dismissWordFlag(verse.verseNumber, flag!.displayWordIndex);
                      } else {
                        ctrl.dismissAyahNote(verse.verseNumber);
                      }
                      Navigator.pop(context);
                    },
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: const Text(
                      'تلاوتي صحيحة',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                      backgroundColor: p.brandPrimary,
                      foregroundColor: p.brandPrimaryText,
                      shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                    ),
                    onPressed: () {
                      Navigator.pop(context);
                      ctrl.retrySingleAyah(verse.verseNumber);
                    },
                    icon: const Icon(Icons.mic_rounded, size: 18),
                    label: const Text(
                      'أعد هذه الآية',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Visual 3-segment Madd Harakat Meter (`٢ | ٤ | ٦`).
class _HeardVsExpectedBox extends StatelessWidget {
  const _HeardVsExpectedBox({
    required this.p,
    required this.expectedAr,
    required this.heardAr,
    required this.green,
    required this.accent,
  });

  final AtlasPalette p;
  final String expectedAr;
  final String heardAr;
  final Color green;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: p.bgSurface.withValues(alpha: p.isDark ? 0.55 : 0.90),
        borderRadius: AtlasRadii.smBorder,
        border: Border.all(color: accent.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                'المطلوب:',
                style: TextStyle(fontSize: 11.4, fontWeight: FontWeight.w800, color: green),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  expectedAr,
                  style: TextStyle(
                    fontSize: 12.0,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'ما التقطه الميكروفون:',
                style: TextStyle(fontSize: 11.4, fontWeight: FontWeight.w800, color: accent),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  heardAr,
                  style: TextStyle(
                    fontSize: 12.0,
                    fontWeight: FontWeight.w700,
                    color: p.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MaddHarakatGauge extends StatelessWidget {
  const _MaddHarakatGauge({
    required this.p,
    required this.flag,
    required this.accent,
    required this.green,
  });

  final AtlasPalette p;
  final AyahFlagInfo flag;
  final Color accent;
  final Color green;

  @override
  Widget build(BuildContext context) {
    final measured = flag.measuredCount;
    final allowed = flag.allowedCounts;
    const steps = [2, 4, 6];
    final ratioText = flag.maddRatio != null ? ' (نسبة ${flag.maddRatio!.toStringAsFixed(1)}×)' : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${flag.maddClassLabelAr ?? 'مدّ'} — قِيسَ بـ${measured != null ? formatNum(measured) : '؟'} حركات$ratioText',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: accent),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            for (final step in steps) ...[
              Expanded(
                child: Builder(builder: (_) {
                  final isAllowed = allowed.contains(step);
                  final isMeasured = measured == step;
                  final segColor = isMeasured ? accent : (isAllowed ? green : p.textMuted);
                  return Container(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    decoration: BoxDecoration(
                      color: segColor.withValues(
                        alpha: isMeasured ? (p.isDark ? 0.30 : 0.20) : (isAllowed ? 0.12 : 0.05),
                      ),
                      borderRadius: AtlasRadii.smBorder,
                      border: Border.all(
                        color: segColor.withValues(alpha: isMeasured ? 0.95 : (isAllowed ? 0.55 : 0.22)),
                        width: isMeasured ? 1.8 : 1.0,
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${formatNum(step)} حركات',
                          style: TextStyle(
                            fontSize: 11.2,
                            fontWeight: FontWeight.w800,
                            color: isMeasured || isAllowed ? segColor : p.textMuted,
                          ),
                        ),
                        Text(
                          isMeasured ? 'المسموع' : (isAllowed ? 'المطلوب' : '—'),
                          style: TextStyle(
                            fontSize: 9.2,
                            fontWeight: FontWeight.w700,
                            color: isMeasured ? accent : (isAllowed ? green : p.textMuted),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ),
              if (step != 6) const SizedBox(width: 6),
            ],
          ],
        ),
      ],
    );
  }
}

/// Shows where the classical Tajweed books state the rule (`ref/engine.md`).
class _CitationCard extends StatelessWidget {
  const _CitationCard({required this.ruleId, required this.p});

  final String ruleId;
  final AtlasPalette p;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<TajweedBookCitation?>(
      future: TajweedCitationCatalog.lookup(ruleId),
      builder: (context, snap) {
        final cit = snap.data;
        if (cit == null) return const SizedBox.shrink();
        final locParts = <String>[
          if ((cit.workAr ?? cit.work)?.isNotEmpty == true) (cit.workAr ?? cit.work)!,
          if (cit.edition?.isNotEmpty == true) cit.edition!,
          if (cit.volume?.isNotEmpty == true) 'ج ${cit.volume}',
          if (cit.page?.isNotEmpty == true) 'ص ${cit.page}',
          if (cit.bayt?.isNotEmpty == true) 'بيت ${cit.bayt}',
        ];
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: p.bgElevated.withValues(alpha: p.isDark ? 0.50 : 0.72),
            borderRadius: AtlasRadii.mdBorder,
            border: Border.all(color: p.brandAccent.withValues(alpha: 0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.menu_book_rounded, size: 14.5, color: p.brandAccent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'أين ذكرت كتب التجويد هذه القاعدة',
                      style: TextStyle(fontSize: 10.8, fontWeight: FontWeight.w800, color: p.brandAccent),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                cit.nameAr.isNotEmpty ? cit.nameAr : cit.nameEn,
                style: TextStyle(fontSize: 12.2, fontWeight: FontWeight.w700, color: p.textPrimary),
              ),
              if (cit.hasVerifiedPage && locParts.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  locParts.join(' • '),
                  style: TextStyle(fontSize: 10.8, color: p.textSecondary, height: 1.4),
                ),
                if (cit.statusLabelAr != null)
                  Text(
                    cit.statusLabelAr!,
                    style: TextStyle(fontSize: 9.8, color: p.textMuted, fontStyle: FontStyle.italic),
                  ),
              ],
              if (cit.excerpt?.isNotEmpty == true) ...[
                const SizedBox(height: 5),
                Text(
                  '«${cit.excerpt!}»',
                  textDirection: TextDirection.rtl,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.2, color: p.textPrimary, height: 1.45),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Offline Hafs Mutashabihat alert shown when the current verse shares similar
/// wording with other Quranic verses (helps permanently fix verse-slip errors).
class _MutashabihatSlipCard extends StatelessWidget {
  const _MutashabihatSlipCard({
    required this.ctrl,
    required this.verseNumber,
    required this.p,
  });

  final ReciteController ctrl;
  final int verseNumber;
  final AtlasPalette p;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<({int surah, int ayah, String surahNameAr, String textUthmani})>>(
      future: ctrl.mutashabihatForVerse(verseNumber),
      builder: (context, snap) {
        final items = snap.data;
        if (items == null || items.isEmpty) return const SizedBox.shrink();
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: p.brandAccent.withValues(alpha: p.isDark ? 0.12 : 0.07),
            borderRadius: AtlasRadii.mdBorder,
            border: Border.all(color: p.brandAccent.withValues(alpha: 0.42)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.compare_arrows_rounded, size: 15.5, color: p.brandAccent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'تنبيه متشابهات — آيات مشابهة قد تلتبس بك',
                      style: TextStyle(fontSize: 11.2, fontWeight: FontWeight.w800, color: p.brandAccent),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              for (final item in items) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '${item.surahNameAr} • الآية ${formatNum(item.ayah)}',
                        style: TextStyle(fontSize: 10.6, fontWeight: FontWeight.w800, color: p.textSecondary),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        item.textUthmani,
                        textDirection: TextDirection.rtl,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: QuranRiwaya.hafs.fontFamily,
                          fontSize: 16.5,
                          height: 1.55,
                          color: p.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
