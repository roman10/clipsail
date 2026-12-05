#!/usr/bin/env bash
set -euo pipefail
vc_root="$(cd "$(dirname "$0")/.." && pwd)"
vc_kit="$vc_root/.build/vendor/ffmpeg-kit-next"
for vc_patch in "$vc_root"/tooling/patches/*.patch; do
  if git -C "$vc_kit" apply --reverse --check "$vc_patch" 2>/dev/null; then
    continue
  fi
  git -C "$vc_kit" apply --check "$vc_patch"
  git -C "$vc_kit" apply "$vc_patch"
done

# FFmpeg is a separate pinned source repository inside the kit workspace.
for vc_patch in "$vc_root"/tooling/patches/ffmpeg/*.patch; do
  if git -C "$vc_kit/src/ffmpeg" apply --reverse --check "$vc_patch" 2>/dev/null; then
    continue
  fi
  git -C "$vc_kit/src/ffmpeg" apply --check "$vc_patch"
  git -C "$vc_kit/src/ffmpeg" apply "$vc_patch"
done
