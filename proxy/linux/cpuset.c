#include "cpuset.h"
#include "log.h"
#include "util.h"

#include "MinHook.h"

#ifndef STATUS_SUCCESS
#define STATUS_SUCCESS ((LONG)0x00000000L)
#endif

typedef struct _MY_ANSI_STRING {
  USHORT Length;
  USHORT MaximumLength;
  PSTR Buffer;
} MY_ANSI_STRING;

typedef FARPROC(WINAPI *PFN_GetProcAddress)(HMODULE, LPCSTR);
typedef LONG(WINAPI *PFN_LdrGetProcedureAddress)(HMODULE,
                                                 const MY_ANSI_STRING *, ULONG,
                                                 PVOID *);
typedef LONG(WINAPI *PFN_LdrGetProcedureAddressForCaller)(
    HMODULE, const MY_ANSI_STRING *, ULONG, PVOID *, ULONG, PVOID);

typedef struct _EAT_ADDITION {
  const char *name;
  void *fn;
} EAT_ADDITION;

static HMODULE g_hKernel32 = NULL;
static HMODULE g_hKernelBase = NULL;
static volatile LONG g_procMissLogs = 0;

static PFN_GetProcAddress orig_GetProcAddress_kb = NULL;
static PFN_GetProcAddress orig_GetProcAddress_k32 = NULL;
static PFN_LdrGetProcedureAddress orig_LdrGetProcedureAddress = NULL;
static PFN_LdrGetProcedureAddressForCaller
    orig_LdrGetProcedureAddressForCaller = NULL;

/* ---------------- CpuSet 缺失 API Stub ---------------- */

static BOOL WINAPI stub_GetProcessDefaultCpuSets(HANDLE Process,
                                                 PULONG CpuSetIds,
                                                 ULONG CpuSetIdCount,
                                                 PULONG RequiredIdCount) {
  (void)Process;
  (void)CpuSetIds;
  (void)CpuSetIdCount;
  if (RequiredIdCount)
    *RequiredIdCount = 0;
  return TRUE;
}

static BOOL WINAPI stub_GetThreadSelectedCpuSets(HANDLE Thread,
                                                 PULONG CpuSetIds,
                                                 ULONG CpuSetIdCount,
                                                 PULONG RequiredIdCount) {
  (void)Thread;
  (void)CpuSetIds;
  (void)CpuSetIdCount;
  if (RequiredIdCount)
    *RequiredIdCount = 0;
  return TRUE;
}

static BOOL WINAPI stub_GetProcessDefaultCpuSetMasks(
    HANDLE Process, PVOID CpuSetMasks, USHORT CpuSetMaskCount,
    PUSHORT RequiredMaskCount) {
  (void)Process;
  (void)CpuSetMasks;
  (void)CpuSetMaskCount;
  if (RequiredMaskCount)
    *RequiredMaskCount = 0;
  return TRUE;
}

static BOOL WINAPI stub_SetProcessDefaultCpuSetMasks(HANDLE Process,
                                                     PVOID CpuSetMasks,
                                                     USHORT CpuSetMaskCount) {
  (void)Process;
  (void)CpuSetMasks;
  (void)CpuSetMaskCount;
  return TRUE;
}

static BOOL WINAPI stub_GetThreadSelectedCpuSetMasks(
    HANDLE Thread, PVOID CpuSetMasks, USHORT CpuSetMaskCount,
    PUSHORT RequiredMaskCount) {
  (void)Thread;
  (void)CpuSetMasks;
  (void)CpuSetMaskCount;
  if (RequiredMaskCount)
    *RequiredMaskCount = 0;
  return TRUE;
}

static BOOL WINAPI stub_SetThreadSelectedCpuSetMasks(HANDLE Thread,
                                                     PVOID CpuSetMasks,
                                                     USHORT CpuSetMaskCount) {
  (void)Thread;
  (void)CpuSetMasks;
  (void)CpuSetMaskCount;
  return TRUE;
}

/* 必须保持严格 ASCII 字典序，既作为查表单一数据源，也保证 EAT 归并后二分查找有序 */
static const EAT_ADDITION g_cpuset_exports[] = {
    {"GetProcessDefaultCpuSetMasks",
     (void *)&stub_GetProcessDefaultCpuSetMasks},
    {"GetProcessDefaultCpuSets", (void *)&stub_GetProcessDefaultCpuSets},
    {"GetThreadSelectedCpuSetMasks",
     (void *)&stub_GetThreadSelectedCpuSetMasks},
    {"GetThreadSelectedCpuSets", (void *)&stub_GetThreadSelectedCpuSets},
    {"SetProcessDefaultCpuSetMasks",
     (void *)&stub_SetProcessDefaultCpuSetMasks},
    {"SetThreadSelectedCpuSetMasks",
     (void *)&stub_SetThreadSelectedCpuSetMasks},
};

