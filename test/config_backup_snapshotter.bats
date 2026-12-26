#!/usr/bin/env bats
# Tests for config_backup_snapshotter.sh. Run with: bats test/

setup() {
  export CONFIG_SNAPSHOT_ROOT="$(mktemp -d)"
  export CONFIG_SNAPSHOT_RETENTION=3
  WORK="$(mktemp -d)"
  printf 'alpha\n' > "${WORK}/a.conf"
  printf 'beta\n'  > "${WORK}/b.conf"
  export CONFIG_SNAPSHOT_WATCHED="${WORK}/a.conf:${WORK}/b.conf"
  source "${BATS_TEST_DIRNAME}/../config_backup_snapshotter.sh"
}
# Leaves the work directory before removing it, for the test that enters it.
teardown() { cd "${BATS_TEST_DIRNAME}"; rm -rf "${CONFIG_SNAPSHOT_ROOT}" "${WORK}"; }

@test "snapshot creates a dated directory with a manifest" {
  command_snapshot first
  local d; d="$(latest_snapshot_directory)"
  [ -d "${d}" ]
  grep -q "a.conf" "${d}/manifest.sha256"
}

@test "snapshot copies each watched file into the snapshot tree" {
  command_snapshot
  local d; d="$(latest_snapshot_directory)"
  [ -f "${d}${WORK}/a.conf" ]
  [ -f "${d}${WORK}/b.conf" ]
}

@test "diff returns 0 when nothing has changed" {
  command_snapshot
  run command_diff
  [ "${status}" -eq 0 ]
}

@test "diff returns 1 after a watched file changes" {
  command_snapshot
  printf 'alpha-modified\n' > "${WORK}/a.conf"
  run command_diff
  [ "${status}" -eq 1 ]
}

@test "retention keeps only the newest N snapshots" {
  for i in 1 2 3 4 5; do sleep 1.01; command_snapshot "s${i}"; done
  local kept; kept="$(find "${CONFIG_SNAPSHOT_ROOT}" -maxdepth 1 -name '2*' -type d | wc -l)"
  [ "${kept}" -eq 3 ]
}

@test "list reports the stored snapshots" {
  command_snapshot
  run command_list
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"files)"* ]]
}

# The tests below run the script as a user does, with bash and the
# environment, so the checks in the dispatcher path are exercised too.

run_tool() {
  run bash "${BATS_TEST_DIRNAME}/../config_backup_snapshotter.sh" "${@}"
}

count_snapshots() {
  find -H "${CONFIG_SNAPSHOT_ROOT}" -mindepth 1 -maxdepth 1 -type d -name '2*' | wc -l
}

@test "a label holding a slash is refused and nothing is created" {
  # The root sits two levels inside the work directory, so a label that
  # escapes it would land in the work directory, where the test can see it.
  rmdir "${CONFIG_SNAPSHOT_ROOT}"
  CONFIG_SNAPSHOT_ROOT="${WORK}/outer/root"
  mkdir -p "${CONFIG_SNAPSHOT_ROOT}"
  run_tool snapshot "/../../escaped"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"label"* ]]
  [ "$(count_snapshots)" -eq 0 ]
  [ ! -e "${WORK}/escaped" ]
  [ -z "$(ls -A "${CONFIG_SNAPSHOT_ROOT}")" ]
}

@test "a label of two dots, or holding two dots, is refused" {
  run_tool snapshot ".."
  [ "${status}" -eq 2 ]
  run_tool snapshot "before..after"
  [ "${status}" -eq 2 ]
  [ "$(count_snapshots)" -eq 0 ]
}

@test "a label with a space or longer than 100 characters is refused" {
  run_tool snapshot "two words"
  [ "${status}" -eq 2 ]
  run_tool snapshot "$(printf 'a%.0s' {1..101})"
  [ "${status}" -eq 2 ]
  [ "$(count_snapshots)" -eq 0 ]
}

