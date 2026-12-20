import 'package:material_ui/material_ui.dart';
import '../l10n/app_localizations.dart';

class LyricsView extends StatelessWidget {
  final String? lyrics;
  final TextStyle? style;
  final TextStyle? timestampStyle;
  final double lineHeight;
  final EdgeInsetsGeometry? padding;

  const LyricsView({
    super.key,
    this.lyrics,
    this.style,
    this.timestampStyle,
    this.lineHeight = 1.5,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final defaultStyle = TextStyle(
      color: colorScheme.onSurfaceVariant,
      fontSize: 15,
      height: lineHeight,
    );
    final defaultTimestampStyle = TextStyle(
      color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
      fontSize: 12,
      fontFamily: 'monospace',
    );

    if (lyrics == null || lyrics!.trim().isEmpty) {
      return Center(
        child: Padding(
          padding: padding ?? const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lyrics_outlined,
                size: 48,
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.3),
              ),
              const SizedBox(height: 16),
              Text(
                AppLocalizations.of(context)!.noLyricsAvailable,
                style: defaultStyle.copyWith(
                  color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final lines = _parseLyrics(lyrics!);

    return SingleChildScrollView(
      padding:
          padding ?? const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: lines.map((line) {
          if (line.isTimestamp) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                line.text,
                style: timestampStyle ?? defaultTimestampStyle,
              ),
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(line.text, style: style ?? defaultStyle),
          );
        }).toList(),
      ),
    );
  }

  List<_LyricLine> _parseLyrics(String lyrics) {
    final lines = <_LyricLine>[];
    final regex = RegExp(r'\[(\d{2}:\d{2}\.\d{2,3})\]');

    for (final rawLine in lyrics.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      final matches = regex.allMatches(line);
      if (matches.isNotEmpty) {
        var lastEnd = 0;
        for (final match in matches) {
          if (match.start > lastEnd) {
            final text = line.substring(lastEnd, match.start).trim();
            if (text.isNotEmpty) {
              lines.add(_LyricLine(text: text, isTimestamp: false));
            }
          }
          lines.add(_LyricLine(text: match.group(0)!, isTimestamp: true));
          lastEnd = match.end;
        }
        if (lastEnd < line.length) {
          final text = line.substring(lastEnd).trim();
          if (text.isNotEmpty) {
            lines.add(_LyricLine(text: text, isTimestamp: false));
          }
        }
      } else {
        lines.add(_LyricLine(text: line, isTimestamp: false));
      }
    }
    return lines;
  }
}

class _LyricLine {
  final String text;
  final bool isTimestamp;

  _LyricLine({required this.text, required this.isTimestamp});
}

/// Parsed lyric line with optional translation (matched by identical/adjacent
/// timestamp in bilingual LRC files).
class ParsedLyricLine {
  final String text;
  final String? translation;
  final int timeMs;

  const ParsedLyricLine({
    required this.text,
    this.translation,
    required this.timeMs,
  });

