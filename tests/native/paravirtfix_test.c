#define _GNU_SOURCE
#define _DARWIN_C_SOURCE
#define _POSIX_C_SOURCE 200809L
static const char *program_name = "unzip";
const char *test_getprogname(void);
#define getprogname test_getprogname
#define pthread_create test_pthread_create
#define pthread_detach test_pthread_detach
#define sleep test_sleep
#define dlopen test_dlopen
#define dladdr test_dladdr
#include "../../paravirtfix.m"
#include <errno.h>
#include <stdlib.h>
#include <string.h>

struct TestClass { size_t size; };
struct TestMethod { IMP implementation; const char *type; };
struct TestIvar { ptrdiff_t offset; const char *type; };
static struct TestClass test_class = { 160 };
static struct TestClass device_class = { 160 }, resource_class = { 352 }, pool_class = { 104 };
static char device_object, pool_object;
static void original(id object, SEL selector);
static id pool_original(id self, SEL selector, id device, Class resource,
                        const void *args, uint32_t size, id options);
static struct TestIvar storage_ivar = { 8, storage_type }, chunk_ivar = { 120, chunk_type };
static struct TestMethod test_method = { NULL, "v16@0:8" };
static struct TestMethod setup_method = { (IMP)original, "v16@0:8" };
static struct TestMethod pool_method = { (IMP)pool_original, pool_init_type };
static int calls, creates, creates_detached, detaches, installs, create_error, failures;
const char *test_getprogname(void) { return program_name; }
static struct {
    struct mach_header_64 header;
    struct uuid_command uuid;
} driver_image = {
    .header = { .magic = MH_MAGIC_64, .ncmds = 1, .sizeofcmds = sizeof(struct uuid_command) },
    .uuid = { .cmd = LC_UUID, .cmdsize = sizeof(struct uuid_command) }
};
static unsigned char captured_args[0x70];
static const void *captured_pointer;
static id captured_options;
static int pool_calls;
static const unsigned char original_pool_args[0x70] = {
    [8] = 1, [10] = 1, [12] = 1, [16] = 1, [17] = 1, [0x4a] = 2
};
void *test_dlopen(const char *name, int flags) { (void)name; (void)flags; return (void *)1; }
int test_dladdr(const void *address, Dl_info *info) {
    (void)address; memset(info, 0, sizeof(*info)); info->dli_fbase = &driver_image; return 1;
}
static id pool_original(id self, SEL selector, id device, Class resource,
                        const void *args, uint32_t size, id options) {
    (void)selector; (void)device; (void)resource;
    pool_calls++; captured_pointer = args; captured_options = options;
    memset(captured_args, 0, sizeof(captured_args));
    if (args) memcpy(captured_args, args, size < sizeof(captured_args) ? size : sizeof(captured_args));
    return self;
}

static void original(id object, SEL selector) { (void)object; (void)selector; calls++; }
int test_pthread_create(pthread_t *thread, const pthread_attr_t *attr,
                        void *(*start)(void *), void *arg) {
    (void)start; (void)arg;
    creates++;
    int state;
    if (attr && !pthread_attr_getdetachstate(attr, &state) && state == PTHREAD_CREATE_DETACHED)
        creates_detached++;
    if (!create_error) *thread = (pthread_t)1;
    return create_error;
}
int test_pthread_detach(pthread_t thread) { (void)thread; detaches++; return 0; }
unsigned int test_sleep(unsigned int seconds) { (void)seconds; return 0; }
Class objc_getClass(const char *name) {
    if (!strcmp(name, "AppleParavirtCommandBuffer")) return &test_class;
    if (!strcmp(name, "AppleParavirtDevice")) return &device_class;
    if (!strcmp(name, "IOGPUMetalPooledResource")) return &resource_class;
    if (!strcmp(name, "IOGPUMetalResourcePool")) return &pool_class;
    return NULL;
}
Class object_getClass(id object) { return object == &device_object ? &device_class : &test_class; }
SEL sel_registerName(const char *name) { return name; }
Method class_getInstanceMethod(Class cls, SEL selector) {
    (void)selector;
    if (cls == &device_class) return &setup_method;
    if (cls == &pool_class) return &pool_method;
    return &test_method;
}
Ivar class_getInstanceVariable(Class cls, const char *name) {
    (void)cls; return strcmp(name, "_currentStorage") == 0 ? &storage_ivar : &chunk_ivar;
}
size_t class_getInstanceSize(Class cls) { return cls->size; }
ptrdiff_t ivar_getOffset(Ivar ivar) { return ivar->offset; }
const char *ivar_getTypeEncoding(Ivar ivar) { return ivar->type; }
const char *method_getTypeEncoding(Method method) { return method->type; }
IMP method_getImplementation(Method method) { return method->implementation; }
IMP method_setImplementation(Method method, IMP implementation) {
    IMP old = method->implementation; method->implementation = implementation; installs++; return old;
}

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "line %d: %s\n", __LINE__, #condition); failures++; \
} } while (0)

