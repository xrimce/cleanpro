# Roblox on Apple Paravirtual GPU — Crash Analysis & Runtime Patch

**Date:** 2026-12-05
**Devbox:** macOS 27.2 (26B123), `VirtualMac2,1`, Apple M4 Pro (Virtual), 15 GB RAM
**GPU:** `Apple Paravirtual device`, 2 GB video memory, `isAppleGPU 0`
**Client:** RobloxPlayer 0.749.0.7491426 (original), 0.749.653.7490003 (after auto-update), channel `zdmct-physics2-control`

---

## 1. Symptom

RobloxPlayer aborts with `SIGABRT` / "Abort trap: 6". Crash reports:

- `~/Library/Logs/DiagnosticReports/RobloxPlayer-2026-12-05-083946.ips`
- `~/Library/Logs/DiagnosticReports/RobloxPlayer-2026-12-05-090454.ips`
- `~/Library/Logs/DiagnosticReports/RobloxPlayer-2026-12-05-093544.ips`
- `~/Library/Logs/DiagnosticReports/RobloxPlayer-2026-12-05-094038.ips`

Faulting stack (identical every time, main thread):

```
__pthread_kill
pthread_kill
abort
__assert_rtn
AppleParavirtGPUMetalIOGPUFamily  (image offset 0x2a12c)
AppleParavirtGPUMetalIOGPUFamily  (0x2270c)
AppleParavirtGPUMetalIOGPUFamily  (0x22944)
AppleParavirtGPUMetalIOGPUFamily  (0x22c68)
...
RobloxPlayer
```

The driver logs immediately before each abort:

```
-[AppleParavirtCommandBuffer getCommandBufferBytes:]: adding another exec
```

Counts observed before abort: **1,669** (09:40 run), **4,174** (09:04 run), **36,969** (08:39 run).

---

## 2. Root cause

`AppleParavirtGPUMetalIOGPUFamily` is a **user-space Metal driver bundle** loaded inside RobloxPlayer, not a kernel extension.

Disassembly of the arm64e slice (REA/capstone) maps the crash:

| Address | Function | Meaning |
|---|---|---|
| `0x2268c` | `-[AppleParavirtCommandBuffer endCurrentChunk]` | ends the current command chunk |
| `0x226b8` | `cbz w9, 0x22708` | if `currentOffset == 0`, branch to assert |
| `0x22708` | `bl 0x2a100` | assert function `endCurrentChunk` |
| `0x2a104` | assert block | `__assert_rtn("endCurrentChunk", "AppleParavirtCommandBuffer.mm", 0x174, "_currentStorage[APVResourceClassCommandBuffer].currentOffset")` |
| `0x22ba4` | `-[AppleParavirtCommandBuffer getCommandBufferBytes:]` | allocates command bytes; calls `split` when full |
| `0x22c64` | `bl split` | invoked when `byteCount + currentOffset > storage.size` |
| `0x22918` | `-[AppleParavirtCommandBuffer split]` | ends chunk, resets storage, commits continuation |
| `0x22940` | `bl endCurrentChunk` (via msgSend) | inside `split` |

Command storage observed live at `self+0x300`:

```
+0x00  buffer   = 0x712f5ed7a0
+0x08  base     = 0x71491c0000
+0x10  size     = 0x20000  (128 KB)
+0x18  offset   = 0x1FFE8  (131,048)
```

A normal split: `byteCount=0x38 (56)`, `offset=0x1FFE8` → 24 bytes free, doesn't fit → `split` → `endCurrentChunk` with non-zero offset → OK.

The fatal case reaches `endCurrentChunk` with a non-null buffer pointer and
`currentOffset == 0`. An oversized request was the initial hypothesis; the
request size at the failure was not captured. Reinspection also finds a
fresh-storage capacity check at `0x22ce4–0x22ce8`, so the empty-chunk assertion
alone does not prove that a single request exceeded 128 KB.

The "adding another exec" flood is the driver growing its exec chain. On its own it is **not** fatal — the heavy stress scene produced **23,417** of them with zero GPU errors and no crash.

---

## 3. The runtime patch

**Target:** `-[AppleParavirtCommandBuffer endCurrentChunk]`, image offset `0x226b8` (arm64e slice of `/System/Library/Extensions/AppleParavirtGPUMetalIOGPUFamily.bundle/Contents/MacOS/AppleParavirtGPUMetalIOGPUFamily`).

**Original instruction:**

```
0x226b8: 0x34000289   cbz w9, 0x22708    ; branch to assert when currentOffset == 0
```

**Patched instruction:**

```
0x226b8: 0x340001a9   cbz w9, 0x226ec    ; branch to function epilogue instead
```

