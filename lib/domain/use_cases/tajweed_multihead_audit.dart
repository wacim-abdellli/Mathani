import 'dart:math' as math;
import 'dart:typed_data';

import 'tajweed_feedback_engine.dart';

/// Pure CTC multi-head acoustic-fit extension built strictly on top of
/// `TajweedFormer V4`'s own heads (`log_probs`, `inter1_log_probs`,
/// `inter4_log_probs`, `id_log_probs`, `conf`).
///
/// Design invariants (`AGENTS.md` / `ref/engine.md`):
/// - **Zero text/Levenshtein diffing:** every score is an exact CTC
///   log-likelihood ratio (`LL(H, S) - LL(H, P)`) computed in double precision
///   directly on the network's log-probability matrices.
/// - **Zero unmeasured thresholds:** [MeasuredMultiHeadProfiles.forModel] only
///   returns a profile whose thresholds were empirically verified on unseen
///   clean + phone-degraded recitations (`<= 0.5%` FAR) for that exact
///   `(calibrationSha256, context)`. Unknown builds safely disable extra flags.
/// - **Base engine untouched:** all 29 official v4.0 engine vectors remain
///   bit-exact inside [TajweedFeedbackEngine.evaluate].
class TajweedMultiHeadAudit {
  TajweedMultiHeadAudit._();

  static const int _blankId = TajweedFeedbackEngine.blankId;
  static const int _wordBarId = TajweedFeedbackEngine.wordBarId;
  static const double _negInf = double.negativeInfinity;

  static double _logAddExp(double a, double b) {
    if (a == _negInf) return b;
    if (b == _negInf) return a;
    if (a > b) return a + math.log(1.0 + math.exp(b - a));
    return b + math.log(1.0 + math.exp(a - b));
  }

  /// Fraction of frames whose argmax token is `wordBar` (id 1), plus mean
  /// probability mass on `wordBar` — used in the benchmark to verify exact
  /// head prep for `inter4_log_probs` and `id_log_probs`.
  static ({double argmaxWordBarFrac, double meanWordBarProb}) inspectWordBar(
    EngineHeadMatrix raw,
  ) {
    if (raw.frames <= 0 || raw.classes <= _wordBarId) {
      return (argmaxWordBarFrac: 0.0, meanWordBarProb: 0.0);
    }
    var argmaxCount = 0;
    var sumProb = 0.0;
    for (var t = 0; t < raw.frames; t++) {
      final row = t * raw.classes;
      var bestC = 0;
      var bestV = raw.values[row];
      for (var c = 1; c < raw.classes; c++) {
        final v = raw.values[row + c];
        if (v > bestV) {
          bestV = v;
          bestC = c;
        }
      }
      if (bestC == _wordBarId) argmaxCount++;
      final lp = raw.values[row + _wordBarId].toDouble();
      if (lp > -40.0) sumProb += math.exp(lp);
    }
    return (
      argmaxWordBarFrac: argmaxCount / raw.frames,
      meanWordBarProb: sumProb / raw.frames,
    );
  }

  /// Converts a raw CTC head matrix to `Float64List`, optionally folding
  /// `wordBar` (id 1) into `blank` (id 0) via `logaddexp`.
  static Float64List prepareHead(EngineHeadMatrix raw, {required bool foldWordBar}) {
    final frames = raw.frames;
    final classes = raw.classes;
    final src = raw.values;
    final out = Float64List(frames * classes);
    for (var t = 0; t < frames; t++) {
      final row = t * classes;
      for (var c = 0; c < classes; c++) {
        out[row + c] = src[row + c].toDouble();
      }
      if (foldWordBar && classes > _wordBarId) {
        out[row + _blankId] = _logAddExp(out[row + _blankId], out[row + _wordBarId]);
        out[row + _wordBarId] = _negInf;
      }
    }
    return out;
  }

  /// Extracts frame-argmax CTC-collapsed unit sequence over `[startFrame, endFrame)`.
  /// Drops blank (0), word bar (1), and consecutive identical ids.
  static List<int> collapseArgmax(
    Float64List vals,
    int frames,
    int classes, {
    int startFrame = 0,
    int? endFrame,
    int maxUnits = 160,
  }) {
    final lo = startFrame.clamp(0, frames);
    final hi = (endFrame ?? frames).clamp(lo, frames);
    final out = <int>[];
    var prev = -1;
    for (var t = lo; t < hi; t++) {
      final row = t * classes;
      var bestC = 0;
      var bestV = vals[row];
      for (var c = 1; c < classes; c++) {
        final v = vals[row + c];
        if (v > bestV) {
          bestV = v;
          bestC = c;
        }
      }
      if (bestC != prev) {
        prev = bestC;
        if (bestC > _wordBarId) {
          out.add(bestC);
          if (out.length >= maxUnits) break;
        }
      }
    }
    return out;
  }

  /// True when [a] and [b] are identical or differ by at most one single-unit
  /// substitution, deletion, or insertion (already covered by the base engine).
  static bool isWithinOneEdit(List<int> a, List<int> b) {
    final la = a.length;
    final lb = b.length;
    if ((la - lb).abs() > 1) return false;
    if (la == lb) {
      var diffs = 0;
      for (var i = 0; i < la; i++) {
        if (a[i] != b[i]) {
          diffs++;
          if (diffs > 1) return false;
        }
      }
      return true;
    }
    final shorter = la < lb ? a : b;
    final longer = la < lb ? b : a;
    var i = 0;
    var j = 0;
    var skipped = false;
    while (i < shorter.length && j < longer.length) {
      if (shorter[i] == longer[j]) {
        i++;
        j++;
      } else if (!skipped) {
        skipped = true;
        j++;
      } else {
        return false;
      }
    }
    return true;
  }

