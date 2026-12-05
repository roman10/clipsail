# Native source modifications

Project modifications prepared in 2026 by roman10 for ClipSail are listed below.
The patch files contain upstream code/context and modifications to those works;
retain the relevant upstream licenses and notices. The root Apache license does
not replace LGPL or other upstream terms for these patches.

| Patch | Work modified | Purpose |
| --- | --- | --- |
| `0001-apple-lame-host.patch` | Kit Apple LAME build recipe | Configure the Apple target host |
| `0002-apple-lame-gnu-config.patch` | Kit Apple LAME build recipe | Use the pinned GNU config support |
| `0003-local-only-ffmpeg.patch` | Kit FFmpeg build recipes | Compile out network protocols |
| `0004-disabled-protocol-callbacks.patch` | Kit native wrapper | Disable callbacks for excluded custom protocols |
| `ffmpeg/0001-mediacodec-input-buffer-validation.patch` | FFmpeg MediaCodec encoder | Validate synchronous input buffers |
| `ffmpeg/0002-mediacodec-optional-header-probe.patch` | FFmpeg MediaCodec encoder | Make the header-probe path optional |

Recorded Android source packets include all six patches. Recorded iOS packets
include only the four Kit patches. Their exact hashes/configurations are in each
packet's metadata. Build-script source transformations performed upstream are
also part of those reconstruction recipes; these six files alone are not the
complete generated build state. Later current-tree bootstrap applies all current
patches and must not be substituted for historical platform-specific restoration.
