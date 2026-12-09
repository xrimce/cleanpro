#ifndef TEST_MACH_O_LOADER_H
#define TEST_MACH_O_LOADER_H
#include <stdint.h>
#define MH_MAGIC_64 0xfeedfacf
#define LC_UUID 0x1b
struct mach_header_64 {
    uint32_t magic;
    int32_t cputype;
    int32_t cpusubtype;
    uint32_t filetype;
    uint32_t ncmds;
    uint32_t sizeofcmds;
    uint32_t flags;
    uint32_t reserved;
};
struct load_command { uint32_t cmd, cmdsize; };
struct uuid_command { uint32_t cmd, cmdsize; unsigned char uuid[16]; };
#endif
