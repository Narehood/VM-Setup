# SSH import bulk-matching experiment

The retained change batches duplicate checks for **more than ten fetched keys**.
Batches of up to ten keys keep the original loop. This is a stress-input
optimization; it does not establish a noticeable benefit for typical accounts.

## Completed measurements

Debian 13.8, Bash 5.2.37, mawk, software-emulated VM on a busy shared Windows host,
2026-12-30. These are **emulated wall seconds**, including shell startup,
validation, staging, backup, permissions and replacement, with the download and
header mocked. Fixture setup is outside the timer. All timing ran under
`flock /tmp/bench.lock`. Absolute times are not representative of native hardware.

| Fetched keys | Existing lines | Baseline seconds | Bulk precursor seconds | Baseline / precursor | Rounds |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 0 | 9.792 | 1.337 | 7.3x | 3, medians |
| 100 | 10,000 | 11.743 | 2.540 | 4.6x | 3, medians |
| 1,000 | 0 | 56.741 | 3.311 | 17.1x | 1 pair |

The 100/1,000 fetched-key cases and the 10,000-line authorized_keys file are
synthetic stress cases, not claims about normal GitHub account sizes. The existing
10,000-line fixture is 3,270,000 bytes. Fixtures mix RSA-shaped and Ed25519-shaped
public-key strings, with deterministic random data. Half the fetched keys already
exist when the existing fixture is large enough; the empty-file cases add them all.
Each completed run checks exit status, exact merged and backup bytes, permissions,
and normalized output against the baseline. Only home paths and backup timestamps
are normalized in output comparisons.

### Final-source confirmation

The same selected 1,000 fetched / zero existing case was confirmed with the final
source: **33.703720s baseline / 2.003071s final candidate = 16.8x**, one sample.
The first candidate in that confirmation took 2.914656s before the numeric-length
correction (source SHA-256
`4c2507573e3e137848e80ff987d3ec501a1168ea410d208e385b5cc09e027474`).
The candidate was then updated and measured once against the same
recorded baseline, with the same deterministic fixtures and benchmark functions.
There was no second baseline run. The host was not isolated, so this is a single
confirmation, not a stable estimate or a claim about normal accounts.

The final candidate matched all 1,000 fetched lines exactly, retained the empty
existing file as an empty backup, and produced modes 600/700. Raw records:
[baseline and interim candidate](ssh-import-benchmark-final.csv),
[corrected final candidate and source hash](ssh-import-benchmark-corrected.txt),
and the [archived candidate-only confirmation script](ssh-import-benchmark-final-candidate.py).
That archived script assumes the original VM checkout at `/root/10wh-final-ssh`;
the portable commands below reproduce a complete A/B pair in another checkout.

Precursor raw data: [small and 100-key cases](ssh-import-benchmark-small.csv) and
[completed 1,000-key pair](ssh-import-benchmark-large.csv).

Before implementing the retained algorithm, the original script measured 11.398s
median over three runs for 100 fetched / 10,000 existing keys using the recovered
fixture set. The interleaved measurements above use freshly generated fixtures.

## Small cases and exact measured source

The precursor kept only the one-key fast path. Its three-round medians were:

| Fetched | Existing | Baseline seconds | Precursor seconds |
| ---: | ---: | ---: | ---: |
| 1 | 0 | 0.799 | 0.777 |
| 1 | 10,000 | 0.968 | 1.128 |
| 10 | 0 | 2.682 | 1.215 |
| 10 | 10,000 | 1.573 | 2.353 |

The ten-key large-file regression prompted retaining the original loop for **all
batches up to ten keys**, sacrificing the empty-file ten-key speedup. The one-key
path already had the same operations as baseline; these noisy measurements are
not evidence of a small-account speedup.

Baseline: main `14e5c32af13b7212a0863b09f6fa06158a6fe000`, installer SHA-256
`cd21eea7fc7ac107853818a2998cb035858bf6e27e69e58cdc91bfa15f76998b`.
The completed raw timing rows used the overlapping-substring-safe matcher with
`fetched_count -eq 1` and a Bash process-substitution feeder; its source SHA-256 is
`c7a1f198ecedbde5d32d565446614361f5f167ae63f8a910981a8cb41ea0481d`.

The final installer SHA-256 is
`3981ee336dad05e15ae07ab88027f66d3e09267d2c04f30d0b88cb48deb9ed69`.
After timing, the fast-path threshold changed to `-le 10`, and the feeder changed
to a pipe so `pipefail` propagates input failures. The requested-length comparison
also gained an explicit numeric conversion: awk array indices are strings, which
otherwise mishandled very short accepted blobs. The final-source confirmation
above covers these corrections; the precursor CSVs remain separately identified.
The interrupted 1,000 / 10,000 pair and
planned execve counts did not complete; no results are claimed for them. An earlier
1,000 / 10,000 prototype measurement predates the overlap correction and is excluded.

## Compatibility and safety

This preserves the existing `grep -F` **substring** rule, not parsed SSH key
identity. A restricted entry, a comment, a quoted command option, an embedded key
type, or a longer blob can suppress a fetched key. An earlier appended fetched
line can suppress a later key through its comment. Overlapping substrings count.
Existing text with a tab between type/blob does not match a fetched canonical
single-space id. These surprising behaviors are deliberately tested, not tightened.

One awk process indexes requested id lengths and scans existing text and appended
lines. Unusual valid whitespace retains the old awk field-splitting behavior via
literal substring checks; that rare fallback can still be quadratic. Echo escape
expansion (`xpg_echo`) retains the original loop. There is no new production tool
dependency. Existing staging, no-op preservation, backups, ownership, symlink
refusal and atomic replacement remain in main.

`tests/ssh-key-import.sh` compares the matcher with the original echo/awk/grep
algorithm and exercises main for counts, bytes, absent final newlines, duplicate
fetches, options/comments, every supported type, CR/VT/FF/tabs, NULs, echo expansion,
missing input, fetch/merge/backup/replacement failures, ownership and symlinks.
The full Debian security suite passed before the final threshold/feeder edits.
Final SSH regressions and warning-level ShellCheck passed on Alpine with BusyBox
awk and Bash 5.3.9 in `BASH_COMPAT=4.4` mode. That mode is **not an actual Bash 4.x
binary test**; no Bash 4.x binary was available on the checked bench VMs.
Fedora's combined full security suite passed before the final feeder/numeric
corrections; focused SSH and installer regressions passed on the final source.
Warning-level first-party ShellCheck passed; the separate unchanged vendored
UniFi error-level check was killed by the memory-constrained Fedora VM.

## Reproduce

Run in an isolated Linux checkout. The benchmark uses only temporary HOME/TMPDIR,
mocks the fetch, and never contacts GitHub or reads a real authorized_keys file.

```sh
git show 14e5c32:Installers/github-ssh-keys.sh > /tmp/ssh-import-baseline.sh
flock /tmp/bench.lock python3 tools/benchmark-ssh-import.py \
  --base /tmp/ssh-import-baseline.sh --rounds 3 \
  --cases 1:0,1:10000,10:0,10:10000,100:0,100:10000 > /tmp/ssh-small.csv
flock /tmp/bench.lock python3 tools/benchmark-ssh-import.py \
  --base /tmp/ssh-import-baseline.sh --rounds 1 \
  --cases 1000:0,1000:10000 > /tmp/ssh-large.csv
```

These commands measure the final source by default, rather than the precursor
represented by the committed CSVs. `--candidate PATH` selects another exported
version. Optional `--trace` adds separate untimed strace runs for execve counts.
