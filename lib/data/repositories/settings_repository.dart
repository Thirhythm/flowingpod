import 'dart:convert';

import 'package:flowingpod/core/models/app_theme_mode.dart';
import 'package:flowingpod/core/models/audio_effect_settings.dart';
import 'package:flowingpod/core/models/bili_audio_quality.dart';
import 'package:flowingpod/core/models/json_utils.dart';
import 'package:flowingpod/core/models/netease_quality.dart';
import 'package:flowingpod/core/models/update_check_frequency.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// App preferences that are not tied to a Bilibili session.
class SettingsRepository {
  SettingsRepository(this._prefs);

  static const String _autoOpenPlayerKey = 'settings_auto_open_player_v1';
  static const String _themeModeKey = 'settings_theme_mode_v1';
  static const String _dynamicColorKey = 'settings_dynamic_color_v1';
  static const String _audioEffectsKey = 'settings_audio_effects_v1';

  /// Read by the audio service at startup, before the settings UI exists.
  static const String volumeLevelingKey = 'settings_volume_leveling_v1';

  static const String _downloadDirectoryKey = 'settings_download_directory_v1';

  static const String _updateFrequencyKey = 'settings_update_frequency_v1';
  static const String _lastUpdateCheckKey = 'settings_last_update_check_v1';
  static const String _biliSubtitleLanKey = 'settings_bili_subtitle_lan_v1';

  static const String audioCacheLimitKey = 'settings_audio_cache_limit_mb_v1';

  /// Bounds and default of the playback cache, in megabytes.
  static const int defaultAudioCacheLimitMb = 1024;
  static const int minAudioCacheLimitMb = 128;
  static const int maxAudioCacheLimitMb = 4096;

  final SharedPreferences _prefs;

  /// Whether tapping a track should open the full screen player right away.
  bool loadAutoOpenPlayer() => _prefs.getBool(_autoOpenPlayerKey) ?? false;

  Future<void> setAutoOpenPlayer(bool value) =>
      _prefs.setBool(_autoOpenPlayerKey, value);

  /// Brightness the app should use; follows the system until changed.
  AppThemeMode loadThemeMode() =>
      AppThemeMode.fromStorage(_prefs.getString(_themeModeKey));

  Future<void> setThemeMode(AppThemeMode mode) =>
      _prefs.setString(_themeModeKey, mode.name);

  /// Whether the theme should follow the system wallpaper/accent colour.
  bool loadDynamicColor() => _prefs.getBool(_dynamicColorKey) ?? false;

  Future<void> setDynamicColor(bool value) =>
      _prefs.setBool(_dynamicColorKey, value);

  /// Whether playback evens out the loudness of different tracks.
  bool loadVolumeLeveling() => _prefs.getBool(volumeLevelingKey) ?? false;

  Future<void> setVolumeLeveling(bool value) =>
      _prefs.setBool(volumeLevelingKey, value);

  /// Equalizer and loudness enhancer preferences.
  AudioEffectSettings loadAudioEffects() {
    final raw = _prefs.getString(_audioEffectsKey);
    if (raw == null || raw.isEmpty) return const AudioEffectSettings();
    try {
      return AudioEffectSettings.fromJson(JsonUtils.map(jsonDecode(raw)));
    } on FormatException {
      return const AudioEffectSettings();
    }
  }

  Future<void> setAudioEffects(AudioEffectSettings settings) =>
      _prefs.setString(_audioEffectsKey, jsonEncode(settings.toJson()));

  /// Folder downloads are saved to; `null` means the default Music folder.
  String? loadDownloadDirectory() => _prefs.getString(_downloadDirectoryKey);

  Future<void> setDownloadDirectory(String? path) => path == null
      ? _prefs.remove(_downloadDirectoryKey)
      : _prefs.setString(_downloadDirectoryKey, path);

  /// How often the release feed is polled for a newer version.
  UpdateCheckFrequency loadUpdateFrequency() =>
      UpdateCheckFrequency.fromStorage(_prefs.getString(_updateFrequencyKey));

  Future<void> setUpdateFrequency(UpdateCheckFrequency frequency) =>
      _prefs.setString(_updateFrequencyKey, frequency.name);

  /// When the release feed was last queried successfully; `null` if never.
  DateTime? loadLastUpdateCheck() {
    final millis = _prefs.getInt(_lastUpdateCheckKey);
    if (millis == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(millis);
  }

  Future<void> setLastUpdateCheck(DateTime time) =>
      _prefs.setInt(_lastUpdateCheckKey, time.millisecondsSinceEpoch);

  /// Size limit of the playback cache in megabytes.
  int loadAudioCacheLimitMb() =>
      _prefs.getInt(audioCacheLimitKey) ?? defaultAudioCacheLimitMb;

  Future<void> setAudioCacheLimitMb(int megabytes) =>
      _prefs.setInt(audioCacheLimitKey, megabytes);

  /// Sound quality to request for NetEase songs.
  NeteaseQuality loadNeteaseQuality() =>
      NeteaseQuality.fromStorage(_prefs.getString(NeteaseQuality.storageKey));

  Future<void> setNeteaseQuality(NeteaseQuality quality) =>
      _prefs.setString(NeteaseQuality.storageKey, quality.name);

  /// Preferred sound quality for Bilibili streams.
  BiliAudioQuality loadBiliQuality() => BiliAudioQuality.fromStorage(
    _prefs.getString(BiliAudioQuality.storageKey),
  );

  Future<void> setBiliQuality(BiliAudioQuality quality) =>
      _prefs.setString(BiliAudioQuality.storageKey, quality.name);

  /// Subtitle language the user last picked for Bilibili lyrics; `null` keeps
  /// the automatic choice.
  String? loadBiliSubtitleLan() {
    final value = _prefs.getString(_biliSubtitleLanKey);
    return value == null || value.isEmpty ? null : value;
  }

  Future<void> setBiliSubtitleLan(String? lan) => lan == null || lan.isEmpty
      ? _prefs.remove(_biliSubtitleLanKey)
      : _prefs.setString(_biliSubtitleLanKey, lan);
}
