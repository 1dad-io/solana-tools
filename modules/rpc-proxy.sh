# sourced by solana.sh only for an explicitly requested proxy
rpc_proxy_check(){
	[ "${rpc_proxy:-0}" = 1 ] && [ "${proxy_private_rpc}" = 0 ] &&
		[ "${setup_ufw_rpc-unset}" = '' ] && ! fd_enabled || error "${err_rpc_proxy_config}"
	local port
	for port in "${rpc_port}" "${rpc_proxy_backend_port:=18899}"; do
		[[ ${port} =~ ^[1-9][0-9]{0,4}$ ]] && (( port < 65535 )) || error "${err_rpc_proxy_port}"
	done
	(( rpc_port + 1 < rpc_proxy_backend_port || rpc_proxy_backend_port + 1 < rpc_port )) || error "${err_rpc_proxy_port}"
}

rpc_proxy_render(){
	local backend=${rpc_proxy_backend_port} http=${rpc_port} ws=$((rpc_port+1))
	local peer= acl='allow 127.0.0.1;' ip ips
	local rate=${rpc_proxy_snapshot_rate:-64m} per_ip=${rpc_proxy_snapshot_per_ip:-2} total=${rpc_proxy_snapshot_total:-8}
	[[ ${rate} =~ ^[1-9][0-9]{0,7}[km]?$ && ${per_ip} =~ ^[1-9][0-9]{0,3}$ && ${total} =~ ^[1-9][0-9]{0,3}$ ]] || return 1
	if [ -n "${ssh_host}" ]; then
		is_ip "${ssh_host}" || return 1
		peer="${ssh_host} 1;"
	fi
	case "${setup_ufw_ws}" in
		0) ws="127.0.0.1:${ws}";;
		'') acl='allow all;';;
		*) read -ra ips <<< "${setup_ufw_ws//,/ }"
			for ip in "${ips[@]}"; do
				[ "${ip}" != 0 ] || continue
				is_ip "${ip%/*}" || return 1
				[[ ${ip} != */* || ${ip##*/} =~ ^([0-9]|[12][0-9]|3[0-2])$ ]] || return 1
				[[ ${ip} != */*/* ]] || return 1
				acl+=" allow ${ip};"
			done;;
	esac
	if [ "$1" = stage ]; then
		backend=${rpc_port}
		http="127.0.0.1:${rpc_proxy_backend_port}"
		ws="127.0.0.1:$((rpc_proxy_backend_port+1))"
	fi
	awk -v http="${http}" -v ws="${ws}" -v backend="${backend}" -v backend_ws="$((backend+1))" \
		-v peer="${peer}" -v acl="${acl}" -v rate="${rate}" -v per_ip="${per_ip}" -v total="${total}" '
		BEGIN {
			upstream = "http://127.0.0.1:" backend
			line["http"] = "listen " http ";"
			line["ws"] = "listen " ws ";"
			line["peer"] = peer
			line["ws_acl"] = acl " deny all;"
			line["snapshot_ip"] = "limit_conn snapshot_ip " per_ip ";"
			line["snapshot_total"] = "limit_conn snapshot_total " total ";"
			line["snapshot_rate"] = "limit_rate " rate ";"
			line["rpc_backend"] = "proxy_pass " upstream "/;"
			line["ws_backend"] = "proxy_pass http://127.0.0.1:" backend_ws "/;"
			line["snapshot_backend"] = "proxy_pass " upstream "$uri;"
			line["snapshot_redirect"] = "proxy_redirect " upstream "/ /;"
			line["generation"] = "content_by_lua_block { ngx.say(\"@GENERATION@\") }"
		}
		/# rpc_proxy:/ {
			key = $0
			sub(/^.*# rpc_proxy:/, "", key)
			sub(/[[:space:]]+$/, "", key)
			if (!(key in line)) {
				print FILENAME ": unknown rpc_proxy marker " key > "/dev/stderr"
				failed = 1
				next
			}
			seen[key]++
			match($0, /^[[:space:]]*/)
			print substr($0, 1, RLENGTH) line[key]
			next
		}
		{ print }
		END {
			for (key in line) if (seen[key] != 1) {
				print FILENAME ": expected one rpc_proxy marker for " key > "/dev/stderr"
				failed = 1
			}
			if (failed) exit 1
		}' "${tool%/*}/etc/openresty/rpc-proxy.conf"
}