static void check_pool_resize(void) {
    unsigned char copy[0x70], expected[0x70];
    uint64_t bytes = 0, desired = 1048576, observed = 0;
    CHECK(parse_pool_bytes(NULL, &bytes) && bytes == 1048576);
    CHECK(parse_pool_bytes("131072", &bytes) && bytes == 131072);
    CHECK(parse_pool_bytes("1048576", &bytes) && bytes == 1048576);
    const char *invalid[] = {"", "-1", "+1048576", " 1048576", "0", "262144", "1048576x", "18446744073709551616"};
    for (size_t i = 0; i < sizeof(invalid) / sizeof(invalid[0]); i++) CHECK(!parse_pool_bytes(invalid[i], &bytes));
    CHECK(prepare_command_pool_args(original_pool_args, sizeof(original_pool_args), desired, copy));
    memcpy(expected, original_pool_args, sizeof(expected));
    memcpy(expected + 0x48, &desired, sizeof(desired));
    CHECK(!memcmp(copy, expected, sizeof(copy)));
    CHECK(!prepare_command_pool_args(original_pool_args, 0x6f, desired, copy));
    CHECK(!prepare_command_pool_args(NULL, 0x70, desired, copy));
    CHECK(!prepare_command_pool_args(original_pool_args, 0x70, 262144, copy));
    memcpy(copy, original_pool_args, sizeof(copy)); copy[8] ^= 1;
    CHECK(!prepare_command_pool_args(copy, sizeof(copy), desired, expected));

    CHECK(driver_image_matches(&driver_image));
    driver_image.uuid.uuid[0] ^= 1;
    CHECK(!driver_image_matches(&driver_image));
    driver_image.uuid.uuid[0] ^= 1;
    driver_image.uuid.cmdsize = 4;
    CHECK(!driver_image_matches(&driver_image));
    driver_image.uuid.cmdsize = sizeof(struct uuid_command);

    atomic_store(&orig_pool_init, (IMP)pool_original); command_pool_bytes = desired;
    pool_calls = 0;
    id result = my_pool_init(&pool_object, "init", &device_object, &resource_class,
                            original_pool_args, sizeof(original_pool_args), &test_class);
    memcpy(&observed, captured_args + 0x48, sizeof(observed));
    CHECK(result == &pool_object && pool_calls == 1 && observed == desired);
    CHECK(captured_pointer != original_pool_args && captured_options == &test_class);
    CHECK(!memcmp(captured_args, expected, sizeof(expected)));
    uint64_t baseline = 0; memcpy(&baseline, original_pool_args + 0x48, sizeof(baseline));
    CHECK(baseline == 131072);

    my_pool_init(&pool_object, "init", &device_object, &test_class,
                 original_pool_args, sizeof(original_pool_args), NULL);
    CHECK(captured_pointer == original_pool_args && !memcmp(captured_args, original_pool_args, sizeof(captured_args)));
    my_pool_init(&pool_object, "init", &pool_object, &resource_class,
                 original_pool_args, sizeof(original_pool_args), NULL);
    CHECK(captured_pointer == original_pool_args);
    driver_image.uuid.uuid[0] ^= 1;
    my_pool_init(&pool_object, "init", &device_object, &resource_class,
                 original_pool_args, sizeof(original_pool_args), NULL);
    CHECK(captured_pointer == original_pool_args);
    driver_image.uuid.uuid[0] ^= 1;
}

int main(void) {
    setenv("ROBLOX_PATCH_LOG", "/dev/null", 1);
    program_name = "RobloxPlayer";
    memcpy(driver_image.uuid.uuid, supported_driver_uuid, sizeof(supported_driver_uuid));
    union { max_align_t alignment; unsigned char bytes[160]; } object = {0};
    uint32_t header = 123, chunk[2] = {456, 789};
    unsigned char *base = object.bytes;
    *(void **)(base + 8 + 0x08) = &header;
    *(void **)(base + 120) = chunk;
    off_storage = 8; off_chunk = 120;
    atomic_store(&orig_endCurrentChunk, (IMP)original);

    *(uint32_t *)(base + 8 + 0x18) = 4;
    my_endCurrentChunk(base, "endCurrentChunk");
    CHECK(calls == 1 && header == 123 && chunk[1] == 789);
    *(uint32_t *)(base + 8 + 0x18) = 0;
    my_endCurrentChunk(base, "endCurrentChunk");
    CHECK(calls == 1 && header == 0 && chunk[0] == 456 && chunk[1] == 0);

    off_storage = -1; off_chunk = -1;
    my_endCurrentChunk(base, "endCurrentChunk");
    CHECK(calls == 2);

    create_error = EAGAIN; creates = creates_detached = detaches = 0;
    paravirtfix_init();
    CHECK(creates == 1 && creates_detached == 1 && detaches == 0);

    program_name = "unzip"; creates = 0;
    paravirtfix_init();
    CHECK(creates == 0);
    program_name = "RobloxPlayer";

    test_method.implementation = (IMP)original; installs = 0;
    worker(NULL);
    CHECK(installs == 1 && atomic_load(&orig_endCurrentChunk) == (IMP)original);

    test_method.implementation = (IMP)original; installs = 0;
    storage_ivar.offset = (ptrdiff_t)test_class.size - 4;
    worker(NULL);
    CHECK(installs == 0);
    storage_ivar.offset = 8;

    test_method.implementation = NULL; installs = 0;
    worker(NULL);
    CHECK(installs == 0);

    test_method.implementation = (IMP)original;
    storage_ivar.type = "^v";
    worker(NULL);
    CHECK(installs == 0);
    storage_ivar.type = storage_type;

    test_method.type = "Q16@0:8";
    worker(NULL);
    CHECK(installs == 0);
    check_pool_resize();
    return failures ? 1 : 0;
}
