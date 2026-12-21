import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

import '../widgets/linux_window_frame.dart';
import 'player_state.dart';

const String _sniPath = '/StatusNotifierItem';
const String _sniInterface = 'org.kde.StatusNotifierItem';
const String _menuPath = '/MenuBar';
const String _menuInterface = 'com.canonical.dbusmenu';
const String _watcherName = 'org.kde.StatusNotifierWatcher';
const String _watcherPath = '/StatusNotifierWatcher';

const int _idToggleWindow = 1;
const int _idPlayPause = 3;
const int _idPrevious = 4;
const int _idNext = 5;
const int _idToggleDock = 7;
const int _idQuit = 9;

/// Renders a 32x32 ARGB32 (big-endian) vinyl badge matching `assets/icon.svg`
/// so StatusNotifierItem hosts (Waybar, KDE, Sway, AppIndicator) always show
/// Sonata's icon even when `audio-x-generic` is absent or theme-dependent.
DBusArray _buildSonataIconPixmap() {
  const size = 32;
  const center = (size - 1) / 2.0;
  const outerRadius = 14.5;
  const vinylRadius = 9.0;
  const labelRadius = 3.4;
  const holeRadius = 1.25;

  final bytes = List<int>.filled(size * size * 4, 0);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final dx = x - center;
      final dy = y - center;
      final dist = math.sqrt(dx * dx + dy * dy);
      if (dist > outerRadius + 0.5) continue;

      final edgeAlpha = (outerRadius + 0.5 - dist).clamp(0.0, 1.0);
      final a = (edgeAlpha * 255).round();

      int r;
      int g;
      int b;
      if (dist <= holeRadius) {
        r = 0xe9;
        g = 0xd5;
        b = 0xff;
      } else if (dist <= labelRadius) {
        r = 0xa8;
        g = 0x55;
        b = 0xf7;
      } else if (dist <= vinylRadius) {
        r = 0x1e;
        g = 0x1b;
        b = 0x4b;
      } else {
        final t = ((x + y) / ((size - 1) * 2.0)).clamp(0.0, 1.0);
        r = (0x63 + (0xa8 - 0x63) * t).round();
        g = (0x66 + (0x55 - 0x66) * t).round();
        b = (0xf1 + (0xf7 - 0xf1) * t).round();
      }

      final offset = (y * size + x) * 4;
      bytes[offset] = a;
      bytes[offset + 1] = r;
      bytes[offset + 2] = g;
      bytes[offset + 3] = b;
    }
  }

  final struct = DBusStruct([
    const DBusInt32(size),
    const DBusInt32(size),
    DBusArray.byte(bytes),
  ]);
  return DBusArray(DBusSignature('(iiay)'), [struct]);
}

class _TrayMenuObject extends DBusObject {
  int _revision = 1;
  bool _playing = false;
  final Future<void> Function(int id) _onActivated;

  _TrayMenuObject({required this._onActivated})
    : super(DBusObjectPath(_menuPath));

  void setPlaying(bool playing) {
    if (_playing == playing) return;
    _playing = playing;
    _revision++;
    unawaited(
      emitSignal(_menuInterface, 'LayoutUpdated', [
        DBusUint32(_revision),
        const DBusInt32(0),
      ]),
    );
  }

  bool _isZh = Platform.localeName.toLowerCase().startsWith('zh');

  void setIsZh(bool isZh) {
    if (_isZh == isZh) return;
    _isZh = isZh;
    _revision++;
    unawaited(
      emitSignal(_menuInterface, 'LayoutUpdated', [
        DBusUint32(_revision),
        const DBusInt32(0),
      ]),
    );
  }

