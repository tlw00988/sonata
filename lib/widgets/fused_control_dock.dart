import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import '../player/player.dart';
import '../models/models.dart';
import '../api/api.dart';
import '../l10n/app_localizations.dart';

class FusedControlDock extends StatefulWidget {
  final PlayerState playerState;
  final VoidCallback onPlayPause;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final ValueChanged<double> onVolumeChanged;
  final ValueChanged<double> onSeek;
  final Color? themeColor;
  final Track? track;
  final bool showTranslations;
  final VoidCallback? onFavoriteToggle;
  final VoidCallback? onPlaylistToggle;
  final VoidCallback? onTrackTap;
  final IconData? playlistIcon;
  final VoidCallback? onToggleTranslations;

  /// 队列按钮的焦点节点：播放页用它把焦点从关闭的抽屉还回来。
  final FocusNode? playlistToggleFocusNode;

  /// 播放键的焦点节点：遥控器从播放模式进入控件模式时，焦点要有个确定的
  /// 落点，否则第一下方向键不知道该从哪儿算起。
  final FocusNode? playFocusNode;

  const FusedControlDock({
    super.key,
    required this.playerState,
    required this.onPlayPause,
    required this.onPrevious,
    required this.onNext,
    required this.onVolumeChanged,
    required this.onSeek,
    this.themeColor,
    this.track,
    this.showTranslations = true,
    this.onFavoriteToggle,
    this.onPlaylistToggle,
    this.onTrackTap,
    this.playlistIcon,
    this.onToggleTranslations,
    this.playlistToggleFocusNode,
    this.playFocusNode,
  });

  @override
  State<FusedControlDock> createState() => _FusedControlDockState();
}

class _FusedControlDockState extends State<FusedControlDock> {
  final GlobalKey _barKey = GlobalKey();
  final GlobalKey _centerControlsKey = GlobalKey();
  final GlobalKey _rightSectionKey = GlobalKey();
  final LayerLink _volumeLink = LayerLink();
  final OverlayPortalController _volumeOverlay = OverlayPortalController();
  final FocusNode _volumeButtonFocusNode = FocusNode(debugLabel: 'volume-btn');
  bool _volumeOpen = false;

  /// 时间显示当前是否持有焦点，用来画进度条的焦点描边。
  bool _seekFocused = false;

  @override
  void dispose() {
    _volumeButtonFocusNode.dispose();
    super.dispose();
  }

  void _hideVolumeOverlay() {
    if (!_volumeOverlay.isShowing && !_volumeOpen) return;
    if (_volumeOverlay.isShowing) _volumeOverlay.hide();
    if (_volumeOpen) setState(() => _volumeOpen = false);
    if (_volumeButtonFocusNode.canRequestFocus) {
      _volumeButtonFocusNode.requestFocus();
    }
  }

  void _toggleVolumeOverlay() {
    if (_volumeOverlay.isShowing) {
      _hideVolumeOverlay();
    } else {
      _volumeOverlay.show();
      setState(() => _volumeOpen = true);
    }
  }

  /// 水平拖拽预览进度（松手时才真正提交 onSeek，避免拖动中音频反复卡顿）。
  double? _dragProgress;

  /// 桌面端鼠标悬停在可跳转空白区时的预览进度。
  double? _hoverProgress;

  /// 遥控器进度步长。长按方向键时系统会发 KeyRepeatEvent 连续快进。
  static const int _seekStepMs = 5000;

  /// 小屏（紧凑）布局的宽度分界，与 PlayerScreen 保持一致。
  static const double _compactBreakpoint = 500;

  /// 显示药丸徽章所需的最小逻辑宽度。
  ///
  /// 徽章最大 198（左右内边距 20 + 图 30 + 间距 8 + 文本 140），加上中间
  /// 控制键 206、右侧时间/音量/收藏/队列 240、内外水平留白 80，共约 724。
  /// 宽度不够时先隐藏徽章，它只是装饰，标题和歌手在主界面同样看得到。
  static const double _pillMinWidth = 740;

