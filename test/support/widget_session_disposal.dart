import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'session_fixture.dart';

/// Native/file callbacks may finish in the real zone while their UI owner still
/// has fake-zone microtasks. Drive both until strict session disposal completes.
/// Never delete the fixture's files while an owner can still write them.
Future<void> disposeWidgetSession(
  WidgetTester tester,
  SessionFixture fixture,
) async {
  await tester.pumpWidget(const SizedBox());
  var finished = false;
  Object? failure;
  StackTrace? stack;
  await tester.runAsync(() async {
    fixture.session.dispose();
    fixture.session.disposalComplete
        .then<void>(
          (_) => finished = true,
          onError: (Object error, StackTrace trace) {
            failure = error;
            stack = trace;
            finished = true;
          },
        )
        .ignore();
  });
  final clock = Stopwatch()..start();
  while (!finished && clock.elapsed < const Duration(seconds: 15)) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  if (!finished) {
    fail(
      'Session disposal did not drain within 15 seconds; private files retained. '
      'busy=${fixture.session.isBusy}, '
      'thumbnail=${fixture.session.isGeneratingThumbnail}, '
      'queue=${fixture.session.queue.isRunning}, '
      'job=${fixture.session.jobs.isRunning}',
    );
  }
  if (failure != null) Error.throwWithStackTrace(failure!, stack!);
  await tester.runAsync(() => fixture.dispose(disposeSession: false));
}
