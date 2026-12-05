#!/usr/bin/env python3
"""Build unsigned store candidates from an isolated generated project snapshot.

The root remains the development/qualification project. The snapshot excludes
lab assets and the native integration-test plugin on both platforms. No signing,
installation, upload, account access or publication occurs here.
"""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import uuid
from evidence_jobs import clone_tree, verified_copy

ROOT = Path(__file__).resolve().parents[1]

PLAY_BILLING_PUBLIC_KEY_SHA256 = 'def9555a1416b421918e3a26d825f4e2cb33356e04294ab9bd80cca0bc71841d'


def billing_configuration(enabled, platform, project):
    key = None
    if platform in ('android', 'all'):
        path = project / 'android/app/play-billing-public-key.txt'
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        if enabled and digest != PLAY_BILLING_PUBLIC_KEY_SHA256:
            raise ValueError('Enabled Android billing requires the exact reviewed tracked Play public key')
        key = {'path': 'android/app/play-billing-public-key.txt', 'source': 'tracked-file', 'sha256': digest, 'delivery': 'android-project-arg'}
    return {'enabled': enabled, 'internalProEnabled': False,
            'dartDefines': {'CLIPSAIL_BILLING_ENABLED': str(enabled).lower(), 'CLIPSAIL_INTERNAL_PRO': 'false'},
            'androidPublicKey': key,
            'requiredAndroidSourcePolicy': 'current-v2' if enabled and platform in ('android', 'all') else None}


def billing_defines(configuration):
    return ['--dart-define=' + name + '=' + value for name, value in configuration['dartDefines'].items()]


def android_billing_args(configuration, project):
    path = project / configuration['androidPublicKey']['path']
    body = path.read_bytes()
    assert hashlib.sha256(body).hexdigest() == configuration['androidPublicKey']['sha256'], 'Staged public key changed'
    return ['--android-project-arg=clipsailPlayBillingPublicKey=' + body.decode('utf-8').strip()]


def run(args, cwd, env, log):
    with log.open('w') as stream:
        subprocess.run([str(v) for v in args], cwd=cwd, env=env, stdout=stream, stderr=subprocess.STDOUT, check=True)


