import json,os,subprocess,sys,time
U,KIND,LIB,OUT=sys.argv[1:5]; RUN=json.loads(os.environ['RUN']); BID='audio.sonokeep.mac'; pad=KIND=='ipad'; os.makedirs(OUT,exist_ok=True)
def sh(*a): return subprocess.run(a,capture_output=True,text=True)
n=int(time.time())
def root(): return sh('xcrun','simctl','get_app_container',U,BID,'data').stdout.strip()+'/Documents/'
def send(wait_=60,**o):
    global n
    n+=1; o=dict(o,id=n); out=R+'film.out'
    if os.path.exists(out): os.remove(out)
    json.dump(o,open(R+'film.tmp','w')); os.replace(R+'film.tmp',R+'film.json'); t=time.time()
    while time.time()-t<wait_:
        if os.path.exists(out): time.sleep(.05); r=open(out).read(); print(f'{time.time()-t:5.1f}s',o.get('go') or o.get('sheet') or '',r,flush=True); return r
        time.sleep(.05)
    print('NO ANSWER',json.dumps(o)[:200],flush=True); return ''
def acc(a): return {'!':1,'preset':{'_0':a}}
LOOK={'studio':dict(look=dict(skin='studio',accentSource=acc('vermilion'))),'paper':dict(look=dict(skin='paper',accentSource=acc('vermilion'))),'graphite':dict(look=dict(skin='graphite',accentSource=acc('vermilion'))),'mono':dict(look=dict(skin='mono',accentSource=acc('vermilion')))}
def launch(lang):
    sh('xcrun','simctl','terminate',U,BID); time.sleep(1)
    r=R+'film.json'
    if os.path.exists(r): os.remove(r)
    loc={'en':'en_US','de':'de_DE','es':'es_ES','fr':'fr_FR','ja':'ja_JP','ko':'ko_KR','zh-Hans':'zh_CN'}[lang]
    print(sh('xcrun','simctl','launch',U,BID,'-AppleLanguages',f'({lang})','-AppleLocale',loc).stdout.strip()); time.sleep(9)
    if pad: send(rotate=1,wait=1.5)
def snap(name):
    f=f'{OUT}/{name}.png'; sh('xcrun','simctl','io',U,'screenshot','--type=png',f); print('   ',name,os.path.exists(f),flush=True)
def clear(look,scheme): send(settings=LOOK[look],scheme=scheme,sheet='none',panel='none',now=False,wait=.8)
def shot(p,look,s):
    name,scheme=s['name'],s.get('scheme','light'); lk=s.get('look') or look; clear(lk,scheme)
    send(eq=[0]*10,preamp=0,eqOn=False,wait=.2)
    if s.get('song'): send(song=s['song'],seek=s.get('seek',84),wait=.3,**({'lrc':LRC} if s.get('panel')=='lyrics' else {}))
    if s.get('eq'): send(eq=s['eq'],preamp=s.get('preamp',-4),wait=.2)
    if s.get('go'): send(go=s['go'],wait=s.get('wait',1.6))
    if s.get('album'): send(album=s['album'],wait=1.6)
    if s.get('now'): send(now=True,wait=2.2)
    if s.get('sheet') or s.get('panel'): send(sheet=s.get('sheet','none'),panel=s.get('panel','none'),wait=2)
    for k in ('syncing','link','transfers'):
        if s.get(k): send(**{k:s[k]},wait=1)
    if s.get('scroll') is not None: send(scroll=s['scroll'],wait=.8)
    if pad and name.startswith('np-'): send(panel='upNext',wait=1)
    if s.get('syncing'): send(syncing=s['syncing'],wait=.3)
    snap(p+name)
sh('xcrun','simctl','status_bar',U,'override','--time','9:41','--dataNetwork','wifi','--wifiMode','active','--wifiBars','3','--cellularMode','active','--cellularBars','4','--batteryState','discharging','--batteryLevel','100')
sh('xcrun','simctl','launch',U,BID); time.sleep(12); R=root(); print(R[-60:])
send(900,**{'import':[LIB]}); time.sleep(4); send(wait=1)
LRC='[00:08.00]Snow on the trumpet, snow on the drum\n[00:12.00]Carnival’s coming, here they come\n[00:16.00]Paper crowns and a borrowed coat\n[00:20.00]Marching brass on a high, high note\n[00:24.00]Cold outside, but the street is hot\n[00:28.00]Give the winter all we’ve got\n[00:32.00]Put it on, put it on\n[00:36.00]Play it till the night is gone\n[00:40.00]Put it on, put it on\n[00:44.00]We still know all the words to this song\n[00:48.00]Two by two down the icy street\n[00:52.00]Everybody found the beat\n[00:56.00]Grandma dancing by the door\n[01:00.00]Shook the snow right off the floor\n[01:04.00]Wait for it\n[01:12.00]Put it on, put it on\n[01:16.00]Play it till the night is gone\n[01:24.00]We still know all the words to this song\n[01:28.00]Keep it warm, keep it near\n[01:32.00]Same old record, every year\n[01:36.00]Bought it once and it’s mine to keep\n[01:40.00]Wake the neighbours from their sleep\n[01:44.00]Put it on, put it on\n[01:48.00]Play it till the night is gone\n[01:56.00]We still know all the words to this song'
S=json.load(open('shots/ios.json')); L=[s for s in S if s.get('only',KIND)==KIND]
B={s['name']:s for s in L}
for lang,items in RUN[KIND]:
    launch(lang); os.makedirs(f'{OUT}/{lang}',exist_ok=True)
    for look,name in items:
        try: shot(f'{lang}/{look}-',look,B[name])
        except Exception as e: print('FAILED',lang,name,e,flush=True)
