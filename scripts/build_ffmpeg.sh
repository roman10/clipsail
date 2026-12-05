#!/usr/bin/env bash
set -euo pipefail
vc_root="$(cd "$(dirname "$0")/.." && pwd)"
source "$vc_root/tooling/versions.env"
vc_kit="$vc_root/.build/vendor/ffmpeg-kit-next"
vc_platform="${1:-}"
if [[ "$vc_platform" != android && "$vc_platform" != ios ]]; then
  echo 'Usage: ./scripts/build_ffmpeg.sh android|ios' >&2
  exit 1
fi
for tool in git make autoconf automake libtool pkg-config; do
  command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done
export SED="${SED:-$(command -v gsed || true)}"
[[ -n "$SED" ]] || { echo 'GNU sed is required (brew install gnu-sed on macOS).' >&2; exit 1; }
export GRADLE_USER_HOME="$vc_root/.build/gradle"
if [[ -z "${JAVA_HOME:-}" && -d /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home ]]; then
  export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
fi
for pair in "ffmpeg:$VC_FFMPEG_COMMIT" "lame:$VC_LAME_COMMIT" "cpu-features:$VC_CPU_FEATURES_COMMIT"; do
  [[ "$(git -C "$vc_kit/src/${pair%%:*}" rev-parse HEAD)" == "${pair#*:}" ]] || { echo "Source mismatch: $pair" >&2; exit 1; }
done
[[ "$(git -C "$vc_kit" rev-parse HEAD)" == "$VC_KIT_COMMIT" ]] || exit 1
[[ "$(git -C "$vc_kit/.tmp/source/config" rev-parse HEAD)" == "$VC_GNU_CONFIG_COMMIT" ]] || exit 1
# The upstream scripts share sources/workspaces. Never run both builds at once.
vc_lock="$vc_root/.build/ffmpeg-build.lock"
mkdir "$vc_lock" 2>/dev/null || { echo "Another build is running, or remove stale lock: $vc_lock" >&2; exit 1; }
trap 'rmdir "$vc_lock"' EXIT
bash "$vc_root/scripts/apply_native_patches.sh"
vc_common=("--lib-version-ffmpeg=$VC_FFMPEG_TAG" --enable-lib-lame --no-ffmpeg-kit-protocols "--jobs=${VC_BUILD_JOBS:-8}")
if [[ "${VC_REBUILD_FFMPEG:-0}" == 1 ]]; then
  vc_common+=(--rebuild-lib-ffmpeg)
fi
# Upstream prints its environment into build.log. Pass only build inputs so
# unrelated credentials from an interactive shell cannot enter that log.
mkdir -p "$vc_root/.build/tmp"
vc_env=(env -i "PATH=$PATH" "HOME=$HOME" "USER=$(id -un)" "TMPDIR=$vc_root/.build/tmp" "JAVA_HOME=${JAVA_HOME:-}" "GRADLE_USER_HOME=$GRADLE_USER_HOME" "SED=$SED" "DEVELOPER_DIR=$(xcode-select -p)")
if [[ "$vc_platform" == android ]]; then
  export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
  export ANDROID_NDK_ROOT="$ANDROID_SDK_ROOT/ndk/$VC_NDK_VERSION"
  [[ -d "$ANDROID_NDK_ROOT" ]] || { echo "Install NDK $VC_NDK_VERSION using Android SDK Manager." >&2; exit 1; }
  "${vc_env[@]}" "ANDROID_SDK_ROOT=$ANDROID_SDK_ROOT" "ANDROID_NDK_ROOT=$ANDROID_NDK_ROOT" bash "$vc_kit/android.sh" "${vc_common[@]}" --arch=arm64-v8a --api-level=29 --enable-lib-android-media-codec --enable-lib-android-zlib --disable-lib-libiconv
else
  "${vc_env[@]}" bash "$vc_kit/ios.sh" "${vc_common[@]}" --arch=arm64,arm64-simulator --target=17.0 --xcframework --enable-lib-ios-audiotoolbox --enable-lib-ios-videotoolbox --enable-lib-ios-zlib
fi
bash "$vc_kit/flutter/flutter/copy_local_binaries.sh" "$vc_platform"
python3 "$vc_root/scripts/native_manifest.py" "$vc_platform"
