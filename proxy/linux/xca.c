#include "xca.h"
#include "log.h"
#include "util.h"

#include "MinHook.h"

#ifndef STATUS_SUCCESS
#define STATUS_SUCCESS ((LONG)0x00000000L)
#endif
#ifndef STATUS_BAD_COMPRESSION_BUFFER
#define STATUS_BAD_COMPRESSION_BUFFER ((LONG)0xC0000242L)
#endif
#ifndef STATUS_UNSUPPORTED_COMPRESSION
#define STATUS_UNSUPPORTED_COMPRESSION ((LONG)0xC000025FL)
#endif
#ifndef COMPRESSION_FORMAT_XPRESS_HUFF
#define COMPRESSION_FORMAT_XPRESS_HUFF 0x0004
#endif

typedef LONG(WINAPI *PFN_RtlGetCompressionWorkSpaceSize)(USHORT, PULONG,
                                                         PULONG);
typedef LONG(WINAPI *PFN_RtlDecompressBuffer)(USHORT, PUCHAR, ULONG, PUCHAR,
                                              ULONG, PULONG);
typedef LONG(WINAPI *PFN_RtlDecompressBufferEx)(USHORT, PUCHAR, ULONG, PUCHAR,
                                                ULONG, PULONG, PVOID);
typedef LONG(WINAPI *PFN_RtlDecompressBufferEx2)(USHORT, PUCHAR, ULONG, PUCHAR,
                                                 ULONG, ULONG, PULONG, PVOID);

typedef struct _MY_DELAYLOAD_DESC {
  DWORD Attributes;
  DWORD DllNameRVA;
  DWORD ModuleHandleRVA;
  DWORD ImportAddressTableRVA;
  DWORD ImportNameTableRVA;
  DWORD BoundImportAddressTableRVA;
  DWORD UnloadInformationTableRVA;
  DWORD TimeDateStamp;
} MY_DELAYLOAD_DESC;

static PFN_RtlGetCompressionWorkSpaceSize orig_RtlGetCompressionWorkSpaceSize =
    NULL;
static PFN_RtlDecompressBuffer orig_RtlDecompressBuffer = NULL;
static PFN_RtlDecompressBufferEx orig_RtlDecompressBufferEx = NULL;
static PFN_RtlDecompressBufferEx2 orig_RtlDecompressBufferEx2 = NULL;

/* ---------------- MS-XCA 2.2.4 XPRESS-Huffman 解压 ---------------- */

static inline uint32_t read_u16_safe(const uint8_t *in, size_t *pos,
                                     size_t end) {
  uint32_t v = 0;
  if (*pos + 2 <= end) {
    v = (uint32_t)in[*pos] | ((uint32_t)in[*pos + 1] << 8);
    *pos += 2;
  } else if (*pos < end) {
    v = (uint32_t)in[*pos];
    *pos += 1;
  }
  return v;
}

static inline void consume_bits(const uint8_t *in, size_t *pos, size_t end,
                                uint32_t *next_bits, int *extra_bits, int n) {
  *next_bits <<= n;
  *extra_bits -= n;
  if (*extra_bits < 0) {
    uint32_t w = read_u16_safe(in, pos, end);
    *next_bits |= w << (-(*extra_bits));
    *extra_bits += 16;
  }
}

static int build_huff_table(const uint8_t *in, size_t *in_pos, size_t in_size,
                            uint16_t *table) {
  if (*in_pos + 256 > in_size)
    return 0;

  uint8_t lens[512];
  for (int i = 0; i < 256; i++) {
    lens[2 * i] = in[*in_pos + i] & 0x0F;
    lens[2 * i + 1] = in[*in_pos + i] >> 4;
  }
  *in_pos += 256;

  uint32_t pos = 0;
  for (int bits = 1; bits <= 15; bits++) {
    for (int sym = 0; sym < 512; sym++) {
      if (lens[sym] == bits) {
        uint32_t count = 1u << (15 - bits);
        if (pos + count > 32768)
          return 0;
        uint16_t entry = (uint16_t)((sym << 4) | bits);
        for (uint32_t k = 0; k < count; k++)
          table[pos++] = entry;
      }
    }
  }
  return pos == 32768;
}

