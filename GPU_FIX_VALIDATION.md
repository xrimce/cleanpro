# GPU workaround validation — December 5, 2026

## Target

- Mac devbox: macOS 27.2, build 26B123, Apple Paravirtual GPU.
- arm64e driver UUID: 97913890-1F2A-3CD0-8D38-2D6C0442AE68.
- Driver artifact SHA-256: 937c5977fc1c94c0826417d1566928c563bc408484ea6ccff1cfe1474c78f086.
- Client before update: 0.749.0.7491426. After update: 0.749.653.7490003.
- Runtime bundle: /Volumes/devbox/RobloxPatched.

## Changes

- Removed the automatic LLDB instruction patch and its unreliable success check.
- Added launch-session and executable-path verification, including updater relaunches.
- Built arm64 and arm64e slices; arm64-only injection had prevented the updater's arm64e unzip from starting.
- Restricted hook initialization to RobloxPlayer and the explicit GPU smoke test.
- Added metadata bounds/type checks, acquire/release publication, and checked detached-thread creation.
- Added a build script that preserves the previous dylib unless compilation, signing, signature verification, and architecture checks succeed.
- Fixed Desktop path quoting and protected existing app/data link destinations.

## Checks actually run

- 17 isolated Python regression tests: passed on Linux, including the compiled native mock.
- Shell syntax checks: build.sh, launch_patched.sh, restore_desktop.sh, and the .command launcher passed.
- Mac native mock: compiled with warnings as errors and passed.
- Real universal dylib: compiled, ad-hoc signed, signature-verified, and architecture-verified on the Mac.
- System unzip with the universal dylib injected: validated a synthetic test archive successfully.
- Real Metal smoke: 16 completed submissions, two empty submissions, 57,344 blit fills, verified GPU readback.
- Roblox updater/relaunch: initial PID 4956 exited; live PID 4981 confirmed the swizzle for the same launch session.
- Real client entered a play session at 20:09:40 UTC.

## Stress observations and limits

At 20:13:40 UTC, PID 4981 was alive at approximately 8m50s uptime.
A macOS unified-log query for the preceding ten minutes returned:

| Message | Count |
| --- | ---: |
| adding another exec | 14,331 |
| IOGPUMetalError | 0 |
| SubmissionsIgnored | 0 |

The engine log alone showed zero for all three messages. That was an incomplete
observation surface: stdout/stderr were /dev/null and driver events were in
macOS unified logging. The earlier reported zero exec count was incorrect.
The exec flood has not been eliminated. The hook log contained no zero-offset
hits at the 20:11:39 UTC observation; the rare branch was not exercised then.
No RobloxPlayer crash reports were found during that check.

These results do not establish long-run gameplay stability or a permanent fix
for every empty-chunk assertion. Pool enlargement was not implemented because
the failing allocation size has not been captured. No platform security
settings or application entitlements were changed by this work.

## Evidence and rollback on the Mac

- Logs and native test artifacts: /Volumes/devbox/RobloxPatched/checks/gpu-fix-73b7ae57d2e0.
- Unified-log events: stress-unified-log.json in that evidence directory.
- Bundle backup and original app snapshot: /Volumes/devbox/RobloxPatched/backups/gpu-fix-73b7ae57d2e0.
- To restore changed bundle files, close Roblox first, then run:

```bash
python3 /Volumes/devbox/RobloxPatched/backups/gpu-fix-73b7ae57d2e0/restore.py
```

The restore script restores changed bundle files. The separate Roblox.app
snapshot is retained for manual app-version recovery; it is not restored by
that script. Restart Roblox after restoring files.

## Build and run

```bash
cd /Volumes/devbox/RobloxPatched
bash ./build.sh
bash ./launch_patched.sh
```


## Later command-pool fix

This report records the initial hardening and the 20:13:40 UTC observation.
The subsequent pool-allocation change, controlled native A/B, and confirmed
full-screen stress results are recorded in `POOL_FIX_VALIDATION.md`.
