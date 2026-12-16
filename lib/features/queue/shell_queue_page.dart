import 'package:flutter/material.dart';

import '../../shared/native_ui_ids.dart';

import '../../app/converter_session.dart';
import '../../shared/widgets/page_content.dart';
import '../processing/job_activity.dart';
import 'queue_page.dart' as batch;
import 'save_done_action.dart';
import 'queue_thumbnail.dart';
import '../../jobs/job_record.dart';
import '../../l10n/app_strings.dart';

/// Queue tab (mock D5): delegates durable batches to the current queue page,
/// including waiting review and repair. Single-file work uses the redesigned
/// activity cards without hiding a current conversion behind an older batch.
class QueuePage extends StatelessWidget {
  const QueuePage({
    super.key,
    this.session,
    this.failed = false,
    this.active = true,
    required this.onReload,
    required this.onOpen,
    this.onShowLibrary,
  });
  final ConverterSession? session;
  final bool failed;
  final bool active;
  final VoidCallback onReload;

  /// Opens a job's result or progress, or the running job when null.
  final ValueChanged<String?> onOpen;

  /// Switches to the Library tab. Library links are hidden when null.
  final VoidCallback? onShowLibrary;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.tr('Queue')).nativeUiId(NativeUiIds.queueRoute),
      actions: [
        if (session != null) batch.QueueOverflowMenu(session: session!),
      ],
    ),
    body: SafeArea(
      child: session == null
          ? PageContent(
              children: [
                if (failed) ...[
                  Text(
                    context.tr(
                      'Saved jobs could not be loaded. Your files were retained.',
                    ),
                  ),
                  TextButton(
                    onPressed: onReload,
                    child: Text(context.tr('Reload saved jobs')),
                  ),
                ] else
                  LinearProgressIndicator(
                    semanticsLabel: context.tr('Loading saved jobs'),
                  ),
              ],
            )
          : ListenableBuilder(
              listenable: session!,
              builder: (context, _) => QueueThumbnailScope(
                session: session!,
                active: active,
                child:
                    session!.queue.record != null &&
                        (!session!.isConverting || session!.queue.isRunning)
                    ? batch.QueuePage(session: session!, embedded: true)
                    : PageContent(
                        children: [
                          JobActivity(
                            session: session!,
                            onOpen: onOpen,
                            onShowLibrary: onShowLibrary,
                          ),
                          SaveDoneAction(
                            session: session!,
                            jobIds:
                                ([...session!.jobs.records]..sort(
                                      (a, b) =>
                                          b.createdAt.compareTo(a.createdAt),
                                    ))
                                    .where(
                                      (job) => job.state == JobState.completed,
                                    )
                                    .take(3)
                                    .map((job) => job.id)
                                    .toSet(),
                          ),
                        ],
                      ),
              ),
            ),
    ),
  );
}