@test "a label with an accented letter or a full-width letter is refused" {
  run_tool snapshot "$(printf 'caf\303\251')"
  [ "${status}" -eq 2 ]
  run_tool snapshot "$(printf '\357\274\241')"
  [ "${status}" -eq 2 ]
  [ "$(count_snapshots)" -eq 0 ]
}

@test "a label of letters, digits, dot, underscore, and hyphen is kept" {
  run_tool snapshot "before_smb-change.v2"
  [ "${status}" -eq 0 ]
  [ -d "$(find "${CONFIG_SNAPSHOT_ROOT}" -mindepth 1 -maxdepth 1 -type d -name '*_before_smb-change.v2')" ]
}

@test "a retention count that is not 1 to 9999 is refused before anything is created" {
  local retention_value
  for retention_value in 0 abc -1 +3 007 10000 99999999999999999999 " 5"; do
    CONFIG_SNAPSHOT_RETENTION="${retention_value}" run_tool snapshot
    [ "${status}" -eq 2 ]
  done
  [ "$(count_snapshots)" -eq 0 ]
}

@test "retention 9999 is accepted" {
  CONFIG_SNAPSHOT_RETENTION=9999 run_tool snapshot
  [ "${status}" -eq 0 ]
  [ "$(count_snapshots)" -eq 1 ]
}

@test "a snapshot that copies no file exits 2 and prunes nothing" {
  CONFIG_SNAPSHOT_RETENTION=1 run_tool snapshot good
  [ "${status}" -eq 0 ]
  sleep 1.01
  CONFIG_SNAPSHOT_RETENTION=1 CONFIG_SNAPSHOT_WATCHED="${WORK}/a.cnof" run_tool snapshot mistyped
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"0 files"* ]]
  [ -n "$(find "${CONFIG_SNAPSHOT_ROOT}" -mindepth 1 -maxdepth 1 -type d -name '*_good')" ]
}

@test "list prints one count per snapshot when every watched file was missing" {
  local list_line_count
  CONFIG_SNAPSHOT_WATCHED="${WORK}/missing.conf" run_tool snapshot
  run_tool list
  list_line_count="$(printf '%s\n' "${output}" | wc -l)"
  [ "${list_line_count}" -eq 1 ]
  [[ "${output}" == *"(0 files)" ]]
}

@test "list on a snapshot root that does not exist exits 2 and says so" {
  CONFIG_SNAPSHOT_ROOT="${WORK}/no_such_root" run_tool list
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"does not exist"* ]]
}

@test "list on an empty snapshot root says there are no snapshots" {
  run_tool list
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"no snapshots under"* ]]
}

@test "a snapshot root reached through a symbolic link is listed and pruned" {
  local real_root="${WORK}/real_root"
  local linked_root="${WORK}/linked_root"
  mkdir -p "${real_root}"
  ln -s "${real_root}" "${linked_root}"
  CONFIG_SNAPSHOT_ROOT="${linked_root}" CONFIG_SNAPSHOT_RETENTION=1 run_tool snapshot first
  sleep 1.01
  CONFIG_SNAPSHOT_ROOT="${linked_root}" CONFIG_SNAPSHOT_RETENTION=1 run_tool snapshot second
  [ "${status}" -eq 0 ]
  [ "$(find "${real_root}" -mindepth 1 -maxdepth 1 -type d -name '2*' | wc -l)" -eq 1 ]
  CONFIG_SNAPSHOT_ROOT="${linked_root}" run_tool list
  [[ "${output}" == *"_second  (2 files)"* ]]
}

@test "diff that could compare no file exits 2 and says so" {
  CONFIG_SNAPSHOT_WATCHED="${WORK}/missing.conf" run_tool snapshot
  CONFIG_SNAPSHOT_WATCHED="${WORK}/missing.conf" run_tool diff
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"nothing compared"* ]]
}

