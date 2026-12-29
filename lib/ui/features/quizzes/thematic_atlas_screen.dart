import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../data/services/canonical_asset_service.dart';
import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/fsrs_and_recall.dart';
import '../../../domain/use_cases/thematic_atlas_catalog.dart';
import '../../core/design_system/atlas_components.dart';
import '../../core/design_system/atlas_tokens.dart';
import '../../core/design_system/atlas_typography.dart';
import '../../core/theme.dart';
import '../../core/widgets/ayah_rosette.dart';
import '../../core/widgets/verse_study_sheet.dart';
import '../app_shell/view_models/app_view_model.dart';

/// Thematic Quran Explorer («مواضيع السور والنداءات»):
/// Complete cross-riwaya index (Hafs, Qalun & Warsh) of all Quranic direct-address
/// Nida' calls and major thematic sections with instant search & exact counts.
class ThematicAtlasScreen extends StatefulWidget {
  const ThematicAtlasScreen({super.key, required this.vm, required this.p});
  final AppViewModel vm;
  final AtlasPalette p;

  @override
  State<ThematicAtlasScreen> createState() => _ThematicAtlasScreenState();
}

class _ThematicAtlasScreenState extends State<ThematicAtlasScreen> {
  final CanonicalAssetService _canon = CanonicalAssetService();
  final TextEditingController _searchCtrl = TextEditingController();

  ThematicAtlasGroup _group = ThematicAtlasGroup.nida;
  String _selectedTopicId = ThematicAtlasCatalog.topics.first.id;
  bool _searchAllQuran = false;
  String _query = '';

  bool _loading = true;
  List<IndexedAtlasVerse> _indexed = const [];
  Map<String, List<IndexedAtlasVerse>> _topicCache = const {};

  AppViewModel get vm => widget.vm;
  AtlasPalette get p => widget.p;

  List<ThematicAtlasTopic> get _visibleTopics => _group == ThematicAtlasGroup.all
      ? ThematicAtlasCatalog.topics
      : ThematicAtlasCatalog.topics.where((t) => t.group == _group).toList();

  ThematicAtlasTopic get _activeTopic => ThematicAtlasCatalog.topics.firstWhere(
        (t) => t.id == _selectedTopicId,
        orElse: () => ThematicAtlasCatalog.topics.first,
      );

