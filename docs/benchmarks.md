# Benchmarks and verification

These are Release measurements on Apple Silicon; lower times are better.
Physical iPad frame time and the centered onscreen comparison date from
2026-10-10; earlier probes are identified below. Later shared-surface device
results are in [specs/apple.md](specs/apple.md).

## Swiftty vs Ghostty

Parser and terminal-state throughput on an Apple M5 Max (18 CPU cores, 128 GiB),
measured 2026-11-25: Ghostty `167acf0` (upstream HEAD), Zig 0.17.1 ReleaseFast,
versus Swift 6.4.2 Release (`ea13282`). Each binary read the same ~100 MiB
files in 64 KiB chunks at 120×80. Times are median CPU time (user + sys) of
each process, including startup and file reads; relative throughput by wall
time, recorded alongside, is within 1% of these except on
`kitty-long-escape-codes` (4.5 points lower), `transmit-4k` (2.4 points lower)
and `ghostty-ascii` (1.1 points lower). Each input had two warmups and 20
rounds in a balanced (Williams) order, so every variant ran in each position
and after each other variant equally often. Intervals are paired bootstrap 95%
intervals. The 1-minute load average stayed between 1.3 and 2.9.

The inputs are ten Swiftty generators, four `ghostty-gen` generators, all six
of kitty's `kitten __benchmark__` payloads, built from kitty's source at
`fb99338` and repeated as the kitten sends them on the alternate screen, and
`transmit-4k`. kitty's Images payload is a 1024×1024 RGBA kitty graphics
transmission in 4096-byte chunks followed by its delete; `transmit-4k` repeats
a 3840×2160 RGBA transmission and delete ([specs/graphics.md §21.3](specs/graphics.md)).

Ghostty's `terminal-stream` raises its 10,000-byte scrollback limit to two
215-row pages, up to 350 history rows at 120×80; Swiftty applies 10,000 bytes
literally (5 rows). "Matched" gives Swiftty 350 rows (672,000 bytes) and is the
like-for-like comparison. kitty's payloads use the alternate screen, so history
does not apply to them.

With matched history Swiftty was faster on 19 of 21 inputs, from 1.4% on
`utf8-cjk` to 2.1× on `kitty-unique-unicode`, and slower on `cat-source`
(92.5%) and `ascii` (88.9%); the nominal limit gives the same split, at 95.0%
and 91.2%. On those two, short lines of plain ASCII, most of the remaining
difference is per line: blanking the cells a reused row's previous line left
past the new one, and the line feed's bookkeeping. Cell size is not most of
it: a prototype with 8-byte cells, which dropped colours and links, was only
3–11% faster on the ASCII inputs.

Since the previous run, earlier on 2026-11-25
([samples](../Benchmarks/Ghostty/compare-2026-11-25.json)), with the same inputs
and Ghostty build, Swiftty's matched times fell by 19.4% on `utf8-latin`,
17.1% on `kitty-long-escape-codes`, 14.9% on `ascii` and `ghostty-ascii`,
13.2% on `scroll`, 11.7% on `cat-source` and 9.0–9.6% on `transmit-4k`,
`compiler-log`, `kitty-images` and `osc-heavy`, and moved by −5.9% to +0.6%
elsewhere, except `kitty-unique-unicode` (+3.0%):

- Printable ASCII is stored with NEON (`Sources/CTerminalSIMD`): sixteen bytes
  are widened in vector registers and `vst4q` writes four cells per store.
  Swift's generic SIMD conversions compiled to calls there, and building each
  cell moved its byte through a general register.
- The escape-sequence payload scanners (OSC, DCS and APC, which carries kitty
  graphics) are NEON too: `pointwiseMin` and `any` compiled to calls.
- Runs of narrow scalars below U+0300 other than © and ® are stored eight at
  a time. The check runs out of line and is retried only after a long run,
  which costs text with combining marks about 3% (`kitty-unique-unicode`).
- A full-screen scroll moves a window over a row-map buffer eight screens
  long instead of shifting every screen row's entry; the scrollback ring no
  longer divides on each push.

