# Runs on the remote Mac: drives the film copy and collects its own photographs.
import atexit,json,os,subprocess,sys,time,glob,shutil
U,KIND,LIB,OUT=sys.argv[1:5]; BID='audio.sonokeep.mac'
def save():
    os.makedirs(OUT,exist_ok=True)
    for f in glob.glob(R+'cap/*'): shutil.move(f,OUT)
    print(len(os.listdir(OUT)),'files',flush=True)
atexit.register(save)
def sh(*a): return subprocess.run(a,capture_output=True,text=True)
def root(): return sh('xcrun','simctl','get_app_container',U,BID,'data').stdout.strip()+'/Documents/'
R=root(); seq_no=0
if os.path.exists('a/film.pcm'): shutil.copy('a/film.pcm',R+'film.pcm')
def send(o,wait=90):
    global seq_no
    seq_no+=1; o=dict(o,id=seq_no); out=R+'film.out'
    if os.path.exists(out): os.remove(out)
    json.dump(o,open(R+'film.tmp','w')); os.replace(R+'film.tmp',R+'film.json'); t=time.time()
    while time.time()-t<wait:
        if os.path.exists(out): time.sleep(.03); r=open(out).read(); print(f'{time.time()-t:5.1f}s',o.get('shoot') or o.get('go') or '',r,flush=True); return r
        time.sleep(.05)
    print('NO ANSWER',json.dumps(o)[:300],flush=True); return ''
songs='Carnival in the Snow|Colour Wheel|Rock at Sea|Blue Hour|Pink Cloud|Poppies|Below the Mountain|Vine|Loto|The Red Collar|Moon Over Kanazawa|Yellow Room'.split('|')
def ac(n): return {'ink':{}} if n=='ink' else {'preset':{'_0':n}}
def look(name,song,scheme,s,count=0,t=84.0,sheet=None,panel=None,sound=None,fps=30,speed=1,still=True,wait=1.2,extra=None,settle=.09):
    send(dict(settings=s,fresh=True,scheme=scheme,play=song,free=1,now=True,sheet='none',panel='none',wait=1.4,animate=False,**(extra or {})))
    if sheet or panel: send(dict(sheet=sheet or 'none',panel=panel or 'none',hold=t,wait=1.4))
    send(dict(hold=t,wait=wait))
    if still: send(dict(shoot=name,step=dict({'from':t,'count':1,'fps':fps},**({'sound':sound} if sound is not None else {}))))
    if count: send(dict(shoot=name,step=dict({'from':t,'count':count,'fps':fps,'speed':speed,'settle':settle},**({'sound':sound} if sound is not None else {}))),600)
def st(skin='studio',stage='standard',player='editorial',accent=None,**k):
    look=dict(skin=skin,stageStyle=stage); look.update(k.pop('look',{}))
    if accent: look['accentSource']=ac(accent)
    return dict(look=look,playerSkin=player,**k)
B=int(os.environ.get('BURST','60')); pad=KIND=='ipad'
only=os.environ.get('ONLY','').split(',') if os.environ.get('ONLY') else None
def do(name,*a,**k):
    if only and name not in only or os.environ.get('LAND') and not name.endswith('-land') and name!='warm': return
    look(name,*a,**k)
