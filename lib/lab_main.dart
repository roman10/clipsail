import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'diagnostics/diagnostic_controller.dart';
import 'diagnostics/diagnostic_page.dart';
import 'diagnostics/diagnostic_report.dart';
import 'diagnostics/diagnostic_store.dart';
import 'jobs/job_controller.dart';
import 'inputs/input_controller.dart';
import 'inputs/input_platform.dart';
import 'inputs/input_store.dart';
import 'jobs/job_record.dart';
import 'jobs/job_store.dart';
import 'legal/supplemental_licenses.dart';
import 'media/ffmpeg_media_engine.dart';
import 'media/generated_fixture.dart';
import 'media/media_engine.dart';
import 'platform/media_platform.dart';
import 'platform/processing_lifecycle.dart';
import 'platform/processing_notifications.dart';
import 'platform/processing_notification_controls.dart';
import 'storage/cache_maintenance.dart';
import 'storage/storage_page.dart';

void main() {
  registerSupplementalLicenses();
  runApp(const ConverterApp());
}

class ConverterApp extends StatelessWidget {
  const ConverterApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Video Converter Lab',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff155e75)),
      useMaterial3: true,
    ),
    home: const EngineLab(),
  );
}

class EngineLab extends StatefulWidget {
  const EngineLab({super.key});
  @override
  State<EngineLab> createState() => _EngineLabState();
}

class _EngineLabState extends State<EngineLab> {
  final MediaEngine _engine = FfmpegMediaEngine();
  JobController? _jobs;
  InputController? _inputs;
  CacheMaintenance? _maintenance;
  bool _importing = false;
  final ResultPlatform _platform = MethodResultPlatform();
  final _lifecycle = NativeProcessingLifecycle();
  ProcessingPolicy? _processingPolicy;
  String? _selectedJobId;
  bool _exporting = false;
  EngineInfo? _engineInfo;
  MediaInfo? _media;
  File? _input;
  ConversionResult? _result;
  AudioTarget _target = AudioTarget.mp3;
  bool _videoOutput = true;
  final _sizeController = TextEditingController();
  bool _busy = false;
  bool _converting = false;
  double _progress = 0;
  String _status = 'Loading native engine…';
  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() => _guard(() async {
    final support = await getApplicationSupportDirectory();
    final maintenance = CacheMaintenance(
      support,
      isBusy: () => (_jobs?.isRunning ?? false) || (_inputs?.isBusy ?? false),
      selectedInputs: () => [if (_input != null) _input!.path],
    );
    _maintenance = maintenance;
    final retainedCleanup = await maintenance.recoverTrash();
    _engineInfo = await _engine.initialize();
    final inputs = InputController(InputStore(support), MethodInputPlatform());
    await inputs.initialize();
    _inputs = inputs;
    inputs.addListener(_inputChanged);
    _processingPolicy = await _lifecycle.policy();
    final jobs = JobController(
      JobStore(support),
      _engine,
      platform: _platform,
      lifecycle: _lifecycle,
    );
    await jobs.initialize();
    _jobs = jobs;
    jobs.addListener(_jobChanged);
    final completed = jobs.records
        .where((r) => r.state == JobState.completed)
        .firstOrNull;
    if (completed != null) {
      _result = (await jobs.store.artifact(completed))?.result;
      _selectedJobId = completed.id;
    }
    _status = 'Engine ready. Select media or generate a test tone.';
    if (jobs.records.any((r) => r.state == JobState.interrupted)) {
      _status =
          'An earlier conversion was interrupted. Restart it from saved jobs.';
    }
    if (jobs.store.warnings.isNotEmpty) _status = jobs.store.warnings.first;
    if (jobs.records.any((r) => r.exportState == ExportState.interrupted)) {
      _status = 'An earlier save/share was interrupted. Check its destination before saving another copy.';
    }
    if (inputs.warnings.isNotEmpty) _status = inputs.warnings.first;
    if (retainedCleanup > 0) {
      _status = 'Some earlier storage cleanup could not finish. Its private files were retained; review App storage.';
    }
  });
  void _inputChanged() {
    if (mounted) setState(() {});
  }

  void _jobChanged() {
    if (mounted) {
      setState(() {
        _progress = _jobs!.progress;
        _processingPolicy = _jobs!.processingPolicy ?? _processingPolicy;
      });
    }
  }

