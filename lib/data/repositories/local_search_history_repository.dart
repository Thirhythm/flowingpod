import 'package:shared_preferences/shared_preferences.dart';

/// On-device record of the search keywords submitted from the search page,
/// newest first.
class LocalSearchHistoryRepository {
  LocalSearchHistoryRepository(this._prefs);

  static const String _key = 'local_search_history_v1';
  static const int _limit = 20;

  final SharedPreferences _prefs;

  List<String> load() => _prefs.getStringList(_key) ?? const [];

  /// Moves [keyword] to the front and returns the updated list.
  ///
  /// Searching the same keyword again refreshes its position instead of adding
  /// a duplicate.
  Future<List<String>> record(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return load();
    final keywords = [...load()]..remove(trimmed);
    keywords.insert(0, trimmed);
    if (keywords.length > _limit) {
      keywords.removeRange(_limit, keywords.length);
    }
    await _prefs.setStringList(_key, keywords);
    return keywords;
  }

  Future<List<String>> remove(String keyword) async {
    final keywords = [...load()]..remove(keyword);
    await _prefs.setStringList(_key, keywords);
    return keywords;
  }

  Future<void> clear() => _prefs.remove(_key);
}
