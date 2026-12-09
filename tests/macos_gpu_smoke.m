// Real Metal smoke test. Run with the workaround dylib injected on the target Mac.
// Exercises empty submissions and repeated blits that grow the command stream.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <dispatch/dispatch.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>
#include <objc/runtime.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>

static int unsigned_argument(const char *text, uint64_t *value) {
    if (!text || !*text) return 0;
    for (const char *p = text; *p; p++) if (*p < '0' || *p > '9') return 0;
    char *end = NULL;
    errno = 0;
    unsigned long long parsed = strtoull(text, &end, 10);
    if (errno || !end || *end) return 0;
    *value = parsed;
    return 1;
}

static int storage_state(id<MTLCommandBuffer> command, uint64_t *capacity, uint32_t *used) {
    Class cls = object_getClass(command);
    Ivar storage = class_getInstanceVariable(cls, "_currentStorage");
    if (!storage) return 0;
    const char *type = ivar_getTypeEncoding(storage);
    const char *expected = "[3{StorageEntry=\"\"(?=\"resource\"@\"IOGPUMetalPooledResource\"\"buffer\""
                           "@\"AppleParavirtPooledBuffer\")\"bufferPointer\"*\"size\"Q\"currentOffset\"I}]";
    ptrdiff_t offset = ivar_getOffset(storage);
    size_t size = class_getInstanceSize(cls);
    if (!type || strcmp(type, expected) || offset < 0 || size < 96 ||
        (size_t)offset > size - 96) return 0;
    const unsigned char *base = (__bridge const void *)command;
    memcpy(capacity, base + offset + 0x10, sizeof(*capacity));
    memcpy(used, base + offset + 0x18, sizeof(*used));
    return 1;
}

int main(int argc, const char *argv[]) {
    uint64_t fills_per_batch = 4096, expected_capacity = 0;
    if (argc > 3 || (argc > 1 && !unsigned_argument(argv[1], &fills_per_batch)) ||
        fills_per_batch < 256 || fills_per_batch > 65536 ||
        (argc > 2 && (!unsigned_argument(argv[2], &expected_capacity) ||
                     (expected_capacity != 131072 && expected_capacity != 1048576)))) {
        fprintf(stderr, "Usage: gpu-smoke [fills-per-batch:256..65536] [expected-capacity:131072|1048576]\n");
        return 1;
    }
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            fprintf(stderr, "No Metal device\n");
            return 1;
        }
        const NSUInteger size = 1024 * 1024;
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLBuffer> buffer = [device newBufferWithLength:size options:MTLResourceStorageModeShared];
        if (!queue || !buffer) {
            fprintf(stderr, "Metal queue/buffer allocation failed\n");
            return 1;
        }
        // The dylib's worker polls once per second after the driver loads.
        usleep(1500000);
        unsigned int fills = 0;
        uint64_t observed_capacity = 0;
        uint32_t largest_final_offset = 0;
        for (unsigned int batch = 0; batch < 16; batch++) {
            id<MTLCommandBuffer> command = [queue commandBuffer];
            if (!command) {
                fprintf(stderr, "Command-buffer allocation failed\n");
                return 1;
            }
            BOOL empty = batch % 8 == 0;
            if (!empty) {
                id<MTLBlitCommandEncoder> encoder = [command blitCommandEncoder];
                if (!encoder) {
                    fprintf(stderr, "Blit-encoder allocation failed\n");
                    return 1;
                }
                for (NSUInteger index = 0; index < fills_per_batch; index++) {
                    [encoder fillBuffer:buffer range:NSMakeRange((index % 256) * 4096, 4096)
                                 value:(uint8_t)batch];
                    fills++;
                }
                uint64_t capacity = 0;
                uint32_t used = 0;
                int measured = storage_state(command, &capacity, &used);
                if (expected_capacity && (!measured || capacity != expected_capacity)) {
                    fprintf(stderr, "Command-storage capacity mismatch: got %llu, expected %llu\n",
                            (unsigned long long)capacity, (unsigned long long)expected_capacity);
                    return 1;
                }
                if (measured) {
                    observed_capacity = capacity;
                    if (used > largest_final_offset) largest_final_offset = used;
                }
                [encoder endEncoding];
            }
            dispatch_semaphore_t completed = dispatch_semaphore_create(0);
            [command addCompletedHandler:^(id<MTLCommandBuffer> result) {
                (void)result;
                dispatch_semaphore_signal(completed);
            }];
            [command commit];
            if (dispatch_semaphore_wait(completed, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) {
                fprintf(stderr, "GPU completion timed out at batch %u\n", batch);
                return 1;
            }
            if (command.status != MTLCommandBufferStatusCompleted) {
                fprintf(stderr, "GPU command failed: %s\n", command.error.localizedDescription.UTF8String);
                return 1;
            }
            if (!empty) {
                const uint8_t *bytes = buffer.contents;
                for (NSUInteger index = 0; index < size; index++) {
                    if (bytes[index] != (uint8_t)batch) {
                        fprintf(stderr, "GPU readback mismatch at batch %u byte %lu\n",
                                batch, (unsigned long)index);
                        return 1;
                    }
                }
            }
        }
        printf("PASS pid=%d device=%s submissions=16 empty=2 blit_fills=%u readback=verified capacity=%llu max_final_offset=%u\n",
               getpid(), device.name.UTF8String, fills,
               (unsigned long long)observed_capacity, largest_final_offset);
    }
    return 0;
}
