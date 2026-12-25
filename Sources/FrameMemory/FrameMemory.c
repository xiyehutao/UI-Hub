#include "FrameMemory.h"
#include <fcntl.h>
#include <sys/mman.h>
#include <stdint.h>

// macOS 的 shm_open 是可变参数函数。固定为只读，避免 Swift 端误建共享内存。
int openEmulatorFrame(const char *name) {
    return shm_open(name, O_RDONLY, 0);
}

// 写入者在另一个进程，拷贝前后都要重新读取帧头。
uint32_t frameReady(const void *base) {
    return __atomic_load_n((const uint32_t *)base + 1, __ATOMIC_ACQUIRE);
}
uint64_t frameIndex(const void *base) {
    return __atomic_load_n((const uint64_t *)base + 1, __ATOMIC_ACQUIRE);
}
