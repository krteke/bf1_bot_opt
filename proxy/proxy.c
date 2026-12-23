/* Merged dinput8.dll proxy for BF1 (5161504 / bf1_no_drm.exe) + MSK Alpha v0.5 / v0.5.1 on Linux/Proton. */
#define _CRT_SECURE_NO_WARNINGS
#include <windows.h>
#include <bcrypt.h>
#include "linux/linux_compat.h"
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <math.h>
#include <wchar.h>
#include <errno.h>

typedef HRESULT (WINAPI *PFN_DirectInput8Create)(HINSTANCE, DWORD, const IID *, LPVOID *, LPUNKNOWN);
typedef void *(WINAPI *PFN_GetdfDIJoystick)(void);
typedef HRESULT (WINAPI *PFN_DllCanUnloadNow)(void);
typedef HRESULT (WINAPI *PFN_DllGetClassObject)(const IID *, const IID *, LPVOID *);
typedef HRESULT (WINAPI *PFN_DllRegisterServer)(void);
typedef HRESULT (WINAPI *PFN_DllUnregisterServer)(void);

#define PATH_CAP 32768
#define MAXPATCH 512
#ifndef BF1BOT_PRODUCT_VERSION
#define BF1BOT_PRODUCT_VERSION "unknown"
#endif

static HMODULE g_self = NULL;
static HMODULE g_msk_mod = NULL;
static HMODULE g_real = NULL;
static INIT_ONCE g_real_once = INIT_ONCE_STATIC_INIT;
static LONG g_mod_started = 0;

static WCHAR g_selfpath[PATH_CAP];
static WCHAR g_exepath[PATH_CAP];
static WCHAR g_modpath[PATH_CAP];
static WCHAR g_logpath[PATH_CAP];
static WCHAR g_namespath[PATH_CAP];
static WCHAR g_temp_log[PATH_CAP];

static HMODULE load_system_dll(const WCHAR *name) {
  HMODULE h = LoadLibraryExW(name, NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
  return h ? h : LoadLibraryW(name);
}

static bool read_exact(const void *addr, void *out, SIZE_T length) {
  SIZE_T got;
  return ReadProcessMemory(GetCurrentProcess(), addr, out, length, &got) && got == length;
}

static bool mapped_pe(HMODULE m, IMAGE_NT_HEADERS64 *nt) {
  IMAGE_DOS_HEADER dos;
  return m && read_exact(m, &dos, sizeof(dos)) && dos.e_magic == IMAGE_DOS_SIGNATURE &&
    dos.e_lfanew >= (LONG)sizeof(dos) && dos.e_lfanew <= 0x10000 &&
    read_exact((const BYTE *)m + dos.e_lfanew, nt, sizeof(*nt)) && nt->Signature == IMAGE_NT_SIGNATURE &&
    nt->FileHeader.Machine == IMAGE_FILE_MACHINE_AMD64 &&
    nt->OptionalHeader.Magic == IMAGE_NT_OPTIONAL_HDR64_MAGIC;
}

/* ---- Logging ---- */

static SRWLOCK g_logcs = SRWLOCK_INIT;

static bool append_log(const WCHAR *path, const char *buf, DWORD length) {
  HANDLE h = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                         NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  if (h == INVALID_HANDLE_VALUE) return false;
  DWORD written = 0;
  bool ok = WriteFile(h, buf, length, &written, NULL) && written == length;
  CloseHandle(h);
  return ok;
}

static void log_write(const char *buf, DWORD length) {
  AcquireSRWLockExclusive(&g_logcs);
  DWORD attr = g_logpath[0] ? GetFileAttributesW(g_logpath) : INVALID_FILE_ATTRIBUTES;
  bool readonly = attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_READONLY);
  if ((!g_logpath[0] || readonly || !append_log(g_logpath, buf, length)) &&
      (!g_temp_log[0] || !append_log(g_temp_log, buf, length))) {
    OutputDebugStringA(buf);
  }
  ReleaseSRWLockExclusive(&g_logcs);
}

typedef struct { DWORD used; char text[8192]; } LogBatch;
static _Thread_local LogBatch *log_batch;

