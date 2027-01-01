import 'package:flutter/material.dart';

import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/fsrs_and_recall.dart';
import '../../core/design_system/atlas_tokens.dart';
import '../../core/design_system/atlas_typography.dart';
import '../../core/theme.dart';
import '../../core/widgets/ayah_rosette.dart';
import 'recite_ayah_stage.dart' show TajweedColors;
import 'recite_controller.dart';

/// Serene completion view with a quick-review tray of noted ayahs and 1-tap
/// **"إعادة الآيات المعلّمة فقط"**.
class ReciteSummaryView extends StatelessWidget {
  const ReciteSummaryView({
    super.key,
    required this.ctrl,
    required this.palette,
    required this.onClose,
    required this.onInspectAyah,
  });

  final ReciteController ctrl;
  final AtlasPalette palette;
  final VoidCallback onClose;
  final void Function(CanonicalVerse verse) onInspectAyah;

  AtlasPalette get p => palette;

  @override
  Widget build(BuildContext context) {
    final list = ctrl.activeVerses;
    final total = list.length;
    final notedNums = ctrl.activeNotedVerseNumbers;
    final cleanCount = (total - notedNums.length).clamp(0, total);
    final pct = total == 0 ? 100 : ((cleanCount * 100) / total).round();
    final nextDays = ctrl.savedNextReviewDays;
    final nextText = nextDays == null
        ? null
        : (nextDays <= 1 ? 'غدًا' : 'بعد ${formatNum(nextDays)} أيام');
    final red = TajweedColors.mistakeRed(p);
    final indigo = TajweedColors.maddIndigo(p);
    final amber = TajweedColors.experimentalAmber(p);
    final scorecard = ctrl.sessionScorecard;

    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
      children: [
        Center(
          child: Container(
            width: 82,
            height: 82,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: p.brandAccent.withValues(alpha: p.isDark ? 0.18 : 0.14),
              border: Border.all(color: p.brandAccent, width: 2.2),
            ),
            alignment: Alignment.center,
            child: Text(
              '${formatNum(pct)}%',
              style: TextStyle(fontSize: 23, fontWeight: FontWeight.w900, color: p.brandAccent),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          ctrl.isSelfReciteMode
              ? 'أتممت التسميع الذاتي'
              : (ctrl.canJudge ? 'أتممت جلسة التسميع' : 'انتهت جلسة التلاوة'),
          textAlign: TextAlign.center,
          style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 17.5),
        ),
        const SizedBox(height: 4),
        Text(
          '${formatNum(cleanCount)} من ${formatNum(total)} آية متقنة'
          '${notedNums.isNotEmpty ? ' • ${formatNum(notedNums.length)} للمراجعة السريعة' : ''}',
          textAlign: TextAlign.center,
          style: AtlasTypography.body(p.textSecondary, size: 13),
        ),
        if (ctrl.sessionElapsed > Duration.zero) ...[
          const SizedBox(height: 6),
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: p.bgElevated,
                borderRadius: AtlasRadii.pillBorder,
                border: Border.all(color: p.borderSubtle),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.timer_outlined, size: 13, color: p.textMuted),
                  const SizedBox(width: 4),
                  Text(
                    'المدة: ${_formatElapsed(ctrl.sessionElapsed)}',
                    style: AtlasTypography.caption(p.textSecondary).copyWith(
                      fontSize: 11.2,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (nextText != null) ...[
          const SizedBox(height: 10),
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: p.brandAccent.withValues(alpha: p.isDark ? 0.14 : 0.10),
                borderRadius: AtlasRadii.pillBorder,
                border: Border.all(color: p.brandAccent.withValues(alpha: 0.35)),
              ),
              child: Text(
                'تم الحفظ في المراجعة • الموعد القادم: $nextText',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: p.isDark ? p.brandAccent : const Color(0xFF6B460B),
                ),
              ),
            ),
          ),
        ],
        // Tajweed Category Scorecard (`الحروف / الحركات / المدود / القلقلة`)
        if (!ctrl.isSelfReciteMode && ctrl.canJudge) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              _scorePill('الحروف', scorecard.letters, red),
              const SizedBox(width: 6),
              _scorePill('الحركات', scorecard.vowels, red),
              const SizedBox(width: 6),
              _scorePill('المدود', scorecard.madd, indigo),
              if (ctrl.optInQalqalah || scorecard.qalqalah > 0) ...[
                const SizedBox(width: 6),
                _scorePill('القلقلة', scorecard.qalqalah, amber),
              ],
            ],
          ),
          if (scorecard.topFocusLabelAr != null) ...[
            const SizedBox(height: 8),
            Text(
              'أكثر ملاحظات الجلسة في: ${scorecard.topFocusLabelAr!} — يمكنك التركيز عليها في الإعادة.',
              textAlign: TextAlign.center,
              style: AtlasTypography.caption(p.textSecondary),
            ),
          ],
        ],
        if (notedNums.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(
            'آيات للمراجعة السريعة',
            style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 14),
          ),
          const SizedBox(height: 8),
          for (final num in notedNums)
            Builder(builder: (_) {
              final v = list.firstWhere((e) => e.verseNumber == num);
              final res = ctrl.resultFor(num);
              final hasWav = ctrl.wavFor(num) != null;
              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                decoration: BoxDecoration(
                  color: red.withValues(alpha: p.isDark ? 0.12 : 0.07),
                  borderRadius: AtlasRadii.mdBorder,
                  border: Border.all(color: red.withValues(alpha: 0.45)),
                ),
                child: ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                  leading: AyahRosette(
                    label: formatNum(num),
                    strokeColor: red,
                    fillColor: p.bgSurface,
                    textColor: red,
                    size: 24,
                  ),
                  title: Text(
                    res != null && res.flags.isNotEmpty
                        ? res.flags.map((f) => f.labelAr).toSet().join(' • ')
                        : 'تحتاج مراجعة',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: red),
                  ),
                  subtitle: Text(
                    'اضغط للمراجعة أو الاستماع',
                    style: AtlasTypography.caption(p.textMuted),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (hasWav)
                        IconButton(
                          tooltip: 'استمع لتسجيلك',
                          onPressed: () => ctrl.playOwnVoice(num),
                          icon: Icon(
                            ctrl.replayingOwnVoice && ctrl.replayingVerse == num
                                ? Icons.stop_rounded
                                : Icons.headphones_rounded,
                            size: 19,
                            color: amber,
                          ),
                        ),
                      IconButton(
                        tooltip: 'تلاوتي صحيحة',
                        onPressed: () => ctrl.dismissAyahNote(num),
                        icon: Icon(Icons.check_rounded, size: 19, color: p.success),
                      ),
                    ],
                  ),
                  onTap: () => onInspectAyah(v),
                ),
              );
            }),
        ],
        const SizedBox(height: 16),
        if (notedNums.isNotEmpty && !ctrl.isSelfReciteMode) ...[
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: p.brandAccent,
              foregroundColor: const Color(0xFF2B1B05),
              minimumSize: const Size.fromHeight(46),
              shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
            ),
            onPressed: ctrl.retryNotedAyatOnly,
            icon: const Icon(Icons.replay_rounded, size: 19),
            label: Text(
              'إعادة الآيات المعلّمة فقط (${formatNum(notedNums.length)})',
              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
            ),
          ),
          const SizedBox(height: 8),
        ],
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(44),
                  shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
                ),
                onPressed: ctrl.resetSession,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('إعادة الكل'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: p.brandPrimary,
                  foregroundColor: p.brandPrimaryText,
                  minimumSize: const Size.fromHeight(44),
                  shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
                ),
                onPressed: onClose,
                child: const Text('إنهاء', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'التنبيهات الآلية مساعدة للمراجعة وقد تخطئ، ولا تُغني عن معلّم مُجاز.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 10.2, color: p.textMuted),
        ),
      ],
    );
  }

  String _formatElapsed(Duration d) {
    final totalSec = d.inSeconds;
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    String two(int n) => formatNum(n).padLeft(2, formatNum(0));
    return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  Widget _scorePill(String label, int count, Color color) {
    final active = count > 0;
    final green = TajweedColors.verifiedGreen(p);
    final effective = active ? color : green;
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        decoration: BoxDecoration(
          color: effective.withValues(alpha: p.isDark ? 0.14 : 0.08),
          borderRadius: AtlasRadii.mdBorder,
          border: Border.all(color: effective.withValues(alpha: active ? 0.65 : 0.35)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              active ? formatNum(count) : '✓',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: effective),
            ),
            const SizedBox(height: 1),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.2, fontWeight: FontWeight.w700, color: p.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
