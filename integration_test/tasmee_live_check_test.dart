import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:ayah_atlas/data/services/audio_playback_service.dart';
import 'package:ayah_atlas/data/services/canonical_asset_service.dart';
import 'package:ayah_atlas/data/services/local_storage_service.dart';
import 'package:ayah_atlas/data/services/tajweed_former_service.dart';
import 'package:ayah_atlas/data/services/word_timing_service.dart';
import 'package:ayah_atlas/domain/models/quran_models.dart';
import 'package:ayah_atlas/domain/use_cases/fsrs_and_recall.dart' show kHafsEditionId;
import 'package:ayah_atlas/domain/use_cases/quran_ayah_locator.dart';
import 'package:ayah_atlas/ui/core/theme.dart';
import 'package:ayah_atlas/ui/core/widgets/muqattaat_hub_badge.dart';
import 'package:ayah_atlas/ui/core/widgets/quran_motif_icon.dart' show AyahCueKind;
import 'package:ayah_atlas/ui/core/widgets/word_sync_text.dart';
import 'package:ayah_atlas/ui/features/app_shell/view_models/app_view_model.dart';
import 'package:ayah_atlas/ui/features/recite/recite_controller.dart';
import 'package:ayah_atlas/ui/features/recite/recite_models.dart';
import 'package:ayah_atlas/ui/features/recite/recite_mushaf_stage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

