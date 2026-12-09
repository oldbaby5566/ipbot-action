#!/usr/bin/env bash
set -euo pipefail

incoming=${1:?missing upload directory}
version=${2:?missing release version}
[[ "$incoming" =~ ^/tmp/ipbot-web[.][A-Za-z0-9]+$ ]]
[[ "$version" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]]

root=/opt/one-ip/web
nginx=/etc/nginx/conf.d/ipbot.net.conf
mkdir -p "$root/deployments"
exec 9>"$root/.deploy.lock"
flock 9

release=
image="ipbot-web:$version"
previous=$(readlink -f "$root/current" 2>/dev/null || true)
started=0
changed_nginx=0

as_root() {
    if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo -n "$@"; fi
}

compose() {
    WEB_IMAGE=$2 docker compose -p ipbot-web -f "$1/compose.yml" "${@:3}"
}

cleanup() {
    local status=$?
    trap - EXIT
    if [ "$status" -ne 0 ]; then
        if [ "$started" -eq 1 ]; then
            compose "$release" "$image" logs --no-color --tail 100 web >&2 || true
            if [ -f "$previous/image" ]; then
                compose "$previous" "$(cat "$previous/image")" up -d --pull never web || true
            else
                compose "$release" "$image" rm --stop --force web || true
            fi
        fi
        if [ "$changed_nginx" -eq 1 ]; then
            if [ -f "$incoming/nginx.previous.conf" ]; then
                as_root install -m 644 "$incoming/nginx.previous.conf" "$nginx" || true
            else
                as_root rm -f "$nginx" || true
            fi
            { as_root nginx -t && as_root systemctl reload nginx; } || true
        fi
    fi
    rm -f -- "$root/current.next"
    rm -rf -- "$incoming"
    exit "$status"
}
trap cleanup EXIT

(cd "$incoming" && sha256sum --check --strict checksums.txt)
docker load --input "$incoming/web-image.tar.gz"
digest=$(docker image inspect --format '{{.Id}}' "$image")
release=$(mktemp -d "$root/deployments/$version.XXXXXXXX")
install -m 644 "$incoming/compose.yml" "$incoming/nginx.conf" "$release/"
printf '%s\n' "$digest" > "$release/image"
image="$digest"
started=1
compose "$release" "$image" up -d --pull never web

ready=0
for attempt in {1..20}; do
    if [ "$(curl -fsS --max-time 3 http://127.0.0.1:27529/one-web-revision.txt)" = "$version" ] \
        && curl -fsS --max-time 5 http://127.0.0.1:27529/app-version.json >/dev/null; then
        ready=1
        break
    fi
    sleep 2
done
[ "$ready" -eq 1 ] || { echo "Web readiness check failed for $version" >&2; exit 1; }

if ! cmp -s "$release/nginx.conf" "$nginx"; then
    if [ -f "$nginx" ]; then cp "$nginx" "$incoming/nginx.previous.conf"; fi
    changed_nginx=1
    as_root install -m 644 "$release/nginx.conf" "$nginx"
    as_root nginx -t
    as_root systemctl reload nginx
fi
ln -s "deployments/${release##*/}" "$root/current.next"
mv -Tf "$root/current.next" "$root/current"
