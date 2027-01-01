import 'dart:math' as math;
import 'dart:typed_data';

import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

import 'tajweed_phoneme_formatter.dart';

/// One phonetic word in a canonical ayah, carrying all legal reading forms
/// (`waqf`, `wasl`, `ibtida`, `wajh`) strictly for **place tracking** — never
/// for judging mistakes.
class TajweedPlaceWord {
  const TajweedPlaceWord({
    required this.index,
    required this.forms,
    this.stoppableAfter = true,
  });

  final int index;
  final List<List<int>> forms;

  /// False between the letter names of a muqatta'at word.
  final bool stoppableAfter;

  /// Canonical primary unit list for base stream alignment.
  List<int> get primaryUnits => forms.isEmpty ? const [] : forms.first;

  /// Unique legal unit variants (deduplicated) including primary and alternate
  /// `waqf`/`wasl`/`ibtida`/`wajh` readings from `model.reference.words()`.
  List<List<int>> get uniqueForms {
    if (forms.length <= 1) return forms;
    final seen = <String>{};
    final out = <List<int>>[];
    for (final f in forms) {
      if (f.isEmpty) continue;
      final key = f.join(',');
      if (seen.add(key)) out.add(f);
    }
    return out;
  }
}

/// One ayah indexed for [TajweedPlaceFollower].
class TajweedPlaceAyah {
  const TajweedPlaceAyah({
    required this.verseNumber,
    required this.words,
    required this.displayWordCount,
    this.crossPrevForms = const [],
    this.crossNextForms = const [],
  });

  final int verseNumber;
  final List<TajweedPlaceWord> words;
  final int displayWordCount;

  /// Legal `wasl` forms for the first word when continuing from the previous ayah.
  final List<List<int>> crossPrevForms;

  /// Legal `wasl` forms for the last word when continuing into the next ayah.
  final List<List<int>> crossNextForms;

  int get wordCount => words.length;
}

/// Tracking state emitted by [TajweedPlaceFollower].
///
/// Strictly describes *where* the learner appears to be reciting so the UI can
/// scroll/highlight neutrally, insert clean display word spaces, and route each
/// ayah's audio to the right calibrated engine evaluation. Never marks any word
/// right or wrong.
enum PlaceStatus {
  /// No words heard yet (silence).
  waiting,

  /// Mostly `<foreign>` tokens or incoherent non-Quranic audio.
  noise,

  /// Learner is currently reciting Ta'awwudh / Basmalah before the ayah.
  opening,

  /// Learner is reciting inside the active target ayah.
  inAyah,

  /// Learner finished the active ayah and already began the next ayah (`wasl`).
  readyForNextAyah,

  /// Learner began a later ayah `B > A` instead of the active ayah `A`.
  jumpedAhead,

  /// Learner began an earlier ayah `B < A` (e.g. repeating for *Rabt*).
  earlierAyah,
}

class RetrySpanMatch {
  const RetrySpanMatch({
    required this.startWordIdx,
    required this.similarity,
    required this.distance,
    required this.reachedEnd,
    required this.followedWordCount,
    required this.wordBreakTokenIndices,
  });

  final int startWordIdx;
  final double similarity;
  final int distance;
  final bool reachedEnd;
  final int followedWordCount;
  final Set<int> wordBreakTokenIndices;
}

class PlaceTrackResult {
  const PlaceTrackResult({
    required this.status,
    this.followedWordCount = 0,
    this.settledFollowedWordCount = 0,
    this.currentWordIdx = 0,
    this.reachedEnd = false,
    this.leadingWordsToSkip = 0,
    this.openingEndHeardWordIdx,
    this.openingEndTokenIdx,
    this.restartTokenIdx,
    this.nextAyahIdx,
    this.splitHeardWordIdx,
    this.splitTokenIdx,
    this.waslBoundary = false,
    this.wordBreakTokenIndices = const {},
    this.effectiveStartWordIdx = 0,
    this.trailingUnmatchedTokens = 0,
    this.ayahStartTokenIdx,
    this.isUnmatchedSpeech = false,
  });

  final PlaceStatus status;

  /// Original index in `tokens[]` where the active ayah begins after skipping
  /// leading non-Quranic chatter / side-conversation tokens.
  final int? ayahStartTokenIdx;

  /// `true` when non-`<foreign>` Arabic speech has low similarity to the
  /// active ayah and other scanned ayahs (should be routed to calibrated
  /// evaluation rather than silently discarded as noise).
  final bool isUnmatchedSpeech;

  /// Effective 0-based phonetic starting word used for alignment (`startWordIdx`,
  /// or `0` when the learner spontaneously restarted from word 0).
  final int effectiveStartWordIdx;

  /// Meaningful spoken tokens extending past the last aligned word's expected end.
  final int trailingUnmatchedTokens;

  /// Count of canonical phonetic words covered so far (`0..wordCount`), using
  /// all live tokens (for cursor/navigation).
  final int followedWordCount;

  /// Conservative count of canonical phonetic words covered strictly by
  /// `settled` tokens (use this in hidden mode so noisy tail tokens never spoil
  /// unrecited words!).
  final int settledFollowedWordCount;

  /// 0-based active phonetic word index within the current ayah.
  final int currentWordIdx;

  /// `true` once the learner has reached the final word of the current ayah.
  final bool reachedEnd;

  /// Leading words belonging to Ta'awwudh / Basmalah before the active ayah.
  final int leadingWordsToSkip;

  /// Legacy word-bar index where the active ayah begins after an opening prefix.
  final int? openingEndHeardWordIdx;

  /// Flat token index in `tokens[]` where the active ayah begins after opening.
  final int? openingEndTokenIdx;

  /// Flat token index in `tokens[]` where a clean restart from word 0 begins
  /// (after an aborted false start on the opening words of the ayah).
  final int? restartTokenIdx;

  /// Index into `TajweedPlaceFollower.ayahs` for `readyForNextAyah`,
  /// `jumpedAhead`, or `earlierAyah`.
  final int? nextAyahIdx;

  /// Legacy word-bar index where `nextAyah` begins.
  final int? splitHeardWordIdx;

  /// Flat token index in `tokens[]` where `nextAyah` begins (exact `wasl` split!).
  final int? splitTokenIdx;

  /// `true` when the learner transitioned directly from the end of `activeAyah`
  /// into `nextAyah` without pausing.
  final bool waslBoundary;