On 5 November, against Ghostty `5dc28bb`, Swiftty led on all 19 inputs then
measured ([samples](../Benchmarks/Ghostty/compare-2026-11-05.json)). Ghostty's
time has since fallen on 17 of them, by 5.4% (`kitty-long-escape-codes`) to
78.4% (`osc-heavy`, 1241 to 269 ms): bisecting its first-parent merges, most
of that is `dc8f59943` (new pages keep the capacity recent pages needed: OSC 8
input no longer reallocates pages) and `091beb992` (ASCII printed from the
input bytes, as Swiftty already did). Neither had a Swiftty counterpart to
port. In the round before this one, measured against the same Ghostty build
([before](../Benchmarks/Ghostty/compare-2026-11-24.json),
[after](../Benchmarks/Ghostty/compare-2026-11-25.json)), Swiftty's matched times
fell on `osc-heavy` (377.1 to 278.2 ms), `ghostty-ascii` (62.1 to 46.9),
`kitty-ascii` (166.6 to 133.9) and `compiler-log` (109.9 to 103.3), and moved
by −1.9% to +3.5% elsewhere:

- Soft wraps and bare line feeds no longer blank a recycled row before the
  next line overwrites it, on either screen, and tabs no longer force those
  pending clears; CR LF already deferred.
- OSC titles, directories and link targets compare bytes with `memcmp`, not
  generic `elementsEqual`; the link table indexes its hashes in an
  open-addressing table instead of `Dictionary`.
- OSC 133 ; B no longer copies the whole `TerminalState` to find the
  cursor's line, and clears the previous input-line flag without scanning
  the screen and history.
- An OSC's command prefix is copied in runs; the printable-ASCII scan finds a
  line's end from the vector mask instead of a scalar loop.

Relative throughput is `Ghostty time / Swiftty time`.

| Input                   |   Ghostty |   Swiftty | Relative (95% CI)     |   Matched | Relative (95% CI)     |
| ----------------------- | --------: | --------: | --------------------- | --------: | --------------------- |
| ascii                   |   66.7 ms |   73.1 ms | 91.2% (90.6–91.5%)    |   75.0 ms | 88.9% (88.2–89.1%)    |
| cat-source              |  117.1 ms |  123.2 ms | 95.0% (94.8–95.5%)    |  126.6 ms | 92.5% (92.2–92.7%)    |
| compiler-log            |  102.3 ms |   92.6 ms | 110.5% (109.9–110.9%) |   93.5 ms | 109.4% (109.0–109.7%) |
| csi-heavy               |  368.0 ms |  216.6 ms | 169.9% (169.2–170.4%) |  216.8 ms | 169.8% (169.1–170.6%) |
| osc-heavy               |  267.2 ms |  239.5 ms | 111.6% (110.9–112.6%) |  253.3 ms | 105.5% (104.7–106.1%) |
| scroll                  |  323.0 ms |  258.9 ms | 124.8% (123.4–125.3%) |  257.5 ms | 125.4% (123.6–126.2%) |
| unicode-joins           |  514.9 ms |  340.6 ms | 151.2% (150.8–151.9%) |  351.4 ms | 146.5% (146.3–146.9%) |
| utf8 (mixed scripts)    |  252.6 ms |  220.2 ms | 114.7% (114.3–114.9%) |  221.6 ms | 114.0% (113.6–114.3%) |
| utf8-latin              |  118.3 ms |   97.3 ms | 121.6% (120.9–122.2%) |   98.4 ms | 120.3% (119.7–120.9%) |
| utf8-cjk                |   89.7 ms |   87.8 ms | 102.2% (101.6–102.7%) |   88.4 ms | 101.4% (100.5–101.9%) |
| ghostty-ascii           |   40.6 ms |   39.4 ms | 103.1% (102.7–103.8%) |   39.9 ms | 101.7% (101.3–102.4%) |
| ghostty-osc             | 1368.6 ms | 1226.6 ms | 111.6% (111.2–111.9%) | 1229.1 ms | 111.3% (110.9–111.8%) |
| ghostty-styled          |  211.6 ms |  172.8 ms | 122.5% (122.1–122.7%) |  173.9 ms | 121.7% (121.6–121.8%) |
| ghostty-utf8            |  555.8 ms |  387.3 ms | 143.5% (143.2–144.0%) |  389.3 ms | 142.8% (142.6–143.3%) |
| kitty-ascii             |  142.9 ms |  126.4 ms | 113.0% (112.7–113.6%) |  126.7 ms | 112.8% (112.6–113.5%) |
| kitty-unicode           |   97.6 ms |   85.5 ms | 114.1% (113.6–114.6%) |   85.5 ms | 114.2% (113.8–114.5%) |
| kitty-unique-unicode    |  610.6 ms |  292.4 ms | 208.9% (207.9–210.0%) |  292.6 ms | 208.7% (207.9–210.0%) |
| kitty-csi               |  322.9 ms |  266.0 ms | 121.4% (120.4–122.0%) |  264.4 ms | 122.1% (121.7–122.6%) |
| kitty-images            |   30.4 ms |   26.5 ms | 114.8% (114.2–115.9%) |   26.5 ms | 114.9% (113.9–116.2%) |
| kitty-long-escape-codes |   13.1 ms |   10.4 ms | 126.2% (125.7–130.6%) |   10.4 ms | 126.2% (125.5–131.7%) |
| transmit-4k             |   36.4 ms |   33.2 ms | 109.5% (108.6–110.0%) |   33.3 ms | 109.2% (108.6–110.2%) |

