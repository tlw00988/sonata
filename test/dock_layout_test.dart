import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sonata/l10n/app_localizations.dart';
import 'package:sonata/player/player.dart';
import 'package:sonata/widgets/fused_control_dock.dart';

/// 覆盖紧凑/窄窗口/常规/TV 各档宽度，含两个断点两侧的临界值。
const List<int> _widths = <int>[
  360,
  390,
  430,
  499,
  500,
  520,
  559,
  560,
  600,
  640,
  700,
  739,
  740,
  768,
  800,
  960,
  1280,
  1920,
];

Widget _buildDock({ValueChanged<double>? onSeek}) {
  return FusedControlDock(
    playerState: PlayerState()
      ..setPosition(const Duration(seconds: 30))
      ..setDuration(const Duration(seconds: 180)),
    onPlayPause: () {},
    onPrevious: () {},
    onNext: () {},
    onVolumeChanged: (_) {},
    onSeek: onSeek ?? (_) {},
    onFavoriteToggle: () {},
    onPlaylistToggle: () {},
    onToggleTranslations: () {},
  );
}

typedef _SeekCb = ValueChanged<double>;

Future<void> _pumpAt(WidgetTester tester, int width, {_SeekCb? onSeek}) async {
  addTearDown(tester.view.reset);
  tester.view.physicalSize = Size(width.toDouble(), 720);
  tester.view.devicePixelRatio = 1.0;
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Column(children: [_buildDock(onSeek: onSeek)]),
      ),
    ),
  );
}

/// 右侧"队列"按钮的右边缘距离 dock 右边缘的距离。
double _queueGap(WidgetTester tester) {
  final RenderBox dock = tester.renderObject<RenderBox>(
    find.byType(FusedControlDock),
  );
  final RenderBox queue = tester.renderObject<RenderBox>(
    find.descendant(
      of: find.byType(FusedControlDock),
      matching: find.byIcon(Icons.queue_music_rounded),
    ),
  );
  final double dockRight = dock.localToGlobal(Offset(dock.size.width, 0)).dx;
  final double queueRight = queue.localToGlobal(Offset(queue.size.width, 0)).dx;
  return dockRight - queueRight;
}

Finder get _pillBadge => find.descendant(
  of: find.byType(FusedControlDock),
  matching: find.byIcon(Icons.music_note),
);

void main() {
  testWidgets('任意宽度都不溢出，且右侧控件始终贴住右边缘', (tester) async {
    for (final int width in _widths) {
      await _pumpAt(tester, width);
      expect(
        tester.takeException(),
        isNull,
        reason: '宽度 $width 时不应出现 RenderFlex 溢出',
      );

      // 内外水平留白：紧凑 12+12，常规 24+16。
      final double expectedGap = width < 500 ? 24.0 : 40.0;
      expect(
        _queueGap(tester),
        closeTo(expectedGap, 0.5),
        reason: '宽度 $width 时队列按钮应贴住右侧留白，不能留下空档',
      );
    }
    tester.view.reset();
  });

  testWidgets('空间不足时先隐藏药丸徽章', (tester) async {
    await _pumpAt(tester, 800);
    expect(_pillBadge, findsOneWidget, reason: '800 宽应显示徽章');

    await _pumpAt(tester, 739);
    expect(_pillBadge, findsNothing, reason: '739 宽放不下徽章，应隐藏');

    await _pumpAt(tester, 740);
    expect(_pillBadge, findsOneWidget, reason: '740 宽恢复显示徽章');
    expect(tester.takeException(), isNull);

    tester.view.reset();
  });

  testWidgets('窄窗口下改用弹出式音量开关，不再放内联滑条', (tester) async {
    await _pumpAt(tester, 800);
    expect(find.byType(Slider), findsOneWidget, reason: '800 宽有内联音量滑条');

    await _pumpAt(tester, 559);
    expect(find.byType(Slider), findsNothing, reason: '559 宽滑条让位给弹出开关');

    await _pumpAt(tester, 560);
    expect(find.byType(Slider), findsOneWidget, reason: '560 宽恢复内联滑条');

    await _pumpAt(tester, 499);
    expect(find.byType(Slider), findsNothing, reason: '紧凑布局用弹出开关');

    expect(tester.takeException(), isNull);
    tester.view.reset();
  });

  testWidgets('水平拖拽预览进度并在松手后提交 onSeek', (tester) async {
    final seeks = <double>[];
    await _pumpAt(tester, 960, onSeek: seeks.add);

    final finder = find.byType(FusedControlDock);
    final dockBox = tester.renderObject<RenderBox>(finder);
    final w = dockBox.size.width;
    final start = dockBox.localToGlobal(Offset(w * 0.35, 32));
    final end = dockBox.localToGlobal(Offset(w * 0.65, 32));

    final gesture = await tester.startGesture(start);
    await gesture.moveTo(end);
    await tester.pump();

    expect(seeks, isEmpty, reason: '拖动过程中不应频繁触发 onSeek');

    await gesture.up();
    await tester.pump();

    expect(seeks, hasLength(1), reason: '松手后应提交一次 onSeek');
    expect(seeks.single, inInclusiveRange(0.55, 0.75));
    tester.view.reset();
  });

  testWidgets('点击按钮安全区缓冲带不会误触发 onSeek', (tester) async {
    final seeks = <double>[];
    await _pumpAt(tester, 960, onSeek: seeks.add);

    final queueFinder = find.descendant(
      of: find.byType(FusedControlDock),
      matching: find.byIcon(Icons.queue_music_rounded),
    );
    final queueBox = tester.renderObject<RenderBox>(queueFinder);
    final qw = queueBox.size.width;
    final qh = queueBox.size.height;
    final nearQueue = queueBox.localToGlobal(Offset(qw + 6, qh / 2));

    await tester.tapAt(nearQueue);
    await tester.pump();

    expect(seeks, isEmpty, reason: '按钮旁安全区内的误触点击不应跳转进度');
    tester.view.reset();
  });

  testWidgets('鼠标悬停在空白区可正常触发悬停预览且无异常', (tester) async {
    await _pumpAt(tester, 960);

    final finder = find.byType(FusedControlDock);
    final dockBox = tester.renderObject<RenderBox>(finder);
    final w = dockBox.size.width;
    final hoverPos = dockBox.localToGlobal(Offset(w * 0.35, 32));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: hoverPos);
    await tester.pump();
    expect(tester.takeException(), isNull);

    await mouse.moveTo(const Offset(0, 0));
    await tester.pump();
    expect(tester.takeException(), isNull);
    tester.view.reset();
  });
}
