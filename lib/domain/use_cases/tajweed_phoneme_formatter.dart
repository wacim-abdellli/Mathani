import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

export 'tajweed_place_follower.dart';

/// Formatted RTL Arabic rendering of TajweedFormer's 38-token phoneme stream.
///
/// Zero ASCII/Latin vowel markers (`a/i/u/aa/ii/uu`) and zero BiDi scrambling.
/// The split between [settled] and [tail] always snaps cleanly to a word
/// boundary so Arabic cursive shaping never shows dotted circles or broken joins.
class FormattedPhonemeText {
  const FormattedPhonemeText({
    required this.settled,
    required this.tail,
  });

  final String settled;
  final String tail;

  String get full {
    if (settled.isEmpty) return tail;
    if (tail.isEmpty) return settled;
    return '$settled $tail';
  }

  bool get isEmpty => settled.isEmpty && tail.isEmpty;
  bool get isNotEmpty => !isEmpty;
}

/// Converts Quran Lab's 38-token TajweedFormer vocabulary into pure RTL Arabic
/// script with harakat.
///
/// Verified vocabulary (`tokenizer_tj3/tokens.txt`):
/// - `0`: `<blk>`
/// - `1`: `|` (word separator — note: `log_probs` in TajweedFormer V4 often omits
///   `|`, so callers should also pass `wordBreakTokenIndices` from
///   [TajweedPlaceFollower.trackTokens]!)
/// - `2..29`: Arabic consonants (`ء ب ت ث ج ح خ د ذ ر ز س ش ص ض ط ظ ع غ ف ق ك ل م ن ه و ي`)
/// - `30`: `ں` (ikhfa nasal — rendered as `نْ`)
/// - `31`: `a` (`َ`), `32`: `i` (`ِ`), `33`: `u` (`ُ`)
/// - `34`: `aa` (`َا`), `35`: `ii` (`ِي`), `36`: `uu` (`ُو`)
/// - `37`: `<foreign>`
class TajweedPhonemeFormatter {
  TajweedPhonemeFormatter._();

  static const int blankId = 0;
  static const int wordBarId = 1;
  static const int hamzaId = 2;
  static const int ikhfaNasalId = 30;
  static const int shortAId = 31;
  static const int shortIId = 32;
  static const int shortUId = 33;
  static const int longAaId = 34;
  static const int longIiId = 35;
  static const int longUuId = 36;
  static const int foreignId = 37;

  static const List<String> _consonants = [
    'ء', 'ب', 'ت', 'ث', 'ج', 'ح', 'خ', 'د', 'ذ', 'ر', 'ز', 'س', 'ش', 'ص',
    'ض', 'ط', 'ظ', 'ع', 'غ', 'ف', 'ق', 'ك', 'ل', 'م', 'ن', 'ه', 'و', 'ي',
  ];

  static bool isConsonant(int id) => id >= 2 && id <= 29;
  static bool isVowel(int id) => id >= shortAId && id <= longUuId;

  static String _vowelAttached(int id) => switch (id) {
        shortAId => '\u064E', // fatha
        shortIId => '\u0650', // kasra
        shortUId => '\u064F', // damma
        longAaId => '\u064E\u0627', // fatha + alif
        longIiId => '\u0650\u064A', // kasra + ya
        longUuId => '\u064F\u0648', // damma + waw
        _ => '',
      };

  static String _vowelStandalone(int id) => switch (id) {
        shortAId => 'أ\u064E',
        shortIId => 'إ\u0650',
        shortUId => 'أ\u064F',
        longAaId => 'آ',
        longIiId => 'إ\u0650ي',
        longUuId => 'أ\u064Fو',
        _ => '',
      };

  /// Chooses the natural Arabic medial/final hamza seat (`أ / إ / ؤ / ئ / ء`)
  /// strictly from surrounding spoken vowels for readable mistake pills
  /// (e.g. `يُؤْمِنُون` instead of `يُءمِنُون`, `أُولَئِك` instead of `أُلَاإِك`).
  static String _hamzaSeat(int? prevVowel, int? nextVowel) {
    if (prevVowel == shortIId || prevVowel == longIiId || nextVowel == shortIId || nextVowel == longIiId) {
      return 'ئ';
    }
    if (prevVowel == shortUId || prevVowel == longUuId || nextVowel == shortUId || nextVowel == longUuId) {
      return 'ؤ';
    }
    if (prevVowel == shortAId || nextVowel == shortAId) {
      return 'أ';
    }
    return 'ء';
  }

  static final RegExp _allahBareRe = RegExp(r'^ل\u0651\u064E\u0627ه([\u064E\u0650\u064F]?)$');
  static final RegExp _lillahRe = RegExp(r'^ل\u0650ل\u0651\u064E\u0627ه([\u064E\u0650\u064F]?)$');
  static final RegExp _prefixedAllahRe = RegExp(r'^([بوفك][\u064E\u0650\u064F])ل\u0651\u064E\u0627ه([\u064E\u0650\u064F]?)$');

