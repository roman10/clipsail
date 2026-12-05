import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/configure/conversion_plan.dart';
import 'package:video_converter/features/queue/now_card.dart';
import 'package:video_converter/features/results/result_controller.dart';
import 'package:video_converter/features/results/save_actions.dart';
import 'package:video_converter/inputs/input_types.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/platform/processing_lifecycle.dart';
import 'package:video_converter/shared/native_ui_ids.dart';

import 'support/session_fixture.dart';
import 'support/widget_session_disposal.dart';

class _ForegroundLease implements ProcessingLifecycle {
  @override
  Future<ProcessingPolicy> begin(
    String token,
    void Function(ProcessingStop) stop,
  ) async => ProcessingPolicy.foregroundOnly;
  @override
  void progress(String token, double fraction, MediaStage stage) {}
  @override
  Future<ProcessingStop?> stopReason(String token) async => null;
  @override
  Future<void> finish(String token, {required bool success}) async {}
}

class _HeldFolderController extends ResultController {
  _HeldFolderController(super.session, super.jobId, this.folder);
  final Completer<String?> folder;
  @override
  Future<String?> rememberedFolderLabel() => folder.future;
}

void main() {
  test('owner identifiers cannot collide with delimiters or pending state', () {
    expect(
      NativeUiIds.job('a.b', 'share'),
      isNot(NativeUiIds.job('a', 'b.share')),
    );
    expect(
      NativeUiIds.job('pending', 'stop'),
      isNot(NativeUiIds.job(null, 'stop')),
    );
    expect(
      NativeUiIds.job('a/b', 'details'),
      isNot(NativeUiIds.job('a%2Fb', 'details')),
    );
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$platform identifiers preserve button labels/actions and disabled state',
      (tester) async {
        var taps = 0;
        final first = NativeUiIds.job('first', 'share');
        final second = NativeUiIds.job('second', 'share');
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: Scaffold(
              body: Column(
                children: [
                  FilledButton(
                    onPressed: () => taps++,
                    child: const Text('Share'),
                  ).nativeUiId(first),
                  FilledButton(
                    onPressed: null,
                    child: const Text('Share'),
                  ).nativeUiId(second),
                ],
              ),
            ),
          ),
        );
        final enabled = tester.getSemantics(find.bySemanticsIdentifier(first));
        final disabled = tester.getSemantics(
          find.bySemanticsIdentifier(second),
        );
        expect(enabled.getSemanticsData().label, 'Share');
        expect(enabled.getSemanticsData().flagsCollection.isButton, isTrue);
        expect(
          enabled.getSemanticsData().flagsCollection.isEnabled,
          Tristate.isTrue,
        );
        expect(
          disabled.getSemanticsData().flagsCollection.isEnabled,
          Tristate.isFalse,
        );
        expect(
          enabled.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
        );
        expect(disabled.getSemanticsData().label, 'Share');
        expect(
          disabled.getSemanticsData().hasAction(SemanticsAction.tap),
          isFalse,
        );
        enabled.owner!.performAction(enabled.id, SemanticsAction.tap);
        await tester.pump();
        expect(taps, 1);
      },
    );

    testWidgets(
      '$platform actual tappable NowCard exposes progress and policy separately',
      (tester) async {
        final fixture = (await tester.runAsync(
          () => SessionFixture.create(lifecycle: _ForegroundLease()),
        ))!;
        late Completer<void> entered;
        late Completer<ConversionResult> finish;
        Future<void>? running;
        var opens = 0;
        var stops = 0;
        addTearDown(() async {
          await tester.runAsync(() async {
            if (running != null) {
              if (!finish.isCompleted) {
                finish.completeError(const MediaFailure(MediaError.canceled));
              }
              await running;
            }
          });
          await disposeWidgetSession(tester, fixture);
        });
        await tester.runAsync(() async {
          entered = Completer<void>();
          finish = Completer<ConversionResult>();
          await fixture.session.acquire(InputKind.files);
          final plan = ConversionPlan.mp4(
            source: fixture.session.source!,
            capabilities: await fixture.engine.initialize(),
            encoder: VideoEncoder.mediaCodec,
          );
          fixture.engine.onVideo = (input, directory, settings) {
            entered.complete();
            return finish.future;
          };
          running = fixture.session.convertVideo(plan);
          await entered.future.timeout(const Duration(seconds: 10));
        });
        final job = fixture.session.currentJob!;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: Scaffold(
              body: SingleChildScrollView(
                child: ListenableBuilder(
                  listenable: fixture.session,
                  builder: (context, _) => NowCard(
                    session: fixture.session,
                    job: fixture.session.currentJob,
                    stopLabel: 'Cancel conversion',
                    progressLabel: 'Processing media',
                    onTap: () => opens++,
                    onStop: () => stops++,
                  ),
                ),
              ),
            ),
          ),
        );
        SemanticsNode node(String action) => tester.getSemantics(
          find.bySemanticsIdentifier(NativeUiIds.job(job.id, action)),
        );
        final progress = node('progress').getSemanticsData();
        expect(progress.label, 'Processing media');
        expect(
          progress.value,
          '50',
        ); // Existing Material progress value, not a merged sentence.
        expect(progress.hasAction(SemanticsAction.tap), isFalse);
        expect(
          node('policy').getSemanticsData().label,
          processingPolicyMessage(ProcessingPolicy.foregroundOnly),
        );
        final open = node('open-processing');
        expect(open.getSemanticsData().flagsCollection.isButton, isTrue);
        expect(open.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
        open.owner!.performAction(open.id, SemanticsAction.tap);
        final stop = node('stop');
        expect(stop.getSemanticsData().label, 'Cancel conversion');
        stop.owner!.performAction(stop.id, SemanticsAction.tap);
        await tester.pump();
        expect(opens, 1);
        expect(stops, 1);
        fixture.engine.reportProgress!(.73);
        await tester.pump();
        expect(node('progress').getSemanticsData().value, '73');
        expect(
          node('policy').getSemanticsData().label,
          processingPolicyMessage(ProcessingPolicy.foregroundOnly),
        );
        await tester.runAsync(
          () async => fixture.engine.reportStage!(MediaStage.validating),
        );
        await tester.pump();
        expect(node('progress').getSemanticsData().value, isEmpty);
        expect(
          find.bySemanticsIdentifier(NativeUiIds.job(job.id, 'progress-text')),
          findsNothing,
        );
      },
    );
    testWidgets(
      '$platform actual SaveActions dialog identifiers retain editing and admission',
      (tester) async {
        late SessionFixture fixture;
        late _HeldFolderController controller;
        late Completer<String?> folder;
        await tester.runAsync(() async {
          fixture = await SessionFixture.create();
          await fixture.session.acquire(InputKind.files);
          await fixture.session.convertVideo(
            ConversionPlan.mp4(
              source: fixture.session.source!,
              capabilities: await fixture.engine.initialize(),
              encoder: VideoEncoder.mediaCodec,
            ),
          );
          folder = Completer<String?>();
          controller = _HeldFolderController(
            fixture.session,
            fixture.session.currentJob!.id,
            folder,
          );
          await controller.load();
        });
        addTearDown(() async {
          if (!folder.isCompleted) folder.complete(null);
          await tester.pumpWidget(const SizedBox());
          controller.dispose();
          await disposeWidgetSession(tester, fixture);
        });
        Widget app() => MaterialApp(
          theme: ThemeData(platform: platform),
          home: Scaffold(
            appBar: AppBar(
              title: const Text('Your result')
                  .nativeUiId(NativeUiIds.resultRoute),
            ),
            body: SingleChildScrollView(
              child: SaveActions(controller: controller),
            ),
          ),
        );
        await tester.pumpWidget(app());
        Finder id(String action) => find.bySemanticsIdentifier(
          NativeUiIds.job(controller.jobId, action),
        );
        SemanticsNode node(String action) => tester.getSemantics(id(action));
        for (final action in ['save-library', 'save-files', 'share']) {
          expect(
            node(action).getSemanticsData().flagsCollection.isButton,
            isTrue,
          );
          expect(
            node(action).getSemanticsData().flagsCollection.isEnabled,
            Tristate.isTrue,
          );
          expect(
            node(action).getSemanticsData().hasAction(SemanticsAction.tap),
            isTrue,
          );
        }
        expect(
          find.bySemanticsIdentifier(NativeUiIds.resultRoute),
          findsOneWidget,
        );
        await tester.runAsync(() async => tester.tap(id('save-files')));
        await tester
            .pumpAndSettle(); // Dialog is awaiting a folder label, no spinner.
        final dialog = node('save-dialog');
        expect(dialog.getSemanticsData().label, 'Save to Files');
        expect(
          dialog.getSemanticsData().hasAction(SemanticsAction.tap),
          isFalse,
        );
        bool hasIdentifier(SemanticsNode current, String identifier) {
          if (current.getSemanticsData().identifier == identifier) return true;
          var found = false;
          current.visitChildren((child) {
            found = hasIdentifier(child, identifier);
            return !found;
          });
          return found;
        }

        // A modal's owner is its own positive route marker. The underlying
        // Result widget remains mounted but is absent from the semantic tree.
        final root = dialog.owner!.rootSemanticsNode!;
        expect(hasIdentifier(root, NativeUiIds.resultRoute), isFalse);
        expect(
          hasIdentifier(root, NativeUiIds.job(controller.jobId, 'save-dialog')),
          isTrue,
        );
        expect(
          node('save-name').getSemanticsData().flagsCollection.isTextField,
          isTrue,
        );
        expect(
          node('save-cancel').getSemanticsData().flagsCollection.isEnabled,
          Tristate.isTrue,
        );
        expect(node('save-confirm').getSemanticsData().label, 'Save file');
        expect(
          node('save-confirm').getSemanticsData().flagsCollection.isEnabled,
          Tristate.isFalse,
        );
        expect(
          node('save-confirm')
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isFalse,
        );
        await tester.enterText(
          find.byKey(const Key('export-name')),
          'Reviewed clip',
        );
        await tester.pump();
        expect(node('save-name').getSemanticsData().value, 'Reviewed clip');
        await tester.runAsync(() async => folder.complete(null));
        await tester.pump();
        await tester.pumpAndSettle();
        expect(
          node('save-confirm').getSemanticsData().flagsCollection.isEnabled,
          Tristate.isTrue,
        );
        expect(
          node('save-confirm')
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isTrue,
        );
        final cancel = node('save-cancel');
        cancel.owner!.performAction(cancel.id, SemanticsAction.tap);
        await tester.pumpAndSettle();
        expect(id('save-confirm'), findsNothing);
        expect(id('save-dialog'), findsNothing);
        expect(fixture.platform.chooseCount, 0);
        expect(fixture.platform.writeCount, 0);
        // File controls retain their existing disabled state during another action.
        controller.busy = true;
        await tester.pumpWidget(app());
        for (final action in ['save-library', 'save-files', 'share']) {
          expect(
            node(action).getSemanticsData().flagsCollection.isEnabled,
            Tristate.isFalse,
          );
          expect(
            node(action).getSemanticsData().hasAction(SemanticsAction.tap),
            isFalse,
          );
        }
        controller.busy = false;
      },
    );
  }
}
