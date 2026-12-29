import '../models/quran_models.dart';
import '../use_cases/fsrs_and_recall.dart';

/// Top-level grouping inside «مواضيع السور والنداءات».
enum ThematicAtlasGroup {
  all('الكل'),
  nida('النداءات القرآنية'),
  themes('المواضيع الكبرى');

  const ThematicAtlasGroup(this.labelAr);
  final String labelAr;
}

/// A verified, cross-riwaya topic or Quranic Nida' section.
class ThematicAtlasTopic {
  const ThematicAtlasTopic({
    required this.id,
    required this.label,
    required this.group,
    required this.category,
    required this.patterns,
    required this.descriptionAr,
  });

  final String id;
  final String label;
  final ThematicAtlasGroup group;
  final AyahCategory category;

  /// Normalized compact patterns checked against [compactVocativeForAtlasSearch].
  final List<String> patterns;
  final String descriptionAr;
}

/// Pre-normalized searchable wrapper for a canonical Quran verse.
class IndexedAtlasVerse {
  const IndexedAtlasVerse({
    required this.verse,
    required this.normalized,
    required this.compact,
  });

  final CanonicalVerse verse;
  final String normalized;
  final String compact;
}

final RegExp _bidiAndTatweelRe = RegExp(r'[\u200c\u200d\u200e\u200f\u061c\u0640]');
final RegExp _multiSpaceRe = RegExp(r'\s+');
final RegExp _vocativeSpaceRe = RegExp(r'(^|\s)يا\s+');

/// Cross-riwaya normalizer for Hafs, Qalun, and Warsh canonical search text.
/// Handles invisible bidi marks (`\u200f`), Tatweel, Yeh Barree (`ے` U+06D2),
/// and Alif Maksura (`ى`) so Qalun/Warsh match identically to Hafs.
String normalizeForAtlasSearch(String input) {
  if (input.isEmpty) return '';
  final base = normalizeArabicForSearch(input)
      .replaceAll(_bidiAndTatweelRe, '')
      .replaceAll('\u06d2', 'ي')
      .replaceAll('ى', 'ي')
      .replaceAll(_multiSpaceRe, ' ')
      .trim();
  return base;
}

/// Compacts standalone `يا ` vocatives (`يا ايها` → `ياايها`, `يا بني` → `يابني`,
/// `يا عيسي` → `ياعيسي`) so Uthmani glued forms (`يَٰـ`) and spaced forms match together.
String compactVocativeForAtlasSearch(String normalized) {
  if (normalized.isEmpty) return '';
  return normalized.replaceAllMapped(_vocativeSpaceRe, (m) => '${m.group(1) ?? ''}يا');
}