@test "a relative watched path is refused and nothing is created" {
  cd "${WORK}"
  CONFIG_SNAPSHOT_WATCHED="a.conf" run_tool snapshot
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"watched path 'a.conf' refused"* ]]
  [ -z "$(ls -A "${CONFIG_SNAPSHOT_ROOT}")" ]
  run_tool snapshot good
  CONFIG_SNAPSHOT_WATCHED="${WORK}/a.conf:b.conf" run_tool diff
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"watched path 'b.conf' refused"* ]]
}

@test "a watched path with a .. component is refused, and two dots in a file name are kept" {
  CONFIG_SNAPSHOT_WATCHED="${WORK}/../${WORK##*/}/a.conf" run_tool snapshot
  [ "${status}" -eq 2 ]
  CONFIG_SNAPSHOT_WATCHED="${WORK}/a.conf:${WORK}/.." run_tool snapshot
  [ "${status}" -eq 2 ]
  [ -z "$(ls -A "${CONFIG_SNAPSHOT_ROOT}")" ]
  printf 'gamma\n' > "${WORK}/a..b.conf"
  CONFIG_SNAPSHOT_WATCHED="${WORK}/a..b.conf" run_tool snapshot
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"(1 files)"* ]]
}

@test "list on a snapshot root this user may not read exits 2 and says so" {
  run_tool snapshot
  chmod 300 "${CONFIG_SNAPSHOT_ROOT}"
  if [ -r "${CONFIG_SNAPSHOT_ROOT}" ]; then
    chmod 700 "${CONFIG_SNAPSHOT_ROOT}"
    skip "this user can read any directory, so the case cannot be made"
  fi
  run_tool list
  chmod 700 "${CONFIG_SNAPSHOT_ROOT}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"cannot be read"* ]]
  [[ "${output}" != *"no snapshots under"* ]]
}

@test "diff that cannot read a watched file exits 2 and does not call it changed" {
  run_tool snapshot
  chmod 000 "${WORK}/a.conf"
  if [ -r "${WORK}/a.conf" ]; then
    chmod 600 "${WORK}/a.conf"
    skip "this user can read any file, so the case cannot be made"
  fi
  run_tool diff
  chmod 600 "${WORK}/a.conf"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"not compared, could not be read: ${WORK}/a.conf"* ]]
}

@test "a watched path that is a directory is refused and nothing is created" {
  mkdir "${WORK}/a_directory"
  CONFIG_SNAPSHOT_WATCHED="${WORK}/a.conf:${WORK}/a_directory" run_tool snapshot
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"is not a regular file"* ]]
  [ -z "$(ls -A "${CONFIG_SNAPSHOT_ROOT}")" ]
}

@test "a snapshot whose hash cannot be written exits 2 and prunes nothing" {
  CONFIG_SNAPSHOT_RETENTION=1 run_tool snapshot good
  mkdir "${WORK}/stub"
  printf '#!/bin/sh\nexit 1\n' > "${WORK}/stub/sha256sum"
  chmod 755 "${WORK}/stub/sha256sum"
  sleep 1
  CONFIG_SNAPSHOT_RETENTION=1 PATH="${WORK}/stub:${PATH}" run_tool snapshot
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"hash failed: ${WORK}/a.conf"* ]]
  [ -n "$(find "${CONFIG_SNAPSHOT_ROOT}" -maxdepth 1 -name '*_good')" ]
}

# A stand-in for a command: the body becomes a script that is found first.
stub() {
  mkdir -p "${WORK}/stub"
  printf '#!/bin/bash\n%s\n' "${2}" > "${WORK}/stub/${1}"
  chmod 755 "${WORK}/stub/${1}"
}

run_tool_with_stubs() { PATH="${WORK}/stub:${PATH}" run_tool "${@}"; }