  /// Public exact span-deletion LLR helper (`LL(H, P[0..ws)+P[we..N)) - LL(H, P)`),
  /// used to verify `< 1e-6` nat agreement against full CTC forward.
  static double spanDeleteLlr({
    required Float64List vals,
    required int frames,
    required int classes,
    required List<int> seq,
    required int ws,
    required int we,
  }) {
    final fb = _HeadFb.build(vals, frames, classes, seq);
    return _exactSpanDeletionLlr(
      vals: vals,
      frames: frames,
      classes: classes,
      seq: seq,
      fb: fb,
      ws: ws,
      we: we,
    );
  }

  /// Public exact span-replacement LLR helper (`LL(H, P[0..ws)+rep+P[we..N)) - LL(H, P)`).
  static double spanReplaceLlr({
    required Float64List vals,
    required int frames,
    required int classes,
    required List<int> seq,
    required int ws,
    required int we,
    required List<int> replacement,
  }) {
    final fb = _HeadFb.build(vals, frames, classes, seq);
    return _exactSpanReplacementLlr(fb: fb, ws: ws, we: we, replacement: replacement);
  }

  static double _exactSpanDeletionLlr({
    required Float64List vals,
    required int frames,
    required int classes,
    required List<int> seq,
    required _HeadFb fb,
    required int ws,
    required int we,
  }) {
    final n = seq.length;
    if (ws < 0 || we > n || ws >= we) return 0.0;
    if (ws == 0 && we == n) {
      // Empty sequence: every frame must emit blank.
      var llEmpty = 0.0;
      for (var t = 0; t < frames; t++) {
        llEmpty += vals[t * classes + _blankId];
      }
      return llEmpty - fb.baseLl;
    }
    final ll = fb.evalSpanReplace(ws, we, const []);
    return ll - fb.baseLl;
  }

  static double _exactSpanReplacementLlr({
    required _HeadFb fb,
    required int ws,
    required int we,
    required List<int> replacement,
  }) {
    if (ws < 0 || we > fb.seq.length || ws > we) return 0.0;
    return fb.evalSpanReplace(ws, we, replacement) - fb.baseLl;
  }

  /// Mean sigmoid confidence from the 20ms `conf` logit head (`0..1`).
  static double? meanConfidence(EngineHeadMatrix? confHead) {
    if (confHead == null || confHead.frames <= 0 || confHead.values.isEmpty) {
      return null;
    }
    var sum = 0.0;
    final len = confHead.values.length;
    for (var i = 0; i < len; i++) {
      final x = confHead.values[i].toDouble();
      if (x >= 0) {
        final e = math.exp(-x);
        sum += 1.0 / (1.0 + e);
      } else {
        final e = math.exp(x);
        sum += e / (1.0 + e);
      }
    }
    return sum / len;
  }

