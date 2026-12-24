import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flowingpod/core/api/api_exception.dart';
import 'package:flowingpod/core/api/bili_client.dart';
import 'package:flowingpod/core/models/bili_audio_quality.dart';
import 'package:flowingpod/core/models/equalizer_capabilities.dart';
import 'package:flowingpod/core/models/equalizer_curve.dart';
import 'package:flowingpod/core/models/media_track.dart';
import 'package:flowingpod/core/models/netease_quality.dart';
import 'package:flowingpod/core/models/play_mode.dart';
import 'package:flowingpod/core/models/player_state.dart';
import 'package:flowingpod/core/utils/image_url.dart';
import 'package:flowingpod/core/utils/local_media.dart';
import 'package:flowingpod/core/utils/secure_url.dart';
import 'package:flowingpod/data/repositories/netease_repository.dart';
import 'package:flowingpod/data/repositories/settings_repository.dart';
import 'package:flowingpod/data/repositories/video_repository.dart';
import 'package:flowingpod/data/services/audio_cache.dart';
import 'package:flowingpod/data/services/audio_effects.dart';
import 'package:flutter/services.dart';
// just_audio also exports a `PlayerState`, which collides with our model.
import 'package:just_audio/just_audio.dart' hide PlayerState;
import 'package:shared_preferences/shared_preferences.dart';

