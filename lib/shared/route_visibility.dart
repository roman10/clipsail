import 'package:flutter/widgets.dart';

// Thumbnail previews answer two different questions; keep them separate.
//
// Popup menus, dialogs, bottom sheets and iOS review sheets are routes too.
// While one is open the page behind is still on screen, so its previews must
// stay (hiding them dropped the cache and regenerated every row on close).
// But the page is no longer in front, and preview generation holds the
// session's exclusive native owner, so it must not start new work there.

/// Whether [context]'s route is on screen: finished previews may be shown and
/// kept. The Overlay disables tickers only for routes hidden under an opaque
/// route. Registers a dependency, so callers rebuild when it changes.
bool routeOnScreen(BuildContext context) =>
    TickerMode.valuesOf(context).enabled;

/// Whether [context]'s route is in front: new preview work may start. False
/// under any route, including popups. Registers a dependency.
bool routeInFront(BuildContext context) =>
    ModalRoute.of(context)?.isCurrent ?? true;
