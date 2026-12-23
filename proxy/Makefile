ifeq ($(origin CC),default)
CC := x86_64-w64-mingw32-gcc
endif

TARGET   := dinput8.dll
DEF      := dinput8.def
OBJDIR   := build

VERSION  := $(shell cat ../VERSION 2>/dev/null || echo 0.8.0-linux)
COMMIT   := $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)
REV      := $(shell git rev-list --count HEAD 2>/dev/null || echo 0)

BUILD_DEFS := \
	-DBF1BOT_PATCH_REV=$(REV) \
	-DBF1BOT_GIT_COMMIT='"$(COMMIT)"' \
	-DBF1BOT_PRODUCT_VERSION='"$(VERSION)-linux"'

LX_SRCS := \
	linux/linux_compat.c \
	linux/util.c \
	linux/log.c \
	linux/xca.c \
	linux/cpuset.c \
	linux/datapath.c \
	linux/compat.c

MH_SRCS := \
	minhook/src/buffer.c \
	minhook/src/hook.c \
	minhook/src/trampoline.c \
	minhook/src/hde/hde64.c

PROXY_OBJ := $(OBJDIR)/proxy.o
ASM_OBJ   := $(OBJDIR)/repair.o
LX_OBJS   := $(patsubst %.c,$(OBJDIR)/%.o,$(LX_SRCS))
MH_OBJS   := $(patsubst %.c,$(OBJDIR)/%.o,$(MH_SRCS))
OBJS      := $(PROXY_OBJ) $(ASM_OBJ) $(LX_OBJS) $(MH_OBJS)
DEPS      := $(PROXY_OBJ:.o=.d) $(LX_OBJS:.o=.d) $(MH_OBJS:.o=.d)

BASE_CFLAGS := -O2 -Ilinux -Iminhook/include -MMD -MP
PROXY_CFLAGS := $(BASE_CFLAGS) -Wall -Wextra -Wno-cast-function-type $(BUILD_DEFS)
LX_CFLAGS    := $(BASE_CFLAGS) -Wall -Wextra
MH_CFLAGS    := $(BASE_CFLAGS) -Wall
LDFLAGS      := -shared -s -static -static-libgcc -mcrtdll=ucrtbase

.PHONY: all clean

all: $(TARGET)

$(TARGET): $(OBJS) $(DEF)
	$(CC) $(LDFLAGS) -o $@ $(OBJS) $(DEF)

$(PROXY_OBJ): proxy.c
	@mkdir -p $(dir $@)
	$(CC) $(PROXY_CFLAGS) -c $< -o $@

$(ASM_OBJ): repair.S
	@mkdir -p $(dir $@)
	$(CC) -c $< -o $@

$(OBJDIR)/linux/%.o: linux/%.c
	@mkdir -p $(dir $@)
	$(CC) $(LX_CFLAGS) -c $< -o $@

$(OBJDIR)/minhook/%.o: minhook/%.c
	@mkdir -p $(dir $@)
	$(CC) $(MH_CFLAGS) -c $< -o $@

clean:
	rm -rf $(OBJDIR) $(TARGET)

-include $(DEPS)
