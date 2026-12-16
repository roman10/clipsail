import 'package:flutter/material.dart';

import 'page_heading.dart';

/// A section title with an optional trailing link that degrades gracefully in
/// long locales: the title keeps its intrinsic width and the link wraps below
/// it, instead of being crushed, when both do not fit on one line.
class SectionHeaderRow extends StatelessWidget {
  const SectionHeaderRow({
    required this.title,
    this.action,
    this.style,
    super.key,
  });

  final String title;
  final Widget? action;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final heading = PageHeading(
      title,
      style: style ?? Theme.of(context).textTheme.titleMedium,
    );
    if (action == null) return SizedBox(width: double.infinity, child: heading);
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [heading, action!],
      ),
    );
  }
}
