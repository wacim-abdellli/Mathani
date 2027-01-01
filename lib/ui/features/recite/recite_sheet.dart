import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../data/services/tajweed_former_service.dart' show AudioHealthStatus;
import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/fsrs_and_recall.dart';
import '../../core/design_system/atlas_tokens.dart';
import '../../core/design_system/atlas_typography.dart';
import '../../core/theme.dart';
import '../../core/widgets/immersive_quran_player.dart';
import '../../core/widgets/mushaf_surah_ornament.dart';
import '../app_shell/view_models/app_view_model.dart';
import 'recite_ayah_stage.dart';
import 'recite_controller.dart';
import 'recite_models.dart';
import 'recite_mushaf_stage.dart';
import 'recite_summary_view.dart';
import 'recite_word_inspector_sheet.dart';

/// Opens the clean, modern 3-zone `تسميع` (recitation) sheet:
/// 1. Minimal Header + Hairline Progress Bar (all settings inside gear sheet).
/// 2. Spacious Flowing Mushaf Stage with persistent Rubric Red error cards.
/// 3. Sleek Single-Row Bottom Dock (Hide/Show | Pulsing Mic FAB | Hint).
Future<void> showReciteSheet({
  required BuildContext context,
  required AppViewModel vm,
  required AtlasPalette palette,
  int? initialBranchIndex,
  SurahTreeSpec? spec,
  List<CanonicalVerse>? verses,
  bool startInReciteAnywhere = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: palette.bgSurface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AtlasRadii.xl)),
    ),
    builder: (ctx) => _ReciteSheetBody(
      vm: vm,
      palette: palette,
      initialBranchIndex: initialBranchIndex,
      specOverride: spec,
      versesOverride: verses,
      startInReciteAnywhere: startInReciteAnywhere,
    ),
  );
}

class _ReciteSheetBody extends StatefulWidget {
  const _ReciteSheetBody({
    required this.vm,
    required this.palette,
    this.initialBranchIndex,
    this.specOverride,
    this.versesOverride,
    this.startInReciteAnywhere = false,
  });

  final AppViewModel vm;
  final AtlasPalette palette;
  final int? initialBranchIndex;
  final SurahTreeSpec? specOverride;
  final List<CanonicalVerse>? versesOverride;
  final bool startInReciteAnywhere;

  @override
  State<_ReciteSheetBody> createState() => _ReciteSheetBodyState();
}

class _ReciteSheetBodyState extends State<_ReciteSheetBody> with WidgetsBindingObserver {
  late final ReciteController _ctrl;
  final ScrollController _scrollCtrl = ScrollController();
  int _lastActiveVerseNum = -1;

  AtlasPalette get p => widget.palette;

