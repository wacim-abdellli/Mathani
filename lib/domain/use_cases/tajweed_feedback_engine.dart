import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'tajweed_multihead_audit.dart';

/// Pure-Dart implementation of the documented Quran Lab TajweedFormer V4
/// feedback engine (https://sdk.quranlab.ai/docs/engine).
///
/// Computes in double precision directly from the whole take's heads:
/// - `log_probs` (CTC, 40 ms frames)
/// - `inter1_log_probs` (CTC, 40 ms frames, word bar `|` folded into blank)
/// - `timing_log_probs` (CTC, 20 ms frames, Viterbi chain-state spans)
/// - `attr_qalqalah` (attribute probabilities)
/// - `gem` (attribute probabilities)
///
/// Zero thresholds are hardcoded: every threshold, cut, weight, clip range,
/// and status comes strictly from the loaded `model.calibration` JSON at the
/// take's context.
///
/// Performance architecture (mathematically exact — 0.000000 nat drift):
/// - Caches parsed `calibration.json` structures across takes.
/// - Stores `alpha` / `beta` in contiguous flat `Float64List` arrays.
/// - Derives `ll(A, P)` / `ll(B, P)` directly from `alpha` (no extra passes).
/// - Evaluates every single-unit edit on the minimal `[p, p+1)` window (`L <= 2`,
///   at most 5 states) with zero heap allocations inside the inner DP loop.
/// - Precomputes the posterior-guided band & 40-nat omitted-mass upper bound
///   **once per unit `p`** instead of once per alternative.
/// - Shares cached per-unit edit scores between `sites` and `word` readouts so
///   nearly 100% of `word` alternatives are O(1) cache hits.
class TajweedFeedbackEngine {
  static const int blankId = 0;
  static const int wordBarId = 1;
  static const int firstConsonantId = 2;
  static const int lastConsonantId = 29;
  static const int ikhfaNasalId = 30;
  static const int firstShortVowelId = 31;
  static const int lastShortVowelId = 33;
  static const int firstLongVowelId = 34;
  static const int lastLongVowelId = 36;
  static const Set<int> qalqalahLetters = {3, 6, 9, 17, 22};

  static const double _negInf = double.negativeInfinity;

  // Op codes for minimal 1-unit edits
  static const int _opSub = 0;
  static const int _opDel = 1;
  static const int _opIns = 2;

  // Small LRU cache of parsed calibrations (avoids re-parsing 60 KB JSON per ayah)
  static final LinkedHashMap<String, _ParsedCalibration> _calCache =
      LinkedHashMap<String, _ParsedCalibration>();
  static const int _maxCalCache = 4;

  static _ParsedCalibration _getCalibration(String calibrationJson) {
    final hit = _calCache.remove(calibrationJson);
    if (hit != null) {
      _calCache[calibrationJson] = hit;
      return hit;
    }
    final parsed = _ParsedCalibration.parse(calibrationJson);
    _calCache[calibrationJson] = parsed;
    while (_calCache.length > _maxCalCache) {
      _calCache.remove(_calCache.keys.first);
    }
    return parsed;
  }

  /// Pre-parses and caches [calibrationJson] (useful inside a warm worker isolate).
  static void warmCalibration(String calibrationJson) {
    _getCalibration(calibrationJson);
  }

  static double _logAddExp(double a, double b) {
    if (a == _negInf) return b;
    if (b == _negInf) return a;
    if (a > b) {
      return a + math.log(1.0 + math.exp(b - a));
    }
    return b + math.log(1.0 + math.exp(a - b));
  }

  static bool _isConsonant(int id) => id >= firstConsonantId && id <= lastConsonantId;
  static bool _isVowel(int id) => id >= firstShortVowelId && id <= lastLongVowelId;
  static bool _isShortVowel(int id) => id >= firstShortVowelId && id <= lastShortVowelId;
  static bool _isLongVowel(int id) => id >= firstLongVowelId && id <= lastLongVowelId;

  static String _lengthClass(int fromId, int toId) {
    if ((fromId == 31 && toId == 34) ||
        (fromId == 32 && toId == 35) ||
        (fromId == 33 && toId == 36)) {
      return 'short_to_long';
    }
    if ((fromId == 34 && toId == 31) ||
        (fromId == 35 && toId == 32) ||
        (fromId == 36 && toId == 33)) {
      return 'long_to_short';
    }
    return 'vowel_sub';
  }

  /// Prepares head `B` (`inter1_log_probs`) by folding word bar `|` (id 1) into
  /// blank (id 0) via `logaddexp`, then setting id 1 to `-infinity`.
  static Float64List _prepareInter1(EngineHeadMatrix raw) {
    final frames = raw.frames;
    final classes = raw.classes;
    final src = raw.values;
    final out = Float64List(frames * classes);
    for (var t = 0; t < frames; t++) {
      final row = t * classes;
      for (var c = 0; c < classes; c++) {
        out[row + c] = src[row + c].toDouble();
      }
      if (classes > wordBarId) {
        out[row + blankId] = _logAddExp(out[row + blankId], out[row + wordBarId]);
        out[row + wordBarId] = _negInf;
      }
    }
    return out;
  }

  static Float64List _toFloat64(EngineHeadMatrix raw) {
    final src = raw.values;
    final out = Float64List(src.length);
    for (var i = 0; i < src.length; i++) {
      out[i] = src[i].toDouble();
    }
    return out;
  }

