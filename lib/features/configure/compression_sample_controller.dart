import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';

import 'compression_sample_lease.dart';

enum CompressionSampleSide { original, sample }

/// Serializes platform-player mutations independently of (but within) the
/// whole-route native/source lease. No second FFmpeg or lifecycle owner.
class CompressionSampleController extends ChangeNotifier {
  CompressionSampleController(this.lease) {
    lease.bindPlayerDisposal(_disposePlayers);
    lease.addListener(_changed);
  }
  final CompressionSampleLease lease;
  VideoPlayerController? original, sample;
  CompressionSampleSide side = CompressionSampleSide.original;
  bool originalReady = false, sampleReady = false, unavailable = false;
  bool _closed = false, _foreground = true;
  int _playbackIntent = 0;
  Future<void> _operations = Future.value();
  Future<void>? _opening, _closing;
  VideoPlayerController? get active =>
      side == CompressionSampleSide.original ? original : sample;
  bool get ready =>
      side == CompressionSampleSide.original ? originalReady : sampleReady;
  Duration get relativePosition {
    final position = active?.value.position ?? Duration.zero;
    final relative = side == CompressionSampleSide.original
        ? position - lease.plan.sourceStart
        : position;
    return Duration(
      microseconds: relative.inMicroseconds.clamp(
        0,
        lease.plan.duration.inMicroseconds,
      ),
    );
  }

  Future<void> open() => _closed ? Future.value() : (_opening ??= _open());
  Future<void> _open() async {
    final player = VideoPlayerController.file(lease.reviewed.source.input.file);
    original = player;
    try {
      await player.initialize();
      if (_closed) return;
      await player.setVolume(lease.plan.video.settings.edits.mute ? 0 : 1);
      if (_closed) return;
      await player.seekTo(lease.plan.sourceStart);
      if (_closed) return;
      originalReady = true;
      player.addListener(_tick);
    } catch (_) {
      unavailable = true;
    }
    _changed();
  }

  Future<void> generate() => _serial(() async {
    if (!originalReady ||
        unavailable ||
        lease.state != CompressionSampleState.reviewed) {
      return;
    }
    await original!.pause();
    await lease.generate();
    if (_closed || lease.output == null) return;
    final player = VideoPlayerController.file(lease.output!.file);
    sample = player;
    try {
      await player.initialize();
      if (_closed) return;
      await player.setVolume(lease.plan.video.settings.edits.mute ? 0 : 1);
      if (_closed) return;
      await player.seekTo(Duration.zero);
      if (_closed) return;
      sampleReady = true;
      player.addListener(_tick);
    } catch (_) {
      unavailable = true;
    }
    _changed();
  });

  Future<void> _serial(Future<void> Function() action) {
    if (_closed) return Future.value();
    final next = _operations.then((_) async {
      if (!_closed) await action();
    });
    _operations = next.catchError((Object _) {
      unavailable = true;
      _changed();
    });
    return _operations;
  }

  bool _canPlay(int intent) =>
      !_closed &&
      !unavailable &&
      _foreground &&
      intent == _playbackIntent &&
      lease.isForeground();

  Future<void> select(CompressionSampleSide next) {
    final intent = _foreground && lease.isForeground() ? _playbackIntent : -1;
    return _serial(() async {
      if (!sampleReady ||
          !originalReady ||
          unavailable ||
          side == next ||
          !_canPlay(intent)) {
        return;
      }
      final relative = relativePosition;
      final playing = active!.value.isPlaying;
      await active!.pause();
      if (_closed) return;
      side = next;
      await active!.seekTo(
        next == CompressionSampleSide.original
            ? lease.plan.sourceStart + relative
            : relative,
      );
      if (_closed) return;
      if (playing && _canPlay(intent)) await active!.play();
      _changed();
    });
  }

  Future<void> togglePlayback() {
    final intent = _foreground && lease.isForeground() ? _playbackIntent : -1;
    return _serial(() async {
      if (!ready || unavailable) return;
      final player = active!;
      if (player.value.isPlaying) {
        await player.pause();
      } else {
        if (!_canPlay(intent)) return;
        if (relativePosition >= lease.plan.duration) {
          await player.seekTo(
            side == CompressionSampleSide.original
                ? lease.plan.sourceStart
                : Duration.zero,
          );
        }
        if (_canPlay(intent)) await player.play();
      }
      _changed();
    });
  }

  Duration? _nextSeek;

  /// A drag asks for many positions. Only the latest one waits behind the seek
  /// in progress, so the player does not replay the whole drag after release.
  Future<void> seek(Duration relative) {
    final waiting = _nextSeek != null;
    _nextSeek = relative;
    if (waiting) return _operations;
    return _serial(() async {
      final next = _nextSeek!;
      _nextSeek = null;
      if (!ready || unavailable) return;
      final value = Duration(
        microseconds: next.inMicroseconds.clamp(
          0,
          lease.plan.duration.inMicroseconds,
        ),
      );
      await active!.seekTo(
        side == CompressionSampleSide.original
            ? lease.plan.sourceStart + value
            : value,
      );
      _changed();
    });
  }

  void resume() {
    _foreground = true;
    // Only a new explicit playback gesture may use the current intent.
  }

  void background() {
    _foreground = false;
    _playbackIntent++;
    lease.background();
    // Synchronous intent invalidation prevents an in-flight seek from playing
    // before this serialized pause, even if foreground returns during the seek.
    _serial(() async {
      await original?.pause();
      await sample?.pause();
    }).ignore();
  }

  void _tick() {
    if (_closed) return;
    if (active?.value.hasError == true && !unavailable) {
      unavailable = true;
      _serial(() async {
        await original?.pause();
        await sample?.pause();
      }).ignore();
    }
    if (!unavailable &&
        ready &&
        active!.value.isPlaying &&
        relativePosition >= lease.plan.duration) {
      _serial(() async {
        await active?.pause();
      }).ignore();
    }
    _changed();
  }

  void _changed() {
    if (!_closed) notifyListeners();
  }

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    _playbackIntent++;
    lease.removeListener(_changed);
    await lease.close();
    super.dispose();
  }

  Future<void> _disposePlayers() async {
    _closed = true;
    _playbackIntent++;
    await _opening;
    await _operations;
    original?.removeListener(_tick);
    sample?.removeListener(_tick);
    // Await both even when one disposal fails; caller then retains temp bytes.
    await Future.wait([
      if (original != null) original!.dispose(),
      if (sample != null) sample!.dispose(),
    ], eagerError: false);
    original = null;
    sample = null;
  }
}
