import 'dart:math' as math;

import 'package:ayah_atlas/data/services/tajweed_former_service.dart';
import 'package:ayah_atlas/domain/use_cases/tajweed_feedback_engine.dart';
import 'package:ayah_atlas/domain/use_cases/tajweed_multihead_audit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

/// Phase 3 on-device accuracy & latency benchmark:
/// - Compares every context advertised by `model.calibration.contexts`
///   (`c8_l64`, `c16_l64`, `c24_l256`, ...) on all bundled `model.sampleClips`.
/// - Inspects `wordBar` (id 1) mass on `inter4_log_probs` and `id_log_probs`.
/// - Verifies `< 1e-6` nat agreement between exact span-deletion/replacement
///   LLRs and full CTC forward log-likelihood.
/// - Measures `wrong_ayah`, `word_sub`, `word_del`, and `siteConfirm` (`id_log_probs`
///   + `inter4_log_probs`) LLRs across clean, planted, and cross-ayah evaluations.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Phase 3 multi-context & id_log_probs benchmark', (tester) async {
    final tf = TajweedFormerService.instance;
    final model = await tf.ensureModel();
    final cal = model.calibration!;
    final ref = model.reference!;

    // ignore: avoid_print
    print('[P3] model=${model.id}/${model.version} cal_sha256=${cal.sha256}');
    // ignore: avoid_print
    print('[P3] model.contexts=${model.contexts} cal.contexts=${cal.contexts} default=${model.defaultContext}');
    // ignore: avoid_print
    print('[P3] clips=${model.sampleClips.map((c) => '${c.name}(${c.kind},${c.durationMs}ms)').join(', ')}');

    final contexts = model.contexts.where((c) => cal.contexts.contains(c)).toList();
    expect(contexts, isNotEmpty);

    // Quick regex to extract SSSAAA from clip name (e.g. Husary_001001).
    final rx = RegExp(r'(\d{3})(\d{3})');
    var exactMathChecked = false;

    for (final ctx in contexts) {
      // ignore: avoid_print
      print('\n[P3] === CONTEXT $ctx ===');
      var totalFinishMs = 0;
      var totalEvalMs = 0;
      var cleanCount = 0;
      var cleanBaseFlags = 0;
      var cleanAuditFlags = 0;
      var wrongCount = 0;
      var wrongCaught = 0;
      var maxCleanGapMin3 = 0.0;
      var maxCleanGapTot3 = 0.0;
      var minWrongGapMin3 = double.infinity;
      var maxCleanDelMin = double.negativeInfinity;
      var maxCleanSubMin = double.negativeInfinity;
      var siteChecked = 0;
      double? maxSiteIdClean;
      double? maxSiteI4Clean;

      for (final clip in model.sampleClips) {
        final m = rx.firstMatch(clip.name);
        if (m == null) continue;
        final surah = int.parse(m.group(1)!);
        final ayah = int.parse(m.group(2)!);
        final isPlanted = clip.kind != 'clean';

        final session = await model.listenFrom(
          clip,
          options: TajweedSessionOptions(
            context: ctx,
            heads: TajweedFormerService.benchmarkHeads,
            backend: TajweedSessionBackend.cpu,
            pace: TajweedPace.fast,
          ),
        );
        await session.chunks.drain<void>();
        final fSw = Stopwatch()..start();
        final heads = await session.finish();
        fSw.stop();
        totalFinishMs += fSw.elapsedMilliseconds;

        final lp = heads['log_probs'];
        final i1 = heads['inter1_log_probs'];
        final i4 = heads['inter4_log_probs'];
        final idH = heads['id_log_probs'];
        final conf = heads['conf'];
        if (lp == null || i1 == null) {
          // ignore: avoid_print
          print('[P3]   skip ${clip.name}: missing log_probs/inter1');
          continue;
        }

        final i4Info = i4 != null
            ? TajweedMultiHeadAudit.inspectWordBar(
                EngineHeadMatrix(frames: i4.frames, classes: i4.classes, values: i4.values),
              )
            : null;
        final idInfo = idH != null
            ? TajweedMultiHeadAudit.inspectWordBar(
                EngineHeadMatrix(frames: idH.frames, classes: idH.classes, values: idH.values),
              )
            : null;
        final headMap = <String, EngineHeadMatrix>{
          for (final name in TajweedFormerService.benchmarkHeads)
            if (heads[name] != null)
              name: EngineHeadMatrix(
                frames: heads[name]!.frames,
                classes: heads[name]!.classes,
                values: heads[name]!.values,
              ),
        };

        final ayahUnits = await ref.units(surah, ayah);
        final rw = await ref.words(surah, ayah);
        final words = <int>[];
        var wi = 0;
        for (final u in ayahUnits.units) {
          words.add(u);
          if (u == TajweedFeedbackEngine.wordBarId) wi++;
        }
        final wordIndices = <int>[];
        var w = 0;
        for (final u in ayahUnits.units) {
          wordIndices.add(w);
          if (u == TajweedFeedbackEngine.wordBarId) w++;
        }
        final lengthening = <EngineLengtheningEntry>[];
        final geminate = <int>[];
        var cursor = 0;
        for (final r in rw) {
          for (var k = 0; k < r.units.length; k++) {
            if (k < r.flags.length && r.flags[k].geminate) geminate.add(cursor + k);
          }
          for (final md in r.madd) {
            if (!md.maddLetter) continue;
            final cls = switch (md.maddClass) {
              TajweedMaddClass.lazim => 'lazim',
              TajweedMaddClass.muttasil => 'muttasil',
              TajweedMaddClass.free => 'free',
              _ => 'fixed2',
            };
            lengthening.add(EngineLengtheningEntry(
              unit: cursor + md.unit,
              maddClass: cls,
              scoring: md.accepted.isNotEmpty ? md.accepted : md.allowed,
            ));
          }
          cursor += r.units.length;
        }
        assert(wi >= 0 && words.length == ayahUnits.units.length);

        final eSw = Stopwatch()..start();
        final base = TajweedFeedbackEngine.evaluate(
          input: EngineInput(
            units: ayahUnits.units,
            words: wordIndices,
            lengthening: lengthening,
            geminate: geminate,
          ),
          heads: headMap,
          calibrationJson: cal.json,
          context: ctx,
          preset: 'strict',
          computeSites: true,
          computeMadd: true,
          computeAttrs: true,
          computeWordReadout: true,
        );
        final audit = TajweedMultiHeadAudit.analyze(
          baseResult: base,
          heads: headMap,
          calibrationSha256: cal.sha256,
          context: ctx,
          preset: 'strict',
          foldWordBarInter4: false,
          foldWordBarId: (idInfo?.meanWordBarProb ?? 0.0) > 0.01,
          computeSiteConfirm: true,
        );
        eSw.stop();
        totalEvalMs += eSw.elapsedMilliseconds;

        // One-time exact `< 1e-6` nat agreement check vs full CTC forward.
        if (!exactMathChecked && base.path.length >= 4) {
          final prepLp = TajweedMultiHeadAudit.prepareHead(headMap['log_probs']!, foldWordBar: false);
          final delSpan = TajweedMultiHeadAudit.spanDeleteLlr(
            vals: prepLp,
            frames: lp.frames,
            classes: lp.classes,
            seq: base.path,
            ws: 1,
            we: 3,
          );
          final baseLl = TajweedFeedbackEngine.ctcForwardLogLikelihood(prepLp, lp.frames, lp.classes, base.path);
          final delSeq = <int>[...base.path.sublist(0, 1), ...base.path.sublist(3)];
          final delFull = TajweedFeedbackEngine.ctcForwardLogLikelihood(prepLp, lp.frames, lp.classes, delSeq) - baseLl;
          final err = (delSpan - delFull).abs();
          // ignore: avoid_print
          print('[P3] math-check spanDeleteLlr err=${err.toStringAsExponential(3)} nats');
          expect(err, lessThan(1e-6));
          exactMathChecked = true;
        }

        final bSiteFlags = base.sites.where((s) => s.flagged['strict']?.siteClass != null).toList();
        final bWordFlags = base.words.where((wd) => wd.flagged['strict'] == true).toList();
        final gapMin3 = audit.minAyahGapPerUnit(['log_probs', 'inter1_log_probs', 'inter4_log_probs']) ?? 0.0;
        final gapTot3 = [
          for (final h in ['log_probs', 'inter1_log_probs', 'inter4_log_probs'])
            if (audit.ayahGaps.containsKey(h)) audit.ayahGaps[h]!.gapTotal,
        ].fold<double>(double.infinity, math.min);
        final delMin = audit.maxWordDelMin() ?? double.nan;
        final subMin = audit.maxWordSubMin();
        final meanC = TajweedMultiHeadAudit.meanConfidence(headMap['conf']);

        // ignore: avoid_print
        print(
          '[P3]   ${clip.name} ($surah:$ayah ${clip.kind}) '
          'f=${fSw.elapsedMilliseconds}ms e=${eSw.elapsedMilliseconds}ms '
          'baseS=${bSiteFlags.length} baseW=${bWordFlags.length} audF=${audit.flags.length} '
          'gap3=${gapMin3.toStringAsFixed(3)}(tot=${gapTot3.isFinite ? gapTot3.toStringAsFixed(2) : "-"}) '
          'delM=${delMin.toStringAsFixed(2)} subM=${subMin?.toStringAsFixed(2) ?? "-"} '
          'conf=${meanC?.toStringAsFixed(3) ?? "-"} '
          'i4Bar=${i4Info?.meanWordBarProb.toStringAsFixed(4) ?? "-"} '
          'idBar=${idInfo?.meanWordBarProb.toStringAsFixed(4) ?? "-"} '
          'idShape=${idH != null ? "${idH.frames}x${idH.classes}" : "none"} '
          'confShape=${conf != null ? "${conf.frames}x${conf.classes}" : "none"}',
        );

        if (!isPlanted) {
          cleanCount++;
          cleanBaseFlags += bSiteFlags.length + bWordFlags.length;
          cleanAuditFlags += audit.flags.length;
          if (gapMin3 > maxCleanGapMin3) maxCleanGapMin3 = gapMin3;
          if (gapTot3.isFinite && gapTot3 > maxCleanGapTot3) maxCleanGapTot3 = gapTot3;
          if (delMin.isFinite && delMin > maxCleanDelMin) maxCleanDelMin = delMin;
          if (subMin != null && subMin > maxCleanSubMin) maxCleanSubMin = subMin;
          for (final sm in audit.siteConfirmMetrics) {
            siteChecked++;
            if (sm.llrId != null) {
              maxSiteIdClean = maxSiteIdClean == null ? sm.llrId! : math.max(maxSiteIdClean, sm.llrId!);
            }
            if (sm.llrInter4 != null) {
              maxSiteI4Clean = maxSiteI4Clean == null ? sm.llrInter4! : math.max(maxSiteI4Clean, sm.llrInter4!);
            }
          }

          // Cross-ayah wrong-target check against another short Surah.
          final wrongSurah = surah == 112 ? 1 : 112;
          final wrongUnits = await ref.units(wrongSurah, 1);
          final wrongWords = <int>[];
          var ww = 0;
          for (final u in wrongUnits.units) {
            wrongWords.add(ww);
            if (u == TajweedFeedbackEngine.wordBarId) ww++;
          }
          final wBase = TajweedFeedbackEngine.evaluate(
            input: EngineInput(units: wrongUnits.units, words: wrongWords),
            heads: headMap,
            calibrationJson: cal.json,
            context: ctx,
            preset: 'strict',
            computeSites: false,
            computeMadd: false,
            computeAttrs: false,
            computeWordReadout: false,
          );
          final wAudit = TajweedMultiHeadAudit.analyze(
            baseResult: wBase,
            heads: headMap,
            calibrationSha256: cal.sha256,
            context: ctx,
            preset: 'strict',
          );
          final wGap3 = wAudit.minAyahGapPerUnit(['log_probs', 'inter1_log_probs', 'inter4_log_probs']) ?? 0.0;
          wrongCount++;
          if (wGap3 >= 1.50 || wAudit.flags.any((f) => f.kind == MultiHeadFlagKind.wrongAyah)) {
            wrongCaught++;
          }
          if (wGap3 < minWrongGapMin3) minWrongGapMin3 = wGap3;
        }
      }

      // ignore: avoid_print
      print(
        '[P3] SUMMARY $ctx: clean=$cleanCount baseF=$cleanBaseFlags audF=$cleanAuditFlags '
        'maxCleanGap3=${maxCleanGapMin3.toStringAsFixed(3)}(tot=${maxCleanGapTot3.toStringAsFixed(2)}) '
        'minWrongGap3=${minWrongGapMin3.isFinite ? minWrongGapMin3.toStringAsFixed(2) : "-"} '
        'wrong=$wrongCaught/$wrongCount '
        'maxCleanDelM=${maxCleanDelMin.isFinite ? maxCleanDelMin.toStringAsFixed(2) : "-"} '
        'maxCleanSubM=${maxCleanSubMin.isFinite ? maxCleanSubMin.toStringAsFixed(2) : "-"} '
        'siteChecked=$siteChecked maxSiteI4=${maxSiteI4Clean?.toStringAsFixed(2) ?? "-"} '
        'maxSiteId=${maxSiteIdClean?.toStringAsFixed(2) ?? "-"} '
        'totalFinish=${totalFinishMs}ms totalEval=${totalEvalMs}ms',
      );
    }
  });
}
