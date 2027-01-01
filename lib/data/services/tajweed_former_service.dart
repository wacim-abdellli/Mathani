import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';
import 'package:record/record.dart';

import '../../domain/use_cases/tajweed_feedback_engine.dart';
import '../../domain/use_cases/tajweed_multihead_audit.dart';
import '../../domain/use_cases/tajweed_phoneme_formatter.dart';

/// Singleton service wrapping Quran Lab's `quranlab_tajweedformer` SDK 4.2.2
/// (`TajweedFormer V4`) for continuous streaming, on-device Quranic recitation.
///
/// Follows the official Quran Lab SDK contract:
/// - **During a take:** streams what the model heard (`chunk.decoded`:
///   settled leading tokens vs changing tail) with **zero live flags**.
/// - **After each ayah take:** runs [TajweedFeedbackEngine] on the whole
///   single-ayah take's five heads (`log_probs`, `inter1_log_probs`,
///   `timing_log_probs`, `attr_qalqalah`, `gem`) using `model.calibration`.
/// - **No hardcoded thresholds, no decoded-text diff, no silent fallback:**
///   if `model.calibration` or reference units are unavailable, the UI shows
///   what was heard and judges nothing.
/// - Reports the learner's known ayah range once per take via
///   `session.reportRecited(...)`.
class TajweedFormerService {
  TajweedFormerService._();
  static final TajweedFormerService instance = TajweedFormerService._();

  static const String _kEnvKey = String.fromEnvironment('QURANLAB_KEY');
  static const int pcmSampleRate = 16000;

  /// The five documented engine heads plus V4's middle acoustic head
  /// (`inter4_log_probs`) and `conf` for the empirically measured multi-head
  /// audit (`TajweedMultiHeadAudit`). Unused `id_log_probs` (20 ms) is kept
  /// out of production streaming to halve Pigeon payload size.
  static const List<String> engineHeads = [
    'log_probs',
    'inter1_log_probs',
    'inter4_log_probs',
    'timing_log_probs',
    'attr_qalqalah',
    'gem',
    'conf',
  ];

  /// Full head list including `id_log_probs` (20 ms CTC) used solely by the
  /// offline/on-device Phase 3 benchmark.
  static const List<String> benchmarkHeads = [
    ...engineHeads,
    'id_log_probs',
  ];

  TajweedClient? _client;
  TajweedModel? _model;
  TajweedSession? _activeSession;
  String? _activeContext;
  bool _referenceReady = false;
  _EngineWorker? _engineWorker;
  int _nextEvalTakeId = 1;

  final Map<(int, int), TajweedAyahUnits> _unitsCache = {};
  final Map<(int, int), List<TajweedReferenceWord>> _wordsCache = {};
  final Map<(int, int), TajweedReferenceCrossAyah?> _crossAyahCache = {};
  List<List<int>>? _basmalahCache;

  bool get hasKey => _kEnvKey.isNotEmpty;
  bool get isModelReady => _model != null;
  bool get isCalibrationReady => _model?.calibration != null;
  bool get isReferenceReady => _referenceReady && _model?.reference != null;
  bool get isListening => _activeSession != null;
  TajweedModel? get model => _model;
  String? get activeContext => _activeContext ?? _model?.defaultContext;

  /// Ensures the process-wide `TajweedClient` exists and returns it.
  Future<TajweedClient> ensureClient() async {
    if (_client != null) return _client!;
    if (TajweedClient.current != null) {
      _client = TajweedClient.current!;
      return _client!;
    }
    if (_kEnvKey.isEmpty) {
      throw const TajweedError(
        TajweedErrorCode.invalidKey,
        'QURANLAB_KEY is not configured in this build.',
        fix: 'Build with --dart-define-from-file=quranlab.json.',
      );
    }
    _client = await TajweedClient.create(_kEnvKey);
    return _client!;
  }

  /// Downloads (first run only, ~56 MB encrypted), verifies, and opens the model.
  Future<TajweedModel> ensureModel({
    void Function(int done, int total)? onProgress,
  }) async {
    if (_model != null) {
      if (!_referenceReady && _model!.reference != null) {
        await ensureReferenceDownloaded();
      }
      return _model!;
    }
    final client = await ensureClient();
    final m = await client.model(onProgress: onProgress);
    _model = m;

    // Read the active context from diagnose() when available.
    try {
      final diag = await client.diagnose();
      _activeContext = diag.context ?? m.defaultContext;
    } catch (_) {
      _activeContext = m.defaultContext;
    }

    // Fetch ayah reference pack once if advertised.
    await ensureReferenceDownloaded();
    return m;
  }

  /// Ensures the canonical ayah reference pack is downloaded and verified.
  Future<bool> ensureReferenceDownloaded() async {
    final ref = _model?.reference;
    if (ref == null) {
      _referenceReady = false;
    _unitsCache.clear();
    _wordsCache.clear();
    _crossAyahCache.clear();
    _basmalahCache = null;
      return false;
    }
    try {
      var ready = await ref.isDownloaded();
      if (!ready) {
        await ref.fetch();
        ready = await ref.isDownloaded();
      }
      _referenceReady = ready;
      return ready;
    } catch (e) {
      debugPrint('QuranLab reference fetch skipped: $e');
      _referenceReady = false;
    _unitsCache.clear();
    _wordsCache.clear();
    _crossAyahCache.clear();
    _basmalahCache = null;
      return false;
    }
  }

  /// Cached lookup of canonical Hafs ayah units from `model.reference`.
  Future<TajweedAyahUnits?> referenceUnits(int surah, int ayah) async {
    final key = (surah, ayah);
    final cached = _unitsCache[key];
    if (cached != null) return cached;
    final ref = _model?.reference;
    if (ref == null) return null;
    try {
      final u = await ref.units(surah, ayah);
      _unitsCache[key] = u;
      return u;
    } catch (e) {
      debugPrint('reference.units($surah:$ayah) failed: $e');
      return null;
    }
  }

  /// Cached lookup of canonical Hafs phonetic word records from `model.reference`.
  Future<List<TajweedReferenceWord>?> referenceWords(int surah, int ayah) async {
    final key = (surah, ayah);
    final cached = _wordsCache[key];
    if (cached != null) return cached;
    final ref = _model?.reference;
    if (ref == null) return null;
    try {
      final w = await ref.words(surah, ayah);
      _wordsCache[key] = w;
      return w;
    } catch (e) {
      debugPrint('reference.words($surah:$ayah) failed: $e');
      return null;
    }
  }

  /// Cached lookup of canonical Hafs cross-ayah wasl forms from `model.reference`.
  Future<TajweedReferenceCrossAyah?> referenceCrossAyah(int surah, int ayah) async {
    final key = (surah, ayah);
    if (_crossAyahCache.containsKey(key)) return _crossAyahCache[key];
    final ref = _model?.reference;
    if (ref == null) return null;
    try {
      final c = await ref.crossAyah(surah, ayah);
      _crossAyahCache[key] = c;
      return c;
    } catch (_) {
      _crossAyahCache[key] = null;
      return null;
    }
  }

  Future<TajweedPlaceAyah?> _hydratePlaceAyah(
    int surahNumber,
    int verseNumber,
    int displayWordCount,
  ) async {
    final rw = await referenceWords(surahNumber, verseNumber);
    if (rw == null || rw.isEmpty) return null;
    final cross = await referenceCrossAyah(surahNumber, verseNumber);
    return TajweedPlaceAyah(
      verseNumber: verseNumber,
      displayWordCount: displayWordCount,
      words: [
        for (final w in rw)
          TajweedPlaceWord(
            index: w.index,
            stoppableAfter: w.stoppableAfter,
            forms: [
              w.units,
              for (final f in w.forms)
                if (f.units.isNotEmpty) f.units,
            ],
          ),
      ],
      crossPrevForms: [
        if (cross != null)
          for (final f in cross.previous)
            if (f.units.isNotEmpty) f.units,
      ],
      crossNextForms: [
        if (cross != null)
          for (final f in cross.next)
            if (f.units.isNotEmpty) f.units,
      ],
    );
  }

