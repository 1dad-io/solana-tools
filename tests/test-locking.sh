#!/bin/bash
# Isolated locking tests: extract helpers without loading validator configuration.
set -e

locking_test_bash=${BASH:-/bin/bash}
locking_test_root=$(cd "$(dirname "$0")/.." && pwd)
locking_test_source=${1:-${locking_test_root}/solana.sh}
locking_test_tmp=$(mktemp -d "${TMPDIR:-/tmp}/solana-tools-locking.XXXXXX")
locking_test_worker=${locking_test_tmp}/worker.sh
export LOCKING_TEST_LIB=${locking_test_tmp}/helpers.sh

cleanup(){
	local status=$? pid
	trap - EXIT
	for pid in $(jobs -pr); do kill "${pid}" 2>/dev/null || :; done
	wait 2>/dev/null || :
	rm -rf "${locking_test_tmp}"
	exit "${status}"
}
trap cleanup EXIT

fail(){ printf 'FAIL: %s\n' "$*" >&2; exit 1; }
wait_file(){
	local file=$1 attempts=0
	while [ ! -f "${file}" ]; do
		[ "${attempts}" -lt 200 ] || fail "timed out waiting for ${file}"
		sleep 0.05
		attempts=$((attempts+1))
	done
}
expect_busy(){
	local file=$1 status=0
	"${locking_test_bash}" -e "${locking_test_worker}" acquire "${file}" 0 try >"${locking_test_tmp}/busy.out" 2>&1 || status=$?
	[ "${status}" -eq 1 ] || fail "contender status ${status}, expected busy status 1"
}
expect_acquirable(){
	"${locking_test_bash}" -e "${locking_test_worker}" acquire "$1" 0 error >/dev/null
}

cat >"${LOCKING_TEST_LIB}" <<'STUBS'
sudo=
LOG=
err_pid_write='Cannot write FILE'
err_pid_exists='Busy FILE'
err_pid_lock='Timeout FILE TIME'
err_pkg_missing='Missing PKG'
pid_lock_files=()
pid_lock_fds=()
pid_lock_depths=()
pid_lock_owners=()
pid_lock_trap_set=
pid_lock_exit_command=
error(){ printf '%s\n' "$*" >&2; exit 1; }
elapsed(){ printf '%ss' "$1"; }
STUBS
awk '
	/^pid_flock\(\)\{/ { copying=1 }
	copying && /^remount\(\)\{/ { exit }
	copying { print }
' "${locking_test_source}" >>"${LOCKING_TEST_LIB}"
for helper in pid_flock pid_lock pid_unlock pid_cleanup; do
	grep -q "^${helper}(){" "${LOCKING_TEST_LIB}" || fail "missing extracted helper ${helper}"
done
"${locking_test_bash}" -n "${LOCKING_TEST_LIB}"

cat >"${locking_test_worker}" <<'WORKER'
#!/bin/bash
set -e
. "${LOCKING_TEST_LIB}"
action=$1
shift
case "${action}" in
acquire)
	pid_lock "$1" "${2:-0}" "${3:-error}"
	printf 'acquired\n'
	pid_unlock "$1"
	;;
hold)
	pid_lock "$1"
	touch "$2"
	while [ ! -f "$3" ]; do sleep 0.05; done
	pid_unlock "$1"
	;;
race)
	while [ ! -f "$2" ]; do sleep 0.01; done
	if pid_lock "$1" 0 try; then
		if ! mkdir "$3"; then printf 'overlap\n' >>"$4"; exit 71; fi
		printf 'entered\n' >>"$5"
		sleep 0.15
		rmdir "$3"
		pid_unlock "$1"
	fi
	;;
multiple)
	pid_lock "$1"
	pid_lock "$2"
	exit 0
	;;
old-owner)
	pid_lock "$1"
	pid_unlock "$1"
	touch "$2"
	while [ ! -f "$3" ]; do sleep 0.05; done
	pid_cleanup
	touch "$4"
	;;
nested)
	pid_lock "$1"
	pid_lock "$1"
	[ "${pid_lock_depths[0]}" -eq 2 ]
	pid_unlock "$1"
	[ "${pid_lock_depths[0]}" -eq 1 ]
	touch "$2"
	while [ ! -f "$3" ]; do sleep 0.05; done
	pid_unlock "$1"
	[ "${#pid_lock_files[@]}" -eq 0 ]
	;;