def build_number(value):
    number = int(value)
    if not 1 <= number <= 2100000000:
        raise argparse.ArgumentTypeError('Build number must be between 1 and 2100000000')
    return number


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('platform', choices=['android', 'ios', 'all'])
    parser.add_argument('--clean-dependencies', action='store_true',
                        help='Fresh Pub/Gradle/CocoaPods caches and project outputs; reuse pinned SDKs/native inputs')
    parser.add_argument('--enable-billing', action='store_true',
                        help='Explicit native billing opt-in for this isolated unsigned Release candidate only')
    parser.add_argument('--build-number', type=build_number,
                        help='Explicit distribution build number; defaults to the source pubspec version')
    args = parser.parse_args(argv)
    try:
        billing = billing_configuration(args.enable_billing, args.platform, ROOT)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    if args.clean_dependencies and args.platform == 'all':
        parser.error('Build one platform at a time with fresh dependency caches')
    if args.clean_dependencies and shutil.disk_usage(ROOT).free < 5 * 1024**3:
        parser.error('Fresh dependency build requires at least 5 GiB host headroom')
    run_id = uuid.uuid4().hex
    out = ROOT / '.build/store-candidates' / run_id
    stage = out / 'project'
    stage.mkdir(parents=True)
    print(out, flush=True)
    ignored = shutil.ignore_patterns('Pods', '.symlinks', 'ephemeral', 'Generated.xcconfig', 'flutter_export_environment.sh',
                                     'GeneratedPluginRegistrant.*', 'local.properties', '.gradle', '.kotlin', 'build', '*.log', '__pycache__', '*.pyc',
                                     'xcuserdata', '.DS_Store', 'key.properties', '*.keystore', '*.jks', '*.p12', '*.mobileprovision')
    for folder in ('lib', 'android', 'ios', 'scripts', 'assets', 'tooling'):
        clone_tree(ROOT / folder, stage / folder, ignore=ignored)
    for name in ('pubspec.yaml', 'pubspec.lock', 'analysis_options.yaml', '.metadata', '.gitignore'):
        verified_copy(ROOT / name, stage / name)
    text = (stage / 'pubspec.yaml').read_text()
    assert '  integration_test:\n    sdk: flutter\n' in text
    text = text.replace('  integration_test:\n    sdk: flutter\n', '')
    text = re.sub(r'^    - assets/fixtures/[^\n]*\n', '', text, flags=re.MULTILINE)
    version = re.search(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$', text, re.MULTILINE)
    assert version, 'Expected a versioned store candidate'
    name_version = version[1]
    number = args.build_number if args.build_number is not None else build_number(version[2])
    (stage / 'pubspec.yaml').write_text(text)
    shutil.rmtree(stage / 'assets/fixtures')
    (stage / '.toolchains').symlink_to(ROOT / '.toolchains', target_is_directory=True)
    (stage / '.build').mkdir()
    (stage / '.build/vendor').symlink_to(ROOT / '.build/vendor', target_is_directory=True)
    for name in ('pub-cache', 'gradle'):
        cache = stage / '.build' / name
        if args.clean_dependencies:
            cache.mkdir()
            assert not any(cache.iterdir()) and not cache.is_symlink()
        else:
            cache.symlink_to(ROOT / '.build' / name, target_is_directory=True)
    env = dict(os.environ)
    for key in ('DART_DEFINES', 'ORG_GRADLE_PROJECT_dart-defines', 'CLIPSAIL_LAB_RELEASE', 'ORG_GRADLE_PROJECT_clipsailLabRelease', 'ORG_GRADLE_PROJECT_vcPerformanceLab', 'ORG_GRADLE_PROJECT_clipsailProductDebug', 'ORG_GRADLE_PROJECT_clipsailBillingDebug', 'ORG_GRADLE_PROJECT_clipsailPlayBillingPublicKey',
                'SWIFT_ACTIVE_COMPILATION_CONDITIONS', 'FLUTTER_TARGET', 'FLUTTER_BUILD_MODE', 'XCODE_XCCONFIG_FILE',
                'PRODUCT_BUNDLE_IDENTIFIER', 'CLIPSAIL_DISPLAY_NAME', 'CC', 'CXX'):
        env.pop(key, None)
    env['PUB_CACHE'] = str(stage / '.build/pub-cache')
    env['GRADLE_USER_HOME'] = str(stage / '.build/gradle')
    if args.clean_dependencies:
        for name in ('cocoapods-home', 'cocoapods-cache'):
            (stage / '.build' / name).mkdir()
        env['CP_HOME_DIR'] = str(stage / '.build/cocoapods-home')
        env['CP_CACHE_DIR'] = str(stage / '.build/cocoapods-cache')
    env['COCOAPODS_DISABLE_STATS'] = 'true'
    env.setdefault('JAVA_HOME', '/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home')
    assert billing_configuration(args.enable_billing, args.platform, stage) == billing, 'Exact staged billing key/configuration'
    binding = {'runId': run_id, 'buildNumber': number, 'billingConfiguration': billing,
               'buildIsolation': {
                   'freshProjectOutputs': True,
                   'freshDependencyCaches': args.clean_dependencies,
                   'freshToolchain': False,
                   'reusedInputs': ['pinned Flutter/Dart SDK with engine artifacts',
                                    'installed Android SDK/NDK and JDK or Xcode/CocoaPods',
                                    'local source-built native FFmpeg/Kit inputs'],
                   'scope': 'Clean app/dependency build, not a newly installed toolchain or native source rebuild'
                            if args.clean_dependencies else 'Fresh project outputs with shared dependency caches'}, 'platform': args.platform, 'sourceFilesSha256': {},
               'iosBuild': {'explicitClangModules': False, 'compiler': 'Xcode default', 'iconTreeShaking': False},
               'androidBuild': {'targetPlatforms': ['android-arm64'], 'iconTreeShaking': False,
                                'reason': 'Pinned Flutter font-subset stdout/exit deadlock; ship full font via supported option'}}
    for folder in ('lib', 'android', 'ios', 'scripts', 'assets', 'tooling'):
        for file in sorted((stage / folder).rglob('*')):
            if file.is_file():
                binding['sourceFilesSha256'][str(file.relative_to(stage))] = hashlib.sha256(file.read_bytes()).hexdigest()
    (out / 'source-binding.json').write_text(json.dumps(binding, indent=2) + '\n')
    run([stage / 'scripts/flutterw', 'pub', 'get'], stage, env, out / 'pub-get.log')
    binding['storePubspecSha256'] = hashlib.sha256((stage / 'pubspec.yaml').read_bytes()).hexdigest()
    binding['resolvedLockSha256'] = hashlib.sha256((stage / 'pubspec.lock').read_bytes()).hexdigest()
    metadata = json.loads((stage / '.flutter-plugins-dependencies').read_text())
    assert all(p['name'] != 'integration_test' for plugins in metadata['plugins'].values() for p in plugins)
    binding['nativePlugins'] = {platform: [p['name'] for p in plugins] for platform, plugins in metadata['plugins'].items()}
    (out / 'source-binding.json').write_text(json.dumps(binding, indent=2) + '\n')
    candidates = {}
    if args.platform in ('android', 'all'):
        for kind in ('apk', 'appbundle'):
            # Flutter's pinned font subsetter can block writing an undrained stdout
            # pipe. Use its supported full-font option, never patch the SDK.
            run([stage / 'scripts/flutterw', 'build', kind, '--release', '--target-platform', 'android-arm64',
                 '--no-tree-shake-icons', '--build-number', str(number), '-t', 'lib/main.dart', *billing_defines(billing), *android_billing_args(billing, stage)], stage, env, out / f'android-{kind}.log')
        for source, name in [(stage / 'build/app/outputs/flutter-apk/app-release.apk', f'ClipSail-{name_version}-unsigned.apk'),
                             (stage / 'build/app/outputs/bundle/release/app-release.aab', f'ClipSail-{name_version}-unsigned.aab')]:
            verified_copy(source, out / name)
            candidates[name] = hashlib.sha256((out / name).read_bytes()).hexdigest()
    if args.platform in ('ios', 'all'):
        run([stage / 'scripts/flutterw', 'build', 'ios', '--release', '--no-codesign', '--config-only', '--no-tree-shake-icons', '--build-number', str(number), '-t', 'lib/main.dart', *billing_defines(billing)], stage, env, out / 'ios-configure.log')
        command = ['xcodebuild', 'build', '-workspace', 'ios/Runner.xcworkspace', '-scheme', 'Runner', '-configuration', 'Release',
                   '-destination', 'generic/platform=iOS', '-derivedDataPath', out / 'xcode', 'FLUTTER_TARGET=lib/main.dart',
                   'FLUTTER_BUILD_MODE=release', 'CODE_SIGNING_ALLOWED=NO',
                   'CLANG_ENABLE_EXPLICIT_MODULES=NO']
        run(command, stage, env, out / 'ios-build.log')
        app = out / 'xcode/Build/Products/Release-iphoneos/Runner.app'
        assert app.is_dir()
        shutil.make_archive(str(out / f'ClipSail-{name_version}-unsigned-ios-app'), 'zip', app.parent, app.name)
        zip_name = f'ClipSail-{name_version}-unsigned-ios-app.zip'
        candidates[zip_name] = hashlib.sha256((out / zip_name).read_bytes()).hexdigest()
    (out / 'candidates.json').write_text(json.dumps({'runId': run_id, 'unsignedReviewArtifacts': candidates}, indent=2) + '\n')
    print(out)


if __name__ == '__main__':
    main()
