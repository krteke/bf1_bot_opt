#include "util.h"

static WCHAR ascii_lower_w(WCHAR c) {
  return (c >= L'A' && c <= L'Z') ? (WCHAR)(c + 32) : c;
}

static char ascii_lower_a(char c) {
  return (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
}

size_t str_len(const char *s) {
  size_t n = 0;
  while (s && s[n])
    n++;
  return n;
}

size_t wcs_len(const WCHAR *s) {
  size_t n = 0;
  while (s && s[n])
    n++;
  return n;
}

int str_cmp(const char *a, const char *b) {
  const unsigned char *ua = (const unsigned char *)a;
  const unsigned char *ub = (const unsigned char *)b;
  while (*ua && *ua == *ub) {
    ua++;
    ub++;
  }
  return (int)*ua - (int)*ub;
}

int str_eq(const char *a, const char *b) {
  if (!a || !b)
    return 0;
  while (*a && *b) {
    if (*a != *b)
      return 0;
    a++;
    b++;
  }
  return *a == *b;
}

int str_eq_n(const char *buf, size_t len, const char *lit) {
  if (!buf || !lit)
    return 0;
  while (len > 0 && buf[len - 1] == '\0')
    len--;
  size_t i = 0;
  while (i < len && lit[i]) {
    if (buf[i] != lit[i])
      return 0;
    i++;
  }
  return i == len && lit[i] == '\0';
}

int str_contains_i(const char *hay, const char *needle) {
  if (!hay || !needle || !*needle)
    return 0;
  size_t nlen = str_len(needle);
  for (size_t i = 0; hay[i]; i++) {
    size_t j = 0;
    while (j < nlen && hay[i + j] &&
           ascii_lower_a(hay[i + j]) == ascii_lower_a(needle[j])) {
      j++;
    }
    if (j == nlen)
      return 1;
  }
  return 0;
}

int wcs_contains_i(const WCHAR *hay, const WCHAR *needle) {
  if (!hay || !needle || !*needle)
    return 0;
  size_t nlen = wcs_len(needle);
  for (size_t i = 0; hay[i]; i++) {
    size_t j = 0;
    while (j < nlen && hay[i + j] &&
           ascii_lower_w(hay[i + j]) == ascii_lower_w(needle[j])) {
      j++;
    }
    if (j == nlen)
      return 1;
  }
  return 0;
}

int wcs_ends_with_i(const WCHAR *str, const WCHAR *suffix) {
  size_t slen = wcs_len(str);
  size_t suflen = wcs_len(suffix);
  if (slen < suflen)
    return 0;
  for (size_t i = 0; i < suflen; i++) {
    if (ascii_lower_w(str[slen - suflen + i]) != ascii_lower_w(suffix[i]))
      return 0;
  }
  return 1;
}

int str_token_eq_i(const char *s, size_t len, const char *lit) {
  size_t i = 0;
  while (i < len && lit[i]) {
    if (ascii_lower_a(s[i]) != ascii_lower_a(lit[i]))
      return 0;
    i++;
  }
  return i == len && lit[i] == '\0';
}

int str_token_starts_i(const char *s, size_t len, const char *prefix) {
  size_t i = 0;
  while (prefix[i]) {
    if (i >= len || ascii_lower_a(s[i]) != ascii_lower_a(prefix[i]))
      return 0;
    i++;
  }
  return 1;
}

int wcs_token_eq_i(const WCHAR *s, size_t len, const WCHAR *lit) {
  size_t i = 0;
  while (i < len && lit[i]) {
    if (ascii_lower_w(s[i]) != ascii_lower_w(lit[i]))
      return 0;
    i++;
  }
  return i == len && lit[i] == L'\0';
}

int wcs_token_starts_i(const WCHAR *s, size_t len, const WCHAR *prefix) {
  size_t i = 0;
  while (prefix[i]) {
    if (i >= len || ascii_lower_w(s[i]) != ascii_lower_w(prefix[i]))
      return 0;
    i++;
  }
  return 1;
}

int str_next_token(const char **cursor, const char **tokStart, size_t *tokLen) {
  const char *p = *cursor;
  if (!p)
    return 0;
  while (*p == ' ' || *p == '\t')
    p++;
  if (!*p) {
    *cursor = p;
    return 0;
  }
  const char *start = p;
  int inQuote = 0;
  while (*p && (inQuote || (*p != ' ' && *p != '\t'))) {
    if (*p == '"')
      inQuote = !inQuote;
    p++;
  }
  *tokStart = start;
  *tokLen = (size_t)(p - start);
  *cursor = p;
  return 1;
}

int wcs_next_token(const WCHAR **cursor, const WCHAR **tokStart,
                   size_t *tokLen) {
  const WCHAR *p = *cursor;
  if (!p)
    return 0;
  while (*p == L' ' || *p == L'\t')
    p++;
  if (!*p) {
    *cursor = p;
    return 0;
  }
  const WCHAR *start = p;
  int inQuote = 0;
  while (*p && (inQuote || (*p != L' ' && *p != L'\t'))) {
    if (*p == L'"')
      inQuote = !inQuote;
    p++;
  }
  *tokStart = start;
  *tokLen = (size_t)(p - start);
  *cursor = p;
  return 1;
}

int str_has_switch_i(const char *cmd, const char *sw, const char *swEq) {
  const char *p = cmd;
  const char *start = NULL;
  size_t len = 0;
  while (str_next_token(&p, &start, &len)) {
    if (sw && str_token_eq_i(start, len, sw))
      return 1;
    if (swEq && str_token_starts_i(start, len, swEq))
      return 1;
  }
  return 0;
}

int wcs_has_switch_i(const WCHAR *cmd, const WCHAR *sw, const WCHAR *swEq) {
  const WCHAR *p = cmd;
  const WCHAR *start = NULL;
  size_t len = 0;
  while (wcs_next_token(&p, &start, &len)) {
    if (sw && wcs_token_eq_i(start, len, sw))
      return 1;
    if (swEq && wcs_token_starts_i(start, len, swEq))
      return 1;
  }
  return 0;
}

int build_sibling_path(HINSTANCE hMod, const WCHAR *filename, WCHAR *out,
                       size_t cap) {
  if (!out || cap == 0)
    return 0;
  DWORD len = GetModuleFileNameW(hMod, out, (DWORD)cap);
  if (len == 0 || len >= cap)
    return 0;

  DWORD dirLen = len;
  while (dirLen > 0 && out[dirLen - 1] != L'\\' && out[dirLen - 1] != L'/')
    dirLen--;

  size_t nameLen = wcs_len(filename);
  if (dirLen + nameLen >= cap)
    return 0;

  for (size_t i = 0; i <= nameLen; i++)
    out[dirLen + i] = filename[i];
  return 1;
}

IMAGE_NT_HEADERS *pe_get_nt_headers(HMODULE hMod) {
  if (!hMod)
    return NULL;
  uintptr_t base = (uintptr_t)hMod;
  IMAGE_DOS_HEADER *dos = (IMAGE_DOS_HEADER *)base;
  if (dos->e_magic != IMAGE_DOS_SIGNATURE)
    return NULL;
  IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + dos->e_lfanew);
  if (nt->Signature != IMAGE_NT_SIGNATURE)
    return NULL;
  return nt;
}
