/// The just_audio adapter behind [SpeechAudioQueue], built on `just_audio`'s
/// public [AudioPlayer] API (no raw `MethodChannelJustAudio` / private Java
/// wire protocol coupling).
library;

import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';

import 'speech_audio_queue.dart';

/// Factory creating a fresh [AudioPlayer] per speaking run, injectable for tests.
typedef SpeechAudioPlayerFactory = AudioPlayer Function();

class JustAudioSpeechQueue implements SpeechAudioQueue {
  JustAudioSpeechQueue({
    SpeechAudioPlayerFactory? createPlayer,
    Future<bool> Function()? requestFocus,
    Stream<AudioInterruptionEvent>? interruptions,
    Stream<void>? becomingNoisy,
  })  : _createPlayer = createPlayer ?? (() => AudioPlayer()),
        _requestFocus = requestFocus ?? _activateAudioSession,
        _interruptionsIn = interruptions,
        _becomingNoisyIn = becomingNoisy;

  final SpeechAudioPlayerFactory _createPlayer;
  final Future<bool> Function() _requestFocus;
  final Stream<AudioInterruptionEvent>? _interruptionsIn;
  final Stream<void>? _becomingNoisyIn;

  AudioPlayer? _player;
  StreamSubscription<int?>? _indexSub;
  StreamSubscription<ProcessingState>? _stateSub;
  StreamSubscription<PlaybackEvent>? _eventSub;
  int _length = 0;
  int? _lastIndex;
  ProcessingState _state = ProcessingState.idle;
  bool _playing = false;
  double _speed = 1.0;
  bool _disposed = false;
  bool _interrupted = false;
  bool _watchingSession = false;
  final _sessionSubs = <StreamSubscription<Object?>>[];

  final _index = StreamController<int>.broadcast();
  final _completed = StreamController<void>.broadcast();
  final _errors = StreamController<Object>.broadcast();
  final _interruptions = StreamController<SpeechInterruption>.broadcast();

  static Future<bool> _activateAudioSession() async {
    final session = await AudioSession.instance;
    return session.setActive(true);
  }

  Future<AudioPlayer> _open() async {
    final existing = _player;
    if (existing != null) return existing;
    final player = _createPlayer();
    _player = player;
    _listen(player);
    if (_speed != 1.0) {
      try {
        await player.setSpeed(_speed);
      } catch (_) {
        // Speed mismatch is no reason for silence.
      }
    }
    return player;
  }

  void _listen(AudioPlayer player) {
    _indexSub = player.currentIndexStream.listen((index) {
      if (!identical(_player, player)) return;
      if (index != null && index != _lastIndex) {
        _lastIndex = index;
        _index.add(index);
      }
    });
    _stateSub = player.processingStateStream.listen((s) {
      if (!identical(_player, player)) return;
      final was = _state;
      _state = s;
      if (_state == ProcessingState.completed &&
          was != ProcessingState.completed) {
        _completed.add(null);
      }
    });
    _eventSub = player.playbackEventStream.listen(
      (_) {},
      onError: (Object error, StackTrace _) {
        if (!identical(_player, player)) return;
        _playing = false;
        _errors.add(error);
      },
    );
  }

  void _watchSession() {
    if (_watchingSession) return;
    _watchingSession = true;
    final interruptions = _interruptionsIn;
    final noisy = _becomingNoisyIn;
    if (interruptions != null && noisy != null) {
      _subscribe(interruptions, noisy);
      return;
    }
    unawaited(AudioSession.instance.then<void>((session) {
      if (_disposed) return;
      _subscribe(
        interruptions ?? session.interruptionEventStream,
        noisy ?? session.becomingNoisyEventStream,
      );
    }, onError: (Object _) {}));
  }

  void _subscribe(
      Stream<AudioInterruptionEvent> interruptions, Stream<void> noisy) {
    _sessionSubs
      ..add(interruptions.listen(_onInterruption))
      ..add(noisy.listen((_) {
        if (!_playing) return;
        _interrupted = false;
        _halt(SpeechInterruption.noisy);
      }));
  }

  void _onInterruption(AudioInterruptionEvent e) {
    if (e.begin) {
      if (e.type == AudioInterruptionType.duck) {
        _interrupted = false;
        return;
      }
      if (!_playing) return;
      _halt(SpeechInterruption.began);
      _interrupted = true;
      return;
    }
    final resume = _interrupted && e.type == AudioInterruptionType.pause;
    _interrupted = false;
    if (resume) _interruptions.add(SpeechInterruption.ended);
  }

  void _halt(SpeechInterruption why) {
    _playing = false;
    final player = _player;
    if (player != null) {
      unawaited(player.pause().then<void>((_) {}, onError: (Object _) {}));
    }
    _interruptions.add(why);
  }

  @override
  Future<void> append(String filePath) async {
    final player = await _open();
    if (!identical(player, _player)) return;
    final clip = AudioSource.uri(Uri.file(filePath));
    if (_length == 0) {
      _length = 1;
      await player.setAudioSources([clip], preload: true);
      return;
    }
    final at = _length++;
    await player.addAudioSource(clip);
    if (_playing && _state == ProcessingState.completed) {
      await player.seek(Duration.zero, index: at);
      unawaited(player.play().catchError((Object _) {}));
    }
  }

  @override
  Future<void> play() async {
    final player = _player;
    if (player == null) return;
    _playing = true;
    _interrupted = false;
    _watchSession();
    var granted = true;
    try {
      granted = await _requestFocus();
    } catch (_) {
      // A platform with no audio session is no reason for silence.
    }
    if (!_playing || !identical(player, _player)) return;
    if (!granted) {
      _playing = false;
      _interruptions.add(SpeechInterruption.began);
      return;
    }
    unawaited(player.play().catchError((Object _) {}));
  }

  @override
  Future<void> pause() async {
    _playing = false;
    await _player?.pause();
  }

  @override
  Future<void> resume() => play();

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
    await _player?.setSpeed(speed);
  }

  @override
  Future<void> clear() async {
    _playing = false;
    final player = _player;
    final indexSub = _indexSub;
    final stateSub = _stateSub;
    final eventSub = _eventSub;
    _player = null;
    _indexSub = null;
    _stateSub = null;
    _eventSub = null;
    _length = 0;
    _lastIndex = null;
    _state = ProcessingState.idle;
    await indexSub?.cancel();
    await stateSub?.cancel();
    await eventSub?.cancel();
    if (player != null) {
      try {
        await player.dispose();
      } catch (_) {}
    }
  }

  @override
  bool get playing => _playing;

  @override
  Stream<int> get currentIndexStream => _index.stream;

  @override
  Stream<void> get completedStream => _completed.stream;

  @override
  Stream<Object> get errorStream => _errors.stream;

  @override
  Stream<SpeechInterruption> get interruptionStream => _interruptions.stream;

  @override
  Future<void> dispose() async {
    _disposed = true;
    for (final sub in _sessionSubs) {
      await sub.cancel();
    }
    _sessionSubs.clear();
    await clear();
    await _index.close();
    await _completed.close();
    await _errors.close();
    await _interruptions.close();
  }
}