#define CPUSET_EXPORT_COUNT                                                    \
  (sizeof(g_cpuset_exports) / sizeof(g_cpuset_exports[0]))

static void *lookup_missing_kernel_api_n(const char *name, size_t len) {
  for (size_t i = 0; i < CPUSET_EXPORT_COUNT; i++) {
    if (str_eq_n(name, len, g_cpuset_exports[i].name))
      return g_cpuset_exports[i].fn;
  }
  return NULL;
}

static void log_proc_event(const char *tag, HMODULE mod, const char *name,
                           size_t len) {
  char storage[256];
  LogBuf lb;
  log_buf_init(&lb, storage, sizeof(storage));
  log_buf_str(&lb, tag);
  log_buf_str(&lb, " mod=");
  log_buf_hex(&lb, (uint64_t)(uintptr_t)mod);
  log_buf_str(&lb, " fn=");
  log_buf_str_n(&lb, name, len);
  log_buf_flush(&lb);
}

static void maybe_log_kernel_miss(const char *missTag, HMODULE mod,
                                  const char *name, size_t len) {
  if ((mod == g_hKernel32 || mod == g_hKernelBase) &&
      InterlockedIncrement(&g_procMissLogs) <= 64) {
    log_proc_event(missTag, mod, name, len);
  }
}

/* ---------------- GetProcAddress / LdrGetProcedureAddress Hook ---------------- */

static FARPROC WINAPI hook_GetProcAddress_common(PFN_GetProcAddress origFn,
                                                 const char *tag,
                                                 HMODULE hModule,
                                                 LPCSTR lpProcName) {
  FARPROC ret = origFn(hModule, lpProcName);
  if (!ret && lpProcName && ((uintptr_t)lpProcName > 0xFFFF)) {
    size_t len = str_len(lpProcName);
    void *stub = lookup_missing_kernel_api_n(lpProcName, len);
    if (stub) {
      log_proc_event(tag, hModule, lpProcName, len);
      SetLastError(ERROR_SUCCESS);
      return (FARPROC)stub;
    }
    maybe_log_kernel_miss("[GPA-MISS]", hModule, lpProcName, len);
  }
  return ret;
}

static FARPROC WINAPI hook_GetProcAddress_kb(HMODULE hModule,
                                             LPCSTR lpProcName) {
  return hook_GetProcAddress_common(orig_GetProcAddress_kb,
                                    "[CPUSET] kernelbase!GetProcAddress",
                                    hModule, lpProcName);
}

static FARPROC WINAPI hook_GetProcAddress_k32(HMODULE hModule,
                                              LPCSTR lpProcName) {
  return hook_GetProcAddress_common(orig_GetProcAddress_k32,
                                    "[CPUSET] kernel32!GetProcAddress", hModule,
                                    lpProcName);
}

static LONG resolve_ldr_missing_api(LONG st, const char *hitTag,
                                    const char *missTag, HMODULE mod,
                                    const MY_ANSI_STRING *fnName,
                                    PVOID *fnAddr) {
  if (st != STATUS_SUCCESS && fnName && fnName->Buffer && fnName->Length > 0 &&
      fnAddr) {
    void *stub = lookup_missing_kernel_api_n(fnName->Buffer, fnName->Length);
    if (stub) {
      *fnAddr = stub;
      log_proc_event(hitTag, mod, fnName->Buffer, fnName->Length);
      return STATUS_SUCCESS;
    }
    maybe_log_kernel_miss(missTag, mod, fnName->Buffer, fnName->Length);
  }
  return st;
}

static LONG WINAPI hook_LdrGetProcedureAddress(
    HMODULE ModuleHandle, const MY_ANSI_STRING *FunctionName, ULONG Ordinal,
    PVOID *FunctionAddress) {
  LONG st = orig_LdrGetProcedureAddress(ModuleHandle, FunctionName, Ordinal,
                                        FunctionAddress);
  return resolve_ldr_missing_api(st, "[CPUSET] LdrGetProcedureAddress",
                                 "[LDR-MISS]", ModuleHandle, FunctionName,
                                 FunctionAddress);
}