The epilogue (`0x226ec`) restores `x29/x30/x20/x19` and returns. The empty-chunk case becomes a no-op instead of an abort.

**Apply (per process, in memory):**

```bash
PID=$(pgrep -x RobloxPlayer | head -1)

# 1. find the driver's load address
lldb -p "$PID" -b -o "image list -o -f" -o "detach" -o "quit" \
  | grep AppleParavirtGPUMetalIOGPUFamily
# e.g. [ 3] 0x00000001411b4000 /System/.../AppleParavirtGPUMetalIOGPUFamily

BASE=0x1411b4000
ADDR=$(python3 -c "print(hex($BASE + 0x226b8))")   # 0x1411d66b8

# 2. write the patched instruction
lldb -p "$PID" -b \
  -o "memory write --size 4 $ADDR 0x340001a9" \
  -o "memory read --size 4 --format x --count 1 $ADDR" \
  -o "detach" -o "quit"
```

**Verified read-back:** `0x1411d66b8: 0x340001a9`.

The patch is **per-process and in-memory only**. A restart loses it. `/System` is SSV-sealed (read-only, `csrutil authenticated-root enabled`) so the bundle cannot be patched on disk; SIP itself is disabled.

---

## 4. Results

### What the patch fixed

- Full-graphics home screen no longer aborts at the old ~4m45s / ~1,669-error point.
- The patched process (pid 9614) ran **20+ minutes** with 8,207 exec errors and **0** GPU errors.

### What it did not fix

Joining a game (place 33516743) after the patch produced:

```
09:51:24  first "adding another exec"
09:51:26  first IOGPUMetalError
          4,952 exec errors
          44,310 IOGPUMetalError
          22,154 kIOGPUCommandBufferCallbackErrorSubmissionsIgnored
```

The GPU rejected the command stream and the app froze at ~100% CPU. Skipping the assert traded a clean abort for a GPU hang. **This patch is diagnostic, not a complete fix.**

---

## 5. Things that did NOT work

| Attempt | Result |
|---|---|
| `FFlagDebugGraphicsPreferOpenGL` via `ClientAppSettings.json` | Not honored; still `Metal renderer: Apple Paravirtual device` |
| Quality 1 + windowed (2000x1330) | Delayed onset (~2 min), still flooded; 714 errors in 15 s |
| Client auto-update 0.749.0 → 0.749.653 | Still aborts at full graphics (09:40 run) |
| Window size reduction | Not the cause: 2000x1330 (2.66 MP) still flooded; assert is a command-offset check, not pixels |
| 4K `EditableImage` (2047x2047) | `CreateEditableImage` max is <2048; runtime image did not render in-game (restricted), no effect |
| Stress place (3,600 parts + 50 avatars + 300 animated UI frames) | Reproduced the exec flood (23,417 errors) but **not** the fatal assert |

---

## 6. Stress place

- **Place ID:** `76303510442216`
- **Universe ID:** `10781394462`
- Name: `Stress`, private, published by the account `xrince` (userId `9572531694`)
- Contents:
  - 3,600-part wall, all materials, per-part unique colors, shadows, Future lighting
  - 150 particle emitters
  - 50 NPCs from `Players:GetHumanoidDescriptionFromUserId(9572531694)`
  - 300-frame animated ScreenGui (`GPUStressUI`), each frame with gradient/stroke/corner/text/image, rotating every frame
  - Runtime 2047x2047 `EditableImage` attempt (did not render in-game)

Observed: 23,417 exec errors, 0 GPU errors, no crash. The place reproduces the overflow but not the assert.

---

## 7. Launcher

`/Volumes/devbox/RobloxPatched/launch_patched.sh`:

1. Launches the copied `Roblox.app`.
2. Waits for `RobloxPlayer` and for the driver bundle to load (open the main window so Metal initializes).
3. Reads the driver's ASLR load address with `lldb`.
4. Writes `0x340001a9` at `base + 0x226b8`.
5. Detaches.

Desktop shortcut: `~/Desktop/Launch Patched Roblox.command`.

Log: `~/Library/Logs/roblox_patch_launcher.log`.

**Caveats**

- Must be re-run after every Roblox restart.
- The app copy is unmodified; only the driver's in-memory instruction is patched.
- Joining a game can still hang the GPU (`SubmissionsIgnored`) as described in §4.
- The VM is ephemeral: a reboot resets everything, including `/Volumes/devbox` contents if the volume is not persistent.

---

## 8. Recommended path forward

