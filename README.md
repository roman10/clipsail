# ClipSail

ClipSail converts and compresses video and extracts audio on your device. The
community build includes batch jobs, saved presets, advanced controls, WAV
export and compression previews without a store account or purchase.

## Build from source

Use macOS with Xcode 26 or later, the iOS SDK, CocoaPods, Python 3, and the
command-line tools Git, Make, autoconf, automake, libtool, pkg-config and GNU sed.
For Android, install JDK 17, Android SDK 36 and NDK 29.0.14206865. Point
`ANDROID_SDK_ROOT` at your SDK and `JAVA_HOME` at JDK 17 if the tools are not
in their usual macOS locations. The app targets ARM64 devices running Android
13 or later or iOS 17 or later. The iOS simulator build requires Apple Silicon.

From the repository root:

```sh
./scripts/bootstrap.sh
./scripts/build_ffmpeg.sh android  # Skip if you only need iOS
./scripts/build_ffmpeg.sh ios      # Skip if you only need Android
./scripts/flutterw pub get --enforce-lockfile
```

Run the two native builds sequentially. The bootstrap checks the upstream
commits in [the version pins](tooling/versions.env). Native build scripts apply
the [published patches](tooling/patches/) and record the build inputs under
`.build/manifests/`. The Flutter and platform SDKs are downloaded separately.

### Android community APK

```sh
./scripts/build_community.sh android
```

Install `build/app/outputs/flutter-apk/app-release.apk` on an ARM64 Android
device. The APK uses the local debug key, and its application ID is
`app.clipsail.community`. Keep your signing key if you want your own future
builds to update an existing installation.

### iOS community app

```sh
./scripts/build_community.sh ios
```

This builds `build/ios/iphonesimulator/Runner.app` for an Apple Silicon
simulator. For a physical iPhone, use your own Apple team and provisioning.
Choose a unique host bundle ID and App Group, and enable the same App Group
for the host and its `.ShareExtension` target. Create the ignored file
`ios/Flutter/CommunitySigning.xcconfig` with your identifiers:

```xcconfig
CLIPSAIL_HOST_BUNDLE_IDENTIFIER = org.example.clipsail
CLIPSAIL_APP_GROUP = group.org.example.clipsail
DEVELOPMENT_TEAM = YOUR_TEAM_ID
CODE_SIGN_STYLE = Automatic
```

With matching development certificates and profiles available to Xcode, run
`./scripts/build_community.sh ios --device` for a signed build. App Group
availability depends on your Apple team and provisioning capabilities.

## Official store builds

The Android Google Play Billing and iOS StoreKit 2 adapters are part of this
source tree. The official package and bundle ID is `app.clipsail.converter`.
The official build uses `lib/main.dart` and opts into billing with
`CLIPSAIL_BILLING_ENABLED=true`. Store Pro admission uses current store
entitlements. The community script selects a separate identity with billing
disabled and grants local features without a store entitlement.

`python3 scripts/build_store.py android --enable-billing` or
`python3 scripts/build_store.py ios --enable-billing` creates unsigned
candidates. Production signing, store product configuration and submission
are managed separately.

## Development and licenses

Run `./scripts/flutterw analyze` and `./scripts/flutterw test` after setup.
Bundled test media is synthetic. Its checksums and recipes are recorded in the
[original fixture manifest](tooling/fixtures/provenance.json) and [format
expansion manifest](assets/fixtures/format-expansion/manifest.json).

Original ClipSail code is available under [Apache-2.0](LICENSE).
[NOTICE](NOTICE) and [Third-party notices](THIRD_PARTY_NOTICES.md) describe
separately licensed code and assets. The source license does not grant rights
to use the ClipSail name or logo to present a modified build as official.
