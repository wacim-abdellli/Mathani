import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/fsrs_and_recall.dart' show formatNum;
import '../../../domain/use_cases/quran_word_aligner.dart';
import '../../../domain/use_cases/tajweed_feedback_engine.dart';
import '../../../domain/use_cases/tajweed_multihead_audit.dart';
import '../../../domain/use_cases/tajweed_phoneme_formatter.dart';

/// How Mathani evaluates a Hafs recitation (built strictly on calibrated
/// `TajweedFormer V4` outputs from `model.calibration`).
enum ReciteMode {
  /// Default: runs all validated `sites` (`cons_sub`, `cons_del`, `vowel_sub`,
  /// `vowel_del`, `vowel_ins`, `short_to_long`, `long_to_short`) plus the
  /// validated `word` readout at `strict` (or user-selected preset), skipping
  /// Madd and experimental attributes for calm, accurate memorization checks.
  memorization,

  /// Precision mode: full validated `sites` + `word` + `madd` at `strict`
  /// (plus optional user-chosen preset / experimental `qalqalah`).
  tajweed,

  /// Follow-only mode: neutral word-by-word tracking, zero judgements.
  free,
}

extension ReciteModeX on ReciteMode {
  String get labelAr => switch (this) {
        ReciteMode.memorization => 'تسميع الحفظ',
        ReciteMode.tajweed => 'تدقيق التلاوة',
        ReciteMode.free => 'تلاوة حرّة',
      };

  String get subtitleAr => switch (this) {
        ReciteMode.memorization => 'فحص معايَر للحروف والحركات والكلمات دون المدود',
        ReciteMode.tajweed => 'فحص الحركات والمدود والحروف باستخدام الفحص المعايَر',
        ReciteMode.free => 'متابعة هادئة لموضعك دون أي تنبيهات',
      };
}

/// Flow behavior when a calibrated note appears on an ayah.
enum ReciteFlow {
  /// Optional: never stops your rhythm or yanks you back; collects noted ayahs
  /// gently for quick review.
  smooth,

  /// Default: evaluates cleanly *before* advancing and pauses/blocks on any
  /// noted ayah with Retry / Replay / Qari / Dismiss controls.
  pauseOnNote,
}

/// Natural silence window after reaching the end of an ayah.
enum ReciteRhythm {
  fast(380, 'سريع'),
  normal(650, 'عادي'),
  slow(1200, 'متأنٍ'),
  manual(null, 'يدوي');

  const ReciteRhythm(this.postAyahSilenceMs, this.labelAr);
  final int? postAyahSilenceMs;
  final String labelAr;
}

/// Visibility policy for ayah word chips during recitation.
enum ReciteHidePolicy {
  /// Default: reveals words smoothly one by one as settled tokens track through them.
  revealSettled('كشف كلمة بكلمة'),

  /// Keeps the ayah hidden until the take passes (zero spoilers / zero false reveal).
  fullyHidden('مخفي حتى الإتقان'),

  /// Keeps all canonical words visible while following.
  visible('ظاهر');

  const ReciteHidePolicy(this.labelAr);
  final String labelAr;
}

/// Visual layout style for the Tasmee'a canvas.
enum ReciteCanvasStyle {
  /// Default (Tarteel-inspired): continuous flowing Mushaf page with full
  /// previous ayahs visible above and upcoming ayahs flowing below.
  mushafFlow('مصحف متصل'),

  /// Focused single-ayah stage.
  singleFocus('تركيز آية');

  const ReciteCanvasStyle(this.labelAr);
  final String labelAr;
}

enum ReciteStage {
  /// Non-Hafs (Warsh / Qalun): offers zero-download Self-Recite immediately
  /// without forcing a 56 MB Hafs model download.
  riwayaChoice,

  /// Loading/downloading TajweedFormer V4 and its reference pack.
  loadingModel,

  /// Ready for recitation or self-recite.
  ready,

  /// Recoverable initialization error.
  error,
}

enum AyahState {
  checking,
  passed,
  noted,
  incomplete,
  heardOnly,
  selfChecked,
}

class AyahFlagInfo {
  const AyahFlagInfo({
    required this.phoneticWordIndex,
    required this.displayWordIndex,
    required this.siteClass,
    required this.labelAr,
    this.expectedArabic,
    this.heardArabic,
    this.detailArabic,
    this.explanationAr,
    this.expectedCueAr,
    this.heardCueAr,
    this.isWordLevel = false,
    this.isWholeAyah = false,
    this.isMadd = false,
    this.isExperimental = false,
    this.maddClass,
    this.measuredCount,
    this.allowedCounts = const [],
    this.maddRatio,
    this.aaredAtStop = false,
    this.ruleId,
    this.wordStartMs,
    this.wordEndMs,
  });

  final int phoneticWordIndex;
  final int displayWordIndex;
  final String siteClass;
  final String labelAr;

  /// Pure RTL Arabic rendering of the expected word/window (when available).
  final String? expectedArabic;

  /// Pure RTL Arabic rendering of the model's top alternative word/window (when available).
  final String? heardArabic;

  /// Optional exact site-window diff (e.g. `قِ ← مِ`) shown inside the inspector.
  final String? detailArabic;

  /// Clear, calm Arabic explanation of what the microphone detected at this site.
  final String? explanationAr;

  /// Concise «المطلوب» cue derived from calibrated unit IDs (never raw glued letters).
  final String? expectedCueAr;

  /// Concise «ما التقطه الميكروفون» cue derived from calibrated unit IDs.
  final String? heardCueAr;

  /// `true` when emitted by the validated `word` readout rather than a specific site.
  final bool isWordLevel;

  /// `true` when flagging the whole ayah (e.g. reciting a different ayah).
  final bool isWholeAyah;
  final bool isMadd;
  final bool isExperimental;

  /// Validated Madd duration metadata (for the visual `٢ | ٤ | ٦` harakat meter).
  final String? maddClass;
  final int? measuredCount;
  final List<int> allowedCounts;
  final double? maddRatio;
  final bool aaredAtStop;

  /// Optional dataset rule id (Madd / Qalqalah only) for classical book citations.
  final String? ruleId;

  /// Optional padded 20 ms-derived word window in ms for pinpoint 1-second replay.
  final int? wordStartMs;
  final int? wordEndMs;

