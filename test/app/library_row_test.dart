import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_converter/features/library/library_model.dart';
import 'package:video_converter/features/library/library_row.dart';
import 'package:video_converter/jobs/compression_preset.dart';
import 'package:video_converter/jobs/job_record.dart';
import 'package:video_converter/l10n/app_strings.dart';
import 'package:video_converter/media/media_engine.dart';
import 'package:video_converter/storage/input_retention_store.dart';

import '../support/thumbnail_image.dart';

final _now = DateTime(2026, 12, 6, 15, 30);

JobRecord _job({
  JobState state = JobState.completed,
  JobRequest? request,
  DateTime? createdAt,
  int sourceBytes = 10000000,
  int? resultBytes = 4000000,
  CompressionPreset? preset,
  MediaError? error,
  ExportState exportState = ExportState.none,
  bool cleanup = false,
  bool deletionPending = false,
  int? oversized,
  MediaInfo? actual = const MediaInfo(
    format: 'mp4',
    duration: Duration(seconds: 75),
    streams: [],
  ),
  String id = 'job-1',
  String? resultPath,
}) => JobRecord(
  id: id,
  createdAt: createdAt ?? _now,
  updatedAt: _now,
  request: request ?? const JobRequest.video(VideoSettings()),
  inputPath: 'inputs/a/source.media',
  sourceBytes: sourceBytes,
  sourceSha256: 'a' * 64,
  state: state,
  compressionPreset: preset,
  resultBytes: resultBytes,
  error: error,
  exportState: exportState,
  exportCleanupPending: cleanup,
  resultDeletionPending: deletionPending,
  oversizedBytes: oversized,
  actual: actual,
  resultPath: resultPath,
);

Widget _host(
  Widget child, {
  double scale = 1,
  Brightness brightness = Brightness.light,
  double width = 400,
}) => MaterialApp(
  theme: ThemeData(brightness: brightness),
  builder: (context, c) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: c!,
  ),
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: width, child: child),
    ),
  ),
);

LibraryRow _row(
  JobRecord job, {
  bool grid = false,
  bool disabled = false,
  InputRetentionStatus? retention,
  List<String>? actions,
  List<int>? opens,
  bool thumb = false,
  VoidCallback? onShare,
}) => LibraryRow(
  job: job,
  grid: grid,
  name: 'Holiday.mp4',
  thumbnail: thumb ? thumbnailImage() : null,
  retention: retention,
  disabled: disabled,
  now: _now,
  onOpen: () => opens?.add(1),
  onAction: (a) => actions?.add(a),
  onShare: onShare,
);

Future<void> _pump(WidgetTester tester, Widget w) async {
  await tester.pumpWidget(w);
  await tester.pump();
}