/// Complete, audited catalog of Quranic Nida'at (`النداءات القرآنية`) and major
/// thematic sections (`المواضيع الكبرى`) for «مواضيع السور والنداءات».
abstract final class ThematicAtlasCatalog {
  static const List<ThematicAtlasTopic> topics = [
    // ── 1. النداءات القرآنية (Comprehensive Quranic Vocatives) ──
    ThematicAtlasTopic(
      id: 'nida_believers',
      label: 'يا أيها الذين آمنوا',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياايها الذين امنوا'],
      descriptionAr: 'خطاب التكليف والهداية والإيمان في القرآن الكريم.',
    ),
    ThematicAtlasTopic(
      id: 'nida_mankind',
      label: 'يا أيها الناس',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياايها الناس'],
      descriptionAr: 'نداء عام للبشرية جمعاء في التوحيد والبعث والرسالة.',
    ),
    ThematicAtlasTopic(
      id: 'nida_prophet',
      label: 'يا أيها النبي',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياايها النبي'],
      descriptionAr: 'نداء خاص بالنبي ﷺ للتثبيت والتشريع والتوجيه.',
    ),
    ThematicAtlasTopic(
      id: 'nida_messenger',
      label: 'يا أيها الرسول',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياايها الرسول'],
      descriptionAr: 'نداء الرسالة والبلاغ في سورة المائدة.',
    ),
    ThematicAtlasTopic(
      id: 'nida_people_of_book',
      label: 'يا أهل الكتاب',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['يااهل الكتاب'],
      descriptionAr: 'دعوة أهل الكتاب إلى كلمة سواء والحق المبين.',
    ),
    ThematicAtlasTopic(
      id: 'nida_bani_israel',
      label: 'يا بني إسرائيل',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['يابني اسرايل'],
      descriptionAr: 'تذكير بني إسرائيل بالنعم والميثاق والعهد.',
    ),
    ThematicAtlasTopic(
      id: 'nida_bani_adam',
      label: 'يا بني آدم',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['يابني ادم'],
      descriptionAr: 'نداء الفطرة والستر والتحذير من الشيطان.',
    ),
    ThematicAtlasTopic(
      id: 'nida_disbelievers',
      label: 'يا أيها الذين كفروا',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياايها الذين كفروا', 'ياايها الكافرون'],
      descriptionAr: 'مفاصلة التوحيد في الدنيا ويوم الحساب.',
    ),
    ThematicAtlasTopic(
      id: 'nida_wives_of_prophet',
      label: 'يا نساء النبي',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['يانسا النبي'],
      descriptionAr: 'نداء أمهات المؤمنين في سورة الأحزاب.',
    ),
    ThematicAtlasTopic(
      id: 'nida_my_people',
      label: 'يا قوم',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياقوم'],
      descriptionAr: 'نداءات الأنبياء لأقوامهم بالرحمة والتوحيد والنصيحة.',
    ),
    ThematicAtlasTopic(
      id: 'nida_my_servants',
      label: 'يا عبادي / يا عباد',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياعبادي', 'ياعباد '],
      descriptionAr: 'نداء الرحمة والمغفرة والتقوى لعباد الله.',
    ),
    ThematicAtlasTopic(
      id: 'nida_my_father',
      label: 'يا أبتِ',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياابت'],
      descriptionAr: 'خطاب الأدب والبر والدعوة بين الأب والابن.',
    ),
    ThematicAtlasTopic(
      id: 'nida_my_son',
      label: 'يا بنيّ',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['يابني '],
      descriptionAr: 'وصايا الأنبياء ولقمان لأبنائهم بالإيمان والأخلاق.',
    ),
    ThematicAtlasTopic(
      id: 'nida_human',
      label: 'يا أيها الإنسان',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياايها الانسان'],
      descriptionAr: 'تذكير الإنسان بلقاء ربه وكرمه عليه.',
    ),
    ThematicAtlasTopic(
      id: 'nida_muzzammil_muddaththir',
      label: 'يا أيها المزمل والمدثر',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياايها المزمل', 'ياايها المدثر'],
      descriptionAr: 'النداءان النبويان في مطلع سورتي المزمل والمدثر.',
    ),
    ThematicAtlasTopic(
      id: 'nida_tranquil_soul',
      label: 'يا أيتها النفس المطمئنة',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياايتها النفس'],
      descriptionAr: 'نداء التكريم والرضا في ختام سورة الفجر.',
    ),
    ThematicAtlasTopic(
      id: 'nida_jinn_and_mankind',
      label: 'يا معشر الجن والإنس',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['يامعشر الجن'],
      descriptionAr: 'خطاب الثقلين بالآيات والرسل والسلطان.',
    ),
    ThematicAtlasTopic(
      id: 'nida_ulil_albab',
      label: 'يا أولي الألباب',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['يااولي الالباب', 'لاولي الالباب'],
      descriptionAr: 'خطاب أصحاب العقول الواعية والتدبر والتقوى.',
    ),
    ThematicAtlasTopic(
      id: 'nida_prophets',
      label: 'نداءات الأنبياء والصالحين',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: [
        'ياموسي',
        'يانوح',
        'ياابراهيم',
        'ياعيسي',
        'ياادم',
        'ياداود',
        'يازكريا',
        'يايحيي',
        'يامريم',
      ],
      descriptionAr: 'نداء الله لأنبيائه وأصفيائه: موسى ونوح وإبراهيم وعيسى وآدم وداود وزكريا ويحيى ومريم.',
    ),
    ThematicAtlasTopic(
      id: 'nida_nobles',
      label: 'يا أيها الملأ والعزيز',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياايها الملا', 'ياايها الملوا', 'ياايها العزيز'],
      descriptionAr: 'نداءات الحوار والمحاجة في قصص موسى وسليمان ويوسف.',
    ),
    ThematicAtlasTopic(
      id: 'nida_cosmos',
      label: 'نداءات الكون والطبيعة',
      group: ThematicAtlasGroup.nida,
      category: AyahCategory.nidaCall,
      patterns: ['ياارض', 'ياجبال', 'يانار', 'ياسما'],
      descriptionAr: 'تسخير الكون بأمر الله: يا أرض، يا سماء، يا جبال، يا نار.',
    ),

    // ── 2. المواضيع الكبرى (Core Quranic Themes) ──
    ThematicAtlasTopic(
      id: 'theme_creation',
      label: 'آيات الخلق والكون',
      group: ThematicAtlasGroup.themes,
      category: AyahCategory.tawhidCreation,
      patterns: ['خلق السماوات', 'خلق السموات', 'والارض واختلاف اليل'],
      descriptionAr: 'دلائل القدرة والإتقان في خلق السماوات والأرض.',
    ),
    ThematicAtlasTopic(
      id: 'theme_paradise',
      label: 'الجنة والنعيم',
      group: ThematicAtlasGroup.themes,
      category: AyahCategory.paradiseMercy,
      patterns: ['جنات تجري', 'جنات عدن', 'جنات النعيم', 'جنه عرضها'],
      descriptionAr: 'بشريات الجنان والنعيم المقيم للمتقين.',
    ),
    ThematicAtlasTopic(
      id: 'theme_warning',
      label: 'الإنذار والوعيد',
      group: ThematicAtlasGroup.themes,
      category: AyahCategory.warningHell,
      patterns: ['ويل يوميذ', 'فويل ل', 'ويل لكل', 'عذاب اليم', 'عذاب عظيم', 'عذاب شديد'],
      descriptionAr: 'آيات الإنذار والوعيد الشديد والتحذير من العذاب.',
    ),
    ThematicAtlasTopic(
      id: 'theme_prayer_zakat',
      label: 'الصلاة والزكاة',
      group: ThematicAtlasGroup.themes,
      category: AyahCategory.legislationEthics,
      patterns: ['الصلاه', 'الزكاه'],
      descriptionAr: 'أركان العبودية والتزكية في التشريع القرآني.',
    ),
    ThematicAtlasTopic(
      id: 'theme_dua',
      label: 'الدعاء والرجاء (ربنا)',
      group: ThematicAtlasGroup.themes,
      category: AyahCategory.hereafterUnseen,
      patterns: ['ربنا '],
      descriptionAr: 'أدعية الأنبياء والمؤمنين المبدوءة أو المتضمنة «ربنا».',
    ),
    ThematicAtlasTopic(
      id: 'theme_prophets_stories',
      label: 'قصص الأنبياء والأمم',
      group: ThematicAtlasGroup.themes,
      category: AyahCategory.prophetsStory,
      patterns: ['قالت الرسل', 'ولقد ارسلنا', 'واذكر في الكتاب', 'قال موسي', 'قال نوح', 'قال ابراهيم'],
      descriptionAr: 'مواضع الرسالات والقصص القرآني والعبرة من الأمم السابقة.',
    ),
  ];

  static IndexedAtlasVerse indexVerse(CanonicalVerse verse) {
    final norm = normalizeForAtlasSearch(verse.searchNormalized);
    final compact = compactVocativeForAtlasSearch(norm);
    return IndexedAtlasVerse(verse: verse, normalized: norm, compact: compact);
  }

  static bool matchesTopic(IndexedAtlasVerse item, ThematicAtlasTopic topic) {
    for (final p in topic.patterns) {
      if (item.compact.contains(p)) return true;
    }
    return false;
  }

  static bool matchesQuery(IndexedAtlasVerse item, String rawQuery) {
    final normQ = normalizeForAtlasSearch(rawQuery);
    if (normQ.isEmpty) return true;
    final compactQ = compactVocativeForAtlasSearch(normQ);
    if (item.normalized.contains(normQ) || item.compact.contains(compactQ)) {
      return true;
    }
    // Also match common Uthmani vs modern spelling of السماوات/السموات.
    if (normQ.contains('سموات')) {
      final alt = normQ.replaceAll('سموات', 'سماوات');
      if (item.normalized.contains(alt)) return true;
    }
    return false;
  }
}
