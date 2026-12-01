#!/bin/bash
# Exercise real functions with fixture identities and mocked node/system commands.
set -e
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/solana-tools-locking-integration.XXXXXX")
workers=()
cleanup(){
	for worker in "${workers[@]}"; do kill "$worker" 2>/dev/null || :; wait "$worker" 2>/dev/null || :; done
	rm -rf "$work"
}
trap cleanup EXIT
awk '/^(read_wd|save_wd|is_staked|pid_flock|pid_lock|pid_unlock|pid_cleanup|trim|start|stop|restart|txvote|set_vote_identity|rxvote|vote_off|vote_on|watchdog|update|update_relayer|restart_relayer)\(\)\{/{copy=1} copy{print} copy && /^}$/{copy=0}' "$repo/solana.sh" > "$work/functions.sh"
awk '/^# main$/{copy=1; next} /^# EOF$/{copy=0} copy{print}' "$repo/solana.sh" > "$work/main.sh"
cat > "$work/fixture.sh" <<'FIXTURE'
#!/bin/bash
set -e
source "$1/functions.sh"
scenario=$2
fixture=$3
tool=$fixture/solana.sh
PIDFILE=$fixture/locks/NAME.pid
sudo= cmd_sudo= cmd_user= env_keep=
LOGFILE=$fixture/log
trimmed=$fixture/trimmed
trim_ttl=3600 trim_idle_time=0 lock_timeout=0 now=1
auth_voter=$fixture/auth.json staked=$fixture/staked.json unstaked=$fixture/junk.json keypair=$fixture/identity.json
ledger=$fixture/ledger vote_acc=fixture-vote rpc_url=fixture-rpc
validator=mock_validator fdctl=$fixture/missing-fdctl
wd_data=$fixture/wd-data wd_boot=$fixture/wd-boot wd_start=$fixture/wd-start
cmd_trim=mock_trim cmd_mtime=mock_mtime
is_linux(){ return 0; }
is_dryrun(){ return 1; }
is_num(){ [[ "$1" =~ ^[0-9]+$ ]]; }
fd_enabled(){ return 1; }
rakurai_enabled(){ return 1; }
jito_enabled(){ return 1; }
log(){ return 0; }
warn(){ return 0; }
info(){ return 0; }
ok(){ return 0; }
rotate(){ return 0; }
error(){ printf 'ERROR: %s\n' "$*" >&2; exit 1; }
elapsed(){ printf '%s' "$1"; }
mock_mtime(){ date +%s; }
pubkey(){ printf 'fixture-key\n'; }
get_vote_history_file(){ printf '%s\n' "$fixture/vote-history.bin"; }
mkalias(){ printf 'fixture-alias\n'; }
fd_sanitize(){ printf '%s\n' "$*"; }
mock_validator(){ printf '%s\n' "$*" >> "$fixture/validator-calls"; }
wait4e(){ return 0; }
wait4r(){
	if [ -f "$fixture/wait-for-window" ]; then
		: > "$fixture/waiting"
		while [ ! -f "$fixture/release-window" ]; do sleep 0.02; done
	fi
}
mock_trim(){
	printf 'trim\n' >> "$fixture/trim-calls"
	: > "$fixture/trimming"
	while [ -f "$fixture/block-trim" ] && [ ! -f "$fixture/release-trim" ]; do sleep 0.02; done
	return "${trim_result:-0}"
}
starter(){
	# Model validator startup acquiring watchdog coordination in a new process.
	bash "$fixture_driver" "$test_work" probe-watchdog "$fixture"
	: > "$fixture/restarted"
}
stopper(){
	: > "$fixture/stopping"
	while [ -f "$fixture/block-stop" ] && [ ! -f "$fixture/release-stop" ]; do sleep 0.02; done
}
case "$scenario" in
trim) trim;;
cron-trim) pid_lock "$fixture/locks/trim.pid"; trim; pid_unlock "$fixture/locks/trim.pid";;
forced-trim) force=1; trim;;
failed-trim) trim_result=7; trim;;
restart) dirs=(); restart;;
dispatch-restart)
	dirs=() action=restart
	source "$test_work/main.sh"
	[ "$PIDFILE" = "$fixture/locks/NAME.pid" ]
	[ -f "$fixture/locks/restart.pid" ]
	[ -f "$fixture/locks/validator-control.pid" ]
	[ -f "$fixture/locks/watchdog.pid" ]
	[ "${#pid_lock_files[@]}" -eq 0 ];;
