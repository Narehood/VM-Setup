# Menu rendering measurements

Measured on 2026-12-30 against `main` at `14e5c32`. This change removes shell
pipelines and command substitutions from first-party separators and system
information panels. It reads live proc data directly, uses Bash string operations,
and consumes all output from `df` and `ip`. Git, disk and network information are
queried on every draw. Settings, update policy, metadata parsing and checksum
verification retain their existing implementations. Terminal clearing is uncached.

## Results

These are **software-emulated** x86-64 QEMU VMs on a busy Windows host. Each sample
starts a new Bash menu process, supplies menu input, renders to `/dev/null`, and
waits for exit. “One draw” includes startup and exit; it is not a timestamp of the
first visible terminal frame. Absolute times do not predict native hardware.

| VM / case | Successful samples, baseline / candidate | Median baseline / candidate | Ratio of successful medians |
| --- | --- | --- | --- |
| Alpine 3.25.1, startup + one draw + exit | 15 / 15 | 1031.7 / 600.6 ms | 1.72x |
| Alpine 3.25.1, startup + five draws + exit | 11 / 15 | 4898.1 / 2020.2 ms | 2.42x |
| Debian 13, startup + one draw + exit | 9 / 9 | 1244.4 / 646.8 ms | 1.92x |

The Alpine five-draw baseline failed **4 of 15 attempts with exit 141**. All other
timed attempts and all warmups succeeded. Failed attempts are retained in the raw
JSON and excluded from medians. Consequently the five-draw ratio compares
successful runs with different sample counts and has selection bias. Do not
interpret it as an unconditional latency or reliability estimate.

Separate `strace -f -e trace=process` runs count only the measured process tree:

| Successful trace | Child processes, baseline / candidate | Successful execve, baseline / candidate |
| --- | --- | --- |
| Debian, one draw | 61 / 22 | 30 / 12 |
| Alpine, one draw | unavailable / 22 | unavailable / 11 |
| Alpine, five draws | unavailable / 46 | unavailable / 31 |

The two Alpine baseline trace attempts failed with exit 141; their partial counts
are intentionally unpublished. A subsequent diagnostic trace identified `ip route`
receiving SIGPIPE after its original early-exiting `awk` consumer finished. The
new renderer drains the stream. The pre-existing metadata `head` pipelines remain
outside this change. No `/proc/stat` process counts are used. Counts include shell
subprocesses; exec counts include the initial Bash and exclude unsuccessful PATH
probes. Tracing overhead is excluded from timing medians.

The committed raw files contain every timed sample, warmup, exit status, stderr,
OS/kernel/Bash version, and trace result. They describe this smaller rendering
change, not the earlier, broader prototype. They were taken at `3d381fa`, before
review follow-ups that ask `ip` for default routes only and add `N/A` placeholders
when hostname or kernel lookups fail; those follow-ups were not retimed. These measurements do not establish
a 10x speedup or a reduction in installation/update duration.

## Reproduce

Use disposable Linux checkouts with the same Git branch name and base history.
Install Bash, Git, coreutils or BusyBox, iproute2, Python 3 and optionally strace.
The application itself gains no Python dependency. Disable both automatic update
preferences in each ignored `settings.local.conf` and consume any pending
`.update-state` before measuring. Do not change a user's normal preferences for
this benchmark.

```sh
# In EACH disposable checkout:
printf 'AUTO_UPDATE_CHECK="false"\nAUTO_APPLY_UPDATES="false"\n' > settings.local.conf
chmod 600 settings.local.conf

# Run from the candidate checkout; alternate A/B order after one warmup each.
# The harness holds /tmp/bench.lock and records failures instead of timing them
# as successes. Run one case at a time; increase rounds only if appropriate.
python3 tools/benchmark-menu.py /path/to/base /path/to/candidate \
  --case main-1 --rounds 15 --output /tmp/main-1.json
python3 tools/benchmark-menu.py /path/to/base /path/to/candidate \
  --case main-5 --rounds 15 --output /tmp/main-5.json

# Compare production panel output with deterministic command/file fixtures.
BASELINE_ROOT=/path/to/base bash tests/menu-rendering.sh
# Optional installed comma-decimal locale:
MENU_DECIMAL_LOCALE=de_DE.UTF-8 bash tests/menu-rendering.sh
bash tests/security-checks.sh
```

`apps-1` and `config-1` are supported harness cases but were not timed in this
bounded final round. Debian used nine rounds; Alpine used fifteen. Locking keeps
other cooperating benchmarks out of each VM, but does not isolate the host CPU.
Live kernel values, host load, warmed filesystem caches and tracing scheduling
remain sources of variability. No network result cache was introduced or measured.

## Correctness and limits

The fixture suite extracts the production functions and redirects their fixed
Linux paths into temporary files without modifying the host or adding runtime
overrides. All three panels compare byte for byte against the baseline for valid
deterministic input. Coverage includes first-interface/default-route selection,
memory conversion and percentages, disk M/G formatting, uptime, truncation,
missing OS/memory fields and tools, empty/failed command output, unavailable proc
files, C/UTF-8 locales, and 2048 extra address/route records. A private Debian
`de_DE.UTF-8` locale verified dot-decimal load input under comma-decimal settings.

The complete security suite passed on Alpine and Debian. Warning-level ShellCheck
passed for the changed production scripts and the initial fixture suite. The
existing checksum/security/update tests remain in that suite. Real menu smoke
checks use only exit/help/settings/submenu navigation; no application installation
or configuration operation is requested. Linux testing used Bash 5.3.9 (musl) and
5.2.37 (glibc). The implementation uses Bash 4.x-compatible constructs, but a real
Bash 4.x interpreter was not available for this round. UTF-8 character truncation
requires an enabled multibyte locale; C locale retains Bash's byte semantics.