  /// 使用内联音量滑条所需的最小逻辑宽度。
  ///
  /// 滑条比弹出式音量开关多占约 52px。宽度不够时改用弹出式开关（紧凑布局
  /// 本来就是这么做的），否则 500~560 的窄窗口下右侧区域会溢出。
  static const double _inlineVolumeMinWidth = 560;

  /// 单击跳转时，在按钮区域两侧预留的防误触缓冲宽度。
  static const double _controlSafePadding = 12.0;

  /// 悬浮时间气泡宽度估计值，用于左右边缘防裁切。
  static const double _previewPillHalfWidth = 26.0;

  static const Color _dockSurface = Color(0xFF120F0D);

  /// 时间显示同时也是遥控器的进度条：左右键快退/快进，上下键照常把焦点
  /// 移出这根进度条。返回 [KeyEventResult.handled] 才不会被应用级的
  /// Shortcuts 接管成方向键移动焦点。
  KeyEventResult _handleSeekKeys(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowLeft &&
        key != LogicalKeyboardKey.arrowRight) {
      return KeyEventResult.ignored;
    }
    final duration = widget.playerState.duration;
    // 还不知道总时长时也不能把焦点放走，否则按一下左右就"掉"到别处去了。
    if (duration.inMilliseconds <= 0) return KeyEventResult.handled;

    final current = widget.playerState.position.inMilliseconds;
    final delta = key == LogicalKeyboardKey.arrowRight
        ? _seekStepMs
        : -_seekStepMs;
    final next = (current + delta).clamp(0, duration.inMilliseconds).toDouble();
    widget.onSeek(next / duration.inMilliseconds);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isLight = theme.brightness == Brightness.light;
    final loc = AppLocalizations.of(context)!;
    final accent = widget.themeColor ?? colorScheme.primary;
    final hasDuration = widget.playerState.duration.inMilliseconds > 0;
    final isDragging = _dragProgress != null;
    final rawProgress = isDragging
        ? _dragProgress!
        : widget.playerState.progress;
    final displayProgress = rawProgress.clamp(0.0, 1.0);
    final previewProgress = hasDuration
        ? (_dragProgress ?? _hoverProgress)
        : null;
    final screenWidth = MediaQuery.of(context).size.width;
    final isSmall = screenWidth < _compactBreakpoint;
    // 横向空间不够时先舍弃装饰性内容，保证中间播放键和右侧进度/收藏/队列
    // 始终完整可见（否则 Row 会溢出画出一条黑条）。
    final showPill = !isSmall && screenWidth >= _pillMinWidth;
    final showInlineVolume = !isSmall && screenWidth >= _inlineVolumeMinWidth;