substitution)
	pid_lock "$1"
	value=$(pid_lock "$1"; pid_unlock "$1"; pid_cleanup; printf child)
	[ "${value}" = child ]
	value=$(pid_unlock "$1"; printf borrowed)
	[ "${value}" = borrowed ]
	[ "${pid_lock_depths[0]}" -eq 1 ]
	[ -s "$1" ]
	touch "$2"
	while [ ! -f "$3" ]; do sleep 0.05; done
	pid_unlock "$1"
	;;
timeout)
	SECONDS=500
	before=$SECONDS
	status=0
	pid_lock "$1" 2 try || status=$?
	[ "${status}" -eq 1 ]
	[ "$((SECONDS-before))" -ge 2 ]
	[ "$((SECONDS-before))" -le 8 ]
	;;
clock)
	SECONDS=500
	pid_lock "$1"
	[ "${SECONDS}" -ge 500 ]
	pid_unlock "$1"
	;;
error)
	pid_lock "$1"
	error intentional
	;;
prior-trap)
	prior_status_file=$2
	prior_message_file=$3
	trap 'printf "%s" "$?" >"${prior_status_file}"; printf preserved >"${prior_message_file}"' EXIT
	pid_lock "$1"
	exit 7
	;;
positional-trap)
	trap 'printf "%s" "$?" >"$2"; printf preserved >"$3"' EXIT
	pid_lock "$1"
	exit 7
	;;
*) exit 64;;
esac
WORKER
"${locking_test_bash}" -n "${locking_test_worker}"

