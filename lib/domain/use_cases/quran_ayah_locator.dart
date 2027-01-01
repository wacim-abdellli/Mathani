import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

import '../../domain/models/quran_models.dart';
import 'fsrs_and_recall.dart' show kHafsEditionId;
import 'tajweed_phoneme_formatter.dart';

/// Top-level isolate-safe builder for `Isolate.run(...)`.
/// Never captures widget or controller state.
QuranAyahLocator buildQuranAyahLocatorFromRecords(
  List<({int surah, int ayah, String text})> records,
) =>
    QuranAyahLocator.fromCompactRecords(records);

/// Runs [buildQuranAyahLocatorFromRecords] inside a clean background isolate
/// with zero enclosing instance scope (never captures `this` / `AudioPlayer`).
Future<QuranAyahLocator> buildQuranAyahLocatorInIsolate(
  List<({int surah, int ayah, String text})> records,
) =>
    Isolate.run(() => buildQuranAyahLocatorFromRecords(records));

/// One ranked match candidate returned by [QuranAyahLocator].
class AyahLocateCandidate {
  const AyahLocateCandidate({
    required this.surah,
    required this.ayah,
    required this.similarity,
    required this.matchedPrefixLen,
    required this.candidateLen,
    this.isStartAligned = true,
  });

  final int surah;
  final int ayah;

  /// Normalized phonetic-skeleton similarity (`0.0 .. 1.0`).
  final double similarity;

  /// Number of consonants matched from the verse skeleton.
  final int matchedPrefixLen;

  /// Total consonants in this single verse's skeleton.
  final int candidateLen;

  /// `true` when aligned from the start of the ayah (rather than mid-ayah).
  final bool isStartAligned;
}

/// Result of offline phonetic-skeleton auto-detection across all 6,236 Hafs ayahs.
///
/// Strictly for **navigation & starting-position detection** — never judges
/// mistakes or scores recitation accuracy.
class AyahLocateResult {
  const AyahLocateResult({
    this.exactMatch,
    this.candidates = const [],
    this.confidence = 0.0,
    this.margin = 0.0,
    this.strippedOpening = false,
    this.spokenLength = 0,
    this.isPausedOrFinal = false,
  });

  final AyahLocateCandidate? exactMatch;
  final List<AyahLocateCandidate> candidates;
  final double confidence;
  final double margin;
  final bool strippedOpening;
  final int spokenLength;
  final bool isPausedOrFinal;

  bool get isConfidentLock => exactMatch != null;

  bool get needsDisambiguation =>
      exactMatch == null &&
      spokenLength >= 9 &&
      confidence >= 0.74 &&
      candidates.length >= 2;

  bool get shouldShowCandidates =>
      exactMatch == null &&
      candidates.isNotEmpty &&
      ((spokenLength >= 8 && confidence >= 0.70) ||
          (isPausedOrFinal && spokenLength >= 5 && confidence >= 0.72));
}

/// Fast, 100% offline phonetic-skeleton locator over all 6,236 Hafs verses.
///
/// Maps both written canonical Arabic (`text_uthmani` preferred so `ة` and exact
/// spellings are preserved) and spoken `TajweedFormer V4` token streams onto the
/// same **25 non-glide consonant** skeleton (`ب ت ث ج ح خ د ذ ر ز س ش ص ض ط ظ ع غ ف ق ك ل م ن ه`):
/// - Expands opening `Muqatta'at` (`الم`, `يس`, `حم`, `طه`, ...) to spoken letter names.
/// - Rolling multi-ayah skeleton window per verse so continuous recitation across
///   ayah boundaries (`1:1+1:2`, `1:2+1:3`, `112:1+112:2`, `78:1+78:2`, `2:5+2:6`)
///   never drops similarity below threshold.
/// - Multiple query windows (opening, noise-trimmed, and sliding tails) so leading
///   chatter or noisy starts never blind detection.
/// - Free-start substring matching inside each ayah for mid-ayah starts (`2:2`, `2:255`).
/// - Basmalah guard: during live streaming (`!isPausedOrFinal`), refuses to lock
///   prematurely onto `1:1` right at the end of Basmalah (`<= 15` consonants) so
///   `Basmalah + 2:4` cleanly transitions to `2:4`.
class QuranAyahLocator {
  QuranAyahLocator._(this._entries, this._trigramIndex);