static void plog(const char *fmt, ...) {
  char buf[1280 + sizeof(BF1BOT_PRODUCT_VERSION)];
  SYSTEMTIME st;
  GetLocalTime(&st);
  int n = snprintf(buf, sizeof(buf) - 2, "[%02u:%02u:%02u.%03u pid=%lu] ",
                   st.wHour, st.wMinute, st.wSecond, st.wMilliseconds, GetCurrentProcessId());
  if (n < 0) n = 0;
  if ((size_t)n >= sizeof(buf) - 2) n = (int)(sizeof(buf) - 3);

  va_list ap;
  va_start(ap, fmt);
  int m = vsnprintf(buf + n, sizeof(buf) - (size_t)n - 2, fmt, ap);
  va_end(ap);

  size_t total;
  if (m < 0) total = (size_t)n;
  else if ((size_t)m >= sizeof(buf) - (size_t)n - 2) total = sizeof(buf) - 3;
  else total = (size_t)n + (size_t)m;
  buf[total++] = '\r';
  buf[total++] = '\n';
  buf[total] = '\0';

  if (!log_batch) {
    log_write(buf, (DWORD)total);
    return;
  }
  if (log_batch->used + total >= sizeof log_batch->text) {
    log_write(log_batch->text, log_batch->used);
    log_batch->used = 0;
  }
  memcpy(log_batch->text + log_batch->used, buf, total + 1);
  log_batch->used += (DWORD)total;
}

/* ---- Memory, page protection, and hook relay primitives ---- */

typedef uintptr_t Addr;
typedef struct { float x, y, z; } SpotVec;

typedef struct {
  BYTE *addr;
  DWORD prior;
} WritablePage;

static WritablePage g_patch_pages[2 * MAXPATCH];
static Addr repair_mod;

static bool allow_page(WritablePage *list, unsigned *n, BYTE *page, SIZE_T page_size) {
  for (unsigned i = 0; i < *n; ++i) if (list[i].addr == page) return true;
  if (*n >= 2 * MAXPATCH) return false;
  if (!VirtualProtect(page, page_size, PAGE_EXECUTE_READWRITE, &list[*n].prior)) return false;
  list[(*n)++].addr = page;
  return true;
}

static bool restore_pages(WritablePage *pages, unsigned n, SIZE_T page_size) {
  bool ok = true;
  while (n) {
    DWORD discard = 0;
    WritablePage p = pages[--n];
    if (!VirtualProtect(p.addr, page_size, p.prior, &discard)) {
      plog("restore protection failed at %p (win32=%lu)", (void *)p.addr, GetLastError());
      ok = false;
    }
  }
  return ok;
}

static LONG64 spot_enter(void) {
  LARGE_INTEGER c;
  QueryPerformanceCounter(&c);
  return c.QuadPart;
}

static bool spot_read(Addr a, void *out, SIZE_T length) {
  SIZE_T got;
  return a >= 0x10000 && ReadProcessMemory(GetCurrentProcess(), (const void *)a, out, length, &got)
         && got == length;
}

static Addr spot_ptr(Addr a) {
  Addr v = 0;
  return spot_read(a, &v, sizeof(v)) ? v : 0;
}

static bool read_game_string(Addr name, char *path, size_t capacity) {
  for (size_t pos = 0; name && pos < capacity;) {
    size_t n = 4096 - ((name + pos) & 4095);
    if (n > capacity - pos) n = capacity - pos;
    if (!spot_read(name + pos, path + pos, n)) return false;
    if (memchr(path + pos, 0, n)) return true;
    pos += n;
  }
  return false;
}

static uint32_t spot_int(Addr a) {
  uint32_t v;
  return spot_read(a, &v, sizeof(v)) ? v : UINT32_MAX;
}

static bool spot_bytes(Addr a, const void *expected, size_t n) {
  unsigned char b[32];
  return n <= sizeof(b) && spot_read(a, b, n) && !memcmp(b, expected, n);
}

