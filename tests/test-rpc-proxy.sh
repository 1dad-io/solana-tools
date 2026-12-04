#!/usr/bin/env bash
set -e
repo=$(cd "$(dirname "$0")/.." && pwd)
tool=${repo}/solana.sh
source "${repo}/modules/rpc-proxy.sh"
work=$(mktemp -d)
trap 'rm -rf -- "${work}"' EXIT
sed -n '/^is_ip() /p;/^is_cidr(){/,/^}/p;/^fd_enabled(){/p' "${tool}" > "${work}/functions"
source "${work}/functions"
error(){ exit 1; }
get_wanip(){ echo 192.0.2.10; }
rpc_port=8899
rpc_proxy=1
proxy_private_rpc=0
setup_ufw_rpc=
setup_ufw_ws=0
rpc_proxy_check
for setting in 0 '192.0.2.3' '192.0.2.0/24'; do
	if (setup_ufw_rpc=${setting}; rpc_proxy_check); then exit 1; fi
done
if (unset setup_ufw_rpc; rpc_proxy_check); then exit 1; fi
if (TAG_FD=active_release; rpc_proxy_check); then exit 1; fi
if (proxy_private_rpc=1; rpc_proxy_check); then exit 1; fi
if (proxy_private_rpc=; rpc_proxy_check); then exit 1; fi
if (rpc_proxy_backend_port=8900; rpc_proxy_check); then exit 1; fi
if is_ip 0 || is_cidr 0; then exit 1; fi
is_ip 192.0.2.10
is_cidr 192.0.2.0/24
rpc_proxy_args --ledger /mnt/data --rpc-bind-address=0.0.0.0 --rpc-port 8899 --private-rpc --no-port-check
[ "${proxy_args[*]}" = '--ledger /mnt/data --no-port-check --rpc-bind-address 127.0.0.1 --rpc-port 18899 --public-rpc-address 192.0.2.10:8899' ]
if (rpc_proxy_args --rpc-port 8888 --no-port-check); then exit 1; fi
if (rpc_proxy_args --rpc-port 8899); then exit 1; fi
ssh_host=192.0.2.11
config=$(rpc_proxy_config)
[[ ${config} == *'listen 8899;'* && ${config} == *'listen 127.0.0.1:8900;'* && ${config} == *'192.0.2.11 1;'* && ${config} != *@GENERATION@* ]]
[[ ${config} == *'limit_rate 64m;'* && ${config} == *'limit_conn snapshot_ip 2;'* && ${config} == *'limit_conn snapshot_total 8;'* ]]
config=$(setup_ufw_ws=192.0.2.0/24,198.51.100.1 rpc_proxy_config)
[[ ${config} == *'allow 192.0.2.0/24; allow 198.51.100.1; deny all;'* ]]
config=$(setup_ufw_ws= rpc_proxy_config)
[[ ${config} == *'listen 8900;'* && ${config} == *'allow all;'* ]]
config=$(rpc_proxy_config stage)
[[ ${config} == *'listen 127.0.0.1:18899;'* && ${config} == *'http://127.0.0.1:8899/'* ]]
if (setup_ufw_ws='0/garbage'; rpc_proxy_config); then exit 1; fi
echo 'PASS: activation, IP-list semantics, RPC arguments, peer trust, WS policy and staged listeners'