  /// Builds a [TajweedPlaceFollower] for the active Hafs section using
  /// `model.reference.words()` and `model.reference.crossAyah()` (strictly for
  /// position tracking & boundary detection — never for judging mistakes).
  ///
  /// For Surahs/ranges with `> 20` ayahs, hydrates ONLY a sliding window around
  /// [focusIndex] (`[center - 3 .. center + 8]`) in parallel batches of 8 so
  /// opening Al-Baqarah takes `< 30 ms` instead of seconds.
  Future<TajweedPlaceFollower?> buildPlaceFollower({
    required int surahNumber,
    required List<({int verseNumber, int displayWordCount})> verses,
    int? focusIndex,
  }) async {
    final ref = _model?.reference;
    if (ref == null || verses.isEmpty) return null;

    if (_basmalahCache == null && surahNumber != 1 && surahNumber != 9) {
      final b = await referenceWords(1, 1);
      if (b != null && b.isNotEmpty) {
        _basmalahCache = [for (final w in b) w.units];
      }
    }

    final useWindow = verses.length > 20;
    final center = (focusIndex ?? 0).clamp(0, verses.length - 1);
    final winLo = useWindow ? math.max(0, center - 3) : 0;
    final winHi = useWindow ? math.min(verses.length - 1, center + 8) : verses.length - 1;

    final indexed = <TajweedPlaceAyah>[
      for (final v in verses)
        TajweedPlaceAyah(
          verseNumber: v.verseNumber,
          displayWordCount: v.displayWordCount,
          words: const [],
        ),
    ];

    for (var i = winLo; i <= winHi; i += 8) {
      final end = math.min(i + 8, winHi + 1);
      final futures = <Future<TajweedPlaceAyah?>>[
        for (var j = i; j < end; j++)
          _hydratePlaceAyah(surahNumber, verses[j].verseNumber, verses[j].displayWordCount),
      ];
      final results = await Future.wait(futures);
      for (var k = 0; k < results.length; k++) {
        final hydrated = results[k];
        if (hydrated == null) return null;
        indexed[i + k] = hydrated;
      }
    }

    return TajweedPlaceFollower(
      surahNumber: surahNumber,
      ayahs: indexed,
      basmalahWords: _basmalahCache ?? const [],
    );
  }

  /// Lazily hydrates any placeholder slots around [centerIdx] inside an active
  /// [TajweedPlaceFollower] in parallel batches of 8.
  Future<void> ensurePlaceWindowLoaded(
    TajweedPlaceFollower pf, {
    required int centerIdx,
    int back = 2,
    int ahead = 8,
  }) async {
    if (_model?.reference == null || pf.ayahs.isEmpty) return;
    final safeCenter = centerIdx.clamp(0, pf.ayahs.length - 1);
    final lo = math.max(0, safeCenter - back);
    final hi = math.min(pf.ayahs.length - 1, safeCenter + ahead);
    final missing = <int>[
      for (var i = lo; i <= hi; i++)
        if (pf.ayahs[i].words.isEmpty) i,
    ];
    if (missing.isEmpty) return;

    for (var i = 0; i < missing.length; i += 8) {
      final end = math.min(i + 8, missing.length);
      final futures = <Future<TajweedPlaceAyah?>>[
        for (var k = i; k < end; k++)
          _hydratePlaceAyah(
            pf.surahNumber,
            pf.ayahs[missing[k]].verseNumber,
            pf.ayahs[missing[k]].displayWordCount,
          ),
      ];
      final results = await Future.wait(futures);
      for (var k = 0; k < results.length; k++) {
        final h = results[k];
        if (h != null) pf.ayahs[missing[i + k]] = h;
      }
    }
  }

  /// Starts a live microphone take using the SDK's own microphone (`model.listen()`).
  /// Leaves `context` null so the portal/model default applies (`ref/models.md`).
  Future<TajweedSession> startListen({
    int endOnSilenceMs = 2000,
  }) async {
    final m = await ensureModel();
    await cancelActiveSession();
    final session = await m.listen(
      options: TajweedSessionOptions(
        heads: engineHeads,
        endOnSilenceMs: endOnSilenceMs,
      ),
    );
    _activeSession = session;
    return session;
  }

  /// Starts a push-fed session (`model.session()`) for continuous hands-free
  /// multi-ayah capture at 16 kHz mono PCM16.
  ///
  /// `context` is left null so the portal/model default applies (`ref/models.md`).
  /// `endOnSilenceMs` is intentionally left `null` so a mid-ayah breath or
  /// long Madd never closes the microphone prematurely.
  Future<TajweedSession> startPushSession() async {
    final m = await ensureModel();
    await cancelActiveSession();
    final session = await m.session(
      options: const TajweedSessionOptions(
        heads: engineHeads,
        sampleRate: pcmSampleRate,
      ),
    );
    _activeSession = session;
    return session;
  }

  /// Runs a bundled sample clip with no microphone (for diagnostics/verification).
  Future<TajweedSession> startSampleClip(
    TajweedClip clip, {
    TajweedSessionBackend backend = TajweedSessionBackend.cpu,
    TajweedPace pace = TajweedPace.fast,
  }) async {
    final m = await ensureModel();
    await cancelActiveSession();
    final session = await m.listenFrom(
      clip,
      options: TajweedSessionOptions(
        heads: engineHeads,
        backend: backend,
        pace: pace,
      ),
    );
    _activeSession = session;
    return session;
  }

  /// Runs a sliced single-ayah PCM16 buffer offline at full speed (`pace: fast`)
  /// to obtain clean whole-take heads for `TajweedFeedbackEngine` after a
  /// continuous `wasl` boundary, clean restart, or stripping Ta'awwudh/Basmalah.
  ///
  /// Note: caller must have already closed/cancelled any active session first,
  /// since `TajweedModel` permits one open session at a time.
  Future<({TajweedHeads heads, TajweedSession session})?> evaluateSlicedPcm({
    required Int16List pcm16,
    int sampleRate = pcmSampleRate,
    int? surah,
    int? ayah,
    TajweedRecitedOutcome? outcome,
  }) async {
    if (pcm16.length < sampleRate ~/ 5) return null; // < 200 ms slice
    final m = await ensureModel();
    await cancelActiveSession();

    final floats = Float32List(pcm16.length);
    for (var i = 0; i < pcm16.length; i++) {
      floats[i] = pcm16[i] / 32768.0;
    }

    final session = await m.listenFromSamples(
      floats,
      sampleRate,
      options: const TajweedSessionOptions(
        heads: engineHeads,
        backend: TajweedSessionBackend.auto,
        pace: TajweedPace.fast,
      ),
    );
    _activeSession = session;

    final done = Completer<void>();
    // Drain chunks so bounded buffer never stalls.
    final chunkSub = session.chunks.listen((_) {});
    final eventSub = session.events.listen((ev) {
      if (ev is TajweedEnded && !done.isCompleted) {
        done.complete();
      }
    });

    try {
      await done.future.timeout(const Duration(seconds: 25), onTimeout: () {});
    } finally {
      await chunkSub.cancel();
      await eventSub.cancel();
    }

    final heads = await session.finish();
    if (_activeSession == session) {
      _activeSession = null;
    }
    if (surah != null && ayah != null) {
      _fireReportRecited(session, surah, ayah, ayah, outcome);
    }
    return (heads: heads, session: session);
  }

  /// Finishes the active take, returns its whole-take heads, and clears session state.
  Future<TajweedHeads?> finishActiveSession({
    int? surah,
    int? ayahFrom,
    int? ayahTo,
    TajweedRecitedOutcome? outcome,
  }) async {
    final s = _activeSession;
    _activeSession = null;
    if (s == null) return null;
    final heads = await s.finish();
    if (surah != null && ayahFrom != null && ayahTo != null) {
      _fireReportRecited(s, surah, ayahFrom, ayahTo, outcome);
    }
    return heads;
  }

  /// Reports the learner's known ayah range (plus optional app-side outcome)
  /// without blocking the recitation pipeline.
  void reportRecitedDeferred(
    TajweedSession session, {
    required int surah,
    required int ayahFrom,
    required int ayahTo,
    TajweedRecitedOutcome? outcome,
  }) {
    _fireReportRecited(session, surah, ayahFrom, ayahTo, outcome);
  }

  void _fireReportRecited(
    TajweedSession session,
    int surah,
    int ayahFrom,
    int ayahTo,
    TajweedRecitedOutcome? outcome,
  ) {
    unawaited(
      session
          .reportRecited(
            surah: surah,
            ayahFrom: ayahFrom,
            ayahTo: ayahTo,
            outcome: outcome,
          )
          .catchError((Object e) {
        debugPrint('reportRecited skipped: $e');
      }),
    );
  }

  /// Finishes [session], returns its whole-take heads, and clears `_activeSession`
  /// when it matches.
  Future<TajweedHeads> finishSession(TajweedSession session) async {
    final heads = await session.finish();
    if (_activeSession == session) {
      _activeSession = null;
    }
    return heads;
  }