    if (showInlineVolume && (_volumeOverlay.isShowing || _volumeOpen)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _hideVolumeOverlay();
      });
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        isSmall ? 12 : 24,
        0,
        isSmall ? 12 : 24,
        isSmall ? 12 : 16,
      ),
      child: MouseRegion(
        cursor: _hoverProgress != null && hasDuration
            ? SystemMouseCursors.click
            : MouseCursor.defer,
        onHover: (event) => _handleHover(event.position),
        onExit: (_) {
          if (_hoverProgress != null) {
            setState(() => _hoverProgress = null);
          }
        },
        child: Container(
          key: _barKey,
          height: isSmall ? 56 : 64,
          decoration: BoxDecoration(
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isLight ? 0.18 : 0.4),
                blurRadius: isLight ? 20 : 30,
                offset: const Offset(0, -4),
              ),
            ],
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final barWidth = constraints.maxWidth;
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  // Background + progress fill layer (handles seek only on bar
                  // area; taps near buttons are ignored to prevent accidental
                  // seeks, and horizontal drags preview until release).
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: (d) => _handleTapSeek(d.globalPosition),
                      onHorizontalDragStart: (d) =>
                          _handleDragUpdate(d.globalPosition),
                      onHorizontalDragUpdate: (d) =>
                          _handleDragUpdate(d.globalPosition),
                      onHorizontalDragEnd: (_) => _handleDragEnd(),
                      onHorizontalDragCancel: _handleDragCancel,
                      child: Container(
                        decoration: BoxDecoration(
                          color: _dockSurface.withValues(
                            alpha: isLight ? 0.94 : 0.88,
                          ),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: Stack(
                            children: [
                              Align(
                                alignment: Alignment.centerLeft,
                                child: FractionallySizedBox(
                                  widthFactor: displayProgress,
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: accent.withValues(
                                        alpha: isDragging ? 0.55 : 0.45,
                                      ),
                                      border: Border(
                                        right: BorderSide(
                                          color: accent.withValues(
                                            alpha: isDragging ? 1.0 : 0.9,
                                          ),
                                          width: isDragging ? 3 : 2,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (_hoverProgress != null &&
                                  !isDragging &&
                                  hasDuration)
                                Positioned(
                                  left: (_hoverProgress! * barWidth).clamp(
                                    0.0,
                                    (barWidth - 1.5).clamp(0.0, barWidth),
                                  ),
                                  top: 0,
                                  bottom: 0,
                                  child: IgnorePointer(
                                    child: Container(
                                      width: 1.5,
                                      color: Colors.white.withValues(
                                        alpha: 0.6,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Border
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: isDragging
                                ? accent.withValues(alpha: 0.6)
                                : isLight
                                ? colorScheme.outlineVariant
                                : Colors.white.withValues(alpha: 0.12),
                            width: isDragging ? 1.0 : 0.5,
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Floating hover / drag timestamp preview pill above the bar
                  if (previewProgress != null && barWidth > 0)
                    _buildPreviewPill(
                      progress: previewProgress,
                      barWidth: barWidth,
                      accent: accent,
                      isDragging: isDragging,
                    ),
                  // Controls
                  Positioned.fill(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: isSmall ? 12 : 16,
                      ),
                      child: showPill
                          ? Stack(
                              alignment: Alignment.center,
                              children: [
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: _buildPillBadge(accent, loc),
                                ),
                                _buildCenterControls(accent, isSmall: false),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: _buildRightSection(
                                    accent,
                                    showInlineVolume: showInlineVolume,
                                    previewProgress: _dragProgress,
                                  ),
                                ),
                              ],
                            )
                          : Row(
                              children: [
                                _buildCenterControls(accent, isSmall: isSmall),
                                const Spacer(),
                                // 右侧（时间/音量/收藏/队列）不参与弹性分配：
                                // 让它按自身完整宽度布局并贴住右边缘。
                                _buildRightSection(
                                  accent,
                                  showInlineVolume: showInlineVolume,
                                  previewProgress: _dragProgress,
                                ),
                              ],
                            ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewPill({
    required double progress,
    required double barWidth,
    required Color accent,
    required bool isDragging,
  }) {
    final durationMs = widget.playerState.duration.inMilliseconds;
    final previewDuration = Duration(
      milliseconds: (durationMs * progress).round(),
    );
    final label = _formatDuration(previewDuration);
    final rawLeft = progress * barWidth - _previewPillHalfWidth;
    final maxLeft = (barWidth - _previewPillHalfWidth * 2).clamp(0.0, barWidth);
    final left = rawLeft.clamp(0.0, maxLeft);

    return Positioned(
      left: left,
      top: -28,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: _dockSurface.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isDragging
                  ? accent.withValues(alpha: 0.85)
                  : Colors.white.withValues(alpha: 0.2),
              width: 0.8,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontFamily: 'monospace',
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPillBadge(Color accent, AppLocalizations loc) {
    final coverProvider =
        widget.track != null && widget.track!.coverArt.isNotEmpty
        ? coverImageProvider(context, widget.track!.coverArt)
        : null;
    final pillIsDark =
        ThemeData.estimateBrightnessForColor(accent) == Brightness.dark;
    final pillFg = pillIsDark ? Colors.white : const Color(0xFF111827);
    final pillSubFg = pillFg.withValues(alpha: 0.78);

    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.3), width: 0.5),
        boxShadow: [
          BoxShadow(color: accent.withValues(alpha: 0.3), blurRadius: 8),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (coverProvider != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image(
                image: coverProvider,
                width: 30,
                height: 30,
                fit: BoxFit.cover,
                errorBuilder: (ctx, err, st) => Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Icon(
                    Icons.music_note,
                    color: Colors.white54,
                    size: 16,
                  ),
                ),
              ),
            )
          else
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Icon(
                Icons.music_note,
                color: Colors.white54,
                size: 16,
              ),
            ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.track?.title ?? loc.noTrack,
                  style: TextStyle(
                    color: pillFg,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  widget.track?.artist ?? '',
                  style: TextStyle(color: pillSubFg, fontSize: 9),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );

    if (widget.onTrackTap == null) {
      return IgnorePointer(child: badge);
    }
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTrackTap,
        child: badge,
      ),
    );
  }

  Widget _buildCenterControls(Color accent, {bool isSmall = false}) {
    return Row(
      key: _centerControlsKey,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!isSmall) ...[
          _DockIconButton(
            icon: Icons.shuffle,
            size: 14,
            color: widget.playerState.isShuffle ? accent : Colors.white54,
            onTap: () => widget.playerState.toggleShuffle(),
          ),
          const SizedBox(width: 16),
        ],
        _DockIconButton(
          icon: Icons.skip_previous_rounded,
          size: isSmall ? 18 : 22,
          color: Colors.white70,
          onTap: widget.onPrevious,
        ),
        SizedBox(width: isSmall ? 8 : 12),
        _FocusRing(
          radius: 24,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              focusNode: widget.playFocusNode,
              onTap: widget.onPlayPause,
              borderRadius: BorderRadius.circular(24),
              // 白色圆钮正好填满 InkWell 时，描边会压在圆边上。留 3px 让
              // 焦点环落在按钮外侧的深色底上，才看得出是焦点。
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Container(
                  width: isSmall ? 34 : 40,
                  height: isSmall ? 34 : 40,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white,
                    boxShadow: [
                      BoxShadow(color: Colors.black26, blurRadius: 8),
                    ],
                  ),
                  child: Icon(
                    widget.playerState.isPlaying
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: isSmall ? 18 : 22,
                    color: Colors.black,
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(width: isSmall ? 8 : 12),
        _DockIconButton(
          icon: Icons.skip_next_rounded,
          size: isSmall ? 18 : 22,
          color: Colors.white70,
          onTap: widget.onNext,
        ),
        if (!isSmall) ...[
          const SizedBox(width: 16),
          _DockIconButton(
            icon: widget.playerState.isRepeatOne
                ? Icons.repeat_one
                : Icons.repeat,
            size: 14,
            color: widget.playerState.isRepeat ? accent : Colors.white54,
            onTap: () => widget.playerState.toggleRepeat(),
          ),
        ],
      ],
    );
  }

  Widget _buildRightSection(
    Color accent, {
    bool showInlineVolume = true,
    double? previewProgress,
  }) {
    final volumeIcon = widget.playerState.volume > 0.5
        ? Icons.volume_up_rounded
        : widget.playerState.volume > 0
        ? Icons.volume_down_rounded
        : Icons.volume_off_rounded;
    final positionText = previewProgress != null
        ? _formatDuration(
            Duration(
              milliseconds:
                  (widget.playerState.duration.inMilliseconds * previewProgress)
                      .round(),
            ),
          )
        : widget.playerState.formattedPosition;

    return Row(
      key: _rightSectionKey,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Time：触摸时只是显示，遥控器上聚焦后左右键就是进度条。
        Focus(
          onFocusChange: (focused) {
            if (focused == _seekFocused) return;
            setState(() => _seekFocused = focused);
          },
          onKeyEvent: _handleSeekKeys,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '$positionText/${widget.playerState.formattedDuration}',
                  style: TextStyle(
                    color: previewProgress != null ? accent : Colors.white70,
                    fontSize: 11,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              // 描边叠在最上层且不参与布局，进度条拿到焦点时才看得见。
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: _seekFocused ? Colors.white : Colors.transparent,
                        width: 1.5,
                      ),
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (showInlineVolume) ...[
          const SizedBox(width: 12),
          Icon(volumeIcon, size: 14, color: Colors.white54),
          SizedBox(
            width: 50,
            child: SliderTheme(
              data: SliderThemeData(
                trackHeight: 2,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                overlayColor: Colors.white.withValues(alpha: 0.1),
                activeTrackColor: Colors.white70,
                inactiveTrackColor: Colors.white.withValues(alpha: 0.2),
                thumbColor: Colors.white,
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: Slider(
                value: widget.playerState.volume,
                onChanged: widget.onVolumeChanged,
                min: 0,
                max: 1,
              ),
            ),
          ),
        ],
        if (!showInlineVolume) _buildVolumeToggle(volumeIcon),
        // Heart
        if (widget.onFavoriteToggle != null)
          _FocusRing(
            radius: 6,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: widget.onFavoriteToggle,
                borderRadius: BorderRadius.circular(6),
                child: Icon(
                  widget.playerState.isFavorite
                      ? Icons.favorite
                      : Icons.favorite_border,
                  size: 14,
                  color: widget.playerState.isFavorite
                      ? const Color(0xFFF43F5E)
                      : Colors.white54,
                ),
              ),
            ),
          ),
        const SizedBox(width: 10),
        // Playlist toggle
        if (widget.onPlaylistToggle != null)
          _FocusRing(
            radius: 6,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: widget.onPlaylistToggle,
                focusNode: widget.playlistToggleFocusNode,
                borderRadius: BorderRadius.circular(6),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      widget.playlistIcon ?? Icons.queue_music_rounded,
                      size: 16,
                      color: Colors.white54,
                    ),
                    if (widget.playerState.hasQueue)
                      Positioned(
                        top: -3,
                        right: -3,
                        child: Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: accent,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildVolumeToggle(IconData volumeIcon) {
    return PopScope(
      canPop: !_volumeOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _volumeOpen) _hideVolumeOverlay();
      },
      child: OverlayPortal(
        controller: _volumeOverlay,
        overlayChildBuilder: (overlayContext) {
          return Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _hideVolumeOverlay,
                ),
              ),
              CompositedTransformFollower(
                link: _volumeLink,
                showWhenUnlinked: false,
                targetAnchor: Alignment.topCenter,
                followerAnchor: Alignment.bottomCenter,
                offset: const Offset(0, -10),
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape):
                        _hideVolumeOverlay,
                  },
                  child: Focus(
                    autofocus: true,
                    child: Material(
                      color: Colors.transparent,
                      child: Container(
                        width: 44,
                        height: 144,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          color: _dockSurface.withValues(alpha: 0.96),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.16),
                            width: 0.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.45),
                              blurRadius: 16,
                            ),
                          ],
                        ),
                        child: RotatedBox(
                          quarterTurns: -1,
                          child: SliderTheme(
                            data: SliderThemeData(
                              trackHeight: 3,
                              thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 6,
                              ),
                              overlayColor: Colors.white.withValues(
                                alpha: 0.12,
                              ),
                              activeTrackColor: Colors.white,
                              inactiveTrackColor: Colors.white.withValues(
                                alpha: 0.2,
                              ),
                              thumbColor: Colors.white,
                              overlayShape: const RoundSliderOverlayShape(
                                overlayRadius: 14,
                              ),
                            ),
                            child: Slider(
                              value: widget.playerState.volume,
                              onChanged: widget.onVolumeChanged,
                              min: 0,
                              max: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
        child: CompositedTransformTarget(
          link: _volumeLink,
          child: _FocusRing(
            radius: 6,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                focusNode: _volumeButtonFocusNode,
                onTap: _toggleVolumeOverlay,
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: Center(
                    child: Icon(volumeIcon, size: 14, color: Colors.white54),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  double? _progressForGlobal(Offset globalPosition) {
    final renderBox = _barKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null || renderBox.size.width <= 0) return null;

    final localPos = renderBox.globalToLocal(globalPosition);
    return (localPos.dx / renderBox.size.width).clamp(0.0, 1.0);
  }

  bool _isInControlSafeZone(Offset globalPosition) {
    for (final key in [_centerControlsKey, _rightSectionKey]) {
      final box = key.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) continue;
      final topLeft = box.localToGlobal(Offset.zero);
      final paddedRect = Rect.fromLTWH(
        topLeft.dx - _controlSafePadding,
        topLeft.dy - _controlSafePadding,
        box.size.width + _controlSafePadding * 2,
        box.size.height + _controlSafePadding * 2,
      );
      if (paddedRect.contains(globalPosition)) return true;
    }
    return false;
  }

  void _handleHover(Offset globalPosition) {
    if (widget.playerState.duration.inMilliseconds <= 0 ||
        _isInControlSafeZone(globalPosition)) {
      if (_hoverProgress != null) {
        setState(() => _hoverProgress = null);
      }
      return;
    }
    final progress = _progressForGlobal(globalPosition);
    if (progress != _hoverProgress) {
      setState(() => _hoverProgress = progress);
    }
  }

  void _handleTapSeek(Offset globalPosition) {
    if (widget.playerState.duration.inMilliseconds <= 0) return;
    if (_isInControlSafeZone(globalPosition)) return;
    final progress = _progressForGlobal(globalPosition);
    if (progress != null) widget.onSeek(progress);
  }

  void _handleDragUpdate(Offset globalPosition) {
    if (widget.playerState.duration.inMilliseconds <= 0) return;
    final progress = _progressForGlobal(globalPosition);
    if (progress != null && progress != _dragProgress) {
      setState(() => _dragProgress = progress);
    }
  }

  void _handleDragEnd() {
    final progress = _dragProgress;
    if (progress == null) return;
    setState(() => _dragProgress = null);
    widget.onSeek(progress);
  }

  void _handleDragCancel() {
    if (_dragProgress == null) return;
    setState(() => _dragProgress = null);
  }

  String _formatDuration(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }
}

class _DockIconButton extends StatelessWidget {
  final IconData icon;
  final double size;
  final Color color;
  final VoidCallback onTap;

  const _DockIconButton({
    required this.icon,
    required this.size,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return _FocusRing(
      radius: 16,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(icon, size: size, color: color),
          ),
        ),
      ),
    );
  }
}

/// 遥控器焦点描边。
///
/// 这层只负责"看得见"：`canRequestFocus: false` 让它退出焦点遍历，真正的
/// 焦点仍然落在子控件的 FocusNode 上，方向键和回车照常工作（`onFocusChange`
/// 监听的是 `hasFocus`，子节点拿到焦点时它也会亮）。
///
/// 描边用 `Positioned.fill` 叠在子节点上方，不参与布局，所以加上它不会
/// 让紧凑的 dock 撑出溢出。深色背景上 Material 自带的 focusColor 太淡，
/// 这里固定用白色以保证在播放页和浅色主题下都看得见。
class _FocusRing extends StatefulWidget {
  const _FocusRing({required this.child, this.radius = 12});

  final Widget child;
  final double radius;

  @override
  State<_FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<_FocusRing> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onFocusChange: (hasFocus) {
        if (hasFocus == _focused) return;
        setState(() => _focused = hasFocus);
      },
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: _focused ? Colors.white : Colors.transparent,
                    width: 1.5,
                  ),
                  borderRadius: BorderRadius.circular(widget.radius),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
