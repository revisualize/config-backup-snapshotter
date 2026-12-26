# config-backup-snapshotter

[![ci](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/ci.yml/badge.svg)](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/ci.yml)
[![test](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/test.yml/badge.svg)](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/test.yml)
[![shellcheck](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/shellcheck.yml)
[![bash-compat](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/bash-compat.yml/badge.svg)](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/bash-compat.yml)
[![markdown-lint](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/markdown-lint.yml/badge.svg)](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/markdown-lint.yml)
[![links](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/links.yml/badge.svg)](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/links.yml)
[![content-policy](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/content-policy.yml/badge.svg)](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/content-policy.yml)
[![license: all rights reserved](https://img.shields.io/badge/license-all%20rights%20reserved-lightgrey)](LICENSE)

**Project page:** [revisualized.com/projects/config-backup-snapshotter](https://revisualized.com/projects/config-backup-snapshotter)

Dated, manifested snapshots of the configuration files you care about, so that "what changed, and when" has an answer instead of a shrug. Snapshot before a change window, diff afterward, and keep a bounded history as an accidental-change journal.

## What it does

- `snapshot [label]` copies each watched file into a timestamped directory, records the `sha256` of each copy in a manifest, and prunes to the newest N snapshots. A watched file that does not exist is recorded in the manifest as `MISSING`. The manifest names the live paths, so `sha256sum -c` checks the live files; to check a copy, hash the copy and compare the two values. The manifest takes its final name only when every file is copied, so an interrupted snapshot never passes for a finished one.
- `diff` shows a unified diff of every watched file against the newest finished snapshot that holds a file, and exits non-zero when anything changed. It names any newer snapshot it passes over. A file it cannot read is named, and the run exits 2. A file missing both live and in the snapshot is named as not compared.
- `list` prints the snapshot history with a file count per snapshot.

All three commands recognize a snapshot by its directory name, `YYYYMMDDTHHMMSS` with an optional `_label`. Anything else under the snapshot root is left alone: never listed, compared, or pruned. `list` counts the other items whose names start with `2`, which includes a snapshot an earlier version made with a label that is refused now.

### Labels

A label is 1 to 100 characters from `A` to `Z`, `a` to `z`, `0` to `9`, dot, underscore, and hyphen. It may not be `.` on its own and may not contain `..`. The label becomes part of a directory name under the snapshot root, so anything else (a slash, a space, a path segment) is refused with exit 2 before any directory is created.

### Exit codes

| Command | 0 | 1 | 2 |
|---|---|---|---|
| `snapshot` | Snapshot written, older ones pruned | | A label, a setting, or a watched path was refused; the snapshot root could not be read; the snapshot directory was already there or could not be created; a copy, its hash, the manifest, or the pruning failed; or every watched file was missing, so the snapshot copied 0 files. That last snapshot is kept, because its manifest records each file as `MISSING`. It prunes nothing, takes no place among the N, and is never what `diff` compares with |
| `diff` | No changes | Changes found | A watched path was refused, the snapshot root could not be read, no finished snapshot holds a file, a file or its copy could not be read (any changes found in the others are still printed), or no watched file exists live or in the snapshot, so nothing was compared |
| `list` | Snapshots listed, or `no snapshots under <root>` | | The snapshot root does not exist or cannot be read, or a snapshot's manifest is missing or unreadable (that snapshot is listed as `(manifest missing)`, and so is one that was interrupted) |

An unknown or missing command prints the usage line and exits 2, and so does any run whose report could not be written.

Rollback is deliberately manual: the snapshots are plain copies, so you restore one with `cp`. Nothing here is magic, which is the point.

## Configuration

All via environment. A setting that is unset or empty takes its default:

- `CONFIG_SNAPSHOT_ROOT` where snapshots live (default `/var/lib/config_backup_snapshotter`), as an absolute path. What the script creates there is closed to other users; a root that already exists keeps its own permissions. A symbolic link to a directory is followed, so listing and pruning see the same snapshots that `snapshot` writes.
- `CONFIG_SNAPSHOT_RETENTION` how many to keep (default `10`): a whole number from 1 to 9999, with no sign and no leading zero. Every snapshot that holds a file counts, so a nightly run at the default keeps ten days at most, labeled snapshots included. Anything else is refused with exit 2 before a snapshot is taken.
- `CONFIG_SNAPSHOT_WATCHED` colon-separated list of files to watch, each a plain absolute path with no `..`, `.`, or empty component and no trailing slash, because the path is joined to the snapshot directory as it stands. Any other path is refused with exit 2, and so are a directory, a list that holds a line break, and a path behind a directory this user may not enter. Set the same list for `snapshot` and `diff`: a file that exists live but was not on the `snapshot` list is reported as created.

## Usage

```bash
export CONFIG_SNAPSHOT_WATCHED="/etc/fstab:/etc/exports";
bash config_backup_snapshotter.sh snapshot before_export_change;

# make changes, then:
bash config_backup_snapshotter.sh diff;     # what did I actually change?
bash config_backup_snapshotter.sh list;     # the change journal
```

## Requirements

Bash 4.2 or newer, GNU coreutils (`cp`, `date`, `dirname`, `mkdir`, `mv`, `readlink`, `rm`, `sha256sum`), and `diff`. The tests also need `bats`, `find`, and `grep`.

## Tests

```bash
bash test/run_all_tests.sh;
```

The harness runs the bats suite in `test/` and fails if it executed zero tests; a skipped test is reported and not counted as executed. Run it as an ordinary user: as root, the four tests that close a file or a directory are skipped, because root can read them anyway. The suite covers:

- snapshotting, the diff exit codes, pruning, and listing
- the label, retention, snapshot root, and watched path refusals
- a run that finds no watched file, or cannot read, hash, copy, or write what it needs
- directories and links under the root that the script did not make
- a snapshot name that is already taken, and a clock that went back

Every test runs against temporary fixtures, so it touches nothing real.

## Continuous integration

Each badge above is its own GitHub Actions workflow in `.github/workflows/`. Every workflow runs on each push and pull request, can be re-run by hand from the Actions tab, and links to its run history.

| Workflow | A green badge means |
|---|---|
| [`ci`](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/ci.yml) | `bash test/run_all_tests.sh` passed in both jobs of the shared workflow matrix (Python 3.9 and 3.12; this tool itself uses no Python) and reported a non-zero count of executed tests, and shellcheck found nothing at style severity. |
| [`test`](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/test.yml) | `bash test/run_all_tests.sh` passed in both jobs of the shared workflow matrix (Python 3.9 and 3.12; this tool itself uses no Python). The run fails if any suite fails or if zero tests executed, and the job summary lists each suite with its test count. |
| [`shellcheck`](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/shellcheck.yml) | Every shell script outside `test/fixtures/` parses with `bash -n` and has no shellcheck findings at style severity. |
| [`bash-compat`](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/bash-compat.yml) | The test suite passed under every Bash release from the floor stated in Requirements through 5.3, each built from its release source. |
| [`markdown-lint`](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/markdown-lint.yml) | Every Markdown file passes markdownlint. |
| [`links`](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/links.yml) | Every link in every Markdown file resolved on the latest run. It also runs weekly, because a link can break with no commit here. |
| [`content-policy`](https://github.com/revisualize/config-backup-snapshotter/actions/workflows/content-policy.yml) | Every tracked file meets the publishing rules: UTF-8, LF line endings, no em dashes, scripts documented as `bash name.sh`, and vendor-neutral wording. |

A badge reports the latest run of those checks. What the tool needs on your own host is listed under Requirements.

## License

See [LICENSE](LICENSE). All rights reserved, with one permission: you may clone this repository and run its code in a lab of your own, as the project page describes.

The full body of work is at **[revisualized.com](https://revisualized.com)**.