  static final RegExp _vowelBeforeShaddaRe = RegExp(r'([\u064E\u0650\u064F\u064B\u064C\u064D])\u0651');

  /// Lossless orthographic polish for rendered phonetic words (never swaps
  /// heard audio for canonical ayah text). Also enforces canonical Arabic
  /// Unicode mark order (`shadda \u0651` before `harakah \u064E/\u0650/\u064F`).
  static String _polishArabicWord(String w) {
    final ordered = w.replaceAllMapped(_vowelBeforeShaddaRe, (m) => '\u0651${m.group(1)}');
    final mBare = _allahBareRe.firstMatch(ordered);
    if (mBare != null) return 'الل\u0651\u064Eه${mBare.group(1) ?? ''}';
    final mLillah = _lillahRe.firstMatch(ordered);
    if (mLillah != null) return 'ل\u0650ل\u0651\u064Eه${mLillah.group(1) ?? ''}';
    final mPref = _prefixedAllahRe.firstMatch(ordered);
    if (mPref != null) return '${mPref.group(1)}الل\u0651\u064Eه${mPref.group(2) ?? ''}';
    return ordered;
  }

  /// Formats raw vocabulary unit IDs into pure RTL Arabic with harakat.
  ///
  /// When [wordBreakIndices] is provided, a space is inserted immediately
  /// before each index in the set (used when `TajweedFormer V4` omits `|`).
  static String formatUnitIds(
    List<int> ids, {
    Set<int> wordBreakIndices = const {},
  }) {
    if (ids.isEmpty) return '';
    final words = <String>[];
    final buf = StringBuffer();
    var hasPrevConsonant = false;
    var needSpace = false;
    var atWordStart = true;
    int? prevVowel;

    void flushWord() {
      if (buf.isNotEmpty) {
        words.add(_polishArabicWord(buf.toString()));
        buf.clear();
      }
    }

    var i = 0;
    while (i < ids.length) {
      if (i > 0 && wordBreakIndices.contains(i) && buf.isNotEmpty) {
        needSpace = true;
        hasPrevConsonant = false;
        atWordStart = true;
        prevVowel = null;
      }
      final id = ids[i];
      if (id == blankId) {
        i++;
        continue;
      }
      if (id == wordBarId || id == foreignId) {
        if (buf.isNotEmpty) needSpace = true;
        hasPrevConsonant = false;
        atWordStart = true;
        prevVowel = null;
        i++;
        continue;
      }
      if (needSpace) {
        flushWord();
        needSpace = false;
      }
      if (isConsonant(id)) {
        // Peek ahead past blanks within the same word.
        var next = i + 1;
        while (next < ids.length &&
            ids[next] == blankId &&
            !wordBreakIndices.contains(next)) {
          next++;
        }
        final nextInWord =
            (next < ids.length && !wordBreakIndices.contains(next)) ? ids[next] : null;

        // Render word-initial hamza + vowel as natural Arabic أَ / إِ / أُ / آ.
        if (atWordStart && id == hamzaId && nextInWord != null && isVowel(nextInWord)) {
          buf.write(_vowelStandalone(nextInWord));
          hasPrevConsonant = false;
          atWordStart = false;
          prevVowel = nextInWord;
          i = next + 1;
          continue;
        }

        // Render medial/final hamza with its proper Arabic seat (`ؤ`, `ئ`, `أ`, `ء`).
        final charToWrite = (!atWordStart && id == hamzaId)
            ? _hamzaSeat(prevVowel, (nextInWord != null && isVowel(nextInWord)) ? nextInWord : null)
            : _consonants[id - 2];
        buf.write(charToWrite);

        // Collapse immediately adjacent identical consonants within the same
        // word into Arabic shadda (ّ).
        if (nextInWord == id) {
          buf.write('\u0651');
          i = next + 1;
          prevVowel = null;
          hasPrevConsonant = true;
          atWordStart = false;
          continue;
        }

        // Add subtle sukun (`ْ`) on medial vowelless consonants (e.g. `بِسْمِ`, `يُؤْمِنُون`)
        // so displayed words read naturally like real Arabic!
        final hasNextConsonantInWord = nextInWord != null &&
            (isConsonant(nextInWord) || nextInWord == ikhfaNasalId);
        if (hasNextConsonantInWord && !(id == 28 && prevVowel == longUuId) && !(id == 29 && prevVowel == longIiId)) {
          buf.write('\u0652');
        }
        i++;
        hasPrevConsonant = true;
        atWordStart = false;
        prevVowel = null;
      } else if (id == ikhfaNasalId) {
        buf.write('ن\u0652');
        hasPrevConsonant = false;
        atWordStart = false;
        prevVowel = null;
        i++;
      } else if (isVowel(id)) {
        if (hasPrevConsonant) {
          buf.write(_vowelAttached(id));
        } else {
          buf.write(_vowelStandalone(id));
        }
        hasPrevConsonant = false;
        atWordStart = false;
        prevVowel = id;
        i++;
      } else {
        i++;
      }
    }
    flushWord();
    return words.join(' ').trim();
  }

