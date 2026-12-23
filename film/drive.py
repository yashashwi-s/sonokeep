# Runs on the remote Mac: drives the film copy and collects its own photographs.
import atexit,json,os,subprocess,sys,time,glob,shutil
U,KIND,LIB,OUT=sys.argv[1:5]; BID='audio.sonokeep.mac'
def sh(*a): return subprocess.run(a,capture_output=True,text=True)
def root(): return sh('xcrun','simctl','get_app_container',U,BID,'data').stdout.strip()+'/Documents/'
R=root(); seq=int(time.time())%1000000; TAG=os.environ.get('TAG','')
if os.path.exists('a/film.pcm'): shutil.copy('a/film.pcm',R+'film.pcm')
def send(o,wait=90):
    global seq
    seq+=1; o=dict(o,id=seq); out=R+'film.out'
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
    if still: send(dict(shoot=TAG+name,step=dict({'from':t,'count':1,'fps':fps},**({'sound':sound} if sound is not None else {}))))
    if count: send(dict(shoot=name,step=dict({'from':t,'count':count,'fps':fps,'speed':speed,'settle':settle},**({'sound':sound} if sound is not None else {}))),600)
def st(skin='studio',stage='standard',player='editorial',accent=None,**k):
    look=dict(skin=skin,stageStyle=stage); look.update(k.pop('look',{}))
    if accent: look['accentSource']=ac(accent)
    return dict(look=look,playerSkin=player,**k)
B=int(os.environ.get('BURST','60')); pad=KIND=='ipad'
only=os.environ.get('ONLY','').split(',') if os.environ.get('ONLY') else None
def do(name,*a,**k):
    if only and name not in only: return
    look(name,*a,**k)
def collect():
    # a relaunched app would read the last order again and overwrite that picture with a loading page
    for f in ('film.json','film.out'):
        if os.path.exists(R+f): os.remove(R+f)
    os.makedirs(OUT,exist_ok=True)
    for f in glob.glob(R+'cap/*'): shutil.move(f,os.path.join(OUT,os.path.basename(f)))
    print(len(os.listdir(OUT)),'files',flush=True)
atexit.register(collect)
if not os.environ.get('NOIMPORT'): send(dict(**{'import':[LIB]}),600)
time.sleep(3); send(dict(wait=1))
if pad: send(dict(orient=os.environ.get('ORIENT','portrait'),wait=1))
b=0 if pad else B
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
do('lyrics',songs[0],'dark',st('obsidian','standard','ultraBlur',accent='amber',look=dict(artworkMatching='fullAtmosphere')),0,panel='lyrics',t=75.2,speed=4,settle=.03)
do('lyrics-light',songs[0],'light',st('paper','standard','editorial',accent='terracotta',look=dict(lyricsTreatment='libretto')),0,panel='lyrics',t=75.2,speed=4,settle=.03)
LONG='Nocturnes and Preludes for a Long Winter Evening'
if not pad:
    do('lyrics-light-later',songs[0],'light',st('paper','standard','editorial',accent='terracotta',look=dict(lyricsTreatment='libretto')),0,panel='lyrics',t=75.2,wait=7)
    do('lyrics-dark-libretto',songs[0],'dark',st('copper','standard','editorial',accent='copper',look=dict(lyricsTreatment='libretto')),0,panel='lyrics',t=75.2,wait=3)
    do('long-editorial',LONG,'light',st('paper','editorialSplit',accent='terracotta'),t=40)
    do('long-print',LONG,'light',st('paper','minimalistPrint',accent='oxblood'),t=40)
    do('long-vinyl',LONG,'light',st('studio','vinylStage',accent='slateBlue'),t=40)
    do('long-cassette',LONG,'dark',st('copper','cassetteDeck',accent='copper'),t=40)
    do('long-jog',LONG,'dark',st('cobalt','jogDisc',accent='amber'),t=40)
    do('long-oled',LONG,'dark',st('mono','standard','oledPureBlack',accent='ink'),t=40)
    do('long-blur',LONG,'dark',st('studio','standard','ultraBlur',accent='rosewood'),t=40)
    do('meters-editorial',songs[3],'light',st('paper','editorialSplit',accent='terracotta',meters=True),t=40)
    do('meters-daylight',songs[8],'light',st('paper','standard','daylightPaper',accent='forest',meters=True),t=40)
for f,n in (('precisionIvory',B),('phosphorScope',B),('sapphireGlass',0),('nagraSilver',0)): do('meters-'+f,songs[0],'dark',st('obsidian',accent='amber',look=dict(meterFace=f)),n,sheet='instruments',sound=42.0)
do('eq',songs[0],'dark',st('obsidian',accent='amber'),sheet='eq'); do('signal',songs[0],'dark',st('obsidian',accent='amber'),sheet='signal')
LIV=[('living',0)]
for n,i in LIV: do(n,songs[i],'dark',st('obsidian',accent='amber'),0,sheet='living',t=60 if i==5 else 76.2 if i in(0,2) else 40,speed=4 if i in(0,2) else 1,settle=.03)
do('studio',songs[0],'light',st('studio','vinylStage',accent='slateBlue'),sheet='studio'); do('studio-dark',songs[0],'dark',st('obsidian','reelToReel',accent='amber'),sheet='studio'); do('queue',songs[0],'dark',st('obsidian',accent='amber'),panel='upNext')
def page(name,go,scheme='light',s=None,wait=2.0,scrollBy=None,album=None,sheet='none',down=None):
    if only and name not in only: return
    send(dict(settings=s or st('studio',accent='slateBlue'),fresh=True,scheme=scheme,sheet='none',panel='none',now=False,wait=1.0)); send(dict(go=go,hold=84.0,wait=wait) if go else dict(album=album,hold=84.0,wait=wait)); send(dict(shoot=TAG+name))
    if sheet!='none': send(dict(sheet=sheet,hold=84.0,wait=1.6)); send(dict(shoot=TAG+name+'-sheet'))
    if down: send(dict(scroll=down,animate=True,wait=1.2)); send(dict(shoot=TAG+name+'-down'))
def pages(x=''):
    send(dict(play=songs[0],hold=84.0))
    page('home'+x,'home'); page('home-dark'+x,'home','dark',st('obsidian',accent='amber',shelf='sleeveGrid')); page('home-featured'+x,'home','light',st('paper',accent='terracotta',shelf='featuredAlbum'))
    page('albums'+x,'library:albums'); page('albums-dark'+x,'library:albums','dark',st('obsidian',accent='amber')); page('songs'+x,'library:songs','dark',st('cobalt',accent='amber'))
    page('album'+x,None,'light',album='Carnival in the Snow',down=420); page('album-dark'+x,None,'dark',st('obsidian',accent='amber'),album='Rock at Sea')
pages()
page('artists','library:artists'); page('playlists','library:playlists'); page('sync','macSync'); page('night','waveN:nightContour','dark',st('obsidian'),down=700)
page('insights','collection:Insights & Year in Review'); page('discover','collection:Sonic Discover','dark',st('obsidian'),down=620); page('shelf','collection:Physical Shelf'); page('atlas','collection:Mastering Atlas','dark',st('obsidian'))
page('earmatch','waveN:earMatch','dark',st('obsidian')); page('folio','waveN:annotatedFolio'); page('link','studioLink','dark',st('obsidian')); page('journal','journal'); page('settings','settings')
if pad:
    for a in ('library','player','reading'): do('pad-'+a,songs[0],'dark',st('obsidian','vinylStage',accent='amber',listening=dict(iPadArrangement=a)))
    do('workspace',songs[0],'light',st('studio',accent='slateBlue'),sheet='workspace')