  /// 25 non-glide Arabic consonants shared by written Arabic and TajweedFormer IDs `3..27`.
  static const List<String> _alphabet = [
    'ب', 'ت', 'ث', 'ج', 'ح', 'خ', 'د', 'ذ', 'ر', 'ز',
    'س', 'ش', 'ص', 'ض', 'ط', 'ظ', 'ع', 'غ', 'ف', 'ق',
    'ك', 'ل', 'م', 'ن', 'ه',
  ];

  static final Map<int, int> _charCodeToIdx = {
    for (var i = 0; i < _alphabet.length; i++) _alphabet[i].codeUnitAt(0): i,
  };

  /// Sun letters where preceding `ال`'s `ل` is silent (excluding `ل` itself).
  static const Set<int> _silentSunCodes = {
    0x062A, // ت
    0x062B, // ث
    0x062F, // د
    0x0630, // ذ
    0x0631, // ر
    0x0632, // ز
    0x0633, // س
    0x0634, // ش
    0x0635, // ص
    0x0636, // ض
    0x0637, // ط
    0x0638, // ظ
    0x0646, // ن
  };

  /// Normalized Arabic relative-pronoun / divine-name prefixes where Uthmani
  /// writes a single `ل` that is phonetically geminated (so `ل` MUST be kept).
  static const Set<String> _keepLamForms = {
    'الله',
    'الذي',
    'الذين',
    'التي',
    'اللاتي',
    'اللايي',
    'اللائي',
    'اللذان',
    'اللذين',
    'اللتان',
    'اللتين',
  };

  static const Map<String, String> _muqattaatMap = {
    'الم': 'الف لام ميم',
    'المص': 'الف لام ميم صاد',
    'المر': 'الف لام ميم را',
    'الر': 'الف لام را',
    'كهيعص': 'كاف ها يا عين صاد',
    'طه': 'طا ها',
    'طسم': 'طا سين ميم',
    'طس': 'طا سين',
    'يس': 'يا سين',
    'ص': 'صاد',
    'حم': 'حا ميم',
    'عسق': 'عين سين قاف',
    'ق': 'قاف',
    'ن': 'نون',
  };

  static const String _taawudhSkeleton = 'عذبلهمنشطنرجم';
  static const String _basmalahSkeleton = 'بسملهرحمنرحم';

  static final int _taCode = 'ت'.codeUnitAt(0);
  static final int _haCode = 'ه'.codeUnitAt(0);
  static final int _noonIdx = _charCodeToIdx['ن'.codeUnitAt(0)]!;
  static final int _meemIdx = _charCodeToIdx['م'.codeUnitAt(0)]!;
  static final int _baIdx = _charCodeToIdx['ب'.codeUnitAt(0)]!;
  static final int _raIdx = _charCodeToIdx['ر'.codeUnitAt(0)]!;
  static final int _lamIdx = _charCodeToIdx['ل'.codeUnitAt(0)]!;

  static const int _prefixBit = 1 << 20;
  static const int _entryMask = _prefixBit - 1;

  final List<_LocatorEntry> _entries;
  final Map<int, List<int>> _trigramIndex;

  int get entryCount => _entries.length;