  AyahFlagInfo copyWithWordWindow({int? wordStartMs, int? wordEndMs}) => AyahFlagInfo(
        phoneticWordIndex: phoneticWordIndex,
        displayWordIndex: displayWordIndex,
        siteClass: siteClass,
        labelAr: labelAr,
        expectedArabic: expectedArabic,
        heardArabic: heardArabic,
        detailArabic: detailArabic,
        explanationAr: explanationAr,
        expectedCueAr: expectedCueAr,
        heardCueAr: heardCueAr,
        isWordLevel: isWordLevel,
        isWholeAyah: isWholeAyah,
        isMadd: isMadd,
        isExperimental: isExperimental,
        maddClass: maddClass,
        measuredCount: measuredCount,
        allowedCounts: allowedCounts,
        maddRatio: maddRatio,
        aaredAtStop: aaredAtStop,
        ruleId: ruleId,
        wordStartMs: wordStartMs ?? this.wordStartMs,
        wordEndMs: wordEndMs ?? this.wordEndMs,
      );

  AyahFlagInfo copyWithExplanation({
    String? labelAr,
    String? explanationAr,
    String? detailArabic,
    String? expectedCueAr,
    String? heardCueAr,
  }) =>
      AyahFlagInfo(
        phoneticWordIndex: phoneticWordIndex,
        displayWordIndex: displayWordIndex,
        siteClass: siteClass,
        labelAr: labelAr ?? this.labelAr,
        expectedArabic: expectedArabic,
        heardArabic: heardArabic,
        detailArabic: detailArabic ?? this.detailArabic,
        explanationAr: explanationAr ?? this.explanationAr,
        expectedCueAr: expectedCueAr ?? this.expectedCueAr,
        heardCueAr: heardCueAr ?? this.heardCueAr,
        isWordLevel: isWordLevel,
        isWholeAyah: isWholeAyah,
        isMadd: isMadd,
        isExperimental: isExperimental,
        maddClass: maddClass,
        measuredCount: measuredCount,
        allowedCounts: allowedCounts,
        maddRatio: maddRatio,
        aaredAtStop: aaredAtStop,
        ruleId: ruleId,
        wordStartMs: wordStartMs,
        wordEndMs: wordEndMs,
      );

  /// Coarse Tajweed category for color coding & end-of-session scorecard.
  String get tajweedCategory => switch (siteClass) {
        'cons_sub' || 'cons_del' || 'word' || 'wrong_ayah' || 'word_sub' || 'word_del' => 'letters',
        'vowel_sub' || 'vowel_del' || 'vowel_ins' => 'vowels',
        'madd' || 'short_to_long' || 'long_to_short' => 'madd',
        'qalqalah' => 'qalqalah',
        _ => 'letters',
      };

  /// Concise Arabic micro-tag shown on flagged word chips.
  String get shortTagAr => switch (siteClass) {
        'wrong_ayah' => 'آية مختلفة',
        'word_sub' => 'كلمة مختلفة',
        'word_del' => 'كلمة ناقصة',
        _ => switch (tajweedCategory) {
            'vowels' => 'حركة',
            'madd' => 'مدّ',
            'qalqalah' => 'قلقلة',
            _ => 'حرف',
          },
      };

  String? get maddClassLabelAr => switch (maddClass) {
        'fixed2' => 'مدّ طبيعي',
        'muttasil' => 'مدّ واجب متصل',
        'free' => aaredAtStop ? 'مدّ عارض للسكون' : 'مدّ جائز / عارض',
        'lazim' => 'مدّ لازم',
        _ => null,
      };
}

class AyahTakeResult {
  const AyahTakeResult({
    required this.state,
    required this.heardArabic,
    this.flags = const [],
    this.checkedSites = 0,
    this.wordCount = 0,
    this.lockNoticeAr,
    this.waslBoundary = false,
    this.wavBytes,
    this.dismissed = false,
  });

  final AyahState state;
  final String heardArabic;
  final List<AyahFlagInfo> flags;
  final int checkedSites;
  final int wordCount;
  final String? lockNoticeAr;
  final bool waslBoundary;

  /// In-memory 16 kHz mono WAV clip of the learner's own recording for this
  /// ayah (kept briefly in RAM for instant replay; never written to disk).
  final Uint8List? wavBytes;

  /// `true` when the learner tapped «تلاوتي صحيحة» to dismiss a false positive.
  final bool dismissed;

  bool get isActiveNote => state == AyahState.noted && !dismissed && flags.isNotEmpty;

  Set<int> get flaggedDisplayWordIndices => dismissed
      ? const {}
      : {
          for (final f in flags) f.displayWordIndex,
        };

  AyahTakeResult copyWith({
    AyahState? state,
    String? heardArabic,
    List<AyahFlagInfo>? flags,
    int? checkedSites,
    int? wordCount,
    String? lockNoticeAr,
    bool? waslBoundary,
    Uint8List? wavBytes,
    bool? dismissed,
  }) {
    return AyahTakeResult(
      state: state ?? this.state,
      heardArabic: heardArabic ?? this.heardArabic,
      flags: flags ?? this.flags,
      checkedSites: checkedSites ?? this.checkedSites,
      wordCount: wordCount ?? this.wordCount,
      lockNoticeAr: lockNoticeAr ?? this.lockNoticeAr,
      waslBoundary: waslBoundary ?? this.waslBoundary,
      wavBytes: wavBytes ?? this.wavBytes,
      dismissed: dismissed ?? this.dismissed,
    );
  }
}

/// Maps calibrated engine class identifiers to calm, non-ruling Arabic labels.
String reciteClassLabelAr(String siteClass) => switch (siteClass) {
      'wrong_ayah' => 'يبدو أنك قرأت آية أخرى',
      'word_sub' => 'كلمة مختلفة عن الآية',
      'word_del' => 'كلمة لم تُسمَع في التلاوة',
      'word' => 'راجع هذه الكلمة',
      'vowel_sub' => 'اختلاف محتمل في الحركة',
      'vowel_del' => 'حركة غير مسموعة',
      'vowel_ins' => 'حركة زائدة محتملة',
      'short_to_long' => 'تطويل حركة قصيرة',
      'long_to_short' => 'تقصير مدّ محتمل',
      'cons_sub' => 'اختلاف محتمل في الحرف',
      'cons_del' => 'حرف غير مسموع',
      'madd' => 'مقدار المدّ',
      'qalqalah' => 'قلقلة (تجريبي)',
      'gemination' => 'شدّة (تجريبي)',
      _ => 'ملاحظة على الموضع',
    };

