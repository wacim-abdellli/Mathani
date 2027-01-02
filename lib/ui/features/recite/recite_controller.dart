import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:path_provider/path_provider.dart';
import 'package:quranlab_tajweedformer/quranlab_tajweedformer.dart';

import '../../../data/services/mutashabihat_service.dart';
import '../../../data/services/tajweed_former_service.dart';
import '../../../domain/models/quran_models.dart';
import '../../../domain/use_cases/fsrs_and_recall.dart';
import '../../../domain/use_cases/quran_ayah_locator.dart';
import '../../../domain/use_cases/quran_word_aligner.dart';
import '../../../domain/use_cases/tajweed_phoneme_formatter.dart';
import '../../core/widgets/quran_motif_icon.dart';
import '../app_shell/view_models/app_view_model.dart';
import 'recite_models.dart';

/// Stateful controller & explicit FSM for the redesigned Tasmee'a experience.
///
/// Key guarantees:
/// - **Zero snap-back races:** In [ReciteFlow.smooth] mode, evaluation never
///   aborts an in-progress next ayah. In [ReciteFlow.pauseOnNote] mode,
///   evaluation finishes *before* advancing.
/// - **Own-voice replay:** Keeps a bounded in-memory ring of WAV clips for the
///   last 15 ayahs (zero disk writes; cleared on dispose).
/// - **Warsh / Qalun honesty (`CD-02`):** Offers an instant zero-download
///   Self-Recite mode instead of forcing a 56 MB Hafs model download.
/// - **Full edge-case coverage:** Ta'awwudh on any starting ayah, mid-ayah
///   breath tolerance, clean restart slicing, `wasl` boundary suppression,
///   `TajweedBackendChanged` / `TajweedInterrupted` / `TajweedResumed` handling,
///   settled-only hidden reveal, tiered 3-step hints, and 1-tap false-positive
///   dismissal.
class ReciteController extends ChangeNotifier {
  ReciteController({
    required this.vm,
    int? initialBranchIndex,
    SurahTreeSpec? specOverride,
    List<CanonicalVerse>? versesOverride,
    this.startInReciteAnywhere = false,
  })  : _currentSpec = specOverride ?? vm.activeSurah,
        _allVerses = versesOverride ?? vm.verses {
    final branches = _currentSpec.branches;
    if (startInReciteAnywhere) {
      _scopeKind = ReciteScopeKind.fullSurah;
      _selectedBranchIdx = null;
      _reciteAnywhereWaiting = true;
    } else if (initialBranchIndex != null &&
        initialBranchIndex >= 0 &&
        initialBranchIndex < branches.length) {
      _scopeKind = ReciteScopeKind.branch;
      _selectedBranchIdx = initialBranchIndex;
    } else {
      _scopeKind = ReciteScopeKind.fullSurah;
      _selectedBranchIdx = null;
    }
    _effectiveRiwaya = vm.riwaya;
    _canvasStyle = vm.reciteCanvasStyleName == ReciteCanvasStyle.mushafFlow.name
        ? ReciteCanvasStyle.mushafFlow
        : ReciteCanvasStyle.singleFocus;
    _mushafFontScale = vm.reciteFontScale.clamp(0.85, 1.35);
    _longAyahCheckpoints = vm.reciteLongAyahCheckpoints;
    _autoDetectAyah = vm.reciteAutoDetectAyah;
    _hapticOnMistake = vm.reciteHapticOnMistake;
    _hidePolicy = ReciteHidePolicy.values.firstWhere(
      (e) => e.name == vm.reciteHidePolicyName,
      orElse: () => ReciteHidePolicy.revealSettled,
    );
    _tajweedPreset = vm.reciteTajweedPreset == 'balanced' ? 'balanced' : 'strict';
    _rhythm = ReciteRhythm.values.firstWhere(
      (e) => e.name == vm.reciteRhythmName,
      orElse: () => ReciteRhythm.fast,
    );
    _handsFreeOnMistake = vm.reciteHandsFreeOnMistake;
    _showTajweedGuide = vm.reciteShowTajweedGuide;
  }

  final bool startInReciteAnywhere;
  static QuranAyahLocator? _sharedLocator;
  static Future<void>? _locatorWarmFuture;

  final AppViewModel vm;
  final TajweedFormerService _tf = TajweedFormerService.instance;
  final ContinuousPcmMic _mic = ContinuousPcmMic();
  final PcmTakeBuffer _takeBuf = PcmTakeBuffer(maxSeconds: 120);
  final PreRollSpeechGate _speechGate = PreRollSpeechGate();
  final PcmHighPassFilter _hpFilter = PcmHighPassFilter();
  final PcmChunkBatcher _pushBatcher = PcmChunkBatcher();
  final AudioEnvironmentMonitor _audioMonitor = AudioEnvironmentMonitor();
  final List<double> _waveformBars = List<double>.filled(12, 0.08, growable: true);
  final ValueNotifier<double> micLevelNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<List<double>> waveformNotifier =
      ValueNotifier<List<double>>(List<double>.filled(12, 0.08));
  final ValueNotifier<Duration> sessionElapsedNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final AudioPlayer _replayPlayer = AudioPlayer();
  final List<Int16List> _handoffQueue = [];

  /// In-memory ring of recent WAV clips keyed by verse number (max 15 ayahs)
  /// plus private temp files for reliable Android `DeviceFileSource` playback
  /// (entire temp directory is wiped cleanly on dispose).
  final LinkedHashMap<int, Uint8List> _wavCache = LinkedHashMap<int, Uint8List>();
  final Map<int, String> _wavPathByVerse = {};
  final Map<int, int> _wavDurationSecByVerse = {};
  Directory? _tempTakesDir;
  static const int _maxCachedWavs = 15;

  StreamSubscription<TajweedChunk>? _chunkSub;
  StreamSubscription<TajweedEvent>? _eventSub;
  StreamSubscription<void>? _replayCompleteSub;
  TajweedSession? _currentSession;
  TajweedPlaceFollower? _placeFollower;
  Timer? _stuckHintTimer;
  Timer? _midAyahHelpTimer;
  Timer? _autoPauseTimer;
  Timer? _autoRetryTimer;
  Timer? _endpointTimer;
  Timer? _elapsedUiTimer;
  DateTime? _sessionStartedAt;
  Duration _accumulatedElapsed = Duration.zero;

  // ---- Publicly readable state ----
  SurahTreeSpec _currentSpec;
  List<CanonicalVerse> _allVerses;
  late QuranRiwaya _effectiveRiwaya;
  bool _selfReciteMode = false;

  late ReciteScopeKind _scopeKind;
  int? _selectedBranchIdx;
  int _customStartVerse = 1;
  int _customEndVerse = 1;
  List<int> _retryNotedVerses = const [];

  ReciteStage _stage = ReciteStage.loadingModel;
  String? _errorMsg;
  int _dlDone = 0;
  int _dlTotal = 0;
  bool _switchingSurah = false;

  // Preferences (default: live word-by-word reveal, persistent red notes until fixed!)
  ReciteMode _mode = ReciteMode.memorization;
  ReciteFlow _flow = ReciteFlow.pauseOnNote;
  ReciteRhythm _rhythm = ReciteRhythm.fast;
  ReciteHidePolicy _hidePolicy = ReciteHidePolicy.revealSettled;
  String _tajweedPreset = 'strict';
  bool _optInQalqalah = false;
  bool _handsFreeOnMistake = true;
  bool _autoRetryOnNote = false;
  bool _autoRetryActive = false;
  bool _showLiveMirror = false;
  bool _showTajweedGuide = false;
  bool _showRawPhonetics = false;
  bool _showDiagnostics = false;
  bool _longAyahCheckpoints = true;
  bool _autoDetectAyah = true;
  bool _hapticOnMistake = true;
  bool _reciteAnywhereWaiting = false;
  bool _autoDetectBusy = false;
  bool _locatorFailed = false;
  List<AyahLocateCandidate> _detectCandidates = const [];
  ReciteCanvasStyle _canvasStyle = ReciteCanvasStyle.singleFocus;
  double _mushafFontScale = 1.0;
  bool _isHoldingPeek = false;
  String? _diagJson;
  String? _inlineNoticeAr;
  final Map<int, List<TajweedRuleGuideItem>> _tajweedGuideCache = {};

  // Live session state
  bool _isListening = false;
  bool _isPaused = false;
  bool _isUsingSampleClip = false;
  bool _isEvaluating = false;
  double _evalProgress = 0.0;
  String _evalStageLabelAr = '';
  bool _isSpeaking = false;
  bool _isOpening = false;
  bool _pausedOnNote = false;
  bool _suggestHintGlow = false;
  bool _showMidAyahRescue = false;
  bool _replayingOwnVoice = false;
  bool _replayingWordClip = false;
  int? _replayingVerse;
  double _micLevel = 0.0;
  String? _snackNotice;

  int _takeEpoch = 0;
  bool _sawSpeechInTake = false;
  bool _isFirstAyahOfTake = true;
  int _lastSpeechEndMs = 0;
  int? _openingEndMs;
  int? _restartStartMs;
  int? _ayahStartMs;
  int? _firstMeaningfulTokenMs;
  int _lastMeaningfulTokenCount = 0;
  DateTime? _lastTokenProgressAt;

  // Live Arabic phonetic output (tucked behind optional toggle for clean UI)
  String _settledArabic = '';
  String _tailArabic = '';
  String _lastHeardArabic = '';
  String? _calmHintAr;
  String _backendName = 'cpu';

  // Live tracking cursors (0-based display word indices)
  int _liveSettledRevealCount = 0;
  int _liveCursorDisplayIdx = 0;
  int _ayahResumePhoneticWord = 0;
  int _passedPrefixDisplayCount = 0;
  PlaceTrackResult? _lastPlace;
  List<TajweedToken> _lastTokens = const [];

  // Progress & results
  int _activeIdx = 0;
  int? _availableResumeVerse;
  bool _showResults = false;
  bool _sessionSaved = false;
  int? _savedNextReviewDays;
  final Map<int, AyahTakeResult> _resultsByVerse = {};
  final Map<int, int> _hintWordCountByVerse = {};
  final Map<int, bool> _hintCueShownByVerse = {};
  final Map<int, Set<int>> _peekedFlagWordsByVerse = {};
  final Map<int, List<String>> _displayWordsCache = {};
  final Map<int, List<int>> _wordAlignCache = {};
  bool _disposed = false;

  // ---- Getters ----
  SurahTreeSpec get currentSpec => _currentSpec;
  List<CanonicalVerse> get allVerses => _allVerses;
  QuranRiwaya get effectiveRiwaya => _effectiveRiwaya;
  bool get isHafs => _effectiveRiwaya == QuranRiwaya.hafs;
  bool get isSelfReciteMode => _selfReciteMode;
  bool get canJudge =>
      isHafs &&
      !_selfReciteMode &&
      _mode != ReciteMode.free &&
      _tf.isCalibrationReady &&
      _tf.isReferenceReady;

  /// Human-readable reason when live calibrated judgement cannot run, or
  /// `null` when judgement is active (or intentionally off in Free / Self-Recite).
  String? get judgeUnavailableReasonAr {
    if (_selfReciteMode || !isHafs || _mode == ReciteMode.free || canJudge) {
      return null;
    }
    if (!_tf.isReferenceReady) {
      return 'حزمة مرجع الآيات غير محمّلة بعد — الفحص الآلي متوقّف مؤقتًا. اتصل بالإنترنت واضغط «تحميل المرجع».';
    }
    return 'بيانات المعايرة غير متوفّرة لهذا البناء — يعرض التطبيق ما سُمع فقط دون فحص.';
  }

  ReciteScopeKind get scopeKind => _scopeKind;
  int? get selectedBranchIdx => _selectedBranchIdx;
  int get customStartVerse => _customStartVerse;
  int get customEndVerse => _customEndVerse;

  ReciteStage get stage => _stage;
  String? get errorMsg => _errorMsg;
  int get dlDone => _dlDone;
  int get dlTotal => _dlTotal;
  bool get switchingSurah => _switchingSurah;

  ReciteMode get mode => _mode;
  ReciteFlow get flow => _flow;
  ReciteRhythm get rhythm => _rhythm;
  ReciteHidePolicy get hidePolicy => _hidePolicy;
  String get tajweedPreset => _tajweedPreset;
  bool get optInQalqalah => _optInQalqalah;
  bool get handsFreeOnMistake => _handsFreeOnMistake;
  bool get autoRetryOnNote => _autoRetryOnNote;
  bool get autoRetryActive => _autoRetryActive;
  bool get showLiveMirror => _showLiveMirror;
  bool get showTajweedGuide => _showTajweedGuide;
  bool get showRawPhonetics => _showRawPhonetics;
  bool get showDiagnostics => _showDiagnostics;
  bool get longAyahCheckpoints => _longAyahCheckpoints;
  bool get autoDetectAyah => _autoDetectAyah;
  bool get hapticOnMistake => _hapticOnMistake;
  bool get isReciteAnywhereWaiting => _reciteAnywhereWaiting;
  bool get isLocatorReady => _sharedLocator != null;
  bool get locatorLoadFailed => _locatorFailed;
  List<AyahLocateCandidate> get detectCandidates => _detectCandidates;
  Duration get sessionElapsed => sessionElapsedNotifier.value;
  ReciteCanvasStyle get canvasStyle => _canvasStyle;
  double get mushafFontScale => _mushafFontScale;
  bool get isHoldingPeek => _isHoldingPeek;
  AudioHealthStatus get audioHealthStatus => _audioMonitor.status;
  String? get audioHealthNoticeAr => _audioMonitor.noticeAr;
  List<double> get waveformBars => waveformNotifier.value;
  String? get diagJson => _diagJson;
  String? get inlineNoticeAr => _inlineNoticeAr;

  void dismissInlineNotice() {
    if (_inlineNoticeAr == null) return;
    _inlineNoticeAr = null;
    _safeNotify();
  }

  int? wavDurationSeconds(int verseNumber) => _wavDurationSecByVerse[verseNumber];

  List<TajweedRuleGuideItem> tajweedGuideFor(int verseNumber) =>
      _tajweedGuideCache[verseNumber] ?? const [];

  TajweedScorecard get sessionScorecard => TajweedScorecard.fromResults(_resultsByVerse.values);

  bool get isListening => _isListening;
  bool get isPaused => _isPaused;
  bool get isUsingSampleClip => _isUsingSampleClip;
  bool get isEvaluating => _isEvaluating;
  double get evalProgress => _evalProgress;
  String get evalStageLabelAr => _evalStageLabelAr;
  bool get isSpeaking => _isSpeaking;
  bool get isOpening => _isOpening;
  bool get pausedOnNote => _pausedOnNote;
  bool get suggestHintGlow => _suggestHintGlow;
  bool get showMidAyahRescue => _showMidAyahRescue;
  bool get replayingOwnVoice => _replayingOwnVoice;
  bool get isReplayingWordClip => _replayingWordClip;
  int? get replayingVerse => _replayingVerse;
  double get micLevel => micLevelNotifier.value;

  String get settledArabic => _settledArabic;
  String get tailArabic => _tailArabic;
  String get lastHeardArabic => _lastHeardArabic;
  String? get calmHintAr => _calmHintAr;
  String get backendName => _backendName;

  int get liveSettledRevealCount => _liveSettledRevealCount;
  int get liveCursorDisplayIdx => _liveCursorDisplayIdx;
  int get ayahResumePhoneticWord => _ayahResumePhoneticWord;
  int get passedPrefixDisplayCount => _passedPrefixDisplayCount;
  bool get hasMidAyahResume => _ayahResumePhoneticWord > 0;

  void _setEvalStage(double progress, String labelAr) {
    _evalProgress = progress.clamp(0.0, 1.0);
    _evalStageLabelAr = labelAr;
    _safeNotify();
  }

  int get ayahResumeDisplayWord {
    final v = activeVerse;
    if (v == null || _ayahResumePhoneticWord <= 0) return 0;
    final dispLen = displayWordsFor(v).length;
    final phCount = _placeFollower != null && _activeIdx < _placeFollower!.ayahs.length
        ? _placeFollower!.ayahs[_activeIdx].wordCount
        : dispLen;
    return QuranWordAligner.mapPhoneticWord(
      _ayahResumePhoneticWord,
      alignment: _wordAlignCache[v.verseNumber],
      phoneticCount: phCount,
      displayCount: dispLen,
    );
  }

  void _clearActiveAyahSpanProgress() {
    _ayahResumePhoneticWord = 0;
    _passedPrefixDisplayCount = 0;
  }

  int get activeIdx => _activeIdx;
  int? get availableResumeVerse =>
      (_resultsByVerse.isEmpty && _activeIdx == 0) ? _availableResumeVerse : null;
  bool get isShowingResumedPrompt => availableResumeVerse != null;
  bool get hasResumeProgress => _activeIdx > 0 || _resultsByVerse.isNotEmpty;
  bool get showResults => _showResults;
  int? get savedNextReviewDays => _savedNextReviewDays;

  String get _resumeScopeKey {
    final suffix = switch (_scopeKind) {
      ReciteScopeKind.branch => '${_selectedBranchIdx ?? 0}',
      ReciteScopeKind.customRange => '${_customStartVerse}_$_customEndVerse',
      ReciteScopeKind.fullSurah => 'all',
      ReciteScopeKind.retryNoted => 'retry',
    };
    return 's${_currentSpec.surahNumber}_${_scopeKind.name}_$suffix';
  }

  void _saveResumePoint() {
    if (_scopeKind == ReciteScopeKind.retryNoted) return;
    if (isSessionFinished) return;
    final v = activeVerse;
    if (v == null) return;
    vm.saveReciteResumeVerse(_resumeScopeKey, v.verseNumber);
  }

  void _restoreResumePoint() {
    if (_scopeKind == ReciteScopeKind.retryNoted) return;
    _availableResumeVerse = null;
    final savedVerse = vm.savedReciteResumeVerse(_resumeScopeKey);
    if (savedVerse == null) return;
    final list = activeVerses;
    final idx = list.indexWhere((v) => v.verseNumber == savedVerse);
    if (idx > 0) {
      // Always start cleanly from Ayah 1 by default; offer the saved verse
      // as an optional 1-tap resume chip instead of silently jumping ahead.
      _availableResumeVerse = savedVerse;
    }
  }

