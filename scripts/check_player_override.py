#!/usr/bin/env python3
"""Offline build/test preflight for the intended tracked iOS player override.

No provider, native tool, dependency mutation or device access. Run pub get when
copied package_config/plugin metadata still point to an old hosted package.
"""
from __future__ import annotations
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys
from urllib.parse import urljoin, urlparse, unquote

NAME = 'video_player_avfoundation'
RELATIVE = 'tooling/vendor/' + NAME


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read(path):
    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= 2 * 1024**2,
            'missing/unsafe dependency metadata: ' + str(path))
    return json.loads(path.read_text())


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check(root):
    root = Path(root).resolve()
    expected = root / RELATIVE
    require(expected.is_dir() and not expected.is_symlink(), 'tracked player directory is missing or linked')
    manifest = expected / 'pubspec.yaml'
    require(manifest.is_file() and not manifest.is_symlink(), 'tracked player manifest is unavailable')
    match = re.search(r'^\s+sdk:\s*[\'\"]?\^(\d+)\.(\d+)\.\d+', manifest.read_text(), re.M)
    require(match is not None, 'unrecognized tracked player language requirement')
    language = match[1] + '.' + match[2]
    app = (root / 'pubspec.yaml').read_text()
    section = re.search(r'^dependency_overrides:[ \t]*\n((?:[ \t]+[^\n]*\n|\n)*)', app, re.M)
    require(section is not None and re.search(r'^  ' + NAME +
                      r':[ \t]*\n    path: ' + re.escape(RELATIVE) + r'[ \t]*(?:\n|$)', section[1], re.M),
            'app no longer declares the reviewed tracked player override')
    config = root / '.dart_tool/package_config.json'
    data = read(config)
    require(data.get('configVersion') == 2 and isinstance(data.get('packages'), list), 'invalid package configuration')
    matches = [p for p in data['packages'] if p.get('name') == NAME]
    require(len(matches) == 1, 'player package must resolve exactly once')
    package = matches[0]
    uri = urlparse(urljoin(config.as_uri(), package['rootUri']))
    require(uri.scheme == 'file' and not uri.netloc and not uri.query and not uri.fragment,
            'player package must resolve to a local directory')
    actual = Path(unquote(uri.path)).resolve()
    require(actual == expected.resolve(), 'stale player package root: ' + str(actual))
    require(package.get('languageVersion') == language, 'player language differs from tracked package minimum')
    require(package.get('packageUri') == 'lib/', 'unexpected player library root')
    plugin_metadata = root / '.flutter-plugins-dependencies'
    plugins = read(plugin_metadata).get('plugins', {})
    paths = {}
    for platform in ['ios', 'macos']:
        rows = [p for p in plugins.get(platform, []) if p.get('name') == NAME]
        require(len(rows) == 1, platform + ' player plugin must resolve exactly once')
        actual = Path(rows[0]['path']).resolve()
        require(actual == expected.resolve(), 'stale ' + platform + ' native plugin path: ' + str(actual))
        paths[platform] = str(actual)
    library = expected / 'lib/src/avfoundation_video_player.dart'
    require(library.is_file() and not library.is_symlink(), 'tracked player implementation missing or linked')
    return {'package': NAME, 'root': str(expected.resolve()), 'languageVersion': language,
            'nativePluginPaths': paths, 'packageConfigSHA256': digest(config),
            'pluginMetadataSHA256': digest(plugin_metadata), 'packageManifestSHA256': digest(manifest),
            'implementationSHA256': digest(library), 'offlineOnly': True, 'deviceActions': False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    try:
        result = check(args.root)
    except (ValueError, KeyError, TypeError, OSError) as error:
        print('Player override preflight failed: ' + str(error) +
              '\nRun ./scripts/flutterw pub get --offline in this checkout before build/test/analyze.', file=sys.stderr)
        return 1
    print(json.dumps(result, sort_keys=True))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
