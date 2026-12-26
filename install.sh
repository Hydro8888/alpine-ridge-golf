#!/bin/sh
# Alpine Ridge 18. Ubuntu + Nginx. Run: sudo sh install.sh [server-hostname]
# Downloads only the public game ZIP, verifies its SHA-256 and checks 22 files.
# Existing content, Nginx configuration and firewall rules are preserved.
# This function is invoked only after the full program has been received.
install_alpine_ridge() (
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH
unset CDPATH UNZIP UNZIPOPT ZIPINFO ZIPINFOOPT
umask 077
vhost=${1:-localhost}
case "$vhost" in *[!a-zA-Z0-9.-]*|''|.*|-*) printf 'Provide a plain IPv4 address or hostname.\n' >&2; exit 1 ;; esac
url='https://raw.githubusercontent.com/Hydro8888/alpine-ridge-golf/1589e4fb77c223b5841087ed3c34051a816a5de8/golf.zip'
archive_sha='3c3949ab27a9c31fa6aa955544e47c03b7e97a6b782b5f1560f42a4c2a0adc1a'
die() { printf '%s\n' "GOLF INSTALL STOP - $*" >&2; exit 1; }
if [ "$(id -u)" != 0 ]; then die "관리자 권한이 필요합니다. sudo sh install.sh"; fi
for program in curl sha256sum unzip mktemp chmod find cmp mv; do
    command -v "$program" >/dev/null 2>&1 || die "missing program: $program"
done
work=$(mktemp -d /tmp/alpine-ridge-install.XXXXXXXXXX) || die "temporary directory"
probe=
stage=
clean() {
    # Only disposable paths created by this invocation. Never remove the live site.
    case "$probe" in /var/www/html/golf-check-*|/usr/share/nginx/html/golf-check-*) rm -f -- "$probe" ;; esac
    case "$stage" in /var/www/html/.golf-stage-*|/usr/share/nginx/html/.golf-stage-*) rm -rf -- "$stage" ;; esac
    case "$work" in /tmp/alpine-ridge-install.*) rm -rf -- "$work" ;; esac
}
trap clean EXIT
trap 'exit 1' HUP INT TERM
http() {
    # Tests are loopback-only. Do not follow local redirects or send credentials.
    curl -q --noproxy '*' --silent --show-error --connect-timeout 3 --max-time 12 \
        --max-filesize 12582912 -H "Host: $vhost" -H 'Accept-Encoding: identity' \
        -o "$2" --write-out '%{http_code}' "http://127.0.0.1$1"
}
echo '[1/4] GitHub에서 게임 다운로드 및 무결성 검사'
curl -q --fail --silent --show-error --location --max-redirs 3 --retry 2 \
    --proto '=https' --proto-redir '=https' --connect-timeout 12 --max-time 150 \
    --max-filesize 8388608 --output "$work/game.zip" "$url" || die 'GitHub download failed'
printf '%s  %s\n' "$archive_sha" "$work/game.zip" | sha256sum --check --status - || die 'ZIP checksum mismatch. Download the installer again.'
unzip -qq "$work/game.zip" -d "$work/reference" || die 'cannot extract ZIP'
ref=$work/reference/golf
[ -s "$ref/index.html" ] && [ -d "$ref/assets" ] || die 'missing index or assets'
(cd "$ref" && find . -type f -print) > "$work/files"
[ "$(wc -l < "$work/files")" -eq 22 ] || die 'unexpected file count'
verify() {
    count=0
    while IFS= read -r item; do
        asset=${item#./}
        route=/golf/$asset
        if [ "$asset" = index.html ]; then route=/golf/; fi
        status=$(http "$route" "$work/fetched") || return 1
        if [ "$status" != 200 ] || ! cmp -s "$ref/$asset" "$work/fetched"; then
            echo "VERIFY FAILED $route HTTP $status" >&2
            return 1
        fi
        count=$((count+1))
    done < "$work/files"
    [ "$count" -eq 22 ]
}
done_message() {
    echo 'GOLF INSTALL OK - local HTTP 200, 22/22 files verified'
    printf 'Game  http://%s/golf/\n' "$vhost"
    echo '외부 연결은 휴대전화 데이터 등 다른 네트워크에서 확인하세요.'
}
echo '[2/4] 현재 Nginx 웹 폴더 확인'
home=$(http / "$work/home") || die 'Nginx is not reachable on 127.0.0.1:80'
[ "$home" = 200 ] || die "unexpected homepage HTTP $home"
existing=$(http /golf/ "$work/current") || die 'cannot check /golf/'
if [ "$existing" = 200 ]; then
    if cmp -s "$ref/index.html" "$work/current" && verify; then
        echo '이미 같은 버전이 설치되어 있습니다. 변경 없음.'
        done_message
        exit 0
    fi
    die '기존 /golf/ 페이지가 있어 설치하지 않았습니다.'
fi
[ "$existing" = 404 ] || die "/golf/ HTTP $existing. No files replaced."
root=
for candidate in /var/www/html /usr/share/nginx/html; do
    [ -d "$candidate" ] && [ ! -L "$candidate" ] || continue
    probe=$(mktemp "$candidate/golf-check-XXXXXXXXXXXXXXXX.txt") || continue
    printf '%s\n' "${probe##*/}" > "$probe"
    chmod 0644 "$probe"
    response=$(http "/${probe##*/}" "$work/answer") || response=000
    if [ "$response" = 200 ] && cmp -s "$probe" "$work/answer"; then root=$candidate; fi
    rm -f -- "$probe"
    probe=
    [ -z "$root" ] || break
done
[ -n "$root" ] || die '현재 사용 중인 기본 웹 폴더를 확인할 수 없습니다. Nginx 설정은 그대로입니다.'
destination="$root/golf"
[ ! -e "$destination" ] && [ ! -L "$destination" ] || die '기존 golf 폴더 또는 링크가 있어 중단했습니다.'
printf '[3/4] 새 폴더 설치 %s\n' "$destination"
stage=$(mktemp -d "$root/.golf-stage-XXXXXXXXXXXXXXXX")
cp -R "$ref" "$stage/golf"
find "$stage/golf" -type d -exec chmod 0755 {} +
find "$stage/golf" -type f -exec chmod 0644 {} +
# Publish in a single, same-filesystem move. Do not replace even an empty directory.
mv --no-clobber --no-target-directory "$stage/golf" "$destination" || die 'cannot publish'
[ ! -e "$stage/golf" ] || die 'destination appeared during installation. No override.'
rmdir "$stage"
stage=
echo '[4/4] 실제 Nginx 응답과 게임 원본 비교'
verify || die '설치 폴더는 유지했습니다. 위 HTTP 오류를 알려 주세요.'
after=$(http / "$work/after") || die 'homepage recheck failed'
[ "$after" = 200 ] && cmp -s "$work/home" "$work/after" || die '홈페이지 응답이 달라졌습니다. 기존 페이지와 설정은 수정하지 않았습니다.'
done_message
exit 0
)
install_alpine_ridge "$@"