  /// Jumps directly to the saved resume verse when the learner explicitly taps
  /// the optional resume chip.
  void jumpToSavedResumeVerse() {
    final savedVerse = availableResumeVerse;
    if (savedVerse == null || _isListening || _isEvaluating) return;
    final list = activeVerses;
    final idx = list.indexWhere((v) => v.verseNumber == savedVerse);
    if (idx < 0) return;
    _activeIdx = idx;
    _availableResumeVerse = null;
    _clearActiveAyahSpanProgress();
    _pausedOnNote = _resultsByVerse[activeVerse?.verseNumber]?.isActiveNote == true;
    _calmHintAr = 'متابعة من الآية ${formatNum(savedVerse)} — اضغط الميكروفون للبدء';
    if (_showTajweedGuide) unawaited(_loadTajweedGuideForActive());
    unawaited(_ensureActivePlaceWindow());
    _safeNotify();
  }

  String? takeSnackNotice() {
    final msg = _snackNotice;
    _snackNotice = null;
    return msg;
  }

  List<CanonicalVerse> get activeVerses {
    switch (_scopeKind) {
      case ReciteScopeKind.branch:
        final idx = _selectedBranchIdx;
        if (idx != null && idx >= 0 && idx < _currentSpec.branches.length) {
          final br = _currentSpec.branches[idx];
          final range = _effectiveRiwaya == QuranRiwaya.hafs ? br.hafsRange : br.warshRange;
          return _allVerses
              .where((v) => v.verseNumber >= range.$1 && v.verseNumber <= range.$2)
              .toList();
        }
        return _allVerses;
      case ReciteScopeKind.customRange:
        return _allVerses
            .where((v) => v.verseNumber >= _customStartVerse && v.verseNumber <= _customEndVerse)
            .toList();
      case ReciteScopeKind.retryNoted:
        final set = _retryNotedVerses.toSet();
        return _allVerses.where((v) => set.contains(v.verseNumber)).toList();
      case ReciteScopeKind.fullSurah:
        return _allVerses;
    }
  }

  CanonicalVerse? get activeVerse {
    final list = activeVerses;
    if (list.isEmpty) return null;
    return list[_activeIdx.clamp(0, list.length - 1)];
  }

  AyahTakeResult? resultFor(int verseNumber) => _resultsByVerse[verseNumber];

  int hintWordCountFor(int verseNumber) => _hintWordCountByVerse[verseNumber] ?? 0;

  bool isCueShownFor(int verseNumber) => _hintCueShownByVerse[verseNumber] ?? false;

  Set<int> peekedFlagWordsFor(int verseNumber) =>
      _peekedFlagWordsByVerse[verseNumber] ?? const {};

  Uint8List? wavFor(int verseNumber) =>
      _resultsByVerse[verseNumber]?.wavBytes ?? _wavCache[verseNumber];

  List<String> displayWordsFor(CanonicalVerse verse) {
    return _displayWordsCache.putIfAbsent(
      verse.verseNumber,
      () => TajweedPhonemeFormatter.splitDisplayWords(verse.textUthmani),
    );
  }

  String? activeThematicCue() {
    final v = activeVerse;
    if (v == null) return null;
    return thematicCueForAyah(
      spec: _currentSpec,
      verseNumber: v.verseNumber,
      isWarsh: _effectiveRiwaya != QuranRiwaya.hafs,
    );
  }

  int get completedCount => _resultsByVerse.values
      .where((r) =>
          r.state == AyahState.passed ||
          (r.state == AyahState.heardOnly && _mode == ReciteMode.free) ||
          r.state == AyahState.selfChecked ||
          r.dismissed)
      .length;

  int get activeNotedCount => _resultsByVerse.values.where((r) => r.isActiveNote).length;

  List<int> get activeNotedVerseNumbers {
    final out = <int>[];
    for (final v in activeVerses) {
      if (_resultsByVerse[v.verseNumber]?.isActiveNote == true) {
        out.add(v.verseNumber);
      }
    }
    return out;
  }

  bool get isSessionFinished {
    final list = activeVerses;
    if (list.isEmpty) return false;
    for (final v in list) {
      if (!_resultsByVerse.containsKey(v.verseNumber)) return false;
      final st = _resultsByVerse[v.verseNumber]!.state;
      if (st == AyahState.checking || st == AyahState.incomplete) return false;
    }
    return true;
  }

