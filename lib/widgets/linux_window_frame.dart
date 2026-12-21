import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

const Set<String> _tilingWmNames = {
  'hyprland',
  'sway',
  'niri',
  'river',
  'i3',
  'bspwm',
  'dwm',
  'awesome',
  'qtile',
  'xmonad',
  'herbstluftwm',
  'leftwm',
  'spectrwm',
  'mangowc',
};

/// Returns true when the current Linux session is running a tiling WM.
bool isTilingWindowManager({
  Map<String, String>? environment,
  String? x11WmName,
}) {
  final env = environment ?? (kIsWeb ? const {} : Platform.environment);

  bool hasNonEmpty(String key) => (env[key] ?? '').trim().isNotEmpty;
  if (hasNonEmpty('HYPRLAND_INSTANCE_SIGNATURE') ||
      hasNonEmpty('SWAYSOCK') ||
      hasNonEmpty('NIRI_SOCKET') ||
      hasNonEmpty('I3SOCK')) {
    return true;
  }

  final candidates = [
    env['XDG_CURRENT_DESKTOP'] ?? '',
    env['XDG_SESSION_DESKTOP'] ?? '',
    env['DESKTOP_SESSION'] ?? '',
    x11WmName ?? '',
  ];

  for (final raw in candidates) {
    for (final token in raw.split(RegExp(r'[:;\s]+'))) {
      final normalized = token.trim().toLowerCase();
      if (normalized.isNotEmpty && _tilingWmNames.contains(normalized)) {
        return true;
      }
    }
  }
  return false;
}

/// MethodChannel bridge to GTK window controls in `linux/runner/my_application.cc`.
class LinuxWindowChannel {
  static const MethodChannel _channel = MethodChannel(
    'io.github.tlw00988.sonata/window',
  );

  static Future<void> startDrag() async {
    try {
      await _channel.invokeMethod<void>('startDrag');
    } on MissingPluginException {
      // No-op in tests or non-Linux platforms.
    }
  }

  static Future<void> minimize() async {
    try {
      await _channel.invokeMethod<void>('minimize');
    } on MissingPluginException {
      // No-op in tests or non-Linux platforms.
    }
  }

  static Future<bool> toggleMaximize() async {
    try {
      final maximized = await _channel.invokeMethod<bool>('toggleMaximize');
      return maximized ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<bool> isMaximized() async {
    try {
      final maximized = await _channel.invokeMethod<bool>('isMaximized');
      return maximized ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<void> close() async {
    try {
      await _channel.invokeMethod<void>('close');
    } on MissingPluginException {
      // No-op in tests or non-Linux platforms.
    }
  }

  static Future<String> getWmName() async {
    try {
      final name = await _channel.invokeMethod<String>('getWmName');
      return name ?? '';
    } on MissingPluginException {
      return '';
    }
  }

  static Future<void> setHideOnClose(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setHideOnClose', enabled);
    } on MissingPluginException {
      // No-op in tests or non-Linux platforms.
    }
  }

  static Future<void> toggleWindow() async {
    try {
      await _channel.invokeMethod<void>('toggleWindow');
    } on MissingPluginException {
      // No-op in tests or non-Linux platforms.
    }
  }

  static Future<void> quitApp() async {
    try {
      await _channel.invokeMethod<void>('quitApp');
    } on MissingPluginException {
      // No-op in tests or non-Linux platforms.
    }
  }
}

/// Wraps the app with a custom Flutter titlebar on Linux floating desktops,
/// while staying completely frameless on tiling WMs and non-Linux platforms.
class LinuxWindowFrame extends StatefulWidget {
  final Widget child;
  final bool? forceShowTitlebar;

  const LinuxWindowFrame({
    super.key,
    required this.child,
    this.forceShowTitlebar,
  });

  @override
  State<LinuxWindowFrame> createState() => _LinuxWindowFrameState();
}

class _LinuxWindowFrameState extends State<LinuxWindowFrame> {
  late bool _showTitlebar;
  bool _isMaximized = false;

  @override
  void initState() {
    super.initState();
    final forced = widget.forceShowTitlebar;
    if (forced != null) {
      _showTitlebar = forced;
      return;
    }
    if (kIsWeb || !Platform.isLinux) {
      _showTitlebar = false;
      return;
    }
    _showTitlebar = !isTilingWindowManager();
    if (_showTitlebar) {
      _probeX11WmAndState();
    }
  }

  @override
  void didUpdateWidget(covariant LinuxWindowFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.forceShowTitlebar != oldWidget.forceShowTitlebar &&
        widget.forceShowTitlebar != null) {
      _showTitlebar = widget.forceShowTitlebar!;
    }
  }

  Future<void> _probeX11WmAndState() async {
    final wmName = await LinuxWindowChannel.getWmName();
    if (!mounted) return;
    if (wmName.isNotEmpty && isTilingWindowManager(x11WmName: wmName)) {
      setState(() => _showTitlebar = false);
      return;
    }
    final maximized = await LinuxWindowChannel.isMaximized();
    if (mounted && maximized != _isMaximized) {
      setState(() => _isMaximized = maximized);
    }
  }

  Future<void> _handleToggleMaximize() async {
    final maximized = await LinuxWindowChannel.toggleMaximize();
    if (mounted) {
      setState(() => _isMaximized = maximized);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_showTitlebar) return widget.child;

    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        ExcludeFocus(
          child: Material(
            color: colorScheme.surface,
            child: SizedBox(
              height: 36,
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (_) => LinuxWindowChannel.startDrag(),
                      onDoubleTap: _handleToggleMaximize,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(
                          children: [
                            Icon(
                              Icons.music_note_rounded,
                              size: 16,
                              color: colorScheme.primary,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Sonata',
                              style: TextStyle(
                                color: colorScheme.onSurfaceVariant,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  _WindowControlButton(
                    icon: Icons.remove_rounded,
                    tooltip: 'Minimize',
                    onPressed: LinuxWindowChannel.minimize,
                  ),
                  _WindowControlButton(
                    icon: _isMaximized
                        ? Icons.filter_none_rounded
                        : Icons.crop_square_rounded,
                    iconSize: _isMaximized ? 13 : 15,
                    tooltip: _isMaximized ? 'Restore' : 'Maximize',
                    onPressed: _handleToggleMaximize,
                  ),
                  _WindowControlButton(
                    icon: Icons.close_rounded,
                    tooltip: 'Close',
                    isClose: true,
                    onPressed: LinuxWindowChannel.close,
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(child: widget.child),
      ],
    );
  }
}

class _WindowControlButton extends StatefulWidget {
  final IconData icon;
  final double iconSize;
  final String tooltip;
  final bool isClose;
  final VoidCallback onPressed;

  const _WindowControlButton({
    required this.icon,
    this.iconSize = 16,
    required this.tooltip,
    this.isClose = false,
    required this.onPressed,
  });

  @override
  State<_WindowControlButton> createState() => _WindowControlButtonState();
}

class _WindowControlButtonState extends State<_WindowControlButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final bgColor = !_hovered
        ? Colors.transparent
        : (widget.isClose
              ? colorScheme.errorContainer
              : colorScheme.onSurface.withValues(alpha: 0.08));
    final fgColor = _hovered && widget.isClose
        ? colorScheme.onErrorContainer
        : colorScheme.onSurfaceVariant;

    return Semantics(
      label: widget.tooltip,
      button: true,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: Container(
            width: 42,
            height: 36,
            color: bgColor,
            alignment: Alignment.center,
            child: Icon(widget.icon, size: widget.iconSize, color: fgColor),
          ),
        ),
      ),
    );
  }
}
