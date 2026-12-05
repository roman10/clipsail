#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
community_define=--dart-define=CLIPSAIL_COMMUNITY_BUILD=true
case "${1:-}:${2:-}:$#" in
  android::1)
    exec "$root/scripts/flutterw" build apk --release --no-tree-shake-icons --target-platform android-arm64 "$community_define"
    ;;
  ios::1)
    export XCODE_XCCONFIG_FILE="$root/ios/Flutter/Community.xcconfig"
    exec "$root/scripts/flutterw" build ios --debug --simulator "$community_define"
    ;;
  ios:--device:2)
    export XCODE_XCCONFIG_FILE="$root/ios/Flutter/Community.xcconfig"
    exec "$root/scripts/flutterw" build ios --release --no-tree-shake-icons "$community_define"
    ;;
  *)
    echo "Usage: $0 android | ios [--device]" >&2
    exit 2
    ;;
esac