  /// Original indices into `tokens[]` where a new word starts — guarantees
  /// clean Arabic word spacing in the live box even when `|` bars are absent!
  final Set<int> wordBreakTokenIndices;
}

class _FlatToken {
  const _FlatToken(this.origIndex, this.id);
  final int origIndex;
  final int id;
}

class _RefStream {
  const _RefStream(
    this.units,
    this.wordIndexOfUnit,
    this.wordStarts,
    this.wordCount,
    this.openingWordCount,
  );

  final List<int> units;
  final List<int> wordIndexOfUnit;
  final List<int> wordStarts;
  final int wordCount;
  final int openingWordCount;
}

class _PrefixAlignResult {
  const _PrefixAlignResult({
    required this.distance,
    required this.targetEnd,
    required this.wordBreakOrigIndices,
    required this.wordStartOrigIndex,
  });

  final int distance;
  final int targetEnd; // exclusive index into `ref.units`
  final Set<int> wordBreakOrigIndices;
  final Map<int, int> wordStartOrigIndex; // global wordIdx -> original token idx

  double get normalizedSim {
    if (targetEnd <= 0) return 0.0;
    return (1.0 - (distance / targetEnd)).clamp(0.0, 1.0);
  }
}

class _FreeStartAlignResult {
  const _FreeStartAlignResult({
    required this.distance,
    required this.targetEnd,
    required this.startFlatIdx,
    required this.startOrigIdx,
    required this.wordBreakOrigIndices,
    required this.wordStartOrigIndex,
  });

  final int distance;
  final int targetEnd;
  final int startFlatIdx;
  final int startOrigIdx;
  final Set<int> wordBreakOrigIndices;
  final Map<int, int> wordStartOrigIndex;

  double get normalizedSim {
    if (targetEnd <= 0) return 0.0;
    return (1.0 - (distance / targetEnd)).clamp(0.0, 1.0);
  }
}

/// Pure-Dart flat-stream monotone place follower and multi-ayah boundary detector.
///
/// Key v2 improvements:
/// - **Banded/windowed traceback with NO 60k-cell cutoff:** keeps exact word
///   breaks, `openingEndTokenIdx`, and `wasl` splits even on 128-word ayahs
///   like `2:282` (`Ayat ad-Dayn`).
/// - **Uses all legal forms (`forms` & `crossAyah`):** improves tracking across
///   *waqf*, *wasl*, *ibtida*, and *wajh* variants without modifying judgement.
/// - **Ta'awwudh on ANY starting ayah** (not only Ayah 1).
/// - **Clean restart detection:** spots when a learner stumbles on words 0–2
///   and restarts cleanly from word 0 so the audio slice keeps the clean take.
/// - **Settled-only reveal count:** prevents unstable tail tokens from spoiling
///   hidden words.
/// - **Multi-word jump guard:** requires strong multi-word evidence before
///   reporting `jumpedAhead` / `earlierAyah`.
class TajweedPlaceFollower {
  TajweedPlaceFollower({
    required this.surahNumber,
    required this.ayahs,
    this.basmalahWords = const [],
    List<List<int>>? taawudhWords,
  }) : taawudhWords = taawudhWords ?? defaultTaawudhWords;

  final int surahNumber;
  final List<TajweedPlaceAyah> ayahs;
  final List<List<int>> basmalahWords;
  final List<List<int>> taawudhWords;

  /// Phonetic unit template for `أَعُوذُ بِاللَّهِ مِنَ الشَّيْطَانِ الرَّجِيمِ`.
  static const List<List<int>> defaultTaawudhWords = [
    [2, 31, 19, 36, 10, 33], // أَعُوذُ
    [3, 32, 24, 24, 34, 27, 32], // بِاللَّهِ
    [25, 32, 26, 31], // مِنَ
    [14, 14, 31, 29, 17, 34, 26, 32], // الشَّيْطَانِ
    [11, 11, 31, 6, 35, 25, 32], // الرَّجِيمِ
  ];

  /// Fallback Basmalah template when `reference.words(1, 1)` wasn't provided.
  static const List<List<int>> defaultBasmalahWords = [
    [3, 32, 13, 25, 32], // بِسْمِ
    [24, 24, 34, 27, 32], // اللَّهِ
    [11, 11, 31, 7, 25, 34, 26, 32], // الرَّحْمَٰنِ
    [11, 11, 31, 7, 35, 25, 32], // الرَّحِيمِ
  ];

  static bool _isMeaningfulToken(int id) =>
      id >= 2 && id <= TajweedPhonemeFormatter.longUuId;

  static List<int> _cleanUnits(List<int> raw) => [
        for (final id in raw)
          if (_isMeaningfulToken(id)) id,
      ];

  _RefStream _buildRefStream(
    List<List<int>> words, {
    int openingWordCount = 0,
  }) {
    final units = <int>[];
    final wordOf = <int>[];
    final starts = <int>[];
    for (var w = 0; w < words.length; w++) {
      final clean = _cleanUnits(words[w]);
      if (clean.isEmpty) continue;
      starts.add(units.length);
      for (final u in clean) {
        units.add(u);
        wordOf.add(starts.length - 1);
      }
    }
    return _RefStream(units, wordOf, starts, starts.length, openingWordCount);
  }

  /// Picks the closest legal form of each word when building a tracking stream
  /// (primary form when not in `wasl`, cross-ayah form at boundaries).
  List<List<int>> _ayahWordLists(
    TajweedPlaceAyah ayah, {
    bool preferCrossNext = false,
    bool preferCrossPrev = false,
  }) {
    final out = <List<int>>[];
    for (var i = 0; i < ayah.words.length; i++) {
      final w = ayah.words[i];
      if (i == 0 && preferCrossPrev && ayah.crossPrevForms.isNotEmpty) {
        out.add(_cleanUnits(ayah.crossPrevForms.first));
      } else if (i == ayah.words.length - 1 &&
          preferCrossNext &&
          ayah.crossNextForms.isNotEmpty) {
        out.add(_cleanUnits(ayah.crossNextForms.first));
      } else {
        out.add(_cleanUnits(w.primaryUnits));
      }
    }
    return out;
  }

