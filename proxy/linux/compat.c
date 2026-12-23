#include "compat.h"
#include "log.h"
#include "util.h"

#include "MinHook.h"
#include <softpub.h>
#include <wincrypt.h>
#include <wintrust.h>

typedef LONG(WINAPI *PFN_WinVerifyTrust)(HWND, GUID *, LPVOID);
typedef DWORD(WINAPI *PFN_CertGetNameStringW)(PCCERT_CONTEXT, DWORD, DWORD,
                                              void *, LPWSTR, DWORD);
typedef void(WINAPI *PFN_Sleep)(DWORD);
typedef int(WINAPI *PFN_MessageBoxW)(HWND, LPCWSTR, LPCWSTR, UINT);
typedef int(WINAPI *PFN_MessageBoxA)(HWND, LPCSTR, LPCSTR, UINT);

static uintptr_t g_modBase = 0;
static uintptr_t g_modEnd = 0;
static volatile LONG g_stretchedSleeps = 0;

static PFN_WinVerifyTrust orig_WinVerifyTrust = NULL;
static PFN_CertGetNameStringW orig_CertGetNameStringW = NULL;
static PFN_Sleep orig_Sleep = NULL;
static PFN_MessageBoxW orig_MessageBoxW = NULL;
static PFN_MessageBoxA orig_MessageBoxA = NULL;

static int is_from_real_mod(uintptr_t caller) {
  return g_modBase && caller >= g_modBase && caller < g_modEnd;
}

static LONG WINAPI hook_WinVerifyTrust(HWND hwnd, GUID *pgActionID,
                                       LPVOID pWVTData) {
  WINTRUST_DATA *wtd = (WINTRUST_DATA *)pWVTData;
  if (wtd && wtd->dwUnionChoice == WTD_CHOICE_FILE && wtd->pFile &&
      wtd->pFile->pcwszFilePath &&
      wcs_ends_with_i(wtd->pFile->pcwszFilePath, L"bf1_no_drm.exe")) {
    const WCHAR *origPath = wtd->pFile->pcwszFilePath;
    size_t len = wcs_len(origPath);
    if (len >= 14 && len < MAX_PATH) {
      WCHAR newPath[MAX_PATH];
      size_t prefixLen = len - 14;
      for (size_t i = 0; i < prefixLen; i++)
        newPath[i] = origPath[i];
      const WCHAR rep[] = L"bf1.exe";
      for (size_t i = 0; i <= 7; i++)
        newPath[prefixLen + i] = rep[i];

      WINTRUST_FILE_INFO fileCopy = *wtd->pFile;
      fileCopy.pcwszFilePath = newPath;
      fileCopy.hFile = NULL;

      WINTRUST_DATA wtdCopy = *wtd;
      wtdCopy.pFile = &fileCopy;

      LONG res = orig_WinVerifyTrust(hwnd, pgActionID, &wtdCopy);
      wtd->hWVTStateData = wtdCopy.hWVTStateData;
      lx_log_line_kv("[WVT] redirected bf1_no_drm->bf1.exe", (uint32_t)res,
                  (uint64_t)(uintptr_t)wtd->hWVTStateData, 0);
      return res;
    }
  }

  LONG res = orig_WinVerifyTrust(hwnd, pgActionID, pWVTData);
  lx_log_line_kv("[WVT] passthrough", (uint32_t)res, 0, 0);
  return res;
}

static DWORD WINAPI hook_CertGetNameStringW(PCCERT_CONTEXT pCertContext,
                                            DWORD dwType, DWORD dwFlags,
                                            void *pvTypePara,
                                            LPWSTR pszNameString,
                                            DWORD cchNameString) {
  DWORD ret = 0;
  if (pCertContext) {
    ret = orig_CertGetNameStringW(pCertContext, dwType, dwFlags, pvTypePara,
                                  pszNameString, cchNameString);
  }

  if (dwType == CERT_NAME_ATTR_TYPE && pvTypePara &&
      str_eq((const char *)pvTypePara, szOID_ORGANIZATIONAL_UNIT_NAME)) {
    int patched = 0;
    if (ret <= 1) {
      const WCHAR *fallback =
          (dwFlags & CERT_NAME_ISSUER_FLAG) ? L"www.digicert.com" : L"DICE";
      DWORD needed = (DWORD)wcs_len(fallback) + 1;
      if (pszNameString && cchNameString > 0) {
        DWORD copyLen = (needed < cchNameString) ? needed : cchNameString;
        for (DWORD i = 0; i + 1 < copyLen; i++)
          pszNameString[i] = fallback[i];
        pszNameString[copyLen - 1] = L'\0';
      }
      ret = needed;
      patched = 1;
    }

    char storage[256];
    LogBuf lb;
    log_buf_init(&lb, storage, sizeof(storage));
    log_buf_str(&lb, "[CERT] OU flags=");
    log_buf_hex(&lb, dwFlags);
    log_buf_str(&lb, patched ? " patched=" : " orig=");
    if (pszNameString && cchNameString > 0)
      log_buf_wstr(&lb, pszNameString);
    log_buf_flush(&lb);
  }
  return ret;
}

