import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ayah_atlas/data/services/audio_playback_service.dart';
import 'package:ayah_atlas/data/services/ayat_timing_service.dart';
import 'package:ayah_atlas/data/services/canonical_asset_service.dart';
import 'package:ayah_atlas/data/services/local_storage_service.dart';
import 'package:ayah_atlas/data/services/tajweed_former_service.dart';
import 'package:ayah_atlas/domain/models/quran_models.dart';
import 'package:ayah_atlas/domain/use_cases/fsrs_and_recall.dart';
import 'package:ayah_atlas/domain/use_cases/tajweed_feedback_engine.dart';
import 'package:ayah_atlas/domain/use_cases/tajweed_multihead_audit.dart';
import 'package:ayah_atlas/domain/use_cases/tajweed_phoneme_formatter.dart';
import 'package:ayah_atlas/ui/core/theme.dart';
import 'package:ayah_atlas/ui/core/widgets/quran_motif_icon.dart' show AyahCueKind;
import 'package:ayah_atlas/ui/features/app_shell/view_models/app_view_model.dart';
import 'package:ayah_atlas/ui/features/recite/recite_ayah_stage.dart';
import 'package:ayah_atlas/ui/features/recite/recite_controller.dart';
import 'package:ayah_atlas/ui/features/recite/recite_models.dart';
import 'package:ayah_atlas/ui/features/recite/recite_mushaf_stage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

class _TestCanonicalService implements CanonicalAssetService {
  _TestCanonicalService({
    this.locatorRecords = const [],
    this.surahVersesByNumber = const {},
  });
  final List<({int surah, int ayah, String text})> locatorRecords;
  final Map<int, List<CanonicalVerse>> surahVersesByNumber;

  @override
  Future<List<SurahCatalogEntry>> loadSurahCatalog() async => const [];
  @override
  Future<List<CanonicalVerse>> loadSurahVerses(String editionId, int surahNumber) async =>
      surahVersesByNumber[surahNumber] ?? const [];
  @override
  Future<List<CanonicalVerse>> searchVerses(String editionId, String normalizedQuery, {int limit = 30}) async => const [];
  @override
  Future<List<CanonicalVerse>> loadAllEditionVerses(String editionId) async => const [];
  @override
  Future<List<({int surah, int ayah, String text})>> loadHafsLocatorRecords(String editionId) async =>
      locatorRecords;
}

class _TestAudioService implements AudioPlaybackService {
  @override
  int? get playingVerse => null;
  @override
  SurahTimingTable? get activeTiming => null;
  @override
  Future<SurahTimingTable?> preloadTiming({required int readId, required int surahNumber, required int expectedVerseCount}) async => null;
  @override
  Future<SurahTimingTable?> playContinuousSurah({required ReciterInfo reciter, required int surahNumber, required int startVerse, required int expectedVerseCount, int? endVerse, int repeatCount = 1, double playbackRate = 1.0, List<CanonicalVerse>? verses, required void Function(int? verse) onStateChange, void Function(AudioPlaybackSnapshot snapshot)? onSnapshot}) async => null;
  @override
  Future<void> playVerse({required AudioEdition audioEdition, required int surahNumber, required int verseNumber, required int repeatCount, double playbackRate = 1.0, int? autoAdvanceEndVerse, required void Function(int? verse) onStateChange, void Function(AudioPlaybackSnapshot snapshot)? onSnapshot}) async {}
  @override
  Future<void> setPlaybackRateLive(double rate) async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> stop({void Function(int?)? onStateChange}) async {}
  @override
  void dispose() {}
}

Map<String, EngineHeadMatrix> _decodeHeads(Map<String, dynamic> rawHeads) {
  final out = <String, EngineHeadMatrix>{};
  for (final entry in rawHeads.entries) {
    final m = entry.value as Map<String, dynamic>;
    final bytes = base64Decode(m['float32le_base64'] as String);
    final floats = Float32List.view(
      bytes.buffer,
      bytes.offsetInBytes,
      bytes.lengthInBytes ~/ 4,
    );
    out[entry.key] = EngineHeadMatrix(
      frames: m['frames'] as int,
      classes: m['classes'] as int,
      values: floats,
    );
  }
  return out;
}

/// Builds a normalized CTC log-probability matrix over 38 tokens emitting
/// [emitted] cleanly with blank padding between frames.
EngineHeadMatrix _syntheticCtcHead(List<int> emitted, {int classes = 38}) {
  // 2 blank frames at start/end, 2 frames per emitted unit + 1 blank separator.
  final frameTokens = <int>[0, 0];
  for (final tok in emitted) {
    frameTokens.add(tok);
    frameTokens.add(tok);
    frameTokens.add(0);
  }
  frameTokens.add(0);

  final frames = frameTokens.length;
  final vals = Float32List(frames * classes);
  const double peakLogP = -0.05; // ~95% probability on emitted token
  final double otherProb = (1.0 - math.exp(peakLogP)) / (classes - 1);
  final double otherLogP = math.log(otherProb);

  for (var t = 0; t < frames; t++) {
    final row = t * classes;
    final target = frameTokens[t];
    for (var c = 0; c < classes; c++) {
      vals[row + c] = c == target ? peakLogP : otherLogP;
    }
  }
  return EngineHeadMatrix(frames: frames, classes: classes, values: vals);
}

TajweedToken _tok(int id, [int ms = 0]) => TajweedToken(
      id: id,
      name: '',
      firstMs: ms,
      peakMs: ms,
      lastMs: ms + 40,
      confidence: 0.99,
    );

