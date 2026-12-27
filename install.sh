#!/bin/sh
# etourgolf 4.3 | self-hosted Ubuntu / Nginx, Linux x86-64 and arm64
# Usage: sudo sh install.sh PUBLIC_IPV4 [PRIVATE_GUEST_IPV4] [etourgolf.com]
# Existing 4.3 domain only: sudo sh install.sh --repair-8080
# Calls the function only once the complete installer has arrived.
install_alpine_ridge() (
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH
unset CDPATH UNZIP UNZIPOPT ZIPINFO ZIPINFOOPT TAR_OPTIONS NODE_OPTIONS NODE_EXTRA_CA_CERTS
umask 077
die() { printf '%s\n' "GOLF INSTALL STOP - $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die 'sudo sh install.sh PUBLIC_IPV4'
if [ "$#" -eq 1 ] && [ "$1" = --repair-8080 ]; then
    python3 -I -S - <<'ETOUR_REPAIR'
"""Route a pre-existing, shared port to the two managed golf hostnames.
No downloads, DB edits, firewall rules, Nginx defaults or game restarts."""
import fcntl,hashlib,os,re,signal,subprocess,sys,time
from pathlib import Path

base=Path('/etc/alpine-ridge')
conf=Path('/etc/nginx/conf.d/etourgolf.conf')
manifest=base/'deployment'
domain='etourgolf.com'
names=(domain,'www.'+domain)
url='https://'+domain
plain=b'    listen 80;\n'
expanded=plain+b'    listen 8080;\n'
def require(ok,message):
    if not ok:raise RuntimeError(message)
def protect(p,directory=False):
    require(p.resolve()==p and not p.is_symlink(),'설치 경로를 확인하세요. '+str(p))
    st=p.stat()
    require(not st.st_uid and not st.st_mode&0o022,'관리 경로 권한을 확인하세요. '+str(p))
    if directory:require(p.is_dir(),'폴더 확인 필요 '+str(p))
    else:require(p.is_file() and st.st_nlink==1 and st.st_size<131072,'파일 확인 필요 '+str(p))
def read(p):
    protect(p)
    return p.read_bytes()
def commit(p,b,mode):
    path=p.parent/('.etour-port-'+os.urandom(14).hex())
    with path.open('xb') as out:
        out.write(b)
        out.flush()
        os.fchmod(out.fileno(),mode)
        os.fsync(out.fileno())
    os.replace(path,p)
def digest(b):return hashlib.sha256(b).hexdigest().encode()
def run(*args):
    r=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=20)
    require(r.returncode==0,'실행 실패 '+args[0]+' '+args[1])
    return r.stdout
def testconf():
    r=subprocess.run(['nginx','-t'],capture_output=True,timeout=15)
    require(r.returncode==0 and not any(b'conflicting server name' in line and b'etourgolf.com' in line for line in r.stderr.splitlines()),
            'Nginx 구문 또는 도메인 중복 오류')
def fetch(path,host=domain,port=443,body=False):
    secure=(port==443)
    target=('https://' if secure else 'http://')+host
    opts=['curl','-q','--noproxy','*','-sS','--connect-timeout','2','--max-time','5',
          '--max-filesize','131072','--connect-to',host+(':443:' if secure else ':80:')+'127.0.0.1:'+str(port)]
    if body:opts+=['-H','Origin: '+url,'-H','X-Ridge-Game: 3','-H','Content-Type: application/json','-d','{"op":"who"}']
    data,_,status=run(*opts,'-w','\n%{http_code} %{redirect_url}',target+path).rpartition(b'\n')
    return status.decode().rstrip(),data
def check_tls():
    s,b=fetch('/status')
    require(s=='200' and b'"game":"etourgolf"' in b,'HTTPS /status 확인 실패')
    s,b=fetch('/member')
    require(s=='200' and b'action="/member" method="post"' in b,'회원 로그인 확인 실패')
    s,b=fetch('/member?view=signup')
    require(s=='200' and b'data-op="signup"' in b,'회원 가입 확인 실패')
    s,b=fetch('/api/club',body=True)
    require(s=='200' and re.fullmatch(rb'\{"user":null,"now":\d+\}',b),'게임룸 API 확인 실패')
    p='/?room=ABCD234'
    require(fetch(p,names[1])[0]=='308 '+url+p,'www 전환 실패')
    s,b=fetch(p)
    require(s=='200' and b'<title>etourgolf</title>' in b,'초대 화면 확인 실패')
def check_http(root,ports):
    path='/.well-known/acme-challenge/'+os.urandom(18).hex()
    key=Path(root+path)
    protect(key.parent,True)
    token=os.urandom(24).hex().encode()
    with key.open('xb') as f:
        f.write(token)
        os.fchmod(f.fileno(),0o644)
    try:
        for p in ports:
            for h in names:
                for uri in ('/','/member?view=signup','/?room=ABCD234','/status'):
                    require(fetch(uri,h,p)[0]=='308 '+url+uri,str(p)+' '+h+' HTTPS 이동 확인 실패')
                require(fetch(path,h,p)==('200',token),str(p)+' 인증서 갱신 경로 확인 실패')
    finally:key.unlink()
def main():
    require(os.geteuid()==0,'sudo가 필요합니다.')
    for d in (base,conf.parent):protect(d,True)
    env=read(base/'server.env')
    match=re.search(rb'(?m)^GOLF_ROOT=(/usr/share/nginx/html|/var/www/html)$',env)
    require(match,'기존 4.3 설치를 확인하세요.')
    root=match[1].decode()
    protect(Path(root),True)
    fd=os.open(root,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
    fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
    lock=os.open(base/'renew.lock',os.O_RDWR|os.O_CREAT|os.O_NOFOLLOW,0o600)
    fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
    original=read(conf)
    info=read(manifest)
    line=os.fsencode(conf)+b' '+digest(original)+b'\n'
    require(info.splitlines(keepends=True).count(line)==1,'기존 설정이 관리자에 의해 변경되어 보존합니다.')
    require(original.count(plain)==1 and original.count(b'server_name etourgolf.com www.etourgolf.com;')==2 and
            b'return 308 https://etourgolf.com$request_uri;' in original,'골프용 4.3 도메인 설정을 먼저 설치하세요.')
    testconf()
    cfg=run('nginx','-T')
    # Never create a new shared socket, use a TLS port as plain HTTP or set a default.
    listeners=re.findall(rb'(?m)(?:^|[;{}])\s*listen\s+(?:(?:0\.0\.0\.0|\*):)?8080\b([^;{}\n]*)(?=;)',
                         re.sub(rb'#[^\n]*',b'',cfg))
    require(any(b'default_server' in flags.split() for flags in listeners)
            and not any(set(flags.split()) & {b'ssl',b'proxy_protocol',b'quic'} for flags in listeners),
            '기존 Nginx HTTP 8080 기본 사이트가 확인되지 않아 보존합니다.')
    print('[1/3] 기존 도메인, 인증서, 간편 로그인 및 게임룸 확인',flush=True)
    check_tls()
    check_http(root,[80])
    path='/'
    before=fetch(path,'default.invalid',8080)
    expected=original if expanded in original else original.replace(plain,expanded,1)
    require(expected.count(b'listen 8080;')==1,'8080 설정을 확인하세요.')
    saved=base/'domain-before-8080.conf.bak'
    print('[2/3] etourgolf.com 및 www 이름으로만 기존 8080 수신',flush=True)
    if expected!=original:
        if not os.path.lexists(saved):commit(saved,original,0o600)
        else:require(read(saved)==original,'기존 백업이 달라 보존합니다.')
        require(read(conf)==original and read(manifest)==info,'다른 설정 작업이 진행 중입니다.')
        signal.pthread_sigmask(signal.SIG_BLOCK,{signal.SIGHUP,signal.SIGINT,signal.SIGTERM})
        try:
            commit(conf,expected,0o644)
            testconf()
            run('systemctl','reload','nginx')
            for i in range(30):
                if fetch('/',domain,8080)[0]=='308 '+url+'/':break
                time.sleep(.2)
            check_http(root,[80,8080])
            check_tls()
            require(fetch(path,'default.invalid',8080)==before,'기본 사이트 응답 변경 감지')
            commit(manifest,info.replace(line,os.fsencode(conf)+b' '+digest(expected)+b'\n'),0o600)
        except BaseException:
            commit(conf,original,0o644)
            if read(manifest)!=info:commit(manifest,info,0o600)
            testconf()
            run('systemctl','reload','nginx')
            print('ETOUR ROLLBACK OK',flush=True)
            raise
    else:check_http(root,[8080])
    print('[3/3] ETOUR ROUTE OK - local 80 + 8080 -> HTTPS | member signup invite API ACME OK')
    print('서버 내부 확인 완료. 외부 접속 확인  '+url+'/status')
try:main()
except BaseException as e:
    sys.exit('ETOUR ROUTE STOP - '+str(e))
ETOUR_REPAIR
    exit
fi
[ "$#" -ge 1 ] && [ "$#" -le 3 ] || die 'sudo sh install.sh PUBLIC_IPV4 [PRIVATE_GUEST_IPV4] [etourgolf.com]'
RIDGE_DOMAIN=${3:-}
case "$RIDGE_DOMAIN" in ''|etourgolf.com) ;; *) die '게임 도메인은 etourgolf.com을 지정하세요.' ;; esac
export RIDGE_DOMAIN
RIDGE_LOCAL=${2:-}
case "$RIDGE_LOCAL" in *[!0-9.]*) die '게스트용 내부 IPv4 주소를 확인하세요.' ;; esac
export RIDGE_LOCAL
vhost=$1
case "$vhost" in *[!0-9.]*|''|.*) die "공인 IPv4 주소가 필요합니다." ;; esac
for tool in cmp ip curl sha256sum unzip python3 mktemp cp chmod openssl tar gzip nginx systemctl useradd install flock ss; do
    command -v "$tool" >/dev/null 2>&1 || die "필수 프로그램을 찾을 수 없습니다. $tool"