static int is_eof_symbol(const uint8_t *in, size_t in_pos, size_t in_size,
                         uint32_t next_bits) {
  if (next_bits != 0)
    return 0;
  if (in_pos >= in_size)
    return 1;
  if (in_size - in_pos > 2)
    return 0;
  for (size_t k = in_pos; k < in_size; k++) {
    if (in[k] != 0)
      return 0;
  }
  return 1;
}

static int decode_match_len(uint32_t sym, const uint8_t *in, size_t *in_pos,
                            size_t in_size, uint32_t *out_len) {
  uint32_t mlen = sym & 0x0F;
  if (mlen == 15) {
    if (*in_pos >= in_size)
      return 0;
    uint32_t extra = in[(*in_pos)++];
    if (extra < 255) {
      mlen = 15 + extra;
    } else {
      if (*in_pos + 2 > in_size)
        return 0;
      uint32_t w = (uint32_t)in[*in_pos] | ((uint32_t)in[*in_pos + 1] << 8);
      *in_pos += 2;
      if (w == 0) {
        if (*in_pos + 4 > in_size)
          return 0;
        w = (uint32_t)in[*in_pos] | ((uint32_t)in[*in_pos + 1] << 8) |
            ((uint32_t)in[*in_pos + 2] << 16) |
            ((uint32_t)in[*in_pos + 3] << 24);
        *in_pos += 4;
      }
      mlen = w;
    }
  }
  *out_len = mlen + 3;
  return 1;
}

