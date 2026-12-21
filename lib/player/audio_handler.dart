import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart' as audio;
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:path_provider/path_provider.dart';

import '../api/cover_art.dart';
import '../api/repository.dart';
import '../models/models.dart';
import 'player_state.dart';

/// Builds a filesystem-safe cache filename for a cover art URL or key.
String artCacheFileName(String key) {
  final digest = sha256.convert(utf8.encode(key)).toString().substring(0, 24);
  return 'audio_art_$digest.img';
}

class MusicAudioHandler extends audio.BaseAudioHandler with audio.SeekHandler {
  mk.Player? _player;
  PlayerState? _state;
  MusicRepository? _repository;
  Future<void> Function()? _onNext;
  Future<void> Function()? _onPrevious;
  Future<void> Function(Duration)? _onSeek;
  Future<void> Function()? _onStop;
  Future<void> Function(int)? _onSkipToQueueItem;
  void Function(bool)? _onSetShuffle;
  void Function(bool)? _onSetRepeat;
  void Function(RepeatMode)? _onSetRepeatMode;
  final Future<Uri?> Function(String url)? artDownloader;

  final List<StreamSubscription> _subscriptions = [];
  final Dio _artDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
    ),
  );

  int _trackRequestId = 0;
  DateTime? _lastPositionSyncAt;
  Duration _lastSyncedPosition = Duration.zero;
  String _lastQueueSignature = '';
  int _lastQueueIndex = -1;
  RepeatMode _lastRepeatMode = RepeatMode.off;
  bool _lastShuffle = false;

  MusicAudioHandler({this.artDownloader});

  void bind(
    mk.Player player,
    PlayerState state,
    MusicRepository? repository, {
    Future<void> Function()? onNext,
    Future<void> Function()? onPrevious,
    Future<void> Function(Duration)? onSeek,
    Future<void> Function()? onStop,
    Future<void> Function(int)? onSkipToQueueItem,
    void Function(bool)? onSetShuffle,
    void Function(bool)? onSetRepeat,
    void Function(RepeatMode)? onSetRepeatMode,
  }) {
    unbind();

    _player = player;
    _state = state;
    _repository = repository;
    _onNext = onNext;
    _onPrevious = onPrevious;
    _onSeek = onSeek;
    _onStop = onStop;
    _onSkipToQueueItem = onSkipToQueueItem;
    _onSetShuffle = onSetShuffle;
    _onSetRepeat = onSetRepeat;
    _onSetRepeatMode = onSetRepeatMode;

    _state!.addListener(_onPlayerStateChanged);

    // State transitions must always sync immediately so MPRIS, Windows SMTC,
    // and Android MediaSession never miss play/pause/buffering/stop changes.
    _subscriptions.add(_player!.stream.playing.listen((_) => syncState()));
    _subscriptions.add(_player!.stream.buffering.listen((_) => syncState()));
    _subscriptions.add(
      _player!.stream.completed.listen((completed) {
        if (completed) syncState();
      }),
    );
    _subscriptions.add(_player!.stream.duration.listen(handleDurationUpdate));
    _subscriptions.add(_player!.stream.position.listen(_onPositionUpdate));

    _syncFromPlayerState(force: true);
    syncState();
  }

  /// Binds only [PlayerState] and action callbacks without a native player
  /// (used in unit tests).
  void bindCallbacksOnly(
    PlayerState state, {
    MusicRepository? repository,
    Future<void> Function()? onNext,
    Future<void> Function()? onPrevious,
    Future<void> Function(Duration)? onSeek,
    Future<void> Function()? onStop,
    Future<void> Function(int)? onSkipToQueueItem,
    void Function(bool)? onSetShuffle,
    void Function(bool)? onSetRepeat,
    void Function(RepeatMode)? onSetRepeatMode,
  }) {
    unbind();
    _state = state;
    _repository = repository;
    _onNext = onNext;
    _onPrevious = onPrevious;
    _onSeek = onSeek;
    _onStop = onStop;
    _onSkipToQueueItem = onSkipToQueueItem;
    _onSetShuffle = onSetShuffle;
    _onSetRepeat = onSetRepeat;
    _onSetRepeatMode = onSetRepeatMode;
    _state!.addListener(_onPlayerStateChanged);
    _syncFromPlayerState(force: true);
    syncState();
  }

  void unbind() {
    _state?.removeListener(_onPlayerStateChanged);
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
    _player = null;
    _state = null;
    _repository = null;
    _onNext = null;
    _onPrevious = null;
    _onSeek = null;
    _onStop = null;
    _onSkipToQueueItem = null;
    _onSetShuffle = null;
    _onSetRepeat = null;
    _onSetRepeatMode = null;
    _lastPositionSyncAt = null;
    _lastSyncedPosition = Duration.zero;
    _lastQueueSignature = '';
    _lastQueueIndex = -1;
  }

  void _onPositionUpdate(Duration position) {
    final now = DateTime.now();
    final jumped =
        (position - _lastSyncedPosition).abs().inMilliseconds >= 1500;
    final elapsed = _lastPositionSyncAt == null
        ? 1000
        : now.difference(_lastPositionSyncAt!).inMilliseconds;
    if (jumped || elapsed >= 1000) {
      syncState(positionOverride: position);
    }
  }

  void _onPlayerStateChanged() {
    _syncFromPlayerState(force: false);
  }

  void _syncFromPlayerState({required bool force}) {
    final state = _state;
    if (state == null) return;

    final queueSig = state.queue.map((t) => '${t.id}:${t.title}').join('|');
    var needsStateSync = force;

    if (force || queueSig != _lastQueueSignature) {
      _lastQueueSignature = queueSig;
      queue.add(
        state.queue
            .map(
              (t) => audio.MediaItem(
                id: t.id,
                title: t.title,
                artist: t.artist,
                album: t.album,
                duration: t.duration > 0 ? Duration(seconds: t.duration) : null,
              ),
            )
            .toList(),
      );
      needsStateSync = true;
    }

    if (state.currentIndex != _lastQueueIndex ||
        state.repeatMode != _lastRepeatMode ||
        state.isShuffle != _lastShuffle) {
      _lastQueueIndex = state.currentIndex;
      _lastRepeatMode = state.repeatMode;
      _lastShuffle = state.isShuffle;
      needsStateSync = true;
    }

    if (needsStateSync) {
      syncState();
    }
  }

  /// Updates the current [mediaItem] duration when the decoder reports the
  /// actual track length (fixes missing seekbar duration on local tracks).
  void handleDurationUpdate(Duration duration) {
    if (duration <= Duration.zero) return;
    final current = mediaItem.value;
    if (current != null && current.duration != duration) {
      mediaItem.add(current.copyWith(duration: duration));
    }
    syncState();
  }

  Future<void> setTrack(Track track) async {
    final reqId = ++_trackRequestId;
    final String coverRef;
    if (track.coverArt.isEmpty) {
      coverRef = '';
    } else if (track.coverArt.startsWith('http') ||
        isLocalCoverPath(track.coverArt)) {
      coverRef = track.coverArt;
    } else {
      coverRef = _repository?.getCoverArtUrl(track.coverArt, size: 500) ?? '';
    }

    final isLocalArt = coverRef.isNotEmpty && isLocalCoverPath(coverRef);
    final immediateArtUri = isLocalArt ? _localArtUri(coverRef) : null;

    Duration? itemDuration;
    if (track.duration > 0) {
      itemDuration = Duration(seconds: track.duration);
    } else if (_player != null && _player!.state.duration > Duration.zero) {
      itemDuration = _player!.state.duration;
    }

    // Publish track metadata immediately so system controls update right away
    // instead of stalling on remote cover art download.
    final initialItem = audio.MediaItem(
      id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      duration: itemDuration,
      artUri: immediateArtUri,
    );
    mediaItem.add(initialItem);
    syncState();

    if (coverRef.isNotEmpty && !isLocalArt) {
      final downloaded = await (artDownloader != null
          ? artDownloader!(coverRef)
          : _downloadArt(coverRef));
      if (reqId != _trackRequestId) return;
      if (downloaded != null) {
        final current = mediaItem.value ?? initialItem;
        if (current.id == track.id) {
          mediaItem.add(current.copyWith(artUri: downloaded));
          syncState();
        }
      }
    }
  }

  Future<Uri?> _downloadArt(String url) async {
    try {
      final tempDir = await getTemporaryDirectory();
      final file = File('${tempDir.path}/${artCacheFileName(url)}');
      if (!await file.exists() || await file.length() == 0) {
        final resp = await _artDio.get<List<int>>(
          url,
          options: Options(responseType: ResponseType.bytes),
        );
        final bytes = resp.data;
        if (bytes == null || bytes.isEmpty) {
          return Uri.tryParse(url);
        }
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(file.path);
      }
      return Uri.file(file.path);
    } catch (_) {
      return Uri.tryParse(url);
    }
  }

  /// Points the media session at a cover file already on this device.
  Uri? _localArtUri(String path) {
    try {
      final file = path.startsWith('file://')
          ? File.fromUri(Uri.parse(path))
          : File(path);
      return file.existsSync() ? Uri.file(file.path) : null;
    } catch (_) {
      return null;
    }
  }

  void syncState({
    bool? playingOverride,
    Duration? positionOverride,
    Duration? bufferedOverride,
    audio.AudioProcessingState? processingStateOverride,
  }) {
    if (_player == null && _state == null && processingStateOverride == null) {
      return;
    }

    final playing =
        playingOverride ?? _player?.state.playing ?? _state?.isPlaying ?? false;
    final position =
        positionOverride ??
        _player?.state.position ??
        _state?.position ??
        Duration.zero;
    final buffered = bufferedOverride ?? _player?.state.buffer ?? Duration.zero;

    final audio.AudioProcessingState processingState;
    if (processingStateOverride != null) {
      processingState = processingStateOverride;
    } else if (mediaItem.value == null) {
      processingState = audio.AudioProcessingState.idle;
    } else if (playing) {
      processingState = audio.AudioProcessingState.ready;
    } else if (_player?.state.completed ?? false) {
      processingState = audio.AudioProcessingState.completed;
    } else if (_state?.playbackState == PlaybackState.stopped) {
      processingState = audio.AudioProcessingState.idle;
    } else if (_player?.state.buffering ?? false) {
      processingState = audio.AudioProcessingState.buffering;
    } else {
      processingState = audio.AudioProcessingState.ready;
    }

    final state = _state;
    final queueIndex =
        state != null &&
            state.currentIndex >= 0 &&
            state.currentIndex < state.queue.length
        ? state.currentIndex
        : null;

    _lastPositionSyncAt = DateTime.now();
    _lastSyncedPosition = position;

    playbackState.add(
      audio.PlaybackState(
        playing: playing,
        updatePosition: position,
        bufferedPosition: buffered,
        speed: playing ? 1.0 : 0.0,
        processingState: processingState,
        controls: [
          audio.MediaControl.skipToPrevious,
          if (playing) audio.MediaControl.pause else audio.MediaControl.play,
          audio.MediaControl.skipToNext,
          audio.MediaControl.stop,
        ],
        androidCompactActionIndices: const [0, 1, 2],
        systemActions: const {
          audio.MediaAction.play,
          audio.MediaAction.pause,
          audio.MediaAction.playPause,
          audio.MediaAction.stop,
          audio.MediaAction.seek,
          audio.MediaAction.seekForward,
          audio.MediaAction.seekBackward,
          audio.MediaAction.skipToNext,
          audio.MediaAction.skipToPrevious,
          audio.MediaAction.skipToQueueItem,
          audio.MediaAction.setRepeatMode,
          audio.MediaAction.setShuffleMode,
        },
        queueIndex: queueIndex,
        repeatMode: switch (state?.repeatMode ?? RepeatMode.off) {
          RepeatMode.off => audio.AudioServiceRepeatMode.none,
          RepeatMode.all => audio.AudioServiceRepeatMode.all,
          RepeatMode.one => audio.AudioServiceRepeatMode.one,
        },
        shuffleMode: (state?.isShuffle ?? false)
            ? audio.AudioServiceShuffleMode.all
            : audio.AudioServiceShuffleMode.none,
      ),
    );
  }

  /// Called by [PlayerController] when playback stops inside the app.
  Future<void> notifyStopped() async {
    syncState(
      playingOverride: false,
      positionOverride: Duration.zero,
      processingStateOverride: audio.AudioProcessingState.idle,
    );
    await super.stop();
  }

  @override
  Future<void> play() async {
    await _player?.play();
    syncState(playingOverride: true);
  }

  @override
  Future<void> pause() async {
    await _player?.pause();
    syncState(playingOverride: false);
  }

  @override
  Future<void> stop() async {
    if (_onStop != null) {
      await _onStop!();
    } else {
      await _player?.stop();
    }
    await notifyStopped();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_onSeek != null) {
      await _onSeek!(position);
    } else {
      await _player?.seek(position);
    }
    syncState(positionOverride: position);
  }

  @override
  Future<void> skipToNext() async => await _onNext?.call();

  @override
  Future<void> skipToPrevious() async => await _onPrevious?.call();

  @override
  Future<void> skipToQueueItem(int index) async =>
      await _onSkipToQueueItem?.call(index);

  @override
  Future<void> setRepeatMode(audio.AudioServiceRepeatMode repeatMode) async {
    final mapped = switch (repeatMode) {
      audio.AudioServiceRepeatMode.none => RepeatMode.off,
      audio.AudioServiceRepeatMode.one => RepeatMode.one,
      audio.AudioServiceRepeatMode.all ||
      audio.AudioServiceRepeatMode.group => RepeatMode.all,
    };
    if (_onSetRepeatMode != null) {
      _onSetRepeatMode!(mapped);
    } else {
      _onSetRepeat?.call(mapped != RepeatMode.off);
    }
    syncState();
  }

  @override
  Future<void> setShuffleMode(audio.AudioServiceShuffleMode shuffleMode) async {
    _onSetShuffle?.call(shuffleMode != audio.AudioServiceShuffleMode.none);
    syncState();
  }

  @override
  Future<void> onTaskRemoved() async {
    if (!(_player?.state.playing ?? false)) {
      await stop();
    }
  }
}