static unsigned char *spot_relay(Addr base, size_t bytes) {
  SYSTEM_INFO si;
  GetSystemInfo(&si);
  const Addr gran = si.dwAllocationGranularity;
  Addr scan = (base + gran - 1) & ~(gran - 1);
  Addr end = (base <= UINTPTR_MAX - (Addr)0x70000000u) ? (base + (Addr)0x70000000u) : UINTPTR_MAX;
  MEMORY_BASIC_INFORMATION b;
  while (scan < end && VirtualQuery((void *)scan, &b, sizeof(b))) {
    if (b.State == MEM_FREE && (Addr)b.BaseAddress + b.RegionSize - scan >= bytes) {
      unsigned char *p = VirtualAlloc((void *)scan, bytes, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
      if (p) return p;
    }
    Addr next = ((Addr)b.BaseAddress + b.RegionSize + gran - 1) & ~(gran - 1);
    if (next <= scan) break;
    scan = next;
  }
  return NULL;
}

/* ---- Shared game types, helpers, and hook installer ---- */

typedef struct {
  Addr entity, seats;
  unsigned count, team;
  BYTE transform[0x38];
  SpotVec pos;
  BYTE reserved[0x24];
  char model[0xc0];
} CrewSnapshot;
_Static_assert(offsetof(CrewSnapshot, pos) == 0x50 && offsetof(CrewSnapshot, model) == 0x80,
               "native vehicle snapshot layout");

typedef BYTE (*NativeSeatEnter)(Addr, Addr, unsigned);
typedef BYTE (*NativeTeam)(Addr, Addr, unsigned, BYTE, BYTE);
typedef BYTE (*BotSpawnPermission)(Addr, Addr);

static bool playing_team(unsigned team) { return team == 1 || team == 2; }

static float distance_xz2(SpotVec a, SpotVec b) {
  float x = a.x - b.x, z = a.z - b.z;
  return x * x + z * z;
}

static Addr seat_occupant(const CrewSnapshot *v, unsigned seat) {
  Addr at = spot_ptr(v->seats + 8 * seat), player;
  return at && spot_read(at + 0xa8, &player, sizeof(player)) ? player : UINTPTR_MAX;
}

static uint32_t bot_choice_hash(uint32_t value) {
  value ^= value >> 16;
  value *= UINT32_C(0x7feb352d);
  value ^= value >> 15;
  value *= UINT32_C(0x846ca68b);
  return value ^ (value >> 16);
}

static bool is_bl9(const char *model) {
  return model && (*model == 'X' || *model == 'x') &&
         !_stricmp(model, "Xpack1/Gameplay/Vehicles/GBR_BL9/GBR_BL9");
}

typedef SHORT (WINAPI *KeyStateFn)(int);
typedef HWND (WINAPI *ForegroundFn)(void);
typedef DWORD (WINAPI *WindowProcessFn)(HWND, LPDWORD);
static KeyStateFn key_state;
static ForegroundFn foreground;
static WindowProcessFn window_process;

static void configure_seat_input(void) {
  HMODULE ui = GetModuleHandleW(L"user32.dll");
  if (!ui) return;
  key_state = (KeyStateFn)GetProcAddress(ui, "GetAsyncKeyState");
  foreground = (ForegroundFn)GetProcAddress(ui, "GetForegroundWindow");
  window_process = (WindowProcessFn)GetProcAddress(ui, "GetWindowThreadProcessId");
}

static bool seat_input_focused(void) {
  DWORD pid = 0;
  if (!key_state) configure_seat_input();
  if (foreground && window_process && key_state) window_process(foreground(), &pid);
  return pid == GetCurrentProcessId();
}

static unsigned seat_keys(Addr *active_vehicle) {
  static Addr previous_vehicle;
  static unsigned held;
  Addr vehicle = *active_vehicle;
  if (!vehicle || !seat_input_focused() || (key_state(VK_MENU) & 0x8000) ||
      (key_state(VK_CONTROL) & 0x8000) || (key_state(VK_SHIFT) & 0x8000)) vehicle = 0;
  *active_vehicle = vehicle;
  unsigned down = 0;
  if (vehicle)
    for (int i = 0; i < 8; ++i) if (key_state(VK_F1 + i) & 0x8000) down |= 1u << i;
  unsigned pressed = vehicle && vehicle == previous_vehicle ? down & ~held : 0;
  held = down;
  previous_vehicle = vehicle;
  return pressed;
}

typedef struct {
  Addr player, vehicle, seats, bot;
  unsigned from, to, team;
  ULONGLONG expires, retry_at;
} SeatRequest;

static unsigned profile_uint_setting(const WCHAR *ini, const WCHAR *section, const WCHAR *key,
                                     unsigned fallback, unsigned maximum) {
  WCHAR text[256];
  DWORD n = GetPrivateProfileStringW(section, key, L"", text, 256, ini);
  WCHAR *comment = wcspbrk(text, L";#");
  if (comment) *comment = 0;
  else if (n == 255) return fallback;
  WCHAR *start = text + wcsspn(text, L" \t");
  WCHAR *end = start + wcslen(start);
  while (end > start && (end[-1] == L' ' || end[-1] == L'\t')) --end;
  if (end - start >= 2 && (*start == L'"' || *start == L'\'') && end[-1] == *start) { ++start; --end; }
  *end = 0;
  start += wcsspn(start, L" \t");
  WCHAR *digit = start + (*start == L'+' || *start == L'-');
  if (*digit < L'0' || *digit > L'9') return fallback;
  WCHAR *tail;
  errno = 0;
  long value = wcstol(start, &tail, 10);
  if (errno == ERANGE || value < 0 || (unsigned long)value > maximum) return fallback;
  return tail[wcsspn(tail, L" \t")] ? fallback : (unsigned)value;
}

static const BYTE *scaled_hit_copy(const BYTE *hit, BYTE *local, float scale) {
  if (scale == 1) return hit;
  if (hit != local && (!hit || !read_exact(hit, local, 0xc6))) return hit;
  float amount;
  memcpy(&amount, local + 0x88, sizeof(amount));
  if (!(amount > 0) || !isfinite(amount)) return hit;
  float scaled = amount * scale;
  if (!isfinite(scaled) || scaled == amount) return hit;
  memcpy(local + 0x88, &scaled, sizeof(scaled));
  return local;
}

static char bot_names[255][24];
static unsigned name_count, name_seed;

static void add_bot_name(const char *name, unsigned *count) {
  for (unsigned i = 0; i < *count; ++i)
    if (!_stricmp(name, bot_names[i])) return;
  strcpy(bot_names[(*count)++], name);
}

static void load_bot_names(const WCHAR *path) {
  static const char *const prefix[] = {
    "Amber","Arctic","Ash","Birch","Blue","Copper","Dusk","Flint",
    "Frost","Gold","Grey","Iron","Jade","Red","Silver","Slate"
  };
  static const char *const suffix[] = {
    "Badger","Bear","Crane","Crow","Falcon","Finch","Fox","Hare",
    "Hawk","Heron","Lark","Lynx","Otter","Owl","Raven","Wolf"
  };
  unsigned count = 0;
  FILE *file = _wfopen(path, L"rb");
  if (file) {
    char line[128];
    bool first = true;
    while (count < 255 && fgets(line, sizeof line, file)) {
      char *start = line;
      if (first && !strncmp(start, "\xef\xbb\xbf", 3)) start += 3;
      first = false;
      if (!strchr(start, '\n') && !feof(file)) {
        int ch; do { ch = fgetc(file); } while (ch != EOF && ch != '\n');
        continue;
      }
      start += strspn(start, " \t");
      size_t n = strlen(start);
      while (n && strchr(" \t\r\n", start[n - 1])) start[--n] = 0;
      if (n == 0 || n > 23) continue;
      bool clean = true;
      for (size_t i = 0; i < n; i++) if ((BYTE)start[i] < 32 || start[i] == 127) clean = false;
      if (clean && MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, start, (int)n, NULL, 0))
        add_bot_name(start, &count);
    }
    fclose(file);
  }
  name_count = count;
  for (unsigned i = 0; count < 255 && i < 256; i++) {
    char fallback[24];
    unsigned slot = (name_seed + ((name_seed >> 8) | 1u) * i) & 255;
    snprintf(fallback, sizeof fallback, "%s%s", prefix[slot >> 4], suffix[slot & 15]);
    add_bot_name(fallback, &count);
  }
}

