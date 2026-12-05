import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/profiles/preset_store.dart';
import 'package:video_converter/profiles/saved_preset.dart';

const request = JobRequest.video(
  VideoSettings(
    encoder: VideoEncoder.mediaCodec,
    edits: MediaEdits(quarterTurns: 1, mute: true),
  ),
);
const internal = FeaturePolicy(internalProEnabled: true);

void main() {
  late Directory root;
  late PresetStore store;
  setUp(() async {
    root = await Directory('.build/test-presets').create(recursive: true);
    root = await root.createTemp('catalog-');
    store = PresetStore(root, policy: internal);
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'CRUD persists versions and old admitted snapshots are immutable',
    () async {
      final first = await store.create('Night edits', request);
      expect(first.request.videoSettings!.encoder, isNull);
      final snapshot = first.snapshot(request);
      final renamed = await store.rename(first, 'Portrait');
      final updated = await store.update(
        renamed,
        const JobRequest.audio(AudioTarget.m4a),
      );
      final duplicate = await store.duplicate(updated, 'Portrait copy');
      expect(updated.version, 3);
      expect(duplicate.version, 1);
      expect(duplicate.id, isNot(first.id));
      expect(
        (await PresetStore(root, policy: internal).load()).presets.length,
        2,
      );
      await expectLater(store.rename(first, 'Stale'), throwsStateError);
      await store.delete(updated);
      expect((await store.load()).presets.single.id, duplicate.id);
      expect(snapshot.name, 'Night edits');
      expect(snapshot.version, 1);
      expect(snapshot.request.edits.quarterTurns, 1);
      expect(snapshot.request.operation, JobOperation.video);
      expect(
        snapshot.toJson(),
        PresetSnapshot.fromJson(
          jsonDecode(jsonEncode(snapshot.toJson())) as Map<String, dynamic>,
        ).toJson(),
      );
    },
  );

  test(
    'built-ins cannot be renamed updated deleted but can be duplicated',
    () async {
      final builtIn = SavedPreset.builtIns.first;
      await expectLater(store.rename(builtIn, 'Changed'), throwsStateError);
      await expectLater(store.update(builtIn, request), throwsStateError);
      await expectLater(store.delete(builtIn), throwsStateError);
      final copy = await store.duplicate(builtIn, 'My MP4');
      expect(copy.builtIn, isFalse);
      expect(copy.id, startsWith('preset-'));
      expect(SavedPreset.builtIns.first.name, 'Convert to MP4');
    },
  );

  test('custom writes require the Pro workflow gate', () async {
    final closed = PresetStore(root, policy: const FeaturePolicy());
    await expectLater(
      closed.create('Closed', request),
      throwsA(isA<FeatureUnavailable>()),
    );
    expect((await closed.load()).presets, isEmpty);
    expect(await closed.catalogFile.exists(), isFalse);
  });

  test('failed write retains old catalog and cleans only its own temporary directory', () async {
    final first = await store.create('Original', request);
    final bytes = await store.catalogFile.readAsBytes();
    final unknown = await Directory('${root.path}/unknown-files').create();
    final failed = PresetStore(
      root,
      policy: internal,
      writeTemporary: (file, text) async {
        await file.writeAsString('partial');
        throw const FileSystemException('Synthetic write failure');
      },
    );
    await expectLater(
      failed.rename(first, 'Unpublished'),
      throwsA(isA<FileSystemException>()),
    );
    expect(await store.catalogFile.readAsBytes(), bytes);
    expect((await store.load()).presets.single.name, 'Original');
    expect(await unknown.exists(), isTrue);
    expect((await root.list().toList()).whereType<Directory>().length, 1);
  });

  test('future and corrupt catalogs reject without replacing bytes', () async {
    await store.create('Original', request);
    final json = jsonDecode(
      await store.catalogFile.readAsString(),
    ) as Map<String, dynamic>;
    for (final invalid in [
      {...json, 'schemaVersion': 2},
      {...json, 'providerUri': 'content://example'},
      {
        ...json,
        'presets': [
          {
            ...(json['presets'] as List).first as Map<String, dynamic>,
            'schemaVersion': 2,
          },
        ],
      },
    ]) {
      final text = jsonEncode(invalid);
      await store.catalogFile.writeAsString(text);
      await expectLater(store.load(), throwsFormatException);
      await expectLater(store.create('New', request), throwsFormatException);
      expect(await store.catalogFile.readAsString(), text);
    }
    await store.catalogFile.writeAsString('{broken');
    await expectLater(store.load(), throwsFormatException);
  });

  test('saved settings reject paths grants raw commands and device-specific overrides', () {
    final preset = SavedPreset.fromReviewed(
      id: 'preset-test',
      name: 'Settings',
      request: request,
    );
    for (final field in ['path', 'uri', 'grant', 'arguments', 'entitlement']) {
      expect(
        () => SavedPreset.fromJson({...preset.toJson(), field: 'x'}),
        throwsFormatException,
      );
      final raw = preset.request.toJson();
      expect(
        () => SavedPreset.fromJson({
          ...preset.toJson(),
          'request': {...raw, field: 'x'},
        }),
        throwsFormatException,
      );
      expect(
        () => SavedPreset.fromJson({
          ...preset.toJson(),
          'request': {
            ...raw,
            'videoSettings': {
              ...preset.request.videoSettings!.toJson(),
              field: 'x',
            },
          },
        }),
        throwsFormatException,
      );
    }
    expect(
      () => SavedPreset.fromReviewed(
        id: 'preset-x',
        name: 'Bad',
        request: const JobRequest.video(
          VideoSettings(androidCodecName: 'codec'),
        ),
      ),
      throwsFormatException,
    );
    expect(
      () => SavedPreset.fromReviewed(
        id: 'preset-x',
        name: 'Bad',
        request: const JobRequest.audio(AudioTarget.mp3),
        quality: CompressionPreset.balanced,
      ),
      throwsFormatException,
    );
  });

  test(
    'independent store instances serialize concurrent catalog changes',
    () async {
      final another = PresetStore(root, policy: internal);
      await Future.wait([
        for (var i = 0; i < 12; i++)
          (i.isEven ? store : another).create('Preset $i', request),
      ]);
      final catalog = await store.load();
      expect(catalog.presets.length, 12);
      expect(catalog.revision, 12);
      expect(catalog.presets.map((p) => p.id).toSet().length, 12);
    },
  );

  test('a short write cannot replace the committed catalog', () async {
    final first = await store.create('Original', request);
    final short = PresetStore(
      root,
      policy: internal,
      writeTemporary: (file, text) async {
        await file.writeAsString('partial');
      },
    );
    await expectLater(short.rename(first, 'Partial'), throwsFormatException);
    expect((await store.load()).presets.single.name, 'Original');
  });

  test(
    'rename cannot replace settings using a forged same-version review',
    () async {
      final original = await store.create('Original', request);
      final forged = SavedPreset.fromReviewed(
        id: original.id,
        name: original.name,
        version: original.version,
        request: const JobRequest.audio(AudioTarget.mp3),
      );
      await expectLater(store.rename(forged, 'Renamed'), throwsStateError);
      expect(
        (await store.load()).presets.single.request.operation,
        JobOperation.video,
      );
    },
  );

  test('linked catalog and linked parent remain untouched', () async {
    final target = await File('${root.path}/external.json')
        .writeAsString('keep');
    await Link(store.catalogFile.path).create(target.path);
    await expectLater(store.load(), throwsFormatException);
    await expectLater(store.create('Name', request), throwsFormatException);
    expect(await target.readAsString(), 'keep');
    await Link(store.catalogFile.path).delete();
    final linked = Link('${root.path}/linked');
    await linked.create(root.path);
    final linkedStore = PresetStore(
      Directory('${linked.path}/nested'),
      policy: internal,
    );
    await expectLater(linkedStore.load(), throwsFormatException);
    expect(await Directory('${root.path}/nested').exists(), isFalse);
  });
  test('advanced video and WAV settings round-trip without losing requested controls', () async {
    final video = await store.create(
      'Custom video',
      const JobRequest.video(
        VideoSettings(
          advancedControls: true,
          targetWidth: 640,
          targetHeight: 360,
          preserveAspectRatio: false,
          encoder: VideoEncoder.mediaCodec,
          videoBitrate: 900000,
        ),
      ),
    );
    final audio = await store.create(
      'PCM voice',
      const JobRequest.audio(
        AudioTarget.wav,
        settings: AudioSettings(
          target: AudioTarget.wav,
          sampleRate: 22050,
          channels: 1,
        ),
      ),
    );
    final loaded = (await store.load()).presets;
    final savedVideo = loaded.singleWhere((p) => p.id == video.id);
    final savedAudio = loaded.singleWhere((p) => p.id == audio.id);
    expect(savedVideo.request.videoSettings!.targetWidth, 640);
    expect(savedVideo.request.videoSettings!.preserveAspectRatio, isFalse);
    expect(savedVideo.request.videoSettings!.advancedControls, isTrue);
    expect(savedVideo.request.videoSettings!.encoder, isNull);
    expect(savedAudio.request.audioSettings!.sampleRate, 22050);
    expect(savedAudio.request.audioSettings!.channels, 1);
    expect(savedAudio.request.audioSettings!.bitrate, isNull);
  });
}