/// Returns the V12 thematic branch cue for an ayah when available (powers
/// step 2 of the calm 3-step tiered Hint!).
String? thematicCueForAyah({
  required SurahTreeSpec spec,
  required int verseNumber,
  required bool isWarsh,
}) {
  for (final br in spec.branches) {
    final range = isWarsh ? br.warshRange : br.hafsRange;
    if (verseNumber >= range.$1 && verseNumber <= range.$2) {
      final parts = <String>[
        if (br.titleAr.trim().isNotEmpty) br.titleAr.trim(),
        if (br.hintAr.trim().isNotEmpty) br.hintAr.trim(),
      ];
      return parts.isEmpty ? null : parts.join(' — ');
    }
  }
  return null;
}

/// Selection scope for a recitation session.
enum ReciteScopeKind { branch, customRange, fullSurah, retryNoted }

int _sitePriority(String cls) => switch (cls) {
      'cons_sub' || 'cons_del' => 3,
      'long_to_short' || 'short_to_long' => 2,
      _ => 1,
    };

const List<String> _unitConsonantLabelsAr = [
  'الهمزة (أ)', 'الباء (ب)', 'التاء (ت)', 'الثاء (ث)', 'الجيم (ج)', 'الحاء (ح)',
  'الخاء (خ)', 'الدال (د)', 'الذال (ذ)', 'الراء (ر)', 'الزاي (ز)', 'السين (س)',
  'الشين (ش)', 'الصاد (ص)', 'الضاد (ض)', 'الطاء (ط)', 'الظاء (ظ)', 'العين (ع)',
  'الغين (غ)', 'الفاء (ف)', 'القاف (ق)', 'الكاف (ك)', 'اللام (ل)', 'الميم (م)',
  'النون (ن)', 'الهاء (ه)', 'الواو (و)', 'الياء (ي)',
];

String? _unitConsonantLabelAr(int id) {
  if (id == 30) return 'الغنة';
  if (id >= 2 && id <= 29) return _unitConsonantLabelsAr[id - 2];
  return null;
}

String? _unitVowelLabelAr(int id) => switch (id) {
      31 => 'فتحة',
      32 => 'كسرة',
      33 => 'ضمة',
      34 => 'ألف مدّ',
      35 => 'ياء مدّ',
      36 => 'واو مدّ',
      _ => null,
    };

bool _isUnitVowelId(int id) => id >= 31 && id <= 36;

/// Produces a clear, calm, non-ruling Arabic sentence describing what the
/// microphone heard directly from the calibrated [TajweedFeedbackEngine] unit
/// IDs (never diffs decoded text, never uses raw glued phonetic letters).
String? describeCalibratedSiteFlagAr({
  required String siteClass,
  List<int> window = const [],
  List<int> alternative = const [],
  String? maddClass,
  int? measuredCount,
  List<int> allowedCounts = const [],
}) {
  // Locate the single differing position between `window` and `alternative`.
  int? diffPos;
  if (window.isNotEmpty && alternative.isNotEmpty) {
    final minLen = window.length < alternative.length ? window.length : alternative.length;
    for (var i = 0; i < minLen; i++) {
      if (window[i] != alternative[i]) {
        diffPos = i;
        break;
      }
    }
    diffPos ??= minLen;
  }

  String? precedingConsonant(int pos) {
    for (var i = pos - 1; i >= 0 && i < window.length; i--) {
      if (!_isUnitVowelId(window[i])) {
        return _unitConsonantLabelAr(window[i]);
      }
    }
    return null;
  }

  switch (siteClass) {
    case 'cons_sub':
      if (diffPos != null && diffPos < window.length && diffPos < alternative.length) {
        final expName = _unitConsonantLabelAr(window[diffPos]);
        final heardName = _unitConsonantLabelAr(alternative[diffPos]);
        if (expName != null && heardName != null) {
          return 'سُمع حرف «$heardName» بدلًا من «$expName»';
        }
      }
      return 'سُمع حرف مختلف في هذه الكلمة';

    case 'cons_del':
      if (diffPos != null && diffPos < window.length) {
        final expName = _unitConsonantLabelAr(window[diffPos]);
        if (expName != null) {
          return 'حرف «$expName» لم يُسمع بوضوح في هذه الكلمة';
        }
      }
      return 'حرف لم يُسمع بوضوح في هذه الكلمة';

    case 'vowel_sub':
      if (diffPos != null && diffPos < window.length && diffPos < alternative.length) {
        final expVowel = _unitVowelLabelAr(window[diffPos]);
        final heardVowel = _unitVowelLabelAr(alternative[diffPos]);
        final consName = precedingConsonant(diffPos);
        if (expVowel != null && heardVowel != null) {
          return consName != null
              ? 'على حرف «$consName»: سُمعت «$heardVowel» بدلًا من «$expVowel»'
              : 'سُمعت «$heardVowel» بدلًا من «$expVowel»';
        }
      }
      return 'اختلاف محتمل في الحركة — استمع لمقطع الكلمة للمقارنة';

    case 'vowel_del':
      if (diffPos != null && diffPos < window.length) {
        final expVowel = _unitVowelLabelAr(window[diffPos]);
        final consName = precedingConsonant(diffPos);
        if (expVowel != null) {
          return consName != null
              ? 'على حرف «$consName»: سُمع سكون بدلًا من «$expVowel»'
              : 'سُمع سكون بدلًا من «$expVowel»';
        }
      }
      return 'حركة لم تُسمع بوضوح في هذه الكلمة';

    case 'vowel_ins':
      if (diffPos != null && diffPos < alternative.length) {
        final heardVowel = _unitVowelLabelAr(alternative[diffPos]);
        final consName = precedingConsonant(diffPos);
        if (heardVowel != null) {
          return consName != null
              ? 'زِيدت «$heardVowel» بعد حرف «$consName» الساكن'
              : 'سُمعت حركة «$heardVowel» زائدة على حرف ساكن';
        }
      }
      return 'سُمعت حركة زائدة على حرف ساكن';

    case 'short_to_long':
      if (diffPos != null && diffPos < window.length && diffPos < alternative.length) {
        final expVowel = _unitVowelLabelAr(window[diffPos]);
        final heardVowel = _unitVowelLabelAr(alternative[diffPos]);
        final consName = precedingConsonant(diffPos);
        if (expVowel != null && heardVowel != null) {
          return consName != null
              ? 'طوّلت «$expVowel» على حرف «$consName» فصارت «$heardVowel»'
              : 'طوّلت «$expVowel» فصارت «$heardVowel»';
        }
      }
      return 'طوّلت حركة قصيرة فصارت مدًّا';

    case 'long_to_short':
      if (diffPos != null && diffPos < window.length && diffPos < alternative.length) {
        final expVowel = _unitVowelLabelAr(window[diffPos]);
        final heardVowel = _unitVowelLabelAr(alternative[diffPos]);
        if (expVowel != null && heardVowel != null) {
          return 'قُصّر «$expVowel» فصار «$heardVowel» فقط';
        }
      }
      return 'قُصّر حرف المدّ عن مقداره';

    case 'madd':
      if (measuredCount != null && allowedCounts.isNotEmpty) {
        final allowed = allowedCounts.map(formatNum).join(' أو ');
        return 'قِيس المدّ بـ ${formatNum(measuredCount)} حركات، والمطلوب $allowed حركات';
      }
      return 'تحقّق من مقدار المدّ في هذه الكلمة';

    case 'qalqalah':
      return 'لم تظهر القلقلة بوضوح على الحرف الساكن (تنبيه تجريبي)';

    case 'word_del':
      return 'هذه الكلمة لم تُسمع في تلاوتك — أعد قراءتها بوضوح';

    case 'word_sub':
      return 'نُطقت هذه الكلمة مختلفة عن نصّ الآية — استمع لمقطعها بصوتك للمقارنة';

    case 'wrong_ayah':
      return 'التلاوة لم تطابق هذه الآية — استمع لتسجيلك أو اكشف الآية للمقارنة';

    default:
      return null;
  }
}

