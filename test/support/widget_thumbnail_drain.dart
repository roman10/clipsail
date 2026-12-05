import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/app/converter_session.dart';

/// Observe stop completion in the widget zone while yielding to real file IO.
/// Never await widget-started thumbnail work from inside tester.runAsync: its
/// fake-zone continuations may still need a frame/microtask pump to drain.
Future<void> drainWidgetThumbnails(
  WidgetTester tester,
  ConverterSession session,
) async {
  var drained = false;
  Object? failure;
  StackTrace? failureStack;
  unawaited(
    session.stopLibraryThumbnail().then(
      (_) {
        drained = true;
      },
      onError: (Object error, StackTrace stack) {
        failure = error;
        failureStack = stack;
        drained = true;
      },
    ),
  );
  for (var frame = 0; frame < 300; frame++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (drained) break;
  }
  if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
  expect(
    drained,
    isTrue,
    reason: 'Thumbnail work did not drain within 300 bounded pumps',
  );
  expect(
    session.isBusy,
    isFalse,
    reason: 'Fixture deletion requires the operation owner to drain',
  );
}
