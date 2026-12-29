import 'package:flutter/material.dart';

import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/fsrs_and_recall.dart';
import '../../core/design_system/atlas_components.dart';
import '../../core/design_system/atlas_tokens.dart';
import '../../core/design_system/atlas_typography.dart';
import '../../core/theme.dart';
import '../../core/widgets/ayah_atlas_emblem.dart';
import '../../core/widgets/ayah_visual_cue.dart';
import '../../core/widgets/immersive_quran_player.dart';
import '../../core/widgets/offline_downloads_sheet.dart';
import '../app_shell/view_models/app_view_model.dart';
import '../quizzes/quiz_center_screen.dart';
import '../quizzes/thematic_atlas_screen.dart';
import '../recite/recite_sheet.dart';

/// Clean, breathing Home Screen split into 4 distinct visual sections:
/// 1. Minimal Masthead (Brand + Riwaya + Theme)
/// 2. Focused Resume Hero Card (Surah + Progress Ring + Continue / Recite / Listen)
/// 3. Core Tools 2×2 Hub (Tasmee'a, Today's Review, Audio Player, Quizzes)
/// 4. Journey & Continuation (Compact 3-stat strip + one horizontal Surahs shelf + Mushaf entry)
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.vm, required this.p});
  final AppViewModel vm;
  final AtlasPalette p;

  void _openRiwayaSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AtlasRadii.lg)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('اختر الرواية', style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 17)),
              const SizedBox(height: 10),
              for (final r in QuranRiwaya.values)
                ListTile(
                  shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                  tileColor: vm.riwaya == r ? p.swatch(ThematicColorKey.deepGold).fill : null,
                  leading: Icon(
                    vm.riwaya == r ? Icons.radio_button_checked : Icons.radio_button_off,
                    color: p.brandPrimary,
                  ),
                  title: Text(r.fullLabelAr, style: AtlasTypography.body(p.textPrimary, weight: FontWeight.w700)),
                  subtitle: Text(
                    '${r.countingSystemAr} • ${formatNum(r == QuranRiwaya.hafs ? 6236 : 6214)} آية',
                    style: AtlasTypography.caption(p.textMuted),
                  ),
                  onTap: () {
                    vm.setRiwaya(r);
                    Navigator.pop(ctx);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openReciteFor(BuildContext context, SurahTreeSpec surah) async {
    final targetVerses = (vm.activeSurah.surahNumber == surah.surahNumber && vm.verses.isNotEmpty)
        ? vm.verses
        : await vm.loadCanonicalSurahReadOnly(surah.surahNumber);
    if (!context.mounted || targetVerses.isEmpty) return;
    showReciteSheet(
      context: context,
      vm: vm,
      palette: p,
      spec: surah,
      verses: targetVerses,
    );
  }

  Widget _sectionDivider(String title, {Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            width: 3.5,
            height: 14,
            decoration: BoxDecoration(
              color: p.brandAccent,
              borderRadius: AtlasRadii.pillBorder,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            title,
            style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 14.5),
          ),
          const Spacer(),
          ?trailing,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final due = vm.dueBranches;
    final lastSu = vm.lastSurah;
    final lastBr = vm.lastBranch ?? lastSu.branches.first;
    final lastFrac = vm.surahProgressFraction(lastSu);
    final lastDone = vm.completedBranchCount(lastSu);
    final savedPos = vm.readingPositionFor(lastSu.surahNumber);
    final bookmarks = vm.activeEditionBookmarks;
    final quizStats = vm.quizAcademyStats;
    final goldSw = p.swatch(ThematicColorKey.deepGold);

    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 30),
      children: [
        // ── Section 1: Minimal Masthead ──
        Row(
          children: [
            Builder(builder: (_) {
              final (logoFill, logoAccent, logoTrunk) = ayahAtlasLogoColors(isDark: p.isDark);
              return AyahAtlasEmblem(
                primaryColor: logoFill,
                accentColor: logoAccent,
                trunkColor: logoTrunk,
                size: 38,
              );
            }),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'مثاني',
                    style: AtlasTypography.displayTitle(p.textPrimary).copyWith(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      height: 1.1,
                    ),
                  ),
                  Text(
                    'تلاوةٌ بتدبّر، وحفظٌ يثبت',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AtlasTypography.caption(p.textMuted, weight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            InkWell(
              borderRadius: AtlasRadii.pillBorder,
              onTap: () => _openRiwayaSheet(context),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                decoration: BoxDecoration(
                  color: p.bgElevated,
                  borderRadius: AtlasRadii.pillBorder,
                  border: Border.all(color: p.borderSubtle),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      vm.riwaya.shortLabelAr,
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: p.brandPrimary),
                    ),
                    const SizedBox(width: 3),
                    Icon(Icons.swap_horiz_rounded, size: 15, color: p.brandPrimary),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              onPressed: vm.toggleTheme,
              tooltip: vm.isDark ? 'المظهر الفاتح' : 'المظهر الداكن',
              visualDensity: VisualDensity.compact,
              icon: Icon(
                vm.isDark ? Icons.wb_sunny_outlined : Icons.nightlight_outlined,
                color: p.brandAccent,
                size: 21,
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),

        // ── Section 2: Focused Hero Resume Card ──
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: p.bgSurface,
            borderRadius: AtlasRadii.xlBorder,
            border: Border.all(color: p.borderStrong.withValues(alpha: 0.65), width: 1.0),
            boxShadow: AtlasShadows.elevated(p.isDark, tint: p.brandPrimary),
          ),
          child: AtlasGeometricHeaderBg(
            palette: p,
            opacity: p.isDark ? 0.14 : 0.10,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              savedPos != null && savedPos.verseNumber > 1
                                  ? 'توقّفت عند الآية ${formatNum(savedPos.verseNumber)}'
                                  : 'أكمل رحلتك',
                              style: AtlasTypography.caption(p.brandAccent, weight: FontWeight.w800),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              lastSu.nameAr,
                              style: AtlasTypography.displayTitle(p.textPrimary).copyWith(fontSize: 25),
                            ),
                            Text(
                              lastBr.titleAr,
                              style: AtlasTypography.body(p.textSecondary, size: 13),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      AtlasProgressRing(
                        progress: lastFrac,
                        activeColor: p.brandPrimary,
                        trackColor: p.bgElevated,
                        size: 56,
                        strokeWidth: 4.5,
                        child: Text(
                          '${formatNum(lastDone)}/${formatNum(lastSu.branches.length)}',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: p.brandPrimary),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: p.brandPrimary,
                            foregroundColor: p.brandPrimaryText,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            elevation: 0,
                            shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                          ),
                          onPressed: vm.continueLastBranch,
                          icon: const Icon(Icons.menu_book_rounded, size: 18),
                          label: Text(
                            savedPos != null && savedPos.verseNumber > 1
                                ? 'استأنف القراءة'
                                : 'افتح السورة',
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: p.textPrimary,
                          side: BorderSide(color: p.brandAccent.withValues(alpha: 0.7)),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                        ),
                        onPressed: () => _openReciteFor(context, lastSu),
                        icon: Icon(Icons.mic_rounded, size: 18, color: p.brandAccent),
                        label: const Text('تسميع', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                      ),
                      const SizedBox(width: 6),
                      IconButton.outlined(
                        tooltip: 'استمع للسورة',
                        style: IconButton.styleFrom(
                          minimumSize: const Size(44, 44),
                          side: BorderSide(color: p.borderSubtle),
                          shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                        ),
                        onPressed: () async {
                          if (vm.playingVerse == null) {
                            final ok = await vm.playSurah(
                              fromVerse: savedPos != null && savedPos.verseNumber > 1
                                  ? savedPos.verseNumber
                                  : 1,
                            );
                            if (!ok) return;
                          }
                          if (!context.mounted) return;
                          showImmersiveQuranPlayer(context: context, vm: vm, palette: p);
                        },
                        icon: Icon(Icons.headphones_rounded, size: 19, color: p.brandPrimary),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),

        const SizedBox(height: 26),

        // ── Section 3: Core Tools (Clean 2×2 Grid) ──
        _sectionDivider('أدواتك الأساسية'),
        Row(
          children: [
            Expanded(
              child: _hubCard(
                icon: Icons.mic_rounded,
                title: 'التسميع الذكي',
                subtitle: 'تسميع غيبًا بلا إنترنت',
                colorKey: ThematicColorKey.deepGold,
                onTap: () => _openReciteFor(context, lastSu),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _hubCard(
                icon: Icons.psychology_alt_outlined,
                title: 'مراجعة اليوم',
                subtitle: due.isNotEmpty ? '${formatNum(due.length)} فرع مستحق' : 'مُنجز اليوم ✓',
                colorKey: ThematicColorKey.sageGarden,
                onTap: () => due.isNotEmpty ? vm.startDueBranchReview(due.first) : vm.setTab(3),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _hubCard(
                icon: Icons.graphic_eq_rounded,
                title: 'مشغّل التلاوة',
                subtitle: vm.activeReciter.nameAr.split(' ').take(2).join(' '),
                colorKey: ThematicColorKey.indigo,
                onTap: () async {
                  if (vm.playingVerse == null) {
                    final ok = await vm.playSurah();
                    if (!ok) return;
                  }
                  if (!context.mounted) return;
                  showImmersiveQuranPlayer(context: context, vm: vm, palette: p);
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _hubCard(
                icon: Icons.quiz_outlined,
                title: 'الاختبارات والتثبيت',
                subtitle: quizStats.totalQuizzes == 0
                    ? '٦ أوضاع لجميع السور'
                    : 'مستوى ${formatNum(quizStats.level)} • ${formatNum(quizStats.avgAccuracyPct)}%',
                colorKey: ThematicColorKey.emeraldEarth,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => QuizCenterScreen(vm: vm, p: p)),
                ),
              ),
            ),
          ],
        ),

        const SizedBox(height: 26),

        // ── Section 4: Progress & Continuation ──
        _sectionDivider(
          'متابعة الحفظ',
          trailing: TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
            onPressed: () => vm.setTab(1),
            child: Text(
              'المصحف (${formatNum(114)})',
              style: TextStyle(fontSize: 11.8, fontWeight: FontWeight.w800, color: p.brandPrimary),
            ),
          ),
        ),
        _buildCompactJourneyBar(context, due.length),
        const SizedBox(height: 16),
        _buildContinuationShelf(context, due),

        if (bookmarks.isNotEmpty) ...[
          const SizedBox(height: 20),
          _sectionDivider('إشاراتك المرجعية'),
          SizedBox(
            height: 42,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: bookmarks.take(8).length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, idx) {
                final bm = bookmarks[idx];
                final entryName = vm.surahCatalog
                        .where((e) => e.surahNumber == bm.surahNumber)
                        .map((e) => e.nameAr)
                        .firstOrNull ??
                    'سورة ${formatNum(bm.surahNumber)}';
                return ActionChip(
                  avatar: Icon(Icons.bookmark_rounded, size: 15, color: p.brandAccent),
                  label: Text(
                    '$entryName • ${formatNum(bm.verseNumber)}',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.textPrimary),
                  ),
                  backgroundColor: goldSw.fill,
                  side: BorderSide(color: p.brandAccent.withValues(alpha: 0.42)),
                  onPressed: () => vm.openSurahByNumber(bm.surahNumber, focusVerse: bm.verseNumber),
                );
              },
            ),
          ),
        ],

        const SizedBox(height: 24),
        // Clean secondary links row (Full Mushaf + Thematic Atlas)
        Row(
          children: [
            Expanded(
              child: _footerLink(
                icon: Icons.menu_book_rounded,
                label: 'المصحف الكامل',
                onTap: () => vm.setTab(1),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _footerLink(
                icon: Icons.campaign_outlined,
                label: 'أطلس النداءات',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => ThematicAtlasScreen(vm: vm, p: p)),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _hubCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required ThematicColorKey colorKey,
    required VoidCallback onTap,
  }) {
    final sw = p.swatch(colorKey);
    return InkWell(
      borderRadius: AtlasRadii.lgBorder,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 15, 14, 14),
        decoration: BoxDecoration(
          color: p.bgSurface,
          borderRadius: AtlasRadii.lgBorder,
          border: Border.all(color: sw.stroke.withValues(alpha: 0.34)),
          boxShadow: AtlasShadows.soft(p.isDark),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: sw.fill,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, color: sw.stroke, size: 20),
            ),
            const SizedBox(height: 11),
            Text(
              title,
              style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 13.8),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: AtlasTypography.caption(p.textMuted).copyWith(fontSize: 10.8),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactJourneyBar(BuildContext context, int dueCount) {
    final completedBranches = vm.activeEditionProgressList.length;
    final downCount = vm.downloadedSurahCount;

    Widget stat(String value, String label, Color color, VoidCallback onTap) => Expanded(
          child: InkWell(
            borderRadius: AtlasRadii.mdBorder,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
              child: Column(
                children: [
                  Text(
                    value,
                    style: AtlasTypography.cardTitle(color).copyWith(fontSize: 19, height: 1.1),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AtlasTypography.caption(p.textMuted, weight: FontWeight.w700).copyWith(fontSize: 10.8),
                  ),
                ],
              ),
            ),
          ),
        );

    return Container(
      decoration: BoxDecoration(
        color: p.bgSurface,
        borderRadius: AtlasRadii.lgBorder,
        border: Border.all(color: p.borderSubtle),
        boxShadow: AtlasShadows.soft(p.isDark),
      ),
      child: Row(
        children: [
          stat(formatNum(completedBranches), 'فروع محفوظة', p.brandPrimary, () => vm.setTab(2)),
          Container(width: 1, height: 32, color: p.borderSubtle),
          stat(
            formatNum(dueCount),
            'مستحق اليوم',
            dueCount > 0 ? p.warning : p.success,
            () => vm.setTab(3),
          ),
          Container(width: 1, height: 32, color: p.borderSubtle),
          stat(
            formatNum(downCount),
            'بدون إنترنت',
            p.brandAccent,
            () => showOfflineDownloadsSheet(context: context, vm: vm, palette: p),
          ),
        ],
      ),
    );
  }

  Widget _buildContinuationShelf(BuildContext context, List<FsrsCardState> due) {
    final byNum = <int, SurahTreeSpec>{for (final s in vm.surahTrees) s.surahNumber: s};
    final recentList = vm.recentSurahs;
    final picked = <(SurahTreeSpec, String, ThematicColorKey)>[];
    final seen = <int>{};

    void addCandidate(int sNum, String reason, ThematicColorKey colorKey) {
      if (picked.length >= 6 || seen.contains(sNum)) return;
      final spec = byNum[sNum];
      if (spec == null) return;
      seen.add(sNum);
      picked.add((spec, reason, colorKey));
    }

    for (final rec in recentList) {
      addCandidate(
        rec.surahNumber,
        rec.isComplete ? 'مكتملة ✓' : 'آية ${formatNum(rec.lastVerseNumber)}',
        ThematicColorKey.deepGold,
      );
    }
    for (final c in due) {
      addCandidate(c.surahNumber, 'مراجعة اليوم', ThematicColorKey.amberOchre);
    }
    for (final sNum in const [1, 112, 113, 114, 67, 18, 36, 55]) {
      final spec = byNum[sNum];
      if (spec != null && vm.surahProgressFraction(spec) < 1) {
        addCandidate(sNum, 'بداية ميسّرة', ThematicColorKey.slateTeal);
      }
    }

    return SizedBox(
      height: 120,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: picked.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (_, i) {
          final (su, reason, reasonKey) = picked[i];
          final done = vm.completedBranchCount(su);
          final total = su.branches.length;
          final frac = vm.surahProgressFraction(su);
          final badgeSw = p.swatch(reasonKey);
          return InkWell(
            borderRadius: AtlasRadii.lgBorder,
            onTap: () => vm.openSurah(su),
            child: Container(
              width: 148,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: p.bgSurface,
                borderRadius: AtlasRadii.lgBorder,
                border: Border.all(color: p.borderSubtle),
                boxShadow: AtlasShadows.soft(p.isDark),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: badgeSw.fill,
                            borderRadius: AtlasRadii.pillBorder,
                          ),
                          child: Text(
                            reason,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 9.8,
                              fontWeight: FontWeight.w800,
                              color: badgeSw.stroke,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      AyahVisualCue(
                        kind: su.branches.first.headerCue,
                        color: badgeSw.stroke,
                        backgroundColor: badgeSw.fill,
                        size: 22,
                      ),
                    ],
                  ),
                  const Spacer(),
                  Text(
                    su.nameAr,
                    style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 14.5),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    '${formatNum(done)}/${formatNum(total)} مقاطع',
                    style: AtlasTypography.caption(p.textMuted).copyWith(fontSize: 10.2),
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: AtlasRadii.pillBorder,
                    child: LinearProgressIndicator(
                      value: frac,
                      minHeight: 3,
                      backgroundColor: p.bgElevated,
                      valueColor: AlwaysStoppedAnimation<Color>(badgeSw.stroke),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _footerLink({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: AtlasRadii.mdBorder,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: p.bgElevated.withValues(alpha: 0.65),
          borderRadius: AtlasRadii.mdBorder,
          border: Border.all(color: p.borderSubtle),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: p.brandAccent),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AtlasTypography.body(p.textPrimary, size: 12.8, weight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 2),
            Icon(Icons.chevron_right_rounded, size: 16, color: p.textMuted),
          ],
        ),
      ),
    );
  }
}