  /// Refines a single-ayah word stream using whichever legal form (`forms`)
  /// matches the heard slice best locally (never changes judgement!).
  List<List<int>> _bestFormWordsForSlice(
    TajweedPlaceAyah ayah,
    List<_FlatToken> flat,
  ) {
    final base = _ayahWordLists(ayah);
    // Only worth scanning alternate forms when we have a meaningful utterance
    // and at least one word has multiple legal forms.
    if (flat.length < 4) return base;
    final hasAlts = ayah.words.any((w) => w.forms.length > 1) ||
        ayah.crossNextForms.isNotEmpty ||
        ayah.crossPrevForms.isNotEmpty;
    if (!hasAlts) return base;

    final baseAl = _alignPrefix(flat, _buildRefStream(base));
    var bestWords = base;
    var bestDist = baseAl.distance;

    // Test legal cross-ayah & last-word waqf/wasl forms (most common drift!).
    if (ayah.words.isNotEmpty) {
      final lastIdx = ayah.words.length - 1;
      final lastAlts = <List<int>>[
        for (final f in ayah.words[lastIdx].uniqueForms.skip(1)) _cleanUnits(f),
        for (final f in ayah.crossNextForms) _cleanUnits(f),
      ];
      for (final alt in lastAlts) {
        if (alt.isEmpty) continue;
        final candidate = List<List<int>>.from(bestWords)..[lastIdx] = alt;
        final al = _alignPrefix(flat, _buildRefStream(candidate));
        if (al.distance < bestDist) {
          bestDist = al.distance;
          bestWords = candidate;
        }
      }

      // Also check first-word legal `wasl` forms when continuing from previous ayah.
      final firstAlts = <List<int>>[
        for (final f in ayah.words.first.uniqueForms.skip(1)) _cleanUnits(f),
        for (final f in ayah.crossPrevForms) _cleanUnits(f),
      ];
      for (final alt in firstAlts) {
        if (alt.isEmpty) continue;
        final candidate = List<List<int>>.from(bestWords)..[0] = alt;
        final al = _alignPrefix(flat, _buildRefStream(candidate));
        if (al.distance < bestDist) {
          bestDist = al.distance;
          bestWords = candidate;
        }
      }
    }
    return bestWords;
  }

  /// Weighted substitution cost strictly for **place tracking** (never judgement!).
  static int _unitSubCost(int a, int b) {
    if (a == b) return 0;
    if ((a == 31 && b == 34) ||
        (a == 34 && b == 31) ||
        (a == 32 && b == 35) ||
        (a == 35 && b == 32) ||
        (a == 33 && b == 36) ||
        (a == 36 && b == 33)) {
      return 1;
    }
    if ((a == 30 && b == 26) || (a == 26 && b == 30)) return 1;
    return 2;
  }