dispatch-txvote)
	txvote(){ [ "$PIDFILE" = "$fixture/locks/NAME.pid" ]; [ "${pid_lock_files[0]}" = "$fixture/locks/watchdog.pid" ]; }
	action=txvote pid_action=watchdog
	source "$test_work/main.sh"
	[ "$PIDFILE" = "$fixture/locks/NAME.pid" ]
	[ -f "$fixture/locks/watchdog.pid" ] && [ ! -e "$fixture/locks/txvote.pid" ]
	[ "${#pid_lock_files[@]}" -eq 0 ];;
stop) stop;;
probe-watchdog) pid_lock "$fixture/locks/watchdog.pid" 0 try; pid_unlock "$fixture/locks/watchdog.pid";;
hold-watchdog)
	pid_lock "$fixture/locks/watchdog.pid"
	: > "$fixture/watchdog-held"
	while [ ! -f "$fixture/release-watchdog" ]; do sleep 0.02; done;;
vote-off) vote_off;;
nested-vote-off)
	pid_lock "$fixture/locks/watchdog.pid"
	res=$(vote_off)
	if bash "$fixture_driver" "$test_work" probe-watchdog "$fixture"; then exit 90; fi
	pid_unlock "$fixture/locks/watchdog.pid"
	bash "$fixture_driver" "$test_work" probe-watchdog "$fixture";;
agave-send|fd-send|fd-send-failed|fd-empty-new|fd-receive|fd-forced|fd-rejected)
	fd_enabled(){ [[ $scenario != agave-send ]]; }
	fd_bin=mock_fd fd_conf="$fixture/config.toml"
	printf '[failover]\nenabled = false\n' > "$fd_conf"
	f="$fixture/vote-history.bin"
	mock_fd(){
		printf '%s\n' "$@" >> "$fixture/args"
		case "$scenario" in
			fd-send|fd-send-failed) echo final > "$f"; mv "$f" "$f.bak";;
			fd-rejected) return 7;;
		esac
	}
	case "$scenario" in
		agave-send|fd-send|fd-send-failed)
			mock_validator(){ echo final > "$f"; printf '%s\n' "$@" > "$fixture/args"; }
			is_staked(){ return 0; }
			ssh_host=peer ssh_tool=tool
			json_rpc(){ echo ok; }
			echo preliminary > "$f"
			ssh_(){ if [[ "$4" == "mv -f -- "* ]]; then bash -c "$4"; return; fi; case "$5" in export) if [[ $6 == vote_history_dir ]]; then echo "$fixture"; fi;; rxvote) cp "$fixture/vote-history.bin.new" "$fixture/received";; esac; }
			scp_(){
				[[ $5 == "$fixture/vote-history.bin.part" ]] || return 1
				if [[ $scenario == fd-send-failed && $4 == *.bak ]]; then echo partial > "$5"; return 1; fi
				cp "$4" "$5"
			}
			if [[ $scenario == fd-send-failed ]]; then
				if (txvote); then exit 1; fi
				[ -s "$f.part" ] && [ ! -e "$f.new" ] && [ ! -e "$fixture/received" ] || exit 1
				exit 0
			fi
			txvote
			[ "$(cat "$fixture/received")" = final ]
			if [[ $scenario == agave-send ]]; then
				[ "$(xargs < "$fixture/args")" = "-l $ledger set-identity $unstaked" ]
			else
				[ "$(xargs < "$fixture/args")" = "set-identity $unstaked --config $fd_conf" ]
			fi;;
		fd-empty-new)
			echo existing > "$f"
			: > "$f.new"
			state_ttl_seconds=60
			sudo(){ [ "$1" = chown ]; }
			err_file_missing='missing FILE'
			if res=$(rxvote 2>&1); then exit 1; fi
			[[ $res == *"missing $f.new"* ]]
			[ "$(cat "$f")" = existing ]
			[ ! -e "$fixture/args" ]
			[ "$(readlink "$keypair")" = junk.json ];;
		fd-receive|fd-rejected)
			echo transferred > "$f.new"
			state_ttl_seconds=60
			sudo(){ [ "$1" = chown ]; }
			if [ "$scenario" = fd-rejected ]; then
				if (rxvote); then exit 1; fi
				[ "$(readlink "$keypair")" = junk.json ]
			else
				rxvote
				[ "$(readlink "$keypair")" = staked.json ]
			fi
			[ "$(cat "$f")" = transferred ]
			[ "$(xargs < "$fixture/args")" = "set-identity $staked --vote-history-file $f --config $fd_conf" ];;
		fd-forced)
			json_rpc(){ if [ "$2" = getSlot ]; then echo 105; else echo '{}'; fi; }
			jq(){ echo 90; }
			vote_on
			[ "$(readlink "$keypair")" = staked.json ]
			[ "$(xargs < "$fixture/args")" = "set-identity $staked --config $fd_conf" ];;
	esac;;