done
[ -d /run/systemd/system ] || die 'systemd로 시작한 우분투 서버에서 실행해 주세요.'
systemctl is-active --quiet nginx || die 'Nginx 서비스가 실행 중이어야 합니다.'
nginx -t
case "$(uname -m)" in
x86_64)
  narch=x64; larch=amd64
  node_sha=dde10a3a9dc4b3a942ecd0aef322dd9ed3ad869eebe7988cfba8101efd6ea937
  lego_sha=7cc659e72831edb002a772269b8c23eddb258f620ab2b3406bda52ea3223aa24 ;;
arm64|aarch64)
  narch=arm64; larch=arm64
  node_sha=b6f6681e3560e4d61ffbcd6686e25640624276f4b6b28015647bbeee0fb9a5a8
  lego_sha=0332bfe7917da3799c1d0e0cba9e4720bdcb757cd7bd2d25495580079be42999 ;;
*) die '64비트 x86 또는 ARM 우분투 서버가 필요합니다.' ;;
esac
url='https://raw.githubusercontent.com/Hydro8888/alpine-ridge-golf/14cc98752d6c1faa05fcdc2bec87f7efb98a0e61/golf.zip'
archive_sha='c0d435c53d9eee436578338cee7961360ba3b04fb58eb1fa9826363fd5313ca3'
work=$(mktemp -d /tmp/alpine-ridge-install.XXXXXXXXXX) || die 'temporary directory'
clean() { case "$work" in /tmp/alpine-ridge-install.*) rm -rf -- "$work" ;; esac; }
trap clean EXIT
trap 'exit 1' HUP INT TERM
get() {
    curl -q --fail --silent --show-error --location --max-redirs 5 --retry 2 \
       --proto '=https' --proto-redir '=https' --connect-timeout 20 --max-time 600 \
       --max-filesize "$4" --output "$work/$1" "$2" || die "다운로드 실패 $1"
    printf '%s  %s\n' "$3" "$work/$1" | sha256sum --check --status - || die "SHA-256 오류 $1"
}
echo '[1/6] 설치 환경과 원본 게임 확인'
python3 -I -S -c 'import ipaddress,sys; ip=ipaddress.IPv4Address(sys.argv[1]);sys.exit(0 if ip.is_global and not ip.is_multicast and not ip.is_reserved else 1)' "$vhost" || die '공인 IPv4 주소를 입력하세요.'
get game.zip "$url" "$archive_sha" 46137344
unzip -qq "$work/game.zip" -d "$work/reference" || die 'cannot extract ZIP'
echo '[2/6] 게임 서버 실행 파일과 IP 인증서 도구 확인'
nv=v24.24.0
lv=5.10.3
get node.tgz "https://nodejs.org/dist/$nv/node-$nv-linux-$narch.tar.gz" "$node_sha" 80692224
get lego.tgz "https://github.com/go-acme/lego/releases/download/v$lv/lego_v${lv}_linux_$larch.tar.gz" "$lego_sha" 26214400
tar -xOzf "$work/node.tgz" "node-$nv-linux-$narch/bin/node" > "$work/node"
tar -xOzf "$work/lego.tgz" lego > "$work/lego"
chmod 700 "$work/node" "$work/lego"
# Only Python modules from python3-minimal are used.
python3 -I -S - "$work" "$vhost" "$archive_sha" <<'RIDGE_PY'
import fcntl, hashlib, os, signal, stat, subprocess, sys, time, re, pwd, grp, ipaddress, glob
from pathlib import Path
work, host, ident = sys.argv[1:]
ref = work + '/reference/golf'
count = 75
# Complete stock directory fingerprints, file counts and HTML digests.
prior = {
    '3a39461c007a2595e14fe0f1621d986698bd8694bd238d5b25a9aaf1df2dc0a4':
        ('1',22,bytes.fromhex('afe2fccde5ac3c66228bef36e969c74ae00630a3b233a903febc571eb4013ed5')),
    '3d059663cd61124de6fb7e3117a1a37e453831e9e787a30c2d4099552bf7d6ba':
        ('2',40,bytes.fromhex('bf6a67bbb9563a6c527eaad936b019561168473d09fdde43881b235cb59c75da')),
    '2061561f49bcb7751be4ecf7c977caaa8eb213a9ee3836a638109b792ce720c5':
        ('3',65,bytes.fromhex('a09657d7d5dd8f63629599d731d6413220c495712cf1a99da302b80410199a03'))
}
class Stop(Exception):
    pass