@test "a snapshot root whose own name starts with 2 is never pruned" {
  CONFIG_SNAPSHOT_ROOT="${WORK}/2026-snapshots"
  mkdir "${CONFIG_SNAPSHOT_ROOT}"
  printf 'keep\n' > "${CONFIG_SNAPSHOT_ROOT}/notes"
  CONFIG_SNAPSHOT_RETENTION=1 run_tool snapshot
  [ "${status}" -eq 0 ]
  [ -f "${CONFIG_SNAPSHOT_ROOT}/notes" ]
  [ "$(count_snapshots)" -eq 1 ]
}

@test "a directory this script did not make is not pruned, listed, or compared" {
  mkdir "${CONFIG_SNAPSHOT_ROOT}/2020_archive" "${CONFIG_SNAPSHOT_ROOT}/2999_notes" "${CONFIG_SNAPSHOT_ROOT}/20200101T000000"
  CONFIG_SNAPSHOT_RETENTION=1 run_tool snapshot
  [ "${status}" -eq 0 ]
  [ -d "${CONFIG_SNAPSHOT_ROOT}/2020_archive" ]
  [ -d "${CONFIG_SNAPSHOT_ROOT}/20200101T000000" ]
  run_tool diff
  [ "${status}" -eq 0 ]
  run_tool list
  [[ "${output}" != *"2020_archive"* ]]
  [[ "${output}" == *"2 other item(s)"* ]]
}

@test "a line break in the snapshot root does not reach a neighboring directory" {
  mkdir "${WORK}/neighbor"
  printf 'keep\n' > "${WORK}/neighbor/notes"
  CONFIG_SNAPSHOT_ROOT="${WORK}/neighbor"$'\nroot' CONFIG_SNAPSHOT_RETENTION=1 run_tool snapshot
  [ -f "${WORK}/neighbor/notes" ]
}

@test "a second snapshot with the same name is refused and the first is kept" {
  stub date 'echo 20261101T011200'
  run_tool_with_stubs snapshot
  [ "${status}" -eq 0 ]
  printf 'later\n' > "${WORK}/a.conf"
  run_tool_with_stubs snapshot
  [ "${status}" -eq 2 ]
  [ "$(cat "${CONFIG_SNAPSHOT_ROOT}/20261101T011200${WORK}/a.conf")" = "alpha" ]
}

@test "a link left where the snapshot would go is not written through" {
  stub date 'echo 20261224T120000'
  mkdir "${WORK}/outside"
  ln -s "${WORK}/outside" "${CONFIG_SNAPSHOT_ROOT}/20261224T120000"
  run_tool_with_stubs snapshot
  [ "${status}" -eq 2 ]
  [ -z "$(ls -A "${WORK}/outside")" ]
}

@test "the snapshot just written is kept when the clock went back" {
  stub date 'echo 20261101T015000'
  run_tool_with_stubs snapshot
  stub date 'echo 20261101T011200'
  CONFIG_SNAPSHOT_RETENTION=1 run_tool_with_stubs snapshot
  [ "${status}" -eq 0 ]
  [ -d "${CONFIG_SNAPSHOT_ROOT}/20261101T011200" ]
}

@test "a date that gives no timestamp is refused and nothing is created" {
  stub date 'exit 1'
  run_tool_with_stubs snapshot label
  [ "${status}" -eq 2 ]
  [ -z "$(ls -A "${CONFIG_SNAPSHOT_ROOT}")" ]
}

@test "a snapshot that holds no file is not the baseline and takes no retention place" {
  export CONFIG_SNAPSHOT_RETENTION=2
  stub date 'echo 20261201T000000'
  run_tool_with_stubs snapshot good
  local day
  for day in 02 03; do
    stub date "echo 202612${day}T000000"
    CONFIG_SNAPSHOT_WATCHED="${WORK}/a.cnof" run_tool_with_stubs snapshot mistyped
    [ "${status}" -eq 2 ]
  done
  run_tool diff
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"passed over"*"_mistyped"* ]]
  [[ "${output}" == *"no changes since"*"_good"* ]]
  stub date 'echo 20261204T000000'
  run_tool_with_stubs snapshot corrected
  [ -d "${CONFIG_SNAPSHOT_ROOT}/20261201T000000_good" ]
  stub date 'echo 20261205T000000'
  run_tool_with_stubs snapshot next
  [ "$(count_snapshots)" -eq 2 ]
}

