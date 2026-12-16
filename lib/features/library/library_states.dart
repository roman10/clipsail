import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';

/// Placeholder rows shown while saved jobs load. Never first-run onboarding.
class LibraryLoadingView extends StatefulWidget {
  const LibraryLoadingView({super.key, this.rows = 5});
  final int rows;

  @override
  State<LibraryLoadingView> createState() => _LibraryLoadingViewState();
}

class _LibraryLoadingViewState extends State<LibraryLoadingView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse.stop();
      _pulse.value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget bar(double? width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(4),
      ),
    );
    return Semantics(
      container: true,
      label: context.tr('Loading saved jobs'),
      liveRegion: true,
      child: ExcludeSemantics(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: FadeTransition(
              opacity: Tween<double>(begin: .45, end: 1).animate(_pulse),
              child: ListView(
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  Container(
                    height: 56,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(28),
                    ),
                  ),
                  for (var i = 0; i < widget.rows; i++)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 64,
                            height: 48,
                            decoration: BoxDecoration(
                              color: colors.onSurface.withValues(alpha: .12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                bar(double.infinity, 14),
                                const SizedBox(height: 8),
                                bar(120, 12),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shown when saved jobs could not be loaded. Results are untouched.
class LibraryLoadFailedView extends StatelessWidget {
  const LibraryLoadFailedView({
    super.key,
    required this.onReload,
    this.onConvertSomethingNew,
  });
  final VoidCallback onReload;

  /// Null hides the secondary action.
  final VoidCallback? onConvertSomethingNew;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 48, 24, 32),
          children: [
            Semantics(
              container: true,
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: ExcludeSemantics(
                      child: Container(
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          color: colors.errorContainer,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.folder_off_outlined,
                          size: 30,
                          color: colors.onErrorContainer,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Semantics(
                    header: true,
                    child: Text(
                      context.tr('Couldn’t open your Library'),
                      style: text.headlineSmall,
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    context.tr(
                      'Your results and originals are still on this device. Nothing was deleted.',
                    ),
                    style: text.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Center(
              child: FilledButton(
                onPressed: onReload,
                child: Text(context.tr('Try again')),
              ),
            ),
            if (onConvertSomethingNew != null) ...[
              const SizedBox(height: 8),
              Center(
                child: TextButton(
                  onPressed: onConvertSomethingNew,
                  child: Text(context.tr('Convert something new')),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