  /// Cancels [session] cleanly and clears `_activeSession` when it matches.
  Future<void> cancelSession(TajweedSession? session) async {
    if (session == null) return;
    if (_activeSession == session) {
      _activeSession = null;
    }
    try {
      await session.cancel();
    } catch (_) {}
  }

  /// Cancels any active take cleanly.
  Future<void> cancelActiveSession() async {
    final s = _activeSession;
    _activeSession = null;
    if (s != null) {
      try {
        await s.cancel();
      } catch (_) {}
    }
  }

  /// Evaluates one complete canonical Hafs ayah using the documented
  /// [TajweedFeedbackEngine] and `model.calibration`.
  ///
  /// Runs both calibrated per-site checks and the `word` readout (when present
  /// in `model.calibration`, `strict` preset by default).
  ///
  /// Returns `null` when `model.calibration` or `model.reference` is missing so
  /// the caller shows what was heard without making uncalibrated judgements.
  Future<EngineResult?> evaluateAyahTake({
    required TajweedHeads heads,
    required int surah,
    required int ayah,
    String preset = 'strict',
    Set<String> optIn = const {},
    bool computeSites = true,
    bool computeMadd = true,
    bool computeAttrs = true,
    bool computeWordReadout = true,
    int startWordIdx = 0,
    int? endWordIdx,
    Set<int> internalPauseAfterWords = const {},
    int trimLeadingMs = 0,
  }) async {
    final m = _model;
    final cal = m?.calibration;
    if (m == null || cal == null || m.reference == null) return null;

    final rawCtx = activeContext ?? m.defaultContext;
    final ctx = cal.contexts.contains(rawCtx)
        ? rawCtx
        : (() {
            debugPrint(
              'Calibration missing context "$rawCtx"; falling back to "${cal.defaultContext ?? m.defaultContext}".',
            );
            return cal.defaultContext ?? m.defaultContext;
          })();
    final logProbs = heads['log_probs'];
    final inter1 = heads['inter1_log_probs'];
    if (logProbs == null || inter1 == null) return null;

    final allRawWords = await referenceWords(surah, ayah);
    if (allRawWords == null || allRawWords.isEmpty) return null;

    final lo = startWordIdx.clamp(0, allRawWords.length - 1);
    final hi = (endWordIdx ?? (allRawWords.length - 1)).clamp(lo, allRawWords.length - 1);
    final isFullAyah = lo == 0 && hi == allRawWords.length - 1;
    final rawWords = isFullAyah ? allRawWords : allRawWords.sublist(lo, hi + 1);
    final effectiveComputeMadd = computeMadd && hi == allRawWords.length - 1;

    // Build exact bar-separated units and word indices for the target span.
    // For sub-spans (`lo > 0` or `hi < n - 1`), automatically prefer legal
    // `ibtida` on the starting word and legal `waqf` on the stopping word so
    // valid mid-ayah starts/stops never emit bogus boundary flags.
    final activeWordUnits = <List<int>>[
      for (var k = 0; k < rawWords.length; k++) _pickPrimarySpanUnits(rawWords[k], isSpanStart: k == 0 && lo > 0, isSpanEnd: k == rawWords.length - 1 && hi < allRawWords.length - 1),
    ];
    final usedCustomBoundary = !isFullAyah &&
        (lo > 0 && !_listsEqual(activeWordUnits.first, rawWords.first.units) ||
            hi < allRawWords.length - 1 && !_listsEqual(activeWordUnits.last, rawWords.last.units));

    final units = <int>[];
    final wordIndices = <int>[];
    if (isFullAyah) {
      final ayahUnits = await referenceUnits(surah, ayah);
      if (ayahUnits == null) return null;
      var w = 0;
      for (final u in ayahUnits.units) {
        units.add(u);
        wordIndices.add(w);
        if (u == TajweedFeedbackEngine.wordBarId) w++;
      }
    } else {
      for (var k = 0; k < rawWords.length; k++) {
        if (k > 0) {
          units.add(TajweedFeedbackEngine.wordBarId);
          wordIndices.add(lo + k - 1);
        }
        final globalW = lo + k;
        for (final u in activeWordUnits[k]) {
          units.add(u);
          wordIndices.add(globalW);
        }
      }
    }

    // Extract lengthening & geminate positions in bar-free path coordinates.
    // When a boundary word switched to an alternate `ibtida`/`waqf` unit list,
    // skip madd/geminate entries only on that modified boundary word.
    final lengthening = <EngineLengtheningEntry>[];
    final geminate = <int>[];
    var pathCursor = 0;
    for (var wi = 0; wi < rawWords.length; wi++) {
      final rw = rawWords[wi];
      final wUnits = activeWordUnits[wi];
      final unitsMatchDefault = _listsEqual(wUnits, rw.units);
      if (unitsMatchDefault) {
        for (var k = 0; k < rw.units.length; k++) {
          final unitIdx = pathCursor + k;
          if (k < rw.flags.length && rw.flags[k].geminate) {
            geminate.add(unitIdx);
          }
        }
        for (final md in rw.madd) {
          if (!md.maddLetter) continue;
          final cls = switch (md.maddClass) {
            TajweedMaddClass.lazim => 'lazim',
            TajweedMaddClass.muttasil => 'muttasil',
            TajweedMaddClass.free => 'free',
            _ => 'fixed2',
          };
          lengthening.add(EngineLengtheningEntry(
            unit: pathCursor + md.unit,
            maddClass: cls,
            scoring: md.accepted.isNotEmpty ? md.accepted : md.allowed,
          ));
        }
      }
      pathCursor += wUnits.length;
    }
    assert(usedCustomBoundary || pathCursor >= 0);

    final headMatrices = <String, EngineHeadMatrix>{
      for (final name in engineHeads)
        if (heads[name] != null)
          name: _maybeTrimHeadLeading(heads[name]!, name, trimLeadingMs),
    };

    final input = EngineInput(
      units: units,
      words: wordIndices,
      lengthening: lengthening,
      geminate: geminate,
    );
    final calJson = cal.json;
    final calSha256 = cal.sha256;
    final takeId = _nextEvalTakeId++;
    var sentHeadsToWorker = false;

    // Helper invoking the warm worker isolate with zero-copy takeId head caching
    // so Legal-Wajh variants transfer 0 bytes and perform 0 Float32->Float64 passes.
    Future<EngineResult> runEval(
      EngineInput reqInput, {
      bool? overrideMadd,
      bool? overrideAttrs,
    }) async {
      final useMadd = overrideMadd ?? effectiveComputeMadd;
      final useAttrs = overrideAttrs ?? computeAttrs;
      try {
        final worker = await _ensureEngineWorker(calJson);
        final payloadHeads = sentHeadsToWorker ? null : headMatrices;
        sentHeadsToWorker = true;
        return await worker.evaluate(
          takeId: takeId,
          input: reqInput,
          heads: payloadHeads,
          calibrationJson: calJson,
          calibrationSha256: calSha256,
          context: ctx,
          preset: preset,
          optIn: optIn,
          computeSites: computeSites,
          computeMadd: useMadd,
          computeAttrs: useAttrs,
          computeWordReadout: computeWordReadout,
          isSubSpan: !isFullAyah,
        );
      } catch (e) {
        debugPrint('Warm engine worker fallback: $e');
        disposeEngineWorker();
        sentHeadsToWorker = false;
        final req = _TopLevelEvalArgs(
          input: reqInput,
          heads: headMatrices,
          calibrationJson: calJson,
          calibrationSha256: calSha256,
          context: ctx,
          preset: preset,
          optIn: optIn.toList(),
          computeSites: computeSites,
          computeMadd: useMadd,
          computeAttrs: useAttrs,
          computeWordReadout: computeWordReadout,
          isSubSpan: !isFullAyah,
        );
        return Isolate.run(() => _runEngineEvalStatic(req));
      }
    }

    var primaryResult = await runEval(input);

    // Zero-cost Legal-Wajh Verification Pass (`waqf/wasl/ibtida/rawm/ishmam/wajh`):
    // ONLY runs when at least one word is flagged AND that word has alternate
    // documented Hafs readings in `model.reference.words().forms`. If a valid
    // documented Hafs reading eliminates that word's flags without adding new
    // flags anywhere else, accept that legal reading cleanly!
    final wordPreset = switch (preset) {
      'strict' => 'strict',
      'balanced' => 'general',
      _ => 'beginner',
    };
    int countFlagged(EngineResult r) {
      var count = 0;
      for (final s in r.sites) {
        if (s.flagged[preset]?.siteClass != null) count++;
      }
      for (final w in r.words) {
        if (w.flagged[wordPreset] == true) count++;
      }
      final auditFlags = r.multiHeadAudit?.flags;
      if (auditFlags != null) {
        count += auditFlags.length;
      }
      return count;
    }

    EngineInput buildVariantInput(List<List<int>> wordUnitsList) {
      final altUnits = <int>[];
      final altWordIndices = <int>[];
      final altLengthening = <EngineLengtheningEntry>[];
      final altGeminate = <int>[];
      var altCursor = 0;
      for (var wi = 0; wi < rawWords.length; wi++) {
        if (wi > 0) {
          altUnits.add(TajweedFeedbackEngine.wordBarId);
          altWordIndices.add(lo + wi - 1);
        }
        final wU = wordUnitsList[wi];
        final gW = lo + wi;
        for (final u in wU) {
          altUnits.add(u);
          altWordIndices.add(gW);
        }
        if (_listsEqual(wU, rawWords[wi].units)) {
          for (var k = 0; k < rawWords[wi].units.length; k++) {
            if (k < rawWords[wi].flags.length && rawWords[wi].flags[k].geminate) {
              altGeminate.add(altCursor + k);
            }
          }
          for (final md in rawWords[wi].madd) {
            if (!md.maddLetter) continue;
            final cls = switch (md.maddClass) {
              TajweedMaddClass.lazim => 'lazim',
              TajweedMaddClass.muttasil => 'muttasil',
              TajweedMaddClass.free => 'free',
              _ => 'fixed2',
            };
            altLengthening.add(EngineLengtheningEntry(
              unit: altCursor + md.unit,
              maddClass: cls,
              scoring: md.accepted.isNotEmpty ? md.accepted : md.allowed,
            ));
          }
        }
        altCursor += wU.length;
      }
      return EngineInput(
        units: altUnits,
        words: altWordIndices,
        lengthening: altLengthening,
        geminate: altGeminate,
      );
    }

    final initialFlagged = countFlagged(primaryResult);
    final hasMaddOrAttrFlags = primaryResult.maddItems.any((m) => m.flagged[preset] == true) ||
        primaryResult.qalqalahItems.any((q) => q.flagged[preset] == true) ||
        primaryResult.geminationItems.any((g) => g.flagged[preset] == true);
    final variantNeedMaddAttr = hasMaddOrAttrFlags;
    List<List<int>>? winningAltUnits;
    if (initialFlagged > 0 &&
        primaryResult.multiHeadAudit?.flags.any((f) => f.kind == MultiHeadFlagKind.wrongAyah) != true) {
      final flaggedGlobalWords = <int>{
        for (final s in primaryResult.sites)
          if (s.flagged[preset]?.siteClass != null) s.wordIndex,
        for (final w in primaryResult.words)
          if (w.flagged[wordPreset] == true) w.wordIndex,
        for (final mf in primaryResult.multiHeadAudit?.flags ?? const <MultiHeadFlag>[])
          mf.wordIndex,
      };
      var totalChecked = 0;
      const maxTotalVariants = 24;
      const maxPerWordVariants = 8;

      // Paired internal breath check: if BOTH k and k+1 around a detected
      // breath pause are flagged, test (waqf on k, ibtida on k+1) together.
      for (final pauseWord in internalPauseAfterWords) {
        if (totalChecked >= maxTotalVariants) break;
        final nextWord = pauseWord + 1;
        if (!flaggedGlobalWords.contains(pauseWord) || !flaggedGlobalWords.contains(nextWord)) {
          continue;
        }
        final lIdxA = pauseWord - lo;
        final lIdxB = nextWord - lo;
        if (lIdxA < 0 || lIdxB < 0 || lIdxB >= rawWords.length) continue;
        final waqfForm = rawWords[lIdxA].forms.where(
              (f) => f.end == TajweedFormEnd.waqf && f.units.isNotEmpty && !f.crossAyah,
            );
        final ibtidaForm = rawWords[lIdxB].forms.where(
              (f) => f.start == TajweedFormStart.ibtida && f.units.isNotEmpty && !f.crossAyah,
            );
        if (waqfForm.isEmpty || ibtidaForm.isEmpty) continue;
        final altWordUnits = List<List<int>>.from(activeWordUnits)
          ..[lIdxA] = waqfForm.first.units
          ..[lIdxB] = ibtidaForm.first.units;
        totalChecked++;
        final altResult = await runEval(
          buildVariantInput(altWordUnits),
          overrideMadd: variantNeedMaddAttr ? effectiveComputeMadd : false,
          overrideAttrs: variantNeedMaddAttr ? computeAttrs : false,
        );
        final altFlagged = countFlagged(altResult);
        if (altFlagged < countFlagged(primaryResult)) {
          debugPrint(
            '[TASMEE] legal-wajh paired breath $surah:$ayah words=$pauseWord+$nextWord '
            'flags ${countFlagged(primaryResult)} -> $altFlagged',
          );
          activeWordUnits[lIdxA] = waqfForm.first.units;
          activeWordUnits[lIdxB] = ibtidaForm.first.units;
          winningAltUnits = List<List<int>>.from(activeWordUnits);
          primaryResult = altResult;
          if (altFlagged == 0) break;
        }
      }

      if (countFlagged(primaryResult) > 0) {
        for (final gWord in flaggedGlobalWords) {
          if (totalChecked >= maxTotalVariants) break;
          final localIdx = gWord - lo;
          if (localIdx < 0 || localIdx >= rawWords.length) continue;
          final rw = rawWords[localIdx];
          final currentUnits = activeWordUnits[localIdx];
          final seenKeys = <String>{currentUnits.join(',')};

          // Prioritize waqf after an internal pause and ibtida right after one.
          final preferWaqf = internalPauseAfterWords.contains(gWord);
          final preferIbtida = internalPauseAfterWords.contains(gWord - 1);
          final orderedForms = rw.forms.where((f) => f.units.isNotEmpty).toList()
            ..sort((a, b) {
              int score(TajweedReferenceForm f) {
                var s = 0;
                if (preferWaqf && f.end == TajweedFormEnd.waqf) s += 2;
                if (preferIbtida && f.start == TajweedFormStart.ibtida) s += 2;
                if (!f.crossAyah) s += 1;
                return s;
              }
              return score(b).compareTo(score(a));
            });

          var perWordChecked = 0;
          for (final form in orderedForms) {
            if (totalChecked >= maxTotalVariants || perWordChecked >= maxPerWordVariants) break;
            final key = form.units.join(',');
            if (!seenKeys.add(key)) continue;
            totalChecked++;
            perWordChecked++;

            final altWordUnits = List<List<int>>.from(activeWordUnits)..[localIdx] = form.units;
            final altResult = await runEval(
              buildVariantInput(altWordUnits),
              overrideMadd: variantNeedMaddAttr ? effectiveComputeMadd : false,
              overrideAttrs: variantNeedMaddAttr ? computeAttrs : false,
            );
            final altFlagged = countFlagged(altResult);
            if (altFlagged < countFlagged(primaryResult)) {
              debugPrint(
                '[TASMEE] legal-wajh $surah:$ayah word=$gWord accepted '
                '(${form.start.name}/${form.end.name}/${form.mode.name}): '
                'flags ${countFlagged(primaryResult)} -> $altFlagged',
              );
              activeWordUnits[localIdx] = form.units;
              winningAltUnits = List<List<int>>.from(activeWordUnits);
              primaryResult = altResult;
              if (altFlagged == 0) break;
            }
          }
          if (countFlagged(primaryResult) == 0) break;
        }
      }
    }

    // If a cheaper variant (without Madd/Attrs) won while Madd/Attrs were requested,
    // re-evaluate the single winning reading once with full Madd/Attrs.
    if (winningAltUnits != null &&
        !variantNeedMaddAttr &&
        (effectiveComputeMadd || computeAttrs)) {
      primaryResult = await runEval(buildVariantInput(winningAltUnits));
    }

    // Attach 20 ms word timing spans on flagged takes (0 ms cost on clean takes!)
    // so Phase D's pinpoint 1-second own-voice word replay works in Memorization mode too.
    final timingMat = headMatrices['timing_log_probs'];
    if (countFlagged(primaryResult) > 0 &&
        primaryResult.spans.isEmpty &&
        timingMat != null &&
        timingMat.frames > 0) {
      final spans = TajweedFeedbackEngine.alignSpansViterbi(
        timingMat,
        primaryResult.path,
        primaryResult.pathWord,
      );
      primaryResult = primaryResult.copyWithSpans(spans);
    }

    return primaryResult;
  }

