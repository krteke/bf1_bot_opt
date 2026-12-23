#include "log.h"
#include "util.h"

static HANDLE g_logFile = INVALID_HANDLE_VALUE;

void lx_log_open(HINSTANCE hSelf) {
  int isServer = wcs_has_switch_i(GetCommandLineW(), L"-server", NULL);
  const WCHAR *name = isServer ? L"bf1_proxy_server.log" : L"bf1_proxy.log";

  WCHAR path[MAX_PATH];
  if (build_sibling_path(hSelf, name, path, MAX_PATH)) {
    g_logFile = CreateFileW(
        path, FILE_APPEND_DATA,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
        OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
  }
  lx_log_line_kv("=== linux compat attach ===", GetCurrentProcessId(),
                 (uint64_t)isServer, 0);
}

void lx_log_write(const char *buf, size_t len) {
  if (g_logFile != INVALID_HANDLE_VALUE && len > 0) {
    DWORD written = 0;
    WriteFile(g_logFile, buf, (DWORD)len, &written, NULL);
  }
}

void log_buf_init(LogBuf *b, char *storage, size_t cap) {
  b->start = storage;
  b->cur = storage;
  b->end = (cap >= 2) ? (storage + cap - 2) : storage;
}

void log_buf_str(LogBuf *b, const char *s) {
  while (s && *s && b->cur < b->end)
    *b->cur++ = *s++;
}

void log_buf_str_n(LogBuf *b, const char *s, size_t len) {
  for (size_t i = 0; s && i < len && b->cur < b->end; i++) {
    char c = s[i];
    if (!c)
      break;
    *b->cur++ = (c >= 0x20 && c < 0x7F) ? c : '?';
  }
}

void log_buf_wstr(LogBuf *b, const WCHAR *s) {
  while (s && *s && b->cur < b->end) {
    WCHAR c = *s++;
    *b->cur++ = (c >= 0x20 && c < 0x7F) ? (char)c : '?';
  }
}

void log_buf_hex(LogBuf *b, uint64_t v) {
  static const char hex[] = "0123456789abcdef";
  log_buf_str(b, "0x");

  char tmp[16];
  int n = 0;
  if (v == 0) {
    tmp[n++] = '0';
  } else {
    while (v) {
      tmp[n++] = hex[v & 0xF];
      v >>= 4;
    }
  }
  while (n > 0 && b->cur < b->end)
    *b->cur++ = tmp[--n];
}

void log_buf_flush(LogBuf *b) {
  *b->cur++ = '\r';
  *b->cur++ = '\n';
  lx_log_write(b->start, (size_t)(b->cur - b->start));
}

void lx_log_line_kv(const char *tag, uint64_t a, uint64_t b, uint64_t c) {
  char storage[256];
  LogBuf lb;
  log_buf_init(&lb, storage, sizeof(storage));
  log_buf_str(&lb, tag);
  log_buf_str(&lb, " a=");
  log_buf_hex(&lb, a);
  log_buf_str(&lb, " b=");
  log_buf_hex(&lb, b);
  log_buf_str(&lb, " c=");
  log_buf_hex(&lb, c);
  log_buf_flush(&lb);
}

void lx_log_line_str(const char *tag, const char *s) {
  char storage[256];
  LogBuf lb;
  log_buf_init(&lb, storage, sizeof(storage));
  log_buf_str(&lb, tag);
  log_buf_str(&lb, s);
  log_buf_flush(&lb);
}

void lx_log_line_wstr(const char *tag, const WCHAR *s) {
  char storage[512];
  LogBuf lb;
  log_buf_init(&lb, storage, sizeof(storage));
  log_buf_str(&lb, tag);
  log_buf_wstr(&lb, s);
  log_buf_flush(&lb);
}