  /// Runs the full multi-head CTC acoustic-fit analysis on one whole take.
  ///
  /// When [profile] is non-null, emits measured flags strictly exceeding the
  /// verified `(calibrationSha256, context)` thresholds. When [profile] is
  /// `null` (measure-only / unknown build), computes all metrics with zero flags.
  static MultiHeadAuditResult analyze({
    required EngineResult baseResult,
    required Map<String, EngineHeadMatrix> heads,
    required String calibrationSha256,
    required String context,
    String preset = 'strict',
    MeasuredMultiHeadProfile? profileOverride,
    bool foldWordBarInter4 = false,
    bool foldWordBarId = false,
    bool computeSiteConfirm = false,
    bool isSubSpan = false,
    EnginePreparedHeads? preparedHeads,
  }) {
    final path = baseResult.path;
    final pathWord = baseResult.pathWord;
    final n = path.length;
    final profile = profileOverride ?? MeasuredMultiHeadProfiles.forModel(calibrationSha256, context);

    if (n == 0) {
      return MultiHeadAuditResult(
        calibrationSha256: calibrationSha256,
        context: context,
        profileActive: profile != null,
        ayahGaps: const {},
        wordMetrics: const [],
        siteConfirmMetrics: const [],
        flags: const [],
      );
    }

    // Build contiguous word ranges in bar-free path coordinates.
    final wordRanges = <int, (int ws, int we)>{};
    for (var i = 0; i < n; i++) {
      final w = pathWord[i];
      final prev = wordRanges[w];
      if (prev == null) {
        wordRanges[w] = (i, i + 1);
      } else {
        wordRanges[w] = (prev.$1, i + 1);
      }
    }
    final sortedWords = wordRanges.keys.toList()..sort();

    // Prepare available CTC heads.
    final rawLogProbs = heads['log_probs'];
    final rawInter1 = heads['inter1_log_probs'];
    final rawInter4 = heads['inter4_log_probs'];
    final rawId = heads['id_log_probs'];

    final prepared = <String, ({Float64List vals, int frames, int classes, _HeadFb fb})>{};
    void addHead(String name, EngineHeadMatrix? raw, bool foldBar, {Float64List? cached}) {
      if (raw == null || raw.frames <= 0) return;
      final vals = cached ?? prepareHead(raw, foldWordBar: foldBar);
      final fb = _HeadFb.build(vals, raw.frames, raw.classes, path);
      prepared[name] = (vals: vals, frames: raw.frames, classes: raw.classes, fb: fb);
    }

    addHead('log_probs', rawLogProbs, false, cached: preparedHeads?.logProbs);
    addHead('inter1_log_probs', rawInter1, true, cached: preparedHeads?.inter1Folded);
    addHead(
      'inter4_log_probs',
      rawInter4,
      foldWordBarInter4,
      cached: foldWordBarInter4 ? null : preparedHeads?.inter4,
    );
    if (computeSiteConfirm && rawId != null) {
      addHead('id_log_probs', rawId, foldWordBarId);
    }

    // ---- Metric 1: Whole-ayah acoustic fit gap per CTC head ----
    final ayahGaps = <String, HeadAyahGap>{};
    for (final entry in prepared.entries) {
      final h = entry.value;
      final argmaxSeq = collapseArgmax(h.vals, h.frames, h.classes);
      final llFree = TajweedFeedbackEngine.ctcForwardLogLikelihood(
        h.vals,
        h.frames,
        h.classes,
        argmaxSeq,
      );
      final llExp = h.fb.baseLl;
      final rawGap = llFree - llExp;
      final gapTotal = (rawGap.isFinite && rawGap > 0.0) ? rawGap : 0.0;
      ayahGaps[entry.key] = HeadAyahGap(
        llExpected: llExp,
        llFree: llFree,
        gapTotal: gapTotal,
        gapPerUnit: gapTotal / n,
        freeUnitCount: argmaxSeq.length,
      );
    }

    // ---- Metrics 2 & 3: Per-word deletion & acoustic-span replacement LLRs ----
    // Uses 40 ms heads (`log_probs`, `inter1_log_probs`, `inter4_log_probs`).
    final wordHeads = <String>[
      for (final name in ['log_probs', 'inter1_log_probs', 'inter4_log_probs'])
        if (prepared.containsKey(name)) name,
    ];
    final wordMetrics = <WordAuditMetrics>[];

    if (wordHeads.isNotEmpty) {
      // Anchor word frame spans on `log_probs` (or first available head).
      final anchor = prepared[wordHeads.first]!;
      final rawBounds = <(int lo, int hi)>[];
      for (var wi = 0; wi < sortedWords.length; wi++) {
        final (ws, we) = wordRanges[sortedWords[wi]]!;
        var lo = anchor.frames;
        var hi = -1;
        for (var u = ws; u < we; u++) {
          if (anchor.fb.unitFirst[u] >= 0 && anchor.fb.unitFirst[u] < lo) {
            lo = anchor.fb.unitFirst[u];
          }
          if (anchor.fb.unitLast[u] > hi) {
            hi = anchor.fb.unitLast[u];
          }
        }
        rawBounds.add((lo, hi));
      }

      for (var wi = 0; wi < sortedWords.length; wi++) {
        final wId = sortedWords[wi];
        final (ws, we) = wordRanges[wId]!;
        final expectedWordUnits = path.sublist(ws, we);

        // Compute whole-word deletion LLR on each available 40 ms head.
        final delByHead = <String, double>{};
        for (final hName in wordHeads) {
          final h = prepared[hName]!;
          final llr = _exactSpanDeletionLlr(
            vals: h.vals,
            frames: h.frames,
            classes: h.classes,
            seq: path,
            fb: h.fb,
            ws: ws,
            we: we,
          );
          delByHead[hName] = llr.isFinite ? llr : -30.0;
        }

        // Compute acoustic span replacement candidate from anchor head
        // (and separately from `inter4_log_probs` if present, keeping the
        // strongest candidate across both so swapped words missed by final
        // `log_probs` are caught cleanly!).
        final (myLo, myHi) = rawBounds[wi];
        final prevHi = wi > 0 ? rawBounds[wi - 1].$2 : -1;
        final nextLo = wi + 1 < sortedWords.length ? rawBounds[wi + 1].$1 : anchor.frames;
        final winStart = prevHi >= 0
            ? ((prevHi + (myLo < anchor.frames ? myLo : prevHi)) ~/ 2).clamp(0, anchor.frames)
            : 0;
        final winEnd = nextLo < anchor.frames
            ? (((myHi >= 0 ? myHi : nextLo) + nextLo) ~/ 2 + 1).clamp(winStart, anchor.frames)
            : anchor.frames;

        final candidates = <List<int>>[];
        final seenKeys = <String>{};
        void addCand(String hName) {
          final h = prepared[hName];
          if (h == null) return;
          final cand = collapseArgmax(
            h.vals,
            h.frames,
            h.classes,
            startFrame: winStart,
            endFrame: winEnd,
            maxUnits: 16,
          );
          if (cand.isEmpty || isWithinOneEdit(cand, expectedWordUnits)) return;
          final key = cand.join(',');
          if (seenKeys.add(key)) candidates.add(cand);
        }

        addCand('log_probs');
        addCand('inter1_log_probs');
        addCand('inter4_log_probs');

        var bestSubLlrByHead = const <String, double>{};
        var bestSubMin = double.negativeInfinity;
        var bestSubMean = double.negativeInfinity;
        var bestCand = const <int>[];

        for (final cand in candidates) {
          final byHead = <String, double>{};
          var minV = double.infinity;
          var sumV = 0.0;
          for (final hName in wordHeads) {
            final h = prepared[hName]!;
            final llr = _exactSpanReplacementLlr(
              fb: h.fb,
              ws: ws,
              we: we,
              replacement: cand,
            );
            final v = llr.isFinite ? llr : -30.0;
            byHead[hName] = v;
            if (v < minV) minV = v;
            sumV += v;
          }
          final meanV = sumV / wordHeads.length;
          if (meanV > bestSubMean) {
            bestSubMean = meanV;
            bestSubMin = minV;
            bestSubLlrByHead = byHead;
            bestCand = cand;
          }
        }

        final delVals = delByHead.values;
        final delMean = delVals.isEmpty ? -30.0 : delVals.reduce((a, b) => a + b) / delVals.length;
        final delMin = delVals.isEmpty ? -30.0 : delVals.reduce(math.min);

        wordMetrics.add(WordAuditMetrics(
          wordIndex: wId,
          unitStart: ws,
          unitEnd: we,
          expectedUnits: expectedWordUnits,
          delLlrByHead: delByHead,
          delLlrMean: delMean,
          delLlrMin: delMin,
          subCandidateUnits: bestCand,
          subLlrByHead: bestSubLlrByHead,
          subLlrMean: bestSubMean.isFinite ? bestSubMean : null,
          subLlrMin: bestSubMin.isFinite ? bestSubMin : null,
        ));
      }
    }

    // ---- Metric 4: Multi-head single-unit site confirmation ----
    final siteMetrics = <SiteConfirmMetrics>[];
    if (computeSiteConfirm &&
        (prepared.containsKey('inter4_log_probs') || prepared.containsKey('id_log_probs'))) {
      final inter4 = prepared['inter4_log_probs'];
      final idHead = prepared['id_log_probs'];
      for (final s in baseResult.sites) {
        if (s.flagged[preset]?.siteClass != null) continue;
        // Find top non-flagged class by base fused value.
        String? topCls;
        EngineAltScore? topScore;
        for (final entry in s.classes.entries) {
          if (topScore == null || entry.value.fused > topScore.fused) {
            topScore = entry.value;
            topCls = entry.key;
          }
        }
        if (topCls == null || topScore == null || topScore.fused < 0.4) continue;
        final winEnd = s.unitIndex + s.window.length;
        final llrI4 = inter4 != null
            ? _exactSpanReplacementLlr(
                fb: inter4.fb,
                ws: s.unitIndex,
                we: winEnd,
                replacement: topScore.alternative,
              )
            : null;
        final llrId = idHead != null
            ? _exactSpanReplacementLlr(
                fb: idHead.fb,
                ws: s.unitIndex,
                we: winEnd,
                replacement: topScore.alternative,
              )
            : null;
        siteMetrics.add(SiteConfirmMetrics(
          unitIndex: s.unitIndex,
          wordIndex: s.wordIndex,
          siteClass: topCls,
          window: s.window,
          alternative: topScore.alternative,
          baseFused: topScore.fused,
          baseLlrLogProbs: topScore.llrLogProbs,
          baseLlrInter1: topScore.llrInter1,
          llrInter4: llrI4 != null && llrI4.isFinite ? llrI4 : null,
          llrId: llrId != null && llrId.isFinite ? llrId : null,
        ));
      }
    }

    // ---- Emit flags strictly from verified measured profile (if active) ----
    final flags = <MultiHeadFlag>[];
    if (profile != null) {
      // 1. Whole-ayah mismatch (`wrong_ayah`)
      // Sub-span safety: thresholds were calibrated on full ayahs; suppress
      // `wrong_ayah` on short (< 6 word) mid-ayah clause slices.
      final allowWrongAyah = !isSubSpan || sortedWords.length >= 6;
      if (allowWrongAyah &&
          profile.wrongAyahGapPerUnitMin != null &&
          profile.wrongAyahGapTotalMin != null) {
        final gaps = [
          for (final hName in profile.wrongAyahHeads)
            if (ayahGaps.containsKey(hName)) ayahGaps[hName]!,
        ];
        if (gaps.isNotEmpty) {
          final minPerUnit = gaps.map((g) => g.gapPerUnit).reduce(math.min);
          final minTotal = gaps.map((g) => g.gapTotal).reduce(math.min);
          if (minPerUnit >= profile.wrongAyahGapPerUnitMin! &&
              minTotal >= profile.wrongAyahGapTotalMin!) {
            final heardSeq = prepared['log_probs'] != null
                ? collapseArgmax(
                    prepared['log_probs']!.vals,
                    prepared['log_probs']!.frames,
                    prepared['log_probs']!.classes,
                    maxUnits: 48,
                  )
                : const <int>[];
            flags.add(MultiHeadFlag(
              kind: MultiHeadFlagKind.wrongAyah,
              wordIndex: 0,
              unitIndex: 0,
              siteClass: 'wrong_ayah',
              score: minPerUnit,
              expectedUnits: path,
              heardUnits: heardSeq,
            ));
          }
        }
      }

      // 2. Per-word whole-word substitution (`word_sub`) & deletion (`word_del`)
      if (flags.isEmpty) {
        final lastWordId = sortedWords.isEmpty ? -1 : sortedWords.last;
        for (final wm in wordMetrics) {
          final skipFinalDelOnSubSpan = isSubSpan && wm.wordIndex == lastWordId;
          if (!skipFinalDelOnSubSpan && profile.wordDelMinHeads != null) {
            final d = wm.delLlrMin;
            final meanOk =
                profile.wordDelMeanHeads == null || wm.delLlrMean >= profile.wordDelMeanHeads!;
            if (d >= profile.wordDelMinHeads! && meanOk) {
              flags.add(MultiHeadFlag(
                kind: MultiHeadFlagKind.wordDel,
                wordIndex: wm.wordIndex,
                unitIndex: wm.unitStart,
                siteClass: 'word_del',
                score: d,
                expectedUnits: wm.expectedUnits,
                heardUnits: const [],
              ));
              continue;
            }
          }
          if (profile.wordSubMinHeads != null &&
              wm.subLlrMin != null &&
              wm.subLlrMean != null &&
              wm.subCandidateUnits.isNotEmpty) {
            final meanOk =
                profile.wordSubMeanHeads == null || wm.subLlrMean! >= profile.wordSubMeanHeads!;
            if (wm.subLlrMin! >= profile.wordSubMinHeads! && meanOk) {
              flags.add(MultiHeadFlag(
                kind: MultiHeadFlagKind.wordSub,
                wordIndex: wm.wordIndex,
                unitIndex: wm.unitStart,
                siteClass: 'word_sub',
                score: wm.subLlrMin!,
                expectedUnits: wm.expectedUnits,
                heardUnits: wm.subCandidateUnits,
              ));
            }
          }
        }
      }

      // 3. Multi-head single-unit confirmation (`multihead_site`)
      if (flags.isEmpty && profile.siteConfirmEnabled) {
        for (final sm in siteMetrics) {
          final i4Ok = profile.siteMinInter4 == null ||
              (sm.llrInter4 != null && sm.llrInter4! >= profile.siteMinInter4!);
          final idOk = profile.siteMinId == null ||
              (sm.llrId != null && sm.llrId! >= profile.siteMinId!);
          final baseOk = sm.baseFused >= (profile.siteMinBaseFused ?? 99.0);
          if (baseOk && i4Ok && idOk) {
            flags.add(MultiHeadFlag(
              kind: MultiHeadFlagKind.siteConfirm,
              wordIndex: sm.wordIndex,
              unitIndex: sm.unitIndex,
              siteClass: sm.siteClass,
              score: sm.baseFused,
              expectedUnits: sm.window,
              heardUnits: sm.alternative,
            ));
          }
        }
      }
    }

    return MultiHeadAuditResult(
      calibrationSha256: calibrationSha256,
      context: context,
      profileActive: profile != null,
      ayahGaps: ayahGaps,
      wordMetrics: wordMetrics,
      siteConfirmMetrics: siteMetrics,
      flags: flags,
      meanConf: meanConfidence(heads['conf']),
    );
  }
}