Caveats:

- Upstream `ghostty-bench` logs warnings to stderr while timed. At `167acf0`
  a build with `log_level = .err` was 31.3% faster on `ghostty-utf8` and 3.7%
  on `ghostty-osc`, and within 3.2% on the rest. Against it, matched Swiftty
  is at 108.7% on `ghostty-utf8`, 107.3% on `ghostty-osc` and 104.1% on
  `osc-heavy`; the other inputs keep the split above.
- Final states are not compared. OSC 8 links follow Ghostty's rules: an `id=`
  parameter and the URI identify a link, every other OSC 8 opens a link of
  its own, and URIs are kept whole. Swiftty keeps them in one table for both
  screens, stores each distinct URI once, and labels at most 1,048,575 live
  links.
- `ghostty-gen +ascii` and `+osc` are unseeded and `cat-source` concatenates
  this repository's sources; compare input hashes across runs. This run
  reused the corpus of the two runs before it.
- Median peak RSS on text inputs: Swiftty 7.7–11.1 MiB, Ghostty 9.7–11.1 MiB.
  On graphics inputs Swiftty peaked at 12.3 MiB (`kitty-images`) and 39.8 MiB
  (`transmit-4k`), Ghostty at 87.6 and 105.9 MiB.

Raw samples, input and binary hashes, load averages and toolchain versions are
in [Benchmarks/Ghostty/compare-2026-11-25-2.json](../Benchmarks/Ghostty/compare-2026-11-25-2.json).
To reproduce:

```sh
# In the Ghostty checkout:
zig build -Demit-bench -Doptimize=ReleaseFast -Demit-macos-app=false
# In this repository (also builds swiftty-bench in Release):
mise run compare <ghostty-src> <corpus-dir> --generate
```

`--generate` writes the inputs (`ghostty-gen` runs `+ascii`, `+osc`,
`+styled --seed=42 --style-rate=0.3` and `+utf8 --seed=42`) and downloads
kitty's benchmark source at the pinned commit (`--no-kitty` skips it).
`--metric wall` switches the headline metric; `--ghostty-quiet <src>` adds the
log-suppressed build.

## Memory and rendering

Against milestone 1 (`67c8dfa`), the current Release build passed all 18
text-only RSS cases: nine inputs at 120×80 with 10,000-byte and 10 MiB
histories, two warmup pairs and six alternating measured pairs. Median RSS
changes ranged from −30.7% to +0.74%.
Offscreen scrolling at 120×40, 20 lines/frame, improved p95 from 0.640 to
0.508 ms across 20 measured pairs after four warmups (paired change −0.129 ms,
95% interval −0.171 to −0.119 ms). Both builds used Swift 6.4; the display was
locked during this offscreen comparison.

