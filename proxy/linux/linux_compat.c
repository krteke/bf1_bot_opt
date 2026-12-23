#include "linux_compat.h"
#include "compat.h"
#include "cpuset.h"
#include "datapath.h"
#include "log.h"
#include "util.h"
#include "xca.h"

#include "MinHook.h"

static volatile LONG g_lx_installed = 0;

void linux_compat_install(HINSTANCE hSelf) {
  if (InterlockedCompareExchange(&g_lx_installed, 1, 0) != 0)
    return;

  lx_log_open(hSelf);
  datapath_init();

  LoadLibraryW(L"wintrust.dll");
  LoadLibraryW(L"crypt32.dll");
  LoadLibraryW(L"user32.dll");
  HMODULE hKernel32 = GetModuleHandleW(L"kernel32.dll");
  HMODULE hKernelBase = GetModuleHandleW(L"kernelbase.dll");

  if (MH_Initialize() != MH_OK) {
    lx_log_line_kv("[INIT] MH_Initialize FAILED", 0, 0, 0);
    return;
  }

  xca_create_hooks();
  cpuset_create_hooks(hKernelBase, hKernel32);
  compat_create_hooks();
  datapath_create_hooks();

  MH_EnableHook(MH_ALL_HOOKS);
  xca_patch_cabinet_iat();
  cpuset_patch_eats();
  datapath_log_init_status();
}

size_t linux_compat_set_mod(HMODULE hMod) {
  size_t modSize = compat_set_mod_range(hMod);
  DWORD err = hMod ? 0 : GetLastError();
  lx_log_line_kv("[INIT] load MSK mod", (uint64_t)(uintptr_t)hMod, err,
                 modSize);
  return modSize;
}

int linux_compat_has_switch_w(const WCHAR *cmd, const WCHAR *sw,
                              const WCHAR *swEq) {
  return wcs_has_switch_i(cmd, sw, swEq);
}