static LONG WINAPI hook_LdrGetProcedureAddressForCaller(
    HMODULE ModuleHandle, const MY_ANSI_STRING *FunctionName, ULONG Ordinal,
    PVOID *FunctionAddress, ULONG Flags, PVOID Callback) {
  LONG st = orig_LdrGetProcedureAddressForCaller(
      ModuleHandle, FunctionName, Ordinal, FunctionAddress, Flags, Callback);
  return resolve_ldr_missing_api(st, "[CPUSET] LdrGetProcedureAddressForCaller",
                                 "[LDRC-MISS]", ModuleHandle, FunctionName,
                                 FunctionAddress);
}

/* ---------------- 内存扩展 kernel32/kernelbase 导出表 (EAT) ---------------- */

static void *alloc_near_above(uintptr_t base, size_t size) {
  uintptr_t start = (base + 0x10000ULL) & ~0xFFFFULL;
  uintptr_t limit = base + 0x7F000000ULL;
  uintptr_t addr = start;

  while (addr + size <= limit) {
    MEMORY_BASIC_INFORMATION mbi;
    if (!VirtualQuery((LPCVOID)addr, &mbi, sizeof(mbi))) {
      addr += 0x10000ULL;
      continue;
    }
    if (mbi.State == MEM_FREE) {
      uintptr_t tryAddr = ((uintptr_t)mbi.BaseAddress + 0xFFFFULL) & ~0xFFFFULL;
      if (tryAddr < addr)
        tryAddr = addr;
      uintptr_t regionEnd = (uintptr_t)mbi.BaseAddress + mbi.RegionSize;
      if (tryAddr + size <= regionEnd && tryAddr + size <= limit) {
        void *p = VirtualAlloc((LPVOID)tryAddr, size, MEM_COMMIT | MEM_RESERVE,
                               PAGE_EXECUTE_READWRITE);
        if (p)
          return p;
      }
    }
    uintptr_t next = (uintptr_t)mbi.BaseAddress + mbi.RegionSize;
    next = (next + 0xFFFFULL) & ~0xFFFFULL;
    if (next <= addr)
      next = addr + 0x10000ULL;
    addr = next;
  }
  return NULL;
}

static int eat_has_name(uintptr_t base, const DWORD *names, DWORD count,
                        const char *target) {
  DWORD lo = 0, hi = count;
  while (lo < hi) {
    DWORD mid = lo + ((hi - lo) >> 1);
    const char *s = (const char *)(base + names[mid]);
    int cmp = str_cmp(s, target);
    if (cmp == 0)
      return 1;
    if (cmp < 0)
      lo = mid + 1;
    else
      hi = mid;
  }
  return 0;
}

static DWORD copy_str_rva(uintptr_t base, char **strCur, const char *src) {
  char *dst = *strCur;
  while (*src)
    *(*strCur)++ = *src++;
  *(*strCur)++ = '\0';
  return (DWORD)((uintptr_t)dst - base);
}

static void emit_eat_trampolines(uintptr_t base, uint8_t *trampPage,
                                 const EAT_ADDITION *toAdd, DWORD addCount,
                                 DWORD *stubRvas) {
  /* 写入 12 字节绝对跳转跳板（位于新导出表范围之外，避免被误判为转发器） */
  for (DWORD k = 0; k < addCount; k++) {
    uint8_t *tramp = trampPage + (size_t)k * 16;
    uint64_t target = (uint64_t)(uintptr_t)toAdd[k].fn;
    tramp[0] = 0x48; /* mov rax, imm64 */
    tramp[1] = 0xB8;
    for (int b = 0; b < 8; b++)
      tramp[2 + b] = (uint8_t)((target >> (b * 8)) & 0xFF);
    tramp[10] = 0xFF; /* jmp rax */
    tramp[11] = 0xE0;
    stubRvas[k] = (DWORD)((uintptr_t)tramp - base);
  }
  FlushInstructionCache(GetCurrentProcess(), trampPage, 0x1000);
}

