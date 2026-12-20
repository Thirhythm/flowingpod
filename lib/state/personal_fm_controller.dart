import 'dart:async';

import 'package:flowingpod/core/api/api_exception.dart';
import 'package:flowingpod/core/models/media_track.dart';
import 'package:flowingpod/core/models/player_state.dart';
import 'package:flowingpod/state/netease_auth_controller.dart';
import 'package:flowingpod/state/player_controller.dart';
import 'package:flowingpod/state/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// UI state of the 网易云私人漫游 entry on the home page.
class PersonalFmState {
  const PersonalFmState({this.starting = false, this.error});

  /// A first batch is being fetched; the entry must not start a second one.
  final bool starting;

  /// Why the last start failed, shown to the user; `null` after a success.
  final String? error;
}

final NotifierProvider<PersonalFmController, PersonalFmState>
personalFmProvider = NotifierProvider<PersonalFmController, PersonalFmState>(
  PersonalFmController.new,
);

/// Starts 网易云私人漫游 and keeps the radio going while it plays.
///
/// 私人漫游 is served in small batches: each request returns a few songs picked
/// from the account's taste. [start] replaces the queue with the first batch;
/// while that batch plays out, the next one is fetched ahead and appended, so
/// the radio continues without a gap or looping back to the first songs.
class PersonalFmController extends Notifier<PersonalFmState> {
  /// How many queued songs may remain after the current one before the next
  /// batch is requested. Fetching one song ahead leaves room for the request
  /// to finish while the current song still plays.
  static const int _refillAhead = 1;

  /// How many requests to spend looking for songs that are not queued yet.
  static const int _maxFetchAttempts = 3;

  /// Ids of every song this radio session has queued. A queue still belongs
  /// to the radio while its current song is one of them, so the next batch is
  /// only appended to the session it belongs to — not to a playlist the user
  /// started afterwards.
  Set<String> _radioIds = {};

  /// Whether the player has reported the radio's own queue since this session
  /// started. Until then a state naming another queue is the stale one left
  /// over from before the start, not the user choosing something else.
  bool _radioObserved = false;

  bool _refilling = false;
  bool _refillPending = false;

  /// Bumped by every [start] (and by signing out), so a refill can tell that
  /// the session it was fetching for has been replaced while in flight.
  int _session = 0;

  @override
  PersonalFmState build() {
    // A radio session belongs to the account it was started for, so signing
    // out ends it.
    ref.listen<bool>(neteaseAuthProvider.select((state) => state.isLoggedIn), (
      _,
      loggedIn,
    ) {
      if (loggedIn) return;
      _session++;
      _radioIds = {};
      _radioObserved = false;
      if (state.starting) state = const PersonalFmState();
    });
    ref.listen<PlayerState>(playerStateProvider, (_, next) {
      _onPlayerState(next);
    });
    return const PersonalFmState();
  }

  /// Fetches the first batch and starts playing it.
  ///
  /// Returns whether the radio started; a failure is kept in [state.error].
  /// Callers are expected to have made sure the NetEase account is signed in.
  Future<bool> start() async {
    if (state.starting) return false;
    if (!ref.read(neteaseAuthProvider).isLoggedIn) return false;
    state = const PersonalFmState(starting: true);
    // Detach the previous radio session right away: a refill still in flight
    // for it must not append songs to the queue the new session is about to
    // replace, and a stale queue must not trigger refills while we wait.
    _session++;
    final session = _session;
    _radioIds = {};
    _radioObserved = false;
    try {
      final tracks = await ref
          .read(neteaseRepositoryProvider)
          .fetchPersonalFm();
      if (!ref.mounted || _session != session) return false;
      final first = _withoutRepeats(tracks, const {});
      if (first.isEmpty) {
        state = const PersonalFmState(error: '暂时没有可漫游的歌曲，请稍后再试');
        return false;
      }
      final ids = {for (final track in first) track.id};
      await ref.read(playerStateProvider.notifier).playTracks(first);
      if (!ref.mounted || _session != session) return false;
      _radioIds = ids;
      state = const PersonalFmState();
      // The player may not have broadcast the new queue yet, so this look at
      // its current state must not detach the session just created. The
      // listener picks the queue up as soon as the player announces it.
      _onPlayerState(ref.read(playerStateProvider), detachIfForeign: false);
      return true;
    } on BiliApiException catch (error) {
      if (ref.mounted && _session == session) {
        state = PersonalFmState(error: error.message);
      }
      return false;
    } catch (_) {
      if (ref.mounted && _session == session) {
        state = const PersonalFmState(error: '开启私人漫游失败，请稍后重试');
      }
      return false;
    }
  }

