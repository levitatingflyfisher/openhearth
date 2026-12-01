import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:trellis/features/reader/speech/just_audio_speech_queue.dart';
import 'package:trellis/features/reader/speech/speech_audio_queue.dart';

class _FakeAudioPlayer implements AudioPlayer {
  final indexCtrl = StreamController<int?>.broadcast();
  final stateCtrl = StreamController<ProcessingState>.broadcast();
  final eventCtrl = StreamController<PlaybackEvent>.broadcast();

  final List<AudioSource> sources = [];
  bool playCalled = false;
  bool pauseCalled = false;
  bool disposed = false;
  @override
  double speed = 1.0;
  int? lastSeekIndex;

  @override
  Stream<int?> get currentIndexStream => indexCtrl.stream;

  @override
  Stream<ProcessingState> get processingStateStream => stateCtrl.stream;

  @override
  Stream<PlaybackEvent> get playbackEventStream => eventCtrl.stream;

  @override
  Future<Duration?> setAudioSources(
    List<AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ShuffleOrder? shuffleOrder,
  }) async {
    sources
      ..clear()
      ..addAll(audioSources);
    return Duration.zero;
  }

  @override
  Future<void> addAudioSource(AudioSource audioSource) async {
    sources.add(audioSource);
  }

  @override
  Future<void> play() async {
    playCalled = true;
  }

  @override
  Future<void> pause() async {
    pauseCalled = true;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    lastSeekIndex = index;
  }

  @override
  Future<void> setSpeed(double value) async {
    speed = value;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await indexCtrl.close();
    await stateCtrl.close();
    await eventCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('uses public AudioPlayer API for append, play, pause, speed, clear',
      () async {
    final created = <_FakeAudioPlayer>[];
    final interruptions = StreamController<AudioInterruptionEvent>.broadcast();
    final noisy = StreamController<void>.broadcast();
    final queue = JustAudioSpeechQueue(
      createPlayer: () {
        final p = _FakeAudioPlayer();
        created.add(p);
        return p;
      },
      requestFocus: () async => true,
      interruptions: interruptions.stream,
      becomingNoisy: noisy.stream,
    );

    await queue.setSpeed(1.25);
    await queue.append('/tmp/s0.wav');
    await queue.append('/tmp/s1.wav');
    expect(created, hasLength(1));
    expect(created.single.speed, 1.25);
    expect(created.single.sources, hasLength(2));

    final seenIndices = <int>[];
    final sub = queue.currentIndexStream.listen(seenIndices.add);
    await queue.play();
    expect(queue.playing, isTrue);
    expect(created.single.playCalled, isTrue);

    created.single.indexCtrl.add(0);
    created.single.indexCtrl.add(1);
    await Future<void>.delayed(Duration.zero);
    expect(seenIndices, [0, 1]);

    // Catching up after completion seeks onto the newly appended clip.
    created.single.stateCtrl.add(ProcessingState.completed);
    await Future<void>.delayed(Duration.zero);
    await queue.append('/tmp/s2.wav');
    expect(created.single.lastSeekIndex, 2);

    // Becoming noisy pauses playback and signals interruption.
    final events = <SpeechInterruption>[];
    final intSub = queue.interruptionStream.listen(events.add);
    noisy.add(null);
    await Future<void>.delayed(Duration.zero);
    expect(queue.playing, isFalse);
    expect(created.single.pauseCalled, isTrue);
    expect(events, [SpeechInterruption.noisy]);

    await queue.clear();
    expect(created.single.disposed, isTrue);

    await sub.cancel();
    await intSub.cancel();
    await queue.dispose();
    await interruptions.close();
    await noisy.close();
  });
}