static unsigned name_slot(unsigned i, unsigned count, unsigned generation) {
  unsigned step = (name_seed >> 8) % count + 1;
  for (;;) {
    unsigned a = count, b = step;
    while (b) { unsigned r = a % b; a = b; b = r; }
    if (a == 1) break;
    ++step;
  }
  return (name_seed % count + generation % count + i * step) % count;
}

#define R2_DECL(s) extern const BYTE r2_##s[], r2_##s##_end[], r2_##s##_slots[]
#define R2_VENEER(s) r2_##s, r2_##s##_end, r2_##s##_slots
R2_DECL(p1_call);

typedef struct {
  unsigned rva, len, feature;
  const char *expect;
  const BYTE *code, *end, *slots;
  Addr fn;
  unsigned continuation[3];
  BYTE applied[12];
} GameplayHook;

static bool gameplay_install(Addr mod, unsigned mask, GameplayHook *hooks, unsigned count, const char *name) {
  for (unsigned i = 0; i < count; ++i) if (hooks[i].feature & mask)
    if (!spot_bytes(mod + hooks[i].rva, hooks[i].expect, hooks[i].len)) {
      plog("%s EXPECT failed rva=0x%X", name, hooks[i].rva);
      return false;
    }
  SYSTEM_INFO si;
  GetSystemInfo(&si);
  size_t relay_bytes = (size_t)count * 256;
  BYTE *relay = spot_relay(mod, relay_bytes);
  if (!relay) return false;
  unsigned pages = 0, n = 0;
  for (unsigned i = 0; i < count; ++i) if (hooks[i].feature & mask) {
    const BYTE *code = hooks[i].code;
    BYTE *dst = relay + 256 * i;
    size_t size = hooks[i].end - code;
    size_t index = hooks[i].slots - code;
    if (size > 256 || index > size || (size - index) % 8 || size - index > 32) goto failed;
    memcpy(dst, code, size);
    Addr slots[4] = {hooks[i].fn};
    for (unsigned j = 1; j < (size - index) / 8; ++j)
      slots[j] = mod + hooks[i].continuation[j - 1];
    memcpy(dst + index, slots, size - index);
    BYTE *at = (BYTE *)mod + hooks[i].rva;
    BYTE *patch = hooks[i].applied;
    memset(patch, 0x90, hooks[i].len);
    patch[0] = 0xe9;
    int32_t disp = (int32_t)((Addr)dst - (Addr)(at + 5));
    memcpy(patch + 1, &disp, sizeof(disp));
    Addr addr = (Addr)at, page_mask = ~((Addr)si.dwPageSize - 1);
    if (!allow_page(g_patch_pages, &pages, (BYTE *)(addr & page_mask), si.dwPageSize) ||
        !allow_page(g_patch_pages, &pages, (BYTE *)((addr + hooks[i].len - 1) & page_mask), si.dwPageSize))
      goto failed;
    ++n;
  }
  DWORD old;
  if (!VirtualProtect(relay, relay_bytes, PAGE_EXECUTE_READ, &old) ||
      !FlushInstructionCache(GetCurrentProcess(), relay, relay_bytes)) goto failed;
  repair_mod = mod;
  for (unsigned i = 0; i < count; ++i) if (hooks[i].feature & mask) {
    BYTE *at = (BYTE *)mod + hooks[i].rva;
    memcpy(at, hooks[i].applied, hooks[i].len);
    FlushInstructionCache(GetCurrentProcess(), at, hooks[i].len);
  }
  restore_pages(g_patch_pages, pages, si.dwPageSize);
  plog("%s installed=%u mask=%u", name, n, mask);
  return true;
failed:
  restore_pages(g_patch_pages, pages, si.dwPageSize);
  VirtualFree(relay, 0, MEM_RELEASE);
  return false;
}