  /// Appends the next batch as soon as the current song is one of the last
  /// [_refillAhead] queued entries.
  void _onPlayerState(PlayerState next, {bool detachIfForeign = true}) {
    final ids = _radioIds;
    if (ids.isEmpty) return;
    final current = next.currentTrack;
    if (current == null) {
      // Right after a start the player may still hold the empty state it had
      // before the new queue was announced; only a cleared queue ends the
      // session, and only when this is a fresh state rather than that look.
      if (detachIfForeign && next.queue.isEmpty) _radioIds = {};
      return;
    }
    if (!ids.contains(current.id)) {
      // The user moved on to another queue; this radio session is over. This
      // is checked even while a refill is in flight, so its result cannot be
      // appended to the new queue. Right after a start the player may still
      // report the previous queue for a moment: wait for the announcement of
      // the new one instead of acting on the stale state.
      if (detachIfForeign && _radioObserved) {
        _radioIds = {};
        _radioObserved = false;
      }
      return;
    }
    _radioObserved = true;
    if (_refilling) return;
    final remaining = next.queue.length - 1 - next.currentIndex;
    if (remaining > _refillAhead) return;
    unawaited(_refill(ids));
  }

  Future<void> _refill(Set<String> ids) async {
    if (_refilling) {
      _refillPending = true;
      return;
    }
    _refilling = true;
    final session = _session;
    final startedFor = ref.read(playerStateProvider).currentTrack?.id;
    var appended = false;
    try {
      if (!ref.read(neteaseAuthProvider).isLoggedIn) return;
      final repository = ref.read(neteaseRepositoryProvider);
      final added = <MediaTrack>[];
      for (var attempt = 0; attempt < _maxFetchAttempts; attempt++) {
        final batch = await repository.fetchPersonalFm();
        if (!ref.mounted || _session != session) return;
        if (!identical(ids, _radioIds)) return;
        added.addAll(_withoutRepeats(batch, ids));
        if (added.isNotEmpty) break;
      }
      if (added.isEmpty) return;
      ids.addAll(added.map((track) => track.id));
      await ref.read(playerStateProvider.notifier).appendTracks(added);
      appended = true;
    } on BiliApiException {
      // Best effort: the next song change tries again.
    } catch (_) {
      // A failed refill must never interrupt what is playing.
    } finally {
      _refilling = false;
      // A start that replaced the queue while this refill was in flight
      // missed its chance to schedule the next batch; give it one now.
      final pending = _refillPending;
      _refillPending = false;
      if (ref.mounted) {
        if (appended ||
            pending ||
            _session != session ||
            ref.read(playerStateProvider).currentTrack?.id != startedFor) {
          _onPlayerState(ref.read(playerStateProvider));
        }
      }
    }
  }

  /// [tracks] without the ones already in [seen] or repeated inside the batch.
  List<MediaTrack> _withoutRepeats(
    Iterable<MediaTrack> tracks,
    Set<String> seen,
  ) {
    final result = <MediaTrack>[];
    final taken = <String>{};
    for (final track in tracks) {
      if (seen.contains(track.id) || !taken.add(track.id)) continue;
      result.add(track);
    }
    return result;
  }
}
