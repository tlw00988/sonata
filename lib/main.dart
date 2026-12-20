import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:permission_handler/permission_handler.dart';

import 'app.dart';
import 'player/audio_handler.dart';

MusicAudioHandler audioHandler = MusicAudioHandler();

Future<void> _requestAndroidNotificationPermission() async {
  try {
    final status = await Permission.notification.status;
    if (status.isDenied) {
      await Permission.notification.request();
    }
  } catch (e) {
    if (kDebugMode) {
      debugPrint('Notification permission request failed: $e');
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (kIsWeb || !Platform.isLinux) {
    try {
      audioHandler = await AudioService.init(
        builder: () => MusicAudioHandler(),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'io.github.tlw00988.sonata.channel',
          androidNotificationChannelName: 'Music Playback',
          androidNotificationOngoing: true,
          androidStopForegroundOnPause: true,
          androidShowNotificationBadge: false,
          fastForwardInterval: Duration(seconds: 10),
          rewindInterval: Duration(seconds: 10),
        ),
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('AudioService.init failed, using fallback handler: $e');
      }
      audioHandler = MusicAudioHandler();
    }
  }
  runApp(const SonataApp());
  if (!kIsWeb && Platform.isAndroid) {
    unawaited(_requestAndroidNotificationPermission());
  }
}