  Future<void> _guard(Future<void> Function() action) async {
    setState(() {
      _busy = true;
    });
    try {
      await action();
    } catch (error) {
      _status = error is MediaFailure
          ? error.message
          : error is FileActionFailure
          ? error.message
          : error is InputFailure
          ? error.message
          : 'Operation failed. Check the native build and available storage.';
      if (error is FileActionFailure && error.cleanupPending) {
        _status += ' A partial copy may remain at the destination.';
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _converting = false;
          _exporting = false;
          _importing = false;
        });
      }
    }
  }

  Future<void> _setInput(File file) async {
    _media = await _engine.probe(file.path);
    _input = file;
    // Earlier staged inputs may be referenced by durable jobs. Retention cleanup
    // must use those references, never delete the previous selection blindly.
    _result = null;
    _selectedJobId = null;
    _status = 'Media inspected. Ready to convert.';
    _videoOutput = _media!.video != null;
  }

  Future<void> _select([InputKind kind = InputKind.files]) => _guard(() async {
    _importing = true;
    _status = 'Importing selected media…';
    if (mounted) setState(() {});
    final selected = await _inputs!.acquire(kind);
    if (selected == null) {
      _status = 'Import canceled. The original file was left untouched.';
      return;
    }
    await _setInput(selected.file);
    _status = 'Imported copy verified and inspected. Ready to convert.';
  });
  Future<void> _tone() => _guard(() async {
    final support = await getApplicationSupportDirectory();
    final directory = await Directory(p.join(support.path, 'inputs'))
        .create(recursive: true);
    await _setInput(
      await createToneFixture(await directory.createTemp('tone-')),
    );
  });
  Future<void> _demoVideo() => _guard(() async {
    final support = await getApplicationSupportDirectory();
    final directory = await Directory(p.join(support.path, 'inputs'))
        .create(recursive: true);
    final staging = await directory.createTemp('video-');
    final bytes = await rootBundle.load('assets/fixtures/landscape.mp4');
    final input = await File(p.join(staging.path, 'demo.mp4')).writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
    await _setInput(input);
  });
  @override
  void dispose() {
    _sizeController.dispose();
    _jobs?.removeListener(_jobChanged);
    _jobs?.dispose();
    _inputs?.removeListener(_inputChanged);
    _inputs?.dispose();
    super.dispose();
  }

  Future<void> _convert() => _guard(() async {
    _converting = true;
    _progress = 0;
    _status = 'Converting and validating…';
    if (mounted) setState(() {});
    late JobRequest request;
    if (_videoOutput) {
      final text = _sizeController.text.trim();
      final mb = double.tryParse(text);
      if (text.isNotEmpty && (mb == null || !mb.isFinite || mb <= 0)) {
        _status = 'Enter a positive target size in decimal MB.';
        return;
      }
      request = JobRequest.video(
        VideoSettings(targetBytes: mb == null ? null : (mb * 1000000).floor()),
      );
    } else {
      request = JobRequest.audio(_target);
    }
    _result = await _jobs!.createAndRun(_input!, request);
    _selectedJobId = _jobs!.records
        .firstWhere(
          (r) =>
              r.resultPath != null &&
              _jobs!.store.file(r.resultPath!).path == _result!.file.path,
        )
        .id;
    _status = 'Conversion passed: metadata, duration, size, and full decode.';
  });
  Future<void> _restart(JobRecord record) => _guard(() async {
    _converting = true;
    _status = 'Restarting the saved request from the beginning…';
    _result = await _jobs!.run(record.id);
    _selectedJobId = record.id;
    _status = 'Restarted conversion validated and retained.';
  });
  Future<void> _exportResult(ExportKind kind) => _guard(() async {
    _exporting = true;
    _status = kind == ExportKind.save
        ? 'Choose where to save your copy…'
        : 'Opening share sheet…';
    if (mounted) setState(() {});
    final outcome = kind == ExportKind.save
        ? await _jobs!.saveResult(_selectedJobId!)
        : await _jobs!.shareResult(_selectedJobId!);
    _status = switch (outcome) {
      FileActionOutcome.saved =>
        'Saved copy verified. Your result is also kept in the app.',
      FileActionOutcome.canceled =>
        'File action canceled. Your result is kept in the app.',
      FileActionOutcome.handedOff =>
        'Share action handed to the system. Your result is kept in the app.',
    };
    final job = _jobs!.records.firstWhere((r) => r.id == _selectedJobId);
    if (job.exportCleanupPending) {
      _status += ' A partial copy may remain at the destination.';
    }
  });
  Future<void> _openResult({bool savedCopy = false}) => _guard(() async {
    await _jobs!.openResult(_selectedJobId!, savedCopy: savedCopy);
    _status = 'Open request sent to the system.';
  });
  Future<void> _checkSavedCopy() => _guard(() async {
    _exporting = true;
    _status = 'Checking the earlier saved copy…';
    if (mounted) setState(() {});
    final status = await _jobs!.checkSavedCopy(_selectedJobId!);
    _status = switch (status) {
      SaveCheckStatus.systemConfirmed => 'Photos confirmed the earlier save.',
      SaveCheckStatus.verified =>
        'Earlier saved copy verified. No new copy was created.',
      SaveCheckStatus.incomplete => 'The earlier copy is incomplete or has changed. It was left untouched. Your result is still in the app.',
      SaveCheckStatus.missing =>
        'The earlier copy was not found. Your result is still in the app.',
      SaveCheckStatus.unknown => 'The earlier save could not be located. Check its destination before saving another copy.',
      SaveCheckStatus.canceled =>
        'Check canceled. The earlier save outcome is still uncertain.',
    };
  });
  Future<void> _diagnostics() => _guard(() async {
    final controller = DiagnosticController(
      DiagnosticStore(await getApplicationSupportDirectory()),
      _platform,
    );
    try {
      await controller.initialize();
      final environment = await DiagnosticEnvironment.fetch(
        Platform.operatingSystem,
      );
      final report = DiagnosticReport.build(
        environment,
        _engineInfo,
        _jobs?.records ?? const <JobRecord>[],
      );
      if (mounted) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) =>
                DiagnosticPage(controller: controller, report: report),
          ),
        );
      }
    } finally {
      controller.dispose();
    }
  });
  Future<void> _storage() => _guard(() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => StoragePage(maintenance: _maintenance!),
      ),
    );
    await _inputs?.initialize();
  });
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Video Converter · Phase 0'),
      actions: [
        IconButton(
          tooltip: 'Licenses',
          onPressed: _busy
              ? null
              : () => showLicensePage(
                  context: context,
                  applicationName: 'Video Converter Lab',
                ),
          icon: const Icon(Icons.info_outline),
        ),
        IconButton(
          tooltip: 'App storage',
          onPressed: _busy || _maintenance == null ? null : _storage,
          icon: const Icon(Icons.storage_outlined),
        ),
        IconButton(
          tooltip: 'Diagnostic report',
          onPressed: _busy ? null : _diagnostics,
          icon: const Icon(Icons.description_outlined),
        ),
      ],
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            'FFmpeg integration lab',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text(
            _processingPolicy == ProcessingPolicy.foregroundOnly
                ? 'Keep the app open for this conversion. Leaving the app stops processing safely; restart it from saved jobs.'
                : 'Local processing. Background processing follows system limits. If it stops, restart the conversion from saved jobs. Save or share a validated result when ready.',
          ),
          const SizedBox(height: 20),
          ProcessingNotificationControls(
            platform: const NativeProcessingNotifications(),
            enabled: !_busy,
          ),
          if (_engineInfo case final info?)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'FFmpeg ${info.ffmpegVersion}\nFFmpegKitNext ${info.wrapperVersion}\nMP3: ${info.encoders.contains('libmp3lame') ? 'compiled' : 'missing'} · AAC: ${info.encoders.contains('aac') ? 'compiled' : 'missing'}\nExternal libraries: ${info.externalLibraries.join(', ')}',
                ),
              ),
            ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              OutlinedButton.icon(
                onPressed: _busy || _inputs == null ? null : () => _select(),
                icon: const Icon(Icons.folder_open),
                label: const Text('Select media'),
              ),
              OutlinedButton.icon(
                onPressed: _busy || _inputs == null
                    ? null
                    : () => _select(InputKind.photos),
                icon: const Icon(Icons.photo_library),
                label: const Text('Select video from Photos'),
              ),
              OutlinedButton.icon(
                onPressed: _busy || _engineInfo == null ? null : _demoVideo,
                icon: const Icon(Icons.movie),
                label: const Text('Load test video'),
              ),
              OutlinedButton.icon(
                onPressed: _busy || _engineInfo == null ? null : _tone,
                icon: const Icon(Icons.graphic_eq),
                label: const Text('Generate test WAV'),
              ),
            ],
          ),
          if (_media case final media?) ...[
            const SizedBox(height: 20),
            Text(
              '${media.format} · ${media.duration.inMilliseconds / 1000}s\n${media.streams.map((s) => '${s.type}: ${s.codec}').join(', ')}',
            ),
            const SizedBox(height: 16),
            if (media.video != null)
              SwitchListTile(
                title: const Text('MP4 video output'),
                subtitle: const Text('H.264 + AAC · up to 1080p/30'),
                value: _videoOutput,
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _videoOutput = value;
                      }),
              ),
            if (_videoOutput)
              TextField(
                controller: _sizeController,
                enabled: !_busy,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Target size in MB (optional)',
                  helperText:
                      '1 MB = 1,000,000 bytes. At most one correction pass.',
                ),
              ),
            if (!_videoOutput)
              SegmentedButton<AudioTarget>(
                segments: AudioTarget.values
                    .map(
                      (target) => ButtonSegment(
                        value: target,
                        label: Text(target.extension.toUpperCase()),
                      ),
                    )
                    .toList(),
                selected: {_target},
                onSelectionChanged: _busy
                    ? null
                    : (selection) => setState(() {
                        _target = selection.single;
                      }),
              ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _busy || (!_videoOutput && !media.hasAudio)
                  ? null
                  : _convert,
              child: Text(_videoOutput ? 'Convert video' : 'Convert audio'),
            ),
          ],
          if (_importing) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: _inputs?.progress.fraction),
            Text(switch (_inputs!.progress.phase) {
              InputPhase.choosing => 'Choose media to import.',
              InputPhase.waiting =>
                'Waiting for the provider to make the media available…',
              InputPhase.copying =>
                'Importing ${_inputs!.progress.bytes} bytes${_inputs!.progress.total == null ? '' : ' of ${_inputs!.progress.total}'}…',
              InputPhase.verifying => 'Verifying the imported copy…',
            }),
            TextButton(
              onPressed: () async {
                setState(() => _status = 'Canceling import…');
                await _inputs!.cancel();
              },
              child: const Text('Cancel import'),
            ),
          ],
          if (_converting || _exporting) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: _progress),
            TextButton(
              onPressed: () async {
                setState(() {
                  _status = 'Canceling…';
                });
                await _jobs!.cancel();
              },
              child: Text(
                _exporting ? 'Cancel file action' : 'Cancel conversion',
              ),
            ),
          ],
          const SizedBox(height: 20),
          Text(_status, key: const Key('status')),
          if (_inputs case final inputs? when inputs.entries.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Text('Imported media kept in the app'),
            for (final input in inputs.entries.take(5))
              ListTile(
                title: Text('Staged input · ${input.bytes} bytes'),
                trailing: const Icon(Icons.play_circle_outline),
                enabled: !_busy,
                onTap: _busy
                    ? null
                    : () => _guard(() async {
                        await _setInput(input.file);
                      }),
              ),
          ],
          if (_result case final result?) ...[
            const SizedBox(height: 16),
            Text(
              'Validated result: ${result.bytes} bytes · ${result.media.duration.inMilliseconds / 1000}s',
            ),
            const Text(
              'Retained in app storage. Saving or sharing creates a separate copy.',
            ),
            if (_selectedJobId != null) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  FilledButton.tonal(
                    key: const Key('save-result'),
                    onPressed: _busy
                        ? null
                        : () => _exportResult(ExportKind.save),
                    child: const Text('Save copy'),
                  ),
                  OutlinedButton(
                    key: const Key('open-result'),
                    onPressed: _busy ? null : _openResult,
                    child: const Text('Open result'),
                  ),
                  OutlinedButton(
                    key: const Key('share-result'),
                    onPressed: _busy
                        ? null
                        : () => _exportResult(ExportKind.share),
                    child: const Text('Share'),
                  ),
                  if (_jobs!.records
                              .firstWhere((r) => r.id == _selectedJobId)
                              .exportKind ==
                          ExportKind.save &&
                      _jobs!.records
                              .firstWhere((r) => r.id == _selectedJobId)
                              .exportState ==
                          ExportState.interrupted)
                    OutlinedButton(
                      key: const Key('check-saved-result'),
                      onPressed: _busy ? null : _checkSavedCopy,
                      child: const Text('Check saved copy'),
                    ),
                  if (_jobs!.records
                      .firstWhere((r) => r.id == _selectedJobId)
                      .exportVerified)
                    Semantics(
                      identifier:
                          'saved-export-${_jobs!.records.firstWhere((r) => r.id == _selectedJobId).exportAttemptId}',
                      child: OutlinedButton(
                        key: const Key('open-saved-result'),
                        onPressed: _busy
                            ? null
                            : () => _openResult(savedCopy: true),
                        child: const Text('Open saved copy'),
                      ),
                    ),
                ],
              ),
            ],
          ],
          if (_jobs case final jobs?) ...[
            const SizedBox(height: 20),
            Text('Saved jobs', style: Theme.of(context).textTheme.titleMedium),
            for (final job in jobs.records.take(10))
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '${job.request.operation.name} · ${job.state.name}',
                ),
                subtitle: Text(
                  'Run ${job.runCount} · ${job.resultBytes ?? 0} result bytes · file action: ${job.exportState.name}',
                ),
                trailing: job.canRestart || job.state == JobState.ready
                    ? TextButton(
                        onPressed: _busy ? null : () => _restart(job),
                        child: const Text('Restart'),
                      )
                    : null,
                onTap: _busy || job.state != JobState.completed
                    ? null
                    : () => _guard(() async {
                        _result = (await jobs.store.artifact(job))?.result;
                        _selectedJobId = job.id;
                        _status = 'Retained result selected.';
                      }),
              ),
          ],
        ],
      ),
    ),
  );
}
