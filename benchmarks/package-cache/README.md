# Retain repository metadata after system updates

Only the final cleanup in `Installers/systemUpdate.sh` changes:
`dnf clean all` becomes `dnf clean packages`, and `zypper clean -a` becomes
`zypper clean`. Downloaded RPMs are still removed. Repository metadata
and derived solver caches survive for the next package operation.

`dnf upgrade --refresh -y`, `dnf autoremove -y`, `zypper refresh`, normal SUSE
updates and Tumbleweed/Slowroll `dup` are unchanged. No repository configuration,
signature policy, expiry setting, package selection or automatic fallback changes.

## Measurement scope

Measured December 30, 2026 on shared QEMU VMs using software CPU emulation on a
busy Windows host. Absolute times are **emulated**, not hardware predictions.
These are timings of a subsequent package operation after cleanup, **not** a
speedup of the full system update. Downloading new RPMs and applying upgrades
still take their normal time. Benefits depend on repository size and freshness.

Each measured service has its own cache bind-mounted over the package manager's
normal cache, with per-service systemd IP and CPU accounting. `/tmp/bench.lock`
serializes timings within each VM. RX/TX are service IP accounting bytes, not
RPM sizes or host-wide interface counters. `du -sk` reports allocated cache KiB.
Return codes are recorded; failed operations do not count toward speed ratios.

## Final production cleanup confirmation

The final cleanup was exercised from `update_system`, with the preceding
transactions skipped as described below. One successful pair per VM confirms the
final cleanup path. An interrupted SSH session left the
cold-side measurements intact; only the retained side was resumed. All four
follow-up operations below returned 0.

| Following operation, emulated | After full cleanup, ms | After final cleanup, ms | Ratio | RX bytes, full / retained |
| --- | ---: | ---: | ---: | ---: |
| Rocky: `dnf makecache` | 165,939 | 27,589 | 6.01x | 37,305,043 / 63,186 |
| Leap: `zypper --non-interactive refresh` | 205,982 | 20,217 | 10.19x | 38,684,054 / 26,958 |

The final Rocky run retained 68,784 KiB versus 860 KiB after full cleanup. Leap
retained 89,980 KiB versus zero. Final raw files include cleanup timings as well
as these subsequent operations. The Leap raw file includes an excluded rc=2
trial with an unsupported explicit cleanup flag; the successful final rows use
the documented plain `zypper clean` command. The Rocky interrupted follow-up log
has no wall-time row and is excluded. Recovered three-round medians below are
stronger evidence of repeatability; these busy-host final timings show that a
10x improvement is not guaranteed on every run or for every operation.

Raw final evidence is in `raw/rocky-final/` and `raw/suse-final/`: `final/results.tsv`,
environment details, every measured command log, and probe logs and hash lists.

## Recovered experiments

The original three-round raw results are retained in `raw/rocky-prior.tsv` and
`raw/suse-prior.tsv`. Columns, without a header, are label, wall ms, CPU ms,
RX bytes, TX bytes, cache KiB before, cache KiB after, and return code.
`MAIN-DONE` and `DONE` are delimiters. Rounds appear in execution order.
`A` means full cleanup; `B` means package-only cleanup. Rocky's `C` is an excluded
experiment adding another explicit refresh. Autoremove variants are also excluded
from the implemented change and all performance claims.

| Follow-up operation (3 successful runs per variant) | Full cleanup median, ms | Package-only median, ms | Ratio of medians |
| --- | ---: | ---: | ---: |
| Rocky 9.9 / DNF 4.14.0: `dnf makecache -q` | 95,060 | 6,959 | 13.66x |
| Rocky: install `tree`, removed between runs | 104,152 | 10,527 | 9.89x |
| Leap 16.0 / zypper 1.14.103: refresh | 115,170 | 6,545 | 17.60x |
| Leap: install `tree`, removed between runs | 124,596 | 17,304 | 7.20x |
| Leap: refresh + update dry run | 125,672 | 19,767 | 6.36x |

For example, the first Rocky makecache pair was 191,759 vs 18,062 ms and
37,440,090 vs 59,105 RX bytes, both rc=0. The first install pair was 210,598 vs
25,646 ms and 37,434,690 vs 76,158 RX bytes. The warmed later runs explain why
their ratios differ from the median ratios above. The Rocky upgrade trials used
`--assumeno`, returned 1, and are not successful upgrade measurements.

## Disk, freshness and failures

- In the recovered trials, Rocky retained 68,836 KiB versus 916 KiB after full
  cleanup: about 66.3 MiB more. Leap retained about 89,988 KiB (87.9 MiB), versus
  zero after full cleanup. Fedora's additional DNF5 check retained 99,364 KiB
  (97.0 MiB). Repository count and contents determine the real disk cost.
- Ordinary expiry/refresh remains the package manager's responsibility. Retention
  does not freeze repository state or add `--cacheonly`/`--no-refresh` to updates.
  DNF's existing `--refresh` explicitly expires metadata; SUSE's existing refresh
  remains in place and retains its normal refresh policy.