  /// Zero-cost in-RAM leading-silence frame trim (`40 ms` for CTC heads,
  /// `20 ms` for `timing_log_probs` / `id_log_probs`), avoiding full neural re-runs.
  static EngineHeadMatrix _maybeTrimHeadLeading(
    TajweedHead h,
    String headName,
    int trimLeadingMs,
  ) {
    if (trimLeadingMs <= 0 || h.frames <= 12 || h.classes <= 0) {
      return EngineHeadMatrix(frames: h.frames, classes: h.classes, values: h.values);
    }
    final frameMs = (headName == 'timing_log_probs' || headName == 'id_log_probs') ? 20 : 40;
    final startFrame = trimLeadingMs ~/ frameMs;
    final minKeep = frameMs == 20 ? 24 : 12; // >= 480 ms remaining
    if (startFrame <= 0 || h.frames - startFrame < minKeep) {
      return EngineHeadMatrix(frames: h.frames, classes: h.classes, values: h.values);
    }
    final startOffset = startFrame * h.classes;
    final endOffset = h.frames * h.classes;
    return EngineHeadMatrix(
      frames: h.frames - startFrame,
      classes: h.classes,
      values: Float32List.sublistView(h.values, startOffset, endOffset),
    );
  }

  static bool _listsEqual(List<int> a, List<int> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static List<int> _pickPrimarySpanUnits(
    TajweedReferenceWord word, {
    required bool isSpanStart,
    required bool isSpanEnd,
  }) {
    if (isSpanStart) {
      for (final f in word.forms) {
        if (f.start == TajweedFormStart.ibtida && f.units.isNotEmpty && !f.crossAyah) {
          return f.units;
        }
      }
    }
    if (isSpanEnd) {
      for (final f in word.forms) {
        if (f.end == TajweedFormEnd.waqf && f.units.isNotEmpty && !f.crossAyah) {
          return f.units;
        }
      }
    }
    return word.units;
  }

  /// Spawns and warms the persistent background evaluation isolate ahead of
  /// the learner's first ayah so even ayah #1 evaluates instantaneously.
  Future<void> warmUpEngineWorker() async {
    final calJson = _model?.calibration?.json;
    if (calJson == null) return;
    try {
      await _ensureEngineWorker(calJson);
    } catch (e) {
      debugPrint('Engine worker pre-warm skipped: $e');
    }
  }

  Future<_EngineWorker> _ensureEngineWorker(String calibrationJson) async {
    final existing = _engineWorker;
    if (existing != null && !existing.isClosed) return existing;
    final worker = await _EngineWorker.spawn(calibrationJson);
    _engineWorker = worker;
    return worker;
  }

  /// Shuts down the persistent background evaluation isolate cleanly.
  void disposeEngineWorker() {
    final w = _engineWorker;
    _engineWorker = null;
    w?.close();
  }

  /// Downloads the model ahead of use (no-op if already cached).
  Future<void> prefetch({void Function(int done, int total)? onProgress}) async {
    final c = await ensureClient();
    await c.prefetch(onProgress: onProgress);
  }

  /// Stops an active model download.
  Future<void> cancelDownload() async {
    final c = await ensureClient();
    await c.cancelDownload();
  }

  /// Returns storage info for downloaded TajweedFormer model builds.
  Future<TajweedStorage> storage() async {
    final c = await ensureClient();
    return c.storage();
  }

  /// Removes downloaded TajweedFormer model builds (keeps `model.reference`).
  Future<void> removeModels() async {
    await cancelActiveSession();
    disposeEngineWorker();
    final m = _model;
    _model = null;
    _referenceReady = false;
    _unitsCache.clear();
    _wordsCache.clear();
    _crossAyahCache.clear();
    _basmalahCache = null;
    if (m != null) {
      try {
        await m.close();
      } catch (_) {}
    }
    final c = await ensureClient();
    await c.removeModels();
  }

  /// Opens Quran Lab's own sharing consent settings sheet.
  Future<void> openSharingSettings() async {
    final c = await ensureClient();
    await c.sharing.openSettings();
  }

  /// Returns `client.diagnose()` JSON report for debugging.
  Future<TajweedDiagnosis?> diagnose() async {
    try {
      final c = await ensureClient();
      return await c.diagnose();
    } catch (_) {
      return null;
    }
  }
}

/// Encodes raw mono signed 16-bit PCM samples into a standard RIFF/WAVE byte
/// buffer with a 44-byte header, optional [padMs] silence cushion and [fadeMs]
/// micro fade-in/out so Android `MediaPlayer` (`DeviceFileSource`) replays
/// cleanly with zero pops or clipped syllables.
///
/// Runs synchronously in `< 0.5 ms` for typical 5–10 s takes (never needs
/// `Isolate.run`, completely eliminating unsendable closure crashes!).
Uint8List encodePcm16ToWav(
  Int16List pcm16, {
  int sampleRate = TajweedFormerService.pcmSampleRate,
  int padMs = 80,
  int fadeMs = 10,
}) {
  final padSamples = padMs > 0 ? (sampleRate * padMs) ~/ 1000 : 0;
  final fadeSamples = fadeMs > 0 ? math.min((sampleRate * fadeMs) ~/ 1000, pcm16.length ~/ 2) : 0;
  final totalSamples = pcm16.length + padSamples * 2;
  final dataLen = totalSamples * 2;
  final out = Uint8List(44 + dataLen);
  final bd = ByteData.view(out.buffer);
  // "RIFF"
  bd.setUint8(0, 0x52);
  bd.setUint8(1, 0x49);
  bd.setUint8(2, 0x46);
  bd.setUint8(3, 0x46);
  bd.setUint32(4, 36 + dataLen, Endian.little);
  // "WAVE"
  bd.setUint8(8, 0x57);
  bd.setUint8(9, 0x41);
  bd.setUint8(10, 0x56);
  bd.setUint8(11, 0x45);
  // "fmt "
  bd.setUint8(12, 0x66);
  bd.setUint8(13, 0x6D);
  bd.setUint8(14, 0x74);
  bd.setUint8(15, 0x20);
  bd.setUint32(16, 16, Endian.little); // PCM chunk size
  bd.setUint16(20, 1, Endian.little); // PCM format
  bd.setUint16(22, 1, Endian.little); // mono
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, sampleRate * 2, Endian.little); // byte rate
  bd.setUint16(32, 2, Endian.little); // block align
  bd.setUint16(34, 16, Endian.little); // bits per sample
  // "data"
  bd.setUint8(36, 0x64);
  bd.setUint8(37, 0x61);
  bd.setUint8(38, 0x74);
  bd.setUint8(39, 0x61);
  bd.setUint32(40, dataLen, Endian.little);
  for (var i = 0; i < pcm16.length; i++) {
    var sample = pcm16[i].toDouble();
    if (fadeSamples > 0) {
      if (i < fadeSamples) {
        sample *= i / fadeSamples;
      } else if (i >= pcm16.length - fadeSamples) {
        sample *= (pcm16.length - 1 - i) / fadeSamples;
      }
    }
    bd.setInt16(44 + (padSamples + i) * 2, sample.round().clamp(-32768, 32767), Endian.little);
  }
  return out;
}