  /// Formats a live stream of [TajweedToken]s into cleanly split [settled] and
  /// [tail] RTL Arabic strings snapped to word boundaries.
  ///
  /// Inserts clean spaces both at [wordBreakTokenIndices] and whenever the
  /// acoustic gap between consecutive meaningful tokens is `>= 320 ms`
  /// (avoiding splitting intra-word CTC phoneme spikes spaced 100–220 ms apart).
  static FormattedPhonemeText formatTokens(
    List<TajweedToken> tokens, {
    int? settledCount,
    int wordBarTokenId = wordBarId,
    Set<int> wordBreakTokenIndices = const {},
  }) {
    if (tokens.isEmpty) {
      return const FormattedPhonemeText(settled: '', tail: '');
    }
    final allIds = [for (final t in tokens) t.id];
    final effectiveBreaks = <int>{...wordBreakTokenIndices};
    int? prevMeaningfulLastMs;
    for (var i = 0; i < tokens.length; i++) {
      final tok = tokens[i];
      if (tok.id >= 2 && tok.id <= longUuId) {
        if (prevMeaningfulLastMs != null && (tok.firstMs - prevMeaningfulLastMs) >= 320) {
          effectiveBreaks.add(i);
        }
        prevMeaningfulLastMs = tok.lastMs;
      } else if (tok.id == wordBarTokenId || tok.id == foreignId) {
        prevMeaningfulLastMs = null;
      }
    }

    if (settledCount == null || settledCount <= 0) {
      return FormattedPhonemeText(
        settled: '',
        tail: formatUnitIds(allIds, wordBreakIndices: effectiveBreaks),
      );
    }
    if (settledCount >= tokens.length) {
      return FormattedPhonemeText(
        settled: formatUnitIds(allIds, wordBreakIndices: effectiveBreaks),
        tail: '',
      );
    }

    bool isBreakAt(int idx) {
      if (idx <= 0 || idx >= tokens.length) return false;
      if (effectiveBreaks.contains(idx)) return true;
      final prevId = tokens[idx - 1].id;
      return prevId == wordBarTokenId || prevId == foreignId;
    }

    var split = settledCount.clamp(0, tokens.length);
    while (split > 0 && !isBreakAt(split)) {
      split--;
    }

    final settledIds = allIds.sublist(0, split);
    final settledBreaks = <int>{
      for (final b in effectiveBreaks)
        if (b < split) b,
    };
    final tailIds = allIds.sublist(split);
    final tailBreaks = <int>{
      for (final b in effectiveBreaks)
        if (b > split) b - split,
    };

    return FormattedPhonemeText(
      settled: formatUnitIds(settledIds, wordBreakIndices: settledBreaks),
      tail: formatUnitIds(tailIds, wordBreakIndices: tailBreaks),
    );
  }

  /// Splits canonical KFGQPC Uthmani text into display word chips.
  ///
  /// Strips standalone Quranic verse-number markers (`\u0660-\u0669`,
  /// `\u06F0-\u06F9`, `\u06DD`) and the Hizb marker (`۞`, `\u06DE`), and
  /// attaches standalone waqf/ornament marks to the preceding word.
  static List<String> splitDisplayWords(String textUthmani) {
    final raw = textUthmani.trim().split(RegExp(r'[\s\u00A0]+'));
    final out = <String>[];
    final verseMarker = RegExp(r'^[\u0660-\u0669\u06F0-\u06F9\u06DD\u06DE]+$');
    final standaloneWaqf = RegExp(r'^[\u06D6-\u06DD\u06DF-\u06ED\u06E9]+$');
    for (final tok in raw) {
      if (tok.isEmpty) continue;
      if (verseMarker.hasMatch(tok)) continue;
      if (standaloneWaqf.hasMatch(tok)) {
        if (out.isNotEmpty) {
          out[out.length - 1] = '${out.last} $tok';
        }
        continue;
      }
      out.add(tok);
    }
    return out;
  }

  /// Returns `true` when [displayWord] ends with a canonical Quranic pause mark
  /// (`ۖ ۗ ۚ ۛ ۜ ۘ ۙ`) so the UI can draw a subtle breath cue on long ayahs.
  static bool endsWithPauseMark(String displayWord) =>
      RegExp(r'[\u06D6-\u06DC\u06E9]').hasMatch(displayWord);

  /// Maps a 0-based phonetic word index safely onto a display word index.
  static int mapPhoneticWordToDisplay(
    int phoneticIdx,
    int phoneticCount,
    int displayCount,
  ) {
    if (displayCount <= 0) return 0;
    if (phoneticIdx <= 0) return 0;
    if (phoneticCount <= 0) return phoneticIdx.clamp(0, displayCount - 1);
    if (phoneticCount == displayCount) return phoneticIdx.clamp(0, displayCount - 1);
    if (phoneticIdx >= phoneticCount - 1) return displayCount - 1;
    final mapped = ((phoneticIdx * displayCount) / phoneticCount).floor();
    return mapped.clamp(0, displayCount - 1);
  }
}