  @override
  void initState() {
    super.initState();
    _loadAndIndex();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAndIndex() async {
    setState(() => _loading = true);
    final rawVerses = await _canon.loadAllEditionVerses(vm.activeEditionId);
    final indexed = [for (final v in rawVerses) ThematicAtlasCatalog.indexVerse(v)];
    final cache = <String, List<IndexedAtlasVerse>>{};
    for (final topic in ThematicAtlasCatalog.topics) {
      cache[topic.id] = [
        for (final item in indexed)
          if (ThematicAtlasCatalog.matchesTopic(item, topic)) item,
      ];
    }
    if (!mounted) return;
    setState(() {
      _indexed = indexed;
      _topicCache = cache;
      _loading = false;
    });
  }

  List<IndexedAtlasVerse> get _filteredHits {
    final base = _searchAllQuran && _query.trim().isNotEmpty
        ? _indexed
        : (_topicCache[_selectedTopicId] ?? const <IndexedAtlasVerse>[]);
    final q = _query.trim();
    if (q.isEmpty) return base;
    return [
      for (final item in base)
        if (ThematicAtlasCatalog.matchesQuery(item, q)) item,
    ];
  }

  Future<void> _openVerseTafsir(CanonicalVerse verse, ThematicSwatch sw) async {
    HapticFeedback.mediumImpact();
    final spec = await vm.ensureTreeLoaded(verse.surahNumber);
    if (!mounted || spec == null) return;
    final surahVerses = [
      for (final item in _indexed)
        if (item.verse.surahNumber == verse.surahNumber) item.verse,
    ];
    await showVerseStudySheet(
      context: context,
      spec: spec,
      verse: verse,
      allVerses: surahVerses.isEmpty ? null : surahVerses,
      isWarsh: vm.isWarsh,
      riwaya: vm.riwaya,
      palette: p,
      swatch: sw,
      isPlaying: vm.playingVerse == verse.verseNumber && vm.activeSurah.surahNumber == verse.surahNumber,
      isHiddenInTree: false,
      isBookmarked: vm.isBookmarked(verse.surahNumber, verse.verseNumber),
      initialTafsir: vm.defaultTafsir,
      onPlayToggle: () {
        if (vm.activeSurah.surahNumber == verse.surahNumber) {
          vm.playVerse(verse.verseNumber);
        } else {
          Navigator.pop(context);
          Navigator.pop(context);
          vm.openSurahByNumber(
            verse.surahNumber,
            mode: MapViewMode.tree,
            focusVerse: verse.verseNumber,
          ).then((ok) {
            if (ok) vm.playVerse(verse.verseNumber);
          });
        }
      },
      onRevealOrFocus: () {
        Navigator.pop(context); // close tafsir sheet
        Navigator.pop(context); // close atlas screen
        vm.openSurahByNumber(
          verse.surahNumber,
          mode: MapViewMode.tree,
          focusVerse: verse.verseNumber,
        );
      },
      onToggleBookmark: () => vm.toggleBookmark(
        surahNumber: verse.surahNumber,
        verseNumber: verse.verseNumber,
      ),
    );
  }

  void _selectGroup(ThematicAtlasGroup g) {
    setState(() {
      _group = g;
      final list = _visibleTopics;
      if (list.isNotEmpty && !list.any((t) => t.id == _selectedTopicId)) {
        _selectedTopicId = list.first.id;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final topic = _activeTopic;
    final sw = p.swatch(topic.category.colorKey);
    final hits = _loading ? const <IndexedAtlasVerse>[] : _filteredHits;
    final isGlobalSearch = _searchAllQuran && _query.trim().isNotEmpty;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: p.bgCanvas,
        appBar: AppBar(
          backgroundColor: p.bgSurface,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            onPressed: () => Navigator.pop(context),
            icon: Icon(Icons.arrow_back, color: p.brandPrimary),
          ),
          title: Text(
            'مواضيع السور والنداءات',
            style: AtlasTypography.cardTitle(p.textPrimary).copyWith(fontSize: 17),
          ),
        ),
        body: Column(
          children: [
            // Search Bar + Scope Toggle
            Container(
              color: p.bgSurface,
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
              child: Column(
                children: [
                  TextField(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                    textInputAction: TextInputAction.search,
                    style: TextStyle(fontSize: 13.5, color: p.textPrimary, fontWeight: FontWeight.w600),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: p.bgCanvas,
                      hintText: _searchAllQuran
                          ? 'ابحث في جميع آيات القرآن...'
                          : 'ابحث داخل «${topic.label}» أو في القرآن...',
                      hintStyle: TextStyle(fontSize: 12.5, color: p.textMuted),
                      prefixIcon: Icon(Icons.search_rounded, size: 20, color: p.brandPrimary),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _query = '');
                              },
                              icon: Icon(Icons.close_rounded, size: 18, color: p.textMuted),
                            ),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: AtlasRadii.mdBorder,
                        borderSide: BorderSide(color: p.borderSubtle),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: AtlasRadii.mdBorder,
                        borderSide: BorderSide(color: p.borderSubtle),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: AtlasRadii.mdBorder,
                        borderSide: BorderSide(color: p.brandPrimary, width: 1.4),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        // Group switcher pills
                        for (final g in ThematicAtlasGroup.values) ...[
                          _MiniTogglePill(
                            label: g.labelAr,
                            active: _group == g && !isGlobalSearch,
                            palette: p,
                            onTap: () => _selectGroup(g),
                          ),
                          const SizedBox(width: 6),
                        ],
                        const SizedBox(width: 4),
                        // Search scope pill
                        _MiniTogglePill(
                          label: _searchAllQuran ? 'القرآن كله' : 'القسم الحالي',
                          icon: _searchAllQuran ? Icons.public_rounded : Icons.filter_list_rounded,
                          active: _searchAllQuran,
                          palette: p,
                          accent: p.swatch(ThematicColorKey.emeraldEarth).stroke,
                          onTap: () => setState(() => _searchAllQuran = !_searchAllQuran),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // Horizontal topic chips with exact live verse counts
            if (!isGlobalSearch)
              SizedBox(
                height: 46,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  itemCount: _visibleTopics.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, idx) {
                    final t = _visibleTopics[idx];
                    final active = t.id == _selectedTopicId;
                    final tsw = p.swatch(t.category.colorKey);
                    final count = _loading ? null : (_topicCache[t.id]?.length ?? 0);
                    final fg = active
                        ? (tsw.stroke.computeLuminance() > 0.45 ? const Color(0xFF1A140F) : Colors.white)
                        : tsw.text;
                    return InkWell(
                      borderRadius: AtlasRadii.pillBorder,
                      onTap: () => setState(() => _selectedTopicId = t.id),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: active ? tsw.stroke : tsw.fill,
                          borderRadius: AtlasRadii.pillBorder,
                          border: Border.all(color: tsw.stroke.withValues(alpha: 0.6)),
                        ),
                        child: Text(
                          count == null ? t.label : '${t.label} (${formatNum(count)})',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: fg,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),

            // Active summary & count header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Row(
                children: [
                  AtlasPillBadge(
                    label: isGlobalSearch
                        ? 'بحث شامل في القرآن • ${formatNum(hits.length)} آية'
                        : '${topic.category.labelAr} • ${formatNum(hits.length)} آية',
                    backgroundColor: sw.fill,
                    textColor: sw.text,
                  ),
                  const SizedBox(width: 8),
                  if (!isGlobalSearch)
                    Expanded(
                      child: Text(
                        topic.descriptionAr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: p.textMuted, fontWeight: FontWeight.w600),
                      ),
                    ),
                ],
              ),
            ),

            // Results list
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : hits.isEmpty
                      ? _EmptyResults(
                          palette: p,
                          query: _query.trim(),
                          inGlobal: isGlobalSearch,
                          onSearchAll: () => setState(() => _searchAllQuran = true),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
                          itemCount: hits.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 10),
                          itemBuilder: (_, i) {
                            final v = hits[i].verse;
                            final sName = vm.surahCatalog
                                    .where((e) => e.surahNumber == v.surahNumber)
                                    .map((e) => e.nameAr)
                                    .firstOrNull ??
                                'سورة ${formatNum(v.surahNumber)}';
                            return AtlasSurfaceCard(
                              palette: p,
                              padding: const EdgeInsets.all(14),
                              borderRadius: AtlasRadii.md,
                              borderColor: sw.stroke.withValues(alpha: 0.45),
                              onTap: () {
                                Navigator.pop(context);
                                vm.openSurahByNumber(
                                  v.surahNumber,
                                  mode: MapViewMode.tree,
                                  focusVerse: v.verseNumber,
                                );
                              },
                              onLongPress: () => _openVerseTafsir(v, sw),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      AyahRosette(
                                        label: formatNum(v.verseNumber),
                                        strokeColor: sw.stroke,
                                        fillColor: sw.fill,
                                        textColor: sw.stroke,
                                        size: 28,
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        sName,
                                        style: AtlasTypography.caption(p.brandPrimary, weight: FontWeight.w800),
                                      ),
                                      const Spacer(),
                                      Text(
                                        'اضغط للشجرة • مطوّلاً للتفسير',
                                        style: TextStyle(
                                          fontSize: 10.0,
                                          color: p.textMuted,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    stripTrailingMarkerForDisplay(v.textUthmani),
                                    textAlign: TextAlign.right,
                                    style: AtlasTypography.quranVerse(
                                      isWarsh: vm.isWarsh,
                                      riwaya: vm.riwaya,
                                      color: p.textPrimary,
                                      size: 19,
                                      height: 1.9,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniTogglePill extends StatelessWidget {
  const _MiniTogglePill({
    required this.label,
    required this.active,
    required this.palette,
    required this.onTap,
    this.icon,
    this.accent,
  });

  final String label;
  final bool active;
  final AtlasPalette palette;
  final VoidCallback onTap;
  final IconData? icon;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final bg = active ? (accent ?? palette.brandPrimary) : palette.bgCanvas;
    final fg = active ? Colors.white : palette.textSecondary;
    return InkWell(
      borderRadius: AtlasRadii.pillBorder,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: AtlasRadii.pillBorder,
          border: Border.all(
            color: active ? bg : palette.borderSubtle,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 12.5, color: fg),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: fg),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyResults extends StatelessWidget {
  const _EmptyResults({
    required this.palette,
    required this.query,
    required this.inGlobal,
    required this.onSearchAll,
  });

  final AtlasPalette palette;
  final String query;
  final bool inGlobal;
  final VoidCallback onSearchAll;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search_off_rounded, size: 42, color: palette.textMuted),
            const SizedBox(height: 10),
            Text(
              query.isEmpty
                  ? 'لا توجد آيات مطابقة في هذا القسم.'
                  : 'لم نجد نتائج لـ «$query» في ${inGlobal ? 'القرآن كله' : 'هذا القسم'}.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13.5, color: palette.textSecondary, fontWeight: FontWeight.w700),
            ),
            if (!inGlobal && query.isNotEmpty) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: onSearchAll,
                style: FilledButton.styleFrom(
                  backgroundColor: palette.brandPrimary,
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.public_rounded, size: 16),
                label: const Text('ابحث في القرآن كله'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
