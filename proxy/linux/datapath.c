#include "datapath.h"
#include "log.h"
#include "util.h"

#include "MinHook.h"

typedef BOOL(WINAPI *PFN_CreateProcessW)(LPCWSTR, LPWSTR, LPSECURITY_ATTRIBUTES,
                                         LPSECURITY_ATTRIBUTES, BOOL, DWORD,
                                         LPVOID, LPCWSTR, LPSTARTUPINFOW,
                                         LPPROCESS_INFORMATION);
typedef BOOL(WINAPI *PFN_CreateProcessA)(LPCSTR, LPSTR, LPSECURITY_ATTRIBUTES,
                                         LPSECURITY_ATTRIBUTES, BOOL, DWORD,
                                         LPVOID, LPCSTR, LPSTARTUPINFOA,
                                         LPPROCESS_INFORMATION);

static PFN_CreateProcessW orig_CreateProcessW_kb = NULL;
static PFN_CreateProcessW orig_CreateProcessW_k32 = NULL;
static PFN_CreateProcessA orig_CreateProcessA_kb = NULL;
static PFN_CreateProcessA orig_CreateProcessA_k32 = NULL;

static WCHAR g_parentDataPathW[1024];
static char g_parentDataPathA[1024];

void datapath_init(void) {
  const WCHAR *cmd = GetCommandLineW();
  g_parentDataPathW[0] = L'\0';
  g_parentDataPathA[0] = '\0';
  if (!cmd)
    return;

  lx_log_line_wstr("[INIT] cmd=", cmd);

  const WCHAR *p = cmd;
  const WCHAR *tokStart = NULL;
  size_t tokLen = 0;
  size_t capW = sizeof(g_parentDataPathW) / sizeof(g_parentDataPathW[0]);

  while (wcs_next_token(&p, &tokStart, &tokLen)) {
    if (wcs_token_eq_i(tokStart, tokLen, L"-dataPath")) {
      const WCHAR *valStart = NULL;
      size_t valLen = 0;
      if (!wcs_next_token(&p, &valStart, &valLen))
        break;
      const WCHAR prefix[] = L"-dataPath ";
      size_t preLen = wcs_len(prefix);
      if (preLen + valLen < capW) {
        size_t out = 0;
        for (size_t k = 0; k < preLen; k++)
          g_parentDataPathW[out++] = prefix[k];
        for (size_t k = 0; k < valLen; k++)
          g_parentDataPathW[out++] = valStart[k];
        g_parentDataPathW[out] = L'\0';
      }
      break;
    }

    if (wcs_token_starts_i(tokStart, tokLen, L"-dataPath=") && tokLen > 10) {
      if (tokLen < capW) {
        for (size_t k = 0; k < tokLen; k++)
          g_parentDataPathW[k] = tokStart[k];
        g_parentDataPathW[tokLen] = L'\0';
      }
      break;
    }
  }

  if (!g_parentDataPathW[0])
    return;

  int n = WideCharToMultiByte(CP_ACP, 0, g_parentDataPathW, -1,
                              g_parentDataPathA, (int)sizeof(g_parentDataPathA),
                              NULL, NULL);
  if (n <= 0) {
    size_t i = 0;
    while (g_parentDataPathW[i] && i + 1 < sizeof(g_parentDataPathA)) {
      WCHAR c = g_parentDataPathW[i];
      g_parentDataPathA[i] = (c < 0x80) ? (char)c : '?';
      i++;
    }
    g_parentDataPathA[i] = '\0';
  }
  lx_log_line_wstr("[INIT] captured ", g_parentDataPathW);
}

static int is_bf1_target_w(LPCWSTR app, LPCWSTR cmd) {
  if (app && (wcs_contains_i(app, L"bf1_no_drm.exe") ||
              wcs_contains_i(app, L"bf1.exe")))
    return 1;
  if (cmd && (wcs_contains_i(cmd, L"bf1_no_drm.exe") ||
              wcs_contains_i(cmd, L"bf1.exe") ||
              wcs_has_switch_i(cmd, L"-server", NULL)))
    return 1;
  return 0;
}

static int is_bf1_target_a(LPCSTR app, LPCSTR cmd) {
  if (app && (str_contains_i(app, "bf1_no_drm.exe") ||
              str_contains_i(app, "bf1.exe")))
    return 1;
  if (cmd && (str_contains_i(cmd, "bf1_no_drm.exe") ||
              str_contains_i(cmd, "bf1.exe") ||
              str_has_switch_i(cmd, "-server", NULL)))
    return 1;
  return 0;
}

static void build_injected_cmd_w(LPCWSTR app, LPCWSTR cmd, WCHAR *out,
                                 size_t cap) {
  size_t pos = 0;
  if (cmd && cmd[0]) {
    for (size_t i = 0; cmd[i] && pos + 1 < cap; i++)
      out[pos++] = cmd[i];
  } else if (app && app[0]) {
    if (pos + 1 < cap)
      out[pos++] = L'"';
    for (size_t i = 0; app[i] && pos + 1 < cap; i++)
      out[pos++] = app[i];
    if (pos + 1 < cap)
      out[pos++] = L'"';
  }

  if (pos > 0 && pos + 1 < cap)
    out[pos++] = L' ';
  for (size_t i = 0; g_parentDataPathW[i] && pos + 1 < cap; i++)
    out[pos++] = g_parentDataPathW[i];
  out[pos] = L'\0';
}

