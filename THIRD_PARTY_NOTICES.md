# License boundaries and third-party materials

The root Apache-2.0 license covers original code/documentation to the extent
owned by roman10. It does not replace the licenses below or imply ownership of
external code. Preserve copyright, permission and modification notices.

| Material | Terms and source evidence | Treatment |
| --- | --- | --- |
| Flutter-derived scaffold/template portions in Android/iOS project files | Flutter BSD-3-Clause; pinned Flutter source in `tooling/versions.env`; `LICENSES/Flutter-BSD-3-Clause.txt` | Retain Flutter terms for inherited portions; original project additions use Apache-2.0 |
| FFmpegKit Next native, Java, Objective-C and Dart/platform wrappers | LGPL-3.0; pinned Kit source in `tooling/versions.env` and full license texts in `assets/licenses/` | Retain upstream licenses; include sources/modifications/build and recombination materials; Dart AOT/static wrappers are not exceptions |
| FFmpeg | LGPL-2.1-or-later upstream; current configured library build uses LGPL version 3, without GPL/nonfree components | Preserve component/file notices, platform-specific modifications and exact source/configuration records |
| LAME 3.100 | LGPL-2.0-or-later and project/file notices, included in the pinned source and `assets/licenses/` | Separate upstream work; not relicensed under Apache-2.0 |
| CPU features | Apache-2.0 with inherited file notices | Preserve upstream attribution and supplied terms |
| GNU config/build support | File-specific GPL terms and exceptions supplied upstream | Included as source/build support, not classified as shipped app GPL code; preserve complete texts and exceptions |
| Patches under `tooling/patches/` | Modifications/context of their respective upstream works | Follow the affected upstream license; the root license does not relicense patch context or library modifications |
| Dart/Flutter runtime packages and plugins | [License index](dependency-licenses/README.md) links each runtime package in [the lockfile](pubspec.lock) to its upstream license and notice files, including Flutter and the engine | Preserve the upstream texts when changing the pinned dependency graph |
| Android external runtime modules | [Supplemental notices](assets/licenses/supplemental_notices.json) and the dependency declarations in [the app's Gradle file](android/app/build.gradle.kts) | Check the resolved modules and their notices for the actual distributed binary |
| `assets/licenses/` | Original dependency texts and generated attribution catalog | Preserve verbatim; informational catalog entries can conservatively include code removed during linking |
| `assets/fixtures/` | Generated patterns/tones and synthetic negative fixtures; per-file hashes in `tooling/fixtures/provenance.json` and `assets/fixtures/format-expansion/manifest.json` | No personal/camera recording; generation by a GPL host encoder does not by itself make the output GPL program code |
| Original sail SVG and derived native app icons | `assets/branding/icon.svg`; `scripts/generate_brand_icons.py` | Original artwork based on repository provenance, with roman10 ownership subject to contribution confirmation; no trademark grant implied |
| Downloaded camera media and screenshots | Separate provenance/permission/privacy review needed | Excluded from the prepared source bundle, together with store marketing assets and private QA outputs |

This repository provides source pins, patches, build instructions and license
notices. The Flutter and platform SDKs and package dependencies are obtained
separately. Each distributed binary also needs its matching source delivery
and license materials, including any applicable installation information.

Relevant primary guidance:
[Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0),
[LGPL-3.0 section 4](https://www.gnu.org/licences/lgpl.html),
[FFmpeg licensing](https://ffmpeg.org/legal.html).

Open-sourcing the application does not remove LGPL distribution obligations or
settle Apple/store terms, codec patent questions or third-party ownership rights.