/* ---- Paths, SHA-256 verification, and process phase ---- */

static WCHAR *last_path_sep(WCHAR *path) {
  WCHAR *bs = wcsrchr(path, L'\\');
  WCHAR *fs = wcsrchr(path, L'/');
  return (bs && fs) ? (bs > fs ? bs : fs) : (bs ? bs : fs);
}

static bool init_paths(void) {
  DWORD n = GetModuleFileNameW(g_self, g_selfpath, PATH_CAP);
  WCHAR *slash = (n && n < PATH_CAP) ? last_path_sep(g_selfpath) : NULL;
  if (!slash) return false;
  size_t len = (size_t)(slash - g_selfpath) + 1;
  if (len + sizeof(L"dinput8_misaka.dll") / sizeof(WCHAR) > PATH_CAP) return false;
  memcpy(g_modpath, g_selfpath, len * sizeof(WCHAR));
  memcpy(g_logpath, g_selfpath, len * sizeof(WCHAR));
  memcpy(g_namespath, g_selfpath, len * sizeof(WCHAR));
  wcscpy(g_modpath + len, L"bf1bot.dll");
  if (GetFileAttributesW(g_modpath) == INVALID_FILE_ATTRIBUTES) {
    WCHAR alt[PATH_CAP];
    memcpy(alt, g_selfpath, len * sizeof(WCHAR));
    wcscpy(alt + len, L"dinput8_misaka.dll");
    if (GetFileAttributesW(alt) != INVALID_FILE_ATTRIBUTES)
      wcscpy(g_modpath, alt);
  }
  wcscpy(g_namespath + len, L"bf1bot_names.txt");
  wcscpy(g_logpath + len, L"bf1bot_patch.log");

  DWORD exe_n = GetModuleFileNameW(NULL, g_exepath, PATH_CAP);
  if (!exe_n || exe_n >= PATH_CAP) g_exepath[0] = 0;

  DWORD t = GetTempPathW(PATH_CAP, g_temp_log);
  if (t && t < PATH_CAP - 48) {
    if (g_temp_log[t - 1] != L'\\') {
      g_temp_log[t++] = L'\\';
      g_temp_log[t] = 0;
    }
    swprintf(g_temp_log + t, 48, L"BF1BOT-%lu-patch.log", GetCurrentProcessId());
  } else {
    g_temp_log[0] = 0;
  }
  return true;
}

static bool file_sha256_hex(HANDLE f, char out[65]) {
  LARGE_INTEGER size;
  if (!GetFileSizeEx(f, &size) || size.QuadPart <= 0 || size.HighPart) return false;
  typedef NTSTATUS (WINAPI *HashFn)(BCRYPT_ALG_HANDLE, PUCHAR, ULONG, PUCHAR, ULONG, PUCHAR, ULONG);
  static HashFn digest;
  if (!digest) {
    HMODULE bcrypt = load_system_dll(L"bcrypt.dll");
    if (!bcrypt) return false;
    digest = (HashFn)GetProcAddress(bcrypt, "BCryptHash");
    if (!digest) return false;
  }
  HANDLE mapping = CreateFileMappingW(f, NULL, PAGE_READONLY, 0, 0, NULL);
  if (!mapping) return false;
  BYTE *bytes = MapViewOfFile(mapping, FILE_MAP_READ, 0, 0, 0);
  CloseHandle(mapping);
  if (!bytes) return false;
  BYTE hash[32];
  NTSTATUS result = digest(BCRYPT_SHA256_ALG_HANDLE, NULL, 0, bytes, size.LowPart, hash, sizeof hash);
  UnmapViewOfFile(bytes);
  if (result < 0) return false;
  static const char hex[] = "0123456789abcdef";
  for (unsigned i = 0; i < sizeof hash; ++i) {
    out[2 * i] = hex[hash[i] >> 4];
    out[2 * i + 1] = hex[hash[i] & 15];
  }
  out[64] = '\0';
  return true;
}