@test "the manifest holds the hash of the copy, not of a file edited meanwhile" {
  stub cp '/bin/cp "$@" || exit 1; [ "${3}" = "'"${WORK}"'/a.conf" ] || [ "${2}" = "'"${WORK}"'/a.conf" ] && echo edited > "'"${WORK}"'/a.conf"; exit 0'
  run_tool_with_stubs snapshot
  [ "${status}" -eq 0 ]
  local d; d="$(latest_snapshot_directory)"
  [ "$(cat "${WORK}/a.conf")" = "edited" ]
  grep -q "^$(sha256sum < "${d}${WORK}/a.conf" | cut -d ' ' -f 1)  ${WORK}/a.conf$" "${d}/manifest.sha256"
}

@test "a snapshot whose copy fails exits 2, prunes nothing, and is not the baseline" {
  export CONFIG_SNAPSHOT_RETENTION=1
  run_tool snapshot good
  stub cp 'case "$*" in *b.conf*) exit 1 ;; esac; exec /bin/cp "$@"'
  sleep 1.01
  run_tool_with_stubs snapshot failed
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"copy failed: ${WORK}/b.conf"* ]]
  run_tool diff
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"no changes since"*"_good"* ]]
  run_tool list
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"_failed  (manifest missing)"* ]]
}

@test "a watched file behind a closed directory is refused, not called missing" {
  mkdir "${WORK}/closed"
  printf 'gamma\n' > "${WORK}/closed/c.conf"
  export CONFIG_SNAPSHOT_WATCHED="${WORK}/a.conf:${WORK}/closed/c.conf"
  run_tool snapshot
  chmod 000 "${WORK}/closed"
  if [ -x "${WORK}/closed" ]; then
    chmod 700 "${WORK}/closed"
    skip "this user can enter any directory, so the case cannot be made"
  fi
  run_tool diff
  local diff_result="${status}" diff_output="${output}"
  run_tool snapshot
  chmod 700 "${WORK}/closed"
  [ "${diff_result}" -eq 2 ]
  [[ "${diff_output}" != *"DELETED"* ]]
  [ "${status}" -eq 2 ]
  [ "$(count_snapshots)" -eq 1 ]
}

@test "a copy lost from the snapshot is not reported as a new file" {
  run_tool snapshot
  local d; d="$(latest_snapshot_directory)"
  rm "${d}${WORK}/a.conf"
  run_tool diff
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"gone or out of reach: ${WORK}/a.conf"* ]]
  [[ "${output}" != *"CREATED"* ]]
}

@test "a watched path that is not written plainly is refused and nothing is created" {
  local watched_value
  for watched_value in "${WORK}/a.conf/" "${WORK}//a.conf" "${WORK}/./a.conf" "/manifest.sha256" \
    "${WORK}/a.conf"$'\n'"${WORK}/b.conf"; do
    CONFIG_SNAPSHOT_WATCHED="${watched_value}" run_tool snapshot
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"refused"* ]]
  done
  [ -z "$(ls -A "${CONFIG_SNAPSHOT_ROOT}")" ]
}

@test "a file named twice in the watch list is copied and counted once" {
  CONFIG_SNAPSHOT_WATCHED="${WORK}/a.conf:${WORK}/a.conf" run_tool snapshot
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"(1 files)"* ]]
}

@test "a snapshot root that is relative, a file, or cannot be created is refused" {
  local root_value
  cd "${WORK}"
  for root_value in "relative_root" "${WORK}/a.conf" "${WORK}/a.conf/root"; do
    CONFIG_SNAPSHOT_ROOT="${root_value}" run_tool snapshot
    [ "${status}" -eq 2 ]
  done
  [ ! -e "${WORK}/relative_root" ]
}

