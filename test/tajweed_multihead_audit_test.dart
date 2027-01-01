import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ayah_atlas/domain/use_cases/tajweed_feedback_engine.dart';
import 'package:ayah_atlas/domain/use_cases/tajweed_multihead_audit.dart';
import 'package:flutter_test/flutter_test.dart';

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

EngineHeadMatrix _syntheticCtcHead(List<int> emitted, {int classes = 38}) {
  final frameTokens = <int>[0, 0];
  for (final tok in emitted) {
    frameTokens.add(tok);
    frameTokens.add(tok);
    frameTokens.add(0);
  }
  frameTokens.add(0);

  final frames = frameTokens.length;
  final vals = Float32List(frames * classes);
  const double peakLogP = -0.05;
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

void main() {
  late String baseCalJson;
  late String calSha256;
  late List<Map<String, dynamic>> vectorCases;
  late Map<String, Map<String, EngineHeadMatrix>> headsByCaseId;

  setUpAll(() {
    final file = File('test/fixtures/engine_vectors_v4.json');
    final root = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    baseCalJson = root['calibration'] as String;
    calSha256 = (root['calibration_sha256'] ?? (root['meta'] is Map ? root['meta']['calibration_sha256'] : null) ?? 'fixture_sha256') as String;
    vectorCases = (root['cases'] as List).cast<Map<String, dynamic>>();
    headsByCaseId = {
      for (final c in vectorCases)
        if (c['heads'] is Map<String, dynamic>)
          c['id'] as String: _decodeHeads(c['heads'] as Map<String, dynamic>),
    };
  });

  group('Exact CTC span math equivalence', () {
    test('spanDeleteLlr matches full ctcForwardLogLikelihood to < 1e-6 nats', () {
      final c = vectorCases.firstWhere((x) => x['id'] == 'c16_l64/Husary_001001');
      final heads = headsByCaseId['c16_l64/Husary_001001']!;
      final raw = heads['log_probs']!;
      final vals = TajweedMultiHeadAudit.prepareHead(raw, foldWordBar: false);
      final inp = c['input'] as Map<String, dynamic>;
      final path = [for (final u in (inp['units'] as List).cast<int>()) if (u != 1) u];
      final llBase = TajweedFeedbackEngine.ctcForwardLogLikelihood(vals, raw.frames, raw.classes, path);

      // Prefix deletion (ws == 0), interior deletion, suffix deletion (we == n), full deletion.
      for (final (ws, we) in [(0, 4), (4, 9), (path.length - 5, path.length), (0, path.length)]) {
        final fastLlr = TajweedMultiHeadAudit.spanDeleteLlr(
          vals: vals,
          frames: raw.frames,
          classes: raw.classes,
          seq: path,
          ws: ws,
          we: we,
        );
        final reduced = [...path.sublist(0, ws), ...path.sublist(we)];
        final llFull = TajweedFeedbackEngine.ctcForwardLogLikelihood(vals, raw.frames, raw.classes, reduced);
        expect(
          (fastLlr - (llFull - llBase)).abs(),
          lessThan(1e-6),
          reason: 'Deletion [$ws..$we) mismatch',
        );
      }
    });

    test('spanReplaceLlr matches full ctcForwardLogLikelihood to < 1e-6 nats', () {
      final c = vectorCases.firstWhere((x) => x['id'] == 'c16_l64/Husary_112001');
      final heads = headsByCaseId['c16_l64/Husary_112001']!;
      final raw = heads['inter1_log_probs']!;
      final vals = TajweedMultiHeadAudit.prepareHead(raw, foldWordBar: true);
      final inp = c['input'] as Map<String, dynamic>;
      final path = [for (final u in (inp['units'] as List).cast<int>()) if (u != 1) u];
      final llBase = TajweedFeedbackEngine.ctcForwardLogLikelihood(vals, raw.frames, raw.classes, path);

      final replacement = [29, 33, 2, 25, 32, 26, 36, 26]; // يُؤْمِنُونَ
      for (final (ws, we) in [(0, 3), (3, 7), (path.length - 4, path.length)]) {
        final fastLlr = TajweedMultiHeadAudit.spanReplaceLlr(
          vals: vals,
          frames: raw.frames,
          classes: raw.classes,
          seq: path,
          ws: ws,
          we: we,
          replacement: replacement,
        );
        final mutated = [...path.sublist(0, ws), ...replacement, ...path.sublist(we)];
        final llFull = TajweedFeedbackEngine.ctcForwardLogLikelihood(vals, raw.frames, raw.classes, mutated);
        expect(
          (fastLlr - (llFull - llBase)).abs(),
          lessThan(1e-6),
          reason: 'Replacement [$ws..$we) mismatch',
        );
      }
    });
  });

  group('Multi-head CTC audit separation (synthetic + real v4.0)', () {
    test('disabled cleanly when calibrationSha256 does not match any measured profile', () {
      final c = vectorCases.firstWhere((x) => x['id'] == 'c16_l64/Husary_001001');
      final heads = headsByCaseId['c16_l64/Husary_001001']!;
      final inp = c['input'] as Map<String, dynamic>;
      final units = (inp['units'] as List).cast<int>();
      final words = (inp['words'] as List).cast<int>();
      final base = TajweedFeedbackEngine.evaluate(
        input: EngineInput(units: units, words: words),
        heads: heads,
        calibrationJson: baseCalJson,
        context: 'c16_l64',
        computeMadd: false,
        computeAttrs: false,
      );
      final audit = TajweedMultiHeadAudit.analyze(
        baseResult: base,
        heads: heads,
        calibrationSha256: 'unknown_sha256_00000000',
        context: 'c16_l64',
      );
      expect(audit.profileActive, isFalse);
      expect(audit.flags, isEmpty);
    });

    test('computes huge positive whole-word LLR for يُؤْمِنُونَ spoken instead of يُوقِنُونَ', () {
      final w0 = [28, 31, 3, 32, 24, 2, 34, 8, 32, 11, 31, 4, 32]; // وَبِالْآخِرَةِ
      final w1 = [27, 33, 25]; // هُمْ
      final yuqinun = [29, 36, 22, 32, 26, 36, 26]; // يُوقِنُونَ
      final yuminun = [29, 33, 2, 25, 32, 26, 36, 26]; // يُؤْمِنُونَ

      final expectedUnits = [...w0, 1, ...w1, 1, ...yuqinun];
      final expectedWords = [
        for (final _ in w0) 0,
        0,
        for (final _ in w1) 1,
        1,
        for (final _ in yuqinun) 2,
      ];
      final spokenHead = _syntheticCtcHead([...w0, ...w1, ...yuminun]);
      final heads = {'log_probs': spokenHead, 'inter1_log_probs': spokenHead};

      final base = TajweedFeedbackEngine.evaluate(
        input: EngineInput(units: expectedUnits, words: expectedWords),
        heads: heads,
        calibrationJson: baseCalJson,
        context: 'c16_l64',
        computeMadd: false,
        computeAttrs: false,
      );
      final audit = TajweedMultiHeadAudit.analyze(
        baseResult: base,
        heads: heads,
        calibrationSha256: calSha256,
        context: 'c16_l64',
        profileOverride: const MeasuredMultiHeadProfile(
          calibrationSha256: 'test',
          context: 'c16_l64',
          wordSubMinHeads: 6.0,
        ),
      );
      final word2 = audit.wordMetrics.firstWhere((w) => w.wordIndex == 2);
      expect(word2.subLlrMin, isNotNull);
      expect(word2.subLlrMin!, greaterThan(10.0));
      expect(audit.flags.any((f) => f.kind == MultiHeadFlagKind.wordSub && f.wordIndex == 2), isTrue);
    });

    test('computes huge ayahGap on cross-ayah mismatch and near-zero on clean clips', () {
      final c1 = vectorCases.firstWhere((x) => x['id'] == 'c16_l64/Husary_001001');
      final c2 = vectorCases.firstWhere((x) => x['id'] == 'c16_l64/Husary_112001');
      final heads1 = headsByCaseId['c16_l64/Husary_001001']!;
      final inp1 = c1['input'] as Map<String, dynamic>;
      final inp2 = c2['input'] as Map<String, dynamic>;

      final baseClean = TajweedFeedbackEngine.evaluate(
        input: EngineInput(
          units: (inp1['units'] as List).cast<int>(),
          words: (inp1['words'] as List).cast<int>(),
        ),
        heads: heads1,
        calibrationJson: baseCalJson,
        context: 'c16_l64',
        computeMadd: false,
        computeAttrs: false,
      );
      final auditClean = TajweedMultiHeadAudit.analyze(
        baseResult: baseClean,
        heads: heads1,
        calibrationSha256: calSha256,
        context: 'c16_l64',
      );

      final baseWrong = TajweedFeedbackEngine.evaluate(
        input: EngineInput(
          units: (inp2['units'] as List).cast<int>(),
          words: (inp2['words'] as List).cast<int>(),
        ),
        heads: heads1,
        calibrationJson: baseCalJson,
        context: 'c16_l64',
        computeMadd: false,
        computeAttrs: false,
      );
      final auditWrong = TajweedMultiHeadAudit.analyze(
        baseResult: baseWrong,
        heads: heads1,
        calibrationSha256: calSha256,
        context: 'c16_l64',
      );

      final cleanGap = auditClean.minAyahGapPerUnit(['log_probs', 'inter1_log_probs'])!;
      final wrongGap = auditWrong.minAyahGapPerUnit(['log_probs', 'inter1_log_probs'])!;
      expect(cleanGap, lessThan(0.5));
      expect(wrongGap, greaterThan(4.0));
    });

    test('real locked MeasuredMultiHeadProfiles (c16_l64 & c8_l64) pass all 7 clean v4.0 clips with 0 flags and catch wrong_ayah, word_sub, and word_del', () {
      const realSha = '747b7b4cff040efbd46b2ef709f9344c35771b109a4ca1bee1e52b65a5bd991c';
      expect(MeasuredMultiHeadProfiles.forModel(realSha, 'c8_l64'), isNotNull);
      expect(MeasuredMultiHeadProfiles.forModel(realSha, 'c16_l64'), isNotNull);
      expect(MeasuredMultiHeadProfiles.forModel(realSha, 'c24_l256'), isNotNull);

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
        final base = TajweedFeedbackEngine.evaluate(
          input: EngineInput(
            units: (inp['units'] as List).cast<int>(),
            words: (inp['words'] as List).cast<int>(),
          ),
          heads: heads,
          calibrationJson: baseCalJson,
          context: 'c16_l64',
          computeMadd: false,
          computeAttrs: false,
        );
        final audit = TajweedMultiHeadAudit.analyze(
          baseResult: base,
          heads: heads,
          calibrationSha256: realSha,
          context: 'c16_l64',
        );
        expect(audit.profileActive, isTrue);
        expect(audit.flags, isEmpty, reason: 'Expected 0 audit flags on clean clip $id');
      }

      // Cross-ayah mismatch: Husary_001001 audio vs 112:1 units
      final c1 = vectorCases.firstWhere((x) => x['id'] == 'c16_l64/Husary_001001');
      final c2 = vectorCases.firstWhere((x) => x['id'] == 'c16_l64/Husary_112001');
      final heads1 = headsByCaseId['c16_l64/Husary_001001']!;
      final inp2 = c2['input'] as Map<String, dynamic>;
      final baseWrong = TajweedFeedbackEngine.evaluate(
        input: EngineInput(
          units: (inp2['units'] as List).cast<int>(),
          words: (inp2['words'] as List).cast<int>(),
        ),
        heads: heads1,
        calibrationJson: baseCalJson,
        context: 'c16_l64',
        computeMadd: false,
        computeAttrs: false,
      );
      final auditWrong = TajweedMultiHeadAudit.analyze(
        baseResult: baseWrong,
        heads: heads1,
        calibrationSha256: realSha,
        context: 'c16_l64',
      );
      expect(auditWrong.flags.any((f) => f.kind == MultiHeadFlagKind.wrongAyah), isTrue);

      // Skipped whole word: insert extra word into 1:1 reference while audio omits it
      final inp1 = c1['input'] as Map<String, dynamic>;
      final orig1 = (inp1['units'] as List).cast<int>();
      final extraWord = [28, 31, 27, 33, 28, 31]; // وَهُوَ
      final skipUnits = <int>[...orig1, 1, ...extraWord];
      final skipWords = <int>[
        ...(inp1['words'] as List).cast<int>(),
        ((inp1['words'] as List).cast<int>()).last,
        for (final _ in extraWord) ((inp1['words'] as List).cast<int>()).last + 1,
      ];
      final baseSkip = TajweedFeedbackEngine.evaluate(
        input: EngineInput(units: skipUnits, words: skipWords),
        heads: heads1,
        calibrationJson: baseCalJson,
        context: 'c16_l64',
        computeMadd: false,
        computeAttrs: false,
      );
      final auditSkip = TajweedMultiHeadAudit.analyze(
        baseResult: baseSkip,
        heads: heads1,
        calibrationSha256: realSha,
        context: 'c16_l64',
      );
      expect(auditSkip.flags.any((f) => f.kind == MultiHeadFlagKind.wordDel), isTrue);

      // Whole-word swap: synthetic يُؤْمِنُونَ vs يُوقِنُونَ with real locked profile
      final w0 = [28, 31, 3, 32, 24, 2, 34, 8, 32, 11, 31, 4, 32];
      final w1 = [27, 33, 25];
      final yuqinun = [29, 36, 22, 32, 26, 36, 26];
      final yuminun = [29, 33, 2, 25, 32, 26, 36, 26];
      final spokenHead = _syntheticCtcHead([...w0, ...w1, ...yuminun]);
      final baseSwap = TajweedFeedbackEngine.evaluate(
        input: EngineInput(
          units: [...w0, 1, ...w1, 1, ...yuqinun],
          words: [for (final _ in w0) 0, 0, for (final _ in w1) 1, 1, for (final _ in yuqinun) 2],
        ),
        heads: {'log_probs': spokenHead, 'inter1_log_probs': spokenHead},
        calibrationJson: baseCalJson,
        context: 'c8_l64',
        computeMadd: false,
        computeAttrs: false,
      );
      final auditSwap = TajweedMultiHeadAudit.analyze(
        baseResult: baseSwap,
        heads: {'log_probs': spokenHead, 'inter1_log_probs': spokenHead},
        calibrationSha256: realSha,
        context: 'c8_l64',
      );
      expect(
        auditSwap.flags.any((f) => f.kind == MultiHeadFlagKind.wordSub && f.wordIndex == 2),
        isTrue,
      );

      // Same synthetic swap must activate and fire under measured `c24_l256` profile.
      final baseSwapC24 = TajweedFeedbackEngine.evaluate(
        input: EngineInput(
          units: [...w0, 1, ...w1, 1, ...yuqinun],
          words: [for (final _ in w0) 0, 0, for (final _ in w1) 1, 1, for (final _ in yuqinun) 2],
        ),
        heads: {'log_probs': spokenHead, 'inter1_log_probs': spokenHead},
        calibrationJson: baseCalJson,
        context: 'c24_l256',
        computeMadd: false,
        computeAttrs: false,
      );
      final auditSwapC24 = TajweedMultiHeadAudit.analyze(
        baseResult: baseSwapC24,
        heads: {'log_probs': spokenHead, 'inter1_log_probs': spokenHead},
        calibrationSha256: realSha,
        context: 'c24_l256',
      );
      expect(auditSwapC24.profileActive, isTrue);
      expect(
        auditSwapC24.flags.any((f) => f.kind == MultiHeadFlagKind.wordSub && f.wordIndex == 2),
        isTrue,
      );
    });
  });
}
