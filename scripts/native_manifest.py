"""Record the actual packaged configuration, native source pins and artifact hashes."""
import hashlib
import json
import pathlib
import shlex
import subprocess
import sys
import zipfile

root = pathlib.Path(__file__).resolve().parent.parent
kit = root / '.build/vendor/ffmpeg-kit-next'
platform = sys.argv[1]
plugin = kit / 'flutter/flutter'
artifact_dir = plugin / ('android/libs-maven' if platform == 'android' else 'ios/ffmpeg_kit_next_flutter/Frameworks')
dest = root / '.build/manifests'
manifest_path = dest / f'{platform}.json'


def command(*args):
    return subprocess.check_output(args, text=True).strip()


def configuration(data):
    return [value.decode('utf-8') for value in data.split(b'\0') if value.startswith(b'--') and b'--enable-version3' in value]


def tool_version(*args):
    result = subprocess.run(args, text=True, capture_output=True)
    return (result.stdout + result.stderr).strip() if result.returncode == 0 else None


sources = {}
for path in [kit, *sorted((kit / 'src').iterdir()), kit / '.tmp/source/config']:
    if (path / '.git').exists():
        sources[str(path.relative_to(kit))] = command('git', '-C', str(path), 'rev-parse', 'HEAD')
artifacts = {}
embedded = {}
for path in sorted(artifact_dir.rglob('*')):
    if not path.is_file():
        continue
    name = str(path.relative_to(plugin))
    artifacts[name] = hashlib.sha256(path.read_bytes()).hexdigest()
    if path.suffix == '.aar':
        with zipfile.ZipFile(path) as archive:
            for item in archive.namelist():
                if item.endswith('/libavutil.so'):
                    embedded[name + ':' + item] = configuration(archive.read(item))
    elif path.name == 'libavutil':
        embedded[name] = configuration(path.read_bytes())
if not artifacts or not embedded or any(not value for value in embedded.values()):
    raise SystemExit('Missing native artifacts or embedded FFmpeg configuration.')
for configs in embedded.values():
    for config in configs:
        if '--enable-gpl' in config or '--enable-nonfree' in config:
            raise SystemExit('Unexpected GPL/nonfree configuration in baseline artifact.')
        if not all(flag in shlex.split(config) for flag in ['--disable-network', '--disable-protocols', '--enable-protocol=file,pipe']):
            raise SystemExit('Native artifact lacks the local-only protocol policy. Rebuild FFmpeg for ' + platform)

# Upstream shares a source workspace across platforms. Never label the most
# recently generated iOS config.h as the configuration of a cached Android AAR.
flags = {}
config = kit / 'src/ffmpeg/config.h'
marker = '/prebuilt/android-' if platform == 'android' else '/prebuilt/apple-ios-'
if config.exists() and marker in config.read_text():
    for filename in ['config.h', 'config_components.h']:
        source = kit / 'src/ffmpeg' / filename
        if source.exists():
            flags[filename] = [line for line in source.read_text().splitlines() if line.startswith('#define CONFIG_') or line.startswith('#define FFMPEG_CONFIGURATION')]
elif manifest_path.exists():
    previous = json.loads(manifest_path.read_text())
    if previous.get('embedded_configuration') == embedded and previous['sources'].get('src/ffmpeg') == sources.get('src/ffmpeg'):
        flags = previous['build_configuration']
if not flags:
    raise SystemExit('No matching component inventory. Run VC_REBUILD_FFMPEG=1 ./scripts/build_ffmpeg.sh ' + platform)

patches = {str(p.relative_to(root / 'tooling/patches')): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted((root / 'tooling/patches').rglob('*.patch'))}
report = {
    'platform': platform,
    'sources': sources,
    'project_patches_sha256': patches,
    'io_policy': {'network': False, 'protocols': ['file', 'pipe'], 'custom_wrapper_protocols': False},
    'build_configuration': flags,
    'embedded_configuration': embedded,
    'artifacts_sha256': artifacts,
    'xcode': command('xcodebuild', '-version'),
    'host_tools': {
        'apple_clang': tool_version('xcrun', 'clang', '--version'),
        'autoconf': tool_version('autoconf', '--version'),
        'automake': tool_version('automake', '--version'),
        'gnu_libtool': tool_version('glibtool', '--version'),
        'pkg_config': tool_version('pkg-config', '--version'),
        'gnu_sed': tool_version('gsed', '--version'),
        'groff': tool_version('groff', '--version'),
    },
    'pins': (root / 'tooling/versions.env').read_text(),
}
dest.mkdir(parents=True, exist_ok=True)
manifest_path.write_text(json.dumps(report, indent=2) + '\n')
print(f'Native provenance written to {manifest_path}')
