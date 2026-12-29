import 'package:ayah_atlas/domain/use_cases/quran_word_aligner.dart';
import 'package:ayah_atlas/domain/use_cases/tajweed_phoneme_formatter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('QuranWordAligner Uthmani <-> phonetic accuracy', () {
    test('aligns single-word Muqattaat openings (الٓمٓ, يسٓ) onto display word 0', () {
      // 2:1 الٓمٓ (3 phonetic letter names -> 1 Uthmani word)
      final alifLamMim = [
        [2, 31, 24, 32, 21], // أَلِفْ
        [24, 34, 25], // لَامْ
        [25, 35, 25], // مِيمْ
      ];
      final res = QuranWordAligner.align(
        displayWords: ['الٓمٓ'],
        phoneticWords: alifLamMim,
      );
      expect(res, [0, 0, 0]);
    });

    test('aligns joined Uthmani vocative يَٰٓأَيُّهَا الَّذِينَ آمَنُوا without shifting highlights', () {
      final display = ['يَٰٓأَيُّهَا', 'ٱلَّذِينَ', 'ءَامَنُوا۟'];
      final phonetic = [
        [29, 34], // يَا
        [2, 31, 29, 29, 33, 27, 34], // أَيُّهَا
        [24, 24, 31, 9, 35, 26, 31], // الَّذِينَ
        [2, 34, 25, 31, 26, 36], // آمَنُوا
      ];
      final map = QuranWordAligner.align(
        displayWords: display,
        phoneticWords: phonetic,
      );
      expect(map.length, 4);
      expect(map[0], 0); // يَا -> يَٰٓأَيُّهَا
      expect(map[1], 0); // أَيُّهَا -> يَٰٓأَيُّهَا
      expect(map[2], 1); // الَّذِينَ -> ٱلَّذِينَ
      expect(map[3], 2); // آمَنُوا -> ءَامَنُوا۟
    });

    test('fast-paths exact 1:1 ayahs (وَبِالْآخِرَةِ هُمْ يُوقِنُونَ & Al-Humazah 104:1)', () {
      final map = QuranWordAligner.align(
        displayWords: ['وَبِٱلْـَٔاخِرَةِ', 'هُمْ', 'يُوقِنُونَ'],
        phoneticWords: [
          [28, 31, 3, 32, 24, 2, 34, 8, 32, 11, 31, 4, 32],
          [27, 33, 25],
          [29, 36, 22, 32, 26, 36, 26],
        ],
      );
      expect(map, [0, 1, 2]);
    });

    test('skeletonFromUthmani handles sun-letter lam assimilation and silent waw/alif', () {
      final rahman = QuranWordAligner.skeletonFromUthmani('ٱلرَّحْمَٰنِ');
      final rahmanPh = QuranWordAligner.skeletonFromPhoneticUnits([11, 11, 31, 7, 25, 34, 26, 32]);
      expect(rahman, rahmanPh);

      final ulaika = QuranWordAligner.skeletonFromUthmani('أُو۟لَٰٓئِكَ');
      expect(ulaika, isNotEmpty);
      expect(ulaika.contains('و'), isFalse);
    });

    test('mapPhoneticWord uses alignment map when present and safely falls back otherwise', () {
      expect(
        QuranWordAligner.mapPhoneticWord(
          2,
          alignment: [0, 0, 1, 2],
          phoneticCount: 4,
          displayCount: 3,
        ),
        1,
      );
      expect(
        QuranWordAligner.mapPhoneticWord(
          2,
          alignment: null,
          phoneticCount: 3,
          displayCount: 3,
        ),
        2,
      );
    });

    test('TajweedPhonemeFormatter orders shadda (\\u0651) before vowel marks', () {
      final out = TajweedPhonemeFormatter.formatUnitIds([24, 24, 34, 27, 32]);
      expect(out, 'الل\u0651\u064Eه\u0650');
      expect(RegExp(r'[\u064E\u0650\u064F]\u0651').hasMatch(out), isFalse);
    });
  });
}
