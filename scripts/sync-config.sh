#!/usr/bin/env bash
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
template=$root/etc/default/solana-tools.conf
config=$root/solana-tools.conf
[[ -f $config && ! -L $config ]] || { echo "expected a regular file at $config" >&2; exit 1; }

work=$(mktemp -d "$root/.sync-config.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cp -p "$config" "$work/original"
cp -p "$work/original" "$work/result"

# use the template for defaults and comment spelling, leaving local lines in order
awk '
function key(line) {
	sub(/^[[:space:]]*#?[[:space:]]*(export[[:space:]]+)?/, "", line)
	if (line !~ /^[[:alpha:]_][[:alnum:]_]*=/) return ""
	sub(/=.*/, "", line)
	return line
}
function normalized(line) {
	line=tolower(line)
	gsub(/[[:space:]]+/, " ", line)
	sub(/[.;]$/, "", line)
	return line
}
function new_setting(k) {
	if (k in present) return
	if (k == "fd_config") print fd_comment
	print defaults[k]
	present[k]=1
}
NR==FNR {
	if (/^# /) canonical[normalized($0)]=$0
	if (/^# fd_config:/) fd_comment=$0
	else if (/^#   leave blank/) fd_comment=fd_comment "\n" $0
	if (/^[[:alpha:]_][[:alnum:]_]*=/) defaults[key($0)]=$0
	next
}
{
	lines[++count]=$0
	k=key($0)
	if (k!="") present[k]=1
}
END {
	for (i=1; i<=count; i++) {
		line=lines[i]
		k=key(line)
		if (k=="git_firedancer") new_setting("git_firebam")
		if (line=="# Welcome to the solana-tools configuration file. Use solana.sh -h" &&
		    lines[i+1]=="# for more information about this script.") {
			line="# see solana.sh -h for command-line help"; i++
		} else if (line=="# localhost (if up)" && lines[i+1]=="# ->rpc_url (if set)" &&
		           lines[i+2]=="# ->moniker (default)") {
			line="# try localhost first, then rpc_url if set, then the moniker default"; i+=2
		} else if (line=="# firedancer version (leave blank to disable)" ||
		           line=="# Firedancer release tag, active_release for a manual build, or blank for Agave")
			line="# TAG_FD: release tag, active_release for a manual build, or blank for Agave"
		else if (line=="# config path, absolute or relative to the cluster directory (blank selects the vendor default)")
			line=fd_comment
		else if (line=="# By default, the automatic invocation of cpu_tuner is disabled.")
			line="# cpu_tuner is disabled by default"
		else if (line=="# Airdrop & Rebalance") line="# airdrop and rebalance"
		else if (line=="# jito-solana") line="# jito"
		else if (line=="# rakurai (testnet)") line="# rakurai"
		n=normalized(line)
		print (n in canonical ? canonical[n] : line)
		if (k=="TAG_FD") {
			if (!("fd_build_jobs" in present)) {
				new_setting("fd_build_jobs")
				new_setting("fd_config")
			}
		}
		if (k=="fd_build_jobs") new_setting("fd_config")
	}
	# older configs may lack the usual insertion points
	for (i=1; i<=4; i++) {
		k=(i==1?"TAG_FD":i==2?"fd_build_jobs":i==3?"fd_config":"git_firebam")
		new_setting(k)
	}
}' "$template" "$work/original" > "$work/result"

bash -n "$work/result"
if cmp -s "$work/original" "$work/result"; then echo "config already synced"; exit 0; fi
cmp -s "$config" "$work/original" || { echo "config changed during sync" >&2; exit 1; }
# keep the pre-sync copy without replacing an existing backup
if [[ ! -e $config.bak && ! -L $config.bak ]]; then ln "$work/original" "$config.bak"; fi
mv -f "$work/result" "$config"
echo "synced $config"
