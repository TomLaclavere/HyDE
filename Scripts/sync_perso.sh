#!/usr/bin/env bash
#|---/ /+------------------------------------------------+---/ /|#
#|--/ /-| Sync personal files between this repo and $HOME |--/ /-|#
#|-/ /--| TomLaclavere                                    |-/ /--|#
#|/ /---+------------------------------------------------+/ /---|#
#
# The files listed in perso_files.lst are deployed by HyDE with the "preserve"
# action, which never overwrites a file that already exists. This script is
# what carries a change made on one machine to the others:
#
#   machine A:  ./sync_perso.sh capture   # live -> repo
#               git diff; git commit; git push
#   machine B:  ./install.sh -u           # git pull, restore, then apply
#
# apply backs up every file it replaces under
# ${XDG_CACHE_HOME:-~/.cache}/hyde/perso-backup/<date>/. Neither mode ever
# deletes a file.

set -uo pipefail

scrDir="$(dirname "$(realpath "$0")")"
cloneDir="${CLONE_DIR:-$(dirname "${scrDir}")}"
srcRoot="${cloneDir}/Configs"
listFile="${scrDir}/perso_files.lst"
configHome="${XDG_CONFIG_HOME:-${HOME}/.config}"
backupDir="${XDG_CACHE_HOME:-${HOME}/.cache}/hyde/perso-backup/$(date +'%y%m%d_%Hh%Mm%Ss')"

mode=""
dryRun=0

usage() {
	cat <<EOF
Usage: $0 <apply|capture> [-n|--dry-run]

    apply      Copy the files listed in perso_files.lst from the repo to this
               machine, backing up what they replace.
    capture    Copy the same files from this machine into the repo, so they
               can be reviewed with git diff, committed and pushed.
    -n         Only show what would change.
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
	apply | capture) mode="$1" ;;
	-n | --dry-run) dryRun=1 ;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		echo "Unknown argument: $1" >&2
		usage >&2
		exit 2
		;;
	esac
	shift
done

if [ -z "${mode}" ]; then
	usage >&2
	exit 2
fi
if [ ! -f "${listFile}" ]; then
	echo "Error: ${listFile} not found" >&2
	exit 1
fi

# Where a path relative to Configs/ lives on this machine.
live_path() {
	case "$1" in
	.config/*) printf '%s\n' "${configHome}/${1#.config/}" ;;
	*) printf '%s\n' "${HOME}/$1" ;;
	esac
}

# True when the two paths already hold the same thing. Symlinks are compared
# by where they point, not by the file behind them.
same_content() {
	local s="$1" d="$2"
	if [ -L "${s}" ] || [ -L "${d}" ]; then
		[ -L "${s}" ] && [ -L "${d}" ] && [ "$(readlink "${s}")" = "$(readlink "${d}")" ]
		return
	fi
	[ -f "${d}" ] && cmp -s "${s}" "${d}"
}

updated=0
unchanged=0
failed=0
backedUp=0

# copy_file <source> <destination> <label>
copy_file() {
	local s="$1" d="$2" label="$3"

	if [ -e "${d}" ] || [ -L "${d}" ]; then
		if same_content "${s}" "${d}"; then
			unchanged=$((unchanged + 1))
			return 0
		fi
		if [ -d "${d}" ] && [ ! -L "${d}" ]; then
			echo "  [skip]   ${label} (a directory is in the way)" >&2
			failed=$((failed + 1))
			return 0
		fi
	fi

	if [ "${dryRun}" -eq 1 ]; then
		echo "  [would]  ${label}"
		updated=$((updated + 1))
		return 0
	fi

	# Only apply touches the live system, so only apply keeps a backup; capture
	# writes into the repo, where git already has the previous version.
	if [ "${mode}" = "apply" ] && { [ -e "${d}" ] || [ -L "${d}" ]; }; then
		if ! { mkdir -p "$(dirname "${backupDir}/${label}")" && cp -a "${d}" "${backupDir}/${label}"; }; then
			echo "  [error]  ${label} (backup failed, left untouched)" >&2
			failed=$((failed + 1))
			return 0
		fi
		backedUp=$((backedUp + 1))
	fi

	if mkdir -p "$(dirname "${d}")" && cp -a --remove-destination "${s}" "${d}"; then
		echo "  [update] ${label}"
		updated=$((updated + 1))
	else
		echo "  [error]  ${label}" >&2
		failed=$((failed + 1))
	fi
}

# copy_entry <source> <destination> <relative path>
copy_entry() {
	local s="$1" d="$2" rel="$3" f

	if [ -d "${s}" ] && [ ! -L "${s}" ]; then
		while IFS= read -r -d '' f; do
			copy_file "${f}" "${d}/${f#"${s}"/}" "${rel}/${f#"${s}"/}"
		done < <(find "${s}" \( -type f -o -type l \) -print0 | sort -z)
	elif [ -e "${s}" ] || [ -L "${s}" ]; then
		copy_file "${s}" "${d}" "${rel}"
	else
		echo "  [missing] ${rel} (not found at ${s})" >&2
	fi
}

case "${mode}" in
apply) echo "[perso] apply :: repo -> ${HOME}" ;;
capture) echo "[perso] capture :: ${HOME} -> ${srcRoot}" ;;
esac
[ "${dryRun}" -eq 1 ] && echo "[perso] dry-run :: nothing is written"

while IFS= read -r rel || [ -n "${rel}" ]; do
	rel="${rel%%#*}"
	rel="${rel#"${rel%%[![:space:]]*}"}"
	rel="${rel%"${rel##*[![:space:]]}"}"
	rel="${rel%/}"
	[ -z "${rel}" ] && continue

	repoPath="${srcRoot}/${rel}"
	livePath="$(live_path "${rel}")"
	if [ "${mode}" = "apply" ]; then
		copy_entry "${repoPath}" "${livePath}" "${rel}"
	else
		copy_entry "${livePath}" "${repoPath}" "${rel}"
	fi
done <"${listFile}"

echo "[perso] ${updated} updated, ${unchanged} unchanged, ${failed} failed"
if [ "${mode}" = "apply" ] && [ "${backedUp}" -gt 0 ]; then
	echo "[perso] previous versions saved in ${backupDir}"
fi
if [ "${mode}" = "capture" ] && [ "${dryRun}" -ne 1 ]; then
	echo "[perso] review the result before committing:"
	git -C "${cloneDir}" status --short -- Configs
fi

[ "${failed}" -eq 0 ]
