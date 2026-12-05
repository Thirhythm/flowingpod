import 'dart:io';

import 'package:flowingpod/core/models/media_track.dart';

import 'storage_paths.dart';

/// Maps tracks to the audio files the downloader has written for them.
///
/// Downloads are named `artist - title.<ext>` (with ` (n)` suffixes on name
/// clashes), so a track can be located again without storing a separate index.
abstract final class LocalMedia {
  /// Audio container extensions a download may end up with.
  static const Set<String> extensions = {
    'aac',
    'flac',
    'm4a',
    'mp3',
    'ogg',
    'wav',
  };

  /// Highest ` (n)` clash suffix searched for.
  static const int _maxSuffix = 5;

  /// Replaces filesystem-hostile characters and caps the length.
  static String sanitize(String name) {
    final cleaned = name
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_')
        .trim();
    return cleaned.length <= 120 ? cleaned : cleaned.substring(0, 120);
  }

  /// Filename stem shared by downloads and lookups of [track].
  static String fileStem(MediaTrack track) {
    final base = sanitize(
      [
        track.artist,
        track.title,
      ].where((part) => part.trim().isNotEmpty).join(' - '),
    );
    return base.isEmpty ? '未知歌曲' : base;
  }

  /// Returns the first already-downloaded file for [track], or `null`.
  ///
  /// [directory] falls back to the default Music folder when empty, matching
  /// where downloads are saved by default.
  static Future<File?> find(MediaTrack track, String? directory) async {
    final folder = Directory(
      (directory == null || directory.trim().isEmpty)
          ? StoragePaths.defaultMusicDirectory
          : directory,
    );
    if (!await folder.exists()) return null;

    final stem = fileStem(track);
    for (final extension in extensions) {
      for (var suffix = 0; suffix <= _maxSuffix; suffix++) {
        final name = suffix == 0
            ? '$stem.$extension'
            : '$stem ($suffix).$extension';
        final candidate = File('${folder.path}${Platform.pathSeparator}$name');
        if (!await candidate.exists()) continue;
        final stat = await candidate.stat();
        if (stat.size > 0) return candidate;
      }
    }
    return null;
  }
}