static LONG xpress_huff_decompress(uint8_t *out, size_t out_size,
                                   const uint8_t *in, size_t in_size,
                                   size_t chunk_sz, ULONG *final_size,
                                   void *workspace) {
  if (!out || !in)
    return STATUS_BAD_COMPRESSION_BUFFER;
  if (in_size == 0) {
    if (final_size)
      *final_size = 0;
    return STATUS_SUCCESS;
  }
  if (chunk_sz == 0)
    chunk_sz = 65536;

  uint16_t *table = (uint16_t *)workspace;
  int alloc_table = 0;
  if (!table) {
    table = (uint16_t *)VirtualAlloc(NULL, 32768 * sizeof(uint16_t),
                                     MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    if (!table)
      return STATUS_BAD_COMPRESSION_BUFFER;
    alloc_table = 1;
  }

  LONG status = STATUS_SUCCESS;
  size_t in_pos = 0;
  size_t out_pos = 0;
  int done = 0;

  while (!done && out_pos < out_size && in_pos < in_size) {
    if (!build_huff_table(in, &in_pos, in_size, table)) {
      status = STATUS_BAD_COMPRESSION_BUFFER;
      goto cleanup;
    }

    uint32_t w0 = read_u16_safe(in, &in_pos, in_size);
    uint32_t w1 = read_u16_safe(in, &in_pos, in_size);
    uint32_t next_bits = (w0 << 16) | w1;
    int extra_bits = 16;

    size_t block_end = out_pos + chunk_sz;
    if (block_end > out_size)
      block_end = out_size;

    while (out_pos < block_end) {
      uint16_t entry = table[next_bits >> 17];
      uint32_t sym = entry >> 4;
      int blen = entry & 0x0F;
      consume_bits(in, &in_pos, in_size, &next_bits, &extra_bits, blen);

      if (sym < 256) {
        out[out_pos++] = (uint8_t)sym;
        continue;
      }

      if (sym == 256 && (is_eof_symbol(in, in_pos, in_size, next_bits) ||
                         out_pos == 0 || out_pos + 3 > out_size)) {
        done = 1;
        break;
      }

      uint32_t mlen = 0;
      if (!decode_match_len(sym, in, &in_pos, in_size, &mlen)) {
        status = STATUS_BAD_COMPRESSION_BUFFER;
        goto cleanup;
      }

      int obits = (int)((sym - 256) >> 4);
      uint32_t offset = 1u << obits;
      if (obits > 0) {
        offset += (next_bits >> (32 - obits));
        consume_bits(in, &in_pos, in_size, &next_bits, &extra_bits, obits);
      }

      if (offset == 0 || offset > out_pos || mlen > out_size - out_pos) {
        status = STATUS_BAD_COMPRESSION_BUFFER;
        goto cleanup;
      }
      for (uint32_t i = 0; i < mlen; i++) {
        out[out_pos] = out[out_pos - offset];
        out_pos++;
      }
    }
  }

cleanup:
  if (alloc_table)
    VirtualFree(table, 0, MEM_RELEASE);
  if (status == STATUS_SUCCESS && final_size)
    *final_size = (ULONG)out_pos;
  return status;
}

/* ---------------- ntdll 压缩 API Hook ---------------- */

static LONG WINAPI hook_RtlGetCompressionWorkSpaceSize(
    USHORT CompressionFormatAndEngine, PULONG CompressBufferWorkSpaceSize,
    PULONG CompressFragmentWorkSpaceSize) {
  if ((CompressionFormatAndEngine & 0x00FF) == COMPRESSION_FORMAT_XPRESS_HUFF) {
    if (CompressBufferWorkSpaceSize)
      *CompressBufferWorkSpaceSize = 0x20000;
    if (CompressFragmentWorkSpaceSize)
      *CompressFragmentWorkSpaceSize = 0x20000;
    return STATUS_SUCCESS;
  }
  if (orig_RtlGetCompressionWorkSpaceSize) {
    return orig_RtlGetCompressionWorkSpaceSize(CompressionFormatAndEngine,
                                               CompressBufferWorkSpaceSize,
                                               CompressFragmentWorkSpaceSize);
  }
  return STATUS_UNSUPPORTED_COMPRESSION;
}

static LONG WINAPI hook_RtlDecompressBuffer(USHORT CompressionFormat,
                                            PUCHAR UncompressedBuffer,
                                            ULONG UncompressedBufferSize,
                                            PUCHAR CompressedBuffer,
                                            ULONG CompressedBufferSize,
                                            PULONG FinalUncompressedSize) {
  if ((CompressionFormat & 0x00FF) == COMPRESSION_FORMAT_XPRESS_HUFF) {
    LONG st = xpress_huff_decompress(UncompressedBuffer, UncompressedBufferSize,
                                     CompressedBuffer, CompressedBufferSize,
                                     65536, FinalUncompressedSize, NULL);
    lx_log_line_kv("[XCA] RtlDecompressBuffer", CompressedBufferSize,
                FinalUncompressedSize ? *FinalUncompressedSize : 0,
                (uint32_t)st);
    return st;
  }
  if (orig_RtlDecompressBuffer) {
    return orig_RtlDecompressBuffer(
        CompressionFormat, UncompressedBuffer, UncompressedBufferSize,
        CompressedBuffer, CompressedBufferSize, FinalUncompressedSize);
  }
  return STATUS_UNSUPPORTED_COMPRESSION;
}

static LONG WINAPI hook_RtlDecompressBufferEx(
    USHORT CompressionFormat, PUCHAR UncompressedBuffer,
    ULONG UncompressedBufferSize, PUCHAR CompressedBuffer,
    ULONG CompressedBufferSize, PULONG FinalUncompressedSize, PVOID WorkSpace) {
  if ((CompressionFormat & 0x00FF) == COMPRESSION_FORMAT_XPRESS_HUFF) {
    LONG st = xpress_huff_decompress(UncompressedBuffer, UncompressedBufferSize,
                                     CompressedBuffer, CompressedBufferSize,
                                     65536, FinalUncompressedSize, WorkSpace);
    lx_log_line_kv("[XCA] RtlDecompressBufferEx", CompressedBufferSize,
                FinalUncompressedSize ? *FinalUncompressedSize : 0,
                (uint32_t)st);
    return st;
  }
  if (orig_RtlDecompressBufferEx) {
    return orig_RtlDecompressBufferEx(CompressionFormat, UncompressedBuffer,
                                      UncompressedBufferSize, CompressedBuffer,
                                      CompressedBufferSize,
                                      FinalUncompressedSize, WorkSpace);
  }
  if (orig_RtlDecompressBuffer) {
    return orig_RtlDecompressBuffer(
        CompressionFormat, UncompressedBuffer, UncompressedBufferSize,
        CompressedBuffer, CompressedBufferSize, FinalUncompressedSize);
  }
  return STATUS_UNSUPPORTED_COMPRESSION;
}

static LONG WINAPI hook_RtlDecompressBufferEx2(
    USHORT CompressionFormat, PUCHAR UncompressedBuffer,
    ULONG UncompressedBufferSize, PUCHAR CompressedBuffer,
    ULONG CompressedBufferSize, ULONG UncompressedChunkSize,
    PULONG FinalUncompressedSize, PVOID WorkSpace) {
  if ((CompressionFormat & 0x00FF) == COMPRESSION_FORMAT_XPRESS_HUFF) {
    LONG st = xpress_huff_decompress(
        UncompressedBuffer, UncompressedBufferSize, CompressedBuffer,
        CompressedBufferSize,
        UncompressedChunkSize ? UncompressedChunkSize : 65536,
        FinalUncompressedSize, WorkSpace);
    lx_log_line_kv("[XCA] RtlDecompressBufferEx2", CompressedBufferSize,
                FinalUncompressedSize ? *FinalUncompressedSize : 0,
                (uint32_t)st);
    return st;
  }
  if (orig_RtlDecompressBufferEx2) {
    return orig_RtlDecompressBufferEx2(
        CompressionFormat, UncompressedBuffer, UncompressedBufferSize,
        CompressedBuffer, CompressedBufferSize, UncompressedChunkSize,
        FinalUncompressedSize, WorkSpace);
  }
  if (orig_RtlDecompressBuffer) {
    return orig_RtlDecompressBuffer(
        CompressionFormat, UncompressedBuffer, UncompressedBufferSize,
        CompressedBuffer, CompressedBufferSize, FinalUncompressedSize);
  }
  return STATUS_UNSUPPORTED_COMPRESSION;
}

/* ---------------- 改写 cabinet.dll 的 IAT / 延迟导入表 ---------------- */

static void *lookup_xca_replacement(const char *funcName) {
  if (str_eq(funcName, "RtlGetCompressionWorkSpaceSize"))
    return (void *)&hook_RtlGetCompressionWorkSpaceSize;
  if (str_eq(funcName, "RtlDecompressBuffer"))
    return (void *)&hook_RtlDecompressBuffer;
  if (str_eq(funcName, "RtlDecompressBufferEx"))
    return (void *)&hook_RtlDecompressBufferEx;
  if (str_eq(funcName, "RtlDecompressBufferEx2"))
    return (void *)&hook_RtlDecompressBufferEx2;
  return NULL;
}

static void patch_thunk_pair(uintptr_t base, IMAGE_THUNK_DATA *origThunk,
                             IMAGE_THUNK_DATA *iatThunk) {
  if (!origThunk || !iatThunk)
    return;
  for (; origThunk->u1.AddressOfData; origThunk++, iatThunk++) {
    if (IMAGE_SNAP_BY_ORDINAL(origThunk->u1.Ordinal))
      continue;
    IMAGE_IMPORT_BY_NAME *imp =
        (IMAGE_IMPORT_BY_NAME *)(base + origThunk->u1.AddressOfData);
    void *rep = lookup_xca_replacement((const char *)imp->Name);
    if (!rep)
      continue;

    DWORD oldProt = 0;
    if (VirtualProtect(&iatThunk->u1.Function, sizeof(void *), PAGE_READWRITE,
                       &oldProt)) {
      iatThunk->u1.Function = (ULONG_PTR)rep;
      VirtualProtect(&iatThunk->u1.Function, sizeof(void *), oldProt, &oldProt);
      lx_log_line_str("[IAT] patched cabinet.dll -> ", (const char *)imp->Name);
    }
  }
}

void xca_create_hooks(void) {
  MH_CreateHookApi(L"ntdll.dll", "RtlGetCompressionWorkSpaceSize",
                   &hook_RtlGetCompressionWorkSpaceSize,
                   (LPVOID *)&orig_RtlGetCompressionWorkSpaceSize);
  MH_CreateHookApi(L"ntdll.dll", "RtlDecompressBuffer",
                   &hook_RtlDecompressBuffer,
                   (LPVOID *)&orig_RtlDecompressBuffer);
  MH_CreateHookApi(L"ntdll.dll", "RtlDecompressBufferEx",
                   &hook_RtlDecompressBufferEx,
                   (LPVOID *)&orig_RtlDecompressBufferEx);
  MH_CreateHookApi(L"ntdll.dll", "RtlDecompressBufferEx2",
                   &hook_RtlDecompressBufferEx2,
                   (LPVOID *)&orig_RtlDecompressBufferEx2);
}

void xca_patch_cabinet_iat(void) {
  HMODULE hCab = LoadLibraryW(L"cabinet.dll");
  if (!hCab) {
    lx_log_line_kv("[IAT] LoadLibraryW(cabinet.dll) failed", GetLastError(), 0, 0);
    return;
  }

  IMAGE_NT_HEADERS *nt = pe_get_nt_headers(hCab);
  if (!nt)
    return;
  uintptr_t base = (uintptr_t)hCab;

  /* 1. 普通导入表 */
  IMAGE_DATA_DIRECTORY *impDir =
      &nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
  if (impDir->VirtualAddress && impDir->Size) {
    IMAGE_IMPORT_DESCRIPTOR *desc =
        (IMAGE_IMPORT_DESCRIPTOR *)(base + impDir->VirtualAddress);
    for (; desc->Name; desc++) {
      IMAGE_THUNK_DATA *origThunk =
          desc->OriginalFirstThunk
              ? (IMAGE_THUNK_DATA *)(base + desc->OriginalFirstThunk)
              : (IMAGE_THUNK_DATA *)(base + desc->FirstThunk);
      IMAGE_THUNK_DATA *iatThunk =
          (IMAGE_THUNK_DATA *)(base + desc->FirstThunk);
      patch_thunk_pair(base, origThunk, iatThunk);
    }
  }

  /* 2. 延迟导入表 */
  IMAGE_DATA_DIRECTORY *dlyDir =
      &nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_DELAY_IMPORT];
  if (dlyDir->VirtualAddress && dlyDir->Size) {
    MY_DELAYLOAD_DESC *desc =
        (MY_DELAYLOAD_DESC *)(base + dlyDir->VirtualAddress);
    for (; desc->DllNameRVA; desc++) {
      if (!(desc->Attributes & 1))
        continue; /* 只处理现代 RVA 格式 */
      IMAGE_THUNK_DATA *origThunk =
          (IMAGE_THUNK_DATA *)(base + desc->ImportNameTableRVA);
      IMAGE_THUNK_DATA *iatThunk =
          (IMAGE_THUNK_DATA *)(base + desc->ImportAddressTableRVA);
      patch_thunk_pair(base, origThunk, iatThunk);
    }
  }
}
