#!/usr/bin/env python3
"""Export the owned SVG mark to native icons and the Play listing icon.

Requires librsvg's rsvg-convert and host FFmpeg; exports opaque native RGB,
Play's required 32-bit sRGB PNG, and Android adaptive
and monochrome vectors from the same checked-in path data.
"""
import json
from pathlib import Path
import struct
import zlib
import subprocess
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SVG = ROOT / 'assets/branding/icon.svg'
source = ET.fromstring(SVG.read_text())
ns = {'s': 'http://www.w3.org/2000/svg'}
background = source.find('s:rect', ns).attrib['fill']
gradient = source.find('s:linearGradient', ns)
paths = [p.attrib for p in source.findall('s:path', ns)]
assert paths and source.attrib['viewBox'] == '0 0 1024 1024'
assert (gradient is None) == background.startswith('#')
VECTOR = ('<vector xmlns:android="http://schemas.android.com/apk/res/android"{} android:width="108dp" '
          'android:height="108dp" android:viewportWidth="1024" android:viewportHeight="1024">\n')


def png(size, target, play_rgba=False):
    target.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(['rsvg-convert', '-w', str(size), '-h', str(size), '-o', str(target), str(SVG)], check=True)
    data = target.read_bytes()
    assert struct.unpack('>II', data[16:24]) == (size, size) and data[25] == 2
    if play_rgba:
        # Format-only export of our SVG raster: retain every RGB value, add an
        # opaque alpha channel and explicitly tag sRGB for Play's 32-bit slot.
        pixels = subprocess.check_output(['ffmpeg', '-v', 'error', '-i', str(target), '-f', 'rawvideo', '-pix_fmt', 'rgba', '-'])
        assert len(pixels) == size * size * 4 and all(a == 255 for a in pixels[3::4])
        def chunk(kind, payload):
            return struct.pack('>I', len(payload)) + kind + payload + struct.pack('>I', zlib.crc32(kind + payload) & 0xffffffff)
        rows = b''.join(b'\0' + pixels[y * size * 4:(y + 1) * size * 4] for y in range(size))
        target.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0))
                           + chunk(b'sRGB', b'\0') + chunk(b'IDAT', zlib.compress(rows, 9)) + chunk(b'IEND', b''))
        decoded = subprocess.check_output(['ffmpeg', '-v', 'error', '-i', str(target), '-f', 'rawvideo', '-pix_fmt', 'rgba', '-'])
        assert decoded == pixels, 'Store icon format conversion changed pixels'


icons = ROOT / 'ios/Runner/Assets.xcassets/AppIcon.appiconset'
manifest = json.loads((icons / 'Contents.json').read_text())
manifest['images'] = [item for item in manifest['images'] if item['idiom'] != 'ipad']
files = {item['filename'] for item in manifest['images']}
for item in manifest['images']:
    size = round(float(item['size'].split('x')[0]) * float(item['scale'].removesuffix('x')))
    png(size, icons / item['filename'])
for old in icons.glob('*.png'):
    if old.name not in files:
        old.unlink()
(icons / 'Contents.json').write_text(json.dumps(manifest, indent=2) + '\n')
res = ROOT / 'android/app/src/main/res'
for density, size in {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192}.items():
    png(size, res / f'mipmap-{density}/ic_launcher.png')
for monochrome in (False, True):
    name = 'ic_launcher_monochrome' if monochrome else 'ic_launcher_foreground'
    body = ''.join(f'  <path android:fillColor="{chr(35)+"FFFFFF" if monochrome else p["fill"]}" android:pathData="{p["d"]}"/>\n' for p in paths)
    (res / f'drawable/{name}.xml').write_text(VECTOR.format('') + body + '</vector>\n')
# Full-layer background: a solid fill or the SVG's user-space linear gradient.
square = 'M0 0H1024V1024H0Z'
if gradient is None:
    layer = f'  <path android:fillColor="{background}" android:pathData="{square}"/>\n'
else:
    g = gradient.attrib
    assert background == f'url(#{g["id"]})' and g.get('gradientUnits') == 'userSpaceOnUse'
    stops = ''.join(f'        <item android:offset="{s.attrib["offset"]}" android:color="{s.attrib["stop-color"]}"/>\n'
                    for s in gradient.findall('s:stop', ns))
    layer = (f'  <path android:pathData="{square}">\n    <aapt:attr name="android:fillColor">\n'
             f'      <gradient android:type="linear" android:startX="{g["x1"]}" android:startY="{g["y1"]}" android:endX="{g["x2"]}" android:endY="{g["y2"]}">\n'
             + stops + '      </gradient>\n    </aapt:attr>\n  </path>\n')
(res / 'drawable/ic_launcher_background.xml').write_text(
    VECTOR.format(' xmlns:aapt="http://schemas.android.com/aapt"' if gradient is not None else '') + layer + '</vector>\n')
(res / 'values/launcher_colors.xml').unlink(missing_ok=True)
for api in (26, 33):
    directory = res / f'mipmap-anydpi-v{api}'
    directory.mkdir(exist_ok=True)
    mono = '  <monochrome android:drawable="@drawable/ic_launcher_monochrome"/>\n' if api == 33 else ''
    (directory / 'ic_launcher.xml').write_text('<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n  <background android:drawable="@drawable/ic_launcher_background"/>\n  <foreground android:drawable="@drawable/ic_launcher_foreground"/>\n' + mono + '</adaptive-icon>\n')
png(512, ROOT / 'distribution/store-assets/play-icon-512.png', play_rgba=True)
png(1024, ROOT / 'distribution/store-assets/app-icon-1024.png')
print('ClipSail icon exports complete (opaque native RGB; Play RGBA/sRGB; phone asset set).')