  bool get isSynced => timeMs >= 0;
}

/// Parses LRC or plain-text lyrics cleanly:
/// - Supports single and multi-timestamp lines (`[00:10.00][01:20.00]Chorus`)
/// - Drops LRC metadata headers (`[ti:...]`, `[ar:...]`, `[al:...]`, etc.)
/// - Groups same-timestamp lines into a primary line + optional translation
/// - Preserves plain unsynced lines with `timeMs = -1` in original order
List<ParsedLyricLine> parseSyncedLyricsLines(String lyrics) {
  final timestampRegex = RegExp(r'\[(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]');
  final metadataRegex = RegExp(r'^\[[a-zA-Z]+:[^\]]*\]$');
  final rawEntries = <({String text, int timeMs})>[];
  var hasSynced = false;

  for (final rawLine in lyrics.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;

    final matches = timestampRegex.allMatches(line).toList();
    if (matches.isNotEmpty) {
      hasSynced = true;
      final text = line.replaceAll(timestampRegex, '').trim();
      if (text.isEmpty) continue;
      for (final match in matches) {
        final minutes = int.parse(match.group(1)!);
        final seconds = int.parse(match.group(2)!);
        final frac = match.group(3);
        final millis = switch (frac?.length) {
          1 => int.parse(frac!) * 100,
          2 => int.parse(frac!) * 10,
          3 => int.parse(frac!),
          _ => 0,
        };
        final timeMs = (minutes * 60 + seconds) * 1000 + millis;
        rawEntries.add((text: text, timeMs: timeMs));
      }
    } else if (!metadataRegex.hasMatch(line)) {
      rawEntries.add((text: line, timeMs: -1));
    }
  }

  if (!hasSynced) {
    return rawEntries
        .map((e) => ParsedLyricLine(text: e.text, timeMs: -1))
        .toList();
  }

  final synced = rawEntries.where((e) => e.timeMs >= 0).toList()
    ..sort((a, b) => a.timeMs.compareTo(b.timeMs));

  // Merge same-timestamp lines into (text, translation) pairs.
  final merged = <ParsedLyricLine>[];
  for (final entry in synced) {
    if (merged.isNotEmpty &&
        merged.last.translation == null &&
        (entry.timeMs - merged.last.timeMs).abs() <= 50 &&
        entry.text != merged.last.text) {
      final prev = merged.removeLast();
      merged.add(
        ParsedLyricLine(
          text: prev.text,
          translation: entry.text,
          timeMs: prev.timeMs,
        ),
      );
    } else {
      merged.add(ParsedLyricLine(text: entry.text, timeMs: entry.timeMs));
    }
  }
  return merged;
}

/// Centered synced lyrics with viewport-center scrolling and fade mask.
/// Active lyric scrolls to the vertical center of the viewport.
class CenteredSyncedLyrics extends StatefulWidget {
  final String? lyrics;
  final Duration currentPosition;
  final Color themeColor;
  final bool showTranslations;

  const CenteredSyncedLyrics({
    super.key,
    this.lyrics,
    required this.currentPosition,
    required this.themeColor,
    this.showTranslations = true,
  });

  @override
  State<CenteredSyncedLyrics> createState() => _CenteredSyncedLyricsState();
}

class _CenteredSyncedLyricsState extends State<CenteredSyncedLyrics> {
  final ScrollController _scrollController = ScrollController();
  late List<ParsedLyricLine> _lines;
  int _activeIndex = -1;

  bool get _hasSyncedLines => _lines.any((line) => line.isSynced);

  @override
  void initState() {
    super.initState();
    _lines = parseSyncedLyricsLines(widget.lyrics ?? '');
    _updateActiveIndex();
  }

  @override
  void didUpdateWidget(covariant CenteredSyncedLyrics oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lyrics != widget.lyrics) {
      _lines = parseSyncedLyricsLines(widget.lyrics ?? '');
      _activeIndex = -1;
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
      _updateActiveIndex();
    } else if (oldWidget.currentPosition != widget.currentPosition) {
      _updateActiveIndex();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _updateActiveIndex() {
    if (!_hasSyncedLines) {
      if (_activeIndex != -1) {
        setState(() => _activeIndex = -1);
      }
      return;
    }

    final posMs = widget.currentPosition.inMilliseconds;
    int newIndex = -1;

    for (int i = 0; i < _lines.length; i++) {
      if (_lines[i].timeMs <= posMs) {
        newIndex = i;
      } else {
        break;
      }
    }

    if (newIndex != _activeIndex) {
      setState(() => _activeIndex = newIndex);
      if (newIndex >= 0) {
        _scrollToActive(newIndex);
      }
    }
  }

  void _scrollToActive(int index) {
    if (!_scrollController.hasClients) return;

    final viewportHeight = _scrollController.position.viewportDimension;
    final topPadding = viewportHeight * 0.42;
    final hasTranslation =
        widget.showTranslations && _lines.any((l) => l.translation != null);
    final estimatedItemHeight = hasTranslation ? 68.0 : 46.0;
    final targetOffset =
        topPadding +
        (index * estimatedItemHeight) -
        (viewportHeight * 0.5) +
        (estimatedItemHeight * 0.5);

    _scrollController.animateTo(
      targetOffset.clamp(0.0, _scrollController.position.maxScrollExtent),
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_lines.isEmpty) {
      return Center(
        child: Text(
          AppLocalizations.of(context)!.noLyricsAvailable,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.5),
            fontSize: 16,
          ),
        ),
      );
    }

    final synced = _hasSyncedLines;