void main() {
  group('search and share model', () {
    final job = _job(
      request: const JobRequest.audio(AudioTarget.m4a),
      resultPath: 'results/a/result.m4a',
    );
    bool match(String q, {String? input = 'Interview.mov'}) => matchesQuery(
      job,
      q,
      displayName: 'Interview.m4a',
      taskLabel: 'Audio conversion',
      inputName: input,
    );
    test('matches name, task, original input and format', () {
      expect(match(''), isTrue);
      expect(match('  INTERVIEW '), isTrue);
      expect(match('audio conv'), isTrue);
      expect(match('.mov'), isTrue);
      expect(match('M4A'), isTrue);
      expect(match('mp3'), isFalse);
      expect(match('mov', input: null), isFalse);
      expect(
        matchesQuery(_job(), 'mp4', displayName: 'x', taskLabel: 'y'),
        isTrue,
      );
    });

    test('share-blocked message follows the reason', () {
      const uncertain =
          'An external save may have completed. Check its destination before saving again.';
      const unavailable = 'This result is no longer available to share.';
      expect(
        shareBlockedMessage(_job(exportState: ExportState.interrupted)),
        uncertain,
      );
      expect(shareBlockedMessage(_job(cleanup: true)), uncertain);
      expect(shareBlockedMessage(_job(deletionPending: true)), unavailable);
      expect(shareBlockedMessage(_job()), unavailable, reason: 'no result');
      expect(shareBlockedMessage(_job(state: JobState.failed)), unavailable);
    });

    test('canShareResult only for intact completed results', () {
      expect(canShareResult(job), isTrue);
      expect(canShareResult(_job()), isFalse, reason: 'no result path');
      JobRecord j({
        JobState state = JobState.completed,
        ExportState export = ExportState.none,
        bool cleanup = false,
        bool pending = false,
      }) => _job(
        state: state,
        exportState: export,
        cleanup: cleanup,
        deletionPending: pending,
        resultPath: 'results/a/result.mp4',
      );
      expect(canShareResult(j()), isTrue);
      expect(canShareResult(j(state: JobState.failed)), isFalse);
      expect(canShareResult(j(state: JobState.deleted)), isFalse);
      expect(canShareResult(j(export: ExportState.interrupted)), isFalse);
      expect(canShareResult(j(cleanup: true)), isFalse);
      expect(canShareResult(j(pending: true)), isFalse);
      expect(canShareResult(j(export: ExportState.handedOff)), isTrue);
    });
  });

  group('Share menu item', () {
    Future<bool> shareShown(
      WidgetTester tester,
      JobRecord job, {
      bool disabled = false,
      bool grid = false,
      bool withCallback = true,
    }) async {
      await _pump(
        tester,
        _host(
          _row(
            job,
            grid: grid,
            disabled: disabled,
            onShare: withCallback ? () {} : null,
          ),
        ),
      );
      final menu = find.byKey(ValueKey('manage-${job.id}'));
      if (tester.widget<PopupMenuButton<String>>(menu).enabled == false) {
        return false;
      }
      await tester.tap(menu);
      await tester.pumpAndSettle();
      final shown = find.text('Share').evaluate().isNotEmpty;
      await tester.tapAt(const Offset(1, 1));
      await tester.pumpAndSettle();
      return shown;
    }

    const path = 'results/a/result.mp4';
    testWidgets('shown for a completed openable result, list and grid', (
      tester,
    ) async {
      expect(await shareShown(tester, _job(resultPath: path)), isTrue);
      expect(
        await shareShown(tester, _job(resultPath: path), grid: true),
        isTrue,
      );
    });

    testWidgets('selecting it calls onShare and not onAction', (tester) async {
      final actions = <String>[];
      var shares = 0;
      final job = _job(resultPath: path);
      await _pump(
        tester,
        _host(_row(job, actions: actions, onShare: () => shares++)),
      );
      await tester.tap(find.byKey(ValueKey('manage-${job.id}')));
      await tester.pumpAndSettle();
      expect(
        tester
            .getSize(find.widgetWithText(PopupMenuItem<String>, 'Share'))
            .height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      expect(shares, 1);
      expect(actions, isEmpty);
    });

    testWidgets('hidden for uncertain, failed, expired, deleted and busy', (
      tester,
    ) async {
      expect(
        await shareShown(
          tester,
          _job(resultPath: path, exportState: ExportState.interrupted),
        ),
        isFalse,
      );
      expect(
        await shareShown(tester, _job(resultPath: path, cleanup: true)),
        isFalse,
      );
      expect(
        await shareShown(
          tester,
          _job(state: JobState.failed, resultPath: path),
        ),
        isFalse,
      );
      expect(await shareShown(tester, _job()), isFalse, reason: 'no result');
      expect(
        await shareShown(
          tester,
          _job(state: JobState.deleted, resultPath: path),
        ),
        isFalse,
      );
      expect(
        await shareShown(tester, _job(resultPath: path), disabled: true),
        isFalse,
      );
      expect(
        await shareShown(tester, _job(resultPath: path), withCallback: false),
        isFalse,
        reason: 'Removed entries pass no onShare',
      );
    });
  });

  group('day helpers', () {
    final now = DateTime(2026, 12, 6, 0, 5);
    test('groups by local calendar day', () {
      LibraryDayGroup g(DateTime d) => libraryDayGroup(d, now);
      expect(g(DateTime(2026, 12, 6, 23, 59)), LibraryDayGroup.today);
      expect(g(DateTime(2026, 12, 5, 23, 59)), LibraryDayGroup.yesterday);
      expect(g(DateTime(2026, 12, 4, 23, 59)), LibraryDayGroup.thisWeek);
      expect(g(DateTime(2026, 11, 30)), LibraryDayGroup.thisWeek);
      expect(g(DateTime(2026, 11, 29)), LibraryDayGroup.thisMonth);
      expect(g(DateTime(2026, 11, 6)), LibraryDayGroup.thisMonth);
      expect(g(DateTime(2026, 11, 5)), LibraryDayGroup.earlier);
      expect(g(DateTime(2025, 1, 1)), LibraryDayGroup.earlier);
      expect(
        libraryDayGroup(DateTime(2026, 12, 8), now),
        LibraryDayGroup.today,
      );
      expect(LibraryDayGroup.thisWeek.label, 'This week');
      expect(LibraryDayGroup.earlier.label, 'Earlier');
    });

    testWidgets('short time label', (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      final at = DateTime(2026, 12, 6, 9, 5);
      expect(libraryShortTime(context, at, at), '9:05 AM');
      expect(libraryShortTime(context, DateTime(2026, 12, 3, 9), at), 'Dec 3');
      expect(libraryShortTime(context, DateTime(2026, 8, 1, 9), at), 'Aug 1');
      expect(
        libraryShortTime(context, DateTime(2025, 8, 1, 9), at),
        'Aug 1, 2025',
      );
    });
  });

  group('pills and actions', () {
    testWidgets('smaller compression shows percent and sizes', (tester) async {
      await _pump(tester, _host(_row(_job(preset: CompressionPreset.smaller))));
      expect(find.text('−60%'), findsOneWidget);
      expect(find.text('10.0 MB → 4.0 MB'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.text('1:15'), findsOneWidget);
    });

    testWidgets('success pill adapts to brightness', (tester) async {
      Color? bg(WidgetTester t) {
        final pill = find.ancestor(
          of: find.text('−60%'),
          matching: find.byType(Container),
        );
        return ((t.widget(pill.first) as Container).decoration!
                as BoxDecoration)
            .color;
      }

      await _pump(tester, _host(_row(_job(preset: CompressionPreset.smaller))));
      final light = bg(tester);
      await _pump(
        tester,
        _host(
          _row(_job(preset: CompressionPreset.smaller)),
          brightness: Brightness.dark,
        ),
      );
      await tester.pumpAndSettle();
      expect(bg(tester), isNot(light));
    });

    testWidgets('plain completion shows format and size', (tester) async {
      await _pump(tester, _host(_row(_job())));
      expect(find.text('MP4'), findsOneWidget);
      expect(find.text('4.0 MB'), findsOneWidget);
      await _pump(
        tester,
        _host(_row(_job(request: const JobRequest.audio(AudioTarget.m4a)))),
      );
      expect(find.text('M4A'), findsOneWidget);
      expect(find.byIcon(Icons.graphic_eq), findsOneWidget);
    });

    testWidgets('interrupted offers Restart with retention', (tester) async {
      final opens = <int>[];
      await _pump(
        tester,
        _host(
          _row(
            _job(state: JobState.interrupted),
            opens: opens,
            retention: InputRetentionStatus(_now.add(const Duration(days: 4))),
          ),
        ),
      );
      expect(find.text('Interrupted'), findsOneWidget);
      expect(find.text('Input kept 4 days'), findsOneWidget);
      await tester.tap(find.text('Restart'));
      expect(opens, [1]);
    });

    testWidgets('canceled with short retention and expired input', (
      tester,
    ) async {
      await _pump(
        tester,
        _host(
          _row(
            _job(state: JobState.canceled),
            retention: InputRetentionStatus(_now.add(const Duration(hours: 5))),
          ),
        ),
      );
      expect(find.text('Canceled'), findsOneWidget);
      expect(find.text('Input kept less than a day'), findsOneWidget);
      await _pump(
        tester,
        _host(
          _row(
            _job(state: JobState.canceled),
            retention: InputRetentionStatus(_now, expired: true),
          ),
        ),
      );
      expect(find.text('Input expired'), findsOneWidget);
      expect(find.text('Restart'), findsNothing);
    });

    testWidgets('failed cover is calm in dark mode, errorContainer in light', (
      tester,
    ) async {
      Color? cover(WidgetTester t) {
        final box = find.ancestor(
          of: find.byIcon(Icons.movie_outlined),
          matching: find.byType(DecoratedBox),
        );
        return ((t.widget(box.first) as DecoratedBox).decoration
                as BoxDecoration)
            .color;
      }

      Color? iconColor(WidgetTester t) =>
          t.widget<Icon>(find.byIcon(Icons.movie_outlined)).color;

      final failed = _job(state: JobState.failed);
      for (final brightness in Brightness.values) {
        await _pump(tester, _host(_row(failed), brightness: brightness));
        await tester.pumpAndSettle();
        final scheme = Theme.of(tester.element(find.byType(LibraryRow)))
            .colorScheme;
        if (brightness == Brightness.light) {
          expect(cover(tester), scheme.errorContainer);
          expect(iconColor(tester), scheme.onErrorContainer);
        } else {
          expect(cover(tester), isNot(scheme.errorContainer));
          expect(iconColor(tester), scheme.error);
        }
      }
    });

    testWidgets('failed variants offer Review', (tester) async {
      await _pump(tester, _host(_row(_job(state: JobState.failed))));
      expect(find.text('Failed'), findsOneWidget);
      expect(find.text('Review'), findsOneWidget);
      await _pump(
        tester,
        _host(
          _row(
            _job(state: JobState.failed, error: MediaError.validationFailed),
          ),
        ),
      );
      expect(find.text('Can’t verify output'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('cannot be opened as a verified result')),
        findsOneWidget,
      );
    });

    testWidgets('ready, deleted, cleanup pending and uncertain save', (
      tester,
    ) async {
      await _pump(tester, _host(_row(_job(state: JobState.ready))));
      expect(find.text('Not started'), findsOneWidget);
      expect(find.text('Review'), findsOneWidget);

      await _pump(tester, _host(_row(_job(state: JobState.deleted))));
      expect(find.text('Deleted'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);

      await _pump(tester, _host(_row(_job(deletionPending: true))));
      expect(find.text('Cleanup pending'), findsOneWidget);

      await _pump(
        tester,
        _host(_row(_job(exportState: ExportState.interrupted))),
      );
      expect(find.text('Save unconfirmed'), findsOneWidget);
      expect(find.text('Check'), findsOneWidget);
      expect(
        find.text('Check the destination before saving again.'),
        findsOneWidget,
      );
    });

    testWidgets('uncertain save semantics announce the advice once', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        _host(_row(_job(exportState: ExportState.interrupted))),
      );
      final label = tester
          .getSemantics(find.byKey(const ValueKey('open-job-1')))
          .label;
      expect(label, contains('Save unconfirmed'));
      expect(label, contains('An external save may have completed.'));
      expect('before saving again.'.allMatches(label), hasLength(1));
      expect('Check '.allMatches(label), hasLength(1));
      handle.dispose();
    });

    testWidgets('above-limit alternative stays visible', (tester) async {
      await _pump(tester, _host(_row(_job(oversized: 12000000))));
      expect(find.text('Above-limit alternative: 12.0 MB'), findsOneWidget);
    });

    testWidgets('actions only open and menu actions are preserved', (
      tester,
    ) async {
      final actions = <String>[];
      await _pump(
        tester,
        _host(_row(_job(deletionPending: true), actions: actions)),
      );
      await tester.tap(find.byKey(const ValueKey('manage-job-1')));
      await tester.pumpAndSettle();
      expect(find.text('Delete app-owned result'), findsOneWidget);
      expect(find.text('Finish deleting'), findsOneWidget);
      await tester.tap(find.text('Finish deleting'));
      expect(actions, ['finish']);
    });

    testWidgets('time label and semantics keep the full date', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, _host(_row(_job())));
      expect(find.text('3:30 PM'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp(r'2026-12-06 15:30')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('open-job-1')), findsOneWidget);
      handle.dispose();
    });
  });

  group('thumbnails', () {
    testWidgets('list row renders the thumbnail cover and badge', (
      tester,
    ) async {
      await _pump(tester, _host(_row(_job(), thumb: true)));
      final image = tester.widget<Image>(
        find.byKey(const ValueKey('thumb-job-1')),
      );
      expect(image.fit, BoxFit.cover);
      expect(
        tester.getSize(find.byKey(const ValueKey('thumb-job-1'))),
        const Size(64, 48),
      );
      expect(find.text('1:15'), findsOneWidget);
    });

    testWidgets('list row without bytes uses the movie icon', (tester) async {
      await _pump(tester, _host(_row(_job(actual: null))));
      expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(find.text('1:15'), findsNothing);
    });

    testWidgets('grid card is a square cover with an overlaid menu', (
      tester,
    ) async {
      await _pump(
        tester,
        _host(_row(_job(), grid: true, thumb: true), width: 180),
      );
      final image = find.byKey(const ValueKey('thumb-job-1'));
      expect(tester.getSize(image).aspectRatio, 1);
      expect(tester.widget<Image>(image).fit, BoxFit.cover);
      final menu = tester.getRect(find.byKey(const ValueKey('manage-job-1')));
      final pic = tester.getRect(image);
      expect(pic.contains(menu.center), isTrue);
      expect(menu.width, greaterThanOrEqualTo(48));
      expect(find.text('1:15'), findsOneWidget);
    });
  });

  group('large text', () {
    for (final grid in [false, true]) {
      for (final state in [
        JobState.interrupted,
        JobState.failed,
        JobState.completed,
      ]) {
        testWidgets('no overflow at 2.0 scale (grid: $grid, $state)', (
          tester,
        ) async {
          await _pump(
            tester,
            _host(
              _row(
                _job(
                  state: state,
                  exportState: state == JobState.completed
                      ? ExportState.interrupted
                      : ExportState.none,
                ),
                grid: grid,
                retention: InputRetentionStatus(
                  _now.add(const Duration(days: 6)),
                ),
              ),
              scale: 2,
              width: grid ? 180 : 360,
            ),
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  test('AppStrings is available to rows', () {
    expect(const AppStrings({}).message('Failed'), 'Failed');
  });
}