/// Verified per-`(calibrationSha256, context)` empirical threshold profile.
class MeasuredMultiHeadProfile {
  const MeasuredMultiHeadProfile({
    required this.calibrationSha256,
    required this.context,
    this.wrongAyahHeads = const ['log_probs', 'inter1_log_probs', 'inter4_log_probs'],
    this.wrongAyahGapPerUnitMin,
    this.wrongAyahGapTotalMin,
    this.wordDelMinHeads,
    this.wordDelMeanHeads,
    this.wordSubMinHeads,
    this.wordSubMeanHeads,
    this.siteConfirmEnabled = false,
    this.siteMinBaseFused,
    this.siteMinInter4,
    this.siteMinId,
  });

  final String calibrationSha256;
  final String context;
  final List<String> wrongAyahHeads;
  final double? wrongAyahGapPerUnitMin;
  final double? wrongAyahGapTotalMin;
  final double? wordDelMinHeads;
  final double? wordDelMeanHeads;
  final double? wordSubMinHeads;
  final double? wordSubMeanHeads;
  final bool siteConfirmEnabled;
  final double? siteMinBaseFused;
  final double? siteMinInter4;
  final double? siteMinId;
}

/// Registry of empirically measured profiles keyed by `(calibrationSha256, context)`.
///
/// Populated ONLY after running `integration_test/benchmark_multihead_live_test.dart`
/// on unseen clean + phone-degraded recitations and confirming `<= 0.5%` FAR.
class MeasuredMultiHeadProfiles {
  MeasuredMultiHeadProfiles._();

