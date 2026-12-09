# Roblox on the Apple Paravirtual GPU

Source, analysis, and tests for command-pool sizing and the `endCurrentChunk` safeguard. The runtime
bundle on the Mac is `/Volumes/devbox/RobloxPatched`; this Linux checkout does
not contain `Roblox.app` or a built dylib.

## Files

| Path | Purpose |
| --- | --- |
| `paravirtfix.m` | Per-process Objective-C method swizzle; no instruction writes |
| `build.sh` | Builds, signs, verifies, and atomically publishes both architectures |
| `launch_patched.sh` | Starts the copied client and verifies its swizzle installation |
| `restore_desktop.sh` | Recreates the Desktop launchers and bundle links |
| `ROBLOX_PATCH.md` | Historical crash analysis and current limitations |
| `driver_arm64`, `driver_arm64e`, `AppleParavirtGPUMetalIOGPUFamily` | Driver analysis artifacts |
| `objc.txt` | Driver Objective-C metadata dump |
| `gpu_stress.lua` | Studio scene generator; changes the open place when run |
| `tests/test_bundle.py` | Isolated launcher tests and a native runtime mock |
| `tests/macos_gpu_smoke.m` | Real Metal submissions and GPU readback test |

## Build and launch on the Mac

Run from the runtime bundle, with an existing `Roblox.app` copy that permits
injection. These commands sign only the dylib; they do not change the app's
entitlements or the Mac's security configuration.

```bash
bash ./build.sh
bash ./launch_patched.sh
```

Close the existing copied client before launching another instance. The launcher
starts a new process, passes its arguments through, and injects the dylib from
the same directory. Existing `DYLD_INSERT_LIBRARIES` entries are preserved.
Open the Roblox window so Metal initializes. Success requires swizzle and command-pool initialization records
for that PID and launch session in `inject.log`; old records cannot confirm a
new launch. If an updater replaces the first process, confirmation must come
from a live process running this copied executable with the same launch session.
`launcher.log` records startup and process output.

The wait defaults to 300 seconds. Set `ROBLOX_PATCH_WAIT_SECONDS` to an integer
from 1 to 300 to shorten it. A timeout returns an error and leaves the launched
process running for inspection. An early client exit is reported with its exit
status. No debugger patch is applied as a fallback.

Recreate the Desktop shortcuts with:

```bash
bash ./restore_desktop.sh
```

Paths are resolved relative to the scripts. Spaces and shell metacharacters in
the bundle path are quoted. Existing real files or directories at the app/data
link destinations are refused. The optional `data` directory is linked only
when present.

## Verification

Run the isolated launcher tests and native mock on Linux:

```bash
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests -v
bash -n build.sh launch_patched.sh restore_desktop.sh
```

Run the real GPU test from the bundle on the Mac:

```bash
xcrun clang -arch arm64 -std=c11 -Wall -Wextra -Werror -fobjc-arc tests/macos_gpu_smoke.m -framework Foundation -framework Metal -o gpu-smoke
DYLD_INSERT_LIBRARIES="$PWD/libparavirtfix.dylib" ROBLOX_PATCH_LOG="$PWD/gpu-smoke.log" ROBLOX_PATCH_SESSION=manual-smoke ./gpu-smoke
```

The test submits two empty command buffers and 57,344 blit fills across 16
submissions. It checks command completion and reads back the filled bytes.
Each submission has a five-second completion timeout. Check the log for that
test process's swizzle record as well as the test's `PASS` output.

## Limits

The empty-chunk hook validates the method signature, ivar type encodings, alignment, and
instance bounds before installation. Its field layout was checked against the
included driver slices. A different driver still needs separate validation.

The zero-offset branch preserves the two length stores skipped by the old
instruction patch. Retained Mac logs contain zero-offset hits from earlier
runs; they do not prove that all oversized requests or gameplay paths work.
The real Metal smoke test does not establish Roblox gameplay stability.
This remains a workaround, not a verified upstream driver fix.