unsafe-vote-on)
	json_rpc(){ printf 'unknown\n'; }
	jq(){ printf 'null\n'; }
	status=0
	vote_on || status=$?
	[ "$status" -eq 2 ]
	bash "$fixture_driver" "$test_work" probe-watchdog "$fixture";;
safe-vote-on)
	json_rpc(){ if [ "$2" = getSlot ]; then printf '105\n'; else printf '{}\n'; fi; }
	jq(){ printf '90\n'; }
	vote_on
	[ "$(readlink "$keypair")" = staked.json ]
	[ -s "$fixture/validator-calls" ]
	bash "$fixture_driver" "$test_work" probe-watchdog "$fixture";;
paired-start)
	failures=1 failures_offset=0
	is_main(){ return 1; }
	implode(){ shift; echo "$*"; }
	validator(){ watchdog; }
	# an attended standalone restart keeps the voting identity
	ssh_host=
	echo "123:staked:restart:0:Y" > "$wd_data"
	touch "$wd_start"
	ln -sf staked.json "$keypair"
	validator
	[ "$keypair" -ef "$staked" ]
	[ ! -e "$wd_start" ]
	ssh_host=peer
	echo "123:staked:restart:0:Y" > "$wd_data"
	touch "$wd_start"
	validator
	[ "$keypair" -ef "$staked" ]
	[ ! -e "$wd_start" ]
	echo "123:staked:restart:0:Y" > "$wd_data"
	validator
	[ "$keypair" -ef "$unstaked" ]
	ln -sf staked.json "$keypair"
	touch "$wd_boot"
	echo "123:staked:reboot:0:Y" > "$wd_data"
	validator
	[ "$keypair" -ef "$unstaked" ]
	[ -s "$fixture/validator-calls" ];;
native-role)
	fd_enabled(){ return 0; }
	fd_conf=$fixture/config.toml
	printf '[failover]\nenabled=true\n[tiles.rpc]\nrpc_listen_port=9889\n' > "$fd_conf"
	expected=11111111111111111111111111111111
	pubkey(){ echo 11111111111111111111111111111111; }
	is_pubkey(){ [[ "$1" =~ ^[1-9A-HJ-NP-Za-km-z]{32,44}$ ]]; }
	json_rpc(){ [ "$1" = http://127.0.0.1:9889 ] && [ "$2" = getIdentity ] && printf '%s' "$reply"; }
	reply='{"identity":"11111111111111111111111111111111"}'
	is_staked
	ln -sf staked.json "$keypair"
	reply='{"identity":"22222222222222222222222222222222"}'
	rc=0; is_staked || rc=$?; [ "$rc" = 1 ]
	reply='{}'
	rc=0; is_staked || rc=$?; [ "$rc" = 2 ]
	echo '123:staked:offline:2:Y' > "$wd_data"; touch "$wd_boot"
	implode(){ shift; echo "$*"; }
	info(){ echo "$*" >> "$fixture/info"; }
	watchdog
	grep -Fq 'staked=?' "$fixture/info"
	[ "$(cat "$wd_data")" = '123:staked:offline:2:Y' ] && [ -f "$wd_boot" ]
	[ ! -e "$fixture/validator-calls" ]
	bash "$fixture_driver" "$test_work" probe-watchdog "$fixture";;
peer-maintenance)
	ssh_host=peer
	ssh_open(){ :; }
	ssh_close(){ :; }
	echo '123:unstaked:delinq:0:Y' > "$wd_data"
	[ "$(watchdog status restart)" = enabled ]
	watchdog off restart 123-1
	[ "$(watchdog status restart)" = disabled ]
	watchdog on restart 123-2
	[ "$(watchdog status restart)" = disabled ]
	watchdog on restart 123-1
	[ "$(watchdog status restart)" = enabled ]
	watchdog off
	watchdog off restart 123-3
	watchdog on restart 123-3
	[ "$(watchdog status restart)" = disabled ]
	echo '123:unstaked:delinq:0:D:123-4:123-5:456:peer' > "$wd_data"
	watchdog on restart 123-4
	read_wd
	[ "$ready:$owner:$peer:$token:$previous" = 'N::peer:123-5:456' ]
	ln -sf staked.json "$keypair"
	if (watchdog off restart 123-4); then exit 1; fi;;
watchdog-status) watchdog status; bash "$fixture_driver" "$test_work" probe-watchdog "$fixture";;
cancel-update|cancel-fd-update|cancel-relayer-update)
	systemd=fixture relayerd=fixture
	git_anza=fixture git_firedancer=fixture git_jito_relayer=fixture
	TAG=v1 RELAYER_TAG=v1
	fd_enabled(){ return 0; }
	relayer_enabled(){ return 0; }
	menu_version(){ return 23; }
	status=0
	case "$scenario" in
		cancel-update) update || status=$?; resource=validator-control;;
		cancel-fd-update) TAG_FD=v1 fd=1 update || status=$?; resource=validator-control;;
		cancel-relayer-update) update_relayer || status=$?; resource=relayer-control;;
	esac
	[ "$status" -eq 23 ]
	[ "${#pid_lock_files[@]}" -eq 0 ];;