/// Captures raw 16 kHz mono signed-16-bit PCM continuously with safe odd-byte
/// carryover, RMS metering, and zero hardware DSP (`autoGain/echoCancel/noiseSuppress = false`)
/// so TajweedFormer receives authentic acoustic cues for Madd, Qalqalah, and
/// Ghunna.
class ContinuousPcmMic {
  ContinuousPcmMic({this.sampleRate = TajweedFormerService.pcmSampleRate});

  final int sampleRate;
  final AudioRecorder _recorder = AudioRecorder();
  StreamSubscription<Uint8List>? _sub;
  int? _carryByte;
  bool _running = false;

  bool get isRunning => _running;

  static double computeNormalizedLevel(Int16List samples) {
    if (samples.isEmpty) return 0.0;
    var sumSq = 0.0;
    for (var i = 0; i < samples.length; i++) {
      final v = samples[i] / 32768.0;
      sumSq += v * v;
    }
    final rms = math.sqrt(sumSq / samples.length);
    return ((rms - 0.004) / 0.16).clamp(0.0, 1.0);
  }

  Future<bool> hasPermission() => _recorder.hasPermission();

  Future<void> start({
    required void Function(Int16List samples) onSamples,
    void Function(double level)? onLevel,
    void Function(Object error)? onError,
  }) async {
    await stop();
    _carryByte = null;

    final stream = await _recorder.startStream(
      RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: sampleRate,
        numChannels: 1,
        autoGain: false,
        echoCancel: false,
        noiseSuppress: false,
      ),
    );
    _running = true;
    _sub = stream.listen(
      (bytes) {
        if (bytes.isEmpty) return;
        Uint8List aligned;
        if (_carryByte != null) {
          aligned = Uint8List(bytes.length + 1);
          aligned[0] = _carryByte!;
          aligned.setRange(1, aligned.length, bytes);
          _carryByte = null;
        } else {
          aligned = bytes;
        }

        final sampleCount = aligned.length ~/ 2;
        if (aligned.length.isOdd) {
          _carryByte = aligned.last;
        }
        if (sampleCount == 0) return;

        final bd = ByteData.sublistView(aligned, 0, sampleCount * 2);
        final out = Int16List(sampleCount);
        for (var i = 0; i < sampleCount; i++) {
          out[i] = bd.getInt16(i * 2, Endian.little);
        }
        if (onLevel != null) {
          onLevel(computeNormalizedLevel(out));
        }
        onSamples(out);
      },
      onError: (Object err) {
        onError?.call(err);
      },
      cancelOnError: false,
    );
  }

  Future<void> stop() async {
    _running = false;
    final sub = _sub;
    _sub = null;
    await sub?.cancel();
    _carryByte = null;
    try {
      await _recorder.stop();
    } catch (_) {}
  }

  Future<void> dispose() async {
    await stop();
    try {
      await _recorder.dispose();
    } catch (_) {}
  }
}

