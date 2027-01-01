import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:ayah_atlas/data/services/canonical_asset_service.dart';
import 'package:ayah_atlas/data/services/tajweed_former_service.dart';
import 'package:ayah_atlas/domain/use_cases/fsrs_and_recall.dart' show kHafsEditionId;
import 'package:ayah_atlas/domain/use_cases/quran_ayah_locator.dart';
import 'package:ayah_atlas/ui/features/recite/recite_models.dart';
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
}
