import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'l10n/app_localizations.dart';
import 'credentials.dart';
import 'theme/theme.dart';
import 'player/player.dart';
import 'screens/screens.dart';
import 'api/api.dart';
import 'tv/tv.dart';
import 'widgets/fused_control_dock.dart';
import 'widgets/linux_window_frame.dart';
import 'widgets/tab_focus_scope.dart';

class SonataApp extends StatefulWidget {
  const SonataApp({super.key});

  @override
  State<SonataApp> createState() => _SonataAppState();
}

typedef UpdateRepositoryCallback =
    void Function(
      String serverUrl, {
      String username,
      String password,
      String apiKey,
    });

class _SonataAppState extends State<SonataApp> {
  MusicRepository? _repository;
  PlayerController? _playerController;
  bool _isInitialized = false;
  ThemeMode _themeMode = ThemeMode.system;

  /// Currently visible bottom-tab. Lives above the Navigator so detail
  /// routes pushed from the library can hand control back to the player.
  final ValueNotifier<int> _tabIndex = ValueNotifier<int>(0);

  /// 遥控器的组合键要把详情页先退回主页，得从状态机里够到 Navigator。
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<NavigatorState> _libraryNavigatorKey =
      GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    _initializeRepository();
  }

  @override
  void dispose() {
    _tabIndex.dispose();
    super.dispose();
  }

  Future<void> _initializeRepository() async {
    final prefs = await SharedPreferences.getInstance();
    final credentials = Credentials();

    final themeModeIndex = prefs.getInt('theme_mode') ?? 0;
    _themeMode = ThemeMode.values[themeModeIndex.clamp(0, 2)];

    final serverUrl = prefs.getString('server_url');
    final username = prefs.getString('username');
    final password = await credentials.readPassword();
    final apiKey = await credentials.readApiKey();

    if (serverUrl != null && serverUrl.isNotEmpty) {
      final SubsonicAuth auth;
      if (apiKey != null && apiKey.isNotEmpty) {
        auth = SubsonicAuth(username: 'unused', apiKey: apiKey);
      } else if (username != null &&
          password != null &&
          username.isNotEmpty &&
          password.isNotEmpty) {
        auth = SubsonicAuth(username: username, password: password);
      } else {
        setState(() {
          _isInitialized = true;
        });
        return;
      }
      final normalizedUrl = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
      final client = SubsonicClient(baseUrl: normalizedUrl, auth: auth);
      _repository = MusicRepository(client);
    }
    setState(() {
      _isInitialized = true;
    });
  }

  void _updateRepository(
    String serverUrl, {
    String username = '',
    String password = '',
    String apiKey = '',
  }) {
    final normalizedUrl = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final auth = apiKey.isNotEmpty
        ? SubsonicAuth(username: 'unused', apiKey: apiKey)
        : SubsonicAuth(username: username, password: password);
    final client = SubsonicClient(baseUrl: normalizedUrl, auth: auth);
    final nextRepo = MusicRepository(client);
    _playerController?.setRepository(nextRepo);
    setState(() {
      _repository = nextRepo;
    });
  }

  void _clearRepository() {
    _playerController?.setRepository(null);
    _playerController?.clearRemoteTracksOnDisconnect();
    setState(() {
      _repository = null;
    });
  }

  void setThemeMode(ThemeMode mode) async {
    setState(() {
      _themeMode = mode;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('theme_mode', mode.index);
  }

  @override
  Widget build(BuildContext context) {
    if (!_isInitialized) {
      return const MaterialApp(
        home: Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }

    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => PlayerState()),
        ChangeNotifierProvider(
          create: (context) {
            final state = context.read<PlayerState>();
            final controller = PlayerController(state: state);
            _playerController = controller;
            if (_repository != null) {
              controller.setRepository(_repository);
            }
            return controller;
          },
        ),
        Provider<MusicRepository?>.value(value: _repository),
        Provider<UpdateRepositoryCallback>.value(value: _updateRepository),
        Provider<Function()>.value(value: _clearRepository),
        Provider<Function(ThemeMode)>.value(value: setThemeMode),
        Provider<ThemeMode>.value(value: _themeMode),
        // _tabIndex 是 ValueNotifier，Provider 会拒绝 Listenable 子类（debug 下
        // 直接抛异常打断构建），改用 ChangeNotifierProvider；它的消费者都用
        // context.read + ValueListenableBuilder，不依赖 Provider 驱动重建。
        ChangeNotifierProvider<ValueNotifier<int>>.value(value: _tabIndex),
        // 遥控器按键状态机。lazy: false —— 它必须在第一帧之前就把自己挂到
        // HardwareKeyboard / FocusManager 上，否则最早那几下按键会漏掉。
        ChangeNotifierProvider<TvInputController>(
          lazy: false,
          create: (context) {
            // 这里不能碰 PlayerController：它是懒创建的，一碰就会在测试里
            // 提前实例化（audioHandler 还没初始化）而炸掉。播放相关的回调由
            // PlayerScreen 在自己挂上焦点树时注册，而且用到时才去读 Provider。
            final controller = TvInputController(tabIndex: _tabIndex);
            controller.popToHome = () {
              _libraryNavigatorKey.currentState?.popUntil((r) => r.isFirst);
              _navigatorKey.currentState?.popUntil((r) => r.isFirst);
            };
            return controller;
          },
        ),
      ],
      child: DynamicColorBuilder(
        builder: (lightDynamic, darkDynamic) {
          final lightScheme =
              lightDynamic ??
              ColorScheme.fromSeed(
                seedColor: AppTheme.lightTheme.colorScheme.primary,
                brightness: Brightness.light,
              );
          final darkScheme =
              darkDynamic ??
              ColorScheme.fromSeed(
                seedColor: AppTheme.darkTheme.colorScheme.primary,
                brightness: Brightness.dark,
              );

          final effectiveLight = AppTheme.fromColorScheme(lightScheme);
          final effectiveDark = AppTheme.fromColorScheme(darkScheme);
          final platformDark = switch (_themeMode) {
            ThemeMode.system =>
              WidgetsBinding.instance.platformDispatcher.platformBrightness ==
                  Brightness.dark,
            ThemeMode.dark => true,
            ThemeMode.light => false,
          };
          final activeScheme = platformDark
              ? effectiveDark.colorScheme
              : effectiveLight.colorScheme;
          LinuxLayerDockService.updateSystemTheme(
            accent: activeScheme.primary,
            isDark: platformDark,
          );

          return MaterialApp(
            title: 'Sonata',
            debugShowCheckedModeBanner: false,
            navigatorKey: _navigatorKey,
            themeMode: _themeMode,
            theme: effectiveLight,
            darkTheme: effectiveDark,
            themeAnimationDuration: Duration.zero,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: const [Locale('en'), Locale('zh')],
            // The cover-seeded theme has to wrap the Navigator rather than
            // `home` alone: detail routes pushed from the library are
            // siblings of `home`, so a Theme below the Navigator leaves them
            // stuck on the static scheme and they never pick up the colour
            // of the track being played.
            builder: (context, child) {
              final uiIsZh =
                  Localizations.localeOf(context).languageCode == 'zh';
              LinuxTrayService.updateIsZh(uiIsZh);
              WindowsTrayService.updateIsZh(uiIsZh);
              final framedChild = LinuxWindowFrame(
                child: child ?? const SizedBox.shrink(),
              );
              final color = context.select<PlayerState, Color?>(
                (state) => state.themeColor,
              );
              if (color == null) return framedChild;

              // Read the brightness without Theme.of: the builder context may
              // sit above the static theme depending on MaterialApp's
              // internals, which would silently report light in dark mode.
              final brightness = switch (_themeMode) {
                ThemeMode.system =>
                  WidgetsBinding.instance.platformDispatcher.platformBrightness,
                ThemeMode.dark => Brightness.dark,
                ThemeMode.light => Brightness.light,
              };

              final seedScheme = ColorScheme.fromSeed(
                seedColor: color,
                brightness: brightness,
              );

              final themed = AppTheme.fromColorScheme(seedScheme);

              return Theme(data: themed, child: framedChild);
            },
            home: MainNavigation(libraryNavigatorKey: _libraryNavigatorKey),
          );
        },
      ),
    );
  }
}