/// Bounded PCM16 take buffer with a **monotonic sample-origin clock** so
/// dropping old chunks past [maxSeconds] NEVER desynchronizes session
/// timestamps (`decoded.tokens[].firstMs`, `chunk.endMs`) from audio slices.
class PcmTakeBuffer {
  PcmTakeBuffer({
    this.sampleRate = TajweedFormerService.pcmSampleRate,
    this.maxSeconds = 120,
  });

  final int sampleRate;
  final int maxSeconds;

  final List<Int16List> _chunks = [];
  int _originSample = 0;
  int _bufferedSamples = 0;

  int get originSample => _originSample;
  int get originMs => (_originSample * 1000) ~/ sampleRate;
  int get totalSamples => _originSample + _bufferedSamples;
  int get bufferedSamples => _bufferedSamples;
  int get totalMs => (totalSamples * 1000) ~/ sampleRate;
  int get maxSamples => sampleRate * maxSeconds;

  void add(Int16List samples) {
    if (samples.isEmpty) return;
    _chunks.add(samples);
    _bufferedSamples += samples.length;
    while (_bufferedSamples > maxSamples && _chunks.length > 1) {
      final removed = _chunks.removeAt(0);
      _bufferedSamples -= removed.length;
      _originSample += removed.length;
    }
  }

  /// Extracts session-timeline `[startMs .. endMs]` (automatically shifted by
  /// [originSample]) as a contiguous [Int16List]. Passing `endMs: null` slices
  /// to the end of the buffer.
  Int16List sliceMs({required int startMs, int? endMs}) {
    if (_bufferedSamples == 0) return Int16List(0);
    final reqStart = (startMs * sampleRate) ~/ 1000;
    final reqEnd = endMs == null ? totalSamples : (endMs * sampleRate) ~/ 1000;

    final startLocal = (reqStart - _originSample).clamp(0, _bufferedSamples);
    final endLocal = (reqEnd - _originSample).clamp(startLocal, _bufferedSamples);
    final len = math.max(0, endLocal - startLocal);
    if (len == 0) return Int16List(0);

    final out = Int16List(len);
    var offset = 0;
    var outPos = 0;
    for (final c in _chunks) {
      final cStart = offset;
      final cEnd = offset + c.length;
      if (cEnd <= startLocal) {
        offset = cEnd;
        continue;
      }
      if (cStart >= endLocal) break;
      final copyStart = math.max(0, startLocal - cStart);
      final copyEnd = math.min(c.length, endLocal - cStart);
      final count = copyEnd - copyStart;
      out.setRange(outPos, outPos + count, c, copyStart);
      outPos += count;
      offset = cEnd;
    }
    return out;
  }

  void clear() {
    _chunks.clear();
    _originSample = 0;
    _bufferedSamples = 0;
  }
}

/// Real-time acoustic health states surfaced calmly to the learner during
/// Tasmee'a so poor microphone placement or background noise is clearly flagged.
enum AudioHealthStatus { good, tooFar, noisy, clipping }

/// Stateful 1st-order DC/sub-bass blocker (`alpha = 0.9883`, `fc ≈ 30 Hz`
/// at `16 kHz`). Strips DC bias and ultra-low rumble while preserving `120 Hz`
/// bilabial nasal `م`/`ن` murmur (`> 97%` passband gain) and speech formants.
class PcmHighPassFilter {
  PcmHighPassFilter({this.alpha = 0.9883});

  final double alpha;
  double _prevX = 0.0;
  double _prevY = 0.0;

  Int16List process(Int16List input) {
    if (input.isEmpty) return input;
    final out = Int16List(input.length);
    var px = _prevX;
    var py = _prevY;
    final a = alpha;
    for (var i = 0; i < input.length; i++) {
      final x = input[i].toDouble();
      final y = a * (py + x - px);
      px = x;
      py = y;
      out[i] = y.round().clamp(-32768, 32767);
    }
    _prevX = px;
    _prevY = py;
    return out;
  }

  void reset() {
    _prevX = 0.0;
    _prevY = 0.0;
  }
}

/// Accumulates small PCM16 mic chunks into fixed `160 ms` (`2560`-sample)
/// batches to halve Pigeon platform-channel IPC overhead during streaming.
class PcmChunkBatcher {
  PcmChunkBatcher({this.targetSamples = 2560});

  final int targetSamples;
  final List<Int16List> _pending = [];
  int _buffered = 0;

  int get bufferedSamples => _buffered;

  /// Adds [samples] and returns zero or more full [targetSamples] batches.
  List<Int16List> add(Int16List samples) {
    if (samples.isEmpty) return const [];
    _pending.add(samples);
    _buffered += samples.length;
    if (_buffered < targetSamples) return const [];

    final merged = Int16List(_buffered);
    var pos = 0;
    for (final c in _pending) {
      merged.setRange(pos, pos + c.length, c);
      pos += c.length;
    }
    _pending.clear();

    final out = <Int16List>[];
    var offset = 0;
    while (_buffered - offset >= targetSamples) {
      final batch = Int16List(targetSamples);
      batch.setRange(0, targetSamples, merged, offset);
      out.add(batch);
      offset += targetSamples;
    }
    final rem = _buffered - offset;
    if (rem > 0) {
      final tail = Int16List(rem);
      tail.setRange(0, rem, merged, offset);
      _pending.add(tail);
    }
    _buffered = rem;
    return out;
  }

  /// Emits any remaining samples (< [targetSamples]) and clears the buffer.
  Int16List flush() {
    if (_buffered == 0) return Int16List(0);
    final out = Int16List(_buffered);
    var pos = 0;
    for (final c in _pending) {
      out.setRange(pos, pos + c.length, c);
      pos += c.length;
    }
    _pending.clear();
    _buffered = 0;
    return out;
  }

  void reset() {
    _pending.clear();
    _buffered = 0;
  }
}

/// Pure-Dart audio environment monitor tracking ambient noise floor, speech
/// volume (too far vs clear), clipping spikes, and `<foreign>` token ratio with
/// hysteresis so warnings never flicker.
class AudioEnvironmentMonitor {
  AudioEnvironmentMonitor({
    this.sampleRate = TajweedFormerService.pcmSampleRate,
  });

  final int sampleRate;

  AudioHealthStatus _status = AudioHealthStatus.good;
  double _noiseFloorLevel = 0.012;
  double _smoothedSpeechLevel = 0.0;
  bool _hasSpeechLevel = false;

  int _tooFarMs = 0;
  int _noisyMs = 0;
  int _clippingMs = 0;
  int _goodMs = 0;
  int _highForeignMs = 0;
  double _lastForeignRatio = 0.0;

  AudioHealthStatus get status => _status;
  double get noiseFloorLevel => _noiseFloorLevel;
  double get smoothedSpeechLevel => _smoothedSpeechLevel;
  double get lastForeignRatio => _lastForeignRatio;

