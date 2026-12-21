import 'json_utils.dart';

/// One timed lyric line, optionally with its translation.
class LyricLine {
  const LyricLine({required this.time, required this.text, this.translation});

  final Duration time;
  final String text;
  final String? translation;
}

/// Parsed lyrics of a song: timed lines in playback order.
class SongLyric {
  const SongLyric({this.lines = const []});

  final List<LyricLine> lines;

  bool get isEmpty => lines.isEmpty;

  /// Index of the line playing at [position], or `-1` before the first line.
  int activeIndexAt(Duration position) {
    var low = 0;
    var high = lines.length - 1;
    var result = -1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (lines[mid].time <= position) {
        result = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return result;
  }

  /// Parses an LRC document and merges the optional [translation] lines.
  ///
  /// Translation timestamps usually match the original ones exactly, but the
  /// API occasionally offsets them by a few milliseconds, so lines within
  /// [_translationTolerance] are treated as belonging together.
  factory SongLyric.parse({required String lrc, String translation = ''}) {
    final originals = _parseLrc(lrc);
    if (originals.isEmpty) return const SongLyric();
    final translated = _parseLrc(translation);
    var cursor = 0;
    final lines = <LyricLine>[];
    for (final entry in originals) {
      while (cursor + 1 < translated.length &&
          (translated[cursor + 1].time - entry.time).abs() <
              (translated[cursor].time - entry.time).abs()) {
        cursor++;
      }
      String? text;
      if (translated.isNotEmpty &&
          (translated[cursor].time - entry.time).abs() <=
              _translationTolerance) {
        text = translated[cursor].text;
      }
      lines.add(
        LyricLine(time: entry.time, text: entry.text, translation: text),
      );
    }
    return SongLyric(lines: lines);
  }

  /// Parses a Bilibili subtitle JSON document into timed lines.
  factory SongLyric.fromBiliSubtitle(Map<String, dynamic> json) {
    final lines = <LyricLine>[];
    for (final item in JsonUtils.list(json['body'])) {
      final text = JsonUtils.string(item['content']).trim();
      if (text.isEmpty) continue;
      final seconds = JsonUtils.decimal(item['from']);
      if (seconds < 0) continue;
      lines.add(
        LyricLine(
          time: Duration(milliseconds: (seconds * 1000).round()),
          text: text,
        ),
      );
    }
    lines.sort((a, b) => a.time.compareTo(b.time));
    return SongLyric(lines: lines);
  }

  static const Duration _translationTolerance = Duration(milliseconds: 500);

  static final RegExp _leadingTimeTag = RegExp(
    r'^\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]',
  );

  static List<_TimedText> _parseLrc(String source) {
    if (source.trim().isEmpty) return const [];
    final entries = <_TimedText>[];
    for (final raw in source.split('\n')) {
      var rest = raw.trimLeft();
      final times = <Duration>[];
      while (true) {
        final match = _leadingTimeTag.firstMatch(rest);
        if (match == null) break;
        times.add(_durationOf(match));
        rest = rest.substring(match.end);
      }
      if (times.isEmpty) continue;
      final text = rest.trim();
      if (text.isEmpty) continue;
      for (final time in times) {
        entries.add(_TimedText(time, text));
      }
    }
    entries.sort((a, b) => a.time.compareTo(b.time));
    return entries;
  }

  static Duration _durationOf(RegExpMatch match) {
    final minutes = int.parse(match.group(1)!);
    final seconds = int.parse(match.group(2)!);
    final fraction = match.group(3);
    final millis = switch (fraction?.length) {
      null => 0,
      1 => int.parse(fraction!) * 100,
      2 => int.parse(fraction!) * 10,
      _ => int.parse(fraction!.substring(0, 3)),
    };
    return Duration(minutes: minutes, seconds: seconds, milliseconds: millis);
  }
}

class _TimedText {
  const _TimedText(this.time, this.text);

  final Duration time;
  final String text;
}