  /// Builds the inverted trigram index from compact `(surah, ayah, text)` records.
  factory QuranAyahLocator.fromCompactRecords(
    List<({int surah, int ayah, String text})> records,
  ) {
    final bySurah = <int, List<({int ayah, Uint8List skel})>>{};
    for (final rec in records) {
      if (rec.text.isEmpty) continue;
      final skel = skeletonIdsFromWrittenText(rec.text);
      if (skel.isEmpty) continue;
      (bySurah[rec.surah] ??= <({int ayah, Uint8List skel})>[])
          .add((ayah: rec.ayah, skel: skel));
    }

    final entries = <_LocatorEntry>[];
    final trigrams = <int, List<int>>{};
    final surahNums = bySurah.keys.toList()..sort();

    for (final s in surahNums) {
      final list = bySurah[s]!..sort((a, b) => a.ayah.compareTo(b.ayah));
      for (var i = 0; i < list.length; i++) {
        final cur = list[i];
        final rolling = <int>[...cur.skel];
        var j = i + 1;
        while (rolling.length < 56 && j < list.length) {
          final nxt = list[j].skel;
          if (nxt.isNotEmpty) {
            final startOffset =
                rolling.isNotEmpty && rolling.last == nxt[0] ? 1 : 0;
            for (var k = startOffset; k < nxt.length; k++) {
              rolling.add(nxt[k]);
              if (rolling.length >= 64) break;
            }
          }
          j++;
        }
        final rollingBytes = Uint8List.fromList(
          rolling.length > 64 ? rolling.sublist(0, 64) : rolling,
        );
        final entryIdx = entries.length;
        entries.add(_LocatorEntry(
          surah: s,
          ayah: cur.ayah,
          singleLen: cur.skel.length,
          rollingSkel: rollingBytes,
        ));

        final seenKeys = <int>{};
        final prefixLimit = math.min(cur.skel.length, 16);
        for (var kPos = 0; kPos + 2 < rollingBytes.length; kPos++) {
          final key = (rollingBytes[kPos] << 10) |
              (rollingBytes[kPos + 1] << 5) |
              rollingBytes[kPos + 2];
          if (!seenKeys.add(key)) continue;
          final encoded = kPos < prefixLimit ? (entryIdx | _prefixBit) : entryIdx;
          (trigrams[key] ??= <int>[]).add(encoded);
        }
      }
    }

    return QuranAyahLocator._(entries, trigrams);
  }

  /// Builds the inverted trigram index once from canonical Hafs verses.
  /// Prefers `textUthmani` over `searchNormalized` so `ة` and exact spellings stay intact.
  factory QuranAyahLocator.fromVerses(List<CanonicalVerse> hafsVerses) {
    final records = <({int surah, int ayah, String text})>[
      for (final v in hafsVerses)
        if (v.editionId == kHafsEditionId)
          (
            surah: v.surahNumber,
            ayah: v.verseNumber,
            text: v.textUthmani.isNotEmpty ? v.textUthmani : v.searchNormalized,
          ),
    ];
    return QuranAyahLocator.fromCompactRecords(records);
  }

  /// Normalizes a written Arabic verse into the shared 25-consonant skeleton string.
  static String skeletonFromWrittenText(String text) {
    final ids = skeletonIdsFromWrittenText(text);
    final sb = StringBuffer();
    for (final id in ids) {
      sb.write(_alphabet[id]);
    }
    return sb.toString();
  }

  /// Normalizes a spoken `TajweedToken` stream into the shared 25-consonant skeleton string.
  static String skeletonFromTokens(List<TajweedToken> tokens) {
    final ids = skeletonIdsFromTokens(tokens);
    final sb = StringBuffer();
    for (final id in ids) {
      sb.write(_alphabet[id]);
    }
    return sb.toString();
  }