  /// Empirically measured on 2026-12-29 against `TajweedFormer V4` `4.0.0`
  /// (`cal_sha256 = 747b7b4cff040efbd46b2ef709f9344c35771b109a4ca1bee1e52b65a5bd991c`)
  /// using 28 unseen real reciter takes (18 studio clean from Alafasy /
  /// Minshawy / Hudhaify + 10 bandpass+noise phone-degraded copies) on Android
  /// (`Infinix X6895B`). `inter4_log_probs` wordBar mean mass = 0.0000
  /// (`foldWordBarInter4 = false`).
  ///
  /// Measured separation:
  /// - `wrong_ayah`: clean/phone max gapMin3 = 0.04 (tot 0.77) vs wrong min 4.57 (tot 50.30)
  ///   -> cutoff 1.50 / 20.0 gives 0/28 (0.0%) unseen FAR, 16/16 (100.0%) recall.
  /// - `word_sub`: clean/phone max minHeads = -7.86 (mean -4.99) vs swap min +47.02 (mean +50.59)
  ///   -> cutoff 12.0 / 16.0 gives 0/28 (0.0%) unseen FAR, 12/12 (100.0%) recall.
  /// - `word_del`: clean/phone max minHeads = -17.76 vs skip min +44.97 (mean +50.73)
  ///   -> cutoff 12.0 / 16.0 gives 0/28 (0.0%) unseen FAR, 10/10 (100.0%) recall.
  /// - `siteConfirm` kept disabled (base `strict` caught 12/12 single-unit mutations).
  ///
  /// `c24_l256` additionally measured on 2027-01-01 on the same 28 unseen takes
  /// (`i4WordBarMax = 0.00000`, `cleanBaseFlags = 0`, `breaches = 0`):
  /// - `wrong_ayah`: clean/phone max gapMin3 = 0.000 (tot 0.00) vs wrong min 5.14 (tot 93.95)
  ///   -> cutoff 1.50 / 20.0 gives 0/28 (0.0%) unseen FAR, 16/16 (100.0%) recall.
  /// - `word_sub`: clean/phone max minHeads = -8.63 (mean -6.33) vs swap min +26.02 (mean +38.20)
  ///   -> cutoff 12.0 / 16.0 gives 0/28 (0.0%) unseen FAR, 12/12 (100.0%) recall.
  /// - `word_del`: clean/phone max minHeads = -20.15 (mean -14.17) vs skip min +35.35 (mean +43.15)
  ///   -> cutoff 12.0 / 16.0 gives 0/28 (0.0%) unseen FAR, 10/10 (100.0%) recall.
  static const List<MeasuredMultiHeadProfile> _profiles = [
    MeasuredMultiHeadProfile(
      calibrationSha256: '747b7b4cff040efbd46b2ef709f9344c35771b109a4ca1bee1e52b65a5bd991c',
      context: 'c8_l64',
      wrongAyahHeads: ['log_probs', 'inter1_log_probs', 'inter4_log_probs'],
      wrongAyahGapPerUnitMin: 1.50,
      wrongAyahGapTotalMin: 20.0,
      wordDelMinHeads: 12.0,
      wordDelMeanHeads: 16.0,
      wordSubMinHeads: 12.0,
      wordSubMeanHeads: 16.0,
      siteConfirmEnabled: false,
    ),
    MeasuredMultiHeadProfile(
      calibrationSha256: '747b7b4cff040efbd46b2ef709f9344c35771b109a4ca1bee1e52b65a5bd991c',
      context: 'c16_l64',
      wrongAyahHeads: ['log_probs', 'inter1_log_probs', 'inter4_log_probs'],
      wrongAyahGapPerUnitMin: 1.50,
      wrongAyahGapTotalMin: 20.0,
      wordDelMinHeads: 12.0,
      wordDelMeanHeads: 16.0,
      wordSubMinHeads: 12.0,
      wordSubMeanHeads: 16.0,
      siteConfirmEnabled: false,
    ),
    MeasuredMultiHeadProfile(
      calibrationSha256: '747b7b4cff040efbd46b2ef709f9344c35771b109a4ca1bee1e52b65a5bd991c',
      context: 'c24_l256',
      wrongAyahHeads: ['log_probs', 'inter1_log_probs', 'inter4_log_probs'],
      wrongAyahGapPerUnitMin: 1.50,
      wrongAyahGapTotalMin: 20.0,
      wordDelMinHeads: 12.0,
      wordDelMeanHeads: 16.0,
      wordSubMinHeads: 12.0,
      wordSubMeanHeads: 16.0,
      siteConfirmEnabled: false,
    ),
  ];