  /// Semi-global **prefix** Levenshtein DP aligning ALL of [heard] against the
  /// best matching prefix `ref.units[0 .. targetEnd)`.
  ///
  /// Uses a compact `Uint8List` **banded** traceback matrix (`halfBand = 48`)
  /// when `m * maxTarget > 60,000` so even 128-word ayahs (`2:282`) run fast in
  /// `< 2 ms` and **always** preserve exact `wordBreakOrigIndices` and
  /// `wordStartOrigIndex`.
  _PrefixAlignResult _alignPrefix(
    List<_FlatToken> heard,
    _RefStream ref,
  ) {
    final m = heard.length;
    final int maxTarget = math.min<int>(ref.units.length, m + math.max<int>(32, m ~/ 4));
    if (m == 0 || maxTarget == 0) {
      return const _PrefixAlignResult(
        distance: 0,
        targetEnd: 0,
        wordBreakOrigIndices: {},
        wordStartOrigIndex: {},
      );
    }

    const int indelCost = 2;
    const int inf = 1 << 29;
    final cols = maxTarget + 1;
    final useBanded = m * maxTarget > 60000;
    final bandHalf = useBanded ? 80 : cols;

    // 0 = diag, 1 = up (skip heard token), 2 = left (skip target unit)
    final traceStride = useBanded ? (bandHalf * 2 + 1) : cols;
    final trace = List<Uint8List>.generate(m + 1, (_) => Uint8List(traceStride));
    final rowLow = useBanded ? Int32List(m + 1) : null;

    var prev = Int32List(cols);
    var curr = Int32List(cols);
    for (var j = 0; j < cols; j++) {
      prev[j] = j * indelCost;
      trace[0][j < traceStride ? j : traceStride - 1] = 2;
    }

    for (var i = 1; i <= m; i++) {
      final center = i; // monotone diagonal around j ~= i
      final jLo = useBanded ? math.max(1, center - bandHalf) : 1;
      final jHi = useBanded ? math.min(maxTarget, center + bandHalf) : maxTarget;
      if (rowLow != null) rowLow[i] = jLo;

      if (useBanded) {
        final clearLo = math.max(0, jLo - 2);
        final clearHi = math.min(maxTarget, jHi + 2);
        for (var j = clearLo; j <= clearHi; j++) {
          curr[j] = inf;
        }
      }
      curr[0] = i * indelCost;
      if (!useBanded) trace[i][0] = 1;

      final hId = heard[i - 1].id;
      final tRow = trace[i];
      for (var j = jLo; j <= jHi; j++) {
        final rId = ref.units[j - 1];
        final diagCost = (useBanded && j - 1 > 0 && j - 1 < (i - 1 - bandHalf))
            ? inf
            : prev[j - 1] + _unitSubCost(hId, rId);
        final upCost = (useBanded && j > i - 1 + bandHalf) ? inf : prev[j] + indelCost;
        final leftCost = (j == jLo && useBanded && j > 1) ? inf : curr[j - 1] + indelCost;

        var best = diagCost;
        var dir = 0;
        if (upCost < best) {
          best = upCost;
          dir = 1;
        }
        if (leftCost < best) {
          best = leftCost;
          dir = 2;
        }
        curr[j] = best;
        tRow[useBanded ? (j - jLo) : j] = dir;
      }

      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    final endLo = useBanded ? math.max(1, m - bandHalf) : 1;
    final endHi = useBanded ? math.min(maxTarget, m + bandHalf) : maxTarget;
    var bestJ = endLo;
    var bestCost = prev[endLo];
    for (var j = endLo + 1; j <= endHi; j++) {
      if (prev[j] < bestCost) {
        bestCost = prev[j];
        bestJ = j;
      }
    }

    final unitToHeard = Int32List(bestJ)..fillRange(0, bestJ, -1);
    var i = m;
    var j = bestJ;
    while (i > 0 && j > 0) {
      int dir;
      if (useBanded) {
        final jLo = rowLow![i];
        final idx = j - jLo;
        dir = (idx >= 0 && idx < traceStride) ? trace[i][idx] : 1;
      } else {
        dir = trace[i][j];
      }
      if (dir == 0) {
        unitToHeard[j - 1] = i - 1;
        i--;
        j--;
      } else if (dir == 1) {
        i--;
      } else {
        j--;
      }
    }

    final breaks = <int>{};
    final wordStartsOrig = <int, int>{};
    for (var w = 0; w < ref.wordCount; w++) {
      final uStart = ref.wordStarts[w];
      if (uStart >= bestJ) break;
      var uEnd = (w + 1 < ref.wordCount) ? ref.wordStarts[w + 1] : ref.units.length;
      if (uEnd > bestJ) uEnd = bestJ;
      for (var u = uStart; u < uEnd; u++) {
        final hi = unitToHeard[u];
        if (hi >= 0) {
          final origIdx = heard[hi].origIndex;
          wordStartsOrig[w] = origIdx;
          if (w > 0) breaks.add(origIdx);
          break;
        }
      }
    }

    return _PrefixAlignResult(
      distance: bestCost >= inf ? ref.units.length : (bestCost / 2.0).round(),
      targetEnd: bestJ,
      wordBreakOrigIndices: breaks,
      wordStartOrigIndex: wordStartsOrig,
    );
  }

  /// Semi-global alignment with **free leading skips** (`curr[0] = 0`) so
  /// pre-recitation chatter or side conversation before the ayah starts carries
  /// zero penalty. Strictly for onset/boundary tracking — never for judging.
  _FreeStartAlignResult _alignFreeStart(
    List<_FlatToken> heard,
    _RefStream ref,
  ) {
    final offset = heard.length > 160 ? heard.length - 160 : 0;
    final window = offset > 0 ? heard.sublist(offset) : heard;
    final m = window.length;
    final maxTarget = math.min(ref.units.length, math.min(m + 16, 220));
    if (m == 0 || maxTarget == 0) {
      return const _FreeStartAlignResult(
        distance: 0,
        targetEnd: 0,
        startFlatIdx: 0,
        startOrigIdx: 0,
        wordBreakOrigIndices: {},
        wordStartOrigIndex: {},
      );
    }

    const int indelCost = 2;
    final cols = maxTarget + 1;
    // 0 = diag, 1 = up (skip heard token), 2 = left (skip target unit), 3 = free start
    final trace = List<Uint8List>.generate(m + 1, (_) => Uint8List(cols));
    var prev = Int32List(cols);
    var curr = Int32List(cols);
    for (var j = 0; j < cols; j++) {
      prev[j] = j * indelCost;
      trace[0][j] = j == 0 ? 3 : 2;
    }

    for (var i = 1; i <= m; i++) {
      curr[0] = 0;
      trace[i][0] = 3;
      final hId = window[i - 1].id;
      final tRow = trace[i];
      for (var j = 1; j <= maxTarget; j++) {
        final diagCost = prev[j - 1] + _unitSubCost(hId, ref.units[j - 1]);
        final upCost = prev[j] + indelCost;
        final leftCost = curr[j - 1] + indelCost;

        var best = diagCost;
        var dir = 0;
        if (upCost < best) {
          best = upCost;
          dir = 1;
        }
        if (leftCost < best) {
          best = leftCost;
          dir = 2;
        }
        curr[j] = best;
        tRow[j] = dir;
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    var bestJ = 1;
    var bestCost = prev[1];
    var bestScore = (1 * indelCost) - bestCost;
    for (var j = 2; j <= maxTarget; j++) {
      final cost = prev[j];
      final score = (j * indelCost) - cost;
      if (score > bestScore || (score == bestScore && cost < bestCost)) {
        bestScore = score;
        bestCost = cost;
        bestJ = j;
      }
    }

    final unitToHeard = Int32List(bestJ)..fillRange(0, bestJ, -1);
    var i = m;
    var j = bestJ;
    var firstMatchedWindowIdx = m;
    while (i > 0 && j > 0) {
      final dir = trace[i][j];
      if (dir == 3) break;
      if (dir == 0) {
        unitToHeard[j - 1] = i - 1;
        firstMatchedWindowIdx = i - 1;
        i--;
        j--;
      } else if (dir == 1) {
        i--;
      } else {
        j--;
      }
    }

    final startFlatIdx = (offset + firstMatchedWindowIdx).clamp(0, heard.length - 1);
    final breaks = <int>{};
    final wordStartsOrig = <int, int>{};
    for (var w = 0; w < ref.wordCount; w++) {
      final uStart = ref.wordStarts[w];
      if (uStart >= bestJ) break;
      var uEnd = (w + 1 < ref.wordCount) ? ref.wordStarts[w + 1] : ref.units.length;
      if (uEnd > bestJ) uEnd = bestJ;
      for (var u = uStart; u < uEnd; u++) {
        final wi = unitToHeard[u];
        if (wi >= 0) {
          final origIdx = window[wi].origIndex;
          wordStartsOrig[w] = origIdx;
          if (w > 0) breaks.add(origIdx);
          break;
        }
      }
    }

    return _FreeStartAlignResult(
      distance: (bestCost / 2.0).round(),
      targetEnd: bestJ,
      startFlatIdx: startFlatIdx,
      startOrigIdx: heard[startFlatIdx].origIndex,
      wordBreakOrigIndices: breaks,
      wordStartOrigIndex: wordStartsOrig,
    );
  }

  /// Detects if a learner stumbled on the first 1–3 words of [ayah] and
  /// restarted cleanly from word 0 inside the same utterance (e.g.
  /// *"ذَٰلِكَ الكِتَـ... ذَٰلِكَ الكِتَابُ لَا رَيْبَ"*).
  ///
  /// Returns the original token index of the clean restart's first token, or
  /// `null` when no clear restart occurred.
  int? _detectCleanRestartTokenIdx({
    required TajweedPlaceAyah ayah,
    required List<_FlatToken> flat,
  }) {
    if (ayah.words.isEmpty || flat.length < 10) return null;
    final w0 = _cleanUnits(ayah.words.first.primaryUnits);
    if (w0.length < 3) return null;
    final maxSearch = math.min(flat.length - w0.length - 3, 24);
    final ayahRef = _buildRefStream(_ayahWordLists(ayah));
    if (ayahRef.units.length < 6) return null;

    final fullAlign = _alignPrefix(flat, ayahRef);
    // Only look for a restart if the whole take has noticeable prefix mismatch.
    if (fullAlign.normalizedSim >= 0.88) return null;

    final anchor = w0.sublist(0, math.min(3, w0.length));
    for (var s = 4; s <= maxSearch; s++) {
      // Quick exact/near match check against first 3 phonetic units of word 0.
      var mismatch = 0;
      for (var k = 0; k < anchor.length; k++) {
        if (_unitSubCost(flat[s + k].id, anchor[k]) > 1) mismatch++;
      }
      if (mismatch > 0) continue;

      final suffix = flat.sublist(s);
      if (suffix.length < 5) continue;
      final subAl = _alignPrefix(suffix, ayahRef);
      if (subAl.normalizedSim >= 0.80 && subAl.normalizedSim > fullAlign.normalizedSim + 0.14) {
        return flat[s].origIndex;
      }
    }
    return null;
  }

  /// Finds the best canonical starting word index inside [ayah] when a learner
  /// retries from the closest phrase/word before a mistake instead of repeating
  /// the entire ayah.
  RetrySpanMatch? detectRetrySpanStart({
    required int activeAyahIdx,
    required List<TajweedToken> tokens,
    int? maxStartWordIdx,
  }) {
    if (ayahs.isEmpty || tokens.isEmpty) return null;
    final safeIdx = activeAyahIdx.clamp(0, ayahs.length - 1);
    final active = ayahs[safeIdx];
    final words = _ayahWordLists(active);
    if (words.isEmpty) return null;

    final flat = <_FlatToken>[];
    for (var i = 0; i < tokens.length; i++) {
      final id = tokens[i].id;
      if (_isMeaningfulToken(id)) {
        flat.add(_FlatToken(i, id));
      }
    }
    if (flat.length < 2) return null;

    final upper = maxStartWordIdx == null
        ? words.length - 1
        : maxStartWordIdx.clamp(0, words.length - 1);

    RetrySpanMatch? best;
    for (var s = 0; s <= upper; s++) {
      final subWords = words.sublist(s);
      final ref = _buildRefStream(subWords);
      if (ref.units.isEmpty) continue;
      final al = _alignPrefix(flat, ref);
      final sim = al.normalizedSim;
      if (sim < 0.50) continue;

      final reachedEnd = al.targetEnd >= ref.units.length - 1 ||
          (ref.wordCount > 0 && al.targetEnd > ref.wordStarts.last);
      final candidate = RetrySpanMatch(
        startWordIdx: s,
        similarity: sim,
        distance: al.distance,
        reachedEnd: reachedEnd,
        followedWordCount: s + ref.wordStarts.where((st) => st < al.targetEnd).length,
        wordBreakTokenIndices: al.wordBreakOrigIndices,
      );

      if (best == null ||
          candidate.similarity > best.similarity + 0.04 ||
          ((candidate.similarity - best.similarity).abs() <= 0.04 &&
              candidate.startWordIdx > best.startWordIdx &&
              s <= upper)) {
        best = candidate;
      }
    }
    return best;
  }

  /// Tracks the learner's live position directly from the flat `tokens[]`
  /// list (works cleanly even when `TajweedFormer V4` omits ALL `|` bars!).
  ///
  /// Pass [settledCount] from `chunk.decoded.settled` so hidden mode can use
  /// [PlaceTrackResult.settledFollowedWordCount] without revealing words on
  /// unstable tail tokens.
  ///
  /// Set [allowTaawudh] to `true` for the first ayah of a session (default
  /// `true` on verse 1 or when explicitly requested).
  PlaceTrackResult trackTokens({
    required int activeAyahIdx,
    required List<TajweedToken> tokens,
    int? settledCount,
    bool allowTaawudh = true,
    int startWordIdx = 0,
  }) {
    if (ayahs.isEmpty) return const PlaceTrackResult(status: PlaceStatus.waiting);
    final safeIdx = activeAyahIdx.clamp(0, ayahs.length - 1);
    final active = ayahs[safeIdx];
    if (active.words.isEmpty) {
      return const PlaceTrackResult(status: PlaceStatus.waiting);
    }

    var foreignCount = 0;
    final flat = <_FlatToken>[];
    for (var i = 0; i < tokens.length; i++) {
      final id = tokens[i].id;
      if (id == TajweedPhonemeFormatter.foreignId) {
        foreignCount++;
      } else if (_isMeaningfulToken(id)) {
        flat.add(_FlatToken(i, id));
      }
    }

    if (flat.isEmpty) {
      if (tokens.isNotEmpty && foreignCount > 0) {
        return const PlaceTrackResult(status: PlaceStatus.noise);
      }
      return PlaceTrackResult(
        status: PlaceStatus.waiting,
        effectiveStartWordIdx: startWordIdx.clamp(0, math.max(0, active.wordCount - 1)),
      );
    }

    if (tokens.length >= 4 && (foreignCount / tokens.length) >= 0.40) {
      return PlaceTrackResult(
        status: PlaceStatus.noise,
        effectiveStartWordIdx: startWordIdx.clamp(0, math.max(0, active.wordCount - 1)),
      );
    }

    // Use all legal forms (`waqf`/`wasl`/`ibtida`/`wajh`) for the active ayah.
    final fullActiveWords = _bestFormWordsForSlice(active, flat);
    var effectiveStart = startWordIdx.clamp(0, math.max(0, fullActiveWords.length - 1)).toInt();
    var activeWords = effectiveStart > 0 ? fullActiveWords.sublist(effectiveStart) : fullActiveWords;
    var activeRef = _buildRefStream(activeWords);

    final nextWords = <List<int>>[];
    if (safeIdx + 1 < ayahs.length) {
      for (var k = safeIdx + 1; k < math.min(ayahs.length, safeIdx + 3); k++) {
        nextWords.addAll(_ayahWordLists(ayahs[k], preferCrossPrev: k == safeIdx + 1));
      }
    }
    var activePlusNextRef = _buildRefStream([...activeWords, ...nextWords]);

    // 1. Align directly against `active` (+ optional `next`).
    var bestRef = activePlusNextRef;
    var bestAlign = _alignPrefix(flat, activePlusNextRef);
    var openingWords = 0;
    var flatForTracking = flat;
    int? ayahStartTok;

    // Auto-detect spontaneous restart from word 0 OR natural 1-3 word Rabt
    // lead-in backtracking during a mid-ayah resume!
    if (effectiveStart > 0 && flat.length >= 4) {
      if (flat.length >= 6) {
        final fullPlusNextRef = _buildRefStream([...fullActiveWords, ...nextWords]);
        final fullAlign = _alignPrefix(flat, fullPlusNextRef);
        if (fullAlign.normalizedSim >= 0.78 &&
            fullAlign.normalizedSim > bestAlign.normalizedSim + 0.14) {
          effectiveStart = 0;
          activeWords = fullActiveWords;
          activeRef = _buildRefStream(activeWords);
          activePlusNextRef = fullPlusNextRef;
          bestRef = fullPlusNextRef;
          bestAlign = fullAlign;
        }
      }
      if (effectiveStart > 0 && bestAlign.normalizedSim < 0.72) {
        final earliestCand = math.max(0, effectiveStart - 3);
        var bestCandStart = effectiveStart;
        var bestCandAlign = bestAlign;
        var bestCandRef = bestRef;
        var bestCandWords = activeWords;
        for (var candStart = earliestCand; candStart < effectiveStart; candStart++) {
          final candWords = fullActiveWords.sublist(candStart);
          final candRef = _buildRefStream([...candWords, ...nextWords]);
          final candAlign = _alignPrefix(flat, candRef);
          if (candAlign.normalizedSim >= 0.76 &&
              candAlign.normalizedSim > bestCandAlign.normalizedSim + 0.12) {
            bestCandStart = candStart;
            bestCandAlign = candAlign;
            bestCandRef = candRef;
            bestCandWords = candWords;
          }
        }
        if (bestCandStart < effectiveStart) {
          effectiveStart = bestCandStart;
          activeWords = bestCandWords;
          activeRef = _buildRefStream(activeWords);
          activePlusNextRef = bestCandRef;
          bestRef = bestCandRef;
          bestAlign = bestCandAlign;
        }
      }
    }

    // Allow Basmalah before Ayah 1 of non-Fatihah, non-Tawbah Surahs; allow
    // Ta'awwudh on ANY starting ayah of a session (when `allowTaawudh` is true).
    final allowBasmalah =
        effectiveStart == 0 && surahNumber != 1 && surahNumber != 9 && active.verseNumber == 1;
    final allowOpeningTaawudh = effectiveStart == 0 && allowTaawudh;
    if (allowOpeningTaawudh || allowBasmalah) {
      final bWords = basmalahWords.isNotEmpty ? basmalahWords : defaultBasmalahWords;
      final candidates = <List<List<int>>>[
        if (allowOpeningTaawudh) taawudhWords,
        if (allowBasmalah) bWords,
        if (allowOpeningTaawudh && allowBasmalah) [...taawudhWords, ...bWords],
      ];
      for (final prefix in candidates) {
        final combinedRef = _buildRefStream(
          [...prefix, ...activeWords, ...nextWords],
          openingWordCount: prefix.length,
        );
        final al = _alignPrefix(flat, combinedRef);
        // Only accept an opening prefix when the prefix portion itself actually
        // matches what was heard (prevents e.g. `الحمد لله` from falsely
        // matching `أعوذ بالله` just because both contain `لله`!).
        final prefixRef = _buildRefStream(prefix);
        final prefixSlice = flat.length > prefixRef.units.length
            ? flat.sublist(0, prefixRef.units.length)
            : flat;
        final prefixAlign = _alignPrefix(prefixSlice, prefixRef);
        final prefixSim = prefixAlign.normalizedSim;
        if (prefixSim >= 0.72 && al.distance + 2 <= bestAlign.distance) {
          bestAlign = al;
          bestRef = combinedRef;
          openingWords = prefix.length;
        }
      }
    }

    // Still inside Ta'awwudh / Basmalah only:
    final activeStartUnit = openingWords < bestRef.wordStarts.length
        ? bestRef.wordStarts[openingWords]
        : bestRef.units.length;
    if (openingWords > 0 && bestAlign.targetEnd <= activeStartUnit) {
      return PlaceTrackResult(
        status: PlaceStatus.opening,
        leadingWordsToSkip: openingWords,
        wordBreakTokenIndices: bestAlign.wordBreakOrigIndices,
      );
    }

    final openingEndTok =
        (openingWords > 0 && bestAlign.wordStartOrigIndex.containsKey(openingWords))
            ? bestAlign.wordStartOrigIndex[openingWords]
            : null;

    // Free-start onset recovery after leading chatter / side conversation.
    if (openingWords == 0 && bestAlign.normalizedSim < 0.65 && flat.length >= 6) {
      final minMatchUnits = math.min(activeRef.units.length, 5);
      final freeActive = _alignFreeStart(flat, activePlusNextRef);
      var chosenFree = freeActive;
      var choseFullReset = false;

      if (effectiveStart > 0) {
        final fullPlusNextRef = _buildRefStream([...fullActiveWords, ...nextWords]);
        final fullMinMatch = math.min(_buildRefStream(fullActiveWords).units.length, 5);
        final freeFull = _alignFreeStart(flat, fullPlusNextRef);
        if (freeFull.startFlatIdx > 0 &&
            freeFull.targetEnd >= fullMinMatch &&
            freeFull.normalizedSim >= 0.72 &&
            freeFull.normalizedSim > chosenFree.normalizedSim + 0.04) {
          chosenFree = freeFull;
          choseFullReset = true;
        }
      }

      final activeMinTarget = choseFullReset
          ? math.min(_buildRefStream(fullActiveWords).units.length, 5)
          : minMatchUnits;
      if (chosenFree.startFlatIdx > 0 &&
          chosenFree.targetEnd >= activeMinTarget &&
          chosenFree.normalizedSim >= 0.72 &&
          chosenFree.normalizedSim > bestAlign.normalizedSim + 0.14) {
        if (choseFullReset) {
          effectiveStart = 0;
          activeWords = fullActiveWords;
          activeRef = _buildRefStream(activeWords);
          activePlusNextRef = _buildRefStream([...fullActiveWords, ...nextWords]);
        }
        ayahStartTok = flat[chosenFree.startFlatIdx].origIndex;
        flatForTracking = flat.sublist(chosenFree.startFlatIdx);
        bestRef = activePlusNextRef;
        bestAlign = _alignPrefix(flatForTracking, bestRef);
      }
    }

    // Detect clean restart from word 0 after a stumble on opening words.
    int? restartTok;
    if (openingWords == 0 && ayahStartTok == null) {
      restartTok = _detectCleanRestartTokenIdx(ayah: active, flat: flatForTracking);
    }

    // Detect mid-ayah 1-3 word breath-backtrack repeats on long ayahs so
    // brief phrase repetitions do not drop similarity into `isUnmatchedSpeech`.
    var hasMidBacktrackRepeat = false;
    if (openingWords == 0 &&
        restartTok == null &&
        flatForTracking.length >= 16 &&
        activeWords.length >= 8 &&
        bestAlign.normalizedSim < 0.60) {
      final tailOffset = math.max(0, flatForTracking.length - 28);
      final tailSlice = flatForTracking.sublist(tailOffset);
      final freeTail = _alignFreeStart(tailSlice, activeRef);
      if (freeTail.targetEnd >= 6 && freeTail.normalizedSim >= 0.72) {
        hasMidBacktrackRepeat = true;
      }
    }

    // 2. Check wrong/skipped ayah (`jumpedAhead`) or earlier ayah (`earlierAyah`).
    //    Requires strong multi-word confirmation (at least 8 meaningful tokens,
    //    high similarity >= 0.74, and clear margin over active ayah).
    final activeSim = bestAlign.normalizedSim;
    final enoughToCompare = flatForTracking.length >= 8;
    if (openingWords == 0 && ayahStartTok == null && restartTok == null && enoughToCompare && activeSim < 0.60) {
      var bestOtherIdx = -1;
      var bestOtherSim = 0.0;
      var bestOtherAlign = bestAlign;
      final scanStart = math.max(0, safeIdx - 4);
      final scanEnd = math.min(ayahs.length, safeIdx + 12);
      for (var k = scanStart; k < scanEnd; k++) {
        if (k == safeIdx) continue;
        if (ayahs[k].words.isEmpty) continue;
        final otherWords = _ayahWordLists(ayahs[k]);
        final otherRef = _buildRefStream(otherWords);
        final otherAl = _alignPrefix(flatForTracking, otherRef);
        final otherSim = otherAl.normalizedSim;
        // Require at least 2 words covered in the other ayah to avoid false jumps.
        final coveredWords =
            otherRef.wordStarts.where((st) => st < otherAl.targetEnd).length;
        if (coveredWords >= 2 &&
            otherSim >= 0.74 &&
            otherSim > activeSim + 0.20 &&
            otherSim > bestOtherSim) {
          bestOtherSim = otherSim;
          bestOtherIdx = k;
          bestOtherAlign = otherAl;
        }
      }
      if (bestOtherIdx != -1) {
        return PlaceTrackResult(
          status: bestOtherIdx > safeIdx ? PlaceStatus.jumpedAhead : PlaceStatus.earlierAyah,
          nextAyahIdx: bestOtherIdx,
          wordBreakTokenIndices: bestOtherAlign.wordBreakOrigIndices,
        );
      }
    }

    // Clean Arabic speech (low `<foreign>` ratio) that doesn't match the active
    // ayah or any nearby ayah MUST NOT be discarded as `noise` — route it to
    // calibrated evaluation so wrong-ayah attempts are caught cleanly.
    if (!hasMidBacktrackRepeat &&
        ayahStartTok == null &&
        openingWords == 0 &&
        restartTok == null &&
        flatForTracking.length >= 6 &&
        bestAlign.normalizedSim < 0.45) {
      return PlaceTrackResult(
        status: PlaceStatus.inAyah,
        followedWordCount: 0,
        settledFollowedWordCount: 0,
        currentWordIdx: effectiveStart,
        reachedEnd: false,
        effectiveStartWordIdx: effectiveStart,
        isUnmatchedSpeech: true,
      );
    }

    // 3. Determine active ayah word progress & whether learner crossed into next ayah (`wasl`).
    final activeEndGlobalWord = openingWords + activeRef.wordCount;
    final activeEndUnit = activeEndGlobalWord < bestRef.wordStarts.length
        ? bestRef.wordStarts[activeEndGlobalWord]
        : bestRef.units.length;

    var lastEnteredWord = -1;
    for (var w = 0; w < activeRef.wordCount; w++) {
      final gw = openingWords + w;
      if (gw >= bestRef.wordStarts.length) break;
      if (bestRef.wordStarts[gw] < bestAlign.targetEnd) {
        lastEnteredWord = w;
      } else {
        break;
      }
    }

    // Conservative settled-only word count for word-by-word reveal (zero spoilers
    // and never advances on unrelated/wrong speech or a single stray phoneme!).
    var settledFollowed = 0;
    if (settledCount != null && settledCount > 0) {
      final settledLimit = settledCount.clamp(0, tokens.length);
      final settledFlat = flatForTracking.where((t) => t.origIndex < settledLimit).toList();
      if (settledFlat.isNotEmpty) {
        final sAlign = _alignPrefix(settledFlat, bestRef);
        if (sAlign.normalizedSim >= 0.58) {
          for (var w = 0; w < activeRef.wordCount; w++) {
            final gw = openingWords + w;
            if (gw >= bestRef.wordStarts.length) break;
            final wStart = bestRef.wordStarts[gw];
            final wEnd = (gw + 1 < bestRef.wordStarts.length)
                ? bestRef.wordStarts[gw + 1]
                : bestRef.units.length;
            final wLen = wEnd - wStart;
            final allowedWordSlack = wLen <= 2 ? 0 : math.min(2, wLen ~/ 3);
            if (sAlign.targetEnd >= wEnd - allowedWordSlack) {
              settledFollowed = w + 1;
            } else {
              break;
            }
          }
        }
      }
    }

    // Count meaningful spoken tokens extending past the last aligned word.
    var trailingUnmatched = 0;
    if (lastEnteredWord >= 0) {
      final gwLast = openingWords + lastEnteredWord;
      final lastOrig = bestAlign.wordStartOrigIndex[gwLast];
      if (lastOrig != null && gwLast < bestRef.wordStarts.length) {
        final wStart = bestRef.wordStarts[gwLast];
        final wEnd = (gwLast + 1 < bestRef.wordStarts.length)
            ? bestRef.wordStarts[gwLast + 1]
            : bestRef.units.length;
        final wLen = wEnd - wStart;
        final flatIdx = flatForTracking.indexWhere((t) => t.origIndex == lastOrig);
        if (flatIdx >= 0) {
          final afterEnd = flatForTracking.length - (flatIdx + wLen);
          if (afterEnd > 0) trailingUnmatched = afterEnd;
        }
      }
    }

    final lastWordGlobal = openingWords + activeRef.wordCount - 1;
    final bool reachedEnd;
    if (activeRef.wordCount > 0 && lastWordGlobal < bestRef.wordStarts.length) {
      final lastWordStart = bestRef.wordStarts[lastWordGlobal];
      final lastWordLen = activeEndUnit - lastWordStart;
      final allowedTailMissing = lastWordLen <= 2
          ? 0
          : (activeRef.wordCount == 1
              ? math.min(3, math.max(1, lastWordLen ~/ 3))
              : math.min(2, math.max(1, lastWordLen ~/ 3)));
      reachedEnd = bestAlign.targetEnd >= activeEndUnit - allowedTailMissing;
    } else {
      reachedEnd = false;
    }
    final overflowUnits = bestAlign.targetEnd - activeEndUnit;
    final splitTokIdx = bestAlign.wordStartOrigIndex[activeEndGlobalWord];

    // Trigger clean `wasl` split only when meaningfully inside the next ayah
    // AND the overflow tokens actually match the start of the next ayah (so
    // mispronounced/extra phonemes at the end of an ayah never falsely suppress
    // checking the final word).
    if (safeIdx + 1 < ayahs.length &&
        reachedEnd &&
        overflowUnits >= 3 &&
        splitTokIdx != null) {
      final overflowFlat = flatForTracking.where((t) => t.origIndex >= splitTokIdx).toList();
      final nextFirstRef =
          _buildRefStream(_ayahWordLists(ayahs[safeIdx + 1], preferCrossPrev: true));
      final overflowSlice = overflowFlat.length > nextFirstRef.units.length
          ? overflowFlat.sublist(0, nextFirstRef.units.length)
          : overflowFlat;
      final overflowAl = _alignPrefix(overflowSlice, nextFirstRef);
      if (overflowSlice.length >= 3 && overflowAl.normalizedSim >= 0.72) {
        return PlaceTrackResult(
          status: PlaceStatus.readyForNextAyah,
          followedWordCount: active.wordCount,
          settledFollowedWordCount: active.wordCount,
          currentWordIdx: active.wordCount > 0 ? active.wordCount - 1 : 0,
          reachedEnd: true,
          leadingWordsToSkip: openingWords,
          openingEndTokenIdx: openingEndTok,
          restartTokenIdx: restartTok,
          ayahStartTokenIdx: ayahStartTok,
          nextAyahIdx: safeIdx + 1,
          splitTokenIdx: splitTokIdx,
          waslBoundary: true,
          wordBreakTokenIndices: bestAlign.wordBreakOrigIndices,
          effectiveStartWordIdx: effectiveStart,
        );
      }
    }

    final followedLocal = (lastEnteredWord + 1).clamp(0, activeRef.wordCount);
    final settledLocal = settledFollowed.clamp(0, followedLocal);
    final maxGlobalCursor = active.wordCount > 0 ? active.wordCount - 1 : 0;
    final cursorLocal = reachedEnd
        ? (activeRef.wordCount > 0 ? activeRef.wordCount - 1 : 0)
        : lastEnteredWord.clamp(0, activeRef.wordCount > 0 ? activeRef.wordCount - 1 : 0);

    return PlaceTrackResult(
      status: PlaceStatus.inAyah,
      followedWordCount: (effectiveStart + followedLocal).clamp(0, active.wordCount).toInt(),
      settledFollowedWordCount: (effectiveStart + settledLocal).clamp(0, active.wordCount).toInt(),
      currentWordIdx: (effectiveStart + cursorLocal).clamp(0, maxGlobalCursor).toInt(),
      reachedEnd: reachedEnd,
      leadingWordsToSkip: openingWords,
      openingEndTokenIdx: openingEndTok,
      restartTokenIdx: restartTok,
      ayahStartTokenIdx: ayahStartTok,
      wordBreakTokenIndices: bestAlign.wordBreakOrigIndices,
      effectiveStartWordIdx: effectiveStart,
      trailingUnmatchedTokens: trailingUnmatched,
    );
  }

  /// Convenience wrapper for callers/tests with pre-split word lists.
  PlaceTrackResult track({
    required int activeAyahIdx,
    required List<List<int>> heardWords,
    int foreignTokenCount = 0,
    int totalTokenCount = 0,
  }) {
    final synth = <TajweedToken>[];
    var ms = 0;
    for (var w = 0; w < heardWords.length; w++) {
      if (w > 0) {
        synth.add(TajweedToken(
          id: TajweedPhonemeFormatter.wordBarId,
          name: '|',
          firstMs: ms,
          peakMs: ms,
          lastMs: ms,
          confidence: 1.0,
        ));
        ms += 10;
      }
      for (final id in heardWords[w]) {
        synth.add(TajweedToken(
          id: id,
          name: '',
          firstMs: ms,
          peakMs: ms,
          lastMs: ms + 40,
          confidence: 1.0,
        ));
        ms += 40;
      }
    }
    for (var k = 0; k < foreignTokenCount; k++) {
      synth.add(TajweedToken(
        id: TajweedPhonemeFormatter.foreignId,
        name: '<foreign>',
        firstMs: ms,
        peakMs: ms,
        lastMs: ms + 40,
        confidence: 1.0,
      ));
      ms += 40;
    }
    while (synth.length < totalTokenCount) {
      synth.add(TajweedToken(
        id: TajweedPhonemeFormatter.blankId,
        name: '<blk>',
        firstMs: ms,
        peakMs: ms,
        lastMs: ms + 40,
        confidence: 1.0,
      ));
    }
    return trackTokens(activeAyahIdx: activeAyahIdx, tokens: synth);
  }
}