/// The application's audio handler.
///
/// It drives a single [AudioPlayer] and maintains the play queue itself instead
/// of relying on just_audio's playlist, because a Bilibili play URL only stays
/// valid for two hours: resolving every track up front would be wasteful and
/// would break long queues.
///
/// This class is the single source of truth for playback and broadcasts:
/// * [stateStream] for the Flutter UI,
/// * `playbackState` / `mediaItem` / `queue` for the system notification.
class BiliAudioService extends BaseAudioHandler
    with SeekHandler
    implements AudioEffects {
  BiliAudioService({
    required VideoRepository videoRepository,
    required NeteaseRepository neteaseRepository,
    required SharedPreferences preferences,
    required AudioCache cache,
  }) : _videos = videoRepository,
       _netease = neteaseRepository,
       _prefs = preferences,
       // ignore: prefer_initializing_formals
       _cache = cache {
    unawaited(_configureSession());
    _restore();
    _volumeLevelingEnabled =
        _prefs.getBool(SettingsRepository.volumeLevelingKey) ?? false;
    // Restores the persisted effect preferences before the engine warms up, so
    // the equalizer and loudness enhancer are already active on the first
    // track instead of only after the settings page has been opened.
    final effects = SettingsRepository(_prefs).loadAudioEffects();
    _curve = effects.curve;
    _preampDecibels = effects.preampDecibels;
    _equalizerEnabled = effects.equalizerEnabled;
    _loudnessEnabled = effects.loudnessEnabled;
    _loudnessGain = effects.loudnessGain;
    // Brings the engine up silently so the equalizer reports its band layout
    // (and any queued band gains can be applied) before anything is played.
    _warmUp = _warmUpEngine();
    _subscriptions.addAll([
      _player.playbackEventStream.listen(
        (_) => playbackState.add(_buildPlaybackState()),
      ),
      _player.errorStream.listen(_onPlaybackError),
      _player.processingStateStream.listen(_onProcessingState),
      _player.playingStream.listen((playing) {
        if (!playing && _trackLoaded) unawaited(_persistPosition());
        _emit();
      }),
      _player.positionStream.listen(_onPlayerPosition),
      // Audio effects attach to the session, which is created (and may change)
      // after playback starts.
      _player.androidAudioSessionIdStream.distinct().listen((sessionId) {
        _audioSessionId = sessionId;
        unawaited(_syncVolumeLeveling());
        unawaited(_syncNativeEqualizer());
      }),
    ]);
    unawaited(_syncVolumeLeveling());
    _positionSaveTimer = Timer.periodic(
      _positionSaveInterval,
      (_) => _savePositionPeriodically(),
    );
  }

  static const String _queueKey = 'player_queue_v1';
  static const String _indexKey = 'player_index_v1';
  static const String _modeKey = 'player_mode_v1';
  static const String _positionKey = 'player_position_v1';

  /// How often the playing position is written to disk, so a killed process
  /// loses at most this much progress.
  static const Duration _positionSaveInterval = Duration(seconds: 3);

  /// Native loudness leveling effect, created on the player's audio session.
  static const MethodChannel _volumeLevelingChannel = MethodChannel(
    'thirhythm.flowingpod/volume_leveling',
  );

  /// Native ten-band equalizer, sharing the effect behind
  /// [_volumeLevelingChannel].
  static const MethodChannel _equalizerChannel = MethodChannel(
    'thirhythm.flowingpod/equalizer',
  );

  static const Map<String, String> _streamHeaders = {
    'User-Agent': BiliClient.userAgent,
    'Referer': 'https://www.bilibili.com/',
  };

  static const Map<String, String> _neteaseStreamHeaders = {
    'User-Agent': BiliClient.userAgent,
    'Referer': 'https://music.163.com/',
  };

  /// Playback errors are recovered this many times before giving up. Each
  /// attempt first retries the same track's backup CDN nodes.
  static const int _maxAutoRetries = 3;

  /// How long a prefetched play URL is reused before being resolved again.
  static const Duration _prefetchTtl = Duration(minutes: 30);

  /// How long playback may stay buffering before the current track is lowered
  /// a quality step to ride out a weak network.
  static const Duration _bufferWatchdogDelay = Duration(seconds: 12);

  /// Steps of the gain fades that keep effect toggles click free.
  static const int _effectFadeSteps = 6;

  /// Streaming buffer sized to ride out network dips: the engine defaults
  /// (50s) are kept as the read-ahead ceiling, while playback only starts once
  /// enough audio exists to avoid an immediate re-buffer. Raising the
  /// post-rebuffer threshold prevents rapid stop/start thrashing on weak
  /// networks.
  static const AudioLoadConfiguration _loadConfiguration =
      AudioLoadConfiguration(
        androidLoadControl: AndroidLoadControl(
          minBufferDuration: Duration(seconds: 50),
          maxBufferDuration: Duration(seconds: 50),
          bufferForPlaybackDuration: Duration(seconds: 5),
          bufferForPlaybackAfterRebufferDuration: Duration(seconds: 12),
        ),
        darwinLoadControl: DarwinLoadControl(
          preferredForwardBufferDuration: Duration(seconds: 50),
        ),
      );

  /// Delay between two fade steps, making for ~30ms per fade in total.
  static const Duration _effectFadeStep = Duration(milliseconds: 5);

  final AndroidEqualizer _equalizer = AndroidEqualizer();
  final AndroidLoudnessEnhancer _loudnessEnhancer = AndroidLoudnessEnhancer();
  late final AudioPlayer _player = AudioPlayer(
    audioPipeline: AudioPipeline(
      androidAudioEffects: [_equalizer, _loudnessEnhancer],
    ),
    audioLoadConfiguration: _loadConfiguration,
    // Send the Referer/User-Agent headers natively through ExoPlayer for
    // plain streams. Cached streams necessarily go through the Dart-side
    // proxy while they are stored, then replay from disk without it.
    useProxyForRequestHeaders: false,
  );

  /// Equalizer bands, filled once the platform reports its band layout.
  List<AndroidEqualizerBand> _equalizerBands = const [];

  /// Gain range of the platform equalizer, `null` until its layout is known or
  /// while the native ten-band effect is used.
  AndroidEqualizerParameters? _equalizerParameters;

  /// Whether equalization runs on the native ten-band effect, `null` until the
  /// engine has been probed.
  bool? _useNativeEqualizer;

  /// Cached band layout, so the settings page and the warm-up share one probe.
  Future<EqualizerCapabilities>? _capabilitiesFuture;

  /// Latest audio session reported by the engine.
  int? _audioSessionId;

  /// Frequency response requested by the UI, kept until there are bands to
  /// apply it to.
  EqualizerCurve _curve = EqualizerCurve.flat;

  /// Attenuation added to every band after the curve is sampled, leaving
  /// headroom for its boosts.
  double _preampDecibels = 0.0;

  /// Gains currently written to the platform bands; the fade source.
  List<double> _appliedGains = const [];

  /// Latest equalizer enable request; wins over in-flight transitions.
  bool _equalizerEnabled = false;

  /// Whether the platform equalizer is engaged instead of bypassed.
  bool _equalizerEngaged = false;

  /// Invalidates superseded band fades whenever a new transition starts.
  int _bandFadeToken = 0;

  /// Last requested loudness enhancer gain in decibels.
  double _loudnessGain = 0.0;

  /// Loudness gain currently written to the platform.
  double _appliedLoudnessGain = 0.0;

  /// Latest loudness enable request; wins over in-flight transitions.
  bool _loudnessEnabled = false;

  /// Whether the platform loudness enhancer is engaged instead of bypassed.
  bool _loudnessEngaged = false;

  /// Invalidates superseded loudness fades whenever a new transition starts.
  int _loudnessFadeToken = 0;

  /// Whether the engine is loaded with the current queue entry. `false` while
  /// it still holds the silent warm-up source or nothing at all.
  bool _trackLoaded = false;

  /// Whether [_loadCurrent] is loading a source right now.
  bool _loading = false;

  /// Whether the native volume leveling effect should modify the output.
  bool _volumeLevelingEnabled = false;

  /// Completes when the silent warm-up source and the equalizer layout are
  /// ready. Playback awaits it so a slow warm-up can never overwrite a track.
  Future<void> _warmUp = Future<void>.value();

  /// Incremented for every load, letting a superseded load discard its result
  /// instead of overwriting the entry the user selected last.
  int _loadToken = 0;

  /// Network URLs of the track currently loaded, primary first. A load picks
  /// the first that works and errors rotate to the next one, which is the
  /// cheap fix for a dead CDN node.
  List<String> _candidateUrls = const [];
  int _candidateIndex = 0;
  Map<String, String> _activeHeaders = const {};

  /// Play URL resolved ahead of time for the entry that will play next.
  _PrefetchedPlayable? _prefetch;

  /// Whether an error recovery is already running, so overlapping errors from
  /// the engine do not start parallel reloads.
  bool _recovering = false;

  /// Quality lowered for the current track after a stall or error; `null`
  /// means the user's preference is used.
  BiliAudioQuality? _qualityOverride;

  /// Fires when playback stays buffering, stepping the track quality down.
  Timer? _bufferWatchdog;

  final VideoRepository _videos;
  final NeteaseRepository _netease;
  final SharedPreferences _prefs;
  final AudioCache _cache;
  final Random _random = Random();

  final StreamController<PlayerState> _stateController =
      StreamController<PlayerState>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  List<MediaTrack> _queue = [];
  List<int> _shuffleOrder = [];
  int _currentIndex = -1;
  PlayMode _mode = PlayMode.listLoop;
  bool _buffering = false;
  Duration _duration = Duration.zero;
  String? _error;
  int _autoRetries = 0;
  ProcessingState _lastProcessingState = ProcessingState.idle;
  bool _disposed = false;
  PlayerState _lastState = const PlayerState();

  /// Position last emitted to the UI; while nothing is loaded it holds the
  /// position restored from the previous session.
  Duration _latestPosition = Duration.zero;

  /// Saved progress of the restored track, consumed by the first load.
  Duration _restoredPosition = Duration.zero;
  String? _restoredTrackId;

  /// Periodically persists the playing position.
  Timer? _positionSaveTimer;

  // --- Public state -------------------------------------------------------

  /// Stream of UI state (queue, index, mode, playing, …).
  Stream<PlayerState> get stateStream => _stateController.stream;

  /// Fine grained position stream, kept separate to avoid rebuilding the whole
  /// UI several times per second.
  Stream<Duration> get positionStream {
    StreamSubscription<Duration>? subscription;
    late final StreamController<Duration> controller;
    controller = StreamController<Duration>(
      onListen: () {
        controller.add(_latestPosition);
        subscription = _positionController.stream.listen(
          controller.add,
          onError: controller.addError,
          onDone: controller.close,
        );
      },
      onCancel: () => subscription?.cancel(),
    );
    return controller.stream;
  }

  Stream<Duration?> get durationStream => _player.durationStream;

  PlayerState get state => PlayerState(
    queue: List.unmodifiable(_queue),
    currentIndex: _currentIndex,
    mode: _mode,
    playing: _player.playing,
    // Seeking while paused makes the engine buffer the target position; that
    // is not a wait the user should see, so buffering only counts while a
    // load is running or playback is meant to be playing.
    buffering: _buffering && (_loading || _player.playing),
    duration: _duration,
    error: _error,
  );

  PlayMode get mode => _mode;

  MediaTrack? get currentTrack =>
      _currentIndex >= 0 && _currentIndex < _queue.length
      ? _queue[_currentIndex]
      : null;

  // --- Queue management ---------------------------------------------------

  /// Replaces the queue and optionally starts playing [startIndex].
  Future<void> setQueue(
    List<MediaTrack> tracks, {
    int startIndex = 0,
    bool autoPlay = true,
  }) async {
    _loadToken++;
    _loading = false;
    _queue = List.of(tracks);
    _currentIndex = _queue.isEmpty
        ? -1
        : startIndex.clamp(0, _queue.length - 1);
    _trackLoaded = false;
    _candidateUrls = const [];
    _candidateIndex = 0;
    _activeHeaders = const {};
    _qualityOverride = null;
    _prefetch = null;
    _cancelBufferWatchdog();
    _duration = currentTrack?.duration ?? Duration.zero;
    _error = null;
    _autoRetries = 0;
    _clearRestoredPosition();
    _updatePosition(Duration.zero);
    _rebuildShuffleOrder(lead: _currentIndex >= 0 ? _currentIndex : null);
    _broadcastQueue();
    final track = currentTrack;
    if (track != null) {
      _broadcastMediaItem(track, _duration);
    } else {
      mediaItem.add(null);
    }
    unawaited(_persistQueue());
    unawaited(_persistIndex());
    unawaited(_persistPosition(Duration.zero));
    _emit();

    if (autoPlay && track != null) {
      await _loadCurrent();
    } else {
      playbackState.add(_buildPlaybackState());
    }
  }

  /// Appends [tracks] to the end of the queue without touching the entry that
  /// is playing (or paused). With an empty queue it behaves like [setQueue].
  ///
  /// 私人漫游 fetches its next batch ahead of time and hands it over here, so
  /// auto-advancing continues without a gap. Entries already queued are
  /// skipped, and the shuffle order is rebuilt so the new songs take part in
  /// every play mode.
  Future<void> appendToQueue(List<MediaTrack> tracks) async {
    final fresh = planAppendTracks(_queue, tracks);
    if (fresh.isEmpty) return;
    if (_queue.isEmpty) {
      await setQueue(fresh);
      return;
    }
    _queue = [..._queue, ...fresh];
    _rebuildShuffleOrder(lead: _currentIndex >= 0 ? _currentIndex : null);
    _broadcastQueue();
    unawaited(_persistQueue());
    _emit();
  }

  /// Plays the queue entry at [index] (user initiated).
  Future<void> playAt(int index) async {
    if (index < 0 || index >= _queue.length) return;
    if (_mode.isShuffle) _rebuildShuffleOrder(lead: index);
    await _playAt(index);
  }

  /// Queues [track] to play directly after the current entry.
  ///
  /// A track the queue already holds is moved rather than added, so an entry
  /// never appears twice — including the queue that consists of the current
  /// entry alone, where there is no next to move ahead of. Returns `false` when
  /// nothing had to be queued because [track] is the entry playing right now.
  Future<bool> insertNext(MediaTrack track) async {
    if (_queue.isEmpty || _currentIndex < 0) {
      // Nothing is loaded that could come next, so the request simply becomes
      // the queue and starts playing right away.
      await setQueue([track]);
      return false;
    }
    final plan = planPlayNext(_queue, _currentIndex, track);
    if (plan == null) return false;

    _applyPlayNextPlan(plan);
    _broadcastQueue();
    unawaited(_persistQueue());
    unawaited(_persistIndex());
    _emit();
    return true;
  }

  /// Inserts [track] directly after the current entry (moving it there when the
  /// queue already holds it) and starts playing it.
  ///
  /// Entries without a resolved id, such as search results, are expanded into
  /// the video's parts by [_loadCurrent], exactly like when they start an empty
  /// queue. Requesting the entry that is playing right now resumes it instead.
  Future<void> playNext(MediaTrack track) async {
    if (_queue.isEmpty || _currentIndex < 0) {
      unawaited(setQueue([track]));
      return;
    }
    final plan = planPlayNext(_queue, _currentIndex, track);
    if (plan == null) {
      unawaited(_resume());
      return;
    }

    _applyPlayNextPlan(plan);
    _broadcastQueue();
    unawaited(_persistQueue());
    unawaited(_persistIndex());
    unawaited(_playAt(plan.currentIndex + 1));
  }

  /// Applies [plan] and keeps the shuffle order aligned with it.
  void _applyPlayNextPlan(PlayNextPlan plan) {
    _queue = plan.queue;
    _currentIndex = plan.currentIndex;
    _rebuildShuffleOrder(lead: _currentIndex);
    final queued = _currentIndex + 1;
    if (_mode.isShuffle) {
      // In shuffle the successor comes from the order, not the list, so the
      // queued entry is lifted right behind the current one there as well.
      _shuffleOrder
        ..remove(queued)
        ..insert(_shuffleOrder.indexOf(_currentIndex) + 1, queued);
    }
  }

  /// Skips to the next track according to the current [PlayMode].
  Future<void> next() => _playNext();

  /// Skips to the previous track (or restarts the current one).
  Future<void> previous() => _playPrevious();

  Future<void> setPlayMode(PlayMode mode) async {
    if (mode == _mode) return;
    _mode = mode;
    if (mode.isShuffle) {
      _rebuildShuffleOrder(lead: _currentIndex >= 0 ? _currentIndex : null);
    }
    await _prefs.setString(_modeKey, mode.name);
    _emit();
  }

  Future<void> cyclePlayMode() => setPlayMode(_mode.next);

  /// Removes one entry from the queue, keeping playback coherent.
  Future<void> removeFromQueue(int index) async {
    if (index < 0 || index >= _queue.length) return;
    final removesCurrent = index == _currentIndex;
    _queue.removeAt(index);
    if (_queue.isEmpty) {
      await clearQueue();
      return;
    }
    if (index < _currentIndex) {
      _currentIndex--;
    } else if (removesCurrent) {
      _currentIndex = _currentIndex.clamp(0, _queue.length - 1);
    }
    _rebuildShuffleOrder(lead: _currentIndex);
    _broadcastQueue();
    unawaited(_persistQueue());
    unawaited(_persistIndex());
    if (removesCurrent) {
      _clearRestoredPosition();
      _updatePosition(Duration.zero);
      unawaited(_persistPosition(Duration.zero));
    }
    _emit();
    if (removesCurrent) await _loadCurrent();
  }

  /// Stops playback and empties the queue.
  Future<void> clearQueue() async {
    _loadToken++;
    _loading = false;
    await _player.stop();
    _queue = [];
    _shuffleOrder = [];
    _currentIndex = -1;
    _trackLoaded = false;
    _candidateUrls = const [];
    _candidateIndex = 0;
    _activeHeaders = const {};
    _prefetch = null;
    _qualityOverride = null;
    _cancelBufferWatchdog();
    _duration = Duration.zero;
    _error = null;
    _clearRestoredPosition();
    _updatePosition(Duration.zero);
    _broadcastQueue();
    mediaItem.add(null);
    await _prefs.remove(_queueKey);
    await _prefs.remove(_indexKey);
    await _prefs.remove(_positionKey);
    playbackState.add(_buildPlaybackState());
    _emit();
  }

  Future<void> dispose() async {
    _positionSaveTimer?.cancel();
    _positionSaveTimer = null;
    await savePlaybackProgress();
    _disposed = true;
    _loadToken++;
    _cancelBufferWatchdog();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    await _player.dispose();
    try {
      // Releases the shared native effect (leveling + equalizer).
      await _equalizerChannel.invokeMethod<void>('release');
    } catch (_) {
      // Missing on non-Android platforms.
    }
    await _positionController.close();
    await _stateController.close();
  }

  // --- AudioHandler overrides --------------------------------------------

  @override
  Future<void> play() async {
    if (_queue.isEmpty) return;
    await _resume();
  }

  /// Starts playback, loading the current queue entry first when the engine is
  /// not holding it yet — e.g. while it still holds the silent warm-up source.
  Future<void> _resume() async {
    if (_trackLoaded &&
        _player.audioSource != null &&
        _player.processingState != ProcessingState.completed) {
      await _player.play();
      return;
    }
    await _loadCurrent();
  }

  @override
  Future<void> pause() async {
    await _player.pause();
    if (_trackLoaded) await _persistPosition();
  }

  @override
  Future<void> seek(Duration position) async {
    final safe = position < Duration.zero ? Duration.zero : position;
    if (!_trackLoaded) {
      final track = currentTrack;
      if (track == null) return;
      _restoredPosition = safe;
      _restoredTrackId = track.id;
      _updatePosition(safe);
      await _persistPosition(safe);
      return;
    }
    await _player.seek(safe);
    _updatePosition(safe);
    await _persistPosition(safe);
  }

  @override
  Future<void> skipToNext() => _playNext();

  @override
  Future<void> skipToPrevious() => _playPrevious();

  @override
  Future<void> skipToQueueItem(int index) => playAt(index);

  @override
  Future<void> stop() async {
    await _player.stop();
    await _player.seek(Duration.zero);
    _updatePosition(Duration.zero);
    await _persistPosition(Duration.zero);
    _emit();
  }

  // --- Sound effects ------------------------------------------------------

  @override
  Future<EqualizerCapabilities> loadCapabilities() =>
      _capabilitiesFuture ??= _loadCapabilities();

  /// Picks the band layout once: the native ten-band effect where the platform
  /// supports it, the device equalizer otherwise.
  Future<EqualizerCapabilities> _loadCapabilities() async {
    if (await _nativeEqualizerSupported()) {
      _useNativeEqualizer = true;
      _equalizerParameters = null;
      _equalizerBands = const [];
      await _applyEqualizerState();
      return EqualizerCapabilities.nativeTenBand;
    }

    _useNativeEqualizer = false;
    final parameters = await _equalizer.parameters;
    _equalizerParameters = parameters;
    _equalizerBands = parameters.bands;
    await _applyEqualizerState();
    return EqualizerCapabilities(
      minDecibels: parameters.minDecibels,
      maxDecibels: parameters.maxDecibels,
      bands: [
        for (final band in parameters.bands)
          EqualizerBand(
            lowerFrequency: band.lowerFrequency,
            upperFrequency: band.upperFrequency,
            centerFrequency: band.centerFrequency,
          ),
      ],
    );
  }

  /// Probes the native effect, waiting briefly for the engine to report its
  /// audio session. A failed probe keeps the device equalizer instead.
  Future<bool> _nativeEqualizerSupported() async {
    try {
      final supported =
          await _equalizerChannel.invokeMethod<bool>('isSupported') ?? false;
      if (!supported) return false;
      final sessionId = await _waitForAudioSession();
      if (sessionId == null) return false;
      return await _equalizerChannel.invokeMethod<bool>('probe', {
            'sessionId': sessionId,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<int?> _waitForAudioSession() async {
    final current = _audioSessionId ?? _player.androidAudioSessionId;
    if (current != null) {
      _audioSessionId = current;
      return current;
    }
    try {
      final sessionId = await _player.androidAudioSessionIdStream
          .firstWhere((sessionId) => sessionId != null)
          .timeout(const Duration(seconds: 2));
      _audioSessionId = sessionId;
      return sessionId;
    } on TimeoutException {
      return null;
    }
  }

  /// Applies the stored curve, enable request and loudness settings once the
  /// band path is known.
  Future<void> _applyEqualizerState() async {
    await _applyBandGains();
    if (_equalizerEnabled) await setEqualizerEnabled(true);
    await _applyLoudnessState();
  }

  /// Applies the stored loudness request once the effect pipeline is up.
  Future<void> _applyLoudnessState() async {
    try {
      await setLoudnessGain(_loudnessGain);
      if (_loudnessEnabled) await setLoudnessEnabled(true);
    } catch (_) {
      // A device refusing the loudness enhancer must not fail the band probe.
    }
  }

  /// Engages or bypasses the equalizer without a click.
  ///
  /// Disabling fades the band gains to flat before bypassing, engaging enables
  /// at flat and fades the requested gains in, so the switch never cuts a
  /// non-flat curve mid-buffer (heard as a pop).
  @override
  Future<void> setEqualizerEnabled(bool enabled) async {
    if (_equalizerEnabled == enabled && _equalizerEngaged == enabled) return;
    _equalizerEnabled = enabled;
    // The band path is still being probed; [_applyEqualizerState] runs later.
    if (_useNativeEqualizer == null) return;
    final token = ++_bandFadeToken;
    if (enabled) {
      if (!_equalizerEngaged) {
        // Bypassed, so landing on flat gains is inaudible.
        await _writeBands(_flatGains());
        if (token != _bandFadeToken) return;
        await _setEqualizerEngaged(true);
      }
      if (token != _bandFadeToken) return;
      await _fadeBandsTo(_targetGains(), token);
    } else if (_equalizerEngaged) {
      final reached = await _fadeBandsTo(_flatGains(), token);
      if (!reached || token != _bandFadeToken) return;
      await _setEqualizerEngaged(false);
    }
  }

  /// Bypasses or engages the band path chosen for this session.
  Future<void> _setEqualizerEngaged(bool engaged) async {
    if (_useNativeEqualizer == true) {
      _equalizerEngaged = engaged;
      await _syncNativeEqualizer();
    } else {
      await _equalizer.setEnabled(engaged);
      _equalizerEngaged = engaged;
    }
  }

  @override
  Future<void> setEqualizerCurve(
    EqualizerCurve curve, {
    double preampDecibels = 0,
  }) async {
    _curve = curve;
    _preampDecibels = preampDecibels;
    await _applyBandGains();
  }

  /// Pushes the requested curve onto the chosen bands. Before the engine
  /// reports its layout there is nothing to push to, so the curve is applied
  /// once [loadCapabilities] reveals the bands.
  ///
  /// While the equalizer is engaged the gains fade to their new values instead
  /// of jumping, keeping sliders and preset switches click free as well.
  Future<void> _applyBandGains() async {
    final useNative = _useNativeEqualizer;
    if (useNative == null) return;
    if (!useNative && _equalizerParameters == null) return;
    // Bumping the token also cancels a transition still fading toward the
    // previous curve.
    final token = ++_bandFadeToken;
    final target = _targetGains();
    if (target.isEmpty) return;
    if (_equalizerEngaged && !_disposed) {
      await _fadeBandsTo(target, token);
    } else {
      // Bypassed: the write is inaudible and engaging fades in from flat.
      await _writeBands(target);
    }
  }

  /// The requested curve sampled at the chosen band frequencies and shifted by
  /// the preamp, kept inside the gain range the platform accepts.
  List<double> _targetGains() {
    if (_useNativeEqualizer == true) {
      final capabilities = EqualizerCapabilities.nativeTenBand;
      final minDecibels = capabilities.minDecibels;
      final maxDecibels = capabilities.maxDecibels;
      return [
        for (final band in capabilities.bands)
          (_curve.gainAt(band.centerFrequency).clamp(minDecibels, maxDecibels) +
                  _preampDecibels)
              .clamp(minDecibels, maxDecibels)
              .toDouble(),
      ];
    }
    final parameters = _equalizerParameters;
    if (parameters == null) return const [];
    final minDecibels = parameters.minDecibels;
    final maxDecibels = parameters.maxDecibels;
    return [
      for (final band in _equalizerBands)
        (_curve.gainAt(band.centerFrequency).clamp(minDecibels, maxDecibels) +
                _preampDecibels)
            .clamp(minDecibels, maxDecibels)
            .toDouble(),
    ];
  }

  /// The neutral gains: with them the effect output matches its bypassed one.
  List<double> _flatGains() {
    final count = _useNativeEqualizer == true
        ? EqualizerCapabilities.nativeTenBand.bands.length
        : _equalizerBands.length;
    return List.filled(count, 0.0);
  }

  /// Writes [gains] (already matched to the bands) in one go.
  Future<void> _writeBands(List<double> gains) async {
    if (_useNativeEqualizer == true) {
      await _writeNativeBands(gains);
    } else {
      for (var i = 0; i < _equalizerBands.length; i++) {
        await _equalizerBands[i].setGain(gains[i]);
      }
    }
    _appliedGains = List.of(gains);
  }

  /// Sends the band gains to the native effect. The native side keeps the
  /// request while the engine has no session yet, and the session listener
  /// retries once one appears.
  Future<void> _writeNativeBands(List<double> gains) async {
    try {
      await _equalizerChannel.invokeMethod<void>('configure', {
        'enabled': _equalizerEngaged,
        'sessionId': _audioSessionId,
        'gains': gains,
      });
    } catch (_) {
      // Missing on non-Android platforms; the path is never chosen there.
    }
  }

  /// Re-sends the equalizer state after the engine reported a new session.
  Future<void> _syncNativeEqualizer() async {
    if (_useNativeEqualizer != true || _disposed) return;
    final flat = _flatGains();
    final gains = _appliedGains.length == flat.length ? _appliedGains : flat;
    await _writeNativeBands(gains);
  }

  /// Fades the band gains from their current values to [target].
  ///
  /// Returns `false` when a newer transition took over ([token] superseded) or
  /// the service is gone before the target was reached; the caller must then
  /// leave the effect state alone.
  Future<bool> _fadeBandsTo(List<double> target, int token) async {
    if (target.isEmpty) return true;
    final start = _appliedGains.length == target.length
        ? List.of(_appliedGains)
        : List.of(target);
    for (var step = 1; step <= _effectFadeSteps; step++) {
      await Future<void>.delayed(_effectFadeStep);
      if (_disposed || token != _bandFadeToken) return false;
      await _writeBands([
        for (var i = 0; i < target.length; i++)
          start[i] + (target[i] - start[i]) * step / _effectFadeSteps,
      ]);
    }
    return true;
  }

  /// Learns the equalizer layout in the background so the settings page can
  /// show the bands right away. The silent source is never played and is
  /// replaced by [_loadCurrent] on the first playback.
  Future<void> _warmUpEngine() async {
    try {
      await _player.setAudioSource(
        SilenceAudioSource(duration: const Duration(seconds: 1)),
      );
      await loadCapabilities();
    } catch (_) {
      // A platform without silence sources (or effect support) simply keeps
      // the reference band layout; playback is unaffected.
    }
  }

  /// Engages or bypasses the loudness enhancer without a click: the gain is
  /// faded out before bypassing and faded back in after engaging.
  @override
  Future<void> setLoudnessEnabled(bool enabled) async {
    if (_loudnessEnabled == enabled && _loudnessEngaged == enabled) return;
    _loudnessEnabled = enabled;
    final token = ++_loudnessFadeToken;
    if (enabled) {
      if (!_loudnessEngaged) {
        // Bypassed, so landing on zero gain is inaudible.
        await _loudnessEnhancer.setTargetGain(0);
        _appliedLoudnessGain = 0;
        if (token != _loudnessFadeToken) return;
        await _loudnessEnhancer.setEnabled(true);
        _loudnessEngaged = true;
      }
      if (token != _loudnessFadeToken) return;
      await _fadeLoudnessTo(_loudnessGain, token);
    } else if (_loudnessEngaged) {
      final reached = await _fadeLoudnessTo(0, token);
      if (!reached || token != _loudnessFadeToken) return;
      await _loudnessEnhancer.setEnabled(false);
      _loudnessEngaged = false;
    }
  }

  @override
  Future<void> setLoudnessGain(double gainDecibels) async {
    _loudnessGain = gainDecibels;
    if (_loudnessEngaged && !_disposed) {
      await _fadeLoudnessTo(gainDecibels, ++_loudnessFadeToken);
    } else {
      // Bypassed: the write is inaudible and engaging fades in from zero.
      await _loudnessEnhancer.setTargetGain(gainDecibels);
      _appliedLoudnessGain = gainDecibels;
    }
  }

  /// Fades the loudness gain to [target], mirroring [_fadeBandsTo].
  Future<bool> _fadeLoudnessTo(double target, int token) async {
    final start = _appliedLoudnessGain;
    for (var step = 1; step <= _effectFadeSteps; step++) {
      await Future<void>.delayed(_effectFadeStep);
      if (_disposed || token != _loudnessFadeToken) return false;
      final gain = start + (target - start) * step / _effectFadeSteps;
      await _loudnessEnhancer.setTargetGain(gain);
      _appliedLoudnessGain = gain;
    }
    return true;
  }

  @override
  Future<void> setVolumeLevelingEnabled(bool enabled) async {
    if (_volumeLevelingEnabled == enabled) return;
    _volumeLevelingEnabled = enabled;
    await _syncVolumeLeveling();
  }

  /// Mirrors the preference onto the native effect.
  ///
  /// The native side keeps the request while no audio session exists yet and
  /// applies it as soon as the engine reports one; platforms without the
  /// effect simply keep playing unmodified.
  Future<void> _syncVolumeLeveling() async {
    try {
      await _volumeLevelingChannel.invokeMethod<void>('setEnabled', {
        'enabled': _volumeLevelingEnabled,
        'sessionId': _player.androidAudioSessionId,
      });
    } catch (_) {
      // Missing on non-Android platforms and on engines that refuse effects.
    }
  }

  // --- Internal playback --------------------------------------------------

  /// Requests the correct audio focus behaviour for music playback.
  Future<void> _configureSession() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
  }

  Future<void> _loadCurrent({
    bool autoplay = true,
    Duration initialPosition = Duration.zero,
    bool resetRetries = true,
  }) async {
    final track = currentTrack;
    if (track == null) return;

    final token = ++_loadToken;
    _loading = true;
    _trackLoaded = false;
    if (resetRetries) _autoRetries = 0;
    _updatePosition(
      initialPosition > Duration.zero
          ? initialPosition
          : _pendingRestoredPosition(),
    );
    // Candidate URLs always describe the entry being loaded, never the
    // previous one, so stall/error recovery cannot act on stale sources.
    _candidateUrls = const [];
    _candidateIndex = 0;
    _activeHeaders = const {};
    _buffering = true;
    _error = null;
    _emit();

    try {
      await _warmUp;
      if (token != _loadToken) return;

      final queueLengthBefore = _queue.length;
      final resolvedIndex = await _resolveIndexIfNeeded(_currentIndex);
      if (token != _loadToken) return;
      if (resolvedIndex < 0 || resolvedIndex >= _queue.length) return;
      if (resolvedIndex != _currentIndex) {
        _currentIndex = resolvedIndex;
        _broadcastQueue();
      }
      final resolved = _queue[_currentIndex];
      final queueChanged =
          queueLengthBefore != _queue.length || track.id != resolved.id;

      // Prefer the already-downloaded file so it plays without any network.
      File? local = await _findLocalAudio(resolved);
      if (token != _loadToken) return;
      if (local != null && !await _applyLocalFile(local, resolved, token)) {
        if (token != _loadToken) return;
        local = null;
      }

      // Tracks played before are cached on disk by the streaming path.
      if (local == null) {
        final cached = await _findCachedAudio(resolved);
        if (token != _loadToken) return;
        if (cached != null) {
          if (await _applyLocalFile(cached, resolved, token)) {
            local = cached;
          } else {
            if (token != _loadToken) return;
            await _cache.remove(cached);
          }
        }
      }

      if (local == null) {
        final playable = await _playableFor(resolved);
        if (token != _loadToken) return;
        _duration = playable.duration;
        _candidateUrls = playable.urls;
        _candidateIndex = 0;
        if (!await _applyFirstWorkingSource(playable, token)) {
          if (token != _loadToken) return;
          throw const BiliApiException(code: -1, message: '音频加载失败，请稍后重试');
        }
        if (token != _loadToken) return;
      }

      var startPosition = initialPosition;
      if (startPosition <= Duration.zero) {
        startPosition = _pendingRestoredPosition();
      }
      if (startPosition > Duration.zero) {
        await _player.seek(startPosition);
        if (token != _loadToken) return;
      }

      _clearRestoredPosition();
      _trackLoaded = true;
      _updatePosition(startPosition);

      if (_duration <= Duration.zero) {
        _duration = _player.duration ?? Duration.zero;
      }
      _buffering = false;
      _broadcastMediaItem(resolved, _duration);
      if (queueChanged) unawaited(_persistQueue());
      unawaited(_persistIndex());
      unawaited(_persistPosition(startPosition));
      _emit();
      playbackState.add(_buildPlaybackState());

      if (autoplay) await _player.play();
      unawaited(_prefetchNext());
    } on BiliApiException catch (error) {
      if (token != _loadToken) return;
      _buffering = false;
      _error = error.message;
      _emit();
    } catch (error) {
      if (token != _loadToken) return;
      _buffering = false;
      _error = '播放失败：$error';
      _emit();
    } finally {
      if (token == _loadToken) _loading = false;
    }
  }

  /// Returns the playable source for [track], reusing a fresh prefetch.
  ///
  /// A prefetch always uses the same effective quality as a direct resolve, so
  /// it can be reused even while the quality was lowered for a weak network.
  Future<_Playable> _playableFor(MediaTrack track) async {
    final cached = _prefetch;
    if (cached != null && cached.key == track.partKey && cached.isFresh) {
      _prefetch = null;
      return _Playable(
        urls: cached.urls,
        headers: cached.headers,
        duration: cached.duration,
        cacheKey: cached.cacheKey,
      );
    }
    return _resolvePlayable(track, quality: _qualityOverride);
  }

  /// Resolves the network source for [track]: every stream URL in preference
  /// order (primary, then CDN backups). Download offsets are handled by the
  /// caller before this runs.
  Future<_Playable> _resolvePlayable(
    MediaTrack track, {
    BiliAudioQuality? quality,
  }) async {
    if (track.isNetease) {
      if (track.songId <= 0) {
        throw const BiliApiException(code: -400, message: '无效的网易云歌曲');
      }
      final uri = _mediaUri(await _resolveNeteaseUrl(track.songId));
      if (uri == null) {
        throw const BiliApiException(code: -1, message: '音频地址无效');
      }
      return _Playable(
        urls: [uri.toString()],
        headers: _neteaseStreamHeaders,
        duration: track.duration,
        cacheKey: _cacheKeyFor(track),
      );
    }

    final source = await _videos.fetchPlaybackSource(
      bvid: track.bvid,
      cid: track.cid,
    );
    final preferred = quality ?? SettingsRepository(_prefs).loadBiliQuality();
    final stream = source.pick(preferred);
    if (stream == null) {
      throw const BiliApiException(code: -1, message: '该视频没有可用的音频流');
    }
    final urls = <String>[];
    for (final candidate in [stream.url, ...stream.backupUrls]) {
      final uri = _mediaUri(candidate);
      if (uri == null) continue;
      final value = uri.toString();
      if (!urls.contains(value)) urls.add(value);
    }
    if (urls.isEmpty) {
      throw const BiliApiException(code: -1, message: '音频地址无效');
    }
    return _Playable(
      urls: urls,
      headers: _streamHeaders,
      duration: source.duration ?? track.duration,
      cacheKey: _cacheKeyFor(track, quality: preferred),
    );
  }

  /// Loads the first candidate URL that prepares successfully.
  ///
  /// The primary node is played through a [LockCachingAudioSource] so its audio
  /// is written to the cache while streaming; backup nodes stay online-only.
  Future<bool> _applyFirstWorkingSource(_Playable playable, int token) async {
    _activeHeaders = playable.headers;
    File? cacheFile;
    final cacheKey = playable.cacheKey;
    if (cacheKey != null) {
      try {
        cacheFile = await _cache.fileFor(cacheKey);
        unawaited(_cache.prune());
      } catch (_) {
        // An unusable cache must not block streaming.
      }
    }
    for (var i = 0; i < playable.urls.length; i++) {
      if (token != _loadToken) return false;
      File? cached;
      try {
        final uri = Uri.parse(playable.urls[i]);
        if (i == 0 &&
            cacheFile != null &&
            _cache.claimStream(cacheFile)) {
          cached = cacheFile;
        }
        if (cached == null) {
          _cache.markActive(null);
          await _player.setAudioSource(
            AudioSource.uri(uri, headers: playable.headers),
          );
        } else {
          _cache.markActive(cached);
          // ignore: experimental_member_use
          final source = LockCachingAudioSource(
            uri,
            headers: playable.headers,
            cacheFile: cached,
          );
          final writing = cached;
          // The claim is released whether the file completes or the download
          // fails, so a later attempt may cache this entry again.
          unawaited(
            source.downloadProgressStream
                .firstWhere((progress) => progress >= 1)
                .then(
                  (_) => _cache.releaseStream(writing),
                  onError: (_, _) => _cache.releaseStream(writing),
                ),
          );
          await _player.setAudioSource(source);
        }
        _candidateIndex = i;
        return true;
      } catch (_) {
        if (cached != null) _cache.releaseStream(cached);
        // A failing node is skipped; a backup may still be reachable.
        if (token != _loadToken) return false;
      }
    }
    _cache.markActive(null);
    return false;
  }

  /// Plays an on-device file (a download or a cache entry).
  Future<bool> _applyLocalFile(File file, MediaTrack track, int token) async {
    _cache.markActive(file);
    try {
      _candidateUrls = const [];
      _candidateIndex = 0;
      _activeHeaders = const {};
      _duration = track.duration;
      await _player.setAudioSource(AudioSource.file(file.path));
      return token == _loadToken;
    } catch (_) {
      // An unreadable file is discarded by the caller so the track can stream.
      _cache.markActive(null);
      return false;
    }
  }

  /// The cached copy of [track] at the quality playback would request now.
  Future<File?> _findCachedAudio(MediaTrack track) =>
      _cache.find(_cacheKeyFor(track));

  /// Cache identity: the track part plus the quality it plays at, so a quality
  /// change never picks up a file encoded at a different level.
  String _cacheKeyFor(MediaTrack track, {BiliAudioQuality? quality}) {
    final settings = SettingsRepository(_prefs);
    final level = track.isNetease
        ? settings.loadNeteaseQuality().name
        : (quality ?? settings.loadBiliQuality()).name;
    return '${track.partKey}|$level';
  }

  /// The already-downloaded file for [track], if any.
  ///
  /// Multi-part videos are skipped: their downloads are named by the video
  /// title alone, so a file cannot be attributed to one part reliably.
  Future<File?> _findLocalAudio(MediaTrack track) {
    if (track.hasParts) return Future<File?>.value();
    final directory = SettingsRepository(_prefs).loadDownloadDirectory();
    return LocalMedia.find(track, directory);
  }

  /// Resolves the next queue entry's play URL ahead of switching to it, so a
  /// slow network delays the API call rather than the music.
  Future<void> _prefetchNext() async {
    if (_disposed || _queue.length < 2) return;
    final index = _nextIndex();
    if (index == null || index == _currentIndex) return;
    final track = _queue[index];
    if (track.isNetease) {
      if (track.songId <= 0) return;
    } else if (track.cid <= 0) {
      // Expanding a part placeholder rewrites the queue, so leave that to the
      // real load instead of mutating the queue from the background.
      return;
    }
    if (_prefetch?.key == track.partKey) return;

    try {
      // A downloaded track needs no network source at all.
      if (await _findLocalAudio(track) != null) {
        _prefetch = null;
        return;
      }
      final playable = await _resolvePlayable(track, quality: _qualityOverride);
      if (_disposed || currentTrack?.id == track.id) return;
      _prefetch = _PrefetchedPlayable(
        key: track.partKey,
        urls: playable.urls,
        headers: playable.headers,
        duration: playable.duration,
        cacheKey: playable.cacheKey,
        fetchedAt: DateTime.now(),
      );
    } catch (_) {
      // Prefetching is best effort; the real load reports failures.
    }
  }

  Uri? _mediaUri(String? url) {
    final parsed = Uri.tryParse(SecureUrl.ensureHttps(url) ?? '');
    if (parsed == null || parsed.scheme != 'https' || parsed.host.isEmpty) {
      return null;
    }
    return parsed;
  }

  /// Resolves the stream for a NetEase song at the remembered quality.
  ///
  /// When the preferred level is not available for the song the API downgrades
  /// the response, in which case playback falls back to 极高 as a predictable
  /// default instead of silently drifting to whatever was served.
  Future<String> _resolveNeteaseUrl(int songId) async {
    final preferred = NeteaseQuality.fromStorage(
      _prefs.getString(NeteaseQuality.storageKey),
    );
    var result = await _netease.fetchSongUrl(songId, quality: preferred);
    final served = result?.level;
    if (result != null &&
        preferred != NeteaseQuality.fallback &&
        (served == null || served.index < preferred.index)) {
      final fallback = await _netease.fetchSongUrl(
        songId,
        quality: NeteaseQuality.fallback,
      );
      if (fallback != null) result = fallback;
    }
    if (result == null || result.url.isEmpty) {
      throw const BiliApiException(code: -1, message: '该歌曲暂时无法播放，可能需要网易云会员');
    }
    return result.url;
  }

  /// Reloads the current entry, e.g. after the sound quality changed, keeping
  /// the playback position and play/pause state.
  Future<void> reloadCurrent() async {
    if (currentTrack == null) return;
    final wasPlaying = _player.playing;
    final position = _player.position;
    _prefetch = null;
    // An explicit quality change always restarts from the user's choice.
    _qualityOverride = null;
    await _loadCurrent(autoplay: wasPlaying, initialPosition: position);
  }

  /// Expands a queue entry that only carries a `bvid` (search / favourite
  /// results) into every part of that video.
  Future<int> _resolveIndexIfNeeded(int index) async {
    if (index < 0 || index >= _queue.length) return index;
    final track = _queue[index];
    if (track.isNetease) {
      if (track.songId <= 0) {
        throw const BiliApiException(code: -400, message: '无效的网易云歌曲');
      }
      return index;
    }
    if (track.cid > 0) return index;

    final detail = await _videos.fetchDetail(bvid: track.bvid);
    final parts = detail.toTracks();
    if (parts.isEmpty) {
      throw const BiliApiException(code: -404, message: '该视频没有可播放的分P');
    }
    if (index >= _queue.length ||
        _queue[index].bvid != track.bvid ||
        _queue[index].page != track.page ||
        _queue[index].cid > 0) {
      // Another load already expanded this slot (or the queue was replaced),
      // so reuse its result instead of inserting the parts twice.
      final resolved = _queue.indexWhere(
        (item) =>
            item.bvid == track.bvid && item.page == track.page && item.cid > 0,
      );
      return resolved < 0 ? index : resolved;
    }
    _queue.removeAt(index);
    _queue.insertAll(index, parts);
    // The placeholder names the part it stands for, which is not always the
    // first one.
    final selected = parts.indexWhere((part) => part.page == track.page);
    final resolved = selected < 0 ? index : index + selected;
    _rebuildShuffleOrder(lead: resolved);
    // The placeholder is gone and the parts replaced it, so the notification
    // queue has to follow even though the current index did not move.
    _broadcastQueue();
    return resolved;
  }

  Future<void> _playAt(int index) async {
    if (index < 0 || index >= _queue.length) return;
    _currentIndex = index;
    _clearRestoredPosition();
    _updatePosition(Duration.zero);
    unawaited(_persistPosition(Duration.zero));
    _emit();
    await _loadCurrent();
  }

  Future<void> _playNext() async {
    if (_queue.isEmpty) return;
    if (_queue.length == 1) {
      await _restartCurrent();
      return;
    }
    final index = _nextIndex();
    if (index == null) return;
    await _playAt(index);
  }

  Future<void> _playPrevious() async {
    if (_queue.isEmpty) return;
    final index = _previousIndex();
    if (index == null || index == _currentIndex) {
      // Nothing plays before the current entry (start of a sequential queue or
      // a one-entry queue), so restart it instead of doing nothing.
      await _restartCurrent();
      return;
    }
    await _playAt(index);
  }

  Future<void> _restartCurrent() async {
    _clearRestoredPosition();
    _updatePosition(Duration.zero);
    await _player.seek(Duration.zero);
    await _persistPosition(Duration.zero);
    await _resume();
  }

  int? _nextIndex() {
    switch (_mode) {
      case PlayMode.sequential:
        return _currentIndex + 1 < _queue.length ? _currentIndex + 1 : null;
      case PlayMode.listLoop:
      case PlayMode.singleLoop:
        return (_currentIndex + 1) % _queue.length;
      case PlayMode.shuffle:
        final position = _shuffleOrder.indexOf(_currentIndex);
        if (position < 0) {
          _rebuildShuffleOrder();
          return _shuffleOrder.first;
        }
        if (position + 1 >= _shuffleOrder.length) {
          _rebuildShuffleOrder(lead: _currentIndex);
          return _shuffleOrder.length > 1
              ? _shuffleOrder[1]
              : _shuffleOrder.first;
        }
        return _shuffleOrder[position + 1];
    }
  }

  int? _previousIndex() {
    switch (_mode) {
      case PlayMode.sequential:
        return _currentIndex > 0 ? _currentIndex - 1 : _currentIndex;
      case PlayMode.listLoop:
      case PlayMode.singleLoop:
        return (_currentIndex - 1 + _queue.length) % _queue.length;
      case PlayMode.shuffle:
        final position = _shuffleOrder.indexOf(_currentIndex);
        return position <= 0 ? _currentIndex : _shuffleOrder[position - 1];
    }
  }

  Future<void> _handleCompletion() async {
    switch (_mode) {
      case PlayMode.singleLoop:
        await _player.seek(Duration.zero);
        _updatePosition(Duration.zero);
        await _persistPosition(Duration.zero);
        await _player.play();
      case PlayMode.sequential:
        if (_currentIndex + 1 < _queue.length) {
          await _playAt(_currentIndex + 1);
        } else {
          // End of the queue: stop cleanly so a later `play` restarts it.
          await _player.pause();
          await _player.seek(Duration.zero);
          _updatePosition(Duration.zero);
          await _persistPosition(Duration.zero);
          _emit();
        }
      case PlayMode.listLoop:
      case PlayMode.shuffle:
        await _playNext();
    }
  }

  void _rebuildShuffleOrder({int? lead}) {
    final order = List<int>.generate(_queue.length, (i) => i)..shuffle(_random);
    if (lead != null && lead >= 0 && order.contains(lead)) {
      order.remove(lead);
      order.insert(0, lead);
    }
    _shuffleOrder = order;
  }

  void _onProcessingState(ProcessingState state) {
    if (!_trackLoaded) {
      // The silent warm-up load is not something the UI should show as
      // buffering, and it never completes a track.
      _lastProcessingState = state;
      return;
    }
    final buffering =
        state == ProcessingState.loading || state == ProcessingState.buffering;
    if (buffering != _buffering) {
      _buffering = buffering;
      _emit();
    }
    _updateBufferWatchdog(buffering);
    final justCompleted =
        state == ProcessingState.completed &&
        _lastProcessingState != ProcessingState.completed;
    _lastProcessingState = state;
    if (justCompleted) unawaited(_handleCompletion());
  }

  /// Arms a stall watchdog while playback is buffering.
  void _updateBufferWatchdog(bool buffering) {
    if (!buffering) {
      _cancelBufferWatchdog();
      return;
    }
    _bufferWatchdog ??= Timer(
      _bufferWatchdogDelay,
      () => unawaited(_downgradeAfterStall()),
    );
  }

  void _cancelBufferWatchdog() {
    _bufferWatchdog?.cancel();
    _bufferWatchdog = null;
  }

  /// Steps the current track down one quality level after a long stall.
  ///
  /// This is the weak-network fallback: a stream that keeps running out of
  /// buffer is replaced by a lighter one at the same position. It never goes
  /// below 64K, and an explicit quality choice resets it.
  Future<void> _downgradeAfterStall() async {
    _bufferWatchdog = null;
    if (_disposed || !_trackLoaded || !_player.playing) return;
    if (_player.processingState != ProcessingState.buffering) return;
    if (_recovering) {
      // A recovery is already reloading; look again once it settles.
      _updateBufferWatchdog(true);
      return;
    }
    if (!_canLowerQuality()) return;
    final position = _player.position;
    _qualityOverride = _loweredQuality();
    _prefetch = null;
    await _loadCurrent(initialPosition: position, resetRetries: false);
  }

  /// Whether the current entry can trade audio quality for stability.
  bool _canLowerQuality() {
    final track = currentTrack;
    if (track == null || track.isNetease) return false;
    // Local files and non-Bilibili sources have nothing to lower.
    if (_candidateUrls.isEmpty) return false;
    final current =
        _qualityOverride ?? SettingsRepository(_prefs).loadBiliQuality();
    return current.lower != null;
  }

  BiliAudioQuality _loweredQuality() {
    final current =
        _qualityOverride ?? SettingsRepository(_prefs).loadBiliQuality();
    return current.lower ?? current;
  }

  Future<void> _onPlaybackError(PlayerException error) async {
    if (_disposed || _queue.isEmpty || _recovering) return;
    final trackId = currentTrack?.id;
    if (trackId == null) return;
    final tokenAtError = _loadToken;

    _recovering = true;
    try {
      final position = _player.position;
      _buffering = true;
      _error = null;
      _emit();

      // A dead CDN node is the most common cause and its backups are already
      // known, so trying them beats paying for a fresh resolve.
      if (await _playBackupSource(trackId, tokenAtError, position)) return;

      // The backup attempts above bump the load token themselves, so the
      // supersession check below must compare against the latest value,
      // otherwise it would mistake our own attempts for a newer load.
      final baselineToken = _loadToken;

      if (_autoRetries < _maxAutoRetries) {
        _autoRetries++;
        // Errors on a weak network are often bandwidth-related, so give the
        // next attempt a lighter stream to work with.
        if (_canLowerQuality()) _qualityOverride = _loweredQuality();
        await Future<void>.delayed(_retryBackoff(_autoRetries));
        if (_disposed ||
            currentTrack?.id != trackId ||
            _loadToken != baselineToken) {
          return;
        }
        // Play URLs expire after two hours, so resolve again — but keep the
        // listener where they were instead of restarting the track.
        _prefetch = null;
        await _loadCurrent(initialPosition: position, resetRetries: false);
        return;
      }

      _buffering = false;
      _error = error.message ?? '播放失败';
      _emit();
    } finally {
      _recovering = false;
    }
  }

  /// Switches the current track to its next known CDN node, resuming at
  /// [position]. Returns `true` when playback was handed to a working source.
  Future<bool> _playBackupSource(
    String trackId,
    int tokenAtError,
    Duration position,
  ) async {
    var token = tokenAtError;
    for (var i = _candidateIndex + 1; i < _candidateUrls.length; i++) {
      if (_disposed || currentTrack?.id != trackId || _loadToken != token) {
        // A newer load took over, so leaving playback alone is correct.
        return true;
      }
      token = ++_loadToken;
      try {
        await _player.setAudioSource(
          AudioSource.uri(
            Uri.parse(_candidateUrls[i]),
            headers: _activeHeaders,
          ),
        );
        if (token != _loadToken) return true;
        _candidateIndex = i;
        if (position > Duration.zero) await _player.seek(position);
        if (token != _loadToken) return true;
        _buffering = false;
        _emit();
        await _player.play();
        return true;
      } catch (_) {
        if (_disposed || currentTrack?.id != trackId || _loadToken != token) {
          // Superseded while preparing this node; stop here.
          return true;
        }
        // Try the next backup node.
      }
    }
    return false;
  }

  /// Backoff before the n-th full reload (1s, 2s, 4s, capped at 8s).
  Duration _retryBackoff(int attempt) =>
      Duration(seconds: min(1 << (attempt - 1), 8));

  // --- Broadcasting -------------------------------------------------------

  void _emit() {
    if (_disposed) return;
    final next = state;
    if (next == _lastState) return;
    _lastState = next;
    _stateController.add(next);
  }

  void _broadcastQueue() {
    queue.add([
      for (final track in _queue) _toMediaItem(track, track.duration),
    ]);
  }

  void _broadcastMediaItem(MediaTrack track, Duration duration) {
    mediaItem.add(_toMediaItem(track, duration));
  }

  MediaItem _toMediaItem(MediaTrack track, Duration duration) => MediaItem(
    id: track.id,
    title: track.displayTitle,
    artist: track.artist,
    album: track.partTitle ?? '',
    duration: duration > Duration.zero ? duration : null,
    artUri: _artUri(track.cover),
  );

  Uri? _artUri(String cover) {
    final resolved = ImageUrl.resolve(cover, width: 512);
    return resolved == null ? null : Uri.tryParse(resolved);
  }

  PlaybackState _buildPlaybackState() => PlaybackState(
    controls: [
      MediaControl.skipToPrevious,
      if (_player.playing) MediaControl.pause else MediaControl.play,
      MediaControl.skipToNext,
    ],
    systemActions: const {MediaAction.seek},
    androidCompactActionIndices: const [0, 1, 2],
    processingState: _mapProcessingState(_player.processingState),
    playing: _player.playing,
    updatePosition: _trackLoaded ? _player.position : _latestPosition,
    bufferedPosition: _trackLoaded ? _player.bufferedPosition : Duration.zero,
    speed: _player.speed,
    queueIndex: _currentIndex >= 0 ? _currentIndex : null,
  );

  AudioProcessingState _mapProcessingState(ProcessingState state) =>
      switch (state) {
        ProcessingState.idle => AudioProcessingState.idle,
        ProcessingState.loading => AudioProcessingState.loading,
        ProcessingState.buffering => AudioProcessingState.buffering,
        ProcessingState.ready => AudioProcessingState.ready,
        ProcessingState.completed => AudioProcessingState.completed,
      };

  // --- Persistence --------------------------------------------------------

  void _restore() {
    _mode = PlayMode.fromStorage(_prefs.getString(_modeKey));

    final raw = _prefs.getString(_queueKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _queue = [
            for (final item in decoded)
              if (item is Map)
                MediaTrack.fromJson(item.map((k, v) => MapEntry('$k', v))),
          ];
        }
      } on FormatException {
        _queue = [];
      }
    }

    final savedIndex = _prefs.getInt(_indexKey) ?? -1;
    _currentIndex = savedIndex >= 0 && savedIndex < _queue.length
        ? savedIndex
        : (_queue.isEmpty ? -1 : 0);
    _duration = currentTrack?.duration ?? Duration.zero;
    _restoredPosition = _loadSavedPosition(currentTrack);
    _restoredTrackId = _restoredPosition > Duration.zero
        ? currentTrack?.id
        : null;
    _latestPosition = _restoredPosition;
    _rebuildShuffleOrder(lead: _currentIndex >= 0 ? _currentIndex : null);
    _broadcastQueue();

    final track = currentTrack;
    if (track != null) _broadcastMediaItem(track, _duration);
    playbackState.add(_buildPlaybackState());
    _lastState = state;
  }

  /// Reads the position saved for [track], discarding entries left by another
  /// track or positions beyond the track's duration.
  Duration _loadSavedPosition(MediaTrack? track) {
    if (track == null) return Duration.zero;
    final raw = _prefs.getString(_positionKey);
    if (raw == null || raw.isEmpty) return Duration.zero;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return Duration.zero;
      if (decoded['trackId'] != track.id) return Duration.zero;
      final millis = decoded['positionMs'];
      if (millis is! num || millis <= 0) return Duration.zero;
      final position = Duration(milliseconds: millis.toInt());
      if (_duration > Duration.zero && position >= _duration) {
        return Duration.zero;
      }
      return position;
    } on FormatException {
      return Duration.zero;
    }
  }

  Duration _pendingRestoredPosition() {
    final track = currentTrack;
    if (track == null || _restoredTrackId != track.id) return Duration.zero;
    return _restoredPosition;
  }

  void _clearRestoredPosition() {
    _restoredPosition = Duration.zero;
    _restoredTrackId = null;
  }

  void _onPlayerPosition(Duration position) {
    if (_disposed || !_trackLoaded) return;
    _updatePosition(position);
  }

  void _updatePosition(Duration position) {
    final safe = position < Duration.zero ? Duration.zero : position;
    _latestPosition = safe;
    if (!_positionController.isClosed) _positionController.add(safe);
  }

  void _savePositionPeriodically() {
    if (_disposed || !_trackLoaded || !_player.playing) return;
    unawaited(_persistPosition());
  }

  /// Persists the current track's progress; called when the app leaves the
  /// foreground so progress survives the process being killed.
  Future<void> savePlaybackProgress() {
    if (currentTrack == null) return Future<void>.value();
    return _persistPosition(_trackLoaded ? _player.position : _latestPosition);
  }

  Future<void> _persistPosition([Duration? position]) async {
    final track = currentTrack;
    if (track == null) return;
    final value = position ?? (_trackLoaded ? _player.position : _latestPosition);
    final safe = value < Duration.zero ? Duration.zero : value;
    await _prefs.setString(
      _positionKey,
      jsonEncode({
        'trackId': track.id,
        'positionMs': safe.inMilliseconds,
      }),
    );
  }

  Future<void> _persistQueue() async {
    await _prefs.setString(
      _queueKey,
      jsonEncode([for (final track in _queue) track.toJson()]),
    );
  }

  Future<void> _persistIndex() => _prefs.setInt(_indexKey, _currentIndex);
}