test_busy(){
	local file=${locking_test_tmp}/busy.pid pid
	"${locking_test_bash}" -e "${locking_test_worker}" hold "${file}" "${file}.ready" "${file}.release" &
	pid=$!
	wait_file "${file}.ready"
	expect_busy "${file}"
	touch "${file}.release"
	wait "${pid}"
	expect_acquirable "${file}"
}
test_concurrent(){
	local file=${locking_test_tmp}/race.pid pids=() i
	for ((i=0; i<16; i++)); do
		"${locking_test_bash}" -e "${locking_test_worker}" race "${file}" "${file}.gate" "${file}.critical" "${file}.violations" "${file}.entries" &
		pids+=("$!")
	done
	touch "${file}.gate"
	for i in "${pids[@]}"; do wait "${i}" || fail "concurrent worker failed"; done
	[ ! -s "${file}.violations" ] || fail 'concurrent critical sections overlapped'
	[ -s "${file}.entries" ] || fail 'no concurrent contender acquired the lock'
	expect_acquirable "${file}"
}
test_multiple_cleanup(){
	local a=${locking_test_tmp}/multi-a.pid b=${locking_test_tmp}/multi-b.pid
	"${locking_test_bash}" -e "${locking_test_worker}" multiple "${a}" "${b}"
	[ -f "${a}" ] && [ -f "${b}" ] || fail 'cleanup removed persistent lock files'
	[ ! -s "${a}" ] && [ ! -s "${b}" ] || fail 'cleanup left owner metadata'
	expect_acquirable "${a}"
	expect_acquirable "${b}"
}
test_stale_pid(){
	local file=${locking_test_tmp}/stale.pid
	# Even a live unrelated PID is diagnostic metadata, not exclusion.
	printf '%s' "$$" >"${file}"
	expect_acquirable "${file}"
	printf invalid-pid >"${file}"
	expect_acquirable "${file}"
}
test_old_cleanup(){
	local file=${locking_test_tmp}/ownership.pid old new before after
	"${locking_test_bash}" -e "${locking_test_worker}" old-owner "${file}" "${file}.old-ready" "${file}.clean" "${file}.cleaned" &
	old=$!
	wait_file "${file}.old-ready"
	before=$(ls -i "${file}" | awk '{print $1}')
	"${locking_test_bash}" -e "${locking_test_worker}" hold "${file}" "${file}.new-ready" "${file}.release" &
	new=$!
	wait_file "${file}.new-ready"
	touch "${file}.clean"
	wait_file "${file}.cleaned"
	wait "${old}"
	after=$(ls -i "${file}" | awk '{print $1}')
	[ "${before}" = "${after}" ] || fail 'old cleanup replaced the lock inode'
	[ -s "${file}" ] || fail 'old cleanup erased the new owner metadata'
	expect_busy "${file}"
	touch "${file}.release"
	wait "${new}"
}
test_nested(){
	local file=${locking_test_tmp}/nested.pid pid
	"${locking_test_bash}" -e "${locking_test_worker}" nested "${file}" "${file}.ready" "${file}.release" &
	pid=$!
	wait_file "${file}.ready"
	expect_busy "${file}"
	touch "${file}.release"
	wait "${pid}"
	expect_acquirable "${file}"
}
test_substitution(){
	local file=${locking_test_tmp}/substitution.pid pid
	"${locking_test_bash}" -e "${locking_test_worker}" substitution "${file}" "${file}.ready" "${file}.release" &
	pid=$!
	wait_file "${file}.ready"
	expect_busy "${file}"
	touch "${file}.release"
	wait "${pid}"
	expect_acquirable "${file}"
}
test_timeout(){
	local file=${locking_test_tmp}/timeout.pid pid
	"${locking_test_bash}" -e "${locking_test_worker}" hold "${file}" "${file}.ready" "${file}.release" &
	pid=$!
	wait_file "${file}.ready"
	"${locking_test_bash}" -e "${locking_test_worker}" timeout "${file}"
	"${locking_test_bash}" -e "${locking_test_worker}" clock "${file}.clock"
	touch "${file}.release"
	wait "${pid}"
}
test_error_cleanup(){
	local file=${locking_test_tmp}/error.pid status=0
	"${locking_test_bash}" -e "${locking_test_worker}" error "${file}" >"${file}.out" 2>&1 || status=$?
	[ "${status}" -eq 1 ] || fail "error status ${status}, expected 1"
	[ ! -s "${file}" ] || fail 'error cleanup left owner metadata'
	expect_acquirable "${file}"
}
test_existing_trap(){
	local file=${locking_test_tmp}/trap.pid status=0
	"${locking_test_bash}" -e "${locking_test_worker}" prior-trap "${file}" "${file}.status" "${file}.message" || status=$?
	[ "${status}" -eq 7 ] || fail "exit status ${status}, expected 7"
	[ "$(cat "${file}.status")" = 7 ] || fail 'prior EXIT trap saw wrong exit status'
	[ "$(cat "${file}.message")" = preserved ] || fail 'prior EXIT trap did not execute'
	expect_acquirable "${file}"
}
test_positional_trap(){
	local file=${locking_test_tmp}/positional-trap.pid status=0
	"${locking_test_bash}" -e "${locking_test_worker}" positional-trap "${file}" "${file}.status" "${file}.message" || status=$?
	[ "${status}" -eq 7 ] || fail "exit status ${status}, expected 7"
	[ "$(cat "${file}.status")" = 7 ] || fail 'positional EXIT trap saw wrong exit status'
	[ "$(cat "${file}.message")" = preserved ] || fail 'positional EXIT trap lost its arguments'
	expect_acquirable "${file}"
}
test_process_kill(){
	local file=${locking_test_tmp}/killed.pid pid attempts=0
	"${locking_test_bash}" -e "${locking_test_worker}" hold "${file}" "${file}.ready" "${file}.release" &
	pid=$!
	wait_file "${file}.ready"
	kill -KILL "${pid}"
	wait "${pid}" 2>/dev/null || :
	# A short-lived sleep child can retain an inherited descriptor briefly.
	until "${locking_test_bash}" -e "${locking_test_worker}" acquire "${file}" 0 try >/dev/null 2>&1; do
		[ "${attempts}" -lt 100 ] || fail 'kernel lock survived killed holder'
		sleep 0.05
		attempts=$((attempts+1))
	done
}

locking_test_count=0
for locking_test_name in busy concurrent multiple_cleanup stale_pid old_cleanup nested substitution timeout error_cleanup existing_trap positional_trap process_kill; do
	"test_${locking_test_name}"
	locking_test_count=$((locking_test_count+1))
	printf 'ok %s - %s\n' "${locking_test_count}" "${locking_test_name}"
done
printf 'Passed %s isolated locking tests.\n' "${locking_test_count}"