  /// Converts written Arabic text (Uthmani or `search_normalized`) into compact
  /// consonant IDs (`0..24`), expanding opening Muqatta'at to spoken letter names.
  static Uint8List skeletonIdsFromWrittenText(String raw) {
    final cleaned = raw
        .replaceAll(
          RegExp(
            r'[\u0610-\u061A\u064B-\u065F\u0670\u06D6-\u06ED\u0640\u0660-\u0669\u06F0-\u06F9\u200C-\u200F\uFEFF\u00A0]',
          ),
          '',
        )
        .replaceAll(RegExp(r'[أإآٱ]'), 'ا')
        .replaceAll('ة', 'ت')
        .replaceAll(RegExp(r'[ىئؤء]'), '')
        .trim();

    if (cleaned.isEmpty) return Uint8List(0);
    var words = cleaned.split(RegExp(r'\s+'));
    if (words.isNotEmpty) {
      final expansion = _muqattaatMap[words.first];
      if (expansion != null) {
        words = [...expansion.split(' '), ...words.sublist(1)];
      }
    }
    final rawIds = <int>[];

    for (var wi = 0; wi < words.length; wi++) {
      final word = words[wi];
      if (word.isEmpty) continue;
      // Strip single leading conjunction/preposition clitic (`و`/`ف`/`ب`/`ك`) before checking `ال`.
      var start = 0;
      if (word.length > 2 &&
          (word.codeUnitAt(0) == 0x0648 || // و
              word.codeUnitAt(0) == 0x0641 || // ف
              word.codeUnitAt(0) == 0x0628 || // ب
              word.codeUnitAt(0) == 0x0643)) { // ك
        if (word.startsWith('ال', 1)) {
          if (word.codeUnitAt(0) != 0x0648) {
            rawIds.add(_charCodeToIdx[word.codeUnitAt(0)]!);
          }
          start = 1;
        }
      }
      var rest = word.substring(start);

      if (rest.startsWith('ال') && rest.length >= 3) {
        final keepLam = _keepLamForms.contains(rest);
        final nextCode = rest.codeUnitAt(2);
        if (!keepLam && _silentSunCodes.contains(nextCode)) {
          rest = rest.substring(2); // drop silent `ال`
        } else {
          rest = rest.substring(1); // drop hamzat al-wasl `ا`, keep `ل`
        }
      }

      // Drop glides (`و`/`ي`) when emitting consonant IDs.
      final wordIds = <int>[];
      for (var i = 0; i < rest.length; i++) {
        final idx = _charCodeToIdx[rest.codeUnitAt(i)];
        if (idx != null) wordIds.add(idx);
      }
      // Handle `من` (noon sakinah) before next word starting with `ر`/`ل`/`م`/`ب`
      // without falsely dropping voweled `نِ` in words like `الرَّحْمَٰنِ الرَّحِيمِ`.
      if (rest == 'من' && wi + 1 < words.length && wordIds.length == 2) {
        final nextWord = words[wi + 1];
        if (nextWord.isNotEmpty) {
          var nextCheck = nextWord;
          if (nextCheck.startsWith('ال') &&
              nextCheck.length >= 3 &&
              !_keepLamForms.contains(nextCheck) &&
              _silentSunCodes.contains(nextCheck.codeUnitAt(2))) {
            nextCheck = nextCheck.substring(2);
          } else if (nextCheck.startsWith('ال') && nextCheck.length >= 3) {
            nextCheck = nextCheck.substring(1);
          }
          if (nextCheck.isNotEmpty) {
            final nc = _charCodeToIdx[nextCheck.codeUnitAt(0)];
            if (nc == _raIdx || nc == _lamIdx || nc == _meemIdx) {
              wordIds.removeLast(); // idgham: drop noon
            } else if (nc == _baIdx) {
              wordIds[1] = _meemIdx; // iqlab: noon -> meem
            }
          }
        }
      }
      rawIds.addAll(wordIds);
    }

    return _collapseConsecutive(rawIds);
  }

  /// Converts a `TajweedToken` stream directly into compact consonant IDs (`0..24`).
  static Uint8List skeletonIdsFromTokens(List<TajweedToken> tokens) {
    final rawIds = <int>[];
    for (final tok in tokens) {
      final id = tok.id;
      if (id >= 3 && id <= 27) {
        // Verified TajweedFormer mapping: ID 3 (`ب`) -> 0 .. ID 27 (`ه`) -> 24.
        rawIds.add(id - 3);
      } else if (id == TajweedPhonemeFormatter.ikhfaNasalId) {
        rawIds.add(_noonIdx);
      }
    }
    return _collapseConsecutive(rawIds);
  }

  static Uint8List _collapseConsecutive(List<int> input) {
    if (input.isEmpty) return Uint8List(0);
    final out = <int>[];
    for (var i = 0; i < input.length; i++) {
      final cur = input[i];
      if (out.isEmpty || out.last != cur) {
        out.add(cur);
      }
    }
    return Uint8List.fromList(out);
  }

  static Uint8List _toIds(String skel) {
    final list = <int>[];
    for (var i = 0; i < skel.length; i++) {
      final idx = _charCodeToIdx[skel.codeUnitAt(i)];
      if (idx != null) list.add(idx);
    }
    return Uint8List.fromList(list);
  }

  static final Uint8List _taawudhIds = _toIds(_taawudhSkeleton);
  static final Uint8List _basmalahIds = _toIds(_basmalahSkeleton);

