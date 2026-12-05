import 'package:flutter/material.dart';

import '../../app/converter_session.dart';
import '../../jobs/job_record.dart';
import '../results/batch_results_page.dart';

/// Opens verified, scoped result selection. Entry never starts an export.
class SaveDoneAction extends StatelessWidget {
  const SaveDoneAction({
    super.key,
    required this.session,
    required this.jobIds,
  });
  final ConverterSession session;
  final Set<String> jobIds;

  Set<String> _completed() => session.jobs.records
      .where(
        (job) => jobIds.contains(job.id) && job.state == JobState.completed,
      )
      .map((job) => job.id)
      .toSet();

  @override
  Widget build(BuildContext context) {
    final done = _completed();
    if (done.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.tonalIcon(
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
          label: Text('Save ${done.length} done'),
        ),
        if (session.isBusy && !session.hasPreemptibleThumbnail)
          const Text(
            'Finish the current operation before selecting completed results.',
          ),
      ],
    );
  }
}
