import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:ayah_atlas/data/services/tajweed_former_service.dart';
import 'package:ayah_atlas/ui/features/recite/recite_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

/// Real on-device verification running directly on the connected Android phone:
/// 1. `client.diagnose()` confirms key accepted, model verified, and active context.
/// 2. Plays a bundled `model.sampleClips` clip (no mic needed) through the real
///    native TajweedFormer V4 CPU engine.
/// 3. Evaluates the take with our warm worker isolate (`TajweedFormerService.evaluateAyahTake`)
///    and prints real hardware timings in milliseconds.
/// 4. Writes a padded WAV file and replays it via `AudioPlayer(DeviceFileSource)`.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Live on-device TajweedFormer V4 + warm engine + WAV replay check', (tester) async {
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

    // Pick first bundled clip (e.g. Husary_001001 or Abdul_001001).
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

    // Evaluate Surah 1:1 (or 112:1 if clip name contains 112001).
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

    final flags = buildCalibratedAyahFlags(
      eval: eval!,
      mode: ReciteMode.memorization,
      preset: 'strict',
      optInQalqalah: false,
      waslBoundary: false,
      phoneticCount: eval.words.length,
      displayWordCount: eval.words.length,
    );
    // ignore: avoid_print
    print('[LIVE] eval $surah:$ayah took ${evalSw.elapsedMilliseconds}ms flags=${flags.length} sites=${eval.sites.length} words=${eval.words.length}');

    // Sync WAV encode + real DeviceFileSource playback on Android hardware.
    final wavSw = Stopwatch()..start();
    final synthPcm = Int16List(16000); // 1 second silence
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
  });
}
