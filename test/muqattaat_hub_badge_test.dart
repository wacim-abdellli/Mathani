import 'package:ayah_atlas/domain/models/quran_models.dart';
import 'package:ayah_atlas/ui/core/theme.dart';
import 'package:ayah_atlas/ui/core/widgets/muqattaat_hub_badge.dart';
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
}