rpc_proxy_args(){
	# replace only rpc listener arguments supplied by the unit
	local opt wan value checked=0
	wan=$(get_wanip) && is_ip "${wan}" || error "${err_wanip}"
	proxy_args=()
	while [ "$#" -gt 0 ]; do
		opt=$1
		shift
		case "${opt}" in
			--private-rpc) continue;;
			--no-port-check) checked=1; proxy_args+=("${opt}"); continue;;
			--rpc-port|--rpc-bind-address|--public-rpc-address)
				[ "$#" -gt 0 ] || error "${err_rpc_proxy_port}"
				value=$1
				shift;;
			--rpc-port=*|--rpc-bind-address=*|--public-rpc-address=*) value=${opt#*=}; opt=${opt%%=*};;
			*) proxy_args+=("${opt}"); continue;;
		esac
		case "${opt}" in
			--rpc-port) [ "${value}" = "${rpc_port}" ] || error "${err_rpc_proxy_port}";;
			--rpc-bind-address) [ "${value}" = 0.0.0.0 ] || error "${err_rpc_proxy_port}";;
			--public-rpc-address) [ "${value}" = "${wan}:${rpc_port}" ] || error "${err_rpc_proxy_port}";;
		esac
	done
	[ "${checked}" = 1 ] || error "${err_rpc_proxy_check}"
	proxy_args+=(--rpc-bind-address 127.0.0.1 --rpc-port "${rpc_proxy_backend_port}" --public-rpc-address "${wan}:${rpc_port}")
}

rpc_proxy_config(){
	local rendered generation
	rendered=$(rpc_proxy_render "${1:-}") || return 1
	generation=$(printf '%s\n' "${rendered}" | sha256sum) || return 1
	printf '%s\n' "${rendered//@GENERATION@/${generation%% *}}"
}

rpc_proxy_unit_args(){
	local command unit_args proxy_args unit=${systemd:-$(get_systemd)}
	command=$(systemctl show -p ExecStart --value "${unit}.service") || return 1
	read -ra unit_args <<< "${command}"
	rpc_proxy_args "${unit_args[@]}"
}

rpc_proxy_reload(){
	local url=$1 expected=$2 attempt
	sudo systemctl reload openresty || return 1
	for attempt in {1..10}; do
		[ "$(curl --noproxy '*' -fsS -m 1 "${url}")" != "${expected}" ] || return 0
		sleep 1
	done
	return 1
}

rpc_proxy_apply()(
	set -e
	local dest=/etc/openresty/rpc-proxy.conf tmp expected previous
	rpc_proxy_unit_args || exit 1
	tmp=$(mktemp -d) || exit 1
	trap 'rm -rf -- "$tmp"' EXIT
	rpc_proxy_config "$1" > "${tmp}/new" || exit 1
	sudo install -d /var/log/openresty || exit 1
	sudo openresty -t -c "${tmp}/new" || exit 1
	case "$1" in
		check) return 0;;
		stage) sudo openresty -c "${tmp}/new" -g "daemon off; pid ${tmp}/nginx.pid;" && return 0; return 1;;
	esac
	local active=0
	if systemctl is-active --quiet openresty; then
		systemctl show -p ExecStart --value openresty | grep -Fq -- "-c ${dest}" || return 1
		active=1
	fi
	local dropin=/etc/systemd/system/openresty.service.d/solana-rpc.conf
	sudo install -d "${dest%/*}" "${dropin%/*}" || return 1
	if ! cmp -s "${tool%/*}${dropin}" "${dropin}"; then
		cp_conf "${dropin}" || return 1
		sudo systemctl daemon-reload || return 1
	elif [ "$(systemctl show -p NeedDaemonReload --value openresty)" = yes ]; then
		sudo systemctl daemon-reload || return 1
	fi
	local generation_pattern='s/.*ngx.say("\([a-f0-9]*\)").*/\1/p'
	expected=$(sed -n "${generation_pattern}" "${tmp}/new")
	[[ ${expected} =~ ^[a-f0-9]{64}$ ]] || return 1
	local url=http://127.0.0.1:${rpc_port}/solana-tools/config
	if cmp -s "${tmp}/new" "${dest}"; then
		[ "${active}" = 1 ] || return 0
		[ "$(curl --noproxy '*' -fsS -m 2 "${url}")" != "${expected}" ] || return 0
	fi
	if [ "${active}" = 1 ]; then
		cp "${dest}" "${tmp}/old" || return 1
		previous=$(sed -n "${generation_pattern}" "${tmp}/old")
		[[ ${previous} =~ ^[a-f0-9]{64}$ ]] || return 1
	fi
	sudo install -m 644 "${tmp}/new" "${dest}.next" && sudo mv -f "${dest}.next" "${dest}" || exit 1
	if [ "${active}" = 1 ]; then
		rpc_proxy_reload "${url}" "${expected}" && return 0
		sudo install -m 644 "${tmp}/old" "${dest}.next" &&
			sudo mv -f "${dest}.next" "${dest}" &&
			rpc_proxy_reload "${url}" "${previous}" || error "${err_rpc_proxy_restore}"
		return 1
	fi
)

rpc_proxy_ready(){
	local dest=/etc/openresty/rpc-proxy.conf
	[ -s "${dest}" ] && cmp -s "${dest}" <(rpc_proxy_config) &&
		systemctl is-enabled --quiet openresty &&
		systemctl show -p ExecStart --value openresty | grep -Fq -- "-c ${dest}" || error "${err_rpc_proxy_ready}"
}