  Map<String, DBusValue> _itemProps(int id) {
    final zh = _isZh;
    return switch (id) {
      0 => const {'children-display': DBusString('submenu')},
      2 || 6 || 8 => const {
        'type': DBusString('separator'),
        'visible': DBusBoolean(true),
      },
      _idToggleWindow => {
        'label': DBusString(zh ? '显示 / 隐藏 Sonata' : 'Show / Hide Sonata'),
        'enabled': const DBusBoolean(true),
        'visible': const DBusBoolean(true),
      },
      _idPlayPause => {
        'label': DBusString(
          zh ? (_playing ? '暂停' : '播放') : (_playing ? 'Pause' : 'Play'),
        ),
        'enabled': const DBusBoolean(true),
        'visible': const DBusBoolean(true),
      },
      _idPrevious => {
        'label': DBusString(zh ? '上一首' : 'Previous'),
        'enabled': const DBusBoolean(true),
        'visible': const DBusBoolean(true),
      },
      _idNext => {
        'label': DBusString(zh ? '下一首' : 'Next'),
        'enabled': const DBusBoolean(true),
        'visible': const DBusBoolean(true),
      },
      _idToggleDock => {
        'label': DBusString(zh ? '切换悬浮栏' : 'Toggle Floating Dock'),
        'enabled': const DBusBoolean(true),
        'visible': const DBusBoolean(true),
      },
      _idQuit => {
        'label': DBusString(zh ? '退出' : 'Quit'),
        'enabled': const DBusBoolean(true),
        'visible': const DBusBoolean(true),
      },
      _ => const {},
    };
  }

  Map<String, DBusValue> _filterProps(
    Map<String, DBusValue> props,
    List<String> requested,
  ) {
    if (requested.isEmpty) return props;
    final filtered = <String, DBusValue>{};
    for (final key in requested) {
      final value = props[key];
      if (value != null) filtered[key] = value;
    }
    return filtered;
  }

  DBusStruct _buildItem(
    int id,
    int recursionDepth,
    List<String> propertyNames,
  ) {
    final props = _filterProps(_itemProps(id), propertyNames);
    final children = <DBusValue>[];
    if (id == 0 && recursionDepth != 0) {
      final childDepth = recursionDepth < 0 ? -1 : recursionDepth - 1;
      for (final childId in const [
        _idToggleWindow,
        2,
        _idPlayPause,
        _idPrevious,
        _idNext,
        6,
        _idToggleDock,
        8,
        _idQuit,
      ]) {
        children.add(_buildItem(childId, childDepth, propertyNames));
      }
    }
    return DBusStruct([
      DBusInt32(id),
      DBusDict.stringVariant(props),
      DBusArray.variant(children),
    ]);
  }

