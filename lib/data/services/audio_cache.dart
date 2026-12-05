import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flowingpod/data/repositories/settings_repository.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Disk cache for streamed audio.
///
/// Tracks are written while they play (see `LockCachingAudioSource` usage in
/// the player), so replaying them needs no network. Files are evicted oldest
/// first once their total size exceeds the user's limit.
class AudioCache {
  // ignore: prefer_initializing_formals
  AudioCache(this._prefs, {Directory? directory}) : _directory = directory;

  static const String _suffix = '.audio';
  static const String _partialSuffix = '.part';
  static const String _mimeSuffix = '.mime';

  final SharedPreferences _prefs;
  final Directory? _directory;

  Directory? _resolvedDirectory;
  Future<void>? _pruning;
  bool _prepared = false;
  String? _activePath;
  final Set<String> _streaming = {};

  /// Marks the file the player is reading, so cleanup never deletes it out
  /// from under an active stream.
  void markActive(File? file) => _activePath = file?.path;

  bool _isActive(File file) {
    final active = _activePath;
    if (active == null) return false;
    return file.path == active ||
        file.path == '$active$_mimeSuffix' ||
        file.path == '$active$_partialSuffix';
  }

  /// Reserves [file] for a read-through cache download.
  ///
  /// Returns `false` while the same entry is already being written, or when a
  /// partial file from an earlier attempt is still present, so two downloads
  /// never append to one partial file.
  bool claimStream(File file) {
    final path = file.path;
    if (_streaming.contains(path)) return false;
    if (File('$path$_partialSuffix').existsSync()) return false;
    _streaming.add(path);
    return true;
  }

  /// Releases a claim taken by [claimStream] once the download finished or
  /// failed.
  void releaseStream(File file) => _streaming.remove(file.path);

  /// Cache directory under the platform's temporary storage.
  Future<Directory> _cacheDirectory() async {
    final resolved = _resolvedDirectory;
    if (resolved != null) return resolved;
    final directory =
        _directory ??
        Directory(
          '${(await getTemporaryDirectory()).path}'
          '${Platform.pathSeparator}audio_cache',
        );
    _resolvedDirectory = directory;
    return directory;
  }

  int get _limitBytes {
    final megabytes = SettingsRepository(_prefs).loadAudioCacheLimitMb();
    return (megabytes <= 0
            ? SettingsRepository.defaultAudioCacheLimitMb
            : megabytes) *
        1024 *
        1024;
  }

  /// Where the audio of [key] is cached once its download completes.
  Future<File> fileFor(String key) async {
    final directory = await _cacheDirectory();
    await directory.create(recursive: true);
    final name = sha1.convert(utf8.encode(key)).toString();
    return File('${directory.path}${Platform.pathSeparator}$name$_suffix');
  }

  /// The completed cache file for [key], if it exists.
  ///
  /// Touches the file so eviction keeps recently played tracks.
  Future<File?> find(String key) async {
    try {
      final file = await fileFor(key);
      if (!await file.exists()) return null;
      if (await file.length() <= 0) {
        await remove(file);
        return null;
      }
      await file.setLastModified(DateTime.now());
      return file;
    } on FileSystemException {
      return null;
    }
  }

  /// Deletes [file] together with its sidecar files.
  Future<void> remove(File file) async {
    for (final path in [file.path, '${file.path}$_mimeSuffix']) {
      try {
        final target = File(path);
        if (await target.exists()) await target.delete();
      } on FileSystemException {
        // Nothing to clean up if another process already removed it.
      }
    }
  }

  /// Total size of every file in the cache, including partial downloads.
  Future<int> usage() async {
    try {
      final directory = await _cacheDirectory();
      if (!await directory.exists()) return 0;
      var total = 0;
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) continue;
        try {
          total += await entity.length();
        } on FileSystemException {
          // Files removed while listing simply do not count.
        }
      }
      return total;
    } on Object {
      // Temporary storage may be unavailable in tests or before the first
      // platform call; a missing cache simply reports zero usage.
      return 0;
    }
  }

  /// Deletes every completed entry, keeping downloads still in progress.
  Future<void> clear() async {
    try {
      final directory = await _cacheDirectory();
      if (!await directory.exists()) return;
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File ||
            entity.path.endsWith(_partialSuffix) ||
            _isActive(entity)) {
          continue;
        }
        try {
          await entity.delete();
        } on FileSystemException {
          // An entry removed concurrently is already gone.
        }
      }
    } on Object {
      // Clearing an unavailable cache is a no-op.
    }
  }

  /// Removes partial downloads left by a previous session, then evicts
  /// completed entries above the configured limit.
  Future<void> initialize() async {
    if (_prepared) return;
    _prepared = true;
    try {
      final directory = await _cacheDirectory();
      if (!await directory.exists()) return;
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File || !entity.path.endsWith(_partialSuffix)) continue;
        try {
          await entity.delete();
        } on FileSystemException {
          // Already gone.
        }
      }
    } on Object {
      return;
    }
    await prune();
  }

  /// Evicts the least recently used files until the cache fits its limit.
  Future<void> prune() {
    final running = _pruning;
    if (running != null) return running;
    final future = _prune();
    _pruning = future;
    return future.whenComplete(() => _pruning = null);
  }

  Future<void> _prune() async {
    try {
      final directory = await _cacheDirectory();
      if (!await directory.exists()) return;

      final entries = <({File file, int size, DateTime modified})>[];
      var total = 0;
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File ||
            entity.path.endsWith(_partialSuffix) ||
            _isActive(entity)) {
          continue;
        }
        try {
          final size = await entity.length();
          entries.add((
            file: entity,
            size: size,
            modified: await entity.lastModified(),
          ));
          total += size;
        } on FileSystemException {
          // Skip files that vanish while listing.
        }
      }

      final limit = _limitBytes;
      if (total <= limit) return;

      entries.sort((a, b) => a.modified.compareTo(b.modified));
      for (final entry in entries) {
        if (total <= limit) break;
        try {
          await entry.file.delete();
          total -= entry.size;
        } on FileSystemException {
          // Nothing to reclaim from a file that is already gone.
        }
      }
    } on Object {
      // Eviction is best effort; playback never depends on it.
    }
  }
}
