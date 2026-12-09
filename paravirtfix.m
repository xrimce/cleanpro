// paravirtfix.m — injected into RobloxPlayer.
// Swizzles -[AppleParavirtCommandBuffer endCurrentChunk]. No code-page writes.
// Safety fixes per codex review: resolve ivars at runtime, publish the original
// IMP before installing the hook, atomic loads, and log zero-offset hits.

#include <objc/runtime.h>
#include <stdio.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdatomic.h>
#include <unistd.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <dlfcn.h>
#include <mach-o/loader.h>

// Layout encodings from driver_arm64e (UUID 97913890-1F2A-3CD0-8D38-2D6C0442AE68),
// also present in driver_arm64. See objc.txt and ROBLOX_PATCH.md.
static const char storage_type[] =
    "[3{StorageEntry=\"\"(?=\"resource\"@\"IOGPUMetalPooledResource\"\"buffer\""
    "@\"AppleParavirtPooledBuffer\")\"bufferPointer\"*\"size\"Q\"currentOffset\"I}]";
static const char chunk_type[] = "^{AppleParavirtExecChunk=II}";
_Static_assert(sizeof(void *) == 8, "This workaround requires a 64-bit process");

static _Atomic(IMP) orig_endCurrentChunk = NULL;
static _Atomic int zero_hits = 0;
static ptrdiff_t off_storage = -1;   // _currentStorage, resolved at runtime
static ptrdiff_t off_chunk = -1;     // _currentChunk, resolved at runtime
static _Atomic(IMP) orig_pool_init = NULL;
static uint64_t command_pool_bytes = 1048576;
static const char pool_init_type[] =
    "@52@0:8@16#24r^{IOGPUNewResourceArgs={IOGPUNewResourceData="
    "IISSSSCCCCIQQQII(?={?=QQQ(?=IQ)}{?=IIII[2Q]}{?=QQQ}{?=I}{?=QQQI})}}32I40@44";
static const unsigned char supported_driver_uuid[16] = {
    0x97, 0x91, 0x38, 0x90, 0x1f, 0x2a, 0x3c, 0xd0,
    0x8d, 0x38, 0x2d, 0x6c, 0x04, 0x42, 0xae, 0x68
};

static void logline(const char *fmt, ...) {
    const char *path = getenv("ROBLOX_PATCH_LOG");
    if (!path || !*path) path = "/Volumes/devbox/RobloxPatched/inject.log";
    FILE *f = fopen(path, "a");
    if (!f) return;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fclose(f);
}

static int parse_pool_bytes(const char *text, uint64_t *bytes) {
    if (!text) { *bytes = 1048576; return 1; }
    if (!*text) return 0;
    for (const char *p = text; *p; p++) if (*p < '0' || *p > '9') return 0;
    errno = 0;
    char *end = NULL;
    unsigned long long value = strtoull(text, &end, 10);
    if (errno || !end || *end || (value != 131072 && value != 1048576)) return 0;
    *bytes = (uint64_t)value;
    return 1;
}

static int driver_image_matches(const void *base) {
    if (!base) return 0;
    struct mach_header_64 header;
    memcpy(&header, base, sizeof(header));
    if (header.magic != MH_MAGIC_64 || header.sizeofcmds > 1024 * 1024 ||
        header.ncmds > header.sizeofcmds / sizeof(struct load_command)) return 0;
    const unsigned char *cursor = (const unsigned char *)base + sizeof(header);
    size_t remaining = header.sizeofcmds;
    for (uint32_t i = 0; i < header.ncmds; i++) {
        struct load_command command;
        if (remaining < sizeof(command)) return 0;
        memcpy(&command, cursor, sizeof(command));
        if (command.cmdsize < sizeof(command) || command.cmdsize > remaining) return 0;
        if (command.cmd == LC_UUID) {
            struct uuid_command uuid;
            if (command.cmdsize < sizeof(uuid)) return 0;
            memcpy(&uuid, cursor, sizeof(uuid));
            return memcmp(uuid.uuid, supported_driver_uuid, sizeof(uuid.uuid)) == 0;
        }
        cursor += command.cmdsize;
        remaining -= command.cmdsize;
    }
    return 0;
}