static void build_injected_cmd_a(LPCSTR app, LPCSTR cmd, char *out,
                                 size_t cap) {
  size_t pos = 0;
  if (cmd && cmd[0]) {
    for (size_t i = 0; cmd[i] && pos + 1 < cap; i++)
      out[pos++] = cmd[i];
  } else if (app && app[0]) {
    if (pos + 1 < cap)
      out[pos++] = '"';
    for (size_t i = 0; app[i] && pos + 1 < cap; i++)
      out[pos++] = app[i];
    if (pos + 1 < cap)
      out[pos++] = '"';
  }

  if (pos > 0 && pos + 1 < cap)
    out[pos++] = ' ';
  for (size_t i = 0; g_parentDataPathA[i] && pos + 1 < cap; i++)
    out[pos++] = g_parentDataPathA[i];
  out[pos] = '\0';
}

static BOOL WINAPI hook_CreateProcessW_common(
    PFN_CreateProcessW origFn, const char *tag, LPCWSTR lpApplicationName,
    LPWSTR lpCommandLine, LPSECURITY_ATTRIBUTES lpProcessAttributes,
    LPSECURITY_ATTRIBUTES lpThreadAttributes, BOOL bInheritHandles,
    DWORD dwCreationFlags, LPVOID lpEnvironment, LPCWSTR lpCurrentDirectory,
    LPSTARTUPINFOW lpStartupInfo, LPPROCESS_INFORMATION lpProcessInformation) {
  if (is_bf1_target_w(lpApplicationName, lpCommandLine)) {
    char storage[512];
    LogBuf lb;
    log_buf_init(&lb, storage, sizeof(storage));

    if (g_parentDataPathW[0] &&
        !wcs_has_switch_i(lpCommandLine, L"-dataPath", L"-dataPath=")) {
      WCHAR newCmd[4096];
      build_injected_cmd_w(lpApplicationName, lpCommandLine, newCmd,
                           sizeof(newCmd) / sizeof(newCmd[0]));

      log_buf_str(&lb, tag);
      log_buf_str(&lb, " inject cmd=");
      log_buf_wstr(&lb, newCmd);
      log_buf_flush(&lb);

      return origFn(lpApplicationName, newCmd, lpProcessAttributes,
                    lpThreadAttributes, bInheritHandles, dwCreationFlags,
                    lpEnvironment, lpCurrentDirectory, lpStartupInfo,
                    lpProcessInformation);
    }

    log_buf_str(&lb, tag);
    log_buf_str(&lb, " passthrough app=");
    log_buf_wstr(&lb, lpApplicationName ? lpApplicationName : L"");
    log_buf_str(&lb, " cmd=");
    log_buf_wstr(&lb, lpCommandLine ? lpCommandLine : L"");
    log_buf_flush(&lb);
  }

  return origFn(lpApplicationName, lpCommandLine, lpProcessAttributes,
                lpThreadAttributes, bInheritHandles, dwCreationFlags,
                lpEnvironment, lpCurrentDirectory, lpStartupInfo,
                lpProcessInformation);
}

static BOOL WINAPI hook_CreateProcessW_kb(
    LPCWSTR lpApplicationName, LPWSTR lpCommandLine,
    LPSECURITY_ATTRIBUTES lpProcessAttributes,
    LPSECURITY_ATTRIBUTES lpThreadAttributes, BOOL bInheritHandles,
    DWORD dwCreationFlags, LPVOID lpEnvironment, LPCWSTR lpCurrentDirectory,
    LPSTARTUPINFOW lpStartupInfo, LPPROCESS_INFORMATION lpProcessInformation) {
  return hook_CreateProcessW_common(
      orig_CreateProcessW_kb, "[CPW-kb]", lpApplicationName, lpCommandLine,
      lpProcessAttributes, lpThreadAttributes, bInheritHandles, dwCreationFlags,
      lpEnvironment, lpCurrentDirectory, lpStartupInfo, lpProcessInformation);
}

static BOOL WINAPI hook_CreateProcessW_k32(
    LPCWSTR lpApplicationName, LPWSTR lpCommandLine,
    LPSECURITY_ATTRIBUTES lpProcessAttributes,
    LPSECURITY_ATTRIBUTES lpThreadAttributes, BOOL bInheritHandles,
    DWORD dwCreationFlags, LPVOID lpEnvironment, LPCWSTR lpCurrentDirectory,
    LPSTARTUPINFOW lpStartupInfo, LPPROCESS_INFORMATION lpProcessInformation) {
  return hook_CreateProcessW_common(
      orig_CreateProcessW_k32, "[CPW-k32]", lpApplicationName, lpCommandLine,
      lpProcessAttributes, lpThreadAttributes, bInheritHandles, dwCreationFlags,
      lpEnvironment, lpCurrentDirectory, lpStartupInfo, lpProcessInformation);
}

