#ifndef BF1_DATAPATH_H
#define BF1_DATAPATH_H

/* 从当前进程命令行提取 -dataPath 参数供子进程透传 */
void datapath_init(void);

/* 注册 CreateProcessW / CreateProcessA Hook */
void datapath_create_hooks(void);

/* 输出初始化完成日志（记录原始函数地址以便排障） */
void datapath_log_init_status(void);

#endif /* BF1_DATAPATH_H */