/// Real on-device end-to-end verification running directly on the connected phone:
/// 1. `client.diagnose()` confirms key accepted, model verified, and active context.
/// 2. Plays a bundled `model.sampleClips` clip (no mic needed) through CPU engine.
/// 3. Clean check (`1:1` vs `1:1`) -> **0 flags** (base + `TajweedMultiHeadAudit`).
/// 4. Wrong ayah check (`1:1` clip vs `112:1` units) -> **caught RED (`wrong_ayah`)**.
/// 5. Writes a padded WAV file and replays it via `AudioPlayer(DeviceFileSource)`.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Live on-device TajweedFormer V4 + multi-head audit + WAV replay check', (tester) async {
    final tf = TajweedFormerService.instance;
    final model = await tf.ensureModel();
    expect(model.calibration, isNotNull);
    expect(model.reference, isNotNull);

    final diag = await tf.diagnose();
    // ignore: avoid_print
    print('[LIVE] diag context=${diag?.context} model=${model.id}/${model.version} clips=${model.sampleClips.length}');
    expect(tf.isCalibrationReady, isTrue);
    expect(tf.isReferenceReady, isTrue);

    await tf.warmUpEngineWorker();

    expect(model.sampleClips, isNotEmpty);
    final clip = model.sampleClips.first;
    // ignore: avoid_print
    print('[LIVE] playing sample clip: $clip');

    final session = await tf.startSampleClip(
      clip,
      backend: TajweedSessionBackend.cpu,
      pace: TajweedPace.fast,
    );
    await session.chunks.drain<void>();
    final finishSw = Stopwatch()..start();
    final heads = await tf.finishSession(session);
    finishSw.stop();
    final decoded = heads.decoded();
    // ignore: avoid_print
    print('[LIVE] heard=${decoded.text} finish=${finishSw.elapsedMilliseconds}ms');
    expect(decoded.tokens, isNotEmpty);

    final isIkhlas = clip.name.contains('112001');
    final isFatihah3 = clip.name.contains('001003');
    final isIkhlas2 = clip.name.contains('112002');
    final surah = (isIkhlas || isIkhlas2) ? 112 : 1;
    final ayah = isFatihah3 ? 3 : (isIkhlas2 ? 2 : 1);

    final evalSw = Stopwatch()..start();
    final eval = await tf.evaluateAyahTake(
      heads: heads,
      surah: surah,
      ayah: ayah,
      preset: 'strict',
      computeSites: true,
      computeMadd: false,
      computeAttrs: false,
      computeWordReadout: true,
    );
    evalSw.stop();
    expect(eval, isNotNull);
    expect(eval!.multiHeadAudit?.profileActive, isTrue);

    final cleanFlags = buildCalibratedAyahFlags(
      eval: eval,
      mode: ReciteMode.memorization,
      preset: 'strict',
      optInQalqalah: false,
      waslBoundary: false,
      phoneticCount: eval.words.length,
      displayWordCount: eval.words.length,
    );
    // ignore: avoid_print
    print('[LIVE] clean $surah:$ayah eval=${evalSw.elapsedMilliseconds}ms flags=${cleanFlags.length} auditActive=${eval.multiHeadAudit?.profileActive}');
    expect(cleanFlags, isEmpty, reason: 'Clean bundled clip must produce 0 flags');

    // Wrong-ayah check: evaluate same clip against a completely different ayah!
    final wrongSurah = surah == 112 ? 1 : 112;
    final wrongEval = await tf.evaluateAyahTake(
      heads: heads,
      surah: wrongSurah,
      ayah: 1,
      preset: 'strict',
      computeSites: true,
      computeMadd: false,
      computeAttrs: false,
      computeWordReadout: true,
    );
    expect(wrongEval, isNotNull);
    final wrongFlags = buildCalibratedAyahFlags(
      eval: wrongEval!,
      mode: ReciteMode.memorization,
      preset: 'strict',
      optInQalqalah: false,
      waslBoundary: false,
      phoneticCount: wrongEval.words.length,
      displayWordCount: wrongEval.words.length,
    );
    // ignore: avoid_print
    print('[LIVE] wrong $surah:$ayah vs $wrongSurah:1 flags=${wrongFlags.map((f) => f.siteClass).toList()}');
    expect(wrongFlags, isNotEmpty, reason: 'Wrong ayah must be caught');
    expect(wrongFlags.any((f) => f.siteClass == 'wrong_ayah' && f.isWholeAyah), isTrue);

    // Sync WAV encode + real DeviceFileSource playback on Android hardware.
    final wavSw = Stopwatch()..start();
    final synthPcm = Int16List(16000);
    final wavBytes = encodePcm16ToWav(synthPcm);
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/mathani_live_check.wav');
    await f.writeAsBytes(wavBytes, flush: true);
    wavSw.stop();

    final player = AudioPlayer();
    try {
      await player.play(DeviceFileSource(f.path));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await player.stop();
    } finally {
      await player.dispose();
      if (f.existsSync()) await f.delete();
    }
    // ignore: avoid_print
    print('[LIVE] wav encode+write=${wavSw.elapsedMilliseconds}ms size=${wavBytes.length}B DeviceFileSource=OK');

    // Offline 6,236-ayah QuranAyahLocator check against real model.sampleClips tokens!
    final locSw = Stopwatch()..start();
    final canon = CanonicalAssetService();
    final records = await canon.loadHafsLocatorRecords(kHafsEditionId);
    final sqlMs = locSw.elapsedMilliseconds;
    final locator = await Isolate.run(() => buildQuranAyahLocatorFromRecords(records));
    locSw.stop();
    expect(locator.entryCount, 6236);
    final locRes = locator.locate(decoded.tokens, isPausedOrFinal: true);
    final topCand = locRes.candidates.isNotEmpty ? locRes.candidates.first : null;
    // ignore: avoid_print
    print(
      '[LIVE] locator entries=${locator.entryCount} sql=${sqlMs}ms total=${locSw.elapsedMilliseconds}ms '
      'target=$surah:$ayah lock=${locRes.isConfidentLock} '
      'top=${topCand == null ? "none" : "${topCand.surah}:${topCand.ayah}@${topCand.similarity.toStringAsFixed(3)}"} '
      'margin=${locRes.margin.toStringAsFixed(3)}',
    );
    expect(locRes.isConfidentLock, isTrue, reason: 'Real clip tokens must lock via 6,236-ayah locator');
    expect(locRes.exactMatch?.surah, surah);
    expect(locRes.exactMatch?.ayah, ayah);
  });

  testWidgets('On-device hard audit: all sample clips, DSP gate & Muqattaat/Mushaf UI', (tester) async {
    final tf = TajweedFormerService.instance;
    final model = await tf.ensureModel();
    final diag = await tf.diagnose();
    // ignore: avoid_print
    print('[HARD-AUDIT] context=${diag?.context} default=${model.defaultContext} clips=${model.sampleClips.length}');
    expect(diag?.context, equals('c24_l256'));
    expect(tf.isCalibrationReady, isTrue);
    expect(tf.isReferenceReady, isTrue);

    final rx = RegExp(r'(\d{3})(\d{3})');
    var cleanChecked = 0;
    for (final clip in model.sampleClips) {
      if (clip.kind != 'clean') continue;
      final m = rx.firstMatch(clip.name);
      if (m == null) continue;
      final surah = int.parse(m.group(1)!);
      final ayah = int.parse(m.group(2)!);

      final session = await tf.startSampleClip(
        clip,
        backend: TajweedSessionBackend.cpu,
        pace: TajweedPace.fast,
      );
      await session.chunks.drain<void>();
      final heads = await tf.finishSession(session);

      final cleanEval = await tf.evaluateAyahTake(
        heads: heads,
        surah: surah,
        ayah: ayah,
        preset: 'strict',
        computeSites: true,
        computeMadd: false,
        computeAttrs: false,
        computeWordReadout: true,
      );
      expect(cleanEval, isNotNull);
      expect(cleanEval!.multiHeadAudit?.profileActive, isTrue);
      final cleanFlags = buildCalibratedAyahFlags(
        eval: cleanEval,
        mode: ReciteMode.memorization,
        preset: 'strict',
        optInQalqalah: false,
        waslBoundary: false,
        phoneticCount: cleanEval.words.length,
        displayWordCount: cleanEval.words.length,
      );
      // ignore: avoid_print
      print('[HARD-AUDIT] clean ${clip.name} ($surah:$ayah) flags=${cleanFlags.length}');
      expect(cleanFlags, isEmpty, reason: 'Clean clip ${clip.name} produced false flags');

      final wrongSurah = surah == 112 ? 1 : 112;
      final wrongEval = await tf.evaluateAyahTake(
        heads: heads,
        surah: wrongSurah,
        ayah: 1,
        preset: 'strict',
        computeSites: true,
        computeMadd: false,
        computeAttrs: false,
        computeWordReadout: true,
      );
      expect(wrongEval, isNotNull);
      final wrongFlags = buildCalibratedAyahFlags(
        eval: wrongEval!,
        mode: ReciteMode.memorization,
        preset: 'strict',
        optInQalqalah: false,
        waslBoundary: false,
        phoneticCount: wrongEval.words.length,
        displayWordCount: wrongEval.words.length,
      );
      final wrongAyah = wrongFlags.firstWhere((f) => f.siteClass == 'wrong_ayah');
      expect(wrongAyah.expectedCueAr, isNotNull);
      expect(wrongAyah.expectedCueAr, isNotEmpty);
      expect(wrongAyah.heardCueAr, isNotNull);
      expect(wrongAyah.heardCueAr, isNotEmpty);
      cleanChecked++;
    }
    expect(cleanChecked, greaterThan(0));
    // ignore: avoid_print
    print('[HARD-AUDIT] cleanClipsVerified=$cleanChecked');

    // DSP chain check: high-pass -> pre-roll gate -> monitor -> batcher
    final hp = PcmHighPassFilter();
    final gate = PreRollSpeechGate();
    final mon = AudioEnvironmentMonitor();
    final batcher = PcmChunkBatcher(targetSamples: 2560);
    final silenceChunk = Int16List(512);
    expect(gate.ingest(hp.process(silenceChunk)), isEmpty);
    expect(gate.isOpen, isFalse);
    final clipChunk = Int16List.fromList(List<int>.filled(2560, 32600));
    mon.ingestPcm(clipChunk, isSpeech: true);
    mon.ingestPcm(clipChunk, isSpeech: true);
    expect(mon.status, AudioHealthStatus.clipping);
    final flushed = gate.ingest(hp.process(clipChunk), levelOverride: 0.9);
    expect(gate.isOpen, isTrue);
    expect(flushed, isNotEmpty);
    var batches = 0;
    for (final c in flushed) {
      batches += batcher.add(c).length;
    }
    expect(batches, greaterThanOrEqualTo(1));

    // Real-device UI pump: MuqattaatHubBadge (Hafs 2:1, Qalun 2:1, Surah 42:1/2)
    final syncSingle = ValueNotifier<WordSyncState?>(
      const WordSyncState(wordNumber: 1, progress: 0.5, durationMs: 2200),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  MuqattaatHubBadge(
                    surahNumber: 2,
                    verseMap: const {
                      1: CanonicalVerse(
                        verseUid: 'hafs:2:1',
                        editionId: kHafsEditionId,
                        surahNumber: 2,
                        verseNumber: 1,
                        textUthmani: 'الٓمٓ\u00A0١',
                        searchNormalized: 'الم',
                        sha256VerseHash: 'h2_1',
                      ),
                    },
                    fontFamily: 'KFGQPCHafs',
                    palette: AtlasPalette.light,
                    isWarsh: false,
                    isPlaying: true,
                    playingVerse: 1,
                    activeWordSyncListenable: syncSingle,
                  ),
                  MuqattaatHubBadge(
                    surahNumber: 2,
                    verseMap: const {
                      1: CanonicalVerse(
                        verseUid: 'qalun:2:1',
                        editionId: 'kfgqpc-qalun-madani2-v1',
                        surahNumber: 2,
                        verseNumber: 1,
                        textUthmani: 'أَلَٓمّٓ ذَٰلِكَ الْكِتَٰبُ لَا رَيْبَ\u00A0١',
                        searchNormalized: 'الم ذلك الكتاب لا ريب',
                        sha256VerseHash: 'q2_1',
                      ),
                    },
                    fontFamily: 'KFGQPCQaloon',
                    palette: AtlasPalette.light,
                    isWarsh: true,
                    isPlaying: true,
                    playingVerse: 1,
                    activeWordSyncListenable: syncSingle,
                  ),
                  MuqattaatHubBadge(
                    surahNumber: 42,
                    verseMap: const {
                      1: CanonicalVerse(
                        verseUid: 'hafs:42:1',
                        editionId: kHafsEditionId,
                        surahNumber: 42,
                        verseNumber: 1,
                        textUthmani: 'حمٓ\u00A0١',
                        searchNormalized: 'حم',
                        sha256VerseHash: 'h42_1',
                      ),
                      2: CanonicalVerse(
                        verseUid: 'hafs:42:2',
                        editionId: kHafsEditionId,
                        surahNumber: 42,
                        verseNumber: 2,
                        textUthmani: 'عٓسٓقٓ\u00A0٢',
                        searchNormalized: 'عسق',
                        sha256VerseHash: 'h42_2',
                      ),
                    },
                    fontFamily: 'KFGQPCHafs',
                    palette: AtlasPalette.light,
                    isWarsh: false,
                    isPlaying: true,
                    playingVerse: 2,
                    activeWordSyncListenable: syncSingle,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(WordSyncText), findsNWidgets(3));
    expect(tester.takeException(), isNull);
    syncSingle.dispose();

    // Real-device UI pump: ReciteMushafStage smooth scroll (no jump-to-0)
    final vm = AppViewModel(
      canonicalService: CanonicalAssetService(),
      audioService: AudioPlaybackService(),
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
          sha256VerseHash: 'u80_$i',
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
    ctrl.selectAyahIndex(10);
    await tester.pumpAndSettle();
    final off10 = scrollCtrl.offset;
    expect(off10, greaterThan(40));
    ctrl.selectAyahIndex(12);
    await tester.pumpAndSettle();
    expect(scrollCtrl.offset, greaterThanOrEqualTo(off10 - 5));
    expect(tester.takeException(), isNull);
    scrollCtrl.dispose();
    ctrl.dispose();
    // ignore: avoid_print
    print('[HARD-AUDIT] UI Muqattaat + ReciteMushafStage scroll OK');
  });
}
