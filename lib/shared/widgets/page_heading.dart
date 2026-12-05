import 'package:flutter/material.dart';

/// Keeps visible section titles available to screen-reader heading navigation.
class PageHeading extends StatelessWidget {
  const PageHeading(
    this.text, {
    this.style,
    this.liveRegion = false,
    super.key,
  });

  final String text;
  final TextStyle? style;
  final bool liveRegion;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    header: true,
    liveRegion: liveRegion,
    child: Text(
      text,
      style: style ?? Theme.of(context).textTheme.headlineLarge,
    ),
  );
}
