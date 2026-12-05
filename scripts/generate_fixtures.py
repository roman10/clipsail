"""Generate the Phase 0 corpus from synthetic sources; never read personal media."""
import hashlib
import json
import pathlib
import subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEST = ROOT / 'assets/fixtures'
DEST.mkdir(parents=True, exist_ok=True)


def ffmpeg(name, *args):
    path = DEST / name
    command = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-nostdin', '-y', *args, '-map_metadata', '-1', str(path)]
    subprocess.run(command, check=True)
    return path


def video(name, size='320x240', fps='30', codec='libx264', audio=True, extra=(), seconds='3'):
    args = ['-f', 'lavfi', '-i', f'testsrc2=size={size}:rate={fps}:duration={seconds}']
    if audio:
        args += ['-f', 'lavfi', '-i', f'sine=frequency=440:sample_rate=44100:duration={seconds}', '-c:a', 'aac', '-b:a', '96k']
    args += ['-c:v', codec, '-threads:v', '1']
    if codec == 'libx264':
        args += ['-preset', 'veryfast', '-crf', '28']
    else:
        args += ['-preset', 'ultrafast', '-x265-params', 'pools=none:log-level=error']
    args += list(extra)
    ffmpeg(name, *args)


video('landscape.mp4')
video('portrait.mp4', '240x320')
video('silent.mp4', audio=False)
video('camera.mov')
video('hevc.mp4', codec='libx265', extra=('-tag:v', 'hvc1'))
video('hevc.mov', codec='libx265', extra=('-tag:v', 'hvc1'))
video('high-fps.mp4', fps='60')
video('uhd.mp4', size='3840x2160', seconds='1')
video('hdr10.mp4', codec='libx265', extra=('-pix_fmt', 'yuv420p10le', '-color_primaries', 'bt2020', '-color_trc', 'smpte2084', '-colorspace', 'bt2020nc', '-tag:v', 'hvc1', '-x265-params', 'pools=none:log-level=error:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:hdr10=1'), seconds='1')
ffmpeg('rotation.mov', '-display_rotation:v:0', '90', '-i', str(DEST / 'landscape.mp4'), '-c', 'copy')
ffmpeg('sar.mp4', '-i', str(DEST / 'landscape.mp4'), '-vf', 'setsar=4/3', '-c:v', 'libx264', '-threads:v', '1', '-c:a', 'copy')
ffmpeg('vfr.mp4', '-i', str(DEST / 'landscape.mp4'), '-vf', "select='not(mod(n,2))+not(mod(n,5))'", '-fps_mode', 'vfr', '-c:v', 'libx264', '-threads:v', '1', '-c:a', 'copy')
ffmpeg('odd.mp4', '-f', 'lavfi', '-i', 'testsrc=size=321x241:rate=30:duration=3', '-c:v', 'libx264', '-pix_fmt', 'yuv444p', '-threads:v', '1')
for name, codec in [('tone.wav', 'pcm_s16le'), ('tone.mp3', 'libmp3lame'), ('tone.m4a', 'aac')]:
    ffmpeg(name, '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=44100:duration=3', '-c:a', codec)
# Fixed synthetic CENC keys are fixture data, never account secrets.
ffmpeg('protected.mp4', '-i', str(DEST / 'landscape.mp4'), '-c', 'copy', '-encryption_scheme', 'cenc-aes-ctr', '-encryption_key', '00112233445566778899aabbccddeeff', '-encryption_kid', 'ffeeddccbbaa99887766554433221100')  # gitleaks:allow (fixed synthetic CENC test vector)
(DEST / 'empty.mp4').write_bytes(b'')
(DEST / 'invalid.mp4').write_bytes(b'Not a media file. Synthetic Phase 0 negative fixture.\n')
(DEST / 'truncated.mp4').write_bytes((DEST / 'landscape.mp4').read_bytes()[:128])
# Both signals have a 50 ms pulse at each whole second for independent A/V checks.
ffmpeg('sync.mp4', '-f', 'lavfi', '-i', "color=c=black:s=320x240:r=30:d=3,drawbox=color=white:t=fill:enable='lt(mod(t,1),0.05)'", '-f', 'lavfi', '-i', 'aevalsrc=if(lt(mod(t\\,1)\\,0.05)\\,0.8*sin(2*PI*1000*t)\\,0):s=48000:d=3', '-c:v', 'libx264', '-threads:v', '1', '-c:a', 'aac')
def probe(name):
    return json.loads(subprocess.check_output(['ffprobe', '-v', 'error', '-show_streams', '-of', 'json', str(DEST / name)]))['streams'][0]


# Assert the fixture actually exercises its claimed case. In particular, old
# rotate tags can be silently ignored by newer FFmpeg releases.
assert any(s.get('rotation') == 90 for s in probe('rotation.mov').get('side_data_list', []))
assert probe('sar.mp4')['sample_aspect_ratio'] == '4:3'
assert probe('odd.mp4')['width'] == 321
assert probe('uhd.mp4')['width'] == 3840
assert probe('high-fps.mp4')['avg_frame_rate'] == '60/1'
assert probe('hdr10.mp4')['color_transfer'] == 'smpte2084'
assert probe('hdr10.mp4')['color_primaries'] == 'bt2020'
assert probe('hevc.mp4')['codec_name'] == probe('hevc.mov')['codec_name'] == 'hevc'
records = [{'file': p.name, 'bytes': p.stat().st_size, 'sha256': hashlib.sha256(p.read_bytes()).hexdigest()} for p in sorted(DEST.iterdir()) if p.is_file()]
report = {'source': 'Entirely generated FFmpeg test patterns and tones. No personal or third-party recordings.', 'generator': subprocess.check_output(['ffmpeg', '-version'], text=True).splitlines()[0], 'shipping_engine': 'FFmpeg 9.0.2; host generator is independent and is not linked into the app.', 'files': records}
(ROOT / 'tooling/fixtures/provenance.json').write_text(json.dumps(report, indent=2) + '\n')
print(f'Generated {len(records)} files, {sum(r["bytes"] for r in records)} bytes.')

# Preserve the complete launch corpus on a clean generation.
from extend_launch_fixtures import main as extend_launch_corpus
extend_launch_corpus()