# Self-hosted installations have a single, exact deployment-specific meta
# tag in the HTML. Validate the complete tree after removing just this tag.
# The public archive and the server address are checked independently.
hosted_prior = {
    'bc141ecc67186b4d64a4bd117d413e16c3fe58b268428a93db2d8d685c3e521a':
        ('4',68,'9a924804e1ac1bcc3fc395a9e36e3c7941ac23829771e466d3a9aa3ac8270f29'),
    '7b0b4283e147fb83e6bacd0475db014c5bb2bd84876ce1a04a90f872c52e2f2e':
        ('4.1',68,'672d094765ff82a78ca28b14ccc31a7a19c73274b97fc18fabbdf7391cd1368a'),
    '678e005bbd85fd3688926effea68e9e70fe488b6b5aff8146b2f754888e4c4b2':
        ('4.2',71,'4300c877a948ca71c7c218745b4b1db274cd6cd7b0597d3677371ef55ea76087'),
    '366420e2b7b5566be8a2dff2609d8a79579ef02299ede41f7e6e690edb2953c8':
        ('4.2.1',71,'6bcf2753f2f8e73dc90a08de6056da3467485da933131ad721b5353e749569d9')
}
def allow_previous(page,tag):
    if page.count(tag)!=1:return
    normalized=hashlib.sha256(page.replace(tag,b'<head>',1)).hexdigest()
    if normalized not in hosted_prior:return
    version,n,wanted=hosted_prior[normalized]
    digest=hashlib.sha256(page).digest()
    def accept(current,files):
        if files.get('index.html')!=digest or len(files)!=n:return
        canonical=dict(files)
        canonical['index.html']=bytes.fromhex(normalized)
        for name in files:
            parent=os.path.dirname(name)
            while parent:
                canonical[parent+'/']=b''
                parent=os.path.dirname(parent)
        if tree_id(canonical)==wanted and tree_id(dict(canonical,**{'index.html':digest}))==current:
            prior[current]=(version,n,digest)
    return accept
def tree_id(files):
    tree=hashlib.sha256()
    for name,value in sorted(files.items()):
        tree.update(os.fsencode(name)+b'\0'+value)
    return tree.hexdigest()
def require(ok, message):
    if not ok:
        raise Stop(message)
def log(*words):
    print(*words, flush=True)
def fingerprint(directory, allowed=None):
    # Include the directory structure, dot files and empty folders. Read no
    # data through links, special files, non-root entries or writable paths.
    files = {}
    batch = [(directory, '')]
    while batch:
        folder, prefix = batch.pop()
        info = os.lstat(folder)
        require(stat.S_ISDIR(info.st_mode) and info.st_uid == 0 and not info.st_mode & 0o022,
                '폴더의 소유자 또는 권한이 배포 원본과 다릅니다.')
        for entry in os.scandir(folder):
            name = prefix + entry.name
            st = entry.stat(follow_symlinks=False)
            key = name+'/' if stat.S_ISDIR(st.st_mode) else name
            require(allowed is None or key in allowed,
                    '다른 파일이 있습니다. 기존 폴더를 보존하고 중단했습니다.')
            require(st.st_uid == 0 and not st.st_mode & 0o022 and len(files) < 82,
                    '기존 경로의 소유자, 권한 또는 항목 수가 다릅니다.')
            if stat.S_ISDIR(st.st_mode):
                files[name + '/'] = b''
                batch.append((entry.path, name + '/'))
                continue
            require(stat.S_ISREG(st.st_mode) and st.st_nlink == 1 and st.st_size <= 12582912,
                    '링크, 특수 파일 또는 확인할 수 없는 파일이 있습니다.')
            with open(entry.path, 'rb', opener=lambda p, f: os.open(p, f | os.O_NOFOLLOW)) as data:
                files[name] = hashlib.sha256(data.read()).digest()
    return tree_id(files), {k: v for k, v in files.items() if v}
def http(path, tls=False):
    # Loopback only. Ignore proxies, curl config files and HTTP redirects.
    r = subprocess.run(['curl','-q','--noproxy','*','-sS','--max-filesize','12582912',
        '--connect-timeout','3','--max-time','15','-H','Host: '+host,
        '-H','Accept-Encoding: identity','-o',work+'/reply','-w','%{http_code}',
        *(['--connect-to',host+':443:127.0.0.1:443','https://'+host+path] if tls else ['http://127.0.0.1'+path])], stdout=subprocess.PIPE)
    require(r.returncode == 0,'Nginx 내부 응답 확인 실패 '+path)
    with open(work+'/reply','rb') as f:
        return r.stdout.decode('ascii'),hashlib.sha256(f.read()).digest()
def locate():
    for root in ['/var/www/html', '/usr/share/nginx/html']:
        if not os.path.isdir(root) or os.path.realpath(root)!=root:
            continue
        st = os.stat(root)
        if st.st_uid!=0 or st.st_mode & 0o022:
            continue
        probe = '/golf-check-'+os.urandom(14).hex()+'.txt'
        data = os.urandom(32).hex().encode()
        with open(root+probe,'xb') as f:
            f.write(data)
        try:
            os.chmod(root+probe,0o644)
            if http(probe)==('200',hashlib.sha256(data).digest()):
                return root
        finally:
            os.unlink(root+probe)
    raise Stop('Nginx에서 제공하는 기본 웹 폴더를 찾을 수 없습니다. 기존 사이트와 설정은 그대로입니다.')
def check_site(files, homepage, tls=False):
    for name, wanted in sorted(files.items()):
        route='/golf/'+('' if name=='index.html' else name)
        code, actual = http(route,tls)
        require((code,actual)==('200',wanted),'Nginx 검증 실패 '+route+' HTTP '+code)
    require(http('/')==homepage, '기본 홈페이지 응답이 달라졌습니다.')
def exchange(src, dst):
    # On full Ubuntu installations swap directories atomically. For
    # python3-minimal use guarded same-filesystem renames with rollback.
    try:
        import ctypes
        swap = ctypes.CDLL(None, use_errno=True).renameat2
    except (ImportError, AttributeError):
        return False
    return swap(-100,os.fsencode(src),-100,os.fsencode(dst),2)==0
