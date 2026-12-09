# Command-pool fix validation — December 5, 2026

## Target and mechanism

- Mac devbox: macOS 27.2, build 26B123, Apple Paravirtual GPU.
- Roblox client: 0.749.653.7490003.
- Driver arm64e UUID: 97913890-1F2A-3CD0-8D38-2D6C0442AE68.
- Driver artifact SHA-256: 937c5977fc1c94c0826417d1566928c563bc408484ea6ccff1cfe1474c78f086.
- Deployed source SHA-256: c63f3b84b8760c7df5f59ceab7cf6677d38529ed1b9387a267a43b4df4b73779.
- Deployed dylib SHA-256: 165b310a21506df403a9631c6b777b0a33dd9d157870260f1fd00241008300f2.

The command-storage backing allocation is raised from 128 KiB to 1 MiB.
The hook changes a copy of the original pool-initializer arguments before the
original initializer runs. Existing allocations and returned capacity fields
are not rewritten, and logging is not suppressed. The original driver path
reports the capacity of the newly allocated resource.

The resize requires the exact driver UUID, AppleParavirtDevice, the generic
IOGPUMetalPooledResource class, the observed initializer ABI, and the original
112-byte argument template. At driver image offset 0x1d79c, setupResourcePools
stores the allocation length at argument offset +0x48. The call at 0x1d7d0
passes a 32-bit argument-block length and an object-valued options parameter.
The two other pool branches use AppleParavirtPooledBuffer and are unchanged.

IOGPU is preloaded before the first Metal device is created. The initial pool
class was absent before Metal initialization in the runtime probe, so polling
for the driver after device creation would miss this allocation.

## Checks actually run

- 19 Python regression tests passed on Linux, including the compiled native mock.
- The extended native mock compiled and passed on the Mac with warnings as errors.
- The universal arm64 + arm64e dylib compiled, signed, signature-verified, and architecture-verified on the Mac.
- The system unzip validated a synthetic archive with the deployed dylib injected.
- Wrong driver UUID, changed pool arguments, wrong device/resource classes, invalid size settings, original argument preservation, and thread-start failure are covered by the mock.
- The launcher requires both pool initialization and empty-chunk swizzle records for the same live copied executable and launch session.

## Controlled native A/B

The same GPU smoke-test binary encoded 229,376 blit fills across 16 submissions,
including two empty submissions. Both runs completed and verified GPU readback.

| Observation | 128 KiB baseline | 1 MiB candidate |
| --- | ---: | ---: |
| PID | 6977 | 6983 |
| Actual reported capacity, bytes | 131,072 | 1,048,576 |
| Largest sampled final command offset, bytes | 136 | 524,296 |
| adding another exec | 56 | 0 |
| IOGPUMetalError | 0 | 0 |
| SubmissionsIgnored | 0 | 0 |

The candidate exercised command storage beyond the old allocation boundary.
The baseline's sampled final offset follows rollover and is not a measurement
of its maximum occupancy during encoding. Counts come from macOS unified logs.

## Live Roblox observation

The old client, PID 4981, logged 1,800 exec-expansion events in the 30-second
window captured immediately before restart. No GPU rejection messages appeared
in that window. The client accepted a normal quit request; no force termination
was used in this deployment.

The new client, PID 7322, confirmed a 1,048,576-byte pool and the empty-chunk
swizzle for launch session 7315.15904.18809. The operator joined stress place
76303510442216 and confirmed full-screen mode. Its engine log records the place
join and entry into the play session at 20:46:05 UTC.

At 20:47:40 UTC, the rolling 30-second macOS unified-log window for PID 7322
contained:

| Message | Count |
| --- | ---: |
| adding another exec | 0 |
| IOGPUMetalError | 0 |
| SubmissionsIgnored | 0 |

The client remained alive at approximately 6m16s uptime. Zero-offset hook hits
were zero. An earlier post-restart sample was taken before the game join was
confirmed; that earlier sample is not used as stress-test evidence.

The live comparison is an observed before/after sample. Camera position,
scene activity, frame rate, and total memory consumption were not controlled
or benchmarked. The native A/B above supplies the fixed-workload comparison.

## Limits and tradeoff

Each command-storage resource uses an additional 896 KiB. Total overhead
depends on allocation count, concurrency, and pool caching. Larger streams may
still need normal chaining. This is a build-specific workaround; it does not
prove that every empty-chunk assertion or oversized request is fixed. The
existing empty-chunk safeguard remains separate.

No instruction pages, OS security settings, application entitlements, account
credentials, or unrelated MCP project source were changed by this fix.

REA was consulted, but native decompilers were not configured and its portable
export inspector did not support Mach-O. The allocation path was established
with local Capstone disassembly, actual Objective-C runtime metadata, the
constructor-argument capture, and real GPU execution on the Mac. No native
REA decompilation is claimed.

## Evidence and rollback

Mac evidence directory:
`/Volumes/devbox/RobloxPatched/checks/pool-reduction-uqv0oms1`

Key files include pool-probe.txt, integrated-ab-result.json,
integrated-ab-unified.json, pool-deployment.json, fullscreen-stress-result.json,
fullscreen-stress-unified.json, and the native test sources and executables.

Close the copied Roblox client before rebuilding, relaunching, or restoring.
A baseline launch using the same new dylib is available with:

```bash
cd /Volumes/devbox/RobloxPatched
ROBLOX_PATCH_POOL_BYTES=131072 bash ./launch_patched.sh
```

Restore the pre-pool-fix bundle files with:

```bash
python3 /Volumes/devbox/RobloxPatched/backups/pool-reduction-uqv0oms1/restore.py
```

Then restart Roblox. This restore does not downgrade the application itself.
The normal build and launch commands are:

```bash
cd /Volumes/devbox/RobloxPatched
bash ./build.sh
bash ./launch_patched.sh
```
