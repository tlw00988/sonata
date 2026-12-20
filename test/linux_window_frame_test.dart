import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sonata/widgets/linux_window_frame.dart';

void main() {
  group('isTilingWindowManager', () {
    test('detects Hyprland via instance signature or desktop env', () {
      expect(
        isTilingWindowManager(
          environment: {'HYPRLAND_INSTANCE_SIGNATURE': 'abc123'},
        ),
        isTrue,
      );
      expect(
        isTilingWindowManager(environment: {'XDG_CURRENT_DESKTOP': 'Hyprland'}),
        isTrue,
      );
    });

    test('detects Sway, Niri, i3, River, and X11 tiling WMs', () {
      expect(
        isTilingWindowManager(environment: {'SWAYSOCK': '/run/sway.sock'}),
        isTrue,
      );
      expect(
        isTilingWindowManager(environment: {'NIRI_SOCKET': '/run/niri.sock'}),
        isTrue,
      );
      expect(
        isTilingWindowManager(environment: {'I3SOCK': '/run/i3.sock'}),
        isTrue,
      );
      expect(
        isTilingWindowManager(
          environment: {'XDG_CURRENT_DESKTOP': 'ubuntu:river'},
        ),
        isTrue,
      );
      expect(
        isTilingWindowManager(environment: const {}, x11WmName: 'dwm'),
        isTrue,
      );
      expect(
        isTilingWindowManager(environment: const {}, x11WmName: 'bspwm'),
        isTrue,
      );
    });

    test('returns false for floating desktop environments', () {
      expect(
        isTilingWindowManager(
          environment: {'XDG_CURRENT_DESKTOP': 'GNOME'},
          x11WmName: 'GNOME Shell',
        ),
        isFalse,
      );
      expect(
        isTilingWindowManager(environment: {'XDG_CURRENT_DESKTOP': 'KDE'}),
        isFalse,
      );
      expect(
        isTilingWindowManager(environment: {'XDG_CURRENT_DESKTOP': 'XFCE'}),
        isFalse,
      );
      expect(isTilingWindowManager(environment: const {}), isFalse);
    });
  });

  group('LinuxWindowFrame', () {
    testWidgets('hides custom titlebar when forceShowTitlebar is false', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: LinuxWindowFrame(
            forceShowTitlebar: false,
            child: Scaffold(body: Text('Body')),
          ),
        ),
      );

      expect(find.text('Body'), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsNothing);
    });

    testWidgets('renders custom titlebar controls when enabled', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              LinuxWindowFrame(forceShowTitlebar: true, child: child!),
          home: const Scaffold(body: Text('Body')),
        ),
      );

      expect(find.text('Sonata'), findsOneWidget);
      expect(find.text('Body'), findsOneWidget);
      expect(find.byIcon(Icons.remove_rounded), findsOneWidget);
      expect(find.byIcon(Icons.crop_square_rounded), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    });
  });
}