for f in sorted(glob.glob(LIB+'/*/*/*.flac'))[:1]+sorted(glob.glob(LIB+'/*/*/*.mp3'))[:1]+sorted(glob.glob(LIB+'/*/*/*.m4a'))[:1]: print(f); send(dict(probe=f))
send(dict(**{'import':[LIB]}),600); time.sleep(3); send(dict(wait=1))
send(dict(play=songs[0],wait=2)); print(sh('xcrun','simctl','spawn',U,'log','show','--last','1m','--style','compact','--predicate','process == "SonoKeep" AND (subsystem CONTAINS "audio" OR eventMessage CONTAINS[c] "codec" OR eventMessage CONTAINS[c] "converter" OR eventMessage CONTAINS[c] "ExtAudio")').stdout[-6000:],flush=True)
send(dict(probe=glob.glob(R+'../Library/**/*.flac',recursive=True)[0] if glob.glob(R+'../Library/**/*.flac',recursive=True) else LIB))
b=0 if pad else B
do('warm',songs[1],'dark',st('obsidian'))
do('vinyl',songs[0],'light',st('studio','vinylStage',accent='slateBlue'),b)
do('vinyl-dark',songs[0],'dark',st('vinyl','vinylStage',accent='burnishedBrass'),B)
do('turntable',songs[1],'dark',st('obsidian','standard','vinylTurntable',accent='vermilion'),B)
do('cassette',songs[7],'dark',st('copper','cassetteDeck',accent='copper'),b)
do('cassette-light',songs[0],'light',st('paper','cassetteDeck',accent='terracotta'),b)
do('reel',songs[9],'dark',st('obsidian','reelToReel',accent='amber'),b,t=40)
do('reel-light',songs[8],'light',st('sage','reelToReel',accent='pineSlate'),b,t=40)
do('jog',songs[2],'dark',st('cobalt','jogDisc',accent='amber'),b)
do('jog-light',songs[3],'light',st('frost','jogDisc',accent='prussianInk'),b,t=40)
do('editorial',songs[3],'light',st('paper','editorialSplit',accent='terracotta'),t=40)
do('print',songs[5],'light',st('paper','minimalistPrint',accent='oxblood'),t=60)
do('blur',songs[4],'dark',st('studio','standard','ultraBlur',accent='rosewood',look=dict(artworkMatching='fullAtmosphere')),t=40)
do('blur2',songs[5],'light',st('studio','standard','ultraBlur',accent='amber',look=dict(artworkMatching='fullAtmosphere')),t=60)
do('oled',songs[6],'dark',st('mono','standard','oledPureBlack',accent='ink'),t=40)
do('daylight',songs[8],'light',st('paper','standard','daylightPaper',accent='forest'),t=40)
do('jewel',songs[1],'light',st('graphite','standard','editorial',accent='graphite',artworkFrame='jewelCase',timeline='waveformBar'),t=40)
do('console',songs[10],'dark',st('graphite','standard','compactStudio',accent='amber',meters=True,listening=dict(mobileStage='technicalConsole'),timeline='miniSpectrum'),B,t=30,sound=36.0)
do('lyrics',songs[0],'dark',st('obsidian','standard','ultraBlur',accent='amber',look=dict(artworkMatching='fullAtmosphere')),90,panel='lyrics',t=75.2,speed=4,settle=.03)
do('lyrics-light',songs[0],'light',st('paper','standard','editorial',accent='terracotta',look=dict(lyricsTreatment='libretto')),90,panel='lyrics',t=75.2,speed=4,settle=.03)
for f,n in (('precisionIvory',B),('phosphorScope',B),('sapphireGlass',0),('nagraSilver',0)): do('meters-'+f,songs[0],'dark',st('obsidian',accent='amber',look=dict(meterFace=f)),n,sheet='instruments',sound=42.0)
do('eq',songs[0],'dark',st('obsidian',accent='amber'),sheet='eq'); do('signal',songs[0],'dark',st('obsidian',accent='amber'),sheet='signal')
LIV=[('living',0),('living-red',7),('living-pink',4),('living-fuji',3),('living-sea',2),('living-poppies',5),('living-mountain',6),('living-lotus',8),('living-kana',10)]
for n,i in LIV: do(n,songs[i],'dark',st('obsidian',accent='amber'),30 if i in(0,2) else 0,sheet='living',t=60 if i==5 else 76.2 if i in(0,2) else 40,speed=4 if i in(0,2) else 1,settle=.03)
do('studio',songs[0],'light',st('studio','vinylStage',accent='slateBlue'),sheet='studio'); do('studio-dark',songs[0],'dark',st('obsidian','reelToReel',accent='amber'),sheet='studio'); do('queue',songs[0],'dark',st('obsidian',accent='amber'),panel='upNext')
def page(name,go,scheme='light',s=None,wait=2.0,scrollBy=None,album=None):
    if only and name not in only: return
    send(dict(settings=s or st('studio',accent='slateBlue'),fresh=True,scheme=scheme,sheet='none',panel='none',now=False,wait=1.0)); send(dict(go=go,hold=84.0,wait=wait) if go else dict(album=album,hold=84.0,wait=wait)); send(dict(shoot=name))
    if scrollBy: send(dict(shoot=name+'-scroll',count=60,scrollBy=scrollBy),300)
def pages(x=''):
    send(dict(play=songs[0],hold=84.0))
    page('home'+x,'home'); page('home-dark'+x,'home','dark',st('obsidian',accent='amber',shelf='sleeveGrid')); page('home-featured'+x,'home','light',st('paper',accent='terracotta',shelf='featuredAlbum'))
    page('albums'+x,'library:albums',scrollBy=1500); page('albums-dark'+x,'library:albums','dark',st('obsidian',accent='amber'),scrollBy=1500); page('songs'+x,'library:songs','dark',st('cobalt',accent='amber'))
    page('album'+x,None,'light',album='Carnival in the Snow'); page('album-dark'+x,None,'dark',st('obsidian',accent='amber'),album='Rock at Sea')
LAND=os.environ.get('LAND')
if not LAND: pages()
if not pad: page('artists','library:artists'); page('sync','macSync'); page('night','waveN:nightContour','dark',st('obsidian',accent='amber'))
if pad and not LAND:
    for a in ('library','player','reading'): do('pad-'+a,songs[0],'dark',st('obsidian','vinylStage',accent='amber',listening=dict(iPadArrangement=a)))
if LAND:
    do('warm',songs[1],'dark',st('obsidian'))
    for n,i in LIV[:5]: do(n+'-land',songs[i],'dark',st('obsidian',accent='amber'),sheet='living',t=76.2 if i in(0,2) else 40)
    do('vinyl-dark-land',songs[0],'dark',st('vinyl','vinylStage',accent='burnishedBrass'),B); do('lyrics-land',songs[0],'dark',st('obsidian',accent='amber',look=dict(artworkMatching='fullAtmosphere')),90,panel='lyrics',t=75.2,speed=4,settle=.03)
    do('reel-land',songs[9],'dark',st('obsidian','reelToReel',accent='amber'),t=40); do('turntable-land',songs[1],'light',st('paper','standard','vinylTurntable',accent='terracotta'),B); do('meters-land',songs[0],'dark',st('obsidian',accent='amber',look=dict(meterFace='precisionIvory')),B,sheet='instruments',sound=42.0)
    pages('-land')
    do('cassette-land',songs[7],'dark',st('copper','cassetteDeck',accent='copper'),B); do('studio-land',songs[0],'light',st('studio','vinylStage',accent='slateBlue'),sheet='studio')
    for a in ('library','player','reading'): do('pad-'+a+'-land',songs[0],'dark',st('obsidian','vinylStage',accent='amber',listening=dict(iPadArrangement=a)))
    do('blur-land',songs[4],'dark',st('studio','standard','ultraBlur',accent='rosewood',look=dict(artworkMatching='fullAtmosphere')),t=40)