static void merge_eat_names(uintptr_t base, const DWORD *origNames,
                            const WORD *origOrds, DWORD origNumNames,
                            DWORD origNumFuncs, const EAT_ADDITION *toAdd,
                            const DWORD *addNameRvas, DWORD addCount,
                            DWORD *newNames, WORD *newOrds) {
  DWORD i = 0, j = 0, outIdx = 0;
  while (i < origNumNames && j < addCount) {
    const char *origStr = (const char *)(base + origNames[i]);
    if (str_cmp(origStr, toAdd[j].name) < 0) {
      newNames[outIdx] = origNames[i];
      newOrds[outIdx] = origOrds[i];
      i++;
    } else {
      newNames[outIdx] = addNameRvas[j];
      newOrds[outIdx] = (WORD)(origNumFuncs + j);
      j++;
    }
    outIdx++;
  }
  while (i < origNumNames) {
    newNames[outIdx] = origNames[i];
    newOrds[outIdx] = origOrds[i];
    i++;
    outIdx++;
  }
  while (j < addCount) {
    newNames[outIdx] = addNameRvas[j];
    newOrds[outIdx] = (WORD)(origNumFuncs + j);
    j++;
    outIdx++;
  }
}

static void patch_module_eat(HMODULE hMod, const char *modTag) {
  if (!hMod) {
    lx_log_line_str("[EAT] NULL handle for ", modTag);
    return;
  }

  IMAGE_NT_HEADERS *nt = pe_get_nt_headers(hMod);
  if (!nt) {
    lx_log_line_str("[EAT] bad PE header for ", modTag);
    return;
  }

  IMAGE_DATA_DIRECTORY *expDir =
      &nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_EXPORT];
  if (!expDir->VirtualAddress || !expDir->Size) {
    lx_log_line_str("[EAT] empty export dir for ", modTag);
    return;
  }

  uintptr_t base = (uintptr_t)hMod;
  DWORD oldExpVA = expDir->VirtualAddress;
  DWORD oldExpSize = expDir->Size;
  IMAGE_EXPORT_DIRECTORY *origExp = (IMAGE_EXPORT_DIRECTORY *)(base + oldExpVA);
  DWORD origNumFuncs = origExp->NumberOfFunctions;
  DWORD origNumNames = origExp->NumberOfNames;
  const DWORD *origFuncs = (const DWORD *)(base + origExp->AddressOfFunctions);
  const DWORD *origNames = (const DWORD *)(base + origExp->AddressOfNames);
  const WORD *origOrds = (const WORD *)(base + origExp->AddressOfNameOrdinals);

  /* 1. 筛选出当前模块尚未导出的条目（保持有序） */
  EAT_ADDITION toAdd[CPUSET_EXPORT_COUNT];
  DWORD addCount = 0;
  for (size_t i = 0; i < CPUSET_EXPORT_COUNT; i++) {
    if (!eat_has_name(base, origNames, origNumNames,
                      g_cpuset_exports[i].name)) {
      toAdd[addCount++] = g_cpuset_exports[i];
    }
  }
  if (addCount == 0) {
    lx_log_line_str("[EAT] already present in ", modTag);
    return;
  }

  /* 2. 计算所需空间（含原转发字符串副本与新导出名） */
  DWORD totalFuncs = origNumFuncs + addCount;
  DWORD totalNames = origNumNames + addCount;
  size_t strBytes = 0;
  if (origExp->Name)
    strBytes += str_len((const char *)(base + origExp->Name)) + 1;
  for (DWORD i = 0; i < origNumFuncs; i++) {
    DWORD rva = origFuncs[i];
    if (rva >= oldExpVA && rva < oldExpVA + oldExpSize)
      strBytes += str_len((const char *)(base + rva)) + 1;
  }
  for (DWORD i = 0; i < addCount; i++)
    strBytes += str_len(toAdd[i].name) + 1;

  size_t off = (sizeof(IMAGE_EXPORT_DIRECTORY) + 7) & ~((size_t)7);
  size_t funcsOff = off;
  off += (size_t)totalFuncs * sizeof(DWORD);
  size_t namesOff = off;
  off += (size_t)totalNames * sizeof(DWORD);
  size_t ordsOff = off;
  off += ((size_t)totalNames * sizeof(WORD) + 3) & ~((size_t)3);
  size_t strOff = off;
  size_t expBytes = strOff + strBytes + 64;
  size_t totalAlloc = (0x1000 + expBytes + 0xFFF) & ~((size_t)0xFFF);

  /* 3. 在模块上方 2GB 内分配：前 4KB 放跳板代码，后面放新导出表 */
  uint8_t *buf = (uint8_t *)alloc_near_above(base, totalAlloc);
  if (!buf) {
    lx_log_line_kv("[EAT] alloc_near_above FAILED", (uint64_t)base, totalAlloc, 0);
    return;
  }

  DWORD stubRvas[CPUSET_EXPORT_COUNT];
  emit_eat_trampolines(base, buf, toAdd, addCount, stubRvas);

  /* 4. 构造新导出表并按字典序归并 */
  uint8_t *expBuf = buf + 0x1000;
  IMAGE_EXPORT_DIRECTORY *newExp = (IMAGE_EXPORT_DIRECTORY *)expBuf;
  DWORD *newFuncs = (DWORD *)(expBuf + funcsOff);
  DWORD *newNames = (DWORD *)(expBuf + namesOff);
  WORD *newOrds = (WORD *)(expBuf + ordsOff);
  char *strCur = (char *)(expBuf + strOff);

  *newExp = *origExp;
  newExp->NumberOfFunctions = totalFuncs;
  newExp->NumberOfNames = totalNames;
  newExp->AddressOfFunctions = (DWORD)((uintptr_t)newFuncs - base);
  newExp->AddressOfNames = (DWORD)((uintptr_t)newNames - base);
  newExp->AddressOfNameOrdinals = (DWORD)((uintptr_t)newOrds - base);

  if (origExp->Name) {
    newExp->Name =
        copy_str_rva(base, &strCur, (const char *)(base + origExp->Name));
  }

  /* 复制原函数表，同时将原转发字符串搬入新导出表区间以保持转发判定有效 */
  for (DWORD i = 0; i < origNumFuncs; i++) {
    DWORD rva = origFuncs[i];
    if (rva >= oldExpVA && rva < oldExpVA + oldExpSize)
      newFuncs[i] = copy_str_rva(base, &strCur, (const char *)(base + rva));
    else
      newFuncs[i] = rva;
  }
  for (DWORD k = 0; k < addCount; k++)
    newFuncs[origNumFuncs + k] = stubRvas[k];

  DWORD addNameRvas[CPUSET_EXPORT_COUNT];
  for (DWORD k = 0; k < addCount; k++)
    addNameRvas[k] = copy_str_rva(base, &strCur, toAdd[k].name);

  merge_eat_names(base, origNames, origOrds, origNumNames, origNumFuncs, toAdd,
                  addNameRvas, addCount, newNames, newOrds);

  /* 5. 收紧页权限并切换 PE 导出目录 */
  DWORD newExpVA = (DWORD)((uintptr_t)expBuf - base);
  DWORD newExpSize = (DWORD)((uintptr_t)strCur - (uintptr_t)expBuf);

  DWORD dummyProt = 0;
  VirtualProtect(buf, 0x1000, PAGE_EXECUTE_READ, &dummyProt);
  VirtualProtect(expBuf, totalAlloc - 0x1000, PAGE_READONLY, &dummyProt);

  DWORD oldProt = 0;
  if (VirtualProtect(expDir, sizeof(IMAGE_DATA_DIRECTORY), PAGE_READWRITE,
                     &oldProt)) {
    expDir->VirtualAddress = newExpVA;
    expDir->Size = newExpSize;
    VirtualProtect(expDir, sizeof(IMAGE_DATA_DIRECTORY), oldProt, &oldProt);
    lx_log_line_str("[EAT] extended ", modTag);
    lx_log_line_kv("[EAT] details", addCount, newExpVA, newExpSize);
  } else {
    lx_log_line_kv("[EAT] VirtualProtect PE header FAILED", GetLastError(), 0, 0);
  }
}

void cpuset_create_hooks(HMODULE hKernelBase, HMODULE hKernel32) {
  g_hKernelBase = hKernelBase;
  g_hKernel32 = hKernel32;

  MH_CreateHookApi(L"kernelbase.dll", "GetProcAddress", &hook_GetProcAddress_kb,
                   (LPVOID *)&orig_GetProcAddress_kb);
  MH_CreateHookApi(L"kernel32.dll", "GetProcAddress", &hook_GetProcAddress_k32,
                   (LPVOID *)&orig_GetProcAddress_k32);
  MH_CreateHookApi(L"ntdll.dll", "LdrGetProcedureAddress",
                   &hook_LdrGetProcedureAddress,
                   (LPVOID *)&orig_LdrGetProcedureAddress);
  MH_CreateHookApi(L"ntdll.dll", "LdrGetProcedureAddressForCaller",
                   &hook_LdrGetProcedureAddressForCaller,
                   (LPVOID *)&orig_LdrGetProcedureAddressForCaller);
}

void cpuset_patch_eats(void) {
  patch_module_eat(g_hKernelBase, "kernelbase.dll");
  patch_module_eat(g_hKernel32, "kernel32.dll");
}