class MainNavigation extends StatefulWidget {
  const MainNavigation({super.key, this.libraryNavigatorKey});

  final GlobalKey<NavigatorState>? libraryNavigatorKey;

  @override
  State<MainNavigation> createState() => _MainNavigationState();
}

class _MainNavigationState extends State<MainNavigation> {
  late final GlobalKey<NavigatorState> _libraryNavKey =
      widget.libraryNavigatorKey ?? GlobalKey<NavigatorState>();
  final ValueNotifier<bool> _libraryCanPop = ValueNotifier<bool>(false);
  late final _NestedNavObserver _libraryNavObserver = _NestedNavObserver(
    onChanged: (canPop) {
      if (_libraryCanPop.value != canPop) _libraryCanPop.value = canPop;
    },
  );
  late final List<Widget> _screens = [
    const PlayerScreen(),
    Navigator(
      key: _libraryNavKey,
      observers: [_libraryNavObserver],
      onGenerateRoute: (_) =>
          MaterialPageRoute(builder: (_) => const LibraryScreen()),
    ),
    const SettingsScreen(),
  ];

  @override
  void dispose() {
    _libraryCanPop.dispose();
    super.dispose();
  }

  void _onDestinationSelected(ValueNotifier<int> tabIndex, int i) {
    if (i == 1 && tabIndex.value == 1) {
      _libraryNavKey.currentState?.popUntil((r) => r.isFirst);
    } else {
      tabIndex.value = i;
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final tabIndex = context.read<ValueNotifier<int>>();

    return TvBackScope(
      child: ValueListenableBuilder<int>(
        valueListenable: tabIndex,
        builder: (context, index, _) {
          final isWide = MediaQuery.of(context).size.width >= 900;
          final content = Column(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    // 隐藏的 tab 整棵子树退出焦点树，遥控器方向键才不会
                    // 走到看不见的界面上。详见 TabFocusScope。
                    IndexedStack(
                      index: index,
                      children: [
                        for (int i = 0; i < _screens.length; i++)
                          TabFocusScope(active: i == index, child: _screens[i]),
                      ],
                    ),
                    // 按住菜单 / 进入控件模式时的模式提示条。不吃焦点也不
                    // 吃点击，否则它会把遥控器的焦点链截断。
                    const _TvHintBanner(),
                  ],
                ),
              ),
              if (index != 0)
                _PersistentMiniDock(onOpenPlayer: () => tabIndex.value = 0),
            ],
          );

          return ValueListenableBuilder<bool>(
            valueListenable: _libraryCanPop,
            builder: (context, libraryCanPop, scaffold) {
              return PopScope(
                canPop: index != 1 || !libraryCanPop,
                onPopInvokedWithResult: (didPop, _) {
                  if (!didPop && index == 1) {
                    _libraryNavKey.currentState?.maybePop();
                  }
                },
                child: scaffold!,
              );
            },
            child: Scaffold(
              body: isWide
                  ? Row(
                      children: [
                        NavigationRail(
                          selectedIndex: index,
                          onDestinationSelected: (i) =>
                              _onDestinationSelected(tabIndex, i),
                          labelType: NavigationRailLabelType.all,
                          destinations: [
                            NavigationRailDestination(
                              icon: const Icon(Icons.music_note_outlined),
                              selectedIcon: const Icon(Icons.music_note),
                              label: Text(loc.playerTab),
                            ),
                            NavigationRailDestination(
                              icon: const Icon(Icons.library_music_outlined),
                              selectedIcon: const Icon(Icons.library_music),
                              label: Text(loc.libraryTab),
                            ),
                            NavigationRailDestination(
                              icon: const Icon(Icons.settings_outlined),
                              selectedIcon: const Icon(Icons.settings),
                              label: Text(loc.settingsTab),
                            ),
                          ],
                        ),
                        const VerticalDivider(width: 1, thickness: 0.5),
                        Expanded(child: content),
                      ],
                    )
                  : content,
              bottomNavigationBar: isWide
                  ? null
                  : NavigationBar(
                      selectedIndex: index,
                      onDestinationSelected: (i) =>
                          _onDestinationSelected(tabIndex, i),
                      destinations: [
                        NavigationDestination(
                          icon: const Icon(Icons.music_note_outlined),
                          selectedIcon: const Icon(Icons.music_note),
                          label: loc.playerTab,
                        ),
                        NavigationDestination(
                          icon: const Icon(Icons.library_music_outlined),
                          selectedIcon: const Icon(Icons.library_music),
                          label: loc.libraryTab,
                        ),
                        NavigationDestination(
                          icon: const Icon(Icons.settings_outlined),
                          selectedIcon: const Icon(Icons.settings),
                          label: loc.settingsTab,
                        ),
                      ],
                    ),
            ),
          );
        },
      ),
    );
  }
}