  @override
  void initState() {
    super.initState();
    _ctrl = ReciteController(
      vm: widget.vm,
      initialBranchIndex: widget.initialBranchIndex,
      specOverride: widget.specOverride,
      versesOverride: widget.versesOverride,
      startInReciteAnywhere: widget.startInReciteAnywhere,
    );
    _lastActiveVerseNum = _ctrl.activeVerse?.verseNumber ?? -1;
    _ctrl.addListener(_onCtrlChanged);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_ctrl.init());
  }

  void _onCtrlChanged() {
    final snack = _ctrl.takeSnackNotice();
    if (snack != null && mounted) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(snack, textDirection: TextDirection.rtl)));
    }
    final vNum = _ctrl.activeVerse?.verseNumber ?? -1;
    if (vNum != _lastActiveVerseNum) {
      _lastActiveVerseNum = vNum;
      if (_ctrl.canvasStyle == ReciteCanvasStyle.singleFocus) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scrollCtrl.hasClients) {
            _scrollCtrl.jumpTo(0);
          }
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _ctrl.handleLifecycleState(state);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ctrl.removeListener(_onCtrlChanged);
    _ctrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  String _formatTimer(Duration d) {
    final totalSec = d.inSeconds;
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    String two(int n) => formatNum(n).padLeft(2, formatNum(0));
    return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  String _shortScopeLabel() {
    if (_ctrl.isReciteAnywhereWaiting) return 'أي موضع';
    switch (_ctrl.scopeKind) {
      case ReciteScopeKind.fullSurah:
        return 'السورة كاملة';
      case ReciteScopeKind.customRange:
        return 'آيات ${formatNum(_ctrl.customStartVerse)}–${formatNum(_ctrl.customEndVerse)}';
      case ReciteScopeKind.retryNoted:
        return 'الملاحظات';
      case ReciteScopeKind.branch:
        final idx = _ctrl.selectedBranchIdx;
        if (idx != null && idx >= 0 && idx < _ctrl.currentSpec.branches.length) {
          final br = _ctrl.currentSpec.branches[idx];
          final range = _ctrl.effectiveRiwaya == QuranRiwaya.hafs ? br.hafsRange : br.warshRange;
          return 'مقطع ${formatNum(idx + 1)} • ${formatNum(range.$1)}–${formatNum(range.$2)}';
        }
        return 'مقطع';
    }
  }

  int _initialScopeTab() => switch (_ctrl.scopeKind) {
        ReciteScopeKind.customRange => 2,
        _ => 1,
      };

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_ctrl, widget.vm]),
      builder: (context, _) => Directionality(
        textDirection: TextDirection.rtl,
        child: SizedBox(
          height: mq.size.height * 0.93,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 8),
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: p.borderSubtle,
                    borderRadius: AtlasRadii.pillBorder,
                  ),
                ),
              ),
              _buildMinimalHeader(),
              _buildHairlineProgress(),
              if (_ctrl.inlineNoticeAr != null) _buildInlineErrorBanner(),
              Expanded(
                child: _ctrl.switchingSurah
                    ? _buildLoading('جارٍ تحميل السورة...')
                    : switch (_ctrl.stage) {
                        ReciteStage.riwayaChoice => _buildRiwayaChoice(),
                        ReciteStage.loadingModel => _buildModelLoading(),
                        ReciteStage.error => _buildError(),
                        ReciteStage.ready => _buildStage(),
                      },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---- Zone 1: Minimal Header + Obvious Surah/Scope Pills + Hairline Progress ----

  Widget _buildMinimalHeader() {
    final verses = _ctrl.activeVerses;
    final green = TajweedColors.verifiedGreen(p);
    final hasPassed = _ctrl.completedCount > 0;
    final modeHint = _ctrl.isSelfReciteMode ? 'تسميع ذاتي' : _ctrl.mode.labelAr;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              // Pill 1: Obvious Surah picker trigger
              Flexible(
                child: InkWell(
                  borderRadius: AtlasRadii.pillBorder,
                  onTap: _ctrl.switchingSurah ? null : () => _openRecitePickerSheet(initialTab: 0),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: p.bgElevated,
                      borderRadius: AtlasRadii.pillBorder,
                      border: Border.all(color: p.borderSubtle),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        MushafMiniQuranIcon(
                          size: 19,
                          primaryColor: p.brandPrimary,
                          accentColor: p.brandAccent,
                          pageColor: p.bgSurface,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            _ctrl.isReciteAnywhereWaiting
                                ? 'تعرّف تلقائي'
                                : _ctrl.currentSpec.nameAr,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.0,
                              fontWeight: FontWeight.w800,
                              color: p.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: p.brandAccent),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              // Pill 2: Obvious Maqta / Range picker trigger
              Flexible(
                child: InkWell(
                  borderRadius: AtlasRadii.pillBorder,
                  onTap: _ctrl.switchingSurah
                      ? null
                      : () => _openRecitePickerSheet(initialTab: _initialScopeTab()),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: p.brandPrimary.withValues(alpha: p.isDark ? 0.20 : 0.08),
                      borderRadius: AtlasRadii.pillBorder,
                      border: Border.all(color: p.brandPrimary.withValues(alpha: 0.28)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            _shortScopeLabel(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.8,
                              fontWeight: FontWeight.w800,
                              color: p.isDark ? p.brandAccent : p.brandPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 16,
                          color: p.isDark ? p.brandAccent : p.brandPrimary,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              if (_ctrl.stage == ReciteStage.ready &&
                  _ctrl.isHafs &&
                  !_ctrl.isSelfReciteMode &&
                  !_ctrl.isReciteAnywhereWaiting)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'اقرأ من أي موضع (تعرّف تلقائي)',
                  onPressed: () => unawaited(_ctrl.enterReciteAnywhereMode()),
                  icon: Icon(Icons.travel_explore_rounded, color: p.brandAccent, size: 20),
                ),
              if (_ctrl.stage == ReciteStage.ready)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'إعدادات التسميع',
                  onPressed: _openReciteOptionsSheet,
                  icon: Icon(Icons.tune_rounded, color: p.textSecondary, size: 20),
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'إغلاق',
                onPressed: () => Navigator.pop(context),
                icon: Icon(Icons.close_rounded, color: p.textMuted, size: 21),
              ),
            ],
          ),
          if (_ctrl.stage == ReciteStage.ready && verses.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
              child: Row(
                children: [
                  Text(
                    _ctrl.isReciteAnywhereWaiting ? 'تعرّف تلقائي بلا إنترنت' : modeHint,
                    style: AtlasTypography.caption(p.textMuted).copyWith(fontSize: 10.6),
                  ),
                  const SizedBox(width: 8),
                  ValueListenableBuilder<Duration>(
                    valueListenable: _ctrl.sessionElapsedNotifier,
                    builder: (_, elapsed, _) {
                      if (elapsed <= Duration.zero && !_ctrl.isListening) {
                        return const SizedBox.shrink();
                      }
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: p.bgElevated,
                          borderRadius: AtlasRadii.pillBorder,
                          border: Border.all(color: p.borderSubtle.withValues(alpha: 0.7)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.timer_outlined, size: 11, color: p.textMuted),
                            const SizedBox(width: 3),
                            Text(
                              _formatTimer(elapsed),
                              style: TextStyle(
                                fontSize: 10.2,
                                fontWeight: FontWeight.w700,
                                color: p.textSecondary,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  const Spacer(),
                  if (!_ctrl.isReciteAnywhereWaiting)
                    Text(
                      'الآية ${formatNum(_ctrl.activeIdx + 1)} من ${formatNum(verses.length)}',
                      style: TextStyle(
                        fontSize: 10.8,
                        fontWeight: FontWeight.w700,
                        color: hasPassed ? green : p.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHairlineProgress() {
    final total = _ctrl.activeVerses.length;
    final value = (_ctrl.stage == ReciteStage.ready && total > 0)
        ? (_ctrl.completedCount / total).clamp(0.0, 1.0)
        : 0.0;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: value),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      builder: (_, v, _) => LinearProgressIndicator(
        value: _ctrl.stage == ReciteStage.ready ? v : 0,
        minHeight: 2.5,
        backgroundColor: p.borderSubtle.withValues(alpha: 0.45),
        valueColor: AlwaysStoppedAnimation(TajweedColors.verifiedGreen(p)),
      ),
    );
  }

  Widget _buildInlineErrorBanner() {
    final red = TajweedColors.mistakeRed(p);
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 8, 14, 2),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: red.withValues(alpha: p.isDark ? 0.16 : 0.09),
        borderRadius: AtlasRadii.mdBorder,
        border: Border.all(color: red.withValues(alpha: 0.50)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 16, color: red),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _ctrl.inlineNoticeAr!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.2, fontWeight: FontWeight.w700, color: red),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: _ctrl.dismissInlineNotice,
            icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
          ),
        ],
      ),
    );
  }

  // ---- Non-Hafs Choice Gate (`CD-02` zero silent fallback) ----

  Widget _buildRiwayaChoice() {
    final riwayaLabel = _ctrl.effectiveRiwaya.shortLabelAr;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(Icons.auto_stories_rounded, size: 46, color: p.brandAccent),
          const SizedBox(height: 14),
          Text(
            'التسميع برواية $riwayaLabel',
            textAlign: TextAlign.center,
            style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 18),
          ),
          const SizedBox(height: 8),
          Text(
            'الفحص الصوتي الذكي (TajweedFormer V4) مخصّص حاليًا لرواية حفص فقط.',
            textAlign: TextAlign.center,
            style: AtlasTypography.body(p.textSecondary, size: 13.5),
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: p.brandPrimary,
              foregroundColor: p.brandPrimaryText,
              minimumSize: const Size.fromHeight(50),
              shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
            ),
            onPressed: _ctrl.switchSessionToHafs,
            icon: const Icon(Icons.mic_rounded, size: 22),
            label: const Text(
              'ابدأ التسميع الصوتي الذكي (حفص)',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  // ---- Loading & Error ----

  Widget _buildLoading(String label) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: p.brandAccent, strokeWidth: 2.6),
          const SizedBox(height: 14),
          Text(label, style: AtlasTypography.body(p.textSecondary, size: 13.5)),
        ],
      ),
    );
  }

  Widget _buildModelLoading() {
    final hasProgress = _ctrl.dlTotal > 0;
    final frac = hasProgress ? (_ctrl.dlDone / _ctrl.dlTotal).clamp(0.0, 1.0) : null;
    final pct = hasProgress ? '${(frac! * 100).round()}%' : '';
    final gotMb = hasProgress ? (_ctrl.dlDone / (1024 * 1024)).toStringAsFixed(1) : '';
    final totMb = hasProgress ? (_ctrl.dlTotal / (1024 * 1024)).toStringAsFixed(1) : '';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.graphic_eq_rounded, size: 42, color: p.brandAccent),
            const SizedBox(height: 14),
            Text(
              hasProgress ? 'جارٍ تحميل نموذج TajweedFormer V4...' : 'جارٍ تجهيز محرّك التسميع...',
              style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 16),
            ),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: AtlasRadii.pillBorder,
              child: LinearProgressIndicator(
                value: frac,
                minHeight: 7,
                backgroundColor: p.bgElevated,
                valueColor: AlwaysStoppedAnimation(p.brandAccent),
              ),
            ),
            if (hasProgress) ...[
              const SizedBox(height: 8),
              Text(
                '$pct  •  $gotMb / $totMb MB',
                textDirection: TextDirection.ltr,
                style: AtlasTypography.caption(p.textSecondary),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              'يُحمَّل مرّة واحدة ثم يعمل بالكامل داخل جهازك بدون إنترنت.',
              textAlign: TextAlign.center,
              style: AtlasTypography.caption(p.textMuted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: 42, color: TajweedColors.mistakeRed(p)),
            const SizedBox(height: 12),
            Text(
              _ctrl.errorMsg ?? 'حدث خطأ غير متوقّع.',
              textAlign: TextAlign.center,
              style: AtlasTypography.body(p.textSecondary, size: 13.5),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _ctrl.loadHafsEngine,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('إعادة المحاولة'),
            ),
          ],
        ),
      ),
    );
  }

  // ---- Zone 2 & Zone 3: Open Mushaf Canvas + Sleek Bottom Dock ----

  Widget _buildStage() {
    final amber = TajweedColors.experimentalAmber(p);
    return Column(
      children: [
        if (_ctrl.judgeUnavailableReasonAr != null && !_ctrl.showResults)
          Container(
            margin: const EdgeInsets.fromLTRB(14, 8, 14, 2),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: amber.withValues(alpha: p.isDark ? 0.16 : 0.10),
              borderRadius: AtlasRadii.mdBorder,
              border: Border.all(color: amber.withValues(alpha: 0.55)),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline_rounded, size: 15, color: amber),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    _ctrl.judgeUnavailableReasonAr!,
                    style: TextStyle(fontSize: 10.8, fontWeight: FontWeight.w700, color: amber),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: amber,
                  ),
                  onPressed: _ctrl.retryDownloadReference,
                  child: const Text('تحميل', style: TextStyle(fontSize: 11.2, fontWeight: FontWeight.w800)),
                ),
              ],
            ),
          ),
        Expanded(
          child: _ctrl.showResults
              ? ReciteSummaryView(
                  ctrl: _ctrl,
                  palette: p,
                  onClose: () => Navigator.pop(context),
                  onInspectAyah: (v) => showReciteWordInspector(
                    context: context,
                    ctrl: _ctrl,
                    palette: p,
                    verse: v,
                  ),
                )
              : _ctrl.isReciteAnywhereWaiting
                  ? _buildReciteAnywhereStage()
                  : (_ctrl.canvasStyle == ReciteCanvasStyle.mushafFlow
                  ? ReciteMushafStage(
                      ctrl: _ctrl,
                      palette: p,
                      scrollController: _scrollCtrl,
                      pastMistakeVerses: widget.vm.mistakeVersesInSurah(_ctrl.currentSpec.surahNumber),
                      onInspectFlag: (v, f) => showReciteWordInspector(
                        context: context,
                        ctrl: _ctrl,
                        palette: p,
                        verse: v,
                        flag: f,
                      ),
                      onInspectAyah: (v) => showReciteWordInspector(
                        context: context,
                        ctrl: _ctrl,
                        palette: p,
                        verse: v,
                      ),
                      onLongPressAyah: _openAyahQuickActionsSheet,
                    )
                  : ReciteAyahStage(
                      ctrl: _ctrl,
                      palette: p,
                      scrollController: _scrollCtrl,
                      onInspectFlag: (v, f) => showReciteWordInspector(
                        context: context,
                        ctrl: _ctrl,
                        palette: p,
                        verse: v,
                        flag: f,
                      ),
                      onInspectAyah: (v) => showReciteWordInspector(
                        context: context,
                        ctrl: _ctrl,
                        palette: p,
                        verse: v,
                      ),
                    )),
        ),
        if (_ctrl.showDiagnostics && _ctrl.diagJson != null && !_ctrl.showResults)
          Container(
            margin: const EdgeInsets.fromLTRB(14, 0, 14, 4),
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: p.bgElevated,
              borderRadius: AtlasRadii.smBorder,
              border: Border.all(color: p.borderSubtle),
            ),
            child: Text(
              _ctrl.diagJson!,
              textDirection: TextDirection.ltr,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 9.0, color: p.textMuted, fontFamily: 'monospace'),
            ),
          ),
        if (widget.vm.playingVerse != null)
          QuranMiniPlayerDock(vm: widget.vm, palette: p),
        if (!_ctrl.showResults &&
            _ctrl.audioHealthStatus != AudioHealthStatus.good &&
            (_ctrl.isListening || _ctrl.isEvaluating) &&
            !(_ctrl.activeVerse != null &&
                _ctrl.resultFor(_ctrl.activeVerse!.verseNumber)?.isActiveNote == true &&
                (_ctrl.resultFor(_ctrl.activeVerse!.verseNumber)!.flags.first.labelAr ==
                        'لم يتضح صوت التلاوة' ||
                    _ctrl.resultFor(_ctrl.activeVerse!.verseNumber)!.flags.first.labelAr ==
                        'الصوت مرتفع جدًا عند الميكروفون')))
          _buildAudioHealthBanner(),
        if (!_ctrl.showResults &&
            _ctrl.isReciteAnywhereWaiting &&
            _ctrl.detectCandidates.isNotEmpty)
          _buildDisambiguationBar(),
        if (!_ctrl.showResults &&
            !_ctrl.isReciteAnywhereWaiting &&
            _ctrl.canvasStyle == ReciteCanvasStyle.mushafFlow &&
            _ctrl.activeVerse != null &&
            _ctrl.resultFor(_ctrl.activeVerse!.verseNumber)?.isActiveNote == true)
          _buildDockedMistakeBar(_ctrl.activeVerse!),
        if (!_ctrl.showResults && !_ctrl.isSelfReciteMode) _buildQuietStatusStrip(),
        if (!_ctrl.showResults) _buildBottomDock(),
      ],
    );
  }

  Widget _buildReciteAnywhereStage() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 92,
              height: 92,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: p.brandAccent.withValues(alpha: p.isDark ? 0.14 : 0.10),
                border: Border.all(
                  color: p.brandAccent.withValues(alpha: 0.42),
                  width: 1.4,
                ),
              ),
              child: MushafMiniQuranIcon(
                size: 52,
                primaryColor: p.brandPrimary,
                accentColor: p.brandAccent,
                pageColor: p.bgSurface,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              'اقرأ من أي موضع',
              textAlign: TextAlign.center,
              style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 20),
            ),
            const SizedBox(height: 8),
            Text(
              'اقرأ أي آية من القرآن الكريم... وسأنتقل إلى موضعها فورًا',
              textAlign: TextAlign.center,
              style: AtlasTypography.body(p.textSecondary, size: 13.8),
            ),
            if (!_ctrl.isLocatorReady && _ctrl.locatorLoadFailed) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: TajweedColors.mistakeRed(p).withValues(alpha: p.isDark ? 0.16 : 0.08),
                  borderRadius: AtlasRadii.pillBorder,
                  border: Border.all(
                    color: TajweedColors.mistakeRed(p).withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.error_outline_rounded, size: 15, color: TajweedColors.mistakeRed(p)),
                    const SizedBox(width: 7),
                    Text(
                      'تعذّر تجهيز فهرس الآيات',
                      style: TextStyle(
                        fontSize: 11.6,
                        fontWeight: FontWeight.w700,
                        color: TajweedColors.mistakeRed(p),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        foregroundColor: p.brandPrimary,
                      ),
                      onPressed: () => unawaited(_ctrl.retryWarmLocator()),
                      child: const Text(
                        'إعادة المحاولة',
                        style: TextStyle(fontSize: 11.4, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
              ),
            ] else if (!_ctrl.isLocatorReady) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: p.bgElevated,
                  borderRadius: AtlasRadii.pillBorder,
                  border: Border.all(color: p.borderSubtle),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: p.brandAccent,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'جارٍ تجهيز فهرس الآيات (٦٢٣٦ آية)...',
                      style: TextStyle(
                        fontSize: 11.6,
                        fontWeight: FontWeight.w700,
                        color: p.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ] else if (_ctrl.isListening) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: p.bgElevated,
                  borderRadius: AtlasRadii.pillBorder,
                  border: Border.all(
                    color: (_ctrl.isSpeaking ? TajweedColors.verifiedGreen(p) : p.brandAccent)
                        .withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildLiveWaveformBars(
                      color: _ctrl.isSpeaking ? TajweedColors.verifiedGreen(p) : p.brandAccent,
                    ),
                    const SizedBox(width: 9),
                    Text(
                      _ctrl.isSpeaking
                          ? 'أستمع إلى تلاوتك الآن...'
                          : 'الميكروفون جاهز — اقرأ أي آية',
                      style: TextStyle(
                        fontSize: 12.0,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final ex in const ['البقرة ٤', 'يس ١', 'الملك ١'])
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                    decoration: BoxDecoration(
                      color: p.bgElevated,
                      borderRadius: AtlasRadii.pillBorder,
                      border: Border.all(color: p.borderSubtle),
                    ),
                    child: Text(
                      ex,
                      style: TextStyle(
                        fontSize: 11.8,
                        fontWeight: FontWeight.w700,
                        color: p.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: p.brandPrimary,
                side: BorderSide(color: p.borderStrong.withValues(alpha: 0.65)),
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
              ),
              onPressed: () => _openRecitePickerSheet(initialTab: 0),
              icon: const Icon(Icons.menu_book_rounded, size: 18),
              label: const Text(
                'اختيار السورة يدويًا',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDisambiguationBar() {
    final cands = _ctrl.detectCandidates;
    if (cands.isEmpty) return const SizedBox.shrink();
    String surahNameFor(int sNum) {
      for (final e in widget.vm.surahCatalog) {
        if (e.surahNumber == sNum) return e.nameAr;
      }
      return 'سورة ${formatNum(sNum)}';
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
      decoration: BoxDecoration(
        color: p.brandAccent.withValues(alpha: p.isDark ? 0.14 : 0.09),
        borderRadius: BorderRadius.circular(AtlasRadii.lg),
        border: Border.all(color: p.brandAccent.withValues(alpha: 0.48)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.menu_book_rounded, size: 15, color: p.brandAccent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'أي موضع تقصد؟',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: p.textPrimary,
                  ),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                tooltip: 'إخفاء',
                icon: Icon(Icons.close_rounded, size: 16, color: p.textSecondary),
                onPressed: _ctrl.clearDetectCandidates,
              ),
            ],
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final c in cands)
                  Padding(
                    padding: const EdgeInsets.only(left: 7),
                    child: ActionChip(
                      visualDensity: VisualDensity.compact,
                      backgroundColor: p.bgSurface,
                      side: BorderSide(color: p.brandAccent.withValues(alpha: 0.50)),
                      label: Text(
                        '${surahNameFor(c.surah)} • آية ${formatNum(c.ayah)}',
                        style: TextStyle(
                          fontSize: 11.8,
                          fontWeight: FontWeight.w800,
                          color: p.textPrimary,
                        ),
                      ),
                      onPressed: () => unawaited(_ctrl.selectDetectedCandidate(c)),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openAyahQuickActionsSheet(CanonicalVerse verse, int index) async {
    final sNum = _ctrl.currentSpec.surahNumber;
    final bookmarked = widget.vm.isBookmarked(sNum, verse.verseNumber);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AtlasRadii.xl)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: p.borderSubtle,
                    borderRadius: AtlasRadii.pillBorder,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '${_ctrl.currentSpec.nameAr} • الآية ${formatNum(verse.verseNumber)}',
                style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 15.5),
              ),
              const SizedBox(height: 8),
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                leading: Icon(Icons.play_circle_outline_rounded, color: p.brandPrimary),
                title: const Text(
                  'ابدأ التسميع من هذه الآية',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _ctrl.selectAyahIndex(index);
                },
              ),
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                leading: Icon(Icons.volume_up_rounded, color: p.brandAccent),
                title: const Text(
                  'استمع للقارئ',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_ctrl.playQariForAyah(verse.verseNumber));
                },
              ),
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                leading: Icon(
                  bookmarked ? Icons.bookmark_remove_rounded : Icons.bookmark_add_outlined,
                  color: p.brandAccent,
                ),
                title: Text(
                  bookmarked ? 'إزالة العلامة المرجعية' : 'حفظ كعلامة مرجعية',
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(widget.vm.toggleBookmark(
                    surahNumber: sNum,
                    verseNumber: verse.verseNumber,
                  ));
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQuietStatusStrip() {
    final green = TajweedColors.verifiedGreen(p);
    final red = TajweedColors.mistakeRed(p);
    final hasNoteOnActive = _ctrl.activeVerse != null &&
        _ctrl.resultFor(_ctrl.activeVerse!.verseNumber)?.isActiveNote == true;
    final hasLiveMirror = kDebugMode &&
        (_ctrl.showLiveMirror || _ctrl.showRawPhonetics) &&
        _ctrl.isListening &&
        (_ctrl.settledArabic.isNotEmpty || _ctrl.tailArabic.isNotEmpty);

    final statusColor = _ctrl.isSpeaking
        ? green
        : _ctrl.isListening
            ? red
            : _ctrl.isEvaluating
                ? p.brandAccent
                : (hasNoteOnActive ? red : p.textMuted);

    final statusText = _ctrl.isEvaluating
        ? '${_ctrl.evalStageLabelAr.isNotEmpty ? _ctrl.evalStageLabelAr : 'جارٍ التحقّق من التلاوة...'} (${formatNum((_ctrl.evalProgress * 100).round())}%)'
        : _ctrl.isSpeaking
            ? 'أسمع صوتك الآن...'
            : _ctrl.isListening
                ? (hasNoteOnActive
                    ? (_ctrl.hasMidAyahResume
                        ? 'الميكروفون يستمع — أعد من الكلمة ${formatNum(_ctrl.ayahResumeDisplayWord + 1)} مباشرة'
                        : 'الميكروفون يستمع — أعد الآية مباشرة')
                    : (_ctrl.calmHintAr ?? 'الميكروفون جاهز — ابدأ التلاوة في أي وقت'))
                : hasNoteOnActive
                    ? (_ctrl.hasMidAyahResume
                        ? 'اضغط الميكروفون وأكمل من الكلمة ${formatNum(_ctrl.ayahResumeDisplayWord + 1)}'
                        : 'راجع الموضع الأحمر ثم اضغط الميكروفون لإعادة الآية')
                    : _ctrl.isPaused
                        ? (_ctrl.calmHintAr ?? 'توقّفت عند الآية ${formatNum(_ctrl.activeIdx + 1)} — اضغط للمتابعة')
                        : (_ctrl.calmHintAr ?? 'اضغط الميكروفون وابدأ التلاوة');

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 2, 18, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: 7,
                height: 7,
                decoration: BoxDecoration(shape: BoxShape.circle, color: statusColor),
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  statusText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.4,
                    fontWeight: FontWeight.w700,
                    color: statusColor,
                  ),
                ),
              ),
              if (_ctrl.isListening) ...[
                const SizedBox(width: 8),
                _buildLiveWaveformBars(color: _ctrl.isSpeaking ? green : red),
              ],
            ],
          ),
          if (_ctrl.showMidAyahRescue && _ctrl.isListening && _ctrl.activeVerse != null) ...[
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  avatar: const Icon(Icons.lightbulb_outline_rounded, size: 14),
                  label: const Text('تلميح', style: TextStyle(fontSize: 11)),
                  onPressed: _ctrl.triggerTieredHint,
                ),
                const SizedBox(width: 8),
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  avatar: const Icon(Icons.volume_up_rounded, size: 14),
                  label: const Text('استمع للقارئ', style: TextStyle(fontSize: 11)),
                  onPressed: () => _ctrl.playQariForAyah(_ctrl.activeVerse!.verseNumber),
                ),
              ],
            ),
          ],
          if (hasLiveMirror) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: p.bgElevated.withValues(alpha: p.isDark ? 0.65 : 0.90),
                borderRadius: AtlasRadii.mdBorder,
                border: Border.all(color: p.borderSubtle.withValues(alpha: 0.7)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    Icons.graphic_eq_rounded,
                    size: 14,
                    color: _ctrl.isSpeaking ? green : p.textMuted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: RichText(
                      textDirection: TextDirection.rtl,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      text: TextSpan(
                        children: [
                          if (_ctrl.settledArabic.isNotEmpty)
                            TextSpan(
                              text: _ctrl.tailArabic.isNotEmpty
                                  ? '${_ctrl.settledArabic} '
                                  : _ctrl.settledArabic,
                              style: TextStyle(
                                fontSize: 12.8,
                                fontWeight: FontWeight.w700,
                                color: p.textPrimary,
                                height: 1.45,
                              ),
                            ),
                          if (_ctrl.tailArabic.isNotEmpty)
                            TextSpan(
                              text: _ctrl.tailArabic,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: p.textSecondary,
                                height: 1.45,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBottomDock() {
    if (_ctrl.isSelfReciteMode) {
      final verse = _ctrl.activeVerse;
      return Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        decoration: BoxDecoration(
          color: p.bgSurface,
          border: Border(top: BorderSide(color: p.borderSubtle.withValues(alpha: 0.7))),
        ),
        child: Row(
          children: [
            IconButton.outlined(
              onPressed: verse == null ? null : _ctrl.triggerTieredHint,
              tooltip: 'تلميح',
              icon: const Icon(Icons.lightbulb_outline_rounded, size: 20),
            ),
            if (verse != null) ...[
              const SizedBox(width: 6),
              IconButton.outlined(
                onPressed: () => _ctrl.playQariForAyah(verse.verseNumber),
                tooltip: 'استمع للقارئ',
                icon: const Icon(Icons.volume_up_rounded, size: 20),
              ),
            ],
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                  shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
                ),
                onPressed: () => _ctrl.recordSelfReciteAyah(confident: false),
                child: const Text('تحتاج مراجعة', style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: p.brandPrimary,
                  foregroundColor: p.brandPrimaryText,
                  minimumSize: const Size.fromHeight(46),
                  shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
                ),
                onPressed: () => _ctrl.recordSelfReciteAyah(confident: true),
                icon: const Icon(Icons.check_rounded, size: 19),
                label: const Text('أتقنتها', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ),
          ],
        ),
      );
    }

    final finished = _ctrl.isSessionFinished;
    final green = TajweedColors.verifiedGreen(p);
    final red = TajweedColors.mistakeRed(p);
    final (hideIcon, hideLabel, hideActive, nextHidePolicy) = switch (_ctrl.hidePolicy) {
      ReciteHidePolicy.revealSettled => (
          Icons.visibility_off_rounded,
          'كشف بالكلام',
          true,
          ReciteHidePolicy.fullyHidden,
        ),
      ReciteHidePolicy.fullyHidden => (
          Icons.lock_outline_rounded,
          'مخفي كامل',
          true,
          ReciteHidePolicy.visible,
        ),
      ReciteHidePolicy.visible => (
          Icons.visibility_rounded,
          'ظاهر',
          false,
          ReciteHidePolicy.revealSettled,
        ),
    };
    final activeHasRed = _ctrl.activeVerse != null &&
        _ctrl.resultFor(_ctrl.activeVerse!.verseNumber)?.isActiveNote == true;

    return Container(
      decoration: BoxDecoration(
        color: p.bgSurface,
        border: Border(top: BorderSide(color: p.borderSubtle.withValues(alpha: 0.6))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Slim deterministic analyzing bar integrated into the dock top edge (0px jump!).
          SizedBox(
            height: 3.0,
            child: AnimatedOpacity(
              opacity: _ctrl.isEvaluating ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 160),
              child: TweenAnimationBuilder<double>(
                tween: Tween(
                  begin: 0.0,
                  end: _ctrl.isEvaluating ? _ctrl.evalProgress.clamp(0.08, 1.0) : 0.0,
                ),
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                builder: (_, val, _) => LinearProgressIndicator(
                  value: val,
                  minHeight: 3.0,
                  backgroundColor: p.brandAccent.withValues(alpha: p.isDark ? 0.16 : 0.10),
                  valueColor: AlwaysStoppedAnimation(p.brandAccent),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    // Right (RTL start): Manual Done pill when listening in manual mode, else Hide/Show toggle
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: (_ctrl.isListening && _ctrl.rhythm == ReciteRhythm.manual)
                            ? FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: green,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                  shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
                                ),
                                onPressed: () => _ctrl.finishCurrentAyahManually(continueHandsFree: true),
                                icon: const Icon(Icons.check_rounded, size: 18),
                                label: const Text('تحقّق', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                              )
                            : _dockSidePill(
                                icon: hideIcon,
                                label: hideLabel,
                                active: hideActive,
                                onTap: () => _ctrl.setHidePolicy(nextHidePolicy),
                              ),
                      ),
                    ),
                    // Center: Hero Pulsing Mic FAB (or Results button when finished)
                    if (finished)
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: p.brandAccent,
                          foregroundColor: const Color(0xFF2B1B05),
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
                        ),
                        onPressed: _ctrl.openSummary,
                        icon: const Icon(Icons.emoji_events_rounded, size: 20),
                        label: const Text('عرض النتيجة', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                      )
                    else
                      _buildHeroMicFab(red: red, hasRedNote: activeHasRed),
                    // Left (RTL end): Tarteel-style Hold-to-Peek + Tap-for-Hint pill
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: GestureDetector(
                          onLongPressStart: _ctrl.activeVerse == null ? null : (_) => _ctrl.startHoldPeek(),
                          onLongPressEnd: _ctrl.activeVerse == null ? null : (_) => _ctrl.endHoldPeek(),
                          onLongPressCancel: _ctrl.endHoldPeek,
                          child: _dockSidePill(
                            icon: _ctrl.isHoldingPeek
                                ? Icons.visibility_rounded
                                : Icons.lightbulb_outline_rounded,
                            label: _ctrl.isHoldingPeek ? 'معاينة...' : 'تلميح',
                            active: _ctrl.isHoldingPeek,
                            glow: _ctrl.suggestHintGlow,
                            onTap: _ctrl.activeVerse == null ? null : _ctrl.triggerTieredHint,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'اضغط مطوّلًا على «تلميح» لنظرة سريعة • التنبيهات مساعدة ولا تُغني عن معلّم مُجاز.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 9.6, color: p.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAudioHealthBanner() {
    final amber = TajweedColors.experimentalAmber(p);
    final icon = switch (_ctrl.audioHealthStatus) {
      AudioHealthStatus.tooFar => Icons.hearing_disabled_rounded,
      AudioHealthStatus.noisy => Icons.graphic_eq_rounded,
      AudioHealthStatus.clipping => Icons.volume_up_rounded,
      AudioHealthStatus.good => Icons.check_circle_outline_rounded,
    };
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: amber.withValues(alpha: p.isDark ? 0.18 : 0.11),
        borderRadius: AtlasRadii.mdBorder,
        border: Border.all(color: amber.withValues(alpha: 0.55)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: amber),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _ctrl.audioHealthNoticeAr ?? '',
              style: TextStyle(fontSize: 11.4, fontWeight: FontWeight.w700, color: amber),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDockedMistakeBar(CanonicalVerse verse) {
    final res = _ctrl.resultFor(verse.verseNumber);
    if (res == null || !res.isActiveNote) return const SizedBox.shrink();
    final primaryFlag = res.flags.first;
    final words = _ctrl.displayWordsFor(verse);
    final quranWord = (!primaryFlag.isWholeAyah &&
            primaryFlag.displayWordIndex >= 0 &&
            primaryFlag.displayWordIndex < words.length)
        ? words[primaryFlag.displayWordIndex]
        : null;
    final accent = TajweedColors.forFlag(p, primaryFlag);
    final green = TajweedColors.verifiedGreen(p);
    final hasWav = _ctrl.wavFor(verse.verseNumber) != null;
    final isPlayingOwn = _ctrl.replayingOwnVoice &&
        !_ctrl.isReplayingWordClip &&
        _ctrl.replayingVerse == verse.verseNumber;
    final isPlayingWordClip = _ctrl.replayingOwnVoice &&
        _ctrl.isReplayingWordClip &&
        _ctrl.replayingVerse == verse.verseNumber;
    final qariPlaying = _ctrl.isQariPlayingVerse(verse.verseNumber);
    final canRevealAyah = primaryFlag.isWholeAyah &&
        _ctrl.hidePolicy != ReciteHidePolicy.visible &&
        _ctrl.hintWordCountFor(verse.verseNumber) < words.length;
    final canPlayWordSlice = !primaryFlag.isWholeAyah &&
        primaryFlag.wordStartMs != null &&
        primaryFlag.wordEndMs != null &&
        hasWav;

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: const EdgeInsets.fromLTRB(12, 9, 10, 6),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: p.isDark ? 0.16 : 0.08),
        borderRadius: BorderRadius.circular(AtlasRadii.lg),
        border: Border.all(color: accent.withValues(alpha: 0.55), width: 1.25),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: AtlasRadii.smBorder,
            onTap: () => showReciteWordInspector(
              context: context,
              ctrl: _ctrl,
              palette: p,
              verse: verse,
              flag: primaryFlag,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.error_rounded, size: 18, color: accent),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              primaryFlag.labelAr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12.2, fontWeight: FontWeight.w800, color: accent),
                            ),
                          ),
                          if (quranWord != null) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                              decoration: BoxDecoration(
                                color: p.bgSurface.withValues(alpha: p.isDark ? 0.55 : 0.90),
                                borderRadius: AtlasRadii.pillBorder,
                                border: Border.all(color: accent.withValues(alpha: 0.42)),
                              ),
                              child: Text(
                                quranWord,
                                textDirection: TextDirection.rtl,
                                style: TextStyle(
                                  fontFamily: _ctrl.effectiveRiwaya.fontFamily,
                                  fontSize: 16.5,
                                  height: 1.4,
                                  color: p.textPrimary,
                                ),
                              ),
                            ),
                          ],
                          if (res.flags.length > 1) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: p.isDark ? 0.25 : 0.14),
                                borderRadius: AtlasRadii.pillBorder,
                              ),
                              child: Text(
                                '+${formatNum(res.flags.length - 1)} مواضع أخرى',
                                style: TextStyle(
                                  fontSize: 10.0,
                                  fontWeight: FontWeight.w800,
                                  color: accent,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_left_rounded, size: 18, color: accent.withValues(alpha: 0.8)),
                  ],
                ),
                if (primaryFlag.expectedCueAr != null || primaryFlag.heardCueAr != null) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: p.bgSurface.withValues(alpha: p.isDark ? 0.55 : 0.88),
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
                                fontSize: 10.6,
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
                                          fontFamily: _ctrl.effectiveRiwaya.fontFamily,
                                          fontSize: 15.0,
                                          height: 1.35,
                                          color: p.textPrimary,
                                        ),
                                      ),
                                    if (quranWord != null && primaryFlag.expectedCueAr != null)
                                      TextSpan(
                                        text: ' • ',
                                        style: TextStyle(fontSize: 10.6, color: p.textMuted),
                                      ),
                                    if (primaryFlag.expectedCueAr != null)
                                      TextSpan(
                                        text: primaryFlag.expectedCueAr!,
                                        style: TextStyle(
                                          fontSize: 11.2,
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
                        const SizedBox(height: 2),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'ما التقطه الميكروفون:',
                              style: TextStyle(
                                fontSize: 10.6,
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
                                  fontSize: 11.2,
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
                  const SizedBox(height: 5),
                  Padding(
                    padding: const EdgeInsets.only(right: 25),
                    child: Text(
                      primaryFlag.explanationAr!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.4,
                        height: 1.38,
                        fontWeight: FontWeight.w600,
                        color: p.textSecondary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  foregroundColor: p.textPrimary,
                ),
                onPressed: () => _ctrl.playQariForAyah(verse.verseNumber),
                icon: Icon(qariPlaying ? Icons.stop_rounded : Icons.volume_up_rounded, size: 16),
                label: Text(qariPlaying ? 'إيقاف' : 'القارئ', style: const TextStyle(fontSize: 11.4, fontWeight: FontWeight.w700)),
              ),
              if (canPlayWordSlice)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    foregroundColor: isPlayingWordClip ? accent : p.brandPrimary,
                  ),
                  onPressed: () => _ctrl.playOwnWordClip(
                    verse.verseNumber,
                    startMs: primaryFlag.wordStartMs!,
                    endMs: primaryFlag.wordEndMs!,
                  ),
                  icon: Icon(
                    isPlayingWordClip ? Icons.stop_rounded : Icons.graphic_eq_rounded,
                    size: 16,
                  ),
                  label: Text(
                    isPlayingWordClip ? 'إيقاف' : 'اسمع الكلمة',
                    style: const TextStyle(fontSize: 11.4, fontWeight: FontWeight.w700),
                  ),
                ),
              if (hasWav)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    foregroundColor: accent,
                  ),
                  onPressed: () => _ctrl.playOwnVoice(verse.verseNumber),
                  icon: Icon(isPlayingOwn ? Icons.stop_rounded : Icons.headphones_rounded, size: 16),
                  label: Text(
                    isPlayingOwn
                        ? 'إيقاف'
                        : (_ctrl.wavDurationSeconds(verse.verseNumber) != null
                            ? 'تسجيلك (${formatNum(_ctrl.wavDurationSeconds(verse.verseNumber)!)}ث)'
                            : 'تسجيلك'),
                    style: const TextStyle(fontSize: 11.4, fontWeight: FontWeight.w700),
                  ),
                ),
              if (canRevealAyah)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    foregroundColor: p.brandPrimary,
                  ),
                  onPressed: () => _ctrl.revealEntireAyah(verse.verseNumber),
                  icon: const Icon(Icons.visibility_rounded, size: 15),
                  label: const Text('اكشف الآية', style: TextStyle(fontSize: 11.4, fontWeight: FontWeight.w700)),
                ),
              if (_ctrl.hasMidAyahResume)
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    foregroundColor: p.textSecondary,
                  ),
                  onPressed: () => _ctrl.restartAyahFromBeginning(verse.verseNumber),
                  child: const Text('من أول الآية', style: TextStyle(fontSize: 11.2, fontWeight: FontWeight.w700)),
                ),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  foregroundColor: green,
                ),
                onPressed: () => _ctrl.dismissAyahNote(verse.verseNumber),
                child: const Text('تلاوتي صحيحة', style: TextStyle(fontSize: 11.2, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLiveWaveformBars({required Color color}) {
    return ValueListenableBuilder<List<double>>(
      valueListenable: _ctrl.waveformNotifier,
      builder: (_, bars, _) {
        final start = bars.length > 9 ? bars.length - 9 : 0;
        return SizedBox(
          height: 16,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              for (var i = start; i < bars.length; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 90),
                  width: 2.6,
                  height: (3.0 + bars[i] * 12.0).clamp(3.0, 15.0),
                  margin: const EdgeInsets.symmetric(horizontal: 1.0),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.45 + bars[i] * 0.55),
                    borderRadius: AtlasRadii.pillBorder,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _dockSidePill({
    required IconData icon,
    required String label,
    VoidCallback? onTap,
    bool active = false,
    bool glow = false,
  }) {
    final fg = glow
        ? p.brandAccent
        : (active ? p.brandPrimaryText : p.textSecondary);
    final bg = active
        ? p.brandPrimary
        : (glow ? p.brandAccent.withValues(alpha: 0.14) : p.bgElevated);
    final border = glow
        ? p.brandAccent
        : (active ? p.brandPrimary : p.borderSubtle);

    return InkWell(
      borderRadius: AtlasRadii.pillBorder,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: AtlasRadii.pillBorder,
          border: Border.all(color: border, width: glow ? 1.5 : 1.0),
          boxShadow: glow
              ? [BoxShadow(color: p.brandAccent.withValues(alpha: 0.35), blurRadius: 10)]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 17, color: fg),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeroMicFab({required Color red, required bool hasRedNote}) {
    final listening = _ctrl.isListening;
    final evaluating = _ctrl.isEvaluating;

    final circleColor = listening
        ? red
        : (evaluating ? p.brandPrimary.withValues(alpha: 0.88) : p.brandPrimary);
    final ringColor = listening
        ? red.withValues(alpha: 0.22)
        : (evaluating
            ? p.brandPrimary.withValues(alpha: 0.16)
            : (hasRedNote ? red.withValues(alpha: 0.30) : Colors.transparent));

    return Semantics(
      button: true,
      label: listening ? 'إيقاف التسميع' : (evaluating ? 'جارٍ التحقّق' : 'ابدأ التسميع'),
      child: GestureDetector(
        onTap: evaluating ? null : _ctrl.toggleListen,
        child: SizedBox(
          width: 78,
          height: 78,
          child: Stack(
            alignment: Alignment.center,
            children: [
              ValueListenableBuilder<double>(
                valueListenable: _ctrl.micLevelNotifier,
                builder: (_, level, _) {
                  final haloScale = listening
                      ? (1.0 + (level * 0.26).clamp(0.06, 0.26))
                      : (evaluating ? 1.08 : 1.0);
                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 140),
                    width: 64 * haloScale,
                    height: 64 * haloScale,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: ringColor,
                    ),
                  );
                },
              ),
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 62,
                height: 62,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: circleColor,
                  border: hasRedNote && !listening && !evaluating
                      ? Border.all(color: red, width: 2.0)
                      : null,
                  boxShadow: [
                    BoxShadow(
                      color: (listening ? red : p.brandPrimary).withValues(alpha: 0.24),
                      blurRadius: listening ? 18 : 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 150),
                  child: evaluating
                      ? Icon(
                          Icons.graphic_eq_rounded,
                          key: const ValueKey('mic-eval'),
                          size: 27,
                          color: p.brandPrimaryText.withValues(alpha: 0.92),
                        )
                      : Icon(
                          listening ? Icons.stop_rounded : Icons.mic_rounded,
                          key: ValueKey(listening ? 'mic-stop' : 'mic-idle'),
                          size: listening ? 30 : 29,
                          color: listening ? Colors.white : p.brandPrimaryText,
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---- Modals: Clean Learner-Focused Settings & Unified Picker ----

  Future<void> _openReciteOptionsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: p.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AtlasRadii.xl)),
      ),
      builder: (ctx) => ListenableBuilder(
        listenable: _ctrl,
        builder: (_, _) => Directionality(
          textDirection: TextDirection.rtl,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: p.borderSubtle,
                      borderRadius: AtlasRadii.pillBorder,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'إعدادات التسميع',
                  style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 16.5),
                ),
                const SizedBox(height: 14),
                Text('عرض التسميع', style: AtlasTypography.caption(p.textSecondary)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (final s in ReciteCanvasStyle.values)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(
                            left: s == ReciteCanvasStyle.singleFocus ? 0 : 6,
                          ),
                          child: _optionButton(
                            s.labelAr,
                            _ctrl.canvasStyle == s,
                            () => _ctrl.setCanvasStyle(s),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text('حجم خط المصحف', style: AtlasTypography.caption(p.textSecondary)),
                    const Spacer(),
                    Text(
                      '${formatNum((_ctrl.mushafFontScale * 100).round())}%',
                      style: TextStyle(fontSize: 11.2, fontWeight: FontWeight.w700, color: p.brandAccent),
                    ),
                  ],
                ),
                Slider(
                  min: 0.85,
                  max: 1.35,
                  divisions: 10,
                  value: _ctrl.mushafFontScale,
                  activeColor: p.brandAccent,
                  onChanged: _ctrl.setMushafFontScale,
                ),
                const SizedBox(height: 6),
                Text('إظهار نص الآية', style: AtlasTypography.caption(p.textSecondary)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final h in ReciteHidePolicy.values)
                      _chip(h.labelAr, _ctrl.hidePolicy == h, () => _ctrl.setHidePolicy(h)),
                  ],
                ),
                if (!_ctrl.isSelfReciteMode) ...[
                  const SizedBox(height: 14),
                  Text('حساسية الفحص', style: AtlasTypography.caption(p.textSecondary)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _chip('دقّة عالية (أقل أخطاء وهمية)', _ctrl.tajweedPreset == 'strict',
                          () => _ctrl.setTajweedPreset('strict')),
                      _chip('متوازن', _ctrl.tajweedPreset == 'balanced',
                          () => _ctrl.setTajweedPreset('balanced')),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    '«دقّة عالية» هو الإعداد الموصى به لتقليل التنبيهات الوهمية على صوت الهاتف.',
                    style: AtlasTypography.caption(p.textMuted),
                  ),
                  const SizedBox(height: 14),
                  Text('سرعة الفحص بعد التوقّف', style: AtlasTypography.caption(p.textSecondary)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final r in ReciteRhythm.values)
                        _chip(r.labelAr, _ctrl.rhythm == r, () => _ctrl.setRhythm(r)),
                    ],
                  ),
                  const Divider(height: 22),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('التعرّف التلقائي على الآية',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                    subtitle: const Text('ينتقل تلقائيًا إلى الآية التي تتلوها من أي سورة',
                        style: TextStyle(fontSize: 11)),
                    value: _ctrl.autoDetectAyah,
                    onChanged: _ctrl.setAutoDetectAyah,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('اهتزاز لطيف عند الملاحظة',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                    subtitle: const Text('تنبيه بالاهتزاز عند رصد ملاحظة في التلاوة',
                        style: TextStyle(fontSize: 11)),
                    value: _ctrl.hapticOnMistake,
                    onChanged: _ctrl.setHapticOnMistake,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('تثبيت تلقائي عند الوقف (كلمة بكلمة)',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                    subtitle: const Text('يثبّت الكلمات الصحيحة فورًا عند التوقّف دون إعادة الآية من البداية',
                        style: TextStyle(fontSize: 11)),
                    value: _ctrl.longAyahCheckpoints,
                    onChanged: _ctrl.setLongAyahCheckpoints,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('استمرار الميكروفون بعد الخطأ',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                    subtitle: const Text('إعادة التلاوة مباشرة دون الضغط على الزر مجددًا',
                        style: TextStyle(fontSize: 11)),
                    value: _ctrl.handsFreeOnMistake,
                    onChanged: _ctrl.setHandsFreeOnMistake,
                  ),
                  if (kDebugMode)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('عرض النص الصوتي المسموع (تجريبي)',
                          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                      subtitle: const Text('إظهار التفريغ الصوتي الخام أثناء التلاوة',
                          style: TextStyle(fontSize: 11)),
                      value: _ctrl.showLiveMirror,
                      onChanged: _ctrl.setShowLiveMirror,
                    ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('دليل أحكام الآية',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                    subtitle: const Text('يعرض المدود والقلقلة والغنّة للتعلّم فقط',
                        style: TextStyle(fontSize: 11)),
                    value: _ctrl.showTajweedGuide,
                    onChanged: _ctrl.setShowTajweedGuide,
                  ),
                ],
                if (_ctrl.hasResumeProgress) ...[
                  if (_ctrl.isSelfReciteMode) const Divider(height: 22),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.replay_rounded, color: TajweedColors.mistakeRed(p)),
                    title: const Text('البدء من الآية الأولى',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                    onTap: () {
                      Navigator.pop(ctx);
                      _ctrl.resetSession();
                    },
                  ),
                ],
                if (!_ctrl.isSelfReciteMode)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.volunteer_activism_outlined, color: p.brandAccent),
                    title: const Text('إعدادات مشاركة التلاوات',
                        style: TextStyle(fontSize: 13.5)),
                    onTap: () {
                      Navigator.pop(ctx);
                      unawaited(_ctrl.openSharingSettings());
                    },
                  ),
                if (kDebugMode && !_ctrl.isSelfReciteMode)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.graphic_eq_rounded, color: p.textMuted),
                    title: const Text('تشغيل عيّنة صوتية (debug)',
                        style: TextStyle(fontSize: 12.5)),
                    onTap: () {
                      Navigator.pop(ctx);
                      unawaited(_ctrl.runSampleClip());
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openRecitePickerSheet({required int initialTab}) async {
    final catalog = widget.vm.surahCatalog;
    final branches = _ctrl.currentSpec.branches;
    final all = _ctrl.allVerses;
    var activeTab = initialTab.clamp(0, 2);
    var query = '';
    var startV = all.isEmpty
        ? 1
        : _ctrl.customStartVerse.clamp(all.first.verseNumber, all.last.verseNumber);
    var endV = all.isEmpty ? 1 : _ctrl.customEndVerse.clamp(startV, all.last.verseNumber);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: p.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AtlasRadii.xl)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final normQ = normalizeArabicForSearch(query);
          final surahList = normQ.isEmpty
              ? catalog
              : catalog.where((s) {
                  return normalizeArabicForSearch(s.nameAr).contains(normQ) ||
                      '${s.surahNumber}'.contains(normQ);
                }).toList();

          Widget tabPill(int idx, String label, IconData icon) {
            final selected = activeTab == idx;
            return Expanded(
              child: InkWell(
                borderRadius: AtlasRadii.pillBorder,
                onTap: () => setSheetState(() => activeTab = idx),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: selected ? p.brandPrimary : Colors.transparent,
                    borderRadius: AtlasRadii.pillBorder,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        icon,
                        size: 15,
                        color: selected ? p.brandPrimaryText : p.textSecondary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w800,
                          color: selected ? p.brandPrimaryText : p.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          return Directionality(
            textDirection: TextDirection.rtl,
            child: DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.72,
              minChildSize: 0.45,
              maxChildSize: 0.92,
              builder: (_, sc) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 10),
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: p.borderSubtle,
                        borderRadius: AtlasRadii.pillBorder,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'اختيار السورة أو المقطع أو النطاق',
                          style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 16),
                        ),
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: p.bgElevated,
                            borderRadius: AtlasRadii.pillBorder,
                            border: Border.all(color: p.borderSubtle),
                          ),
                          child: Row(
                            children: [
                              tabPill(0, 'السورة', Icons.menu_book_rounded),
                              tabPill(1, 'المقطع', Icons.account_tree_rounded),
                              tabPill(2, 'نطاق آيات', Icons.tune_rounded),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: p.borderSubtle),
                  if (activeTab == 0) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                      child: TextField(
                        onChanged: (v) => setSheetState(() => query = v),
                        textDirection: TextDirection.rtl,
                        decoration: InputDecoration(
                          hintText: 'ابحث باسم السورة أو رقمها...',
                          prefixIcon: Icon(Icons.search_rounded, color: p.brandPrimary, size: 20),
                          filled: true,
                          fillColor: p.bgElevated,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
                          border: OutlineInputBorder(
                            borderRadius: AtlasRadii.mdBorder,
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView.separated(
                        controller: sc,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        itemCount: surahList.length,
                        separatorBuilder: (_, _) =>
                            Divider(height: 1, indent: 52, color: p.borderSubtle.withValues(alpha: 0.6)),
                        itemBuilder: (_, idx) {
                          final entry = surahList[idx];
                          final selected = entry.surahNumber == _ctrl.currentSpec.surahNumber;
                          final vCount = entry.verseCountFor(_ctrl.effectiveRiwaya);
                          final revLabel = entry.revelationPlace == 'makki' ? 'مكية' : 'مدنية';
                          return ListTile(
                            shape: RoundedRectangleBorder(borderRadius: AtlasRadii.mdBorder),
                            tileColor: selected ? p.swatch(ThematicColorKey.deepGold).fill : null,
                            leading: Container(
                              width: 34,
                              height: 34,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: selected ? p.brandPrimary : p.bgElevated,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                formatNum(entry.surahNumber),
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: selected ? p.brandPrimaryText : p.brandPrimary,
                                ),
                              ),
                            ),
                            title: Text(
                              entry.nameAr,
                              style: AtlasTypography.body(
                                p.textPrimary,
                                size: 14.5,
                                weight: selected ? FontWeight.w800 : FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${formatNum(vCount)} آية • $revLabel',
                              style: AtlasTypography.caption(p.textMuted),
                            ),
                            trailing: selected
                                ? Icon(Icons.check_circle_rounded, color: p.brandAccent, size: 20)
                                : null,
                            onTap: () {
                              Navigator.pop(ctx);
                              if (entry.surahNumber != _ctrl.currentSpec.surahNumber) {
                                unawaited(_ctrl.switchSurah(entry));
                              }
                            },
                          );
                        },
                      ),
                    ),
                  ] else if (activeTab == 1) ...[
                    Expanded(
                      child: ListView(
                        controller: sc,
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 20),
                        children: [
                          _scopeCard(
                            badge: 'أي',
                            title: 'اقرأ من أي موضع (تعرّف تلقائي)',
                            subtitle: 'ابدأ التلاوة من أي آية في القرآن وسأنتقل إليها تلقائيًا',
                            selected: _ctrl.isReciteAnywhereWaiting,
                            onTap: () {
                              Navigator.pop(ctx);
                              unawaited(_ctrl.enterReciteAnywhereMode());
                            },
                          ),
                          if (widget.vm.mistakeVersesInSurah(_ctrl.currentSpec.surahNumber).isNotEmpty)
                            _scopeCard(
                              badge: '!',
                              title: 'مواضع أخطائي السابقة',
                              subtitle:
                                  '${formatNum(widget.vm.mistakeVersesInSurah(_ctrl.currentSpec.surahNumber).length)} آية للمراجعة المركّزة',
                              selected: _ctrl.scopeKind == ReciteScopeKind.retryNoted,
                              onTap: () {
                                Navigator.pop(ctx);
                                unawaited(_ctrl.practiceSavedMistakes());
                              },
                            ),
                          _scopeCard(
                            badge: 'كل',
                            title: 'السورة كاملة — ${_ctrl.currentSpec.nameAr}',
                            subtitle: '${formatNum(all.length)} آية',
                            selected: _ctrl.scopeKind == ReciteScopeKind.fullSurah,
                            onTap: () {
                              Navigator.pop(ctx);
                              unawaited(_ctrl.selectBranch(null));
                            },
                          ),
                          for (var i = 0; i < branches.length; i++)
                            Builder(builder: (_) {
                              final br = branches[i];
                              final range = _ctrl.effectiveRiwaya == QuranRiwaya.hafs
                                  ? br.hafsRange
                                  : br.warshRange;
                              final count = (range.$2 - range.$1 + 1).clamp(1, 999);
                              final title = br.titleAr.trim().isNotEmpty
                                  ? br.titleAr.trim()
                                  : 'مقطع ${formatNum(i + 1)}';
                              return _scopeCard(
                                badge: formatNum(i + 1),
                                title: title,
                                subtitle:
                                    'آيات ${formatNum(range.$1)}–${formatNum(range.$2)} • ${formatNum(count)} آية',
                                selected: _ctrl.scopeKind == ReciteScopeKind.branch &&
                                    _ctrl.selectedBranchIdx == i,
                                onTap: () {
                                  Navigator.pop(ctx);
                                  unawaited(_ctrl.selectBranch(i));
                                },
                              );
                            }),
                        ],
                      ),
                    ),
                  ] else ...[
                    Expanded(
                      child: SingleChildScrollView(
                        controller: sc,
                        padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
                        child: all.isEmpty
                            ? const SizedBox.shrink()
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    'اختيار سريع — ${_ctrl.currentSpec.nameAr}',
                                    style: AtlasTypography.caption(p.textSecondary),
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      _chip('أول ٥ آيات', startV == all.first.verseNumber &&
                                          endV == (all.first.verseNumber + 4).clamp(all.first.verseNumber, all.last.verseNumber), () {
                                        setSheetState(() {
                                          startV = all.first.verseNumber;
                                          endV = (startV + 4).clamp(startV, all.last.verseNumber);
                                        });
                                      }),
                                      _chip('أول ١٠ آيات', startV == all.first.verseNumber &&
                                          endV == (all.first.verseNumber + 9).clamp(all.first.verseNumber, all.last.verseNumber), () {
                                        setSheetState(() {
                                          startV = all.first.verseNumber;
                                          endV = (startV + 9).clamp(startV, all.last.verseNumber);
                                        });
                                      }),
                                      _chip('آخر ٥ آيات', endV == all.last.verseNumber &&
                                          startV == (all.last.verseNumber - 4).clamp(all.first.verseNumber, all.last.verseNumber), () {
                                        setSheetState(() {
                                          endV = all.last.verseNumber;
                                          startV = (endV - 4).clamp(all.first.verseNumber, endV);
                                        });
                                      }),
                                      _chip('السورة كاملة',
                                          startV == all.first.verseNumber && endV == all.last.verseNumber,
                                          () {
                                        setSheetState(() {
                                          startV = all.first.verseNumber;
                                          endV = all.last.verseNumber;
                                        });
                                      }),
                                    ],
                                  ),
                                  const SizedBox(height: 18),
                                  Container(
                                    padding: const EdgeInsets.all(14),
                                    decoration: BoxDecoration(
                                      color: p.bgElevated.withValues(alpha: p.isDark ? 0.55 : 0.78),
                                      borderRadius: BorderRadius.circular(AtlasRadii.lg),
                                      border: Border.all(color: p.borderSubtle),
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text('من آية', style: AtlasTypography.caption(p.textMuted)),
                                              DropdownButton<int>(
                                                isExpanded: true,
                                                value: startV,
                                                items: [
                                                  for (final v in all)
                                                    DropdownMenuItem(
                                                      value: v.verseNumber,
                                                      child: Text('آية ${formatNum(v.verseNumber)}'),
                                                    ),
                                                ],
                                                onChanged: (val) {
                                                  if (val == null) return;
                                                  setSheetState(() {
                                                    startV = val;
                                                    if (endV < startV) endV = startV;
                                                  });
                                                },
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 16),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text('إلى آية', style: AtlasTypography.caption(p.textMuted)),
                                              DropdownButton<int>(
                                                isExpanded: true,
                                                value: endV,
                                                items: [
                                                  for (final v in all)
                                                    if (v.verseNumber >= startV)
                                                      DropdownMenuItem(
                                                        value: v.verseNumber,
                                                        child: Text('آية ${formatNum(v.verseNumber)}'),
                                                      ),
                                                ],
                                                onChanged: (val) {
                                                  if (val != null) setSheetState(() => endV = val);
                                                },
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    'سيتم تسميع ${formatNum(endV - startV + 1)} آية (من ${formatNum(startV)} إلى ${formatNum(endV)})',
                                    textAlign: TextAlign.center,
                                    style: AtlasTypography.caption(p.textSecondary),
                                  ),
                                  const SizedBox(height: 16),
                                  FilledButton.icon(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: p.brandPrimary,
                                      foregroundColor: p.brandPrimaryText,
                                      minimumSize: const Size.fromHeight(48),
                                      shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
                                    ),
                                    onPressed: () {
                                      Navigator.pop(ctx);
                                      unawaited(_ctrl.selectCustomRange(startV, endV));
                                    },
                                    icon: const Icon(Icons.check_rounded, size: 19),
                                    label: const Text(
                                      'تطبيق النطاق',
                                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _scopeCard({
    required String badge,
    required String title,
    required String subtitle,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: AtlasRadii.mdBorder,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: selected
                ? p.brandPrimary.withValues(alpha: p.isDark ? 0.22 : 0.08)
                : p.bgElevated.withValues(alpha: p.isDark ? 0.45 : 0.65),
            borderRadius: AtlasRadii.mdBorder,
            border: Border.all(
              color: selected ? p.brandPrimary.withValues(alpha: 0.65) : p.borderSubtle,
              width: selected ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: selected ? p.brandPrimary : p.bgSurface,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  badge,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: selected ? p.brandPrimaryText : p.brandPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: selected ? FontWeight.w800 : FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: AtlasTypography.caption(p.textMuted).copyWith(fontSize: 11.2),
                    ),
                  ],
                ),
              ),
              if (selected)
                Icon(Icons.check_circle_rounded, color: p.brandAccent, size: 20),
            ],
          ),
        ),
      ),
    );
  }

  // ---- Small reusable helpers ----

  Widget _chip(String label, bool active, VoidCallback onTap) {
    return InkWell(
      borderRadius: AtlasRadii.pillBorder,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active ? p.brandPrimary : p.bgElevated,
          borderRadius: AtlasRadii.pillBorder,
          border: Border.all(color: active ? p.brandPrimary : p.borderSubtle),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.4,
            fontWeight: FontWeight.w700,
            color: active ? p.brandPrimaryText : p.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _optionButton(String label, bool active, VoidCallback onTap) {
    return InkWell(
      borderRadius: AtlasRadii.mdBorder,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? p.brandPrimary : p.bgElevated,
          borderRadius: AtlasRadii.mdBorder,
          border: Border.all(color: active ? p.brandPrimary : p.borderSubtle),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: active ? p.brandPrimaryText : p.textSecondary,
          ),
        ),
      ),
    );
  }
}