Borrowed grapheme-cache lookups reduced warmed full-redraw allocations to 11
per frame, matching plain text. Median offscreen frame time fell by 17.7% for
combining marks, 12.8% for ZWJ emoji and 10.0% for long clusters.
Parser/grid allocation tests require zero steady-state allocations for common
ASCII, UTF-8, CSI and cell updates. OSC metadata and table growth can allocate.

A physical iPad Pro (12.9-inch, 5th generation), iPadOS 27.0.1, measured the
then-current core's 120×40 offscreen full redraw at p50 1.580 ms and p95
2.930 ms (20 warmups, 220 frames). Dense search highlights measured p95
3.030 ms (five warmups, 35 frames). GPU completion was awaited; both tests
passed.

## Onscreen probes

The current Swiftty AppKit view in a Release probe was compared with Ghostty
1.3.1 (15212) on the same M5 Max display. Both used Menlo 13, an 80×24 PTY,
blinking disabled and the same raw-PTY response script.

Three serial alternating pairs posted synthetic keys to trigger alternating
black/white backgrounds. The same independent ScreenCaptureKit observer detected
these changes through a 32×32 crop at the display center, requesting 120 capture
frames/s. Each run used 20 warmups and 100 measured responses; all 720 were
observed. Ranges span runs.

| Terminal      |              p50 |              p95 |
| ------------- | ---------------: | ---------------: |
| Swiftty       | 16.683–16.983 ms | 23.461–24.919 ms |
| Ghostty 1.3.1 | 18.574–21.319 ms | 24.665–25.661 ms |

Median paired p95 difference was −0.742 ms (Swiftty minus Ghostty). This
measures synthetic key-to-captured-pixel delivery, including capture overhead;
physical-keyboard, glyph-typing and photon-level latency have not been measured.

AppKit now uses two drawables. Matched foreground scrolling probes without
Instruments used 900 updates at 60 Hz and 1,800 at 120 Hz per queue. Compared
with the default three drawables, 120 Hz draw-to-presentation p95 fell from
40.7 to 32.3 ms; presentation-interval p95 stayed at 8.33 ms, with two-refresh
intervals falling from eight to two. Neither run had presentation gaps over
100 ms; earlier multi-second profiled stalls did not recur.

Earlier physical iPad probes at 169×57 presented all 220 measured updates from
a confirmed 120 Hz source after 20 warmups: presentation-interval p95 8.338 ms,
synthetic output-to-presentation p95 24.748–24.797 ms. A 60 Hz probe measured
latency p95 25.961 ms and presentation-interval p95 25.014 ms. All timestamps
were positive. With blinking disabled, the probes observed zero draws during
eight idle seconds and two background seconds with incoming output.

## Kitty graphics gates

Measured 2026-11-24, Release, against the gates in
[specs/graphics.md §26.4](specs/graphics.md):

| Benchmark | Mac (Apple Silicon) | iPad Pro 12.9″ (M1) | iPhone 16 |
|---|---|---|---|
| kitty's Images payload, against Ghostty `167acf0c` (gate 95%) | 103.7–105.2% | | |
| 3840×2160 RGBA transmit, against Ghostty (gate: at most 1.1× its time) | 100.7% | 34.7 ms | 22.4 ms |
| 2000×2000 PNG decode, p95 | 23.1 ms (gate 25) | 34.6 ms (gate 60) | 26.9 ms |
| 33 MB texture upload frame | 4.9 ms (8.33 ms at 120 Hz) | 7.2 ms (8.33 ms at 120 Hz) | 8.6 ms (16.7 ms at 60 Hz) |
| Placeholder screen while typing, against ASCII (gate 1.10) | 1.03–1.06 | 1.03–1.05 | 1.04 |
| 381 MB file medium (bound 250 ms) | 20.9 ms | | |