static bool host_matches(const char *hash) {
  HANDLE exe = CreateFileW(g_exepath, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
  if (exe == INVALID_HANDLE_VALUE) return false;
  char got[65];
  bool valid = file_sha256_hex(exe, got) && strcmp(got, hash) == 0;
  CloseHandle(exe);
  return valid;
}

static bool alpha_server, alpha_client;
enum AlphaPhase { ALPHA_REJECT, ALPHA_BOOT, ALPHA_GAME, ALPHA_SERVER };
static enum AlphaPhase alpha_phase;

static enum AlphaPhase detect_alpha_phase(void) {
  const WCHAR *cmd = GetCommandLineW();
  WCHAR flag[2];
  bool env_server = GetEnvironmentVariableW(L"BF1BOT_ALPHA_SERVER", flag, ARRAYSIZE(flag)) == 1 && flag[0] == L'1';
  bool env_client = GetEnvironmentVariableW(L"BF1BOT_ALPHA_CLIENT", flag, ARRAYSIZE(flag)) == 1 && flag[0] == L'1';
  bool has_server = cmd && linux_compat_has_switch_w(cmd, L"-server", NULL);
  bool has_client = cmd && linux_compat_has_switch_w(cmd, L"-Client.ServerIp", L"-Client.ServerIp=");
  bool has_backend = cmd && (linux_compat_has_switch_w(cmd, L"-Online.Backend", L"-Online.Backend=") ||
                             linux_compat_has_switch_w(cmd, L"-Server.OutgoingFrequency", L"-Server.OutgoingFrequency="));
  if (has_server || env_server) {
    alpha_server = true;
    alpha_client = false;
    /* MSK's initial -server process respawns with -Server.OutgoingFrequency and exits. */
    return (has_backend || env_server) ? ALPHA_SERVER : ALPHA_BOOT;
  }
  if (has_client || env_client) {
    alpha_server = false;
    alpha_client = true;
    return has_backend ? ALPHA_GAME : ALPHA_BOOT;
  }
  alpha_server = false;
  alpha_client = false;
  return has_backend ? ALPHA_GAME : ALPHA_BOOT;
}

/* ---- MSK Alpha v0.5 / v0.5.1 gameplay modules ---- */

#include "alpha5_mod.inc"
#include "vehicle_claims.inc"
#include "elite_kits.inc"
#include "loadout_rules.inc"
#include "combat_sight.inc"
#include "alpha5_player.inc"
#include "test5_loadout.inc"
#include "test5_priority.inc"
#include "test5_rules.inc"
#include "alpha5_host.inc"

static bool alpha_baseline(void) {
  WCHAR flag[2];
  return alpha_phase == ALPHA_GAME &&
    GetEnvironmentVariableW(L"BF1BOT_ALPHA_BASELINE", flag, ARRAYSIZE(flag)) == 1 && flag[0] == L'1';
}

R2_DECL(a5_horse_report);
static bool alpha5_horse_report(Addr host) {
  if (!spot_bytes(host + 0x18a687f, "\xe8\x8c\x50\x00\x00", 5) ||
      !spot_bytes(host + 0x18a0854, "\x48\x8b\x05\x05\x56\xf0\x01", 7) ||
      !spot_bytes(host + 0x15f52ac, "\x80\x78\x57\x00\x0f\x85\xcd\x00\x00\x00", 10))
    return false;
  GameplayHook report = {0x18a6837, 5, 1, "\x0f\x2e\xfe\x74\x48", R2_VENEER(a5_horse_report),
                         host + 0x37a5e60, {0x18a683c, 0x18a6884}, {0}};
  Addr previous = repair_mod;
  bool ok = gameplay_install(host, 1, &report, 1, "alpha5 horse report");
  repair_mod = previous;
  return ok;
}

static void start_alpha5(HMODULE mod) {
  WCHAR config[PATH_CAP];
  wcscpy(config, g_selfpath);
  WCHAR *cfg_slash = last_path_sep(config);
  if (cfg_slash) wcscpy(cfg_slash + 1, L"config.txt");
  WCHAR *log_slash = last_path_sep(g_logpath);
  if (log_slash) wcscpy(log_slash + 1, L"bf1bot_test5.log");
  plog("test5 AI start %s", BF1BOT_PRODUCT_VERSION);
  if (!mod || mod == g_self) {
    plog("test5 AI unavailable: mod load failed");
    return;
  }
  if (alpha_baseline()) {
    plog("test5 AI disabled: Alpha solo baseline");
    return;
  }
  IMAGE_NT_HEADERS64 nt;
  if (alpha_server) plog("Alpha server v5 stage=module_loaded");
  else plog("Alpha solo v2 stage=module_loaded");
  if (!mapped_pe(mod, &nt) || !a5_host_start((Addr)mod, (Addr)GetModuleHandleW(NULL), config))
    plog("alpha5 host failed: see component status");
}

static bool same_file(HANDLE modfile) {
  HANDLE self = CreateFileW(g_selfpath, FILE_READ_ATTRIBUTES,
                            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                            NULL, OPEN_EXISTING, 0, NULL);
  if (self == INVALID_HANDLE_VALUE) return false;
  BY_HANDLE_FILE_INFORMATION a, b;
  bool same = GetFileInformationByHandle(self, &a) && GetFileInformationByHandle(modfile, &b)
    && a.dwVolumeSerialNumber == b.dwVolumeSerialNumber
    && a.nFileIndexHigh == b.nFileIndexHigh
    && a.nFileIndexLow == b.nFileIndexLow;
  CloseHandle(self);
  return same;
}

static void init_mod(void) {
  if (InterlockedCompareExchange(&g_mod_started, 1, 0)) return;
  if (!init_paths()) {
    OutputDebugStringW(L"BF1BOT: proxy path unavailable; System32 passthrough");
    return;
  }

  HANDLE f = CreateFileW(g_modpath, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                         NULL, OPEN_EXISTING, 0, NULL);
  if (f == INVALID_HANDLE_VALUE) {
    plog("MSK DLL not found (checked bf1bot.dll / dinput8_misaka.dll); System32 passthrough");
    return;
  }
  if (same_file(f)) {
    CloseHandle(f);
    plog("MSK DLL resolves to self; skipping load");
    return;
  }

  char mod_sha[65] = "unknown";
  file_sha256_hex(f, mod_sha);
  bool is_v051_dll = strcmp(mod_sha, V051_ALPHA_DLL) == 0;
  bool is_v05_dll = !is_v051_dll && strcmp(mod_sha, V05_ALPHA_DLL) == 0;

  HMODULE m = LoadLibraryW(g_modpath);
  DWORD err = m ? 0 : GetLastError();
  CloseHandle(f);

  g_msk_mod = m;
  linux_compat_set_mod(m);

  if (!m || m == g_self) {
    plog("LoadLibraryW(MSK DLL) failed: %p win32=%lu", (void *)m, err);
    return;
  }

  if ((is_v051_dll || is_v05_dll) && host_matches(V04_ALPHA_EXE)) {
    a5m = is_v051_dll ? &a5_mod_v051 : &a5_mod_v05;
    alpha_phase = detect_alpha_phase();
    WCHAR *log_slash = last_path_sep(g_logpath);
    if (log_slash) wcscpy(log_slash + 1, L"bf1bot_test5.log");
    if (alpha_client) {
      plog("Alpha %s LAN client stage=%d", a5m->label, alpha_phase);
      plog("Alpha %s client verified", a5m->label);
    } else if (alpha_server) {
      plog("Alpha server %s stage=%s", a5m->label, alpha_phase == ALPHA_BOOT ? "bootstrap" : "server");
      plog("Alpha %s server verified", a5m->label);
    } else {
      plog("Alpha solo %s stage=%s", a5m->label, alpha_phase == ALPHA_BOOT ? "bootstrap" : "client");
      plog("Alpha %s solo verified", a5m->label);
    }
    if (alpha_phase == ALPHA_BOOT) {
      plog("Alpha bootstrap module=loaded error=%lu", err);
      return;
    }
    if (alpha_phase != ALPHA_SERVER && !alpha_baseline() &&
        !alpha5_horse_report((Addr)GetModuleHandleW(NULL)))
      plog("alpha5 horse report unavailable: client layout or installation failed");
    if (alpha_client) {
      WCHAR flag[2], config[PATH_CAP];
      wcscpy(config, g_selfpath);
      WCHAR *cfg_slash = last_path_sep(config);
      if (cfg_slash) wcscpy(cfg_slash + 1, L"config.txt");
      bool players = a5_local_controls() ||
        (GetEnvironmentVariableW(L"BF1BOT_ALPHA_PLAYER_ELITE", flag, ARRAYSIZE(flag)) == 1 && flag[0] == L'1') ||
        GetPrivateProfileIntW(L"OfflineAI", L"ElitePlayers", 1, config) == 1;
      if (players && alpha_phase != ALPHA_SERVER && !a5_player_start((Addr)GetModuleHandleW(NULL), true, false))
        plog("alpha5 player_elite stage=unavailable client layout or installation failed");
      return;
    }
    start_alpha5(m);
    return;
  }

  plog("Linux compat active; MSK DLL loaded (%p sha256=%s) without gameplay hooks (unmatched build or native host)",
       (void *)m, mod_sha);
}

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID reserved) {
  (void)reserved;
  if (reason == DLL_PROCESS_ATTACH) {
    DisableThreadLibraryCalls(hinst);
    g_self = (HMODULE)hinst;
    linux_compat_install(hinst);
    init_mod();
  } else if (reason == DLL_PROCESS_DETACH) {
    if (t5_panel) {
      t5_panel->signature = 0;
      t5_panel->unix_ms = 0;
      UnmapViewOfFile(t5_panel);
      t5_panel = NULL;
    }
    if (t5_panel_file) CloseHandle(t5_panel_file);
  }
  return TRUE;
}

