"""Optional QA-only fixture generator. Python 3 + Pillow + FFmpeg with libvpx/libx264.
No game files are accessed. Output must be a new directory.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
from PIL import Image, ImageDraw


def chart(w, h, phase=0, transparent=False):
    im = Image.new('RGBA', (w, h), (0, 0, 0, 0) if transparent else (42, 48, 62, 255))
    d = ImageDraw.Draw(im)
    # Distinct corners reveal accidental flips; transparent and semi-transparent patches reveal alpha loss.
    for x, y, color in [(0, 0, 'red'), (w-w//8, 0, 'lime'), (0, h-h//8, 'blue'), (w-w//8, h-h//8, 'yellow')]:
        d.rectangle((x, y, x+w//8-1, y+h//8-1), fill=color)
    for i, a in enumerate((0, 32, 96, 160, 224, 255)):
        x = w//8 + i*w//8
        d.rectangle((x, h//5, x+w//10, h//3), fill=(245, 100, 30, a if transparent else 255))
    for i in range(32):
        x = w//4 + i*w//64
        d.rectangle((x, h//2, x+max(1,w//64-1), 2*h//3), fill=(220, 220, 220, i*8 if transparent else 255))
    # Asymmetric moving marker; phase 0 and final frame are distinct.
    x = w//8 + int((w*0.65)*phase)
    d.polygon([(x,h*3//4),(x+w//12,h*3//4),(x+w//24,h*9//10)], fill=(30,230,240,255))
    d.text((w//8,h//10), 'TOP / LEFT', fill=(255,255,255,255))
    d.text((w//8,h*7//8), f'PHASE {phase:.2f}', fill=(255,255,255,255))
    return im


def video(dst, w, h, alpha):
    fps, frames = 24, 72
    args = ['ffmpeg','-hide_banner','-loglevel','error','-n','-f','rawvideo','-pix_fmt','rgba','-s',f'{w}x{h}','-r',str(fps),'-i','-','-an']
    args += ['-c:v','libvpx','-pix_fmt','yuva420p','-auto-alt-ref','0','-crf','12','-b:v','0','-threads','4'] if alpha else ['-c:v','libx264','-pix_fmt','yuv420p','-preset','veryfast','-crf','18','-threads','4']
    with subprocess.Popen(args+[str(dst)], stdin=subprocess.PIPE) as p:
        for i in range(frames):
            p.stdin.write(chart(w,h,i/(frames-1),alpha).tobytes())
        p.stdin.close()
        if p.wait():
            raise RuntimeError(f'FFmpeg failed: {dst.name}')


def main():
    p=argparse.ArgumentParser(); p.add_argument('output', type=Path); p.add_argument('--stress', type=int, default=0, choices=range(0,513), metavar='0..512'); a=p.parse_args()
    root=a.output; root.mkdir(parents=True, exist_ok=False)
    chart(4096,2160).convert('RGB').save(root/'01_map_4096x2160.png')
    chart(512,1024,transparent=True).save(root/'02_portrait_alpha.png')
    chart(1024,512,transparent=True).save(root/'03_landscape_alpha.png')
    video(root/'04_alpha_vp8.webm',640,360,True)
    video(root/'05_opaque_h264.mp4',1920,1080,False)
    # Unique chart content, not copied duplicate files (editor may deduplicate identical content).
    if a.stress:
        folder=root/'stress'; folder.mkdir()
        for i in range(a.stress):
            im=chart(2048,1024,i/max(1,a.stress-1)); ImageDraw.Draw(im).text((40,60),f'ASSET {i:04d}',fill='white'); im.convert('RGB').save(folder/f'map_{i:04d}.png')
    manifest={str(f.relative_to(root)).replace('\\','/'): {'bytes':f.stat().st_size,'sha256':hashlib.sha256(f.read_bytes()).hexdigest()} for f in sorted(root.rglob('*')) if f.is_file()}
    (root/'manifest.json').write_text(json.dumps(manifest,indent=2),encoding='utf-8')


if __name__=='__main__': main()