/// Produces concise two-part «المطلوب» vs «ما التقطه الميكروفون» cues strictly
/// from calibrated [TajweedFeedbackEngine] unit IDs (zero decoded-text diff,
/// zero ugly glued phoneme letters).
({String? expectedCueAr, String? heardCueAr}) describeCalibratedComparisonAr({
  required String siteClass,
  List<int> window = const [],
  List<int> alternative = const [],
  int? measuredCount,
  List<int> allowedCounts = const [],
}) {
  int? diffPos;
  if (window.isNotEmpty && alternative.isNotEmpty) {
    final minLen = window.length < alternative.length ? window.length : alternative.length;
    for (var i = 0; i < minLen; i++) {
      if (window[i] != alternative[i]) {
        diffPos = i;
        break;
      }
    }
    diffPos ??= minLen;
  }

  String? precedingConsonant(int pos) {
    for (var i = pos - 1; i >= 0 && i < window.length; i--) {
      if (!_isUnitVowelId(window[i])) return _unitConsonantLabelAr(window[i]);
    }
    return null;
  }

  switch (siteClass) {
    case 'cons_sub':
      if (diffPos != null && diffPos < window.length && diffPos < alternative.length) {
        final expName = _unitConsonantLabelAr(window[diffPos]);
        final heardName = _unitConsonantLabelAr(alternative[diffPos]);
        if (expName != null && heardName != null) {
          return (expectedCueAr: 'حرف $expName', heardCueAr: 'حرف $heardName');
        }
      }
      return (expectedCueAr: 'حرف الكلمة الأصلي', heardCueAr: 'حرف مختلف');

    case 'cons_del':
      if (diffPos != null && diffPos < window.length) {
        final expName = _unitConsonantLabelAr(window[diffPos]);
        if (expName != null) {
          return (expectedCueAr: 'حرف $expName', heardCueAr: 'لم يُسمع بوضوح');
        }
      }
      return (expectedCueAr: 'نطق جميع الحروف', heardCueAr: 'حرف لم يُسمع بوضوح');

    case 'vowel_sub':
      if (diffPos != null && diffPos < window.length && diffPos < alternative.length) {
        final expVowel = _unitVowelLabelAr(window[diffPos]);
        final heardVowel = _unitVowelLabelAr(alternative[diffPos]);
        final consName = precedingConsonant(diffPos);
        if (expVowel != null && heardVowel != null) {
          return (
            expectedCueAr: consName != null ? '$expVowel على $consName' : expVowel,
            heardCueAr: '$heardVowel بدلًا من $expVowel',
          );
        }
      }
      return (expectedCueAr: 'حركة الحرف الصحيحة', heardCueAr: 'حركة مختلفة');

    case 'vowel_del':
      if (diffPos != null && diffPos < window.length) {
        final expVowel = _unitVowelLabelAr(window[diffPos]);
        final consName = precedingConsonant(diffPos);
        if (expVowel != null) {
          return (
            expectedCueAr: consName != null ? '$expVowel على $consName' : expVowel,
            heardCueAr: 'سكون بدلًا من $expVowel',
          );
        }
      }
      return (expectedCueAr: 'حركة ظاهرة', heardCueAr: 'سُمع سكون');

    case 'vowel_ins':
      if (diffPos != null && diffPos < alternative.length) {
        final heardVowel = _unitVowelLabelAr(alternative[diffPos]);
        final consName = precedingConsonant(diffPos);
        if (heardVowel != null) {
          return (
            expectedCueAr: consName != null ? 'سكون على $consName' : 'حرف ساكن',
            heardCueAr: 'حركة زائدة ($heardVowel)',
          );
        }
      }
      return (expectedCueAr: 'حرف ساكن', heardCueAr: 'حركة زائدة');

    case 'short_to_long':
      if (diffPos != null && diffPos < window.length && diffPos < alternative.length) {
        final expVowel = _unitVowelLabelAr(window[diffPos]);
        final heardVowel = _unitVowelLabelAr(alternative[diffPos]);
        final consName = precedingConsonant(diffPos);
        if (expVowel != null && heardVowel != null) {
          return (
            expectedCueAr: consName != null ? '$expVowel قصيرة على $consName' : '$expVowel قصيرة',
            heardCueAr: 'تطويل إلى $heardVowel',
          );
        }
      }
      return (expectedCueAr: 'حركة قصيرة', heardCueAr: 'تطويل إلى مدّ');

    case 'long_to_short':
      if (diffPos != null && diffPos < window.length && diffPos < alternative.length) {
        final expVowel = _unitVowelLabelAr(window[diffPos]);
        final heardVowel = _unitVowelLabelAr(alternative[diffPos]);
        if (expVowel != null && heardVowel != null) {
          return (expectedCueAr: expVowel, heardCueAr: 'تقصير إلى $heardVowel');
        }
      }
      return (expectedCueAr: 'مدّ كامل', heardCueAr: 'تقصير حرف المدّ');

    case 'madd':
      return (
        expectedCueAr: allowedCounts.isNotEmpty
            ? 'مدّ ${allowedCounts.map(formatNum).join(' أو ')} حركات'
            : 'مقدار المدّ',
        heardCueAr: measuredCount != null ? 'قِيس بـ ${formatNum(measuredCount)} حركات' : 'مقدار مختلف',
      );

    case 'qalqalah':
      return (expectedCueAr: 'إظهار القلقلة', heardCueAr: 'لم تظهر بوضوح (تجريبي)');

    case 'word_del':
      return (expectedCueAr: 'قراءة الكلمة كاملة', heardCueAr: 'لم تُسمع في التلاوة');

    case 'word_sub':
      return (expectedCueAr: 'نصّ الكلمة في الآية', heardCueAr: 'كلمة مختلفة عن النصّ');

    case 'wrong_ayah':
      return (expectedCueAr: 'نصّ الآية الحالية', heardCueAr: 'آية أخرى أو تلاوة غير مطابقة');

    default:
      return (expectedCueAr: null, heardCueAr: null);
  }
}

