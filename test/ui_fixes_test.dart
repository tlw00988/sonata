import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:sonata/l10n/app_localizations.dart';
import 'package:sonata/player/player.dart';
import 'package:sonata/widgets/fused_control_dock.dart';
import 'package:sonata/widgets/lyrics_view.dart';

void main() {
  group('parseSyncedLyricsLines', () {
    test('preserves exact timestamps without artificial offset', () {
      final lines = parseSyncedLyricsLines(
        '[ti:Test Song]\n'
        '[ar:Test Artist]\n'
        '[00:10.50]First line\n'
        '[01:02.125]Second line\n',
      );

      expect(lines, hasLength(2));
      expect(lines[0].text, 'First line');
      expect(lines[0].timeMs, 10500);
      expect(lines[0].isSynced, isTrue);
      expect(lines[1].text, 'Second line');
      expect(lines[1].timeMs, 62125);
    });

    test('expands multi-timestamp lines and sorts chronologically', () {
      final lines = parseSyncedLyricsLines(
        '[00:10.00][01:20.00]Chorus\n'
        '[00:30.00]Verse\n',
      );

      expect(lines, hasLength(3));
      expect(lines[0].timeMs, 10000);
      expect(lines[0].text, 'Chorus');
      expect(lines[1].timeMs, 30000);
      expect(lines[1].text, 'Verse');
      expect(lines[2].timeMs, 80000);
      expect(lines[2].text, 'Chorus');
    });

    test('pairs same-timestamp bilingual lines into text and translation', () {
      final lines = parseSyncedLyricsLines(
        '[00:12.00]Hello world\n'
        '[00:12.00]你好世界\n'
        '[00:20.00]Next line\n',
      );

      expect(lines, hasLength(2));
      expect(lines[0].text, 'Hello world');
      expect(lines[0].translation, '你好世界');
      expect(lines[1].text, 'Next line');
      expect(lines[1].translation, isNull);
    });

    test('keeps plain unsynced lyrics in order with timeMs = -1', () {
      final lines = parseSyncedLyricsLines('Line A\n\nLine B\nLine C');

      expect(lines, hasLength(3));
      expect(lines.map((l) => l.text).toList(), ['Line A', 'Line B', 'Line C']);
      expect(lines.every((l) => !l.isSynced && l.timeMs == -1), isTrue);
    });
  });

  group('CenteredSyncedLyrics', () {
    const bilingualLrc = '[00:05.00]Original lyric\n[00:05.00]中文翻译\n';

    testWidgets('toggles bilingual translation visibility', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            backgroundColor: Colors.black,
            body: CenteredSyncedLyrics(
              lyrics: bilingualLrc,
              currentPosition: Duration(seconds: 6),
              themeColor: Colors.amber,
              showTranslations: true,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Original lyric'), findsOneWidget);
      expect(find.text('中文翻译'), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            backgroundColor: Colors.black,
            body: CenteredSyncedLyrics(
              lyrics: bilingualLrc,
              currentPosition: Duration(seconds: 6),
              themeColor: Colors.amber,
              showTranslations: false,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Original lyric'), findsOneWidget);
      expect(find.text('中文翻译'), findsNothing);
    });

    testWidgets('tapping a synced lyric line calls onSeek with line time', (
      tester,
    ) async {
      Duration? soughtTo;
      const lrc = '[00:05.00]First line\n[00:12.50]Second line\n';

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            backgroundColor: Colors.black,
            body: CenteredSyncedLyrics(
              lyrics: lrc,
              currentPosition: const Duration(seconds: 6),
              themeColor: Colors.amber,
              onSeek: (pos) => soughtTo = pos,
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Second line'));
      await tester.pump();

      expect(soughtTo, const Duration(milliseconds: 12500));
    });
  });

  group('FusedControlDock gestures', () {
    testWidgets('tapping control buttons does not trigger onSeek', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(800, 720);
      tester.view.devicePixelRatio = 1.0;

      var playTaps = 0;
      var nextTaps = 0;
      var queueTaps = 0;
      double? lastSeek;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                FusedControlDock(
                  playerState: PlayerState()
                    ..setPosition(const Duration(seconds: 30))
                    ..setDuration(const Duration(seconds: 180)),
                  onPlayPause: () => playTaps++,
                  onPrevious: () {},
                  onNext: () => nextTaps++,
                  onVolumeChanged: (_) {},
                  onSeek: (d) => lastSeek = d,
                  onFavoriteToggle: () {},
                  onPlaylistToggle: () => queueTaps++,
                  onToggleTranslations: () {},
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.tap(find.byIcon(Icons.skip_next_rounded));
      await tester.tap(find.byIcon(Icons.queue_music_rounded));
      await tester.pump();

      expect(playTaps, 1);
      expect(nextTaps, 1);
      expect(queueTaps, 1);
      expect(lastSeek, isNull);

      // Tapping the dock bar background (away from center controls) seeks.
      final dockRect = tester.getRect(find.byType(FusedControlDock));
      await tester.tapAt(Offset(dockRect.left + 100, dockRect.top + 32));
      await tester.pump();

      expect(lastSeek, isNotNull);
      expect(lastSeek, inInclusiveRange(0.05, 0.25));
    });
  });
}