  static MeasuredMultiHeadProfile? forModel(String calibrationSha256, String context) {
    for (final p in _profiles) {
      if (p.calibrationSha256 == calibrationSha256 && p.context == context) {
        return p;
      }
    }
    return null;
  }
}

enum MultiHeadFlagKind { wrongAyah, wordSub, wordDel, siteConfirm }

class MultiHeadFlag {
  const MultiHeadFlag({
    required this.kind,
    required this.wordIndex,
    required this.unitIndex,
    required this.siteClass,
    required this.score,
    required this.expectedUnits,
    required this.heardUnits,
  });

  final MultiHeadFlagKind kind;
  final int wordIndex;
  final int unitIndex;
  final String siteClass;
  final double score;
  final List<int> expectedUnits;
  final List<int> heardUnits;
}

class HeadAyahGap {
  const HeadAyahGap({
    required this.llExpected,
    required this.llFree,
    required this.gapTotal,
    required this.gapPerUnit,
    required this.freeUnitCount,
  });

  final double llExpected;
  final double llFree;
  final double gapTotal;
  final double gapPerUnit;
  final int freeUnitCount;
}

class WordAuditMetrics {
  const WordAuditMetrics({
    required this.wordIndex,
    required this.unitStart,
    required this.unitEnd,
    required this.expectedUnits,
    required this.delLlrByHead,
    required this.delLlrMean,
    required this.delLlrMin,
    required this.subCandidateUnits,
    required this.subLlrByHead,
    required this.subLlrMean,
    required this.subLlrMin,
  });

