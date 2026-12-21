import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonata/api/api.dart';
import 'package:sonata/models/models.dart';
import 'package:sonata/player/player.dart';
import 'package:sonata/screens/library_screen.dart';

Track _track(
  String id, {
  int duration = 180,
  bool starred = false,
  bool isLocal = false,
}) {
  return Track(
    id: id,
    title: 'Title $id',
    artist: 'Artist $id',
    artistId: 'artist-$id',
    album: 'Album $id',
    albumId: 'album-$id',
    duration: duration,
    coverArt: '',
    path: '/tmp/$id.mp3',
    starred: starred,
    isLocal: isLocal,
  );
}

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return handler(options);
  }
}

void main() {
  group('PlayerState.removeFromQueue', () {
    test(
      'removing the current track advances currentTrack and resets time',
      () {
        final state = PlayerState();
        state.setQueue([
          _track('1', duration: 120, starred: true),
          _track('2', duration: 240, starred: false),
        ], startIndex: 0);
        state.setPosition(const Duration(seconds: 45));

        state.removeFromQueue(0);

        expect(state.currentIndex, 0);
        expect(state.currentTrack?.id, '2');
        expect(state.isFavorite, isFalse);
        expect(state.position, Duration.zero);
        expect(state.duration, const Duration(seconds: 240));
      },
    );

    test('removing the last track clears currentTrack and timing', () {
      final state = PlayerState();
      state.setQueue([_track('1', starred: true)], startIndex: 0);
      state.setPosition(const Duration(seconds: 15));

      state.removeFromQueue(0);

      expect(state.hasQueue, isFalse);
      expect(state.currentIndex, -1);
      expect(state.currentTrack, isNull);
      expect(state.isFavorite, isFalse);
      expect(state.position, Duration.zero);
      expect(state.duration, Duration.zero);
    });
  });

  group('LocalFileRepository.scanDirectory', () {
    test('ignores extensionless files named like audio formats', () async {
      final root = await Directory.systemTemp.createTemp('sonata_scan_ext_');
      addTearDown(() => root.delete(recursive: true));

      await File('${root.path}/mp3').writeAsBytes([0, 1, 2]);
      await File('${root.path}/flac').writeAsBytes([0, 1, 2]);
      await File('${root.path}/real_song.mp3').writeAsBytes([0, 1, 2]);

      final repo = LocalFileRepository();
      final tracks = await repo.scanDirectory(root.path);

      expect(tracks.map((t) => t.title), ['real_song']);
    });

    test(
      'continues scanning sibling directories when one subdirectory is unreadable',
      () async {
        final root = await Directory.systemTemp.createTemp('sonata_scan_perm_');
        final locked = Directory('${root.path}/a_locked');
        final readable = Directory('${root.path}/b_readable');
        await locked.create();
        await readable.create();
        await File('${readable.path}/ok_track.flac').writeAsBytes([0, 1, 2]);

        await Process.run('chmod', ['000', locked.path]);
        addTearDown(() async {
          await Process.run('chmod', ['755', locked.path]);
          if (await root.exists()) {
            await root.delete(recursive: true);
          }
        });

        final repo = LocalFileRepository();
        final tracks = await repo.scanDirectory(root.path);

        expect(tracks.map((t) => t.title), contains('ok_track'));
      },
      skip: Platform.isWindows,
    );
  });

  group('SubsonicClient error propagation', () {
    test('throws SubsonicApiException when status is failed', () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://music.example.com'));
      dio.httpClientAdapter = _StubAdapter((_) {
        return ResponseBody.fromString(
          '{"subsonic-response":{"status":"failed","error":{"code":40,"message":"Wrong username or password"}}}',
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      });

      final client = SubsonicClient(
        baseUrl: 'https://music.example.com',
        auth: SubsonicAuth(username: 'u', password: 'p'),
        dio: dio,
      );

      await expectLater(
        () => client.getSongsByAlbum('alb-1'),
        throwsA(
          isA<SubsonicApiException>()
              .having((e) => e.code, 'code', 40)
              .having((e) => e.message, 'message', contains('Wrong username')),
        ),
      );
    });
  });

  group('mergeLocalTracks', () {
    test('deduplicates tracks by path and preserves order', () {
      final a = _track('a');
      final b = _track('b');
      final bDup = _track('b_dup').copyWith(path: b.path);
      final c = _track('c');

      final merged = mergeLocalTracks([a, b], [bDup, c, a]);

      expect(merged.map((t) => t.id).toList(), ['a', 'b', 'c']);
    });
  });

  group('RepeatMode & removeRemoteTracks', () {
    test(
      'cycles off -> all -> one -> off and wraps queue on RepeatMode.all',
      () {
        final state = PlayerState();
        state.setQueue([_track('1'), _track('2')], startIndex: 1);

        expect(state.repeatMode, RepeatMode.off);
        expect(state.playNext(), isFalse);

        state.toggleRepeat();
        expect(state.repeatMode, RepeatMode.all);
        expect(state.playNext(), isTrue);
        expect(state.currentIndex, 0);
        expect(state.playPrevious(), isTrue);
        expect(state.currentIndex, 1);

        state.toggleRepeat();
        expect(state.repeatMode, RepeatMode.one);
        expect(state.isRepeatOne, isTrue);

        state.toggleRepeat();
        expect(state.repeatMode, RepeatMode.off);
      },
    );

    test(
      'removeRemoteTracks keeps local tracks and reports current removal',
      () {
        final remote = _track('r1');
        final local = _track('l1', isLocal: true);
        final state = PlayerState();
        state.setQueue([remote, local], startIndex: 0);

        final removedCurrent = state.removeRemoteTracks();

        expect(removedCurrent, isTrue);
        expect(state.queue.map((t) => t.id).toList(), ['l1']);
        expect(state.currentTrack?.id, 'l1');
      },
    );

    test(
      'filterLocalTracks matches title, artist, and album case-insensitively',
      () {
        final t1 = _track(
          '1',
        ).copyWith(title: 'Moonlight', artist: 'Debussy', album: 'Suite');
        final t2 = _track(
          '2',
        ).copyWith(title: 'Nocturne', artist: 'Chopin', album: 'Opus 9');

        expect(filterLocalTracks([t1, t2], 'debussy').map((t) => t.id), ['1']);
        expect(filterLocalTracks([t1, t2], 'opus').map((t) => t.id), ['2']);
      },
    );
  });
}
