# makes silent, correctly tagged FLAC files with covers from the demo library
import sqlite3,json,os,re,subprocess,sys
from concurrent.futures import ThreadPoolExecutor
db,out=sys.argv[1:3]; c=sqlite3.connect(db); c.row_factory=sqlite3.Row; c.create_collation('MAC_LOCALIZED',lambda a,b:(a>b)-(a<b)); os.makedirs(out,exist_ok=True); os.makedirs('covers',exist_ok=True)
for r in c.execute('select hash,data from artwork_cache'): open('covers/'+r['hash'][:40].replace('/','_')+'.jpg','wb').write(r['data'])
CARN=[(0,''),(8,'Snow on the trumpet, snow on the drum'),(12,'Carnival’s coming, here they come'),(16,'Paper crowns and a borrowed coat'),(20,'Marching brass on a high, high note'),(24,'Cold outside, but the street is hot'),(28,'Give the winter all we’ve got'),(32,'Put it on, put it on'),(36,'Play it till the night is gone'),(40,'Put it on, put it on'),(44,'We still know all the words to this song'),(48,'Two by two down the icy street'),(52,'Everybody found the beat'),(56,'Grandma dancing by the door'),(60,'Shook the snow right off the floor'),(64,'Wait for it'),(72,'Put it on, put it on'),(76,'Play it till the night is gone'),(84,'We still know all the words to this song'),(88,'Keep it warm, keep it near'),(92,'Same old record, every year'),(96,'Bought it once and it’s mine to keep'),(100,'Wake the neighbours from their sleep'),(104,'Put it on, put it on'),(108,'Play it till the night is gone'),(116,'We still know all the words to this song')]
def one(a):
    i,t=a; n=lambda s:re.sub(r'[/:"]','_',s); ar=json.loads(t['artists_json']); aa=json.loads(t['album_artists_json']) or ar; d=f"{out}/{n(aa[0])}/{t['year'] or ''} - {n(t['album'])}"; os.makedirs(d,exist_ok=True)
    f=f"{d}/{t['track_number'] or 0:02d} {n(t['title'])}.flac"; sr=t['sample_rate']; bits=t['bit_depth'] or 16
    subprocess.run(['ffmpeg','-v','error','-y','-f','lavfi','-i',f'anoisesrc=d=0.5:seed={i+1}:a=0.01:r={sr}','-af',f"apad=whole_dur={max(20,t['duration_seconds'])}",'-ac','2','-c:a','flac','-sample_fmt','s32' if bits>16 else 's16']+(['-bits_per_raw_sample','24'] if bits>16 else [])+[f],check=True)
    g=json.loads(t['genres_json']); co=json.loads(t['composers_json'])
    tags=dict(TITLE=t['title'],ALBUM=t['album'],DATE=t['year'] or '',TRACKNUMBER=t['track_number'] or '',DISCNUMBER=t['disc_number'] or '',WORK=t['work'] or '',MOVEMENTNAME=t['movement'] or '',MOVEMENT=t['movement_number'] or '',MOVEMENTTOTAL=t['movement_total'] or '')
    a=['metaflac','--remove-all-tags']+[f'--set-tag={k}={v}' for k,v in tags.items() if v!='']+[f'--set-tag={k}={x}' for k,l in (('ARTIST',ar),('ALBUMARTIST',aa),('GENRE',g),('COMPOSER',co)) for x in l]
    if t['title']=='Carnival in the Snow': a.append('--set-tag=SYNCEDLYRICS='+'\n'.join(f'[{int(s//60):02d}:{s%60:05.2f}]{w}' for s,w in CARN))
    if t['artwork_hash']: a.append('--import-picture-from=covers/'+t['artwork_hash'][:40].replace('/','_')+'.jpg')
    subprocess.run(a+[f],check=True)
rows=c.execute('select * from tracks').fetchall()
with ThreadPoolExecutor(4) as p: list(p.map(one,enumerate(rows)))
print(len(rows),'songs')
