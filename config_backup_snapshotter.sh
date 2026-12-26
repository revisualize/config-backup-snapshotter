#!/usr/bin/env bash
# ------------------------------------------------------------------------------
#  config_backup_snapshotter.sh - dated, manifested config-file snapshots
#
#  Author:    Joseph Tracy  <https://revisualized.com>
#  Copyright: (c) 2026 Joseph Tracy. All rights reserved.
#  Origin:    Original work by the author, written on the author's own time
#             from public documentation and public references. Contains no
#             proprietary or employer material.
#  License:   All rights reserved, with one permission: you may clone this
#             repository and run its code in a lab of your own, as the
#             project page describes. See LICENSE.
#  Home:      https://revisualized.com
# ------------------------------------------------------------------------------
#
# config_backup_snapshotter.sh
# Dated, manifested snapshots of watched configuration files.
#
# Usage:
#   bash config_backup_snapshotter.sh snapshot [label]
#   bash config_backup_snapshotter.sh diff
#   bash config_backup_snapshotter.sh list
#
# Exit codes: snapshot/list 0 success, 2 error.
#             diff 0 no changes, 1 changes found, 2 error.
#             A snapshot that copied no file or could not finish, a diff
#             that compared no file or could not read one, and a list that
#             could not read the root or a manifest exit 2.
#
# Configuration via environment (unset or empty means the default):
#   CONFIG_SNAPSHOT_ROOT       where snapshots are stored, an absolute path (a
#                              symbolic link to a directory is followed)
#   CONFIG_SNAPSHOT_RETENTION  how many snapshots to keep, 1 to 9999
#   CONFIG_SNAPSHOT_WATCHED    colon-separated list of files to watch, each a
#                              plain absolute path
#
# A label is 1 to 100 characters from A to Z, a to z, 0 to 9, dot,
# underscore, and hyphen, never "." alone and never holding "..". Anything
# else is refused before a directory is created.
#
set -u
# Snapshots can hold secrets, so what this script creates is closed to others.
umask 077
# Names sort by byte, whatever locale the caller uses.
export LC_ALL=C

snapshot_root="${CONFIG_SNAPSHOT_ROOT:-/var/lib/config_backup_snapshotter}"
retention_count="${CONFIG_SNAPSHOT_RETENTION:-10}"
if [ -n "${CONFIG_SNAPSHOT_WATCHED:-}" ]; then
    IFS=':' read -r -a watched_configuration_files <<< "${CONFIG_SNAPSHOT_WATCHED}"
else
    watched_configuration_files=(
        "/etc/fstab"
        "/etc/exports"
        "/etc/samba/smb.conf"
        "/etc/chrony.conf"
    )
fi

# The characters are spelled out rather than written as ranges, because a
# range such as a-z can admit accented letters in some locales.
label_characters='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-'
snapshot_name_pattern="^[0123456789]{8}T[0123456789]{6}(_[${label_characters}]{1,100})?\$"
snapshot_directories=()
ignored_count=0

fail_run() {
    printf 'ERROR: %s\n' "$1" >&2
    exit 2
}

# A report line that could not be written must not end in success.
report() {
    printf '%s\n' "$1" || fail_run "cannot write the report to standard output"
}

# Fills snapshot_directories, oldest first. Only a real directory named the
# way snapshot names them counts; anything else under the root is not ours,
# so it is never listed, compared, or pruned.
load_snapshot_directories() {
    local entry
    snapshot_directories=()
    ignored_count=0
    if [ ! -e "${snapshot_root}" ]; then
        return 0
    fi
    [ -d "${snapshot_root}" ] || fail_run "snapshot root ${snapshot_root} is not a directory"
    # A root this user may not read would look like one with no snapshots.
    if [ ! -r "${snapshot_root}" ] || [ ! -x "${snapshot_root}" ]; then
        fail_run "snapshot root ${snapshot_root} cannot be read by this user"
    fi
    for entry in "${snapshot_root}"/2*; do
        if [ -d "${entry}" ] && [ ! -L "${entry}" ] \
            && [[ "${entry##*/}" =~ ${snapshot_name_pattern} ]]; then
            snapshot_directories+=("${entry}")
        elif [ -e "${entry}" ]; then
            ignored_count=$(( ignored_count + 1 ))
        fi
    done
}

