#!/bin/sh
# Alpine Ridge 18 v3.0 - Ubuntu / Nginx
# Usage: sudo sh install.sh [server-hostname]
# This is invoked only after the complete installer has been received.
install_alpine_ridge() (
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH
unset CDPATH UNZIP UNZIPOPT ZIPINFO ZIPINFOOPT
umask 077
vhost=${1:-localhost}
case "$vhost" in *[!a-zA-Z0-9.-]*|''|.*|-*) printf 'Provide an IPv4 address or hostname.\n' >&2; exit 1 ;; esac
url='https://raw.githubusercontent.com/Hydro8888/alpine-ridge-golf/e9d35a7b40ec2110937150e13c584e5c9d26d718/golf.zip'
archive_sha='566bf85e7a29e8924f917a24f3497d2ef0172550ecfc105b4d60ec5474ae2380'
die() { printf '%s\n' "GOLF INSTALL STOP - $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die '관리자 권한이 필요합니다. sudo sh install.sh'
for tool in curl sha256sum unzip python3 mktemp cp chmod; do
    command -v "$tool" >/dev/null 2>&1 || die "필수 프로그램을 찾을 수 없습니다. $tool"
done
work=$(mktemp -d /tmp/alpine-ridge-install.XXXXXXXXXX) || die 'temporary directory'
clean() {
    case "$work" in /tmp/alpine-ridge-install.*) rm -rf -- "$work" ;; esac
}
trap clean EXIT
trap 'exit 1' HUP INT TERM
echo '[1/4] GitHub에서 공개 게임 다운로드 및 SHA-256 검사'
curl -q --fail --silent --show-error --location --max-redirs 3 --retry 2 \
    --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 360 \
    --max-filesize 41943040 --output "$work/game.zip" "$url" || die 'GitHub download failed'
printf '%s  %s\n' "$archive_sha" "$work/game.zip" | sha256sum --check --status - || die 'ZIP checksum mismatch'
unzip -qq "$work/game.zip" -d "$work/reference" || die 'cannot extract ZIP'
# Only modules supplied by Ubuntu python3-minimal are required.
python3 -I -S - "$work" "$vhost" <<'RIDGE_PY'
import fcntl, hashlib, os, signal, stat, subprocess, sys
work, host = sys.argv[1:]
ref = work + '/reference/golf'
count = 65
# Complete stock directory fingerprints, file counts and HTML digests.
prior = {
    '3a39461c007a2595e14fe0f1621d986698bd8694bd238d5b25a9aaf1df2dc0a4':
        ('1',22,bytes.fromhex('afe2fccde5ac3c66228bef36e969c74ae00630a3b233a903febc571eb4013ed5')),
    '3d059663cd61124de6fb7e3117a1a37e453831e9e787a30c2d4099552bf7d6ba':
        ('2',40,bytes.fromhex('bf6a67bbb9563a6c527eaad936b019561168473d09fdde43881b235cb59c75da'))
}
class Stop(Exception):
    pass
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
    tree = hashlib.sha256()
    for name, value in sorted(files.items()):
        tree.update(os.fsencode(name) + b'\0' + value)
    return tree.hexdigest(), {k: v for k, v in files.items() if v}
def http(path):
    # Loopback only. Ignore proxies, curl config files and HTTP redirects.
    r = subprocess.run(['curl','-q','--noproxy','*','-sS','--max-filesize','12582912',
        '--connect-timeout','3','--max-time','15','-H','Host: '+host,
        '-H','Accept-Encoding: identity','-o',work+'/reply','-w','%{http_code}',
        'http://127.0.0.1'+path], stdout=subprocess.PIPE)
    require(r.returncode == 0,'Nginx 127.0.0.1:80 응답 확인 실패')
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
def check_site(files, homepage):
    for name, wanted in sorted(files.items()):
        route='/golf/'+('' if name=='index.html' else name)
        code, actual = http(route)
        require((code,actual)==('200',wanted),'Nginx 검증 실패 '+route+' HTTP '+code)
    require(http('/')==homepage, '기본 홈페이지 응답이 달라졌습니다.')
def message():
    log('GOLF INSTALL OK - Alpine Ridge 3.0, local HTTP 200, %d/%d files verified' % (count,count))
    log('Game  http://'+host+'/golf/')
    log('HTTPS  https://hydro8888.github.io/alpine-ridge-golf/')
    log('온라인 게임룸  https://alpine-ridge-golf.james8888888.chatgpt.site/')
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
    new, files = fingerprint(ref)
    require(len(files)==count and 'index.html' in files,'배포본 파일 구성이 잘못되었습니다.')
    allowed = set(files) | {'assets/index-B6qVwHqf.css','assets/index-CHDWDr8o.js',
                           'assets/index-Cjb0GRs-.js','assets/index-PEQ1UFz6.css'}
    for name in files:
        parent = os.path.dirname(name)
        while parent:
            allowed.add(parent+'/')
            parent = os.path.dirname(parent)
    def inspect(path):
        return fingerprint(path, allowed)
    log('[2/4] 현재 웹 폴더와 기존 게임 검사')
    root = locate()
    lock = os.open(root,os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW)
    fcntl.flock(lock,fcntl.LOCK_EX | fcntl.LOCK_NB)
    homepage = http('/')
    require(homepage[0]=='200','기본 홈페이지 HTTP '+homepage[0])
    dest=root+'/golf'
    seen = http('/golf/')
    upgrade=os.path.lexists(dest)
    if upgrade:
        require(seen[0]=='200' and seen[1] in {files['index.html']} | {v[2] for v in prior.values()},
                '기존 /golf/ 페이지가 다릅니다. 그대로 두고 중단했습니다.')
        current, oldfiles=inspect(dest)
        if current==new:
            check_site(files, homepage)
            log('같은 버전이 이미 설치되어 있습니다. 변경 없음.')
            return message()
        require(current in prior and len(oldfiles)==prior[current][1] and seen[1]==prior[current][2],
            '기존 /golf/가 배포된 1.0 또는 2.0 원본과 다릅니다. 기존 파일을 보존하고 중단했습니다.')
        check_site(oldfiles,homepage)
    else:
        require(seen[0]=='404','기존 /golf/ 응답이 있습니다. 설치하지 않았습니다.')
    log('[3/4]', '기존 '+prior[current][0]+'.0 백업 후 새 버전으로 교체' if upgrade else '신규 설치',dest)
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
            log('[4/4] Nginx에서 게임 파일 전체와 홈페이지 재확인')
            require(inspect(dest)[0]==new,'게시한 새 버전 확인 실패')
            check_site(files,homepage)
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
        message()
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
try:
    main()
except (OSError,Stop,subprocess.SubprocessError) as e:
    sys.exit('GOLF INSTALL STOP - '+str(e))
RIDGE_PY
)
install_alpine_ridge "$@"