/// Reordered queue together with the index the current entry ends up at.
typedef PlayNextPlan = ({List<MediaTrack> queue, int currentIndex});

/// The part of [tracks] that is not queued yet, in order.
///
/// Entries are matched by [MediaTrack.partKey], like [planPlayNext], and
/// repeats inside [tracks] itself are dropped as well. The result is meant to
/// be appended to [queue], leaving the entry playing untouched.
List<MediaTrack> planAppendTracks(
  List<MediaTrack> queue,
  Iterable<MediaTrack> tracks,
) {
  final known = {for (final track in queue) track.partKey};
  return [
    for (final track in tracks)
      if (known.add(track.partKey)) track,
  ];
}

/// Rewrites [queue] so the entry [track] plays directly after the entry at
/// [currentIndex], moving it there when the queue already holds that video
/// part.
///
/// Returns `null` when the request cannot change anything: [track] is the entry
/// that is playing, which cannot be moved behind itself.
PlayNextPlan? planPlayNext(
  List<MediaTrack> queue,
  int currentIndex,
  MediaTrack track,
) {
  assert(currentIndex >= 0 && currentIndex < queue.length);
  final existing = queue.indexWhere((item) => item.partKey == track.partKey);
  if (existing == currentIndex) return null;

  final next = List.of(queue);
  if (existing < 0) {
    next.insert(currentIndex + 1, track);
    return (queue: next, currentIndex: currentIndex);
  }
  final moved = next.removeAt(existing);
  // Taking an entry from before the current one shifts that one down a slot.
  final index = existing < currentIndex ? currentIndex - 1 : currentIndex;
  next.insert(index + 1, moved);
  return (queue: next, currentIndex: index);
}

/// A resolved network source for one track, URLs in preference order.
class _Playable {
  const _Playable({
    required this.urls,
    required this.headers,
    required this.duration,
    this.cacheKey,
  });

  final List<String> urls;
  final Map<String, String> headers;
  final Duration duration;

  /// Cache identity, `null` when the source cannot be cached.
  final String? cacheKey;
}

/// A play URL resolved ahead of time for the next queue entry.
class _PrefetchedPlayable {
  const _PrefetchedPlayable({
    required this.key,
    required this.urls,
    required this.headers,
    required this.duration,
    required this.fetchedAt,
    this.cacheKey,
  });

  final String key;
  final List<String> urls;
  final Map<String, String> headers;
  final Duration duration;
  final DateTime fetchedAt;
  final String? cacheKey;

  bool get isFresh =>
      DateTime.now().difference(fetchedAt) < BiliAudioService._prefetchTtl;
}
