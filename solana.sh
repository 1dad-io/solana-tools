#!/bin/bash -e
# Copyright (c) 2025 Solfege Limited
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# http://www.apache.org/licenses/LICENSE-2.0
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
# shellcheck disable=SC2004,SC2006,SC2155,SC2166

# package-info
pkg_name=solana-tools
pkg_version=0.1.0

# ternary operator: cond ? a : b
if_fn() { if $1; then echo "$3"; else echo "$5"; fi; }
if_num(){ (( $1 )) && echo "$3" || echo "$5"; }
if_str(){ [[ $1 ]] && echo "$3" || echo "$5"; }

# BEGIN reporting
is_num(){ [[ "$1" =~ ^[0-9]*\.?[0-9]+$ ]]; }
in_array(){
	local v=${1-}; shift
	local arr=($@)
	[[ " ${arr[*]} " =~ " ${v} " ]]
}
array_search(){
	local v=${1-}; shift
	local arr=($@)
	for k in "${!arr[@]}"; do if [ "${arr[$k]}" == "${v}" ]; then echo ${k}; break; fi; done
}
implode(){ local d=${1-} f=${2-}; if shift 2; then printf %s "$f" "${@/#/$d}"; fi }
reverse(){ printf '%s\n' "$@" | tac | tr '\n' ' '; echo; }
caller(){
	local bl="log ok error warn info debug"
	local arr=(${FUNCNAME[@]/${FUNCNAME[0]}})
	for v in ${bl}; do arr=(${arr[@]/${v}}); done
	echo $(implode '::' $(reverse "${arr[@]}"))
}
log(){
	[ -z "$1" -o -z "$LOGFILE" ] && return 0
	local level=${2:-info}
	local levels=(null error warn info debug)
	local curr=$(array_search ${level} "${levels[@]}")
	is_num ${log_level} || log_level=$(array_search ${log_level:-info} "${levels[@]}")
	((${curr:-0}<=${log_level:-0})) || return 0
	level=`echo ${level} | tr '[:lower:]' '[:upper:]'`
	date +"[%b %e %H:%M:%S.%3N ${level} $(caller)] $1" | sudo -u $USER tee -a $LOGFILE >/dev/null
}
sms(){
	[ -n "$1" -a -n "${tg_btoken}" -a -n "${tg_chatid}" ] || return 0
	local message="$1"
	local subject="$2"
	[ -n "$SENDER" -a -n "${subject}" ] && subject+='@'
	[ -n "$SENDER" ] && subject+="$SENDER"
	curl -s \
		--data parse_mode=HTML \
		--data chat_id=${tg_chatid} \
		--data text="<b>${subject}</b>%0A${message}" \
		--request POST https://api.telegram.org/bot${tg_btoken}/sendMessage &>/dev/null
	return
}
is_lastmsg(){
	[ "$LOG" == 1 -o "$SMS" == 1 ] || return
	[ -z "${lastmsg}" -o -z "$1" ] && return 1
	[ -s "${lastmsg}" ] && local old=$(<${lastmsg})
	local new=`echo "$1" | md5sum | awk '{print $1}'`
	if [ "${new}" == "${old}" ]; then
		return 0
	else
		echo ${new} | ${sudo} tee ${lastmsg} >/dev/null
		return 1
	fi
}
ok(){
	local fn=${FUNCNAME[1]} str=OK
	[ -n "$LOG" ] && log "${*:-${str}}" # default
	[ -n "$SMS" ] && sms "${*:-${str}}" ${fn}
	echo -e "${LN}${fn}:${NC} ${LG}${*:-${str}}${NC}"
}
error(){
	local fn=${FUNCNAME[1]} str=${FUNCNAME[0]^}
	[ -n "$LOG" ] && log "${*:-${str}}" ${FUNCNAME[0]}
	[ -n "$SMS" ] && sms "${*:-${str}}" ${fn}
	echo -e "${LN}${fn}:${NC} ${LR}${*:-${str}}${NC}"
	exit 1
}
warn(){
	local fn=${FUNCNAME[1]} str=${FUNCNAME[0]^}
	[ -n "$LOG" ] && log "${*:-${str}}" ${FUNCNAME[0]}
	[ -n "$SMS" ] && sms "${*:-${str}}" ${fn}
	echo -e "${LN}${fn}:${NC} ${CR}${*:-${str}}${NC}"
}
info(){
	is_lastmsg "${*}" && return 0 # don't spam
	local fn=${FUNCNAME[1]} str=${FUNCNAME[0]^}
	[ -n "$LOG" ] && log "${*:-${str}}" ${FUNCNAME[0]}
	[ -n "$SMS" ] && sms "${*:-${str}}" ${fn}
	echo -e "${LN}${fn}:${NC} ${*:-${str}}"
}
debug(){
	local str=${FUNCNAME[0]^}
	[ -n "$LOG" ] && log "${*:-${str}}" ${FUNCNAME[0]}
}
# END reporting

# BEGIN versioning
suffix='(-[.a-z0-9]+)' # ex: -beta.0
ver_re='[0-9]+(\.[0-9]+)*'${suffix}'*'
is_ver(){ [[ "$1" =~ ^${ver_re}$ ]]; }
is_tag(){ local s; [ -n "$2" ] && local s="(-${2})[.a-z0-9]*"; [[ "$1" =~ ^v${ver_re}${s}$ ]]; }
tag2ver(){ is_tag "$1" && echo "$1" | sed -E "s/${suffix}$//g" | sed 's/^v//g' || echo "$1"; }
cmp_ver(){
	[ $# -eq 2 ] || error ${err_arg_count}
	is_ver "$1"  || error ${err_version} 1
	is_ver "$2"  || error ${err_version} 2
	printf '%s\n%s\n' "$2" "$1" | sort --check=quiet --version-sort
}
make_tag(){ is_tag "$1" && echo "$1" | sed -E "s/^v${ver_re}$/v$2\2/" || echo "v$2"; }
# END versioning

# BEGIN systemd
get_env(){ cat $FILE | sed -n "s/.*$1=\(\)/\1/p" | awk '{print $1}' | tr -d '"'; }
get_opt(){ local v=`sed -En "s/--$1(=|[[:space:]])+//p" "$FILE"`; echo ${v} | awk -v fb="$2" '{print ($1==""?fb:$1)}'; }
get_systemd(){
	local files=(${tool%/*}/${moniker%%[-]*}/solana*.service)
	echo `basename ${files[0]} .service` # pick the first
}

validator_process(){
	local pid=$1 exe child children
	exe=$(readlink "/proc/${pid}/exe") || return 1
	exe=${exe%" (deleted)"}
	case "${exe##*/}" in
		agave-validator|firedancer) echo "${pid} ${exe##*/}";;
		sudo)
			children=$(cat "/proc/${pid}/task/${pid}/children") || return 1
			for child in ${children}; do
				validator_process "${child}" && return 0
			done
			return 1;;
		*) return 1;;
	esac
}

# use Linux stat field 22 identifies the process across PID reuse
validator_starttime(){
	local stat
	stat=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
	set -- ${stat##*) }
	[ "$1" != Z ] && printf '%s\n' "${20}"
}

validator_lifecycle(){
	local action=$1 main=$2 target client signal found main_start target_start
	[ -n "${main}" ] || return 0
	[[ "${main}" =~ ^[1-9][0-9]*$ ]] && [ "${main}" -gt 1 ] || return 1
	main_start=$(validator_starttime "${main}") || return 0
	if found=$(validator_process "${main}"); then
		read -r target client <<< "${found}"
	else
		target=${main} # startup is still in the launcher
	fi
	case "${action}:${client}" in
		service-reload:agave-validator) signal=HUP;;
		service-reload:*) return 0;;
		service-stop:agave-validator) signal=QUIT;;
		service-stop:*) signal=TERM;;
	esac
	target_start=$(validator_starttime "${target}") || return 0
	[ "$(validator_starttime "${main}")" = "${main_start}" ] || return 0
	kill -s "${signal}" "${target}" || { [ "$(validator_starttime "${target}")" != "${target_start}" ] || return 1; }
	if [ "${action}" = service-stop ]; then
		while [ "$(validator_starttime "${target}")" = "${target_start}" ] || [ "$(validator_starttime "${main}")" = "${main_start}" ]; do sleep 0.2; done
	fi
}
case "$1" in service-stop|service-reload) validator_lifecycle "$1" "$2"; exit $?;; esac

