import 'package:flowingpod/core/models/player_state.dart';
import 'package:flowingpod/core/models/track_source.dart';
import 'package:flowingpod/data/repositories/local_search_history_repository.dart';
import 'package:flowingpod/features/search/search_page.dart';
import 'package:flowingpod/state/player_controller.dart';
import 'package:flowingpod/state/providers.dart';
// Material also exports a `SearchController`, hence the prefix.
import 'package:flowingpod/state/search_controller.dart' as search_state;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Records the keyword it was asked to search without touching the network.
class _RecordingSearch extends search_state.SearchController {
  _RecordingSearch(super.source, this.searched);

  final List<String> searched;

  @override
  search_state.SearchState build() => search_state.SearchState(source: source);

  @override
  Future<void> search(String keyword) async {
    final trimmed = keyword.trim();
    searched.add(trimmed);
    state = search_state.SearchState(source: source, keyword: trimmed);
  }
}

class _IdlePlayer extends PlayerController {
  @override
  PlayerState build() => const PlayerState();
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  group('LocalSearchHistoryRepository', () {
    test('stores newest first and moves repeats to the front', () async {
      final repository = LocalSearchHistoryRepository(prefs);
      await repository.record('周杰伦');
      await repository.record('taylor');
      await repository.record(' 周杰伦 ');

      final reloaded = LocalSearchHistoryRepository(prefs).load();
      expect(reloaded, ['周杰伦', 'taylor']);
    });

    test('ignores blank keywords', () async {
      final repository = LocalSearchHistoryRepository(prefs);
      await repository.record('   ');

      expect(repository.load(), isEmpty);
    });

    test('keeps at most 20 keywords', () async {
      final repository = LocalSearchHistoryRepository(prefs);
      for (var i = 0; i < 25; i++) {
        await repository.record('关键词$i');
      }

      final keywords = repository.load();
      expect(keywords.length, 20);
      expect(keywords.first, '关键词24');
      expect(keywords.contains('关键词0'), isFalse);
    });

    test('removes a single keyword and clears everything', () async {
      final repository = LocalSearchHistoryRepository(prefs);
      await repository.record('a');
      await repository.record('b');
      await repository.record('c');

      expect(await repository.remove('b'), ['c', 'a']);
      expect(LocalSearchHistoryRepository(prefs).load(), ['c', 'a']);

      await repository.clear();
      expect(LocalSearchHistoryRepository(prefs).load(), isEmpty);
    });
  });

  group('SearchPage history', () {
    Widget wrap(List<String> searched) => ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        playerStateProvider.overrideWith(_IdlePlayer.new),
        for (final source in TrackSource.values)
          search_state.searchControllerProvider(source).overrideWith(
            () => _RecordingSearch(source, searched),
          ),
      ],
      child: const MaterialApp(home: SearchPage()),
    );

    testWidgets('submitting a search records it and shows it when empty', (
      tester,
    ) async {
      final searched = <String>[];
      await tester.pumpWidget(wrap(searched));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '周杰伦');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(searched, ['周杰伦']);

      // Clear the field: the history list shows the submitted keyword.
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();

      expect(find.text('搜索历史'), findsOneWidget);
      expect(find.text('周杰伦'), findsOneWidget);
    });

    testWidgets('tapping a history entry searches it again', (tester) async {
      final repository = LocalSearchHistoryRepository(prefs);
      await repository.record('旧关键词');

      final searched = <String>[];
      await tester.pumpWidget(wrap(searched));
      await tester.pumpAndSettle();

      await tester.tap(find.text('旧关键词'));
      await tester.pumpAndSettle();

      expect(searched, ['旧关键词']);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        '旧关键词',
      );
    });

    testWidgets('deleting one entry leaves the others intact', (tester) async {
      final repository = LocalSearchHistoryRepository(prefs);
      await repository.record('保留');
      await repository.record('删除');

      await tester.pumpWidget(wrap([]));
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.ancestor(of: find.text('删除'), matching: find.byType(ListTile)),
          matching: find.byTooltip('删除'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('删除'), findsNothing);
      expect(find.text('保留'), findsOneWidget);
      expect(LocalSearchHistoryRepository(prefs).load(), ['保留']);
    });

    testWidgets('clearing asks for confirmation before wiping history', (
      tester,
    ) async {
      final repository = LocalSearchHistoryRepository(prefs);
      await repository.record('a');
      await repository.record('b');

      await tester.pumpWidget(wrap([]));
      await tester.pumpAndSettle();

      await tester.tap(find.text('清空'));
      await tester.pumpAndSettle();
      expect(find.text('清空搜索历史'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(LocalSearchHistoryRepository(prefs).load(), ['b', 'a']);

      await tester.tap(find.text('清空'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('清空'),
        ),
      );
      await tester.pumpAndSettle();

      expect(LocalSearchHistoryRepository(prefs).load(), isEmpty);
      expect(find.text('搜索历史'), findsNothing);
      expect(find.text('输入关键词搜索'), findsOneWidget);
    });
  });
}
