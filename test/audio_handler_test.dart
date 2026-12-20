import 'dart:async';

import 'package:audio_service/audio_service.dart' as audio;
import 'package:flutter_test/flutter_test.dart';

import 'package:sonata/models/models.dart';
import 'package:sonata/player/audio_handler.dart';
import 'package:sonata/player/player_state.dart';

Track _track(
  String id, {
  String title = 'Title',
  int duration = 0,
  String art = '',
}) {
  return Track(
    id: id,
    title: title,
    artist: 'Artist',
    artistId: 'ar-1',
    album: 'Album',
    albumId: 'al-1',
    duration: duration,
    coverArt: art,
    path: '/music/$id.flac',
  );
}

void main() {
  group('artCacheFileName', () {
    test('produces filesystem-safe names for URLs and special IDs', () {
      const url = 'https://example.com/rest/getCoverArt?id=al-1/2:3&size=500';
      final name = artCacheFileName(url);
      expect(name, startsWith('audio_art_'));
      expect(name, endsWith('.img'));
      expect(name.contains('/'), isFalse);
      expect(name.contains(':'), isFalse);
      expect(name.contains('?'), isFalse);
    });
  });

  group('MusicAudioHandler', () {
    test('publishes metadata immediately and drops stale art', () async {
      final firstArt = Completer<Uri?>();
      final secondArt = Completer<Uri?>();
      var calls = 0;

      Future<Uri?> downloadArt(String url) {
        calls++;
        return calls == 1 ? firstArt.future : secondArt.future;
      }

      final handler = MusicAudioHandler(artDownloader: downloadArt);
      final state = PlayerState();
      handler.bindCallbacksOnly(state);

      final t1 = _track(
        't1',
        title: 'Track 1',
        duration: 180,
        art: 'https://a/1.jpg',
      );
      final firstFuture = handler.setTrack(t1);
      expect(handler.mediaItem.value?.id, 't1');
      expect(handler.mediaItem.value?.title, 'Track 1');
      expect(handler.mediaItem.value?.artUri, isNull);

      final t2 = _track(
        't2',
        title: 'Track 2',
        duration: 200,
        art: 'https://a/2.jpg',
      );
      final secondFuture = handler.setTrack(t2);
      expect(handler.mediaItem.value?.id, 't2');

      secondArt.complete(Uri.file('/tmp/art2.img'));
      await secondFuture;
      expect(handler.mediaItem.value?.id, 't2');
      expect(handler.mediaItem.value?.artUri, Uri.file('/tmp/art2.img'));

      firstArt.complete(Uri.file('/tmp/art1.img'));
      await firstFuture;
      expect(handler.mediaItem.value?.id, 't2');
      expect(handler.mediaItem.value?.artUri, Uri.file('/tmp/art2.img'));

      handler.unbind();
    });

    test('updates mediaItem duration from decoder stream', () async {
      final handler = MusicAudioHandler();
      final state = PlayerState();
      handler.bindCallbacksOnly(state);

      await handler.setTrack(_track('t1', duration: 0));
      expect(handler.mediaItem.value?.duration, isNull);

      const realLen = Duration(seconds: 245);
      handler.handleDurationUpdate(realLen);
      expect(handler.mediaItem.value?.duration, realLen);

      handler.unbind();
    });

    test('syncs speed, compact actions, queue, and stop state', () async {
      var stopped = false;
      Duration? sought;
      int? skippedTo;
      bool? shuffleSet;
      bool? repeatSet;

      final handler = MusicAudioHandler();
      final state = PlayerState();
      handler.bindCallbacksOnly(
        state,
        onStop: () async => stopped = true,
        onSeek: (pos) async => sought = pos,
        onSkipToQueueItem: (i) async => skippedTo = i,
        onSetShuffle: (v) => shuffleSet = v,
        onSetRepeat: (v) => repeatSet = v,
      );

      state.setQueue([
        _track('t1', title: 'One', duration: 120),
        _track('t2', title: 'Two', duration: 150),
      ]);
      await handler.setTrack(state.currentTrack!);

      final pb0 = handler.playbackState.value;
      expect(handler.queue.value, hasLength(2));
      expect(pb0.queueIndex, 0);
      expect(pb0.androidCompactActionIndices, [0, 1, 2]);
      expect(pb0.controls[2].action, audio.MediaAction.skipToNext);

      await handler.play();
      expect(handler.playbackState.value.playing, isTrue);
      expect(handler.playbackState.value.speed, 1.0);

      await handler.pause();
      expect(handler.playbackState.value.playing, isFalse);
      expect(handler.playbackState.value.speed, 0.0);

      const target = Duration(seconds: 42);
      await handler.seek(target);
      expect(sought, target);
      expect(handler.playbackState.value.updatePosition, target);

      await handler.skipToQueueItem(1);
      expect(skippedTo, 1);

      await handler.setShuffleMode(audio.AudioServiceShuffleMode.all);
      await handler.setRepeatMode(audio.AudioServiceRepeatMode.one);
      expect(shuffleSet, isTrue);
      expect(repeatSet, isTrue);

      await handler.stop();
      final pbStop = handler.playbackState.value;
      expect(stopped, isTrue);
      expect(pbStop.playing, isFalse);
      expect(pbStop.speed, 0.0);
      expect(pbStop.processingState, audio.AudioProcessingState.idle);

      handler.unbind();
    });
  });
}
