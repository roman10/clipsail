#!/usr/bin/env python3
"""Generate tiny synthetic format fixtures; never reads personal media."""
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT / 'assets/fixtures/format-expansion'


def ebml(element_id, body):
    width = next(n for n in range(1, 9) if len(body) < (1 << (7 * n)) - 1)
    return element_id.to_bytes((element_id.bit_length() + 7) // 8, 'big') + ((1 << (7 * width)) | len(body)).to_bytes(width, 'big') + body


def elements(body):
    offset = 0
    while offset < len(body):
        start = offset
        width = next(n for n in range(1, 5) if body[offset] & (1 << (8 - n)))
        element_id = int.from_bytes(body[offset:offset + width], 'big')
        offset += width
        width = next(n for n in range(1, 9) if body[offset] & (1 << (8 - n)))
        size = int.from_bytes(body[offset:offset + width], 'big') & ((1 << (7 * width)) - 1)
        offset += width
        end = offset + size
        assert end <= len(body)
        yield element_id, body[offset:end], body[start:end]
        offset = end


def protected_header_fixture():
    # Synthetic ContentEncryption header only, not ciphertext/DRM playback
    # evidence. Preflight must reject it without attempting to decode frames.
    encryption = ebml(0x6D80, ebml(0x6240,
        ebml(0x5033, b'\x01') + ebml(0x5035,
            ebml(0x47E1, b'\x05') + ebml(0x47E2, bytes(range(16))) +
            ebml(0x47E7, ebml(0x47E8, b'\x01')))))
    result = b''
    for element_id, body, raw in elements((DEST / 'mkv-h264.mkv').read_bytes()):
        if element_id != 0x18538067:
            result += raw
            continue
        segment = b''
        for child_id, child, original in elements(body):
            # Remove indexes rather than retaining offsets invalidated by the
            # inserted header. This bounded fixture is sequentially readable.
            if child_id in (0x114D9B74, 0x1C53BB6B):
                continue
            if child_id == 0x1654AE6B:
                tracks = b''
                for track_id, track, track_raw in elements(child):
                    tracks += ebml(track_id, track + encryption) if track_id == 0xAE else track_raw
                segment += ebml(child_id, tracks)
            else:
                segment += original
        result += ebml(element_id, segment)
    target = DEST / 'encrypted-header.mkv'
    target.write_bytes(result)
    probe = json.loads(subprocess.check_output(['ffprobe', '-v', 'quiet', '-show_streams', '-of', 'json', str(target)]))
    assert len(probe['streams']) == 2
    assert {s['codec_name'] for s in probe['streams']} == {'h264', 'aac'}
    assert all('enc_key_id' in s.get('tags', {}) for s in probe['streams'])
    return {'file': target.name, 'protectedHeaderOnly': True,
            'sha256': hashlib.sha256(result).hexdigest(), 'bytes': len(result)}


def main():
    DEST.mkdir(exist_ok=True)
    cases = [
        ('mkv-h264.mkv', 'h264', 'aac', ['-c:v', 'libx264', '-pix_fmt', 'yuv420p']),
        ('mkv-hevc.mkv', 'hevc', 'aac', ['-c:v', 'libx265', '-pix_fmt', 'yuv420p', '-x265-params', 'pools=1:frame-threads=1:log-level=error']),
        ('webm-vp8.webm', 'vp8', 'vorbis', ['-c:v', 'libvpx', '-b:v', '120k', '-pix_fmt', 'yuv420p']),
        ('webm-vp9.webm', 'vp9', 'opus', ['-c:v', 'libvpx-vp9', '-b:v', '120k', '-pix_fmt', 'yuv420p']),
        ('avi-mpeg4.avi', 'mpeg4', 'mp3', ['-c:v', 'mpeg4', '-q:v', '8', '-pix_fmt', 'yuv420p']),
        ('avi-mjpeg.avi', 'mjpeg', 'pcm_s16le', ['-c:v', 'mjpeg', '-q:v', '8', '-pix_fmt', 'yuvj422p']),
        ('audio.flac', None, 'flac', []),
        ('vorbis.ogg', None, 'vorbis', []),
        ('opus.opus', None, 'opus', []),
    ]
    records = []
    for name, video, audio, options in cases:
        command = ['ffmpeg', '-hide_banner', '-v', 'error', '-nostdin', '-y']
        if video:
            command += ['-f', 'lavfi', '-i', 'testsrc2=size=160x96:rate=24']
        command += ['-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000', '-t', '2']
        if video:
            command += ['-map', '0:v:0', '-map', '1:a:0', *options]
        audio_encoder = {'vorbis': 'vorbis', 'opus': 'libopus', 'mp3': 'libmp3lame'}.get(audio, audio)
        command += ['-c:a', audio_encoder]
        if audio == 'vorbis':
            command += ['-strict', 'experimental', '-ac', '2']
        command += ['-map_metadata', '-1', str(DEST / name)]
        subprocess.run(command, check=True)
        probe = json.loads(subprocess.check_output(['ffprobe', '-v', 'error', '-show_streams', '-show_format', '-of', 'json', str(DEST / name)]))
        streams = probe['streams']
        assert next(s['codec_name'] for s in streams if s['codec_type'] == 'audio') == audio
        if video:
            assert next(s['codec_name'] for s in streams if s['codec_type'] == 'video') == video
        records.append({'file': name, 'video': video, 'audio': audio,
                        'sha256': hashlib.sha256((DEST / name).read_bytes()).hexdigest(),
                        'bytes': (DEST / name).stat().st_size,
                        'recipe': [s.replace(str(ROOT) + '/', '') for s in command]})
    negative = protected_header_fixture()
    (DEST / 'manifest.json').write_text(json.dumps({'synthetic': True, 'cases': records, 'negative': [negative]}, indent=2) + '\n')
    print(f'Generated {len(records)} synthetic fixtures')


if __name__ == '__main__':
    main()
