#ifndef BF1_CPUSET_H
#define BF1_CPUSET_H

#define WIN32_LEAN_AND_MEAN
#include <windows.h>

/* 注册 GetProcAddress / LdrGetProcedureAddress* Hook，补齐 Wine 缺失的 CpuSet API */
void cpuset_create_hooks(HMODULE hKernelBase, HMODULE hKernel32);

/* 内存扩展 kernelbase.dll 与 kernel32.dll 的导出表 (EAT) */
void cpuset_patch_eats(void);

#endif /* BF1_CPUSET_H */
