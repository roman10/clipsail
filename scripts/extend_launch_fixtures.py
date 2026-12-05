"""Add only missing launch audio/invalid fixtures; preserve the original corpus."""
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT/'assets/fixtures'
PROVENANCE = ROOT/'tooling/fixtures/provenance.json'


def sha(data): return hashlib.sha256(data).hexdigest()


def main():
    prior = json.loads(PROVENANCE.read_text())
    for row in prior['files']:
        data = (DEST/row['file']).read_bytes()
        assert len(data) == row['bytes'] and sha(data) == row['sha256'], 'Existing fixture changed'
    # Two distinct channels reveal channel loss/swapping, which mono tones cannot.
    profiles = [('stereo48.wav', 'pcm_s24le'), ('stereo48.mp3', 'libmp3lame'), ('stereo48.m4a', 'aac')]
    with tempfile.TemporaryDirectory(dir=ROOT/'.build', prefix='launch-fixtures-') as work:
        work = Path(work)
        for name, codec in profiles:
            subprocess.run(['/opt/homebrew/bin/ffmpeg','-v','error','-nostdin','-y','-f','lavfi','-i',
                'aevalsrc=0.25*sin(2*PI*440*t)|0.25*sin(2*PI*880*t):s=48000:d=3','-c:a',codec,
                *(['-b:a','128k'] if codec != 'pcm_s24le' else []),'-map_metadata','-1',str(work/name)],check=True)
            info = json.loads(subprocess.check_output(['/opt/homebrew/bin/ffprobe','-v','error','-show_streams','-of','json',str(work/name)]))['streams'][0]
            assert info['sample_rate'] == '48000' and info['channels'] == 2
            assert info['codec_name'] == {'libmp3lame':'mp3','pcm_s24le':'pcm_s24le','aac':'aac'}[codec]
        # A recognized RIFF/WAVE header with no samples is still invalid media.
        (work/'malformed.wav').write_bytes(b'RIFF\xff\xff\xff\x7fWAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x44\xac\x00\x00\x88\x58\x01\x00\x02\x00\x10\x00data\xff\xff\xff\x7f')
        (work/'disguised-playlist.mp4').write_text('#EXTM3U\n#EXT-X-TARGETDURATION:3\n#EXTINF:3,\nhttps://example.invalid/phase0-generated-segment.ts\n#EXT-X-ENDLIST\n')
        for source in work.iterdir():
            destination = DEST/source.name
            if destination.exists():
                assert destination.read_bytes() == source.read_bytes(), 'Refusing to replace an existing fixture'
            else:
                destination.write_bytes(source.read_bytes())
    malformed = json.loads(subprocess.check_output(['/opt/homebrew/bin/ffprobe','-v','error','-show_format','-of','json',str(DEST/'malformed.wav')]))
    assert 'duration' not in malformed['format'], 'Negative WAV must have no readable duration'
    prior['files'] = [{'file':p.name,'bytes':p.stat().st_size,'sha256':sha(p.read_bytes())} for p in sorted(DEST.iterdir()) if p.is_file()]
    prior['extensions'] = {'generator':'scripts/extend_launch_fixtures.py','stereoProfile':{'sampleRate':48000,'channels':2,'leftToneHz':440,'rightToneHz':880,'pcmBits':24},'scope':'Existing WAV/MP3/M4A launch formats and malformed/disguised negative inputs only'}
    PROVENANCE.write_text(json.dumps(prior,indent=2)+'\n')
    print('Original fixture hashes retained; corpus now has',len(prior['files']),'generated assets')


if __name__ == '__main__': main()
