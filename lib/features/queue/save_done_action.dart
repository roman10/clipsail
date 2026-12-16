import 'package:flutter/material.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../results/batch_results_page.dart';
import '../../l10n/app_strings.dart';

/// Opens verified, scoped result selection. Entry never starts an export.
class SaveDoneAction extends StatelessWidget {
  const SaveDoneAction({
    super.key,
    required this.session,
    required this.jobIds,
    this.showReason = true,
    this.all = false,
  });
  final ConverterSession session;
  final Set<String> jobIds;

  /// Whether the disabled-state reason is shown under the button. The batch
  /// footer shows one reason for all of its buttons instead.
  final bool showReason;

  /// A finished queue offers every completed result as the primary action
  /// ('Save all 3'); a queue still in progress keeps the tonal 'Save 3 results'.
  final bool all;

  /// The completed jobs among [jobIds].
  static Set<String> completedIn(
    ConverterSession session,
    Set<String> jobIds,
  ) => session.jobs.records
      .where(
        (job) => jobIds.contains(job.id) && job.state == JobState.completed,
      )
      .map((job) => job.id)
      .toSet();

  Set<String> _completed() => completedIn(session, jobIds);

  @override
  Widget build(BuildContext context) {
    final done = _completed();
    if (done.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        (all ? FilledButton.icon : FilledButton.tonalIcon)(
          onPressed: session.isBusy && !session.hasPreemptibleThumbnail
              ? null
              : () async {
                  if (session.hasPreemptibleThumbnail) {
                    await session.stopLibraryThumbnail();
                  }
                  if (!context.mounted || session.isBusy) return;
                  final current = _completed();
                  if (current.isEmpty) return;
                  Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => BatchResultsPage(
                        session: session,
                        jobIds: Set.unmodifiable(current),
                        preselectAvailable: true,
                      ),
                    ),
                  );
                },
          icon: const Icon(Icons.save_alt),
          label: Text(
            all
                ? done.length == 1
                      ? context.tr('Save 1 file')
                      : context.tr('Save all {0}', [done.length])
                : done.length == 1
                ? context.tr('Save 1 result')
                : context.tr('Save {0} results', [done.length]),
          ),
        ),
        if (showReason && session.isBusy && !session.hasPreemptibleThumbnail)
          Text(
            context.tr(
              'Finish the current operation before selecting completed results.',
            ),
          ),
      ],
    );
  }
}