static int supported_pool_device(id device, Class resource_class) {
    Class target = objc_getClass("AppleParavirtDevice");
    Class resource = objc_getClass("IOGPUMetalPooledResource");
    if (!device || !target || !resource || resource_class != resource ||
        object_getClass(device) != target) return 0;
    Method setup = class_getInstanceMethod(target, sel_registerName("setupResourcePools"));
    Dl_info image = {0};
    if (!setup || !dladdr((void *)method_getImplementation(setup), &image)) return 0;
    return driver_image_matches(image.dli_fbase);
}

static int prepare_command_pool_args(const void *args, uint32_t args_size,
                                     uint64_t bytes, unsigned char *copy) {
    if (!args || !copy || args_size != 0x70 ||
        (bytes != 131072 && bytes != 1048576)) return 0;
    // setupResourcePools at image offset 0x1d700 supplies this exact template.
    // Its generic pooled-resource branch stores the backing length at +0x48.
    unsigned char expected[0x70] = {0};
    uint32_t word = 0x10001;
    uint16_t half = 1;
    uint64_t original_bytes = 0x20000;
    memcpy(expected + 8, &word, sizeof(word));
    memcpy(expected + 0xc, &half, sizeof(half));
    half = 0x101;
    memcpy(expected + 0x10, &half, sizeof(half));
    memcpy(expected + 0x48, &original_bytes, sizeof(original_bytes));
    if (memcmp(args, expected, sizeof(expected))) return 0;
    memcpy(copy, args, sizeof(expected));
    memcpy(copy + 0x48, &bytes, sizeof(bytes));
    return 1;
}

static id my_pool_init(id self, SEL selector, id device, Class resource_class,
                       const void *args, uint32_t args_size, id options) {
    IMP fn = atomic_load_explicit(&orig_pool_init, memory_order_acquire);
    if (!fn) return NULL;
    _Alignas(16) unsigned char copy[0x70];
    if (supported_pool_device(device, resource_class) &&
        prepare_command_pool_args(args, args_size, command_pool_bytes, copy)) {
        // The original initializer copies the caller's stack-backed arguments.
        // Changing allocation input lets the returned resource report its real size.
        id result = ((id (*)(id, SEL, id, Class, const void *, uint32_t, id))fn)(
            self, selector, device, resource_class, copy, args_size, options);
        const char *session = getenv("ROBLOX_PATCH_SESSION");
        logline("pid=%d command_pool bytes=%llu original=131072 session=%s initialized=%d\n",
                (int)getpid(), (unsigned long long)command_pool_bytes,
                session ? session : "none", result != NULL);
        return result;
    }
    return ((id (*)(id, SEL, id, Class, const void *, uint32_t, id))fn)(
        self, selector, device, resource_class, args, args_size, options);
}

static void install_pool_hook(void) {
    if (atomic_load_explicit(&orig_pool_init, memory_order_acquire)) return;
    if (!parse_pool_bytes(getenv("ROBLOX_PATCH_POOL_BYTES"), &command_pool_bytes)) {
        logline("pid=%d invalid ROBLOX_PATCH_POOL_BYTES; pool size unchanged\n", (int)getpid());
        return;
    }
    // Load the pool class before Metal creates the first device. Polling is too late.
    // Keep the framework handle for the process lifetime while its IMP is installed.
    if (!dlopen("/System/Library/PrivateFrameworks/IOGPU.framework/Versions/A/IOGPU",
                RTLD_NOW | RTLD_LOCAL)) {
        logline("pid=%d IOGPU preload failed; pool size unchanged\n", (int)getpid());
        return;
    }
    Class cls = objc_getClass("IOGPUMetalResourcePool");
    Method method = cls ? class_getInstanceMethod(cls, sel_registerName(
        "initWithDevice:resourceClass:resourceArgs:resourceArgsSize:options:")) : NULL;
    const char *type = method ? method_getTypeEncoding(method) : NULL;
    IMP old = method ? method_getImplementation(method) : NULL;
    if (!old || !type || strcmp(type, pool_init_type)) {
        logline("pid=%d unsupported pool initializer ABI; pool size unchanged\n", (int)getpid());
        return;
    }
    atomic_store_explicit(&orig_pool_init, old, memory_order_release);
    method_setImplementation(method, (IMP)my_pool_init);
    logline("pid=%d pool initializer hook ready bytes=%llu\n",
            (int)getpid(), (unsigned long long)command_pool_bytes);
}

