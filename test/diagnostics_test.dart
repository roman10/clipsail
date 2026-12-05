import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/diagnostics/diagnostic_controller.dart';
import 'package:video_converter/diagnostics/diagnostic_page.dart';
import 'package:video_converter/diagnostics/diagnostic_report.dart';
import 'package:video_converter/diagnostics/diagnostic_store.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/platform/file_types.dart';

import 'result_export_test.dart' show FakeResultPlatform;

class FaultReportStore extends DiagnosticStore {
  FaultReportStore(super.support);
  DiagnosticState? failOnce;
  @override
  Future<void> save(DiagnosticRecord record) async {
    if (record.state == failOnce) {
      failOnce = null;
      throw const FileSystemException('Synthetic metadata failure');
    }
    await super.save(record);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late FaultReportStore store;
  late FakeResultPlatform platform;
  late DiagnosticController controller;
  const reviewed = ' \n{ "reviewed": "妈妈", "keep": true }\n';
  setUp(() async {
    root = await Directory.systemTemp.createTemp('diagnostic-contract-');
    store = FaultReportStore(root);
    platform = FakeResultPlatform();
    controller = DiagnosticController(store, platform);
    await controller.initialize();
  });
  tearDown(() async {
    controller.dispose();
    await root.delete(recursive: true);
  });

  test(
    'generated report excludes private fields and untrusted native strings',
    () {
      const canary = 'PRIVATE-canary-filename-path-uri-command-hash';
      final env = DiagnosticEnvironment.fromNative(canary, {
        'osVersion': canary,
        'appVersion': canary,
        'appBuild': canary,
        'model': canary,
        'apiLevel': canary,
      });
      final job = JobRecord(
        id: canary,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        request: const JobRequest.audio(AudioTarget.mp3),
        inputPath: canary,
        sourceBytes: 1234567,
        sourceSha256: canary,
        resultPath: canary,
        resultSha256: canary,
        encoder: canary,
        exportDestination: canary,
        exportAttemptId: canary,
        state: JobState.failed,
        error: MediaError.invalidMedia,
        exportError: FileActionError.permissionDenied,
      );
      final report = DiagnosticReport.build(
        env,
        const EngineInfo(
          ffmpegVersion: canary,
          wrapperVersion: canary,
          encoders: {canary, 'aac'},
          externalLibraries: [canary],
          inputProtocols: {canary, 'http', 'file'},
        ),
        [job],
      );
      expect(report, isNot(contains(canary)));
      expect(report, isNot(contains('1234567')));
      final data = jsonDecode(report) as Map;
      expect(data['device']['platform'], 'unavailable');
      expect(data['engine']['inputProtocols'], ['file']);
      expect(data['operations']['errors'], {'invalidMedia': 1});
      expect(data['operations']['exportErrors'], {'permissionDenied': 1});
      expect(
        (jsonDecode(DiagnosticReport.build(env, null, [])) as Map)['engine'],
        {'status': 'unavailable'},
      );
    },
  );
  test(
    'redaction preserves other edits and UTF8 validation never rewrites bytes',
    () {
      final draft = DiagnosticReport.removeSection(
        '{"device":{},"operations":{},"userEdit":"保留"}',
        'device',
      );
      final edited = DiagnosticReport.removeSection(draft, 'operations');
      expect(jsonDecode(edited), {'userEdit': '保留'});
      expect(DiagnosticReport.reviewedBytes(reviewed), utf8.encode(reviewed));
      for (final bad in ['[]', 'null', 'not JSON', '{"x":"${'妈' * 22000}"}']) {
        expect(
          () => DiagnosticReport.reviewedBytes(bad),
          throwsA(isA<FormatException>()),
        );
      }
    },
  );
  test(
    'invalid reviewed content cannot create an artifact or call a provider',
    () async {
      for (final value in ['[]', '{"oversize":"${'妈' * 22000}"}']) {
        await expectLater(
          controller.export(value, ExportKind.save),
          throwsA(isA<FormatException>()),
        );
      }
      expect(platform.chooseCalls + platform.writeCalls, 0);
      expect(controller.records, isEmpty);
      expect(await store.root.list().length, 0);
    },
  );
  test(
    'save materializes exactly the currently reviewed bytes and verifies them',
    () async {
      platform.onChoose = () async {
        final record = await store.load(controller.records.first.id);
        expect(record.state, DiagnosticState.choosing);
        expect(await store.source(record).readAsBytes(), utf8.encode(reviewed));
        expect(record.sha256, sha256.convert(utf8.encode(reviewed)).toString());
      };
      expect(
        await controller.export(reviewed, ExportKind.save),
        FileActionOutcome.saved,
      );
      expect(controller.records.single.state, DiagnosticState.saved);
    },
  );
  test(
    'canceled selection retains the reviewed artifact and never writes',
    () async {
      platform.chooseCanceled = true;
      expect(
        await controller.export(reviewed, ExportKind.save),
        FileActionOutcome.canceled,
      );
      expect(platform.writeCalls, 0);
      final record = await store.load(controller.records.single.id);
      expect(record.state, DiagnosticState.canceled);
      expect(await store.source(record).readAsString(), reviewed);
    },
  );
  test('mismatched native acknowledgement stays uncertain until explicit read-only verification', () async {
    platform.mismatch = true;
    await expectLater(
      controller.export(reviewed, ExportKind.save),
      throwsA(isA<FileActionFailure>()),
    );
    final record = await store.load(controller.records.single.id);
    expect(record.state, DiagnosticState.interrupted);
    expect(platform.canceledAttempt, record.id);
    platform.mismatch = false;
    expect(await controller.check(record.id), SaveCheckStatus.verified);
    expect(platform.writeCalls, 1);
    expect(controller.records.single.state, DiagnosticState.saved);
  });
  for (final phase in [DiagnosticState.writing, DiagnosticState.saved]) {
    test(
      'metadata failure at $phase retains reviewed bytes and recovery never replays a save',
      () async {
        store.failOnce = phase;
        await expectLater(
          controller.export(reviewed, ExportKind.save),
          throwsA(
            isA<FileActionFailure>().having(
              (e) => e.code,
              'code',
              FileActionError.outcomeUnknown,
            ),
          ),
        );
        final record = await store.load(controller.records.single.id);
        expect(record.state, DiagnosticState.interrupted);
        final writes = platform.writeCalls, choices = platform.chooseCalls;
        await controller.initialize();
        expect(platform.writeCalls, writes);
        expect(platform.chooseCalls, choices);
        expect(await store.source(record).readAsString(), reviewed);
        expect(
          (await File('${store.directory(record.id).path}/report.json')
              .readAsString()),
          isNot(contains(platform.destination)),
        );
      },
    );
  }
  test(
    'canceling an in-flight chooser serializes actions and prevents writing',
    () async {
      final started = Completer<void>(), release = Completer<void>();
      platform.onChoose = () async {
        started.complete();
        await release.future;
      };
      final pending = controller.export(reviewed, ExportKind.save);
      final failure = expectLater(pending, throwsA(isA<FileActionFailure>()));
      await started.future;
      await expectLater(
        controller.export(reviewed, ExportKind.share),
        throwsA(
          isA<FileActionFailure>().having(
            (e) => e.code,
            'code',
            FileActionError.busy,
          ),
        ),
      );
      await controller.cancel();
      release.complete();
      await failure;
      expect(platform.writeCalls, 0);
      expect(
        await store.source(controller.records.first).readAsString(),
        reviewed,
      );
    },
  );
  test(
    'startup marks an active report interrupted using private state only',
    () async {
      final record = await store.create(reviewed, ExportKind.save);
      await store.save(record.withState(DiagnosticState.writing));
      await controller.initialize();
      expect(controller.records.single.state, DiagnosticState.interrupted);
      expect(
        platform.chooseCalls + platform.writeCalls + platform.checkCalls,
        0,
      );
    },
  );
  test('changed reviewed source is never used for a provider check', () async {
    final record = await store.create(reviewed, ExportKind.save);
    await controller.initialize();
    await store.source(record).writeAsString('{"changed":true}');
    await expectLater(
      controller.check(record.id),
      throwsA(isA<FormatException>()),
    );
    expect(platform.checkCalls, 0);
  });
  test('share cancellation retains exact reviewed bytes', () async {
    platform.shareCanceled = true;
    expect(
      await controller.export(reviewed, ExportKind.share),
      FileActionOutcome.canceled,
    );
    expect(controller.records.single.state, DiagnosticState.canceled);
    expect(
      await store.source(controller.records.single).readAsString(),
      reviewed,
    );
    expect(platform.chooseCalls + platform.writeCalls, 0);
  });
  testWidgets(
    'preview is editable, redaction preserves edits, invalid JSON disables export',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DiagnosticPage(
            controller: controller,
            report: '{"device":{},"operations":{},"userEdit":"keep"}',
          ),
        ),
      );
      final editor = find.byKey(const Key('diagnostic-editor'));
      await tester.enterText(editor, '[]');
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save reviewed report'),
            )
            .onPressed,
        isNull,
      );
      await tester.enterText(
        editor,
        '{"device":{},"operations":{},"userEdit":"keep"}',
      );
      tester.testTextInput.hide();
      await tester.pumpAndSettle();
      final remove = find.text('Remove operation summaries');
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await tester.pump();
      final field = tester.widget<TextField>(editor);
      expect(jsonDecode(field.controller!.text), {
        'device': {},
        'userEdit': 'keep',
      });
      final clear = find.text('Clear report');
      await tester.ensureVisible(clear);
      await tester.tap(clear);
      await tester.pump();
      expect(field.controller!.text, isEmpty);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save reviewed report'),
            )
            .onPressed,
        isNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