/// 模式提示条。
///
/// 菜单键是个隐形的前缀键：按住它的时候方向键的语义已经变了，屏幕上必须
/// 有反馈，否则用户只能靠背口诀。同理，播放页按确定键进入控件模式后，方向
/// 键从"控制播放"变回"挪焦点"，也要说一声。
class _TvHintBanner extends StatelessWidget {
  const _TvHintBanner();

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<TvInputController>();
    final loc = AppLocalizations.of(context)!;

    final String? text;
    if (controller.menuHeld) {
      text = loc.tvNavigationHint;
    } else if (controller.mode == TvMode.control) {
      text = loc.tvControlHint;
    } else {
      text = null;
    }

    return Positioned(
      top: 12,
      left: 0,
      right: 0,
      child: IgnorePointer(
        // 提示条绝不能进焦点树，否则方向键会先被它截走。
        child: ExcludeFocus(
          child: Center(
            child: text == null
                ? const SizedBox.shrink()
                : DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 9,
                      ),
                      child: Text(
                        text,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// 曲库/设置页复用同一个 FusedControlDock 作为常驻迷你播放栏。
class _PersistentMiniDock extends StatelessWidget {
  const _PersistentMiniDock({required this.onOpenPlayer});

  final VoidCallback onOpenPlayer;

  @override
  Widget build(BuildContext context) {
    return Consumer<PlayerState>(
      builder: (context, playerState, _) {
        final track = playerState.currentTrack;
        if (track == null) return const SizedBox.shrink();
        final colorScheme = Theme.of(context).colorScheme;
        final themeColor = playerState.themeColor ?? colorScheme.primary;
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: FusedControlDock(
            playerState: playerState,
            themeColor: themeColor,
            track: track,
            onPlayPause: () {
              final controller = context.read<PlayerController>();
              if (playerState.isPlaying) {
                controller.pause();
              } else {
                controller.play();
              }
            },
            onPrevious: () => context.read<PlayerController>().playPrevious(),
            onNext: () => context.read<PlayerController>().playNext(),
            onVolumeChanged: (v) =>
                context.read<PlayerController>().setVolume(v),
            onSeek: (progress) {
              final pos = Duration(
                milliseconds: (playerState.duration.inMilliseconds * progress)
                    .round(),
              );
              context.read<PlayerController>().seek(pos);
            },
            onFavoriteToggle: () =>
                context.read<PlayerController>().toggleFavorite(track),
            onTrackTap: onOpenPlayer,
            onPlaylistToggle: onOpenPlayer,
            playlistIcon: Icons.keyboard_arrow_up_rounded,
          ),
        );
      },
    );
  }
}

class _NestedNavObserver extends NavigatorObserver {
  _NestedNavObserver({required this.onChanged});

  final ValueChanged<bool> onChanged;

  void _sync(NavigatorState? nav) {
    final canPop = nav?.canPop() ?? false;
    WidgetsBinding.instance.addPostFrameCallback((_) => onChanged(canPop));
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(navigator);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(navigator);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(navigator);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _sync(navigator);
}
