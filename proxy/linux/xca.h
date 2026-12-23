#ifndef BF1_XCA_H
#define BF1_XCA_H

/* 注册 ntdll 压缩/解压 API Hook（需在 MH_Initialize 之后、MH_EnableHook 之前调用） */
void xca_create_hooks(void);

/* 改写 cabinet.dll 的普通导入表与延迟导入表，使其走本地 XPRESS-Huffman 实现 */
void xca_patch_cabinet_iat(void);

#endif /* BF1_XCA_H */
