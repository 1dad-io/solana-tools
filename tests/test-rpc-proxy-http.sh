#!/usr/bin/env bash
# run on Linux with native OpenResty using loopback and temporary files only
set -eu
command -v openresty >/dev/null || { echo 'requires OpenResty' >&2; exit 77; }
repo=$(cd "$(dirname "$0")/.." && pwd)
tool=${repo}/solana.sh
source "${repo}/modules/rpc-proxy.sh"
work=$(mktemp -d)
server=
cleanup(){
	if [ -n "${server}" ]; then kill "${server}" 2>/dev/null || :; wait "${server}" || :; fi
	rm -rf -- "${work}"
}
trap cleanup EXIT
mkdir "${work}/logs"
rpc_port=${TEST_RPC_PORT:-28899}
rpc_proxy_backend_port=$((rpc_port+10))
ssh_host=127.0.0.3
setup_ufw_ws=0
rpc_proxy_snapshot_rate=64k
rpc_proxy_snapshot_per_ip=1
rpc_proxy_snapshot_total=2
is_ip(){ [ "$1" = 127.0.0.3 ]; }
rpc_proxy_config '' | sed -e "s|/var/log/openresty/|${work}/logs/|" \
	-e 's/worker_processes auto/worker_processes 1/' \
	-e "s/listen ${rpc_port};/listen 127.0.0.1:${rpc_port};/" \
	-e '/^http {/a\
    include mock.conf;
' > "${work}/nginx.conf"
full=snapshot-123-Abc.tar.zst
inc=incremental-snapshot-123-456-Abc.tar.zst
dd if=/dev/zero of="${work}/${full}" bs=65536 count=8 status=none
ln "${work}/${full}" "${work}/${inc}"
cat > "${work}/mock.conf" <<MOCK
server {
    listen 127.0.0.1:${rpc_proxy_backend_port};
    root ${work};
    absolute_redirect off;
    location = / { return 200 'backend'; }
    location = /snapshot.tar.bz2 { return 303 /${full}; }
    location = /incremental-snapshot.tar.bz2 { return 303 /${inc}; }
}
MOCK
openresty -p "${work}/" -c nginx.conf -t
openresty -p "${work}/" -c nginx.conf -g 'daemon off;' &
server=$!
url=http://127.0.0.1:${rpc_port}
request(){ curl --noproxy '*' -sS -m 15 "$@"; }
for i in {1..50}; do
	kill -0 "${server}" || exit 1
	request "${url}/jag-snap/version" > "${work}/version" 2>/dev/null && break
	sleep .1
done
printf '%s\n' '{"name":"jag-snap","version":"1.1.0"}' | cmp - "${work}/version"
code(){ request -o /dev/null -w '%{http_code}' "$@"; }
post(){ code --interface "127.0.0.$1" -H 'Content-Type: application/json' -H 'X-Forwarded-For: 127.0.0.1' -d "$2" "${url}/"; }
n=10
for method in getSlot getVersion getGenesisHash getHighestSnapshotSlot; do
	[ "$(post "${n}" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"${method}\",\"params\":[]}")" = 200 ]
	n=$((n+1))
done
health='{"jsonrpc":"2.0","id":1,"method":"getHealth"}'
[ "$(post 20 "${health}")" = 403 ]
[ "$(post 21 "[${health}]")" = 400 ]
[ "$(post 22 '{')" = 400 ]
for i in {1..6}; do [ "$(post 3 "[${health}]")" = 200 ]; done
for i in {1..5}; do limited=$(post 23 "${health}"); done
[ "${limited}" = 429 ]
[ "$(code -d "${health}" "${url}/snapshot.tar.bz2")" = 405 ]
[ "$(code -I "${url}/bogus")" = 404 ]
for alias in snapshot incremental-snapshot; do
	[ "$(code -IL "${url}/${alias}.tar.bz2")" = 200 ]
	[ "$(code -L -r 0-7 "${url}/${alias}.tar.bz2?q=1")" = 206 ]
done
# hold two distinct sources open and verify both limits across archive types
request --interface 127.0.0.30 "${url}/${full}" -o "${work}/a" &
first=$!
request --interface 127.0.0.31 "${url}/${inc}" -o "${work}/b" &
second=$!
for i in {1..50}; do [ -s "${work}/a" ] && [ -s "${work}/b" ] && break; sleep .1; done
[ "$(code --interface 127.0.0.30 "${url}/${inc}?other")" = 429 ]
[ "$(code --interface 127.0.0.32 -r 0-1 "${url}/${full}")" = 429 ]
kill -0 "${first}" && kill -0 "${second}"
wait "${first}" && wait "${second}"
cmp "${work}/${full}" "${work}/a"
awk '$4==200 && $5==524288 && $6>=6 {ok=1} END {exit !ok}' "${work}/logs/solana-snapshots.log"
echo 'PASS: HTTP policy, rate limits, snapshot redirects, ranges, bandwidth and concurrency'