1. Test a newer supported macOS base image or bare-metal Mac hardware. A specific Apple fix release has not been verified here.
2. Keep the runtime patch only for home-screen stability; do not rely on it for gameplay.
3. Capture the request size and current storage state at the empty-chunk failure before selecting a pool-size change. Earlier static geometry, avatar, UI, and texture stress did not reproduce that assertion.

---

## 9. Key artifacts

- Driver: `/System/Library/Extensions/AppleParavirtGPUMetalIOGPUFamily.bundle/Contents/MacOS/AppleParavirtGPUMetalIOGPUFamily`
- Local analysis copies: `driver_arm64e`, `AppleParavirtGPUMetalIOGPUFamily` (universal)
- ObjC dump: `objc.txt`
- Stress script: `gpu_stress.lua`
- Launcher: `/Volumes/devbox/RobloxPatched/launch_patched.sh`
- App copy: `/Volumes/devbox/RobloxPatched/Roblox.app`
- Data copy: `/Volumes/devbox/RobloxPatched/data/`

---

## 10. Current fix — ObjC swizzle injection (2026-12-05, later)

The lldb instruction patch (§3) is diagnostic only. Patching the shared-cache code page from an injected dylib caused a SIGBUS during `MTLRegisterDevices` (COW of a compressed code page), so the current fix does not touch code at all: it swizzles the Objective-C method.

**Files**

- `paravirtfix.m` -> `libparavirtfix.dylib` (arm64, ad-hoc signed)
- Injection: `LSEnvironment` in `Roblox.app/Contents/Info.plist`:
  `DYLD_INSERT_LIBRARIES=/Volumes/devbox/RobloxPatched/libparavirtfix.dylib`
- Entitlements: `com.apple.security.cs.disable-library-validation` and
  `com.apple.security.cs.allow-dyld-environment-variables`, app re-signed ad-hoc
  with `--options runtime`.

**Hook**

- `-[AppleParavirtCommandBuffer endCurrentChunk]` replaced via `method_setImplementation`.
- Ivars are resolved at runtime with `class_getInstanceVariable` / `ivar_getOffset`:
  - `_currentStorage` = **0x308**
  - `_currentChunk` = **0x380**
  - (The static metadata values 0x300/0x378 are wrong for the arm64e slice.)
- Zero-offset case: write 0 to `_currentStorage[0].bufferPointer[0]` and
  `_currentChunk+4`, then return. Non-zero: call the original IMP.
- Safety: original IMP stored atomically **before** `method_setImplementation`;
  zero-offset hits logged (first 50) with self/bufferPtr/chunk.

**Observed**

- 12+ minutes fullscreen 2560x1600, 12,473 `adding another exec`,
  0 GPU errors, 0 `SubmissionsIgnored`, no crash.
- `zero_hits = 0`: the fatal empty-chunk condition never occurred, so the
  swizzle branch itself is still unvalidated in the wild.

**Codex review (external agent, local artifacts only)**

- Confirmed the swizzle's two stores match the original path.
- The raw instruction patch skipped both length stores, leaving stale header/chunk
  lengths; `insertCommandExec` had already published the resource ID and bumped
  counts, so `split` produced descriptors over unfinalized storage -> rejected
  submissions (the join-time hang).
- Best next fix: enlarge the real backing allocation at pool creation.
  `setupResourcePools` loads `0x20000` at `0x1d764`, stores it into
  `IOGPUNewResourceArgs+0x48` at `0x1d79c`, then calls
  `initWithDevice:resourceClass:resourceArgs:resourceArgsSize:options:` at
  `0x1d7d0`. Hook that initializer, copy the args, and raise `+0x48` for the
  command-storage pool only (the shared immediate also affects another pool).
- `commandBufferResourceInfo+0x30` only supplies the capacity field copied at
  `0x22cb8-0x22cc0`; raising it alone risks overflow.

**Next steps**

1. Trigger the zero-offset branch (join / stress) and confirm `zero_hits > 0`.
2. Apply the scoped pool enlargement and measure actual capacity.
3. Validate home screen, repeated joins, and stress with zero rejected submissions.


---

## 11. Launcher and hook hardening (2026-12-05)

Sections 3–10 retain the historical experiments. The current launcher no longer
runs the instruction patch: it launches the copied client with the swizzle
dylib and requires confirmation for that exact PID and launch session. The old
success check could match the patch value echoed in an LLDB command even when
the write failed. It also reapplied the diagnostic patch that skipped the
length stores and had produced rejected GPU submissions.

The hook now acquires the original IMP before reading its published offsets,
validates the method/ivar encodings and object bounds, and starts its worker
with the detached attribute. Failed thread creation no longer leads to
`pthread_detach` on an uninitialized handle.

