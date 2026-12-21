import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'player_state.dart';

/// Parses the currently active LRC line for [position] from [lyrics].
/// Returns an empty string when [lyrics] has no time-synced lines or when
/// playback has not yet reached the first line.
String currentSyncedLyricLine(String? lyrics, Duration position) {
  if (lyrics == null || lyrics.isEmpty) return '';
  final tagPattern = RegExp(r'\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]');
  String active = '';
  int activeMs = -1;
  final posMs = position.inMilliseconds;

  for (final rawLine in lyrics.split('\n')) {
    final matches = tagPattern.allMatches(rawLine).toList();
    if (matches.isEmpty) continue;
    final text = rawLine.replaceAll(tagPattern, '').trim();
    if (text.isEmpty) continue;

    for (final m in matches) {
      final min = int.tryParse(m.group(1) ?? '') ?? 0;
      final sec = int.tryParse(m.group(2) ?? '') ?? 0;
      final fracRaw = m.group(3) ?? '';
      final fracMs = fracRaw.isEmpty
          ? 0
          : int.parse(fracRaw.padRight(3, '0').substring(0, 3));
      final lineMs = (min * 60 + sec) * 1000 + fracMs;
      if (lineMs <= posMs && lineMs >= activeMs) {
        activeMs = lineMs;
        active = text;
      }
    }
  }
  return active;
}

/// Dart bridge to the native GTK3 + Cairo layer-shell mini dock on Linux.
class LinuxLayerDockService {
  static const MethodChannel _channel = MethodChannel(
    'io.github.tlw00988.sonata/layer_dock',
  );

  final PlayerState _state;
  final Future<void> Function() _onPlayPause;
  final Future<void> Function() _onNext;
  final Future<void> Function() _onPrevious;
  final Future<void> Function(Duration) _onSeek;

  bool _visible = false;
  DateTime? _lastPushAt;
  String? _lastLyrics;
  String _lastTrackId = '';
  bool _lastPlaying = false;
  String _lastLyricLine = '';
  String? _lastAccentHex;
  bool _lastIsDark = true;

  static Color? _systemAccent;
  static bool _systemIsDark = true;
  static LinuxLayerDockService? _activeInstance;

  /// Updates the fallback system accent color and dark/light mode from
  /// `DynamicColorBuilder` without eagerly instantiating `PlayerController`.
  static void updateSystemTheme({required Color accent, required bool isDark}) {
    if (_systemAccent == accent && _systemIsDark == isDark) return;
    _systemAccent = accent;
    _systemIsDark = isDark;
    final instance = _activeInstance;
    if (instance != null && instance._visible) {
      instance._pushState(force: true);
    }
  }

  LinuxLayerDockService({
    required this._state,
    required this._onPlayPause,
    required this._onNext,
    required this._onPrevious,
    required this._onSeek,
  });

  bool get isVisible => _visible;

  void start() {
    if (kIsWeb || (!Platform.isLinux && !Platform.isWindows)) return;
    _channel.setMethodCallHandler(_handleNativeCall);
    _state.addListener(_onStateChanged);
    _activeInstance = this;
  }

  void dispose() {
    if (kIsWeb || (!Platform.isLinux && !Platform.isWindows)) return;
    if (_activeInstance == this) _activeInstance = null;
    _state.removeListener(_onStateChanged);
    _channel.setMethodCallHandler(null);
  }

  Future<bool> toggle() async {
    if (kIsWeb || !Platform.isLinux) return false;
    try {
      final result = await _channel.invokeMethod<bool>('toggle');
      _visible = result ?? false;
      if (_visible) {
        _pushState(force: true);
      }
      return _visible;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> show() async {
    if (kIsWeb || (!Platform.isLinux && !Platform.isWindows)) return;
    try {
      await _channel.invokeMethod<void>('show');
      _visible = true;
      _pushState(force: true);
    } on MissingPluginException {
      // No-op when native dock is unavailable.
    }
  }

  Future<void> hide() async {
    if (kIsWeb || (!Platform.isLinux && !Platform.isWindows)) return;
    try {
      await _channel.invokeMethod<void>('hide');
      _visible = false;
    } on MissingPluginException {
      // No-op when native dock is unavailable.
    }
  }

  Future<void> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'playPause':
        await _onPlayPause();
      case 'next':
        await _onNext();
      case 'previous':
        await _onPrevious();
      case 'seek':
        final progress = (call.arguments as num?)?.toDouble();
        if (progress != null && _state.duration.inMilliseconds > 0) {
          final targetMs = (_state.duration.inMilliseconds * progress)
              .clamp(0.0, _state.duration.inMilliseconds.toDouble())
              .round();
          await _onSeek(Duration(milliseconds: targetMs));
        }
    }
  }

  void _onStateChanged() {
    if (!_visible) return;
    _pushState(force: false);
  }

  void _pushState({required bool force}) {
    final track = _state.currentTrack;
    final trackId = track?.id ?? '';
    final playing = _state.isPlaying;
    final lyricLine = currentSyncedLyricLine(
      _state.lyrics,
      _state.effectiveLyricsPosition,
    );
    final now = DateTime.now();

    final color = _state.themeColor ?? _systemAccent;
    final isDark = _systemIsDark;
    final accentHex = color == null
        ? null
        : '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

    final importantChange =
        force ||
        trackId != _lastTrackId ||
        playing != _lastPlaying ||
        lyricLine != _lastLyricLine ||
        _state.lyrics != _lastLyrics ||
        accentHex != _lastAccentHex ||
        isDark != _lastIsDark;

    if (!importantChange &&
        _lastPushAt != null &&
        now.difference(_lastPushAt!).inMilliseconds < 120) {
      return;
    }

    _lastPushAt = now;
    _lastTrackId = trackId;
    _lastPlaying = playing;
    _lastLyrics = _state.lyrics;
    _lastLyricLine = lyricLine;
    _lastAccentHex = accentHex;
    _lastIsDark = isDark;

    _channel.invokeMethod<void>('updateState', {
      'title': track?.title ?? 'Sonata',
      'artist': track?.artist ?? '',
      'lyric': lyricLine,
      'playing': playing,
      'progress': _state.progress,
      'durationMs': _state.duration.inMilliseconds,
      'positionMs': _state.position.inMilliseconds,
      'accentColor': ?accentHex,
      'isDark': isDark,
    });
  }
}
