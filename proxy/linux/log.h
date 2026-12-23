#ifndef BF1_LOG_H
#define BF1_LOG_H

#define WIN32_LEAN_AND_MEAN
#include <stddef.h>
#include <stdint.h>
#include <windows.h>

/* 无锁、无 CRT 栈缓冲日志构造器 */
typedef struct LogBuf {
  char *start;
  char *cur;
  char *end;
} LogBuf;

void lx_log_open(HINSTANCE hSelf);
void lx_log_write(const char *buf, size_t len);

void log_buf_init(LogBuf *b, char *storage, size_t cap);
void log_buf_str(LogBuf *b, const char *s);
void log_buf_str_n(LogBuf *b, const char *s, size_t len);
void log_buf_wstr(LogBuf *b, const WCHAR *s);
void log_buf_hex(LogBuf *b, uint64_t v);
void log_buf_flush(LogBuf *b);

void lx_log_line_kv(const char *tag, uint64_t a, uint64_t b, uint64_t c);
void lx_log_line_str(const char *tag, const char *s);
void lx_log_line_wstr(const char *tag, const WCHAR *s);

#endif /* BF1_LOG_H */