  /// True when the active ayah is paused waiting for the learner's decision.
  bool get isHoldingActiveAyah {
    if (_flow != ReciteFlow.pauseOnNote && !_pausedOnNote) return false;
    final v = activeVerse;
    if (v == null) return false;
    final res = _resultsByVerse[v.verseNumber];
    return res != null && (res.isActiveNote || res.state == AyahState.incomplete);
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  void _showNotice(String msg) {
    _inlineNoticeAr = msg;
    _snackNotice = msg;
    _safeNotify();
  }

  // ---- Initialization ----

  Future<void> init() async {
    if (_allVerses.isNotEmpty) {
      _customStartVerse = _allVerses.first.verseNumber;
      _customEndVerse = _allVerses.last.verseNumber;
    }
    // Never silently download 56 MB Hafs model for Warsh/Qalun users (`CD-02`).
    if (!isHafs) {
      _stage = ReciteStage.riwayaChoice;
      _safeNotify();
      return;
    }
    await loadHafsEngine();
  }

  /// Chooses instant zero-download Self-Recite mode for Warsh / Qalun.
  void enterSelfReciteMode() {
    _selfReciteMode = true;
    _restoreResumePoint();
    _stage = ReciteStage.ready;
    _calmHintAr ??= 'اقرأ الآية ثم قيّم تلاوتك بهدوء أو استمع للقارئ.';
    _safeNotify();
  }

  /// Explicitly switches this session to Hafs (with zero silent fallback) and
  /// loads TajweedFormer V4.
  Future<void> switchSessionToHafs() async {
    _switchingSurah = true;
    _safeNotify();
    try {
      final hafsVerses = await vm.loadCanonicalSurahForRiwayaReadOnly(
        _currentSpec.surahNumber,
        QuranRiwaya.hafs,
      );
      if (hafsVerses.isNotEmpty) {
        _effectiveRiwaya = QuranRiwaya.hafs;
        _selfReciteMode = false;
        _allVerses = hafsVerses;
        _displayWordsCache.clear();
        _customStartVerse = hafsVerses.first.verseNumber;
        _customEndVerse = hafsVerses.last.verseNumber;
      }
    } catch (_) {
      _showNotice('تعذّر تحميل نص حفص الآن.');
    } finally {
      _switchingSurah = false;
    }
    await loadHafsEngine();
  }

  Future<void> loadHafsEngine() async {
    _stage = ReciteStage.loadingModel;
    _errorMsg = null;
    _dlDone = 0;
    _dlTotal = 0;
    _safeNotify();
    try {
      await _tf.ensureModel(onProgress: (done, total) {
        _dlDone = done;
        _dlTotal = total;
        _safeNotify();
      });
      await _rebuildPlaceFollower();
      if (!startInReciteAnywhere) {
        _restoreResumePoint();
      }
      unawaited(_tf.warmUpEngineWorker());
      unawaited(MutashabihatService.instance.ensureLoaded());
      unawaited(_loadTajweedGuideForActive());
      if (startInReciteAnywhere) {
        _stage = ReciteStage.ready;
        _safeNotify();
        await _warmLocator();
        if (_disposed) return;
        await startListening();
      } else {
        unawaited(_warmLocator());
        _stage = ReciteStage.ready;
        _safeNotify();
      }
      if (_showDiagnostics) {
        unawaited(refreshDiagnostics());
      }
    } on TajweedError catch (e) {
      _stage = ReciteStage.error;
      _errorMsg = _friendlyError(e);
      _safeNotify();
    } catch (e) {
      _stage = ReciteStage.error;
      _errorMsg = 'تعذّر تجهيز محرّك التسميع.\n$e';
      _safeNotify();
    }
  }

  Future<void> retryDownloadReference() async {
    final ok = await _tf.ensureReferenceDownloaded();
    if (ok) {
      await _rebuildPlaceFollower();
      _showNotice('تم تحميل مرجع الآيات وتفعيل الفحص الآلي.');
    } else {
      _showNotice('تعذّر تحميل مرجع الآيات. تحقّق من الاتصال بالإنترنت وأعد المحاولة.');
    }
    _safeNotify();
  }

  Future<void> _rebuildPlaceFollower() async {
    _wordAlignCache.clear();
    if (!isHafs || _selfReciteMode || _tf.model?.reference == null) {
      _placeFollower = null;
      return;
    }
    final list = activeVerses;
    final pf = await _tf.buildPlaceFollower(
      surahNumber: _currentSpec.surahNumber,
      focusIndex: _activeIdx,
      verses: [
        for (final v in list)
          (verseNumber: v.verseNumber, displayWordCount: displayWordsFor(v).length),
      ],
    );
    _placeFollower = pf;
    _populateWordAlignCache(list, pf);
  }

  void _populateWordAlignCache(List<CanonicalVerse> list, TajweedPlaceFollower? pf) {
    if (pf == null) return;
    final count = math.min(list.length, pf.ayahs.length);
    for (var i = 0; i < count; i++) {
      final words = pf.ayahs[i].words;
      if (words.isEmpty) continue;
      final v = list[i];
      if (_wordAlignCache.containsKey(v.verseNumber)) continue;
      _wordAlignCache[v.verseNumber] = QuranWordAligner.align(
        displayWords: displayWordsFor(v),
        phoneticWords: [for (final w in words) w.primaryUnits],
      );
    }
  }

  Future<void> _ensureActivePlaceWindow() async {
    final pf = _placeFollower;
    if (pf == null || _disposed) return;
    await _tf.ensurePlaceWindowLoaded(pf, centerIdx: _activeIdx);
    if (_disposed || _placeFollower != pf) return;
    _populateWordAlignCache(activeVerses, pf);
  }

  // ---- Preferences ----

  void setMode(ReciteMode next) {
    if (_mode == next) return;
    _mode = next;
    _safeNotify();
  }

  void setFlow(ReciteFlow next) {
    if (_flow == next) return;
    _flow = next;
    if (next == ReciteFlow.smooth) _pausedOnNote = false;
    _safeNotify();
  }

  void setRhythm(ReciteRhythm next) {
    if (_rhythm == next) return;
    _rhythm = next;
    vm.saveRecitePreferences(rhythmName: next.name);
    _safeNotify();
  }

  void setHidePolicy(ReciteHidePolicy next) {
    if (_hidePolicy == next) return;
    _hidePolicy = next;
    vm.saveRecitePreferences(hidePolicyName: next.name);
    _safeNotify();
  }

  void setTajweedPreset(String preset) {
    final normalized = (preset == 'balanced') ? 'balanced' : 'strict';
    if (_tajweedPreset == normalized) return;
    _tajweedPreset = normalized;
    vm.saveRecitePreferences(tajweedPreset: normalized);
    _safeNotify();
  }

  void setOptInQalqalah(bool enabled) {
    _optInQalqalah = enabled;
    _safeNotify();
  }

  void setHandsFreeOnMistake(bool enabled) {
    _handsFreeOnMistake = enabled;
    vm.saveRecitePreferences(handsFreeOnMistake: enabled);
    _safeNotify();
  }

  void setAutoRetryOnNote(bool enabled) {
    _autoRetryOnNote = enabled;
    if (!enabled) cancelAutoRetry();
    _safeNotify();
  }

  void setShowLiveMirror(bool enabled) {
    _showLiveMirror = enabled;
    _safeNotify();
  }

  void setShowTajweedGuide(bool enabled) {
    _showTajweedGuide = enabled;
    vm.saveRecitePreferences(showTajweedGuide: enabled);
    if (enabled) unawaited(_loadTajweedGuideForActive());
    _safeNotify();
  }

  Future<void> retryWarmLocator() => _warmLocator();

  Future<void> _warmLocator() {
    if (_sharedLocator != null || !isHafs) return Future<void>.value();
    final existing = _locatorWarmFuture;
    if (existing != null) return existing;
    _locatorFailed = false;
    final future = () async {
      try {
        final sw = Stopwatch()..start();
        var records = await vm.loadHafsLocatorRecordsReadOnly();
        if (records.isEmpty) {
          final allHafs = await vm.loadAllHafsVersesReadOnly();
          records = [
            for (final v in allHafs)
              if (v.editionId == kHafsEditionId)
                (
                  surah: v.surahNumber,
                  ayah: v.verseNumber,
                  text: v.textUthmani.isNotEmpty ? v.textUthmani : v.searchNormalized,
                ),
          ];
        }
        if (_sharedLocator != null) return;
        if (records.isEmpty) {
          _locatorFailed = true;
          return;
        }
        QuranAyahLocator built;
        try {
          built = await buildQuranAyahLocatorInIsolate(records);
        } catch (isoErr) {
          debugPrint('[AUTO-DETECT] isolate build fallback to sync: $isoErr');
          built = buildQuranAyahLocatorFromRecords(records);
        }
        sw.stop();
        _sharedLocator = built;
        _locatorFailed = false;
        debugPrint(
          '[AUTO-DETECT] locator ready: ${built.entryCount} verses in ${sw.elapsedMilliseconds}ms',
        );
        if (_disposed) return;
        if (_reciteAnywhereWaiting &&
            _isListening &&
            _lastTokens.isNotEmpty &&
            !_autoDetectBusy) {
          _runReciteAnywhereLocate(_lastTokens, _takeEpoch, isPaused: !_isSpeaking);
        }
      } catch (e) {
        _locatorFailed = true;
        debugPrint('[AUTO-DETECT] locator warm-up failed: $e');
      } finally {
        _locatorWarmFuture = null;
        _safeNotify();
      }
    }();
    _locatorWarmFuture = future;
    return future;
  }

  /// Enters Tarteel-style «اقرأ من أي موضع» waiting mode and starts listening.
  void setAutoDetectAyah(bool enabled) {
    if (_autoDetectAyah == enabled) return;
    _autoDetectAyah = enabled;
    if (!enabled) _detectCandidates = const [];
    vm.saveRecitePreferences(autoDetectAyah: enabled);
    _safeNotify();
  }

  void clearDetectCandidates() {
    if (_detectCandidates.isEmpty) return;
    _detectCandidates = const [];
    _safeNotify();
  }

  void setHapticOnMistake(bool enabled) {
    if (_hapticOnMistake == enabled) return;
    _hapticOnMistake = enabled;
    vm.saveRecitePreferences(hapticOnMistake: enabled);
    _safeNotify();
  }

  Future<void> enterReciteAnywhereMode() async {
    if (!isHafs || _selfReciteMode) return;
    await stopAllListening();
    _scopeKind = ReciteScopeKind.fullSurah;
    _selectedBranchIdx = null;
    _resetStateFields();
    _reciteAnywhereWaiting = true;
    _detectCandidates = const [];
    _safeNotify();
    await _warmLocator();
    if (_disposed) return;
    await startListening();
  }

  void _runReciteAnywhereLocate(
    List<TajweedToken> tokens,
    int epoch, {
    required bool isPaused,
  }) {
    final locator = _sharedLocator;
    if (locator == null || _autoDetectBusy || !_reciteAnywhereWaiting) return;
    final loc = locator.locate(tokens, isPausedOrFinal: isPaused);
    if (kDebugMode && loc.spokenLength >= 6) {
      final top = loc.candidates.isNotEmpty ? loc.candidates.first : null;
      debugPrint(
        '[AUTO-DETECT] paused=$isPaused len=${loc.spokenLength} '
        'strp=${loc.strippedOpening} lock=${loc.isConfidentLock} '
        'm=${loc.margin.toStringAsFixed(3)} '
        'top=${top == null ? "none" : "${top.surah}:${top.ayah}@${top.similarity.toStringAsFixed(3)}"}',
      );
    }
    if (loc.isConfidentLock && loc.exactMatch != null) {
      _endpointTimer?.cancel();
      _endpointTimer = null;
      unawaited(_adoptDetectedAyah(loc.exactMatch!, epoch));
    } else if (_audioMonitor.status != AudioHealthStatus.noisy &&
        loc.shouldShowCandidates &&
        loc.confidence >= 0.76) {
      final topSim = loc.candidates.first.similarity;
      final filtered = [
        for (final c in loc.candidates)
          if (c.similarity >= 0.74 && (topSim - c.similarity) <= 0.06) c,
      ];
      if (filtered.isNotEmpty) {
        _detectCandidates = filtered;
        _calmHintAr = 'اختر السورة والآية المقصودة أدناه أو واصل التلاوة';
        _safeNotify();
      }
    } else if (isPaused && _lastMeaningfulTokenCount >= 6) {
      _calmHintAr = 'لم أتمكّن من تحديد الآية بعد — اقرأ آية كاملة بوضوح';
      _safeNotify();
    }
  }

  void _scheduleReciteAnywherePauseCheck(int epoch) {
    _endpointTimer?.cancel();
    _endpointTimer = null;
    if (!_reciteAnywhereWaiting || !_isListening || _autoDetectBusy || epoch != _takeEpoch) {
      return;
    }
    _endpointTimer = Timer(const Duration(milliseconds: 900), () {
      if (_disposed || !_reciteAnywhereWaiting || !_isListening || epoch != _takeEpoch) {
        return;
      }
      if (_lastTokens.isNotEmpty) {
        _runReciteAnywhereLocate(_lastTokens, epoch, isPaused: true);
      }
      if (_reciteAnywhereWaiting && _lastMeaningfulTokenCount >= 6 && _detectCandidates.isEmpty) {
        _endpointTimer = Timer(const Duration(milliseconds: 1800), () {
          unawaited(_flushReciteAnywhereSession(epoch));
        });
      }
    });
  }

  Future<void> _flushReciteAnywhereSession(int epoch) async {
    if (_disposed || !_reciteAnywhereWaiting || !_isListening || _autoDetectBusy || epoch != _takeEpoch) {
      return;
    }
    if (_isSpeaking) return;
    _endpointTimer?.cancel();
    _endpointTimer = null;
    final stale = _currentSession;
    _currentSession = null;
    _takeEpoch++;
    await _chunkSub?.cancel();
    await _eventSub?.cancel();
    _chunkSub = null;
    _eventSub = null;
    await stale?.cancel().catchError((Object _) {});
    if (_disposed || !_isListening || !_reciteAnywhereWaiting) return;
    _handoffQueue.clear();
    _takeBuf.clear();
    _settledArabic = '';
    _tailArabic = '';
    _lastHeardArabic = '';
    _detectCandidates = const [];
    try {
      await _openFreshPushSession();
    } catch (_) {
      _finishStopped(calmHint: 'توقّف الاستماع. اضغط «ابدأ التسميع» للمتابعة.');
      return;
    }
    _safeNotify();
  }

  /// Handles user tapping one of the disambiguation chips (e.g. `55:13` vs `55:16`).
  Future<void> selectDetectedCandidate(AyahLocateCandidate cand) async {
    await _adoptDetectedAyah(cand, _takeEpoch);
  }

  Future<void> _adoptDetectedAyah(AyahLocateCandidate match, int epoch) async {
    if (_autoDetectBusy || _disposed) return;
    _autoDetectBusy = true;
    try {
      final switchedSurah = match.surah != _currentSpec.surahNumber;
      if (switchedSurah) {
        final results = await Future.wait([
          vm.loadCanonicalSurahForRiwayaReadOnly(match.surah, QuranRiwaya.hafs),
          vm.loadSurahTreeReadOnly(match.surah),
        ]);
        final loadedVerses = results[0] as List<CanonicalVerse>;
        final loadedSpec = results[1] as SurahTreeSpec?;
        if (_disposed || loadedVerses.isEmpty) return;

        final catMatch = vm.surahCatalog.where((s) => s.surahNumber == match.surah);
        final fallbackEntry = catMatch.isNotEmpty ? catMatch.first : null;
        final fallbackSpec = SurahTreeSpec(
          surahNumber: match.surah,
          nameAr: fallbackEntry?.nameAr ?? 'سورة ${formatNum(match.surah)}',
          subtitleAr: '',
          centralThemeAr: fallbackEntry?.nameAr ?? '',
          hafsCount: fallbackEntry?.hafsCount ?? loadedVerses.length,
          warshCount: fallbackEntry?.warshCount ?? loadedVerses.length,
          branches: [
            TreeBranch(
              branchId: 's${match.surah}_all',
              titleAr: fallbackEntry?.nameAr ?? '',
              hintAr: '',
              colorKey: ThematicColorKey.deepGold,
              headerCue: AyahCueKind.emphasisCheck,
              hafsRange: (1, loadedVerses.length),
              warshRange: (1, loadedVerses.length),
              blocks: const [],
            ),
          ],
        );
        _displayWordsCache.clear();
        _tajweedGuideCache.clear();
        _currentSpec = loadedSpec ?? fallbackSpec;
        _allVerses = loadedVerses;
        _customStartVerse = loadedVerses.first.verseNumber;
        _customEndVerse = loadedVerses.last.verseNumber;
      }

      _scopeKind = ReciteScopeKind.fullSurah;
      _selectedBranchIdx = null;
      _reciteAnywhereWaiting = false;
      _detectCandidates = const [];
      _availableResumeVerse = null;
      _clearActiveAyahSpanProgress();
      final idx = activeVerses.indexWhere((v) => v.verseNumber == match.ayah);
      _activeIdx = idx >= 0 ? idx : (match.ayah - 1).clamp(0, math.max(0, activeVerses.length - 1));
      await _rebuildPlaceFollower();
      if (_disposed) return;

      // Immediately re-track the active take's tokens so words unveil live with ZERO mic interruption!
      if (_lastTokens.isNotEmpty && _placeFollower != null && activeVerse != null) {
        final place = _placeFollower!.trackTokens(
          activeAyahIdx: _activeIdx,
          tokens: _lastTokens,
          allowTaawudh: true,
          startWordIdx: 0,
        );
        _lastPlace = place;
        final dispLen = displayWordsFor(activeVerse!).length;
        final phCount = _placeFollower!
            .ayahs[_activeIdx.clamp(0, _placeFollower!.ayahs.length - 1)]
            .wordCount;
        _liveCursorDisplayIdx = TajweedPhonemeFormatter.mapPhoneticWordToDisplay(
          place.currentWordIdx,
          phCount,
          dispLen,
        );
        _liveSettledRevealCount = place.settledFollowedWordCount == 0
            ? 0
            : TajweedPhonemeFormatter.mapPhoneticWordToDisplay(
                  place.settledFollowedWordCount - 1,
                  phCount,
                  dispLen,
                ) +
                1;
      }
      _calmHintAr = 'تم التعرّف تلقائيًا: ${_currentSpec.nameAr} • الآية ${formatNum(match.ayah)}';
      if (_showTajweedGuide) unawaited(_loadTajweedGuideForActive());
      HapticFeedback.selectionClick();
      _saveResumePoint();
      _safeNotify();
      if (_isListening && _lastPlace != null) {
        _scheduleEndpointCheck(_takeEpoch, _takeBuf.totalMs, _isSpeaking);
      }
    } finally {
      _autoDetectBusy = false;
    }
  }

  void _startElapsedTimer() {
    if (_sessionStartedAt != null) return;
    _sessionStartedAt = DateTime.now();
    _elapsedUiTimer?.cancel();
    _elapsedUiTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || _sessionStartedAt == null) return;
      sessionElapsedNotifier.value =
          _accumulatedElapsed + DateTime.now().difference(_sessionStartedAt!);
    });
  }

  void _pauseElapsedTimer() {
    if (_sessionStartedAt != null) {
      _accumulatedElapsed += DateTime.now().difference(_sessionStartedAt!);
      _sessionStartedAt = null;
      sessionElapsedNotifier.value = _accumulatedElapsed;
    }
    _elapsedUiTimer?.cancel();
    _elapsedUiTimer = null;
  }

  void setLongAyahCheckpoints(bool enabled) {
    if (_longAyahCheckpoints == enabled) return;
    _longAyahCheckpoints = enabled;
    vm.saveRecitePreferences(longAyahCheckpoints: enabled);
    _safeNotify();
  }

  void setCanvasStyle(ReciteCanvasStyle style) {
    if (_canvasStyle == style) return;
    _canvasStyle = style;
    vm.saveRecitePreferences(canvasStyleName: style.name);
    _safeNotify();
  }

  void setMushafFontScale(double scale) {
    final next = scale.clamp(0.85, 1.35);
    if ((_mushafFontScale - next).abs() < 0.001) return;
    _mushafFontScale = next;
    vm.saveRecitePreferences(fontScale: next);
    _safeNotify();
  }

  /// Tarteel-style Hold-to-Peek: temporarily reveals up to 4 upcoming words
  /// while pressed without stopping or interrupting the active microphone.
  void startHoldPeek() {
    if (_isHoldingPeek) return;
    HapticFeedback.selectionClick();
    _isHoldingPeek = true;
    _suggestHintGlow = false;
    _safeNotify();
  }

  void endHoldPeek() {
    if (!_isHoldingPeek) return;
    _isHoldingPeek = false;
    _safeNotify();
  }

  bool isWordTemporarilyPeeked(int verseNumber, int displayWordIdx) {
    if (!_isHoldingPeek) return false;
    final active = activeVerse;
    if (active == null || active.verseNumber != verseNumber) return false;
    final frontier = math.max(
      _passedPrefixDisplayCount,
      math.max(_liveSettledRevealCount, _hintWordCountByVerse[verseNumber] ?? 0),
    );
    return displayWordIdx >= frontier && displayWordIdx < frontier + 4;
  }

  /// Display word indices where natural breath/clause checkpoints exist on
  /// medium and long ayahs (`>= 6` words), using canonical Mushaf pause marks.
  Set<int> clauseCheckpointDisplayWordsFor(CanonicalVerse verse) {
    final words = displayWordsFor(verse);
    if (words.length < 6) return const {};
    final out = <int>{};
    for (var i = 1; i < words.length - 1; i++) {
      if (TajweedPhonemeFormatter.endsWithPauseMark(words[i])) {
        out.add(i);
      }
    }
    return out;
  }

  void cancelAutoRetry() {
    if (_autoRetryTimer != null || _autoRetryActive) {
      _autoRetryTimer?.cancel();
      _autoRetryTimer = null;
      _autoRetryActive = false;
      _safeNotify();
    }
  }

  Future<void> _loadTajweedGuideForActive() async {
    final v = activeVerse;
    if (v == null || !isHafs || _selfReciteMode || !_tf.isReferenceReady) return;
    if (_tajweedGuideCache.containsKey(v.verseNumber)) return;
    final rw = await _tf.referenceWords(_currentSpec.surahNumber, v.verseNumber);
    if (rw == null || rw.isEmpty || _disposed) return;
    _tajweedGuideCache[v.verseNumber] = buildAyahTajweedGuide(rw);
    if (_showTajweedGuide) _safeNotify();
  }

  void setShowRawPhonetics(bool show) {
    _showRawPhonetics = show;
    _safeNotify();
  }

  void toggleDiagnostics() {
    _showDiagnostics = !_showDiagnostics;
    if (_showDiagnostics) unawaited(refreshDiagnostics());
    _safeNotify();
  }

  Future<void> refreshDiagnostics() async {
    final d = await _tf.diagnose();
    if (d != null) {
      _diagJson = d.json;
      _safeNotify();
    }
  }

  Future<void> openSharingSettings() => _tf.openSharingSettings();

  // ---- Scope & Navigation ----

  Future<void> selectBranch(int? branchIdx) async {
    await stopAllListening();
    _scopeKind = branchIdx == null ? ReciteScopeKind.fullSurah : ReciteScopeKind.branch;
    _selectedBranchIdx = branchIdx;
    _resetStateFields();
    _restoreResumePoint();
    await _rebuildPlaceFollower();
    _safeNotify();
  }

  Future<void> selectCustomRange(int startVerse, int endVerse) async {
    await stopAllListening();
    final lo = startVerse <= endVerse ? startVerse : endVerse;
    final hi = startVerse <= endVerse ? endVerse : startVerse;
    _scopeKind = ReciteScopeKind.customRange;
    _customStartVerse = lo;
    _customEndVerse = hi;
    _selectedBranchIdx = null;
    _resetStateFields();
    _restoreResumePoint();
    await _rebuildPlaceFollower();
    _safeNotify();
  }

  Future<void> retryNotedAyatOnly() async {
    final noted = activeNotedVerseNumbers;
    if (noted.isEmpty) return;
    await stopAllListening();
    _scopeKind = ReciteScopeKind.retryNoted;
    _retryNotedVerses = noted;
    _resetStateFields();
    await _rebuildPlaceFollower();
    _safeNotify();
  }

  /// Launches a focused Tasmee'a session covering saved Mistake Bank ayahs
  /// in the active Surah.
  Future<void> practiceSavedMistakes() async {
    final saved = vm.mistakeVersesInSurah(_currentSpec.surahNumber).toList()..sort();
    if (saved.isEmpty) return;
    await stopAllListening();
    _scopeKind = ReciteScopeKind.retryNoted;
    _retryNotedVerses = saved;
    _resetStateFields();
    await _rebuildPlaceFollower();
    _safeNotify();
  }

  /// Looks up verified offline Hafs Mutashabihat verses similar to
  /// `[verseNumber]` (returns empty on Warsh/Qalun — zero silent fallback).
  Future<List<({int surah, int ayah, String surahNameAr, String textUthmani})>>
      mutashabihatForVerse(int verseNumber) async {
    if (!isHafs) return const [];
    await MutashabihatService.instance.ensureLoaded();
    final matches = MutashabihatService.instance.matchesFor(
      surahNumber: _currentSpec.surahNumber,
      verseNumber: verseNumber,
      isHafs: true,
    );
    if (matches.isEmpty) return const [];
    final out = <({int surah, int ayah, String surahNameAr, String textUthmani})>[];
    for (final m in matches.take(3)) {
      final verses = m.surah == _currentSpec.surahNumber
          ? _allVerses
          : await vm.loadCanonicalSurahForRiwayaReadOnly(m.surah, QuranRiwaya.hafs);
      CanonicalVerse? matchVerse;
      for (final v in verses) {
        if (v.verseNumber == m.ayah) {
          matchVerse = v;
          break;
        }
      }
      if (matchVerse == null) continue;
      final nameMatch = vm.surahCatalog.where((s) => s.surahNumber == m.surah);
      final surahName = nameMatch.isNotEmpty ? nameMatch.first.nameAr : 'سورة ${formatNum(m.surah)}';
      out.add((
        surah: m.surah,
        ayah: m.ayah,
        surahNameAr: surahName,
        textUthmani: matchVerse.textUthmani,
      ));
    }
    return out;
  }

  void _syncMistakeBankForResult(CanonicalVerse verse, AyahTakeResult res) {
    if (!canJudge) return;
    if (res.isActiveNote) {
      final disp = displayWordsFor(verse);
      for (final f in res.flags) {
        final expected = (f.displayWordIndex >= 0 && f.displayWordIndex < disp.length)
            ? disp[f.displayWordIndex]
            : f.expectedArabic;
        vm.recordReciteMistake(ReciteMistakeRecord(
          surahNumber: _currentSpec.surahNumber,
          verseNumber: verse.verseNumber,
          displayWordIndex: f.displayWordIndex,
          siteClass: f.siteClass,
          expectedWord: expected,
          lastMissedAt: DateTime.now(),
        ));
      }
    } else if (res.state == AyahState.passed) {
      vm.resolveReciteMistake(_currentSpec.surahNumber, verse.verseNumber);
    }
  }

  Future<void> switchSurah(SurahCatalogEntry entry) async {
    await stopAllListening();
    _switchingSurah = true;
    _safeNotify();
    try {
      final results = await Future.wait([
        vm.loadCanonicalSurahForRiwayaReadOnly(entry.surahNumber, _effectiveRiwaya),
        vm.loadSurahTreeReadOnly(entry.surahNumber),
      ]);
      final loadedVerses = results[0] as List<CanonicalVerse>;
      final loadedSpec = results[1] as SurahTreeSpec?;
      if (loadedVerses.isEmpty) return;

      final fallbackSpec = SurahTreeSpec(
        surahNumber: entry.surahNumber,
        nameAr: entry.nameAr,
        subtitleAr: '',
        centralThemeAr: entry.nameAr,
        hafsCount: entry.hafsCount,
        warshCount: entry.warshCount,
        branches: [
          TreeBranch(
            branchId: 's${entry.surahNumber}_all',
            titleAr: entry.nameAr,
            hintAr: '',
            colorKey: ThematicColorKey.deepGold,
            headerCue: AyahCueKind.emphasisCheck,
            hafsRange: (1, entry.hafsCount),
            warshRange: (1, entry.warshCount),
            blocks: const [],
          ),
        ],
      );
      _displayWordsCache.clear();
      _tajweedGuideCache.clear();
      _currentSpec = loadedSpec ?? fallbackSpec;
      _allVerses = loadedVerses;
      _customStartVerse = loadedVerses.first.verseNumber;
      _customEndVerse = loadedVerses.last.verseNumber;
      _scopeKind = ReciteScopeKind.fullSurah;
      _selectedBranchIdx = null;
      _resetStateFields();
      _restoreResumePoint();
      await _rebuildPlaceFollower();
    } finally {
      _switchingSurah = false;
      _safeNotify();
    }
  }

  void selectAyahIndex(int idx) {
    final list = activeVerses;
    if (list.isEmpty || _isListening || _isEvaluating) return;
    if (isHoldingActiveAyah && idx > _activeIdx) return;
    cancelAutoRetry();
    _activeIdx = idx.clamp(0, list.length - 1);
    _availableResumeVerse = null;
    _detectCandidates = const [];
    _clearActiveAyahSpanProgress();
    _pausedOnNote = _resultsByVerse[activeVerse?.verseNumber]?.isActiveNote == true;
    _calmHintAr = null;
    _saveResumePoint();
    if (_showTajweedGuide) unawaited(_loadTajweedGuideForActive());
    unawaited(_ensureActivePlaceWindow());
    _safeNotify();
  }

  Future<void> restartScopeFromBeginning() async {
    if (_scopeKind != ReciteScopeKind.retryNoted) {
      vm.clearReciteResumeVerse(_resumeScopeKey);
    }
    if (_isListening && !_isUsingSampleClip) {
      _endpointTimer?.cancel();
      _endpointTimer = null;
      final stale = _currentSession;
      _currentSession = null;
      _takeEpoch++;
      await _chunkSub?.cancel();
      await _eventSub?.cancel();
      _chunkSub = null;
      _eventSub = null;
      await stale?.cancel().catchError((Object _) {});
      _handoffQueue.clear();
      _takeBuf.clear();
      _resetStateFields();
      _isListening = true;
      _calmHintAr = 'بدأت معك من الآية الأولى — تفضّل بالتلاوة';
      _resetStuckTimer();
      await _openFreshPushSession();
      _safeNotify();
      return;
    }
    resetSession();
  }

  void resetSession() {
    unawaited(stopAllListening());
    if (_scopeKind != ReciteScopeKind.retryNoted) {
      vm.clearReciteResumeVerse(_resumeScopeKey);
    }
    _resetStateFields();
    _safeNotify();
  }

  void _resetStateFields() {
    _activeIdx = 0;
    _availableResumeVerse = null;
    _resultsByVerse.clear();
    _hintWordCountByVerse.clear();
    _hintCueShownByVerse.clear();
    _peekedFlagWordsByVerse.clear();
    _wavCache.clear();
    _settledArabic = '';
    _tailArabic = '';
    _lastHeardArabic = '';
    _calmHintAr = null;
    _liveSettledRevealCount = 0;
    _liveCursorDisplayIdx = 0;
    _clearActiveAyahSpanProgress();
    _reciteAnywhereWaiting = false;
    _detectCandidates = const [];
    _accumulatedElapsed = Duration.zero;
    _sessionStartedAt = null;
    sessionElapsedNotifier.value = Duration.zero;
    _lastPlace = null;
    _pausedOnNote = false;
    _isPaused = false;
    _suggestHintGlow = false;
    _showMidAyahRescue = false;
    _showResults = false;
    _sessionSaved = false;
    _savedNextReviewDays = null;
    _isFirstAyahOfTake = true;
    _cancelTimers();
  }

  void openSummary() {
    _showResults = true;
    if (_scopeKind != ReciteScopeKind.retryNoted) {
      vm.clearReciteResumeVerse(_resumeScopeKey);
    }
    unawaited(_persistCompletionIfNeeded());
    _safeNotify();
  }

  // ---- Tiered 3-Step Hint ----

  /// Tarteel-style direct tap-to-peek on any hidden word chip without stopping
  /// the active microphone.
  void revealWord(int verseNumber, int displayWordIdx) {
    cancelAutoRetry();
    HapticFeedback.selectionClick();
    final set = _peekedFlagWordsByVerse.putIfAbsent(verseNumber, () => <int>{});
    if (set.add(displayWordIdx)) {
      _safeNotify();
    }
  }

  /// Reveals all words of [verseNumber] in-place without changing global `hidePolicy`.
  void revealEntireAyah(int verseNumber) {
    cancelAutoRetry();
    final idx = activeVerses.indexWhere((v) => v.verseNumber == verseNumber);
    if (idx < 0) return;
    HapticFeedback.selectionClick();
    final dispLen = displayWordsFor(activeVerses[idx]).length;
    _hintWordCountByVerse[verseNumber] = dispLen;
    _suggestHintGlow = false;
    _showMidAyahRescue = false;
    _safeNotify();
  }

  void triggerTieredHint() {
    final v = activeVerse;
    if (v == null) return;
    cancelAutoRetry();
    HapticFeedback.selectionClick();
    _suggestHintGlow = false;
    _showMidAyahRescue = false;
    _resetStuckTimer();
    final res = _resultsByVerse[v.verseNumber];
    if (res != null && res.isActiveNote && !res.flags.any((f) => f.isWholeAyah)) {
      final flagged = res.flaggedDisplayWordIndices;
      final already = _peekedFlagWordsByVerse[v.verseNumber] ?? const <int>{};
      if (flagged.any((i) => !already.contains(i))) {
        _peekedFlagWordsByVerse[v.verseNumber] = {...already, ...flagged};
        _safeNotify();
        return;
      }
    }
    final dispLen = displayWordsFor(v).length;
    final prev = _hintWordCountByVerse[v.verseNumber] ?? 0;
    // Step 1: reveal 1 word -> Step 2 (if user taps again near halfway or once cue available): show V12 thematic cue.
    if (prev == 1 && !(_hintCueShownByVerse[v.verseNumber] ?? false) && activeThematicCue() != null) {
      _hintCueShownByVerse[v.verseNumber] = true;
    } else {
      _hintWordCountByVerse[v.verseNumber] = (prev + 1).clamp(0, dispLen);
    }
    _safeNotify();
  }

  // ---- Word Inspector Actions (Replay Own Voice / Qari / Dismiss / Retry) ----

  Future<void> playOwnVoice(int verseNumber) async {
    cancelAutoRetry();
    final wav = wavFor(verseNumber);
    if (wav == null || wav.isEmpty) {
      _showNotice('لا يوجد تسجيل متاح لهذه الآية بعد.');
      return;
    }
    if (_isListening) {
      await stopAllListening();
    }
    if (vm.playingVerse != null) {
      await vm.stopAudio();
    }
    if (_replayingOwnVoice && !_replayingWordClip && _replayingVerse == verseNumber) {
      await stopOwnVoiceReplay();
      return;
    }
    await stopOwnVoiceReplay();
    try {
      _replayingOwnVoice = true;
      _replayingVerse = verseNumber;
      _safeNotify();
      _replayCompleteSub = _replayPlayer.onPlayerComplete.listen((_) {
        _replayingOwnVoice = false;
        _replayingVerse = null;
        _safeNotify();
      });
      final path = await _ensureWavTempFile(verseNumber, wav);
      if (path != null) {
        await _replayPlayer.play(DeviceFileSource(path));
      } else {
        await _replayPlayer.play(BytesSource(wav, mimeType: 'audio/wav'));
      }
    } catch (e) {
      debugPrint('[TASMEE] own-voice replay error: $e');
      _replayingOwnVoice = false;
      _replayingVerse = null;
      _showNotice('تعذّر تشغيل تسجيلك على هذا الجهاز.');
    }
  }

  Future<String?> _ensureWavTempFile(int verseNumber, Uint8List wav) async {
    final existing = _wavPathByVerse[verseNumber];
    if (existing != null && File(existing).existsSync()) return existing;
    try {
      _tempTakesDir ??= Directory('${(await getTemporaryDirectory()).path}/mathani_recite_takes');
      if (!await _tempTakesDir!.exists()) {
        await _tempTakesDir!.create(recursive: true);
      }
      final file = File('${_tempTakesDir!.path}/v_$verseNumber.wav');
      await file.writeAsBytes(wav, flush: true);
      _wavPathByVerse[verseNumber] = file.path;
      return file.path;
    } catch (e) {
      debugPrint('[TASMEE] temp wav write skipped: $e');
      return null;
    }
  }

  void _cleanupTempWavFiles() {
    _wavPathByVerse.clear();
    _wavDurationSecByVerse.clear();
    final dir = _tempTakesDir;
    _tempTakesDir = null;
    if (dir != null) {
      unawaited(dir.delete(recursive: true).catchError((Object _) => dir));
    }
  }

  /// Plays a pinpoint 1-second slice of the learner's own recording around one
  /// flagged word using `timing_log_probs` 20 ms spans.
  Future<void> playOwnWordClip(
    int verseNumber, {
    required int startMs,
    required int endMs,
  }) async {
    cancelAutoRetry();
    final fullWav = wavFor(verseNumber);
    if (fullWav == null || fullWav.isEmpty) {
      _showNotice('لا يوجد تسجيل متاح لهذه الكلمة.');
      return;
    }
    final clip = sliceWavMs(fullWav, startMs: startMs, endMs: endMs);
    if (clip == null) {
      await playOwnVoice(verseNumber);
      return;
    }
    if (_isListening) await stopAllListening();
    if (vm.playingVerse != null) await vm.stopAudio();
    if (_replayingOwnVoice && _replayingWordClip && _replayingVerse == verseNumber) {
      await stopOwnVoiceReplay();
      return;
    }
    await stopOwnVoiceReplay();
    try {
      _replayingOwnVoice = true;
      _replayingWordClip = true;
      _replayingVerse = verseNumber;
      _safeNotify();
      _replayCompleteSub = _replayPlayer.onPlayerComplete.listen((_) {
        _replayingOwnVoice = false;
        _replayingWordClip = false;
        _replayingVerse = null;
        _safeNotify();
      });
      _tempTakesDir ??= Directory('${(await getTemporaryDirectory()).path}/mathani_recite_takes');
      if (!await _tempTakesDir!.exists()) {
        await _tempTakesDir!.create(recursive: true);
      }
      final file = File('${_tempTakesDir!.path}/w_${verseNumber}_${startMs}_$endMs.wav');
      await file.writeAsBytes(clip, flush: true);
      await _replayPlayer.play(DeviceFileSource(file.path));
    } catch (e) {
      debugPrint('[TASMEE] word-clip replay error: $e');
      _replayingOwnVoice = false;
      _replayingWordClip = false;
      _replayingVerse = null;
      _showNotice('تعذّر تشغيل مقطع الكلمة على هذا الجهاز.');
    }
  }

  Future<void> stopOwnVoiceReplay() async {
    await _replayCompleteSub?.cancel();
    _replayCompleteSub = null;
    try {
      await _replayPlayer.stop();
    } catch (_) {}
    if (_replayingOwnVoice || _replayingWordClip || _replayingVerse != null) {
      _replayingOwnVoice = false;
      _replayingWordClip = false;
      _replayingVerse = null;
      _safeNotify();
    }
  }

  bool isQariPlayingVerse(int verseNumber) =>
      vm.playingVerse == verseNumber &&
      (vm.playingSurahNameAr == null || vm.playingSurahNameAr == _currentSpec.nameAr);

  Future<void> stopQariAudio() => vm.stopAudio();

  Future<void> playQariForAyah(int verseNumber) async {
    cancelAutoRetry();
    await stopOwnVoiceReplay();
    if (_isListening) await stopAllListening();
    if (isQariPlayingVerse(verseNumber)) {
      await vm.stopAudio();
      return;
    }
    final entry = vm.surahCatalog.firstWhere(
      (s) => s.surahNumber == _currentSpec.surahNumber,
      orElse: () => SurahCatalogEntry(
        surahNumber: _currentSpec.surahNumber,
        nameAr: _currentSpec.nameAr,
        nameEn: '',
        revelationPlace: 'makki',
        hafsCount: _currentSpec.hafsCount,
        warshCount: _currentSpec.warshCount,
        juzStart: 1,
        pageStart: 1,
      ),
    );
    await vm.playCatalogVerse(entry, verseNumber);
  }

  /// Dismisses all false-positive notes on [verseNumber] (`✓ تلاوتي صحيحة`).
  void dismissAyahNote(int verseNumber) {
    cancelAutoRetry();
    final res = _resultsByVerse[verseNumber];
    if (res == null) return;
    HapticFeedback.selectionClick();
    _resultsByVerse[verseNumber] = res.copyWith(dismissed: true);
    _detectCandidates = const [];
    vm.resolveReciteMistake(_currentSpec.surahNumber, verseNumber, immediate: true);
    if (activeVerse?.verseNumber == verseNumber && _pausedOnNote) {
      _pausedOnNote = false;
      final list = activeVerses;
      if (_activeIdx + 1 < list.length) {
        _activeIdx++;
        _clearActiveAyahSpanProgress();
        _saveResumePoint();
        if (_isListening && !_isUsingSampleClip && !_isEvaluating) {
          _handoffQueue.clear();
          _takeBuf.clear();
          _settledArabic = '';
          _tailArabic = '';
          _lastHeardArabic = '';
          _liveSettledRevealCount = 0;
          _liveCursorDisplayIdx = 0;
          _calmHintAr = null;
          _resetStuckTimer();
          unawaited(_openFreshPushSession());
        }
      }
    }
    if (isSessionFinished) {
      unawaited(_persistCompletionIfNeeded());
    }
    _safeNotify();
  }

  /// Dismisses a single flagged word inside [verseNumber].
  void dismissWordFlag(int verseNumber, int displayWordIdx) {
    final res = _resultsByVerse[verseNumber];
    if (res == null) return;
    HapticFeedback.selectionClick();
    final remaining = res.flags.where((f) => f.displayWordIndex != displayWordIdx).toList();
    if (remaining.isEmpty) {
      dismissAyahNote(verseNumber);
    } else {
      _resultsByVerse[verseNumber] = res.copyWith(flags: remaining);
      _safeNotify();
    }
  }

  /// Skips the paused ayah calmly without trapping the learner.
  void skipPausedAyah() {
    _pausedOnNote = false;
    final list = activeVerses;
    if (_activeIdx + 1 < list.length) {
      _activeIdx++;
    } else if (isSessionFinished) {
      openSummary();
    }
    _safeNotify();
  }

  /// Retries one specific ayah from the saved mid-ayah resume word (or word 0)
  /// while keeping its existing red note visibly pinned until the new take passes.
  Future<void> retrySingleAyah(int verseNumber) async {
    cancelAutoRetry();
    await stopOwnVoiceReplay();
    final list = activeVerses;
    final idx = list.indexWhere((v) => v.verseNumber == verseNumber);
    if (idx < 0) return;
    if (_activeIdx != idx) {
      _activeIdx = idx;
      _clearActiveAyahSpanProgress();
    }
    _peekedFlagWordsByVerse.remove(verseNumber);
    _detectCandidates = const [];
    _pausedOnNote = false;
    _showResults = false;
    _saveResumePoint();
    _safeNotify();
    if (!_selfReciteMode) {
      await startListening();
    }
  }

  /// Restarts the active ayah explicitly from word 1 (clears verified prefix).
  Future<void> restartAyahFromBeginning(int verseNumber) async {
    _detectCandidates = const [];
    _clearActiveAyahSpanProgress();
    await retrySingleAyah(verseNumber);
  }

  // ---- Self-Recite Rating (Warsh / Qalun zero-download mode) ----

  void recordSelfReciteAyah({required bool confident}) {
    final v = activeVerse;
    if (v == null) return;
    HapticFeedback.selectionClick();
    _resultsByVerse[v.verseNumber] = AyahTakeResult(
      state: confident ? AyahState.selfChecked : AyahState.noted,
      heardArabic: '',
      flags: confident
          ? const []
          : [
              const AyahFlagInfo(
                phoneticWordIndex: 0,
                displayWordIndex: 0,
                siteClass: 'self_review',
                labelAr: 'تحتاج مراجعة',
                isWordLevel: true,
              ),
            ],
      checkedSites: 1,
      wordCount: displayWordsFor(v).length,
    );
    final list = activeVerses;
    if (_activeIdx + 1 < list.length) {
      _activeIdx++;
      _saveResumePoint();
    } else {
      openSummary();
    }
    _safeNotify();
  }

  // ---- App Lifecycle ----

  void handleLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused || state == AppLifecycleState.detached) &&
        (_isListening || _isEvaluating)) {
      _isPaused = true;
      unawaited(stopAllListening(keepPausedBanner: true));
    }
  }

  // ---- Audio Session & Mic Control ----

  Future<void> toggleListen() async {
    if (_isEvaluating) return;
    if (_isListening) {
      // Stop strictly in place: freeze active ayah & keep all red/green states intact.
      await stopAllListening(keepPausedBanner: true);
      return;
    }
    await startListening();
  }

  Future<void> startListening() async {
    if (_isEvaluating || _selfReciteMode) return;
    await stopOwnVoiceReplay();
    if (vm.playingVerse != null) {
      await vm.stopAudio();
    }
    final verse = activeVerse;
    if (verse == null) return;

    final hasPerm = await _mic.hasPermission();
    if (!hasPerm) {
      _showNotice('يرجى السماح بصلاحية الميكروفون من إعدادات الهاتف لاستخدام التسميع.');
      return;
    }

    HapticFeedback.mediumImpact();
    _handoffQueue.clear();
    _takeBuf.clear();
    _hpFilter.reset();
    _pushBatcher.reset();
    _audioMonitor.reset();
    for (var i = 0; i < _waveformBars.length; i++) {
      _waveformBars[i] = 0.08;
    }
    waveformNotifier.value = List<double>.unmodifiable(_waveformBars);
    micLevelNotifier.value = 0.0;
    _micLevel = 0.0;
    _pausedOnNote = false;
    _isPaused = false;
    _isListening = true;
    _isUsingSampleClip = false;
    _isSpeaking = false;
    _isOpening = false;
    _suggestHintGlow = false;
    _showMidAyahRescue = false;
    _settledArabic = '';
    _tailArabic = '';
    _calmHintAr = null;
    _liveSettledRevealCount = _passedPrefixDisplayCount;
    _liveCursorDisplayIdx = ayahResumeDisplayWord;
    _lastPlace = null;
    _isFirstAyahOfTake = true;
    _resetStuckTimer();
    _startElapsedTimer();
    _safeNotify();

    try {
      await _openFreshPushSession();
      await _mic.start(
        onSamples: _onMicSamples,
        onLevel: (lvl) {
          if ((lvl - _micLevel).abs() >= 0.04) {
            _micLevel = lvl;
            micLevelNotifier.value = lvl;
          }
        },
        onError: (err) {
          debugPrint('Recite mic error: $err');
          unawaited(stopAllListening());
          _showNotice('توقّف الميكروفون بشكل مفاجئ. اضغط «ابدأ التسميع» للمتابعة.');
        },
      );
    } on TajweedError catch (e) {
      await stopAllListening();
      _showNotice(_friendlyError(e));
    } catch (e) {
      await stopAllListening();
      _showNotice('تعذّر تشغيل الميكروفون: $e');
    }
  }

  Future<void> runSampleClip() async {
    final m = _tf.model;
    if (m == null || m.sampleClips.isEmpty || _isListening || _isEvaluating) return;
    final clip = m.sampleClips.first;
    final epoch = ++_takeEpoch;
    _isListening = true;
    _isUsingSampleClip = true;
    _isSpeaking = true;
    _settledArabic = '';
    _tailArabic = '';
    _calmHintAr = null;
    _liveSettledRevealCount = 0;
    _liveCursorDisplayIdx = 0;
    _lastPlace = null;
    _safeNotify();
    try {
      final session = await _tf.startSampleClip(clip);
      if (_disposed || epoch != _takeEpoch) {
        unawaited(session.cancel().catchError((Object _) {}));
        return;
      }
      _currentSession = session;
      _attachSessionStreams(session, epoch);
    } catch (e) {
      _isListening = false;
      _isUsingSampleClip = false;
      _isSpeaking = false;
      _showNotice('تعذّر تشغيل العينة: $e');
    }
  }

  void _onMicSamples(Int16List rawSamples) {
    if (!_isListening || _isUsingSampleClip) return;
    final samples = _hpFilter.process(rawSamples);
    final prevHealth = _audioMonitor.status;
    final lvl = ContinuousPcmMic.computeNormalizedLevel(samples);
    if (!_isEvaluating) {
      _waveformBars.removeAt(0);
      _waveformBars.add(lvl.clamp(0.08, 1.0));
      waveformNotifier.value = List<double>.unmodifiable(_waveformBars);
    }
    if (_isEvaluating) {
      if (!_speechGate.isMuted) {
        _handoffQueue.add(samples);
        while (_handoffQueue.length > 200) {
          _handoffQueue.removeAt(0);
        }
      }
      return;
    }
    final readyChunks = _speechGate.ingest(
      samples,
      levelOverride: lvl,
      dynamicThreshold: _audioMonitor.adaptiveOnsetThreshold,
    );
    _audioMonitor.ingestPcm(
      samples,
      isSpeech: _isSpeaking || (_speechGate.isOpen && lvl >= _audioMonitor.adaptiveOnsetThreshold),
      levelOverride: lvl,
      weakSubThresholdMs: _speechGate.weakSubThresholdMs,
    );
    if (_audioMonitor.status != prevHealth) {
      _safeNotify();
    }
    if (readyChunks.isEmpty) return;
    final s = _currentSession;
    for (final chunk in readyChunks) {
      _takeBuf.add(chunk);
      if (s != null) {
        for (final batch in _pushBatcher.add(chunk)) {
          unawaited(s.pushInt16(batch).catchError((Object _) {}));
        }
      }
    }
  }

  Future<void> _openFreshPushSession({
    List<Int16List>? seedSamples,
    Duration? muteFor,
  }) async {
    final epoch = ++_takeEpoch;
    _endpointTimer?.cancel();
    _endpointTimer = null;
    final hasSeeds = seedSamples != null && seedSamples.isNotEmpty;
    if (!hasSeeds) {
      _hpFilter.reset();
    }
    _pushBatcher.reset();
    if (hasSeeds) {
      _speechGate.openImmediately();
    } else {
      _speechGate.reset(muteFor: muteFor);
    }
    _sawSpeechInTake = false;
    _lastSpeechEndMs = 0;
    _openingEndMs = null;
    _restartStartMs = null;
    _ayahStartMs = null;
    _firstMeaningfulTokenMs = null;
    _lastMeaningfulTokenCount = 0;
    _lastTokenProgressAt = null;
    _isOpening = false;
    _lastPlace = null;
    _lastTokens = const [];
    if (!_reciteAnywhereWaiting) {
      _detectCandidates = const [];
    }

    await _chunkSub?.cancel();
    await _eventSub?.cancel();
    _chunkSub = null;
    _eventSub = null;

    final session = await _tf.startPushSession();
    if (_disposed || epoch != _takeEpoch) {
      unawaited(session.cancel().catchError((Object _) {}));
      return;
    }
    _currentSession = session;
    _attachSessionStreams(session, epoch);

    if (seedSamples != null && seedSamples.isNotEmpty) {
      for (final chunk in seedSamples) {
        if (chunk.isEmpty) continue;
        _takeBuf.add(chunk);
        unawaited(session.pushInt16(chunk).catchError((Object _) {}));
      }
    }
  }

  void _attachSessionStreams(TajweedSession session, int epoch) {
    unawaited(_chunkSub?.cancel());
    unawaited(_eventSub?.cancel());

    _chunkSub = session.chunks.listen((chunk) {
      if (_disposed || epoch != _takeEpoch || _isEvaluating) return;
      _handleChunk(chunk, epoch);
    });

    _eventSub = session.events.listen((ev) {
      if (_disposed || epoch != _takeEpoch) return;
      if (ev is TajweedSpeechStarted) {
        _sawSpeechInTake = true;
        _isSpeaking = true;
        _cancelStuckTimer();
        _safeNotify();
      } else if (ev is TajweedSpeechEnded) {
        _isSpeaking = false;
        _resetStuckTimer();
        _scheduleEndpointCheck(epoch, _takeBuf.totalMs, false);
        _safeNotify();
      } else if (ev is TajweedInterrupted) {
        _isPaused = true;
        _calmHintAr = 'انقطع الصوت مؤقتًا — سيتم حفظ تقدّمك.';
        _safeNotify();
      } else if (ev is TajweedResumed) {
        _isPaused = false;
        _calmHintAr = null;
        _safeNotify();
      } else if (ev is TajweedBackendChanged) {
        _backendName = ev.backend.name;
        _safeNotify();
      } else if (ev is TajweedEnded) {
        if (ev.reason == TajweedEndReason.error && ev.error != null) {
          unawaited(stopAllListening());
          _showNotice(_friendlyError(ev.error!));
        } else if (!_isEvaluating) {
          if (_mic.isRunning && !_isUsingSampleClip) {
            unawaited(_recoverUnexpectedSessionEnd(epoch));
          } else {
            unawaited(finishCurrentAyahManually());
          }
        }
      }
    });
  }

  void _handleChunk(TajweedChunk chunk, int epoch) {
    final decoded = chunk.decoded;
    if (chunk.speech) {
      _sawSpeechInTake = true;
      _lastSpeechEndMs = chunk.endMs;
      _cancelStuckTimer();
      if (_showMidAyahRescue) _showMidAyahRescue = false;
    }
    _lastTokens = decoded.tokens;
    _audioMonitor.ingestTokens(decoded.tokens);

    var meaningfulCount = 0;
    for (final tok in decoded.tokens) {
      if (tok.id >= 2 && tok.id <= TajweedPhonemeFormatter.longUuId) {
        meaningfulCount++;
        _firstMeaningfulTokenMs ??= tok.firstMs;
      }
    }
    if (meaningfulCount > _lastMeaningfulTokenCount) {
      _lastMeaningfulTokenCount = meaningfulCount;
      _lastTokenProgressAt = DateTime.now();
    }

    var verse = activeVerse;
    var nextSettledReveal = _liveSettledRevealCount;
    var nextCursor = _liveCursorDisplayIdx;
    var nextCalmHint = _calmHintAr;
    var nextOpening = _isOpening;
    PlaceTrackResult? place;

    // Offline 6,236-ayah Auto-Detection («اقرأ من أي موضع»): ALWAYS handled here
    // unconditionally so chunks never leak into the hidden background Surah.
    if (_reciteAnywhereWaiting) {
      final liveFmt = TajweedPhonemeFormatter.formatTokens(
        decoded.tokens,
        settledCount: decoded.settled,
        wordBarTokenId: _tf.model?.tokens.wordBar ?? TajweedPhonemeFormatter.wordBarId,
      );
      if (liveFmt.full.isNotEmpty) {
        _lastHeardArabic = liveFmt.full;
      }
      _isSpeaking = chunk.speech;
      _backendName = chunk.backend.name;
      if (!chunk.speech) {
        _scheduleReciteAnywherePauseCheck(epoch);
      } else {
        _endpointTimer?.cancel();
        _endpointTimer = null;
      }
      if (isHafs &&
          !_selfReciteMode &&
          !_isUsingSampleClip &&
          !_autoDetectBusy &&
          _sharedLocator != null) {
        _runReciteAnywhereLocate(decoded.tokens, epoch, isPaused: false);
      } else if (_sharedLocator == null) {
        _calmHintAr = 'جارٍ تجهيز فهرس الآيات...';
      }
      _safeNotify();
      return;
    }

    if (verse != null && _placeFollower != null) {
      var dispWords = displayWordsFor(verse);
      var phCount = _placeFollower!
          .ayahs[_activeIdx.clamp(0, _placeFollower!.ayahs.length - 1)]
          .wordCount;

      place = _placeFollower!.trackTokens(
        activeAyahIdx: _activeIdx,
        tokens: decoded.tokens,
        settledCount: decoded.settled,
        allowTaawudh: _isFirstAyahOfTake && _ayahResumePhoneticWord == 0,
        startWordIdx: _ayahResumePhoneticWord,
      );

      // Auto-sync seamlessly if the user opened a resumed Surah (e.g. Ayah 4)
      // and started reciting from an earlier ayah (e.g. Ayah 1) before completing any ayah.
      if (place.status == PlaceStatus.earlierAyah &&
          place.nextAyahIdx != null &&
          _resultsByVerse.isEmpty) {
        _activeIdx = place.nextAyahIdx!;
        _availableResumeVerse = null;
        _clearActiveAyahSpanProgress();
        verse = activeVerse!;
        dispWords = displayWordsFor(verse);
        phCount = _placeFollower!
            .ayahs[_activeIdx.clamp(0, _placeFollower!.ayahs.length - 1)]
            .wordCount;
        place = _placeFollower!.trackTokens(
          activeAyahIdx: _activeIdx,
          tokens: decoded.tokens,
          settledCount: decoded.settled,
          allowTaawudh: true,
          startWordIdx: 0,
        );
        nextSettledReveal = 0;
        nextCursor = 0;
        nextCalmHint = 'بدأت معك من الآية ${formatNum(verse.verseNumber)} — واصل بهدوء';
        _saveResumePoint();
      }
      _lastPlace = place;

      // Sync smoothly if the learner spontaneously restarted from word 0.
      if (place.effectiveStartWordIdx < _ayahResumePhoneticWord) {
        _ayahResumePhoneticWord = place.effectiveStartWordIdx;
        _passedPrefixDisplayCount = place.effectiveStartWordIdx == 0
            ? 0
            : TajweedPhonemeFormatter.mapPhoneticWordToDisplay(
                  place.effectiveStartWordIdx - 1,
                  phCount,
                  dispWords.length,
                ) +
                1;
        nextSettledReveal = _passedPrefixDisplayCount;
      }

      if (place.openingEndTokenIdx != null &&
          place.openingEndTokenIdx! < decoded.tokens.length) {
        _openingEndMs = decoded.tokens[place.openingEndTokenIdx!].firstMs;
      }
      if (place.restartTokenIdx != null &&
          place.restartTokenIdx! < decoded.tokens.length) {
        _restartStartMs = decoded.tokens[place.restartTokenIdx!].firstMs;
      }
      if (place.ayahStartTokenIdx != null &&
          place.ayahStartTokenIdx! < decoded.tokens.length) {
        _ayahStartMs = decoded.tokens[place.ayahStartTokenIdx!].firstMs;
      }

      switch (place.status) {
        case PlaceStatus.opening:
          nextOpening = true;
          nextCalmHint = 'استمع إلى الاستعاذة/البسملة — واصل إلى الآية ${formatNum(verse.verseNumber)}';
          nextSettledReveal = _passedPrefixDisplayCount;
          nextCursor = ayahResumeDisplayWord;
          break;
        case PlaceStatus.inAyah:
          nextOpening = false;
          if (place.isUnmatchedSpeech) {
            nextCalmHint = 'جارٍ التقاط التلاوة للتحقّق...';
          } else {
            nextCalmHint = place.restartTokenIdx != null
                ? 'رصدتُ إعادة نظيفة من بداية الآية — واصل بهدوء.'
                : (place.ayahStartTokenIdx != null
                    ? 'تم التقاط بداية الآية — واصل بهدوء.'
                    : null);
          }
          // True word-by-word reveal using strictly settled, matched words!
          final mappedSettled = place.settledFollowedWordCount == 0
              ? 0
              : (place.reachedEnd && decoded.settled >= decoded.tokens.length - 1
                  ? dispWords.length
                  : TajweedPhonemeFormatter.mapPhoneticWordToDisplay(
                        place.settledFollowedWordCount - 1,
                        phCount,
                        dispWords.length,
                      ) +
                      1);
          final floorReveal = math.max(_passedPrefixDisplayCount, mappedSettled);
          if (floorReveal > nextSettledReveal) {
            nextSettledReveal = floorReveal;
          }
          nextCursor = TajweedPhonemeFormatter.mapPhoneticWordToDisplay(
            place.currentWordIdx,
            phCount,
            dispWords.length,
          );
          break;
        case PlaceStatus.noise:
          nextCalmHint = 'صوت غير تلاوة — في انتظار بداية الآية ${formatNum(verse.verseNumber)}';
          break;
        case PlaceStatus.readyForNextAyah:
          nextOpening = false;
          nextSettledReveal = dispWords.length;
          nextCursor = dispWords.isEmpty ? 0 : dispWords.length - 1;
          break;
        case PlaceStatus.jumpedAhead:
          nextOpening = false;
          break;
        case PlaceStatus.earlierAyah:
          final earlierNum = place.nextAyahIdx != null && place.nextAyahIdx! < activeVerses.length
              ? activeVerses[place.nextAyahIdx!].verseNumber
              : verse.verseNumber;
          nextCalmHint =
              'تقرأ الآية ${formatNum(earlierNum)} للربط — واصل إلى الآية ${formatNum(verse.verseNumber)}';
          break;
        case PlaceStatus.waiting:
          break;
      }
    }

    // Format live Arabic stream (always neutral while speaking — zero live flags!).
    var displayStartTok = 0;
    if (place != null) {
      if (place.ayahStartTokenIdx != null && place.ayahStartTokenIdx! > displayStartTok) {
        displayStartTok = place.ayahStartTokenIdx!;
      }
      if (place.restartTokenIdx != null && place.restartTokenIdx! > displayStartTok) {
        displayStartTok = place.restartTokenIdx!;
      }
      if (place.openingEndTokenIdx != null && place.openingEndTokenIdx! > displayStartTok) {
        displayStartTok = place.openingEndTokenIdx!;
      }
    }
    displayStartTok = displayStartTok.clamp(0, decoded.tokens.length);
    final displayTokens =
        displayStartTok > 0 ? decoded.tokens.sublist(displayStartTok) : decoded.tokens;
    final adjustedSettled = (decoded.settled - displayStartTok).clamp(0, displayTokens.length);
    final adjustedBreaks = <int>{};
    if (place != null &&
        !place.isUnmatchedSpeech &&
        (place.status == PlaceStatus.inAyah ||
            place.status == PlaceStatus.opening ||
            place.status == PlaceStatus.readyForNextAyah)) {
      for (final idx in place.wordBreakTokenIndices) {
        if (idx > displayStartTok) adjustedBreaks.add(idx - displayStartTok);
      }
    }

    final liveFormatted = TajweedPhonemeFormatter.formatTokens(
      displayTokens,
      settledCount: adjustedSettled,
      wordBarTokenId: _tf.model?.tokens.wordBar ?? TajweedPhonemeFormatter.wordBarId,
      wordBreakTokenIndices: adjustedBreaks,
    );
    if (liveFormatted.full.isNotEmpty) {
      _lastHeardArabic = liveFormatted.full;
    }
    if (_showRawPhonetics || _showLiveMirror) {
      _settledArabic = liveFormatted.settled;
      _tailArabic = liveFormatted.tail;
    }

    _isOpening = nextOpening;
    _isSpeaking = chunk.speech;
    _backendName = chunk.backend.name;
    _liveSettledRevealCount = nextSettledReveal;
    _liveCursorDisplayIdx = nextCursor;
    _calmHintAr = nextCalmHint;
    _safeNotify();

    if (_isUsingSampleClip || place == null) return;

    // Cross-Surah auto-detect when user opens a Surah and recites a different ayah/Surah.
    // In normal Surah/Maqta' mode (`!_reciteAnywhereWaiting`), ONLY jump silently on a
    // high-confidence exact lock in non-noisy audio — NEVER pop up a random ayah list!
    if (isHafs &&
        !_selfReciteMode &&
        !_autoDetectBusy &&
        _autoDetectAyah &&
        _resultsByVerse.isEmpty &&
        _audioMonitor.status != AudioHealthStatus.noisy &&
        _sharedLocator != null &&
        (place.isUnmatchedSpeech || place.followedWordCount == 0) &&
        meaningfulCount >= 6) {
      final loc = _sharedLocator!.locate(
        decoded.tokens,
        preferredSurah: _currentSpec.surahNumber,
      );
      if (loc.isConfidentLock && loc.exactMatch != null && loc.confidence >= 0.80) {
        final em = loc.exactMatch!;
        if (em.surah != _currentSpec.surahNumber || em.ayah != activeVerse?.verseNumber) {
          unawaited(_adoptDetectedAyah(em, epoch));
          return;
        }
      }
    }

    // 1. Calm jump detection (only when multi-word jump confirmed).
    // Before any ayah is completed in this session, smoothly follow where the
    // learner started instead of flagging Ayah 1 in red!
    if (place.status == PlaceStatus.jumpedAhead && place.nextAyahIdx != null) {
      final jumpedVerse = activeVerses[place.nextAyahIdx!].verseNumber;
      if (_resultsByVerse.isEmpty && _autoDetectAyah && isHafs && !_selfReciteMode) {
        unawaited(_adoptDetectedAyah(
          AyahLocateCandidate(
            surah: _currentSpec.surahNumber,
            ayah: jumpedVerse,
            similarity: 1.0,
            matchedPrefixLen: 0,
            candidateLen: 0,
          ),
          epoch,
        ));
        return;
      }
      unawaited(_handleJumpedAyah(jumpedVerse, epoch));
      return;
    }

    // 2. Continuous `wasl` into next ayah: slice cleanly & keep mic hot!
    if (place.status == PlaceStatus.readyForNextAyah &&
        place.splitTokenIdx != null &&
        place.splitTokenIdx! < decoded.tokens.length) {
      final splitMs = decoded.tokens[place.splitTokenIdx!].firstMs;
      unawaited(_commitAyahTake(
        epoch: epoch,
        waslSplitMs: splitMs,
        continueHandsFree: true,
        isManualStop: false,
      ));
      return;
    }

    // 3. Wall-clock auto-endpointing (handles silence, chatter flush,
    //    noisy-room VAD flicker, mid-ayah phrase pauses & wrong-ayah takes).
    _scheduleEndpointCheck(epoch, chunk.endMs, chunk.speech);
  }

  void _scheduleEndpointCheck(int epoch, int nowMs, bool isSpeech) {
    if (_reciteAnywhereWaiting) {
      _scheduleReciteAnywherePauseCheck(epoch);
      return;
    }
    _endpointTimer?.cancel();
    _endpointTimer = null;

    final pauseTarget = _rhythm.postAyahSilenceMs;
    if (pauseTarget == null ||
        _isUsingSampleClip ||
        !_isListening ||
        _isEvaluating ||
        epoch != _takeEpoch) {
      return;
    }

    final place = _lastPlace;
    final verse = activeVerse;
    final ayahTrack = _placeFollower != null && _activeIdx < _placeFollower!.ayahs.length
        ? _placeFollower!.ayahs[_activeIdx]
        : null;
    final phCount = ayahTrack?.wordCount ?? 0;
    final startPh = _ayahResumePhoneticWord.clamp(0, math.max(0, phCount - 1)).toInt();
    final wordsCoveredInTake = (place?.followedWordCount ?? 0) - startPh;
    final remainingWords = phCount - startPh;
    final isNoise = place?.status == PlaceStatus.noise;
    final isEarlierAyah = place?.status == PlaceStatus.earlierAyah;
    final isUnmatched = !isEarlierAyah &&
        (place?.isUnmatchedSpeech == true ||
            (_lastMeaningfulTokenCount >= 6 &&
                ((place?.followedWordCount ?? 0) == 0 ||
                    (phCount >= 3 && wordsCoveredInTake <= 0))));

    // Before completing any ayah, try a relaxed pause-time auto-detect on unmatched
    // speech (only in non-noisy audio) so reciting a different ayah jumps smoothly
    // on a high-confidence match without popping up a distracting list.
    if (!_reciteAnywhereWaiting &&
        _resultsByVerse.isEmpty &&
        _autoDetectAyah &&
        isHafs &&
        !_selfReciteMode &&
        !_autoDetectBusy &&
        _audioMonitor.status != AudioHealthStatus.noisy &&
        _sharedLocator != null &&
        isUnmatched &&
        !isSpeech &&
        _lastTokens.isNotEmpty) {
      final loc = _sharedLocator!.locate(
        _lastTokens,
        preferredSurah: _currentSpec.surahNumber,
        isPausedOrFinal: true,
      );
      if (loc.isConfidentLock && loc.exactMatch != null && loc.confidence >= 0.80) {
        final em = loc.exactMatch!;
        if (em.surah != _currentSpec.surahNumber || em.ayah != verse?.verseNumber) {
          unawaited(_adoptDetectedAyah(em, epoch));
          return;
        }
      }
    }
    final isStrayGarbage = _lastMeaningfulTokenCount > 0 &&
        _lastMeaningfulTokenCount < 6 &&
        !(place?.reachedEnd ?? false) &&
        wordsCoveredInTake == 0 &&
        !isNoise &&
        !isEarlierAyah;

    var isClauseOrWaqf = false;
    var lastMatchedStoppable = false;
    final lastMatchedPh = phCount > 0
        ? ((place?.followedWordCount ?? 0) - 1).clamp(startPh, phCount - 1).toInt()
        : startPh;
    if (ayahTrack != null && verse != null && phCount > 0 && place != null && !place.isUnmatchedSpeech) {
      lastMatchedStoppable = ayahTrack.words[lastMatchedPh].stoppableAfter;
      final dispWords = displayWordsFor(verse);
      final dispIdx = TajweedPhonemeFormatter.mapPhoneticWordToDisplay(
        lastMatchedPh,
        phCount,
        dispWords.length,
      );
      isClauseOrWaqf =
          dispIdx < dispWords.length && TajweedPhonemeFormatter.endsWithPauseMark(dispWords[dispIdx]);
    }

    final plan = resolveEndpointDecision(
      pauseTargetMs: pauseTarget,
      phCount: phCount,
      startPh: startPh,
      followedWordCount: place?.followedWordCount ?? 0,
      reachedEnd: place?.reachedEnd ?? false,
      isUnmatchedSpeech: place?.isUnmatchedSpeech ?? false,
      isNoise: isNoise,
      isEarlierAyah: isEarlierAyah,
      isUnmatched: isUnmatched,
      isStrayGarbage: isStrayGarbage,
      trailingUnmatchedTokens: place?.trailingUnmatchedTokens ?? 0,
      lastMatchedStoppable: lastMatchedStoppable,
      isClauseOrWaqf: isClauseOrWaqf,
      longAyahCheckpoints: _longAyahCheckpoints,
    );
    final action = plan.action;
    final targetSilenceMs = plan.targetSilenceMs;
    final midEndPh = plan.useMidEnd
        ? (plan.midEndOffset + lastMatchedPh).clamp(startPh, math.max(startPh, phCount - 1)).toInt()
        : null;
    assert(remainingWords >= 0);

    if (action == null) return;

    final int delayMs;
    if (!isSpeech) {
      final alreadySilentMs = _lastSpeechEndMs > 0 ? math.max(0, nowMs - _lastSpeechEndMs) : 0;
      delayMs = math.max(0, targetSilenceMs - alreadySilentMs);
    } else {
      // Noisy-room protection: if fan/AC/background keeps `chunk.speech` flickering
      // true after meaningful tokens stopped advancing, trigger cleanly after stall.
      final stallMs = _lastTokenProgressAt == null
          ? 0
          : DateTime.now().difference(_lastTokenProgressAt!).inMilliseconds;
      final stallThreshold = targetSilenceMs + 700;
      delayMs = math.max(120, stallThreshold - stallMs);
    }

    final chosenAction = action;
    final chosenMidEnd = midEndPh;
    if (delayMs == 0) {
      scheduleMicrotask(() {
        unawaited(_executeEndpointAction(epoch, chosenAction, chosenMidEnd, startPh, phCount));
      });
    } else {
      _endpointTimer = Timer(Duration(milliseconds: delayMs), () {
        unawaited(_executeEndpointAction(epoch, chosenAction, chosenMidEnd, startPh, phCount));
      });
    }
  }

  Future<void> _executeEndpointAction(
    int epoch,
    String action,
    int? midEndPh,
    int startPh,
    int phCount,
  ) async {
    if (_disposed || _isEvaluating || !_isListening || epoch != _takeEpoch) return;
    if (action == 'flush_noise' || action == 'flush_rabt') {
      _endpointTimer?.cancel();
      _endpointTimer = null;
      final stale = _currentSession;
      _currentSession = null;
      _takeEpoch++;
      await _chunkSub?.cancel();
      await _eventSub?.cancel();
      _chunkSub = null;
      _eventSub = null;
      await stale?.cancel().catchError((Object _) {});
      if (_disposed || !_isListening || _isEvaluating) return;
      _handoffQueue.clear();
      _takeBuf.clear();
      _settledArabic = '';
      _tailArabic = '';
      _lastHeardArabic = '';
      final vNum = activeVerse?.verseNumber ?? 1;
      _calmHintAr = action == 'flush_rabt'
          ? 'قرأت آية سابقة للربط — تفضّل الآن بالآية ${formatNum(vNum)}'
          : 'في انتظار بداية الآية ${formatNum(vNum)}...';
      _resetStuckTimer();
      try {
        await _openFreshPushSession();
      } catch (_) {
        _finishStopped(calmHint: 'توقّف الاستماع. اضغط «ابدأ التسميع» للمتابعة.');
        return;
      }
      _safeNotify();
      return;
    }

    if (action == 'mid' && midEndPh != null) {
      await _commitAyahTake(
        epoch: epoch,
        waslSplitMs: null,
        continueHandsFree: true,
        isManualStop: false,
        evalStartWordIdx: startPh,
        evalEndWordIdx: midEndPh,
        isMidAyahPhrase: midEndPh < phCount - 1,
      );
      return;
    }

    await _commitAyahTake(
      epoch: epoch,
      waslSplitMs: null,
      continueHandsFree: true,
      isManualStop: false,
      evalStartWordIdx: _ayahResumePhoneticWord,
      evalEndWordIdx: null,
      isMidAyahPhrase: false,
    );
  }

  /// Manual "إنهاء الآية / التالي" commit while keeping hands-free flow smooth.
  Future<void> finishCurrentAyahManually({bool continueHandsFree = false}) async {
    if (_isEvaluating) return;
    final place = _lastPlace;
    int? waslSplitMs;
    if (place != null &&
        place.status == PlaceStatus.readyForNextAyah &&
        place.splitTokenIdx != null &&
        place.splitTokenIdx! < _lastTokens.length) {
      waslSplitMs = _lastTokens[place.splitTokenIdx!].firstMs;
    }
    await _commitAyahTake(
      epoch: _takeEpoch,
      waslSplitMs: waslSplitMs,
      continueHandsFree: continueHandsFree,
      isManualStop: !continueHandsFree,
    );
  }

  Future<void> _handleJumpedAyah(int jumpedVerseNum, int epoch) async {
    if (_isEvaluating || epoch != _takeEpoch) return;
    final verse = activeVerse;
    if (verse == null) return;

    _isEvaluating = true;
    _takeEpoch++;
    _cancelTimers();
    final oldSession = _currentSession;
    _currentSession = null;
    await _chunkSub?.cancel();
    await _eventSub?.cancel();
    _chunkSub = null;
    _eventSub = null;
    final replayPcm = _takeBuf.sliceMs(startMs: 0);
    final keepHot = _handsFreeOnMistake && _mic.isRunning && !_isUsingSampleClip;
    if (!keepHot) {
      await _mic.stop();
    }
    await oldSession?.cancel().catchError((Object _) {});
    _handoffQueue.clear();
    _takeBuf.clear();

    Uint8List? wavBytes;
    if (replayPcm.length >= TajweedFormerService.pcmSampleRate ~/ 4) {
      wavBytes = encodePcm16ToWav(replayPcm);
      _cacheWav(verse.verseNumber, wavBytes);
    }

    if (_hapticOnMistake) HapticFeedback.heavyImpact();
    final heardSnippet = _lastHeardArabic.trim();
    String? jumpedUthmaniSnippet;
    final jumpedMatches = activeVerses.where((v) => v.verseNumber == jumpedVerseNum);
    if (jumpedMatches.isNotEmpty) {
      final jWords = displayWordsFor(jumpedMatches.first);
      if (jWords.isNotEmpty) {
        final head = jWords.length > 5 ? jWords.sublist(0, 5) : jWords;
        jumpedUthmaniSnippet = jWords.length > 5 ? '${head.join(' ')}...' : head.join(' ');
      }
    }
    _resultsByVerse[verse.verseNumber] = AyahTakeResult(
      state: AyahState.noted,
      heardArabic: heardSnippet,
      flags: [
        AyahFlagInfo(
          phoneticWordIndex: 0,
          displayWordIndex: 0,
          siteClass: 'wrong_ayah',
          labelAr:
              'قرأت الآية ${formatNum(jumpedVerseNum)} بدلًا من الآية ${formatNum(verse.verseNumber)}',
          detailArabic: jumpedUthmaniSnippet,
          explanationAr: jumpedUthmaniSnippet != null
              ? 'التقط الميكروفون منك: «$jumpedUthmaniSnippet» — المطلوب الآية ${formatNum(verse.verseNumber)}.'
              : 'انتقلت إلى الآية ${formatNum(jumpedVerseNum)} — أعد قراءة الآية ${formatNum(verse.verseNumber)}.',
          expectedCueAr: 'الآية ${formatNum(verse.verseNumber)}',
          heardCueAr: jumpedUthmaniSnippet != null
              ? '«$jumpedUthmaniSnippet» (آية ${formatNum(jumpedVerseNum)})'
              : 'الآية ${formatNum(jumpedVerseNum)}',
          heardArabic: heardSnippet.isNotEmpty ? heardSnippet : null,
          isWholeAyah: true,
        ),
      ],
      checkedSites: 1,
      wordCount: displayWordsFor(verse).length,
      wavBytes: wavBytes,
    );
    _settledArabic = '';
    _tailArabic = '';
    _liveSettledRevealCount = _passedPrefixDisplayCount;
    _liveCursorDisplayIdx = ayahResumeDisplayWord;
    _pausedOnNote = true;
    _suggestHintGlow = true;
    _saveResumePoint();

    if (keepHot) {
      _isListening = true;
      _isSpeaking = false;
      _isEvaluating = false;
      _calmHintAr =
          'انتقلت للآية ${formatNum(jumpedVerseNum)} — أعد الآية ${formatNum(verse.verseNumber)} مباشرة';
      _resetStuckTimer();
      try {
        await _openFreshPushSession(muteFor: const Duration(milliseconds: 380));
      } catch (_) {
        _finishStopped(calmHint: 'توقّف الاستماع. اضغط «ابدأ التسميع» للمتابعة.');
        return;
      }
      _safeNotify();
      return;
    }

    _isListening = false;
    _isUsingSampleClip = false;
    _isSpeaking = false;
    _micLevel = 0.0;
    micLevelNotifier.value = 0.0;
    _isEvaluating = false;
    _calmHintAr =
        'توقّفت لأنك انتقلت للآية ${formatNum(jumpedVerseNum)} — اضغط الميكروفون لإعادة الآية ${formatNum(verse.verseNumber)}.';
    _safeNotify();
  }

  Future<void> _recoverUnexpectedSessionEnd(int epoch) async {
    if (_isEvaluating || epoch != _takeEpoch || !_mic.isRunning) return;
    _isEvaluating = true;
    _takeEpoch++;
    final ended = _currentSession;
    _currentSession = null;
    await _chunkSub?.cancel();
    await _eventSub?.cancel();
    _chunkSub = null;
    _eventSub = null;
    await ended?.cancel().catchError((Object _) {});
    _handoffQueue.clear();
    _takeBuf.clear();
    try {
      await _openFreshPushSession();
      _isEvaluating = false;
      _calmHintAr = 'الميكروفون ما زال مفتوحًا — واصل الآية الحالية.';
      _safeNotify();
    } catch (_) {
      _finishStopped(calmHint: 'توقّف الاستماع. اضغط «ابدأ التسميع» للمتابعة.');
    }
  }

  Future<void> _commitAyahTake({
    required int epoch,
    required int? waslSplitMs,
    required bool continueHandsFree,
    required bool isManualStop,
    int? evalStartWordIdx,
    int? evalEndWordIdx,
    bool isMidAyahPhrase = false,
  }) async {
    if (_reciteAnywhereWaiting) return;
    if (_isEvaluating || epoch != _takeEpoch) return;
    final verse = activeVerse;
    if (verse == null) return;
    _detectCandidates = const [];
    final effectiveStartWordIdx = evalStartWordIdx ?? _ayahResumePhoneticWord;
    final effectiveEndWordIdx = evalEndWordIdx;

    _isEvaluating = true;
    _evalProgress = 0.18;
    _evalStageLabelAr = 'استلام التلاوة...';
    final evalVisualSw = Stopwatch()..start();
    _takeEpoch++;
    _cancelTimers();
    final activeSession = _currentSession;
    _currentSession = null;
    final prevPlace = _lastPlace;
    final wasWasl = waslSplitMs != null;

    // Choose exact start of the clean ayah audio with generous onset cushions
    // so soft bilabial nasals (مَن / مِن) are never trimmed before the vowel peak.
    final hasSpokenPrefixCut = (_ayahStartMs != null && _ayahStartMs! > 280) ||
        (_restartStartMs != null && _restartStartMs! > 220) ||
        (_openingEndMs != null && _openingEndMs! > 220);
    final needsAcousticReRun = wasWasl || hasSpokenPrefixCut;

    var startMs = 0;
    if (_ayahStartMs != null && _ayahStartMs! > 280) {
      startMs = (_ayahStartMs! - 240).clamp(0, _takeBuf.totalMs);
    } else if (_restartStartMs != null && _restartStartMs! > 220) {
      startMs = (_restartStartMs! - 180).clamp(0, _takeBuf.totalMs);
    } else if (_openingEndMs != null && _openingEndMs! > 220) {
      startMs = (_openingEndMs! - 180).clamp(0, _takeBuf.totalMs);
    } else if (_firstMeaningfulTokenMs != null && _firstMeaningfulTokenMs! > 1200) {
      startMs = (_firstMeaningfulTokenMs! - 320).clamp(0, _takeBuf.totalMs);
    }

    // Snapshot pure single-ayah PCM slice (for own-voice WAV replay AND sliced eval).
    // When `startMs > 0` is pure leading silence (`!needsAcousticReRun`), keep the
    // live streaming session and slice head matrices in RAM in < 0.1 ms instead of
    // re-running the entire neural network!
    Int16List? evalSlicePcm;
    Int16List? replayPcm;
    Int16List? nextCarryPcm;
    final trimLeadingMs = (!needsAcousticReRun && startMs > 0) ? startMs : 0;
    if (!_isUsingSampleClip) {
      if (wasWasl) {
        final endMs = (waslSplitMs + 40).clamp(startMs, _takeBuf.totalMs);
        evalSlicePcm = _takeBuf.sliceMs(startMs: startMs, endMs: endMs);
        replayPcm = evalSlicePcm;
        final carryStartMs = (waslSplitMs - 60).clamp(0, _takeBuf.totalMs);
        nextCarryPcm = _takeBuf.sliceMs(startMs: carryStartMs);
      } else {
        replayPcm = _takeBuf.sliceMs(startMs: startMs);
        if (needsAcousticReRun && startMs > 0) {
          evalSlicePcm = replayPcm;
        }
      }
    }

    await _chunkSub?.cancel();
    await _eventSub?.cancel();
    _chunkSub = null;
    _eventSub = null;

    // If the user explicitly clicked "Done / Next" (`continueHandsFree == true`)
    // OR finished reciting an ayah in hands-free mode, keep the mic hot so the
    // session seamlessly continues to the next ayah when correct.
    final keepMicHot = continueHandsFree && !_isUsingSampleClip;
    if (!keepMicHot) {
      await _mic.stop();
      _isListening = false;
      _micLevel = 0.0;
    micLevelNotifier.value = 0.0;
    }
    _isSpeaking = false;
    _safeNotify();

    try {
      // Pure silence or opening-only / dominant noise: handle gracefully.
      if (!_isUsingSampleClip &&
          !_sawSpeechInTake &&
          (prevPlace == null || prevPlace.status == PlaceStatus.waiting)) {
        await activeSession?.cancel().catchError((Object _) {});
        if (keepMicHot && _mic.isRunning) {
          _takeBuf.clear();
          _isEvaluating = false;
          await _openFreshPushSession();
          _safeNotify();
          return;
        }
        _finishStopped(calmHint: 'لم ألتقط صوتًا — اضغط «ابدأ التسميع» وتكلّم بوضوح.');
        return;
      }

      if (!_isUsingSampleClip &&
          prevPlace != null &&
          (prevPlace.status == PlaceStatus.noise || prevPlace.status == PlaceStatus.opening)) {
        await activeSession?.cancel().catchError((Object _) {});
        final hint = prevPlace.status == PlaceStatus.opening
            ? 'استقبلت الاستعاذة/البسملة — تفضّل الآن بقراءة الآية ${formatNum(verse.verseNumber)}.'
            : 'لم ألتقط تلاوة واضحة — أعد المحاولة بالقرب من الميكروفون.';
        if (_mic.isRunning) {
          _handoffQueue.clear();
          _takeBuf.clear();
          _settledArabic = '';
          _tailArabic = '';
          _calmHintAr = hint;
          _isEvaluating = false;
          _isFirstAyahOfTake = prevPlace.status == PlaceStatus.noise;
          await _openFreshPushSession();
          _safeNotify();
          return;
        }
        _finishStopped(calmHint: hint);
        return;
      }

      // Partial take stopped manually genuinely early (< 50% of a multi-word ayah):
      // save WAV + heard text without bogus deletion flags. When a user recited
      // >= 50% of the ayah (or any short <= 3-word ayah) and tapped stop/next,
      // evaluate what they said normally so they are never stuck!
      final totalDispWords = displayWordsFor(verse).length;
      final phTotal = _placeFollower != null && _activeIdx < _placeFollower!.ayahs.length
          ? _placeFollower!.ayahs[_activeIdx].wordCount
          : totalDispWords;
      final isNonMatchingSpeech = _lastTokens.length >= 6 &&
          (prevPlace == null || prevPlace.followedWordCount == 0);
      final isEarlyPartial = !isNonMatchingSpeech &&
          prevPlace != null &&
          prevPlace.status == PlaceStatus.inAyah &&
          !prevPlace.reachedEnd &&
          totalDispWords >= 4 &&
          prevPlace.followedWordCount < (phTotal * 0.5).ceil();
      if (!_isUsingSampleClip && isManualStop && !wasWasl && isEarlyPartial) {
        await activeSession?.cancel().catchError((Object _) {});
        if (replayPcm != null && replayPcm.length >= TajweedFormerService.pcmSampleRate ~/ 4) {
          final wav = encodePcm16ToWav(replayPcm);
          _cacheWav(verse.verseNumber, wav);
        }
        final dispLen = totalDispWords;
        final stoppedWord = TajweedPhonemeFormatter.mapPhoneticWordToDisplay(
              prevPlace.currentWordIdx,
              phTotal,
              dispLen,
            ) +
            1;
        _finishStopped(
          calmHint:
              'توقّفت عند الكلمة ${formatNum(stoppedWord)} من ${formatNum(dispLen)} — اضغط الميكروفون لإكمال الآية.',
        );
        return;
      }

      // ---- Obtain whole-take heads FIRST (single native session constraint!) ----
      // NEVER call `_openFreshPushSession()` before `activeSession.finish()` or
      // `evaluateSlicedPcm()` completes, because opening a new session cancels
      // the active native session!
      final totalSw = Stopwatch()..start();
      final finishSw = Stopwatch()..start();
      _setEvalStage(0.55, 'تحليل المخارج والحركات...');
      TajweedHeads? heads;
      TajweedSession? reportSession = activeSession;
      if (evalSlicePcm != null &&
          evalSlicePcm.length >= TajweedFormerService.pcmSampleRate ~/ 5) {
        await _tf.cancelSession(activeSession);
        final sliced = await _tf.evaluateSlicedPcm(pcm16: evalSlicePcm);
        heads = sliced?.heads;
        reportSession = sliced?.session;
      } else if (activeSession != null) {
        final tail = _pushBatcher.flush();
        if (tail.isNotEmpty) {
          await activeSession.pushInt16(tail).catchError((Object _) {});
        }
        heads = await _tf.finishSession(activeSession);
      }
      finishSw.stop();

      if (_disposed || heads == null) {
        _finishStopped();
        return;
      }

      final decoded = heads.decoded();
      final finalBreaks = prevPlace?.wordBreakTokenIndices.isNotEmpty == true
          ? prevPlace!.wordBreakTokenIndices
          : (_placeFollower
                  ?.trackTokens(activeAyahIdx: _activeIdx, tokens: decoded.tokens)
                  .wordBreakTokenIndices ??
              const <int>{});
      final formattedHeard = TajweedPhonemeFormatter.formatTokens(
        decoded.tokens,
        wordBarTokenId: _tf.model?.tokens.wordBar ?? TajweedPhonemeFormatter.wordBarId,
        wordBreakTokenIndices: finalBreaks,
      ).full;
      final heardArabic = formattedHeard.isNotEmpty ? formattedHeard : _lastHeardArabic;
      if (heardArabic.isNotEmpty) _lastHeardArabic = heardArabic;

      if (heardArabic.isEmpty && decoded.tokens.isEmpty) {
        _finishStopped(calmHint: 'لم ألتقط صوتًا — حاول مرة أخرى.');
        return;
      }

      // ---- OPTIONAL FLOW: Smooth non-blocking advance ----
      // Native session is ALREADY closed and `heads` are already in RAM, so
      // opening the next ayah's session now is 100% safe and never cancels it.
      final list = activeVerses;
      final verseIdx = _activeIdx;
      final hasNextAyah = verseIdx + 1 < list.length;
      if (keepMicHot && _flow == ReciteFlow.smooth && hasNextAyah && canJudge && !isMidAyahPhrase) {
        final queued = List<Int16List>.from(_handoffQueue);
        _handoffQueue.clear();
        _takeBuf.clear();
        final speechQueued = filterHandoffSpeechChunks(
          queued,
          speechThreshold: _audioMonitor.adaptiveOnsetThreshold,
        );
        final seeds = <Int16List>[
          if (nextCarryPcm != null && nextCarryPcm.isNotEmpty) nextCarryPcm,
          ...speechQueued,
        ];

        _isFirstAyahOfTake = false;
        _settledArabic = '';
        _tailArabic = '';
        _lastHeardArabic = '';
        _liveSettledRevealCount = 0;
        _liveCursorDisplayIdx = 0;
        _clearActiveAyahSpanProgress();
        _calmHintAr = null;
        _showMidAyahRescue = false;
        _resultsByVerse[verse.verseNumber] = AyahTakeResult(
          state: AyahState.checking,
          heardArabic: heardArabic,
          waslBoundary: wasWasl,
        );
        _activeIdx = verseIdx + 1;
        _isEvaluating = false;
        _resetStuckTimer();
        _safeNotify();

        await _openFreshPushSession(seedSamples: seeds.isEmpty ? null : seeds);

        // Pure-Dart isolates only (WAV encode + calibrated eval) — zero native session calls!
        unawaited(_settleResultInBackground(
          heads: heads,
          replayPcm: replayPcm,
          verse: verse,
          heardArabic: heardArabic,
          waslBoundary: wasWasl,
          reportSession: reportSession,
          startWordIdx: effectiveStartWordIdx,
          endWordIdx: effectiveEndWordIdx,
          trimLeadingMs: trimLeadingMs,
          decodedTokens: decoded.tokens,
        ));
        return;
      }

      // Encode own-voice WAV synchronously (< 0.5 ms; zero Isolate.run closure crashes!).
      final wavSw = Stopwatch()..start();
      Uint8List? wavBytes;
      if (replayPcm != null && replayPcm.length >= TajweedFormerService.pcmSampleRate ~/ 4) {
        final wav = encodePcm16ToWav(replayPcm);
        wavBytes = wav;
        _cacheWav(verse.verseNumber, wav);
      }
      wavSw.stop();

      // ---- DEFAULT FLOW: Pause-on-Note / mid-ayah phrase / manual / last ayah ----
      _setEvalStage(0.84, 'مراجعة دقة الآية والأوجه...');
      final evalSw = Stopwatch()..start();
      final takeResult = await _buildCalibratedResult(
        heads: heads,
        verse: verse,
        heardArabic: heardArabic,
        waslBoundary: wasWasl,
        wavBytes: wavBytes,
        startWordIdx: effectiveStartWordIdx,
        endWordIdx: effectiveEndWordIdx,
        trimLeadingMs: trimLeadingMs,
        decodedTokens: decoded.tokens,
      );
      evalSw.stop();
      totalSw.stop();
      evalVisualSw.stop();
      _setEvalStage(1.0, 'اكتمل التحقّق');
      debugPrint(
        '[TASMEE] v=${_currentSpec.surahNumber}:${verse.verseNumber} '
        'span=$effectiveStartWordIdx..${effectiveEndWordIdx ?? "end"} mid=$isMidAyahPhrase '
        'trim=${trimLeadingMs}ms ctx=${_tf.activeContext} finish=${finishSw.elapsedMilliseconds}ms '
        'wav=${wavSw.elapsedMilliseconds}ms eval=${evalSw.elapsedMilliseconds}ms '
        'total=${totalSw.elapsedMilliseconds}ms state=${takeResult.state.name} '
        'flags=${takeResult.flags.length}',
      );

      if (reportSession != null && !isMidAyahPhrase) {
        _tf.reportRecitedDeferred(
          reportSession,
          surah: _currentSpec.surahNumber,
          ayahFrom: verse.verseNumber,
          ayahTo: verse.verseNumber,
          outcome: canJudge ? _outcomeFor(takeResult) : null,
        );
      }

      if (_disposed) return;
      _isFirstAyahOfTake = false;
      _settledArabic = '';
      _tailArabic = '';
      _calmHintAr = null;

      final dispLen = displayWordsFor(verse).length;

      // Handle clean mid-ayah phrase: lock verified prefix in GREEN and stay on same ayah!
      if (isMidAyahPhrase && !takeResult.isActiveNote && effectiveEndWordIdx != null) {
        final nextPh = (effectiveEndWordIdx + 1).clamp(0, math.max(0, phTotal - 1)).toInt();
        final prefixDisp = TajweedPhonemeFormatter.mapPhoneticWordToDisplay(
              effectiveEndWordIdx,
              phTotal,
              dispLen,
            ) +
            1;
        _ayahResumePhoneticWord = nextPh;
        _passedPrefixDisplayCount = math.max(_passedPrefixDisplayCount, prefixDisp);
        _liveSettledRevealCount = _passedPrefixDisplayCount;
        _liveCursorDisplayIdx = ayahResumeDisplayWord;
        final existing = _resultsByVerse[verse.verseNumber];
        if (existing != null &&
            existing.isActiveNote &&
            existing.flags.every((f) => f.phoneticWordIndex <= effectiveEndWordIdx)) {
          _resultsByVerse.remove(verse.verseNumber);
        }
        _calmHintAr = 'أحسنت! واصل من الكلمة ${formatNum(ayahResumeDisplayWord + 1)}';
        HapticFeedback.selectionClick();
        if (keepMicHot || (_mic.isRunning && !_isUsingSampleClip)) {
          final queued = List<Int16List>.from(_handoffQueue);
          _handoffQueue.clear();
          _takeBuf.clear();
          final speechQueued = filterHandoffSpeechChunks(
            queued,
            speechThreshold: _audioMonitor.adaptiveOnsetThreshold,
          );
          _isEvaluating = false;
          _resetStuckTimer();
          await _openFreshPushSession(seedSamples: speechQueued.isEmpty ? null : speechQueued);
          _safeNotify();
        } else {
          _finishStopped();
        }
        return;
      }

      // Mistake (mid-ayah OR end-of-ayah): lock clean words BEFORE the first
      // mistake word in GREEN so learner continues directly from the mistake!
      final shouldPauseHere = _flow == ReciteFlow.pauseOnNote && takeResult.isActiveNote;
      if (shouldPauseHere) {
        final hasWholeAyah = takeResult.flags.any((f) => f.isWholeAyah);
        if (!hasWholeAyah && takeResult.flags.isNotEmpty) {
          final firstFlagPh = takeResult.flags
              .map((f) => f.phoneticWordIndex)
              .reduce(math.min);
          if (firstFlagPh > _ayahResumePhoneticWord) {
            _ayahResumePhoneticWord = firstFlagPh;
            _passedPrefixDisplayCount = TajweedPhonemeFormatter.mapPhoneticWordToDisplay(
                  firstFlagPh - 1,
                  phTotal,
                  dispLen,
                ) +
                1;
          }
        }
        _resultsByVerse[verse.verseNumber] = takeResult;
        _syncMistakeBankForResult(verse, takeResult);
        _liveSettledRevealCount = _passedPrefixDisplayCount;
        _liveCursorDisplayIdx = ayahResumeDisplayWord;
        _pausedOnNote = true;
        if (_hapticOnMistake) HapticFeedback.heavyImpact();
        _saveResumePoint();
        if (_handsFreeOnMistake && keepMicHot && _mic.isRunning && !_isUsingSampleClip) {
          _handoffQueue.clear();
          _takeBuf.clear();
          _isEvaluating = false;
          _evalProgress = 0.0;
          _evalStageLabelAr = '';
          _isListening = true;
          _calmHintAr = hasMidAyahResume
              ? 'راجع الموضع الأحمر وأكمل من الكلمة ${formatNum(ayahResumeDisplayWord + 1)} مباشرة'
              : 'راجع الموضع الأحمر وأعد الآية مباشرة — الميكروفون يستمع';
          _resetStuckTimer();
          await _openFreshPushSession(muteFor: const Duration(milliseconds: 380));
          _safeNotify();
          return;
        }
        await _mic.stop();
        _handoffQueue.clear();
        _takeBuf.clear();
        _isEvaluating = false;
        _evalProgress = 0.0;
        _evalStageLabelAr = '';
        _isListening = false;
        _isUsingSampleClip = false;
        _micLevel = 0.0;
    micLevelNotifier.value = 0.0;
        _safeNotify();
        return;
      }

      _resultsByVerse[verse.verseNumber] = takeResult;
      _syncMistakeBankForResult(verse, takeResult);
      _availableResumeVerse = null;
      _liveSettledRevealCount = 0;
      _liveCursorDisplayIdx = 0;
      _clearActiveAyahSpanProgress();

      HapticFeedback.selectionClick();
      if (hasNextAyah) {
        _activeIdx = verseIdx + 1;
        _saveResumePoint();
        unawaited(_ensureActivePlaceWindow());
        if (_showTajweedGuide) unawaited(_loadTajweedGuideForActive());
      } else {
        await _mic.stop();
        _handoffQueue.clear();
        _takeBuf.clear();
        _isEvaluating = false;
        _evalProgress = 0.0;
        _evalStageLabelAr = '';
        _isListening = false;
        _isUsingSampleClip = false;
        _micLevel = 0.0;
    micLevelNotifier.value = 0.0;
        openSummary();
        return;
      }

      if (keepMicHot || (_mic.isRunning && !_isUsingSampleClip)) {
        final queued = List<Int16List>.from(_handoffQueue);
        _handoffQueue.clear();
        _takeBuf.clear();
        final speechQueued = filterHandoffSpeechChunks(
          queued,
          speechThreshold: _audioMonitor.adaptiveOnsetThreshold,
        );
        final seeds = <Int16List>[
          if (nextCarryPcm != null && nextCarryPcm.isNotEmpty) nextCarryPcm,
          ...speechQueued,
        ];
        _isEvaluating = false;
        _evalProgress = 0.0;
        _evalStageLabelAr = '';
        _resetStuckTimer();
        await _openFreshPushSession(seedSamples: seeds.isEmpty ? null : seeds);
        _safeNotify();
      } else {
        _finishStopped();
      }
    } on TajweedError catch (e) {
      _finishStopped();
      _showNotice(_friendlyError(e));
    } catch (e) {
      _finishStopped();
      if (!isManualStop || kDebugMode) {
        _showNotice('تعذّر تحليل التلاوة: $e');
      }
    }
  }

  Future<void> _settleResultInBackground({
    required TajweedHeads heads,
    required Int16List? replayPcm,
    required CanonicalVerse verse,
    required String heardArabic,
    required bool waslBoundary,
    required TajweedSession? reportSession,
    int startWordIdx = 0,
    int? endWordIdx,
    int trimLeadingMs = 0,
    List<TajweedToken> decodedTokens = const [],
  }) async {
    Uint8List? wavBytes;
    try {
      if (replayPcm != null && replayPcm.length >= TajweedFormerService.pcmSampleRate ~/ 4) {
        final wav = encodePcm16ToWav(replayPcm);
        wavBytes = wav;
        if (!_disposed) _cacheWav(verse.verseNumber, wav);
      }

      final res = await _buildCalibratedResult(
        heads: heads,
        verse: verse,
        heardArabic: heardArabic,
        waslBoundary: waslBoundary,
        wavBytes: wavBytes,
        startWordIdx: startWordIdx,
        endWordIdx: endWordIdx,
        trimLeadingMs: trimLeadingMs,
        decodedTokens: decodedTokens,
      );
      if (reportSession != null) {
        _tf.reportRecitedDeferred(
          reportSession,
          surah: _currentSpec.surahNumber,
          ayahFrom: verse.verseNumber,
          ayahTo: verse.verseNumber,
          outcome: _outcomeFor(res),
        );
      }
      if (_disposed) return;
      if (_resultsByVerse[verse.verseNumber]?.state != AyahState.checking) return;
      _resultsByVerse[verse.verseNumber] = res;
      _syncMistakeBankForResult(verse, res);
      if (isSessionFinished) {
        unawaited(_persistCompletionIfNeeded());
      }
      _safeNotify();
    } catch (e) {
      debugPrint('Background eval failed for ${verse.verseNumber}: $e');
      if (_disposed) return;
      if (_resultsByVerse[verse.verseNumber]?.state == AyahState.checking) {
        _resultsByVerse[verse.verseNumber] = AyahTakeResult(
          state: AyahState.heardOnly,
          heardArabic: heardArabic,
          wavBytes: wavBytes,
        );
        _safeNotify();
      }
    }
  }

  Future<AyahTakeResult> _buildCalibratedResult({
    required TajweedHeads heads,
    required CanonicalVerse verse,
    required String heardArabic,
    required bool waslBoundary,
    required Uint8List? wavBytes,
    int startWordIdx = 0,
    int? endWordIdx,
    int trimLeadingMs = 0,
    List<TajweedToken> decodedTokens = const [],
  }) async {
    if (!canJudge) {
      return AyahTakeResult(
        state: AyahState.heardOnly,
        heardArabic: heardArabic,
        wavBytes: wavBytes,
      );
    }

    final preset = _tajweedPreset;
    final optIn = <String>{
      if (_mode == ReciteMode.tajweed && _optInQalqalah) 'qalqalah',
    };

    final isMemMode = _mode == ReciteMode.memorization;
    final internalPauses = detectInternalPauseWords(
      tokens: _lastTokens,
      wordBreakTokenIndices: _lastPlace?.wordBreakTokenIndices ?? const {},
      startWordIdx: startWordIdx,
      totalPhoneticWords: _placeFollower != null && _activeIdx < _placeFollower!.ayahs.length
          ? _placeFollower!.ayahs[_activeIdx].wordCount
          : 0,
    );
    final eval = await _tf.evaluateAyahTake(
      heads: heads,
      surah: _currentSpec.surahNumber,
      ayah: verse.verseNumber,
      preset: preset,
      optIn: optIn,
      // Both Memorization and Tajweed modes run ALL validated `sites` + `word`
      // readout (`strict` by default). Memorization simply skips Madd/Qalqalah.
      computeSites: true,
      computeMadd: !isMemMode,
      computeAttrs: !isMemMode && _optInQalqalah,
      computeWordReadout: true,
      startWordIdx: startWordIdx,
      endWordIdx: endWordIdx,
      internalPauseAfterWords: internalPauses,
      trimLeadingMs: trimLeadingMs,
    );
    if (eval == null) {
      return AyahTakeResult(
        state: AyahState.heardOnly,
        heardArabic: heardArabic,
        wavBytes: wavBytes,
      );
    }
    _audioMonitor.evaluateTakeConfidence(eval.multiHeadAudit?.meanConf);

    final fullRefWords = await _tf.referenceWords(_currentSpec.surahNumber, verse.verseNumber);
    final wordIds = eval.pathWord.toSet();
    final spanCount = wordIds.isEmpty ? 0 : (wordIds.reduce((a, b) => a > b ? a : b) + 1);
    final phoneticCount =
        fullRefWords != null && fullRefWords.isNotEmpty ? fullRefWords.length : spanCount;
    final dispCount = displayWordsFor(verse).length;
    final alignMap = _wordAlignCache[verse.verseNumber] ??
        (fullRefWords != null && fullRefWords.isNotEmpty
            ? (_wordAlignCache[verse.verseNumber] = QuranWordAligner.align(
                displayWords: displayWordsFor(verse),
                phoneticWords: [for (final w in fullRefWords) w.units],
              ))
            : null);

    final rawFlags = buildCalibratedAyahFlags(
      eval: eval,
      mode: _mode,
      preset: preset,
      optInQalqalah: _optInQalqalah,
      waslBoundary: waslBoundary,
      phoneticCount: phoneticCount,
      displayWordCount: dispCount,
      phoneticToDisplayMap: alignMap,
    );

    // Enrich `wrong_ayah` display message ONLY (never changes calibrated judgement!)
    // so the learner immediately understands WHY the mic stopped them.
    final flags = [
      for (final f in rawFlags)
        f.siteClass == 'wrong_ayah'
            ? _enrichWrongAyahDisplay(
                flag: f,
                verse: verse,
                decodedTokens: decodedTokens,
                meanConf: eval.multiHeadAudit?.meanConf,
              )
            : f,
    ];

    return AyahTakeResult(
      state: flags.isEmpty ? AyahState.passed : AyahState.noted,
      heardArabic: heardArabic,
      flags: flags,
      checkedSites: eval.sites.isNotEmpty ? eval.sites.length : eval.words.length,
      wordCount: phoneticCount,
      waslBoundary: waslBoundary,
      wavBytes: wavBytes,
    );
  }

  AyahFlagInfo _enrichWrongAyahDisplay({
    required AyahFlagInfo flag,
    required CanonicalVerse verse,
    required List<TajweedToken> decodedTokens,
    double? meanConf,
  }) {
    // Loud/clipped mic audio (strong voice too close to phone).
    if (_audioMonitor.status == AudioHealthStatus.clipping) {
      return flag.copyWithExplanation(
        labelAr: 'الصوت مرتفع جدًا عند الميكروفون',
        explanationAr:
            'أبعد الهاتف قليلًا عن فمك وأعد الآية ${formatNum(verse.verseNumber)} بصوت متوسّط.',
        expectedCueAr: 'الآية ${formatNum(verse.verseNumber)} بصوت واضح',
        heardCueAr: 'تشوّه الصوت بسبب قرب الميكروفون',
      );
    }

    // Case A: noisy or weak microphone audio.
    if (_audioMonitor.status == AudioHealthStatus.noisy ||
        _audioMonitor.status == AudioHealthStatus.tooFar ||
        (meanConf ?? 1.0) < 0.65) {
      return flag.copyWithExplanation(
        labelAr: 'لم يتضح صوت التلاوة',
        explanationAr:
            'يوجد ضجيج أو ضعف في الصوت حول الميكروفون — اقترب قليلًا وأعد الآية ${formatNum(verse.verseNumber)} بوضوح.',
        expectedCueAr: 'الآية ${formatNum(verse.verseNumber)} بصوت هادئ وواضح',
        heardCueAr: _audioMonitor.status == AudioHealthStatus.tooFar
            ? 'صوت بعيد أو خافت'
            : 'ضجيج أو صوت غير واضح',
      );
    }

    // Case B: offline locator recognized another real Quranic ayah in the take.
    if (_sharedLocator != null && decodedTokens.isNotEmpty) {
      final loc = _sharedLocator!.locate(
        decodedTokens,
        preferredSurah: _currentSpec.surahNumber,
        isPausedOrFinal: true,
      );
      if (loc.candidates.isNotEmpty && loc.confidence >= 0.74 && loc.spokenLength >= 5) {
        final top = loc.candidates.first;
        if (top.surah == _currentSpec.surahNumber && top.ayah != verse.verseNumber) {
          String? snippet;
          final matched = _allVerses.where((v) => v.verseNumber == top.ayah);
          if (matched.isNotEmpty) {
            final jWords = displayWordsFor(matched.first);
            if (jWords.isNotEmpty) {
              final head = jWords.length > 5 ? jWords.sublist(0, 5) : jWords;
              snippet = jWords.length > 5 ? '${head.join(' ')}...' : head.join(' ');
            }
          }
          return flag.copyWithExplanation(
            labelAr:
                'قرأت الآية ${formatNum(top.ayah)} بدلًا من الآية ${formatNum(verse.verseNumber)}',
            detailArabic: snippet,
            explanationAr: snippet != null
                ? 'التقط الميكروفون منك: «$snippet» — أعد الآية ${formatNum(verse.verseNumber)}.'
                : 'التقط الميكروفون الآية ${formatNum(top.ayah)} — أعد الآية ${formatNum(verse.verseNumber)}.',
            expectedCueAr: 'الآية ${formatNum(verse.verseNumber)}',
            heardCueAr: snippet != null
                ? '«$snippet» (آية ${formatNum(top.ayah)})'
                : 'الآية ${formatNum(top.ayah)}',
          );
        } else if (top.surah != _currentSpec.surahNumber) {
          String surahName = 'سورة ${formatNum(top.surah)}';
          for (final e in vm.surahCatalog) {
            if (e.surahNumber == top.surah) {
              surahName = e.nameAr;
              break;
            }
          }
          return flag.copyWithExplanation(
            labelAr: 'يبدو أنك قرأت من $surahName (آية ${formatNum(top.ayah)})',
            explanationAr:
                'أنت الآن في ${_currentSpec.nameAr} • الآية ${formatNum(verse.verseNumber)} — اضغط «اكشف الآية» للمراجعة أو أعد التلاوة.',
            expectedCueAr: '${_currentSpec.nameAr} • آية ${formatNum(verse.verseNumber)}',
            heardCueAr: '$surahName • آية ${formatNum(top.ayah)}',
          );
        }
      }
    }

    // Case C: other unmatched speech.
    return flag.copyWithExplanation(
      labelAr: 'التلاوة لم تطابق الآية ${formatNum(verse.verseNumber)}',
      explanationAr:
          'استمع لتسجيلك لمعرفة ما التقطه الميكروفون، أو اضغط «اكشف الآية» لمراجعة نصّها.',
      expectedCueAr: 'الآية ${formatNum(verse.verseNumber)}',
      heardCueAr: 'تلاوة لم تطابق نصّ الآية',
    );
  }

  TajweedRecitedOutcome? _outcomeFor(AyahTakeResult res) {
    if (res.state == AyahState.heardOnly || res.state == AyahState.incomplete) return null;
    if (res.state == AyahState.passed || res.dismissed) {
      return const TajweedRecitedOutcome.correct();
    }
    if (res.flags.isEmpty) return null;
    final okId = RegExp(r'^[a-z][a-z0-9_]{0,23}$');
    final rules = <String>{
      for (final f in res.flags)
        if (okId.hasMatch(f.siteClass)) f.siteClass else 'other',
    }.take(TajweedRecitedOutcome.maxRules).toList();
    return TajweedRecitedOutcome.incorrect(
      mistakes: res.flags.length.clamp(1, TajweedRecitedOutcome.maxMistakes),
      rules: rules,
    );
  }

  void _cacheWav(int verseNumber, Uint8List wav) {
    _wavCache.remove(verseNumber);
    _wavCache[verseNumber] = wav;
    _wavPathByVerse.remove(verseNumber);
    final pcmBytes = wav.length > 44 ? wav.length - 44 : 0;
    final durSec = (pcmBytes / (TajweedFormerService.pcmSampleRate * 2)).round().clamp(1, 120);
    _wavDurationSecByVerse[verseNumber] = durSec;
    while (_wavCache.length > _maxCachedWavs) {
      final oldest = _wavCache.keys.first;
      _wavCache.remove(oldest);
      _wavPathByVerse.remove(oldest);
      _wavDurationSecByVerse.remove(oldest);
    }
  }

  void _resetStuckTimer() {
    _cancelStuckTimer();
    if (!_isListening) return;
    // Tier 1 (7s silence): glow the Hint button gently.
    _stuckHintTimer = Timer(const Duration(seconds: 7), () {
      if (_isListening && !_isSpeaking) {
        _suggestHintGlow = true;
        _calmHintAr ??= 'خذ وقتك — يمكنك الضغط على «تلميح» لكشف الكلمة التالية.';
        _safeNotify();
      }
    });
    // Tier 2 (14s silence): show mid-ayah rescue chip (Hint / Qari) patiently.
    _midAyahHelpTimer = Timer(const Duration(seconds: 14), () {
      if (_isListening && !_isSpeaking) {
        _showMidAyahRescue = true;
        _calmHintAr = 'هل توقّفت عند كلمة؟ اضغط «تلميح» أو استمع للقارئ.';
        _safeNotify();
      }
    });
    // Tier 3 (120s silence): patient auto-pause while PreRollSpeechGate keeps engine idle.
    _autoPauseTimer = Timer(const Duration(seconds: 120), () {
      if (_isListening && !_isSpeaking && !_isEvaluating) {
        _isPaused = true;
        unawaited(stopAllListening(keepPausedBanner: true));
        _calmHintAr = 'تم الإيقاف المؤقت لهدوء الميكروفون — اضغط «متابعة التسميع» عندما تكون جاهزًا.';
        _safeNotify();
      }
    });
  }

  void _cancelStuckTimer() {
    _stuckHintTimer?.cancel();
    _stuckHintTimer = null;
    _midAyahHelpTimer?.cancel();
    _midAyahHelpTimer = null;
    _autoPauseTimer?.cancel();
    _autoPauseTimer = null;
  }

  void _cancelTimers() {
    _pauseElapsedTimer();
    _cancelStuckTimer();
    _endpointTimer?.cancel();
    _endpointTimer = null;
    _autoRetryTimer?.cancel();
    _autoRetryTimer = null;
    _autoRetryActive = false;
  }

  void _finishStopped({String? calmHint}) {
    unawaited(_mic.stop());
    _handoffQueue.clear();
    _takeBuf.clear();
    _cancelTimers();
    _isEvaluating = false;
    _evalProgress = 0.0;
    _evalStageLabelAr = '';
    _isListening = false;
    _isUsingSampleClip = false;
    _isSpeaking = false;
    _micLevel = 0.0;
    micLevelNotifier.value = 0.0;
    _settledArabic = '';
    _tailArabic = '';
    _liveSettledRevealCount = 0;
    _liveCursorDisplayIdx = 0;
    if (calmHint != null) _calmHintAr = calmHint;
    _safeNotify();
  }

  Future<void> stopAllListening({bool keepPausedBanner = false}) async {
    _takeEpoch++;
    _cancelTimers();
    await _chunkSub?.cancel();
    await _eventSub?.cancel();
    _chunkSub = null;
    _eventSub = null;
    final s = _currentSession;
    _currentSession = null;
    await _mic.stop();
    await s?.cancel().catchError((Object _) {});
    await _tf.cancelActiveSession();
    _handoffQueue.clear();
    _takeBuf.clear();
    _hpFilter.reset();
    _pushBatcher.reset();
    _isListening = false;
    _isUsingSampleClip = false;
    _isSpeaking = false;
    _isEvaluating = false;
    _micLevel = 0.0;
    micLevelNotifier.value = 0.0;
    _settledArabic = '';
    _tailArabic = '';
    _liveSettledRevealCount = _passedPrefixDisplayCount;
    _liveCursorDisplayIdx = ayahResumeDisplayWord;
    _pausedOnNote = _resultsByVerse[activeVerse?.verseNumber]?.isActiveNote == true;
    if (!keepPausedBanner) {
      _isPaused = false;
    } else if (_activeIdx >= 0 && activeVerse != null) {
      _isPaused = true;
    }
    _saveResumePoint();
    _safeNotify();
  }

  Future<void> _persistCompletionIfNeeded() async {
    if (_sessionSaved) return;
    if (!_selfReciteMode && !canJudge) return;
    _sessionSaved = true;
    final brIdx = _scopeKind == ReciteScopeKind.branch ? _selectedBranchIdx : null;
    final brId = (brIdx != null && brIdx >= 0 && brIdx < _currentSpec.branches.length)
        ? _currentSpec.branches[brIdx].branchId
        : null;
    final scores = <int, ({int correct, int total})>{};
    for (final v in activeVerses) {
      final res = _resultsByVerse[v.verseNumber];
      if (res == null || res.checkedSites == 0) continue;
      final effectiveFlags = res.dismissed ? 0 : res.flags.length;
      final ok = (res.checkedSites - effectiveFlags).clamp(0, res.checkedSites);
      scores[v.verseNumber] = (correct: ok, total: res.checkedSites);
    }
    if (scores.isEmpty) return;
    final days = await vm.recordReciteSession(
      spec: _currentSpec,
      branchId: brId,
      verseScores: scores,
      hintCount: _hintWordCountByVerse.values.fold<int>(0, (a, b) => a + b) +
          _peekedFlagWordsByVerse.length,
    );
    _savedNextReviewDays = days;
    _safeNotify();
  }

  String _friendlyError(TajweedError e) => switch (e.code) {
        TajweedErrorCode.needsConnection => e.cause?.needs == TajweedErrorCause.needsModel
            ? 'يحتاج التحميل الأول للنموذج الصوتي إلى الاتصال بالإنترنت. اتصل ثم أعد المحاولة.'
            : 'يحتاج المحرّك إلى الاتصال بالإنترنت للتحقّق ثم يعود للعمل بدون إنترنت.',
        TajweedErrorCode.downloadFailed => 'تعذّر تحميل النموذج الآن. أعد المحاولة لاحقًا.',
        TajweedErrorCode.microphoneDenied =>
          'يرجى السماح بصلاحية الميكروفون من إعدادات الهاتف لاستخدام التسميع.',
        TajweedErrorCode.microphoneUnavailable => 'الميكروفون غير متاح حاليًا على هذا الجهاز.',
        TajweedErrorCode.storageFull => 'المساحة غير كافية على الجهاز لتحميل النموذج الصوتي.',
        TajweedErrorCode.invalidKey || TajweedErrorCode.serverRejected =>
          'مفتاح التسميع مرفوض حاليًا (${e.code}). تحقّق من إعدادات التطبيق.',
        _ => e.message,
      };

  @override
  void dispose() {
    _saveResumePoint();
    _disposed = true;
    _takeEpoch++;
    _cancelTimers();
    unawaited(_chunkSub?.cancel());
    unawaited(_eventSub?.cancel());
    unawaited(_replayCompleteSub?.cancel());
    unawaited(_replayPlayer.dispose());
    unawaited(_mic.dispose());
    unawaited(_tf.cancelActiveSession());
    micLevelNotifier.dispose();
    waveformNotifier.dispose();
    sessionElapsedNotifier.dispose();
    _wavCache.clear();
    _cleanupTempWavFiles();
    super.dispose();
  }
}

