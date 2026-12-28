import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/fsrs_and_recall.dart';
import '../../core/design_system/atlas_tokens.dart';
import '../../core/design_system/atlas_typography.dart';
import '../../core/theme.dart';
import '../../core/widgets/immersive_quran_player.dart';
import '../app_shell/view_models/app_view_model.dart';
import 'recite_ayah_stage.dart';
import 'recite_controller.dart';
import 'recite_models.dart';
import 'recite_summary_view.dart';
import 'recite_word_inspector_sheet.dart';

/// Opens the redesigned, calm, trust-first `تسميع` (recitation) sheet.
///
/// - **Hafs:** Powered by Quran Lab's `TajweedFormer V4` with `تسميع الحفظ`
///   (validated `word` `strict` check, ~2% FAR even on phone mics) and **Smooth
///   Non-Blocking Flow** as default, plus optional `تدقيق التلاوة` and
///   `توقّف عند الملاحظة`.
/// - **Warsh / Qalun:** Offers an instant **zero-download Self-Recite Mode**
///   (canonical hidden words + verified Qari audio + FSRS self-rating) or
///   explicit opt-in switch to Hafs (`CD-02`).
Future<void> showReciteSheet({
  required BuildContext context,
  required AppViewModel vm,
  required AtlasPalette palette,
  int? initialBranchIndex,
  SurahTreeSpec? spec,
  List<CanonicalVerse>? verses,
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
  });

  final AppViewModel vm;
  final AtlasPalette palette;
  final int? initialBranchIndex;
  final SurahTreeSpec? specOverride;
  final List<CanonicalVerse>? versesOverride;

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
    );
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
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollCtrl.hasClients) {
          _scrollCtrl.jumpTo(0);
        }
      });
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

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_ctrl, widget.vm]),
      builder: (context, _) => Directionality(
        textDirection: TextDirection.rtl,
        child: SizedBox(
          height: mq.size.height * 0.90,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 10),
              Center(
                child: Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: p.borderSubtle,
                    borderRadius: AtlasRadii.pillBorder,
                  ),
                ),
              ),
              _buildHeader(),
              Divider(height: 1, color: p.borderSubtle),
              if (_ctrl.inlineNoticeAr != null)
                Container(
                  margin: const EdgeInsets.fromLTRB(12, 6, 12, 2),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: (p.isDark ? const Color(0xFFF07167) : const Color(0xFFB92B27))
                        .withValues(alpha: p.isDark ? 0.16 : 0.10),
                    borderRadius: AtlasRadii.mdBorder,
                    border: Border.all(
                      color: (p.isDark ? const Color(0xFFF07167) : const Color(0xFFB92B27))
                          .withValues(alpha: 0.55),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: p.isDark ? const Color(0xFFF07167) : const Color(0xFFB92B27),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _ctrl.inlineNoticeAr!,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.2,
                            fontWeight: FontWeight.w700,
                            color: p.isDark ? const Color(0xFFF07167) : const Color(0xFFB92B27),
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: _ctrl.dismissInlineNotice,
                        icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
                      ),
                    ],
                  ),
                ),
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

  // ---- Header ----

  Widget _buildHeader() {
    final subtitle = _ctrl.isSelfReciteMode
        ? '${_ctrl.effectiveRiwaya.shortLabelAr} • تسميع ذاتي (بدون تحميل)'
        : '${_ctrl.effectiveRiwaya.shortLabelAr} • ${_ctrl.mode.labelAr}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: p.brandAccent.withValues(alpha: p.isDark ? 0.16 : 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              _ctrl.isSelfReciteMode ? Icons.menu_book_rounded : Icons.mic_rounded,
              color: p.brandAccent,
              size: 20,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: InkWell(
              borderRadius: AtlasRadii.mdBorder,
              onTap: _ctrl.switchingSurah ? null : _openSurahPicker,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            _ctrl.currentSpec.nameAr,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 16.5),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(Icons.keyboard_arrow_down_rounded, size: 19, color: p.brandAccent),
                      ],
                    ),
                    Text(subtitle, style: AtlasTypography.caption(p.textMuted)),
                  ],
                ),
              ),
            ),
          ),
          if (_ctrl.stage == ReciteStage.ready)
            IconButton(
              tooltip: 'خيارات التسميع',
              onPressed: _openReciteOptionsSheet,
              icon: Icon(Icons.tune_rounded, color: p.textSecondary, size: 21),
            ),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: Icon(Icons.close_rounded, color: p.textMuted),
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
            const Icon(Icons.error_outline_rounded, size: 42, color: Color(0xFFC04A3F)),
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

  // ---- Main Stage ----

  Widget _buildStage() {
    final branches = _ctrl.currentSpec.branches;
    final verses = _ctrl.activeVerses;
    final green = p.isDark ? const Color(0xFF7FD1AE) : const Color(0xFF1E6B4B);
    final amber = p.isDark ? const Color(0xFFE6B566) : const Color(0xFFB56E18);

    return Column(
      children: [
        // Range selector row (Branch / Custom Range / Full Surah)
        SizedBox(
          height: 42,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            children: [
              _chip(
                'السورة كاملة',
                _ctrl.scopeKind == ReciteScopeKind.fullSurah,
                () => _ctrl.selectBranch(null),
              ),
              const SizedBox(width: 6),
              _chip(
                _ctrl.scopeKind == ReciteScopeKind.customRange
                    ? 'آيات ${formatNum(_ctrl.customStartVerse)}–${formatNum(_ctrl.customEndVerse)}'
                    : 'نطاق مخصّص',
                _ctrl.scopeKind == ReciteScopeKind.customRange,
                _openCustomRangeDialog,
              ),
              for (var i = 0; i < branches.length; i++) ...[
                const SizedBox(width: 6),
                _chip(
                  'مقطع ${formatNum(i + 1)}',
                  _ctrl.scopeKind == ReciteScopeKind.branch && _ctrl.selectedBranchIdx == i,
                  () => _ctrl.selectBranch(i),
                ),
              ],
            ],
          ),
        ),
        // Compact Mode selector (Hafs only)
        if (!_ctrl.isSelfReciteMode && !_ctrl.showResults)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
            child: Row(
              children: [
                for (final m in ReciteMode.values) ...[
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(left: m == ReciteMode.free ? 0 : 6),
                      child: InkWell(
                        borderRadius: AtlasRadii.pillBorder,
                        onTap: _ctrl.isListening ? null : () => _ctrl.setMode(m),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          height: 30,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _ctrl.mode == m ? p.brandPrimary : p.bgElevated,
                            borderRadius: AtlasRadii.pillBorder,
                            border: Border.all(
                              color: _ctrl.mode == m ? p.brandPrimary : p.borderSubtle,
                            ),
                          ),
                          child: Text(
                            m.labelAr,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: _ctrl.mode == m ? p.brandPrimaryText : p.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        // Compact stats + visibility toggle
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: p.bgElevated.withValues(alpha: p.isDark ? 0.50 : 0.70),
            borderRadius: AtlasRadii.mdBorder,
            border: Border.all(color: p.borderSubtle),
          ),
          child: Row(
            children: [
              _statBadge('الآية', '${formatNum(_ctrl.activeIdx + 1)}/${formatNum(verses.length)}', p.brandAccent),
              const SizedBox(width: 12),
              _statBadge('متقنة', formatNum(_ctrl.completedCount), green),
              const SizedBox(width: 10),
              _statBadge('للمراجعة', formatNum(_ctrl.activeNotedCount), amber),
              const Spacer(),
              InkWell(
                borderRadius: AtlasRadii.pillBorder,
                onTap: () {
                  final next = switch (_ctrl.hidePolicy) {
                    ReciteHidePolicy.revealSettled => ReciteHidePolicy.fullyHidden,
                    ReciteHidePolicy.fullyHidden => ReciteHidePolicy.visible,
                    ReciteHidePolicy.visible => ReciteHidePolicy.revealSettled,
                  };
                  _ctrl.setHidePolicy(next);
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: _ctrl.hidePolicy == ReciteHidePolicy.visible ? p.bgSurface : p.brandPrimary,
                    borderRadius: AtlasRadii.pillBorder,
                    border: Border.all(
                      color: _ctrl.hidePolicy == ReciteHidePolicy.visible
                          ? p.borderSubtle
                          : p.brandPrimary,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _ctrl.hidePolicy == ReciteHidePolicy.visible
                            ? Icons.visibility_rounded
                            : Icons.visibility_off_rounded,
                        size: 13.5,
                        color: _ctrl.hidePolicy == ReciteHidePolicy.visible
                            ? p.textSecondary
                            : p.brandPrimaryText,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _ctrl.hidePolicy.labelAr,
                        style: TextStyle(
                          fontSize: 10.8,
                          fontWeight: FontWeight.w700,
                          color: _ctrl.hidePolicy == ReciteHidePolicy.visible
                              ? p.textSecondary
                              : p.brandPrimaryText,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        // Unmistakable banner if reference pack or calibration is unavailable.
        if (_ctrl.judgeUnavailableReasonAr != null && !_ctrl.showResults)
          Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 4),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: amber.withValues(alpha: p.isDark ? 0.16 : 0.12),
              borderRadius: AtlasRadii.mdBorder,
              border: Border.all(color: amber.withValues(alpha: 0.65)),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: amber),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _ctrl.judgeUnavailableReasonAr!,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: amber),
                  ),
                ),
                const SizedBox(width: 6),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: amber,
                  ),
                  onPressed: _ctrl.retryDownloadReference,
                  child: const Text('تحميل المرجع', style: TextStyle(fontSize: 11.2, fontWeight: FontWeight.w800)),
                ),
              ],
            ),
          ),
        // Body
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
                ),
        ),
        // Optional diagnostics box
        if (_ctrl.showDiagnostics && _ctrl.diagJson != null && !_ctrl.showResults)
          Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 4),
            padding: const EdgeInsets.all(8),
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
              style: TextStyle(fontSize: 9.2, color: p.textMuted, fontFamily: 'monospace'),
            ),
          ),
        // Persistent Quran Audio Dock inside Tasmee'a (always lets you pause/stop/skip!)
        if (widget.vm.playingVerse != null)
          QuranMiniPlayerDock(vm: widget.vm, palette: p),
        // Calm live acoustic status bar (or optional raw phonetics)
        if (!_ctrl.showResults && !_ctrl.isSelfReciteMode) _buildLiveBar(),
        // Bottom controls
        if (!_ctrl.showResults) _buildBottomControls(),
      ],
    );
  }

  Widget _buildLiveBar() {
    final green = p.isDark ? const Color(0xFF7FD1AE) : const Color(0xFF1E6B4B);
    final red = p.isDark ? const Color(0xFFF07167) : const Color(0xFFB92B27);
    final hasLiveMirror = (_ctrl.showLiveMirror || _ctrl.showRawPhonetics) &&
        _ctrl.isListening &&
        (_ctrl.settledArabic.isNotEmpty || _ctrl.tailArabic.isNotEmpty);
    final statusColor = _ctrl.isSpeaking
        ? green
        : (_ctrl.isListening || _ctrl.isEvaluating)
            ? p.brandAccent
            : _ctrl.pausedOnNote
                ? red
                : p.textMuted;
    final statusText = _ctrl.isEvaluating
        ? 'جارٍ الفحص السريع...'
        : _ctrl.isSpeaking
            ? 'أسمع صوتك الآن...'
            : _ctrl.pausedOnNote
                ? 'توقّفت عند الخطأ — أعد الآية للمتابعة'
                : _ctrl.isPaused
                    ? 'توقّف مؤقت — تقدّمك محفوظ'
                    : _ctrl.isListening
                        ? 'الميكروفون جاهز...'
                        : (_ctrl.calmHintAr ?? 'اضغط «ابدأ التسميع» وتلُ بهدوء');

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 2, 12, 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: p.bgElevated.withValues(alpha: p.isDark ? 0.65 : 0.86),
        borderRadius: AtlasRadii.mdBorder,
        border: Border.all(
          color: _ctrl.isSpeaking ? green.withValues(alpha: 0.55) : p.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                width: 8,
                height: 8,
                decoration: BoxDecoration(shape: BoxShape.circle, color: statusColor),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  _ctrl.calmHintAr != null && _ctrl.isListening ? _ctrl.calmHintAr! : statusText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.4, fontWeight: FontWeight.w700, color: statusColor),
                ),
              ),
              if (_ctrl.isListening) ...[
                const SizedBox(width: 8),
                SizedBox(
                  width: 54,
                  height: 5,
                  child: ClipRRect(
                    borderRadius: AtlasRadii.pillBorder,
                    child: LinearProgressIndicator(
                      value: _ctrl.micLevel.clamp(0.05, 1.0),
                      backgroundColor: p.borderSubtle,
                      valueColor: AlwaysStoppedAnimation(
                        _ctrl.micLevel > 0.85 ? const Color(0xFFC04A3F) : green,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (_ctrl.showMidAyahRescue && _ctrl.isListening && _ctrl.activeVerse != null) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: _ctrl.triggerTieredHint,
                    icon: const Icon(Icons.lightbulb_outline_rounded, size: 15),
                    label: const Text('أعطني تلميحًا', style: TextStyle(fontSize: 11.5)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: () => _ctrl.playQariForAyah(_ctrl.activeVerse!.verseNumber),
                    icon: const Icon(Icons.volume_up_rounded, size: 15),
                    label: const Text('استمع للقارئ', style: TextStyle(fontSize: 11.5)),
                  ),
                ),
              ],
            ),
          ],
          if (hasLiveMirror) ...[
            const SizedBox(height: 6),
            Text.rich(
              TextSpan(
                children: [
                  if (_ctrl.settledArabic.isNotEmpty)
                    TextSpan(
                      text: _ctrl.settledArabic,
                      style: TextStyle(
                        fontSize: 13.8,
                        height: 1.48,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                  if (_ctrl.settledArabic.isNotEmpty && _ctrl.tailArabic.isNotEmpty)
                    const TextSpan(text: ' '),
                  if (_ctrl.tailArabic.isNotEmpty)
                    TextSpan(
                      text: _ctrl.tailArabic,
                      style: TextStyle(fontSize: 13.8, height: 1.48, color: p.textMuted),
                    ),
                ],
              ),
              textDirection: TextDirection.rtl,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBottomControls() {
    if (_ctrl.isSelfReciteMode) {
      final verse = _ctrl.activeVerse;
      return Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
        decoration: BoxDecoration(
          color: p.bgSurface,
          border: Border(top: BorderSide(color: p.borderSubtle)),
        ),
        child: Row(
          children: [
            IconButton.outlined(
              onPressed: _ctrl.activeVerse == null ? null : _ctrl.triggerTieredHint,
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
    final hasNext = _ctrl.activeIdx + 1 < _ctrl.activeVerses.length;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      decoration: BoxDecoration(
        color: p.bgSurface,
        border: Border(top: BorderSide(color: p.borderSubtle)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton.outlined(
                onPressed: _ctrl.resetSession,
                tooltip: 'إعادة الجلسة',
                icon: const Icon(Icons.replay_rounded, size: 20),
              ),
              const SizedBox(width: 6),
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                decoration: BoxDecoration(
                  borderRadius: AtlasRadii.pillBorder,
                  boxShadow: _ctrl.suggestHintGlow
                      ? [
                          BoxShadow(
                            color: p.brandAccent.withValues(alpha: 0.45),
                            blurRadius: 10,
                          ),
                        ]
                      : null,
                ),
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                      color: _ctrl.suggestHintGlow ? p.brandAccent : p.borderSubtle,
                      width: _ctrl.suggestHintGlow ? 1.6 : 1.0,
                    ),
                  ),
                  onPressed: _ctrl.activeVerse == null ? null : _ctrl.triggerTieredHint,
                  icon: Icon(
                    Icons.lightbulb_outline_rounded,
                    size: 17,
                    color: _ctrl.suggestHintGlow ? p.brandAccent : null,
                  ),
                  label: const Text('تلميح'),
                ),
              ),
              const SizedBox(width: 8),
              if (_ctrl.isListening) ...[
                IconButton.outlined(
                  tooltip: 'إيقاف الميكروفون',
                  onPressed: () => _ctrl.stopAllListening(),
                  icon: const Icon(Icons.stop_rounded, size: 21),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: finished
                    ? FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: p.brandAccent,
                          foregroundColor: const Color(0xFF2B1B05),
                          minimumSize: const Size.fromHeight(48),
                          shape: RoundedRectangleBorder(borderRadius: AtlasRadii.pillBorder),
                        ),
                        onPressed: _ctrl.openSummary,
                        icon: const Icon(Icons.emoji_events_rounded, size: 20),
                        label: const Text(
                          'عرض النتيجة',
                          style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800),
                        ),
                      )
                    : GestureDetector(
                        onTap: _ctrl.isEvaluating
                            ? null
                            : (_ctrl.isListening && hasNext
                                ? () => _ctrl.finishCurrentAyahManually(continueHandsFree: true)
                                : _ctrl.toggleListen),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 140),
                          height: 48,
                          decoration: BoxDecoration(
                            color: _ctrl.isListening
                                ? const Color(0xFFB33A3A)
                                : (_ctrl.isEvaluating ? p.bgElevated : p.brandPrimary),
                            borderRadius: AtlasRadii.pillBorder,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (_ctrl.isEvaluating)
                                SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: p.brandAccent,
                                  ),
                                )
                              else
                                Icon(
                                  _ctrl.isListening
                                      ? Icons.check_circle_outline_rounded
                                      : (_ctrl.pausedOnNote
                                          ? Icons.replay_rounded
                                          : Icons.mic_rounded),
                                  color: _ctrl.isListening ? Colors.white : p.brandPrimaryText,
                                  size: 22,
                                ),
                              const SizedBox(width: 8),
                              Text(
                                _ctrl.isEvaluating
                                    ? 'جارٍ المراجعة...'
                                    : (_ctrl.isListening
                                        ? (hasNext ? 'تحقّق وتابع' : 'إنهاء وتحليل')
                                        : (_ctrl.pausedOnNote
                                            ? 'أعد الآية للمتابعة'
                                            : (_ctrl.isPaused ? 'متابعة التسميع' : 'ابدأ التسميع'))),
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                  color: _ctrl.isListening
                                      ? Colors.white
                                      : (_ctrl.isEvaluating ? p.textPrimary : p.brandPrimaryText),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'التنبيهات الآلية مساعدة وقد تخطئ، ولا تُغني عن معلّم مُجاز.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 10.2, color: p.textMuted),
          ),
        ],
      ),
    );
  }

  // ---- Modals: Options, Custom Range, Surah Picker ----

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
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: p.borderSubtle,
                      borderRadius: AtlasRadii.pillBorder,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'خيارات التسميع',
                  style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 16.5),
                ),
                const SizedBox(height: 12),
                if (!_ctrl.isSelfReciteMode) ...[
                  Text('أسلوب التقدّم', style: AtlasTypography.caption(p.textSecondary)),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: _optionButton(
                          'توقّف عند الخطأ (مُوصى به)',
                          _ctrl.flow == ReciteFlow.pauseOnNote,
                          () => _ctrl.setFlow(ReciteFlow.pauseOnNote),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _optionButton(
                          'تدفّق مستمر بدون توقّف',
                          _ctrl.flow == ReciteFlow.smooth,
                          () => _ctrl.setFlow(ReciteFlow.smooth),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text('سرعة الانتقال بعد نهاية الآية', style: AtlasTypography.caption(p.textSecondary)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final r in ReciteRhythm.values)
                        _chip(r.labelAr, _ctrl.rhythm == r, () => _ctrl.setRhythm(r)),
                    ],
                  ),
                  const SizedBox(height: 14),
                ],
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
                if (_ctrl.mode != ReciteMode.free && !_ctrl.isSelfReciteMode) ...[
                  const SizedBox(height: 14),
                  Text('حساسية الفحص', style: AtlasTypography.caption(p.textSecondary)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _chip('متشدّد (الأقل خطأً)', _ctrl.tajweedPreset == 'strict',
                          () => _ctrl.setTajweedPreset('strict')),
                      _chip('متوازن', _ctrl.tajweedPreset == 'balanced',
                          () => _ctrl.setTajweedPreset('balanced')),
                      _chip('حسّاس', _ctrl.tajweedPreset == 'sensitive',
                          () => _ctrl.setTajweedPreset('sensitive')),
                    ],
                  ),
                ],
                if (_ctrl.mode == ReciteMode.tajweed && !_ctrl.isSelfReciteMode) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('تفعيل فحص القلقلة (تجريبي — غير مُتحقَّق بعد)',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    value: _ctrl.optInQalqalah,
                    onChanged: _ctrl.setOptInQalqalah,
                  ),
                ],
                const Divider(height: 22),
                if (!_ctrl.isSelfReciteMode) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('إعادة تلقائية عند الخطأ',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    subtitle: const Text('يعيد فتح الميكروفون بعد ١.٥ ثانية لتصحيح الآية دون لمس الشاشة',
                        style: TextStyle(fontSize: 11)),
                    value: _ctrl.autoRetryOnNote,
                    onChanged: _ctrl.setAutoRetryOnNote,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('شريط السماع المباشر (محايد أثناء التلاوة)',
                        style: TextStyle(fontSize: 13)),
                    value: _ctrl.showLiveMirror,
                    onChanged: _ctrl.setShowLiveMirror,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('إظهار دليل أحكام الآية (مدود، قلقلة، غنّة، تفخيم)',
                        style: TextStyle(fontSize: 13)),
                    value: _ctrl.showTajweedGuide,
                    onChanged: _ctrl.setShowTajweedGuide,
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.volunteer_activism_outlined, color: p.brandAccent),
                    title: const Text('إعدادات مشاركة التلاوات', style: TextStyle(fontSize: 13.5)),
                    onTap: () {
                      Navigator.pop(ctx);
                      unawaited(_ctrl.openSharingSettings());
                    },
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.bug_report_outlined, color: p.textMuted),
                    title: Text(_ctrl.showDiagnostics ? 'إخفاء التشخيص' : 'عرض التشخيص',
                        style: const TextStyle(fontSize: 13.5)),
                    onTap: () {
                      Navigator.pop(ctx);
                      _ctrl.toggleDiagnostics();
                    },
                  ),
                  if (kDebugMode)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.graphic_eq_rounded, color: p.brandPrimary),
                      title: const Text('تشغيل عيّنة صوتية (debug)',
                          style: TextStyle(fontSize: 13.5)),
                      onTap: () {
                        Navigator.pop(ctx);
                        unawaited(_ctrl.runSampleClip());
                      },
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openCustomRangeDialog() async {
    final all = _ctrl.allVerses;
    if (all.isEmpty) return;
    var startV = _ctrl.customStartVerse.clamp(all.first.verseNumber, all.last.verseNumber);
    var endV = _ctrl.customEndVerse.clamp(startV, all.last.verseNumber);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: p.bgSurface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Text('اختر نطاق الآيات',
                style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 16)),
            content: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('من آية', style: TextStyle(fontSize: 12)),
                      DropdownButton<int>(
                        isExpanded: true,
                        value: startV,
                        items: [
                          for (final v in all)
                            DropdownMenuItem(
                              value: v.verseNumber,
                              child: Text(formatNum(v.verseNumber)),
                            ),
                        ],
                        onChanged: (val) {
                          if (val == null) return;
                          setD(() {
                            startV = val;
                            if (endV < startV) endV = startV;
                          });
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('إلى آية', style: TextStyle(fontSize: 12)),
                      DropdownButton<int>(
                        isExpanded: true,
                        value: endV,
                        items: [
                          for (final v in all)
                            if (v.verseNumber >= startV)
                              DropdownMenuItem(
                                value: v.verseNumber,
                                child: Text(formatNum(v.verseNumber)),
                              ),
                        ],
                        onChanged: (val) {
                          if (val != null) setD(() => endV = val);
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('تطبيق')),
            ],
          ),
        ),
      ),
    );
    if (ok == true) {
      await _ctrl.selectCustomRange(startV, endV);
    }
  }

  Future<void> _openSurahPicker() async {
    final catalog = widget.vm.surahCatalog;
    if (catalog.isEmpty) return;
    var query = '';
    final picked = await showModalBottomSheet<SurahCatalogEntry>(
      context: context,
      isScrollControlled: true,
      backgroundColor: p.bgSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AtlasRadii.xl)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final normQ = normalizeArabicForSearch(query);
          final list = normQ.isEmpty
              ? catalog
              : catalog.where((s) {
                  return normalizeArabicForSearch(s.nameAr).contains(normQ) ||
                      '${s.surahNumber}'.contains(normQ);
                }).toList();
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
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: p.borderSubtle,
                        borderRadius: AtlasRadii.pillBorder,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'اختر سورة للتسميع (${formatNum(114)})',
                          style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 16.5),
                        ),
                        const SizedBox(height: 10),
                        TextField(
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
                      ],
                    ),
                  ),
                  Divider(height: 1, color: p.borderSubtle),
                  Expanded(
                    child: ListView.separated(
                      controller: sc,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      itemCount: list.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, indent: 52, color: p.borderSubtle),
                      itemBuilder: (_, idx) {
                        final entry = list[idx];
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
                          onTap: () => Navigator.pop(ctx, entry),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (picked == null || picked.surahNumber == _ctrl.currentSpec.surahNumber || !mounted) return;
    await _ctrl.switchSurah(picked);
  }

  // ---- Small reusable widgets ----

  Widget _chip(String label, bool active, VoidCallback onTap) {
    return InkWell(
      borderRadius: AtlasRadii.pillBorder,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? p.brandPrimary : p.bgElevated,
          borderRadius: AtlasRadii.pillBorder,
          border: Border.all(color: active ? p.brandPrimary : p.borderSubtle),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.2,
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

  Widget _statBadge(String label, String value, Color color) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(value, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: color)),
        Text(label, style: TextStyle(fontSize: 9.5, color: p.textMuted)),
      ],
    );
  }
}