/// Pure helper that converts a calibrated [EngineResult] into sorted
/// display-word [AyahFlagInfo] items. Shared by [ReciteController] and unit
/// tests so both exercise the exact same calibrated flag logic.
List<AyahFlagInfo> buildCalibratedAyahFlags({
  required EngineResult eval,
  required ReciteMode mode,
  required String preset,
  required bool optInQalqalah,
  required bool waslBoundary,
  required int phoneticCount,
  required int displayWordCount,
  List<int>? phoneticToDisplayMap,
}) {
  if (mode == ReciteMode.free) return const [];

  // Measured whole-ayah mismatch check (stops wrong-ayah takes with one clear red alert).
  final auditFlags = eval.multiHeadAudit?.flags ?? const <MultiHeadFlag>[];
  for (final af in auditFlags) {
    if (af.kind == MultiHeadFlagKind.wrongAyah) {
      return [
        AyahFlagInfo(
          phoneticWordIndex: 0,
          displayWordIndex: 0,
          siteClass: 'wrong_ayah',
          labelAr: reciteClassLabelAr('wrong_ayah'),
          explanationAr: describeCalibratedSiteFlagAr(siteClass: 'wrong_ayah'),
          expectedCueAr: 'نصّ الآية الحالية',
          heardCueAr: 'آية أخرى أو تلاوة غير مطابقة',
          isWholeAyah: true,
        ),
      ];
    }
  }

  final lastWordIdx = phoneticCount > 0 ? phoneticCount - 1 : -1;
  final wordPreset = switch (preset) {
    'strict' => 'strict',
    'balanced' => 'general',
    _ => 'beginner',
  };

  final wordUnitRanges = <int, (int start, int end)>{};
  for (var i = 0; i < eval.pathWord.length; i++) {
    final w = eval.pathWord[i];
    final prev = wordUnitRanges[w];
    if (prev == null) {
      wordUnitRanges[w] = (i, i + 1);
    } else {
      wordUnitRanges[w] = (prev.$1, i + 1);
    }
  }

  final flagsByDisplayWord = <int, ({AyahFlagInfo info, double score, int priority})>{};

  // Pass 1: validated `sites` (runs in BOTH memorization and tajweed modes!).
  for (final s in eval.sites) {
    if (waslBoundary && s.wordIndex == lastWordIdx) continue;
    final topCls = s.flagged[preset]?.siteClass;
    if (topCls == null) continue;
    final alt = s.classes[topCls];
    final dIdx = QuranWordAligner.mapPhoneticWord(
      s.wordIndex,
      alignment: phoneticToDisplayMap,
      phoneticCount: phoneticCount,
      displayCount: displayWordCount,
    );

    final winExpAr = s.window.isNotEmpty ? TajweedPhonemeFormatter.formatUnitIds(s.window) : null;
    final winAltAr =
        alt != null && alt.alternative.isNotEmpty ? TajweedPhonemeFormatter.formatUnitIds(alt.alternative) : null;
    final detailAr = (winExpAr != null && winAltAr != null) ? '$winExpAr ← $winAltAr' : null;

    String? expectedAr = winExpAr;
    String? heardAr = winAltAr;
    final range = wordUnitRanges[s.wordIndex];
    if (range != null && alt != null) {
      final (ws, we) = range;
      final wordUnits = eval.path.sublist(ws, we);
      final localStart = s.unitIndex - ws;
      final localEnd = localStart + s.window.length;
      if (localStart >= 0 && localEnd <= wordUnits.length) {
        final altWordUnits = <int>[
          ...wordUnits.sublist(0, localStart),
          ...alt.alternative,
          ...wordUnits.sublist(localEnd),
        ];
        expectedAr = TajweedPhonemeFormatter.formatUnitIds(wordUnits);
        heardAr = altWordUnits.isNotEmpty ? TajweedPhonemeFormatter.formatUnitIds(altWordUnits) : winAltAr;
      }
    }

    final prio = _sitePriority(topCls);
    final score = alt?.fused ?? double.negativeInfinity;
    final cmp = describeCalibratedComparisonAr(
      siteClass: topCls,
      window: s.window,
      alternative: alt?.alternative ?? const [],
    );
    final existing = flagsByDisplayWord[dIdx];
    if (existing == null || prio > existing.priority || (prio == existing.priority && score > existing.score)) {
      flagsByDisplayWord[dIdx] = (
        info: AyahFlagInfo(
          phoneticWordIndex: s.wordIndex,
          displayWordIndex: dIdx,
          siteClass: topCls,
          labelAr: reciteClassLabelAr(topCls),
          expectedArabic: expectedAr,
          heardArabic: heardAr,
          detailArabic: detailAr,
          explanationAr: describeCalibratedSiteFlagAr(
            siteClass: topCls,
            window: s.window,
            alternative: alt?.alternative ?? const [],
          ),
          expectedCueAr: cmp.expectedCueAr,
          heardCueAr: cmp.heardCueAr,
        ),
        score: score,
        priority: prio,
      );
    }
  }

  // Pass 2: validated `word` readout (complement in BOTH memorization and tajweed modes).
  for (final wr in eval.words) {
    if (waslBoundary && wr.wordIndex == lastWordIdx) continue;
    if (wr.flagged[wordPreset] != true) continue;
    final dIdx = QuranWordAligner.mapPhoneticWord(
      wr.wordIndex,
      alignment: phoneticToDisplayMap,
      phoneticCount: phoneticCount,
      displayCount: displayWordCount,
    );
    if (flagsByDisplayWord.containsKey(dIdx)) continue;
    final cls = wr.siteClass.isNotEmpty ? wr.siteClass : 'word';
    final expectedAr = wr.window.isNotEmpty ? TajweedPhonemeFormatter.formatUnitIds(wr.window) : null;
    final heardAr = wr.alternative.isNotEmpty ? TajweedPhonemeFormatter.formatUnitIds(wr.alternative) : null;
    final cmp = describeCalibratedComparisonAr(
      siteClass: cls,
      window: wr.window,
      alternative: wr.alternative,
    );
    flagsByDisplayWord[dIdx] = (
      info: AyahFlagInfo(
        phoneticWordIndex: wr.wordIndex,
        displayWordIndex: dIdx,
        siteClass: cls,
        labelAr: reciteClassLabelAr(cls),
        expectedArabic: expectedAr,
        heardArabic: heardAr,
        explanationAr: describeCalibratedSiteFlagAr(
          siteClass: cls,
          window: wr.window,
          alternative: wr.alternative,
        ),
        expectedCueAr: cmp.expectedCueAr,
        heardCueAr: cmp.heardCueAr,
        isWordLevel: true,
      ),
      score: wr.fused,
      priority: _sitePriority(cls),
    );
  }

  // Pass 3: Tajweed mode only (`madd` + opt-in experimental `qalqalah`).
  if (mode == ReciteMode.tajweed) {
    final maddPreset = (preset == 'sensitive' || preset == 'very_sensitive') ? 'balanced' : preset;
    for (final md in eval.maddItems) {
      if (md.flagged[maddPreset] != true) continue;
      final wIdx = md.unitIndex < eval.pathWord.length ? eval.pathWord[md.unitIndex] : 0;
      if (waslBoundary && wIdx == lastWordIdx) continue;
      final dIdx = QuranWordAligner.mapPhoneticWord(
        wIdx,
        alignment: phoneticToDisplayMap,
        phoneticCount: phoneticCount,
        displayCount: displayWordCount,
      );
      final ruleId = switch (md.maddClass) {
        'lazim' => 'R187_R188_LAZIM',
        'muttasil' => 'R185_MUTTASIL',
        'free' => md.aaredAtStop ? 'R189_AARED' : 'R186_MUNFASIL',
        _ => 'R180_TABEEI',
      };
      final cmp = describeCalibratedComparisonAr(
        siteClass: 'madd',
        measuredCount: md.count[maddPreset],
        allowedCounts: md.scoring,
      );
      flagsByDisplayWord.putIfAbsent(
        dIdx,
        () => (
          info: AyahFlagInfo(
            phoneticWordIndex: wIdx,
            displayWordIndex: dIdx,
            siteClass: 'madd',
            labelAr: reciteClassLabelAr('madd'),
            explanationAr: describeCalibratedSiteFlagAr(
              siteClass: 'madd',
              maddClass: md.maddClass,
              measuredCount: md.count[maddPreset],
              allowedCounts: md.scoring,
            ),
            expectedCueAr: cmp.expectedCueAr,
            heardCueAr: cmp.heardCueAr,
            isMadd: true,
            maddClass: md.maddClass,
            measuredCount: md.count[maddPreset],
            allowedCounts: md.scoring,
            maddRatio: md.ratio,
            aaredAtStop: md.aaredAtStop,
            ruleId: ruleId,
          ),
          score: 0.0,
          priority: 0,
        ),
      );
    }
    if (optInQalqalah) {
      for (final q in eval.qalqalahItems) {
        if (q.flagged[maddPreset] != true) continue;
        final wIdx = q.unitIndex < eval.pathWord.length ? eval.pathWord[q.unitIndex] : 0;
        if (waslBoundary && wIdx == lastWordIdx) continue;
        final dIdx = QuranWordAligner.mapPhoneticWord(
          wIdx,
          alignment: phoneticToDisplayMap,
          phoneticCount: phoneticCount,
          displayCount: displayWordCount,
        );
        flagsByDisplayWord.putIfAbsent(
          dIdx,
          () => (
            info: AyahFlagInfo(
              phoneticWordIndex: wIdx,
              displayWordIndex: dIdx,
              siteClass: 'qalqalah',
              labelAr: reciteClassLabelAr('qalqalah'),
              explanationAr: describeCalibratedSiteFlagAr(siteClass: 'qalqalah'),
              expectedCueAr: 'إظهار القلقلة',
              heardCueAr: 'لم تظهر بوضوح (تجريبي)',
              isExperimental: true,
              ruleId: (wIdx == lastWordIdx) ? 'R201_QALQALAH_KUBRA' : 'R200_QALQALAH_SUGHRA',
            ),
            score: 0.0,
            priority: 0,
          ),
        );
      }
    }
  }

  // Pass 4: Measured multi-head whole-word swap (`word_sub`), skipped word
  // (`word_del`), and optional single-unit confirmation (`siteConfirm`).
  for (final af in auditFlags) {
    if (af.kind == MultiHeadFlagKind.wrongAyah) continue;
    if (waslBoundary && af.wordIndex == lastWordIdx) continue;
    final dIdx = QuranWordAligner.mapPhoneticWord(
      af.wordIndex,
      alignment: phoneticToDisplayMap,
      phoneticCount: phoneticCount,
      displayCount: displayWordCount,
    );
    if (af.kind == MultiHeadFlagKind.wordSub) {
      final expAr = af.expectedUnits.isNotEmpty
          ? TajweedPhonemeFormatter.formatUnitIds(af.expectedUnits)
          : null;
      final heardAr = af.heardUnits.isNotEmpty
          ? TajweedPhonemeFormatter.formatUnitIds(af.heardUnits)
          : null;
      flagsByDisplayWord[dIdx] = (
        info: AyahFlagInfo(
          phoneticWordIndex: af.wordIndex,
          displayWordIndex: dIdx,
          siteClass: 'word_sub',
          labelAr: reciteClassLabelAr('word_sub'),
          expectedArabic: expAr,
          heardArabic: heardAr,
          explanationAr: describeCalibratedSiteFlagAr(siteClass: 'word_sub'),
          expectedCueAr: 'نصّ الكلمة في الآية',
          heardCueAr: 'كلمة مختلفة عن النصّ',
          isWordLevel: true,
        ),
        score: af.score,
        priority: 4,
      );
    } else if (af.kind == MultiHeadFlagKind.wordDel) {
      final expAr = af.expectedUnits.isNotEmpty
          ? TajweedPhonemeFormatter.formatUnitIds(af.expectedUnits)
          : null;
      flagsByDisplayWord[dIdx] = (
        info: AyahFlagInfo(
          phoneticWordIndex: af.wordIndex,
          displayWordIndex: dIdx,
          siteClass: 'word_del',
          labelAr: reciteClassLabelAr('word_del'),
          expectedArabic: expAr,
          heardArabic: '—',
          explanationAr: describeCalibratedSiteFlagAr(siteClass: 'word_del'),
          expectedCueAr: 'قراءة الكلمة كاملة',
          heardCueAr: 'لم تُسمع في التلاوة',
          isWordLevel: true,
        ),
        score: af.score,
        priority: 4,
      );
    } else if (af.kind == MultiHeadFlagKind.siteConfirm) {
      final expAr = af.expectedUnits.isNotEmpty
          ? TajweedPhonemeFormatter.formatUnitIds(af.expectedUnits)
          : null;
      final heardAr = af.heardUnits.isNotEmpty
          ? TajweedPhonemeFormatter.formatUnitIds(af.heardUnits)
          : null;
      final cmp = describeCalibratedComparisonAr(
        siteClass: af.siteClass,
        window: af.expectedUnits,
        alternative: af.heardUnits,
      );
      flagsByDisplayWord.putIfAbsent(
        dIdx,
        () => (
          info: AyahFlagInfo(
            phoneticWordIndex: af.wordIndex,
            displayWordIndex: dIdx,
            siteClass: af.siteClass,
            labelAr: reciteClassLabelAr(af.siteClass),
            explanationAr: describeCalibratedSiteFlagAr(
              siteClass: af.siteClass,
              window: af.expectedUnits,
              alternative: af.heardUnits,
            ),
            expectedCueAr: cmp.expectedCueAr,
            heardCueAr: cmp.heardCueAr,
            expectedArabic: expAr,
            heardArabic: heardAr,
          ),
          score: af.score,
          priority: _sitePriority(af.siteClass),
        ),
      );
    }
  }

  // Compute padded `(startMs, endMs)` word windows from 20 ms `timing_log_probs` spans.
  final wordMsWindow = <int, (int startMs, int endMs)>{};
  if (eval.spans.isNotEmpty) {
    final frameBounds = <int, (int first, int lastExcl)>{};
    for (final sp in eval.spans) {
      if (sp.unitIndex < 0 || sp.unitIndex >= eval.pathWord.length) continue;
      final wIdx = eval.pathWord[sp.unitIndex];
      final prev = frameBounds[wIdx];
      if (prev == null) {
        frameBounds[wIdx] = (sp.startFrame, sp.endFrameExclusive);
      } else {
        frameBounds[wIdx] = (
          sp.startFrame < prev.$1 ? sp.startFrame : prev.$1,
          sp.endFrameExclusive > prev.$2 ? sp.endFrameExclusive : prev.$2,
        );
      }
    }
    for (final e in frameBounds.entries) {
      final rawStart = e.value.$1 * 20;
      final rawEnd = e.value.$2 * 20;
      if (rawEnd > rawStart) {
        final sMs = (rawStart - 180).clamp(0, 120000);
        final eMs = rawEnd + 180;
        wordMsWindow[e.key] = (sMs, eMs);
      }
    }
  }

  final sortedKeys = flagsByDisplayWord.keys.toList()..sort();
  return [
    for (final k in sortedKeys)
      () {
        final f = flagsByDisplayWord[k]!.info;
        if (f.isWholeAyah) return f;
        final win = wordMsWindow[f.phoneticWordIndex];
        return win == null ? f : f.copyWithWordWindow(wordStartMs: win.$1, wordEndMs: win.$2);
      }(),
  ];
}