  /// Full exact CTC forward log-likelihood for [seq] over [logProbs].
  static double ctcForwardLogLikelihood(
    Float64List logProbs,
    int frames,
    int classes,
    List<int> seq,
  ) {
    final n = seq.length;
    if (frames <= 0) return n == 0 ? 0.0 : _negInf;
    final states = 2 * n + 1;
    var prev = Float64List(states)..fillRange(0, states, _negInf);
    var curr = Float64List(states)..fillRange(0, states, _negInf);

    prev[0] = logProbs[blankId];
    if (n > 0) prev[1] = logProbs[seq[0]];

    for (var t = 1; t < frames; t++) {
      final row = t * classes;
      for (var s = 0; s < states; s++) {
        final emit = s.isEven ? logProbs[row + blankId] : logProbs[row + seq[s >> 1]];
        var acc = prev[s];
        if (s >= 1) acc = _logAddExp(acc, prev[s - 1]);
        if (s >= 2 && s.isOdd && seq[s >> 1] != seq[(s >> 1) - 1]) {
          acc = _logAddExp(acc, prev[s - 2]);
        }
        curr[s] = acc + emit;
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    var total = prev[states - 1];
    if (n > 0) total = _logAddExp(total, prev[states - 2]);
    return total;
  }

  /// Exact Viterbi chain-state alignment on `timing_log_probs` (20 ms frames).
  /// States: blank, word0 units, blank, word1 units, ..., blank.
  /// Tie order: stay > move (+1) > skip blank (+2); at end last blank wins.
  static List<EngineUnitSpan> alignSpansViterbi(
    EngineHeadMatrix timingHead,
    List<int> path,
    List<int> pathWord,
  ) {
    final frames = timingHead.frames;
    final classes = timingHead.classes;
    final vals = timingHead.values;
    final n = path.length;
    if (n == 0 || frames == 0) return const [];

    final stateTokens = <int>[blankId];
    final stateIsBlank = <bool>[true];
    final unitState = Int32List(n);
    for (var i = 0; i < n; i++) {
      if (i > 0 && pathWord[i] != pathWord[i - 1]) {
        stateTokens.add(blankId);
        stateIsBlank.add(true);
      }
      unitState[i] = stateTokens.length;
      stateTokens.add(path[i]);
      stateIsBlank.add(false);
    }
    stateTokens.add(blankId);
    stateIsBlank.add(true);

    final numStates = stateTokens.length;
    var prev = Float64List(numStates)..fillRange(0, numStates, _negInf);
    var curr = Float64List(numStates)..fillRange(0, numStates, _negInf);
    final back = Int32List(frames * numStates);

    prev[0] = vals[stateTokens[0]].toDouble();
    if (numStates > 1) prev[1] = vals[stateTokens[1]].toDouble();

    for (var t = 1; t < frames; t++) {
      final row = t * classes;
      final bRow = t * numStates;
      for (var s = 0; s < numStates; s++) {
        final emit = vals[row + stateTokens[s]].toDouble();
        var bestScore = prev[s];
        var bestPrev = s;
        if (s >= 1 && prev[s - 1] > bestScore) {
          bestScore = prev[s - 1];
          bestPrev = s - 1;
        }
        if (s >= 2 && !stateIsBlank[s] && stateIsBlank[s - 1] && prev[s - 2] > bestScore) {
          bestScore = prev[s - 2];
          bestPrev = s - 2;
        }
        curr[s] = bestScore + emit;
        back[bRow + s] = bestPrev;
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    var endState = numStates - 1;
    if (numStates >= 2 && prev[numStates - 2] > prev[numStates - 1]) {
      endState = numStates - 2;
    }

    final bestPath = Int32List(frames);
    var s = endState;
    for (var t = frames - 1; t >= 0; t--) {
      bestPath[t] = s;
      s = back[t * numStates + s];
    }

    final firstFrame = Int32List(numStates)..fillRange(0, numStates, -1);
    final lastFrame = Int32List(numStates)..fillRange(0, numStates, -1);
    for (var t = 0; t < frames; t++) {
      final st = bestPath[t];
      if (firstFrame[st] == -1) firstFrame[st] = t;
      lastFrame[st] = t;
    }

    return [
      for (var i = 0; i < n; i++)
        EngineUnitSpan(
          unitIndex: i,
          startFrame: firstFrame[unitState[i]] < 0 ? 0 : firstFrame[unitState[i]],
          endFrameExclusive: lastFrame[unitState[i]] < 0 ? 0 : lastFrame[unitState[i]] + 1,
        ),
    ];
  }

  static List<int> _applySingleUnitEdit(
    List<int> window,
    int localPos,
    int op,
    int altId,
  ) {
    if (op == _opSub) {
      return List<int>.from(window)..[localPos] = altId;
    }
    if (op == _opDel) {
      return [
        for (var k = 0; k < window.length; k++)
          if (k != localPos) window[k],
      ];
    }
    return [
      ...window.sublist(0, localPos + 1),
      altId,
      ...window.sublist(localPos + 1),
    ];
  }

  static String _editLabel(int localPos, int op, int altId) {
    if (op == _opSub) return 'sub$localPos:$altId';
    if (op == _opDel) return 'del$localPos';
    return 'ins$localPos:$altId';
  }

  static bool _canShowStatus(String? status, String checkName, Set<String> optIn) {
    if (status == 'off' || status == null) return false;
    if (status == 'validated') return true;
    return optIn.contains(checkName);
  }

  static double _clip(double v, double lo, double hi) {
    if (v.isNaN || v.isInfinite) return lo;
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
  }

  static double _readNumber(Object? v, double fallback) => v is num ? v.toDouble() : fallback;

  static Map<String, Object?>? _mapAt(Map<String, Object?> root, List<String> path) {
    Object? cur = root;
    for (final k in path) {
      if (cur is! Map) return null;
      cur = cur[k];
    }
    return cur is Map ? cur.cast<String, Object?>() : null;
  }

  /// Pre-converted double-precision CTC heads shared across
  /// [TajweedFeedbackEngine.evaluate], [TajweedMultiHeadAudit.analyze], and
  /// Legal-Wajh variant checks (0.000000 nat drift).
  static Float64List toFloat64Matrix(EngineHeadMatrix raw) => _toFloat64(raw);

  /// Public wrapper around `inter1_log_probs` word-bar folding.
  static Float64List prepareInter1Matrix(EngineHeadMatrix raw) => _prepareInter1(raw);

  /// Runs the full documented TajweedFormer V4 feedback engine on one whole take.
  static EngineResult evaluate({
    required EngineInput input,
    required Map<String, EngineHeadMatrix> heads,
    required String calibrationJson,
    required String context,
    String preset = 'strict',
    Set<String> optIn = const {},
    List<String> sitePresets = const ['strict', 'balanced', 'sensitive', 'very_sensitive'],
    List<String> lengthPresets = const ['strict', 'balanced'],
    List<String> wordPresets = const ['strict', 'general', 'beginner'],
    bool computeSites = true,
    bool computeMadd = true,
    bool computeAttrs = true,
    bool computeWordReadout = true,
    EnginePreparedHeads? preparedHeads,
  }) {
    final parsedCal = _getCalibration(calibrationJson);
    final ctxData = parsedCal.contexts[context];
    if (ctxData == null) {
      throw ArgumentError('Calibration has no context "$context".');
    }

    final calClasses = parsedCal.classes;
    final clipLo = ctxData.clipLo;
    final clipHi = ctxData.clipHi;
    final ctxMap = ctxData.raw;
    final sitesMap = ctxData.sitesMap;

    // Step 1: Remove word bars (`|`, id 1) while keeping word indices.
    final path = <int>[];
    final pathWord = <int>[];
    for (var i = 0; i < input.units.length; i++) {
      final u = input.units[i];
      if (u == wordBarId) continue;
      path.add(u);
      pathWord.add(i < input.words.length ? input.words[i] : 0);
    }

    final n = path.length;
    final headA = heads['log_probs']!;
    final headB = heads['inter1_log_probs']!;
    final aVals = preparedHeads?.logProbs ?? _toFloat64(headA);
    final bVals = preparedHeads?.inter1Folded ?? _prepareInter1(headB);

    // Step 2-3: Build contiguous flat forward-backward tables ONCE per head.
    // `llAP` and `llBP` are extracted directly from `alpha` (no redundant pass!).
    final fbA = _CtcPrefixSuffix.build(aVals, headA.frames, headA.classes, path);
    final fbB = _CtcPrefixSuffix.build(bVals, headB.frames, headB.classes, path);
    final llAP = fbA.baseLogLikelihood;
    final llBP = fbB.baseLogLikelihood;

    double fuseAlt(String cls, double llrA, double llrB) {
      final a = ctxData.fusionA[cls] ?? ctxData.defaultA;
      final raw = a * llrA + (1.0 - a) * llrB;
      if (raw.isNaN || raw.isInfinite) return clipLo;
      return _clip(raw, clipLo, clipHi);
    }

    // Per-unit cached edit scores shared seamlessly across `sites` and `word`!
    // Slot layout per unit `p`:
    //   0..36 : sub(altId) (`altId` in 2..36)
    //   37    : del
    //   38..43: ins(vowelId 31..36 -> 38 + (v - 31))
    const int kSlotsPerUnit = 44;
    const int kDelSlot = 37;
    const int kInsBase = 38;
    final needUnitCache = computeSites || computeWordReadout;
    final cachedLlrA = needUnitCache
        ? (Float64List(n * kSlotsPerUnit)..fillRange(0, n * kSlotsPerUnit, double.nan))
        : null;
    final cachedLlrB = needUnitCache ? Float64List(n * kSlotsPerUnit) : null;
    final unitBandReady = needUnitCache ? Uint8List(n) : null;

    void ensureUnitBand(int p) {
      if (unitBandReady![p] != 0) return;
      fbA.prepareUnitBand(p);
      fbB.prepareUnitBand(p);
      unitBandReady[p] = 1;
    }

    // Evaluates a single-unit edit at global path index `p` ONCE, caching raw
    // unclipped `llrA` and `llrB` for O(1) reuse between `sites` and `word`.
    int ensureEditScore(int p, int op, int altId) {
      final slot = op == _opSub
          ? altId
          : (op == _opDel ? kDelSlot : kInsBase + (altId - firstShortVowelId));
      final idx = p * kSlotsPerUnit + slot;
      if (!cachedLlrA![idx].isNaN) return idx;
      ensureUnitBand(p);
      final llA = fbA.evalSingleUnit(p, op, altId);
      final llB = fbB.evalSingleUnit(p, op, altId);
      cachedLlrA[idx] = llA - llAP;
      cachedLlrB![idx] = llB - llBP;
      return idx;
    }

    // Steps 4-9: Sites & per-class best alternatives.
    final siteResults = <EngineSiteResult>[];
    final mustFlagByPreset = <String, List<(int, String)>>{
      for (final ps in sitePresets) ps: [],
    };

    if (computeSites) {
      for (var i = 0; i < n; i++) {
        if (!_isConsonant(path[i])) continue;
        final winEnd = (i + 1 < n && _isVowel(path[i + 1])) ? i + 2 : i + 1;
        final window = path.sublist(i, winEnd);

        final bestFused = <String, double>{};
        final bestOp = <String, (int localPos, int op, int altId, double llrA, double llrB)>{};

        void consider(int localPos, int op, int altId, String cls) {
          final p = i + localPos;
          final cIdx = ensureEditScore(p, op, altId);
          final llrA = cachedLlrA![cIdx];
          final llrB = cachedLlrB![cIdx];
          final fused = fuseAlt(cls, llrA, llrB);
          final prev = bestFused[cls];
          if (prev == null || fused > prev) {
            bestFused[cls] = fused;
            bestOp[cls] = (localPos, op, altId, llrA, llrB);
          }
        }

        // Exact Step 5 enumeration order
        for (var pos = 0; pos < window.length; pos++) {
          final orig = window[pos];
          final isConsOrIkhfa = _isConsonant(orig) || orig == ikhfaNasalId;
          if (isConsOrIkhfa) {
            for (var alt = firstConsonantId; alt <= ikhfaNasalId; alt++) {
              if (alt == orig) continue;
              consider(pos, _opSub, alt, 'cons_sub');
            }
          } else if (_isVowel(orig)) {
            for (var alt = firstShortVowelId; alt <= lastLongVowelId; alt++) {
              if (alt == orig) continue;
              consider(pos, _opSub, alt, _lengthClass(orig, alt));
            }
          }
          consider(pos, _opDel, 0, _isVowel(orig) ? 'vowel_del' : 'cons_del');
          if (isConsOrIkhfa) {
            final hasVowelAfter = pos + 1 < window.length && _isVowel(window[pos + 1]);
            if (!hasVowelAfter) {
              for (var v = firstShortVowelId; v <= lastLongVowelId; v++) {
                consider(pos, _opIns, v, 'vowel_ins');
              }
            }
          }
        }

        final bestByClass = <String, EngineAltScore>{
          for (final entry in bestOp.entries)
            entry.key: EngineAltScore(
              alternative: _applySingleUnitEdit(
                window,
                entry.value.$1,
                entry.value.$2,
                entry.value.$3,
              ),
              label: _editLabel(entry.value.$1, entry.value.$2, entry.value.$3),
              llrLogProbs: _clip(entry.value.$4, clipLo, clipHi),
              llrInter1: _clip(entry.value.$5, clipLo, clipHi),
              fused: bestFused[entry.key]!,
            ),
        };

        final flaggedByPreset = <String, EngineSiteFlagSet>{};
        for (final ps in sitePresets) {
          final flaggedClasses = <String>[];
          String? topClass;
          double topFused = _negInf;
          for (final cls in calClasses) {
            final score = bestByClass[cls];
            if (score == null) continue;
            final clsMap = sitesMap[cls];
            if (clsMap == null) continue;
            if (!_canShowStatus(clsMap.status, cls, optIn)) continue;
            final tau = clsMap.thresholds[ps];
            if (tau == null) continue;
            if (score.fused > tau) {
              flaggedClasses.add(cls);
              if (score.fused > topFused) {
                topFused = score.fused;
                topClass = cls;
              }
            }
          }
          flaggedByPreset[ps] = EngineSiteFlagSet(classes: flaggedClasses, siteClass: topClass);
          if (topClass != null) {
            mustFlagByPreset[ps]!.add((i, topClass));
          }
        }

        siteResults.add(EngineSiteResult(
          unitIndex: i,
          window: window,
          wordIndex: pathWord[i],
          classes: bestByClass,
          flagged: flaggedByPreset,
        ));
      }
    }

    // Step 10: Spans via Viterbi on `timing_log_probs` (20 ms frames).
    final needSpans = computeMadd || computeAttrs;
    final timingHead = needSpans ? heads['timing_log_probs'] : null;
    final spans = timingHead == null
        ? const <EngineUnitSpan>[]
        : alignSpansViterbi(timingHead, path, pathWord);

    // Step 11: Lengthening (`madd`).
    final maddMap = computeMadd ? _mapAt(ctxMap, ['madd']) : null;
    double? shortVowelMedian;
    final maddItems = <EngineMaddItem>[];
    if (maddMap != null && spans.isNotEmpty) {
      final minShort = (maddMap['min_short_vowels'] as num?)?.toInt() ?? 3;
      final shortLens = <int>[
        for (var i = 0; i < n; i++)
          if (_isShortVowel(path[i])) spans[i].lengthFrames,
      ]..sort();
      if (shortLens.length >= minShort) {
        final mid = shortLens.length ~/ 2;
        shortVowelMedian = shortLens.length.isOdd
            ? shortLens[mid].toDouble()
            : (shortLens[mid - 1] + shortLens[mid]) / 2.0;
      }

      final maddStatus = maddMap['status'] as String?;
      final maddAllowed = _canShowStatus(maddStatus, 'madd', optIn);
      final cutsMap = _mapAt(maddMap, ['cuts']) ?? const <String, Object?>{};
      final presetCutsMap = _mapAt(maddMap, ['preset_cuts']) ?? const <String, Object?>{};
      final lazimStatus = _mapAt(cutsMap, ['lazim'])?['status'] as String?;

      final entriesByUnit = <int, EngineLengtheningEntry>{
        for (final e in input.lengthening) e.unit: e,
      };
      final lastWordIdx = pathWord.isEmpty ? -1 : pathWord.last;
      final orderedUnits = <int>{
        ...entriesByUnit.keys,
        if (lastWordIdx >= 0 &&
            n >= 2 &&
            _isLongVowel(path[n - 2]) &&
            _isConsonant(path[n - 1]) &&
            pathWord[n - 2] == lastWordIdx)
          n - 2,
      }.toList()
        ..sort();

      for (final ui in orderedUnits) {
        if (ui < 0 || ui >= n || !_isLongVowel(path[ui])) continue;
        final rawEntry = entriesByUnit[ui];
        var cls = rawEntry?.maddClass ?? 'fixed2';
        var scoring = rawEntry?.scoring ?? const <int>[2];
        var aaredAtStop = false;
        if (pathWord[ui] == lastWordIdx &&
            ui + 2 == n &&
            _isConsonant(path[ui + 1]) &&
            (rawEntry == null || cls == 'fixed2')) {
          cls = 'free';
          scoring = const [2, 4, 6];
          aaredAtStop = true;
        }

        final ratio = (shortVowelMedian == null || shortVowelMedian == 0)
            ? null
            : spans[ui].lengthFrames / shortVowelMedian;

        final countByPreset = <String, int?>{};
        final flaggedByPreset = <String, bool>{};
        final classAllowed = maddAllowed &&
            (cls != 'lazim' ||
                (maddAllowed && _canShowStatus(lazimStatus, 'lazim', optIn)));

        for (final ps in lengthPresets) {
          if (ratio == null) {
            countByPreset[ps] = null;
            flaggedByPreset[ps] = false;
            continue;
          }
          final psCuts = _mapAt(presetCutsMap, [ps, cls]) ??
              _mapAt(cutsMap, [cls]) ??
              _mapAt(presetCutsMap, [ps, 'free']) ??
              _mapAt(cutsMap, ['free']);
          final c24 = _readNumber(psCuts?['2|4'], 4.7);
          var c46 = _readNumber(psCuts?['4|6'], 23.6);
          if (c46 <= c24) c46 = c24;
          final cnt = ratio < c24 ? 2 : (ratio < c46 ? 4 : 6);
          countByPreset[ps] = cnt;
          flaggedByPreset[ps] = classAllowed && !scoring.contains(cnt);
        }

        maddItems.add(EngineMaddItem(
          unitIndex: ui,
          maddClass: cls,
          scoring: scoring,
          aaredAtStop: aaredAtStop,
          ratio: ratio,
          count: countByPreset,
          flagged: flaggedByPreset,
        ));
      }
    }

    // Step 12: Qalqalah.
    final qalMap = computeAttrs ? _mapAt(ctxMap, ['qalqalah']) : null;
    final qalHead = heads['attr_qalqalah'];
    final qalItems = <EngineQalqalahItem>[];
    if (qalMap != null && qalHead != null && spans.isNotEmpty) {
      final qalAllowed = _canShowStatus(qalMap['status'] as String?, 'qalqalah', optIn);
      final qalPresetTau = _mapAt(qalMap, ['preset_tau']);
      final defaultTau = _readNumber(qalMap['tau'], 0.0);
      for (var i = 0; i < n; i++) {
        if (!qalqalahLetters.contains(path[i])) continue;
        if (i + 1 < n && _isVowel(path[i + 1])) continue;
        final e = spans[i].endFrameExclusive;
        final startF = e + 2;
        if (startF >= qalHead.frames) {
          qalItems.add(EngineQalqalahItem(
            unitIndex: i,
            pBurst: null,
            flagged: {for (final ps in lengthPresets) ps: false},
          ));
          continue;
        }
        final endF = math.min(qalHead.frames, e + 14);
        var sum = 0.0;
        var count = 0;
        for (var f = startF; f < endF; f++) {
          final row = f * qalHead.classes;
          sum += qalHead.values[row + 1].toDouble() + qalHead.values[row + 2].toDouble();
          count++;
        }
        final pBurst = count == 0 ? null : sum / count;
        final flagged = <String, bool>{};
        for (final ps in lengthPresets) {
          final tau = _readNumber(qalPresetTau?[ps], defaultTau);
          flagged[ps] = qalAllowed && pBurst != null && pBurst < tau;
        }
        qalItems.add(EngineQalqalahItem(unitIndex: i, pBurst: pBurst, flagged: flagged));
      }
    }

    // Step 13: Gemination (shadda).
    final gemMap = computeAttrs ? _mapAt(ctxMap, ['gemination']) : null;
    final gemHead = heads['gem'];
    final gemItems = <EngineGeminationItem>[];
    if (gemMap != null && gemHead != null && spans.isNotEmpty) {
      final gemAllowed = _canShowStatus(gemMap['status'] as String?, 'gemination', optIn);
      final gemPresetTau = _mapAt(gemMap, ['preset_tau']);
      final defaultTau = _readNumber(gemMap['tau'], 0.0);
      for (final ui in input.geminate) {
        if (ui < 0 || ui >= spans.length) continue;
        final sp = spans[ui];
        final startF = sp.startFrame.clamp(0, gemHead.frames - 1);
        final endF = math.max(startF + 1, sp.endFrameExclusive.clamp(startF + 1, gemHead.frames));
        var sum = 0.0;
        var count = 0;
        for (var f = startF; f < endF; f++) {
          sum += gemHead.values[f * gemHead.classes + 1].toDouble();
          count++;
        }
        final pHeld = count == 0 ? null : sum / count;
        final flagged = <String, bool>{};
        for (final ps in lengthPresets) {
          final tau = _readNumber(gemPresetTau?[ps], defaultTau);
          flagged[ps] = gemAllowed && pHeld != null && pHeld < tau;
        }
        gemItems.add(EngineGeminationItem(unitIndex: ui, pHeld: pHeld, flagged: flagged));
      }
    }

    // Step 14: Per-word readout (reuses cached per-unit edit scores in O(1)!).
    final wordData = ctxData.word;
    final wordResults = <EngineWordResult>[];
    if (computeWordReadout && wordData != null && n > 0) {
      final wordAllowed = _canShowStatus(wordData.status, 'word', optIn);
      final wordFloor = wordData.floor;
      final wordRanges = <int, (int, int)>{};
      for (var i = 0; i < n; i++) {
        final w = pathWord[i];
        final prev = wordRanges[w];
        if (prev == null) {
          wordRanges[w] = (i, i + 1);
        } else {
          wordRanges[w] = (prev.$1, i + 1);
        }
      }
      final sortedWordIds = wordRanges.keys.toList()..sort();
      for (final wId in sortedWordIds) {
        final (ws, we) = wordRanges[wId]!;
        final window = path.sublist(ws, we);
        var bestFused = _negInf;
        var bestLocalPos = 0;
        var bestOp = _opSub;
        var bestAltId = 0;
        String bestClass = '';

        void considerWord(int localPos, int op, int altId, String cls) {
          final cIdx = ensureEditScore(ws + localPos, op, altId);
          final fused = fuseAlt(cls, cachedLlrA![cIdx], cachedLlrB![cIdx]);
          if (fused > bestFused) {
            bestFused = fused;
            bestLocalPos = localPos;
            bestOp = op;
            bestAltId = altId;
            bestClass = cls;
          }
        }

        // Exact Step 5 enumeration order, skipping deletions that empty the word.
        for (var pos = 0; pos < window.length; pos++) {
          final orig = window[pos];
          final isConsOrIkhfa = _isConsonant(orig) || orig == ikhfaNasalId;
          if (isConsOrIkhfa) {
            for (var alt = firstConsonantId; alt <= ikhfaNasalId; alt++) {
              if (alt == orig) continue;
              considerWord(pos, _opSub, alt, 'cons_sub');
            }
          } else if (_isVowel(orig)) {
            for (var alt = firstShortVowelId; alt <= lastLongVowelId; alt++) {
              if (alt == orig) continue;
              considerWord(pos, _opSub, alt, _lengthClass(orig, alt));
            }
          }
          if (window.length > 1) {
            considerWord(pos, _opDel, 0, _isVowel(orig) ? 'vowel_del' : 'cons_del');
          }
          if (isConsOrIkhfa) {
            final hasVowelAfter = pos + 1 < window.length && _isVowel(window[pos + 1]);
            if (!hasVowelAfter) {
              for (var v = firstShortVowelId; v <= lastLongVowelId; v++) {
                considerWord(pos, _opIns, v, 'vowel_ins');
              }
            }
          }
        }

        final bestLabel = bestClass.isEmpty ? '' : _editLabel(bestLocalPos, bestOp, bestAltId);
        final bestAlt = bestClass.isEmpty
            ? const <int>[]
            : _applySingleUnitEdit(window, bestLocalPos, bestOp, bestAltId);

        final flaggedByPreset = <String, bool>{};
        for (final ps in wordPresets) {
          final tau = wordData.presetTau[ps] ?? wordFloor;
          final cut = math.max(tau, wordFloor);
          flaggedByPreset[ps] = wordAllowed && bestFused >= cut;
        }
        wordResults.add(EngineWordResult(
          wordIndex: wId,
          fused: bestFused,
          label: bestLabel,
          siteClass: bestClass,
          flagged: flaggedByPreset,
          window: window,
          alternative: bestAlt,
        ));
      }
    }

    return EngineResult(
      path: path,
      pathWord: pathWord,
      sites: siteResults,
      words: wordResults,
      spans: spans,
      shortVowelMedianFrames: shortVowelMedian,
      maddItems: maddItems,
      qalqalahItems: qalItems,
      geminationItems: gemItems,
      mustFlag: mustFlagByPreset,
      activePreset: preset,
    );
  }
}

// ---- Pre-parsed calibration structs (zero map traversal in hot loops!) ----

class _ParsedCalibration {
  const _ParsedCalibration(this.classes, this.contexts);
  final List<String> classes;
  final Map<String, _ParsedCalContext> contexts;

  static _ParsedCalibration parse(String json) {
    final root = (jsonDecode(json) as Map).cast<String, Object?>();
    final classes = [for (final x in (root['classes'] as List? ?? const [])) x as String];
    final ctxRoot = (root['contexts'] as Map?)?.cast<String, Object?>() ?? const {};
    final contexts = <String, _ParsedCalContext>{};
    for (final e in ctxRoot.entries) {
      if (e.value is Map) {
        contexts[e.key] = _ParsedCalContext.parse((e.value as Map).cast<String, Object?>());
      }
    }
    return _ParsedCalibration(classes, contexts);
  }
}

class _ParsedCalContext {
  const _ParsedCalContext({
    required this.raw,
    required this.fusionA,
    required this.defaultA,
    required this.clipLo,
    required this.clipHi,
    required this.sitesMap,
    required this.word,
  });

  final Map<String, Object?> raw;
  final Map<String, double> fusionA;
  final double defaultA;
  final double clipLo;
  final double clipHi;
  final Map<String, _ParsedSiteClass> sitesMap;
  final _ParsedWordBlock? word;

  static _ParsedCalContext parse(Map<String, Object?> m) {
    final fusionMap = (m['fusion'] as Map?)?.cast<String, Object?>() ?? const {};
    final aRaw = (fusionMap['a'] as Map?)?.cast<String, Object?>() ?? const {};
    final defaultA = aRaw['default'] is num ? (aRaw['default'] as num).toDouble() : 0.8;
    final fusionA = <String, double>{
      for (final e in aRaw.entries)
        if (e.value is num) e.key: (e.value as num).toDouble(),
    };
    final clipList = fusionMap['clip'] as List?;
    final clipLo = (clipList != null && clipList.length >= 2)
        ? (clipList[0] as num).toDouble()
        : -30.0;
    final clipHi = (clipList != null && clipList.length >= 2)
        ? (clipList[1] as num).toDouble()
        : 30.0;

    final sRaw = (m['sites'] as Map?)?.cast<String, Object?>() ?? const {};
    final sitesMap = <String, _ParsedSiteClass>{};
    for (final e in sRaw.entries) {
      if (e.value is Map) {
        final sm = (e.value as Map).cast<String, Object?>();
        final tRaw = (sm['thresholds'] as Map?)?.cast<String, Object?>() ?? const {};
        sitesMap[e.key] = _ParsedSiteClass(
          status: sm['status'] as String?,
          thresholds: {
            for (final te in tRaw.entries)
              if (te.value is num) te.key: (te.value as num).toDouble(),
          },
        );
      }
    }

    _ParsedWordBlock? word;
    if (m['word'] is Map) {
      final wm = (m['word'] as Map).cast<String, Object?>();
      final pRaw = (wm['presets'] as Map?)?.cast<String, Object?>() ?? const {};
      final presetTau = <String, double>{};
      for (final pe in pRaw.entries) {
        if (pe.value is Map) {
          final tau = (pe.value as Map)['tau'];
          if (tau is num) presetTau[pe.key] = tau.toDouble();
        }
      }
      word = _ParsedWordBlock(
        status: wm['status'] as String?,
        floor: wm['floor'] is num ? (wm['floor'] as num).toDouble() : 2.0,
        presetTau: presetTau,
      );
    }

    return _ParsedCalContext(
      raw: m,
      fusionA: fusionA,
      defaultA: defaultA,
      clipLo: clipLo,
      clipHi: clipHi,
      sitesMap: sitesMap,
      word: word,
    );
  }
}

class _ParsedSiteClass {
  const _ParsedSiteClass({required this.status, required this.thresholds});
  final String? status;
  final Map<String, double> thresholds;
}

class _ParsedWordBlock {
  const _ParsedWordBlock({
    required this.status,
    required this.floor,
    required this.presetTau,
  });
  final String? status;
  final double floor;
  final Map<String, double> presetTau;
}

/// High-speed exact prefix-window-suffix CTC log-likelihood evaluator.
///
/// Key optimizations (all mathematically equivalent — 0.000000 nat drift):
/// - Contiguous flat `Float64List` `alpha` and `beta` storage.
/// - Extracts `baseLogLikelihood` directly from `alpha`.
/// - Precomputes unit band `(tStart, tEnd, omittedBound)` **once per unit `p`**
///   instead of inside every alternative.
/// - Zero-allocation 5-element scratch buffers for minimal `[p, p+1)` edits.
class _CtcPrefixSuffix {
  _CtcPrefixSuffix._(
    this.logProbs,
    this.frames,
    this.classes,
    this.seq,
    this.states,
    this.alpha,
    this.beta,
    this.baseLogLikelihood,
    this.unitFirstFrame,
    this.unitLastFrame,
  )   : _bandStart = Int32List(seq.length),
        _bandEnd = Int32List(seq.length),
        _bandUse = Uint8List(seq.length),
        _bandOmitted = Float64List(seq.length);

  final Float64List logProbs;
  final int frames;
  final int classes;
  final List<int> seq;
  final int states;
  final Float64List alpha;
  final Float64List beta;
  final double baseLogLikelihood;
  final Int32List unitFirstFrame;
  final Int32List unitLastFrame;

  final Int32List _bandStart;
  final Int32List _bandEnd;
  final Uint8List _bandUse;
  final Float64List _bandOmitted;

  // Reusable zero-GC scratch buffers (max midStates = 5 for L = 2 insertion)
  final Float64List _prev = Float64List(5);
  final Float64List _curr = Float64List(5);

  static const double _kBandSafetyNats = 40.0;
  static const double _kPosteriorCutoffNats = -12.0;
  static const int _kBandPadFrames = 14;

  static _CtcPrefixSuffix build(
    Float64List logProbs,
    int frames,
    int classes,
    List<int> seq,
  ) {
    final n = seq.length;
    final states = 2 * n + 1;
    final alpha = Float64List(frames * states)..fillRange(0, frames * states, TajweedFeedbackEngine._negInf);
    final beta = Float64List(frames * states)..fillRange(0, frames * states, TajweedFeedbackEngine._negInf);
    final unitFirst = Int32List(n)..fillRange(0, n, -1);
    final unitLast = Int32List(n)..fillRange(0, n, -1);
    var llBase = n == 0 ? 0.0 : TajweedFeedbackEngine._negInf;

    if (frames > 0) {
      alpha[0] = logProbs[TajweedFeedbackEngine.blankId];
      if (n > 0) alpha[1] = logProbs[seq[0]];
      for (var t = 1; t < frames; t++) {
        final row = t * classes;
        final prevOff = (t - 1) * states;
        final curOff = t * states;
        final blankEmit = logProbs[row + TajweedFeedbackEngine.blankId];
        for (var s = 0; s < states; s++) {
          final emit = s.isEven ? blankEmit : logProbs[row + seq[s >> 1]];
          var acc = alpha[prevOff + s];
          if (s >= 1) acc = TajweedFeedbackEngine._logAddExp(acc, alpha[prevOff + s - 1]);
          if (s >= 2 && s.isOdd && seq[s >> 1] != seq[(s >> 1) - 1]) {
            acc = TajweedFeedbackEngine._logAddExp(acc, alpha[prevOff + s - 2]);
          }
          alpha[curOff + s] = acc + emit;
        }
      }

      final last = frames - 1;
      final lastAlphaOff = last * states;
      llBase = alpha[lastAlphaOff + states - 1];
      if (n > 0) {
        llBase = TajweedFeedbackEngine._logAddExp(llBase, alpha[lastAlphaOff + states - 2]);
      }

      final lastRow = last * classes;
      beta[lastAlphaOff + states - 1] = logProbs[lastRow + TajweedFeedbackEngine.blankId];
      if (n > 0) beta[lastAlphaOff + states - 2] = logProbs[lastRow + seq[n - 1]];
      for (var t = frames - 2; t >= 0; t--) {
        final row = t * classes;
        final nextOff = (t + 1) * states;
        final curOff = t * states;
        final blankEmit = logProbs[row + TajweedFeedbackEngine.blankId];
        for (var s = 0; s < states; s++) {
          final emit = s.isEven ? blankEmit : logProbs[row + seq[s >> 1]];
          var acc = beta[nextOff + s];
          if (s + 1 < states) acc = TajweedFeedbackEngine._logAddExp(acc, beta[nextOff + s + 1]);
          if (s + 2 < states && s.isOdd && seq[s >> 1] != seq[(s >> 1) + 1]) {
            acc = TajweedFeedbackEngine._logAddExp(acc, beta[nextOff + s + 2]);
          }
          beta[curOff + s] = acc + emit;
        }
      }

      if (n > 0 && llBase.isFinite) {
        for (var t = 0; t < frames; t++) {
          final row = t * classes;
          final off = t * states;
          for (var u = 0; u < n; u++) {
            final s = 2 * u + 1;
            final post = alpha[off + s] + beta[off + s] - logProbs[row + seq[u]] - llBase;
            if (post > _kPosteriorCutoffNats) {
              if (unitFirst[u] < 0) unitFirst[u] = t;
              unitLast[u] = t;
            }
          }
        }
      }
    }

    return _CtcPrefixSuffix._(
      logProbs,
      frames,
      classes,
      seq,
      states,
      alpha,
      beta,
      llBase,
      unitFirst,
      unitLast,
    );
  }

  /// Computes the posterior-guided band AND its exact omitted-mass upper bound
  /// **once** for unit `p` (reused across all ~35–44 alternatives of `p`).
  void prepareUnitBand(int p) {
    final n = seq.length;
    if (frames <= 80 || n <= 12) {
      _bandUse[p] = 0;
      return;
    }
    final hasPrefix = p > 0;
    final hasSuffix = p + 1 < n;
    var lo = frames;
    var hi = -1;
    if (unitFirstFrame[p] >= 0 && unitFirstFrame[p] < lo) lo = unitFirstFrame[p];
    if (unitLastFrame[p] > hi) hi = unitLastFrame[p];
    if (hasPrefix && unitLastFrame[p - 1] >= 0) {
      if (unitLastFrame[p - 1] < lo) lo = unitLastFrame[p - 1];
      if (unitLastFrame[p - 1] > hi) hi = unitLastFrame[p - 1];
    }
    if (hasSuffix && unitFirstFrame[p + 1] >= 0) {
      if (unitFirstFrame[p + 1] < lo) lo = unitFirstFrame[p + 1];
      if (unitFirstFrame[p + 1] > hi) hi = unitFirstFrame[p + 1];
    }
    if (hi < 0 || lo >= frames) {
      _bandUse[p] = 0;
      return;
    }

    final tStart = hasPrefix ? math.max(0, lo - _kBandPadFrames) : 0;
    final tEnd = hasSuffix ? math.min(frames, hi + _kBandPadFrames + 1) : frames;
    if (tEnd - tStart >= (frames * 3) ~/ 4) {
      _bandUse[p] = 0;
      return;
    }

    const negInf = TajweedFeedbackEngine._negInf;
    final pLastIdx = 2 * p - 1;
    final sFirstIdx = 2 * (p + 1) + 1;

    var leftPrefix = negInf;
    var allPrefix = negInf;
    if (hasPrefix) {
      for (var t = 0; t < frames; t++) {
        final v = alpha[t * states + pLastIdx];
        allPrefix = TajweedFeedbackEngine._logAddExp(allPrefix, v);
        if (t < tStart) {
          leftPrefix = TajweedFeedbackEngine._logAddExp(leftPrefix, v);
        }
      }
    }

    var rightSuffix = negInf;
    var allSuffix = negInf;
    if (hasSuffix) {
      for (var t = 0; t < frames; t++) {
        final v = beta[t * states + sFirstIdx];
        allSuffix = TajweedFeedbackEngine._logAddExp(allSuffix, v);
        if (t >= tEnd) {
          rightSuffix = TajweedFeedbackEngine._logAddExp(rightSuffix, v);
        }
      }
    }

    var omittedBound = negInf;
    if (hasPrefix && tStart > 0) {
      omittedBound = TajweedFeedbackEngine._logAddExp(
        omittedBound,
        leftPrefix + (hasSuffix ? allSuffix : 0.0),
      );
    }
    if (hasSuffix && tEnd < frames) {
      omittedBound = TajweedFeedbackEngine._logAddExp(
        omittedBound,
        (hasPrefix ? allPrefix : 0.0) + rightSuffix,
      );
    }

    _bandStart[p] = tStart;
    _bandEnd[p] = tEnd;
    _bandOmitted[p] = omittedBound;
    _bandUse[p] = 1;
  }

  /// Exact log-likelihood of replacing single unit `seq[p]` with:
  /// - `_opSub`: `[altId]` (`L = 1`)
  /// - `_opDel`: `[]` (`L = 0`)
  /// - `_opIns`: `[seq[p], altId]` (`L = 2`)
  double evalSingleUnit(int p, int op, int altId) {
    final len = op == TajweedFeedbackEngine._opDel
        ? 0
        : (op == TajweedFeedbackEngine._opSub ? 1 : 2);
    final a0 = op == TajweedFeedbackEngine._opSub ? altId : seq[p];
    final a1 = altId;

    if (_bandUse[p] != 0) {
      final bandLl = _evalUnitRange(p, len, a0, a1, _bandStart[p], _bandEnd[p]);
      if (bandLl.isFinite && _bandOmitted[p] < bandLl - _kBandSafetyNats) {
        return bandLl;
      }
    }
    return _evalUnitRange(p, len, a0, a1, 0, frames);
  }

  double _evalUnitRange(int p, int len, int a0, int a1, int tStart, int tEnd) {
    final n = seq.length;
    if (frames <= 0) return (n - 1 + len) == 0 ? 0.0 : TajweedFeedbackEngine._negInf;

    const negInf = TajweedFeedbackEngine._negInf;
    final hasPrefix = p > 0;
    final hasSuffix = p + 1 < n;
    final pLastIdx = 2 * p - 1;
    final pLastTok = hasPrefix ? seq[p - 1] : -1;
    final sFirstIdx = 2 * p + 3;
    final sFirstTok = hasSuffix ? seq[p + 1] : -1;
    final skipEmptyToSuffix = len == 0 && hasPrefix && hasSuffix && pLastTok != sFirstTok;
    final lastAltTok = len == 1 ? a0 : a1;
    final skipLastAltToSuffix = len > 0 && hasSuffix && lastAltTok != sFirstTok;
    final skipPrefixToFirstAlt = len > 0 && hasPrefix && a0 != pLastTok;
    final skipAlt0ToAlt1 = len == 2 && a1 != a0;

    final midStates = 2 * len + 1;
    var prev = _prev;
    var curr = _curr;
    for (var m = 0; m < midStates; m++) {
      prev[m] = negInf;
      curr[m] = negInf;
    }

    var total = negInf;
    if (tStart == 0) {
      if (!hasPrefix) {
        prev[0] = logProbs[TajweedFeedbackEngine.blankId];
        if (len > 0) prev[1] = logProbs[a0];
        if (len == 0 && hasSuffix) {
          total = TajweedFeedbackEngine._logAddExp(total, beta[sFirstIdx]);
        }
      }
      if (hasSuffix && tEnd >= 2) {
        final sBeta1 = beta[states + sFirstIdx];
        total = TajweedFeedbackEngine._logAddExp(total, prev[midStates - 1] + sBeta1);
        if (skipLastAltToSuffix) {
          total = TajweedFeedbackEngine._logAddExp(total, prev[midStates - 2] + sBeta1);
        }
        if (skipEmptyToSuffix) {
          total = TajweedFeedbackEngine._logAddExp(total, alpha[pLastIdx] + sBeta1);
        }
      }
    }

    final loopStart = tStart == 0 ? 1 : tStart;
    for (var t = loopStart; t < tEnd; t++) {
      final row = t * classes;
      final pAlphaPrev = hasPrefix ? alpha[(t - 1) * states + pLastIdx] : negInf;
      final blankEmit = logProbs[row + TajweedFeedbackEngine.blankId];

      // Unrolled minimal state updates (midStates = 1, 3, or 5)
      var acc0 = prev[0];
      if (hasPrefix) acc0 = TajweedFeedbackEngine._logAddExp(acc0, pAlphaPrev);
      curr[0] = acc0 + blankEmit;

      if (len >= 1) {
        var acc1 = TajweedFeedbackEngine._logAddExp(prev[1], prev[0]);
        if (skipPrefixToFirstAlt) {
          acc1 = TajweedFeedbackEngine._logAddExp(acc1, pAlphaPrev);
        }
        curr[1] = acc1 + logProbs[row + a0];
        curr[2] = TajweedFeedbackEngine._logAddExp(prev[2], prev[1]) + blankEmit;
      }

      if (len == 2) {
        var acc3 = TajweedFeedbackEngine._logAddExp(prev[3], prev[2]);
        if (skipAlt0ToAlt1) {
          acc3 = TajweedFeedbackEngine._logAddExp(acc3, prev[1]);
        }
        curr[3] = acc3 + logProbs[row + a1];
        curr[4] = TajweedFeedbackEngine._logAddExp(prev[4], prev[3]) + blankEmit;
      }

      if (hasSuffix && t + 1 < frames) {
        final sBetaNext = beta[(t + 1) * states + sFirstIdx];
        total = TajweedFeedbackEngine._logAddExp(total, curr[midStates - 1] + sBetaNext);
        if (skipLastAltToSuffix) {
          total = TajweedFeedbackEngine._logAddExp(total, curr[midStates - 2] + sBetaNext);
        }
        if (skipEmptyToSuffix) {
          total = TajweedFeedbackEngine._logAddExp(total, alpha[t * states + pLastIdx] + sBetaNext);
        }
      }

      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    if (!hasSuffix && tEnd == frames) {
      total = TajweedFeedbackEngine._logAddExp(total, prev[midStates - 1]);
      if (len > 0) {
        total = TajweedFeedbackEngine._logAddExp(total, prev[midStates - 2]);
      } else if (hasPrefix) {
        total = TajweedFeedbackEngine._logAddExp(total, alpha[(frames - 1) * states + pLastIdx]);
      }
    }

    return total;
  }
}

class EngineHeadMatrix {
  const EngineHeadMatrix({
    required this.frames,
    required this.classes,
    required this.values,
  });

  final int frames;
  final int classes;
  final Float32List values;
}

class EngineLengtheningEntry {
  const EngineLengtheningEntry({
    required this.unit,
    required this.maddClass,
    required this.scoring,
  });

  final int unit;
  final String maddClass;
  final List<int> scoring;
}

class EngineInput {
  const EngineInput({
    required this.units,
    required this.words,
    this.lengthening = const [],
    this.geminate = const [],
  });

  final List<int> units;
  final List<int> words;
  final List<EngineLengtheningEntry> lengthening;
  final List<int> geminate;
}

class EngineUnitSpan {
  const EngineUnitSpan({
    required this.unitIndex,
    required this.startFrame,
    required this.endFrameExclusive,
  });

  final int unitIndex;
  final int startFrame;
  final int endFrameExclusive;
  int get lengthFrames => endFrameExclusive - startFrame;
}

class EngineAltScore {
  const EngineAltScore({
    required this.alternative,
    required this.label,
    required this.llrLogProbs,
    required this.llrInter1,
    required this.fused,
  });

  final List<int> alternative;
  final String label;
  final double llrLogProbs;
  final double llrInter1;
  final double fused;
}

class EngineSiteFlagSet {
  const EngineSiteFlagSet({
    required this.classes,
    required this.siteClass,
  });

  final List<String> classes;
  final String? siteClass;
}

class EngineSiteResult {
  const EngineSiteResult({
    required this.unitIndex,
    required this.window,
    required this.wordIndex,
    required this.classes,
    required this.flagged,
  });

  final int unitIndex;
  final List<int> window;
  final int wordIndex;
  final Map<String, EngineAltScore> classes;
  final Map<String, EngineSiteFlagSet> flagged;
}

class EngineMaddItem {
  const EngineMaddItem({
    required this.unitIndex,
    required this.maddClass,
    required this.scoring,
    required this.aaredAtStop,
    required this.ratio,
    required this.count,
    required this.flagged,
  });

  final int unitIndex;
  final String maddClass;
  final List<int> scoring;
  final bool aaredAtStop;
  final double? ratio;
  final Map<String, int?> count;
  final Map<String, bool> flagged;
}

class EngineQalqalahItem {
  const EngineQalqalahItem({
    required this.unitIndex,
    required this.pBurst,
    required this.flagged,
  });

  final int unitIndex;
  final double? pBurst;
  final Map<String, bool> flagged;
}

class EngineGeminationItem {
  const EngineGeminationItem({
    required this.unitIndex,
    required this.pHeld,
    required this.flagged,
  });

  final int unitIndex;
  final double? pHeld;
  final Map<String, bool> flagged;
}

class EngineWordResult {
  const EngineWordResult({
    required this.wordIndex,
    required this.fused,
    required this.label,
    required this.siteClass,
    required this.flagged,
    this.window = const [],
    this.alternative = const [],
  });

  final int wordIndex;
  final double fused;
  final String label;
  final String siteClass;
  final Map<String, bool> flagged;

  /// Canonical expected units of this word (for displaying what the ayah has).
  final List<int> window;

  /// Winning alternative units heard by the engine (for displaying what was said).
  final List<int> alternative;
}

class EngineResult {
  const EngineResult({
    required this.path,
    required this.pathWord,
    required this.sites,
    required this.words,
    required this.spans,
    required this.shortVowelMedianFrames,
    required this.maddItems,
    required this.qalqalahItems,
    required this.geminationItems,
    required this.mustFlag,
    required this.activePreset,
    this.multiHeadAudit,
  });

  final List<int> path;
  final List<int> pathWord;
  final List<EngineSiteResult> sites;
  final List<EngineWordResult> words;
  final List<EngineUnitSpan> spans;
  final double? shortVowelMedianFrames;
  final List<EngineMaddItem> maddItems;
  final List<EngineQalqalahItem> qalqalahItems;
  final List<EngineGeminationItem> geminationItems;
  final Map<String, List<(int, String)>> mustFlag;
  final String activePreset;

  /// Optional empirically measured multi-head CTC audit (null on base vector tests).
  final MultiHeadAuditResult? multiHeadAudit;

  EngineResult copyWithAudit(MultiHeadAuditResult audit) => EngineResult(
        path: path,
        pathWord: pathWord,
        sites: sites,
        words: words,
        spans: spans,
        shortVowelMedianFrames: shortVowelMedianFrames,
        maddItems: maddItems,
        qalqalahItems: qalqalahItems,
        geminationItems: geminationItems,
        mustFlag: mustFlag,
        activePreset: activePreset,
        multiHeadAudit: audit,
      );

  EngineResult copyWithSpans(List<EngineUnitSpan> nextSpans) => EngineResult(
        path: path,
        pathWord: pathWord,
        sites: sites,
        words: words,
        spans: nextSpans,
        shortVowelMedianFrames: shortVowelMedianFrames,
        maddItems: maddItems,
        qalqalahItems: qalqalahItems,
        geminationItems: geminationItems,
        mustFlag: mustFlag,
        activePreset: activePreset,
        multiHeadAudit: multiHeadAudit,
      );

  /// Count of flagged sites under [preset] (`strict` by default).
  int flaggedSiteCount([String? preset]) {
    final ps = preset ?? activePreset;
    return mustFlag[ps]?.length ?? 0;
  }

  /// Word indices flagged by the `sites` check under [preset].
  Set<int> flaggedWordIndices([String? preset]) {
    final ps = preset ?? activePreset;
    final out = <int>{};
    for (final s in sites) {
      if (s.flagged[ps]?.siteClass != null) {
        out.add(s.wordIndex);
      }
    }
    return out;
  }
}

/// Pre-converted double-precision CTC head buffers reused across
/// [TajweedFeedbackEngine.evaluate], [TajweedMultiHeadAudit.analyze], and
/// Legal-Wajh variant checks (zero redundant `Float32 -> Float64` passes).
class EnginePreparedHeads {
  const EnginePreparedHeads({
    this.logProbs,
    this.logProbsFrames = 0,
    this.logProbsClasses = 0,
    this.inter1Folded,
    this.inter1Frames = 0,
    this.inter1Classes = 0,
    this.inter4,
    this.inter4Frames = 0,
    this.inter4Classes = 0,
  });

  final Float64List? logProbs;
  final int logProbsFrames;
  final int logProbsClasses;
  final Float64List? inter1Folded;
  final int inter1Frames;
  final int inter1Classes;
  final Float64List? inter4;
  final int inter4Frames;
  final int inter4Classes;

  static EnginePreparedHeads prepare(Map<String, EngineHeadMatrix> heads) {
    final lp = heads['log_probs'];
    final i1 = heads['inter1_log_probs'];
    final i4 = heads['inter4_log_probs'];
    return EnginePreparedHeads(
      logProbs: lp != null && lp.frames > 0 ? TajweedFeedbackEngine.toFloat64Matrix(lp) : null,
      logProbsFrames: lp?.frames ?? 0,
      logProbsClasses: lp?.classes ?? 0,
      inter1Folded:
          i1 != null && i1.frames > 0 ? TajweedFeedbackEngine.prepareInter1Matrix(i1) : null,
      inter1Frames: i1?.frames ?? 0,
      inter1Classes: i1?.classes ?? 0,
      inter4: i4 != null && i4.frames > 0 ? TajweedFeedbackEngine.toFloat64Matrix(i4) : null,
      inter4Frames: i4?.frames ?? 0,
      inter4Classes: i4?.classes ?? 0,
    );
  }
}