  /// Strips leading Ta'awwudh and/or Basmalah by aligning each `opening` pattern
  /// against the prefix of `spoken` (zero artificial `+2` length-mismatch penalty).
  ({Uint8List skel, bool stripped}) _stripLeadingOpenings(Uint8List spoken) {
    var cur = spoken;
    var stripped = false;

    for (final opening in [_taawudhIds, _basmalahIds]) {
      final m = opening.length;
      if (cur.length < m + 4) continue;
      final n = math.min(cur.length, m + 4);
      final align = _prefixEndAndSim(opening, Uint8List.sublistView(cur, 0, n));
      if (align.sim >= 0.72 && cur.length - align.endJ >= 4) {
        cur = Uint8List.sublistView(cur, align.endJ);
        stripped = true;
      }
    }
    return (skel: cur, stripped: stripped);
  }

  /// Locates the best matching Hafs `(surah, ayah)` for a live token stream.
  AyahLocateResult locate(
    List<TajweedToken> tokens, {
    int? preferredSurah,
    bool isPausedOrFinal = false,
  }) {
    final raw = skeletonIdsFromTokens(tokens);
    return locateFromSkeletonIds(
      raw,
      preferredSurah: preferredSurah,
      isPausedOrFinal: isPausedOrFinal,
    );
  }

  /// Locates the best matching Hafs `(surah, ayah)` from precomputed skeleton IDs.
  AyahLocateResult locateFromSkeletonIds(
    Uint8List rawSpoken, {
    int? preferredSurah,
    bool isPausedOrFinal = false,
  }) {
    final minLen = isPausedOrFinal ? 5 : 6;
    if (_entries.isEmpty || rawSpoken.length < minLen) {
      return AyahLocateResult(
        spokenLength: rawSpoken.length,
        isPausedOrFinal: isPausedOrFinal,
      );
    }

    final stripped = _stripLeadingOpenings(rawSpoken);
    final variants = <({Uint8List skel, bool wasStripped})>[
      (skel: rawSpoken, wasStripped: false),
      if (stripped.stripped) (skel: stripped.skel, wasStripped: true),
    ];

    AyahLocateResult? bestFallback;

    for (final variant in variants) {
      final cur = variant.skel;
      if (cur.length < minLen) continue;

      final windows = <Uint8List>[
        cur.length > 40 ? Uint8List.sublistView(cur, 0, 40) : cur,
        if (cur.length >= 14)
          Uint8List.sublistView(cur, 3, math.min(cur.length, 40)),
        if (cur.length > 30) Uint8List.sublistView(cur, cur.length - 28, cur.length),
        if (cur.length > 22) Uint8List.sublistView(cur, cur.length - 18, cur.length),
      ];

      for (final q in windows) {
        if (q.length < minLen) continue;
        final res = _locateWindow(
          q: q,
          rawSpokenLen: rawSpoken.length,
          wasStripped: variant.wasStripped,
          preferredSurah: preferredSurah,
          isPausedOrFinal: isPausedOrFinal,
        );
        if (res == null) continue;
        if (res.isConfidentLock) {
          return res;
        }
        if (bestFallback == null || res.confidence > bestFallback.confidence) {
          bestFallback = res;
        }
      }
    }

    return bestFallback ??
        AyahLocateResult(
          strippedOpening: stripped.stripped,
          spokenLength: rawSpoken.length,
          isPausedOrFinal: isPausedOrFinal,
        );
  }