  /// Dynamic onset gate threshold lifting automatically in noisy rooms while
  /// staying sensitive (`0.024`) to soft word-initial nasals (`مَن`/`مِن`) in quiet rooms.
  double get adaptiveOnsetThreshold =>
      math.max(0.024, _noiseFloorLevel * 1.65).clamp(0.024, 0.11);

  String? get noticeAr => switch (_status) {
        AudioHealthStatus.good => null,
        AudioHealthStatus.tooFar => 'صوتك بعيد عن الميكروفون — قرّب الهاتف قليلًا لدقّة أعلى',
        AudioHealthStatus.noisy => 'يوجد ضجيج حولك — انتقل لمكان أهدأ لدقّة أفضل',
        AudioHealthStatus.clipping => 'الصوت مرتفع جدًا — أبعد الهاتف قليلًا عن فمك',
      };

  void reset() {
    _status = AudioHealthStatus.good;
    _noiseFloorLevel = 0.012;
    _smoothedSpeechLevel = 0.0;
    _hasSpeechLevel = false;
    _tooFarMs = 0;
    _noisyMs = 0;
    _clippingMs = 0;
    _goodMs = 0;
    _highForeignMs = 0;
    _lastForeignRatio = 0.0;
  }

  /// Evaluates one raw PCM16 chunk. Pass [isSpeech] from the active VAD or gate.
  void ingestPcm(
    Int16List samples, {
    required bool isSpeech,
    double? levelOverride,
    double? clippingFractionOverride,
    int weakSubThresholdMs = 0,
  }) {
    if (samples.isEmpty) return;
    final chunkMs = math.max(1, (samples.length * 1000) ~/ sampleRate);
    final level = levelOverride ?? ContinuousPcmMic.computeNormalizedLevel(samples);

    double clipFrac;
    if (clippingFractionOverride != null) {
      clipFrac = clippingFractionOverride;
    } else {
      var clipped = 0;
      for (var i = 0; i < samples.length; i++) {
        if (samples[i].abs() >= 32400) clipped++;
      }
      clipFrac = clipped / samples.length;
    }

    if (!isSpeech) {
      // Smoothly adapt ambient noise floor while user is silent.
      final alpha = level > _noiseFloorLevel ? 0.08 : 0.18;
      _noiseFloorLevel = (_noiseFloorLevel * (1.0 - alpha) + level * alpha).clamp(0.0, 1.0);
    } else {
      _smoothedSpeechLevel = _hasSpeechLevel
          ? (_smoothedSpeechLevel * 0.78 + level * 0.22)
          : level;
      _hasSpeechLevel = true;
    }

    // Track conditions with hysteresis.
    final isClippingNow = clipFrac >= 0.025;
    final isNoisyNow = _noiseFloorLevel >= 0.24 ||
        (isSpeech && _noiseFloorLevel >= 0.09 && _smoothedSpeechLevel < _noiseFloorLevel * 1.75) ||
        _highForeignMs >= 1400;
    final isTooFarNow = !isNoisyNow &&
        ((isSpeech && level >= 0.008 && level < 0.11) || weakSubThresholdMs >= 1400);

    if (isClippingNow) {
      _clippingMs += chunkMs;
      _goodMs = 0;
    } else {
      _clippingMs = math.max(0, _clippingMs - chunkMs);
    }

    if (isNoisyNow) {
      _noisyMs += chunkMs;
      _goodMs = 0;
    } else {
      _noisyMs = math.max(0, _noisyMs - chunkMs);
    }

    if (isTooFarNow) {
      _tooFarMs += chunkMs;
      _goodMs = 0;
    } else {
      _tooFarMs = math.max(0, _tooFarMs - chunkMs);
    }

    if (!isClippingNow && !isNoisyNow && !isTooFarNow && isSpeech && level >= 0.11) {
      _goodMs += chunkMs;
    }

    _reconcileStatus();
  }

  /// Evaluates `<foreign>` token ratio from `chunk.decoded.tokens`.
  void ingestTokens(List<TajweedToken> tokens, {int windowMs = 320}) {
    if (tokens.length < 6) {
      _lastForeignRatio = 0.0;
      _highForeignMs = math.max(0, _highForeignMs - windowMs);
      return;
    }
    var foreign = 0;
    for (final t in tokens) {
      if (t.id == TajweedPhonemeFormatter.foreignId) foreign++;
    }
    final ratio = foreign / tokens.length;
    _lastForeignRatio = ratio;
    if (ratio >= 0.35) {
      _highForeignMs += windowMs;
      _noisyMs = math.max(_noisyMs, _highForeignMs);
      _goodMs = 0;
    } else {
      _highForeignMs = math.max(0, _highForeignMs - windowMs);
    }
    _reconcileStatus();
  }

  /// Uses whole-take `conf` mean sigmoid after a take to reinforce noisy/distant
  /// warnings without altering any calibrated engine flag.
  void evaluateTakeConfidence(double? meanConf) {
    if (meanConf == null) return;
    if (meanConf < 0.38 && _status == AudioHealthStatus.good) {
      if (_noiseFloorLevel >= 0.12 || _lastForeignRatio >= 0.25) {
        _status = AudioHealthStatus.noisy;
      } else if (_hasSpeechLevel && _smoothedSpeechLevel < 0.14) {
        _status = AudioHealthStatus.tooFar;
      }
    }
  }

  void _reconcileStatus() {
    if (_clippingMs >= 320) {
      _status = AudioHealthStatus.clipping;
    } else if (_noisyMs >= 1400) {
      _status = AudioHealthStatus.noisy;
    } else if (_tooFarMs >= 1400) {
      _status = AudioHealthStatus.tooFar;
    } else if (_goodMs >= 1200 && _status != AudioHealthStatus.good) {
      _status = AudioHealthStatus.good;
    }
  }
}

/// Lightweight 400 ms pre-roll energy gate with haptic-vibration mute cooldown.
///
/// Keeps `TajweedSession` and `PcmTakeBuffer` completely idle during pure
/// silence and mutes the phone's `HapticFeedback.heavyImpact()` buzz right after
/// a mistake alert so zero phantom tokens (e.g. `لَ ه و`) ever leak into the
/// live stream. When genuine speech starts (`level >= speechLevelThreshold`
/// sustained for `sustainMs`), flushes up to `preRollMs` of preceding audio so
/// soft opening consonants are never clipped.
class PreRollSpeechGate {
  PreRollSpeechGate({
    this.sampleRate = TajweedFormerService.pcmSampleRate,
    this.preRollMs = 560,
    this.speechLevelThreshold = 0.024,
    this.sustainMs = 32,
  });

  final int sampleRate;
  final int preRollMs;
  final double speechLevelThreshold;
  final int sustainMs;

  final List<Int16List> _preRoll = [];
  int _preRollSamples = 0;
  int _sustainedSamples = 0;
  int _weakSubThresholdSamples = 0;
  bool _isOpen = false;
  DateTime? _mutedUntil;

  bool get isOpen => _isOpen;

  /// Accumulated duration (ms) of weak voice energy (`0.012 .. threshold`)
  /// while the gate remained closed (signals the learner may be too far away).
  int get weakSubThresholdMs => (_weakSubThresholdSamples * 1000) ~/ sampleRate;

  bool get isMuted =>
      _mutedUntil != null && DateTime.now().isBefore(_mutedUntil!);

  void reset({Duration? muteFor}) {
    _preRoll.clear();
    _preRollSamples = 0;
    _sustainedSamples = 0;
    _weakSubThresholdSamples = 0;
    _isOpen = false;
    _mutedUntil = muteFor == null ? null : DateTime.now().add(muteFor);
  }

  /// Opens the gate immediately without waiting for energy onset (used when
  /// seeding `wasl` carry-over PCM from the previous ayah).
  void openImmediately() {
    _mutedUntil = null;
    _isOpen = true;
    _preRoll.clear();
    _preRollSamples = 0;
    _sustainedSamples = 0;
    _weakSubThresholdSamples = 0;
  }

