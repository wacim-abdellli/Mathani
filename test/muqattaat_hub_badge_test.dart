import 'package:ayah_atlas/data/services/word_timing_service.dart';
import 'package:ayah_atlas/domain/models/quran_models.dart';
import 'package:ayah_atlas/ui/core/theme.dart';
import 'package:ayah_atlas/ui/core/widgets/muqattaat_hub_badge.dart';
import 'package:ayah_atlas/ui/core/widgets/word_sync_text.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('MuqattaatHubBadge plays audio on tap, opens tafsir on long-press/rosette/pill, and handles hover & playing state', (tester) async {
    var playCount = 0;
    var inspectCount = 0;

    final verseMap = {
      1: const CanonicalVerse(
        verseUid: 'hafs:2:1',
        editionId: 'kfgqpc_hafs',
        surahNumber: 2,
        verseNumber: 1,
        textUthmani: 'الٓمٓ\u00A0١',
        searchNormalized: 'الم',
        sha256VerseHash: 'test',
      ),
    };

    Widget buildBadge({bool isPlaying = false, bool isDark = false}) {
      final p = isDark ? AtlasPalette.dark : AtlasPalette.light;
      return MaterialApp(
        home: Scaffold(
          body: Center(
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: MuqattaatHubBadge(
                surahNumber: 2,
                verseMap: verseMap,
                fontFamily: 'KFGQPCHafs',
                palette: p,
                isWarsh: false,
                isPlaying: isPlaying,
                onTap: () => playCount++,
                onInspect: () => inspectCount++,
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildBadge());

    expect(find.text('الٓمٓ'), findsOneWidget);
    expect(find.text('الحروف المقطّعة'), findsOneWidget);
    expect(find.text('استمع'), findsOneWidget);
    expect(find.text('تفسير'), findsOneWidget);

    // Hover over cartouche triggers clean visual hover state with no errors.
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.text('الٓمٓ')));
    await tester.pumpAndSettle();

    // Tap main cartouche -> plays audio (matching all other ayahs).
    await tester.tap(find.text('الٓمٓ'));
    await tester.pumpAndSettle();
    expect(playCount, 1);
    expect(inspectCount, 0);

    // Long-press main cartouche -> opens Tafsir.
    await tester.longPress(find.text('الٓمٓ'));
    await tester.pumpAndSettle();
    expect(inspectCount, 1);

    // Tap «تفسير» micro-pill -> opens Tafsir.
    await tester.tap(find.text('تفسير'));
    await tester.pumpAndSettle();
    expect(inspectCount, 2);

    // Tap octagonal rosette «1» -> opens Tafsir.
    await tester.tap(find.text('1'));
    await tester.pumpAndSettle();
    expect(inspectCount, 3);

    // Playing state in dark mode shows live «يتلو» pill with zero overflow.
    await tester.pumpWidget(buildBadge(isPlaying: true, isDark: true));
    await tester.pumpAndSettle();
    expect(find.text('يتلو'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MuqattaatHubBadge renders full-width opening card for multi-word Qalun/Warsh Ayah 1', (tester) async {
    var playCount = 0;
    var inspectCount = 0;
    final verseMap = {
      1: const CanonicalVerse(
        verseUid: 'qalun:2:1',
        editionId: 'kfgqpc-qalun-madani2-v1',
        surahNumber: 2,
        verseNumber: 1,
        textUthmani: 'أَلَٓمّٓ ذَٰلِكَ الْكِتَٰبُ لَا رَيْبَۛ فِيهِۛ هُدًى لِّلْمُتَّقِينَ\u00A0١',
        searchNormalized: 'الم ذلك الكتاب لا ريب فيه هدى للمتقين',
        sha256VerseHash: 'test',
      ),
    };

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 390,
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: MuqattaatHubBadge(
                surahNumber: 2,
                verseMap: verseMap,
                fontFamily: 'KFGQPCQaloon',
                palette: AtlasPalette.light,
                isWarsh: true,
                onTap: () => playCount++,
                onInspect: () => inspectCount++,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('الحروف المقطّعة'), findsOneWidget);
    expect(find.text('استمع'), findsOneWidget);
    expect(find.text('تفسير'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('استمع'));
    await tester.pumpAndSettle();
    expect(playCount, 1);
    await tester.tap(find.text('تفسير'));
    await tester.pumpAndSettle();
    expect(inspectCount, 1);
  });

  testWidgets('MuqattaatHubBadge renders live WordSyncText highlight for single-word, multi-word, and Surah 42', (tester) async {
    // 1. Single-word Hafs (2:1 الم)
    final syncSingle = ValueNotifier<WordSyncState?>(
      const WordSyncState(wordNumber: 1, progress: 0.5, durationMs: 2400),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: MuqattaatHubBadge(
                surahNumber: 2,
                verseMap: const {
                  1: CanonicalVerse(
                    verseUid: 'hafs:2:1',
                    editionId: 'kfgqpc_hafs',
                    surahNumber: 2,
                    verseNumber: 1,
                    textUthmani: 'الٓمٓ\u00A0١',
                    searchNormalized: 'الم',
                    sha256VerseHash: 'test',
                  ),
                },
                fontFamily: 'KFGQPCHafs',
                palette: AtlasPalette.light,
                isWarsh: false,
                isPlaying: true,
                playingVerse: 1,
                activeWordSyncListenable: syncSingle,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(WordSyncText), findsOneWidget);
    expect(tester.takeException(), isNull);
    syncSingle.dispose();

    // 2. Multi-word Qalun/Warsh (2:1) advances from word 1 to word 2
    final syncMulti = ValueNotifier<WordSyncState?>(
      const WordSyncState(wordNumber: 1, progress: 0.4, durationMs: 2400),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 390,
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: MuqattaatHubBadge(
                surahNumber: 2,
                verseMap: const {
                  1: CanonicalVerse(
                    verseUid: 'qalun:2:1',
                    editionId: 'kfgqpc-qalun-madani2-v1',
                    surahNumber: 2,
                    verseNumber: 1,
                    textUthmani: 'أَلَٓمّٓ ذَٰلِكَ الْكِتَٰبُ لَا رَيْبَ\u00A0١',
                    searchNormalized: 'الم ذلك الكتاب لا ريب',
                    sha256VerseHash: 'test',
                  ),
                },
                fontFamily: 'KFGQPCQaloon',
                palette: AtlasPalette.light,
                isWarsh: true,
                isPlaying: true,
                playingVerse: 1,
                activeWordSyncListenable: syncMulti,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    var ws = tester.widget<WordSyncText>(find.byType(WordSyncText));
    expect(ws.sync.wordNumber, 1);

    syncMulti.value = const WordSyncState(wordNumber: 2, progress: 0.7, durationMs: 500);
    await tester.pump();
    ws = tester.widget<WordSyncText>(find.byType(WordSyncText));
    expect(ws.sync.wordNumber, 2);
    expect(tester.takeException(), isNull);
    syncMulti.dispose();

    // 3. Surah 42 split Hafs (42:1 حم, 42:2 عسق)
    final syncShura = ValueNotifier<WordSyncState?>(
      const WordSyncState(wordNumber: 1, progress: 0.6, durationMs: 2200),
    );
    const shuraMap = {
      1: CanonicalVerse(
        verseUid: 'hafs:42:1',
        editionId: 'kfgqpc_hafs',
        surahNumber: 42,
        verseNumber: 1,
        textUthmani: 'حمٓ\u00A0١',
        searchNormalized: 'حم',
        sha256VerseHash: 's42v1',
      ),
      2: CanonicalVerse(
        verseUid: 'hafs:42:2',
        editionId: 'kfgqpc_hafs',
        surahNumber: 42,
        verseNumber: 2,
        textUthmani: 'عٓسٓقٓ\u00A0٢',
        searchNormalized: 'عسق',
        sha256VerseHash: 's42v2',
      ),
    };
    Widget buildShura(int vNum) => MaterialApp(
          home: Scaffold(
            body: Center(
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: MuqattaatHubBadge(
                  surahNumber: 42,
                  verseMap: shuraMap,
                  fontFamily: 'KFGQPCHafs',
                  palette: AtlasPalette.light,
                  isWarsh: false,
                  isPlaying: true,
                  playingVerse: vNum,
                  activeWordSyncListenable: syncShura,
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(buildShura(1));
    await tester.pump();
    var shuraWs = tester.widget<WordSyncText>(find.byType(WordSyncText));
    expect(shuraWs.text, 'حمٓ');

    syncShura.value = const WordSyncState(wordNumber: 1, progress: 0.8, durationMs: 3200);
    await tester.pumpWidget(buildShura(2));
    await tester.pump();
    shuraWs = tester.widget<WordSyncText>(find.byType(WordSyncText));
    expect(shuraWs.text, 'عٓسٓقٓ');
    expect(tester.takeException(), isNull);
    syncShura.dispose();
  });
}
