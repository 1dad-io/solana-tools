#!/bin/bash -e
# Copyright (c) Solfege Limited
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

set -e
tool=$HOME/solana-tools/solana.sh

usage(){
	cat <<'EOF'
Usage: snapshot.sh --download
       snapshot.sh --make SLOT [ledger-tool options]
       snapshot.sh --make SLOT [options] --then SLOT [options]

Use --incremental --stage-incrementals to move older incrementals aside
after the new archive is created. If --then is given, staging happens
before the second pass. Use exclusive access to the archive directory.
Staged archives are kept under tmp/ for manual removal after verification.
EOF
}

error(){ echo "$*" >&2; exit 1; }

download(){
	local d=${tool%/*}/solana-snapshot-finder rpc_url max_age
	[ -d "${d}" ] || error "${d##*/} not installed"
	rpc_url=$("${tool}" export rpc_url)
	max_age=$("${tool}" export maximum_local_snapshot_age)
	"${d}/venv/bin/python" "${d}/snapshot-finder.py" \
		--url "${rpc_url}" --snapshots "${snapshots}" \
		--incremental-snapshot-archive-path "${snapshots_inc}" \
		--maximum-local-snapshot-age "${max_age:-2500}"
}

make_snapshot(){
	local slot=$1 next_slot= file old keep= tmp
	local first=() before=() sudo=() incremental=0 stage=0
	shift
	while [ $# -gt 0 ] && [ "$1" != --then ]; do
		case "$1" in
		--stage-incrementals) stage=1;;
		--incremental) incremental=1; first+=("$1");;
		*) first+=("$1");;
		esac
		shift
	done
	if [ $# -gt 0 ]; then
		shift
		next_slot=$1
		[[ ${next_slot} =~ ^[0-9]+$ ]] || error "expected a slot after --then"
		shift
		for file in "$@"; do
			case "${file}" in
			--then) error "only two passes are supported";;
			--stage-incrementals) error "put --stage-incrementals before --then";;
			esac
		done
	fi
	if [ "${stage}" = 0 ]; then
		"${tool}" make-snapshot -- "${slot}" "${first[@]}" || return $?
		[ -z "${next_slot}" ] || "${tool}" make-snapshot -- "${next_slot}" "$@"
		return
	fi
	[ "${incremental}" = 1 ] || error "--stage-incrementals requires --incremental in the first pass"
	[ -d "${snapshots_inc}" ] && [ -r "${snapshots_inc}" ] && [ -x "${snapshots_inc}" ] || error "cannot read ${snapshots_inc}"
	local run_as
	run_as=$("${tool}" export sudo)
	read -r -a sudo <<< "${run_as}"
	shopt -s nullglob
	before=("${snapshots_inc}"/incremental-snapshot-*.tar.*)
	"${tool}" make-snapshot -- "${slot}" "${first[@]}"
	
	for file in "${snapshots_inc}"/incremental-snapshot-*.tar.*; do
		for old in "${before[@]}"; do [ "${file}" != "${old}" ] || continue 2; done
		[ -z "${keep}" ] || error "multiple new incremental archives; cannot select one to keep"
		keep=${file}
	done
	local base_slot output_slot full=
	[[ ${keep##*/} =~ ^incremental-snapshot-([0-9]+)-([0-9]+)-[[:alnum:]]+\.tar\.(zst|lz4|bz2|gz)$ ]] &&
		[ -f "${keep}" ] && [ -s "${keep}" ] || error "expected one new incremental archive after creating a snapshot from slot ${slot}"
	base_slot=${BASH_REMATCH[1]}
	output_slot=${BASH_REMATCH[2]}
	for file in "${snapshots}/snapshot-${base_slot}-"*.tar.*; do
		[[ ${file##*/} =~ ^snapshot-${base_slot}-[[:alnum:]]+\.tar\.(zst|lz4|bz2|gz)$ ]] || continue
		[ -f "${file}" ] && [ -s "${file}" ] || continue
		full=${file}
		break
	done
	[ -n "${full}" ] || error "missing full snapshot for base slot ${base_slot} in ${snapshots}"
	for old in "${before[@]}"; do
		[[ ${old##*/} =~ ^incremental-snapshot-[0-9]+-[0-9]+-[[:alnum:]]+\.tar\.(zst|lz4|bz2|gz)$ ]] || continue
		[ -f "${old}" ] || continue
		if [ -z "${tmp}" ]; then
			"${sudo[@]}" mkdir -p "${snapshots_inc}/tmp"
			tmp=$("${sudo[@]}" mktemp -d "${snapshots_inc}/tmp/incrementals-XXXXXXXX")
			echo "Moving previous incrementals to ${tmp}"
		fi
		"${sudo[@]}" mv -- "${old}" "${tmp}/"
	done
	echo "Keeping ${keep} (output slot ${output_slot}, base slot ${base_slot})"
	[ -z "${next_slot}" ] || "${tool}" make-snapshot -- "${next_slot}" "$@"
}

case "$1" in
-h|--help|'') usage; exit 0;;
-d|--download) [ $# -eq 1 ] || error "unexpected download arguments";;
-m|--make) [[ $2 =~ ^[0-9]+$ ]] || error "expected a snapshot slot";;
*) usage >&2; exit 1;;
esac
snapshots=$("${tool}" export snapshots)
if [ -z "${snapshots}" ]; then snapshots=$("${tool}" export ledger); fi
snapshots_inc=$("${tool}" export snapshots_inc)
snapshots_inc=${snapshots_inc:-${snapshots}}
[ -n "${snapshots}" ] || error "missing snapshot directory"
action=$1
shift
case "${action}" in
-d|--download) download;;
-m|--make) make_snapshot "$@";;
esac
