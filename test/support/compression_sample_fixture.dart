import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:video_converter/app/converter_session.dart';
import 'package:video_converter/app/feature_policy.dart';
import 'package:video_converter/commerce/commerce_controller.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/inputs/input_controller.dart';
import 'package:video_converter/inputs/input_store.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/jobs/job_controller.dart';
import 'package:video_converter/jobs/job_store.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/media/compression_sample.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/media/result_artifact.dart';
import 'package:video_converter/media/media_filmstrip.dart';
import 'package:video_converter/platform/processing_lifecycle.dart';
import 'package:video_converter/storage/compression_sample_store.dart';

import 'session_fixture.dart';

class SampleFixture {
  SampleFixture._(
    this.root,
    FeaturePolicy? features,
    CommerceController? commerce,
  ) {
    engine = SampleEngine();
    lifecycle = SampleLifecycle();
    input = TestInputPlatform(root);
    jobs = TrackingJobs(JobStore(root), engine, lifecycle);
    session = ConverterSession(
      inputs: InputController(InputStore(root), input),
      jobs: jobs,
      engine: engine,
      features: features,
      commerce: commerce,
      previewFilmstrip: EmptySampleFilmstrip(),
      foregroundCheck: () => foreground,
      availableBytes: () async => 1 << 40,
    );
  }
  final Directory root;
  late final SampleEngine engine;
  late final SampleLifecycle lifecycle;
  late final TestInputPlatform input;
  late final TrackingJobs jobs;
  late final ConverterSession session;
  bool foreground = true;
  static Future<SampleFixture> create({
    FeaturePolicy? features = const FeaturePolicy(internalProEnabled: true),
    CommerceController? commerce,
  }) async {
    final parent = await Directory('.build/sample-fixtures')
        .create(recursive: true);
    final fixture = SampleFixture._(
      (await parent.createTemp('case-')).absolute,
      features,
      commerce,
    );
    await fixture.session.initialize();
    await fixture.session.acquire(InputKind.files);
    return fixture;
  }

  Future<ConversionPlan> plan({MediaEdits edits = const MediaEdits()}) async =>
      ConversionPlan.compress(
        source: session.source!,
        capabilities: await engine.initialize(),
        encoder: VideoEncoder.mediaCodec,
        preset: CompressionPreset.balanced,
        edits: edits,
      );
  Future<void> dispose({bool disposeSession = true}) async {
    if (disposeSession) {
      session.dispose();
      await session.disposalComplete;
    }
    await root.delete(recursive: true);
  }
}

class TrackingJobs extends JobController {
  TrackingJobs(super.store, super.engine, ProcessingLifecycle lifecycle)
    : super(lifecycle: lifecycle);
  bool disposed = false;
  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

class SampleEngine extends TestMediaEngine implements CompressionSampleEngine {
  int sampleCount = 0;
  final started = Completer<void>();
  Completer<void>? release;
  Future<void> Function()? beforeReturn;
  @override
  Future<CompressionSampleOutput> generateCompressionSample({
    required File input,
    required Directory ownedDirectory,
    required CompressionSamplePlan plan,
    void Function(double)? onProgress,
    void Function(MediaStage)? onStage,
  }) async {
    sampleCount++;
    if (!started.isCompleted) started.complete();
    onStage?.call(MediaStage.processing);
    onProgress?.call(.5);
    await release?.future;
    await beforeReturn?.call();
    final file = await File(
      '${ownedDirectory.path}/${CompressionSampleStore.outputName}',
    ).writeAsBytes([7, 8, 9]);
    return CompressionSampleOutput(
      file: file,
      bytes: 3,
      sha256: await fileSha256(file),
      media: MediaInfo(
        format: 'mp4',
        duration: plan.duration,
        streams: [
          MediaStreamInfo(
            type: 'video',
            codec: 'h264',
            width: plan.video.width,
            height: plan.video.height,
            frameRate: plan.video.frameRate.toDouble(),
          ),
          if (plan.video.audioBitrate > 0)
            const MediaStreamInfo(type: 'audio', codec: 'aac'),
        ],
      ),
    );
  }
}

class SampleLifecycle implements ProcessingLifecycle {
  int begins = 0, finishes = 0;
  bool? success;
  Completer<void>? admission, releaseFinish;
  final finishing = Completer<void>();
  void Function(ProcessingStop)? stop;
  final finished = Completer<void>();
  @override
  Future<ProcessingPolicy> begin(
    String token,
    void Function(ProcessingStop) callback,
  ) async {
    begins++;
    stop = callback;
    await admission?.future;
    return ProcessingPolicy.foregroundOnly;
  }

  @override
  void progress(String token, double fraction, MediaStage stage) {}
  @override
  Future<ProcessingStop?> stopReason(String token) async => null;
  @override
  Future<void> finish(String token, {required bool success}) async {
    finishes++;
    if (!finishing.isCompleted) finishing.complete();
    await releaseFinish?.future;
    this.success = success;
    if (!finished.isCompleted) finished.complete();
  }
}

class EmptySampleFilmstrip extends MediaFilmstrip {
  @override
  Future<List<Uint8List>> extract({
    required File input,
    required Directory temporaryRoot,
  }) async => [];
}
