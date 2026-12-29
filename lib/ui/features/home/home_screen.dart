import 'package:flutter/material.dart';

import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/daily_plan_engine.dart';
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

/// Clean, breathing Home Screen split into clear visual sections:
/// 1. Minimal Masthead (Brand + Riwaya + Theme)
/// 2. Focused Resume Hero Card (Surah + Progress Ring + Continue / Recite / Listen)
/// 3. Compact Daily Plan Strip (Goal Ring + Streak + Old Hifz chip)
/// 4. Recent Surahs Shelf («السور الأخيرة» — moved ABOVE, replacing the old bottom shelf!)
/// 5. Core Tools 2×2 Grid (Tasmee'a, Review, Audio Player, Quizzes)
/// 6. Progress Bar + Bookmarks + Footer Links (Full Mushaf + مواضيع السور والنداءات)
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

  void _openDailyGoalSheet(BuildContext context) {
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
              Text('هدف القراءة والحفظ اليومي', style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 17)),
              const SizedBox(height: 6),
              Text(
                'اختر هدفًا يوميًا هادئًا تداوم عليه — سيُعدّل مَثاني تذكيراتك تلقائيًا.',
                style: AtlasTypography.caption(p.textMuted),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final g in DailyPlanConfig.goalPresets)
                    ChoiceChip(
                      label: Text('${formatNum(g)} آيات يوميًا'),
                      selected: vm.dailyPlanConfig.dailyAyahGoal == g,
                      onSelected: (_) {
                        vm.updateDailyPlanConfig(vm.dailyPlanConfig.copyWith(dailyAyahGoal: g));
                        Navigator.pop(ctx);
                      },
                    ),
                ],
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
    final oldDue = vm.oldHifzDueCount;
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
        const SizedBox(height: 18),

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
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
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
                  const SizedBox(height: 15),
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
        const SizedBox(height: 12),

        // ── Compact Daily Plan Strip («خطة اليوم») ──
        _buildDailyPlanStrip(context, oldDue),
        const SizedBox(height: 24),

        // ── Section 3: Recent Surahs («السور الأخيرة» — moved ABOVE!) ──
        _sectionDivider(
          'السور الأخيرة',
          trailing: TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
            onPressed: () => vm.setTab(1),
            child: Text(
              'عرض الكل (${formatNum(114)})',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: p.brandPrimary),
            ),
          ),
        ),
        _buildRecentSurahsShelf(context),
        const SizedBox(height: 26),

        // ── Section 4: Core Tools (Clean 2×2 Grid) ──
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
                subtitle: oldDue > 0
                    ? '${formatNum(oldDue)} حفظ قديم • ${formatNum(due.length)} إجمالي'
                    : (due.isNotEmpty ? '${formatNum(due.length)} فرع مستحق' : 'مُنجز اليوم ✓'),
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

        // ── Section 5: Journey Summary & Bookmarks ──
        _sectionDivider('ملخّص رحلتك'),
        _buildCompactJourneyBar(context, due.length),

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
        // Bottom row: Full Mushaf + Renamed «مواضيع السور والنداءات»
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
                label: 'مواضيع السور والنداءات',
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

  Widget _buildDailyPlanStrip(BuildContext context, int oldDue) {
    final today = vm.todayAyahsRead;
    final goal = vm.dailyPlanConfig.dailyAyahGoal;
    final done = vm.isDailyGoalDone;
    final streak = vm.readingStreak;
    final green = p.isDark ? const Color(0xFF7FD1AE) : const Color(0xFF1E6B4B);

    return InkWell(
      borderRadius: AtlasRadii.lgBorder,
      onTap: () => _openDailyGoalSheet(context),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: BoxDecoration(
          color: done ? green.withValues(alpha: p.isDark ? 0.14 : 0.08) : p.bgSurface,
          borderRadius: AtlasRadii.lgBorder,
          border: Border.all(
            color: done ? green.withValues(alpha: 0.45) : p.borderSubtle,
          ),
        ),
        child: Row(
          children: [
            AtlasProgressRing(
              progress: vm.dailyGoalProgress,
              activeColor: done ? green : p.brandAccent,
              trackColor: p.bgElevated,
              size: 40,
              strokeWidth: 3.8,
              child: Icon(
                done ? Icons.check_rounded : Icons.local_fire_department_rounded,
                size: 16,
                color: done ? green : p.brandAccent,
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    done
                        ? 'أتممت ورد اليوم ✓ (${formatNum(today)}/${formatNum(goal)})'
                        : 'ورد اليوم: ${formatNum(today)} من ${formatNum(goal)} آيات',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.6,
                      fontWeight: FontWeight.w800,
                      color: done ? green : p.textPrimary,
                    ),
                  ),
                  Text(
                    streak > 0
                        ? 'سلسلة ${formatNum(streak)} ${streak == 1 ? 'يوم' : 'أيام'} متتالية • اضغط لتعديل الهدف'
                        : 'اضغط لتحديد هدفك اليومي وتفعيل التذكيرات',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AtlasTypography.caption(p.textMuted).copyWith(fontSize: 10.6),
                  ),
                ],
              ),
            ),
            if (oldDue > 0) ...[
              const SizedBox(width: 6),
              ActionChip(
                visualDensity: VisualDensity.compact,
                backgroundColor: p.swatch(ThematicColorKey.amberOchre).fill,
                side: BorderSide(
                  color: p.swatch(ThematicColorKey.amberOchre).stroke.withValues(alpha: 0.55),
                ),
                label: Text(
                  'قديم (${formatNum(oldDue)})',
                  style: TextStyle(
                    fontSize: 10.8,
                    fontWeight: FontWeight.w800,
                    color: p.swatch(ThematicColorKey.amberOchre).text,
                  ),
                ),
                onPressed: () => vm.handleNotificationPayload('daily:old_hifz'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRecentSurahsShelf(BuildContext context) {
    final recentList = vm.recentSurahs;
    final byNum = <int, SurahTreeSpec>{for (final s in vm.surahTrees) s.surahNumber: s};
    final items = <({
      int surahNumber,
      String nameAr,
      String badge,
      String meta,
      double frac,
      int? focusVerse,
      ThematicColorKey colorKey,
      AyahCueKind cue,
    })>[];
    final seen = <int>{};

    for (final rec in recentList) {
      if (!seen.add(rec.surahNumber)) continue;
      final spec = byNum[rec.surahNumber];
      items.add((
        surahNumber: rec.surahNumber,
        nameAr: rec.nameAr,
        badge: rec.isComplete ? 'مكتملة ✓' : 'آية ${formatNum(rec.lastVerseNumber)}',
        meta: rec.totalBranches > 0
            ? '${formatNum(rec.doneBranches)}/${formatNum(rec.totalBranches)} مقاطع'
            : '${formatNum(rec.totalVerses)} آية',
        frac: rec.progressFraction.clamp(0.0, 1.0),
        focusVerse: rec.lastVerseNumber > 1 ? rec.lastVerseNumber : null,
        colorKey: rec.isComplete ? ThematicColorKey.emeraldEarth : ThematicColorKey.deepGold,
        cue: spec?.branches.first.headerCue ?? AyahCueKind.emphasisCheck,
      ));
    }

    // Gentle fallback if user hasn't opened multiple Surahs yet.
    // Uses surahCatalog (all 114 Surahs) + static safe labels so the shelf is NEVER blank
    // even on a brand-new install before lazy tree packs load.
    if (items.length < 4) {
      final catByNum = <int, SurahCatalogEntry>{
        for (final c in vm.surahCatalog) c.surahNumber: c,
      };
      const fallbackSpecs = <(int, String, int, int)>[
        (1, 'سورة الفاتحة', 7, 7),
        (112, 'سورة الإخلاص', 4, 4),
        (113, 'سورة الفلق', 5, 5),
        (114, 'سورة الناس', 6, 6),
        (67, 'سورة الملك', 30, 30),
        (18, 'سورة الكهف', 110, 105),
        (36, 'سورة يس', 83, 83),
      ];
      for (final fb in fallbackSpecs) {
        final sNum = fb.$1;
        if (items.length >= 6 || !seen.add(sNum)) continue;
        final spec = byNum[sNum];
        final cat = catByNum[sNum];
        final nameAr = spec?.nameAr ?? cat?.nameAr ?? fb.$2;
        final verseCount = spec != null
            ? (vm.isWarsh ? spec.warshCount : spec.hafsCount)
            : (cat != null ? (vm.isWarsh ? cat.warshCount : cat.hafsCount) : (vm.isWarsh ? fb.$4 : fb.$3));
        items.add((
          surahNumber: sNum,
          nameAr: nameAr,
          badge: 'بداية ميسّرة',
          meta: '${formatNum(verseCount)} آية',
          frac: spec != null ? vm.surahProgressFraction(spec) : 0.0,
          focusVerse: null,
          colorKey: ThematicColorKey.slateTeal,
          cue: spec?.branches.first.headerCue ?? AyahCueKind.emphasisCheck,
        ));
      }
    }

    if (items.isEmpty) return const SizedBox.shrink();

    return SizedBox(
      height: 118,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (_, idx) {
          final it = items[idx];
          final badgeSw = p.swatch(it.colorKey);
          return InkWell(
            borderRadius: AtlasRadii.lgBorder,
            onTap: () => vm.openSurahByNumber(it.surahNumber, focusVerse: it.focusVerse),
            child: Container(
              width: 150,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: p.bgSurface,
                borderRadius: AtlasRadii.lgBorder,
                border: Border.all(
                  color: idx == 0 ? p.brandAccent.withValues(alpha: 0.55) : p.borderSubtle,
                ),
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
                            it.badge,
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
                        kind: it.cue,
                        color: badgeSw.stroke,
                        backgroundColor: badgeSw.fill,
                        size: 22,
                      ),
                    ],
                  ),
                  const Spacer(),
                  Text(
                    it.nameAr,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 14.5),
                  ),
                  Text(
                    it.meta,
                    style: AtlasTypography.caption(p.textMuted).copyWith(fontSize: 10.2),
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: AtlasRadii.pillBorder,
                    child: LinearProgressIndicator(
                      value: it.frac,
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

  Widget _footerLink({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: AtlasRadii.mdBorder,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: p.bgElevated.withValues(alpha: 0.65),
          borderRadius: AtlasRadii.mdBorder,
          border: Border.all(color: p.borderSubtle),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 17, color: p.brandAccent),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AtlasTypography.body(p.textPrimary, size: 12.2, weight: FontWeight.w700),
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