  AyahLocateResult? _locateWindow({
    required Uint8List q,
    required int rawSpokenLen,
    required bool wasStripped,
    required int? preferredSurah,
    required bool isPausedOrFinal,
  }) {
    final scores = <int, double>{};
    for (var i = 0; i + 2 < q.length; i++) {
      final key = (q[i] << 10) | (q[i + 1] << 5) | q[i + 2];
      final postings = _trigramIndex[key];
      if (postings == null) continue;
      final qw = i < 12 ? 1.35 : 1.0;
      for (final packed in postings) {
        final entryIdx = packed & _entryMask;
        final pw = (packed & _prefixBit) != 0 ? 1.35 : 1.0;
        scores[entryIdx] = (scores[entryIdx] ?? 0.0) + qw * pw;
      }
    }
    if (scores.isEmpty) return null;

    final rankedIds = scores.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topCount = math.min(rankedIds.length, 36);

    final candidates = <AyahLocateCandidate>[];
    for (var k = 0; k < topCount; k++) {
      final entry = _entries[rankedIds[k].key];
      final rsk = entry.rollingSkel;
      final targetLimit = math.min(rsk.length, math.max(q.length + 8, 16));
      final targetPrefix = Uint8List.sublistView(rsk, 0, targetLimit);
      final ps = _prefixSimilarity(q, targetPrefix);

      final subLimit = math.min(rsk.length, math.max(entry.singleLen, q.length + 8));
      final subRes = _substringSimilarity(q, Uint8List.sublistView(rsk, 0, subLimit));

      double eff;
      bool isStartAligned;
      if (ps >= subRes.sim - 0.04) {
        eff = ps;
        isStartAligned = true;
      } else if (subRes.endJ <= entry.singleLen + 2) {
        eff = (subRes.sim - 0.08).clamp(0.0, 1.0);
        isStartAligned = false;
      } else {
        eff = ps;
        isStartAligned = true;
      }

      if (preferredSurah != null && entry.surah == preferredSurah && eff >= 0.72) {
        eff = (eff + 0.02).clamp(0.0, 1.0);
      }

      if (eff >= 0.64) {
        candidates.add(AyahLocateCandidate(
          surah: entry.surah,
          ayah: entry.ayah,
          similarity: eff,
          matchedPrefixLen: math.min(q.length, rsk.length),
          candidateLen: entry.singleLen,
          isStartAligned: isStartAligned,
        ));
      }
    }

    if (candidates.isEmpty) return null;

    candidates.sort((a, b) {
      final cmp = b.similarity.compareTo(a.similarity);
      if (cmp != 0) return cmp;
      if (a.isStartAligned != b.isStartAligned) {
        return a.isStartAligned ? -1 : 1;
      }
      final lenDiff = (a.candidateLen - q.length)
          .abs()
          .compareTo((b.candidateLen - q.length).abs());
      if (lenDiff != 0) return lenDiff;
      final sCmp = a.surah.compareTo(b.surah);
      return sCmp != 0 ? sCmp : a.ayah.compareTo(b.ayah);
    });

    final best = candidates.first;
    final second = candidates.length > 1 ? candidates[1] : null;
    final margin = second == null ? 1.0 : (best.similarity - second.similarity);
    final top3 = candidates.take(3).toList();

    var shouldLock =
        (q.length >= 10 &&
            best.similarity >= 0.78 &&
            (second == null || margin >= 0.07)) ||
        (q.length >= 6 &&
            best.similarity >= 0.88 &&
            (second == null || margin >= 0.12)) ||
        (isPausedOrFinal &&
            q.length >= 5 &&
            best.similarity >= 0.90 &&
            (second == null || margin >= 0.12));

    // Critical Basmalah guard: during live streaming (`!isPausedOrFinal`), never
    // lock prematurely onto `1:1` right at the end of Basmalah (`<= 15` consonants)
    // so reciting `Basmalah + Al-Baqarah 2:4` transitions smoothly to `2:4`.
    if (shouldLock &&
        best.surah == 1 &&
        best.ayah == 1 &&
        !isPausedOrFinal &&
        rawSpokenLen <= 15) {
      shouldLock = false;
    }

    return AyahLocateResult(
      exactMatch: shouldLock ? best : null,
      candidates: top3,
      confidence: best.similarity,
      margin: margin,
      strippedOpening: wasStripped,
      spokenLength: q.length,
      isPausedOrFinal: isPausedOrFinal,
    );
  }

  static double _subCost(int a, int b) {
    if (a == b) return 0.0;
    // Word-final `ت`/`ه` (ta marbuta waqf/wasl) carries minimal distance.
    if ((a == 1 && b == 24) || (a == 24 && b == 1)) return 0.5;
    final ca = _alphabet[a].codeUnitAt(0);
    final cb = _alphabet[b].codeUnitAt(0);
    if ((ca == _taCode && cb == _haCode) || (ca == _haCode && cb == _taCode)) {
      return 0.5;
    }
    return 1.0;
  }