*) exit 99;;
esac
FIXTURE
export test_work=$work fixture_driver=$work/fixture.sh
new_fixture(){
	fixture=$work/$1
	mkdir "$fixture"
	printf 'auth\n' > "$fixture/auth.json"
	printf 'staked\n' > "$fixture/staked.json"
	printf 'junk\n' > "$fixture/junk.json"
	ln -s junk.json "$fixture/identity.json"
}
run(){ bash "$work/fixture.sh" "$work" "$1" "$fixture"; }
wait_for(){
	local attempt
	for ((attempt=0; attempt<250; attempt++)); do [ -e "$1" ] && return 0; sleep 0.02; done
	printf 'Timed out waiting for %s\n' "$1" >&2
	exit 1
}
finish_worker(){ wait "${workers[0]}"; workers=(); }
one_trim(){ [ "$(awk 'END {print NR}' "$fixture/trim-calls")" -eq 1 ]; }

new_fixture running
: > "$fixture/block-trim"
run cron-trim & workers=($!)
wait_for "$fixture/trimming"
run forced-trim
run restart
[ -f "$fixture/restarted" ]
one_trim
: > "$fixture/release-trim"
finish_worker
printf 'PASS: restart and forced trim skip an already running trim\n'

new_fixture waiting
: > "$fixture/wait-for-window"
run trim & workers=($!)
wait_for "$fixture/waiting"
run forced-trim
[ ! -e "$fixture/trim-calls" ]
: > "$fixture/release-window"
finish_worker
one_trim
printf 'PASS: trim exclusion covers the restart-window wait\n'

new_fixture failed
status=0
run failed-trim || status=$?
[ "$status" -eq 7 ] && [ ! -e "$fixture/trimmed" ]
run trim
[ -f "$fixture/trimmed" ]
printf 'PASS: failed trim releases its lock without starting the cooldown\n'

new_fixture lifecycle
: > "$fixture/block-stop"
run stop & workers=($!)
wait_for "$fixture/stopping"
if run restart 2>/dev/null; then exit 1; fi
: > "$fixture/release-stop"
finish_worker
run restart
[ -f "$fixture/restarted" ]
printf 'PASS: stop and restart share lifecycle exclusion; startup can acquire watchdog\n'

new_fixture identity
run hold-watchdog & workers=($!)
wait_for "$fixture/watchdog-held"
if run vote-off 2>/dev/null; then exit 1; fi
[ ! -e "$fixture/validator-calls" ]
: > "$fixture/release-watchdog"
finish_worker
run nested-vote-off
[ "$(readlink "$fixture/identity.json")" = junk.json ]
printf 'PASS: identity changes share watchdog exclusion and nested calls retain the parent lock\n'

new_fixture unsafe
run unsafe-vote-on
[ ! -e "$fixture/validator-calls" ]
printf 'PASS: unsafe takeover returns 2 and releases watchdog coordination\n'

new_fixture safe
run safe-vote-on
printf 'PASS: forced takeover still switches identity without vote history\n'

new_fixture watchdog
run watchdog-status
printf 'PASS: watchdog status releases its function lock\n'

for scenario in cancel-update cancel-fd-update cancel-relayer-update; do
	new_fixture "$scenario"
	run "$scenario"
done
printf 'PASS: cancelled updates preserve status and release all function locks\n'

new_fixture dispatch-restart
run dispatch-restart
printf 'PASS: action dispatch preserves the template and separates nested resource locks\n'

new_fixture dispatch-txvote
run dispatch-txvote
printf 'PASS: txvote dispatch keeps watchdog coordination without replacing the template\n'

for scenario in agave-send fd-send fd-send-failed fd-empty-new fd-receive fd-forced fd-rejected; do
	new_fixture "$scenario"
	run "$scenario"
done
printf 'PASS: Agave and FD publish final history, failed transfers stay unpublished, and FD handles forced and rejected switches\n'

new_fixture peer-maintenance
run peer-maintenance
printf 'PASS: peer watchdog restores only its own restart pause\n'

new_fixture paired-start
run paired-start
printf 'PASS: attended Agave startup preserves identity; ready paired watchdog demotes on unattended restart and reboot\n'

new_fixture native-role
run native-role
printf 'PASS: native live identity and unknown watchdog state handling\n'