/// Safely slices a `[startMs .. endMs]` PCM16 segment out of a 44-byte RIFF
/// WAV buffer and returns a fresh valid WAV clip (`null` if `< 150 ms`).
Uint8List? sliceWavMs(
  Uint8List wavBytes, {
  required int startMs,
  required int endMs,
  int sampleRate = 16000,
}) {
  const headerSize = 44;
  if (wavBytes.length <= headerSize || endMs <= startMs) return null;
  final pcmBytes = wavBytes.length - headerSize;
  final totalSamples = pcmBytes ~/ 2;
  if (totalSamples <= 0) return null;

  final sSample = ((startMs * sampleRate) ~/ 1000).clamp(0, totalSamples);
  final eSample = ((endMs * sampleRate) ~/ 1000).clamp(sSample, totalSamples);
  final count = eSample - sSample;
  if (count < (sampleRate * 150) ~/ 1000) return null; // < 150 ms

  final dataLen = count * 2;
  final out = Uint8List(headerSize + dataLen);
  final bd = ByteData.sublistView(out);
  // RIFF header (PCM16 mono)
  out.setRange(0, 4, 'RIFF'.codeUnits);
  bd.setUint32(4, 36 + dataLen, Endian.little);
  out.setRange(8, 12, 'WAVE'.codeUnits);
  out.setRange(12, 16, 'fmt '.codeUnits);
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little);
  bd.setUint16(22, 1, Endian.little);
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, sampleRate * 2, Endian.little);
  bd.setUint16(32, 2, Endian.little);
  bd.setUint16(34, 16, Endian.little);
  out.setRange(36, 40, 'data'.codeUnits);
  bd.setUint32(40, dataLen, Endian.little);
  out.setRange(
    headerSize,
    headerSize + dataLen,
    wavBytes,
    headerSize + sSample * 2,
  );
  return out;
}

