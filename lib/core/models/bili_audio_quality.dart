/// Sound quality levels of Bilibili's DASH audio streams.
///
/// Declared from lowest to highest, so [index] doubles as the ranking used to
/// cap which stream is picked for playback.
enum BiliAudioQuality {
  k64(30216, '64K'),
  k132(30232, '132K'),
  k192(30280, '192K'),
  hires(30251, 'Hi-Res');

  const BiliAudioQuality(this.qualityId, this.label);

  /// DASH audio quality id (`dash.audio[].id`).
  final int qualityId;

  /// Chinese label shown in the player UI.
  final String label;

  /// Streaming defaults to 192K: the sweet spot between quality and stability.
  static const BiliAudioQuality fallback = BiliAudioQuality.k192;

  /// Preference key inside [SharedPreferences].
  static const String storageKey = 'settings_bili_quality_v1';

  /// Reads a stored preference, falling back to [fallback] for unknown values.
  static BiliAudioQuality fromStorage(Object? value) {
    final text = value?.toString();
    return values.firstWhere(
      (quality) => quality.name == text || quality.qualityId.toString() == text,
      orElse: () => fallback,
    );
  }

  /// Maps a DASH audio quality id, or `null` when it is not a standard level.
  static BiliAudioQuality? fromId(int qualityId) {
    for (final quality in values) {
      if (quality.qualityId == qualityId) return quality;
    }
    return null;
  }

  /// One step down, or `null` at the lowest level.
  BiliAudioQuality? get lower => index == 0 ? null : values[index - 1];
}