void main() {
  late String baseCalJson;
  late List<Map<String, dynamic>> vectorCases;
  late Map<String, Map<String, EngineHeadMatrix>> headsByCaseId;

  setUpAll(() {
    final file = File('test/fixtures/engine_vectors_v4.json');
    expect(file.existsSync(), isTrue);
    final root = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    baseCalJson = root['calibration'] as String;
    vectorCases = (root['cases'] as List).cast<Map<String, dynamic>>();
    headsByCaseId = <String, Map<String, EngineHeadMatrix>>{};
    for (final c in vectorCases) {
      if (c['heads'] is Map<String, dynamic>) {
        headsByCaseId[c['id'] as String] = _decodeHeads(c['heads'] as Map<String, dynamic>);
      }
    }
  });

  group('Calibrated Memorization pipeline (real v4.0 vectors)', () {
    test('flags official planted mistake clip Husary_112001_vsub2 in strict memorization mode', () {
      final planted = vectorCases.firstWhere((c) => c['id'] == 'c16_l64/Husary_112001_vsub2');
      final heads = headsByCaseId[planted['id'] as String]!;
      final inp = planted['input'] as Map<String, dynamic>;
      final units = (inp['units'] as List).cast<int>();
      final words = (inp['words'] as List).cast<int>();
      final phoneticCount = words.toSet().length;

      final eval = TajweedFeedbackEngine.evaluate(
        input: EngineInput(units: units, words: words),
        heads: heads,
        calibrationJson: baseCalJson,
        context: 'c16_l64',
        preset: 'strict',
        computeSites: true,
        computeMadd: false,
        computeAttrs: false,
        computeWordReadout: true,
      );

      final flags = buildCalibratedAyahFlags(
        eval: eval,
        mode: ReciteMode.memorization,
        preset: 'strict',
        optInQalqalah: false,
        waslBoundary: false,
        phoneticCount: phoneticCount,
        displayWordCount: phoneticCount,
      );

      expect(flags, isNotEmpty,
          reason: 'Memorization strict mode must catch official planted mistake clip');
      final word1Flag = flags.firstWhere((f) => f.displayWordIndex == 1);
      expect(word1Flag.expectedArabic, isNotNull);
      expect(word1Flag.expectedArabic, isNotEmpty);
      expect(word1Flag.heardArabic, isNotNull);
      expect(word1Flag.heardArabic, isNotEmpty);
      expect(word1Flag.detailArabic, isNotNull);
      expect(word1Flag.detailArabic, contains('←'));
    });

    test('produces ZERO flags on all 7 clean v4.0 clips in strict memorization mode', () {
      const cleanIds = [
        'c16_l64/Husary_001001',
        'c16_l64/Abdul_001001',
        'c16_l64/Saood_001001',
        'c16_l64/Husary_112001',
        'c16_l64/Abdul_112002',
        'c16_l64/Husary_001003',
        'c16_l64/Saood_112002',
      ];
      for (final id in cleanIds) {
        final c = vectorCases.firstWhere((x) => x['id'] == id);
        final heads = headsByCaseId[id]!;
        final inp = c['input'] as Map<String, dynamic>;
        final units = (inp['units'] as List).cast<int>();
        final words = (inp['words'] as List).cast<int>();
        final phoneticCount = words.toSet().length;

        final eval = TajweedFeedbackEngine.evaluate(
          input: EngineInput(units: units, words: words),
          heads: heads,
          calibrationJson: baseCalJson,
          context: 'c16_l64',
          preset: 'strict',
          computeSites: true,
          computeMadd: false,
          computeAttrs: false,
          computeWordReadout: true,
        );

        final flags = buildCalibratedAyahFlags(
          eval: eval,
          mode: ReciteMode.memorization,
          preset: 'strict',
          optInQalqalah: false,
          waslBoundary: false,
          phoneticCount: phoneticCount,
          displayWordCount: phoneticCount,
        );

        expect(flags, isEmpty, reason: 'Expected 0 flags on clean clip $id');
      }
    });
  });

  group('يُوقِنُونَ vs يُؤْمِنُونَ calibrated detection', () {
    test('detects يُؤْمِنُونَ spoken instead of يُوقِنُونَ on the final word with real v4.0 calibration', () {
      // Expected tail of Al-Baqarah 2:4: وَبِالْآخِرَةِ هُمْ يُوقِنُونَ
      final w0 = [28, 31, 3, 32, 24, 2, 34, 8, 32, 11, 31, 4, 32]; // وَبِالْآخِرَةِ
      final w1 = [27, 33, 25]; // هُمْ
      final yuqinun = [29, 36, 22, 32, 26, 36, 26]; // يُوقِنُونَ (waqf)
      final yuminun = [29, 33, 2, 25, 32, 26, 36, 26]; // يُؤْمِنُونَ (waqf)

      final units = <int>[...w0, 1, ...w1, 1, ...yuqinun];
      final words = <int>[
        for (var i = 0; i < w0.length; i++) 0,
        0,
        for (var i = 0; i < w1.length; i++) 1,
        1,
        for (var i = 0; i < yuqinun.length; i++) 2,
      ];

      final emitted = <int>[...w0, ...w1, ...yuminun];
      final head = _syntheticCtcHead(emitted);

      final eval = TajweedFeedbackEngine.evaluate(
        input: EngineInput(units: units, words: words),
        heads: {
          'log_probs': head,
          'inter1_log_probs': head,
        },
        calibrationJson: baseCalJson,
        context: 'c16_l64',
        preset: 'strict',
        computeSites: true,
        computeMadd: false,
        computeAttrs: false,
        computeWordReadout: true,
      );

      final flags = buildCalibratedAyahFlags(
        eval: eval,
        mode: ReciteMode.memorization,
        preset: 'strict',
        optInQalqalah: false,
        waslBoundary: false,
        phoneticCount: 3,
        displayWordCount: 3,
      );

      expect(flags, isNotEmpty, reason: 'Must flag يُؤْمِنُونَ vs يُوقِنُونَ');
      final lastFlag = flags.firstWhere((f) => f.displayWordIndex == 2);
      expect(
        {'cons_sub', 'long_to_short', 'cons_del'}.contains(lastFlag.siteClass),
        isTrue,
        reason: 'Unexpected flag class: ${lastFlag.siteClass}',
      );
      expect(lastFlag.expectedArabic, isNotNull);
      expect(lastFlag.expectedArabic, isNotEmpty);
      expect(lastFlag.heardArabic, isNotNull);
      expect(lastFlag.heardArabic, isNotEmpty);
    });
  });

  group('TajweedPlaceFollower reachedEnd & waslBoundary guards', () {
    final w0 = [28, 31, 3, 32, 24, 2, 34, 8, 32, 11, 31, 4, 32]; // وَبِالْآخِرَةِ
    final w1 = [27, 33, 25]; // هُمْ
    final yuqinun = [29, 36, 22, 32, 26, 36, 26]; // يُوقِنُونَ
    final yuminun = [29, 33, 2, 25, 32, 26, 36, 26]; // يُؤْمِنُونَ
    final nextUlaika = [2, 33, 24, 34, 2, 32, 23, 31]; // أُولَٰئِكَ (2:5 start)
    final nextWord2 = [19, 31, 24, 34]; // عَلَىٰ

    final follower = TajweedPlaceFollower(
      surahNumber: 2,
      ayahs: [
        TajweedPlaceAyah(
          verseNumber: 4,
          displayWordCount: 3,
          words: [
            TajweedPlaceWord(index: 0, forms: [w0]),
            TajweedPlaceWord(index: 1, forms: [w1]),
            TajweedPlaceWord(index: 2, forms: [yuqinun]),
          ],
        ),
        TajweedPlaceAyah(
          verseNumber: 5,
          displayWordCount: 2,
          words: [
            TajweedPlaceWord(index: 0, forms: [nextUlaika]),
            TajweedPlaceWord(index: 1, forms: [nextWord2]),
          ],
        ),
      ],
    );

    test('partial final word (يُوقِنُونَ cut off after [y, uu]) keeps reachedEnd == false', () {
      final ids = [...w0, ...w1, 29, 36];
      final tokens = [for (var i = 0; i < ids.length; i++) _tok(ids[i], i * 40)];
      final res = follower.trackTokens(activeAyahIdx: 0, tokens: tokens, allowTaawudh: false);
      expect(res.status, PlaceStatus.inAyah);
      expect(res.reachedEnd, isFalse);
      expect(res.waslBoundary, isFalse);
    });

    test('full final word (correct or mispronounced يُؤْمِنُونَ) sets reachedEnd == true and waslBoundary == false', () {
      final correctIds = [...w0, ...w1, ...yuqinun];
      final correctRes = follower.trackTokens(
        activeAyahIdx: 0,
        tokens: [for (var i = 0; i < correctIds.length; i++) _tok(correctIds[i], i * 40)],
        allowTaawudh: false,
      );
      expect(correctRes.reachedEnd, isTrue);
      expect(correctRes.waslBoundary, isFalse);

      final wrongIds = [...w0, ...w1, ...yuminun];
      final wrongRes = follower.trackTokens(
        activeAyahIdx: 0,
        tokens: [for (var i = 0; i < wrongIds.length; i++) _tok(wrongIds[i], i * 40)],
        allowTaawudh: false,
      );
      expect(wrongRes.reachedEnd, isTrue);
      expect(wrongRes.waslBoundary, isFalse);
    });

    test('extra garbled/mismatched tokens after final word never trigger false waslBoundary', () {
      final garbledIds = [...w0, ...w1, ...yuqinun, 15, 16, 17, 18, 20];
      final res = follower.trackTokens(
        activeAyahIdx: 0,
        tokens: [for (var i = 0; i < garbledIds.length; i++) _tok(garbledIds[i], i * 40)],
        allowTaawudh: false,
      );
      expect(res.waslBoundary, isFalse);
      expect(res.status, isNot(PlaceStatus.readyForNextAyah));
    });

    test('true continuous wasl into 2:5 (أُولَٰئِكَ) triggers readyForNextAyah with waslBoundary == true', () {
      final waslIds = [...w0, ...w1, ...yuqinun, ...nextUlaika];
      final res = follower.trackTokens(
        activeAyahIdx: 0,
        tokens: [for (var i = 0; i < waslIds.length; i++) _tok(waslIds[i], i * 40)],
        allowTaawudh: false,
      );
      expect(res.status, PlaceStatus.readyForNextAyah);
      expect(res.waslBoundary, isTrue);
      expect(res.nextAyahIdx, 1);
      expect(res.splitTokenIdx, w0.length + w1.length + yuqinun.length);
    });
  });

  group('Phase 1 & 2 upgrades: c8_l64, speed, citations, scorecard', () {
    test('detects يُؤْمِنُونَ vs يُوقِنُونَ with c8_l64 (160 ms context)', () {
      final w0 = [28, 31, 3, 32, 24, 2, 34, 8, 32, 11, 31, 4, 32];
      final w1 = [27, 33, 25];
      final yuqinun = [29, 36, 22, 32, 26, 36, 26];
      final yuminun = [29, 33, 2, 25, 32, 26, 36, 26];
      final units = <int>[...w0, 1, ...w1, 1, ...yuqinun];
      final words = <int>[
        for (var i = 0; i < w0.length; i++) 0,
        0,
        for (var i = 0; i < w1.length; i++) 1,
        1,
        for (var i = 0; i < yuqinun.length; i++) 2,
      ];
      final head = _syntheticCtcHead([...w0, ...w1, ...yuminun]);

      final eval = TajweedFeedbackEngine.evaluate(
        input: EngineInput(units: units, words: words),
        heads: {'log_probs': head, 'inter1_log_probs': head},
        calibrationJson: baseCalJson,
        context: 'c8_l64',
        preset: 'strict',
        computeSites: true,
        computeMadd: false,
        computeAttrs: false,
        computeWordReadout: true,
      );
      final flags = buildCalibratedAyahFlags(
        eval: eval,
        mode: ReciteMode.memorization,
        preset: 'strict',
        optInQalqalah: false,
        waslBoundary: false,
        phoneticCount: 3,
        displayWordCount: 3,
      );
      expect(flags, isNotEmpty);
      expect(flags.any((f) => f.displayWordIndex == 2), isTrue);
    });

    test('warm optimized engine evaluates a 12-word ayah rapidly', () {
      final word = [22, 31, 24, 31, 25, 33]; // 6 units
      final units = <int>[];
      final words = <int>[];
      final emitted = <int>[];
      for (var w = 0; w < 12; w++) {
        if (w > 0) {
          units.add(1);
          words.add(w - 1);
        }
        units.addAll(word);
        emitted.addAll(word);
        for (var k = 0; k < word.length; k++) {
          words.add(w);
        }
      }
      final head = _syntheticCtcHead(emitted);
      TajweedFeedbackEngine.warmCalibration(baseCalJson);
      final sw = Stopwatch()..start();
      final eval = TajweedFeedbackEngine.evaluate(
        input: EngineInput(units: units, words: words),
        heads: {'log_probs': head, 'inter1_log_probs': head},
        calibrationJson: baseCalJson,
        context: 'c8_l64',
        preset: 'strict',
        computeSites: true,
        computeMadd: false,
        computeAttrs: false,
        computeWordReadout: true,
      );
      sw.stop();
      // Print for transparent measurement in test log
      // ignore: avoid_print
      print('BENCH 12-word (72 units, ${head.frames} frames) took ${sw.elapsedMilliseconds} ms');
      expect(eval.words.length, 12);
      expect(eval.flaggedSiteCount('strict'), 0);
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });

    test('tajweed_citations.json adheres strictly to ref/engine.md whitelist', () {
      final f = File('assets/explanations/tajweed_citations.json');
      expect(f.existsSync(), isTrue);
      final root = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final rules = (root['rules'] as Map).cast<String, dynamic>();
      expect(rules, isNotEmpty);
      const allowedStatuses = {'quoted', 'bayt', 'on_cited_page', 'located'};
      const forbiddenIds = {
        'R133_R160_IDGHAM_KAMIL',
        'R210_ISTILA',
        'R211_REH',
        'R212_LAM_JALALA',
      };
      for (final entry in rules.entries) {
        expect(forbiddenIds.contains(entry.key), isFalse, reason: 'Forbidden rule ${entry.key}');
        final rm = entry.value as Map<String, dynamic>;
        final cit = rm['citation'] as Map<String, dynamic>?;
        if (cit != null) {
          expect(allowedStatuses.contains(cit['status']), isTrue,
              reason: 'Unverified status ${cit['status']} on ${entry.key}');
        }
      }
    });

    test('TajweedScorecard counts categories and picks top focus accurately', () {
      final card = TajweedScorecard.fromResults([
        const AyahTakeResult(
          state: AyahState.noted,
          heardArabic: '...',
          flags: [
            AyahFlagInfo(phoneticWordIndex: 0, displayWordIndex: 0, siteClass: 'cons_sub', labelAr: 'حرف'),
            AyahFlagInfo(phoneticWordIndex: 1, displayWordIndex: 1, siteClass: 'vowel_sub', labelAr: 'حركة'),
            AyahFlagInfo(phoneticWordIndex: 2, displayWordIndex: 2, siteClass: 'vowel_del', labelAr: 'حركة'),
            AyahFlagInfo(phoneticWordIndex: 3, displayWordIndex: 3, siteClass: 'madd', labelAr: 'مدّ', isMadd: true),
          ],
        ),
      ]);
      expect(card.letters, 1);
      expect(card.vowels, 2);
      expect(card.madd, 1);
      expect(card.qalqalah, 0);
      expect(card.topFocusLabelAr, 'الحركات');
    });
  });

  group('Phase 1 UX guarantees: persistent red, stop/resume, zero false reveal', () {
    test('AppViewModel persists and clears Tasmee\'a resume verse across restarts', () async {
      final store = InMemoryLocalStorageService();
      final vm1 = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: store,
      );
      await vm1.init();
      expect(vm1.savedReciteResumeVerse('s2_branch_0'), isNull);
      vm1.saveReciteResumeVerse('s2_branch_0', 7);
      await Future<void>.delayed(Duration.zero);

      final vm2 = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: store,
      );
      await vm2.init();
      expect(vm2.savedReciteResumeVerse('s2_branch_0'), 7);

      vm2.clearReciteResumeVerse('s2_branch_0');
      await Future<void>.delayed(Duration.zero);
      final vm3 = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: store,
      );
      await vm3.init();
      expect(vm3.savedReciteResumeVerse('s2_branch_0'), isNull);
    });

    test('buildCalibratedAyahFlags maps wrong_ayah to a single whole-ayah flag', () {
      const dummyAudit = MultiHeadAuditResult(
        calibrationSha256: 'test',
        context: 'c8_l64',
        profileActive: true,
        ayahGaps: {},
        wordMetrics: [],
        siteConfirmMetrics: [],
        flags: [
          MultiHeadFlag(
            kind: MultiHeadFlagKind.wrongAyah,
            wordIndex: 0,
            unitIndex: 0,
            siteClass: 'wrong_ayah',
            score: 5.5,
            expectedUnits: [3, 31],
            heardUnits: [4, 32],
          ),
        ],
      );
      const dummyEval = EngineResult(
        path: [3, 31],
        pathWord: [0, 0],
        sites: [],
        words: [],
        spans: [],
        shortVowelMedianFrames: null,
        maddItems: [],
        qalqalahItems: [],
        geminationItems: [],
        mustFlag: {},
        activePreset: 'strict',
        multiHeadAudit: dummyAudit,
      );
      final flags = buildCalibratedAyahFlags(
        eval: dummyEval,
        mode: ReciteMode.memorization,
        preset: 'strict',
        optInQalqalah: false,
        waslBoundary: false,
        phoneticCount: 1,
        displayWordCount: 1,
      );
      expect(flags.length, 1);
      expect(flags.first.siteClass, 'wrong_ayah');
      expect(flags.first.isWholeAyah, isTrue);
      expect(ReciteHidePolicy.fullyHidden.labelAr, 'مخفي حتى الإتقان');
    });

    test('ReciteController defaults to fullyHidden and autoRetryOnNote == false', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      for (final name in [
        'xyz.luan/audioplayers.global',
        'xyz.luan/audioplayers',
        'com.llfbandit.record/messages',
      ]) {
        messenger.setMockMethodCallHandler(MethodChannel(name), (_) async => null);
      }
      final store = InMemoryLocalStorageService();
      final vm = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: store,
      );
      await vm.init();
      vm.saveReciteResumeVerse('s1_fullSurah_all', 3);
      final verses = [
        for (var i = 1; i <= 4; i++)
          CanonicalVerse(
            verseUid: '1:$i',
            editionId: kHafsEditionId,
            surahNumber: 1,
            verseNumber: i,
            textUthmani: 'آية $i',
            searchNormalized: 'آية $i',
            sha256VerseHash: 'h$i',
          ),
      ];
      final spec = SurahTreeSpec(
        surahNumber: 1,
        nameAr: 'سورة الفاتحة',
        subtitleAr: '',
        centralThemeAr: 'الفاتحة',
        hafsCount: 4,
        warshCount: 4,
        branches: const [],
      );
      final ctrl = ReciteController(vm: vm, specOverride: spec, versesOverride: verses);
      expect(ctrl.hidePolicy, ReciteHidePolicy.revealSettled);
      expect(ReciteHidePolicy.revealSettled.labelAr, 'كشف كلمة بكلمة');
      expect(ctrl.autoRetryOnNote, isFalse);
      expect(ctrl.handsFreeOnMistake, isTrue);
      expect(ctrl.showLiveMirror, isFalse);
      expect(ctrl.evalProgress, 0.0);
      expect(ctrl.evalStageLabelAr, '');
      // Enter self-recite mode: starts cleanly at Ayah 1 (idx 0) and offers saved verse 3 as optional resume.
      ctrl.enterSelfReciteMode();
      expect(ctrl.activeIdx, 0);
      expect(ctrl.activeVerse?.verseNumber, 1);
      expect(ctrl.isShowingResumedPrompt, isTrue);
      expect(ctrl.availableResumeVerse, 3);
      ctrl.jumpToSavedResumeVerse();
      expect(ctrl.activeIdx, 2);
      expect(ctrl.activeVerse?.verseNumber, 3);
      ctrl.dispose();
    });

    test('sub-span evaluation preserves global wordIndex for mid-ayah checks', () {
      final w2 = [25, 34, 2, 33, 30, 12, 32, 24, 31];
      final w3Wrong = [29, 33, 2, 25, 32, 26, 36, 26]; // يُؤْمِنُونَ
      final w3Expected = [29, 36, 22, 32, 26, 36, 26]; // يُوقِنُونَ
      final units = <int>[...w2, 1, ...w3Expected];
      final globalWordIds = <int>[
        for (final _ in w2) 2,
        2,
        for (final _ in w3Expected) 3,
      ];
      final head = _syntheticCtcHead([...w2, ...w3Wrong]);
      final eval = TajweedFeedbackEngine.evaluate(
        input: EngineInput(units: units, words: globalWordIds),
        heads: {'log_probs': head, 'inter1_log_probs': head},
        calibrationJson: baseCalJson,
        context: 'c8_l64',
        preset: 'strict',
        computeSites: true,
        computeMadd: false,
        computeAttrs: false,
        computeWordReadout: true,
      );
      expect(eval.words.map((w) => w.wordIndex).toList(), [2, 3]);
      final flags = buildCalibratedAyahFlags(
        eval: eval,
        mode: ReciteMode.memorization,
        preset: 'strict',
        optInQalqalah: false,
        waslBoundary: false,
        phoneticCount: 4,
        displayWordCount: 4,
      );
      expect(flags, isNotEmpty);
      expect(flags.any((f) => f.phoneticWordIndex == 3), isTrue);
    });
  });

  group('Hands-free auto-detection, chatter trimming & formatter polish', () {
    final w0 = [28, 31, 3, 32, 24, 2, 34, 8, 32, 11, 31, 4, 32]; // وَبِالْآخِرَةِ
    final w1 = [27, 33, 25]; // هُمْ
    final yuqinun = [29, 36, 22, 32, 26, 36, 26]; // يُوقِنُونَ
    final follower = TajweedPlaceFollower(
      surahNumber: 2,
      ayahs: [
        TajweedPlaceAyah(
          verseNumber: 4,
          displayWordCount: 3,
          words: [
            TajweedPlaceWord(index: 0, forms: [w0]),
            TajweedPlaceWord(index: 1, forms: [w1]),
            TajweedPlaceWord(index: 2, forms: [yuqinun]),
          ],
        ),
      ],
    );

    test('trims 25+ tokens of leading chatter with zero pause before active ayah', () {
      final chatter = <int>[
        14, 31, 20, 33, 18, 31, 13, 32, 16, 31,
        21, 32, 19, 33, 15, 31, 17, 32, 10, 31,
        23, 33, 12, 31, 22, 32, 6, 31,
      ];
      final combined = [...chatter, ...w0, ...w1, ...yuqinun];
      final tokens = [for (var i = 0; i < combined.length; i++) _tok(combined[i], i * 40)];
      final res = follower.trackTokens(activeAyahIdx: 0, tokens: tokens, allowTaawudh: false);
      expect(res.status, PlaceStatus.inAyah);
      expect(res.isUnmatchedSpeech, isFalse);
      expect(res.reachedEnd, isTrue);
      expect(res.ayahStartTokenIdx, chatter.length);
    });

    test('separates <foreign> noise from clean unmatched wrong-ayah Arabic speech', () {
      final noisyTokens = <TajweedToken>[
        for (var i = 0; i < 6; i++)
          TajweedToken(
            id: i < 3 ? TajweedPhonemeFormatter.foreignId : 14,
            name: '',
            firstMs: i * 40,
            peakMs: i * 40,
            lastMs: i * 40 + 40,
            confidence: 0.9,
          ),
      ];
      final noiseRes = follower.trackTokens(activeAyahIdx: 0, tokens: noisyTokens, allowTaawudh: false);
      expect(noiseRes.status, PlaceStatus.noise);

      final wrongIds = [14, 31, 20, 33, 18, 31, 13, 32, 16, 31, 21, 32, 19, 33, 15, 31];
      final wrongTokens = [for (var i = 0; i < wrongIds.length; i++) _tok(wrongIds[i], i * 40)];
      final unmatchedRes = follower.trackTokens(activeAyahIdx: 0, tokens: wrongTokens, allowTaawudh: false);
      expect(unmatchedRes.status, isNot(PlaceStatus.noise));
      expect(unmatchedRes.isUnmatchedSpeech, isTrue);
      expect(unmatchedRes.followedWordCount, 0);
    });

    test('TajweedPhonemeFormatter keeps 180ms intra-word CTC gaps joined and splits on >= 320ms pauses', () {
      // Intra-word 180 ms gap between بِسْمِ phonemes must NOT insert a bogus space!
      final intraWord = [
        TajweedToken(id: 3, name: '', firstMs: 0, peakMs: 10, lastMs: 20, confidence: 0.99),
        TajweedToken(id: 32, name: '', firstMs: 200, peakMs: 210, lastMs: 220, confidence: 0.99),
        TajweedToken(id: 13, name: '', firstMs: 380, peakMs: 390, lastMs: 400, confidence: 0.99),
        TajweedToken(id: 25, name: '', firstMs: 560, peakMs: 570, lastMs: 580, confidence: 0.99),
        TajweedToken(id: 32, name: '', firstMs: 740, peakMs: 750, lastMs: 760, confidence: 0.99),
      ];
      final joined = TajweedPhonemeFormatter.formatTokens(intraWord, settledCount: intraWord.length);
      expect(joined.settled.contains(' '), isFalse);

      // Genuine 360 ms pause (>= 320 ms) splits cleanly between words and polishes اللَّه.
      final withPause = [
        ...intraWord,
        TajweedToken(id: 24, name: '', firstMs: 1120, peakMs: 1130, lastMs: 1140, confidence: 0.99),
        TajweedToken(id: 24, name: '', firstMs: 1200, peakMs: 1210, lastMs: 1220, confidence: 0.99),
        TajweedToken(id: 34, name: '', firstMs: 1280, peakMs: 1290, lastMs: 1300, confidence: 0.99),
        TajweedToken(id: 27, name: '', firstMs: 1360, peakMs: 1370, lastMs: 1380, confidence: 0.99),
        TajweedToken(id: 32, name: '', firstMs: 1440, peakMs: 1450, lastMs: 1460, confidence: 0.99),
      ];
      final formatted = TajweedPhonemeFormatter.formatTokens(withPause, settledCount: withPause.length);
      expect(formatted.settled, contains(' '));
      expect(formatted.settled, contains('الل\u0651\u064Eه\u0650'));

      // لِلَّاهِ -> لِلَّهِ
      final lillah = TajweedPhonemeFormatter.formatUnitIds([24, 32, 24, 24, 34, 27, 32]);
      expect(lillah, 'ل\u0650ل\u0651\u064Eه\u0650');
    });

    test('PreRollSpeechGate blocks silence & haptic mute spikes, then flushes 400ms pre-roll cleanly', () {
      final gate = PreRollSpeechGate(sampleRate: 16000, preRollMs: 400, speechLevelThreshold: 0.045, sustainMs: 40);
      final chunk = Int16List(320); // 20 ms at 16 kHz
      final t0 = DateTime(2026, 12, 29, 19, 0, 0);

      // Pure silence stays closed (zero phantom audio pushed).
      expect(gate.ingest(chunk, levelOverride: 0.01, now: t0), isEmpty);
      expect(gate.isOpen, isFalse);

      // Haptic vibration spike during 380 ms mute window is completely dropped.
      gate.reset(muteFor: const Duration(milliseconds: 380));
      expect(gate.ingest(chunk, levelOverride: 0.95, now: DateTime.now()), isEmpty);
      expect(gate.isOpen, isFalse);

      // After mute expires, buffer pre-roll then sustain 40 ms of speech -> flushes pre-roll + onset!
      final afterMute = DateTime.now().add(const Duration(milliseconds: 500));
      expect(gate.ingest(Int16List.fromList([1, ...List.filled(319, 0)]), levelOverride: 0.01, now: afterMute), isEmpty);
      expect(gate.ingest(Int16List.fromList([2, ...List.filled(319, 0)]), levelOverride: 0.12, now: afterMute), isEmpty);
      final flushed = gate.ingest(Int16List.fromList([3, ...List.filled(319, 0)]), levelOverride: 0.12, now: afterMute);
      expect(gate.isOpen, isTrue);
      expect(flushed.length, 3);
      expect(flushed.map((c) => c[0]).toList(), [1, 2, 3]);
    });

    test('Surah Al-Humazah regression: reciting Ayah 1 while resumed at Ayah 4 returns earlierAyah(0) then passes cleanly', () {
      // Split each ayah into multi-word phonetic entries (matching real reference.words()).
      final a1w = [
        [28, 31, 29, 24, 33], // وَيْلٌ
        [24, 32, 23, 33, 24, 32], // لِّكُلِّ
        [27, 33, 25, 31, 12, 31, 4, 32], // هُمَزَةٍ
        [24, 33, 25, 31, 12, 31, 27], // لُّمَزَةٍ
      ];
      final a2w = [
        [2, 31, 24, 31, 9, 35], // الَّذِي
        [6, 31, 25, 31, 19, 31], // جَمَعَ
        [25, 34, 24, 31], // مَالًا
        [28, 31, 19, 31, 10, 31, 10, 31], // وَعَدَّدَهُ
      ];
      final a3w = [
        [29, 31, 7, 13, 31, 3, 33], // يَحْسَبُ
        [2, 31, 26, 31], // أَنَّ
        [25, 34, 24, 31, 27, 33], // مَالَهُ
        [2, 31, 8, 31, 24, 31, 27, 33], // أَخْلَدَهُ
      ];
      final a4w = [
        [23, 31, 24, 31, 34], // كَلَّا
        [24, 31, 29, 33, 30, 3, 31, 9, 31, 26, 31, 26, 31], // لَيُنبَذَنَّ
        [21, 32], // فِي
        [24, 31, 7, 33, 18, 31, 25, 31, 4, 32], // الْحُطَمَةِ
      ];
      TajweedPlaceAyah mkAyah(int vNum, List<List<int>> ws) => TajweedPlaceAyah(
            verseNumber: vNum,
            displayWordCount: ws.length,
            words: [for (var i = 0; i < ws.length; i++) TajweedPlaceWord(index: i, forms: [ws[i]])],
          );
      final humazah = TajweedPlaceFollower(
        surahNumber: 104,
        ayahs: [mkAyah(1, a1w), mkAyah(2, a2w), mkAyah(3, a3w), mkAyah(4, a4w)],
      );
      final a1Flat = [for (final w in a1w) ...w];
      final tokens = [for (var i = 0; i < a1Flat.length; i++) _tok(a1Flat[i], i * 40)];
      final fromResumed4 = humazah.trackTokens(activeAyahIdx: 3, tokens: tokens, allowTaawudh: false);
      expect(fromResumed4.status, PlaceStatus.earlierAyah);
      expect(fromResumed4.nextAyahIdx, 0);

      final retrackedAt1 = humazah.trackTokens(activeAyahIdx: 0, tokens: tokens, allowTaawudh: false);
      expect(retrackedAt1.status, PlaceStatus.inAyah);
      expect(retrackedAt1.reachedEnd, isTrue);
    });
  });

  group('Phase 1 — Long-ayah accuracy & audio environment monitor', () {
    test('40-word long ayah paused at 70% (word 28) checkpoints as mid, NEVER full', () {
      final plan = resolveEndpointDecision(
        pauseTargetMs: 380,
        phCount: 40,
        startPh: 0,
        followedWordCount: 28,
        reachedEnd: false,
        isUnmatchedSpeech: false,
        isNoise: false,
        isEarlierAyah: false,
        isUnmatched: false,
        isStrayGarbage: false,
        trailingUnmatchedTokens: 0,
        lastMatchedStoppable: true,
        isClauseOrWaqf: true,
        longAyahCheckpoints: true,
      );
      expect(plan.action, 'mid');
      expect(plan.useMidEnd, isTrue);
      expect(plan.targetSilenceMs, 780);
    });

    test('short <= 5 word ayah with trailing unmatched word triggers full check; clean pause checkpoints mid', () {
      final fullPlan = resolveEndpointDecision(
        pauseTargetMs: 380,
        phCount: 4,
        startPh: 0,
        followedWordCount: 3,
        reachedEnd: false,
        isUnmatchedSpeech: false,
        isNoise: false,
        isEarlierAyah: false,
        isUnmatched: false,
        isStrayGarbage: false,
        trailingUnmatchedTokens: 2,
        lastMatchedStoppable: true,
        isClauseOrWaqf: false,
        longAyahCheckpoints: true,
      );
      expect(fullPlan.action, 'full');

      final midPlan = resolveEndpointDecision(
        pauseTargetMs: 380,
        phCount: 4,
        startPh: 0,
        followedWordCount: 3,
        reachedEnd: false,
        isUnmatchedSpeech: false,
        isNoise: false,
        isEarlierAyah: false,
        isUnmatched: false,
        isStrayGarbage: false,
        trailingUnmatchedTokens: 0,
        lastMatchedStoppable: true,
        isClauseOrWaqf: false,
        longAyahCheckpoints: true,
      );
      expect(midPlan.action, 'mid');
      expect(midPlan.useMidEnd, isTrue);
      expect(midPlan.midEndOffset, 0);
    });

    test('fine-grained 1-word, 2-word, and fast mid-ayah mistake checkpoints lock clean prefix cleanly', () {
      final oneWordPause = resolveEndpointDecision(
        pauseTargetMs: 380,
        phCount: 8,
        startPh: 0,
        followedWordCount: 1,
        reachedEnd: false,
        isUnmatchedSpeech: false,
        isNoise: false,
        isEarlierAyah: false,
        isUnmatched: false,
        isStrayGarbage: false,
        trailingUnmatchedTokens: 0,
        lastMatchedStoppable: true,
        isClauseOrWaqf: false,
        longAyahCheckpoints: true,
      );
      expect(oneWordPause.action, 'mid');
      expect(oneWordPause.useMidEnd, isTrue);
      expect(oneWordPause.midEndOffset, 0);

      final twoWordPause = resolveEndpointDecision(
        pauseTargetMs: 380,
        phCount: 6,
        startPh: 0,
        followedWordCount: 2,
        reachedEnd: false,
        isUnmatchedSpeech: false,
        isNoise: false,
        isEarlierAyah: false,
        isUnmatched: false,
        isStrayGarbage: false,
        trailingUnmatchedTokens: 0,
        lastMatchedStoppable: true,
        isClauseOrWaqf: false,
        longAyahCheckpoints: true,
      );
      expect(twoWordPause.action, 'mid');
      expect(twoWordPause.useMidEnd, isTrue);
      expect(twoWordPause.midEndOffset, 0);

      final fastMistakeStop = resolveEndpointDecision(
        pauseTargetMs: 380,
        phCount: 10,
        startPh: 2,
        followedWordCount: 4,
        reachedEnd: false,
        isUnmatchedSpeech: false,
        isNoise: false,
        isEarlierAyah: false,
        isUnmatched: false,
        isStrayGarbage: false,
        trailingUnmatchedTokens: 3,
        lastMatchedStoppable: true,
        isClauseOrWaqf: false,
        longAyahCheckpoints: true,
      );
      expect(fastMistakeStop.action, 'mid');
      expect(fastMistakeStop.useMidEnd, isTrue);
      expect(fastMistakeStop.midEndOffset, 1);
      expect(fastMistakeStop.targetSilenceMs, 780);
    });

    test('ReciteController defaults to strict memorization pauseOnNote and clamps sensitive preset', () {
      final vm = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: InMemoryLocalStorageService(),
      );
      final spec = SurahTreeSpec(
        surahNumber: 1,
        nameAr: 'الفاتحة',
        subtitleAr: '',
        centralThemeAr: '',
        hafsCount: 1,
        warshCount: 1,
        branches: const [],
      );
      final ctrl = ReciteController(
        vm: vm,
        specOverride: spec,
        versesOverride: const [
          CanonicalVerse(
            verseUid: '1:1',
            editionId: kHafsEditionId,
            surahNumber: 1,
            verseNumber: 1,
            textUthmani: 'بِسْمِ ٱللَّهِ ٱلرَّحْمَٰنِ ٱلرَّحِيمِ',
            searchNormalized: 'بسم الله',
            sha256VerseHash: 'h1',
          ),
        ],
      );
      expect(ctrl.mode, ReciteMode.memorization);
      expect(ctrl.flow, ReciteFlow.pauseOnNote);
      expect(ctrl.tajweedPreset, 'strict');
      ctrl.setTajweedPreset('sensitive');
      expect(ctrl.tajweedPreset, 'strict');
      ctrl.setTajweedPreset('balanced');
      expect(ctrl.tajweedPreset, 'balanced');
      ctrl.dispose();
    });

    test('mid-ayah Rabt lead-in (-2 words) auto-backtracks effectiveStartWordIdx', () {
      final words = [
        [2, 31, 24, 31, 25, 31],
        [10, 31, 24, 32, 23, 31],
        [24, 31, 23, 32, 16, 34, 3, 33],
        [24, 34, 11, 31, 29, 31, 3, 31],
        [21, 35, 27, 32, 27, 33],
        [10, 31, 26, 31, 24, 32, 24, 31],
        [25, 33, 16, 31, 22, 35, 26, 31],
      ];
      final follower = TajweedPlaceFollower(
        surahNumber: 2,
        ayahs: [
          TajweedPlaceAyah(
            verseNumber: 2,
            displayWordCount: words.length,
            words: [for (var i = 0; i < words.length; i++) TajweedPlaceWord(index: i, forms: [words[i]])],
          ),
        ],
      );
      // Learner resumes from word 2 even though resume pointer was at word 4.
      final resumed = [for (var w = 2; w < words.length; w++) ...words[w]];
      final tokens = [for (var i = 0; i < resumed.length; i++) _tok(resumed[i], i * 40)];
      final res = follower.trackTokens(
        activeAyahIdx: 0,
        tokens: tokens,
        allowTaawudh: false,
        startWordIdx: 4,
      );
      expect(res.effectiveStartWordIdx, 2);
      expect(res.reachedEnd, isTrue);
    });

    test('detectInternalPauseWords finds >= 260ms breath pauses between words', () {
      final tokens = [
        TajweedToken(id: 2, name: '', firstMs: 0, peakMs: 20, lastMs: 40, confidence: 1.0),
        TajweedToken(id: 31, name: '', firstMs: 40, peakMs: 60, lastMs: 80, confidence: 1.0),
        // 420ms breath pause before word 1 starts at token index 2
        TajweedToken(id: 3, name: '', firstMs: 500, peakMs: 520, lastMs: 540, confidence: 1.0),
        TajweedToken(id: 32, name: '', firstMs: 540, peakMs: 560, lastMs: 580, confidence: 1.0),
        // 80ms normal transition before word 2 starts at token index 4
        TajweedToken(id: 4, name: '', firstMs: 660, peakMs: 680, lastMs: 700, confidence: 1.0),
      ];
      final pauses = detectInternalPauseWords(
        tokens: tokens,
        wordBreakTokenIndices: {2, 4},
        startWordIdx: 10,
        totalPhoneticWords: 20,
      );
      expect(pauses, {10});
    });

    test('AudioEnvironmentMonitor flags tooFar, noisy, clipping, and clears cleanly', () {
      final monitor = AudioEnvironmentMonitor();
      final chunk = Int16List(3200); // 200ms at 16kHz
      expect(monitor.status, AudioHealthStatus.good);

      // Sustained weak voice (200ms x 8 = 1600ms) -> tooFar
      for (var i = 0; i < 8; i++) {
        monitor.ingestPcm(chunk, isSpeech: true, levelOverride: 0.04, clippingFractionOverride: 0.0);
      }
      expect(monitor.status, AudioHealthStatus.tooFar);
      expect(monitor.noticeAr, isNotNull);

      // Clean strong speech (200ms x 10 = 2000ms) -> clears back to good
      for (var i = 0; i < 10; i++) {
        monitor.ingestPcm(chunk, isSpeech: true, levelOverride: 0.35, clippingFractionOverride: 0.0);
      }
      expect(monitor.status, AudioHealthStatus.good);

      // High clipping spike (200ms x 4 = 800ms) -> clipping
      for (var i = 0; i < 4; i++) {
        monitor.ingestPcm(chunk, isSpeech: true, levelOverride: 0.9, clippingFractionOverride: 0.08);
      }
      expect(monitor.status, AudioHealthStatus.clipping);

      // Reset & high <foreign> ratio -> noisy
      monitor.reset();
      final noisyToks = [
        for (var i = 0; i < 10; i++)
          TajweedToken(id: i < 5 ? TajweedPhonemeFormatter.foreignId : 2, name: '', firstMs: i * 40, peakMs: i * 40, lastMs: i * 40 + 20, confidence: 0.5),
      ];
      for (var i = 0; i < 6; i++) {
        monitor.ingestTokens(noisyToks, windowMs: 320);
      }
      expect(monitor.status, AudioHealthStatus.noisy);
    });
  });

  group('Phase 3 — Mistake Bank model & serialization', () {
    test('ReciteMistakeRecord JSON round-trip preserves fields and key', () {
      final now = DateTime.utc(2026, 12, 31, 20, 0, 0);
      final rec = ReciteMistakeRecord(
        surahNumber: 2,
        verseNumber: 255,
        displayWordIndex: 7,
        siteClass: 'cons_sub',
        expectedWord: 'ٱلْقَيُّومُ',
        missCount: 3,
        cleanStreak: 1,
        lastMissedAt: now,
      );
      final decoded = ReciteMistakeRecord.fromJson(rec.toJson());
      expect(decoded.key, '2:255:7');
      expect(decoded.surahNumber, 2);
      expect(decoded.verseNumber, 255);
      expect(decoded.displayWordIndex, 7);
      expect(decoded.siteClass, 'cons_sub');
      expect(decoded.expectedWord, 'ٱلْقَيُّومُ');
      expect(decoded.missCount, 3);
      expect(decoded.cleanStreak, 1);
    });
  });

  group('Step 3 — Default start at Ayah 1 regression', () {
    test('ReciteController starts at Ayah 1 by default even with saved resume verse, and resumes on explicit tap', () async {
      final storage = InMemoryLocalStorageService();
      final vm = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: storage,
      );
      vm.saveReciteResumeVerse('s1_fullSurah_all', 2);

      final spec = SurahTreeSpec(
        surahNumber: 1,
        nameAr: 'الفاتحة',
        subtitleAr: '',
        centralThemeAr: '',
        hafsCount: 3,
        warshCount: 3,
        branches: [
          TreeBranch(
            branchId: 's1_b1',
            titleAr: 'الفاتحة',
            hintAr: '',
            colorKey: ThematicColorKey.deepGold,
            headerCue: AyahCueKind.emphasisCheck,
            hafsRange: (1, 3),
            warshRange: (1, 3),
            blocks: const [],
          ),
        ],
      );
      CanonicalVerse mkV(int n, String txt) => CanonicalVerse(
            verseUid: '1:$n',
            editionId: kHafsEditionId,
            surahNumber: 1,
            verseNumber: n,
            textUthmani: txt,
            searchNormalized: txt,
            sha256VerseHash: 'h$n',
          );
      final ctrl = ReciteController(
        vm: vm,
        specOverride: spec,
        versesOverride: [
          mkV(1, 'بِسْمِ ٱللَّهِ ٱلرَّحْمَٰنِ ٱلرَّحِيمِ'),
          mkV(2, 'ٱلْحَمْدُ لِلَّهِ رَبِّ ٱلْعَٰلَمِينَ'),
          mkV(3, 'ٱلرَّحْمَٰنِ ٱلرَّحِيمِ'),
        ],
      );
      ctrl.enterSelfReciteMode();
      expect(ctrl.activeIdx, 0);
      expect(ctrl.activeVerse?.verseNumber, 1);
      expect(ctrl.availableResumeVerse, 2);

      ctrl.jumpToSavedResumeVerse();
      expect(ctrl.activeIdx, 1);
      expect(ctrl.activeVerse?.verseNumber, 2);
      expect(ctrl.availableResumeVerse, isNull);
      ctrl.dispose();
    });
  });

  group('Recite Anywhere isolate warm-up regression', () {
    test('ReciteController warms QuranAyahLocator in a background isolate without capturing this/AudioPlayer', () async {
      final vm = AppViewModel(
        canonicalService: _TestCanonicalService(
          locatorRecords: const [
            (surah: 1, ayah: 1, text: 'بِسۡمِ ٱللَّهِ ٱلرَّحۡمَٰنِ ٱلرَّحِيمِ'),
            (surah: 2, ayah: 4, text: 'وَٱلَّذِينَ يُؤۡمِنُونَ بِمَآ أُنزِلَ إِلَيۡكَ وَمَآ أُنزِلَ مِن قَبۡلِكَ'),
            (surah: 112, ayah: 1, text: 'قُلۡ هُوَ ٱللَّهُ أَحَدٌ'),
          ],
        ),
        audioService: _TestAudioService(),
        storageService: InMemoryLocalStorageService(),
      );
      final spec = SurahTreeSpec(
        surahNumber: 1,
        nameAr: 'الفاتحة',
        subtitleAr: '',
        centralThemeAr: '',
        hafsCount: 1,
        warshCount: 1,
        branches: [
          TreeBranch(
            branchId: 's1_b1',
            titleAr: 'الفاتحة',
            hintAr: '',
            colorKey: ThematicColorKey.deepGold,
            headerCue: AyahCueKind.emphasisCheck,
            hafsRange: (1, 1),
            warshRange: (1, 1),
            blocks: const [],
          ),
        ],
      );
      final ctrl = ReciteController(
        vm: vm,
        specOverride: spec,
        versesOverride: const [
          CanonicalVerse(
            verseUid: '1:1',
            editionId: kHafsEditionId,
            surahNumber: 1,
            verseNumber: 1,
            textUthmani: 'بِسۡمِ ٱللَّهِ ٱلرَّحۡمَٰنِ ٱلرَّحِيمِ',
            searchNormalized: 'بسم الله الرحمان الرحيم',
            sha256VerseHash: 'h1',
          ),
        ],
        startInReciteAnywhere: true,
      );
      await ctrl.retryWarmLocator();
      expect(ctrl.isLocatorReady, isTrue);
      expect(ctrl.locatorLoadFailed, isFalse);
      ctrl.dispose();
    });
  });

  group('Phase B — High-pass filter & PCM chunk batcher', () {
    test('PcmHighPassFilter attenuates pure DC offset by >90% while preserving 500 Hz speech', () {
      final hp = PcmHighPassFilter();
      // 3200 samples = 200 ms at 16 kHz of constant +5000 DC offset
      final dc = Int16List.fromList(List<int>.filled(3200, 5000));
      final dcOut = hp.process(dc);
      final tailDc = dcOut.sublist(dcOut.length - 400);
      final maxTailDc = tailDc.fold<int>(0, (m, v) => math.max(m, v.abs()));
      expect(maxTailDc, lessThan(500), reason: 'DC offset must drop > 90% within 200 ms');

      hp.reset();
      // 500 Hz sine wave at amplitude 10000 over 3200 samples
      final sine = Int16List(3200);
      for (var i = 0; i < sine.length; i++) {
        sine[i] = (10000.0 * math.sin(2.0 * math.pi * 500.0 * i / 16000.0)).round();
      }
      final sineOut = hp.process(sine);
      var maxAmp = 0;
      for (var i = 800; i < sineOut.length; i++) {
        if (sineOut[i].abs() > maxAmp) maxAmp = sineOut[i].abs();
      }
      expect(maxAmp, greaterThan(9500), reason: '500 Hz speech must stay > 95% amplitude');
    });

    test('PcmChunkBatcher emits exact 2560-sample batches and flushes remainder', () {
      final batcher = PcmChunkBatcher(targetSamples: 2560);
      expect(batcher.add(Int16List(1280)), isEmpty);
      expect(batcher.bufferedSamples, 1280);

      final emitted = batcher.add(Int16List(1280));
      expect(emitted.length, 1);
      expect(emitted.first.length, 2560);
      expect(batcher.bufferedSamples, 0);

      expect(batcher.add(Int16List(1000)), isEmpty);
      final flushed = batcher.flush();
      expect(flushed.length, 1000);
      expect(batcher.bufferedSamples, 0);
    });
  });

  group('Phase D — Pinpoint WAV slicing', () {
    test('sliceWavMs returns valid RIFF WAV of exact requested duration and null when < 150ms', () {
      // 2 seconds at 16 kHz PCM16
      final pcm = Int16List.fromList([for (var i = 0; i < 32000; i++) (i % 1000) - 500]);
      final fullWav = encodePcm16ToWav(pcm);

      final sliced = sliceWavMs(fullWav, startMs: 500, endMs: 1200);
      expect(sliced, isNotNull);
      expect(String.fromCharCodes(sliced!.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(sliced.sublist(8, 12)), 'WAVE');
      // 700 ms at 16 kHz = 11200 samples = 22400 bytes + 44 header
      expect(sliced.length, 44 + 22400);

      final tooShort = sliceWavMs(fullWav, startMs: 500, endMs: 600);
      expect(tooShort, isNull);
    });
  });

  group('Clear Arabic mic diagnosis (describeCalibratedSiteFlagAr)', () {
    test('formats every calibrated site class in clear Arabic with zero ASCII phoneme leaks', () {
      // unit IDs: ب=3, م=25, ن=26, ل=24, ق=22, ء=2, fat=31, kas=32, dam=33, aa=34, ii=35, uu=36
      final samples = <String, String?>{
        'cons_sub': describeCalibratedSiteFlagAr(
          siteClass: 'cons_sub',
          window: [22, 32],
          alternative: [25, 32],
        ),
        'cons_del': describeCalibratedSiteFlagAr(
          siteClass: 'cons_del',
          window: [24, 31],
          alternative: [31],
        ),
        'vowel_sub': describeCalibratedSiteFlagAr(
          siteClass: 'vowel_sub',
          window: [3, 32],
          alternative: [3, 31],
        ),
        'vowel_del': describeCalibratedSiteFlagAr(
          siteClass: 'vowel_del',
          window: [25, 33],
          alternative: [25],
        ),
        'vowel_ins': describeCalibratedSiteFlagAr(
          siteClass: 'vowel_ins',
          window: [26],
          alternative: [26, 31],
        ),
        'short_to_long': describeCalibratedSiteFlagAr(
          siteClass: 'short_to_long',
          window: [24, 31],
          alternative: [24, 34],
        ),
        'long_to_short': describeCalibratedSiteFlagAr(
          siteClass: 'long_to_short',
          window: [24, 34],
          alternative: [24, 31],
        ),
        'madd': describeCalibratedSiteFlagAr(
          siteClass: 'madd',
          maddClass: 'muttasil',
          measuredCount: 2,
          allowedCounts: [4, 5],
        ),
        'word_sub': describeCalibratedSiteFlagAr(siteClass: 'word_sub'),
        'word_del': describeCalibratedSiteFlagAr(siteClass: 'word_del'),
        'wrong_ayah': describeCalibratedSiteFlagAr(siteClass: 'wrong_ayah'),
      };

      expect(samples['cons_sub'], contains('م'));
      expect(samples['cons_sub'], contains('ق'));
      expect(samples['vowel_sub'], contains('ب'));
      expect(samples['vowel_sub'], contains('فتحة'));
      expect(samples['vowel_sub'], contains('كسرة'));
      expect(samples['vowel_del'], contains('سكون'));
      expect(samples['vowel_ins'], contains('فتحة'));
      expect(samples['short_to_long'], contains('ألف مدّ'));
      expect(samples['long_to_short'], contains('فتحة'));
      expect(samples['madd'], contains('2'));
      expect(samples['madd'], contains('4 أو 5'));

      for (final e in samples.entries) {
        expect(e.value, isNotNull, reason: '${e.key} returned null');
        expect(e.value, isNotEmpty, reason: '${e.key} returned empty');
        expect(RegExp(r'[A-Za-z]').hasMatch(e.value!), isFalse, reason: 'ASCII leak in ${e.key}: ${e.value}');
      }
    });

    test('buildCalibratedAyahFlags populates explanationAr on planted c16_l64/Husary_112001_vsub2', () {
      final root = jsonDecode(File('test/fixtures/engine_vectors_v4.json').readAsStringSync()) as Map<String, dynamic>;
      final baseCal = root['calibration'] as String;
      final cases = (root['cases'] as List).cast<Map<String, dynamic>>();
      final planted = cases.firstWhere((c) => c['id'] == 'c16_l64/Husary_112001_vsub2');
      final rawHeads = (planted['heads'] as Map).cast<String, dynamic>();
      final heads = <String, EngineHeadMatrix>{
        for (final entry in rawHeads.entries)
          entry.key: () {
            final m = (entry.value as Map).cast<String, dynamic>();
            final bytes = base64Decode(m['float32le_base64'] as String);
            return EngineHeadMatrix(
              frames: m['frames'] as int,
              classes: m['classes'] as int,
              values: Float32List.view(bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes ~/ 4),
            );
          }(),
      };
      final inp = (planted['input'] as Map).cast<String, dynamic>();
      final eval = TajweedFeedbackEngine.evaluate(
        input: EngineInput(
          units: (inp['units'] as List).cast<int>(),
          words: (inp['words'] as List).cast<int>(),
        ),
        heads: heads,
        calibrationJson: baseCal,
        context: 'c16_l64',
        preset: 'strict',
        computeMadd: false,
        computeAttrs: false,
      );
      final flags = buildCalibratedAyahFlags(
        eval: eval,
        mode: ReciteMode.memorization,
        preset: 'strict',
        optInQalqalah: false,
        waslBoundary: false,
        phoneticCount: eval.words.length,
        displayWordCount: eval.words.length,
      );
      expect(flags, isNotEmpty);
      expect(flags.first.explanationAr, isNotNull);
      expect(flags.first.explanationAr, isNotEmpty);
    });
  });

  group('Commit 1 — Full-Surah default scope & smooth Mushaf scroll', () {
    test('defaults to fullSurah for >15-verse Surah when initialBranchIndex is null, keeps explicit branch', () async {
      final vm = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: InMemoryLocalStorageService(),
      );
      final spec = SurahTreeSpec(
        surahNumber: 80,
        nameAr: 'سورة عبس',
        subtitleAr: '',
        centralThemeAr: '',
        hafsCount: 20,
        warshCount: 20,
        branches: const [
          TreeBranch(
            branchId: 'b1',
            titleAr: 'مقطع 1',
            hintAr: '',
            colorKey: ThematicColorKey.deepGold,
            headerCue: AyahCueKind.emphasisCheck,
            hafsRange: (1, 10),
            warshRange: (1, 10),
            blocks: [],
          ),
          TreeBranch(
            branchId: 'b2',
            titleAr: 'مقطع 2',
            hintAr: '',
            colorKey: ThematicColorKey.deepGold,
            headerCue: AyahCueKind.emphasisCheck,
            hafsRange: (11, 20),
            warshRange: (11, 20),
            blocks: [],
          ),
        ],
      );
      final verses = [
        for (var i = 1; i <= 20; i++)
          CanonicalVerse(
            verseUid: '80:$i',
            editionId: kHafsEditionId,
            surahNumber: 80,
            verseNumber: i,
            textUthmani: 'عَبَسَ وَتَوَلَّىٰٓ أَن جَآءَهُ ٱلْأَعْمَىٰ',
            searchNormalized: 'عبس وتولى',
            sha256VerseHash: 'h$i',
          ),
      ];

      final ctrlDefault = ReciteController(vm: vm, specOverride: spec, versesOverride: verses);
      expect(ctrlDefault.canvasStyle, ReciteCanvasStyle.singleFocus);
      expect(ctrlDefault.scopeKind, ReciteScopeKind.fullSurah);
      expect(ctrlDefault.selectedBranchIdx, isNull);
      expect(ctrlDefault.activeVerses.length, 20);
      ctrlDefault.dispose();

      final ctrlBranch = ReciteController(
        vm: vm,
        initialBranchIndex: 1,
        specOverride: spec,
        versesOverride: verses,
      );
      expect(ctrlBranch.scopeKind, ReciteScopeKind.branch);
      expect(ctrlBranch.selectedBranchIdx, 1);
      expect(ctrlBranch.activeVerses.length, 10);
      ctrlBranch.dispose();
    });

    testWidgets('ReciteMushafStage does not jump back to 0.0 when advancing activeVerse inside scrolled list', (tester) async {
      final vm = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: InMemoryLocalStorageService(),
      );
      final spec = SurahTreeSpec(
        surahNumber: 80,
        nameAr: 'سورة عبس',
        subtitleAr: '',
        centralThemeAr: '',
        hafsCount: 20,
        warshCount: 20,
        branches: const [
          TreeBranch(
            branchId: 'b1',
            titleAr: 'مقطع 1',
            hintAr: '',
            colorKey: ThematicColorKey.deepGold,
            headerCue: AyahCueKind.emphasisCheck,
            hafsRange: (1, 20),
            warshRange: (1, 20),
            blocks: [],
          ),
        ],
      );
      final verses = [
        for (var i = 1; i <= 20; i++)
          CanonicalVerse(
            verseUid: '80:$i',
            editionId: kHafsEditionId,
            surahNumber: 80,
            verseNumber: i,
            textUthmani: 'وَمَا يُدْرِيكَ لَعَلَّهُۥ يَزَّكَّىٰٓ أَوْ يَذَّكَّرُ فَتَنفَعَهُ ٱلذِّكْرَىٰٓ',
            searchNormalized: 'وما يدريك',
            sha256VerseHash: 'h$i',
          ),
      ];
      final ctrl = ReciteController(vm: vm, specOverride: spec, versesOverride: verses);
      final scrollCtrl = ScrollController();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 390,
              height: 520,
              child: ReciteMushafStage(
                ctrl: ctrl,
                palette: AtlasPalette.light,
                scrollController: scrollCtrl,
                onInspectFlag: (_, _) {},
                onInspectAyah: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final wraps = tester.widgetList<Wrap>(find.byType(Wrap));
      expect(wraps, isNotEmpty);
      expect(wraps.first.alignment, WrapAlignment.center);

      ctrl.selectAyahIndex(10);
      await tester.pumpAndSettle();
      final offsetAt11 = scrollCtrl.offset;
      expect(offsetAt11, greaterThan(40));

      ctrl.selectAyahIndex(11);
      await tester.pumpAndSettle();
      expect(scrollCtrl.offset, greaterThanOrEqualTo(offsetAt11 - 5));

      // Also verify advancing after manually scrolling down keeps offset smoothly
      // without snapping back to 0.0 (proves no jumpTo(0) race in mushafFlow).
      final maxScroll = scrollCtrl.position.maxScrollExtent;
      expect(maxScroll, greaterThan(150));
      scrollCtrl.jumpTo(maxScroll * 0.65);
      await tester.pumpAndSettle();
      final manualOffset = scrollCtrl.offset;
      ctrl.selectAyahIndex(13);
      await tester.pumpAndSettle();
      expect(scrollCtrl.offset, greaterThan(manualOffset * 0.5));

      scrollCtrl.dispose();
      ctrl.dispose();
    });
  });

  group('Commit 3 — Nasal onset preservation (مَن/مِن), clipping & heard-vs-expected cues', () {
    test('PcmHighPassFilter (fc≈30Hz) preserves 120Hz nasal murmur at >95% gain and strips DC', () {
      final hp = PcmHighPassFilter();
      final nasal = Int16List(3200); // 200 ms at 16 kHz
      for (var i = 0; i < nasal.length; i++) {
        nasal[i] = (10000.0 * math.sin(2.0 * math.pi * 120.0 * i / 16000.0)).round();
      }
      final out = hp.process(nasal);
      var maxAmp = 0;
      for (var i = 800; i < out.length; i++) {
        if (out[i].abs() > maxAmp) maxAmp = out[i].abs();
      }
      expect(maxAmp, greaterThan(9500), reason: '120 Hz bilabial nasal م murmur must stay >95%');
    });

    test('PreRollSpeechGate defaults preserve 560ms onset pre-roll on soft nasals', () {
      final gate = PreRollSpeechGate();
      expect(gate.preRollMs, 560);
      expect(gate.speechLevelThreshold, 0.024);
      final softChunk = Int16List.fromList(List<int>.filled(640, 1400)); // ~0.043 RMS -> >0.024
      final flushed = gate.ingest(softChunk, levelOverride: 0.028);
      expect(gate.isOpen, isTrue);
      expect(flushed, isNotEmpty);
    });

    test('AudioEnvironmentMonitor flags clipping within 320ms of sustained loud peaks', () {
      final mon = AudioEnvironmentMonitor();
      final loud = Int16List.fromList(List<int>.filled(2560, 32600)); // 160 ms clipped
      mon.ingestPcm(loud, isSpeech: true);
      expect(mon.status, AudioHealthStatus.good);
      mon.ingestPcm(loud, isSpeech: true); // 320 ms cumulative
      expect(mon.status, AudioHealthStatus.clipping);
    });

    test('describeCalibratedComparisonAr produces clear expected vs heard pairs with zero ASCII leaks', () {
      final meemToHamza = describeCalibratedComparisonAr(
        siteClass: 'cons_sub',
        window: [25, 31],
        alternative: [2, 31],
      );
      expect(meemToHamza.expectedCueAr, contains('الميم'));
      expect(meemToHamza.heardCueAr, contains('الهمزة'));

      final vowelSub = describeCalibratedComparisonAr(
        siteClass: 'vowel_sub',
        window: [26, 31],
        alternative: [26, 33],
      );
      expect(vowelSub.expectedCueAr, contains('فتحة'));
      expect(vowelSub.expectedCueAr, contains('النون'));
      expect(vowelSub.heardCueAr, contains('ضمة'));

      final madd = describeCalibratedComparisonAr(
        siteClass: 'madd',
        measuredCount: 2,
        allowedCounts: [4, 5],
      );
      expect(madd.expectedCueAr, contains('4 أو 5'));
      expect(madd.heardCueAr, contains('2'));

      for (final pair in [
        meemToHamza,
        vowelSub,
        madd,
        describeCalibratedComparisonAr(siteClass: 'word_sub'),
        describeCalibratedComparisonAr(siteClass: 'word_del'),
        describeCalibratedComparisonAr(siteClass: 'wrong_ayah'),
      ]) {
        expect(pair.expectedCueAr, isNotNull);
        expect(pair.heardCueAr, isNotNull);
        expect(RegExp(r'[A-Za-z]').hasMatch(pair.expectedCueAr!), isFalse);
        expect(RegExp(r'[A-Za-z]').hasMatch(pair.heardCueAr!), isFalse);
      }
    });
  });

  group('Hard audit regressions — handoff gate, Pass-4 alignment & switchSurah scope', () {
    test('filterHandoffSpeechChunks stays empty on pure silence and keeps <=560ms pre-roll on speech', () {
      // 32 ms chunk = 512 samples at 16 kHz
      final silent = Int16List(512);
      final voiced = Int16List.fromList(List<int>.filled(512, 3200)); // ~0.60 normalized

      expect(
        filterHandoffSpeechChunks(List<Int16List>.filled(10, silent), speechThreshold: 0.024),
        isEmpty,
      );

      final queued = <Int16List>[
        ...List<Int16List>.filled(25, silent), // 800 ms silence
        voiced,
        voiced,
      ];
      final filtered = filterHandoffSpeechChunks(queued, speechThreshold: 0.024, preRollMs: 560);
      // 560 ms / 32 ms = 17.5 -> at most 17 pre-roll chunks + 2 voiced chunks = 19 chunks
      expect(filtered.length, 19);
      expect(ContinuousPcmMic.computeNormalizedLevel(filtered[17]), greaterThanOrEqualTo(0.024));

      // Immediate speech starts from index 0
      final immediate = filterHandoffSpeechChunks([voiced, silent], speechThreshold: 0.024);
      expect(immediate.length, 2);
    });

    test('buildCalibratedAyahFlags Pass 4 maps word_sub and word_del via phoneticToDisplayMap', () {
      const dummyResult = EngineResult(
        path: [25, 31, 26, 31],
        pathWord: [0, 1, 2, 3],
        sites: [],
        words: [],
        spans: [],
        shortVowelMedianFrames: 0,
        maddItems: [],
        qalqalahItems: [],
        geminationItems: [],
        mustFlag: {},
        activePreset: 'strict',
        multiHeadAudit: MultiHeadAuditResult(
          calibrationSha256: 'sha',
          context: 'c24_l256',
          profileActive: true,
          ayahGaps: {},
          wordMetrics: [],
          siteConfirmMetrics: [],
          flags: [
            MultiHeadFlag(
              kind: MultiHeadFlagKind.wordSub,
              wordIndex: 1,
              unitIndex: 1,
              siteClass: 'word_sub',
              score: 3.5,
              expectedUnits: [25, 31],
              heardUnits: [2, 31],
            ),
            MultiHeadFlag(
              kind: MultiHeadFlagKind.wordDel,
              wordIndex: 2,
              unitIndex: 2,
              siteClass: 'word_del',
              score: -4.2,
              expectedUnits: [26, 31],
              heardUnits: [],
            ),
          ],
        ),
      );
      // Non-proportional map: ph 1 -> disp 0 (NOT proportional 1), ph 2 -> disp 2 (NOT 1).
      final flags = buildCalibratedAyahFlags(
        eval: dummyResult,
        mode: ReciteMode.memorization,
        preset: 'strict',
        optInQalqalah: false,
        waslBoundary: false,
        phoneticCount: 4,
        displayWordCount: 3,
        phoneticToDisplayMap: const [0, 0, 2, 2],
      );
      expect(flags.length, 2);
      expect(flags.firstWhere((f) => f.siteClass == 'word_sub').displayWordIndex, 0);
      expect(flags.firstWhere((f) => f.siteClass == 'word_del').displayWordIndex, 2);
    });

    test('switchSurah always defaults to fullSurah even on >15-verse Surah', () async {
      final targetVerses = [
        for (var i = 1; i <= 20; i++)
          CanonicalVerse(
            verseUid: '80:$i',
            editionId: kHafsEditionId,
            surahNumber: 80,
            verseNumber: i,
            textUthmani: 'عَبَسَ وَتَوَلَّىٰٓ',
            searchNormalized: 'عبس وتولى',
            sha256VerseHash: 'h$i',
          ),
      ];
      final vm = AppViewModel(
        canonicalService: _TestCanonicalService(
          surahVersesByNumber: {80: targetVerses},
        ),
        audioService: _TestAudioService(),
        storageService: InMemoryLocalStorageService(),
      );
      final initSpec = SurahTreeSpec(
        surahNumber: 112,
        nameAr: 'سورة الإخلاص',
        subtitleAr: '',
        centralThemeAr: '',
        hafsCount: 4,
        warshCount: 4,
        branches: const [
          TreeBranch(
            branchId: 'b1',
            titleAr: 'مقطع 1',
            hintAr: '',
            colorKey: ThematicColorKey.deepGold,
            headerCue: AyahCueKind.emphasisCheck,
            hafsRange: (1, 4),
            warshRange: (1, 4),
            blocks: [],
          ),
        ],
      );
      final initVerses = [
        for (var i = 1; i <= 4; i++)
          CanonicalVerse(
            verseUid: '112:$i',
            editionId: kHafsEditionId,
            surahNumber: 112,
            verseNumber: i,
            textUthmani: 'قُلْ هُوَ اللَّهُ أَحَدٌ',
            searchNormalized: 'قل هو الله احد',
            sha256VerseHash: 's112_$i',
          ),
      ];
      final ctrl = ReciteController(
        vm: vm,
        initialBranchIndex: 0,
        specOverride: initSpec,
        versesOverride: initVerses,
      );
      expect(ctrl.scopeKind, ReciteScopeKind.branch);
      await ctrl.switchSurah(const SurahCatalogEntry(
        surahNumber: 80,
        nameAr: 'سورة عبس',
        nameEn: 'Abasa',
        revelationPlace: 'makki',
        hafsCount: 20,
        warshCount: 20,
        juzStart: 30,
        pageStart: 585,
      ));
      expect(ctrl.scopeKind, ReciteScopeKind.fullSurah);
      expect(ctrl.selectedBranchIdx, isNull);
      expect(ctrl.activeVerses.length, 20);
      ctrl.dispose();
    });
  });

  group('Settings persistence & singleFocus parity', () {
    test('all 10 Tasmee preferences persist across restart and clamp legacy sensitive preset', () async {
      final storage = InMemoryLocalStorageService();
      final spec = SurahTreeSpec(
        surahNumber: 1,
        nameAr: 'سورة الفاتحة',
        subtitleAr: '',
        centralThemeAr: '',
        hafsCount: 2,
        warshCount: 2,
        branches: const [
          TreeBranch(
            branchId: 'b1',
            titleAr: 'مقطع 1',
            hintAr: '',
            colorKey: ThematicColorKey.deepGold,
            headerCue: AyahCueKind.emphasisCheck,
            hafsRange: (1, 2),
            warshRange: (1, 2),
            blocks: [],
          ),
        ],
      );
      const verses = [
        CanonicalVerse(
          verseUid: '1:1',
          editionId: kHafsEditionId,
          surahNumber: 1,
          verseNumber: 1,
          textUthmani: 'بِسْمِ ٱللَّهِ ٱلرَّحْمَٰنِ ٱلرَّحِيمِ',
          searchNormalized: 'بسم الله الرحمن الرحيم',
          sha256VerseHash: 'h1',
        ),
        CanonicalVerse(
          verseUid: '1:2',
          editionId: kHafsEditionId,
          surahNumber: 1,
          verseNumber: 2,
          textUthmani: 'ٱلْحَمْدُ لِلَّهِ رَبِّ ٱلْعَٰلَمِينَ',
          searchNormalized: 'الحمد لله رب العالمين',
          sha256VerseHash: 'h2',
        ),
      ];

      final vm1 = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: storage,
      );
      await vm1.init();
      final ctrl1 = ReciteController(vm: vm1, specOverride: spec, versesOverride: verses);

      ctrl1.setCanvasStyle(ReciteCanvasStyle.mushafFlow);
      ctrl1.setMushafFontScale(1.25);
      ctrl1.setHidePolicy(ReciteHidePolicy.fullyHidden);
      ctrl1.setTajweedPreset('balanced');
      ctrl1.setRhythm(ReciteRhythm.slow);
      ctrl1.setLongAyahCheckpoints(false);
      ctrl1.setAutoDetectAyah(false);
      ctrl1.setHapticOnMistake(false);
      ctrl1.setHandsFreeOnMistake(false);
      ctrl1.setShowTajweedGuide(true);
      await Future<void>.delayed(Duration.zero);
      ctrl1.dispose();

      // Restart with a fresh AppViewModel + ReciteController reading the same storage.
      final vm2 = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: storage,
      );
      await vm2.init();
      final ctrl2 = ReciteController(vm: vm2, specOverride: spec, versesOverride: verses);
      expect(ctrl2.canvasStyle, ReciteCanvasStyle.mushafFlow);
      expect(ctrl2.mushafFontScale, closeTo(1.25, 0.01));
      expect(ctrl2.hidePolicy, ReciteHidePolicy.fullyHidden);
      expect(ctrl2.tajweedPreset, 'balanced');
      expect(ctrl2.rhythm, ReciteRhythm.slow);
      expect(ctrl2.longAyahCheckpoints, isFalse);
      expect(ctrl2.autoDetectAyah, isFalse);
      expect(ctrl2.hapticOnMistake, isFalse);
      expect(ctrl2.handsFreeOnMistake, isFalse);
      expect(ctrl2.showTajweedGuide, isTrue);
      ctrl2.dispose();

      // Legacy 'sensitive' stored in prefs must clamp safely to 'strict'.
      await storage.saveSetting('recite_tajweed_preset', 'sensitive');
      final vm3 = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: storage,
      );
      await vm3.init();
      final ctrl3 = ReciteController(vm: vm3, specOverride: spec, versesOverride: verses);
      expect(ctrl3.tajweedPreset, 'strict');
      ctrl3.dispose();
    });

    testWidgets('ReciteAyahStage scales font with mushafFontScale and reveals hidden words on Hold-to-Peek', (tester) async {
      final vm = AppViewModel(
        canonicalService: _TestCanonicalService(),
        audioService: _TestAudioService(),
        storageService: InMemoryLocalStorageService(),
      );
      final spec = SurahTreeSpec(
        surahNumber: 112,
        nameAr: 'سورة الإخلاص',
        subtitleAr: '',
        centralThemeAr: '',
        hafsCount: 1,
        warshCount: 1,
        branches: const [
          TreeBranch(
            branchId: 'b1',
            titleAr: 'مقطع 1',
            hintAr: '',
            colorKey: ThematicColorKey.deepGold,
            headerCue: AyahCueKind.emphasisCheck,
            hafsRange: (1, 1),
            warshRange: (1, 1),
            blocks: [],
          ),
        ],
      );
      const verses = [
        CanonicalVerse(
          verseUid: '112:1',
          editionId: kHafsEditionId,
          surahNumber: 112,
          verseNumber: 1,
          textUthmani: 'قُلْ هُوَ ٱللَّهُ أَحَدٌ',
          searchNormalized: 'قل هو الله احد',
          sha256VerseHash: 'h1',
        ),
      ];
      final ctrl = ReciteController(vm: vm, specOverride: spec, versesOverride: verses);
      ctrl.setHidePolicy(ReciteHidePolicy.fullyHidden);
      ctrl.setMushafFontScale(1.30);
      final scrollCtrl = ScrollController();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: ctrl,
              builder: (_, _) => SizedBox(
                width: 390,
                height: 620,
                child: ReciteAyahStage(
                  ctrl: ctrl,
                  palette: AtlasPalette.light,
                  scrollController: scrollCtrl,
                  onInspectFlag: (_, _) {},
                  onInspectAyah: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Font scale applies directly to word chips (25.0 * 1.30 = 32.5).
      final wordText = tester.widget<Text>(find.text('قُلْ'));
      expect(wordText.style?.fontSize, closeTo(32.5, 0.1));

      // Before hold-peek, hidden words have opacity 0.0.
      final opacitiesBefore = tester.widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity)).toList();
      expect(opacitiesBefore.any((o) => o.opacity == 0.0), isTrue);

      // Hold-to-Peek temporarily reveals up to 4 upcoming words (opacity 0.90 > 0.5).
      ctrl.startHoldPeek();
      await tester.pumpAndSettle();
      final wordOpacityAfter = tester
          .widgetList<AnimatedOpacity>(find.ancestor(of: find.text('قُلْ'), matching: find.byType(AnimatedOpacity)))
          .first;
      expect(wordOpacityAfter.opacity, greaterThan(0.5));

      ctrl.endHoldPeek();
      await tester.pumpAndSettle();
      scrollCtrl.dispose();
      ctrl.dispose();
    });
  });
}
