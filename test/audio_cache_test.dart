import 'dart:io';
import 'dart:typed_data';

import 'package:flowingpod/data/repositories/settings_repository.dart';
import 'package:flowingpod/data/services/audio_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const int _megabyte = 1024 * 1024;

Future<AudioCache> _cache({
  int limitMb = 2,
  required Directory directory,
}) async {
  SharedPreferences.setMockInitialValues({
    SettingsRepository.audioCacheLimitKey: limitMb,
  });
  final prefs = await SharedPreferences.getInstance();
  return AudioCache(prefs, directory: directory);
}

Future<File> _entry(AudioCache cache, String key) async {
  final file = await cache.fileFor(key);
  await file.writeAsBytes(Uint8List(_megabyte));
  return file;
}

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('flowingpod_cache_test');
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('stores, finds and clears completed entries', () async {
    final cache = await _cache(directory: directory);
    final file = await _entry(cache, 'track-a|standard');

    expect(await cache.find('track-a|standard'), isNotNull);
    expect(await cache.find('other-track'), isNull);
    expect(await cache.usage(), _megabyte);

    await cache.clear();

    expect(await file.exists(), isFalse);
    expect(await cache.usage(), 0);
  });

  test('prunes the least recently used entries above the limit', () async {
    final cache = await _cache(directory: directory);
    final oldest = await _entry(cache, 'oldest');
    final middle = await _entry(cache, 'middle');
    final newest = await _entry(cache, 'newest');

    final now = DateTime.now();
    await oldest.setLastModified(now.subtract(const Duration(minutes: 3)));
    await middle.setLastModified(now.subtract(const Duration(minutes: 2)));
    await newest.setLastModified(now.subtract(const Duration(minutes: 1)));

    await cache.prune();

    expect(await oldest.exists(), isFalse);
    expect(await middle.exists(), isTrue);
    expect(await newest.exists(), isTrue);
    expect(await cache.usage(), lessThanOrEqualTo(2 * _megabyte));
  });

  test('keeps downloads still in progress when clearing', () async {
    final cache = await _cache(directory: directory);
    final completed = await _entry(cache, 'completed');
    final partial = File('${completed.path}.part');
    await partial.writeAsBytes(Uint8List(1024));

    await cache.clear();

    expect(await completed.exists(), isFalse);
    expect(await partial.exists(), isTrue);
  });

  test('never deletes the entry playback is using', () async {
    final cache = await _cache(directory: directory);
    final active = await _entry(cache, 'active');
    final idle = await _entry(cache, 'idle');
    cache.markActive(active);

    await cache.clear();

    expect(await active.exists(), isTrue);
    expect(await idle.exists(), isFalse);

    cache.markActive(null);
    await cache.clear();

    expect(await active.exists(), isFalse);
  });

  test('claims a cache file only once until the download finishes', () async {
    final cache = await _cache(directory: directory);
    final file = await cache.fileFor('song|standard');

    expect(cache.claimStream(file), isTrue);
    expect(cache.claimStream(file), isFalse);

    cache.releaseStream(file);
    expect(cache.claimStream(file), isTrue);

    cache.releaseStream(file);
    await File('${file.path}.part').writeAsBytes(Uint8List(16));
    expect(cache.claimStream(file), isFalse);
  });
}
