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
        DBusInt32(0),
      ]),
    );
  }

  DBusStruct _item(
    int id,
    Map<String, DBusValue> props, [
    List<DBusValue>? children,
  ]) {
    return DBusStruct([
      DBusInt32(id),
      DBusDict.stringVariant(props),
      DBusArray.variant(children ?? const []),
    ]);
  }

  DBusStruct _separator(int id) {
    return _item(id, const {
      'type': DBusString('separator'),
      'visible': DBusBoolean(true),
    });
  }

  DBusStruct _labelItem(int id, String label) {
    return _item(id, {
      'label': DBusString(label),
      'enabled': const DBusBoolean(true),
      'visible': const DBusBoolean(true),
    });
  }

  DBusStruct _buildRoot() {
    const props = {'children-display': DBusString('submenu')};
    final children = [
      _labelItem(_idToggleWindow, 'Show / Hide Sonata'),
      _separator(2),
      _labelItem(_idPlayPause, _playing ? 'Pause' : 'Play'),
      _labelItem(_idPrevious, 'Previous'),
      _labelItem(_idNext, 'Next'),
      _separator(6),
      _labelItem(_idToggleDock, 'Toggle Floating Dock'),
      _separator(8),
      _labelItem(_idQuit, 'Quit'),
    ];
    return _item(0, props, children);
  }

  @override
  List<DBusIntrospectInterface> introspect() => [
    DBusIntrospectInterface(
      _menuInterface,
      methods: [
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
      ],
      properties: [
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
      ],
    ),
  ];

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.interface != _menuInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    switch (methodCall.name) {
      case 'GetLayout':
        return DBusMethodSuccessResponse([DBusUint32(_revision), _buildRoot()]);
      case 'GetGroupProperties':
        return DBusMethodSuccessResponse([
          DBusArray(DBusSignature('(ia{sv})'), const []),
        ]);
      case 'Event':
        final id = (methodCall.values[0] as DBusInt32).value;
        final eventId = (methodCall.values[1] as DBusString).value;
        if (eventId == 'clicked') {
          unawaited(_onActivated(id));
        }
        return DBusMethodSuccessResponse();
      case 'AboutToShow':
        return DBusMethodSuccessResponse([const DBusBoolean(true)]);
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
