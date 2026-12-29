import 'dart:math' as math;

import 'tajweed_phoneme_formatter.dart';

/// Exact monotone aligner between canonical KFGQPC Uthmani display words and
/// `TajweedFormer` phonetic words (`model.reference.words()`).
///
/// Why this exists:
/// Blind linear mapping (`phoneticIdx * displayCount / phoneticCount`) shifts
/// red highlights and word-by-word reveals onto the wrong neighboring word in
/// ayahs where written Uthmani spelling and phonetic word count differ (e.g.
/// `يَٰٓأَيُّهَا`, `هَٰؤُلَاءِ`, `فَمَالِ`, `يَبْنَؤُمَّ`, and the 29 Muqatta'at openings
/// such as `الٓمٓ` and `كٓهيعٓصٓ`).
///
/// Strictly for UI word mapping / highlighting — NEVER used to judge mistakes.
abstract final class QuranWordAligner {
  static const List<String> _phoneticConsonants = [
    'ء', 'ب', 'ت', 'ث', 'ج', 'ح', 'خ', 'د', 'ذ', 'ر', 'ز', 'س', 'ش', 'ص',
    'ض', 'ط', 'ظ', 'ع', 'غ', 'ف', 'ق', 'ك', 'ل', 'م', 'ن', 'ه', 'و', 'ي',
  ];

  /// Standard Arabic letter-name consonantal skeletons for the 14 Muqatta'at
  /// letters so multi-word phonetic names (`أَلِفْ لَامْ مِيمْ`) lock onto the
  /// single Uthmani word (`الٓمٓ`).
  static const Map<String, String> _muqattaatLetterNames = {
    'ا': 'الف',
    'ل': 'لم',
    'م': 'مم',
    'ص': 'صد',
    'ر': 'ر',
    'ك': 'كف',
    'ه': 'ه',
    'ي': 'ي',
    'ع': 'عن',
    'ط': 'ط',
    'س': 'سن',
    'ح': 'حم',
    'ق': 'قف',
    'ن': 'نن',
  };

  /// Matches harakat, tatweel, small Quranic annotation letters, maddah, and
  /// waqf ornaments (preserving base Arabic letters + dagger alif dropped separately).
  static final RegExp _stripMarksRe = RegExp(
    r'[\u0610-\u061A\u0640\u064B-\u065F\u0670\u06D6-\u06ED\u06DE\u200C-\u200F\u061C]',
  );

  /// Sun letters (`الحروف الشمسية`) where definite article `ال` assimilates.
  static const Set<String> _sunLetters = {
    'ت', 'ث', 'د', 'ذ', 'ر', 'ز', 'س', 'ش', 'ص', 'ض', 'ط', 'ظ', 'ل', 'ن',
  };

  /// Known joined Uthmani orthographies split across multiple phonetic tokens
  /// (keyed by stripped bare letters).
  static const Map<String, int> _muqattaatJoinedCounts = {
    'الم': 3,
    'المص': 4,
    'الر': 3,
    'المر': 4,
    'كهيعص': 5,
    'طه': 2,
    'طسم': 3,
    'طس': 2,
    'يس': 2,
    'ص': 1,
    'حم': 2,
    'عسق': 3,
    'ق': 1,
    'ن': 1,
  };

