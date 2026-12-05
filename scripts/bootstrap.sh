#!/usr/bin/env bash
set -euo pipefail
vc_root="$(cd "$(dirname "$0")/.." && pwd)"
source "$vc_root/tooling/versions.env"
mkdir -p "$vc_root/.toolchains" "$vc_root/.build/vendor"

clone_pinned() {
  local repo="$1" tag="$2" commit="$3" dest="$4"
  if [[ ! -d "$dest/.git" ]]; then
    git clone --depth 1 --branch "$tag" "$repo" "$dest"
  fi
  if [[ "$(git -C "$dest" rev-parse HEAD)" != "$commit" ]]; then
    echo "Source revision mismatch: $dest. Expected $commit; refusing to change an existing checkout." >&2
    exit 1
  fi
}
clone_pinned https://github.com/flutter/flutter.git "$VC_FLUTTER_TAG" "$VC_FLUTTER_COMMIT" "$vc_root/.toolchains/flutter"
clone_pinned https://github.com/arthenica/ffmpeg-kit-next.git "$VC_KIT_TAG" "$VC_KIT_COMMIT" "$vc_root/.build/vendor/ffmpeg-kit-next"
vc_kit="$vc_root/.build/vendor/ffmpeg-kit-next"
mkdir -p "$vc_kit/src"
clone_pinned https://github.com/arthenica/FFmpeg.git "$VC_FFMPEG_TAG" "$VC_FFMPEG_COMMIT" "$vc_kit/src/ffmpeg"
clone_pinned https://github.com/arthenica/lame.git "$VC_LAME_TAG" "$VC_LAME_COMMIT" "$vc_kit/src/lame"
clone_pinned https://github.com/arthenica/cpu_features.git "$VC_CPU_FEATURES_TAG" "$VC_CPU_FEATURES_COMMIT" "$vc_kit/src/cpu-features"
mkdir -p "$vc_kit/.tmp/source"
clone_pinned https://github.com/arthenica/gnu-config.git "$VC_GNU_CONFIG_TAG" "$VC_GNU_CONFIG_COMMIT" "$vc_kit/.tmp/source/config"
bash "$vc_root/scripts/apply_native_patches.sh"
"$vc_root/scripts/flutterw" pub get