Paired runs against the parent commit show every text workload at 99.2–101.2%
of its throughput. The later comparison above (2026-11-25) puts kitty's Images
payload at 114.9% of Ghostty's throughput and `transmit-4k` at 109.2%.
`Scripts/compare-ghostty.py` now also generates the
`transmit-4k` input. Roaming across networks: an iPhone 16 switched between
Wi-Fi and cellular through 20 reattachments with an image on screen, and no
image it held was sent again (the gateway's image log: 18 aliases,
0 resends).

## swsh

Run `mise run bench-shell --output /tmp/swsh-measurements.json` for
release measurements; [specs/shell.md](specs/shell.md) describes
the method and the recorded baselines
([2 November](../Benchmarks/Swsh/baseline-2026-11-02.json),
[1 November](../Benchmarks/Swsh/baseline-2026-11-01.json)). The 1 November
baseline, on an Apple M5 Max with 128 GiB RAM, gave these medians of 30
warm-cache samples:

| Workload | Median |
| --- | ---: |
| CLI startup and `:` exit | 4.38 ms |
| Private builtin worker startup, prewritten payload | 3.94 ms |
| Interactive first prompt, including PTY fixture setup | 9.41 ms |
| 16 MiB binary stream through three external pipeline stages | 147.6 MiB/s |
| 16 MiB stderr stream | 1,059.0 MiB/s |

After subtracting the median empty invocation, the amortized cost was 12.1 µs
per parent builtin, 1.88 ms per builtin pipeline worker (including two-stage
concurrency) and 3.30 ms per parent-redirect helper. An empty invocation made a
median 1,265 allocations across all threads with 6.66 MiB peak RSS; builtin
workers made 1,320 allocations and 6.52 MiB each. These are local observations,
not regression thresholds.

## Verification status

These results describe earlier tested builds. Current validation gaps are tracked
in [todo.md](../todo.md); historical device results do not verify the current tree.
Newer hosted simulator and iPad counts are recorded in
[specs/apple.md](specs/apple.md).

The earlier macOS Debug/Release baseline passed 1,156 tests. Added keypad-mode
coverage and 86 AppKit checks passed in both configurations. The hosted
simulator passed 171 mobile tests. The physical iPad build tested then passed
169 correctness tests and two separate frame-time tests. Release builds passed
for visionOS and Mac Catalyst (whose client has since been removed).

Coverage includes Unicode batching, recorded sessions, shader classification,
visibility/opacity recovery, animation suspension, momentum cancellation and
accessibility. Native probes verified drawable recovery and draw
suspension/restoration on both platforms. UI automation passed shell typing
and Find navigation, highlighting, query/terminal focus and accessory-bar
restoration, including narrow windows and resizing.

Physical keyboard, Find, VoiceOver, link navigation and browser-return redraw
checks passed on both devices; macOS also passed interactive `vim`/`less`,
resizing and scrolling. User checks passed blur and corrected static/animated
shaders on both devices. Scripted and hands-on USB shell checks with `vim`,
`less`, `tmux` and `top` passed on the physical iPad. The user reported typing
and scrolling equally responsive alongside Ghostty in the two-drawable Mac
build. Battery consumption has not been measured.

### Roaming verification record

2026-10-10, Xcode 27.0, OS 27 SDKs:

| Destination | Evidence |
|---|---|
| iPhone 16, iOS 27.0.1 (physical) | App UI flow over LAN to real `swifttyd` + OpenSSH; signed Keychain; A2: 50 Wi-Fi↔5G switches over Tailscale, one retained shell, no duplicated input (`Tests/DeviceHandover/Evidence`) |
| iPad Pro 12.9" (5th gen), iPadOS 27.0.1 (physical) | App UI flow over LAN; signed Keychain |
| macOS 27 native, Mac Catalyst (client since removed) | App UI flow; signed Keychain (Apple Development) |
| iOS, iPadOS, tvOS, visionOS simulators | Roaming runtime test vs real `swifttyd`; Keychain |
| watchOS simulator | Companion tests hosted by the watch app |
| macOS host | Unit, integration, end-to-end QUIC and real OpenSSH suites |

Later connection-setup runs are recorded in
[specs/roaming.md §15](specs/roaming.md);
open device validation is tracked in
[todo.md](../todo.md#platform-and-release-validation).
