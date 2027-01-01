import 'dart:typed_data';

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

CanonicalVerse _v(int s, int a, String uthmani) => CanonicalVerse(
      verseUid: '$s:$a',
      editionId: kHafsEditionId,
      surahNumber: s,
      verseNumber: a,
      textUthmani: uthmani,
      searchNormalized: uthmani,
      sha256VerseHash: 'h_${s}_$a',
    );

Uint8List _concat(List<Uint8List> parts) {
  final out = <int>[];
  for (final p in parts) {
    out.addAll(p);
  }
  return Uint8List.fromList(out);
}

Uint8List _sk(String text) => QuranAyahLocator.skeletonIdsFromWrittenText(text);

void main() {
  group('QuranAyahLocator phonetic skeleton equivalence', () {
    test('Al-Fatihah 1:1 matches written & spoken tokens identically', () {
      final written = QuranAyahLocator.skeletonFromWrittenText('بسم الله الرحمن الرحيم');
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

    test('handles idgham (من ربهم), iqlab (من بعد) and Muqattaat (الم / يس)', () {
      expect(QuranAyahLocator.skeletonFromWrittenText('من ربهم'), 'مربهم');
      expect(QuranAyahLocator.skeletonFromWrittenText('من بعد'), 'مبعد');
      expect(QuranAyahLocator.skeletonFromWrittenText('الٓمٓ\u00A0١'), 'لفلم');
      expect(QuranAyahLocator.skeletonFromWrittenText('يسٓ\u00A0١'), 'سن');
    });
  });

  group('QuranAyahLocator.locate (multi-ayah, noisy, mid-ayah & pause flows)', () {
    final corpus = [
      _v(1, 1, 'بِسۡمِ ٱللَّهِ ٱلرَّحۡمَٰنِ ٱلرَّحِيمِ'),
      _v(1, 2, 'ٱلۡحَمۡدُ لِلَّهِ رَبِّ ٱلۡعَٰلَمِينَ'),
      _v(1, 3, 'ٱلرَّحۡمَٰنِ ٱلرَّحِيمِ'),
      _v(1, 4, 'مَٰلِكِ يَوۡمِ ٱلدِّينِ'),
      _v(2, 1, 'الٓمٓ\u00A0١'),
      _v(2, 2, 'ذَٰلِكَ ٱلۡكِتَٰبُ لَا رَيۡبَۛ فِيهِۛ هُدٗى لِّلۡمُتَّقِينَ'),
      _v(2, 3, 'ٱلَّذِينَ يُؤۡمِنُونَ بِٱلۡغَيۡبِ وَيُقِيمُونَ ٱلصَّلَوٰةَ وَمِمَّا رَزَقۡنَٰهُمۡ يُنفِقُونَ'),
      _v(2, 4, 'وَٱلَّذِينَ يُؤۡمِنُونَ بِمَآ أُنزِلَ إِلَيۡكَ وَمَآ أُنزِلَ مِن قَبۡلِكَ وَبِٱلۡأٓخِرَةِ هُمۡ يُوقِنُونَ'),
      _v(2, 5, 'أُوْلَٰٓئِكَ عَلَىٰ هُدٗى مِّن رَّبِّهِمۡۖ وَأُوْلَٰٓئِكَ هُمُ ٱلۡمُفۡلِحُونَ'),
      _v(2, 6, 'إِنَّ ٱلَّذِينَ كَفَرُواْ سَوَآءٌ عَلَيۡهِمۡ ءَأَنذَرۡتَهُمۡ أَمۡ لَمۡ تُنذِرۡهُمۡ لَا يُؤۡمِنُونَ'),
      _v(2, 255, 'ٱللَّهُ لَآ إِلَٰهَ إِلَّا هُوَ ٱلۡحَيُّ ٱلۡقَيُّومُۚ لَا تَأۡخُذُهُۥ سِنَةٞ وَلَا نَوۡمٞۚ لَّهُۥ مَا فِي ٱلسَّمَٰوَٰتِ وَمَا فِي ٱلۡأَرۡضِ'),
      _v(31, 5, 'أُوْلَٰٓئِكَ عَلَىٰ هُدٗى مِّن رَّبِّهِمۡۖ وَأُوْلَٰٓئِكَ هُمُ ٱلۡمُفۡلِحُونَ'),
      _v(31, 6, 'وَمِنَ ٱلنَّاسِ مَن يَشۡتَرِي لَهۡوَ ٱلۡحَدِيثِ لِيُضِلَّ عَن سَبِيلِ ٱللَّهِ'),
      _v(37, 182, 'وَٱلۡحَمۡدُ لِلَّهِ رَبِّ ٱلۡعَٰلَمِينَ'),
      _v(55, 13, 'فَبِأَيِّ ءَالَآءِ رَبِّكُمَا تُكَذِّبَانِ'),
      _v(55, 16, 'فَبِأَيِّ ءَالَآءِ رَبِّكُمَا تُكَذِّبَانِ'),
      _v(67, 1, 'تَبَٰرَكَ ٱلَّذِي بِيَدِهِ ٱلۡمُلۡكُ وَهُوَ عَلَىٰ كُلِّ شَيۡءٖ قَدِيرٌ'),
      _v(78, 1, 'عَمَّ يَتَسَآءَلُونَ'),
      _v(78, 2, 'عَنِ ٱلنَّبَإِ ٱلۡعَظِيمِ'),
      _v(112, 1, 'قُلۡ هُوَ ٱللَّهُ أَحَدٌ'),
      _v(112, 2, 'ٱللَّهُ ٱلصَّمَدُ'),
    ];
    final locator = QuranAyahLocator.fromVerses(corpus);

    final taawudh = _sk('أعوذ بالله من الشيطان الرجيم');
    final basmalah = _sk('بسم الله الرحمن الرحيم');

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

    test('Basmalah guard: does NOT lock 1:1 prematurely during live streaming', () {
      final liveRes = locator.locateFromSkeletonIds(basmalah, isPausedOrFinal: false);
      expect(liveRes.isConfidentLock, isFalse);

      final pausedRes = locator.locateFromSkeletonIds(basmalah, isPausedOrFinal: true);
      expect(pausedRes.isConfidentLock, isTrue);
      expect(pausedRes.exactMatch?.surah, 1);
      expect(pausedRes.exactMatch?.ayah, 1);
    });

    test('1:1 + 1:2 (Basmalah + Al-Hamd) locks 1:1 immediately', () {
      final combined = _concat([basmalah, _sk('الحمد لله رب العالمين')]);
      final res = locator.locateFromSkeletonIds(combined);
      expect(res.isConfidentLock, isTrue);
      expect(res.exactMatch?.surah, 1);
      expect(res.exactMatch?.ayah, 1);
    });

    test('Basmalah + 2:4 strips Basmalah and locks onto Al-Baqarah 2:4', () {
      final combined = _concat([basmalah, _sk('والذين يؤمنون بما أنزل إليك')]);
      final res = locator.locateFromSkeletonIds(combined);
      expect(res.isConfidentLock, isTrue);
      expect(res.strippedOpening, isTrue);
      expect(res.exactMatch?.surah, 2);
      expect(res.exactMatch?.ayah, 4);
    });

    test('strips noisy Ta\'awwudh (2 CTC errors) + Basmalah and locks onto 2:4', () {
      final noisyTaawudh = Uint8List.fromList([
        ...taawudh.sublist(0, 4),
        0, // CTC substitution
        ...taawudh.sublist(5, 10),
        ...taawudh.sublist(11), // CTC deletion
      ]);
      final combined = _concat([noisyTaawudh, basmalah, _sk('والذين يؤمنون بما أنزل إليك')]);
      final res = locator.locateFromSkeletonIds(combined);
      expect(res.isConfidentLock, isTrue);
      expect(res.strippedOpening, isTrue);
      expect(res.exactMatch?.surah, 2);
      expect(res.exactMatch?.ayah, 4);
    });

    test('continuous multi-ayah recitations lock cleanly (1:2+1:3, 112:1+112:2, 78:1+78:2, 2:5+2:6)', () {
      final r1 = locator.locateFromSkeletonIds(
        _concat([_sk('الحمد لله رب العالمين'), _sk('الرحمن الرحيم')]),
      );
      expect(r1.isConfidentLock, isTrue);
      expect(r1.exactMatch?.surah, 1);
      expect(r1.exactMatch?.ayah, 2);

      final r2 = locator.locateFromSkeletonIds(
        _concat([_sk('قل هو الله أحد'), _sk('الله الصمد')]),
      );
      expect(r2.isConfidentLock, isTrue);
      expect(r2.exactMatch?.surah, 112);
      expect(r2.exactMatch?.ayah, 1);

      final r3 = locator.locateFromSkeletonIds(
        _concat([_sk('عم يتساءلون'), _sk('عن النبأ العظيم')]),
      );
      expect(r3.isConfidentLock, isTrue);
      expect(r3.exactMatch?.surah, 78);
      expect(r3.exactMatch?.ayah, 1);

      // Resolves identical 2:5 vs 31:5 using rolling continuation into 2:6!
      final r4 = locator.locateFromSkeletonIds(
        _concat([
          _sk('أولئك على هدى من ربهم وأولئك هم المفلحون'),
          _sk('إن الذين كفروا سواء عليهم'),
        ]),
      );
      expect(r4.isConfidentLock, isTrue);
      expect(r4.exactMatch?.surah, 2);
      expect(r4.exactMatch?.ayah, 5);
    });

    test('handles Muqattaat opening (2:1 + 2:2)', () {
      final res = locator.locateFromSkeletonIds(
        _concat([_sk('الم'), _sk('ذلك الكتاب لا ريب فيه')]),
      );
      expect(res.isConfidentLock, isTrue);
      expect(res.exactMatch?.surah, 2);
      expect(res.exactMatch?.ayah, 1);
    });

    test('locks onto mid-ayah starts (2:2 and 2:255)', () {
      final r2 = locator.locateFromSkeletonIds(_sk('لا ريب فيه هدى للمتقين'));
      expect(r2.isConfidentLock, isTrue);
      expect(r2.exactMatch?.surah, 2);
      expect(r2.exactMatch?.ayah, 2);

      final r255 = locator.locateFromSkeletonIds(
        _sk('لا تأخذه سنة ولا نوم له ما في السماوات'),
      );
      expect(r255.isConfidentLock, isTrue);
      expect(r255.exactMatch?.surah, 2);
      expect(r255.exactMatch?.ayah, 255);
    });

    test('locks onto short ayahs on pause (78:1 and 1:4)', () {
      final rNaba = locator.locateFromSkeletonIds(
        _sk('عم يتساءلون'),
        isPausedOrFinal: true,
      );
      expect(rNaba.isConfidentLock, isTrue);
      expect(rNaba.exactMatch?.surah, 78);
      expect(rNaba.exactMatch?.ayah, 1);

      final rMalik = locator.locateFromSkeletonIds(
        _sk('مالك يوم الدين'),
        isPausedOrFinal: true,
      );
      expect(rMalik.isConfidentLock, isTrue);
      expect(rMalik.exactMatch?.surah, 1);
      expect(rMalik.exactMatch?.ayah, 4);
    });

    test('sliding tail window recovers after 40 consonants of leading noise before 67:1', () {
      final noise = Uint8List.fromList([
        for (var i = 0; i < 8; i++) ...[5, 8, 12, 17, 19],
      ]);
      final combined = _concat([noise, _sk('تبارك الذي بيده الملك وهو على كل شيء قدير')]);
      final res = locator.locateFromSkeletonIds(combined);
      expect(res.isConfidentLock, isTrue);
      expect(res.exactMatch?.surah, 67);
      expect(res.exactMatch?.ayah, 1);
    });

    test('requests disambiguation on identical repeated verses (55:13 vs 55:16)', () {
      final res = locator.locate(_toks([
        21, 3, 2, 24, 2, 11, 3, 23, 25, 4, 23, 10, 3, 26,
      ]));
      expect(res.isConfidentLock, isFalse);
      expect(res.needsDisambiguation, isTrue);
      expect(res.shouldShowCandidates, isTrue);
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