  @override
  List<DBusIntrospectInterface> introspect() {
    final methods = [
      DBusIntrospectMethod(
        'GetLayout',
        args: [
          DBusIntrospectArgument(
            DBusSignature('i'),
            DBusArgumentDirection.in_,
            name: 'parentId',
          ),
          DBusIntrospectArgument(
            DBusSignature('i'),
            DBusArgumentDirection.in_,
            name: 'recursionDepth',
          ),
          DBusIntrospectArgument(
            DBusSignature('as'),
            DBusArgumentDirection.in_,
            name: 'propertyNames',
          ),
          DBusIntrospectArgument(
            DBusSignature('u'),
            DBusArgumentDirection.out,
            name: 'revision',
          ),
          DBusIntrospectArgument(
            DBusSignature('(ia{sv}av)'),
            DBusArgumentDirection.out,
            name: 'layout',
          ),
        ],
      ),
      DBusIntrospectMethod(
        'GetGroupProperties',
        args: [
          DBusIntrospectArgument(
            DBusSignature('ai'),
            DBusArgumentDirection.in_,
            name: 'ids',
          ),
          DBusIntrospectArgument(
            DBusSignature('as'),
            DBusArgumentDirection.in_,
            name: 'propertyNames',
          ),
          DBusIntrospectArgument(
            DBusSignature('a(ia{sv})'),
            DBusArgumentDirection.out,
            name: 'properties',
          ),
        ],
      ),
      DBusIntrospectMethod(
        'GetProperty',
        args: [
          DBusIntrospectArgument(
            DBusSignature('i'),
            DBusArgumentDirection.in_,
            name: 'id',
          ),
          DBusIntrospectArgument(
            DBusSignature('s'),
            DBusArgumentDirection.in_,
            name: 'name',
          ),
          DBusIntrospectArgument(
            DBusSignature('v'),
            DBusArgumentDirection.out,
            name: 'value',
          ),
        ],
      ),
      DBusIntrospectMethod(
        'Event',
        args: [
          DBusIntrospectArgument(
            DBusSignature('i'),
            DBusArgumentDirection.in_,
            name: 'id',
          ),
          DBusIntrospectArgument(
            DBusSignature('s'),
            DBusArgumentDirection.in_,
            name: 'eventId',
          ),
          DBusIntrospectArgument(
            DBusSignature('v'),
            DBusArgumentDirection.in_,
            name: 'data',
          ),
          DBusIntrospectArgument(
            DBusSignature('u'),
            DBusArgumentDirection.in_,
            name: 'timestamp',
          ),
        ],
      ),
      DBusIntrospectMethod(
        'EventGroup',
        args: [
          DBusIntrospectArgument(
            DBusSignature('a(isvu)'),
            DBusArgumentDirection.in_,
            name: 'events',
          ),
          DBusIntrospectArgument(
            DBusSignature('ai'),
            DBusArgumentDirection.out,
            name: 'idErrors',
          ),
        ],
      ),
      DBusIntrospectMethod(
        'AboutToShow',
        args: [
          DBusIntrospectArgument(
            DBusSignature('i'),
            DBusArgumentDirection.in_,
            name: 'id',
          ),
          DBusIntrospectArgument(
            DBusSignature('b'),
            DBusArgumentDirection.out,
            name: 'needUpdate',
          ),
        ],
      ),
      DBusIntrospectMethod(
        'AboutToShowGroup',
        args: [
          DBusIntrospectArgument(
            DBusSignature('ai'),
            DBusArgumentDirection.in_,
            name: 'ids',
          ),
          DBusIntrospectArgument(
            DBusSignature('ai'),
            DBusArgumentDirection.out,
            name: 'updatesNeeded',
          ),
          DBusIntrospectArgument(
            DBusSignature('ai'),
            DBusArgumentDirection.out,
            name: 'idErrors',
          ),
        ],
      ),
    ];
    final properties = [
      DBusIntrospectProperty(
        'Version',
        DBusSignature('u'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'TextDirection',
        DBusSignature('s'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'Status',
        DBusSignature('s'),
        access: DBusPropertyAccess.read,
      ),
    ];
    return [
      DBusIntrospectInterface(
        _menuInterface,
        methods: methods,
        properties: properties,
      ),
    ];
  }

  List<String> _extractStringList(DBusValue value) {
    if (value is! DBusArray) return const [];
    return value.children
        .whereType<DBusString>()
        .map((e) => e.value)
        .toList(growable: false);
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.interface != _menuInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    switch (methodCall.name) {
      case 'GetLayout':
        final parentId = (methodCall.values[0] as DBusInt32).value;
        final recursionDepth = (methodCall.values[1] as DBusInt32).value;
        final propertyNames = _extractStringList(methodCall.values[2]);
        final layout = _buildItem(parentId, recursionDepth, propertyNames);
        return DBusMethodSuccessResponse([DBusUint32(_revision), layout]);
      case 'GetGroupProperties':
        final idsArray = methodCall.values[0] as DBusArray;
        final propertyNames = _extractStringList(methodCall.values[1]);
        final entries = <DBusValue>[];
        for (final rawId in idsArray.children) {
          if (rawId is! DBusInt32) continue;
          final props = _filterProps(_itemProps(rawId.value), propertyNames);
          entries.add(
            DBusStruct([DBusInt32(rawId.value), DBusDict.stringVariant(props)]),
          );
        }
        return DBusMethodSuccessResponse([
          DBusArray(DBusSignature('(ia{sv})'), entries),
        ]);
      case 'GetProperty':
        final id = (methodCall.values[0] as DBusInt32).value;
        final name = (methodCall.values[1] as DBusString).value;
        final value = _itemProps(id)[name];
        if (value == null) return DBusMethodErrorResponse.unknownProperty();
        return DBusMethodSuccessResponse([DBusVariant(value)]);
      case 'Event':
        final id = (methodCall.values[0] as DBusInt32).value;
        final eventId = (methodCall.values[1] as DBusString).value;
        if (eventId == 'clicked') {
          unawaited(_onActivated(id));
        }
        return DBusMethodSuccessResponse();
      case 'EventGroup':
        final eventsArray = methodCall.values[0] as DBusArray;
        for (final rawEvent in eventsArray.children) {
          if (rawEvent is! DBusStruct || rawEvent.children.length < 2) continue;
          final id = (rawEvent.children[0] as DBusInt32).value;
          final eventId = (rawEvent.children[1] as DBusString).value;
          if (eventId == 'clicked') {
            unawaited(_onActivated(id));
          }
        }
        return DBusMethodSuccessResponse([
          DBusArray(DBusSignature('i'), const []),
        ]);
      case 'AboutToShow':
        return DBusMethodSuccessResponse([const DBusBoolean(false)]);
      case 'AboutToShowGroup':
        return DBusMethodSuccessResponse([
          DBusArray(DBusSignature('i'), const []),
          DBusArray(DBusSignature('i'), const []),
        ]);
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }

  Map<String, DBusValue> _allProperties() {
    return {
      'Version': DBusUint32(3),
      'TextDirection': const DBusString('ltr'),
      'Status': const DBusString('normal'),
    };
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    if (interface != _menuInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    final value = _allProperties()[name];
    if (value == null) return DBusMethodErrorResponse.unknownProperty();
    return DBusGetPropertyResponse(value);
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async {
    if (interface != _menuInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    return DBusGetAllPropertiesResponse(_allProperties());
  }
}

class _StatusNotifierItemObject extends DBusObject {
  String _title = 'Sonata';
  final Future<void> Function() _onActivate;
  final Future<void> Function() _onSecondaryActivate;
  final DBusArray _iconPixmap = _buildSonataIconPixmap();
  final DBusArray _emptyPixmap = DBusArray(DBusSignature('(iiay)'), const []);

  _StatusNotifierItemObject({
    required this._onActivate,
    required this._onSecondaryActivate,
  }) : super(DBusObjectPath(_sniPath));

  void setTitle(String title) {
    if (_title == title) return;
    _title = title;
    unawaited(emitSignal(_sniInterface, 'NewTitle', const []));
    unawaited(emitSignal(_sniInterface, 'NewToolTip', const []));
  }

  DBusStruct _buildToolTip() {
    return DBusStruct([
      const DBusString(''),
      _emptyPixmap,
      DBusString(_title),
      const DBusString(''),
    ]);
  }

  Map<String, DBusValue> _allProperties() {
    return {
      'Category': const DBusString('ApplicationStatus'),
      'Id': const DBusString('sonata'),
      'Title': DBusString(_title),
      'Status': const DBusString('Active'),
      'WindowId': const DBusInt32(0),
      'IconName': const DBusString(''),
      'IconPixmap': _iconPixmap,
      'OverlayIconName': const DBusString(''),
      'OverlayIconPixmap': _emptyPixmap,
      'AttentionIconName': const DBusString(''),
      'AttentionIconPixmap': _emptyPixmap,
      'ItemIsMenu': const DBusBoolean(false),
      'Menu': DBusObjectPath(_menuPath),
      'ToolTip': _buildToolTip(),
    };
  }

  @override
  List<DBusIntrospectInterface> introspect() {
    final xyArgs = [
      DBusIntrospectArgument(
        DBusSignature('i'),
        DBusArgumentDirection.in_,
        name: 'x',
      ),
      DBusIntrospectArgument(
        DBusSignature('i'),
        DBusArgumentDirection.in_,
        name: 'y',
      ),
    ];
    final methods = [
      DBusIntrospectMethod('Activate', args: xyArgs),
      DBusIntrospectMethod('SecondaryActivate', args: xyArgs),
      DBusIntrospectMethod('ContextMenu', args: xyArgs),
    ];
    final properties = [
      DBusIntrospectProperty(
        'Category',
        DBusSignature('s'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'Id',
        DBusSignature('s'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'Title',
        DBusSignature('s'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'Status',
        DBusSignature('s'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'WindowId',
        DBusSignature('i'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'IconName',
        DBusSignature('s'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'IconPixmap',
        DBusSignature('a(iiay)'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'OverlayIconName',
        DBusSignature('s'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'OverlayIconPixmap',
        DBusSignature('a(iiay)'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'AttentionIconName',
        DBusSignature('s'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'AttentionIconPixmap',
        DBusSignature('a(iiay)'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'ItemIsMenu',
        DBusSignature('b'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'Menu',
        DBusSignature('o'),
        access: DBusPropertyAccess.read,
      ),
      DBusIntrospectProperty(
        'ToolTip',
        DBusSignature('(sa(iiay)ss)'),
        access: DBusPropertyAccess.read,
      ),
    ];
    return [
      DBusIntrospectInterface(
        _sniInterface,
        methods: methods,
        properties: properties,
      ),
    ];
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.interface != _sniInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    switch (methodCall.name) {
      case 'Activate':
        unawaited(_onActivate());
        return DBusMethodSuccessResponse();
      case 'SecondaryActivate':
        unawaited(_onSecondaryActivate());
        return DBusMethodSuccessResponse();
      case 'ContextMenu':
        return DBusMethodSuccessResponse();
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    if (interface != _sniInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    final value = _allProperties()[name];
    if (value == null) return DBusMethodErrorResponse.unknownProperty();
    return DBusGetPropertyResponse(value);
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async {
    if (interface != _sniInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    return DBusGetAllPropertiesResponse(_allProperties());
  }
}

/// Pure-Dart Linux system tray (`StatusNotifierItem` + `com.canonical.dbusmenu`)
/// using the existing `dbus` package — no libayatana-appindicator needed.
/// Works natively with Waybar, KDE Plasma, Sway, and AppIndicator-enabled GNOME.
class LinuxTrayService {
  final PlayerState _state;
  final Future<void> Function() _onPlayPause;
  final Future<void> Function() _onNext;
  final Future<void> Function() _onPrevious;
  final Future<void> Function() _onToggleDock;

  DBusClient? _client;
  _StatusNotifierItemObject? _sniObject;
  _TrayMenuObject? _menuObject;
  String? _busName;
  bool _registered = false;

  static bool? _uiIsZh;
  static LinuxTrayService? _activeInstance;

  /// Syncs the tray menu language with the exact locale resolved by Flutter's
  /// `Localizations` widget (matching the app UI even when `LANGUAGE` differs
  /// from `Platform.localeName`).
  static void updateIsZh(bool isZh) {
    if (_uiIsZh == isZh) return;
    _uiIsZh = isZh;
    final instance = _activeInstance;
    if (instance != null && instance._registered) {
      instance._menuObject?.setIsZh(isZh);
    }
  }

  LinuxTrayService({
    required this._state,
    required this._onPlayPause,
    required this._onNext,
    required this._onPrevious,
    required this._onToggleDock,
  });

  Future<void> start() async {
    if (kIsWeb || !Platform.isLinux) return;
    try {
      final client = DBusClient.session();
      _client = client;

      final busName = 'org.kde.StatusNotifierItem-$pid-1';
      await client.requestName(busName);
      _busName = busName;

      final menu = _TrayMenuObject(onActivated: _handleMenuAction);
      final sni = _StatusNotifierItemObject(
        onActivate: LinuxWindowChannel.toggleWindow,
        onSecondaryActivate: _onPlayPause,
      );
      _menuObject = menu;
      _sniObject = sni;

      await client.registerObject(menu);
      await client.registerObject(sni);

      final watcher = DBusRemoteObject(
        client,
        name: _watcherName,
        path: DBusObjectPath(_watcherPath),
      );
      final args = [DBusString(busName)];
      await watcher.callMethod(
        _watcherName,
        'RegisterStatusNotifierItem',
        args,
        replySignature: DBusSignature.empty,
      );

      _registered = true;
      _activeInstance = this;
      final uiIsZh = _uiIsZh;
      if (uiIsZh != null) {
        menu.setIsZh(uiIsZh);
      }
      _state.addListener(_onStateChanged);
      _onStateChanged();
      await LinuxWindowChannel.setHideOnClose(true);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('System tray unavailable (closing will exit app): $e');
      }
      await _cleanup();
    }
  }

  void _onStateChanged() {
    if (!_registered) return;
    _menuObject?.setPlaying(_state.isPlaying);
    final track = _state.currentTrack;
    final title = track == null ? 'Sonata' : '${track.title} - ${track.artist}';
    _sniObject?.setTitle(title);
  }

  Future<void> _handleMenuAction(int id) async {
    switch (id) {
      case _idToggleWindow:
        await LinuxWindowChannel.toggleWindow();
      case _idPlayPause:
        await _onPlayPause();
      case _idPrevious:
        await _onPrevious();
      case _idNext:
        await _onNext();
      case _idToggleDock:
        await _onToggleDock();
      case _idQuit:
        await LinuxWindowChannel.quitApp();
    }
  }

  Future<void> _cleanup() async {
    if (_activeInstance == this) _activeInstance = null;
    _state.removeListener(_onStateChanged);
    final client = _client;
    _client = null;
    if (_registered) {
      _registered = false;
      await LinuxWindowChannel.setHideOnClose(false);
    }
    if (client != null) {
      if (_busName != null) {
        try {
          await client.releaseName(_busName!);
        } catch (_) {}
      }
      await client.close();
    }
    _busName = null;
    _sniObject = null;
    _menuObject = null;
  }

  Future<void> dispose() => _cleanup();
}
