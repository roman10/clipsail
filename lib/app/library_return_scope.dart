import 'package:flutter/widgets.dart';

import 'converter_session.dart';

/// Connects modal routes above the shell to its selected destination.
class LibraryReturnController {
  Object? _owner;
  bool Function(ConverterSession)? _showLibrary;
  bool Function(ConverterSession)? _isLibrarySelected;

  void attach(
    Object owner,
    bool Function(ConverterSession) showLibrary, {
    bool Function(ConverterSession)? isLibrarySelected,
  }) {
    _owner = owner;
    _showLibrary = showLibrary;
    _isLibrarySelected = isLibrarySelected;
  }

  void detach(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _showLibrary = null;
    _isLibrarySelected = null;
  }

  bool isLibrarySelected(ConverterSession session) =>
      _isLibrarySelected?.call(session) ?? false;

  bool showLibrary(ConverterSession session) =>
      _showLibrary?.call(session) ?? false;
}

class LibraryReturnScope extends StatefulWidget {
  const LibraryReturnScope({super.key, required this.child});
  final Widget child;

  static LibraryReturnController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_LibraryReturnBinding>()
      ?.controller;

  @override
  State<LibraryReturnScope> createState() => _LibraryReturnScopeState();
}

class _LibraryReturnScopeState extends State<LibraryReturnScope> {
  final controller = LibraryReturnController();

  @override
  Widget build(BuildContext context) =>
      _LibraryReturnBinding(controller: controller, child: widget.child);
}

class _LibraryReturnBinding extends InheritedWidget {
  const _LibraryReturnBinding({required this.controller, required super.child});
  final LibraryReturnController controller;

  @override
  bool updateShouldNotify(_LibraryReturnBinding oldWidget) =>
      !identical(controller, oldWidget.controller);
}
