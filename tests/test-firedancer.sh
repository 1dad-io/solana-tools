#!/bin/bash
# exercise FD commands and staged installs without a node, network or privileges
set -e
repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/solana-tools-fd.XXXXXXXX")
trap 'rm -rf -- "${work}"' EXIT
sed -n '/^# BEGIN firedancer$/,/^# END firedancer$/p' "${repo}/solana.sh" > "${work}/functions"
source "${work}/functions"
error(){ echo "$*" >&2; exit 1; }
TAG_FD=
if fd_enabled; then exit 1; fi
TAG_FD=active_release
fd_enabled
fd_bin="${work}/manual firedancer"
fd_conf="${repo}/testnet/config.toml"
cat > "${fd_bin}" <<'MOCK'
#!/bin/bash
printf '%s\n' "$@"
MOCK
chmod +x "${fd_bin}"
[ "$(fd_mem --sort --json)" = "$(printf '%s\n' mem --sort --json --config "${fd_conf}")" ]
cmd_sudo=
[ "$(fd_monitor)" = "$(printf '%s\n' monitor --config "${fd_conf}")" ]
if (fd_mem --bad) >/dev/null 2>&1; then exit 1; fi
for fd_conf in "${repo}/testnet/config.toml" "${repo}/testnet/config-firebam.toml"; do
	[ "$(fd_udp_ports | sort -n | xargs)" = '8001 8003 8004 8701 8702 9001 9007' ]
done
fd_conf="${work}/bad.toml"
sed 's/port = 8001/port = 65536/' "${repo}/testnet/config.toml" > "${fd_conf}"
if fd_udp_ports >/dev/null; then exit 1; fi
echo 'PASS: manual release, memory flags, monitor and configured UDP ports'

HOME="${work}/home"
tool="${work}/solana.sh"
CFGFILE="${work}/tools.conf"
git_firedancer=https://fixture.invalid/firedancer.git
fd_build_jobs=16
parent="${HOME}/.local/share/solana/fd"
mkdir -p "${parent}/v1/bin"
ln -s "${parent}/v1" "${parent}/active_release"
echo TAG_FD=v1 > "${CFGFILE}"
get_pkg(){ :; }
git(){
	printf "%s\n" "$*" >> "${work}/git-calls"
	if [ "$1" = clone ]; then
		local dest="${!#}"
		mkdir -p "${dest}/.git"
		printf '#!/bin/bash\nexit 0\n' > "${dest}/deps.sh"
		chmod +x "${dest}/deps.sh"
	fi
}
make(){
	[ . -ef "${work}/firedancer" ] || return 1
	[ "$*" = '-j16 firedancer' ] || return 1
	[ "${fail}" != build ] || return 9
	mkdir -p build
	printf '#!/bin/bash\n[ "$1" = version ] && exit %s\n' "${binary_status:-0}" > build/firedancer
	chmod +x build/firedancer
}
save_conf(){
	[ "${fail}" != save ] || exit 1
	printf '%s=%s\n' "$1" "$2" > "${CFGFILE}"
}
# use rename(2) on macOS to model GNU mv -T
if [ "$(uname -s)" = Darwin ]; then
	mv(){ [ "$1" = -Tf ] || return 1; ruby --disable-gems -e 'File.rename(ARGV[0], ARGV[1])' "$2" "$3"; }
fi
for fail in build binary save; do
	binary_status=0
	if [ "${fail}" = binary ]; then binary_status=7; fi
	if fd_install_release v2 "${git_firedancer}" "${work}/firedancer"; then exit 1; fi
	[ "$(readlink "${parent}/active_release")" = "${parent}/v1" ]
	[ "$(cat "${CFGFILE}")" = TAG_FD=v1 ]
done
grep -Fq -- "-C ${work}/firedancer fetch ${git_firedancer} refs/tags/v2:refs/tags/v2" "${work}/git-calls"
[ "$(grep -c '^clone --branch' "${work}/git-calls")" = 1 ]
fail= binary_status=0
fd_install_release v2 "${git_firedancer}" "${work}/firedancer"
[ "$(readlink "${parent}/active_release")" = "${parent}/v2" ]
[ "$(cat "${CFGFILE}")" = TAG_FD=v2 ]
force=1 fail=build
if fd_install_release v2 "${git_firedancer}" "${work}/firedancer"; then exit 1; fi
"${parent}/v2/bin/firedancer" version
echo 'PASS: failed build, failed version check, activation rollback and forced rebuild'

awk '/^validator\(\)\{/{copy=1} copy{print} copy && /^}$/{exit}' "${repo}/solana.sh" > "${work}/validator"
source "${work}/validator"
is_linux(){ return 0; }
is_virt(){ return 0; }
is_dryrun(){ return 1; }
dirs=(ledger)
ledger="$work/ledger"
cpu_gov=performance
info(){ :; }
ok(){ :; }
remount(){ echo mount >> "$calls"; }
xargs(){ if [ "$1" = -r ]; then cat >/dev/null; echo ownership >> "$calls"; else command xargs "$@"; fi; }
mklog(){ echo mklog >> "$calls"; }
sys_tuner(){ echo sys >> "$calls"; }
cpu_tuner(){ echo cpu >> "$calls"; }
relayer="$work/relayer"
touch "$relayer"
relayer_required(){ return 0; }
cmd_relayer_status=false
restart_relayer(){ echo relayer >> "$calls"; }
pid_lock(){ :; }
pid_unlock(){ :; }
watchdog(){ echo watchdog >> "$calls"; }
log(){ :; }
awk(){
	if [ "$2" = /proc/meminfo ]; then echo 1024; else command awk "$@"; fi
}
export calls="${work}/startup" bytes_required=800000 config_status=0
cat > "${fd_bin}" <<'MOCK'
#!/bin/bash
printf '%s\n' "$1" >> "${calls}"
case "$1" in
	mem) printf '{"total_bytes":%s}\n' "${bytes_required}";;
	configure) exit "${config_status}";;
	run) exit 0;;
	*) exit 1;;
esac
MOCK
fd_conf="${repo}/testnet/config.toml"
cmd_sudo=env
(validator)
[ "$(xargs < "${calls}")" = 'mem mount ownership mklog watchdog sys cpu relayer configure run' ]
: > "${calls}"
bytes_required=2000000
if (validator) >/dev/null 2>&1; then exit 1; fi
[ "$(xargs < "${calls}")" = mem ]
: > "${calls}"
bytes_required=800000 config_status=12
if (validator); then exit 1; else [ "$?" = 12 ]; fi
[ "$(xargs < "${calls}")" = 'mem mount ownership mklog watchdog sys cpu relayer configure' ]
echo 'PASS: startup checks memory before hugepages and propagates init failures'