/// Pure endpoint decision returned by [resolveEndpointDecision].
///
/// Supports fine-grained word/phrase checkpoints (`phCount >= 3`) so learners
/// never have to repeat 10–11 words on a hesitation or mid-ayah mistake, while
/// keeping short sub-spans free of premature trailing `word_del` flags.
({String? action, int targetSilenceMs, bool useMidEnd, int midEndOffset})
    resolveEndpointDecision({
  required int pauseTargetMs,
  required int phCount,
  required int startPh,
  required int followedWordCount,
  required bool reachedEnd,
  required bool isUnmatchedSpeech,
  required bool isNoise,
  required bool isEarlierAyah,
  required bool isUnmatched,
  required bool isStrayGarbage,
  required int trailingUnmatchedTokens,
  required bool lastMatchedStoppable,
  required bool isClauseOrWaqf,
  required bool longAyahCheckpoints,
}) {
  final wordsCoveredInTake = followedWordCount - startPh;
  final remainingWords = phCount - startPh;

  if (isEarlierAyah) {
    return (action: 'flush_rabt', targetSilenceMs: 1100, useMidEnd: false, midEndOffset: 0);
  }
  if (reachedEnd) {
    return (action: 'full', targetSilenceMs: pauseTargetMs, useMidEnd: false, midEndOffset: 0);
  }

  if (!isUnmatchedSpeech && phCount >= 3 && !reachedEnd) {
    // 1. Fast mid-ayah mistake / hesitation stop: evaluate right through the
    //    diverging word, lock all clean preceding words in green, and resume at it.
    if (wordsCoveredInTake >= 1 && trailingUnmatchedTokens >= 3) {
      if (followedWordCount >= phCount - 1) {
        return (action: 'full', targetSilenceMs: 780, useMidEnd: false, midEndOffset: 0);
      }
      return (action: 'mid', targetSilenceMs: 780, useMidEnd: true, midEndOffset: 1);
    }

    // 2. Short ayah where the learner likely spoke a mispronounced final word
    //    (trailing unmatched tokens present): run full-ayah evaluation.
    if (phCount <= 5 &&
        remainingWords > 0 &&
        wordsCoveredInTake >= remainingWords - 1 &&
        wordsCoveredInTake >= 1 &&
        trailingUnmatchedTokens >= 1) {
      return (
        action: 'full',
        targetSilenceMs: math.max(900, pauseTargetMs),
        useMidEnd: false,
        midEndOffset: 0,
      );
    }

    // 3. Fine-grained word / short-phrase checkpoints when enabled.
    if (longAyahCheckpoints) {
      if (wordsCoveredInTake >= 1 && isClauseOrWaqf) {
        return (
          action: 'mid',
          targetSilenceMs: math.max(780, pauseTargetMs),
          useMidEnd: true,
          midEndOffset: 0,
        );
      }
      if (wordsCoveredInTake >= 2 && lastMatchedStoppable) {
        return (
          action: 'mid',
          targetSilenceMs: math.max(760, pauseTargetMs + 180),
          useMidEnd: true,
          midEndOffset: 0,
        );
      }
      if (wordsCoveredInTake == 1 && lastMatchedStoppable && remainingWords >= 2) {
        return (
          action: 'mid',
          targetSilenceMs: math.max(950, pauseTargetMs + 350),
          useMidEnd: true,
          midEndOffset: 0,
        );
      }
    } else if (phCount >= 6 && wordsCoveredInTake >= 3 && lastMatchedStoppable) {
      return (
        action: 'mid',
        targetSilenceMs: isClauseOrWaqf ? 850 : 1100,
        useMidEnd: true,
        midEndOffset: 0,
      );
    }
  }

  if (isNoise) {
    return (action: 'flush_noise', targetSilenceMs: 1100, useMidEnd: false, midEndOffset: 0);
  }
  if (isUnmatched) {
    return (action: 'full', targetSilenceMs: 1400, useMidEnd: false, midEndOffset: 0);
  }
  if (isStrayGarbage) {
    return (action: 'flush_noise', targetSilenceMs: 2200, useMidEnd: false, midEndOffset: 0);
  }
  return (action: null, targetSilenceMs: pauseTargetMs, useMidEnd: false, midEndOffset: 0);
}