/* ---- DirectInput8 export forwarding ---- */

static BOOL CALLBACK init_real(PINIT_ONCE once, PVOID arg, PVOID *context) {
  (void)once; (void)arg; (void)context;
  WCHAR path[MAX_PATH];
  UINT n = GetSystemDirectoryW(path, MAX_PATH);
  if (!n || n + sizeof(L"\\dinput8.dll") / sizeof(WCHAR) > MAX_PATH) return FALSE;
  if (path[n - 1] == L'\\') --n;
  wcscpy(path + n, L"\\dinput8.dll");
  g_real = LoadLibraryW(path);
  if (g_real == g_self) g_real = NULL;
  return g_real != NULL;
}

static HMODULE real_dinput8(void) {
  return InitOnceExecuteOnce(&g_real_once, init_real, NULL, NULL) ? g_real : NULL;
}

static FARPROC resolve_dinput8_export(const char *name) {
  if (g_msk_mod && g_msk_mod != g_self) {
    FARPROC fn = GetProcAddress(g_msk_mod, name);
    if (fn) return fn;
  }
  HMODULE r = real_dinput8();
  return r ? GetProcAddress(r, name) : NULL;
}

extern HRESULT WINAPI DirectInput8Create(HINSTANCE hinst, DWORD dwVersion, const IID *riidltf, LPVOID *ppvOut, LPUNKNOWN punkOuter);
extern void *WINAPI GetdfDIJoystick(void);
extern HRESULT WINAPI DllCanUnloadNow(void);
extern HRESULT WINAPI DllGetClassObject(const IID *rclsid, const IID *riid, LPVOID *ppv);
extern HRESULT WINAPI DllRegisterServer(void);
extern HRESULT WINAPI DllUnregisterServer(void);