# Prints how many files a snapshot's manifest records, or returns 1 when the
# manifest is missing or cannot be read.
count_snapshot_files() {
    local manifest_file="${1}/manifest.sha256"
    local manifest_line
    local file_count=0
    if [ ! -f "${manifest_file}" ] || [ -L "${manifest_file}" ] || [ ! -r "${manifest_file}" ]; then
        return 1
    fi
    while IFS= read -r manifest_line; do
        if [[ "${manifest_line}" =~ ^\\?[0123456789abcdef]{64}\ \ / ]]; then
            file_count=$(( file_count + 1 ))
        fi
    done < "${manifest_file}" || return 1
    printf '%s' "${file_count}"
}

# Prints the newest finished snapshot that holds a file, and names each newer
# one it passes over: compared with an empty or unfinished snapshot, every
# unchanged file would look newly created.
latest_snapshot_directory() {
    local position
    local file_count
    load_snapshot_directories
    for (( position = ${#snapshot_directories[@]} - 1; position >= 0; position-- )); do
        file_count="$(count_snapshot_files "${snapshot_directories[position]}")" || file_count=0
        if [ "${file_count}" -gt 0 ]; then
            printf '%s\n' "${snapshot_directories[position]}"
            return 0
        fi
        printf 'passed over, unfinished or holds no file: %s\n' "${snapshot_directories[position]}" >&2
    done
}

# The root is joined to every path below, so a relative one would depend on
# the directory the run started in.
validate_root() {
    if [[ "${snapshot_root}" != /* ]]; then
        fail_run "CONFIG_SNAPSHOT_ROOT '${snapshot_root}' refused: use an absolute path"
    fi
}

# A label becomes part of a directory name under the snapshot root, so it
# may hold no slash and no "..", which would place the snapshot elsewhere.
validate_label() {
    local snapshot_label="${1}"
    if [ "${#snapshot_label}" -gt 100 ] \
        || [ -n "${snapshot_label//[${label_characters}]/}" ] \
        || [ "${snapshot_label}" = "." ] || [[ "${snapshot_label}" == *..* ]]; then
        fail_run "label '${snapshot_label}' refused: use 1 to 100 of A-Z a-z 0-9 . _ - (not '.' and no '..')"
    fi
}

# Pruning keeps the newest N snapshots; 0 would delete the one just made.
validate_retention() {
    if ! [[ "${retention_count}" =~ ^[123456789][0123456789]{0,3}$ ]]; then
        fail_run "CONFIG_SNAPSHOT_RETENTION '${retention_count}' refused: use a whole number from 1 to 9999"
    fi
}

# Succeeds when this user can enter the last directory that exists on the way
# to a file, so the file is known to be absent rather than out of sight.
can_confirm_absence() {
    local resolved_path
    resolved_path="$(readlink -m -- "${1}")" || return 1
    while [ -n "${resolved_path}" ] && [ ! -d "${resolved_path}" ]; do
        resolved_path="${resolved_path%/*}"
    done
    [ -x "${resolved_path:-/}" ]
}

# A watched path is joined to the snapshot directory as it stands, so a
# relative path, or one holding a ".." component, would be copied outside it,
# and a trailing slash would make a file that exists look missing.
validate_watched_files() {
    local watched_file
    if [[ "${CONFIG_SNAPSHOT_WATCHED:-}" == *$'\n'* ]]; then
        fail_run "CONFIG_SNAPSHOT_WATCHED refused: it holds a line break; separate the paths with colons"
    fi
    for watched_file in "${watched_configuration_files[@]}"; do
        if [[ "${watched_file}" != /* ]] || [[ "${watched_file}/" == */../* ]] \
            || [[ "${watched_file}/" == */./* ]] || [[ "${watched_file}/" == *//* ]]; then
            fail_run "watched path '${watched_file}' refused: use a plain absolute path with no '..', '.', or empty component"
        fi
        # Its copy would land on top of the snapshot's own manifest.
        if [ "${watched_file}" = "/manifest.sha256" ] || [ "${watched_file}" = "/manifest.partial" ]; then
            fail_run "watched path '${watched_file}' refused: the snapshot's own manifest uses that name"
        fi
        # A directory would be recorded as MISSING, though it is there.
        if [ -e "${watched_file}" ]; then
            [ -f "${watched_file}" ] || fail_run "watched path '${watched_file}' refused: it is not a regular file"
        elif ! can_confirm_absence "${watched_file}"; then
            fail_run "watched path '${watched_file}' refused: a directory on the way to it is closed to this user"
        fi
    done
}

# Removes every snapshot older than the newest N that hold a file. An empty or
# unfinished snapshot takes no place among the N. The directory just written
# stays even when the clock went back and its name sorts first.
prune_snapshots() {
    local just_written="${1}"
    local kept_count=0
    local position
    local file_count
    local snapshot_directory
    load_snapshot_directories
    for (( position = ${#snapshot_directories[@]} - 1; position >= 0; position-- )); do
        snapshot_directory="${snapshot_directories[position]}"
        if [ "${kept_count}" -lt "${retention_count}" ]; then
            file_count="$(count_snapshot_files "${snapshot_directory}")" || file_count=0
            if [ "${file_count}" -gt 0 ]; then
                kept_count=$(( kept_count + 1 ))
            fi
            continue
        fi
        # Without either manifest there is no sign that this script made it.
        if [ "${snapshot_directory}" = "${just_written}" ] \
            || { [ ! -f "${snapshot_directory}/manifest.sha256" ] \
                && [ ! -f "${snapshot_directory}/manifest.partial" ]; }; then
            continue
        fi
        rm -rf -- "${snapshot_directory}" || fail_run "could not prune ${snapshot_directory}"
        report "pruned: ${snapshot_directory}"
    done
}

command_snapshot() {
    local snapshot_label="${1:-}"
    local snapshot_name
    if [ -n "${snapshot_label}" ]; then
        validate_label "${snapshot_label}"
    fi
    validate_root
    validate_retention
    validate_watched_files
    # Reads the root before anything is written, so a root that could not be
    # pruned afterward is refused here.
    load_snapshot_directories
    snapshot_name="$(date +%Y%m%dT%H%M%S)"
    if [ -n "${snapshot_label}" ]; then
        snapshot_name+="_${snapshot_label}"
    fi
    if ! [[ "${snapshot_name}" =~ ${snapshot_name_pattern} ]]; then
        fail_run "date gave no usable timestamp"
    fi
    local snapshot_directory="${snapshot_root}/${snapshot_name}"
    mkdir -p -- "${snapshot_root}" || fail_run "cannot create ${snapshot_root}"
    # Without -p, mkdir refuses a name that is already there, so a run never
    # writes over an earlier snapshot or through a link left in its place.
    mkdir -- "${snapshot_directory}" \
        || fail_run "cannot create ${snapshot_directory}; if it is already there, use another label or wait a second"

    # The manifest takes its final name only when every file is copied, so an
    # interrupted snapshot is never taken for a finished one.
    local partial_manifest="${snapshot_directory}/manifest.partial"
    : > "${partial_manifest}" || fail_run "cannot write ${partial_manifest}"
    local watched_file
    local snapshot_copy
    local copy_hash
    local copied_count=0
    for watched_file in "${watched_configuration_files[@]}"; do
        snapshot_copy="${snapshot_directory}${watched_file}"
        # Already copied, so the list names this file twice.
        if [ -e "${snapshot_copy}" ]; then
            continue
        fi
        if [ -f "${watched_file}" ]; then
            mkdir -p -- "$(dirname -- "${snapshot_copy}")" \
                || fail_run "cannot create the directory for ${snapshot_copy}"
            cp -p -- "${watched_file}" "${snapshot_copy}" \
                || fail_run "copy failed: ${watched_file}"
            # The copy is hashed, not the live file, which may change between
            # the two reads.
            copy_hash="$(sha256sum < "${snapshot_copy}")" || fail_run "hash failed: ${watched_file}"
            printf '%s  %s\n' "${copy_hash%% *}" "${watched_file}" >> "${partial_manifest}" \
                || fail_run "cannot write ${partial_manifest}"
            copied_count=$(( copied_count + 1 ))
        else
            printf 'MISSING  %s\n' "${watched_file}" >> "${partial_manifest}" \
                || fail_run "cannot write ${partial_manifest}"
        fi
    done
    mv -- "${partial_manifest}" "${snapshot_directory}/manifest.sha256" \
        || fail_run "cannot finish the manifest in ${snapshot_directory}"
    report "snapshot created: ${snapshot_directory} (${copied_count} files)"

    # A snapshot that copied nothing is kept, because its manifest records
    # each watched file as MISSING, but it never prunes: a mistyped watch
    # list must not delete the good snapshots that came before it.
    if [ "${copied_count}" -eq 0 ]; then
        fail_run "snapshot ${snapshot_directory} copied 0 files: every watched file was missing; nothing was pruned"
    fi
    prune_snapshots "${snapshot_directory}"
}

# Succeeds when the manifest records a hash for the path, so a copy that is
# not there was lost or is out of sight, not absent at capture.
manifest_records_file() {
    local manifest_line
    while IFS= read -r manifest_line; do
        if [ "${manifest_line:64}" = "  ${2}" ]; then
            return 0
        fi
    done < "${1}/manifest.sha256"
    return 1
}

command_diff() {
    local baseline_directory
    validate_root
    validate_watched_files
    baseline_directory="$(latest_snapshot_directory)" || exit 2
    if [ -z "${baseline_directory}" ]; then
        fail_run "nothing compared: no finished snapshot under ${snapshot_root} holds a file; run snapshot first"
    fi

    local changes_found=0
    local compared_count=0
    local unread_count=0
    local diff_status
    local watched_file
    local snapshot_copy
    for watched_file in "${watched_configuration_files[@]}"; do
        snapshot_copy="${baseline_directory}${watched_file}"
        if [ ! -f "${snapshot_copy}" ] && manifest_records_file "${baseline_directory}" "${watched_file}"; then
            report "not compared, its copy in the snapshot is gone or out of reach: ${watched_file}"
            unread_count=$(( unread_count + 1 ))
        elif [ -f "${snapshot_copy}" ] && [ -f "${watched_file}" ]; then
            # diff exits 1 when the files differ and 2 when it could not
            # compare them, so the two are kept apart.
            diff_status=0
            diff -u -- "${snapshot_copy}" "${watched_file}" || diff_status=$?
            if [ "${diff_status}" -gt 1 ]; then
                report "not compared, could not be read: ${watched_file}"
                unread_count=$(( unread_count + 1 ))
                continue
            fi
            compared_count=$(( compared_count + 1 ))
            if [ "${diff_status}" -eq 1 ]; then
                changes_found=1
            fi
        elif [ -f "${snapshot_copy}" ]; then
            report "DELETED since snapshot: ${watched_file}"
            compared_count=$(( compared_count + 1 ))
            changes_found=1
        elif [ -f "${watched_file}" ]; then
            report "CREATED since snapshot: ${watched_file}"
            compared_count=$(( compared_count + 1 ))
            changes_found=1
        else
            report "not compared, missing live and in the snapshot: ${watched_file}"
        fi
    done
    if [ "${unread_count}" -gt 0 ]; then
        fail_run "${unread_count} watched file(s) could not be read, so this diff is incomplete"
    fi
    if [ "${compared_count}" -eq 0 ]; then
        fail_run "nothing compared: no watched file exists live or in ${baseline_directory}"
    fi
    if [ "${changes_found}" -eq 0 ]; then
        report "no changes since ${baseline_directory}"
    fi
    return "${changes_found}"
}

command_list() {
    local position
    local file_count
    local unreadable_count=0
    validate_root
    [ -e "${snapshot_root}" ] || fail_run "snapshot root ${snapshot_root} does not exist"
    load_snapshot_directories
    for (( position = 0; position < ${#snapshot_directories[@]}; position++ )); do
        if file_count="$(count_snapshot_files "${snapshot_directories[position]}")"; then
            report "${snapshot_directories[position]}  (${file_count} files)"
        else
            report "${snapshot_directories[position]}  (manifest missing)"
            unreadable_count=$(( unreadable_count + 1 ))
        fi
    done
    if [ "${#snapshot_directories[@]}" -eq 0 ]; then
        report "no snapshots under ${snapshot_root}"
    fi
    if [ "${ignored_count}" -gt 0 ]; then
        printf 'left alone, not named the way snapshot names them: %s other item(s) starting with 2\n' "${ignored_count}" >&2
    fi
    if [ "${unreadable_count}" -gt 0 ]; then
        fail_run "${unreadable_count} snapshot manifest(s) missing or unreadable"
    fi
}

# Run the dispatcher only when executed directly, so tests can source the
# functions without triggering a run.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Shell options exported by the caller would change how this script reads
    # names and exit codes, so they are put back to their defaults.
    set +e +f
    shopt -u nocasematch failglob
    unset GLOBIGNORE GLOBSORT
    case "${1:-}" in
        snapshot) command_snapshot "${2:-}" ;;
        diff)     command_diff ;;
        list)     command_list ;;
        *)        printf 'usage: %s snapshot [label] | diff | list\n' "$0" >&2; exit 2 ;;
    esac
fi