The dylib must contain both arm64 and arm64e slices. Updater tools inherit the
injection environment; an arm64-only build can prevent the system's arm64e
`unzip` from starting. Non-target processes load the compatible slice but do
not start the hook worker.

## Reading stress-test logs

Count the driver messages in macOS unified logging, filtered to the live PID
printed by the launcher. The engine's `_Player_..._last.log` does not contain
all driver messages. After an updater relaunch, stdout and stderr may point to
`/dev/null`, so `launcher.log` is not sufficient either.

For the test session recorded on December 5, 2026:

```bash
PID=7322  # Pool-fix stress session; use the launcher PID for later runs.
/usr/bin/log show --last 10m --info --debug --style compact --predicate "processIdentifier == $PID AND (eventMessage CONTAINS[c] \"adding another exec\" OR eventMessage CONTAINS[c] \"IOGPUMetalError\" OR eventMessage CONTAINS[c] \"SubmissionsIgnored\")"
```

At 20:13:40 UTC, unified logging contained 14,331 `adding another exec`
messages for this PID, with zero `IOGPUMetalError` or `SubmissionsIgnored`
messages in the queried window. The earlier engine-log-only zero count was
incomplete. The workaround does not eliminate command-exec chain growth.

## Command-pool sizing

The default command-storage allocation is now **1 MiB**, raised from 128 KiB.
Only the generic command-storage pool of `AppleParavirtDevice` is changed.
The allocator receives a private copy of the original 112-byte arguments;
its backing-size field is raised before the original initializer runs. The
returned resource supplies the real capacity through the original driver path.
Other resource pools, existing allocations, and reported capacity fields are
not rewritten.

The resize requires driver UUID `97913890-1F2A-3CD0-8D38-2D6C0442AE68`, the
observed initializer ABI, and the exact original command-pool argument template.
An unsupported build or argument layout keeps its original allocation. The
launcher reports success only after the requested pool size and the empty-chunk
swizzle are both confirmed for the live copied client and launch session.

A restart is required because the pool is created with the Metal device.
`ROBLOX_PATCH_POOL_BYTES` accepts `1048576` (default) or `131072` (baseline).
For a baseline launch after closing the copied client:

```bash
ROBLOX_PATCH_POOL_BYTES=131072 bash ./launch_patched.sh
```

Each command-storage resource uses an additional **896 KiB** at the default
size. Total overhead depends on the number of resources allocated and cached.
Larger command streams can still require normal chaining; this does not promise
zero rollover messages for every workload.

The focused native comparison uses the same binary and GPU commands for both
sizes. Compile `gpu-smoke` with the command above, then run:

```bash
DYLD_INSERT_LIBRARIES="$PWD/libparavirtfix.dylib" ROBLOX_PATCH_POOL_BYTES=131072 ROBLOX_PATCH_LOG="$PWD/pool-baseline.log" ./gpu-smoke 16384 131072
DYLD_INSERT_LIBRARIES="$PWD/libparavirtfix.dylib" ROBLOX_PATCH_POOL_BYTES=1048576 ROBLOX_PATCH_LOG="$PWD/pool-candidate.log" ./gpu-smoke 16384 1048576
```

Each run submits 229,376 blit fills and checks GPU readback and the actual
command-storage capacity. Native A/B validation recorded **56 exec messages at
128 KiB and 0 at 1 MiB**, with no GPU rejection messages in either run. The
1 MiB run used 524,296 bytes in a command-storage resource, exercising real
storage beyond the old limit. See `POOL_FIX_VALIDATION.md` for the evidence.


Full-screen Roblox verification at 20:47:40 UTC observed 0 exec-expansion events,
0 IOGPUMetalError, and 0 SubmissionsIgnored in a rolling 30-second unified-log
window for PID 7322. The pre-restart client logged 1,800 exec-expansion events
per 30 seconds. The game join was confirmed before the new sample. Full results,
memory tradeoff, and rollback commands are in `POOL_FIX_VALIDATION.md`.