HRESULT WINAPI DirectInput8Create(HINSTANCE hinst, DWORD dwVersion, const IID *riidltf, LPVOID *ppvOut, LPUNKNOWN punkOuter) {
  PFN_DirectInput8Create f = (PFN_DirectInput8Create)(void (*)(void))resolve_dinput8_export("DirectInput8Create");
  if (!f) return E_FAIL;
  return f(hinst, dwVersion, riidltf, ppvOut, punkOuter);
}
void *WINAPI GetdfDIJoystick(void) {
  PFN_GetdfDIJoystick f = (PFN_GetdfDIJoystick)(void (*)(void))resolve_dinput8_export("GetdfDIJoystick");
  return f ? f() : NULL;
}
HRESULT WINAPI DllCanUnloadNow(void) {
  PFN_DllCanUnloadNow f = (PFN_DllCanUnloadNow)resolve_dinput8_export("DllCanUnloadNow");
  return f ? f() : S_FALSE;
}
HRESULT WINAPI DllGetClassObject(const IID *rclsid, const IID *riid, LPVOID *ppv) {
  PFN_DllGetClassObject f = (PFN_DllGetClassObject)resolve_dinput8_export("DllGetClassObject");
  return f ? f(rclsid, riid, ppv) : CLASS_E_CLASSNOTAVAILABLE;
}
HRESULT WINAPI DllRegisterServer(void) {
  PFN_DllRegisterServer f = (PFN_DllRegisterServer)resolve_dinput8_export("DllRegisterServer");
  return f ? f() : S_OK;
}
HRESULT WINAPI DllUnregisterServer(void) {
  PFN_DllUnregisterServer f = (PFN_DllUnregisterServer)resolve_dinput8_export("DllUnregisterServer");
  return f ? f() : S_OK;
}
