# A small made-up library: tones, drawn covers, real-looking names. Nothing is downloaded.
import os, random, subprocess
from concurrent.futures import ThreadPoolExecutor
from PIL import Image, ImageDraw
random.seed(7)
A = [("Kofi & The Heat","Carnival in the Snow","Afrobeat",1976),("Mira Solano","Colour Wheel","Jazz",1964),("Otso Varga","Rock at Sea","Ambient",2011),
     ("Juno Fields","Blue Hour","Soul",1972),("Halden Rook","Pink Cloud","Electronic",2019),("Orla Finch","Vase of Flowers","Folk",1969),
     ("Cinder & Pine","Below the Mountain","Rock",1983),("Blue Tile Society","Vine","Jazz",1958),("Paloma Reyes","Loto","Latin",1995),
     ("Miles Vance Quartet","The Red Collar","Jazz",1961),("Haruka Tanaka","Moon Over Kanazawa","Classical",2004),("Theo Marsh","Yellow Room","Pop",2022),
     ("Elena Varga, Studio Philharmonic","Nocturnes and Preludes for a Long Winter Evening","Classical",1987),("Orla Finch","Letters Home","Folk",1974),
     ("The Lantern Street Orchestra","Live at the Old Observatory","Jazz",1979),("Juno Fields","Second Sunrise","Soul",1975)]
T = ["Poppies","Harbour Lights","Paper Crowns","Tin Roof","Slow Tide","The Long Way Home"]
def cover(path):
    im = Image.new("RGB",(900,900),tuple(random.randint(150,235) for _ in range(3))); d = ImageDraw.Draw(im)
    for _ in range(9):
        c = tuple(random.randint(30,230) for _ in range(3)); x,y,r = random.randint(0,900),random.randint(0,900),random.randint(80,300)
        random.choice([lambda: d.ellipse((x-r,y-r,x+r,y+r),fill=c), lambda: d.polygon([(x,y-r),(x+r,y+r),(x-r,y+r)],fill=c), lambda: d.rectangle((x-r,y-r//3,x+r,y+r//3),fill=c)])()
    im.save(path, quality=90)
WORDS = ["Snow on the trumpet, snow on the drum","Carnival is coming, here they come","Paper crowns and a borrowed coat","Marching brass on a high, high note","Cold outside, but the street is hot","Give the winter all we have got","Put it on, put it on","Play it till the night is gone"]
jobs = []
for n,(artist,album,genre,year) in enumerate(A):
    folder = f"lib/{artist}/{album}".replace(":",""); os.makedirs(folder, exist_ok=True); cover(folder+"/cover.jpg")
    names = [album]+random.sample(T,4)
    for i,title in enumerate(names,1):
        deep = i == 1
        args = ["ffmpeg","-v","error","-y","-f","lavfi","-i",f"sine=frequency={110*(1+(n+i)%7)}:duration={150+7*i}:sample_rate={96000 if deep else 44100},tremolo=f=0.7:d=0.8","-ac","2",
                "-metadata",f"title={title}","-metadata",f"artist={artist}","-metadata",f"album_artist={artist}","-metadata",f"album={album}","-metadata",f"genre={genre}","-metadata",f"date={year}","-metadata",f"track={i}"]
        if n == 0 and i == 1:
            args += ["-metadata","SYNCEDLYRICS="+"\n".join(f"[{(8+4*k)//60:02d}:{(8+4*k)%60:02d}.00]{WORDS[k%8]}" for k in range(34))]
        args += ["-sample_fmt","s32","-bits_per_raw_sample","24"] if deep else []
        jobs.append((args+[f"{folder}/{i:02d} {title}.flac"], folder+"/cover.jpg"))
def run(j):
    args,cov = j; subprocess.run(args,check=True); subprocess.run(["metaflac","--import-picture-from="+cov,args[-1]],check=True)
with ThreadPoolExecutor(6) as p: list(p.map(run,jobs))
print(len(jobs),"songs")