# validate the marker contract against a private copy of the skeleton
(
	source_conf=${repo}/etc/openresty/rpc-proxy.conf
	tool=${work}/fixture/solana.sh
	conf=${tool%/*}/etc/openresty/rpc-proxy.conf
	mkdir -p "${conf%/*}"
	cp "${source_conf}" "${conf}"
	expected=$(rpc_proxy_config stage)
	sed 's/listen 8899;/listen 7777;/;s/18899/17777/g;s/64m;/1m;/' "${source_conf}" > "${conf}"
	[ "$(rpc_proxy_config stage)" = "${expected}" ]
	for marker in $(sed -n 's/.*# rpc_proxy://p' "${source_conf}"); do
		sed "s/# rpc_proxy:${marker}\$//" "${source_conf}" > "${conf}"
		if rpc_proxy_config > "${work}/candidate" 2> "${work}/error"; then exit 1; fi
		[ ! -s "${work}/candidate" ]
		grep -Fq "marker for ${marker}" "${work}/error"
	done
	cp "${source_conf}" "${conf}"
	echo '# rpc_proxy:peer' >> "${conf}"
	if rpc_proxy_config stage > "${work}/candidate" 2> "${work}/error"; then exit 1; fi
	[ ! -s "${work}/candidate" ]
	grep -Fq 'marker for peer' "${work}/error"
)
echo 'PASS: edited defaults render correctly and missing or duplicate markers reject the candidate'

# run the existing validator entry point with a recording executable
sed -n '/^validator(){/,/^}/p' "${tool}" > "${work}/validator"
source "${work}/validator"
for fn in is_linux is_virt log ok mklog pid_lock pid_unlock watchdog sys_tuner pubkey info; do
	eval "$fn(){ :; }"
done
jito_enabled(){ return 1; }
rakurai_enabled(){ return 1; }
implode(){ local delim=$1; shift; local IFS=$delim; echo "$*"; }
xargs(){ cat >/dev/null; }
dirs=()
cpu_gov=disabled
snapshot_interval_slots=0
full_snapshot_interval_slots=0
validator=/bin/echo
flags=(--ledger /ledger --rpc-port 8899 --rpc-bind-address 0.0.0.0 --no-port-check)
proxy_load(){ exit 91; }
rpc_proxy_ready(){ exit 92; }
for mode in unset 0; do
	if [ "${mode}" = unset ]; then unset rpc_proxy; else rpc_proxy=0; fi
	for setup_ufw_rpc in '' 0 192.0.2.0/24; do
		for private_rpc in '' 1; do
			expected="${flags[*]}${private_rpc:+ --private-rpc}"
			[ "$(validator "${flags[@]}")" = "${expected}" ]
		done
	done
done
proxy_load(){ rpc_proxy_check; }
rpc_proxy_ready(){ :; }
rpc_proxy=1
setup_ufw_rpc=
[ "$(validator "${flags[@]}")" = '--ledger /ledger --no-port-check --rpc-bind-address 127.0.0.1 --rpc-port 18899 --public-rpc-address 192.0.2.10:8899' ]
echo 'PASS: disabled and enabled Agave startup through validator()'

# exercise bind and reload rollback against an isolated active proxy
(
	dest=${work}/rpc-proxy.conf
	dropin=${work}/solana-rpc.conf
	sed -e "s|/etc/openresty/rpc-proxy.conf|${dest}|g" \
		-e "s|/etc/systemd/system/openresty.service.d/solana-rpc.conf|${dropin}|g" \
		"${repo}/modules/rpc-proxy.sh" > "${work}/proxy"
	source "${work}/proxy"
	sed -n '/^bind(){/,/^}/p' "${repo}/solana.sh" > "${work}/bind"
	source "${work}/bind"
	tool=${work}/repo/solana.sh
	mkdir -p "${tool%/*}/etc/ssh" "${tool%/*}${dropin%/*}"
	touch "${tool%/*}/etc/ssh/sshd_config" "${tool%/*}${dropin}" "${dropin}"
	auth_voter=${work}/key
	staked=${auth_voter}
	unstaked=${auth_voter}
	echo key > "${auth_voter}"
	setup_ufw=1
	new_peer=192.0.2.12
	old_hash=$(printf '%064d' 1)
	new_hash=$(printf '%064d' 2)
	rpc_proxy_unit_args(){ :; }
	rpc_proxy_config(){ printf 'content_by_lua_block { ngx.say("%s") }\n' "${new_hash}"; }
	is_staked(){ return 1; }
	is_pubkey(){ return 0; }
	cp_conf(){ :; }
	sleep(){ :; }
	systemctl(){
		case "$1" in
			is-active) return 0;;
			show) echo "-c ${dest}";;
			reload) sed -n 's/.*"\([a-f0-9]*\)".*/\1/p' "${dest}" > "${work}/live";;
		esac
	}
	curl(){
		cat "${work}/live" >> "${work}/probes"
		if [ "$(cat "${work}/live")" = "${new_hash}" ]; then echo unconfirmed; else cat "${work}/live"; fi
	}
	sudo(){
		case "$1" in
			systemctl) shift; systemctl "$@";;
			install) [ "$2" != -d ] || return 0; command "$@";;
			mv) command "$@";;
			openresty) return 0;;
			ufw) echo ufw >> "${work}/grants";;
			*) exit 99;;
		esac
	}
	ufw_purge_unbound(){ echo purge >> "${work}/grants"; }
	save_conf(){ echo save >> "${work}/grants"; }
	for ssh_host in '' 192.0.2.11; do
		printf 'content_by_lua_block { ngx.say("%s") }\n' "${old_hash}" > "${dest}"
		cp "${dest}" "${work}/previous"
		echo "${old_hash}" > "${work}/live"
		: > "${work}/probes"
		: > "${tool%/*}/etc/ssh/sshd_config"
		if (bind "${new_peer}" junk-key) >/dev/null; then exit 1; fi
		cmp "${dest}" "${work}/previous"
		grep -Fxq "${new_hash}" "${work}/probes"
		[ "$(tail -1 "${work}/probes")" = "${old_hash}" ]
		[ ! -e "${work}/grants" ]
	done
)
echo 'PASS: failed first bind and rebind restore the live proxy before changing peer grants'