  /// Extracts a normalized consonantal skeleton from a canonical Uthmani word.
  static String skeletonFromUthmani(String uthmaniWord, {bool isMuqattaat = false}) {
    if (uthmaniWord.isEmpty) return '';
    // Keep bare consonants + remove marks.
    var s = uthmaniWord
        .replaceAll(_stripMarksRe, '')
        .replaceAll('ٱ', 'ا')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ؤ', 'ء')
        .replaceAll('ئ', 'ء')
        .replaceAll('ة', 'ت')
        .replaceAll('ى', 'ي')
        .replaceAll('ک', 'ك')
        .replaceAll('ی', 'ي')
        .trim();

    if (s.isEmpty) return '';

    // Expand Muqatta'at openings (e.g. `الم` -> `الفلّممم` approx) when requested.
    if (isMuqattaat && _muqattaatJoinedCounts.containsKey(s)) {
      final buf = StringBuffer();
      for (var i = 0; i < s.length; i++) {
        buf.write(_muqattaatLetterNames[s[i]] ?? s[i]);
      }
      return buf.toString();
    }

    // Handle common silent orthography (`أُولَٰئِكَ` -> drop silent و after initial ا).
    s = s.replaceAll('اولءك', 'الءك').replaceAll('اولات', 'الات').replaceAll('ماءت', 'مءت');

    // Drop word-initial bare alif (`ا`) and assimilate definite article `ال`
    // before sun letters so `ٱلرَّحْمَٰنِ` matches phonetic `رَحْمَانِ`.
    if (s.startsWith('ال') && s.length >= 3 && _sunLetters.contains(s[2])) {
      s = s.substring(2);
    } else if (s.startsWith('وال') && s.length >= 4 && _sunLetters.contains(s[3])) {
      s = 'و${s.substring(3)}';
    } else if (s.startsWith('بال') && s.length >= 4 && _sunLetters.contains(s[3])) {
      s = 'ب${s.substring(3)}';
    } else if (s.startsWith('فال') && s.length >= 4 && _sunLetters.contains(s[3])) {
      s = 'ف${s.substring(3)}';
    } else if (s.startsWith('كال') && s.length >= 4 && _sunLetters.contains(s[3])) {
      s = 'ك${s.substring(3)}';
    }

    // Remove pure long-vowel carrier letters (`ا`, `و` at end after plural `وا`, etc.)
    final out = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == 'ا') {
        // Skip silent medial/final alif in consonantal skeleton comparison.
        continue;
      }
      if (ch == ' ' || ch == '\u00A0') continue;
      out.write(ch);
    }
    final collapsed = out.toString();
    return collapsed.isEmpty ? s : collapsed;
  }

  /// Extracts a normalized consonantal skeleton from a `TajweedReferenceWord`'s
  /// unit IDs (collapsing geminates and dropping vowels/word bars).
  static String skeletonFromPhoneticUnits(List<int> units) {
    final buf = StringBuffer();
    int? prev;
    for (final id in units) {
      if (id == TajweedPhonemeFormatter.ikhfaNasalId) {
        if (prev != 26) buf.write('ن');
        prev = 26;
        continue;
      }
      if (id < 2 || id > 29) continue;
      if (id == prev) continue; // collapse geminated double consonants
      // Treat word-initial hamza (2) softly when comparing against alif-less Uthmani.
      if (buf.isEmpty && id == 2) {
        prev = id;
        continue;
      }
      buf.write(_phoneticConsonants[id - 2]);
      prev = id;
    }
    return buf.toString();
  }

  /// Computes a similarity score (`0.0..1.0`) between two consonantal skeletons.
  static double _skeletonSim(String a, String b) {
    if (a.isEmpty && b.isEmpty) return 1.0;
    if (a.isEmpty || b.isEmpty) return 0.1;
    if (a == b) return 1.0;
    final m = a.length;
    final n = b.length;
    var prev = List<int>.generate(n + 1, (j) => j);
    var curr = List<int>.filled(n + 1, 0);
    for (var i = 1; i <= m; i++) {
      curr[0] = i;
      for (var j = 1; j <= n; j++) {
        final cost = _charMatchCost(a[i - 1], b[j - 1]);
        var best = prev[j] + 1;
        final ins = curr[j - 1] + 1;
        if (ins < best) best = ins;
        final sub = prev[j - 1] + cost;
        if (sub < best) best = sub;
        curr[j] = best;
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }
    final maxLen = math.max(m, n);
    return (1.0 - prev[n] / maxLen).clamp(0.0, 1.0);
  }

  static int _charMatchCost(String a, String b) {
    if (a == b) return 0;
    // Allow soft equivalence for orthographic variants (`ة/ت/ه`, `ء/ا/و/ي`, `ص/س`, `ل/ن`).
    if ((a == 'ت' && b == 'ه') || (a == 'ه' && b == 'ت')) return 0;
    if ((a == 'ص' && b == 'س') || (a == 'س' && b == 'ص')) return 0;
    if ((a == 'و' && b == 'ء') || (a == 'ء' && b == 'و')) return 0;
    if ((a == 'ي' && b == 'ء') || (a == 'ء' && b == 'ي')) return 0;
    return 1;
  }

  /// Aligns [phoneticWords] (`0..P-1`) onto [displayWords] (`0..D-1`) using
  /// monotone dynamic programming that permits both:
  /// - **1 → 1** normal word match
  /// - **many → 1** (e.g. `الٓمٓ`, `يَٰٓأَيُّهَا`, `هَٰؤُلَاءِ`, `فَمَالِ`, `يَبْنَؤُمَّ`)
  /// - **1 → many** (rare split spellings like `مَا لِ` vs single phonetic word)
  ///
  /// Returns a list of length `phoneticWords.length`, mapping each phonetic
  /// word index `p` to its exact 0-based Uthmani display word index `d`.
  static List<int> align({
    required List<String> displayWords,
    required List<List<int>> phoneticWords,
    bool allowLeadingMuqattaat = true,
  }) {
    final pCount = phoneticWords.length;
    final dCount = displayWords.length;
    if (pCount == 0) return const [];
    if (dCount == 0) return List<int>.filled(pCount, 0);
    if (pCount == dCount) {
      return List<int>.generate(pCount, (i) => i);
    }

    // Build skeletons; check if word 0 is a Muqatta'at opening.
    final dSkels = <String>[
      for (var d = 0; d < dCount; d++)
        skeletonFromUthmani(displayWords[d], isMuqattaat: allowLeadingMuqattaat && d == 0),
    ];
    final pSkels = <String>[
      for (var p = 0; p < pCount; p++) skeletonFromPhoneticUnits(phoneticWords[p]),
    ];

    // Special clean fast-path for single-word Muqatta'at ayahs (e.g. `الم`, `يس`, `ق`, `ن`).
    if (dCount == 1) {
      return List<int>.filled(pCount, 0);
    }

    // DP state: dp[p][d] = maximum total similarity aligning phonetic[0..p] to display[0..d]
    // Transitions:
    //   1) (p-1, d-1) -> (p, d): normal 1-to-1
    //   2) (p-1, d)   -> (p, d): many phonetic words grouped onto same display word d
    //   3) (p,   d-1) -> (p, d): single phonetic word spanning display word d-1 & d
    const double negInf = -1e9;
    final dp = List<List<double>>.generate(pCount, (_) => List<double>.filled(dCount, negInf));
    final back = List<List<int>>.generate(pCount, (_) => List<int>.filled(dCount, 0));

    // Check joined concatenation similarity for many->1 phonetic merges onto display[d].
    double groupScore(int p, int d) {
      final pNorm = pSkels[p];
      final dNorm = dSkels[d];
      final direct = _skeletonSim(pNorm, dNorm);
      // Also check whether pSkels[p] is a clean substring inside a joined Uthmani word
      // (e.g. `ايها` inside `يايها`, `هؤلاء` inside `هاؤلاء`, `ام` inside `يبنؤم`).
      if (pNorm.length >= 2 && dNorm.length > pNorm.length && dNorm.contains(pNorm)) {
        return math.max(direct, 0.86);
      }
      return direct;
    }

    dp[0][0] = groupScore(0, 0);
    for (var d = 1; d < dCount; d++) {
      // Allow jumping ahead at start only with penalty.
      dp[0][d] = dp[0][d - 1] - 0.15;
      back[0][d] = 3;
    }
    for (var p = 1; p < pCount; p++) {
      // Multiple phonetic words mapping to display[0] (e.g. `الٓمٓ` or `يَٰٓأَيُّهَا`).
      dp[p][0] = dp[p - 1][0] + groupScore(p, 0) - 0.08;
      back[p][0] = 2;
    }

    for (var p = 1; p < pCount; p++) {
      for (var d = 1; d < dCount; d++) {
        final s11 = groupScore(p, d);
        var best = dp[p - 1][d - 1] + s11 + 0.12; // prefer clean 1-to-1 when tied
        var dir = 1;

        // Many phonetic -> 1 display (e.g. `يا` + `ايها` -> `يَٰٓأَيُّهَا`, `الٓمٓ`).
        final sManyOne = dp[p - 1][d] + s11 - 0.04;
        if (sManyOne > best) {
          best = sManyOne;
          dir = 2;
        }

        // 1 phonetic -> many display (rare split orthography).
        final sOneMany = dp[p][d - 1] + s11 - 0.18;
        if (sOneMany > best) {
          best = sOneMany;
          dir = 3;
        }

        dp[p][d] = best;
        back[p][d] = dir;
      }
    }

    final result = List<int>.filled(pCount, 0);
    var p = pCount - 1;
    var d = dCount - 1;
    result[p] = d;
    while (p > 0 || d > 0) {
      final dir = back[p][d];
      if (dir == 1 && p > 0 && d > 0) {
        p--;
        d--;
      } else if (dir == 2 && p > 0) {
        p--;
      } else if (dir == 3 && d > 0) {
        d--;
      } else if (p > 0) {
        p--;
      } else {
        d--;
      }
      result[p] = d;
    }
    return result;
  }

  /// Safe lookup helper: returns the exact aligned display word index when
  /// [alignment] is present, else falls back to linear ratio mapping.
  static int mapPhoneticWord(
    int phoneticIdx, {
    List<int>? alignment,
    required int phoneticCount,
    required int displayCount,
  }) {
    if (displayCount <= 0) return 0;
    if (alignment != null && alignment.isNotEmpty) {
      if (phoneticIdx <= 0) return alignment.first.clamp(0, displayCount - 1);
      if (phoneticIdx >= alignment.length) return alignment.last.clamp(0, displayCount - 1);
      return alignment[phoneticIdx].clamp(0, displayCount - 1);
    }
    return TajweedPhonemeFormatter.mapPhoneticWordToDisplay(
      phoneticIdx,
      phoneticCount,
      displayCount,
    );
  }
}
