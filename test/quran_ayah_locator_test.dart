import 'package:ayah_atlas/domain/models/quran_models.dart';
import 'package:ayah_atlas/domain/use_cases/fsrs_and_recall.dart' show kHafsEditionId;
import 'package:ayah_atlas/domain/use_cases/quran_ayah_locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

TajweedToken _t(int id, int ms) => TajweedToken(
      id: id,
      name: '',
      firstMs: ms,
      peakMs: ms,
      lastMs: ms + 40,
      confidence: 1.0,
    );

List<TajweedToken> _toks(List<int> ids) => [
      for (var i = 0; i < ids.length; i++) _t(ids[i], i * 40),
    ];

CanonicalVerse _v(int s, int a, String norm) => CanonicalVerse(
      verseUid: '$s:$a',
      editionId: kHafsEditionId,
      surahNumber: s,
      verseNumber: a,
      textUthmani: norm,
      searchNormalized: norm,
      sha256VerseHash: 'h_${s}_$a',
    );

void main() {
  group('QuranAyahLocator phonetic skeleton equivalence', () {
    test('Al-Fatihah 1:1 matches written & spoken tokens identically', () {
      final written = QuranAyahLocator.skeletonFromWrittenText('بسم الله الرحمن الرحيم');
      // ب س م ل ه ر ح م ن ر ح م (IDs: ب=3 س=13 م=25 ل=24 ه=27 ر=11 ح=7 ن=26)
      final spoken = QuranAyahLocator.skeletonFromTokens(_toks([
        3, 32, 13, 25, 32, 24, 24, 34, 27, 32, 11, 11, 31, 7, 25, 34, 26, 32, 11, 11, 31, 7, 35, 25,
      ]));
      expect(written, 'بسملهرحمنرحم');
      expect(spoken, written);
    });

    test('Al-Baqarah 2:4 matches written & spoken tokens identically', () {
      final written = QuranAyahLocator.skeletonFromWrittenText(
        'والذين يؤمنون بما أنزل إليك وما أنزل من قبلك',
      );
      // ل ذ ن م ن ن ب م ن ز ل ل ك م ن ز ل م ن ق ب ل ك
      final spoken = QuranAyahLocator.skeletonFromTokens(_toks([
        28, 31, 24, 24, 31, 10, 35, 26, 31, // والذين
        29, 33, 2, 25, 32, 26, 36, 26, 31, // يؤمنون
        3, 32, 25, 34, // بما
        2, 33, 30, 12, 32, 24, 31, // أنزل
        2, 32, 24, 31, 29, 23, 31, // إليك
        28, 31, 25, 34, // وما
        2, 33, 30, 12, 32, 24, 31, // أنزل
        25, 32, 30, // من
        22, 31, 3, 24, 32, 23, 31, // قبلك
      ]));
      expect(spoken, written);
    });

    test('Al-Ikhlas 112:1 matches written & spoken tokens identically', () {
      final written = QuranAyahLocator.skeletonFromWrittenText('قل هو الله أحد');
      final spoken = QuranAyahLocator.skeletonFromTokens(_toks([
        22, 33, 24, 27, 33, 28, 31, 24, 24, 34, 27, 33, 2, 31, 7, 31, 9,
      ]));
      expect(written, 'قلهلهحد');
      expect(spoken, written);
    });

    test('handles idgham (من ربهم) and iqlab (من بعد)', () {
      expect(QuranAyahLocator.skeletonFromWrittenText('من ربهم'), 'مربهم');
      expect(QuranAyahLocator.skeletonFromWrittenText('من بعد'), 'مبعد');
    });
  });

  group('QuranAyahLocator.locate', () {
    final corpus = [
      _v(1, 1, 'بسم الله الرحمن الرحيم'),
      _v(1, 2, 'الحمد لله رب العالمين'),
      _v(2, 1, 'الم'),
      _v(2, 2, 'ذلك الكتاب لا ريب فيه هدى للمتقين'),
      _v(2, 3, 'الذين يؤمنون بالغيب ويقيمون الصلاة ومما رزقناهم ينفقون'),
      _v(2, 4, 'والذين يؤمنون بما أنزل إليك وما أنزل من قبلك وبالآخرة هم يوقنون'),
      _v(2, 5, 'أولئك على هدى من ربهم وأولئك هم المفلحون'),
      _v(55, 13, 'فبأي آلاء ربكما تكذبان'),
      _v(55, 16, 'فبأي آلاء ربكما تكذبان'),
      _v(112, 1, 'قل هو الله أحد'),
    ];
    final locator = QuranAyahLocator.fromVerses(corpus);

    test('locks confidently onto Al-Baqarah 2:4 from spoken tokens', () {
      final res = locator.locate(_toks([
        28, 31, 24, 24, 31, 10, 35, 26, 31, // والذين
        29, 33, 2, 25, 32, 26, 36, 26, 31, // يؤمنون
        3, 32, 25, 34, // بما
        2, 33, 30, 12, 32, 24, 31, // أنزل
        2, 32, 24, 31, 29, 23, 31, // إليك
      ]));
      expect(res.isConfidentLock, isTrue);
      expect(res.exactMatch?.surah, 2);
      expect(res.exactMatch?.ayah, 4);
      expect(res.confidence, greaterThanOrEqualTo(0.85));
    });

    test('strips leading Ta\'awwudh + Basmalah and locks onto Al-Baqarah 2:4', () {
      final res = locator.locate(_toks([
        // أعوذ بالله من الشيطان الرجيم
        2, 19, 36, 10, 3, 24, 27, 25, 26, 14, 17, 26, 11, 6, 25,
        // بسم الله الرحمن الرحيم
        3, 13, 25, 24, 27, 11, 7, 25, 26, 11, 7, 25,
        // والذين يؤمنون بما أنزل إليك
        28, 24, 10, 26, 29, 25, 26, 26, 3, 25, 30, 12, 24, 24, 23,
      ]));
      expect(res.strippedOpening, isTrue);
      expect(res.isConfidentLock, isTrue);
      expect(res.exactMatch?.surah, 2);
      expect(res.exactMatch?.ayah, 4);
    });

    test('locks onto short ayah Al-Ikhlas 112:1', () {
      final res = locator.locate(_toks([
        22, 33, 24, 27, 33, 28, 31, 24, 24, 34, 27, 33, 2, 31, 7, 31, 9,
      ]));
      expect(res.isConfidentLock, isTrue);
      expect(res.exactMatch?.surah, 112);
      expect(res.exactMatch?.ayah, 1);
    });

    test('requests disambiguation on identical repeated verses (55:13 vs 55:16)', () {
      final res = locator.locate(_toks([
        21, 3, 2, 24, 2, 11, 3, 23, 25, 4, 23, 10, 3, 26,
      ]));
      expect(res.isConfidentLock, isFalse);
      expect(res.needsDisambiguation, isTrue);
      expect(res.candidates.length, greaterThanOrEqualTo(2));
      expect(res.candidates.map((c) => '${c.surah}:${c.ayah}'), containsAll(['55:13', '55:16']));
    });

    test('returns no match on non-Quranic gibberish', () {
      final res = locator.locate(_toks([
        15, 16, 17, 18, 20, 20, 15, 16, 17, 18, 12, 5, 8,
      ]));
      expect(res.exactMatch, isNull);
      expect(res.isConfidentLock, isFalse);
    });
  });
}