The checked arm64e driver has UUID
`97913890-1F2A-3CD0-8D38-2D6C0442AE68` and SHA-256
`937c5977fc1c94c0826417d1566928c563bc408484ea6ccff1cfe1474c78f086`.
The Mac's installed arm64e driver UUID matches. Disassembly confirms that
`0x226cc` stores the length at `_currentChunk + 4`, followed by the buffer-header
store at `0x226d0`. Both stores are preserved for the zero-offset workaround.

On December 5, 2026, the live copied client reported `0.749.0.7491426` on
macOS 27.2 build `26B123`, rather than the later client version recorded in the
earlier experiments. Retained `inject.log` records include zero-offset hits
for earlier PIDs; the old `zero_hits = 0` observations are historical.

The hardened dylib compiled with warnings treated as errors, passed signature
verification and the native mock on that Mac, and installed on the real Apple
Paravirtual GPU. The Metal smoke test completed 16 submissions, including two
empty submissions and 57,344 blit fills, with verified readback. This does not
yet establish repeated Roblox joins or general gameplay stability. Pool
enlargement remains unimplemented pending evidence of the failing request.

Live updater logs also exposed an independent startup failure: the arm64-only
dylib was inherited by the system `unzip`, which required arm64e. Dyld rejected
the library and the installer reported `Failed to unzip ... Exit code 6`.
The build now includes arm64 and arm64e slices. Its constructor starts workers
only in `RobloxPlayer` and the explicit `gpu-smoke` test executable.


The updater subsequently completed and changed the copied client to
`0.749.653.7490003`. The launcher followed its initial PID 4956 to live PID
4981 through the shared launch session and verified the swizzle. The current
build script signs and verifies both architecture slices before atomically
replacing the deployed dylib; a failed build leaves the previous dylib intact.

**Stress-log correction, 20:13:40 UTC:** the current client's engine log reported
zero exec-expansion messages, but its stdout/stderr were `/dev/null` after the
updater relaunch. The authoritative macOS unified-log query returned **14,331**
`adding another exec` events for PID 4981 in the preceding ten minutes, with
**0** `IOGPUMetalError` and **0** `SubmissionsIgnored` events. Earlier zero counts
from the engine log alone were incomplete. The exec flood remains present.


---

## 12. Scoped command-pool allocation increase (2026-12-05)

The rollover flood is now addressed at the allocation input, rather than by
suppressing logging or enlarging a reported capacity field. At `0x1d79c`, the
command branch of `setupResourcePools` stores 128 KiB into argument offset
`+0x48` before calling the pool initializer at `0x1d7d0`. This branch uses
`IOGPUMetalPooledResource`; the other branches use `AppleParavirtPooledBuffer`.
The argument block is 112 bytes. Runtime introspection confirmed that its size
parameter is a 32-bit integer and the final options parameter is an object.

The constructor preloads IOGPU and installs the typed pool initializer hook
before Metal creates its first device. A polling worker would miss initial
pool creation. The wrapper requires the matched driver UUID, exact target
device/resource classes, and the exact original argument template. It clones
that template, raises the backing allocation to 1 MiB, and calls the original
initializer. The other pools and existing resources are unchanged. Original
resource information supplies the resulting capacity, including the copy at
`0x22cb8–0x22cc0`; the capacity is not inflated independently of the allocation.

The integrated native A/B test submitted the same 229,376 blit fills at each
size. The baseline PID 6977 reported 128 KiB and produced 56 rollover messages.
Candidate PID 6983 reported 1 MiB and produced 0. Both completed all 16
submissions and verified GPU readback, with 0 `IOGPUMetalError` and 0
`SubmissionsIgnored`. The candidate's final command-storage offset reached
524,296 bytes, beyond the original allocation limit. Evidence is retained in
`checks/pool-reduction-uqv0oms1` on the Mac.

The default adds 896 KiB per command-storage resource. The environment setting
`ROBLOX_PATCH_POOL_BYTES=131072` selects the baseline allocation on the next
launch. The original empty-chunk safeguard remains separate; the larger pool
is not a proof that every possible oversized request or assertion is fixed.


After the pool fix was deployed, the copied client accepted a normal quit and
restarted as PID 7322 with a confirmed 1 MiB command pool. The operator rejoined
the stress place in full screen; the engine log confirmed play-session entry
at 20:46:05 UTC. The rolling 30-second unified-log window observed at 20:47:40 UTC
contained 0 exec-expansion messages, 0 IOGPUMetalError, and 0 SubmissionsIgnored.
The pre-restart window for PID 4981 contained 1,800 exec-expansion messages per
30 seconds. Zero-offset hook hits remained zero. See `POOL_FIX_VALIDATION.md`
for scope, memory cost, evidence paths, and rollback instructions.