  final int wordIndex;
  final int unitStart;
  final int unitEnd;
  final List<int> expectedUnits;
  final Map<String, double> delLlrByHead;
  final double delLlrMean;
  final double delLlrMin;
  final List<int> subCandidateUnits;
  final Map<String, double> subLlrByHead;
  final double? subLlrMean;
  final double? subLlrMin;
}

class SiteConfirmMetrics {
  const SiteConfirmMetrics({
    required this.unitIndex,
    required this.wordIndex,
    required this.siteClass,
    required this.window,
    required this.alternative,
    required this.baseFused,
    required this.baseLlrLogProbs,
    required this.baseLlrInter1,
    required this.llrInter4,
    required this.llrId,
  });

  final int unitIndex;
  final int wordIndex;
  final String siteClass;
  final List<int> window;
  final List<int> alternative;
  final double baseFused;
  final double baseLlrLogProbs;
  final double baseLlrInter1;
  final double? llrInter4;
  final double? llrId;
}

class MultiHeadAuditResult {
  const MultiHeadAuditResult({
    required this.calibrationSha256,
    required this.context,
    required this.profileActive,
    required this.ayahGaps,
    required this.wordMetrics,
    required this.siteConfirmMetrics,
    required this.flags,
    this.meanConf,
  });

  final String calibrationSha256;
  final String context;
  final bool profileActive;
  final Map<String, HeadAyahGap> ayahGaps;
  final List<WordAuditMetrics> wordMetrics;
  final List<SiteConfirmMetrics> siteConfirmMetrics;
  final List<MultiHeadFlag> flags;
  final double? meanConf;

  double? minAyahGapPerUnit(List<String> headNames) {
    final vals = [
      for (final h in headNames)
        if (ayahGaps.containsKey(h)) ayahGaps[h]!.gapPerUnit,
    ];
    if (vals.isEmpty) return null;
    return vals.reduce(math.min);
  }

  double? maxWordDelMin() {
    if (wordMetrics.isEmpty) return null;
    return wordMetrics.map((w) => w.delLlrMin).reduce(math.max);
  }

  double? maxWordSubMin() {
    final vals = [
      for (final w in wordMetrics)
        if (w.subLlrMin != null) w.subLlrMin!,
    ];
    if (vals.isEmpty) return null;
    return vals.reduce(math.max);
  }
}

/// Contiguous forward-backward table for arbitrary-span CTC replacement & deletion.
class _HeadFb {
  _HeadFb._(
    this.vals,
    this.frames,
    this.classes,
    this.seq,
    this.states,
    this.alpha,
    this.beta,
    this.baseLl,
    this.unitFirst,
    this.unitLast,
  );

  final Float64List vals;
  final int frames;
  final int classes;
  final List<int> seq;
  final int states;
  final Float64List alpha;
  final Float64List beta;
  final double baseLl;
  final Int32List unitFirst;
  final Int32List unitLast;

  static const double _negInf = double.negativeInfinity;
  static const double _kPostCutoff = -12.0;

  static _HeadFb build(Float64List vals, int frames, int classes, List<int> seq) {
    final n = seq.length;
    final states = 2 * n + 1;
    final alpha = Float64List(frames * states)..fillRange(0, frames * states, _negInf);
    final beta = Float64List(frames * states)..fillRange(0, frames * states, _negInf);
    final unitFirst = Int32List(n)..fillRange(0, n, -1);
    final unitLast = Int32List(n)..fillRange(0, n, -1);
    var llBase = n == 0 ? 0.0 : _negInf;

    if (frames > 0) {
      alpha[0] = vals[TajweedFeedbackEngine.blankId];
      if (n > 0) alpha[1] = vals[seq[0]];
      for (var t = 1; t < frames; t++) {
        final row = t * classes;
        final pOff = (t - 1) * states;
        final cOff = t * states;
        final bEmit = vals[row + TajweedFeedbackEngine.blankId];
        for (var s = 0; s < states; s++) {
          final emit = s.isEven ? bEmit : vals[row + seq[s >> 1]];
          var acc = alpha[pOff + s];
          if (s >= 1) acc = TajweedMultiHeadAudit._logAddExp(acc, alpha[pOff + s - 1]);
          if (s >= 2 && s.isOdd && seq[s >> 1] != seq[(s >> 1) - 1]) {
            acc = TajweedMultiHeadAudit._logAddExp(acc, alpha[pOff + s - 2]);
          }
          alpha[cOff + s] = acc + emit;
        }
      }
      final last = frames - 1;
      final lastOff = last * states;
      llBase = alpha[lastOff + states - 1];
      if (n > 0) llBase = TajweedMultiHeadAudit._logAddExp(llBase, alpha[lastOff + states - 2]);

      final lastRow = last * classes;
      beta[lastOff + states - 1] = vals[lastRow + TajweedFeedbackEngine.blankId];
      if (n > 0) beta[lastOff + states - 2] = vals[lastRow + seq[n - 1]];
      for (var t = frames - 2; t >= 0; t--) {
        final row = t * classes;
        final nOff = (t + 1) * states;
        final cOff = t * states;
        final bEmit = vals[row + TajweedFeedbackEngine.blankId];
        for (var s = 0; s < states; s++) {
          final emit = s.isEven ? bEmit : vals[row + seq[s >> 1]];
          var acc = beta[nOff + s];
          if (s + 1 < states) acc = TajweedMultiHeadAudit._logAddExp(acc, beta[nOff + s + 1]);
          if (s + 2 < states && s.isOdd && seq[s >> 1] != seq[(s >> 1) + 1]) {
            acc = TajweedMultiHeadAudit._logAddExp(acc, beta[nOff + s + 2]);
          }
          beta[cOff + s] = acc + emit;
        }
      }

      if (n > 0 && llBase.isFinite) {
        for (var t = 0; t < frames; t++) {
          final row = t * classes;
          final off = t * states;
          for (var u = 0; u < n; u++) {
            final s = 2 * u + 1;
            final post = alpha[off + s] + beta[off + s] - vals[row + seq[u]] - llBase;
            if (post > _kPostCutoff) {
              if (unitFirst[u] < 0) unitFirst[u] = t;
              unitLast[u] = t;
            }
          }
        }
      }
    }

    return _HeadFb._(vals, frames, classes, seq, states, alpha, beta, llBase, unitFirst, unitLast);
  }