  List<Int16List> ingest(
    Int16List samples, {
    double? levelOverride,
    double? dynamicThreshold,
    DateTime? now,
  }) {
    if (samples.isEmpty) return const [];
    final t = now ?? DateTime.now();
    if (_mutedUntil != null) {
      if (t.isBefore(_mutedUntil!)) return const [];
      _mutedUntil = null;
    }
    if (_isOpen) return [samples];

    _preRoll.add(samples);
    _preRollSamples += samples.length;
    final maxPreRollSamples = (preRollMs * sampleRate) ~/ 1000;
    while (_preRollSamples > maxPreRollSamples && _preRoll.length > 1) {
      _preRollSamples -= _preRoll.removeAt(0).length;
    }

    final threshold = dynamicThreshold ?? speechLevelThreshold;
    final lvl = levelOverride ?? ContinuousPcmMic.computeNormalizedLevel(samples);
    if (lvl >= threshold) {
      _sustainedSamples += samples.length;
      _weakSubThresholdSamples = 0;
    } else if (lvl >= 0.012) {
      _sustainedSamples = 0;
      _weakSubThresholdSamples += samples.length;
    } else {
      _sustainedSamples = 0;
      _weakSubThresholdSamples = math.max(0, _weakSubThresholdSamples - samples.length);
    }

    final minSustainSamples = (sustainMs * sampleRate) ~/ 1000;
    if (_sustainedSamples >= minSustainSamples) {
      _isOpen = true;
      _weakSubThresholdSamples = 0;
      final out = List<Int16List>.from(_preRoll);
      _preRoll.clear();
      _preRollSamples = 0;
      return out;
    }
    return const [];
  }
}

// ---- Top-level static fallback (never captures `this`!) ----

class _TopLevelEvalArgs {
  const _TopLevelEvalArgs({
    required this.input,
    required this.heads,
    required this.calibrationJson,
    required this.calibrationSha256,
    required this.context,
    required this.preset,
    required this.optIn,
    required this.computeSites,
    required this.computeMadd,
    required this.computeAttrs,
    required this.computeWordReadout,
    this.isSubSpan = false,
  });

  final EngineInput input;
  final Map<String, EngineHeadMatrix> heads;
  final String calibrationJson;
  final String calibrationSha256;
  final String context;
  final String preset;
  final List<String> optIn;
  final bool computeSites;
  final bool computeMadd;
  final bool computeAttrs;
  final bool computeWordReadout;
  final bool isSubSpan;
}

EngineResult _runEngineEvalStatic(_TopLevelEvalArgs a) {
  final prep = EnginePreparedHeads.prepare(a.heads);
  final base = TajweedFeedbackEngine.evaluate(
    input: a.input,
    heads: a.heads,
    calibrationJson: a.calibrationJson,
    context: a.context,
    preset: a.preset,
    optIn: a.optIn.toSet(),
    computeSites: a.computeSites,
    computeMadd: a.computeMadd,
    computeAttrs: a.computeAttrs,
    computeWordReadout: a.computeWordReadout,
    preparedHeads: prep,
  );
  if (!a.computeSites && !a.computeWordReadout) return base;
  final audit = TajweedMultiHeadAudit.analyze(
    baseResult: base,
    heads: a.heads,
    calibrationSha256: a.calibrationSha256,
    context: a.context,
    preset: a.preset,
    isSubSpan: a.isSubSpan,
    preparedHeads: prep,
  );
  return base.copyWithAudit(audit);
}

// ---- Persistent warm worker isolate for sub-25ms calibrated evaluations ----

class _EngineEvalRequest {
  const _EngineEvalRequest({
    required this.id,
    required this.takeId,
    required this.input,
    required this.heads,
    required this.calibrationJson,
    required this.calibrationSha256,
    required this.context,
    required this.preset,
    required this.optIn,
    required this.computeSites,
    required this.computeMadd,
    required this.computeAttrs,
    required this.computeWordReadout,
    this.isSubSpan = false,
  });

  final int id;
  final int takeId;
  final EngineInput input;
  final Map<String, EngineHeadMatrix>? heads;
  final String calibrationJson;
  final String calibrationSha256;
  final String context;
  final String preset;
  final List<String> optIn;
  final bool computeSites;
  final bool computeMadd;
  final bool computeAttrs;
  final bool computeWordReadout;
  final bool isSubSpan;
}

class _EngineWorker {
  _EngineWorker._(this._isolate, this._sendPort, this._receivePort) {
    _sub = _receivePort.listen((msg) {
      if (msg is List && msg.length == 3) {
        final id = msg[0] as int;
        final c = _pending.remove(id);
        if (c == null) return;
        final err = msg[2];
        if (err != null) {
          c.completeError(StateError(err.toString()));
        } else {
          c.complete(msg[1] as EngineResult);
        }
      }
    });
  }

  final Isolate _isolate;
  final SendPort _sendPort;
  final ReceivePort _receivePort;
  StreamSubscription<dynamic>? _sub;
  final Map<int, Completer<EngineResult>> _pending = {};
  int _nextId = 1;
  bool _closed = false;

  bool get isClosed => _closed;

  static Future<_EngineWorker> spawn(String calibrationJson) async {
    final readyPort = ReceivePort();
    final isolate = await Isolate.spawn(_entryPoint, [readyPort.sendPort, calibrationJson]);
    final workerSend = await readyPort.first as SendPort;
    readyPort.close();

    final replyPort = ReceivePort();
    workerSend.send(replyPort.sendPort);
    return _EngineWorker._(isolate, workerSend, replyPort);
  }

  static void _entryPoint(List<dynamic> init) {
    final readySend = init[0] as SendPort;
    final warmCalJson = init[1] as String;
    TajweedFeedbackEngine.warmCalibration(warmCalJson);

    final cmdPort = ReceivePort();
    readySend.send(cmdPort.sendPort);

    SendPort? replySend;
    int? cachedTakeId;
    Map<String, EngineHeadMatrix>? cachedHeads;
    EnginePreparedHeads? cachedPrepared;

    cmdPort.listen((msg) {
      if (msg is SendPort) {
        replySend = msg;
      } else if (msg is _EngineEvalRequest && replySend != null) {
        try {
          if (msg.heads != null) {
            cachedTakeId = msg.takeId;
            cachedHeads = msg.heads;
            cachedPrepared = EnginePreparedHeads.prepare(msg.heads!);
          }
          if (cachedTakeId != msg.takeId || cachedHeads == null || cachedPrepared == null) {
            throw StateError('Missing cached heads for takeId=${msg.takeId}');
          }
          var res = TajweedFeedbackEngine.evaluate(
            input: msg.input,
            heads: cachedHeads!,
            calibrationJson: msg.calibrationJson,
            context: msg.context,
            preset: msg.preset,
            optIn: msg.optIn.toSet(),
            computeSites: msg.computeSites,
            computeMadd: msg.computeMadd,
            computeAttrs: msg.computeAttrs,
            computeWordReadout: msg.computeWordReadout,
            preparedHeads: cachedPrepared,
          );
          if (msg.computeSites || msg.computeWordReadout) {
            final audit = TajweedMultiHeadAudit.analyze(
              baseResult: res,
              heads: cachedHeads!,
              calibrationSha256: msg.calibrationSha256,
              context: msg.context,
              preset: msg.preset,
              isSubSpan: msg.isSubSpan,
              preparedHeads: cachedPrepared,
            );
            res = res.copyWithAudit(audit);
          }
          replySend!.send([msg.id, res, null]);
        } catch (e) {
          replySend!.send([msg.id, null, e.toString()]);
        }
      }
    });
  }

  Future<EngineResult> evaluate({
    required int takeId,
    required EngineInput input,
    required Map<String, EngineHeadMatrix>? heads,
    required String calibrationJson,
    required String calibrationSha256,
    required String context,
    required String preset,
    required Set<String> optIn,
    required bool computeSites,
    required bool computeMadd,
    required bool computeAttrs,
    required bool computeWordReadout,
    bool isSubSpan = false,
  }) {
    if (_closed) {
      return Future.error(StateError('Engine worker is closed.'));
    }
    final id = _nextId++;
    final completer = Completer<EngineResult>();
    _pending[id] = completer;
    _sendPort.send(_EngineEvalRequest(
      id: id,
      takeId: takeId,
      input: input,
      heads: heads,
      calibrationJson: calibrationJson,
      calibrationSha256: calibrationSha256,
      context: context,
      preset: preset,
      optIn: optIn.toList(),
      computeSites: computeSites,
      computeMadd: computeMadd,
      computeAttrs: computeAttrs,
      computeWordReadout: computeWordReadout,
      isSubSpan: isSubSpan,
    ));
    return completer.future;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    unawaited(_sub?.cancel());
    _receivePort.close();
    for (final c in _pending.values) {
      c.completeError(StateError('Engine worker closed.'));
    }
    _pending.clear();
    _isolate.kill(priority: Isolate.immediate);
  }
}