- Recovered dropped-link trials used a private network namespace. Rocky makecache
  and installs failed with rc=1 for both cleanup modes; Leap refresh failed with
  rc=4 for both. New RPMs still require a working link. Retention is not a guarantee
  of offline installation or successful updates.
- Fedora DNF5 5.4.6.0 removed a seeded 17-byte RPM with `clean packages` while every
  non-RPM metadata hash remained identical. An explicitly cache-only available
  `bash` query in `unshare -n` succeeded after package cleanup (rc=0) and failed
  after full cleanup (rc=1, no cache for repository). These are functional results,
  not a speed comparison. See `raw/fedora-clean-check-output.txt` and the exact
  reproduction script `fedora-clean-check.sh`.
- Retaining metadata also retains existing corruption until the package manager
  repairs it or an administrator requests a rebuild. Full cleanup remains available
  manually (`dnf clean all` then `dnf makecache`, or `zypper refresh --force`). No
  signature checks or error handling are bypassed to make a broken cache succeed.

The final adverse probes (`probe.sh`, logs in each final evidence directory) found:

| Condition | Rocky / DNF4 | Leap / zypper |
| --- | --- | --- |
| Seeded cached RPM, then production cleanup | RPM removed; all non-RPM hashes identical | RPM removed; all non-RPM hashes identical |
| Explicitly expired cache, dropped link | makecache rc=1 | Not separately forced expired |
| Explicit refresh, dropped link | Covered by expired makecache above | refresh rc=4 |
| Damaged cache | Raw primary metadata damaged and derived caches removed: cache-only query rc=1, reporting missing cache for appstream | One solver cache damaged: no-refresh exact bash search rc=0 |
| Explicit online recovery | clean all + makecache rc=0 | refresh --force rc=0 |

The DNF corruption probe does **not** establish that malformed raw metadata was
parsed or detected: cache-only mode rejected the missing derived cache first.
The SUSE query's success does not establish automatic repair of every damaged
cache. The narrower conclusions are that package-only cleanup preserves existing
metadata bytes, these failed-link cases remain failures, and the tested explicit
online rebuilds still work. Corruption-only DNF parsing, raw SUSE corruption and
all other failure patterns remain unverified.

## Reproduce the final implementation

Use a disposable root systemd VM with DNF or zypper and configured repositories.
Copy this checkout to `/root/10wh-cache/repo`, then run:

```bash
bash /root/10wh-cache/repo/benchmarks/package-cache/run.sh \
  /root/10wh-cache/repo /root/10wh-cache/final 3
bash /root/10wh-cache/repo/benchmarks/package-cache/probe.sh \
  /root/10wh-cache/repo /root/10wh-cache/final /root/10wh-cache/probes
```

Each output directory must be new. `run.sh` saves environment details, command
logs and a TSV with a header. It seeds an isolated cache, then alternates the
baseline and retained cleanup order between rounds. The retained variant calls
the actual production `update_system` cleanup; preceding refresh/upgrade/autoremove
commands are logged and skipped, avoiding full host upgrades. The baseline
replaces only that cleanup with the previous command. The next makecache/refresh
uses the real manager. Neither benchmark installs or removes system packages.
After an interrupted run with a completed baseline, `run.sh --resume-retained
REPO EXISTING_WORK_DIR` finishes only the retained cleanup and follow-up without
running another cold comparison.
`probe.sh` copies that private cache, checks RPM removal and byte-identical
metadata, then probes dropped links and deliberately damaged cache data and
requests an explicit online rebuild. It never damages the host's original cache.

The focused regression suite `tests/system-update-cache.sh` calls the production
updater in fresh Bash processes, captures exact refresh/upgrade/autoremove/cleanup
order for all DNF/SUSE IDs, and verifies dry runs and command failure propagation.
It is included in `tests/security-checks.sh`.

Linux validation: the focused suite passed on Rocky. The final production code
also passed the complete security suite in the combined working tree on Fedora
45, including installer checksum verification and the new cleanup tests.

Full OS upgrades, reboot recovery, mirror republishing during a transaction,
every corruption pattern, every third-party repository and low-disk/OOM behavior
are outside these checks. SLES and rolling-release cleanup compatibility follows
the shared zypper CLI and command-capture tests; they were not booted separately.

## Upstream command semantics

- [DNF4 command reference](https://dnf.readthedocs.io/en/latest/command_ref.html#clean-command):
  package cleanup removes cached packages; metadata cleanup forces a later download.
- [DNF5 clean command](https://dnf5.readthedocs.io/en/latest/commands/clean.8.html):
  `packages` and `metadata` are separate cache types, so the same conservative
  cleanup works with the `dnf` frontend on both versions.
- [zypper manual](https://manpages.opensuse.org/Tumbleweed/zypper/zypper.8.en.html):
  package cleanup retains raw metadata and the parsed cache; `--all` removes both.
  The default clean mode is package-only.