// ---- Educational Tajweed rule guide (read directly from on-device `model.reference.words()`) ----

/// One educational Tajweed summary pill for the active ayah.
/// Never judges or flags the learner — strictly displays canonical reference info.
class TajweedRuleGuideItem {
  const TajweedRuleGuideItem({
    required this.kind,
    required this.labelAr,
    required this.count,
    this.isEducationalOnly = false,
  });

  /// `'madd' | 'qalqalah' | 'ghunna' | 'tafkheem'`
  final String kind;
  final String labelAr;
  final int count;

  /// `true` for Ghunna and Tafkheem (shown strictly as study tips, never flagged).
  final bool isEducationalOnly;
}

/// Summarizes an ayah's on-device `model.reference.words()` Tajweed attributes
/// into concise study pills (zero extra download, zero automatic judging).
List<TajweedRuleGuideItem> buildAyahTajweedGuide(List<TajweedReferenceWord> refWords) {
  var muttasil = 0;
  var free = 0;
  var lazim = 0;
  var qalqalah = 0;
  var ghunna = 0;
  var tafkheem = 0;

  for (final w in refWords) {
    for (final m in w.madd) {
      if (!m.maddLetter) continue;
      switch (m.maddClass) {
        case TajweedMaddClass.muttasil:
          muttasil++;
        case TajweedMaddClass.free:
          free++;
        case TajweedMaddClass.lazim:
          lazim++;
        default:
          break;
      }
    }
    for (final f in w.flags) {
      if (f.qalqalahSite) qalqalah++;
      if (f.ghunna >= 2) ghunna++; // mushaddadah, ikhfa, idgham w/ ghunna
      if (f.tafkheem >= 1) tafkheem++;
    }
  }

  return [
    if (lazim > 0) TajweedRuleGuideItem(kind: 'madd', labelAr: 'مدّ لازم (٦)', count: lazim),
    if (muttasil > 0) TajweedRuleGuideItem(kind: 'madd', labelAr: 'مدّ متصل (٤–٥)', count: muttasil),
    if (free > 0) TajweedRuleGuideItem(kind: 'madd', labelAr: 'مدّ جائز/عارض (٢–٦)', count: free),
    if (qalqalah > 0) TajweedRuleGuideItem(kind: 'qalqalah', labelAr: 'قلقلة', count: qalqalah),
    if (ghunna > 0)
      TajweedRuleGuideItem(kind: 'ghunna', labelAr: 'غُنّة / إخفاء (للتدرّب)', count: ghunna, isEducationalOnly: true),
    if (tafkheem > 0)
      TajweedRuleGuideItem(kind: 'tafkheem', labelAr: 'تفخيم (للتدرّب)', count: tafkheem, isEducationalOnly: true),
  ];
}