  /// Semi-global prefix edit similarity (`0.0 .. 1.0`): aligns all of [query]
  /// against the best matching prefix of [target].
  static double _prefixSimilarity(Uint8List query, Uint8List target) {
    final m = query.length;
    final n = target.length;
    if (m == 0 || n == 0) return 0.0;

    var prev = Float64List(n + 1);
    var curr = Float64List(n + 1);
    for (var j = 0; j <= n; j++) {
      prev[j] = j.toDouble();
    }

    for (var i = 1; i <= m; i++) {
      curr[0] = i.toDouble();
      final q = query[i - 1];
      for (var j = 1; j <= n; j++) {
        final diag = prev[j - 1] + _subCost(q, target[j - 1]);
        final up = prev[j] + 1.0;
        final left = curr[j - 1] + 1.0;
        var best = diag;
        if (up < best) best = up;
        if (left < best) best = left;
        curr[j] = best;
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    var bestDist = prev[1];
    for (var j = 2; j <= n; j++) {
      if (prev[j] < bestDist) bestDist = prev[j];
    }
    return (1.0 - (bestDist / math.max(m, 1))).clamp(0.0, 1.0);
  }

  /// Free-start semi-global substring similarity inside [target] (handles mid-ayah starts).
  static ({double sim, int endJ}) _substringSimilarity(
    Uint8List query,
    Uint8List target,
  ) {
    final m = query.length;
    final n = target.length;
    if (m == 0 || n == 0) return (sim: 0.0, endJ: 0);

    var prev = Float64List(n + 1); // free start in target (all 0.0)
    var curr = Float64List(n + 1);

    for (var i = 1; i <= m; i++) {
      curr[0] = i.toDouble();
      final q = query[i - 1];
      for (var j = 1; j <= n; j++) {
        final diag = prev[j - 1] + _subCost(q, target[j - 1]);
        final up = prev[j] + 1.0;
        final left = curr[j - 1] + 1.0;
        var best = diag;
        if (up < best) best = up;
        if (left < best) best = left;
        curr[j] = best;
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    var bestJ = 1;
    var bestDist = prev[1];
    for (var j = 2; j <= n; j++) {
      if (prev[j] < bestDist) {
        bestDist = prev[j];
        bestJ = j;
      }
    }
    return (
      sim: (1.0 - (bestDist / math.max(m, 1))).clamp(0.0, 1.0),
      endJ: bestJ,
    );
  }

  /// Aligns [opening] against the best matching prefix of [spokenPrefix]
  /// and returns both the cut index and similarity normalized by `opening.length`.
  static ({int endJ, double sim}) _prefixEndAndSim(
    Uint8List opening,
    Uint8List spokenPrefix,
  ) {
    final m = opening.length;
    final n = spokenPrefix.length;
    if (m == 0 || n == 0) return (endJ: 0, sim: 0.0);

    var prev = Float64List(n + 1);
    var curr = Float64List(n + 1);
    for (var j = 0; j <= n; j++) {
      prev[j] = j.toDouble();
    }

    for (var i = 1; i <= m; i++) {
      curr[0] = i.toDouble();
      final o = opening[i - 1];
      for (var j = 1; j <= n; j++) {
        final diag = prev[j - 1] + _subCost(o, spokenPrefix[j - 1]);
        final up = prev[j] + 1.0;
        final left = curr[j - 1] + 1.0;
        var best = diag;
        if (up < best) best = up;
        if (left < best) best = left;
        curr[j] = best;
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    var bestJ = m.clamp(0, n);
    var bestDist = prev[bestJ];
    for (var j = math.max(1, m - 3); j <= n; j++) {
      if (prev[j] < bestDist) {
        bestDist = prev[j];
        bestJ = j;
      }
    }
    return (
      endJ: bestJ,
      sim: (1.0 - (bestDist / m)).clamp(0.0, 1.0),
    );
  }
}

class _LocatorEntry {
  const _LocatorEntry({
    required this.surah,
    required this.ayah,
    required this.singleLen,
    required this.rollingSkel,
  });

  final int surah;
  final int ayah;
  final int singleLen;
  final Uint8List rollingSkel;
}