@test "snapshot and diff on a root this user may not read exit 2 and say so" {
  run_tool snapshot
  chmod 300 "${CONFIG_SNAPSHOT_ROOT}"
  if [ -r "${CONFIG_SNAPSHOT_ROOT}" ]; then
    chmod 700 "${CONFIG_SNAPSHOT_ROOT}"
    skip "this user can read any directory, so the case cannot be made"
  fi
  run_tool snapshot unlisted
  local snapshot_result="${status}"
  run_tool diff
  chmod 700 "${CONFIG_SNAPSHOT_ROOT}"
  [ "${snapshot_result}" -eq 2 ]
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"cannot be read"* ]]
  [ "$(count_snapshots)" -eq 1 ]
}

@test "list names a snapshot whose manifest is a directory and exits 2" {
  mkdir -p "${CONFIG_SNAPSHOT_ROOT}/20200101T000000/manifest.sha256"
  run_tool list
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"(manifest missing)"* ]]
}

@test "what a snapshot creates is closed to other users under an open umask" {
  CONFIG_SNAPSHOT_ROOT="${WORK}/new_root"
  umask 000
  run_tool snapshot
  umask 022
  [ "${status}" -eq 0 ]
  [ -z "$(find "${CONFIG_SNAPSHOT_ROOT}" -type d -perm /077)" ]
  [ -z "$(find "${CONFIG_SNAPSHOT_ROOT}" -name 'manifest*' -perm /077)" ]
}

@test "shell options exported by the caller do not change the answer" {
  run_tool snapshot
  printf 'alpha-modified\n' > "${WORK}/a.conf"
  printf 'beta-modified\n' > "${WORK}/b.conf"
  run env SHELLOPTS=errexit:noglob bash "${BATS_TEST_DIRNAME}/../config_backup_snapshotter.sh" diff
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"+alpha-modified"*"+beta-modified"* ]]
  run env BASHOPTS=nocasematch bash "${BATS_TEST_DIRNAME}/../config_backup_snapshotter.sh" LIST
  [ "${status}" -eq 2 ]
}

@test "a report that cannot be written exits 2" {
  [ -e /dev/full ] || skip "this system has no /dev/full"
  run bash -c 'bash "${1}" snapshot > /dev/full' _ "${BATS_TEST_DIRNAME}/../config_backup_snapshotter.sh"
  [ "${status}" -eq 2 ]
}

@test "an unknown command, no command, and a diff before any snapshot exit 2" {
  run_tool backup
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"usage:"* ]]
  run_tool
  [ "${status}" -eq 2 ]
  run_tool diff
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"run snapshot first"* ]]
}

@test "a step that fails part way exits 2 and names the step" {
  export CONFIG_SNAPSHOT_RETENTION=1
  stub mkdir 'case "${*: -1}" in *"'"${WORK}"'") exit 1 ;; esac; exec /bin/mkdir "$@"'
  run_tool_with_stubs snapshot one
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"cannot create the directory for"* ]]
  mv "${WORK}/stub" "${WORK}/used_stub_one"
  # The manifest is moved away and a directory takes its name, so the next
  # write to it fails for every user.
  stub sha256sum 'cd "${CONFIG_SNAPSHOT_ROOT}"/*_two || exit 1; mv manifest.partial moved; mkdir manifest.partial; echo x'
  run_tool_with_stubs snapshot two
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"cannot write"*"manifest.partial"* ]]
  mv "${WORK}/stub" "${WORK}/used_stub_two"
  stub mv 'exit 1'
  run_tool_with_stubs snapshot three
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"cannot finish the manifest"* ]]
  mv "${WORK}/stub" "${WORK}/used_stub_three"
  run_tool snapshot four
  [ "${status}" -eq 0 ]
  sleep 1.01
  stub rm 'exit 1'
  run_tool_with_stubs snapshot five
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"could not prune"* ]]
}
