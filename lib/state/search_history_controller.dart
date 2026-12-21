import 'package:flowingpod/state/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Locally stored search keywords, shown on the search page while the query is
/// empty.
final NotifierProvider<SearchHistoryController, List<String>>
searchHistoryProvider =
    NotifierProvider<SearchHistoryController, List<String>>(
      SearchHistoryController.new,
    );

class SearchHistoryController extends Notifier<List<String>> {
  @override
  List<String> build() => ref.watch(localSearchHistoryRepositoryProvider).load();

  /// Moves [keyword] to the front of the history.
  Future<void> record(String keyword) async {
    final updated = await ref
        .read(localSearchHistoryRepositoryProvider)
        .record(keyword);
    if (ref.mounted) state = updated;
  }

  Future<void> remove(String keyword) async {
    final updated = await ref
        .read(localSearchHistoryRepositoryProvider)
        .remove(keyword);
    if (ref.mounted) state = updated;
  }

  Future<void> clear() async {
    await ref.read(localSearchHistoryRepositoryProvider).clear();
    if (ref.mounted) state = const [];
  }
}
