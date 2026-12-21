import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'player_state.dart';

/// Dart bridge to the native Win32 `Shell_NotifyIconW` system tray icon.
class WindowsTrayService {
  static const MethodChannel _channel = MethodChannel(
    'io.github.tlw00988.sonata/windows_tray',
  );

  final PlayerState _state;
  final Future<void> Function() _onPlayPause;
  final Future<void> Function() _onNext;
  final Future<void> Function() _onPrevious;
  final Future<void> Function() _onToggleDock;

  bool _lastPlaying = false;
  String _lastTitle = '';

  static bool? _uiIsZh;
  static WindowsTrayService? _activeInstance;

  static void updateIsZh(bool isZh) {
    if (_uiIsZh == isZh) return;
    _uiIsZh = isZh;
    final instance = _activeInstance;
    if (instance != null) {
      unawaited(instance._safeInvoke('setIsZh', isZh));
    }
  }

  WindowsTrayService({
    required this._state,
    required this._onPlayPause,
    required this._onNext,
    required this._onPrevious,
    required this._onToggleDock,
  });

  void start() {
    if (kIsWeb || !Platform.isWindows) return;
    _channel.setMethodCallHandler(_handleNativeCall);
    _activeInstance = this;
    final uiIsZh = _uiIsZh;
    if (uiIsZh != null) {
      unawaited(_safeInvoke('setIsZh', uiIsZh));
    }
    _state.addListener(_onStateChanged);
    _onStateChanged();
  }

  void dispose() {
    if (kIsWeb || !Platform.isWindows) return;
    if (_activeInstance == this) _activeInstance = null;
    _state.removeListener(_onStateChanged);
    _channel.setMethodCallHandler(null);
  }

  Future<void> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'playPause':
        await _onPlayPause();
      case 'next':
        await _onNext();
      case 'previous':
        await _onPrevious();
      case 'toggleDock':
        await _onToggleDock();
    }
  }

  void _onStateChanged() {
    final playing = _state.isPlaying;
    if (playing != _lastPlaying) {
      _lastPlaying = playing;
      unawaited(_safeInvoke('setPlaying', playing));
    }

    final track = _state.currentTrack;
    final title = track == null ? 'Sonata' : '${track.title} - ${track.artist}';
    if (title != _lastTitle) {
      _lastTitle = title;
      unawaited(_safeInvoke('setTitle', title));
    }
  }

  Future<void> _safeInvoke(String method, Object? args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // No-op in tests or unsupported runners.
    }
  }
}