/// Filters PCM chunks queued during evaluation so pure-silence gaps keep
/// [PreRollSpeechGate] closed instead of bypassing it on Ayah 2+ and after
/// mid-ayah checkpoints. When speech starts during evaluation, preserves up to
/// [preRollMs] of preceding context chunks before the first speech chunk.
List<Int16List> filterHandoffSpeechChunks(
  List<Int16List> queued, {
  required double speechThreshold,
  int preRollMs = 560,
  int sampleRate = TajweedFormerService.pcmSampleRate,
}) {
  if (queued.isEmpty) return const [];
  int? firstSpeechIdx;
  for (var i = 0; i < queued.length; i++) {
    final chunk = queued[i];
    if (chunk.isEmpty) continue;
    if (ContinuousPcmMic.computeNormalizedLevel(chunk) >= speechThreshold) {
      firstSpeechIdx = i;
      break;
    }
  }
  if (firstSpeechIdx == null) return const [];
  final maxPreRollSamples = (preRollMs * sampleRate) ~/ 1000;
  var accSamples = 0;
  var startIdx = firstSpeechIdx;
  for (var i = firstSpeechIdx - 1; i >= 0; i--) {
    final len = queued[i].length;
    if (accSamples + len > maxPreRollSamples) break;
    accSamples += len;
    startIdx = i;
  }
  return queued.sublist(startIdx);
}

/// Identifies 0-based global phonetic word indices where an internal breath
/// pause (`>= minGapMs`) occurred between adjacent tokens inside a take so the
/// Legal-Wajh pass prioritizes `waqf` before the pause and `ibtida` after it.
Set<int> detectInternalPauseWords({
  required List<TajweedToken> tokens,
  required Set<int> wordBreakTokenIndices,
  required int startWordIdx,
  required int totalPhoneticWords,
  int minGapMs = 260,
}) {
  if (tokens.length < 2 || wordBreakTokenIndices.isEmpty || totalPhoneticWords <= 1) {
    return const {};
  }
  final pauses = <int>{};
  final sortedBreaks = wordBreakTokenIndices.toList()..sort();
  var currentWord = startWordIdx;
  for (final brIdx in sortedBreaks) {
    if (brIdx <= 0 || brIdx >= tokens.length) continue;
    final gapMs = tokens[brIdx].firstMs - tokens[brIdx - 1].lastMs;
    if (gapMs >= minGapMs && currentWord >= 0 && currentWord < totalPhoneticWords - 1) {
      pauses.add(currentWord);
    }
    currentWord++;
  }
  return pauses;
}
