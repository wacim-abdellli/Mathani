import 'dart:math' as math;
import 'dart:typed_data';

import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

import '../../domain/models/quran_models.dart';
import 'fsrs_and_recall.dart' show kHafsEditionId;
import 'tajweed_phoneme_formatter.dart';

/// One ranked match candidate returned by [QuranAyahLocator].
class AyahLocateCandidate {
  const AyahLocateCandidate({
    required this.surah,
    required this.ayah,
    required this.similarity,
    required this.matchedPrefixLen,
    required this.candidateLen,
  });

  final int surah;
  final int ayah;

  /// Normalized phonetic-skeleton similarity (`0.0 .. 1.0`).
  final double similarity;

  /// Number of consonants matched from the verse skeleton.
  final int matchedPrefixLen;

  /// Total consonants in this verse's skeleton.
  final int candidateLen;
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
  });

  final AyahLocateCandidate? exactMatch;
  final List<AyahLocateCandidate> candidates;
  final double confidence;
  final double margin;
  final bool strippedOpening;
  final int spokenLength;

  bool get isConfidentLock => exactMatch != null;

  bool get needsDisambiguation =>
      exactMatch == null && spokenLength >= 9 && confidence >= 0.74 && candidates.length >= 2;
}

/// Fast, 100% offline phonetic-skeleton locator over all 6,236 Hafs verses.
///
/// Maps both written canonical Arabic (`search_normalized`) and spoken
/// `TajweedFormer V4` token streams onto the same **25 non-glide consonant**
/// skeleton (`ب ت ث ج ح خ د ذ ر ز س ش ص ض ط ظ ع غ ف ق ك ل م ن ه`), handling:
/// - Sun-letter `ال` assimilation (while keeping pronounced `ل` in `الله`/`الذي`/`الذين`/`التي`).
/// - Cross-word `idgham bila ghunna` / `idgham ma'a al-ghunna` (`ن` before `ر/ل/م`) and `iqlab` (`ن` before `ب`).
/// - Optional leading `Ta'awwudh` and `Basmalah` stripping when recitation continues past them.
/// - Compact 15-bit packed trigram inverted index (`O(candidates)` `< 5 ms` per query).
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

  static const String _taawudhSkeleton = 'عذبلهمنشطنرجم';
  static const String _basmalahSkeleton = 'بسملهرحمنرحم';

  static final int _taCode = 'ت'.codeUnitAt(0);
  static final int _haCode = 'ه'.codeUnitAt(0);
  static final int _noonIdx = _charCodeToIdx['ن'.codeUnitAt(0)]!;
  static final int _meemIdx = _charCodeToIdx['م'.codeUnitAt(0)]!;
  static final int _baIdx = _charCodeToIdx['ب'.codeUnitAt(0)]!;
  static final int _raIdx = _charCodeToIdx['ر'.codeUnitAt(0)]!;
  static final int _lamIdx = _charCodeToIdx['ل'.codeUnitAt(0)]!;

  final List<_LocatorEntry> _entries;
  final Map<int, List<int>> _trigramIndex;

  int get entryCount => _entries.length;

  /// Builds the inverted trigram index once from canonical Hafs verses.
  factory QuranAyahLocator.fromVerses(List<CanonicalVerse> hafsVerses) {
    final entries = <_LocatorEntry>[];
    final trigrams = <int, List<int>>{};

    for (final v in hafsVerses) {
      if (v.editionId != kHafsEditionId) continue;
      final source = v.searchNormalized.isNotEmpty ? v.searchNormalized : v.textUthmani;
      final skel = skeletonIdsFromWrittenText(source);
      if (skel.isEmpty) continue;
      final entryIdx = entries.length;
      entries.add(_LocatorEntry(
        surah: v.surahNumber,
        ayah: v.verseNumber,
        skel: skel,
      ));
      // Index unique trigrams up to the first 64 consonants (opening + body).
      final limit = math.min(skel.length, 64);
      final seenKeys = <int>{};
      for (var i = 0; i + 2 < limit; i++) {
        final key = (skel[i] << 10) | (skel[i + 1] << 5) | skel[i + 2];
        if (!seenKeys.add(key)) continue;
        // Pack opening-prefix flag (first 16 consonants) into bit 20 of value.
        final encoded = i < 16 ? (entryIdx | _prefixBit) : entryIdx;
        (trigrams[key] ??= <int>[]).add(encoded);
      }
    }

    return QuranAyahLocator._(entries, trigrams);
  }

  static const int _prefixBit = 1 << 20;
  static const int _entryMask = _prefixBit - 1;

  /// Normalizes a written Arabic verse into the shared 25-consonant skeleton
  /// string (useful for unit tests and inspection).
  static String skeletonFromWrittenText(String text) {
    final ids = skeletonIdsFromWrittenText(text);
    final sb = StringBuffer();
    for (final id in ids) {
      sb.write(_alphabet[id]);
    }
    return sb.toString();
  }

  /// Normalizes a spoken `TajweedToken` stream into the shared 25-consonant
  /// skeleton string.
  static String skeletonFromTokens(List<TajweedToken> tokens) {
    final ids = skeletonIdsFromTokens(tokens);
    final sb = StringBuffer();
    for (final id in ids) {
      sb.write(_alphabet[id]);
    }
    return sb.toString();
  }

  /// Converts written Arabic text (Uthmani or `search_normalized`) into compact
  /// consonant IDs (`0..24`).
  static Uint8List skeletonIdsFromWrittenText(String raw) {
    // Normalize alef variants to plain alef and ta marbuta to ta first
    // (keep `و`/`ي` briefly so `_keepLamForms` checks match exact Arabic words!).
    final cleaned = raw
        .replaceAll(
          RegExp(r'[\u0610-\u061A\u064B-\u065F\u0670\u06D6-\u06ED\u0640\u0660-\u0669\u06F0-\u06F9\u200C-\u200F\uFEFF]'),
          '',
        )
        .replaceAll(RegExp(r'[أإآٱ]'), 'ا')
        .replaceAll('ة', 'ت')
        .replaceAll(RegExp(r'[ىئؤء]'), '')
        .trim();

    if (cleaned.isEmpty) return Uint8List(0);
    final words = cleaned.split(RegExp(r'\s+'));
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
          if (nextCheck.startsWith('ال') && nextCheck.length >= 3 && !_keepLamForms.contains(nextCheck) && _silentSunCodes.contains(nextCheck.codeUnitAt(2))) {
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

  /// Strips leading Ta'awwudh and/or Basmalah when the user continued reciting
  /// at least 5 consonants past them (never strips Basmalah when reciting `1:1` itself!).
  ({Uint8List skel, bool stripped}) _stripLeadingOpenings(Uint8List spoken) {
    var cur = spoken;
    var stripped = false;

    for (final opening in [_taawudhIds, _basmalahIds]) {
      if (cur.length < opening.length + 5) continue;
      final prefix = cur.sublist(0, math.min(cur.length, opening.length + 2));
      final sim = _prefixSimilarity(prefix, opening);
      if (sim >= 0.78) {
        final cut = _bestPrefixEnd(cur, opening);
        if (cur.length - cut >= 5) {
          cur = Uint8List.sublistView(cur, cut);
          stripped = true;
        }
      }
    }
    return (skel: cur, stripped: stripped);
  }

  /// Locates the best matching Hafs `(surah, ayah)` for a live token stream.
  AyahLocateResult locate(
    List<TajweedToken> tokens, {
    int? preferredSurah,
  }) {
    final raw = skeletonIdsFromTokens(tokens);
    return locateFromSkeletonIds(raw, preferredSurah: preferredSurah);
  }

  /// Locates the best matching Hafs `(surah, ayah)` from precomputed skeleton IDs.
  AyahLocateResult locateFromSkeletonIds(
    Uint8List rawSpoken, {
    int? preferredSurah,
  }) {
    if (_entries.isEmpty || rawSpoken.length < 7) {
      return AyahLocateResult(spokenLength: rawSpoken.length);
    }

    final stripped = _stripLeadingOpenings(rawSpoken);
    final spoken = stripped.skel;
    if (spoken.length < 7) {
      return AyahLocateResult(
        strippedOpening: stripped.stripped,
        spokenLength: spoken.length,
      );
    }

    // Stage 1: Compact trigram inverted index lookup (limit query to first 36 consonants).
    final scores = <int, double>{};
    final qLimit = math.min(spoken.length, 36);
    for (var i = 0; i + 2 < qLimit; i++) {
      final key = (spoken[i] << 10) | (spoken[i + 1] << 5) | spoken[i + 2];
      final postings = _trigramIndex[key];
      if (postings == null) continue;
      final queryOpeningWeight = i < 12 ? 1.35 : 1.0;
      for (final packed in postings) {
        final entryIdx = packed & _entryMask;
        final isPrefixHit = (packed & _prefixBit) != 0;
        final w = queryOpeningWeight * (isPrefixHit ? 1.35 : 1.0);
        scores[entryIdx] = (scores[entryIdx] ?? 0.0) + w;
      }
    }

    if (scores.isEmpty) {
      return AyahLocateResult(
        strippedOpening: stripped.stripped,
        spokenLength: spoken.length,
      );
    }

    final rankedIds = scores.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topCount = math.min(rankedIds.length, 24);

    // Stage 2: Exact semi-global prefix similarity (with low `ت/ه` waqf cost).
    final candidates = <AyahLocateCandidate>[];
    final qSlice = spoken.length > 40 ? Uint8List.sublistView(spoken, 0, 40) : spoken;
    for (var k = 0; k < topCount; k++) {
      final entry = _entries[rankedIds[k].key];
      final targetLimit = math.min(entry.skel.length, math.max(qSlice.length + 6, 12));
      final targetPrefix = Uint8List.sublistView(entry.skel, 0, targetLimit);
      var sim = _prefixSimilarity(qSlice, targetPrefix);

      // Gentle tie-breaker when reciting inside the currently open Surah.
      if (preferredSurah != null && entry.surah == preferredSurah && sim >= 0.72) {
        sim = (sim + 0.02).clamp(0.0, 1.0);
      }

      if (sim >= 0.62) {
        candidates.add(AyahLocateCandidate(
          surah: entry.surah,
          ayah: entry.ayah,
          similarity: sim,
          matchedPrefixLen: math.min(qSlice.length, entry.skel.length),
          candidateLen: entry.skel.length,
        ));
      }
    }

    candidates.sort((a, b) {
      final cmp = b.similarity.compareTo(a.similarity);
      if (cmp != 0) return cmp;
      final lenDiff = (a.candidateLen - spoken.length).abs().compareTo((b.candidateLen - spoken.length).abs());
      if (lenDiff != 0) return lenDiff;
      final sCmp = a.surah.compareTo(b.surah);
      return sCmp != 0 ? sCmp : a.ayah.compareTo(b.ayah);
    });

    if (candidates.isEmpty) {
      return AyahLocateResult(
        strippedOpening: stripped.stripped,
        spokenLength: spoken.length,
      );
    }

    final best = candidates.first;
    final second = candidates.length > 1 ? candidates[1] : null;
    final margin = second == null ? 1.0 : (best.similarity - second.similarity);
    final top3 = candidates.take(3).toList();

    final isShortExact = best.candidateLen <= 9 &&
        spoken.length >= 7 &&
        best.similarity >= 0.88 &&
        margin >= 0.12;
    final isLongConfident = spoken.length >= 10 &&
        best.similarity >= 0.78 &&
        (second == null || margin >= 0.08);

    return AyahLocateResult(
      exactMatch: (isShortExact || isLongConfident) ? best : null,
      candidates: top3,
      confidence: best.similarity,
      margin: margin,
      strippedOpening: stripped.stripped,
      spokenLength: spoken.length,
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
    final denom = math.max(m, 1);
    return (1.0 - (bestDist / denom)).clamp(0.0, 1.0);
  }

  /// Finds the index in [spoken] where [opening] ends so leading Ta'awwudh or
  /// Basmalah is stripped cleanly.
  static int _bestPrefixEnd(Uint8List spoken, Uint8List opening) {
    final m = opening.length;
    final n = math.min(spoken.length, m + 4);
    if (m == 0 || n == 0) return 0;

    var prev = Float64List(n + 1);
    var curr = Float64List(n + 1);
    for (var j = 0; j <= n; j++) {
      prev[j] = j.toDouble();
    }

    for (var i = 1; i <= m; i++) {
      curr[0] = i.toDouble();
      final o = opening[i - 1];
      for (var j = 1; j <= n; j++) {
        final diag = prev[j - 1] + _subCost(o, spoken[j - 1]);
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
    return bestJ;
  }
}

class _LocatorEntry {
  const _LocatorEntry({
    required this.surah,
    required this.ayah,
    required this.skel,
  });

  final int surah;
  final int ayah;
  final Uint8List skel;
}
