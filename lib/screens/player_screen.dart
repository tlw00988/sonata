import 'dart:math' as math;
import 'dart:ui' show ImageFilter;
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import '../player/player.dart';
import '../tv/tv.dart';
import '../widgets/widgets.dart';
import '../models/models.dart';
import '../api/api.dart';
import '../l10n/app_localizations.dart';

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with TickerProviderStateMixin {
  late AnimationController _floatController;
  late Animation<double> _floatAnimation;
  late AnimationController _glowController;
  late AnimationController _orbitController;
  late Animation<double> _glowAnimation;
  late AnimationController _drawerController;
  late Animation<Offset> _drawerSlideAnimation;
  late Animation<Offset> _bottomSheetSlideAnimation;
  late Animation<double> _backdropOpacityAnimation;
  bool _showTranslations = true;
  bool _layerDockVisible = false;

  /// 队列抽屉是否展开。遥控器返回键要先关抽屉、再走系统返回，所以这个
  /// 状态必须是普通的字段，PopScope 的 canPop 才能在正确的时机读到。
  bool _drawerOpen = false;
  String? _lastShownError;

  /// 打开抽屉后把焦点送到关闭按钮，否则焦点会留在被遮罩盖住的 dock 上，
  /// 方向键看起来"没反应"。关闭时再把焦点还给 dock 上的队列按钮。
  final FocusNode _drawerCloseNode = FocusNode(debugLabel: 'queue-close');
  final FocusNode _playlistToggleNode = FocusNode(debugLabel: 'queue-toggle');

  /// 控件模式的落点：按确定键进入控件模式时焦点先落到这里。
  final FocusNode _playFocusNode = FocusNode(debugLabel: 'play');

  final PageController _narrowPageController = PageController();
  int _narrowPageIndex = 0;

  TvInputController? _tv;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 注册播放页这一部分按键语义。回调里用到 PlayerController 时才去读
    // Provider —— 挂载阶段就 read 会让它提前实例化。
    _tv = context.read<TvInputController>()
      ..toggleQueue = _toggleQueue
      ..focusPlayButton = _playFocusNode.requestFocus
      ..togglePlayPause = _togglePlayPause
      ..play = _play
      ..pause = _pause
      ..playPrevious = _playPrevious
      ..playNext = _playNext
      ..seekBy = _seekBy;
  }

  void _togglePlayPause() {
    _handlePlayPause(context, context.read<PlayerState>());
  }

  void _play() {
    context.read<PlayerController>().play();
  }

  void _pause() {
    context.read<PlayerController>().pause();
  }

  void _toggleQueue() => _drawerOpen ? _closeDrawer() : _openDrawer();

  void _playPrevious() {
    context.read<PlayerController>().playPrevious();
  }

  void _playNext() {
    context.read<PlayerController>().playNext();
  }

  /// 播放模式下 ←/→ 的快进快退。没拿到总时长就不动，避免 seek 到乱值。
  void _seekBy(int deltaMs) {
    final playerState = context.read<PlayerState>();
    final total = playerState.duration.inMilliseconds;
    if (total <= 0) return;
    final position = playerState.position.inMilliseconds;
    final next = (position + deltaMs).clamp(0, total).toInt();
    context.read<PlayerController>().seek(Duration(milliseconds: next));
  }

  @override
  void initState() {
    super.initState();
    _floatController = AnimationController(
      duration: const Duration(seconds: 6),
      vsync: this,
    )..repeat(reverse: true);
    _floatAnimation = Tween<double>(begin: 0, end: -8).animate(
      CurvedAnimation(parent: _floatController, curve: Curves.easeInOut),
    );

    _glowController = AnimationController(
      duration: const Duration(seconds: 4),
      vsync: this,
    )..repeat(reverse: true);
    _glowAnimation = Tween<double>(begin: 0.55, end: 0.9).animate(
      CurvedAnimation(parent: _glowController, curve: Curves.easeInOut),
    );

    _orbitController = AnimationController(
      duration: const Duration(seconds: 22),
      vsync: this,
    );

    _drawerController = AnimationController(
      duration: const Duration(milliseconds: 320),
      vsync: this,
    );
    _drawerSlideAnimation =
        Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _drawerController,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ),
        );
    _bottomSheetSlideAnimation =
        Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _drawerController,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ),
        );
    _backdropOpacityAnimation = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _drawerController, curve: Curves.easeOut),
    );
  }

  @override
  void dispose() {
    _tv?.toggleQueue = null;
    _tv?.focusPlayButton = null;
    _tv?.togglePlayPause = null;
    _tv?.play = null;
    _tv?.pause = null;
    _tv?.playPrevious = null;
    _tv?.playNext = null;
    _tv?.seekBy = null;
    _tv?.setQueueOpen(false);
    _tv = null;
    _narrowPageController.dispose();
    _floatController.dispose();
    _glowController.dispose();
    _orbitController.dispose();
    _drawerController.dispose();
    _drawerCloseNode.dispose();
    _playlistToggleNode.dispose();
    _playFocusNode.dispose();
    super.dispose();
  }

  void _openDrawer() {
    if (_drawerOpen) return;
    _tv?.setQueueOpen(true);
    setState(() {
      _drawerOpen = true;
      _drawerController.forward();
    });
    // 抽屉要等这一帧重建完才挂上焦点节点。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_drawerOpen) return;
      _drawerCloseNode.requestFocus();
    });
  }

  void _closeDrawer() {
    if (!_drawerOpen) return;
    _tv?.setQueueOpen(false);
    setState(() {
      _drawerOpen = false;
      _drawerController.reverse();
    });
    if (_playlistToggleNode.canRequestFocus) {
      _playlistToggleNode.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<PlayerState>(
      builder: (context, playerState, child) {
        final colorScheme = Theme.of(context).colorScheme;
        final themeColor = playerState.themeColor ?? colorScheme.primary;
        final track = playerState.currentTrack;
        final screenWidth = MediaQuery.of(context).size.width;
        final isWide = screenWidth > 900;
        final error = playerState.error;
        if (error == null) {
          _lastShownError = null;
        } else if (error != _lastShownError) {
          _lastShownError = error;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: Text(error),
                  behavior: SnackBarBehavior.floating,
                ),
              );
          });
        }

        return Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            children: [
              // Ambient background
              _buildAmbientBackground(playerState, themeColor, track),

              // Main content
              SafeArea(
                child: Column(
                  children: [
                    // Header
                    _buildHeader(context, playerState, themeColor, track),

                    // Main area: lyrics (left) + album art (right)
                    Expanded(
                      child: isWide
                          ? _buildWideLayout(
                              context,
                              playerState,
                              themeColor,
                              track,
                            )
                          : _buildNarrowLayout(
                              context,
                              playerState,
                              themeColor,
                              track,
                            ),
                    ),

                    // Fused bottom dock
                    _buildFusedDock(context, playerState, themeColor, track),
                  ],
                ),
              ),

              // Playlist drawer overlay
              PopScope(
                // 遥控器返回键：抽屉开着时先关抽屉（canPop=false 不会走系统
                // 返回），抽屉关着时返回键照常工作（退出/上一层）。
                canPop: !_drawerOpen,
                onPopInvokedWithResult: (didPop, _) {
                  if (!didPop) _closeDrawer();
                },
                child: _buildPlaylistDrawer(context, playerState, themeColor),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildOrb({
    required double size,
    required Color color,
    required double alpha,
    required Offset offset,
    required double scale,
  }) {
    return Transform.translate(
      offset: offset,
      child: Transform.scale(
        scale: scale,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [
                color.withValues(alpha: alpha),
                color.withValues(alpha: 0.0),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAmbientBackground(
    PlayerState playerState,
    Color themeColor,
    Track? track,
  ) {
    final isPlaying = playerState.isPlaying;
    if (isPlaying && !_orbitController.isAnimating) {
      _orbitController.repeat();
    } else if (!isPlaying && _orbitController.isAnimating) {
      _orbitController.stop(canceled: false);
    }

    final coverKey = track?.coverArt ?? '';
    final coverProvider = coverKey.isNotEmpty
        ? coverImageProvider(context, coverKey)
        : null;

    final hsl = HSLColor.fromColor(themeColor);
    final warmAccent = hsl
        .withHue((hsl.hue + 28) % 360)
        .withSaturation((hsl.saturation * 1.1).clamp(0.25, 0.85))
        .toColor();
    final coolAccent = hsl
        .withHue((hsl.hue + 332) % 360)
        .withSaturation((hsl.saturation * 1.05).clamp(0.25, 0.85))
        .toColor();

    return Positioned.fill(
      child: ClipRect(
        child: Stack(
          children: [
            // Base deep tint so empty covers never flash flat black.
            Positioned.fill(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 600),
                color: Color.lerp(Colors.black, themeColor, 0.14),
              ),
            ),
            // Blurred fluid cover background with smooth crossfade on track change.
            Positioned.fill(
              child: RepaintBoundary(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 650),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  child: coverProvider == null
                      ? const SizedBox.expand(key: ValueKey('empty-cover'))
                      : Transform.scale(
                          key: ValueKey(coverKey),
                          scale: 1.18,
                          child: ImageFiltered(
                            imageFilter: ImageFilter.blur(
                              sigmaX: 48,
                              sigmaY: 48,
                            ),
                            child: Image(
                              image: coverProvider,
                              fit: BoxFit.cover,
                              alignment: Alignment.center,
                              filterQuality: FilterQuality.low,
                              errorBuilder: (ctx, err, st) => const SizedBox(),
                            ),
                          ),
                        ),
                ),
              ),
            ),
            // Lighter translucent wash so the blurred cover colors breathe through.
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    radius: 1.15,
                    colors: [
                      Colors.black.withValues(alpha: isPlaying ? 0.36 : 0.48),
                      Colors.black.withValues(alpha: isPlaying ? 0.62 : 0.72),
                    ],
                  ),
                ),
              ),
            ),
            // Drifting orbital glow orbs breathing gently with playback state.
            Positioned.fill(
              child: RepaintBoundary(
                child: AnimatedBuilder(
                  animation: Listenable.merge([
                    _glowAnimation,
                    _orbitController,
                  ]),
                  builder: (context, _) {
                    final angle = _orbitController.value * 2 * math.pi;
                    final glow = isPlaying ? _glowAnimation.value : 0.5;
                    final breathe = isPlaying ? (0.94 + 0.1 * glow) : 0.9;
                    final size = MediaQuery.sizeOf(context);
                    final rx = (size.width * 0.14).clamp(60.0, 180.0);
                    final ry = (size.height * 0.12).clamp(48.0, 140.0);

                    return Stack(
                      children: [
                        Align(
                          alignment: Alignment.topLeft,
                          child: _buildOrb(
                            size: 640,
                            color: themeColor,
                            alpha: 0.44 * glow,
                            offset: Offset(
                              -140 + math.cos(angle) * rx,
                              -140 + math.sin(angle) * ry,
                            ),
                            scale: breathe,
                          ),
                        ),
                        Align(
                          alignment: Alignment.bottomRight,
                          child: _buildOrb(
                            size: 660,
                            color: warmAccent,
                            alpha: 0.34 * glow,
                            offset: Offset(
                              140 + math.cos(angle + math.pi * 0.75) * rx,
                              120 + math.sin(angle + math.pi * 0.75) * ry,
                            ),
                            scale: 1.0 + (breathe - 0.9) * 0.8,
                          ),
                        ),
                        Align(
                          alignment: Alignment.center,
                          child: _buildOrb(
                            size: 560,
                            color: coolAccent,
                            alpha: 0.24 * glow,
                            offset: Offset(
                              math.sin(angle + math.pi * 1.4) * rx * 0.9,
                              math.cos(angle + math.pi * 1.4) * ry * 0.8,
                            ),
                            scale: breathe * 0.96,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
            // Subtle top/bottom vignette keeping header & fused dock legible.
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.56),
                      Colors.black.withValues(alpha: 0.16),
                      Colors.black.withValues(alpha: 0.56),
                    ],
                    stops: const [0.0, 0.45, 1.0],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    PlayerState playerState,
    Color themeColor,
    Track? track,
  ) {
    final isSmall = MediaQuery.of(context).size.width < 500;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: isSmall ? 16 : 24, vertical: 8),
      child: Row(
        children: [
          // Status dot
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: themeColor,
              boxShadow: [
                BoxShadow(
                  color: themeColor.withValues(alpha: 0.5),
                  blurRadius: 6,
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          // Track info text (always on dark stage background). On wide
          // layouts title/artist already appear under the cover and in the
          // dock pill, so show the album name here to avoid triple repetition.
          Expanded(
            child: Text(
              track == null
                  ? AppLocalizations.of(context)!.noTrackPlaying
                  : (isSmall || track.album.isEmpty)
                  ? '${track.artist} - ${track.title}'
                  : track.album,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.72),
                fontSize: isSmall ? 11 : 12,
                fontWeight: FontWeight.w400,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (isSmall) ...[
            const SizedBox(width: 8),
            _HeaderIconButton(
              icon: Icons.shuffle,
              active: playerState.isShuffle,
              activeColor: themeColor,
              onTap: playerState.toggleShuffle,
            ),
            const SizedBox(width: 4),
            _HeaderIconButton(
              icon: playerState.isRepeatOne ? Icons.repeat_one : Icons.repeat,
              active: playerState.isRepeat,
              activeColor: themeColor,
              onTap: playerState.toggleRepeat,
            ),
          ],
          if (!kIsWeb && (Platform.isLinux || Platform.isWindows)) ...[
            const SizedBox(width: 8),
            _HeaderIconButton(
              icon: Icons.picture_in_picture_alt_rounded,
              active: _layerDockVisible,
              activeColor: themeColor,
              onTap: () async {
                final visible = await context
                    .read<PlayerController>()
                    .toggleLayerDock();
                if (!mounted) return;
                setState(() => _layerDockVisible = visible);
              },
            ),
          ],
          const SizedBox(width: 8),
          if (playerState.lyrics != null && playerState.lyrics!.isNotEmpty) ...[
            _PillButton(
              label: '−0.5',
              active: false,
              activeColor: themeColor,
              onTap: () => context.read<PlayerController>().adjustLyricsOffset(
                const Duration(milliseconds: -500),
              ),
            ),
            if (playerState.lyricsOffset != Duration.zero) ...[
              const SizedBox(width: 4),
              _PillButton(
                label:
                    '${playerState.lyricsOffset.inMilliseconds > 0 ? '+' : ''}${(playerState.lyricsOffset.inMilliseconds / 1000).toStringAsFixed(1)}s',
                active: true,
                activeColor: themeColor,
                onTap: () =>
                    context.read<PlayerController>().resetLyricsOffset(),
              ),
            ],
            const SizedBox(width: 4),
            _PillButton(
              label: '+0.5',
              active: false,
              activeColor: themeColor,
              onTap: () => context.read<PlayerController>().adjustLyricsOffset(
                const Duration(milliseconds: 500),
              ),
            ),
            const SizedBox(width: 8),
          ],
          // Translation toggle
          _PillButton(
            label: _showTranslations ? '文/A' : 'A',
            themeColor: themeColor,
            onTap: () => setState(() => _showTranslations = !_showTranslations),
          ),
        ],
      ),
    );
  }

  Widget _buildWideLayout(
    BuildContext context,
    PlayerState playerState,
    Color themeColor,
    Track? track,
  ) {
    return Row(
      children: [
        // Left: Lyrics panel (~58%)
        Expanded(
          flex: 7,
          child: _buildLyricsPanel(context, playerState, themeColor),
        ),
        // Right: Album art + metadata (~42%)
        Expanded(
          flex: 5,
          child: _buildAlbumPanel(context, playerState, themeColor, track),
        ),
      ],
    );
  }

  Widget _buildNarrowLayout(
    BuildContext context,
    PlayerState playerState,
    Color themeColor,
    Track? track,
  ) {
    final isSmall = MediaQuery.of(context).size.width < 500;

    return Column(
      children: [
        Expanded(
          child: PageView(
            controller: _narrowPageController,
            onPageChanged: (index) {
              if (_narrowPageIndex == index) return;
              setState(() => _narrowPageIndex = index);
            },
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final maxArt = math.min(
                    constraints.maxWidth - (isSmall ? 48 : 80),
                    constraints.maxHeight - (isSmall ? 110 : 140),
                  );
                  final artSize = maxArt.clamp(140.0, 360.0);
                  return Center(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: isSmall ? 20 : 32,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildAlbumArt(
                            context,
                            playerState,
                            themeColor,
                            track,
                            size: artSize,
                          ),
                          SizedBox(height: isSmall ? 16 : 24),
                          _buildTrackMetadata(
                            context,
                            themeColor,
                            track,
                            compact: isSmall,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              _buildLyricsPanel(
                context,
                playerState,
                themeColor,
                compact: isSmall,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(2, (index) {
              final active = _narrowPageIndex == index;
              return GestureDetector(
                onTap: () => _narrowPageController.animateToPage(
                  index,
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                ),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: active ? 18 : 6,
                  height: 6,
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  decoration: BoxDecoration(
                    color: active
                        ? themeColor
                        : Colors.white.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              );
            }),
          ),
        ),
      ],
    );
  }

  Widget _buildLyricsPanel(
    BuildContext context,
    PlayerState playerState,
    Color themeColor, {
    bool compact = false,
  }) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 40),
      child: CenteredSyncedLyrics(
        lyrics: playerState.lyrics,
        currentPosition: playerState.effectiveLyricsPosition,
        themeColor: themeColor,
        showTranslations: _showTranslations,
        onSeek: (position) => context.read<PlayerController>().seek(position),
      ),
    );
  }

  Widget _buildAlbumPanel(
    BuildContext context,
    PlayerState playerState,
    Color themeColor,
    Track? track,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxArt = math.min(
          constraints.maxWidth - 80,
          constraints.maxHeight - 150,
        );
        final artSize = maxArt.clamp(180.0, 380.0);
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 16),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _buildAlbumArt(
                  context,
                  playerState,
                  themeColor,
                  track,
                  size: artSize,
                ),
                const SizedBox(height: 24),
                _buildTrackMetadata(context, themeColor, track),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildAlbumArt(
    BuildContext context,
    PlayerState playerState,
    Color themeColor,
    Track? track, {
    double size = 380,
  }) {
    return AnimatedBuilder(
      animation: _floatAnimation,
      builder: (context, child) {
        return Transform.translate(
          offset: Offset(0, _floatAnimation.value),
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: themeColor.withValues(alpha: 0.65),
                  blurRadius: 60,
                  spreadRadius: -10,
                  offset: const Offset(0, 20),
                ),
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.4),
                  blurRadius: 20,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: AlbumArtWithTheme(
                imageUrl: track?.coverArt,
                size: size,
                borderRadius: BorderRadius.circular(16),
                onColorExtracted: (color) {
                  if (color != null && mounted) {
                    context.read<PlayerController>().updateThemeColor(color);
                  }
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTrackMetadata(
    BuildContext context,
    Color themeColor,
    Track? track, {
    bool compact = false,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          track?.title ?? AppLocalizations.of(context)!.noTrack,
          style: TextStyle(
            color: Colors.white,
            fontSize: compact ? 18 : 26,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
            height: 1.2,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
        SizedBox(height: compact ? 4 : 8),
        Text(
          track?.artist ?? AppLocalizations.of(context)!.unknownArtist,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.72),
            fontSize: compact ? 13 : 15,
            fontWeight: FontWeight.w500,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _buildFusedDock(
    BuildContext context,
    PlayerState playerState,
    Color themeColor,
    Track? track,
  ) {
    return FusedControlDock(
      playerState: playerState,
      themeColor: themeColor,
      track: track,
      showTranslations: _showTranslations,
      onPlayPause: () => _handlePlayPause(context, playerState),
      onPrevious: () => context.read<PlayerController>().playPrevious(),
      onNext: () => context.read<PlayerController>().playNext(),
      onVolumeChanged: (v) => context.read<PlayerController>().setVolume(v),
      onSeek: (progress) {
        final pos = Duration(
          milliseconds: (playerState.duration.inMilliseconds * progress)
              .round(),
        );
        context.read<PlayerController>().seek(pos);
      },
      onFavoriteToggle: track != null
          ? () => context.read<PlayerController>().toggleFavorite(track)
          : null,
      onPlaylistToggle: _drawerOpen ? _closeDrawer : _openDrawer,
      playlistToggleFocusNode: _playlistToggleNode,
      playFocusNode: _playFocusNode,
      onToggleTranslations: () =>
          setState(() => _showTranslations = !_showTranslations),
    );
  }

  void _handlePlayPause(BuildContext context, PlayerState playerState) {
    final controller = context.read<PlayerController>();
    if (playerState.isPlaying) {
      controller.pause();
    } else {
      controller.play();
    }
  }

  Widget _buildPlaylistDrawer(
    BuildContext context,
    PlayerState playerState,
    Color themeColor,
  ) {
    final screenWidth = MediaQuery.of(context).size.width;
    final isNarrow = screenWidth < 600;

    return AnimatedBuilder(
      animation: _drawerController,
      builder: (context, _) {
        if (_drawerController.isDismissed) return const SizedBox.shrink();

        final drawerTheme = ThemeData.dark(useMaterial3: true).copyWith(
          colorScheme: ColorScheme.fromSeed(
            seedColor: themeColor,
            brightness: Brightness.dark,
          ),
        );
        return Theme(
          data: drawerTheme,
          child: isNarrow
              ? _buildBottomSheet(context, playerState)
              : _buildSideDrawer(context, playerState),
        );
      },
    );
  }

  Widget _buildBottomSheet(BuildContext context, PlayerState playerState) {
    return Stack(
      children: [
        GestureDetector(
          onTap: _closeDrawer,
          child: Opacity(
            opacity: _backdropOpacityAnimation.value,
            child: Container(color: Colors.black54),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SlideTransition(
            position: _bottomSheetSlideAnimation,
            child: Container(
              height: MediaQuery.of(context).size.height * 0.55,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.5),
                    blurRadius: 40,
                    offset: const Offset(0, -10),
                  ),
                ],
              ),
              child: Column(
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(top: 12, bottom: 4),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            AppLocalizations.of(
                              context,
                            )!.upNextCount(playerState.queue.length),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (playerState.hasQueue)
                          IconButton(
                            icon: const Icon(
                              Icons.clear_all,
                              color: Colors.white54,
                              size: 20,
                            ),
                            tooltip: AppLocalizations.of(context)!.clearQueue,
                            onPressed: () =>
                                context.read<PlayerController>().clearQueue(),
                          ),
                        IconButton(
                          autofocus: true,
                          focusNode: _drawerCloseNode,
                          icon: const Icon(
                            Icons.close,
                            color: Colors.white54,
                            size: 20,
                          ),
                          tooltip: AppLocalizations.of(context)!.closeQueue,
                          onPressed: _closeDrawer,
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: QueueView(
                      showHeader: false,
                      onClearQueue: () =>
                          context.read<PlayerController>().clearQueue(),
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

  Widget _buildSideDrawer(BuildContext context, PlayerState playerState) {
    final drawerWidth = math.min(
      420.0,
      MediaQuery.of(context).size.width * 0.65,
    );
    return Stack(
      children: [
        GestureDetector(
          onTap: _closeDrawer,
          child: Opacity(
            opacity: _backdropOpacityAnimation.value,
            child: Container(color: Colors.black54),
          ),
        ),
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          width: drawerWidth,
          child: SlideTransition(
            position: _drawerSlideAnimation,
            child: Container(
              decoration: BoxDecoration(
                color: Theme.of(
                  context,
                ).colorScheme.surfaceContainerLow.withValues(alpha: 0.96),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.5),
                    blurRadius: 40,
                    offset: const Offset(-10, 0),
                  ),
                ],
                border: Border(
                  left: BorderSide(
                    color: Colors.white.withValues(alpha: 0.12),
                    width: 0.5,
                  ),
                ),
              ),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            AppLocalizations.of(
                              context,
                            )!.upNextCount(playerState.queue.length),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (playerState.hasQueue)
                          IconButton(
                            icon: const Icon(
                              Icons.clear_all,
                              color: Colors.white54,
                              size: 20,
                            ),
                            tooltip: AppLocalizations.of(context)!.clearQueue,
                            onPressed: () =>
                                context.read<PlayerController>().clearQueue(),
                          ),
                        IconButton(
                          autofocus: true,
                          focusNode: _drawerCloseNode,
                          icon: const Icon(
                            Icons.close,
                            color: Colors.white54,
                            size: 20,
                          ),
                          tooltip: AppLocalizations.of(context)!.closeQueue,
                          onPressed: _closeDrawer,
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: QueueView(
                      showHeader: false,
                      onClearQueue: () =>
                          context.read<PlayerController>().clearQueue(),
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
}

class _HeaderIconButton extends StatelessWidget {
  final IconData icon;
  final bool active;
  final Color activeColor;
  final VoidCallback onTap;

  const _HeaderIconButton({
    required this.icon,
    required this.active,
    required this.activeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(
            icon,
            size: 16,
            color: active ? activeColor : Colors.white.withValues(alpha: 0.6),
          ),
        ),
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  final String label;
  final Color themeColor;
  final VoidCallback onTap;

  const _PillButton({
    required this.label,
    required this.themeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.15),
              width: 0.5,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