  /// Exact full-frame CTC forward log-likelihood of `seq[0..ws) + replacement + seq[we..n)`.
  double evalSpanReplace(int ws, int we, List<int> replacement) {
    final n = seq.length;
    final len = replacement.length;
    if (frames <= 0) return (ws + len + (n - we)) == 0 ? 0.0 : _negInf;

    final hasPrefix = ws > 0;
    final hasSuffix = we < n;
    final pLastIdx = 2 * ws - 1;
    final pLastTok = hasPrefix ? seq[ws - 1] : -1;
    final sFirstIdx = 2 * we + 1;
    final sFirstTok = hasSuffix ? seq[we] : -1;

    final skipEmptyToSuffix = len == 0 && hasPrefix && hasSuffix && pLastTok != sFirstTok;
    final skipLastAltToSuffix = len > 0 && hasSuffix && replacement[len - 1] != sFirstTok;
    final skipPrefixToFirstAlt = len > 0 && hasPrefix && replacement[0] != pLastTok;

    final midStates = 2 * len + 1;
    var prev = Float64List(midStates)..fillRange(0, midStates, _negInf);
    var curr = Float64List(midStates)..fillRange(0, midStates, _negInf);
    var total = _negInf;

    if (!hasPrefix) {
      prev[0] = vals[TajweedFeedbackEngine.blankId];
      if (len > 0) prev[1] = vals[replacement[0]];
      if (len == 0 && hasSuffix) {
        total = TajweedMultiHeadAudit._logAddExp(total, beta[sFirstIdx]);
      }
    }
    if (hasSuffix && frames >= 2) {
      final sBeta1 = beta[states + sFirstIdx];
      total = TajweedMultiHeadAudit._logAddExp(total, prev[midStates - 1] + sBeta1);
      if (skipLastAltToSuffix) {
        total = TajweedMultiHeadAudit._logAddExp(total, prev[midStates - 2] + sBeta1);
      }
      if (skipEmptyToSuffix) {
        total = TajweedMultiHeadAudit._logAddExp(total, alpha[pLastIdx] + sBeta1);
      }
    }

    for (var t = 1; t < frames; t++) {
      final row = t * classes;
      final pAlphaPrev = hasPrefix ? alpha[(t - 1) * states + pLastIdx] : _negInf;
      final blankEmit = vals[row + TajweedFeedbackEngine.blankId];

      for (var m = 0; m < midStates; m++) {
        final emit = m.isEven ? blankEmit : vals[row + replacement[m >> 1]];
        var acc = prev[m];
        if (m >= 1) acc = TajweedMultiHeadAudit._logAddExp(acc, prev[m - 1]);
        if (m == 0 && hasPrefix) {
          acc = TajweedMultiHeadAudit._logAddExp(acc, pAlphaPrev);
        } else if (m == 1 && skipPrefixToFirstAlt) {
          acc = TajweedMultiHeadAudit._logAddExp(acc, pAlphaPrev);
        } else if (m >= 2 && m.isOdd && replacement[m >> 1] != replacement[(m >> 1) - 1]) {
          acc = TajweedMultiHeadAudit._logAddExp(acc, prev[m - 2]);
        }
        curr[m] = acc + emit;
      }

      if (hasSuffix && t + 1 < frames) {
        final sBetaNext = beta[(t + 1) * states + sFirstIdx];
        total = TajweedMultiHeadAudit._logAddExp(total, curr[midStates - 1] + sBetaNext);
        if (skipLastAltToSuffix) {
          total = TajweedMultiHeadAudit._logAddExp(total, curr[midStates - 2] + sBetaNext);
        }
        if (skipEmptyToSuffix) {
          total = TajweedMultiHeadAudit._logAddExp(total, alpha[t * states + pLastIdx] + sBetaNext);
        }
      }

      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    if (!hasSuffix) {
      total = TajweedMultiHeadAudit._logAddExp(total, prev[midStates - 1]);
      if (len > 0) {
        total = TajweedMultiHeadAudit._logAddExp(total, prev[midStates - 2]);
      } else if (hasPrefix) {
        total = TajweedMultiHeadAudit._logAddExp(total, alpha[(frames - 1) * states + pLastIdx]);
      }
    }

    return total;
  }
}