static void WINAPI hook_Sleep(DWORD dwMilliseconds) {
  if (dwMilliseconds == 1000 && g_modBase) {
    uintptr_t caller = (uintptr_t)__builtin_return_address(0);
    if (is_from_real_mod(caller) &&
        GetModuleHandleW(L"EAWebKit64.dll") == NULL) {
      if (InterlockedIncrement(&g_stretchedSleeps) <= 15)
        dwMilliseconds = 2500;
    }
  }
  orig_Sleep(dwMilliseconds);
}

static int WINAPI hook_MessageBoxW(HWND hWnd, LPCWSTR lpText, LPCWSTR lpCaption,
                                   UINT uType) {
  uintptr_t caller = (uintptr_t)__builtin_return_address(0);
  int fromMod = is_from_real_mod(caller);

  char storage[384];
  LogBuf lb;
  log_buf_init(&lb, storage, sizeof(storage));
  log_buf_str(&lb, "[MsgBoxW] fromMod=");
  log_buf_hex(&lb, (uint64_t)fromMod);
  log_buf_str(&lb, " type=");
  log_buf_hex(&lb, uType);
  log_buf_str(&lb, " cap=");
  log_buf_wstr(&lb, lpCaption);
  log_buf_str(&lb, " txt=");
  log_buf_wstr(&lb, lpText);
  log_buf_flush(&lb);

  if (fromMod && !(uType & MB_ICONERROR))
    return IDOK;
  return orig_MessageBoxW(hWnd, lpText, lpCaption, uType);
}

static int WINAPI hook_MessageBoxA(HWND hWnd, LPCSTR lpText, LPCSTR lpCaption,
                                   UINT uType) {
  uintptr_t caller = (uintptr_t)__builtin_return_address(0);
  int fromMod = is_from_real_mod(caller);

  char storage[384];
  LogBuf lb;
  log_buf_init(&lb, storage, sizeof(storage));
  log_buf_str(&lb, "[MsgBoxA] fromMod=");
  log_buf_hex(&lb, (uint64_t)fromMod);
  log_buf_str(&lb, " type=");
  log_buf_hex(&lb, uType);
  log_buf_str(&lb, " cap=");
  log_buf_str(&lb, lpCaption);
  log_buf_str(&lb, " txt=");
  log_buf_str(&lb, lpText);
  log_buf_flush(&lb);

  if (fromMod && !(uType & MB_ICONERROR))
    return IDOK;
  return orig_MessageBoxA(hWnd, lpText, lpCaption, uType);
}

void compat_create_hooks(void) {
  MH_CreateHookApi(L"wintrust.dll", "WinVerifyTrust", &hook_WinVerifyTrust,
                   (LPVOID *)&orig_WinVerifyTrust);
  MH_CreateHookApi(L"crypt32.dll", "CertGetNameStringW",
                   &hook_CertGetNameStringW,
                   (LPVOID *)&orig_CertGetNameStringW);
  MH_CreateHookApi(L"kernel32.dll", "Sleep", &hook_Sleep,
                   (LPVOID *)&orig_Sleep);
  MH_CreateHookApi(L"user32.dll", "MessageBoxW", &hook_MessageBoxW,
                   (LPVOID *)&orig_MessageBoxW);
  MH_CreateHookApi(L"user32.dll", "MessageBoxA", &hook_MessageBoxA,
                   (LPVOID *)&orig_MessageBoxA);
}

size_t compat_set_mod_range(HMODULE hMod) {
  IMAGE_NT_HEADERS *nt = pe_get_nt_headers(hMod);
  if (!nt)
    return 0;
  g_modBase = (uintptr_t)hMod;
  g_modEnd = g_modBase + nt->OptionalHeader.SizeOfImage;
  return (size_t)(g_modEnd - g_modBase);
}