def main():
    global domain,apex_index
    domain=select_domain()
    html = Path(ref,'index.html')
    raw=html.read_text()
    require(raw.count('<head>')==1,'게임 시작 화면 오류')
    tag='<head>\n  <meta name="golf-server" content="https://'+host+'/golf/">'
    oldtag=tag
    apex_index=raw.replace('<head>','<head>\n  <meta name="golf-server" content="https://etourgolf.com/">').encode()
    Path(work,'etour.html').write_bytes(apex_index)
    if domain:tag+='\n  <meta name="golf-invite" content="https://etourgolf.com/">'
    html.write_text(raw.replace('<head>',tag))
    new, files = fingerprint(ref)
    require(len(files)==count and 'index.html' in files,'배포본 파일 구성이 잘못되었습니다.')
    allowed = set(files) | {'assets/index-B6qVwHqf.css','assets/index-CHDWDr8o.js',
                           'assets/index-Dx6pTKNy.css','assets/index-B6cEEhL_.js',
                           'assets/index-Cjb0GRs-.js','assets/index-PEQ1UFz6.css',
                           'assets/index-BFw0N4iK.js','assets/index-Dfl43eUV.css',
                           'assets/index-CQ5lH-_R.js','assets/index-D8Vrc1oL.css',
                           'assets/index-BSBolO8o.js','assets/index-Dqhkn1jd.css',
                           'assets/index-C77Ej6eb.js','assets/index-C9-ERsF9.css'}
    for name in files:
        parent = os.path.dirname(name)
        while parent:
            allowed.add(parent+'/')
            parent = os.path.dirname(parent)
    def inspect(path):
        return fingerprint(path, allowed)
    log('[3/6] 현재 웹 폴더와 기존 게임 검사')
    root = locate()
    lock = os.open(root,os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW)
    fcntl.flock(lock,fcntl.LOCK_EX | fcntl.LOCK_NB)
    homepage = http('/')
    require(homepage[0]=='200','기본 홈페이지 HTTP '+homepage[0])
    dest=root+'/golf'
    seen = http('/golf/')
    upgrade=os.path.lexists(dest)
    if upgrade:
        prev_html=Path(work,'reply').read_bytes()
        accept=allow_previous(prev_html,oldtag.encode()) or allow_previous(prev_html,tag.encode())
        # Installation of the domain on the exact same IP-only build.
        if domain and prev_html==raw.replace('<head>',oldtag).encode():
            before,previous_files=inspect(dest)
            expected={**files,'index.html':hashlib.sha256(prev_html).digest()}
            require(previous_files==expected,'기존 IP 전용 게임 파일이 변경됐습니다.')
            prior[before]=('4.3',len(files),expected['index.html'])
        require(seen[0]=='200' and (accept or seen[1] in {files['index.html']} | {v[2] for v in prior.values()}),
                '기존 /golf/ 페이지가 다릅니다. 그대로 두고 중단했습니다.')
        current, oldfiles=inspect(dest)
        if accept:accept(current,oldfiles)
        if current==new:
            check_site(files, homepage)
            log('게임 파일이 최신 상태입니다. HTTPS와 게임 서버를 확인합니다.')
            setup(root)
            check_site(files,homepage,True)
            test_api()
            check_domain(files,root)
            return message(root)
        require(current in prior and len(oldfiles)==prior[current][1] and seen[1]==prior[current][2],
            '기존 /golf/가 지원되는 배포 원본과 다릅니다. 기존 파일을 보존하고 중단했습니다.')
        check_site(oldfiles,homepage)
    else:
        require(seen[0]=='404','기존 /golf/ 응답이 있습니다. 설치하지 않았습니다.')
    setup(root)
    version=prior[current][0] if upgrade else ''
    log('[5/6]', '기존 '+version+('' if '.' in version else '.0')+' 백업 후 새 버전으로 교체' if upgrade else '신규 설치',dest)
    if upgrade:
        backups='/var/backups'
        os.makedirs(backups,mode=0o755,exist_ok=True)
        require(os.path.realpath(backups)==backups and os.stat(backups).st_uid==0 and
                not os.stat(backups).st_mode & 0o022,'안전한 백업 폴더를 찾지 못했습니다.')
        backup=backups+'/alpine-ridge-v'+prior[current][0]+'-'+os.urandom(8).hex()
        os.mkdir(backup,0o700)
        subprocess.run(['cp','-a','--',dest,backup+'/golf'],check=True)
        require(inspect(backup+'/golf')[0]==current,'기존 버전 백업 확인 실패')
        log('Backup ',backup+'/golf')
    stage=root+'/.golf-stage-'+os.urandom(12).hex()
    os.mkdir(stage,0o700)
    candidate=stage+'/next'
    before=stage+'/previous'
    preserve=False
    # Keep signals pending during the switch and validation. If normal
    # rollback is impossible retain the private staging directory and backup.
    signal.pthread_sigmask(signal.SIG_BLOCK,{signal.SIGHUP,signal.SIGINT,signal.SIGTERM})
    try:
        subprocess.run(['cp','-R','--',ref,candidate],check=True)
        for folder, dirs, items in os.walk(candidate):
            os.chmod(folder,0o755)
            for item in items:
                os.chmod(os.path.join(folder,item),0o644)
        require(inspect(candidate)[0]==new,'새 버전 복사 확인 실패')
        if upgrade:
            require(inspect(dest)[0]==current,'설치 중 기존 폴더가 변경되었습니다.')
        else:
            require(not os.path.lexists(dest),'설치 중 대상 경로가 생겼습니다.')
        swapped=upgrade and exchange(candidate,dest)
        try:
            if not swapped:
                if upgrade:
                    os.rename(dest,before)
                os.rename(candidate,dest)
            log('[6/6] Nginx에서 게임 파일 전체와 홈페이지 재확인')
            require(inspect(dest)[0]==new,'게시한 새 버전 확인 실패')
            check_site(files,homepage)
            check_site(files,homepage,True)
            test_api()
            check_domain(files,root)
        except BaseException:
            preserve=True
            if swapped:
                require(exchange(candidate,dest),'자동 복원 실패. 백업을 보존했습니다.')
            else:
                if os.path.lexists(dest) and not os.path.lexists(candidate):
                    os.rename(dest,candidate)
                if os.path.lexists(before):
                    os.rename(before,dest)
            if upgrade:
                require(inspect(dest)[0]==current and http('/golf/')==seen,'복원 확인 실패. 백업을 보존했습니다.')
            preserve=False
            log('ROLLBACK OK - 기존 상태로 복원했습니다.')
            raise
        message(root)
    finally:
        # Delete only verified stock data in this invocation's private stage.
        for tmp in ([] if preserve else [candidate,before]):
            if not os.path.lexists(tmp):
                continue
            try:
                if inspect(tmp)[0] not in {new} | set(prior):
                    continue
                for folder, dirs, items in os.walk(tmp,topdown=False):
                    for item in items:
                        os.unlink(os.path.join(folder,item))
                    os.rmdir(folder)
            except (OSError,Stop):
                pass
        try:
            os.rmdir(stage)
        except OSError:
            log('임시 폴더를 보존했습니다.',stage)

# Named virtual hosts are opt-in. All other HTTP services keep their routes.
# The IP-only release and its renewal continue to work without a domain.
domain_config=Path('/etc/nginx/conf.d/etourgolf.conf')
domain_hosts=('etourgolf.com','www.etourgolf.com')
domain=''
apex_index=b''
extra_http=False
def select_domain():
    requested=os.environ.get('RIDGE_DOMAIN','')
    require(requested in ('',domain_hosts[0]),'지원하지 않는 도메인입니다.')
    # A short update command must never silently remove a managed domain.
    installed=read_if(service/unit) or b''
    if b'\nEnvironment=GOLF_DOMAIN=etourgolf.com\n' in installed:
        require(os.path.lexists(domain_config),'관리하던 도메인 설정이 없습니다. 먼저 기존 설정을 확인하세요.')
        return domain_hosts[0]
    return requested
def domain_conf(root):
    text=(pack/'domain.tmpl').read_text().replace('@ROOT@',root)
    if extra_http:
        text=text.replace('    listen 80;\n','    listen 80;\n    listen 8080;\n',1)
    return text.encode()
