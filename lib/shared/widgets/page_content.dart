import 'package:flutter/material.dart';

/// Whether the surrounding media layout has room for side-by-side content.
bool usesWideMediaLayout(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<_MediaLayout>()?.wide ?? false;

/// The width rule [PageContent.media] uses to place panes side by side.
/// Callers outside the page content use it to agree on the same layout.
bool mediaLayoutIsWide(BuildContext context, BoxConstraints constraints) =>
    constraints.maxWidth >= 800 &&
    MediaQuery.textScalerOf(context).scale(16) <= 24;

/// Scrolls at large text sizes and keeps tablet content comfortably readable.
class PageContent extends StatefulWidget {
  const PageContent({super.key, required this.children})
    : _primary = null,
      _secondary = const [],
      _keepPrimaryVisible = false;

  /// Puts media controls and details beside each other when space permits.
  /// Both panes keep their element and scroll ownership as the window resizes.
  /// Without a header, [keepPrimaryVisible] lets the wide panes scroll independently.
  const PageContent.media({
    super.key,
    List<Widget> header = const [],
    required List<Widget> this._primary,
    required this._secondary,
    this._keepPrimaryVisible = false,
  }) : children = header;

  final List<Widget> children;
  final List<Widget>? _primary;
  final List<Widget> _secondary;
  final bool _keepPrimaryVisible;

  @override
  State<PageContent> createState() => _PageContentState();
}

class _PageContentState extends State<PageContent> {
  static const _padding = EdgeInsets.fromLTRB(24, 12, 24, 32);
  late final _primaryKey = GlobalKey();
  late final _secondaryKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final primary = widget._primary;
    if (primary == null) return _scrollView(600, widget.children);

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = mediaLayoutIsWide(context, constraints);
        final splitScroll =
            wide &&
            widget._keepPrimaryVisible &&
            widget.children.isEmpty &&
            constraints.maxHeight.isFinite;
        final paneHeight = splitScroll
            ? (constraints.maxHeight - _padding.vertical).clamp(
                0.0,
                double.infinity,
              )
            : null;
        const noScroll = NeverScrollableScrollPhysics();
        return _MediaLayout(
          wide: wide,
          child: _scrollView(wide ? 1120 : 600, [
            ...widget.children,
            LayoutBuilder(
              builder: (context, content) {
                const gap = 24.0;
                final width = content.maxWidth;
                final primaryWidth = wide ? (width - gap) * .54 : width;

                Widget pane(
                  double width,
                  List<Widget> children,
                  GlobalKey? key,
                ) {
                  // The key retains the pane's controls while its scroll view
                  // is added or removed at the width boundary.
                  final column = Column(
                    key: key,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: children,
                  );
                  return SizedBox(
                    width: width,
                    height: paneHeight,
                    child: splitScroll
                        ? SingleChildScrollView(primary: false, child: column)
                        : column,
                  );
                }

                return Flex(
                  direction: wide ? Axis.horizontal : Axis.vertical,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    pane(
                      primaryWidth,
                      primary,
                      widget._keepPrimaryVisible ? _primaryKey : null,
                    ),
                    SizedBox(width: wide ? gap : 0),
                    pane(
                      wide ? width - gap - primaryWidth : width,
                      widget._secondary,
                      widget._keepPrimaryVisible ? _secondaryKey : null,
                    ),
                  ],
                );
              },
            ),
          ], physics: splitScroll ? noScroll : null),
        );
      },
    );
  }

  Widget _scrollView(
    double maxWidth,
    List<Widget> content, {
    ScrollPhysics? physics,
  }) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: ListView(padding: _padding, physics: physics, children: content),
    ),
  );
}

class _MediaLayout extends InheritedWidget {
  const _MediaLayout({required this.wide, required super.child});

  final bool wide;

  @override
  bool updateShouldNotify(_MediaLayout oldWidget) => oldWidget.wide != wide;
}