// ---- End-of-session calibrated Tajweed category scorecard ----

class TajweedScorecard {
  const TajweedScorecard({
    required this.letters,
    required this.vowels,
    required this.madd,
    required this.qalqalah,
  });

  final int letters;
  final int vowels;
  final int madd;
  final int qalqalah;

  int get total => letters + vowels + madd + qalqalah;

  /// Top focus area label for calm post-session guidance (or `null` when clean).
  String? get topFocusLabelAr {
    if (total == 0) return null;
    final items = [
      (letters, 'الحروف'),
      (vowels, 'الحركات'),
      (madd, 'المدود'),
      (qalqalah, 'القلقلة'),
    ]..sort((a, b) => b.$1.compareTo(a.$1));
    return items.first.$1 > 0 ? items.first.$2 : null;
  }

  static TajweedScorecard fromResults(Iterable<AyahTakeResult> results) {
    var letters = 0;
    var vowels = 0;
    var madd = 0;
    var qalqalah = 0;
    for (final r in results) {
      if (!r.isActiveNote) continue;
      for (final f in r.flags) {
        switch (f.tajweedCategory) {
          case 'vowels':
            vowels++;
          case 'madd':
            madd++;
          case 'qalqalah':
            qalqalah++;
          default:
            letters++;
        }
      }
    }
    return TajweedScorecard(
      letters: letters,
      vowels: vowels,
      madd: madd,
      qalqalah: qalqalah,
    );
  }
}

// ---- Classical Tajweed book citations (`assets/explanations/tajweed_citations.json`) ----

class TajweedBookCitation {
  const TajweedBookCitation({
    required this.ruleId,
    required this.nameAr,
    required this.nameEn,
    this.status,
    this.work,
    this.workAr,
    this.edition,
    this.volume,
    this.page,
    this.bayt,
    this.excerpt,
    this.url,
  });

  final String ruleId;
  final String nameAr;
  final String nameEn;
  final String? status;
  final String? work;
  final String? workAr;
  final String? edition;
  final String? volume;
  final String? page;
  final String? bayt;
  final String? excerpt;
  final String? url;

  bool get hasVerifiedPage =>
      status == 'quoted' || status == 'bayt' || status == 'on_cited_page' || status == 'located';

  /// Exact status description required by `ref/engine.md`.
  String? get statusLabelAr => switch (status) {
        'quoted' => 'العبارة المنقولة موجودة في هذه الصفحة',
        'bayt' => 'البيت المذكور موجود في هذه الصفحة',
        'on_cited_page' => 'تضمّ هذه الصفحة ألفاظ القاعدة',
        'located' => 'وُجد في هذا الكتاب بألفاظ القاعدة',
        _ => null,
      };
}

class TajweedCitationCatalog {
  TajweedCitationCatalog._();

  static const Set<String> _allowedStatuses = {'quoted', 'bayt', 'on_cited_page', 'located'};
  static Map<String, TajweedBookCitation>? _cache;

  static Future<TajweedBookCitation?> lookup(String? ruleId) async {
    if (ruleId == null || ruleId.isEmpty) return null;
    if (_cache == null) {
      try {
        final raw = await rootBundle.loadString('assets/explanations/tajweed_citations.json');
        final root = (jsonDecode(raw) as Map).cast<String, Object?>();
        final rules = (root['rules'] as Map?)?.cast<String, Object?>() ?? const {};
        final map = <String, TajweedBookCitation>{};
        for (final e in rules.entries) {
          if (e.value is! Map) continue;
          final rm = (e.value as Map).cast<String, Object?>();
          final cm = (rm['citation'] as Map?)?.cast<String, Object?>();
          final st = cm?['status'] as String?;
          final ok = cm != null && st != null && _allowedStatuses.contains(st);
          map[e.key] = TajweedBookCitation(
            ruleId: e.key,
            nameAr: rm['name_ar'] as String? ?? '',
            nameEn: rm['name_en'] as String? ?? '',
            status: ok ? st : null,
            work: ok ? cm['work']?.toString() : null,
            workAr: ok ? cm['work_ar']?.toString() : null,
            edition: ok ? cm['edition']?.toString() : null,
            volume: ok ? cm['volume']?.toString() : null,
            page: ok ? cm['page']?.toString() : null,
            bayt: ok ? cm['bayt']?.toString() : null,
            excerpt: ok ? cm['excerpt']?.toString() : null,
            url: ok ? cm['url']?.toString() : null,
          );
        }
        _cache = map;
      } catch (_) {
        _cache = const {};
      }
    }
    return _cache?[ruleId];
  }
}