def check_nginx_domain_free():
    # Parse only server_name directives. Do not print or store the configuration.
    tested=subprocess.run(['nginx','-T'],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    require(tested.returncode==0,'Nginx 설정 검사에 실패했습니다.')
    names=re.findall(rb'\bserver_name\s+([^;{}]+);',re.sub(rb'#[^\n]*',b'',tested.stdout))
    require(not any(b'etourgolf.com' in s.lower() for s in names),
            'etourgolf.com의 기존 Nginx 설정을 보존했습니다. 중복 도메인 설정을 확인하세요.')
def preflight_domain(root,old):
    global extra_http
    if os.path.lexists(domain_config):
        data=read_if(domain_config)
        require(old.get(str(domain_config))==hashlib.sha256(data).hexdigest(),
                '기존 etourgolf.conf 설정을 보존했습니다. 관리자 설정을 확인하세요.')
        # Carry forward only a previously installed, fingerprinted named listener.
        extra_http=(b'\n    listen 8080;\n' in data)
    else:
        check_nginx_domain_free()
    # The IP game and LAN guest service can be used independently. Avoid
    # requesting an ACME order while a new DNS record is still propagating.
    if os.path.lexists(domain_config) and (etc/'acme/certificates/etour.crt').is_file():return
    import socket
    for dns in domain_hosts:
        try:answers={row[4][0] for row in socket.getaddrinfo(dns,80,type=socket.SOCK_STREAM)}
        except OSError:answers=set()
        require(answers=={host},dns+' A 레코드를 공인 IP의 DNS only로 설정하고 남은 AAAA를 확인한 뒤 다시 실행하세요. 기존 서비스는 유지됩니다.')
def challenge_domain(root):
    parent=Path(root)/'.well-known/acme-challenge'
    filename=os.urandom(16).hex()
    sample=os.urandom(32).hex().encode()
    token=parent/filename
    with token.open('xb') as f:f.write(sample)
    try:
        token.chmod(0o644)
        for dns in domain_hosts:
            probe=subprocess.run([*flags,'--noproxy','*','-f','--resolve',dns+':80:127.0.0.1',
                'http://'+dns+'/.well-known/acme-challenge/'+filename],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
            require(not probe.returncode and probe.stdout==sample,
                    dns+' HTTP 인증 경로를 확인하세요. 기존 사이트는 유지됩니다.')
    finally:token.unlink()
def domain_certificate(root):
    log('도메인 인증서 및 www 확인  etourgolf.com')
    cert=etc/'acme/certificates/etour.crt'
    issuer=cert.parent/'etour.issuer.crt'
    def valid():
        return (cert.exists() and quiet('openssl','x509','-noout','-checkend','172800','-in',cert) and
            all(quiet('openssl','verify','-purpose','sslserver','-verify_hostname',dns,
                      '-untrusted',issuer,cert) for dns in domain_hosts))
    challenge_domain(root)
    if not valid():
        cmd=[build/'lego','run','--path',etc/'acme','--server',account,'--accept-tos',
            '--key-type','ec384','--domains',domain_hosts[0],'--domains',domain_hosts[1],'--cert.name','etour',
            '--http','--http.webroot',root,'--no-random-sleep']
        mask=os.umask(0o022)
        try:
            result=subprocess.run(cmd,env={'PATH':os.environ['PATH'],'HOME':'/root','LANG':'C.UTF-8'},timeout=330)
        finally:os.umask(mask)
        require(result.returncode==0,'도메인 인증 실패. 두 A 레코드와 외부 TCP 80, 경로 규칙을 확인하세요. 기존 서비스는 유지됩니다.')
    require(valid(),'etourgolf.com 또는 www 인증서 체인 확인 실패')
    log(capture('openssl','x509','-noout','-enddate','-in',cert))
def check_domain(files,root):
    if not domain:return
    base='https://'+domain
    opts=['curl','-q','-sS','--noproxy','*','--max-filesize','12582912','--connect-timeout','4','--max-time','18']
    def req(path,*args,scheme='https',dns=domain,code=200,target=''):
        port='443' if scheme=='https' else '80'
        r=subprocess.run([*opts,'--resolve',dns+':'+port+':127.0.0.1','-o',work+'/domain-reply',
            '-w','%{http_code} %{redirect_url}',*args,scheme+'://'+dns+path],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
        require(not r.returncode and r.stdout.decode('utf8')==str(code)+' '+target,'도메인 연결 확인 실패 '+dns+path)
        return Path(work,'domain-reply').read_bytes()
    for filename,digest in sorted(files.items()):
        if filename=='index.html':
            require(req('/')==apex_index and req('/index.html')==apex_index,'게임 도메인 주소 확인 실패')
        else:
            require(hashlib.sha256(req('/'+filename)).digest()==digest,'도메인 파일 확인 실패 '+filename)
    room='/?room=ABCD234'
    for name in domain_hosts:
        req(room,scheme='http',dns=name,code=308,target=base+room)
        if extra_http:
            resp=capture('curl','-q','--noproxy','*','--max-time','6','-sS','-o','/dev/null',
                         '-w','%{http_code} %{redirect_url}','-H','Host: '+name,
                         'http://127.0.0.1:8080'+room)
            require(resp=='308 '+base+room,'도메인 8080 전달 확인 실패')
    req(room,dns=domain_hosts[1],code=308,target=base+room)
    req('/golf'+room,code=302,target=base+room)
    require(req(room)==apex_index,'초대 주소 확인 실패')
    require(req('/status')==b'{"game":"etourgolf","network":"lan","version":"4.3"}','도메인 게임룸 응답 오류')
    require(b'action="/member" method="post"' in req('/member'),'도메인 간편 로그인 오류')
    require(b'data-op="signup"' in req('/member?view=signup'),'도메인 회원 가입 오류')
    who=['-H','X-Ridge-Game: 3','-H','Content-Type: application/json','--data','{"op":"who"}']
    require(re.fullmatch(rb'\{"user":null,"now":\d+\}',req('/api/club','-H','Origin: '+base,*who)),
            '도메인 게임룸 API 확인 실패')
    req('/api/club','-H','Origin: '+tls,*who,code=403)
    challenge_domain(root)

# Self-hosted clubhouse. The dedicated game service is separate from the
# static tree so neither backups nor server secrets can be fetched via HTTP.
app=Path('/opt/alpine-ridge')
state=Path('/var/lib/alpine-ridge')
etc=Path('/etc/alpine-ridge')
service=Path('/etc/systemd/system')
config=Path('/etc/nginx/conf.d/alpine-ridge.conf')
current=app/'current'
build=app/('release-'+ident[:20])
pack=Path(work,'reference','club')
name='ridge-golf'
timer='alpine-ridge-renew.timer'
unit='alpine-ridge.service'
changed=[]
active={}
enabled={}
started=False
manifest=etc/'deployment'
guest=''
tls='https://'+host
account='https://acme-v02.api.letsencrypt.org/directory'
flags=['curl','-q','--silent','--show-error','--connect-timeout','5','--max-time','25','--max-filesize','32768']
def run(*args):
    subprocess.run(args,check=True)
def capture(*args):
    return subprocess.check_output(args).decode('utf8').strip()
def quiet(*args):
    return subprocess.run(args,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode==0
def require_owned(p,mode=0o022):
    require(p.resolve()==p and not p.is_symlink(),'심볼릭 링크를 사용할 수 없습니다. '+str(p))
    st=p.lstat()
    require(st.st_uid==0 and not st.st_mode&mode,'경로 소유자나 권한을 확인하세요. '+str(p))
def folder(p,mode=0o755,private=False):
    require_owned(p.parent)
    if not os.path.lexists(p):
        p.mkdir(mode=mode)
        p.chmod(mode)
    require_owned(p,0o077 if private else 0o022)
    require(p.is_dir(),'기존 경로를 확인하세요. '+str(p))
def write(p,b,mode=0o600):
    require_owned(p.parent)
    tmp=p.parent/('.ridge-'+os.urandom(9).hex())
    with tmp.open('xb') as file:
        file.write(b)
        file.flush()
        os.fsync(file.fileno())
    tmp.chmod(mode)
    os.replace(tmp,p)
def switch(path):
    tmp=app/('.switch-'+os.urandom(9).hex())
    tmp.symlink_to(path)
    os.replace(tmp,current)
def read_if(p):
    if not os.path.lexists(p):return None
    require_owned(p)
    require(p.is_file() and p.stat().st_nlink==1 and p.stat().st_size<1048576,
            '관리 경로에 다른 파일이 있습니다. '+str(p))
    return p.read_bytes()
def tracked(p,b,mode):
    old=read_if(p)
    if old==b:return
    changed.append((p,old,mode))
    write(p,b,mode)
def addresses():
    result=[]
    for line in capture('ip','-4','-o','address','show','scope','global').splitlines():
        m=re.search(r'\binet ([0-9.]+)/',line)
        if m and ipaddress.IPv4Address(m[1]).is_private:
            result.append(m[1])
    return result
def guest_interface():
    # Explicit opt-in on first install. Never bind a wildcard or a public IP.
    # A later one-argument update keeps the existing local interface.
    value=os.environ.get('RIDGE_LOCAL','')
    if not value:
        old=read_if(service/unit) or b''
        prev=re.search(rb'^Environment=GOLF_LAN=([0-9.]+)/[0-9]+$',old,re.M)
        if not prev:return ''
        value=prev[1].decode('ascii')
    address=ipaddress.IPv4Address(value)
    private=('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16')
    require(any(address in ipaddress.IPv4Network(net) for net in private),'게스트 방은 사설 IPv4 전용입니다.')
    for line in capture('ip','-4','-o','address','show','scope','global').splitlines():
        match=re.search(r'\binet '+re.escape(value)+r'/([0-9]+)\b',line)
        if match and 1<=int(match[1])<=30:
            return value+'/'+str(max(24,int(match[1])))
    raise Stop('서버에 할당된 내부망 주소와 접두사를 확인하세요. '+value)
def guest_ok():
    ip=guest.split('/')[0]
    probe=subprocess.run([*flags,'--noproxy','*','--fail','-H','Origin: http://'+ip,
        '-H','X-Ridge-Game: 3','-H','Content-Type: application/json','--data','{"op":"who"}',
        'http://'+ip+':19419/golf/api/guest'],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    return probe.returncode==0 and re.fullmatch(rb'\{"user":null,"now":\d+\}',probe.stdout)
def health(ssl=True):
    url=tls+'/golf/api/club' if ssl else 'http://127.0.0.1:19418/golf/api/club'
    opts=['--connect-to',host+':443:127.0.0.1:443'] if ssl else ['-H','X-Ridge-Address: 127.0.0.1']
    probe=subprocess.run([*flags,'--noproxy','*',*opts,'--fail','-H','Host: '+host,'-H','Origin: '+tls,
         '-H','X-Ridge-Game: 3','-H','Content-Type: application/json','--data','{"op":"who"}',url],
        stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    if probe.returncode or not re.fullmatch(rb'\{"user":null,"now":\d+\}',probe.stdout):return False
    url=tls+'/golf/member' if ssl else 'http://127.0.0.1:19418/golf/member'
    form=subprocess.run([*flags,'--noproxy','*',*opts,'--fail','-H','Host: '+host,url],
        stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    return form.returncode==0 and b'action="/golf/member" method="post"' in form.stdout and b'data-op="login"' in form.stdout
def test_api(ssl=True):
    for attempt in range(40):
        if health(ssl):return
        time.sleep(.45)
    raise Stop('게임룸 시작 실패. sudo journalctl -u alpine-ridge -n 20 --no-pager 로 확인하세요.')
def message(root):
    log('GOLF INSTALL OK - etourgolf 4.3 | HTTP + HTTPS %d/%d | API OK' % (count,count))
    base='https://etourgolf.com/' if domain else tls+'/golf/'
    if domain:
        log('DOMAIN OK - etourgolf.com + www | local HTTPS, routes and API verified')
        log('기존 IP 주소    '+tls+'/golf/')
    log('게임과 초대    '+base)
    log('간편 로그인     '+base+'member')
    log('회원 가입       '+base+'member?view=signup')
    log('게임룸         '+base+'?online&v=43')
    log('휴대폰 연결 점검 '+base+'check.html?v=43')
    log('서버 상태       '+base+'status')
    log('자체 서버 로그인과 인증서 자동 갱신이 준비됐습니다.')
    log('모바일에서는 이전 탭을 닫고 로그인 주소를 Chrome 또는 Safari의 새 탭에서 여세요.')
    log('외부 접속은 휴대폰 Wi-Fi를 끄고 위 HTTPS 주소로 확인하세요. 인증서 경고 시 로그인하지 마세요.')
    log('공유기 포트 전달  TCP 80 → 80 (인증서 갱신), TCP 443 → 443 (게임룸)')
    route=capture('ip','-4','route','get',host) if quiet('ip','-4','route','get',host) else ''
    local=re.search(r'\bsrc ([0-9.]+)',route)
    internal=guest.split('/')[0] if guest else local[1] if local else ''
    if internal and internal in addresses() and any(ipaddress.IPv4Address(internal) in ipaddress.IPv4Network(network)
            for network in ('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16')):
        log('내부망 게임     http://'+internal+'/golf/')
    if guest:
        log('LAN GUEST OK   http://'+guest.split('/')[0]+'/golf/?guest')
        log('내부 게스트 전용 TCP 19419는 외부에 포트 전달하지 마세요.')
    if quiet('sh','-c','command -v ufw') and 'Status: active' in capture('env','LC_ALL=C','ufw','status'):
        log('UFW 사용 중입니다. 외부 접속이 안 되면 sudo ufw status 에서 TCP 443도 확인하세요.')
    log('계정 백업은 /var/lib/alpine-ridge 폴더의 DB와 키를 반드시 함께 보관하세요.')
def consent():
    # Require the operator to review the live CA subscriber agreement locally.
    directory=capture(*flags,'-f','--proto','=https',account)
    match=re.search(r'"termsOfService"\s*:\s*"(https://letsencrypt\.org/documents/[a-zA-Z0-9._-]+\.pdf)"',directory)
    require(match and '"shortlived"' in directory,'Let’s Encrypt의 약관이나 IP 인증서 유형을 찾을 수 없습니다.')
    terms=(match[1]+'\n').encode()
    if read_if(etc/'terms-ok')==terms:return
    log('')
    log('Let’s Encrypt 무료 서버 인증서 신청 및 자동 갱신')
    log('공인 IP와 신청한 도메인은 공개 인증서 로그에 기록됩니다. 외부 TCP 80은 갱신 때도 필요합니다.')
    log('약관  '+match[1])
    log('인증서 신청자 약관을 읽고 동의하면 YES 를 입력하세요. 그 외에는 중지합니다.')
    try:
        with open('/dev/tty','r') as terminal:
            yes=terminal.readline().strip()
    except OSError:
        raise Stop('약관 동의가 필요합니다. 로그인한 서버 터미널에서 직접 실행하세요.')
    require(yes=='YES','동의하지 않아 인증서 신청과 게임 교체를 중단했습니다.')
    write(etc/'terms-ok',terms)
def check_challenge(root):
    last=Path(root)
    for item in ['.well-known','acme-challenge']:
        last=last/item
        folder(last)
    filename=os.urandom(16).hex()
    sample=os.urandom(32).hex().encode()
    token=last/filename
    with token.open('xb') as f:f.write(sample)
    try:
        token.chmod(0o644)
        require(http('/.well-known/acme-challenge/'+filename)==('200',hashlib.sha256(sample).digest()),
                'HTTP 인증 경로가 차단되어 있습니다. Nginx의 .well-known/acme-challenge 경로를 확인하세요.')
    finally:token.unlink()
def check_certificate():
    cert=etc/'acme/certificates/golf.crt'
    issuer=cert.parent/'golf.issuer.crt'
    require(quiet('openssl','x509','-noout','-checkend','3600','-in',cert) and
            quiet('openssl','verify','-purpose','sslserver','-verify_ip',host,'-untrusted',issuer,cert),
            'IP 인증서 유효성 또는 신뢰 체인 확인 실패')
    log(capture('openssl','x509','-noout','-enddate','-in',cert))
def certificate(root):
    check_challenge(root)
    consent()
    folder(etc/'acme',0o700,True)
    with (etc/'renew.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        cert=etc/'acme/certificates/golf.crt'
        if not (cert.exists() and quiet('openssl','x509','-noout','-checkend','172800','-in',cert)):
            cmd=[build/'lego','run','--path',etc/'acme','--server',account,'--accept-tos',
                '--key-type','ec384','--domains',host,'--cert.name','golf','--profile','shortlived',
                '--http','--http.webroot',root,'--no-random-sleep']
            mask=os.umask(0o022)
            try:
                env={'PATH':os.environ['PATH'],'HOME':'/root','LANG':'C.UTF-8'}
                r=subprocess.run(cmd,env=env,timeout=330)
            finally:os.umask(mask)
            require(r.returncode==0,'인증서 발급 실패. 공인 IP, 외부 TCP 80 포트 전달, 서버 시각을 확인하세요.')
        check_certificate()
        if domain:domain_certificate(root)
def stage_runtime():
    # Versioned, immutable private executable bundle. Never overwrite a
    # modified release. Installing an existing version verifies every file.
    expected={'node':Path(work,'node'),'lego':Path(work,'lego'),'etour.html':Path(work,'etour.html'),
              'club.mjs':pack/'club.mjs','base.sql':pack/'base.sql','renew.sh':pack/'renew.sh'}
    exists=os.path.lexists(build)
    folder(build)
    if not exists:
        for item,source in expected.items():
            run('install','-m','0755' if item in ['node','lego','renew.sh'] else '0644',source,build/item)
    require(set(expected)=={x.name for x in build.iterdir()},'게임 서버 프로그램 폴더가 손상되었습니다.')
    for item,source in expected.items():
        require_owned(build/item)
        require((build/item).is_file() and (build/item).stat().st_nlink==1 and quiet('cmp','-s',source,build/item),
                '서버 프로그램이 배포된 파일과 다릅니다. '+item)
    require(capture(build/'node','--version')=='v24.24.0','Node.js 실행 버전 확인 실패')
    run(build/'lego','--version')
def user():
    try:
        u=pwd.getpwnam(name)
    except KeyError:
        require(not os.path.lexists(state),'기존 계정 저장소의 관리자 계정이 없습니다.')
        run('useradd','--system','--user-group','--shell','/usr/sbin/nologin','--home-dir',state,'--no-create-home',name)
        u=pwd.getpwnam(name)
    require(u.pw_uid!=0 and u.pw_gid!=0 and u.pw_dir==str(state) and u.pw_shell=='/usr/sbin/nologin' and
        grp.getgrgid(u.pw_gid).gr_name==name and not grp.getgrgid(u.pw_gid).gr_mem and
        set(os.getgrouplist(name,u.pw_gid))=={u.pw_gid},'서비스 계정 이름이 이미 사용 중입니다.')
    require_owned(state.parent)
    if not os.path.lexists(state):
        state.mkdir(0o700)
        os.chown(state,u.pw_uid,u.pw_gid)
    s=state.lstat()
    require(stat.S_ISDIR(s.st_mode) and state.resolve()==state and s.st_uid==u.pw_uid and s.st_gid==u.pw_gid and
            not s.st_mode&0o077,'계정 저장소 소유자 또는 권한이 다릅니다.')
def preflight(root):
    global previous,guest
    for p in [service,config.parent]:
        require_owned(p)
    for p in (app,etc):
        if os.path.lexists(p):
            require_owned(p)
            require(p.is_dir(),'게임 프로그램 경로가 사용 중입니다.')
    previous=None
    if os.path.lexists(current):
        require(current.is_symlink() and Path(os.readlink(current)).parent==app and
                re.fullmatch('release-[a-f0-9]{20}',Path(os.readlink(current)).name),'서버 경로가 변경됐습니다.')
        previous=Path(os.readlink(current))
        require_owned(previous)
    for n in (timer,unit):
        active[n]=quiet('systemctl','is-active','--quiet',n)
        enabled[n]=quiet('systemctl','is-enabled','--quiet',n)
    if os.path.lexists(etc):
        require_owned(etc,0o077)
        if (etc/'server.env').exists():
            require(read_if(etc/'server.env')==environment(root),'설치된 공인 주소 또는 웹 루트가 다릅니다. 보존 후 중단했습니다.')
    # Protect any already installed v4 configuration, including operator edits.
    old={}
    if os.path.lexists(manifest):
        for line in read_if(manifest).decode('utf8').splitlines():
            k,digest=line.split(' ',1)
            old[k]=digest
    guest=guest_interface()
    if domain:preflight_domain(root,old)
    if guest:
        in_use=quiet('sh','-c',"ss -Hltn 'sport = :19419' | grep -q .")
        require(not in_use or previous and active[unit] and b'Environment=GOLF_LAN=' in (read_if(service/unit) or b''),
                '게스트용 포트 19419가 이미 사용 중입니다.')
    for f,b in components(root).items():
        original=read_if(f)
        if original is not None:
            require(original==b or old.get(str(f))==hashlib.sha256(original).hexdigest(),
                    '직접 변경된 설정을 보존합니다. '+str(f))
    require(not quiet('sh','-c',"ss -Hltn 'sport = :443' | grep -q .") or bool(previous and config.is_file()),
            'TCP 443에서 이미 다른 서비스가 실행 중입니다. 기존 설정을 보존하고 중지했습니다.')
    require(not quiet('sh','-c',"ss -Hltn 'sport = :19418' | grep -q .") or bool(previous and active[unit]),
            '로컬 게임용 포트가 사용 중입니다.')
    require(not quiet('systemctl','is-active','--quiet','alpine-ridge-renew.service'),'인증서 갱신 중입니다. 갱신 후 다시 실행하세요.')
def environment(root):
    return ('GOLF_IP='+host+'\nGOLF_ROOT='+root+'\n').encode()
def components(root):
    template=(pack/'nginx.tmpl').read_text()
    nginx=template.replace('@IP@',host).replace('@ROOT@',root)
    files={config:nginx.encode(),etc/'server.env':environment(root)}
    for n in (unit,timer,'alpine-ridge-renew.service'):
        files[service/n]=(pack/n).read_bytes()
    if guest:
        files[service/unit]=files[service/unit].replace(b'[Service]\n',('[Service]\nEnvironment=GOLF_LAN='+guest+'\n').encode())
    if domain:
        files[domain_config]=domain_conf(root)
        for label in (unit,'alpine-ridge-renew.service'):
            files[service/label]=files[service/label].replace(b'[Service]\n',b'[Service]\nEnvironment=GOLF_DOMAIN=etourgolf.com\n')
    return files
def setup(root):
    global started
    log('[4/6] 자체 서버 설치, IP 인증서 확인, 갱신 예약')
    preflight(root)
    folder(app)
    folder(etc,0o700,True)
    stage_runtime()
    user()
    # Run the actual service as its unprivileged account on a synthetic,
    # in-memory DB before any service switch, using no sockets or secrets.
    u=pwd.getpwnam(name)
    log('임시 DB에서 회원 가입, 간편 로그인, 4명 입장, 경기 시작과 샷 동기화 점검')
    try:
        verify=subprocess.run([build/'node',build/'club.mjs','--self-test'],cwd=build,
            user=u.pw_uid,group=u.pw_gid,extra_groups=[],timeout=90,
            env={'PATH':'/usr/bin:/bin','LANG':'C.UTF-8'},stdin=subprocess.DEVNULL)
        require(verify.returncode==0,'게임룸 자체 시험 실패. 기존 서비스는 그대로입니다.')
    except subprocess.TimeoutExpired:
        raise Stop('게임룸 자체 시험 시간 초과. 기존 서비스는 그대로입니다.')
    certificate(root)
    files=components(root)
    if domain and not os.path.lexists(domain_config):check_nginx_domain_free()
    started=True
    if previous!=build:
        switch(build)
    for f,b in files.items():
        tracked(f,b,0o600 if f.parent==etc else 0o644)
    run('nginx','-t')
    run('systemctl','daemon-reload')
    run('systemctl','enable',unit,timer)
    run('systemctl','restart' if previous!=build or changed else 'start',unit)
    test_api(False)
    if guest:require(guest_ok(),'내부 게스트 연결 실패. 서버의 내부 주소와 TCP 19419를 확인하세요.')
    run('systemctl','reload','nginx')
    test_api()
    for attempt in range(12):
        result=subprocess.run([*flags,'--noproxy','*','-f','--connect-to',host+':443:127.0.0.1:443',tls+'/golf/status'],
                              stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
        if result.returncode==0 and result.stdout==b'{"game":"alpine-ridge","network":"lan","version":"4.3"}':break
        time.sleep(.35)
    else:raise Stop('HTTPS 게임룸 상태 확인 실패')
    run('systemctl','restart' if changed else 'start',timer)
    require(quiet('systemctl','is-active','--quiet',timer) and quiet('systemctl','is-enabled','--quiet',unit),
           '게임 서비스 자동 시작이나 인증서 갱신 등록을 확인할 수 없습니다.')
    info=''.join(str(f)+' '+hashlib.sha256(b).hexdigest()+'\n' for f,b in files.items())
    tracked(manifest,info.encode(),0o600)
def recover():
    if not started:return
    log('기존 Nginx 및 게임 서버 설정 복원 중')
    ok=True
    for n in (timer,unit):
        quiet('systemctl','stop',n)
        if not enabled[n]:quiet('systemctl','disable',n)
    if previous:
        switch(previous)
    elif current.is_symlink() and Path(os.readlink(current))==build:
        current.unlink()
    for p,old,mode in reversed(changed):
        if old is None:
            if p.is_file():p.unlink()
        else:write(p,old,mode)
    run('systemctl','daemon-reload')
    for n in (unit,timer):
        if enabled[n]:ok=quiet('systemctl','enable',n) and ok
        if active[n]:ok=quiet('systemctl','start',n) and ok
    run('nginx','-t')
    run('systemctl','reload','nginx')
    log('SERVICE ROLLBACK OK' if ok else '서비스 자동 재시작을 확인하세요.')
try:
    main()
except BaseException as e:
    try:recover()
    except BaseException as failure:log('설정 복원 확인 필요',str(failure))
    sys.exit('GOLF INSTALL STOP - '+str(e))

RIDGE_PY
(
#!/bin/sh
# Read-only. Checks our own Nginx and game, with no login, cookie or secret.
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH LC_ALL=C
[ "$#" -ge 1 ] || { echo 'sh golf-network.sh PUBLIC_IPV4 [LAN_IPV4]'; exit 2; }
case "$1${2:-}" in *[!0-9.]*) echo 'IPv4 주소를 확인하세요.'; exit 2;; esac
python3 -I -S - "$@" <<'PY'
import subprocess as sp,sys,ipaddress,os,re
host=str(ipaddress.IPv4Address(sys.argv[1]))
lan=str(ipaddress.IPv4Address(sys.argv[2])) if len(sys.argv)>2 else None
def run(*args):
    try:
        r=sp.run(args,capture_output=True,text=True,timeout=12,encoding='utf8',errors='replace')
        return r.returncode,r.stdout.strip()
    except (OSError,sp.TimeoutExpired):return -1,''
def ask(tgt,op,host=host):
    base='/' if host=='etourgolf.com' else '/golf/'
    uri='https://'+host
    args=['curl','-q','--silent','--connect-timeout','3','--max-time','6','--max-filesize','48000',
          '--noproxy','*','--connect-to',host+':443:'+tgt+':443','--proto','=https','-w','\n%{http_code}']
    if op=='who':args+=['-H','Origin: '+uri,'-H','X-Ridge-Game: 3','-H','Content-Type: application/json','-d','{"op":"who"}']
    rc,raw=run(*args,uri+base+('api/club' if op=='who' else 'member' if op=='member' else '?login&v=43'))
    if rc:return {7:'refused',28:'timeout',35:'tls_handshake',60:'certificate'}.get(rc,'curl_'+str(rc))
    page,_,status=raw.rpartition('\n')
    if status!='200':return 'http_'+status
    if op=='member':
        return 'ok' if 'data-op="login"' in page and 'action="'+base+'member" method="post"' in page else 'wrong_page'
    if op=='who':
        if re.fullmatch(r'\{"user":null,"now":\d+\}',page):return 'ok'
        return 'unexpected'
    if '<meta name="golf-server" content="'+uri+base+'">' not in page:return 'wrong_page'
    if all('id="'+tag+'"' in page for tag in ('accountButton','logoutButton','preAccount','preChange','preRoom')) and '<meta name="golf-version" content="4.3">' in page:return 'ok_login_4.3'
    return 'old_or_missing_buttons'
print('--- GOLF NET 4.3 ---')
for name in ('nginx','alpine-ridge','alpine-ridge-renew.timer'):
    value=run('systemctl','is-active',name)[1]
    print(name+'='+(value if value in ('active','inactive','failed','activating') else 'unknown'))
status,addrs=run('ip','-4','-o','addr','show','scope','global')
if not lan:
    # A one-address update keeps the same guest interface as the old
    # installation. Probe that interface, even on multi-NIC servers.
    match=re.search(r'^Environment=GOLF_LAN=([\d.]+)/\d+$',
                    run('systemctl','cat','alpine-ridge.service')[1],re.M)
    if match:
        try:lan=str(ipaddress.IPv4Address(match[1]))
        except ValueError:pass
if not lan:
    route=run('ip','-4','route','get',host)[1]
    m=re.search(r'\bsrc ([\d.]+)\b',route)
    if m:lan=m[1]
for label,tgt in [('local','127.0.0.1'),('lan',lan)]:
    if label=='lan' and (not lan or not re.search(r'\binet '+re.escape(lan)+r'/',addrs)):
        print('lan=ip_not_on_this_server');continue
    print(label+'_tls='+ask(tgt,'page'),label+'_api='+ask(tgt,'who'),label+'_member='+ask(tgt,'member'))
    if label=='lan' and any(ipaddress.IPv4Address(tgt) in ipaddress.IPv4Network(net) for net in ('10.0.0.0/8','172.16.0.0/12','192.168.0.0/16')):
        rc,body=run('curl','-q','-fsS','--noproxy','*','--max-time','4','--max-filesize','256',
            '-H','Origin: http://'+tgt,'-H','Content-Type: application/json','-H','X-Ridge-Game: 3','-d','{"op":"who"}',
            'http://'+tgt+':19419/golf/api/guest')
        print('lan_guest='+('ok' if not rc and re.fullmatch(r'\{"user":null,"now":\d+\}',body) else 'unavailable'))
if os.path.isfile('/etc/nginx/conf.d/etourgolf.conf'):
    print('domain_tls='+ask('127.0.0.1','page','etourgolf.com'),
        'domain_api='+ask('127.0.0.1','who','etourgolf.com'),
        'domain_member='+ask('127.0.0.1','member','etourgolf.com'))
rc,listener=run('ss','-Hltn','sport = :443')
print('https_listen='+('unknown' if rc else 'yes' if listener else 'no'))
ufw='not_installed'
if os.access('/usr/sbin/ufw',os.X_OK):
    rc,out=run('ufw','status')
    if rc:ufw='requires_sudo'
    elif 'Status: inactive' in out:ufw='off'
    else:
        state=re.search(r'^(?:443(?:/tcp)?|Nginx (?:Full|HTTPS))\s+(ALLOW|DENY|REJECT|LIMIT)(?: IN)?\s+Anywhere\s*$',out,re.M)
        ufw='active_'+(state[1].lower() if state else 'check_443')
print('ufw='+ufw)
print('--- END GOLF NET ---')
PY

) || echo "게임 설치 완료 · 네트워크 추가 확인은 건너뜁니다."
)
install_alpine_ridge "$@"
