import 'package:ayah_atlas/domain/models/quran_models.dart';
import 'package:ayah_atlas/domain/use_cases/thematic_atlas_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

IndexedAtlasVerse _indexed(int s, int v, String normalized) => ThematicAtlasCatalog.indexVerse(
      CanonicalVerse(
        verseUid: '$s:$v',
        editionId: 'test',
        surahNumber: s,
        verseNumber: v,
        textUthmani: normalized,
        searchNormalized: normalized,
        sha256VerseHash: 'test',
      ),
    );

void main() {
  group('ThematicAtlasCatalog normalization', () {
    test('normalizes Qalun/Warsh Yeh Barree (ے) and RLM control marks', () {
      const qalunNabi = 'يا ايها\u200f النبے اتق الله';
      const qalunBaniAdam = 'يابنے ادم لا يفتننكم الشيطان';
      const qalunUlilAlbab = 'ان فے خلق السماوات والارض لايات لاولے الالباب';

      final n1 = ThematicAtlasCatalog.indexVerse(
        CanonicalVerse(
          verseUid: '33:1',
          editionId: 'qalun',
          surahNumber: 33,
          verseNumber: 1,
          textUthmani: qalunNabi,
          searchNormalized: qalunNabi,
          sha256VerseHash: 'x',
        ),
      );
      final n2 = _indexed(7, 26, qalunBaniAdam);
      final n3 = _indexed(3, 190, qalunUlilAlbab);

      final tNabi = ThematicAtlasCatalog.topics.firstWhere((t) => t.id == 'nida_prophet');
      final tBaniAdam = ThematicAtlasCatalog.topics.firstWhere((t) => t.id == 'nida_bani_adam');
      final tUlilAlbab = ThematicAtlasCatalog.topics.firstWhere((t) => t.id == 'nida_ulil_albab');
      final tCreation = ThematicAtlasCatalog.topics.firstWhere((t) => t.id == 'theme_creation');

      expect(ThematicAtlasCatalog.matchesTopic(n1, tNabi), isTrue);
      expect(ThematicAtlasCatalog.matchesTopic(n2, tBaniAdam), isTrue);
      expect(ThematicAtlasCatalog.matchesTopic(n3, tUlilAlbab), isTrue);
      expect(ThematicAtlasCatalog.matchesTopic(n3, tCreation), isTrue);
    });

    test('matches Inthar/Waid (ويل يوميذ / عذاب اليم) and glued prophet vocatives', () {
      final wayl = _indexed(77, 15, 'ويل يوميذ للمكذبين');
      final adhab = _indexed(2, 104, 'يا ايها الذين امنوا ... وللكافرين عذاب اليم');
      final isa = _indexed(3, 55, 'اذ قال الله ياعيسيا اني متوفيك');

      final tWarning = ThematicAtlasCatalog.topics.firstWhere((t) => t.id == 'theme_warning');
      final tProphets = ThematicAtlasCatalog.topics.firstWhere((t) => t.id == 'nida_prophets');

      expect(ThematicAtlasCatalog.matchesTopic(wayl, tWarning), isTrue);
      expect(ThematicAtlasCatalog.matchesTopic(adhab, tWarning), isTrue);
      expect(ThematicAtlasCatalog.matchesTopic(isa, tProphets), isTrue);
      expect(ThematicAtlasCatalog.matchesQuery(wayl, 'ويل يومئذ'), isTrue);
      expect(ThematicAtlasCatalog.matchesQuery(isa, 'يا عيسى'), isTrue);
    });

    test('covers all 21 Nida sections and 6 thematic sections with unique IDs', () {
      final ids = ThematicAtlasCatalog.topics.map((t) => t.id).toSet();
      expect(ids.length, ThematicAtlasCatalog.topics.length);
      expect(
        ThematicAtlasCatalog.topics.where((t) => t.group == ThematicAtlasGroup.nida).length,
        21,
      );
      expect(
        ThematicAtlasCatalog.topics.where((t) => t.group == ThematicAtlasGroup.themes).length,
        6,
      );
    });
  });
}