static void my_endCurrentChunk(id self, SEL _cmd) {
    // Acquire the original and the offsets published before hook installation.
    IMP fn = atomic_load_explicit(&orig_endCurrentChunk, memory_order_acquire);
    if (!fn) return;
    if (off_storage < 0 || off_chunk < 0) {
        ((void (*)(id, SEL))fn)(self, _cmd);
        return;
    }
    char *base = (char *)self;
    uint32_t off = *(uint32_t *)(base + off_storage + 0x18);
    void *bufferPtr = *(void **)(base + off_storage + 0x08);
    void *chunk = *(void **)(base + off_chunk);

    if (off == 0) {
        int n = atomic_fetch_add(&zero_hits, 1);
        if (n < 50) {
            logline("pid=%d zero#%d self=%p bufferPtr=%p chunk=%p\n",
                    (int)getpid(), n + 1, self, bufferPtr, chunk);
        }
        if (bufferPtr) *(uint32_t *)bufferPtr = 0;
        if (chunk) *(uint32_t *)((char *)chunk + 4) = 0;
        return;
    }

    ((void (*)(id, SEL))fn)(self, _cmd);
}

static void *worker(void *arg) {
    (void)arg;
    for (int i = 0; i < 300; i++) {
        Class cls = objc_getClass("AppleParavirtCommandBuffer");
        if (cls) {
            SEL sel = sel_registerName("endCurrentChunk");
            Method m = class_getInstanceMethod(cls, sel);
            Ivar sv = class_getInstanceVariable(cls, "_currentStorage");
            Ivar cv = class_getInstanceVariable(cls, "_currentChunk");
            if (m && sv && cv) {
                ptrdiff_t storage = ivar_getOffset(sv);
                ptrdiff_t chunk = ivar_getOffset(cv);
                size_t size = class_getInstanceSize(cls);
                IMP old = method_getImplementation(m);
                const char *sv_type = ivar_getTypeEncoding(sv);
                const char *cv_type = ivar_getTypeEncoding(cv);
                const char *m_type = method_getTypeEncoding(m);
                if (!old || !sv_type || !cv_type || !m_type ||
                    strcmp(sv_type, storage_type) || strcmp(cv_type, chunk_type) ||
                    strcmp(m_type, "v16@0:8") ||
                    storage < (ptrdiff_t)sizeof(void *) ||
                    chunk < (ptrdiff_t)sizeof(void *) || size < 96 ||
                    (size_t)storage > size - 96 ||
                    (size_t)chunk > size - sizeof(void *) ||
                    (size_t)storage % _Alignof(void *) != 0 ||
                    (size_t)chunk % _Alignof(void *) != 0) {
                    logline("pid=%d unsupported driver metadata; hook not installed\n", (int)getpid());
                    return NULL;
                }
                off_storage = storage;
                off_chunk = chunk;
                atomic_store_explicit(&orig_endCurrentChunk, old, memory_order_release);   // publish original first
                method_setImplementation(m, (IMP)my_endCurrentChunk);
                const char *session = getenv("ROBLOX_PATCH_SESSION");
                logline("pid=%d swizzled endCurrentChunk session=%s orig=%p storage=%td chunk=%td\n",
                        (int)getpid(), session ? session : "none", (void *)old, off_storage, off_chunk);
                return NULL;
            }
        }
        sleep(1);
    }
    logline("pid=%d driver class not found\n", (int)getpid());
    return NULL;
}

__attribute__((constructor))
static void paravirtfix_init(void) {
    // Updater tools inherit DYLD_INSERT_LIBRARIES. Do not start GPU workers there.
    const char *program = getprogname();
    if (!program || (strcmp(program, "RobloxPlayer") && strcmp(program, "gpu-smoke"))) return;
    install_pool_hook();
    pthread_t t;
    pthread_attr_t attr;
    int error = pthread_attr_init(&attr);
    if (error) {
        logline("pid=%d pthread_attr_init failed: %d\n", (int)getpid(), error);
        return;
    }
    error = pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    if (!error) error = pthread_create(&t, &attr, worker, NULL);
    pthread_attr_destroy(&attr);
    if (error) logline("pid=%d worker startup failed: %d\n", (int)getpid(), error);
}
