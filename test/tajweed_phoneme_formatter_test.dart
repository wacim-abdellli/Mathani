import 'package:ayah_atlas/domain/use_cases/tajweed_phoneme_formatter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

TajweedToken _tok(int id, String name, [int ms = 0]) => TajweedToken(
      id: id,
      name: name,
      firstMs: ms,
      peakMs: ms,
      lastMs: ms + 40,
      confidence: 0.99,
    );

void main() {
  // Al-Fatihah 1..5 phonetic units using the exact 38-token vocabulary:
  // 1: بِسْمِ اللَّهِ الرَّحْمَٰنِ الرَّحِيمِ
  final f1 = [
    [3, 32, 13, 25, 32],
    [24, 24, 34, 27, 32],
    [11, 11, 31, 7, 25, 34, 26, 32],
    [11, 11, 31, 7, 35, 25, 32],
  ];
  // 2: الْحَمْدُ لِلَّهِ رَبِّ الْعَالَمِينَ
  final f2 = [
    [2, 31, 24, 7, 31, 25, 9, 33],
    [24, 32, 24, 24, 34, 27, 32],
    [11, 31, 3, 3, 32],
    [24, 19, 34, 24, 31, 25, 35, 26, 31],
  ];
  // 3: الرَّحْمَٰنِ الرَّحِيمِ
  final f3 = [
    [11, 11, 31, 7, 25, 34, 26, 32],
    [11, 11, 31, 7, 35, 25, 32],
  ];
  // 4: مَالِكِ يَوْمِ الدِّينِ
  final f4 = [
    [25, 34, 24, 32, 23, 32],
    [29, 31, 28, 25, 32],
    [9, 9, 35, 26, 32],
  ];

  TajweedPlaceAyah mkAyah(int num, List<List<int>> words) => TajweedPlaceAyah(
        verseNumber: num,
        displayWordCount: words.length,
        words: [
          for (var i = 0; i < words.length; i++)
            TajweedPlaceWord(index: i, forms: [words[i]]),
        ],
      );

  group('TajweedPhonemeFormatter', () {
    test('converts vowels and consonants to pure RTL Arabic with zero Latin chars', () {
      // b i s m i | l l aa h i
      final formatted = TajweedPhonemeFormatter.formatUnitIds([
        3, 32, 13, 25, 32, 1, 24, 24, 34, 27, 32,
      ]);
      // Zero ASCII letters, zero <foreign>, clean shadda for doubled consonants, proper sukun
      expect(RegExp(r'[A-Za-z<>]').hasMatch(formatted), isFalse);
      expect(formatted, 'بِسْمِ اللّ\u064Eهِ');
    });

    test('renders ikhfa nasal token 30 as Arabic nun with sukun and drops <foreign>', () {
      final out = TajweedPhonemeFormatter.formatUnitIds([25, 32, 30, 1, 37, 1, 22, 33, 24]);
      expect(RegExp(r'[A-Za-z<>ں]').hasMatch(out), isFalse);
      expect(out, contains('مِنْ'));
      expect(out, contains('قُل'));
    });

    test('snaps settled/tail split to a word boundary so tail never starts with dangling harakah', () {
      final tokens = [
        _tok(3, 'ب'),
        _tok(32, 'i'),
        _tok(13, 'س'),
        _tok(25, 'م'),
        _tok(32, 'i'),
        _tok(1, '|'),
        _tok(24, 'ل'),
        _tok(24, 'ل'),
        _tok(34, 'aa'),
        _tok(27, 'ه'),
        _tok(32, 'i'),
      ];
      // Split right between 'ل' (idx 6) and 'ل' (idx 7) or before 'aa' (idx 8)
      final res = TajweedPhonemeFormatter.formatTokens(tokens, settledCount: 8);
      expect(res.settled, 'بِسْمِ');
      expect(res.tail, 'اللّ\u064Eهِ');
      expect(RegExp(r'^[\u064B-\u065F]').hasMatch(res.tail), isFalse);
      expect(RegExp(r'[A-Za-z]').hasMatch(res.full), isFalse);
    });

    test('splitDisplayWords attaches standalone Quranic waqf marks and strips ayah numbers & hizb mark', () {
      final words = TajweedPhonemeFormatter.splitDisplayWords('بِسْمِ ٱللَّهِ ۖ ٱلرَّحْمَٰنِ\u00A0١');
      expect(words, ['بِسْمِ', 'ٱللَّهِ ۖ', 'ٱلرَّحْمَٰنِ']);

      // Al-Baqarah 2:1 screenshot regression: NBSP + ١ must NEVER become a word chip!
      final alm = TajweedPhonemeFormatter.splitDisplayWords('الٓمٓ\u00A0١');
      expect(alm, ['الٓمٓ']);

      // Standalone Hizb marker ۞ and trailing ayah number stripped cleanly
      final hizb = TajweedPhonemeFormatter.splitDisplayWords('۞ إِنَّ ٱللَّهَ\u00A0٢٦');
      expect(hizb, ['إِنَّ', 'ٱللَّهَ']);
    });

    test('renders word-initial hamza + vowel as natural Arabic أَ / إِ / أُ', () {
      final out = TajweedPhonemeFormatter.formatUnitIds([2, 31, 24, 32, 21]);
      expect(out, 'أَلِف');
      expect(RegExp(r'[A-Za-z<>]').hasMatch(out), isFalse);
    });

    test('renders medial hamza seat and sukun naturally (يُؤْمِنُون)', () {
      final yuminun = TajweedPhonemeFormatter.formatUnitIds([29, 33, 2, 25, 32, 26, 36, 26]);
      expect(yuminun, 'يُؤْمِنُون');
      expect(RegExp(r'[A-Za-z<>]').hasMatch(yuminun), isFalse);
    });

    test('mapPhoneticWordToDisplay handles exact and mismatched counts safely', () {
      expect(TajweedPhonemeFormatter.mapPhoneticWordToDisplay(2, 4, 4), 2);
      expect(TajweedPhonemeFormatter.mapPhoneticWordToDisplay(0, 5, 4), 0);
      expect(TajweedPhonemeFormatter.mapPhoneticWordToDisplay(4, 5, 4), 3);
      expect(TajweedPhonemeFormatter.mapPhoneticWordToDisplay(10, 5, 4), 3);
    });
  });

  group('TajweedPlaceFollower', () {
    final fatihah = TajweedPlaceFollower(
      surahNumber: 1,
      ayahs: [
        mkAyah(1, f1),
        mkAyah(2, f2),
        mkAyah(3, f3),
        mkAyah(4, f4),
      ],
      basmalahWords: f1,
    );

    test('tracks Ayah 1 word-by-word cleanly and does NOT strip Basmalah in Al-Fatihah', () {
      final step1 = fatihah.track(activeAyahIdx: 0, heardWords: [f1[0]]);
      expect(step1.status, PlaceStatus.inAyah);
      expect(step1.leadingWordsToSkip, 0);
      expect(step1.followedWordCount, 1);
      expect(step1.reachedEnd, isFalse);

      final stepAll = fatihah.track(activeAyahIdx: 0, heardWords: f1);
      expect(stepAll.status, PlaceStatus.inAyah);
      expect(stepAll.followedWordCount, 4);
      expect(stepAll.reachedEnd, isTrue);
    });

    test('Screenshot 2 regression: detects reciting Ayah 2 while cursor is on Ayah 1', () {
      final res = fatihah.track(activeAyahIdx: 0, heardWords: f2);
      expect(res.status, PlaceStatus.jumpedAhead);
      expect(res.nextAyahIdx, 1);
    });

    test('Screenshot 1 regression: detects multi-ayah continuous wasl (2 -> 3 -> 4)', () {
      final res = fatihah.track(
        activeAyahIdx: 1,
        heardWords: [...f2, ...f3, ...f4],
      );
      expect(res.status, PlaceStatus.readyForNextAyah);
      expect(res.nextAyahIdx, 2);
      expect(res.splitTokenIdx, isNotNull);
      expect(res.waslBoundary, isTrue);
      expect(res.reachedEnd, isTrue);
    });

    test('Al-Baqarah screenshot regression: flat token stream with ZERO | bars gets clean spaces & splits 2:1 -> 2:2', () {
      // 2:1 الٓمٓ (alif lam mim)
      final b1 = [
        [2, 31, 24, 32, 21, 24, 34, 25, 35, 25],
      ];
      // 2:2 ذَٰلِكَ الْكِتَابُ لَا رَيْبَ فِيهِ
      final b2 = [
        [10, 34, 24, 32, 23, 31],
        [24, 23, 32, 4, 34, 3, 33],
        [24, 34],
        [11, 31, 29, 3, 31],
        [21, 35, 27, 32],
      ];
      final baqarah = TajweedPlaceFollower(
        surahNumber: 2,
        ayahs: [
          mkAyah(1, b1),
          mkAyah(2, b2),
        ],
        basmalahWords: f1,
      );

      // Build completely bar-free token list (exactly how TajweedFormer V4 streams live!)
      final flatIds = [
        ...b1.expand((w) => w),
        ...b2.expand((w) => w),
      ];
      final flatTokens = [
        for (var i = 0; i < flatIds.length; i++) _tok(flatIds[i], '', i * 40),
      ];

      final res = baqarah.trackTokens(activeAyahIdx: 0, tokens: flatTokens);
      expect(res.status, PlaceStatus.readyForNextAyah);
      expect(res.nextAyahIdx, 1);
      expect(res.splitTokenIdx, b1.first.length);
      expect(res.wordBreakTokenIndices, isNotEmpty);

      final formatted = TajweedPhonemeFormatter.formatTokens(
        flatTokens,
        wordBreakTokenIndices: res.wordBreakTokenIndices,
      ).full;
      // Spaces restored between every word AND word-initial hamza rendered as أَ!
      expect(formatted.startsWith('أَلِف'), isTrue);
      expect(formatted.split(' ').length, 6);
      expect(RegExp(r'[A-Za-z<>]').hasMatch(formatted), isFalse);
    });

    test('strips Ta\'awwudh + Basmalah before Ayah 1 of non-Fatihah Surah', () {
      final qulHuwa = [
        [22, 33, 24], // قُلْ
        [27, 33, 28, 31], // هُوَ
        [24, 24, 34, 27, 33], // اللَّهُ
        [2, 31, 7, 31, 9], // أَحَدْ
      ];
      final ikhlas = TajweedPlaceFollower(
        surahNumber: 112,
        ayahs: [mkAyah(1, qulHuwa)],
        basmalahWords: f1,
      );

      final openingOnly = ikhlas.track(
        activeAyahIdx: 0,
        heardWords: [...TajweedPlaceFollower.defaultTaawudhWords, ...f1],
      );
      expect(openingOnly.status, PlaceStatus.opening);
      expect(openingOnly.leadingWordsToSkip, 9);

      final withAyah = ikhlas.track(
        activeAyahIdx: 0,
        heardWords: [...TajweedPlaceFollower.defaultTaawudhWords, ...f1, ...qulHuwa],
      );
      expect(withAyah.status, PlaceStatus.inAyah);
      expect(withAyah.leadingWordsToSkip, 9);
      expect(withAyah.openingEndTokenIdx, isNotNull);
      expect(withAyah.followedWordCount, 4);
      expect(withAyah.reachedEnd, isTrue);
    });

    test('rejects <foreign>-dominant noise without locking or penalizing', () {
      final res = fatihah.track(
        activeAyahIdx: 0,
        heardWords: const [],
        foreignTokenCount: 5,
        totalTokenCount: 6,
      );
      expect(res.status, PlaceStatus.noise);
    });

    test('does not skip past first occurrence of repeated identical words', () {
      final allah = [24, 24, 34, 27, 33];
      final repAyah = mkAyah(1, [
        [22, 33, 24], // word 0
        allah, // word 1
        [11, 31, 3, 3, 32], // word 2
        allah, // word 3 (same as word 1!)
      ]);
      final f = TajweedPlaceFollower(surahNumber: 112, ayahs: [repAyah]);
      final res = f.track(activeAyahIdx: 0, heardWords: [
        [22, 33, 24],
        allah,
      ]);
      expect(res.status, PlaceStatus.inAyah);
      expect(res.followedWordCount, 2);
      expect(res.reachedEnd, isFalse);
    });

    test('detectRetrySpanStart locates closest restart word before a mistake in long ayah', () {
      // Simulate Al-Baqarah 2:4 tail retry starting at word 2 (مَا أُنزِلَ مِن قَبْلِكَ)
      final w0 = [28, 31, 24, 31, 10, 35, 26, 31];
      final w1 = [29, 33, 2, 25, 32, 26, 36, 26, 31];
      final w2 = [25, 34, 2, 33, 30, 12, 32, 24, 31];
      final w3 = [25, 32, 30, 22, 31, 3, 24, 32, 23, 31];
      final ayah4 = mkAyah(4, [w0, w1, w2, w3]);
      final f = TajweedPlaceFollower(surahNumber: 2, ayahs: [ayah4]);

      final retryIds = [...w2, ...w3];
      final retryTokens = [
        for (var i = 0; i < retryIds.length; i++) _tok(retryIds[i], '', i * 40),
      ];
      final match = f.detectRetrySpanStart(
        activeAyahIdx: 0,
        tokens: retryTokens,
        maxStartWordIdx: 2,
      );
      expect(match, isNotNull);
      expect(match!.startWordIdx, 2);
      expect(match.reachedEnd, isTrue);
      expect(match.similarity, greaterThan(0.85));
    });

    test('v2: tracks settledFollowedWordCount conservatively without tail spoilers', () {
      final f = TajweedPlaceFollower(
        surahNumber: 1,
        ayahs: [mkAyah(1, f1)],
        basmalahWords: f1,
      );
      final flatIds = f1.expand((w) => w).toList();
      final tokens = [for (var i = 0; i < flatIds.length; i++) _tok(flatIds[i], '', i * 40)];
      // Only first word's tokens are settled!
      final res = f.trackTokens(
        activeAyahIdx: 0,
        tokens: tokens,
        settledCount: f1.first.length,
        allowTaawudh: false,
      );
      expect(res.status, PlaceStatus.inAyah);
      expect(res.followedWordCount, 4);
      expect(res.settledFollowedWordCount, 1);
    });

    test('v2: keeps word breaks even on very long ayahs (>60k DP cells)', () {
      // Synthesize a 60-word ayah (each 6 units = 360 units -> 360*360 = 129,600 cells)
      final longWords = [
        for (var w = 0; w < 60; w++) [3 + (w % 10), 31, 13 + (w % 8), 32, 24, 33],
      ];
      final f = TajweedPlaceFollower(
        surahNumber: 2,
        ayahs: [mkAyah(282, longWords)],
      );
      final flatIds = longWords.expand((w) => w).toList();
      final tokens = [for (var i = 0; i < flatIds.length; i++) _tok(flatIds[i], '', i * 40)];
      final res = f.trackTokens(activeAyahIdx: 0, tokens: tokens, allowTaawudh: false);
      expect(res.status, PlaceStatus.inAyah);
      expect(res.reachedEnd, isTrue);
      expect(res.wordBreakTokenIndices.length, 59);
    });

    test('v2: detects clean restart from word 0 after a false start', () {
      final w0 = [10, 34, 24, 32, 23, 31];
      final w1 = [24, 23, 32, 4, 34, 3, 33];
      final w2 = [24, 34];
      final w3 = [11, 31, 29, 3, 31];
      final ayah = mkAyah(2, [w0, w1, w2, w3]);
      final f = TajweedPlaceFollower(surahNumber: 2, ayahs: [ayah]);
      // False start `[10, 34, 9, 9, 9, 9]` followed by clean ayah `[w0, w1, w2, w3]`
      final heard = [10, 34, 9, 9, 9, 9, ...w0, ...w1, ...w2, ...w3];
      final tokens = [for (var i = 0; i < heard.length; i++) _tok(heard[i], '', i * 40)];
      final res = f.trackTokens(activeAyahIdx: 0, tokens: tokens, allowTaawudh: false);
      expect(res.restartTokenIdx, 6);
    });

    test('v3: strict word-by-word settled reveal hides next word and rejects wrong speech', () {
      final f = TajweedPlaceFollower(
        surahNumber: 1,
        ayahs: [mkAyah(1, f1)],
        basmalahWords: f1,
      );
      // Say word 0 cleanly + ONLY 1 stray phoneme of word 1 -> settled count stays 1 (word 2 hidden!)
      final idsPartial = [...f1[0], f1[1].first];
      final res1 = f.trackTokens(
        activeAyahIdx: 0,
        tokens: [for (var i = 0; i < idsPartial.length; i++) _tok(idsPartial[i], '', i * 40)],
        settledCount: idsPartial.length,
        allowTaawudh: false,
      );
      expect(res1.settledFollowedWordCount, 1);

      // Say word 0 + word 1 cleanly -> settled count is 2!
      final ids2 = [...f1[0], ...f1[1]];
      final res2 = f.trackTokens(
        activeAyahIdx: 0,
        tokens: [for (var i = 0; i < ids2.length; i++) _tok(ids2[i], '', i * 40)],
        settledCount: ids2.length,
        allowTaawudh: false,
      );
      expect(res2.settledFollowedWordCount, 2);

      // Unrelated wrong speech -> settled count MUST stay 0 (zero false reveal!)
      final wrong = [20, 31, 14, 33, 9, 32, 16, 31, 15, 33];
      final resWrong = f.trackTokens(
        activeAyahIdx: 0,
        tokens: [for (var i = 0; i < wrong.length; i++) _tok(wrong[i], '', i * 40)],
        settledCount: wrong.length,
        allowTaawudh: false,
      );
      expect(resWrong.settledFollowedWordCount, 0);
    });

    test('v3: mid-ayah startWordIdx tracks remaining words and detects spontaneous word-0 restart', () {
      final w0 = [28, 31, 24, 31, 10, 35, 26, 31];
      final w1 = [29, 33, 2, 25, 32, 26, 36, 26, 31];
      final w2 = [25, 34, 2, 33, 30, 12, 32, 24, 31];
      final w3 = [25, 32, 30, 22, 31, 3, 24, 32, 23, 31];
      final f = TajweedPlaceFollower(surahNumber: 2, ayahs: [mkAyah(4, [w0, w1, w2, w3])]);

      // Continuing from word 2 (`w2 + w3`):
      final cont = [...w2, ...w3];
      final resCont = f.trackTokens(
        activeAyahIdx: 0,
        tokens: [for (var i = 0; i < cont.length; i++) _tok(cont[i], '', i * 40)],
        settledCount: cont.length,
        allowTaawudh: false,
        startWordIdx: 2,
      );
      expect(resCont.effectiveStartWordIdx, 2);
      expect(resCont.followedWordCount, 4);
      expect(resCont.settledFollowedWordCount, 4);
      expect(resCont.reachedEnd, isTrue);

      // Spontaneously restarting from word 0 while resumed at word 2:
      final full = [...w0, ...w1, ...w2];
      final resFull = f.trackTokens(
        activeAyahIdx: 0,
        tokens: [for (var i = 0; i < full.length; i++) _tok(full[i], '', i * 40)],
        settledCount: full.length,
        allowTaawudh: false,
        startWordIdx: 2,
      );
      expect(resFull.effectiveStartWordIdx, 0);
      expect(resFull.settledFollowedWordCount, 3);
    });
  });
}
