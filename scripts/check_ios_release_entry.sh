#!/usr/bin/env bash
set -euo pipefail
clipsail_entry="${FLUTTER_TARGET:-lib/main.dart}"
clipsail_community_define="$(printf %s 'CLIPSAIL_COMMUNITY_BUILD=true' | base64)"
clipsail_billing_define="$(printf %s 'CLIPSAIL_BILLING_ENABLED=true' | base64)"
case ",${DART_DEFINES:-}," in
  *",$clipsail_community_define,"*) clipsail_community=yes ;;
  *) clipsail_community=no ;;
esac
if [[ "$clipsail_community" == yes || "${CLIPSAIL_COMMUNITY_BUILD:-NO}" == YES ]]; then
  [[ "$clipsail_entry" = /* ]] || clipsail_entry="$SRCROOT/../$clipsail_entry"
  [[ "$clipsail_community" == yes && "${CLIPSAIL_COMMUNITY_BUILD:-NO}" == YES &&
     "${CLIPSAIL_LAB_RELEASE:-NO}" != YES &&
     "${PRODUCT_BUNDLE_IDENTIFIER:-}" != app.clipsail.converter &&
     "${CLIPSAIL_APP_GROUP:-}" != group.app.clipsail.converter &&
     -n "${PRODUCT_BUNDLE_IDENTIFIER:-}" && -n "${CLIPSAIL_APP_GROUP:-}" &&
     "$clipsail_entry" -ef "$SRCROOT/../lib/main.dart" &&
     ",${DART_DEFINES:-}," != *",$clipsail_billing_define,"* ]] || {
    echo 'Community builds require the community config, lib/main.dart, and a separate identity with billing disabled.' >&2
    exit 1
  }
  [[ "${CONFIGURATION:-}" == Release ]] || exit 0
else
  [[ "${CONFIGURATION:-}" == Release ]] || exit 0
  clipsail_basename="${clipsail_entry##*/}"
  if [[ "${CLIPSAIL_LAB_RELEASE:-NO}" == YES ]]; then
    [[ "${PRODUCT_BUNDLE_IDENTIFIER:-}" == com.example.videoConverter ]] || { echo 'Lab Release requires the temporary bundle identity.' >&2; exit 1; }
    case "$clipsail_basename" in lab_main.dart|phase0_*.dart) exit 0;; esac
    echo 'Lab Release requires an explicit lab/harness entry point.' >&2
    exit 1
  fi
  # Flutter supplies either an app-root relative path or an absolute path.
  # Basename checks also admit a different tools/main.dart or harness/main.dart.
  case "$clipsail_entry" in
    /*) ;;
    *) clipsail_entry="$SRCROOT/../$clipsail_entry" ;;
  esac
  [[ "$clipsail_entry" -ef "$SRCROOT/../lib/main.dart" && "${PRODUCT_BUNDLE_IDENTIFIER:-}" == app.clipsail.converter ]] || {
    echo 'Store Release requires lib/main.dart and app.clipsail.converter; use the explicit lab release workflow for feasibility builds.' >&2
    exit 1
  }
fi

# Store snapshots remove native dev plugins. Root Profile/Release may still
# generate dev registration, but the audited native registrar excludes that file
# and Podfile confines dev frameworks to Debug; never compile it into Release.
if [[ ! -f "$SRCROOT/Runner/GeneratedPluginRegistrant.m" ]] || { grep -q integration_test "$SRCROOT/Runner/GeneratedPluginRegistrant.m" && [[ " ${EXCLUDED_SOURCE_FILE_NAMES:-} " != *" GeneratedPluginRegistrant.m "* ]]; }; then
  echo 'Build the isolated store project with scripts/build_store.py to exclude native test plugins.' >&2
  exit 1
fi
