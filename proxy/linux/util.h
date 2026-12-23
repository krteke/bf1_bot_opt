#ifndef BF1_UTIL_H
#define BF1_UTIL_H

#define WIN32_LEAN_AND_MEAN
#include <stddef.h>
#include <stdint.h>
#include <windows.h>

/* 无 CRT 字符串与命令行解析工具 */
size_t str_len(const char *s);
size_t wcs_len(const WCHAR *s);

int str_cmp(const char *a, const char *b);
int str_eq(const char *a, const char *b);
int str_eq_n(const char *buf, size_t len, const char *lit);

int str_contains_i(const char *hay, const char *needle);
int wcs_contains_i(const WCHAR *hay, const WCHAR *needle);
int wcs_ends_with_i(const WCHAR *str, const WCHAR *suffix);

int str_token_eq_i(const char *s, size_t len, const char *lit);
int str_token_starts_i(const char *s, size_t len, const char *prefix);
int wcs_token_eq_i(const WCHAR *s, size_t len, const WCHAR *lit);
int wcs_token_starts_i(const WCHAR *s, size_t len, const WCHAR *prefix);

/* 按空白分隔并处理双引号，返回 1 表示提取到 token，0 表示已到末尾 */
int str_next_token(const char **cursor, const char **tokStart, size_t *tokLen);
int wcs_next_token(const WCHAR **cursor, const WCHAR **tokStart, size_t *tokLen);

int str_has_switch_i(const char *cmd, const char *sw, const char *swEq);
int wcs_has_switch_i(const WCHAR *cmd, const WCHAR *sw, const WCHAR *swEq);

/* 路径与 PE 镜像辅助 */
int build_sibling_path(HINSTANCE hMod, const WCHAR *filename, WCHAR *out,
                       size_t cap);
IMAGE_NT_HEADERS *pe_get_nt_headers(HMODULE hMod);

#endif /* BF1_UTIL_H */
