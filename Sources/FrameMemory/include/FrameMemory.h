#pragma once
#include <stdint.h>

int openEmulatorFrame(const char *name);
uint32_t frameReady(const void *base);
uint64_t frameIndex(const void *base);
