import 'package:material_ui/material_ui.dart';

/// 遥控器 / 键盘方向键焦点高亮外框。
///
/// 仅用于视觉反馈：`canRequestFocus: false` 让它不参与焦点遍历，真正的焦点
/// 仍落在子控件（如 InkWell、ListTile、按钮）上；描边通过 `Positioned.fill`
/// 叠加在最上层，不会改变子控件尺寸或触发溢出。
class FocusHighlight extends StatefulWidget {
  const FocusHighlight({
    super.key,
    required this.child,
    this.borderRadius = 12,
  });

  final Widget child;
  final double borderRadius;

  @override
  State<FocusHighlight> createState() => _FocusHighlightState();
}

class _FocusHighlightState extends State<FocusHighlight> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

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
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(widget.borderRadius),
                  border: Border.all(
                    color: _focused ? colorScheme.primary : Colors.transparent,
                    width: 2,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