    return LayoutBuilder(
      builder: (context, constraints) {
        final verticalPadding = synced
            ? (constraints.maxHeight * 0.42).clamp(48.0, 220.0)
            : 24.0;

        return ShaderMask(
          shaderCallback: (Rect bounds) {
            return LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: const [
                Colors.transparent,
                Colors.black,
                Colors.black,
                Colors.transparent,
              ],
              stops: const [0.0, 0.14, 0.86, 1.0],
            ).createShader(bounds);
          },
          blendMode: BlendMode.dstIn,
          child: ListView.builder(
            controller: _scrollController,
            padding: EdgeInsets.symmetric(vertical: verticalPadding),
            itemCount: _lines.length,
            itemBuilder: (context, index) {
              final line = _lines[index];
              final isActive = synced && index == _activeIndex;
              final showTrans =
                  widget.showTranslations && line.translation != null;

              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeOut,
                      style: TextStyle(
                        fontSize: isActive ? 20 : 17,
                        fontWeight: isActive
                            ? FontWeight.w700
                            : FontWeight.w400,
                        height: 1.5,
                        color: isActive
                            ? Colors.white
                            : Colors.white.withValues(
                                alpha: synced ? 0.35 : 0.82,
                              ),
                        shadows: isActive
                            ? [
                                Shadow(
                                  color: Colors.white.withValues(alpha: 0.7),
                                  blurRadius: 24,
                                ),
                                Shadow(
                                  color: widget.themeColor.withValues(
                                    alpha: 0.6,
                                  ),
                                  blurRadius: 16,
                                ),
                              ]
                            : null,
                      ),
                      child: Text(line.text),
                    ),
                    if (showTrans) ...[
                      const SizedBox(height: 2),
                      Text(
                        line.translation!,
                        style: TextStyle(
                          fontSize: isActive ? 14 : 13,
                          height: 1.4,
                          color: Colors.white.withValues(
                            alpha: isActive ? 0.78 : 0.28,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class SyncedLyricsView extends StatefulWidget {
  final String? lyrics;
  final Duration currentPosition;
  final TextStyle? style;
  final TextStyle? activeStyle;
  final TextStyle? timestampStyle;
  final double lineHeight;
  final EdgeInsetsGeometry? padding;

  const SyncedLyricsView({
    super.key,
    this.lyrics,
    required this.currentPosition,
    this.style,
    this.activeStyle,
    this.timestampStyle,
    this.lineHeight = 1.5,
    this.padding,
  });

  @override
  State<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<SyncedLyricsView> {
  late List<ParsedLyricLine> _syncedLines;
  int _activeIndex = -1;

  @override
  void initState() {
    super.initState();
    _syncedLines = parseSyncedLyricsLines(widget.lyrics ?? '');
    _updateActiveIndex();
  }

  @override
  void didUpdateWidget(covariant SyncedLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lyrics != widget.lyrics) {
      _syncedLines = parseSyncedLyricsLines(widget.lyrics ?? '');
      _activeIndex = -1;
    }
    _updateActiveIndex();
  }

  void _updateActiveIndex() {
    if (!_syncedLines.any((l) => l.isSynced)) {
      if (_activeIndex != -1) {
        setState(() => _activeIndex = -1);
      }
      return;
    }

    final positionMs = widget.currentPosition.inMilliseconds;
    int newIndex = -1;

    for (int i = 0; i < _syncedLines.length; i++) {
      if (_syncedLines[i].timeMs <= positionMs) {
        newIndex = i;
      } else {
        break;
      }
    }

    if (newIndex != _activeIndex) {
      setState(() {
        _activeIndex = newIndex;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final defaultStyle = TextStyle(
      color: colorScheme.onSurfaceVariant,
      fontSize: 15,
      height: widget.lineHeight,
    );
    final defaultActiveStyle = TextStyle(
      color: colorScheme.primary,
      fontSize: 16,
      fontWeight: FontWeight.w500,
      height: widget.lineHeight,
    );

    if (_syncedLines.isEmpty) {
      return LyricsView(
        lyrics: widget.lyrics,
        style: widget.style,
        timestampStyle: widget.timestampStyle,
        lineHeight: widget.lineHeight,
        padding: widget.padding,
      );
    }

    return SingleChildScrollView(
      padding:
          widget.padding ??
          const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: _syncedLines.asMap().entries.map((entry) {
          final index = entry.key;
          final line = entry.value;
          final isActive = index == _activeIndex;

          return AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 200),
            style: isActive
                ? (widget.activeStyle ?? defaultActiveStyle)
                : (widget.style ?? defaultStyle),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(line.text),
            ),
          );
        }).toList(),
      ),
    );
  }
}