read_systemd(){
	FILE=/etc/systemd/system/${systemd}.service
	[ -s "$FILE" ] || FILE=${tool%/*}/${moniker%%[-]*}/${systemd}.service
	[ -s "$FILE" ] || FILE=${tool%/*}/${moniker%%[-]*}/$(get_systemd).service
	[ -s "$FILE" ] || error ${err_file_read//FILE/$FILE}
	
	TAG=$(get_env 'TAG')
	keypair=$(get_opt 'identity')
	vote_acc=$(get_opt 'vote-account')
	
	# make up variables used for identity transition
	[ "${setup_unstaked}" == 1 ] && staked=${unstaked}
	auth_voter=$(get_opt 'authorized-voter')
	[ "${staked}" == 'authorized-voter' ] && staked=${auth_voter}
	[ -z "${staked}" ] && staked=validator-keypair-${moniker%%[-]*}.json
	
	# make keypairs an absolute path
	[ "${staked}" == "${staked##*/}" ] && staked=${keypair%/*}/${staked}
	[ "${unstaked}" == "${unstaked##*/}" ] && unstaked=${keypair%/*}/${unstaked}
	if ! is_pubkey ${vote_acc}; then
		[ "${vote_acc}" == "${vote_acc##*/}" ] && vote_acc=${keypair%/*}/${vote_acc}
	fi
	
	# doublezero
	[ "${dz_keypair}" == "${dz_keypair##*/}" ] && dz_keypair=${keypair%/*}/${dz_keypair}
	
	ledger=$(get_opt 'ledger')
	accounts=$(get_opt 'accounts' "${ledger}/accounts")
	accounts_index=$(get_opt 'accounts-index-path')
	accounts_shrink=$(get_opt 'account-shrink-path')
	snapshots=$(get_opt 'snapshots' ${ledger})
	snapshots_inc=$(get_opt 'incremental-snapshot-archive-path' ${snapshots})
	snapshots_age=$(get_opt 'maximum-local-snapshot-age' 2500)
	log=$(get_opt 'log')
	rocksdb_shred=$(get_opt 'rocksdb-shred-compaction' 'level')
	dynamic_port_range=$(get_opt 'dynamic-port-range' '8000-8025')
	gossip_port=$(get_opt 'gossip-port')
	rpc_port=$(get_opt 'rpc-port' 8899)
	unset FILE
}

# jito-relayer
read_relayerd(){
	FILE=/etc/systemd/system/${relayerd}.service
	[ -s "$FILE" ] || FILE=${tool%/*}/${moniker%%[-]*}/${relayerd}.service
	if [ -s "$FILE" ]; then
		RELAYER_TAG=$(get_env 'TAG')
		relayer_keypair=$(get_opt 'keypair-path')
		signing_key_pem=$(get_opt 'signing-key-pem-path')
		verifying_key_pem=$(get_opt 'verifying-key-pem-path')
	elif [ "${FUNCNAME[1]}" == 'setup' ]; then
		unset RELAYER_TAG # could be set by an old moniker
		[ -z "${quiet}" ] && warn ${err_file_read//FILE/$FILE.} ${err_relayer_disable}
	fi
	unset FILE
}
# END systemd

# BEGIN vars/types
empty(){ [ -z "$1" -o "$1" == 0 ]; }
is_port(){ [[ "$1" =~ ^[0-9]{1,5}$ ]] && [ "$1" -le 65535 ]; }
is_cidr(){
	local A B C D N
	IFS="./" read -r A B C D N <<< "$1"; unset IFS
	local ip=$((${A:-0}*256**3 + ${B:-0}*256**2 + ${C:-0}*256 + ${D:-0}))
	[ "${ip}" -gt 0 -a $((${ip} % 2**(32-${N:-0}))) = 0 ]
}
is_ip() { [[ "$1" =~ ^(0*(1?[0-9]{1,2}|2([0-4][0-9]|5[0-5]))\.){3}0*(1?[0-9]{1,2}|2([0-4][0-9]|5[0-5]))$ ]]; }
is_url(){ [[ "$1" =~ ^https?:// ]]; }
is_main(){ for i in {1..2}; do [ "${FUNCNAME[$i]}" == 'main' ] && return 0; done; return 1; }
is_pubkey(){ local base58='[1-9A-HJ-NP-Za-km-z]'; [[ "$1" =~ ^${base58}{32,44}$ ]]; }
is_user(){ [[ "$1" =~ ^[[:lower:]_][[:lower:][:digit:]_-]{2,15}$ ]]; }
is_linux(){ [[ "$OSTYPE" == 'linux-gnu'* ]]; }
is_macos(){ [[ "$OSTYPE" == 'darwin'* ]]; }
is_dryrun(){ [ "${dryrun}" == 1 ]; }
# 0: staked, 1: unstaked, 2: identity unknown.
is_staked(){
	local endpoint expected response identity rc
	if fd_enabled; then
		# read the plain [section] and key = value settings used by our FD configs
		endpoint=$(awk '
			BEGIN { native="true"; rpc="true"; addr="127.0.0.1"; port=8899 }
			{ sub(/#.*/, ""); gsub(/[[:space:]]/, "") }
			/^\[/ { section=$0; next }
			section=="[failover]" && /^enabled=/ { native=substr($0,9) }
			section=="[tiles.rpc]" && /^enabled=/ { rpc=substr($0,9) }
			section=="[tiles.rpc]" && /^rpc_listen_port=/ { port=substr($0,17) }
			section=="[tiles.rpc]" && /^rpc_listen_address=/ { addr=substr($0,20); gsub(/^"|"$/, "", addr) }
			END {
				if (native=="false") print "file"
				else if (native!="true" || rpc!="true" || port !~ /^[0-9]+$/ || port<1 || port+0>65535) exit 2
				else {
					if (addr=="0.0.0.0") addr="127.0.0.1"
					print "http://" addr ":" port
				}
			}
		' "${fd_conf}") || return 2
		if [ "${endpoint}" != file ]; then
			expected=$(pubkey "${staked}") && is_pubkey "${expected}" || return 2
			response=$(json_rpc "${endpoint}" getIdentity) || return 2
			identity=$(jq -er '.identity | strings' <<< "${response}") && is_pubkey "${identity}" || return 2
			[ "${identity}" = "${expected}" ]
			return $?
		fi
	fi
	[ -s "${keypair}" ] && [ -s "${staked}" ] || return 2
	cmp -s "${keypair}" "${staked}" && return 0
	rc=$?
	[ "${rc}" -eq 1 ] && return 1
	return 2
}
user_chown(){ [ -n "$1" ] || error ${err_arg}; USER=$1; sudo chown -R "$USER:" ${tool%/*}; }
user_exists(){ [[ -n `id -u "$1" 2>/dev/null` ]]; }
[ -n "$SSH_CLIENT" ] && client=`echo $SSH_CLIENT | awk '{print $1}'` || client=systemd
dirs=(ledger accounts accounts_index accounts_shrink snapshots snapshots_inc)
tool=`readlink -f $0`
lang=${tool%/*}/etc/default/${pkg_name}.lang
term=${tool%/*}/etc/tput.sh
source ${lang} &>/dev/null || error "Cannot read the file: ${lang}"
source ${term} &>/dev/null || error "Cannot read the file: ${term}"
oUSER=$USER
if is_linux; then
	USER=`stat -c '%U' $tool`
	user_exists $USER || user_chown $oUSER
	HOME=`getent passwd "$USER" | cut -d: -f6`
elif is_macos; then
	USER=`/usr/bin/stat -f%u $tool | /usr/bin/id -un`
	user_exists $USER || user_chown $oUSER
	HOME=`eval echo ~$(printf '%q' "$USER")` # safe
else
	error ${err_unsupported_os}
fi
sudo="sudo -u $USER"
CFGFILE=${tool%/*}/${pkg_name}.conf
LOGFILE=${tool%/*}/${pkg_name}.log
PIDFILE=${tool%/*}/locks/NAME.pid
cleanup=${tool%/*}/${pkg_name}.cleanup
lastmsg=${tool%/*}/${pkg_name}.lastmsg
oldunit=${tool%/*}/${pkg_name}.oldunit
trimmed=${tool%/*}/${pkg_name}.trimmed
wd_boot=${tool%/*}/${pkg_name}.wd-boot
wd_data=${tool%/*}/${pkg_name}.wd-data
wd_ping=${tool%/*}/${pkg_name}.wd-ping
wd_start=${tool%/*}/${pkg_name}.restart
# END vars/types

# BEGIN config
ceil(){ echo "$1" | sed -e 's/\.0*$//;s/\.[0-9]*$/+1/' | bc; }
read_conf(){
	if [ ! -f "$CFGFILE" ]; then
		cp -a ${tool%/*}/etc/default/${CFGFILE##*/} $CFGFILE || error ${err_file_write//FILE/$CFGFILE}
	fi
	source $CFGFILE &>/dev/null || error ${err_file_read//FILE/$CFGFILE}
	
	# moniker
	moniker=${moniker:-mainnet-beta}
	
	# cpu-tuner [01]
	# TODO: use n/y instead
	cpu_gov=${cpu_gov:-disabled}
	cpu_gov_default=${cpu_gov_default:-schedutil}
	cpu_min_to_max=${cpu_min_to_max:-0}
	cpu_ignore_max=${cpu_ignore_max:-1}
	
	# hot-swap
	ssh_port=${ssh_port:-22}
	ssh_user=${ssh_user:-root}
	ssh_tool=${ssh_tool:-${tool}}
	failures=${failures:-1}
	failures_offset=${failures_offset:-1} # to be deprecated
	cooldown=${cooldown:-3}
	
	# airdrop & rebalance
	airdrop_min=${airdrop_min:-1}
	airdrop_max=${airdrop_max:-10}
	
	# doublezero
	dz_enabled=${dz_enabled:-0}
	dz_fees_epoch_offset=${dz_fees_epoch_offset:-1}
	dz_fees_epoch_progress=${dz_fees_epoch_progress:-90}
	
	# logging
	log_level=${log_level:-info}
	log_limit=${log_limit:-10000}
	log_period=${log_period:-daily}
	log_rotate=${log_rotate:-7}
	
	# RPC
	rpc_url=${rpc_url:-${moniker}}
	rpc_conn_timeout=${rpc_conn_timeout:-5}
	rpc_max_time=${rpc_max_time:-10}
	rpc_retry=${rpc_retry:-5}
	rpc_retry_delay=${rpc_retry_delay:-1}
	rpc_retry_max_time=${rpc_retry_max_time:-30}
	
	# do-not-edit
	cache_ttl=${cache_ttl:-60}
	free_hugepgs=${free_hugepgs:-0}
	lock_timeout=${lock_timeout:-30}
	max_delinquent=${max_delinquent:-5}
	min_idle_time=${min_idle_time:-10}
	poll_interval=${poll_interval:-1}
	relayerd=${relayerd:-relayer}
	# systemd defaults to RAM profile
	slots_per_second=${slots_per_second:-5} # 1s / 200ms per slot
	state_ttl_slots=${state_ttl_slots:-256}
	trim_ttl=${trim_ttl:-3600} # hours
	trim_idle_time=${trim_idle_time:-5} # mins
	
	# sys-tuner
	nofile=${nofile:-2000000}
	memlock=${memlock:-2000000}
	udp_buffer=${udp_buffer:-134217728}
	swappiness=${swappiness:-1}
	cache_pressure=${cache_pressure:-50}
	
	# setup [01]
	# TODO: use n/y instead
	setup_sshd=${setup_sshd:-1}
	setup_ufw=${setup_ufw:-1}
	setup_ufw_before=${setup_ufw_before:-1}
	setup_f2b=${setup_f2b:-1}
	setup_sudoers=${setup_sudoers:-1}
	setup_cli=${setup_cli:-1}
	setup_cli_full=${setup_cli_full:-0}
	setup_relayer=${setup_relayer:-1}
	setup_cron=${setup_cron:-1}
	setup_bash_aliases=${setup_bash_aliases:-1}
	setup_snap_finder=${setup_snap_finder:-0}
	setup_user=${setup_user:-ubuntu}
	sudoers=${sudoers:-sudo}
	
	# dependencies
	# `block`,`stakes`,`validators` represent Solana CLI subcommands
	local path=${tool%/*}/${moniker%%[-]*}
	block=${path}/data/blocks/SLOT.json
	stakes=${path}/data/stakes/EPOCH.json
	validators=${path}/data/validators.json
	dz_fees_csv=${path}/data/fees/EPOCH.csv
	state_ttl_seconds=`echo "scale=1; ${state_ttl_slots}/${slots_per_second}" | bc | sed 's/^\./0./'`
	state_ttl_seconds=$(ceil ${state_ttl_seconds}) # rounded up
}; read_conf

save_conf(){
	[ $# -eq 2 ] || error ${err_arg_count}
	sed -i --follow-symlinks "s|^[#]*\($1\s*=\s*\).*\$|\1$2|" $CFGFILE || error ${err_file_write//FILE/$CFGFILE}
}
# END config

# keep the configured override before unit flags are parsed
proxy_private_rpc=${private_rpc}

# BEGIN options-cli
opt_val(){ echo "$1" | sed -e 's%^--[^=]*=%%g; s%^-[^=]*=%%g'; }
known_id=()
pos_args=()
while test $# -gt 0; do
	case "$1" in
	# flags [01]
	-1|--oneshot)
		oneshot=1
		shift;;
	-c|--cron)
		cron=1
		client=cron
		shift;;
	-D|--dryrun)
		dryrun=1
		shift;;
	-f|--force)
		force=1
		shift;;
	--fd)
		fd=1
		shift;;
	-h|--help)
		action=help
		shift;;
	--link)
		link=1
		shift;;
	--move)
		move=1
		shift;;
	-n|--now)
		now=1
		shift;;
	-p|--poll)
		poll=1
		shift;;
	-q|--quiet)
		quiet=1
		shift;;
	--reboot)
		reboot=1
		shift;;
	--unstaked)
		setup_unstaked=1
		shift;;
	# options
	--clean*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		clean=$(opt_val "$1")
		shift;;
	-g*|--governor*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		cpu_gov=$(opt_val "$1")
		shift;;
	-d*|--max-delinquent-stake*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		max_delinquent=$(opt_val "$1")
		shift;;
	-i*|--min-idle-time*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		min_idle_time=$(opt_val "$1")
		shift;;
	-u*|--url*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		rpc_url=$(opt_val "$1")
		shift;;
	-v*|--version*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		version=$(opt_val "$1")
		is_ver ${version} || unset version
		shift;;
	# overrides BEGIN
	# TODO: make them universal by dash-converter (`-` to `_`)
	--known-validator*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		known_id+=($(opt_val "$1"))
		shift;;
	# agave
	--bind-address*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		bind_address=${bind_address:-$(opt_val "$1")}
		shift;;
	--only-known-rpc)
		only_known_rpc=${only_known_rpc:-1}
		[ ${only_known_rpc} == 1 ] || unset only_known_rpc
		shift;;
	--private-rpc)
		private_rpc=${private_rpc:-1}
		[ ${private_rpc} == 1 ] || unset private_rpc
		shift;;
	--no-genesis-fetch)
		no_genesis_fetch=${no_genesis_fetch:-1}
		[ ${no_genesis_fetch} == 1 ] || unset no_genesis_fetch
		shift;;
	--no-snapshot-fetch)
		no_snapshot_fetch=${no_snapshot_fetch:-1}
		[ ${no_snapshot_fetch} == 1 ] || unset no_snapshot_fetch
		shift;;
	--no-snapshots)
		no_snapshots=${no_snapshots:-1}
		[ ${no_snapshots} == 1 ] || unset no_snapshots
		shift;;
	--no-incremental-snapshots)
		no_incremental_snapshots=${no_incremental_snapshots:-1}
		[ ${no_incremental_snapshots} == 1 ] || unset no_incremental_snapshots
		shift;;
	--accounts-db-hash-threads*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		accounts_db_hash_threads=${accounts_db_hash_threads:-$(opt_val "$1")}
		shift;;
	--snapshot-interval-slots*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		snapshot_interval_slots=${snapshot_interval_slots:-$(opt_val "$1")}
		shift;;
	--full-snapshot-interval-slots*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		full_snapshot_interval_slots=${full_snapshot_interval_slots:-$(opt_val "$1")}
		shift;;
	--poh-pinned-cpu-core*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		poh_pinned_cpu_core=${poh_pinned_cpu_core:-$(opt_val "$1")}
		shift;;
	--xdp-cpu-cores*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		xdp_cpu_cores=${xdp_cpu_cores:-$(opt_val "$1")}
		shift;;
	--xdp-interface*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		xdp_interface=${xdp_interface:-$(opt_val "$1")}
		shift;;
	--xdp-zero-copy)
		xdp_zero_copy=${xdp_zero_copy:-1}
		[ ${xdp_zero_copy} == 1 ] || unset xdp_zero_copy
		shift;;
	# jito-solana
	--commission-bps*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		commission_bps=${commission_bps:-$(opt_val "$1")}
		shift;;
	--block-engine-url*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		block_engine_url=${block_engine_url:-$(opt_val "$1")}
		shift;;
	--relayer-url*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		relayer_url=${relayer_url:-$(opt_val "$1")}
		shift;;
	--bam-url*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		bam_url=${bam_url:-$(opt_val "$1")}
		shift;;
	--shred-receiver-address*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		shred_receiver_address=${shred_receiver_address:-$(opt_val "$1")}
		shift;;
	--trust-relayer-packets)
		trust_relayer_packets=${trust_relayer_packets:-1}
		[ ${trust_relayer_packets} == 1 ] || unset trust_relayer_packets
		shift;;
	# rakurai
	--rewards-merkle-root-authority*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		rewards_merkle_root_authority=${rewards_merkle_root_authority:-$(opt_val "$1")}
		shift;;
	--rakurai-activation-program-id*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		rakurai_activation_program_id=${rakurai_activation_program_id:-$(opt_val "$1")}
		shift;;
	--reward-distribution-program-id*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		reward_distribution_program_id=${reward_distribution_program_id:-$(opt_val "$1")}
		shift;;
	--banking-packet-delay-ms*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		banking_packet_delay_ms=${banking_packet_delay_ms:-$(opt_val "$1")}
		shift;;
	--target-slot-adjustment-ms*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		target_slot_adjustment_ms=${target_slot_adjustment_ms:-$(opt_val "$1")}
		shift;;
	--client-mode*)
		opt=$1
		if ! grep -q '=' <<< "$1"; then shift; fi
		[ $# -gt 0 -a "$1" != '--' ] || error ${err_arg_missing//OPT/${opt}}
		client_mode=${client_mode:-$(opt_val "$1")}
		shift;;
	# overrides END
	--) # end of options
		shift
		pos_args+=("$@")
		break;;
	--sort|--json)
		pos_args+=("$1"); shift;;
	-*) # extra args allowed
		if [ "${action}" != 'relayer' -a "${action}" != 'validator' -a "${action}" != 'make_snapshot' ]; then
			error ${err_opt_unknown//OPT/$1} ${tip_help}
			break
		else
			pos_args+=("$1")
			shift
		fi;;
	# actions
	export|monitor|mem|on-boot|unswap|usage|\
	airdrop|balance|bind|leader-slot|optimistic-slot|slots|stakes|\
	check-snapshot|make-snapshot|\
	wait-for-restart|trim|start|stop|restart|update|\
	rakurai-status|\
	jito-reload|relayer|restart-relayer|update-relayer|\
	dz|\
	rpc-proxy|setup|\
	txvote|rxvote|vote-off|vote-on|watchdog|\
	cpu-tuner|sys-tuner|validator)
		# isolate action from subcommands
		if [ -n "${action}" ]; then
			pos_args+=("$1") 
		else
			[ "$1" == 'export' ] && action=${1}_ || action=${1//-/_}
			[ "$1" == 'wait-for-restart' ] && action=wait4r
			if [[ "txvote" == *${1}* ]]; then
				# we need watchdog to be idle here
				pid_action=watchdog
				PIDWAIT=${lock_timeout}
			fi
		fi
		shift;;
	*)
		pos_args+=("$1")
		shift;;
	esac
done
# firedancer
[ "${action}" == mem ] && [ "${fd}" != 1 ] && error "${err_fd_mem_option}"
[ "${fd}" == 1 ] && [ "${action}" != update ] && action="fd_${action}"
for opt in "${pos_args[@]}"; do
	case "${opt}" in --sort|--json)
		case "${action}" in fd_mem|validator|relayer|make_snapshot) ;; *) error "${err_opt_unknown//OPT/${opt}}";; esac;;
	esac
done
[ "${poll}" == 1 ] && action=poll
# restore positional arguments
set -- "${pos_args[@]}"
unset pos_args opt
# END options-cli

read_systemd
read_relayerd

# BEGIN binaries
set_bin(){
	local d=$HOME/.local/share/solana
	bin=${d}/install/releases/$TAG/bin
	if [ ! -d "${bin}" ]; then
		# fallback to active_release
		bin=${d}/install/active_release/bin
	fi
	solana=${bin}/solana
	keygen=${bin}/solana-keygen
	installer=${bin}/agave-install
	validator=${bin}/agave-validator
	ledger_tool=${bin}/agave-ledger-tool
	
	# firedancer
	case "${TAG_FD}" in
		''|active_release) ;;
		*) is_tag "${TAG_FD}" || error "${err_fd_release//TAG/${TAG_FD}}";;
	esac
	fd_bin=${d}/fd/${TAG_FD:-active_release}/bin/firedancer
	local fd_release=${TAG_FD} active=${d}/fd/active_release
	if [ -z "${fd_release}" ] || [ "${fd_release}" == active_release ]; then
		[ ! -L "${active}" ] || fd_release=$(readlink "${active}")
	fi
	fd_conf=${fd_config:-config.toml}
	if [ -z "${fd_config}" ] && [[ "${fd_release##*/}" == *-firebam ]]; then fd_conf=config-firebam.toml; fi
	[[ "${fd_conf}" == /* ]] || fd_conf=${tool%/*}/${moniker%%[-]*}/${fd_conf}
	
	# jito-relayer
	relayer=${d}/relayer/${RELAYER_TAG:-active_release}/jito-transaction-relayer
	
	# re-export environment variables
	env_keep=
	if is_tag ${TAG} rakurai; then
		# export scheduler binary path
		[[ ":$LD_LIBRARY_PATH:" == *":${bin}:"* ]] || export LD_LIBRARY_PATH="${LD_LIBRARY_PATH:+$LD_LIBRARY_PATH:}${bin}"
		env_keep="--preserve-env=LD_LIBRARY_PATH"
	fi
}; set_bin
# END binaries

# BEGIN commands
set_cmd(){
	is_macos && cmd_ctime="/usr/bin/stat -f %B" || cmd_ctime="stat -c %W"
	is_macos && cmd_mtime="/usr/bin/stat -f %m" || cmd_mtime="stat -c %Y"
	is_dryrun && cmd_sudo='echo' || cmd_sudo='sudo'
	is_dryrun && cmd_user='echo' || cmd_user=${sudo}
	
	# check for coreutils version
	if is_macos; then
		no_clobber='-n'
	else
		local v=`cp --version | head -n1 | sed 's/[^0-9.]*//g'`
		cmp_ver "${v}" 9.3 && no_clobber='--update=none' || no_clobber='-n'
	fi
	
	# check for a leftover
	[ -s "${oldunit}" ] && local old_unit=$(<${oldunit})
	
	local unit=${systemd:-$(get_systemd)}
	cmd_cpufreq="${cmd_sudo} cpupower -c CORE frequency-set -r -g GOV"
	cmd_keygen="${keygen} new --no-bip39-passphrase -s"
	cmd_reload="${cmd_sudo} systemctl daemon-reload"
	cmd_setcap="${cmd_sudo} setcap cap_net_raw,cap_net_admin,cap_bpf,cap_perfmon=p ${validator}"
	cmd_status="${cmd_sudo} systemctl status ${old_unit:-${unit}}"
	cmd_start="${cmd_sudo} systemctl start ${unit}"
	cmd_stop="${cmd_sudo} systemctl stop ${old_unit:-${unit}}"
	cmd_trim="${cmd_sudo} /usr/sbin/fstrim -av"
	cmd_wait="${cmd_user} ${env_keep} ${validator} -l ${ledger} wait-for-restart-window"
	
	# jito-relayer
	cmd_relayer_status="${cmd_sudo} systemctl status ${relayerd}"
	cmd_relayer_restart="${cmd_sudo} systemctl restart ${relayerd}"
	
	# doublezero
	cmd_dz_restart="${cmd_sudo} systemctl restart ${dz_systemd}"
	cmd_dz_status="${cmd_sudo} systemctl status ${dz_systemd}"
}; set_cmd
# END commands

# BEGIN one-liners
pubkey(){ is_pubkey "$1" && echo "$1" || ${keygen} pubkey "$1"; }
export_(){ [ -z "$1" ] && error ${err_arg}; local var=$1; if [ "${var}" == vote_history_dir ]; then get_vote_history_dir; else echo "${!var}"; fi; }
get_gov(){ [ "${cpu_gov}" != 'disabled' ] && echo ${cpu_gov} || echo ${cpu_gov_default}; }
monitor(){ ${cmd_user} ${env_keep} ${validator} -l ${ledger} monitor; }
on_boot(){ date >${wd_boot} 2>/dev/null; log "$(rm -fv ${oldunit})"; }
ps_args(){ echo `ps ax -o args | grep ${1:-.}`; }
starter(){
	if [ -n "${reboot}" ]; then echo 'no-start'; return; fi
	${cmd_reload} && date > "${wd_start}" || return 1
	${cmd_start} || { rm -f "${wd_start}"; return 1; }
}
stopper(){ ${cmd_stop} || return $?; if [ -s "${oldunit}" ]; then rm -f ${oldunit} && setup_log ${log}; else echo 'no-leftover'; fi; }
symlink(){ [[ ! -L "$2" || "$(readlink -f "$2")" != "$(readlink -f "$1")" ]] && ln -sfnv "$1" "$2"; }
truncate(){ [ -f "$1" ] || return 0; sed -e :a -e "\$q;N;$((${2:-10}+1)),\$D;ba" -i --follow-symlinks $1 2>/dev/null; }
# END one-liners

# BEGIN common
assert_allowed(){
	[ -n "$1" ] || return 0
	local rc=0 str=staked
	is_staked || rc=$?
	case "${rc}" in 1) str=unstaked;; 2) error "${err_state_unknown}";; esac
	[ "$1" == "${str}" ] || error ${err_not_allowed//COND/$1}
}

cp_conf(){
	[ -n "$1" ] || error ${err_arg}
	local f=${tool%/*}$1
	[ -f "${f}" ] || error ${err_file_read//FILE/${f}}
	
	# back up a target file
	sudo cp -v ${no_clobber} ${2:-$1}{,~} 2>/dev/null || :
	
	# compare the source and target files
	sudo cmp -s ${f} ${2:-$1} && local flags='-uv' || local flags='-v'
	
	# return 0 if the source file copied, 1 otherwise
	[[ "$(sudo cp ${flags} ${f} ${2:-$1} 2>/dev/null)" =~ \-\> ]]
}

curr_epoch(){
	[ -n "$1" ] || error ${err_arg}
	local epoch=`${solana} -u $1 epoch --commitment finalized 2>/dev/null` || error ${err_rpc_connect}
	echo ${epoch}
}

elapsed(){
	[ -n "$1" ] || error ${err_arg}
	local T=$1
	local D=$(($T/60/60/24))
	local H=$(($T/60/60%24))
	local M=$(($T/60%60))
	local S=$(($T%60))
	(( $D > 0 )) && printf '%dd ' $D
	(( $H > 0 )) && printf '%dh ' $H
	(( $M > 0 )) && printf '%dm ' $M
	printf '%ds\n' $S
}

get_pkg(){
	[ $# -gt 0 ] || error ${err_arg}
	for pkg in "$@"; do
		if is_linux; then
			apt info      ${pkg} &>/dev/null || error ${err_pkg_unsupported//PKG/${pkg}}
			dpkg --verify ${pkg} &>/dev/null || sudo apt install ${pkg} -y &>/dev/null
		elif is_macos; then
			if ! which ${pkg} &>/dev/null; then
				local blacklist='ufw'
				[[ "${blacklist}" == *${pkg}* ]] && error ${err_pkg_unsupported_os//PKG/${pkg}}
				which brew       &>/dev/null || sh -c "$(curl -fsSL ${url_homebrew})"
				brew info ${pkg} &>/dev/null || error ${err_pkg_unsupported//PKG/${pkg}}
				brew list ${pkg} &>/dev/null || brew install ${pkg} &>/dev/null
			fi
		else
			error ${err_unsupported_os}
		fi
	done
}

get_wanip(){
	local res; res=$(get_pkg wget) || log "${res}" # isolated
	local cmd_wget="wget -4 -qO- --tries=1 --timeout=${rpc_conn_timeout} --read-timeout=${rpc_max_time}"
	local dig_opt="-4 +short +timeout=${rpc_conn_timeout} +tries=1 +retry=0"
	is_linux || dig_opt=${dig_opt//timeout/time}
	local started=`date +%s` ip
	for i in `seq 1 ${rpc_retry}`; do
		ip=`dig @resolver1.opendns.com myip.opendns.com ${dig_opt} 2>/dev/null` || ip=
		if ! is_ip ${ip}; then
			ip=`dig @ns1.google.com o-o.myaddr.1.google.com TXT ${dig_opt} 2>/dev/null` || ip=
			ip=`echo ${ip} | tr -d '"'`
		fi
		if ! is_ip ${ip}; then ip=`${cmd_wget} http://ifconfig.me/ip`; fi
		if ! is_ip ${ip}; then ip=`${cmd_wget} http://ipinfo.io/ip`; fi
		if ! is_ip ${ip}; then ip=`${cmd_wget} http://icanhazip.com`; fi
		is_ip ${ip} && break
		local elapsed=$(($(date +%s)-$started))
		if (($elapsed >= ${rpc_retry_max_time})); then
			log "${err_timeout//TIME/$(elapsed ${rpc_retry_max_time})}"
			break
		fi
		sleep ${rpc_retry_delay}
	done
	is_ip ${ip} && echo ${ip}
}

is_running(){ is_linux && ${cmd_status} &>/dev/null; }
is_running_rpc(){
	local args=$(ps_args ${validator##*/})
	is_running && [[ "${args}" =~ --account-index(=|[[:space:]]+)program-id ]]
}
is_running_rpc_tx_history(){
	local args=$(ps_args ${validator##*/})
	is_running && [[ "${args}" =~ --enable-rpc-transaction-history ]]
}

is_virt(){
	is_linux || { warn ${err_unsupported_os}; return 1; }
	get_pkg virt-what
	local facts; facts=`sudo virt-what`
	local status=$?
	[ ${status} -ne 0 ] && error "${status}"
	# return 0 if VM detected, 1 otherwise
	[ -n "${facts}" ]
}

mkalias(){
	if [ -z "$1" ]; then
		echo 'misconfigured'
		return 1
	fi
	local var="x$1" len=${2:-6}
	[ -n "${!var}" ] && echo ${!var} || echo ${var:1:${len}}
}

pid_flock(){
	if command -v flock >/dev/null 2>&1; then
		flock -n "$1"
	else
		# macOS has no flock command; Ruby uses the same kernel locking API.
		command -v ruby >/dev/null 2>&1 || { LOG=y error "${err_pkg_missing//PKG/flock}"; }
		ruby --disable-gems -e 'exit(File.for_fd(Integer(ARGV[0]), "a").flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' "$1"
	fi
}

pid_lock(){
	local file=$1 timeout=${2:-0} mode=${3:-error} i fd=10 status started=$SECONDS
	
	# nested calls borrow the existing descriptor, including in command substitutions
	for i in "${!pid_lock_files[@]}"; do
		if [ "${pid_lock_files[$i]}" == "${file}" ]; then
			pid_lock_depths[$i]=$((${pid_lock_depths[$i]}+1))
			return 0
		fi
	done
	
	# keep lock files because another caller may already have the inode open
	${sudo} mkdir -p "$(dirname "${file}")" && ${sudo} touch "${file}" \
		|| { LOG=y error "${err_pid_write//FILE/${file}}"; }
	while [ -e "/dev/fd/${fd}" ]; do fd=$((fd+1)); done
	eval "exec ${fd}>>\"\${file}\"" || { LOG=y error "${err_pid_write//FILE/${file}}"; }
	while true; do
		status=0
		pid_flock "${fd}" || status=$?
		[ "${status}" -eq 0 ] && break
		if [ "${status}" -ne 1 ]; then
			eval "exec ${fd}>&-"
			LOG=y error "${err_pid_write//FILE/${file}}"
		fi
		if [ "${timeout}" -eq 0 ] || (( SECONDS-started >= timeout )); then
			eval "exec ${fd}>&-"
			[ "${mode}" == try ] && return 1
			if [ "${timeout}" -eq 0 ]; then
				LOG=y error "${err_pid_exists//FILE/${file}}"
			else
				local str=${err_pid_lock//FILE/${file}}
				LOG=y error "${str//TIME/$(elapsed ${timeout})}"
			fi
		fi
		sleep 1
	done
	
	i=0
	while [ -n "${pid_lock_files[$i]}" ]; do i=$((i+1)); done
	pid_lock_files[$i]=${file}
	pid_lock_fds[$i]=${fd}
	pid_lock_depths[$i]=1
	pid_lock_owners[$i]=${BASHPID:-$$}:${BASH_SUBSHELL:-0}
	if [ "${pid_lock_trap_set}" != 1 ]; then
		local previous=$(trap -p EXIT)
		if [ -n "${previous}" ]; then
			previous=${previous#trap -- }; previous=${previous% EXIT}
			eval "pid_lock_exit_command=${previous}"
		fi
		trap 'pid_cleanup "$@"' EXIT
		pid_lock_trap_set=1
	fi
	: > "${file}" && printf '%s' "${BASHPID:-$$}" >&${fd} || { LOG=y error "${err_pid_write//FILE/${file}}"; }
}

pid_unlock(){
	local file=$1 i fd
	for i in "${!pid_lock_files[@]}"; do
		[ "${pid_lock_files[$i]}" == "${file}" ] || continue
		if [ "${pid_lock_depths[$i]}" -gt 1 ]; then
			pid_lock_depths[$i]=$((${pid_lock_depths[$i]}-1))
			return 0
		fi
		if [ "${pid_lock_owners[$i]}" == "${BASHPID:-$$}:${BASH_SUBSHELL:-0}" ]; then
			: > "${file}" || :
		fi
		# closing a borrowed descriptor cannot unlock the parent's copy
		fd=${pid_lock_fds[$i]}
		eval "exec ${fd}>&-"
		unset 'pid_lock_files[i]' 'pid_lock_fds[i]' 'pid_lock_depths[i]' 'pid_lock_owners[i]'
		return 0
	done
	return 0
}

pid_cleanup(){
	local status=$? i
	for i in "${!pid_lock_files[@]}"; do
		pid_lock_depths[$i]=1
		pid_unlock "${pid_lock_files[$i]}"
	done
	if [ -n "${pid_lock_exit_command}" ]; then
		# preserve the exit status seen by any handler installed before locking
		if (exit "${status}"); then eval "${pid_lock_exit_command}"; else eval "${pid_lock_exit_command}"; fi
	fi
	return "${status}"
}

remount(){
	[ -z "$1" ] && return 0
	local d=`echo "$1" | cut -d/ -f 1-3` # /path/to
	if grep -Eq "^[[:space:]]*[^#].*${d}" /etc/fstab 2>/dev/null; then
		grep -q "${d}" /proc/mounts 2>/dev/null || sudo mount "${d}"
	fi
}
# END common

# BEGIN help
title(){
	local str=${1//PKG/${pkg_name}}
	echo ${str//VERSION/${pkg_version}}
}; TITLE=$(title "${msg_setup}")

backtitle(){
	local arr=("${pkg_name} ${pkg_version}")
	[ -f "${solana}"  ] && arr+=("$(${solana} --version 2>/dev/null | cut -d '(' -f 1 | awk '{$1=$1};1')")
	[ -f "${relayer}" ] && arr+=("$(${relayer} --version 2>/dev/null | sed 's/transaction-//g')")
	# firedancer
	[ -x "${fd_bin}" ] && arr+=("firedancer $("${fd_bin}" version 2>/dev/null | cut -d '(' -f 1 | awk '{$1=$1};1')")
	echo $(implode ', ' "${arr[@]}")
}; BACKTITLE=$(backtitle)

help(){
	echo -e "$BACKTITLE"
	echo
	echo -e "USAGE:"
	echo -e "    $0 <COMMAND> [FLAGS] [OPTIONS] [ARGS]"
	echo
	echo -e "FLAGS:"
	echo -e "    ${CG}-1${NC}, ${CG}--oneshot${NC}                  Make leader/optimistic-slot run only once"
	echo -e "    ${CG}-c${NC}, ${CG}--cron${NC}                     Indicate a non-interactive shell (run by cron)"
	echo -e "    ${CG}-D${NC}, ${CG}--dryrun${NC}                   Echo commands instead of running them"
	echo -e "    ${CG}-f${NC}, ${CG}--force${NC}                    Bypass any errors and confirmation prompts"
	echo -e "        ${CG}--fd${NC}                       Make up <COMMAND> for Firedancer"
	echo -e "    ${CG}-h${NC}, ${CG}--help${NC}                     Print this help and exit"
	echo -e "    ${CG}-n${NC}, ${CG}--now${NC}                      Don't wait for the restart window"
	echo -e "    ${CG}-p${NC}, ${CG}--poll${NC}                     Poll the RPC server for <COMMAND> to succeed"
	echo -e "    ${CG}-q${NC}, ${CG}--quiet${NC}                    Suppress informational output"
	echo -e "        ${CG}--reboot${NC}                   Reboot server within the restart window"
	echo -e "        ${CG}--unstaked${NC}                 Setup a non-voting validator (used in <setup>)"
	echo
	echo -e "OPTIONS:"
	echo -e "        ${CG}--clean${NC} [dir1,dirN|all]    Clean validator data within the restart window [example: --clean=ledger,accounts]"
	echo -e "    ${CG}-g${NC}, ${CG}--governor${NC} <GOVERNOR>      CPUFreq governor to override the one set in the config [default: ${cpu_gov}]"
	echo -e "    ${CG}-d${NC}, ${CG}--max-delinquent-stake${NC} <%> The maximum delinquent stake % permitted for a restart [default: ${max_delinquent}]"
	echo -e "    ${CG}-i${NC}, ${CG}--min-idle-time${NC} <MINUTES>  Minimum time that the validator should not be leader before restarting [default: ${min_idle_time}]"
	echo -e "        ${CG}--move${NC} <SOURCE> <DEST>     Move files within the restart window [example: --move /path/to/source /destination]"
	echo -e "        ${CG}--link${NC} <TARGET> <NAME>     Link files within the restart window [example: --link /path/to/target /link_name]"
	echo -e "    ${CG}-u${NC}, ${CG}--url${NC} <URL_OR_MONIKER>     URL for Solana's JSON RPC or moniker to override the config [default: ${moniker}]"
	echo -e "    ${CG}-v${NC}, ${CG}--version${NC} <VERSION>        Version to install [default: version tagged in the systemd unit file]"
	echo
	echo -e "COMMANDS:"
	echo -e "        ${CG}airdrop${NC} [ADDRESS] [-p]     Request airdrop of 1 SOL [default: identity]"
	echo -e "        ${CG}balance${NC} [ADDRESS]          Rebalance accounts with the step amount [default: balance_to]"
	echo -e "        ${CG}bind${NC} [HOST] [PUBKEY]       Pair the remote validator for identity transition"
	echo -e "        ${CG}check-snapshot${NC} [NUM_SLOTS] Check if snapshot is less than this many slots behind [default: ${snapshots_age}]"
	echo -e "        ${CG}cpu-tuner${NC} [GOVERNOR]       Tune CPU settings for the given governor [default: $(get_gov)]"
	echo -e "        ${CG}dz${NC} [SUBCOMMAND]            Run doublezero with any: up/down/pda/fees/fund/init/setup/user"
	echo -e "        ${CG}export${NC} <bin|log|ledger>    Export environment variables"
	echo -e "        ${CG}jito-reload${NC}                Hot reload the Jito configuration"
	echo -e "        ${CG}leader-slot${NC} [-1]           Show countdown to the next leader slot"
	echo -e "        ${CG}make-snapshot${NC} <SLOT>       Create a new ledger snapshot for the given slot"
	echo -e "        ${CG}mem${NC} --fd [--sort] [--json] Estimate Firedancer memory with the selected config"
	echo -e "        ${CG}monitor${NC} [--fd]             Monitor the validator"
	echo -e "        ${CG}on-boot${NC}                    Set a reboot flag for the watchdog (run by cron)"
	echo -e "        ${CG}optimistic-slot${NC} [-1]       Show optimistic slot"
	echo -e "        ${CG}rakurai-status${NC}             Show runtime status information about rakurai"
	echo -e "        ${CG}relayer${NC} [status]           Run relayer (only used by systemd)"
	echo -e "        ${CG}restart${NC} [restart flags]    Restart validator safely within the restart window"
	echo -e "        ${CG}restart-relayer${NC} [--now]    Restart relayer safely within the restart window"
	echo -e "        ${CG}rxvote${NC}                     Transition identity from the voting validator"
	echo -e "        ${CG}rpc-proxy${NC} check|stage|apply   Validate, preview or configure the RPC proxy"
	echo -e "        ${CG}setup${NC} [--unstaked]         Setup a validator by installing prerequisites"
	echo -e "        ${CG}slots${NC} [EPOCH] [-q]         Show leader schedule (use -q for a quick view)"
	echo -e "        ${CG}stakes${NC}                     Fetch the validator stakes by the vote account"
	echo -e "        ${CG}start${NC} [EPOCH]              Start the validator at epoch boundary, or now"
	echo -e "        ${CG}stop${NC}  [EPOCH]              Stop the validator at epoch boundary, or now"
	echo -e "        ${CG}sys-tuner${NC}                  Tune system settings"
	echo -e "        ${CG}trim${NC} [-f]                  Trim all mounted FS safely within the restart window"
	echo -e "        ${CG}txvote${NC} [REMOTE_HOST]       Transition identity to a non-voting validator [default: ssh_host]"
	echo -e "        ${CG}unswap${NC}                     Free swap by swapping back into RAM"
	echo -e "        ${CG}update${NC} [--fd]              Update validator safely within the restart window"
	echo -e "        ${CG}update-relayer${NC}             Update relayer safely within the restart window"
	echo -e "        ${CG}usage${NC}                      Summarize disk usage of validator data"
	echo -e "        ${CG}validator${NC} [status]         Run the validator (only used by systemd)"
	echo -e "        ${CG}vote-off${NC}                   Stop voting by setting unstaked identity"
	echo -e "        ${CG}vote-on${NC} [EPOCH]            Start voting at epoch boundary, or now"
	echo -e "        ${CG}wait-for-restart${NC}           Monitor the validator for a good time to restart"
	echo -e "        ${CG}watchdog${NC} [off|on|status]   Run the failover watchdog (run by cron)"
	echo
	echo -e "The default command is -h"
	return 0
}
# END help

# BEGIN airdrop/rebalance
tx(){
	local recipient=$1
	local from_addr=$2
	local amount=${3:-0}
	local u=$(if_fn is_running ? localhost : "${rpc_url}")
	local opt="-u ${u}" resp
	
	# verify `recipient`
	[ -n "${recipient}" ] || error ${err_arg} recipient
	if ! is_pubkey ${recipient}; then
		[ -s "${recipient}" ] || error ${err_file_read//FILE/${recipient}}
	fi
	
	# verify `from_addr`
	if [ -n "${from_addr}" ]; then
		# make a transfer
		[ -s "${from_addr}" ] || error ${err_file_read//FILE/${from_addr}}
		opt="${opt} -k ${from_addr}" # add a fee payer
		resp=`${solana} ${opt} transfer --allow-unfunded-recipient --from ${from_addr} ${recipient} ${amount} 2>&1` \
			|| error `echo "${resp}" | grep -iw Error`
	else
		# request an airdrop
		opt="-u ${moniker}" # need a public RPC server
		resp=`${solana} ${opt} airdrop 1 ${recipient} 2>&1` || error `echo "${resp}" | grep -iw Error`
	fi
	
	# parse the tx ID and confirmation status
	local txid=`echo "${resp}" | grep -iw Signature | awk '{print $2}'`
	local conf=`echo "${resp}" | grep -iw confirm | awk '{print $5}' | tr -cd '[:alnum:]'`
	
	# confirm the tx if requested via CLI
	[ -n "${conf}" -a "${conf}" == "${txid}" ] && resp=`${solana} ${opt} confirm -v ${txid} 2>/dev/null` || resp=
	[ -n "${resp}" ] && { conf=`echo "${resp}" | grep -m1 -ow confirmed` || conf='processed'; }
	[ -n "${txid}" ] && info ${txid}$([ -n "${conf}" ] && echo " -> ${conf}")
	
	# return 0 if successful, 1 otherwise
	[ -n "${resp}" -a -n "${conf}" ] || [ -z "${resp}" -a -n "${txid}" ]
}

precheck(){
	[ -z "${precheck}" ] && precheck=1 || return 0
	
	# verify `moniker`
	[ "${moniker}" != 'testnet' -a "${moniker}" != 'devnet' ] && error ${err_unsupported_cluster}
	
	# verify `airdrop_to`
	[ -n "${airdrop_to}" ] || error ${err_airdrop_to}
	if ! is_pubkey ${airdrop_to}; then
		[ "${airdrop_to}" == "${airdrop_to##*/}" ] && airdrop_to=${keypair%/*}/${airdrop_to}
		[ -s "${airdrop_to}" ] || error ${err_file_read//FILE/${airdrop_to}}
	fi
	
	# verify `airdrop_from`
	is_pubkey ${airdrop_from} || error ${err_airdrop_from}
	
	# verify `airdrop_allow`
	assert_allowed ${airdrop_allow}
	
	# stop if `airdrop_to` >= `airdrop_max`
	local u=$(if_fn is_running ? localhost : "${rpc_url}")
	local opt="-u ${u}" resp
	resp=`${solana} ${opt} balance ${airdrop_to} 2>&1` || error "${resp}"
	local b_to=`echo "${resp}" | sed 's/[^0-9.]*//g'`
	if (( ${b_to%.*} >= ${airdrop_max:-0} )); then
		debug ${err_balance_high//BALANCE/${b_to%.*} SOL}
		return 1
	fi
}

airdrop(){
	[ -n "$1" ] && local airdrop_to=$1
	precheck || return
	LOG=y
	
	# stop if `airdrop_from` <= `airdrop_min`
	local u=$(if_fn is_running ? localhost : "${rpc_url}")
	local opt="-u ${u}" resp
	resp=`${solana} ${opt} balance ${airdrop_from} 2>&1` || error "${resp}"
	local b_from=`echo "${resp}" | sed 's/[^0-9.]*//g'`
	if (( ${b_from%.*} <= ${airdrop_min:-0} )); then
		is_main && debug ${err_balance_low//BALANCE/${b_from%.*} SOL}
		return 0
	fi
	
	# request an airdrop
	local amount=1
	if tx ${airdrop_to}; then
		b_from=$((${b_from%.*}-$amount))
		b_to=$((${b_to%.*}+$amount))
	else
		amount=0
	fi
	
	info "from:$(pubkey ${airdrop_from})=${b_from},to:$(pubkey ${airdrop_to})=${b_to},sent=${amount} ($(elapsed $SECONDS))"
	unset LOG
	(( ${amount} > 0 )) && ok || error
}

poll(){
	[ -n "$1" ] && local airdrop_to=$1
	precheck || return
	
	local started=`date +%s` status=0
	log "${msg_log_start//CLIENT/${client}}"
	
	# generate a temporary keypair and poll the RPC server
	local f=${keypair%/*}/airdrop.json
	if [ ! -f "${f}" ]; then
		log "$(${cmd_keygen} -o ${f})"
		while true; do
			local res; res=$(airdrop ${f}) || { status=1; warn ${res}; }
			[ -n "${res}" ] && break
			local elapsed=$(($(date +%s)-$started))
			if (($elapsed >= ${rpc_retry_max_time})); then
				log "${err_timeout//TIME/$(elapsed ${rpc_retry_max_time})}"
				break
			fi
			sleep 0.1
		done
	fi
	
	LOG=y
	
	# get the temporary keypair balance
	local u=$(if_fn is_running ? localhost : "${rpc_url}")
	local opt="-u ${u}" resp
	resp=`${solana} ${opt} balance ${f} 2>&1` || error "${resp}"
	local b_from=`echo "${resp}" | sed 's/[^0-9.]*//g'`
	
	# make a transfer from the temporary keypair
	if [ `echo "${b_from} > 0" | bc` == 1 ]; then
		if tx ${airdrop_to} ${f} ALL; then
			b_from=0 # x-ALL=0
		else
			status=1
		fi
	fi
	
	# remove the temporary keypair if empty
	[ "${b_from}" == 0 ] && log "$(rm -fv ${f})"
	
	unset LOG
	local elapsed=$(($(date +%s)-$started))
	log "${msg_log_stop//TIME/$(elapsed $elapsed)}"
	[ ${status} -eq 0 ] && ok
}

balance(){
	[ -n "$1" ] && local balance_to=$1
	
	# verify `balance_to`
	[ -n "${balance_to}" ] || error ${err_balance_to}
	if ! is_pubkey ${balance_to}; then
		[ "${balance_to}" == "${balance_to##*/}" ] && balance_to=${keypair%/*}/${balance_to}
		[ -s "${balance_to}" ] || error ${err_file_read//FILE/${balance_to}}
	fi
	
	# verify `balance_from`
	[ -n "${balance_from}" ] || error ${err_balance_from}
	[ "${balance_from}" == "${balance_from##*/}" ] && balance_from=${keypair%/*}/${balance_from}
	[ -s "${balance_from}" ] || error ${err_file_read//FILE/${balance_from}}
	
	# verify `balance_allow`
	assert_allowed ${balance_allow}
	
	LOG=y
	local u=$(if_fn is_running ? localhost : "${rpc_url}")
	local opt="-u ${u}" resp
	
	# stop if `balance_from` <= `balance_min`
	resp=`${solana} ${opt} balance ${balance_from} 2>&1` || error "${resp}"
	local b_from=`echo "${resp}" | sed 's/[^0-9.]*//g'`
	if (( ${b_from%.*} <= ${balance_min:-0} )); then
		debug ${err_balance_low//BALANCE/${b_from%.*} SOL}
		return
	fi
	
	# stop if `balance_to` >= `balance_max`
	resp=`${solana} ${opt} balance ${balance_to} 2>&1` || error "${resp}"
	local b_to=`echo "${resp}" | sed 's/[^0-9.]*//g'`
	if (( ${balance_max:-0} > 0 && ${b_to%.*} >= ${balance_max} )); then
		debug ${err_balance_high//BALANCE/${b_to%.*} SOL}
		return
	fi
	
	# make a transfer of a capped amount
	local amount=$((${b_from%.*}-${balance_min:-0}))
	(( ${balance_step:-0} > 0 && ${amount} > ${balance_step} )) && amount=${balance_step}
	if tx ${balance_to} ${balance_from} ${amount}; then
		b_from=$((${b_from%.*}-$amount))
		b_to=$((${b_to%.*}+$amount))
	else
		amount=0
	fi
	
	info "from:$(pubkey ${balance_from})=${b_from},to:$(pubkey ${balance_to})=${b_to},sent=${amount} ($(elapsed $SECONDS))"
	unset LOG
	(( ${amount} > 0 )) && ok || error
}
# END airdrop/rebalance

# BEGIN bind
ufw_purge_unbound(){
	local bindip=${1:-${ssh_host}}
	get_pkg ufw
	status(){ sudo ufw status numbered | grep 'ALLOW IN' | grep -E 'bind_ssh|bind_rpc'; }
	local ips=(`echo "$(status)" | cut -d ']' -f 2 | awk '{print $4}'`) ip
	for ip in "${ips[@]}"; do
		if is_ip ${ip} && [ "${ip}" != "${bindip}" ]; then
			local num=`echo "$(status)" | grep ${ip} | head -n1 | cut -d ']' -f 1 | tr -cd '[:digit:]'`
			is_num ${num} && yes | sudo ufw delete ${num}
		fi
	done
}

bind(){
	local bindip=${1:-${ssh_host}} pubkey=${2:-${ssh_bind}} noecho=0
	
	# do some error checking first
	[ -n "${auth_voter}" ] || error ${err_auth_voter}
	[ -s "${auth_voter}" ] || error ${err_file_read//FILE/${auth_voter}}
	[ -s "${staked}" ]     || error ${err_file_read//FILE/${staked}}
	[ -s "${unstaked}" ]   || error ${err_file_read//FILE/${unstaked}}
	
	# get `bindip` from CLI
	while ! is_ip ${bindip}; do
		read -p "$(info ${msg_bind_prompt//ARG/IP}) "
		bindip=$REPLY
		noecho=1
	done
	[ "${noecho}" == 0 ] && info ${msg_bind_ip//ADDR/${bindip}}
	
	# determine if we're running the staked validator
	local stake_rc=0
	is_staked || stake_rc=$?
	[ "${stake_rc}" -ne 2 ] || error "${err_state_unknown}"
	if [ "${stake_rc}" -eq 0 ] && [ -z "${pubkey}" ]; then
		# get the binding server pubkey via RPC
		local res
		if res=$(json_rpc ${bindip} 'getIdentity'); then
			pubkey=`echo ${res} | jq -r .identity`
			noecho=0
		fi
	fi
	while ! is_pubkey ${pubkey}; do
		read -p "$(info ${msg_bind_prompt//ARG/ID (junk)}) "
		pubkey=$REPLY
		noecho=1
	done
	[ "${noecho}" == 0 ] && info ${msg_bind_id//PUBKEY/${pubkey}}
	
	# modify the provided SSH config
	f=${tool%/*}/etc/ssh/sshd_config
	grep -q 'PermitRootLogin' ${f} && \
	sed -i --follow-symlinks "/^[^#]*PermitRootLogin[[:space:]]*no.*/c\PermitRootLogin yes" ${f} || \
	echo "PermitRootLogin yes" | tee -a ${f}
	
	# copy over the provided config & restart SSH
	cp_conf /etc/ssh/sshd_config && sudo systemctl restart ssh
	info ${msg_pkg_configured//PKG/sshd}
	
	# publish proxy trust before replacing the current peer firewall grants
	if [ "${rpc_proxy:-0}" = 1 ]; then
		proxy_load
		pid_lock "${PIDFILE//NAME/rpc_proxy}" "${lock_timeout}"
		(ssh_host=${bindip}; rpc_proxy_apply apply) || error "${err_rpc_proxy_apply}"
	fi

	# configure ufw to allow connections from `bindip`
	if [ "${setup_ufw}" == 1 ]; then
		# cleanup
		ufw_purge_unbound ${bindip}
		
		# allow SSH and solana_rpc
		get_pkg ufw
		local port=`grep Port /etc/ssh/sshd_config | awk '{print $2}'`
		sudo ufw allow from ${bindip} to any port ${port:-22} proto tcp comment 'bind_ssh'
		if ! fd_enabled; then sudo ufw allow from ${bindip} to any port ${rpc_port} proto tcp comment 'bind_rpc'; fi
		sudo ufw status | grep -q inactive && sudo ufw enable
		sudo ufw status
		info ${msg_pkg_configured//PKG/ufw}
	fi
	
	# update config
	save_conf 'ssh_bind' "${pubkey}"
	save_conf 'ssh_host' "${bindip}"
	
	ok
}
# END bind

# BEGIN json-rpc
file_fetch(){
	local url=$1
	local out=${2:-$(basename ${url%%\?*})} # strip query when naming
	local ttl=${3:-${cache_ttl}}
	local th_met=0
	
	if [ -f "${out}" -a "${ttl}" != -1 ]; then
		local mtime=`${cmd_mtime} ${out}`
		local mdiff=$(($(date +%s)-$mtime))
		(( $mdiff > $ttl )) && th_met=1
	fi
	
	if [ ! -f "${out}" -o "${th_met}" == 1 ]; then
		local d=${out%/*} tmp=${out}.partial res
		[ "${d}" == "${out}" -o -d "${d}" ] || ${sudo} mkdir -p ${d}
		res=`${sudo} curl --connect-timeout ${rpc_conn_timeout} \
			--continue-at - \
			--fail \
			--location \
			--max-time ${rpc_max_time} \
			--retry-connrefused \
			--retry-delay ${rpc_retry_delay} \
			--retry-max-time ${rpc_retry_max_time} \
			--retry ${rpc_retry} \
			-s --show-error \
			--output "${tmp}" "${url}" 2>&1` || { warn "${res}"; return 1; }
		${sudo} mv -f "${tmp}" "${out}" # file can be empty
	fi
}

json_url(){
	local url
	case "$1" in
	devnet|testnet|mainnet*)
		url=${url_rpc//MONIKER/$1};;
	*)
		if is_url "$1"; then
			url="$1"
		else
			url="http://$1"
			[[ "${url}" =~ :[0-9]+$ ]] || url="${url}:${rpc_port}"
		fi;;
	esac
	echo ${url}
}

json_rpc(){
	local res; res=$(get_pkg curl jq) || log "${res}" # isolated
	local url=$(json_url "$1")
	local data="{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$2\"${3:+,\"params\":$3}}"
	local resp=`curl --connect-timeout ${rpc_conn_timeout} \
		--fail \
		--location \
		--max-time ${rpc_max_time} \
		--retry-connrefused \
		--retry-delay ${rpc_retry_delay} \
		--retry-max-time ${rpc_retry_max_time} \
		--retry ${rpc_retry} \
		-s -X POST -H "Content-Type: application/json" -d "${data}" "${url}"`
	if [ -n "${resp}" ]; then
		local res=`echo "${resp}" | jq -r .result`
		local err=`echo "${resp}" | jq -r .error`
		[ "${res}" != null ] && echo "${res}" || { [ "${err}" != null ] && echo "${err}"; }
	else
		error ${err_rpc_connect}
	fi
}

json_fetch(){
	[ $# -ge 2 ] || error ${err_arg_count}
	local command=${1%% *}
	[[ "${command}" =~ ^[a-z]+(-[a-z]+)*$ ]] || error ${err_arg}
	local u="$2"
	local opt="-u ${u}"
	local out=${!command}
	local ttl=${3:-${cache_ttl}}
	local th_met=0
	
	case "${command}" in
	block)
		[[ "$1" =~ [0-9]+ ]] || error ${err_arg}
		local slot=${BASH_REMATCH[0]}
		out=${out//SLOT/${slot}};;
	stakes)
		local epoch=$(curr_epoch ${u})
		is_num ${epoch} || error ${err_arg} # need more specific error here
		out=${out//EPOCH/${epoch}};;
	esac
	
	if [ -f "${out}" -a "${ttl}" != -1 ]; then
		local mtime=`${cmd_mtime} ${out}`
		local mdiff=$(($(date +%s)-$mtime))
		(( $mdiff > $ttl )) && th_met=1
	fi
	
	if [ ! -f "${out}" -o "${th_met}" == 1 ]; then
		local d=${out%/*} tmp=${out}.new
		[ "${d}" == "${out}" -o -d "${d}" ] || ${sudo} mkdir -p ${d}
		if ! (
			set -o pipefail
			{
				if [ "${command}" == block ]; then
					local params="[${slot},{\"encoding\":\"base64\",\"transactionDetails\":\"full\",\"rewards\":true,\"maxSupportedTransactionVersion\":1}]"
					json_rpc "${u}" getBlock "${params}"
				else
					${solana} ${opt} $1 --output=json 2>/dev/null
				fi
			} | ${sudo} tee "$tmp" >/dev/null
		); then
			warn "${err_json_fetch//FILE/$out}"
			return 1
		fi
		[[ -s $tmp ]] && ${sudo} mv -f "$tmp" "$out" # non-empty file
	fi
}
# END json-rpc

# BEGIN menu
memsize(){
	if is_linux; then
		get_pkg dmidecode
		MB=`sudo dmidecode -t 17 | grep -i 'Size:.*MB' | awk '{s+=$2} END {print s}'`
		GB=`sudo dmidecode -t 17 | grep -i 'Size:.*GB' | awk '{s+=$2} END {print s}'`
	elif is_macos; then
		MB=`system_profiler SPHardwareDataType | grep -i 'Memory:.*MB' | awk '{s+=$2} END {print s}'`
		GB=`system_profiler SPHardwareDataType | grep -i 'Memory:.*GB' | awk '{s+=$2} END {print s}'`
	fi
	echo $((${MB:-0}/1024+${GB:-0}))
}

menu_ok(){
	[ $# -gt 0 ] || error ${err_arg_count}
	get_pkg dialog
	local height=8
	local width=48 dummy
	dummy=`dialog --clear \
		--colors \
		--keep-tite \
		--backtitle "$BACKTITLE" \
		--title "$TITLE" \
		--msgbox "\n$1" \
		${2:-${height}} ${3:-${width}} \
		2>&1 >/dev/tty` || return
}
menu_error(){ menu_ok "\Zb\Z1$1\Zn" $2 $3; }

menu_yesno(){
	[ $# -gt 0 ] || error ${err_arg}
	
	get_pkg dialog
	local height=6
	local width=40 dummy
	[ "$2" == 'no' ] && local default='--defaultno'
	dummy=`dialog --clear \
		--keep-tite \
		--backtitle "$BACKTITLE" \
		--title "$TITLE" \
		${default} \
		--yesno "\n$1" \
		${height} ${width} \
		2>&1 >/dev/tty` || return
	local status=$?
	
	# return 0 if yes, 1 otherwise
	[ ${status} -eq 0 ]
}
menu_noyes(){ menu_yesno "$1" 'no'; }

menu_governor(){
	get_pkg dialog
	local options=(disabled 'default'
		performance 'Performance'
		powersave 'Powersave'
		userspace 'Userspace'
		ondemand 'Ondemand'
		conservative 'Conservative'
		schedutil 'Schedutil')
	local choice_height=$((${#options[@]}/2))
	local height=$((${choice_height}+7))
	local width=40
	local menu=${msg_choose_option}
	is_linux && local notags='--no-tags'
	REPLY=`dialog --clear \
		--keep-tite \
		--backtitle "$BACKTITLE" \
		--title "${msg_menu_governor}" \
		${notags} \
		--default-item "${cpu_gov}" \
		--menu "${menu}" \
		${height} ${width} ${choice_height} \
		"${options[@]}" \
		2>&1 >/dev/tty` || return
	save_conf 'cpu_gov' "$REPLY" && read_conf
}

menu_moniker(){
	get_pkg dialog
	local options=(devnet 'Devnet' testnet 'Testnet' mainnet-beta 'Mainnet Beta')
	local choice_height=$((${#options[@]}/2))
	local height=$((${choice_height}+7))
	local width=40
	local menu=${msg_choose_option}
	is_linux && local notags='--no-tags'
	REPLY=`dialog --clear \
		--keep-tite \
		--backtitle "$BACKTITLE" \
		--title "${msg_menu_cluster}" \
		${notags} \
		--default-item "${moniker}" \
		--menu "${menu}" \
		${height} ${width} ${choice_height} \
		"${options[@]}" \
		2>&1 >/dev/tty` || return
	save_conf 'moniker' "$REPLY" && read_conf
}

menu_passwd(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	[ -n "$1" ] || error ${err_arg}
	local user=$1
	
	get_pkg dialog
	local height=8
	local width=48
	while true; do
		# prompt for a password
		local default=`openssl rand -base64 32 | tr -d /=+ | cut -c -12`
		local passwdbox=${msg_user_passwd_prompt//USER/${user}}
		passwdbox=${passwdbox//PASSWD/${default}}
		REPLY=`dialog --clear \
			--keep-tite \
			--backtitle "$BACKTITLE" \
			--title "$TITLE" \
			--trim \
			--insecure \
			--passwordbox "${passwdbox}" \
			${height} ${width} "${default}" \
			2>&1 >/dev/tty` || return
		[ "$REPLY" == "${default}" ] && break
		[ -z "$REPLY" ] && continue
		
		# prompt for a password confirmation
		local oREPLY=$REPLY
		passwdbox=${msg_user_passwd_prompt2//USER/${user}}
		REPLY=`dialog --clear \
			--keep-tite \
			--backtitle "$BACKTITLE" \
			--title "$TITLE" \
			--trim \
			--insecure \
			--passwordbox "${passwdbox}" \
			${height} ${width} \
			2>&1 >/dev/tty` || return
		[ "$REPLY" == "$oREPLY" ] && break
		
		menu_error "${msg_user_passwd_mismatch}" || return
	done
	
	# change the user password
	echo ${user}:$REPLY | sudo chpasswd
	menu_ok "${msg_user_passwd_updated//PASSWD/$REPLY}" || :
	unset REPLY
}

menu_systemd(){
	get_pkg dialog
	local memsize=$(memsize)
	local options=()
	local files=(${tool%/*}/${moniker%%[-]*}/solana*.service)
	for f in "${files[@]}"; do
		local o=`basename ${f} .service`
		local s=`echo "${o}" | sed 's/[^0-9]*//g'`
		local c=`echo "${o}" | cut -d'-' -f3`
		[ "${s}" == "${memsize}" -a -z "${best}" ] && local best='=> ' || local best=
		if [ "${o}" == "${systemd}" ]; then
			local config=${o}
			local conf=' (config)'
		else
			local conf=
		fi
		local str='Non-RAM'; [ -n "${s}" ] && str=`printf '%d-%s' ${s} ${c:-agave}`
		options+=(${o} "${best:-   }${str}${conf}")
	done
	local choice_height=$((${#options[@]}/2))
	local height=$((${choice_height}+7))
	local width=40
	local menu=${msg_choose_option}
	is_linux && local notags='--no-tags'
	REPLY=`dialog --clear \
		--keep-tite \
		--backtitle "$BACKTITLE" \
		--title "${msg_menu_systemd}" \
		${notags} \
		--default-item "${config:-solana-${memsize}}" \
		--menu "${menu}" \
		${height} ${width} ${choice_height} \
		"${options[@]}" \
		2>&1 >/dev/tty` || return
	save_conf 'systemd' "$REPLY" && read_conf
}

menu_useradd(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	local user=${setup_user}
	
	# prompt for a username
	get_pkg dialog
	local height=8
	local width=40
	local inputbox=${msg_user_prompt//PKG/${pkg_name}}
	local default=${user}
	while ! is_user "$REPLY"; do
		REPLY=`dialog --clear \
			--keep-tite \
			--backtitle "$BACKTITLE" \
			--title "$TITLE" \
			--trim \
			--inputbox "${inputbox}" \
			${height} ${width} "${default}" \
			2>&1 >/dev/tty` || return
	done
	user=$REPLY
	
	# check if user exists
	grep -q "${user}" /etc/passwd
	if [ $? -eq 0 ]; then
		menu_ok "${msg_user_exists//USER/${user}}"
		if ! groups ${user} | grep -qw "${sudoers}"; then
			sudo usermod -aG ${sudoers} ${user} || error ${err_useradd_sudo//USER/${user}}
		fi
		menu_noyes "${msg_user_passwd_yn//USER/${user}}" && menu_passwd "${user}"
	else
		# Ubuntu default groups: adm,cdrom,sudo,dip,plugdev,lxd
		sudo useradd -m -s /bin/bash ${user} || error ${err_useradd//USER/${user}}
		sudo usermod -aG ${sudoers} ${user}  || error ${err_useradd_sudo//USER/${user}}
		menu_ok "${msg_user_added//USER/${user}}"
		menu_passwd "${user}"
	fi
	
	# check if the script is running under another user
	if [ "${user}" != "$USER" ]; then
		local home=`getent passwd "${user}" | cut -d: -f6`
		local dest=${home}/`basename ${tool%/*}`
		
		# check if the home directories differ
		local f=$HOME/.ssh/authorized_keys
		if [ "${home}" != "$HOME" ]; then
			# copy existing SSH keys from the current user home directory;
			# any other files like authorized_keys2 are explicitly omitted
			# here, as they could contain pre-installed SSH keys
			if [ -s ${f} ]; then
				local d=${home}/.ssh
				sudo mkdir -p ${d}
				sudo cp -a ${f} ${d}
				sudo chown -R ${user}: ${d}
				menu_ok "${msg_user_updated_ssh//USER/${user}}"
			fi
			
			# copy script files to the selected user's home directory
			sudo cp -af ${tool%/*} ${home}
			sudo chown -R ${user}: ${dest}
		else
			sudo chown -R ${user}: ${home}
			[ -s ${f} ] && menu_ok "${msg_user_updated_ssh//USER/${user}}"
		fi
		
		menu_ok "${msg_user_updated//USER/${user}}"
		
		# continue inside the process owned by the selected user
		[ "${setup_unstaked}" == 1 ] && local arg='--unstaked'
		sudo -u ${user} sh -c "${dest}/${tool##*/} setup --quiet ${arg} -- $USER"
		exit 0
	fi
}

menu_userdel(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	[ -n "$1" ] || error ${err_arg}
	local user=$1 u
	
	# check if a deletion is allowed
	for u in $USER root; do
		if [ "${user}" == "${u}" ]; then
			menu_error "${err_userdel_denied//USER/${u}}"
			return
		fi
	done
	local f=$HOME/.ssh/authorized_keys
	[ -s "${f}" ] || { menu_error "${err_ssh_key_missing//FILE/${f%/*}}"; return; }
	
	# delete the user if confirmed
	if menu_noyes "${msg_userdel_yn//USER/${user}}"; then
		sudo deluser --remove-home ${user} || error ${err_userdel//USER/${user}}
	fi
}

menu_usermod(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	[ -n "$1" ] || error ${err_arg}
	local user=$1 u
	
	# check if a modification is allowed
	for u in $USER root; do
		if [ "${user}" == "${u}" ]; then
			menu_error "${err_usermod_denied//USER/${u}}"
			return
		fi
	done
	local f=$HOME/.ssh/authorized_keys
	[ -s "${f}" ] || { menu_error "${err_ssh_key_missing//FILE/${f%/*}}"; return; }
	
	# currently, the only supported modification is to lock the user
	if menu_noyes "${msg_usermod_lock_yn//USER/${user}}"; then
		sudo usermod -L -e 1 ${user} || error ${err_usermod//USER/${user}}
	fi
}

menu_version(){
	[ -n "$1" ] || error ${err_arg}
	local vendor=$1
	local version=$(tag2ver "$TAG")
	
	# get the version breakdown
	local options=()
	if [[ "${vendor}" == firedancer || "${vendor}" == firebam ]]; then
		version=
		if is_tag "${TAG_FD}"; then version=$(tag2ver "${TAG_FD}"); fi
	elif [[ "${vendor}" == *'relayer'* ]]; then
		version=$(tag2ver "$RELAYER_TAG")
	elif [ -f "${solana}" ]; then
		# get validators either from the cached JSON or via an RPC call
		if json_fetch 'validators' ${rpc_url} &>/dev/null; then
			get_pkg jq
			local max_stake=0 max_stake_v=${version} v
			local versions=(`cat ${validators} | jq '.stakeByVersion | to_entries[] | [.key] | @tsv' | grep -v unknown | sed -e 's/"//g' | sort -t. -k 1,1nr -k 2,2nr -k 3,3nr`)
			for v in "${versions[@]}"; do
				local active_stake=`cat ${validators} | jq ".stakeByVersion.\"${v}\".currentActiveStake"`
				if [ "${active_stake}" -gt "${max_stake}" ]; then
					max_stake=${active_stake}
					max_stake_v=${v}
				fi
			done
			for v in "${versions[@]}"; do
				local best='   ' conf=
				[ "${v}" == "${max_stake_v}" ] && best='=> '
				[ "${v}" == "${version}"     ] && conf=' (config)'
				local n_validators=`cat ${validators} | jq ".stakeByVersion.\"${v}\".currentValidators"`
				options+=(${v} "${best}v${v} - ${n_validators}${conf}")
			done
		fi
	fi
	
	if [ "${#options[@]}" -gt 0 ]; then
		get_pkg dialog
		local choice_height=$((${#options[@]}/2))
		local height=$((${choice_height}+7))
		local width=45; is_linux && width=42
		local menu=${msg_version_select//VENDOR/${vendor}}
		is_linux && local notags='--no-tags'
		REPLY=`dialog --clear \
			--keep-tite \
			--backtitle "$BACKTITLE" \
			--title "${msg_version_update}" \
			${notags} \
			--default-item "${version:-${max_stake_v}}" \
			--menu "${menu}" \
			${height} ${width} ${choice_height} \
			"${options[@]}" \
			2>&1 >/dev/tty` || return
	else
		# prompt for a version if no breakdown provided
		get_pkg dialog
		local height=8
		local width=43
		local inputbox=${msg_version_prompt//VENDOR/${vendor}}
		local default=${version}
		while ! is_ver "$REPLY"; do
			REPLY=`dialog --clear \
				--keep-tite \
				--backtitle "$BACKTITLE" \
				--title "${msg_version_update}" \
				--trim \
				--inputbox "${inputbox}" \
				${height} ${width} "${default}" \
				2>&1 >/dev/tty` || return
		done
	fi
	
	# return 0 if version provided, 1 otherwise
	[ -n "$REPLY" ] && echo "$REPLY"
}
# END menu

# BEGIN logging
rotate(){
	[ -f "$1" ] || return 0
	local mdate=`date +'%Y-%m-%d' -d @$(${cmd_mtime} $1)`
	local today=`date +'%Y-%m-%d'`
	if [ "${mdate}" != "${today}" ]; then
		LOG=y
		local str=${msg_truncated//FILE/$(basename $1)}
		truncate $1 ${log_limit} && info ${str//LIMIT/${log_limit}}
		unset LOG
	fi
}

mklog(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	[ -n "$1" -a "$1" != '-' ] || return 0
	local d=${1%/*}
	remount ${d} # mount if not mounted
	sudo mkdir -p ${d}
	[[ "${d}" == /mnt/* ]] && sudo chown -R "$USER:" ${d}
}

setup_log(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	[ -n "$1" -a "$1" != '-' ] || return 0
	
	# ensure systemd is configured
	[ -z "${systemd}" ] && error ${err_systemd}
	
	# check for a leftover
	[ -s "${oldunit}" ] && local old_unit=$(<${oldunit})
	
	get_pkg logrotate
	sudo bash -c "cat >/etc/logrotate.d/${systemd%%[-]*} <<EOF
$1 {
	rotate ${log_rotate}
	${log_period}
	missingok
	notifempty
	copytruncate
}
EOF"
	mklog $1
	sudo systemctl restart logrotate && ok || error
}
# END logging

# BEGIN start/stop/restart
wait4e(){
	[ -n "$1" ] || return 0
	
	local u=$(if_fn is_running ? localhost : "${rpc_url}")
	while true; do
		local epoch=$(curr_epoch ${u})
		local str=${msg_epoch_wait//CURR/${epoch:-0}}
		info ${str//EPOCH/$1}
		if [ "${epoch:-0}" == "$1" ]; then
			info ${msg_epoch_equal//EPOCH/$1}
			break
		elif (( ${epoch:-0} > $1 )); then
			info ${msg_epoch_greater//EPOCH/$1}
			return 1
		fi
		sleep ${poll_interval}
	done
}

wait4r(){
	if fd_enabled; then
		[ -n "${now}" ] || ! is_running || { warn "${err_fd_restart_window}"; return 2; }
		return 0
	fi
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	
	if [ -n "$1" ]; then
		# skip new snapshot check and allow 100% delinquency when
		# --min-idle-time value is overridden by the function arg
		# used by trim, restart_relayer, txvote
		local cmd="${cmd_wait} --max-delinquent-stake 100 --min-idle-time $1 --skip-new-snapshot-check"
	else
		local cmd="${cmd_wait} --max-delinquent-stake ${max_delinquent} --min-idle-time ${min_idle_time}"
		# skip new snapshot check if snapshots are disabled
		local args=$(ps_args ${validator##*/})
		[[ "${args}" =~ --no-(incremental-)?snapshots ]] && cmd+=" --skip-new-snapshot-check"
	fi
	
	[ -z "${now}" ] && is_running && ${cmd} || echo 'no-wait'
}

trim(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	local trim_lock=${PIDFILE//NAME/trim}
	# an internal call must skip an active trim, even when --force bypasses the TTL
	if ! pid_lock "${trim_lock}" 0 try; then
		log "${err_pid_exists//FILE/${trim_lock}}"
		return 0
	fi
	
	# check if the threshold is met
	if [ -f "${trimmed}" ]; then
		local mtime=$(${cmd_mtime} ${trimmed})
		local mdiff=$(($(date +%s)-$mtime))
		if (( $mdiff <= $trim_ttl-60*${trim_idle_time:-0} )); then
			local str="${msg_trim_threshold//TIME/$(elapsed $mdiff)}"
			log "${str}"
			if [ "${force}" == 1 ]; then
				warn ${str} ${tip_forced}
			else
				warn ${str} ${tip_force}
				pid_unlock "${trim_lock}"
				return
			fi
		fi
	fi
	
	# run trim
	info ${msg_trim_notice}
	local status=0
	wait4r ${trim_idle_time} && log "${msg_log_start//CLIENT/${client}}" && SECONDS=0 \
	&& ${cmd_trim} >>$LOGFILE && log "${msg_log_stop//TIME/$(elapsed $SECONDS)}" \
	&& ${sudo} touch ${trimmed} && ok || status=$?
	pid_unlock "${trim_lock}"
	return "${status}"
}

start(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	wait4e $1 || return $?
	local control_lock=${PIDFILE//NAME/validator-control} status=0
	pid_lock "${control_lock}" "${lock_timeout}"
	starter && ok || status=$?
	pid_unlock "${control_lock}"
	return "${status}"
}

stop(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	wait4e $1 || return $?
	local control_lock=${PIDFILE//NAME/validator-control} watchdog_lock=${PIDFILE//NAME/watchdog} status=0
	pid_lock "${control_lock}" "${lock_timeout}"
	pid_lock "${watchdog_lock}" "${lock_timeout}"
	stopper && ok || status=$?
	pid_unlock "${watchdog_lock}"
	pid_unlock "${control_lock}"
	return "${status}"
}

restart(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	if [ "${rpc_proxy:-0}" != 0 ]; then
		proxy_load
		rpc_proxy_ready
		rpc_proxy_unit_args || error "${err_rpc_proxy_port}"
	fi
	local control_lock=${PIDFILE//NAME/validator-control} watchdog_lock=${PIDFILE//NAME/watchdog}
	pid_lock "${control_lock}" "${lock_timeout}"
	
	if fd_enabled && { [ -n "${clean}" ] || [ "${move}" == 1 ] || [ "${link}" == 1 ]; }; then
		error "${err_fd_restart_data}"
	fi
	local confirmed=0 stake_rc=0 rc_restart_staked=0 reply
	if ! is_dryrun; then
		is_staked || stake_rc=$?
		case "${stake_rc}" in
			0)
				[ -t 0 ] || error "${err_restart_confirm}"
				read -r -p "${msg_restart_prompt} " reply && [[ ${reply} == [Yy] ]] || { pid_unlock "${control_lock}"; return 1; }
				confirmed=1;;
			1) ;;
			*) error "${err_state_unknown}";;
		esac
	fi
	# the watchdog can promote this node while we wait for the restart window
	check_restart_role(){
		is_dryrun && return 0
		local rc=0
		is_staked || rc=$?
		case "${rc}" in
			0) [ "${confirmed}" == 1 ] || error "${err_restart_confirm}"; rc_restart_staked=1;;
			1) return 0;;
			*) error "${err_state_unknown}";;
		esac
	}
	pause_peer_watchdog(){
		[ "${rc_restart_staked}" == 1 ] && [ -n "${ssh_host}" ] && [ -z "${reboot}" ] || return 0
		local state stamp stake event times ready owner token previous peer
		state=$(ssh_ "${ssh_user}" "${ssh_host}" "${ssh_port}" "${ssh_tool}" watchdog status restart) || return 1
		case "${state}" in disabled) return 0;; enabled) ;; *) return 1;; esac
		read_wd
		[ -z "${token}" ] || return 1
		token=$(date +%s)-$$
		peer=${ssh_host}
		save_wd
		ssh_ "${ssh_user}" "${ssh_host}" "${ssh_port}" "${ssh_tool}" watchdog off restart "${token}"
	}
	# prepare the cleanup
	[ "${clean}" == 'all' ] && clean='ledger,accounts,snapshots'
	local arr=(`echo ${clean} | tr ',' "\n"`) args=() d v
	for v in "${arr[@]}"; do
		for d in "${dirs[@]}"; do
			[[ "${d}" == *"${v}"* ]] && args+=("${!d}")
		done
	done
	clean_data(){
		[ "${#args[@]}" -gt 0 ] || { echo no-clean; return; }
		local d
		for d in "${args[@]}"; do
			if [ "${d}" == "${ledger}" ]; then
				${cmd_sudo} find "${ledger}" -mindepth 1 -maxdepth 1 ! -name 'vote_history-*.bin' -exec rm -rf {} +
			else
				${cmd_sudo} rm -rf "${d}"
			fi
		done
	}
	
	# prepare the move
	local cmd_move='echo no-move'
	if [ "${move}" == 1 ]; then
		if [ $# -lt 2 ]; then
			error ${err_arg_count} ${tip_help}
		else
			set -f
			local src=$1; shift
			local dest=$1; shift
			cmd_move="${cmd_sudo} mv -fv ${src} ${dest}"
			set +f
		fi
	fi
	
	# prepare the symlink
	local cmd_link='echo no-link'
	if [ "${link}" == 1 ]; then
		if [ $# -ne 2 ]; then
			error ${err_arg_count} ${tip_help}
		else
			set -f
			local target=$1; shift
			local name=$1; shift
			cmd_link="${cmd_sudo} ln -sfnv ${target} ${name}"
			set +f
		fi
	fi
	
	# prepare the reboot
	local cmd_reboot='echo no-reboot'
	if [ "${reboot}" == 1 ]; then
		cmd_reboot="${cmd_sudo} reboot"
	fi
	
	trim # trim all mounted FS
	[ -z "${now}" ] && info ${msg_restart_window}
	local status=0 watchdog_locked=0
	wait4r && pid_lock "${watchdog_lock}" "${lock_timeout}" && watchdog_locked=1 \
	&& check_restart_role && { pause_peer_watchdog || error "${err_peer_watchdog}"; } && stopper && ${cmd_move} && ${cmd_link} && clean_data && ${cmd_reboot} \
	&& pid_unlock "${watchdog_lock}" && watchdog_locked=0 && starter && ok || status=$?
	if [ "${watchdog_locked}" == 1 ]; then pid_unlock "${watchdog_lock}"; fi
	pid_unlock "${control_lock}"
	return "${status}"
}
# END start/stop/restart

# BEGIN update
save_tag(){
	# if no TAG is found, the user chose not to specify a TAG, and
	# the active_release symlink will be used to resolve the binaries
	local name=${2:-TAG}
	local f=${tool%/*}/${moniker%%[-]*}/${3:-${systemd}}.service
	sed -i --follow-symlinks "s/\(Environment=${name}=\)[^[:space:]]*/\1$1/" ${f} || error ${err_file_write//FILE/${f}}
}

update(){
	# is_linux || { warn ${err_unsupported_os}; return; }
	
	# ensure systemd is configured
	[ -z "${systemd}" ] && error ${err_systemd}
	local control_lock=${PIDFILE//NAME/validator-control}
	pid_lock "${control_lock}" "${lock_timeout}"
	
	# ensure watchdog is paused
	local watchdog_lock=${PIDFILE//NAME/watchdog}
	pid_lock "${watchdog_lock}" "${lock_timeout}"
	
	# default client: agave
	local oTAG=$TAG status=0 use_fd=0
	if [ -n "${TAG_FD}" ] || [ "${fd}" == 1 ]; then
		fd_enabled || error ${msg_pkg_disabled//PKG/fd}
		use_fd=1
		oTAG=${TAG_FD}
	fi
	local release=${oTAG}
	local branch=master
	local tags=tags
	local git=${git_anza}
	local url=${url_anza}
	local repo=agave
	set_git(){
		if [ "${use_fd}" == 1 ]; then
			[[ "${release}" == *-firebam ]] && git=${git_firebam} || git=${git_firedancer}
			repo=firedancer
			url=
		elif rakurai_enabled; then
			branch=main
			tags=release
			git=${git_rakurai}
			url=
		elif jito_enabled; then
			branch=master
			tags=tags
			git=${git_jito_solana}
			url=${url_jito}
		fi
		[ -n "${git}" ] && repo=$(echo "${git##*/}" | sed 's/\.git//g')
	}; set_git
	
	# TAG may be unset, read from systemd, or provided via CLI
	if [ -z "${version}" ]; then
		# no `version` CLI argument is provided, display the menu
		local version; version=$(menu_version ${repo}) || { local status=$?; pid_unlock "${watchdog_lock}"; pid_unlock "${control_lock}"; return "${status}"; }
		release=$(make_tag "${oTAG}" "${version}")
	else
		# `version` is provided to replace `TAG`, so drop it now
		release=$(make_tag '' "${version}")
	fi
	
	log "${msg_log_start//CLIENT/${client}}" && SECONDS=0
	if [ "${use_fd}" == 1 ]; then
		is_tag "${release}" || error "${err_version}"
		set_git
		[[ "${fd_build_jobs:-16}" =~ ^[1-9][0-9]*$ ]] || error "${err_fd_build_jobs}"
		[ -n "${git}" ] || error "${err_git_repo}"
		if is_dryrun; then
			local str=${msg_fd_build//TAG/${release}}
			info "${str//JOBS/${fd_build_jobs:-16}}"
		else
			is_linux || error "${err_unsupported_os}"
			fd_install_release "${release}" "${git}" "${tool%/*}/${repo}" || status=$?
			if [ "${status}" -eq 0 ]; then
				TAG_FD=${release}
				set_bin && set_cmd && ok "${msg_fd_selected//TAG/${release}}" || status=$?
			fi
		fi
	else
		TAG=${release}
		set_git
		# set environment
		TARGET=$HOME/.local/share/solana/install/releases/$TAG
		local parent=${TARGET%/*}
		local active=${parent//releases/active_release}
		info "TAG=$TAG"
		
		# check if it's already installed
		if [ -s "$TARGET/bin/${solana##*/}" ]; then
			local str=${err_pkg_installed//PKG/$TAG}
			if [ "${force}" == 1 ]; then
				warn ${str} ${tip_forced}
			else
				# update the systemd unit file with the new tag
				[ "$TAG" == "$oTAG" ] || save_tag $TAG
				
				# set new active_release
				symlink $TARGET ${active} || info ${err_file_exists//FILE/${active}}
				
				warn ${str} ${tip_force}
				pid_unlock "${watchdog_lock}"
				pid_unlock "${control_lock}"
				return
			fi
		fi
		
		if [ -z "${git}" ]; then
			# install binaries
			if [ -f "${installer}" ]; then
				local cmd="${installer} init $TAG"
			else
				[ -n "${url}" ] || ${err_url}
				get_pkg curl
				local res
				res=`curl -sSfL ${url//VERSION/$TAG} 2>&1` || error ${res}
				sh -c "${res}"
			fi
			export PATH="$HOME/.local/share/solana/install/active_release/bin:$PATH"
		else
			# build from source
			REPO=${tool%/*}/${repo}
			
			get_pkg curl git
			if [ ! -f "$HOME/.cargo/env" ]; then
				curl ${url_rust} -sSf | sh
				source $HOME/.cargo/env
				rustup component add rustfmt
				rustup update
				if is_macos; then
					get_pkg protobuf
				else
					sudo apt update
					sudo apt install libclang-dev libssl-dev libudev-dev pkg-config zlib1g-dev llvm clang cmake make libprotobuf-dev protobuf-compiler -y &>/dev/null
				fi
			fi
			
			if [ ! -d "$REPO/.git" ]; then
				git -C ${tool%/*} clone ${git} ${repo} --recurse-submodules
				cd $REPO
			else
				cd $REPO
				git fetch --all
				git reset --hard origin/${branch}
				git clean -fd
			fi
			export TAG=$TAG
			git checkout ${tags}/$TAG
			git submodule update --init --recursive
			
			# apply patches
			find_conf(){ find -L $1 -maxdepth 1 -type f -name '*mostly*' ! -name '*~' | sort | head -n 1; }
			PATCH=${tool%/*}/solana-patch
			PATCH_BUILD=0
			git=${git_solana_patch}
			if [ -n "${git}" ]; then
				if [ ! -d "$PATCH/.git" ]; then
					git -C ${tool%/*} clone ${git}
				else
					# find the patch config
					local f=$(find_conf $PATCH)
					
					# update the patch repo
					cd $PATCH
					git fetch origin
					git reset --hard origin/master
					git clean -fd
					cd $REPO
					
					# remove the patch config if it was missing before update
					if [ -z "${f}" ]; then
						f=$(find_conf $PATCH)
						rm -fv ${f}
					fi
				fi
			fi
			local p=$PATCH/$TAG
			if [ -d "${p}" ]; then
				find -L ${p} -type f -name '*.rs' | while read f; do
					local t=$REPO${f//${p}/}
					mkdir -p ${t%/*}
					cp -av ${f} ${t}
				done
			fi
			if [ -f "${p}.sh" ]; then
				info ${msg_patch_found//FILE/${p##*/}.sh}
				source ${p}.sh
				info ${msg_patch_applied}
			fi
			
			if [ "$PATCH_BUILD" != 1 ]; then
				# build & make install
				local install_args=()
				if [ "${setup_cli_full}" != 1 ]; then
					install_args+=(--no-build-dev-bins --no-build-deprecated-bins)
				fi
				CI_COMMIT=$(git rev-parse HEAD) scripts/cargo-install-all.sh "${install_args[@]}" "$TARGET"
			fi
			
			# set new active_release
			symlink $TARGET ${active} || info ${err_file_exists//FILE/${active}}
		fi
		
		# update the systemd unit file with the new tag
		${cmd:-echo no-init} && save_tag $TAG && set_bin && set_cmd && ok
	fi
	log "${msg_log_stop//TIME/$(elapsed $SECONDS)}"
	
	# resume watchdog
	[ -n "${watchdog_lock}" ] && pid_unlock ${watchdog_lock}
	
	# restart when called from CLI while not staked
	if [ "${use_fd}" != 1 ]; then
		local stake_rc=0
		is_staked || stake_rc=$?
		[ "${stake_rc}" -eq 1 ] && is_main && is_running && restart || :
	fi
	
	unset PATCH PATCH_BUILD REPO TARGET
	pid_unlock "${control_lock}"
	return "${status}"
}
# END update

# BEGIN firedancer
fd_enabled(){ [ -n "${TAG_FD}" ]; }

# read explicit UDP listeners from the template before applying UFW rules
fd_udp_ports(){
	awk '
		BEGIN {
			want["gossip.port"] = want["tiles.quic.regular_transaction_listen_port"] = 1
			want["tiles.quic.quic_transaction_listen_port"] = want["tiles.shred.shred_listen_port"] = 1
			want["tiles.repair.repair_client_listen_port"] = want["tiles.repair.repair_serve_listen_port"] = 1
		}
		{ sub(/#.*/, ""); gsub(/[[:space:]]/, "") }
		/^\[.*\]$/ { section = substr($0, 2, length($0)-2); next }
		/=/ {
			split($0, pair, "="); key = section "." pair[1]
			if (key == "tiles.rserve.repair_serve_listen_port") key = "tiles.repair.repair_serve_listen_port"
				if (key == "tiles.repair.repair_intake_listen_port") key = "tiles.repair.repair_client_listen_port"
			if (key in want || key == "development.votor.quic_server_listen_port") {
				if (seen[key]++ || pair[2] !~ /^[0-9]+$/ || pair[2]+0 < 1 || pair[2]+0 > 65535) exit 1
				print pair[2]
			}
		}
		END { for (key in want) if (!seen[key]) exit 1 }
	' "${fd_conf}"
}

fd_mem(){
	fd_enabled || error "${msg_pkg_disabled//PKG/fd}"
	[ -x "${fd_bin}" ] || error "${err_file_read//FILE/${fd_bin}}"
	local opt
	for opt in "$@"; do
		case "${opt}" in --sort|--json) ;; *) error "${err_opt_unknown//OPT/${opt}}";; esac
	done
	"${fd_bin}" mem "$@" --config "${fd_conf}"
}

fd_monitor(){
	fd_enabled || error "${msg_pkg_disabled//PKG/fd}"
	[ -x "${fd_bin}" ] || error "${err_file_read//FILE/${fd_bin}}"
	${cmd_sudo} "${fd_bin}" monitor --config "${fd_conf}"
}

# stage the validated binary before activating the release
fd_install_release()(
	local tag=$1 git=$2 repo=$3 parent=$HOME/.local/share/solana/fd
	local source_tag=${tag%-firebam}
	local target=${parent}/${tag} active=${parent}/active_release previous= stage
	mkdir -p "${parent}" || exit 1
	stage=$(mktemp -d "${parent}/.install.XXXXXXXX") || exit 1
	trap 'rm -rf -- "${stage}"' EXIT
	if [ -L "${active}" ]; then
		previous=$(readlink "${active}") || exit 1
	elif [ -e "${active}" ]; then
		error "${err_fd_active_symlink//PATH/${active}}"
	fi
	[ ! -L "${target}" ] && [ ! -L "${target}/bin" ] || error "${err_fd_release_symlink//PATH/${target}}"
	
	if [ "${force}" == 1 ] || ! "${target}/bin/firedancer" version >/dev/null 2>&1; then
		local built
		get_pkg curl git || exit 1
		if [ -e "${repo}/.git" ]; then
			git -C "${repo}" fetch "${git}" "refs/tags/${source_tag}:refs/tags/${source_tag}" || exit 1
		else
			git clone --branch "${source_tag}" -- "${git}" "${repo}" || exit 1
		fi
		
		cd "${repo}" || exit 1
		git diff --quiet HEAD -- || error "${err_fd_dirty//TAG/${tag}}"
		git checkout --detach "refs/tags/${source_tag}" || exit 1
		git submodule update --init --recursive || exit 1
		./deps.sh || exit 1
		make -j"${fd_build_jobs:-16}" firedancer || exit 1
		built=build/firedancer
		[ -x "${built}" ] || built=build/native/gcc/bin/firedancer
		mkdir "${stage}/bin" && install -m 755 "${built}" "${stage}/bin/firedancer" || exit 1
		"${stage}/bin/firedancer" version || exit 1
		mkdir -p "${target}/bin" && mv -Tf "${stage}/bin/firedancer" "${target}/bin/firedancer" || exit 1
	fi
	grep -Eq '^#?TAG_FD[[:space:]]*=' "${CFGFILE}" || error "${err_fd_config_tag//FILE/${CFGFILE}}"
	ln -s "${target}" "${stage}/active" && mv -Tf "${stage}/active" "${active}" || exit 1
	if ! (save_conf TAG_FD "${tag}"); then
		if [ -n "${previous}" ]; then
			ln -s "${previous}" "${stage}/previous" && mv -Tf "${stage}/previous" "${active}" || error "${err_fd_restore//PATH/${active}}"
		else
			unlink "${active}" || exit 1
		fi
		exit 1
	fi
)
# END firedancer

# BEGIN rakurai
rakurai_enabled(){ is_tag $TAG rakurai; }
rakurai_status(){
	rakurai_enabled || error ${msg_pkg_disabled//PKG/rakurai}
	date
	for p in "block time" "Banking packet delay" "rakurai_status"; do
		line=$(grep "$p" ${log} | tail -n1)
		echo "$p: ${line:-not found}"
	done
}
# END rakurai

# BEGIN jito-solana
jito_enabled(){ is_tag $TAG jito || rakurai_enabled; }
jito_reload(){
	jito_enabled || error ${err_version}
	is_running   || error ${err_not_allowed//COND/running}
	set_arg(){ empty "$1" && echo '""' || echo "$1"; }
	[ -n "${block_engine_url}" ]       && ${cmd_user} ${env_keep} ${validator} -l ${ledger} set-block-engine-config --block-engine-url "$(set_arg ${block_engine_url})"
	[ -n "${shred_receiver_address}" ] && ${cmd_user} ${env_keep} ${validator} -l ${ledger} set-shred-receiver-address --shred-receiver-address "$(set_arg ${shred_receiver_address})"
	[ -n "${relayer_url}" ]            && ${cmd_user} ${env_keep} ${validator} -l ${ledger} set-relayer-config --relayer-url "$(set_arg ${relayer_url})"
	[ -n "${bam_url}" ]                && ${cmd_user} ${env_keep} ${validator} -l ${ledger} set-bam-config --bam-url "$(set_arg ${bam_url})"
	ok ${msg_pkg_configured//PKG/}
}
# END jito-solana

# BEGIN jito-relayer
relayer_running(){ is_linux && ${cmd_relayer_status} &>/dev/null; }
relayer_enabled(){ jito_enabled && is_tag $RELAYER_TAG; }
relayer_required(){ relayer_enabled && [[ "${relayer_url}" == *'127.0.0.1'* ]]; }
relayer(){
	is_linux || { warn ${err_unsupported_os}; return; }
	
	if [ "$1" == 'status' ]; then
		${cmd_relayer_status}
		return 0
	fi
	
	[ -f "${relayer}" ] || error ${msg_pkg_disabled//PKG/relayer}
	
	# get the external IP address
	local wanip; wanip=$(get_wanip) || error ${err_wanip}
	
	# add args from CLI
	local args=("--public-ip ${wanip}")
	[ -n "${block_engine_url}" ] && args+=("--block-engine-url ${block_engine_url}")
	
	# run the relayer
	log "${msg_log_start//CLIENT/${client}}" && ok
	exec ${relayer} "$@" $(implode ' ' "${args[@]}")
}

restart_relayer(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	[ -f "${relayer}" ] || error ${msg_pkg_disabled//PKG/relayer}
	local relayer_lock=${PIDFILE//NAME/relayer-control} status=0
	pid_lock "${relayer_lock}" "${lock_timeout}"
	
	# The validator will only connect to the relayer after 60s of successful
	# heartbeats. This is to avoid connection and gossip thrashing.
	local min_idle_time=2
	
	# can be safely restarted while the validator isn't producing blocks
	[ -z "${now}" ] && info ${msg_restart_window}
	wait4r ${min_idle_time} && ${cmd_reload} && ${cmd_relayer_restart} && ok || status=$?
	pid_unlock "${relayer_lock}"
	return "${status}"
}

update_relayer(){
	# is_linux || { warn ${err_unsupported_os}; return; }
	relayer_enabled || error ${msg_pkg_disabled//PKG/relayer}
	
	# ensure relayerd is configured
	[ -z "${relayerd}" ] && error ${err_systemd}
	local relayer_lock=${PIDFILE//NAME/relayer-control}
	pid_lock "${relayer_lock}" "${lock_timeout}"
	
	# client: jito-relayer
	local oTAG=$RELAYER_TAG
	local branch=master
	local tags=tags
	local git=${git_jito_relayer}
	[ -n "${git}" ] || error ${err_git_repo}
	local repo=$(echo "${git##*/}" | sed 's/\.git//g')
	
	# TAG may be unset, read from systemd, or provided via CLI
	if [ -z "${version}" ]; then
		# no `version` CLI argument is provided, display the menu
		local version; version=$(menu_version ${repo}) || { local status=$?; pid_unlock "${relayer_lock}"; return "${status}"; }
		RELAYER_TAG=$(make_tag $RELAYER_TAG ${version})
	else
		# `version` is provided to replace `RELAYER_TAG`, so drop it now
		RELAYER_TAG=$(make_tag '' ${version})
	fi
	
	# set environment
	TARGET=$HOME/.local/share/solana/relayer/$RELAYER_TAG
	local parent=${TARGET%/*}
	local active=${parent}/active_release # relayer has its own active_release
	info "RELAYER_TAG=$RELAYER_TAG"
	
	# check if it's already installed
	if [ -s "$TARGET/${relayer##*/}" ]; then
		local str=${err_pkg_installed//PKG/$RELAYER_TAG}
		if [ "${force}" == 1 ]; then
			warn ${str} ${tip_forced}
		else
			# update the systemd unit file with the new tag
			[ "$RELAYER_TAG" == "$oTAG" ] || save_tag $RELAYER_TAG 'TAG' ${relayerd}
			
			# set new active_release
			symlink $TARGET ${active} || info ${err_file_exists//FILE/${active}}
			
			warn ${str} ${tip_force}
			pid_unlock "${relayer_lock}"
			return
		fi
	fi
	
	log "${msg_log_start//CLIENT/${client}}" && SECONDS=0
	
	# build from source
	REPO=${tool%/*}/${repo}
	get_pkg curl git
	if [ ! -f "$HOME/.cargo/env" ]; then
		curl ${url_rust} -sSf | sh
		source $HOME/.cargo/env
		rustup component add rustfmt
		rustup update
		if is_macos; then
			pkg_get protobuf
		else
			sudo apt update
			sudo apt install libclang-dev libssl-dev libudev-dev pkg-config zlib1g-dev llvm clang cmake make libprotobuf-dev protobuf-compiler -y &>/dev/null
		fi
	fi
	
	if [ ! -d "$REPO/.git" ]; then
		git -C ${tool%/*} clone ${git} --recurse-submodules
		cd $REPO
	else
		cd $REPO
		git fetch --all
		git reset --hard origin/${branch}
		git clean -fd
	fi
	
	export RELAYER_TAG=$RELAYER_TAG
	git checkout ${tags}/$RELAYER_TAG
	git submodule update --init --recursive
	cargo b --release # build
	
	# make install
	mkdir -p $TARGET
	cp -au $REPO/target/release/jito-transaction-relayer $TARGET
	
	# set new active_release
	symlink $TARGET ${active} || info ${err_file_exists//FILE/${active}}
	
	# update the systemd unit file with the new tag
	save_tag $RELAYER_TAG 'TAG' ${relayerd} && set_bin && ok
	log "${msg_log_stop//TIME/$(elapsed $SECONDS)}"
	
	# restart when called from CLI while not staked
	local stake_rc=0
	is_staked || stake_rc=$?
	[ "${stake_rc}" -eq 1 ] && is_main && relayer_running && restart_relayer || :
	
	unset REPO TARGET
	pid_unlock "${relayer_lock}"
}
# END jito-relayer

# BEGIN doublezero
dz_enabled(){ [ "${dz_enabled}" == 1 ]; }
dz_init(){
	is_staked || { [ "$?" -eq 1 ] || error "${err_state_unknown}"; error ${err_unstaked}; }
	
	local opt="-u ${moniker} -k ${staked}"
	local pubkey=$(pubkey ${staked})
	local address=`${dz} address`
	if [ -n "${ssh_bind}" ]; then
		local arg="--backup-validator-ids ${ssh_bind}"
		local arg2=",backup_ids=${ssh_bind}"
	fi
	
	# attest validator ownership
	${dz_solana} passport find-validator -u ${moniker}
	
	# prepare the connection
	${dz_solana} passport prepare-validator-access -u ${moniker} --doublezero-address ${address} --primary-validator-id ${pubkey} ${arg}
	
	# generate the signature
	local sig=`${solana} sign-offchain-message service_key=${address}${arg2} -k ${staked}`
	
	# initiate a connection request
	${dz_solana} passport request-validator-access ${opt} --doublezero-address ${address} --primary-validator-id ${pubkey} ${arg} --signature ${sig} \
		&& ok || err
}

pda_fetch(){
	[ -n "${quiet}" ] && local arg='-b' || local arg=
	${dz_solana} revenue-distribution fetch validator-deposits -u ${moniker} -n $(pubkey ${staked}) ${arg}
}

pda_fund(){
	LOG=y
	
	# set SMS settings
	SENDER=$(mkalias $(pubkey ${unstaked}))
	
	local opt="-u ${moniker} -k ${staked}"
	local pubkey=$(pubkey ${staked})
	local arg resp str
	if [ `echo "${1:-0} >= 0.000000001" | bc` == 1 ]; then
		arg="--fund ${1}"
		str=${msg_dz_pda_fund_yn//AMOUNT/${1}}
	else
		arg='--initialize'
		str=${msg_dz_pda_init_yn}
	fi
	
	read -p "${str}" REPLY </dev/tty
	if [[ $REPLY =~ ^[Yy](es)?$ ]]; then
		resp=`${dz_solana} revenue-distribution validator-deposit ${opt} -n ${pubkey} ${arg} 2>&1` || error "${resp}"
		quiet=1; resp=$(pda_fetch) || error "${resp}"
		SMS=y; info "paid=${1:-0},pda=${resp}"; unset SMS
	else
		info ${msg_aborted}
	fi
	
	unset LOG
}

pda_fees(){
	# verify `moniker`
	[ "${moniker}" != 'mainnet-beta' ] && error ${err_unsupported_cluster}
	
	# verify `dz_fees_allow`
	assert_allowed ${dz_fees_allow}
	
	LOG=y
	
	# look `dz_fees_epoch_offset` epochs back
	local u=$(if_fn is_running ? localhost : "${rpc_url}")
	local offset=${1:-${dz_fees_epoch_offset}}
	local epoch=$(curr_epoch ${u})
	is_num ${epoch} || error ${err_arg} # need more specific error here
	if [ "${epoch}" -gt "${offset}" ]; then
		epoch=$((${epoch}-${offset}))
	fi
	
	# fetch doublezero fees for `epoch`
	local url=${dz_fees//EPOCH/${epoch}}
	local out=${dz_fees_csv//EPOCH/${epoch}}
	file_fetch ${url} ${out} -1 || return 1
	
	# calculate the amount due
	local pubkey=$(pubkey ${staked}) pda
	quiet=1; pda=$(pda_fetch) || error "${pda}"
	is_num ${pda} || error ${err_arg_numeric//ARG/pda}
	local lamports=`cat ${out} | grep ${pubkey} | awk -F, '$3 ~ /^[0-9]+$/ { print $3 }'`
	local fees=`echo "scale=9; ${lamports:-0}/1000000000" | bc | xargs printf '%.9f'`
	local debt=`echo "${fees:-0}-${pda:-0}" | bc | xargs printf '%.9f'`
	local fund=$(if_num $(echo "${debt} > 0" | bc) ? Y : N)
	info "epoch=${epoch},due=${fees},pda=${pda},debt=${debt},fund=${fund}"
	
	# ensure the PDA needs funding
	if [ "${fund}" == N ]; then
		local str=${err_dz_pda_funded}
		[ "${force}" == 1 ] && warn ${str} ${tip_forced} || { warn ${str} ${tip_force}; return; }
	fi
	
	# ensure the PDA is empty
	if [ `echo "${pda} > 0" | bc` == 1 ]; then
		local str=${err_dz_pda_not_empty}
		[ "${force}" == 1 ] && warn ${str} ${tip_forced} || { warn ${str} ${tip_force}; return; }
	fi
	
	# fund the PDA
	local cmd=$(if_str "${cron}" ? yes : ':')
	${cmd} | pda_fund $(if_str "${force}" ? ${fees} : ${debt})
	
	unset LOG
}

dz_restart(){ ${cmd_reload} && ${cmd_dz_restart}; }
dz_setup(){
	# check if it's already installed
	if [ -f "${dz}" ]; then
		local str=${err_pkg_installed//PKG/doublezero}
		[ "${force}" == 1 ] && warn ${str} ${tip_forced} || { warn ${str} ${tip_force}; return; }
	else
		# install DoubleZero
		curl -1sLf ${url_doublezero} | sudo -E bash
		get_pkg doublezero
	fi
	
	# create the DoubleZero config directory
	mkdir -p $HOME/.config/doublezero
	
	# ensure the DoubleZero keypair exists
	local f=${dz_keypair}
	if [ ! -f "${f}" ]; then
		info ${msg_setup_dz_keypair}
		mkdir -p ${f%/*}
		info `${dz} keygen -o ${f}`
		chmod 600 ${f}
	else
		local address=`${dz} address`
		local str=${msg_setup_keypair//PUBKEY/${address}}
		info ${str//TYPE/doublezero}
	fi
	
	# make `dz_keypair` a symlink to the DoubleZero default keypair
	ln -s ${dz_keypair} $HOME/.config/doublezero/id.json 2>/dev/null || :
	
	# configure the environment
	local d=/etc/systemd/system/doublezerod.service.d
	sudo mkdir -p ${d}
	sudo tee "${d}/override.conf" >/dev/null <<EOF
[Service]
TimeoutStartSec=infinity
ExecStart=
ExecStartPre=/bin/bash -c 'until curl -fsS -X POST -H "Content-Type: application/json" -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"getHealth\"}" http://localhost:${rpc_port} >/dev/null; do sleep 2; done'
ExecStart=/usr/bin/doublezerod -sock-file /run/doublezerod/doublezerod.sock -env ${moniker}
EOF
	${dz} config set --env ${moniker} >/dev/null
	info "${msg_pkg_configured//PKG/${dz_systemd}} for ${moniker}"
	
	ok ${msg_pkg_installed//PKG/doublezero}
}

dz_user_list(){ local address=`${dz} address`; ${dz} user list | grep "${address}"; }
dz(){
	is_dryrun || is_linux || error ${err_unsupported_os}
	dz_enabled || error ${msg_pkg_disabled//PKG/doublezero}
	
	# process the subcommand
	case "$1" in
	address|balance|latency|status)
		${dz} "$1";;
	up)
		${sudo} bash -c "${dz_up}";;
	down)
		${sudo} bash -c "${dz_down}";;
	pda)
		pda_fetch;;
	fees)
		pda_fees ${2:-};;
	fund)
		pda_fund ${2:-};;
	init)
		dz_init;;
	setup)
		dz_setup;;
	restart)
		dz_restart;;
	user)
		dz_user_list;;
	*)
		[ -z "$1" ] && ${dz} status || error ${err_arg};;
	esac
}
# END doublezero

# BEGIN setup
setup(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	LOG=y
	
	if [ "${rpc_proxy:-0}" != 0 ]; then proxy_load; rpc_proxy_ready; fi
	
	# reconfigure
	[ $# -eq 0 ] && menu_useradd || { menu_usermod $1 && menu_userdel $1; }
	menu_moniker && menu_governor && menu_systemd && read_systemd && read_relayerd && set_bin && set_cmd
	
	# ensure systemd is configured
	[ -z "${systemd}" ] && error ${err_systemd}
	
	local started=`date +%s`
	log "${msg_log_start//CLIENT/${client}}"
	
	# prevent validator services from being restarted by needrestart
	cp_conf /etc/needrestart/conf.d/${pkg_name}.conf ||:
	info ${msg_pkg_configured//PKG/needrestart}
	
	# do a system update first
	sudo apt update && sudo apt upgrade && sudo apt autoremove
	
	# BEGIN security
	if [ "${setup_sshd}" == 1 -a -s "$HOME/.ssh/authorized_keys" ]; then
		# remove pre-installed SSH keys if not root
		local f=authorized_keys*
		if [ "$USER" != 'root' ]; then
			sudo find /root/.ssh -type f -name ${f} ! -name '*~' -print0 | xargs -0I {} sudo mv -n {}{,~} || :
		fi
		
		# set the correct permissions
		local d=$HOME/.ssh
		[ -d ${d} ] && chmod 700 ${d} && chmod 600 ${d}/*
		
		# copy over the provided config and restart SSH
		cp_conf /etc/ssh/sshd_config && sudo systemctl restart ssh
		
		# create the privilege separation directory if not created due to not
		# restarting SSH after upgrade -- cp_conf() returned 1 for no changes
		local d=/run/sshd
		sudo sshd -T 2>&1 | grep -q "directory: ${d}" && sudo mkdir -p ${d}
		
		# verify no password-authentication is allowed
		sudo sshd -T 2>&1 | grep -q '.*password.* no' || error ${err_sshd_misconfigured}
		info ${msg_pkg_configured//PKG/sshd}
	fi
	if [ "${setup_ufw}" == 1 ]; then
		local fd_ports
		if fd_enabled; then fd_ports=$(fd_udp_ports) || error "${err_fd_ports//FILE/${fd_conf}}"; fi
		get_pkg ufw
		
		# cleanup
		# TODO: ufw_purge_unlisted # except the current ${client}
		ufw_purge_unbound
		
		# apply custom iptables rules that are processed before the main rules
		local f=/etc/ufw/before.rules
		local src=${f} res
		if [ "${setup_ufw_before}" == 1 ] && ! fd_enabled; then
			if jito_enabled; then
				if relayer_required; then
					src+='.jito-relayer'
				else
					src+='.jito-solana'
				fi
			else
				src+='.agave'
			fi
		fi
		# run cp_conf() in a subshell for possibly missing files
		res=$(cp_conf ${src} ${f}) && local reload=1
		[ -n "${res}" ] && echo ${res}
		
		# allow SSH
		local port=`grep Port /etc/ssh/sshd_config | awk '{print $2}'`
		local any="allow ${port:-22}/tcp"
		if [ -z "${setup_ufw_ssh}" ]; then
			sudo ufw ${any} comment 'ssh'
		else
			local ips=(`echo ${setup_ufw_ssh} | tr ',' "\n"`) ip
			for ip in "${ips[@]}"; do
				is_ip ${ip} || is_cidr ${ip} || continue
				sudo ufw allow from ${ip} to any port ${port:-22} proto tcp comment 'ssh'
			done
			yes | sudo ufw delete ${any}
			yes | sudo ufw delete ${any//allow/limit}
		fi
		
		if fd_enabled; then
			local port
			for port in ${fd_ports}; do
				sudo ufw allow "${port}/udp" comment 'solana_fd' || return $?
			done
		else
			# allow solana_rpc
			local any="allow ${rpc_port}/tcp"
			if [ -z "${setup_ufw_rpc}" ]; then
				sudo ufw ${any} comment 'solana_rpc'
			else
				local ips=(`echo ${setup_ufw_rpc} | tr ',' "\n"`) ip
				for ip in "${ips[@]}"; do
					is_ip ${ip} || is_cidr ${ip} || continue
					sudo ufw allow from ${ip} to any port ${rpc_port} proto tcp comment 'solana_rpc'
				done
				yes | sudo ufw delete ${any}
				yes | sudo ufw delete ${any//allow/limit}
			fi
			
			# allow solana_ws
			local ws_port=$((${rpc_port}+1))
			local any="allow ${ws_port}/tcp"
			if [ -z "${setup_ufw_ws}" ]; then
				sudo ufw ${any} comment 'solana_ws'
			else
				local ips=(`echo ${setup_ufw_ws} | tr ',' "\n"`) ip
				for ip in "${ips[@]}"; do
					is_ip ${ip} || is_cidr ${ip} || continue
					sudo ufw allow from ${ip} to any port ${ws_port} proto tcp comment 'solana_ws'
				done
				yes | sudo ufw delete ${any}
				yes | sudo ufw delete ${any//allow/limit}
			fi
			
			# allow solana_gossip
			if is_port "${gossip_port}"; then
				sudo ufw allow ${gossip_port}/udp comment 'solana_gossip'
			fi
			
			# allow solana_dynamic
			if [[ "${dynamic_port_range}" =~ ^([0-9]{1,5})-([0-9]{1,5})$ ]]; then
				local min=${BASH_REMATCH[1]}
				local max=${BASH_REMATCH[2]}
				is_port "${min}" && is_port "${max}" && (($min <= $max)) || error ${err_port//PORT/dynamic_port_range}
				sudo ufw allow ${min}:${max}/udp comment 'solana_dynamic'
			fi
		fi
		
		# allow jito-relayer
		# relayer 11226/tcp (grpc_bind_port) to run on a separate host
		# relayer 11228:11229/udp (tpu_quic_port:tpu_quic_forward_port)
		local tpu_quic="allow 11228:11229/udp"
		if ! fd_enabled && relayer_required; then
			sudo ufw ${tpu_quic} comment 'solana_tpu_quic'
		else
			yes | sudo ufw delete ${tpu_quic}
		fi
		
		# allow doublezero
		# DoubleZero uses link-local address space: 169.254.0.0/16 for
		# the GRE tunnel between a validator and the DoubleZero Device
		local dz_i="allow in proto tcp from 169.254.0.0/16 to 169.254.0.0/16 port 179"
		local dz_o="allow out proto tcp from 169.254.0.0/16 to 169.254.0.0/16 port 179"
		# allow DoubleZero Liveness Manager on doublezero0 (44880/udp)
		local dz_lm_i="allow in on doublezero0 to any port 44880 proto udp"
		local dz_lm_o="allow out on doublezero0 to any port 44880 proto udp"
		if dz_enabled; then
			yes | sudo ufw delete deny out from any to 169.254.0.0/16
			sudo ufw ${dz_i}    comment 'solana_dz'
			sudo ufw ${dz_o}    comment 'solana_dz'
			sudo ufw ${dz_lm_i} comment 'solana_dz_lm'
			sudo ufw ${dz_lm_o} comment 'solana_dz_lm'
		else
			yes | sudo ufw delete ${dz_i}
			yes | sudo ufw delete ${dz_o}
			yes | sudo ufw delete ${dz_lm_i}
			yes | sudo ufw delete ${dz_lm_o}
		fi
		
		# block outgoing traffic to private networks
		sudo ufw deny out from any to 10.0.0.0/8     comment 'private'
		sudo ufw deny out from any to 100.64.0.0/10  comment 'private'
		sudo ufw deny out from any to 102.0.0.0/8    comment 'private'
		# blocking 169.254.0.0/16 inside a VM could block DNS resolution
		is_virt || sudo ufw deny out from any to 169.254.0.0/16 comment 'private'
		sudo ufw deny out from any to 172.16.0.0/12  comment 'private'
		sudo ufw deny out from any to 192.168.0.0/16 comment 'private'
		sudo ufw deny out from any to 198.18.0.0/15  comment 'private'
		
		[ "${reload}" == 1 ] && sudo ufw reload
		sudo ufw status | grep -q inactive && sudo ufw enable
		sudo ufw status
		info ${msg_pkg_configured//PKG/ufw}
	fi
	if [ "${setup_f2b}" == 1 ]; then
		get_pkg fail2ban
		cp_conf /etc/fail2ban/jail.local && sudo systemctl enable --now fail2ban
		info ${msg_pkg_enabled//PKG/fail2ban}
	fi
	if [ "${setup_sudoers}" == 1 ]; then
		local f=/etc/sudoers.d/00-solana
		cp_conf ${f} && echo -e "$USER ALL=(ALL) NOPASSWD: ${tool}" | sudo tee -a ${f}
		sudo test -f "${f}" && sudo chmod 440 ${f}
		
		# `sudo -l -U $USER` may be unreliable with a pre-installed NOPASSWD:ALL
		# rule, so add the user to the sudoers group before commenting it out to
		# avoid losing sudo access
		sudo usermod -aG ${sudoers} $USER || error ${err_useradd_sudo//USER/$USER}
		for f in /etc/sudoers /etc/sudoers.d/90-cloud-init-users; do
			if sudo test -f "${f}"; then
				info ${msg_sudo_revoke//FILE/${f}}
				sudo sed -e "/$USER[[:space:]]*ALL=/ s/^#*/#/" -i --follow-symlinks ${f}
			fi
		done
		
		info ${msg_pkg_configured//PKG/sudoers}
	fi
	# END security
	
	# solana-cli
	if [ "${setup_cli}" == 1 ]; then
		update # install the binaries
		
		# configure Solana CLI
		${solana} config set --url ${url_rpc//MONIKER/${moniker}}
		
		# ensure the vote_acc keypair exists
		local f=${vote_acc}
		if [ ! -f "${f}" ]; then
			info ${msg_setup_vote_acc}
			mkdir -p ${f%/*}
			info `${cmd_keygen} -o ${f}`
			chmod 600 ${f}
		else
			local pubkey=$(pubkey ${f})
			local str=${msg_setup_keypair//PUBKEY/${pubkey}}
			info ${str//TYPE/vote account}
		fi
		
		# ensure the staked keypair exists
		local f=${staked}
		if [ "${setup_unstaked}" == 1 ]; then
			info ${msg_setup_notice}
		elif [ ! -f "${f}" ]; then
			info ${msg_setup_staked}
			mkdir -p ${f%/*}
			info `${cmd_keygen} -o ${f}`
			chmod 600 ${f}
		else
			local pubkey=$(pubkey ${f})
			local str=${msg_setup_keypair//PUBKEY/${pubkey}}
			info ${str//TYPE/staked keypair}
		fi
		
		# ensure the unstaked keypair exists
		local f=${unstaked}
		if [ -n "${f}" ]; then
			if [ ! -f "${f}" ]; then
				info ${msg_setup_unstaked}
				mkdir -p ${f%/*}
				info `${cmd_keygen} -o ${f}`
				chmod 600 ${f}
			fi
			local pubkey=$(pubkey ${f})
			local str=${msg_setup_bind//PUBKEY/${pubkey}}
			info ${str//HOST/$(get_wanip)}
		fi
		
		# make the validator keypair a symlink to the staked keypair
		# ln --force may only be needed when switching monikers
		# a relative path is best for switching users by setup()
		[ "${staked%/*}" == "${keypair%/*}" ] && local staked=${staked##*/} # make it relative
		[ "${setup_unstaked}" == 1 ] && local flag='-f'
		ln -s ${flag} ${staked} ${keypair} 2>/dev/null || :
		ln -s ${keypair} $HOME/.config/solana/id.json 2>/dev/null || :
		find -L ${keypair%/*} -type f -print0 | xargs -0 chmod 600
		
		# install the systemd unit file
		local f=${tool%/*}/${moniker%%[-]*}/${systemd}.service
		[ -s "${f}" ] || error ${err_file_read//FILE/${f}}
		sudo ln -sf ${f} /etc/systemd/system/${systemd}.service
		${cmd_reload} && sudo systemctl enable ${systemd}
		info ${msg_pkg_enabled//PKG/${systemd}.service}
		
		# remove unused systemd unit file(s)
		local files=(/etc/systemd/system/solana*.service)
		for f in "${files[@]}"; do
			local unit=`basename ${f} .service`
			if [ "${unit}" != "${systemd}" ]; then
				sudo systemctl disable ${unit} && echo "${unit}" >${oldunit}
				info ${msg_pkg_disabled//PKG/${unit}.service}
			fi
		done
	fi
	
	# jito-relayer
	if [ "${setup_relayer}" == 1 ] && relayer_enabled; then
		get_pkg chrony
		
		# copy over the provided config and restart chrony
		cp_conf /etc/chrony/chrony.conf && sudo systemctl restart chrony
		info ${msg_pkg_enabled//PKG/chrony}
		
		unset version # trigger menu_version to be invoked
		update_relayer # install the binaries
		
		# generate the authentication keypair if missing
		local f=${relayer_keypair%/*}/relayer-keypair-${moniker%%[-]*}.json
		if [ ! -f "${relayer_keypair}" -a ! -f "${f}" ]; then
			mkdir -p ${f%/*}
			info `${cmd_keygen} -o ${f}`
			local pubkey=$(pubkey ${f})
			local str=${msg_setup_relayer//PUBKEY/${pubkey}}
			info ${str//MONIKER/${moniker}}
		fi
		
		# make the relayer keypair a symlink to the authentication keypair
		# ln --force may only be needed when switching monikers
		# a relative path is best for switching users by setup()
		ln -s ${f##*/} ${relayer_keypair} 2>/dev/null || :
		
		# generate a pair of JWT tokens if not exist
		if [ ! -f "${signing_key_pem}" ]; then
			mkdir -p ${signing_key_pem%/*} ${verifying_key_pem%/*}
			openssl genrsa --out ${signing_key_pem}
			openssl rsa --in ${signing_key_pem} --pubout --out ${verifying_key_pem}
			info ${msg_jwt_generated}
		fi
		
		# keyfiles could be stored in different locations
		chmod 600 ${relayer_keypair%/*}/*.json ${signing_key_pem} ${verifying_key_pem}
		
		if relayer_required; then
			# install the systemd unit file
			local f=${tool%/*}/${moniker%%[-]*}/${relayerd}.service
			[ -s "${f}" ] || error ${err_file_read//FILE/${f}}
			sudo ln -sf ${f} /etc/systemd/system/${relayerd}.service
			${cmd_reload} && sudo systemctl enable ${relayerd}
			info ${msg_pkg_enabled//PKG/${relayerd}.service}
		fi
	fi
	
	# install crontab
	local f=${tool%/*}/crontab
	if [ "${setup_cron}" == 1 -a -s "${f}" ]; then
		[ ! -f "${f}.bak" ] && { crontab -l >${f}.bak || :; }
		local tmp=`mktemp /tmp/${pkg_name}.XXXXXX`
		cat ${f}.bak ${f} >${tmp} && crontab ${tmp} && rm -f ${tmp} \
		&& sudo systemctl restart cron \
		&& info ${msg_pkg_installed//PKG/crontab}
		
		# disable fstrim.timer (replaced by cron)
		local timer=fstrim.timer
		sudo systemctl status ${timer} &>/dev/null \
		&& sudo systemctl disable --now ${timer} \
		&& info ${msg_pkg_disabled//PKG/${timer}}
	fi
	
	# configure logrotate (after systemd)
	if [ -n "${log}" -a "${log}" != '-' ]; then
		setup_log ${log}
		info ${msg_pkg_configured//PKG/logrotate}
	fi
	
	# install .bash_aliases
	if [ "${setup_bash_aliases}" == 1 ]; then
		ln -s ${tool%/*}/.bash_aliases $HOME/.bash_aliases 2>/dev/null || :
		source $HOME/.bash_aliases
		info ${msg_pkg_installed//PKG/bash_aliases}
	fi
	
	# install solana-snapshot-finder
	if [ "${setup_snap_finder}" == 1 -a -n "${git_snap_finder}" ]; then
		get_pkg git python3-venv
		local git=${git_snap_finder} branch=main
		local repo=$(echo "${git##*/}" | sed 's/\.git//g')
		REPO=${tool%/*}/${repo}
		if [ ! -d "$REPO/.git" ]; then
			git -C ${tool%/*} clone ${git}
			cd $REPO
		else
			cd $REPO
			git fetch --all
			git reset --hard origin/${branch}
			git clean -fd
		fi
		python3 -m venv venv
		source ./venv/bin/activate
		pip3 install -r requirements.txt
		deactivate
		info ${msg_pkg_installed//PKG/${repo}}
	fi
	
	unset LOG
	local elapsed=$(($(date +%s)-$started))
	log "${msg_log_stop//TIME/$(elapsed $elapsed)}" && ok
}
# END setup

# BEGIN snapshot
check_snapshot(){
	local max_age=${1:-${snapshots_age}}
	local status=1 str=${err_file_missing//FILE/*.zst}
	local d; [ -z "${no_incremental_snapshots}" ] && d=${snapshots_inc} || d=${snapshots}
	local f=`find -L ${d} -type f -name '*.zst' -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -f2- -d' '`
	if [ -f "${f}" ]; then
		local mtime=`${cmd_mtime} ${f}`
		local mdiff=$(($(date +%s)-$mtime))
		local ttl=`echo "scale=1; ${max_age}/${slots_per_second}" | bc`
		ttl=$(ceil ${ttl}) # rounded up
		if (( $mdiff <= ${ttl} )); then
			status=0
			str=${msg_file_modified}
		else
			str=${msg_file_outdated}
		fi
	fi
	str=${str//FILE/${f##*/}}
	str=${str//TTL/${ttl}}
	echo ${str//TIME/$(elapsed $mdiff)}
	return ${status}
}

make_snapshot(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	[ $# -gt 0 ] || error ${err_arg} ${tip_help}
	local slot=$1; shift
	
	# below is a bug fix for the ledger-tool opening the default 'level'
	# blockstore while the FIFO compaction flag is set in the config file
	# Error: snapshot slot N does not exist in blockstore or is not full.
	# (occured due to 'Shred storage type cannot be inferred for ledger')
	if [ "${rocksdb_shred}" == 'fifo' ]; then
		rocksdb=`du -s ${ledger}/rocksdb 2>/dev/null`
		rocksdb_fifo=`du -s ${ledger}/rocksdb_fifo 2>/dev/null`
		if [ "${rocksdb_fifo}" -gt "${rocksdb}" ]; then
			# delete the default 'level' blockstore
			sudo rm -rf ${ledger}/rocksdb
		fi
	fi
	
	# add args from the systemd unit file
	local args=()
	[ -n "${accounts}" ]       && args+=("--accounts ${accounts}")
	[ -n "${accounts_index}" ] && args+=("--accounts-index-path ${accounts_index}" "--enable-accounts-disk-index")
	[ -n "${snapshots}" ]      && args+=("--snapshots ${snapshots}")
	[ -n "${snapshots_inc}" ]  && args+=("--incremental-snapshot-archive-path ${snapshots_inc}")
	
	# run the snapshot tool
	${cmd_user} ${ledger_tool} create-snapshot -l ${ledger} $(implode ' ' "${args[@]}") "$@" -- ${slot} && ok
}
# END snapshot

# BEGIN stats
leader_slot(){
	get_pkg bc jq
	local u=$(if_fn is_running ? localhost : "${rpc_url}")
	local pubkey=$(pubkey ${staked})
	local next
	
	echo -e "${LN}${msg_slot_leader}${NC}"
	while true; do
		local slot=$(json_rpc ${u} getSlot '[{"commitment":"processed"}]')
		is_num "${slot}" || error ${err_rpc_connect}
		
		if ! is_num "${next}" || (( ${slot} >= ${next} )); then
			local info=$(json_rpc ${u} getEpochInfo '[{"commitment":"processed"}]')
			local index=`echo "${info}" | jq -r '.slotIndex // empty'`
			local slots_in_epoch=`echo "${info}" | jq -r '.slotsInEpoch // empty'`
			local absolute=`echo "${info}" | jq -r '.absoluteSlot // empty'`
			
			is_num "${index}" && is_num "${slots_in_epoch}" && is_num "${absolute}" || error ${err_rpc_connect}
			
			local first=$((${absolute}-${index}))
			local params='[null,{"commitment":"processed","identity":"'${pubkey}'"}]'
			local schedule=$(json_rpc ${u} getLeaderSchedule "${params}")
			local rel=`echo "${schedule}" | jq -r --arg pubkey "${pubkey}" '.[$pubkey][]?' | awk -v idx=${index} '$1 > idx {print; exit}'`
			
			if ! is_num "${rel}"; then
				first=$((${first}+${slots_in_epoch}))
				params='['${first}',{"commitment":"processed","identity":"'${pubkey}'"}]'
				schedule=$(json_rpc ${u} getLeaderSchedule "${params}")
				rel=`echo "${schedule}" | jq -r --arg pubkey "${pubkey}" '.[$pubkey][]?' | head -1`
			fi
			
			is_num "${rel}" || error ${err_rpc_connect}
			next=$((${first}+${rel}))
		fi
		
		local slots=$((${next}-${slot}))
		(( ${slots} < 0 )) && slots=0
		local S=`bc <<< "scale=1; ${slots}/${slots_per_second}" 2>/dev/null`
		local H=`bc <<< "$S/3600" 2>/dev/null`
		local M=`bc <<< "$S/60-$H*60" 2>/dev/null`
		S=`bc <<< "$S-$H*3600-$M*60" 2>/dev/null`
		
		printf '   %d hr %.0f min %.0f sec   \r' $H $M $S
		if [ -n "${oneshot}" ]; then
			printf '\n'
			break
		fi
		sleep ${poll_interval}
	done
}

optimistic_slot(){
	[ -f "${log}" ] || error ${err_file_read//FILE/${log}}
	echo -e "${LN}${msg_slot_optimistic}${NC}"
	while true; do
		local slot=`cat ${log} | grep 'optimistic_slot slot=' | tail -n1000 | cut -d'=' -f2 | tr -d i | sort -n | tail -n1`
		printf '   %d\r' "${slot}"
		if [ -n "${oneshot}" ]; then
			printf '\n'
			break
		fi
	done
}

# TODO: setup a crontab to pull slot data from RPC and store it in DB.
# This function should only retrieve and display the data stored in DB.
# Ex: pull_slots(){...}
# slots.db: slot, epoch, timestamp, rewards, skipped=Y/N
strip0(){ echo $1 | sed '/\./ s/\.\{0,1\}0\{1,\}$//'; }
slots(){
	local pubkey=$(pubkey ${staked})
	local epoch=$1
	local epoch_opt=$(is_num ${epoch} && echo "--epoch ${epoch}")
	local u=$(if_fn is_running ? localhost : "${rpc_url}")
	local opt="-u ${u}"
	
	# https://stackoverflow.com/a/58617630
	durationToSeconds(){
		set -f
		normalize(){ echo $1 | tr '[:upper:]' '[:lower:]' | tr -d "\"\\\'" | sed 's/years\{0,1\}/y/g; s/months\{0,1\}/m/g; s/days\{0,1\}/d/g; s/hours\{0,1\}/h/g; s/minutes\{0,1\}/m/g; s/min/m/g; s/seconds\{0,1\}/s/g; s/sec/s/g;  s/ //g;'; }
		local value=$(normalize "$1")
		local fallback=$(normalize "$2")
		echo $value | grep -v '^[-+*/0-9ydhms]\{0,30\}$' >/dev/null 2>&1
		if [ $? -eq 0 ]; then
			>&2 echo Invalid duration pattern \"$value\"
		elif [ "$value" = "" ]; then
			[ "$fallback" != "" ] && durationToSeconds "$fallback"
		else
			sedtmpl(){ echo "s/\([0-9]\+\)$1/(0\1 * $2)/g;"; }
			local template="$(sedtmpl '\( \|$\)' 1) $(sedtmpl y '365 * 86400') $(sedtmpl d 86400) $(sedtmpl h 3600) $(sedtmpl m 60) $(sedtmpl s 1) s/) *(/) + (/g;"
			echo $value | sed "$template" | bc
		fi
		set +f
	}
	
	slot_time(){
		local slot=$1
		local diff=`echo "${slot}-${curr_slot}" | bc`
		local delta=`echo "(${slot_len}*${diff})/1" | bc`
		echo `echo "${now}+${delta}" | bc`
	}
	
	slot_date(){
		local sec=$(slot_time "$@")
		echo `date +"%F %T" -d @${sec}`
	}
	
	is_curr_epoch(){ [ -z "${epoch}" -o "${epoch}" == "${curr_epoch}" ]; }
	
	local now=`date +%s`
	local balance=`${solana} ${opt} balance ${pubkey}`
	local avskip=`${solana} ${opt} validators | grep -i 'Average Stake-Weighted Skip Rate' | awk '{print $5}'`
	local epoch_info=`${solana} ${opt} epoch-info`
	if [ -n "${epoch_info}" ]; then
		local curr_epoch=`echo -e "${epoch_info}" | grep -i 'Epoch:' | awk '{print $2}'`
		local epoch_rate=`echo -e "${epoch_info}" | grep -i 'Epoch Completed Percent' | awk '{print $4}' | sed 's/[^0-9.]*//g' | xargs printf '%.2f'`
		local duration=`echo -e "${epoch_info}" | grep -i 'Completed Time' | cut -d '/' -f 2 | cut -d '(' -f 1`
		local epoch_len=$(durationToSeconds "${duration}")
		local duration=`echo -e "${epoch_info}" | grep -i 'Completed Time' | cut -d '(' -f 2 | cut -d ')' -f 1 | sed 's/remaining//g'`
		local epoch_rem=$(durationToSeconds "${duration}")
		local first_slot=`echo -e "${epoch_info}" | grep -i 'Epoch Slot Range: ' | cut -d '[' -f 2 | cut -d '.' -f 1`
		local last_slot=`echo -e "${epoch_info}" | grep -i 'Epoch Slot Range: ' | cut -d '[' -f 2 | cut -d '.' -f 3 | cut -d ')' -f 1`
		local curr_slot=`echo -e "${epoch_info}" | grep -i 'Slot: ' | cut -d ':' -f 2 | cut -d ' ' -f 2`
		local slot_len=`echo "scale=10; ${epoch_len}/(${last_slot}-${first_slot})" | bc`
		local slot_speed=`echo "scale=1; 1.0/${slot_len}" | bc` # slots/sec
		local schedule=`${solana} ${opt} leader-schedule ${epoch_opt} | grep ${pubkey}`
		if [ -n "${schedule}" ]; then
			local next_slot=`echo -e "${schedule}" | awk '{print $1}' | sort -n | awk -v cs="${curr_slot}" '$1 > cs {print $1; exit}'`
			local scheduled=`echo -e "${schedule}" | wc -l`
			local completed=`echo -e "${schedule}" | awk -v cs="${curr_slot}" '{ if ($1 <= cs) { print }}' | wc -l`
			local remaining=`echo -e "${schedule}" | awk -v cs="${curr_slot}" '{ if ($1 > cs) { print }}' | wc -l`
			[ -n "${next_slot}" ] && local slot_time=`echo "$(slot_time ${next_slot})-${now}" | bc`
			# Error: Ledger data not available for slots A to B (minimum ledger slot is C)
			local slots=`${solana} ${opt} block-production ${epoch_opt} -v | grep ${pubkey}`
			if [ -n "${slots}" ]; then
				local skipped_slots=`echo -e "${slots}" | grep -i SKIPPED`
				local skipped=`echo -e "${slots}" | head -n1 | awk '{print $4}'`
				local skip_rate=`echo -e "${slots}" | head -n1 | awk '{print $5}'`
				local produced=$((${completed:-0}-${skipped:-0}))
			fi
		fi
	fi
	
	local rewards=0
	echo -e "${LN}Leader schedule for epoch: ${epoch:-${curr_epoch}}${NC}"
	echo -e "${LN}Slot #    Timestamp           Rewards SOL${NC}"
	if [ -n "${first_slot}" ] && is_curr_epoch; then
		echo -e "${CC}${first_slot} $(slot_date ${first_slot}) Epoch start${NC}"
	fi
	if [ -n "${schedule}" -a -z "${quiet}" ]; then
		# the local RPC needs --enable-rpc-transaction-history for `block`
		local u=$(if_fn is_running_rpc_tx_history ? localhost : "${rpc_url}")
		while read in; do
			local slot=${in:-0}
			if (( ${slot} <= ${curr_slot:-0} )); then
				if echo "${skipped_slots}" | grep -q ${slot}; then
					echo -e "${CR}${slot} $(slot_date ${slot}) $(printf '%.9f') ${LR}X${NC}"
				else
					echo -e -n "${CG}${slot} $(slot_date ${slot})${NC} "
					if json_fetch "block ${slot}" ${u} -1; then
						local lamports=`cat ${block//SLOT/${slot}} | jq -c --arg pubkey "${pubkey}" '[.rewards[] | select(.pubkey==$pubkey) | .lamports] | add'`
						local amount=`echo "scale=9; ${lamports}/1000000000" | bc | xargs printf '%.9f'`
						rewards=`echo "scale=9; ${rewards}+${amount}" | bc | xargs printf '%.9f'`
						echo "${CG}${amount}${NC}"
					fi
				fi
			else
				echo -e "${slot} $(slot_date ${slot})"
			fi
		done < <(echo "${schedule}" | sed 's/|/ /' | awk '{print $1}')
	fi
	if [ -n "${last_slot}" ] && is_curr_epoch; then
		echo -e "${CC}${last_slot} $(slot_date ${last_slot}) Epoch end${NC}"
	fi
#	echo -e "${LN}                       Total: ${rewards:-$(printf '%.9f')}${NC}"
	echo
	echo -e "${LN} Packages:${NC} ${BACKTITLE:-n/a}"
	echo -e "${LN} Identity:${NC} ${pubkey:-n/a}"
	echo -e "${LN}  Balance:${NC} ${balance:-n/a}"
	echo -e "${LN}  Rewards:${NC} ${rewards:-$(printf '%.9f')} SOL"
	echo -e "${LN}    Epoch:${NC} ${curr_epoch:-n/a} (${epoch_rate:-0}% completed, $(elapsed ${epoch_rem:-0}) left)"
	echo -e "${LN}    Speed:${NC} ${slot_speed:-n/a} slots/sec"
	echo -e "${LN}    Slots:${NC} ${scheduled:-0}/${completed:-0}/${produced:-0} (${skipped:-0} skipped, ${remaining:-0} remaining)"
	echo -e "${LN}Next Slot:${NC} ${next_slot:-n/a} ($(elapsed ${slot_time:-0}))"
	echo -e "${LN}Skip Rate:${NC} ${skip_rate:-0%} (${avskip:-n/a} average)"
	echo
}

stakes(){
	# the local RPC needs account indexing of the stake program, i.e:
	# --account-index program-id
	# --account-index-include-key Stake11111111111111111111111111111111111111
	local u=$(if_fn is_running_rpc ? localhost : "${rpc_url}")
	
	# get stakes either from the cached JSON or via an RPC call
	json_fetch "stakes ${vote_acc}" ${u} ||:
	log "${msg_log_stop//TIME/$(elapsed $SECONDS)}" && ok
}
# END stats

# BEGIN unswap
unswap(){
	is_linux || error ${err_unsupported_os}
	
	local res=`free`
	local mem=`echo "${res}"   | grep -i 'Mem:'`
	local swap=`echo "${res}"  | grep -i 'Swap:'`
	local used=`echo "${swap}" | awk '{printf "%lu", $3}'`
	local free=`echo "${mem}"  | awk '{printf "%lu", $4}'`
	local cache=`echo "${mem}" | awk '{printf "%lu", $6}'`
	local avail=`echo "${mem}" | awk '{printf "%lu", $7}'`
	local total=$((${free}+${cache}+${avail}))
	
	echo -e "Free mem:\t$((${total}/1024/1024)) GB"
	echo -e "Used swap:\t$((${used}/1024/1024)) GB"
	
	if [ "${used}" -eq 0 ]; then
		warn "No swap is in use"
	elif [ "${used}" -lt "${total}" ]; then
		local str="Freeing swap (this could take a while)"
		is_dryrun && str+=" ${tip_dryrun}"
		info ${str}
		if ! is_dryrun; then
			sudo swapoff -a
			sudo swapon -a
		fi
		ok
	else
		error "Not enough memory"
	fi
}
# END unswap

# BEGIN usage
usage(){
	local arr=("${log%/*}") d
	for d in "${dirs[@]}"; do arr+=("${!d}"); done
	arr=(`printf '%s\n' "${arr[@]}" | sort`)
	du -hs $(implode ' ' "${arr[@]}") 2>/dev/null
}
# END usage

# BEGIN watchdog
ssh_opts=(
	-o LogLevel=ERROR
	-o ControlMaster=auto
	-o ControlPersist=yes
	-o BatchMode=yes
	-o ConnectTimeout=10
	-o ServerAliveInterval=10
	-o ServerAliveCountMax=3
	-o StrictHostKeyChecking=no
	-o UserKnownHostsFile=/dev/null
)

ssh_control_path(){
	local user=$1 host=$2 port=$3
	printf "/tmp/ssh-control-$USER/%s@%s:%s" "${user}" "${host}" "${port}"
}

ssh_check(){
	local user=$1 host=$2 port=$3
	local path=$(ssh_control_path "${user}" "${host}" "${port}")
	${sudo} ssh -O check -o ControlPath="${path}" -p "${port}" "${user}@${host}" >/dev/null 2>&1
}

ssh_start(){
	local user=$1 host=$2 port=$3
	local path=$(ssh_control_path "${user}" "${host}" "${port}")
	local d=$(dirname "${path}")
	${sudo} mkdir -p "${d}"
	${sudo} chmod 700 "${d}"
	${sudo} rm -f "${path}"
	${sudo} ssh -M -N -f "${ssh_opts[@]}" -o ControlPath="${path}" -p "${port}" "${user}@${host}" >/dev/null 2>&1
}

ssh_open(){
	local user=$1 host=$2 port=$3
	local target="${user}@${host}"
	local attempt=1 max_attempts=5 sleep_s=2
	
	if ssh_check "${user}" "${host}" "${port}"; then
		debug "SSH master already open: ${target}:${port}"
		return 0
	else
		log "SSH master closed, re-opening ${target}:${port}"
	fi
	
	while [ "${attempt}" -le "${max_attempts}" ]; do
		ssh_start "${user}" "${host}" "${port}" && break
		
		log "failed to start SSH master for ${target}:${port}, attempt ${attempt}/${max_attempts}"
		if [ "${attempt}" -eq "${max_attempts}" ]; then
			warn "failed to start SSH master for ${target}:${port} after ${max_attempts} attempts"
			return 1
		fi
		
		sleep "${sleep_s}"
		attempt=$((attempt+1))
		
		# capped backoff: 2, 4, 8, 10
		if [ "${sleep_s}" -lt 10 ]; then
			sleep_s=$((sleep_s*2))
			[ "${sleep_s}" -gt 10 ] && sleep_s=10
		fi
	done
	
	ssh_check "${user}" "${host}" "${port}" || {
		warn "SSH master started but control check failed for ${target}:${port}"
		return 1
	}
	
	log "SSH master opened: ${target}:${port}"
}

ssh_close() {
	local user=$1 host=$2 port=$3
	local path=$(ssh_control_path "${user}" "${host}" "${port}")
	local target="${user}@${host}"
	
	# no socket at all: nothing to close
	if [ ! -S "${path}" ]; then
		log "SSH master already closed: ${target}:${port}"
		return 0
	fi
	
	# socket exists, but master may be dead or stale
	if ssh_check "${user}" "${host}" "${port}"; then
		${sudo} ssh -O exit -o ControlPath="${path}" -p "${port}" "${target}" >/dev/null 2>&1 || true
		log "SSH master closed: ${target}:${port}"
	else
		log "SSH master closed, removing stale socket: ${target}:${port}"
	fi
	
	# always remove local socket after close attempt
	${sudo} rm -f "${path}" 2>/dev/null || true
}

ssh_(){
	local user=$1 host=$2 port=$3; shift 3
	local path=$(ssh_control_path "${user}" "${host}" "${port}")
	local target="${user}@${host}"
	ssh_open "${user}" "${host}" "${port}" || return 1
	timeout 20s ${sudo} ssh "${ssh_opts[@]}" -o ControlPath="${path}" -p "${ssh_port}" "${target}" "$@" 2>&1
}

scp_(){
	local user=$1 host=$2 port=$3 src=$4 dest=$5
	local path=$(ssh_control_path "${user}" "${host}" "${port}")
	local target="${user}@${host}"
	ssh_open "${user}" "${host}" "${port}" || return 1
	timeout 20s ${sudo} scp -p "${ssh_opts[@]}" -o ControlPath="${path}" -P "${port}" "${src}" "${target}:${dest}" 2>&1
}

get_vote_history_dir(){
	if ! fd_enabled; then printf '%s\n' "${ledger}"; return; fi
	# by default Firedancer resolves paths.vote_history to paths.base
	awk -v user="$USER" '
		BEGIN { name="fd1"; base="/home/{user}/.firedancer/{name}" }
		/^[[:space:]]*\[/ { section=$0; sub(/#.*/, "", section); gsub(/[[:space:]]/, "", section); next }
		{
			key=$0; sub(/=.*/, "", key); gsub(/[[:space:]]/, "", key)
			if ((section=="" && (key=="name" || key=="user")) ||
			    (section=="[paths]" && (key=="base" || key=="vote_history"))) {
				value=$0; sub(/^[^=]*=[[:space:]]*/, "", value)
				if (value !~ /^"[^"\\]*"[[:space:]]*(#.*)?$/) { invalid=1; exit }
				sub(/^"/, "", value); sub(/".*$/, "", value)
				if (key=="user") user=value
				if (key=="name") name=value
				if (key=="base" && value!="") base=value
				if (key=="vote_history") history=value
			}
		}
		END {
			dir=(history!="" ? history : base)
			if (invalid || dir !~ /^\//) exit 1
			gsub(/{user}/, user, dir); gsub(/{name}/, name, dir); print dir
		}
	' "${fd_conf}"
}

get_vote_history_file(){
	local dir pubkey
	dir=$(get_vote_history_dir) && pubkey=$(pubkey "${staked}") && [ -n "${pubkey}" ] || return 1
	printf '%s/vote_history-%s.bin\n' "${dir%/}" "${pubkey}"
}

set_vote_identity(){
	local key=$1 args=()
	if fd_enabled; then
		[ -z "$2" ] || args+=(--vote-history-file "$2")
		${cmd_sudo} "${fd_bin}" set-identity "${key}" "${args[@]}" --config "${fd_conf}"
	else
		[ "$3" != takeover ] || args+=(--do-not-require-vote-history)
		${cmd_user} ${env_keep} ${validator} -l "${ledger}" set-identity "${key}" "${args[@]}"
	fi
}

txvote(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	local watchdog_lock=${PIDFILE//NAME/watchdog}
	pid_lock "${watchdog_lock}" "${lock_timeout}"
	[ -n "${ssh_host}" ]   || error ${err_bind} # required to transfer state
	[ -n "${auth_voter}" ] || error ${err_auth_voter}
	[ -s "${auth_voter}" ] || error ${err_file_read//FILE/${auth_voter}}
	[ -s "${staked}" ]     || error ${err_file_read//FILE/${staked}}
	[ -s "${unstaked}" ]   || error ${err_file_read//FILE/${unstaked}}
	
	is_staked || { [ "$?" -eq 1 ] || error "${err_state_unknown}"; error ${err_transitioned}; }
	
	# check if the remote unstaked validator is healthy
	local host=${ssh_host}
	local alias=$(mkalias ${ssh_bind})
	local errmsg=${err_rpc_health//PUBKEY/${alias}}
	if [ -n "$1" ]; then
		host=$1 # overridden by the function argument
		if [ "${host}" == N ]; then
			error ${errmsg}
		elif is_num ${host}; then
			local str=${err_rpc_behind//PUBKEY/${alias}}
			error ${str//SLOTS/${host}}
		elif ! is_ip ${host}; then
			error ${err_host//HOST/${host}}
		fi
	elif [ "$(json_rpc ${ssh_host} 'getHealth')" != 'ok' ]; then
		[ "${force}" == 1 ] && warn ${errmsg} ${tip_forced} || error ${errmsg} ${tip_force}
	fi
	
	# check if the vote history exists
	local f; f=$(get_vote_history_file) || error "${err_vote_history_path}"
	[ -s "${f}" ] || error ${err_file_missing//FILE/${f}}
	
	# make up commands
	local cmd_id=(set_vote_identity "${unstaked}")
	[ "${unstaked%/*}" == "${keypair%/*}" ] && local unstaked=${unstaked##*/} # make it relative
	local cmd_ln="${sudo} ln -sfv ${unstaked} ${keypair}"
	local args=()
	if is_dryrun; then
		cmd_ln="echo '${unstaked}' -> '${keypair}'"
		args+=('--dryrun')
		local tip=" ${tip_dryrun}"
	fi
	
	# run the transition
	# set-identity is run after ln here because it can potentionally fail
	# and trigger the validator restart with the staked identity, and for
	# this reason, FS trim should also be disabled for a quick catch-up
	${sudo} touch ${trimmed}
	
	# check transport before releasing the staked identity
	# publish the final transfer only after voting stops and the upload succeeds
	local res str remote_dir remote publish prev_backup status=0
	[ -z "${now}" ] && info ${msg_restart_window}
	wait4r ${min_idle_time} || { local rc=$?; pid_unlock "${watchdog_lock}"; return "${rc}"; }
	remote_dir=$(ssh_ "${ssh_user}" "${host}" "${ssh_port}" "${ssh_tool}" export vote_history_dir) || error "${err_peer_vote_history}"
	[[ "${remote_dir}" == /* && "${remote_dir}" != *$'\n'* ]] || error "${err_peer_vote_history_path}"
	remote=${remote_dir%/}/${f##*/}
	printf -v publish 'mv -f -- %q %q' "${remote}.part" "${remote}.new"
	if fd_enabled && [ -e "${f}.bak" ]; then prev_backup=$(ls -di "${f}.bak") || return 1; fi
	log "${msg_log_start//CLIENT/${client}}${tip}" && local started=`date +%s` \
	&& { SECONDS=0; res=`scp_ "${ssh_user}" "${host}" "${ssh_port}" "${f}" "${remote}.part"` || status=1; log "${res}"; } && [ ${status} -eq 0 ] \
	&& log "${msg_state_preflight//REMOTE/${host}:${remote_dir}}" \
	&& { res=`${cmd_ln} 2>&1` || status=1; log "${res}"; } && [ ${status} -eq 0 ] \
	&& { res=$("${cmd_id[@]}" 2>&1) || status=1; log "${res}"; } && [ ${status} -eq 0 ] \
	&& { if fd_enabled && [ ! -s "${f}" ]; then [ -s "${f}.bak" ] && [ "$(ls -di "${f}.bak")" != "${prev_backup}" ] || error "${err_vote_history_final}"; f=${f}.bak; fi; } \
	&& { SECONDS=0; res=`scp_ "${ssh_user}" "${host}" "${ssh_port}" "${f}" "${remote}.part"` || status=1; log "${res}"; } && [ ${status} -eq 0 ] \
	&& { res=$(ssh_ "${ssh_user}" "${host}" "${ssh_port}" "${publish}") || status=1; log "${res}"; } && [ ${status} -eq 0 ] \
	&& { str=${msg_state_transferred//FILE/${remote##*/}.new}; str=${str//REMOTE/${host}:${remote_dir}}; log "${str//TIME/$(elapsed $SECONDS)}"; } \
	&& { SECONDS=0; res=`ssh_ "${ssh_user}" "${host}" "${ssh_port}" "${ssh_tool}" rxvote "${args[@]}"` || status=1; \
		log "${res} by ${host} in $(elapsed $SECONDS)"; }
	
	local elapsed=$(($(date +%s)-$started))
	local err=$(echo "${res}" | grep -Ei 'err|failed')
	log "${msg_log_stop//TIME/$(elapsed $elapsed)}" && [ ${status} -eq 0 ] && ok || error "${err:-${res}}"
	pid_unlock "${watchdog_lock}"
}

rxvote(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	local watchdog_lock=${PIDFILE//NAME/watchdog}
	pid_lock "${watchdog_lock}" "${lock_timeout}"
	local stake_rc=0
	is_staked || stake_rc=$?
	case "${stake_rc}" in 0) error "${err_transitioned}";; 2) error "${err_state_unknown}";; esac
	# ssh_host is not required to start voting
	[ -n "${auth_voter}" ] || error ${err_auth_voter}
	[ -s "${auth_voter}" ] || error ${err_file_read//FILE/${auth_voter}}
	[ -s "${staked}" ]     || error ${err_file_read//FILE/${staked}}
	
	# make up commands
	local f; f=$(get_vote_history_file) || error "${err_vote_history_path}"
	local cmd_rm=(${cmd_sudo} rm -fv "${f}")
	local cmd_id=(set_vote_identity "${staked}")
	[ "${staked%/*}" == "${keypair%/*}" ] && local staked=${staked##*/} # make it relative
	local cmd_ln="${sudo} ln -sfv ${staked} ${keypair}"
	if is_dryrun; then
		cmd_ln="echo '${staked}' -> '${keypair}'"
		local tip=" ${tip_dryrun}"
	fi
	
	local str=
	if [ "${force}" == 1 ]; then
		# forced takeover: discard local vote history and reconstruct voting state
		# require local replay to reach the sampled cluster tip and local finalization
		# to pass the vote account's last vote before switching identity
		local cluster_slot=$(json_rpc ${rpc_url} getSlot '[{"commitment":"processed"}]')
		local slot=$(json_rpc localhost getSlot '[{"commitment":"processed"}]')
		local finalized=$(json_rpc localhost getSlot '[{"commitment":"finalized"}]')
		local params='[{"commitment":"processed","votePubkey":"'$(pubkey ${vote_acc})'"}]'
		local votes=$(json_rpc ${rpc_url} getVoteAccounts "${params}")
		local last_vote=`echo "${votes}" | jq -r '.current[0].lastVote // .delinquent[0].lastVote'`
		if ! is_num ${cluster_slot} || ! is_num ${slot} || ! is_num ${finalized} || ! is_num ${last_vote}; then
			warn ${err_state_unknown}
			pid_unlock "${watchdog_lock}"
			return 2
		fi
		if (( ${slot} < ${cluster_slot} )); then
			str=${err_slot_behind//SLOT/${slot}}
			warn "${str//TIP/${cluster_slot}}"
			pid_unlock "${watchdog_lock}"
			return 2
		fi
		if (( ${finalized} <= ${last_vote} )); then
			str=${err_slot_not_finalized//SLOT/${finalized}}
			warn "${str//VOTE/${last_vote}}"
			pid_unlock "${watchdog_lock}"
			return 2
		fi
		cmd_id+=('' takeover)
		if fd_enabled; then cmd_rm=(:); fi
	else
		# normal handoff: require recent vote history
		# promote completed history before switching identity
		# otherwise accept a fresh .bin for retries
		[ ! -e "${f}.part" ] || error "${err_vote_history_partial//FILE/${f}.part}"
		cmd_id+=("${f}")
		cmd_rm=(:)
		if [ -e "${f}.new" ]; then
			cmd_rm=(${cmd_sudo} mv -fv "${f}.new" "${f}")
			f=${f}.new
		fi
		[ -s "${f}" ] || error ${err_file_missing//FILE/${f}} ${tip_force}
		local mtime=$(${cmd_mtime} "${f}")
		local mdiff=$(($(date +%s)-$mtime))
		if (( $mdiff > $state_ttl_seconds )); then
			str=${msg_file_outdated//FILE/${f##*/}}
			str=${str//TIME/$(elapsed $mdiff)}
			error ${str//TTL/${state_ttl_seconds}} ${tip_force}
		fi
		is_dryrun || sudo chown "$USER:" "${f}"
		str=${msg_file_modified//FILE/${f##*/}}
		str=${str//TIME/$(elapsed $mdiff)}
		str=${str//TTL/${state_ttl_seconds}}
	fi
	
	# run the transition
	# keep the persistent identity unstaked until set-identity succeeds,
	# so an unexpected validator restart during the transition is safe
	${sudo} touch ${trimmed}
	
	local res status=0
	log "${msg_log_start//CLIENT/${client}}${tip}" && SECONDS=0 \
	&& { if [ -n "${str}" ]; then log "${str}"; fi; } \
	&& { res=$("${cmd_rm[@]}" 2>&1) || status=1; log "${res}"; } && [ ${status} -eq 0 ] \
	&& { res=$("${cmd_id[@]}" 2>&1) || status=1; log "${res}"; } && [ ${status} -eq 0 ] \
	&& { res=`${cmd_ln} 2>&1` || status=1; log "${res}"; }
	local err=$(echo "${res}" | grep -Ei 'err|failed')
	log "${msg_log_stop//TIME/$(elapsed $SECONDS)}" && [ ${status} -eq 0 ] && ok || error "${err:-${res}}"
	pid_unlock "${watchdog_lock}"
}

# simplified version of txvote() without transferring vote history
vote_off(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	local watchdog_lock=${PIDFILE//NAME/watchdog}
	pid_lock "${watchdog_lock}" "${lock_timeout}"
	# ssh_host is not required to stop voting
	[ -n "${auth_voter}" ] || error ${err_auth_voter}
	[ -s "${auth_voter}" ] || error ${err_file_read//FILE/${auth_voter}}
	[ -s "${unstaked}" ]   || error ${err_file_read//FILE/${unstaked}}
	
	# make up commands
	local cmd_id=(set_vote_identity "${unstaked}")
	[ "${unstaked%/*}" == "${keypair%/*}" ] && local unstaked=${unstaked##*/} # make it relative
	local cmd_ln="${sudo} ln -sfv ${unstaked} ${keypair}"
	if is_dryrun; then
		cmd_ln="echo '${unstaked}' -> '${keypair}'"
		local tip=" ${tip_dryrun}"
	fi
	
	# run the transition
	# set-identity is run after ln here because it can potentionally fail
	# and trigger the validator restart with the staked identity, and for
	# this reason, FS trim should also be disabled for a quick catch-up
	${sudo} touch ${trimmed}
	
	local res status=0
	log "${msg_log_start//CLIENT/${client}}${tip}" && SECONDS=0 \
	&& { res=`${cmd_ln} 2>&1` || status=1; log "${res}"; } && [ ${status} -eq 0 ] \
	&& { res=$("${cmd_id[@]}" 2>&1) || status=1; log "${res}"; }
	local err=$(echo "${res}" | grep -Ei 'err|failed')
	log "${msg_log_stop//TIME/$(elapsed $SECONDS)}" && [ ${status} -eq 0 ] && ok || error "${err:-${res}}"
	pid_unlock "${watchdog_lock}"
}

vote_on(){
	force=1 # take over without relying on vote history
	wait4e $1 && rxvote
}

read_wd(){
	stamp= stake= event= times=0 ready=N owner= token= previous= peer=
	local row
	if [ -f "${wd_data}" ]; then
		IFS= read -r row < "${wd_data}" || error "${err_state_unknown}"
		IFS=: read -r stamp stake event times ready owner token previous peer <<< "${row}"
		[ -n "${ready}" ] || error "${err_state_unknown}"
	fi
}

save_wd(){
	local row="${stamp}:${stake}:${event}:${times}:${1:-${ready}}"
	if [ -n "${owner}${token}" ]; then row+=":${owner}:${token}:${previous}:${peer}"; fi
	# all callers hold the watchdog lock
	printf '%s\n' "${row}" | ${sudo} tee "${wd_data}.tmp" >/dev/null &&
		${sudo} mv -f "${wd_data}.tmp" "${wd_data}" || error "${err_peer_watchdog}"
}

watchdog(){
	is_dryrun || is_linux || { warn ${err_unsupported_os}; return; }
	local watchdog_lock=${PIDFILE//NAME/watchdog}
	pid_lock "${watchdog_lock}" "${lock_timeout}"
	LOG=y; rotate $LOGFILE
	# Possible scenarios of what can cause a failover to be triggered:
	#
	# 1a - on demand, by locally executing txvote() on the co-hosted
	# staked validator (planned transition) - it's NOT monitored here;
	#
	# 2. SELF-DETECTED
	# 2a - on reboot of the co-hosted staked validator, as well as
	# 2b - on unattended restart of the co-hosted staked validator, by
	# switching from the staked to the unstaked identity before running
	# the validator (if binding is set in the script config to allow hot
	# swapping, otherwise no auto-switching should take place) - this
	# is invoked by main::validator;
	#
	# 2c - on network outage detected by the co-hosted staked validator,
	# by locally executing vote_off() to stop voting;
	#
	# 2d - on RPC failure of the co-hosted staked validator, as well as
	# 2e - on delinquency of the co-hosted staked validator, by locally
	# executing txvote(-n) to transfer state and stop voting;
	#
	# 2f - on the absence of the remote unstaked validator (no action,
	# a blocker for other actions, monitoring purposes only);
	#
	# 2a, 2b and 2c should accompany the remote unstaked validator to
	# safely detect the delinquency of the staked validator and start
	# voting by force-executing rxvote(-f) (remotely-detected by 3e):
	#
	# 3. REMOTELY-DETECTED
	# 3e - on delinquency of the remote staked validator, by locally
	# force-executing rxvote(-f) on the co-hosted unstaked validator
	# after 2e timeout exceeded an extra threshold.
	#
	# To summarize the above, we will only handle 2a-e & 3e scenarios
	# to fail over.
	
	# do some error checking first
	[ -n "${auth_voter}" ] || error ${err_auth_voter}
	[ -s "${auth_voter}" ] || error ${err_file_read//FILE/${auth_voter}}
	[ -s "${unstaked}" ]   || error ${err_file_read//FILE/${unstaked}}
	
	# set SMS settings
	SENDER=$(mkalias $(pubkey ${unstaked}))
	
	# get the latest failover state
	local stamp stake event times ready owner token previous peer
	init_wd(){ stamp=; stake=; event=; times=0; ready=N; }
	read_wd

	# process the subcommand
	local rpc_host=localhost
	unset LOG
	case "$1" in
	off)
		if [ "$2" == restart ]; then
			[[ "$3" =~ ^[0-9]+-[0-9]+$ ]] || error "${err_arg}"
			local peer_rc=0
			is_staked || peer_rc=$?
			[ "${peer_rc}" == 1 ] || error "${err_state_unknown}"
			if [ "${ready}" == D ]; then pid_unlock "${watchdog_lock}"; return 0; fi
			owner=$3
		else
			owner=
		fi
		# init_wd is disabled to preserve the last event
		save_wd 'D'
		[ -n "${ssh_host}" ] && ssh_close "${ssh_user}" "${ssh_host}" "${ssh_port}"
		ok ${msg_wd_disabled}
		pid_unlock "${watchdog_lock}"
		return 0;;
	on)
		if [ "$2" == restart ]; then
			[[ "$3" =~ ^[0-9]+-[0-9]+$ ]] || error "${err_arg}"
			if [ "${owner}" != "$3" ]; then
				pid_unlock "${watchdog_lock}"; return 0
			fi
		fi
		[ -f "${wd_boot}" ] && ${sudo} rm -f ${wd_boot}
		owner=
		init_wd
		save_wd 'N'
		[ -n "${ssh_host}" ] && ssh_open "${ssh_user}" "${ssh_host}" "${ssh_port}"
		ok ${msg_wd_enabled}
		pid_unlock "${watchdog_lock}"
		return 0;;
	status)
		if [ "$2" == restart ]; then
			local peer_rc=0
			is_staked || peer_rc=$?
			[ "${peer_rc}" == 1 ] || error "${err_state_unknown}"
			if [ "${ready}" == D ]; then echo disabled; else echo enabled; fi
			pid_unlock "${watchdog_lock}"; return 0
		fi
		case ${ready} in
		D) info ${msg_wd_disabled};;
		R) info ${msg_wd_disabled_recheck};;
		*) is_num "${ready}" && info ${msg_wd_disabled_cooldown} || info ${msg_wd_enabled};;
		esac
		pid_unlock "${watchdog_lock}"
		return 0;;
	*)
		if [ -n "$1" ]; then
			is_ip "$1" && rpc_host=$1 || error ${err_arg}
		fi;;
	esac
	LOG=y
	
	# Part 0: Who let the [watch]dogs out?
	# determine if we're running the staked validator to play out the
	# self-detected scenarios for a co-hosted validator, otherwise the
	# remotely-detected scenarios will be played out by the remote one
	local stake_rc=0 role
	is_staked || stake_rc=$?
	case "${stake_rc}" in 0) role=Y;; 1) role=N;; *) role="?";; esac
	local data=("staked=${role}")
	
	# Part 1: collect diagnostic data (for scenarios other than 2a,2b)
	if [ ! -f "${wd_boot}" ]; then
		if is_main; then
			# determine if we're ok by querying the getHealth RPC method
			local rpc=N
			local res=$(json_rpc ${rpc_host} 'getHealth')
			if [ "${res}" == 'ok' ]; then
				rpc=Y
			elif [[ "${res}" == *'code'* ]]; then # error
				local num=`echo ${res} | jq -r .data.numSlotsBehind`
				[ "${num:-0}" -gt 0 ] && rpc=${num}
			fi
			data+=("rpc=${rpc}")
			
			# determine if we're online (not having any network outage)
			local wanip; wanip=$(get_wanip) || warn ${err_wanip}
			[ -z "${wanip}" ] && wanip=N
			data+=("wan=${wanip}")
			
			# determine if the remote unstaked validator is healthy
			if [ "${role}" = Y ] && [ -n "${ssh_host}" ]; then
				unset LOG
				local bindip=N
				local res=$(json_rpc ${ssh_host} 'getHealth')
				if [ "${res}" == 'ok' ]; then
					bindip=${ssh_host}
				elif [[ "${res}" == *'code'* ]]; then # error
					local num=`echo ${res} | jq -r .data.numSlotsBehind`
					[ "${num:-0}" -gt 0 ] && bindip=${num}
				fi
				data+=("bind=${bindip}")
				LOG=y
			fi
			
			# get validators either from the cached JSON or via an RPC call
			# to an external RPC server - localhost can get false positives
			if json_fetch 'validators' ${rpc_url} 30; then
				local res; res=$(get_pkg jq) || warn ${res} # isolated
				local pubkey=$(pubkey ${staked})
				local json_data=`cat ${validators} | jq '.validators[] | select(.identityPubkey == "'${pubkey}'")'`
				local last_vote=`echo "${json_data}" | jq -r .lastVote`
				local delinquent=`echo "${json_data}" | jq -r .delinquent`
				[ "${delinquent}" == true ] && delinquent=Y
				[ "${delinquent}" == false ] && delinquent=N
				data+=("delinq=${delinquent}")
				data+=("vote=${last_vote}")
			fi
			# restore the peer only after two healthy observations show voting progress
			if [ -n "${token}" ]; then
				local live vote_key vote params
				if [ "${peer}" == "${ssh_host}" ] && [ "${role}" == Y ] && [ "${rpc}" == Y ] &&
				   [ "${delinquent}" == N ] &&
				   live=$(json_rpc localhost getIdentity | jq -er '.identity') && [ "${live}" == "$(pubkey "${staked}")" ] &&
				   vote_key=$(pubkey "${vote_acc}") && is_pubkey "${vote_key}" &&
				   params=$(printf '[{"votePubkey":"%s","commitment":"confirmed"}]' "${vote_key}") &&
				   vote=$(json_rpc localhost getVoteAccounts "${params}" | jq -er --arg id "${live}" --arg key "${vote_key}" '.current[] | select(.nodePubkey == $id and .votePubkey == $key) | .lastVote') &&
				   [[ "${vote}" =~ ^[0-9]+$ ]]; then
					if [[ "${previous}" =~ ^[0-9]+$ ]] && (( vote > previous )); then
						if ssh_ "${ssh_user}" "${peer}" "${ssh_port}" "${ssh_tool}" watchdog on restart "${token}"; then
							peer= token= previous=
						else
							warn "${err_peer_watchdog}"
						fi
					elif [ -z "${previous}" ]; then
						previous=${vote}
					fi
				fi
			fi
		elif [ "${role}" != "?" ] && [ "${ready}" != D ]; then # invoked by main::validator on restart
			local restart=Y
			if [ -f "${wd_start}" ]; then
				# 20240512: fixed an unattended restart bug (any -> attended-only)
				# Only an attended restart should prevent watchdog from failing over.
				# When attended the server for administration, any automated failover
				# action taken in parallel by watchdog could lead to a failure.
				SMS=y; info ${msg_wd_disabled_restart}; unset SMS
				times=0 # fixed a bug with a false positive on all-clear
				ready=N
				${sudo} rm -f ${wd_start} # delete until the next start
			fi
		fi
	fi # [ ! -f "${wd_boot}" ]
	
	# display diagnostic data
	data+=("ready=${ready}")
	is_dryrun && data+=('dryrun=Y')
	info $(implode , "${data[@]}") "($(elapsed $SECONDS))"
	
	if [ "${role}" = "?" ]; then
		unset LOG SMS
		pid_unlock "${watchdog_lock}"
		return 0
	fi
	
	cleanup(){
		fd_enabled && return 0 # pending cleanup paths belong to Agave
		[ -s "${cleanup}" ] || return 0
		SECONDS=0
		sudo rm -rf $(<${cleanup})
		log "${msg_log_stop//TIME/$(elapsed $SECONDS)}"
	}
	
	# Part 2: do a ready check (isolated from failing over)
	# Check if watchdog is enabled/ready to take any failover action.
	# Do nothing with a not-yet-caught-up validator, as it could have
	# been the result of any incomplete failover action taken either by
	# the co-hosted or the remote validator. Disable upon a successful
	# failover and then wait for rpc=Y & delinquent=N to enable again.
	is_offline(){ [ "${wanip}" == N -a -z "${delinquent}" ]; }
	if [ ! -f "${wd_boot}" -a -z "${restart}" ]; then
		if [ "${ready}" != Y ]; then
			SMS=1 # send once
			if is_offline; then
				info ${msg_no_network}
			elif [ "${rpc}" == N ]; then
				info ${msg_no_rpc}
			elif is_num ${rpc}; then
				local str=${err_rpc_behind//PUBKEY/$SENDER}
				info ${str//SLOTS/${rpc}}
			elif [ "${delinquent}" == Y ]; then
				info ${msg_delinquent}
			else
				local prev_ready=${ready}
				case ${ready} in
				D) # disabled
					info ${msg_wd_disabled};;
				N) # not ready: `wd_data` init, or attended restart
					info ${msg_wd_enabled}
					ready=Y;;
				R) # readycheck
					unset SMS; info ${msg_wd_enabled_recheck}
					ready=Y;;
				*) # cooldown
					if [ "${ready}" -eq 1 ]; then
						info ${msg_wd_enabled_cooldown}
						ready=Y
					elif is_num "${ready}"; then
						ready=$(($ready-1))
					fi;;
				esac
				cleanup
			fi
			unset SMS # keep quiet
		fi
	fi
	
	# check if SMS should be sent
	if [ "${ready}" == Y ]; then
		SMS=y
		# check if heartbeat should be sent
		if [ -f "${wd_ping}" ]; then
			${sudo} rm -f ${wd_ping}
			if [ -n "${stamp}" ]; then
				local mtime=${stamp} # last seen
				local mdiff=$(($(date +%s)-$mtime))
				local elapsed=$(elapsed $mdiff)
			else
				local elapsed=${msg_wd_never}
			fi
			# TODO: send a detailed report (state+data)
			unset LOG; info ${msg_wd_ready//TIME/${elapsed}}; LOG=y
		fi
	elif [ "${ready}" != D -a -f "${wd_boot}" ]; then
		ready=Y; SMS=y # enable processing of 2a: reboot
	fi
	
	# NOTE: shouldn't we automatically switch back from the remote
	# now staked validator to the local unstaked (current one) for
	# any reason, other than that the now staked validator triggers
	# a failover (back_force_limit)? In the current design, none of
	# the validators can determine its superior status.
	
	# Part 3: run the failover action based on the collected data
	local failed res= status=0
	
	# event codes
	local E_BINDIP=bindip
	local E_DELINQ=delinq
	local E_NO_RPC=norpc
	local E_OFFLINE=offline
	local E_REBOOT=reboot
	local E_RESTART=restart
	set_event(){
		local event_=$1
		local stake_=unstaked
		[ "${role}" = Y ] && stake_=staked
		if [ "${stake}" != "${stake_}" ] || [ "${event}" != "${event_}" ]; then
			# either `stake` or `event` changed, so reset `times` counter
			stake=${stake_}
			event=${event_}
			times=0
		fi
		times=$(($times+1))
		failed=Y
	}
	
	is_ok(){ [ ${status} -eq 0 ]; }
	if [ "${ready}" == Y ] && [ "${role}" = Y ]; then
		# 2. SELF-DETECTED
		failed=N
		tip_seen=${tip_seen//LIMIT/${failures}}
		# 2a: reboot (while staked)
		if [ -f "${wd_boot}" ]; then
			set_event $E_REBOOT
			warn ${err_rebooted}
			if [ -n "${ssh_host}" ]; then
				res=$(vote_off) || status=1 # allowed to fail
				is_ok && ok ${msg_vote_off} || warn ${msg_vote_off} ${tip_errors}
			else
				log "${err_bind}"
			fi
			${sudo} rm -f ${wd_boot}
		# 2b: restart (unattended)
		elif [ "${restart}" == Y ]; then
			set_event $E_RESTART
			warn ${err_restarted}
			if [ -n "${ssh_host}" ]; then
				res=$(vote_off) || status=1 # allowed to fail
				is_ok && ok ${msg_vote_off} || warn ${msg_vote_off} ${tip_errors}
			else
				log "${err_bind}"
			fi
		# 2c: network outage
		elif is_offline; then
			unset SMS # no SMS can be sent while offline
			set_event $E_OFFLINE
			warn ${err_network} ${tip_seen//TIMES/${times}}
			if [ "${times}" -ge "${failures}" ]; then
				if [ -n "${ssh_host}" ]; then
					res=$(vote_off) || status=1 # may but shouldn't fail
					is_ok && ok ${msg_vote_off} || warn ${msg_vote_off} ${tip_errors}
				else
					log "${err_bind}"
				fi
			fi
		# 2d-1: RPC failure (N)
		# rpc=Y/N   - up/down
		# rpc=[0-9] - behind (delinquent), handled below by 2e: delinquency
		elif false && [ "${rpc}" == N ]; then
			set_event $E_NO_RPC
			[ "${times}" -gt "${failures}" ] && unset SMS # don't spam
			warn ${err_rpc} ${tip_seen//TIMES/${times}}
			if [ "${times}" -ge "${failures}" ]; then
				if [ -n "${ssh_host}" ]; then
					SMS=y
					now=1 # no slots can be processed while RPC is down
					res=$(txvote ${bindip}) || status=1 # no failures accepted
					is_ok && ok ${msg_vote_transferred} || warn ${msg_vote_transferred} ${tip_errors}
				else
					log "${err_bind}"
				fi
			fi
			SMS=y
		# 2d-2: RPC failure (N+num)
		# rpc=Y/N   - up/down
		# rpc=[0-9] - behind (delinquent), handled herein
		elif true && [ "${rpc}" != Y ]; then
			set_event $E_NO_RPC
			if is_num ${rpc}; then
				local str=${err_rpc_behind//PUBKEY/$SENDER}
				warn ${str//SLOTS/${rpc}} ${tip_seen//TIMES/${times}}
			else
				[ "${times}" -gt "${failures}" ] && unset SMS # don't spam
				warn ${err_rpc} ${tip_seen//TIMES/${times}}
			fi
			if [ "${times}" -ge "${failures}" ]; then
				if [ -n "${ssh_host}" ]; then
					SMS=y
					now=1 # no slots can be processed while RPC is down
					res=$(txvote ${bindip}) || status=1 # no failures accepted
					is_ok && ok ${msg_vote_transferred} || warn ${msg_vote_transferred} ${tip_errors}
				else
					log "${err_bind}"
				fi
			fi
			SMS=y
		# 2e: delinquency (we should never drop in here if 2d-2 is On)
		elif [ "${delinquent}" == Y ]; then
			set_event $E_DELINQ
			[ "${times}" -gt "${failures}" ] && unset SMS # don't spam
			warn ${err_delinquent} ${tip_seen//TIMES/${times}}
			if [ "${times}" -ge "${failures}" ]; then
				if [ -n "${ssh_host}" ]; then
					SMS=y
					now=1 # no slots can be processed while delinquent
#					res=$(txvote ${bindip}) || status=1 # no failures accepted
#					is_ok && ok ${msg_vote_transferred} || warn ${msg_vote_transferred} ${tip_errors}
					res=$(vote_off) || status=1 # may but shouldn't fail
					is_ok && ok ${msg_vote_off} || warn ${msg_vote_off} ${tip_errors}
				else
					log "${err_bind}"
				fi
			fi
			SMS=y
		# 2f: no bind IP (monitoring only)
		elif [ "${bindip}" == N ] || is_num ${bindip}; then
			# `bindip` is set => `ssh_host` is configured
			set_event $E_BINDIP
			local alias=$(mkalias ${ssh_bind})
			# reporting `behind` here is disabled, since it's now reported by
			# the unstaked validator itself while caching up with the cluster
			if false && is_num ${bindip}; then
				local str=${err_rpc_behind//PUBKEY/${alias}}
				warn ${str//SLOTS/${bindip}}
			elif [ "${times}" == 1 ]; then # once per event
				warn ${err_rpc_health//PUBKEY/${alias}}
			fi
		fi
	elif [ "${ready}" == Y ] && [ "${role}" = N ]; then
		# 3. REMOTELY-DETECTED
		failed=N
		failures=$(($failures+$failures_offset))
		tip_seen=${tip_seen//LIMIT/${failures}}
		# 3a: reboot (do nothing)
		if [ -f "${wd_boot}" ]; then
			set_event $E_REBOOT
			info ${msg_rebooted}
			${sudo} rm -f ${wd_boot}
		# 3b: restart (do nothing)
		# 3c: network outage (do nothing)
		elif is_offline; then
			unset SMS # no SMS can be sent while offline
			set_event $E_OFFLINE
			if [ "${times}" == 1 ]; then # once per event
				warn ${err_network}
			fi
		# 3d: RPC failure (do nothing)
		elif [ "${rpc}" != Y ]; then
			set_event $E_NO_RPC
			if is_num ${rpc}; then
				local str=${err_rpc_behind//PUBKEY/$SENDER}
				warn ${str//SLOTS/${rpc}}
			elif [ "${times}" == 1 ]; then # once per event
				warn ${err_rpc}
			fi
		# 3e: delinquency
		elif [ "${delinquent}" == Y ]; then
			set_event $E_DELINQ
			[ "${times}" -gt "${failures}" ] && unset SMS # don't spam
			warn ${err_delinquent} ${tip_seen//TIMES/${times}}
			if [ "${times}" -ge "${failures}" ]; then
				SMS=y
				res=$(vote_on); status=$? # may but shouldn't fail
				if is_ok; then
					ok ${msg_vote_on}
				else
					warn ${msg_vote_on} ${tip_errors}
				fi
			fi
			SMS=y
		fi
	fi
	
	# check if we failed over; status=2 means takeover isn't safe yet
	if [ "${failed}" == Y -a -n "${res}" -a ${status} -ne 2 ]; then
		ready=R # do a ready check before taking any action in the new role
		unset SMS; info ${msg_wd_disabled_recheck}; SMS=y
	fi
	
	# save the failover state
	if [ "${failed}" == Y -a "${times}" -eq 1 ]; then stamp=`date +%s`; fi
	if [ "${failed}" == N -a "${times}" -gt 0 ]; then
		# OK now, but FAILED the last time we checked
		
		local str=${msg_all_clear}
		
		# we can also track network status changes by touching a file
		# on going offline for the 1st time, and deleting it when we're
		# back online again, with a subsequent notification sent by SMS
		[ "${event}" == $E_OFFLINE ] && str=${msg_network}
		
		local ctime=${stamp} # last seen
		local cdiff=$(($(date +%s)-$ctime))
		ok ${str//TIME/$(elapsed $cdiff)}
		
		times=0 # all clear
		if [ "${prev_ready}" == R -a "${cooldown}" -gt 0 ]; then
			ready=${cooldown}
			unset SMS; info ${msg_wd_disabled_cooldown}; SMS=y
		fi
	fi
	save_wd
	
	unset LOG SMS
	pid_unlock "${watchdog_lock}"
}
# END watchdog

# BEGIN validator
cpu_tuner(){
	is_linux || { warn ${err_unsupported_os}; return; }
	is_virt && { warn ${msg_vm_true}; return; }
	
	# verify the governor (supplied by an argument)
	local governors=$(</sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors)
	local gov=$1
	if [ -z "${gov}" ]; then
		gov=$(get_gov)
		warn ${msg_cpu_gov_missing//GOV/${gov}}
	fi
	if [ -n "${governors##*${gov}*}" ]; then
		gov=${cpu_gov_default}
		warn ${msg_cpu_gov_invalid//GOV/${gov}}
	elif [ $# -gt 0 ]; then
		info ${msg_cpu_gov_ok//GOV/${gov}}
	fi
	
	# get the CPU defaults
	local min_freq=$(</sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_min_freq)
	local max_freq=$(</sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq)
	local min=`echo "scale=1; $min_freq / 1000000" | bc`"GHz"
	local max=`echo "scale=1; $max_freq / 1000000" | bc`"GHz"
	local str=${msg_cpu_notice//MIN/${min}}
	info ${str//MAX/${max}}
	
	# set the CPU frequency scaling
	get_pkg bc linux-tools-common linux-tools-`uname -r`
	[ "${cpu_min_to_max}" == 1 ] && min=${max}
	[ "${cpu_ignore_max}" == 1 ] && max=
	str=${msg_cpu_set//GOV/${gov}}; str=${str//MIN/${min:-none}}
	info ${str//MAX/${max:-none}}
	local status=0
	local cmd=${cmd_cpufreq//GOV/${gov}}
	[ -n "${min}" ] && cmd+=" --min ${min}"
	[ -n "${max}" ] && cmd+=" --max ${max}"
	for ((i=0;i<$(nproc);i++)); do
		local cmd_core=${cmd//CORE/${i}}
		${cmd_core} || { status=1; warn ${err_cpu_set//CMD/${cmd_core}}; }
	done
	
	[ ${status} -eq 0 ] && ok ${msg_cpu_tuned} || warn ${msg_cpu_tuned} ${tip_errors}
}

sys_tuner(){
	is_linux || { warn ${err_unsupported_os}; return; }
	
	# Optimize sysctl knobs
	sudo bash -c "cat >/etc/sysctl.d/21-solana-validator.conf <<EOF
# Increase UDP buffer sizes
net.core.rmem_default = ${udp_buffer}
net.core.rmem_max = ${udp_buffer}
net.core.wmem_default = ${udp_buffer}
net.core.wmem_max = ${udp_buffer}

# Increase memory mapped files limit
vm.max_map_count = ${nofile}

# Increase number of allowed open file descriptors
fs.nr_open = ${nofile}

# Adjust the swap settings
vm.swappiness = ${swappiness}
vm.vfs_cache_pressure = ${cache_pressure}
EOF"
	sudo sysctl -p /etc/sysctl.d/21-solana-validator.conf
	
	# Increase systemd and session file limits
	sudo bash -c "cat >/etc/security/limits.d/90-solana-nofiles.conf <<EOF
# Increase process file descriptor count limit
* - nofile ${nofile}
# Increase memory locked limit (kB)
* - memlock ${memlock}
EOF"
	
	# set the maximum number of open file descriptors for the shell
	ulimit -n ${nofile}
	
	ok ${msg_sys_tuned}
}

proxy_load(){
	source "${tool%/*}/modules/rpc-proxy.sh" || error "${err_rpc_proxy_apply}"
	rpc_proxy_check
}

rpc_proxy(){
	[ "$#" -le 2 ] || error "${err_arg}"
	if [ -n "$2" ]; then
		# test the proposed host config before enabling it for validator startup
		local CFGFILE=$2 previous_moniker=${moniker} previous_systemd=${systemd}
		[ -s "${CFGFILE}" ] || error "${err_file_read//FILE/${CFGFILE}}"
		read_conf
		[ "${moniker}" = "${previous_moniker}" ] && [ "${systemd}" = "${previous_systemd}" ] || error "${err_rpc_proxy_config}"
		proxy_private_rpc=${private_rpc}
	fi
	proxy_load
	case "$1" in
		check|stage|apply) rpc_proxy_apply "$1" || error "${err_rpc_proxy_apply}";;
		*) error "${err_arg}";;
	esac
}

add_account_index(){ in_array $1 "${args[@]}" || args+=("--account-index $1"); }
add_account_index_key(){ in_array $1 "${args[@]}" || args+=("--account-index-include-key $1"); }
validator(){
	is_linux || { warn ${err_unsupported_os}; return; }
	
	if [ "$1" == 'status' ]; then
		${cmd_status}
		return 0
	fi
	
	if [ "${rpc_proxy:-0}" != 0 ]; then
		proxy_load
		rpc_proxy_ready
		local proxy_args=()
		rpc_proxy_args "$@"
		set -- "${proxy_args[@]}"
		local private_rpc=
	fi
	is_virt || info ${msg_vm_false}
	
	if fd_enabled; then
		[ -x "${fd_bin}" ] || error "${err_file_read//FILE/${fd_bin}}"
		[ -s "${fd_conf}" ] || error "${err_file_read//FILE/${fd_conf}}"
		local estimate bytes ram_kib
		if estimate=$(fd_mem --sort --json); then
			bytes=`printf '%s\n' "${estimate}" | jq -er '.total_bytes | select(type == "number" and . > 0)'` || error "${err_fd_mem_estimate}"
			ram_kib=$(awk '$1 == "MemTotal:" {print $2}' /proc/meminfo) || return $?
			local str=${err_fd_mem_capacity//BYTES/${bytes}}
			[[ "${ram_kib}" =~ ^[0-9]+$ && "${bytes}" =~ ^[0-9]+$ ]] && (( bytes < ram_kib * 1024 )) || error "${str//KIB/${ram_kib}}"
		else
			# earlier releases only provide a text topology report
			fd_mem || return $?
		fi
	fi
	local watchdog_lock=
	if ! fd_enabled || ! is_dryrun; then
		# mount filesystems that are not yet mounted
		info ${msg_mount}
		local d
		for d in "${dirs[@]}"; do remount "${!d}"; done
		
		# set permissions for dirs located in /mnt/*
		for d in "${dirs[@]}"; do
			[[ "${!d}" == /mnt/* ]] && printf '%s\n' "${!d}"
		done | cut -d/ -f1-3 | sort -u | xargs -r -d '\n' sudo chown -R "$USER:" --
		
		# ensure the log directory exists
		mklog ${log}
		
		# play 2a,2b failover scenarios
		watchdog_lock=${PIDFILE//NAME/watchdog}
		pid_lock "${watchdog_lock}" "${lock_timeout}" || return $?
		watchdog
		
		# tune system performance
		sys_tuner
		[ "${cpu_gov}" != 'disabled' ] && cpu_tuner ${cpu_gov}
		
		# jito-relayer
		# check if relayer is enabled and required by the systemd unit file
		if [ -f "${relayer}" ] && relayer_required; then
			# do not restart if running already, as it can cause connection
			# issues with currenlty connected remote validators
			${cmd_relayer_status} &>/dev/null && local status=1
			[ "${status}" != 1 ] && restart_relayer
		fi
	fi
	
	local args=() cmd
	if fd_enabled; then
		${cmd_sudo} "${fd_bin}" configure init all --config "${fd_conf}" || return $?
		log "${msg_pkg_configured//PKG/firedancer}"
	else
		# add args from CLI: flags, options, jito, rakurai
		
		# agave
		if [ -n "${bind_address}" ]; then
			if [ "${bind_address}" == 'auto' ]; then
				# get the external IP address
				bind_address=$(get_wanip) || error ${err_wanip}
			fi
			is_ip "${bind_address}" && args+=("--bind-address ${bind_address}")
		fi
		[ -n "${only_known_rpc}" ]   && args+=("--only-known-rpc")
		[ -n "${private_rpc}" ]      && args+=("--private-rpc")
		[ -n "${no_genesis_fetch}" ] && args+=("--no-genesis-fetch")
		if [ -n "${no_snapshots}" ]; then
			args+=("--no-snapshots")
			unset no_snapshot_fetch
			
			# fixed a bug: if snapshots are disabled, accounts directory
			# with a snapshot leftover blows up over time, so delete the
			# snapshot leftover for the accounts to get cleaned properly
			local d=${accounts}/snapshot
			if [ -n "$(ls -A ${d})" ]; then
				echo "${d}/* ${snapshots}/snapshots/*" | ${sudo} tee ${cleanup} >/dev/null
			fi
		else # snapshots enabled
			[ -n "${no_incremental_snapshots}" ] && args+=("--no-incremental-snapshots")
			if [ "${full_snapshot_interval_slots}" -gt 0 ]; then
				if [ -z "${no_incremental_snapshots}" ]; then
					# only used when incremental snapshots are enabled
					args+=("--full-snapshot-interval-slots ${full_snapshot_interval_slots}")
				else
					snapshot_interval_slots=${full_snapshot_interval_slots}
				fi
			fi
			if [ "${snapshot_interval_slots}" -gt 0 ]; then
				args+=("--snapshot-interval-slots ${snapshot_interval_slots}")
			fi
			
			# accounts_db_hash_threads: 1 if snapshots disabled, 2-6 otherwise
			if [ "${accounts_db_hash_threads:-0}" -lt 2 ]; then
				unset accounts_db_hash_threads
			fi
		fi
		if [ -n "${no_snapshot_fetch}" ]; then
			# check if the most recent snapshot is provided and it's not
			# older than --maximum-local-snapshot-age before setting the
			# --no-snapshot-fetch flag, otherwise it won't start
			local flag='--no-snapshot-fetch'
			local str=${msg_flag_ignored} res
			if res=$(check_snapshot); then
				args+=(${flag})
				str=${msg_flag_allowed}
			fi
			log "${res}, ${str//FLAG/${flag}}"
		fi
		if [ "${accounts_db_hash_threads:-0}" -gt 0 ]; then
			args+=("--accounts-db-hash-threads ${accounts_db_hash_threads}")
		fi
		[ -n "${poh_pinned_cpu_core}" ] && args+=("--poh-pinned-cpu-core ${poh_pinned_cpu_core}")
		[ -n "${xdp_cpu_cores}" ]       && args+=("--xdp-cpu-cores ${xdp_cpu_cores}")
		[ -n "${xdp_interface}" ]       && args+=("--xdp-interface ${xdp_interface}")
		[ -n "${xdp_zero_copy}" ]       && args+=("--xdp-zero-copy")
		
		# jito-solana
		if jito_enabled; then
			[ -n "${commission_bps}" ]        && args+=("--commission-bps ${commission_bps}")
			empty "${block_engine_url}"       || args+=("--block-engine-url ${block_engine_url}")
			empty "${relayer_url}"            || args+=("--relayer-url ${relayer_url}")
			empty "${bam_url}"                || args+=("--bam-url ${bam_url}")
			empty "${shred_receiver_address}" || args+=("--shred-receiver-address ${shred_receiver_address}")
		fi
		
		# jito-relayer
		# check if relayer is enabled and required by the systemd unit file
		if [ -f "${relayer}" ] && relayer_required; then
			add_account_index 'program-id'
			add_account_index_key 'AddressLookupTab1e1111111111111111111111111'
			[ -n "${trust_relayer_packets}" ] && args+=("--trust-relayer-packets")
		fi
		
		# rakurai
		if rakurai_enabled; then
			[ -n "${rewards_merkle_root_authority}" ]  && args+=("--rewards-merkle-root-authority ${rewards_merkle_root_authority}")
			[ -n "${rakurai_activation_program_id}" ]  && args+=("--rakurai-activation-program-id ${rakurai_activation_program_id}")
			[ -n "${reward_distribution_program_id}" ] && args+=("--reward-distribution-program-id ${reward_distribution_program_id}")
			[ -n "${banking_packet_delay_ms}" ]        && args+=("--banking-packet-delay-ms ${banking_packet_delay_ms}")
			[ -n "${target_slot_adjustment_ms}" ]      && args+=("--target-slot-adjustment-ms ${target_slot_adjustment_ms}")
			[ -n "${client_mode}" ]                    && args+=("--client-mode ${client_mode}")
		fi
		
		# fixed a bug: The validator's identity pubkey cannot be a --known-validator
		local pubkey=$(pubkey ${staked}) v
		for v in "${known_id[@]}"; do
			[ "${v}" != "${pubkey}" ] && args+=("--known-validator ${v}")
		done
		
		# free up hugepages if switching from firedancer to agave
		if [ "${free_hugepgs}" == 1 ]; then
			if [ -x "${fd_bin}" ] && [ -s "${fd_conf}" ]; then
				${cmd_sudo} "${fd_bin}" configure fini hugetlbfs --config "${fd_conf}" || return $?
				log "${msg_hugepages_freed}"
			fi
		fi
		
		# if XDP is enabled, grant access for higher level permissions
		if [ -n "${xdp_cpu_cores}" ]; then
			log "${cmd_setcap}"
			${cmd_setcap}
		fi
		
		# re-export the metrics environment variable
		if [ -n "$SOLANA_METRICS_CONFIG" ]; then
			export SOLANA_METRICS_CONFIG=$SOLANA_METRICS_CONFIG
			log "SOLANA_METRICS_CONFIG=\"$SOLANA_METRICS_CONFIG\""
			if [ -n "${env_keep}" ]; then
				env_keep+=',SOLANA_METRICS_CONFIG'
			else
				env_keep="--preserve-env=SOLANA_METRICS_CONFIG"
			fi
		fi
		
		cmd="${cmd_user} ${env_keep} ${validator} $@ "$(implode ' ' "${args[@]}")
	fi
	
	# run the validator
	log "${msg_log_start//CLIENT/${client}}" && ok
	[ -z "${watchdog_lock}" ] || pid_unlock "${watchdog_lock}"
	if fd_enabled; then
		pid_unlock "${action_pidfile}" # systemd owns the running process
		if [ "${EUID}" -eq 0 ] && ! is_dryrun; then exec "${fd_bin}" run --config "${fd_conf}"; fi
		exec ${cmd_sudo} "${fd_bin}" run --config "${fd_conf}"
	fi
	log "${cmd}"
	exec ${cmd}
}
# END validator

# main
[ -z "${action}" ] && action=help
action_pidfile=${PIDFILE//NAME/${pid_action:-${action}}}
# service managers own daemon lifetime exclusion when exec/sudo closes these descriptors
pid_lock "${action_pidfile}" "${PIDWAIT:-0}"
SECONDS=0
${action} "$@"
pid_unlock "${action_pidfile}"
# EOF