static BOOL WINAPI hook_CreateProcessA_common(
    PFN_CreateProcessA origFn, const char *tag, LPCSTR lpApplicationName,
    LPSTR lpCommandLine, LPSECURITY_ATTRIBUTES lpProcessAttributes,
    LPSECURITY_ATTRIBUTES lpThreadAttributes, BOOL bInheritHandles,
    DWORD dwCreationFlags, LPVOID lpEnvironment, LPCSTR lpCurrentDirectory,
    LPSTARTUPINFOA lpStartupInfo, LPPROCESS_INFORMATION lpProcessInformation) {
  if (is_bf1_target_a(lpApplicationName, lpCommandLine)) {
    char storage[512];
    LogBuf lb;
    log_buf_init(&lb, storage, sizeof(storage));

    if (g_parentDataPathA[0] &&
        !str_has_switch_i(lpCommandLine, "-dataPath", "-dataPath=")) {
      char newCmd[4096];
      build_injected_cmd_a(lpApplicationName, lpCommandLine, newCmd,
                           sizeof(newCmd));

      log_buf_str(&lb, tag);
      log_buf_str(&lb, " inject cmd=");
      log_buf_str(&lb, newCmd);
      log_buf_flush(&lb);

      return origFn(lpApplicationName, newCmd, lpProcessAttributes,
                    lpThreadAttributes, bInheritHandles, dwCreationFlags,
                    lpEnvironment, lpCurrentDirectory, lpStartupInfo,
                    lpProcessInformation);
    }

    log_buf_str(&lb, tag);
    log_buf_str(&lb, " passthrough app=");
    log_buf_str(&lb, lpApplicationName ? lpApplicationName : "");
    log_buf_str(&lb, " cmd=");
    log_buf_str(&lb, lpCommandLine ? lpCommandLine : "");
    log_buf_flush(&lb);
  }

  return origFn(lpApplicationName, lpCommandLine, lpProcessAttributes,
                lpThreadAttributes, bInheritHandles, dwCreationFlags,
                lpEnvironment, lpCurrentDirectory, lpStartupInfo,
                lpProcessInformation);
}

static BOOL WINAPI hook_CreateProcessA_kb(
    LPCSTR lpApplicationName, LPSTR lpCommandLine,
    LPSECURITY_ATTRIBUTES lpProcessAttributes,
    LPSECURITY_ATTRIBUTES lpThreadAttributes, BOOL bInheritHandles,
    DWORD dwCreationFlags, LPVOID lpEnvironment, LPCSTR lpCurrentDirectory,
    LPSTARTUPINFOA lpStartupInfo, LPPROCESS_INFORMATION lpProcessInformation) {
  return hook_CreateProcessA_common(
      orig_CreateProcessA_kb, "[CPA-kb]", lpApplicationName, lpCommandLine,
      lpProcessAttributes, lpThreadAttributes, bInheritHandles, dwCreationFlags,
      lpEnvironment, lpCurrentDirectory, lpStartupInfo, lpProcessInformation);
}

static BOOL WINAPI hook_CreateProcessA_k32(
    LPCSTR lpApplicationName, LPSTR lpCommandLine,
    LPSECURITY_ATTRIBUTES lpProcessAttributes,
    LPSECURITY_ATTRIBUTES lpThreadAttributes, BOOL bInheritHandles,
    DWORD dwCreationFlags, LPVOID lpEnvironment, LPCSTR lpCurrentDirectory,
    LPSTARTUPINFOA lpStartupInfo, LPPROCESS_INFORMATION lpProcessInformation) {
  return hook_CreateProcessA_common(
      orig_CreateProcessA_k32, "[CPA-k32]", lpApplicationName, lpCommandLine,
      lpProcessAttributes, lpThreadAttributes, bInheritHandles, dwCreationFlags,
      lpEnvironment, lpCurrentDirectory, lpStartupInfo, lpProcessInformation);
}

void datapath_create_hooks(void) {
  MH_CreateHookApi(L"kernelbase.dll", "CreateProcessW", &hook_CreateProcessW_kb,
                   (LPVOID *)&orig_CreateProcessW_kb);
  MH_CreateHookApi(L"kernel32.dll", "CreateProcessW", &hook_CreateProcessW_k32,
                   (LPVOID *)&orig_CreateProcessW_k32);
  MH_CreateHookApi(L"kernelbase.dll", "CreateProcessA", &hook_CreateProcessA_kb,
                   (LPVOID *)&orig_CreateProcessA_kb);
  MH_CreateHookApi(L"kernel32.dll", "CreateProcessA", &hook_CreateProcessA_k32,
                   (LPVOID *)&orig_CreateProcessA_k32);
}

void datapath_log_init_status(void) {
  lx_log_line_kv("[INIT] v4-cp hooks done",
              (uint64_t)(uintptr_t)orig_CreateProcessW_kb,
              (uint64_t)(uintptr_t)orig_CreateProcessW_k32,
              (uint64_t)(uintptr_t)orig_CreateProcessA_kb);
}
