#ifndef BF1_LINUX_COMPAT_H
#define BF1_LINUX_COMPAT_H

#define WIN32_LEAN_AND_MEAN
#include <stddef.h>
#include <windows.h>

/* Install all Linux/Proton compatibility hooks (XCA/cabinet IAT, CpuSet EAT+GPA,
   WinVerifyTrust/Cert OU/Sleep/MessageBox, and CreateProcess -dataPath).
   Must be called once during DLL_PROCESS_ATTACH before loading the MSK DLL. */
void linux_compat_install(HINSTANCE hSelf);

/* Record the loaded MSK DLL address range for Sleep stretching & MsgBox filtering. */
size_t linux_compat_set_mod(HMODULE hMod);

/* Case-insensitive command-line token/switch check (handles quotes). */
int linux_compat_has_switch_w(const WCHAR *cmd, const WCHAR *sw,
                              const WCHAR *swEq);

#endif /* BF1_LINUX_COMPAT_H */
