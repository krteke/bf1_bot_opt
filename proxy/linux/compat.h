#ifndef BF1_COMPAT_H
#define BF1_COMPAT_H

#define WIN32_LEAN_AND_MEAN
#include <stddef.h>
#include <windows.h>

/* 注册签名重定向、证书 OU 补齐、Sleep 延展与 MessageBox 拦截 Hook */
void compat_create_hooks(void);

/* 记录 dinput8_misaka.dll 的内存地址区间，返回镜像大小（失败返回 0） */
size_t compat_set_mod_range(HMODULE hMod);

#endif /* BF1_COMPAT_H */
