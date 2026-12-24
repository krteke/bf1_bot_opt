//! Minimal Win32 / NT / PE declarations for x86_64-windows-gnu DLL under Proton.
//! Imports ONLY kernel32.dll statically; all other system DLLs are resolved dynamically.

pub const BOOL = i32;
pub const BYTE = u8;
pub const WORD = u16;
pub const DWORD = u32;
pub const LONG = i32;
pub const ULONG = u32;
pub const USHORT = u16;
pub const UINT = u32;
pub const SHORT = i16;
pub const HRESULT = i32;
pub const NTSTATUS = i32;
pub const WCHAR = u16;
pub const SIZE_T = usize;
pub const ULONG_PTR = usize;
pub const LONGLONG = i64;
pub const ULONGLONG = u64;

pub const HANDLE = *anyopaque;
pub const HMODULE = *anyopaque;
pub const HINSTANCE = *anyopaque;
pub const HWND = *anyopaque;
pub const LPVOID = *anyopaque;
pub const LPCVOID = *const anyopaque;
pub const FARPROC = *const anyopaque;

pub const TRUE: BOOL = 1;
pub const FALSE: BOOL = 0;

pub const INVALID_HANDLE_VALUE: HANDLE = @ptrFromInt(std.math.maxInt(usize));
pub const INVALID_FILE_ATTRIBUTES: DWORD = 0xFFFFFFFF;

pub const DLL_PROCESS_ATTACH: DWORD = 1;
pub const DLL_PROCESS_DETACH: DWORD = 0;

pub const GENERIC_READ: DWORD = 0x80000000;
pub const GENERIC_WRITE: DWORD = 0x40000000;
pub const FILE_APPEND_DATA: DWORD = 0x00000004;
pub const FILE_READ_ATTRIBUTES: DWORD = 0x00000080;

pub const FILE_SHARE_READ: DWORD = 0x00000001;
pub const FILE_SHARE_WRITE: DWORD = 0x00000002;
pub const FILE_SHARE_DELETE: DWORD = 0x00000004;

pub const CREATE_ALWAYS: DWORD = 2;
pub const OPEN_EXISTING: DWORD = 3;
pub const OPEN_ALWAYS: DWORD = 4;

pub const FILE_ATTRIBUTE_READONLY: DWORD = 0x00000001;
pub const FILE_ATTRIBUTE_NORMAL: DWORD = 0x00000080;
pub const FILE_BEGIN: DWORD = 0;
pub const MOVEFILE_REPLACE_EXISTING: DWORD = 0x00000001;

pub const PAGE_NOACCESS: DWORD = 0x01;
pub const PAGE_READONLY: DWORD = 0x02;
pub const PAGE_READWRITE: DWORD = 0x04;
pub const PAGE_WRITECOPY: DWORD = 0x08;
pub const PAGE_EXECUTE_READ: DWORD = 0x20;
pub const PAGE_EXECUTE_READWRITE: DWORD = 0x40;
pub const PAGE_EXECUTE_WRITECOPY: DWORD = 0x80;
pub const PAGE_GUARD: DWORD = 0x100;

pub const MEM_COMMIT: DWORD = 0x1000;
pub const MEM_RESERVE: DWORD = 0x2000;
pub const MEM_RELEASE: DWORD = 0x8000;
pub const MEM_FREE: DWORD = 0x10000;

pub const FILE_MAP_WRITE: DWORD = 0x0002;
pub const FILE_MAP_READ: DWORD = 0x0004;

pub const LOAD_LIBRARY_SEARCH_SYSTEM32: DWORD = 0x00000800;

pub const CP_ACP: UINT = 0;
pub const CP_UTF8: UINT = 65001;
pub const MB_ERR_INVALID_CHARS: DWORD = 0x00000008;

pub const ERROR_SUCCESS: DWORD = 0;
pub const ERROR_FILE_NOT_FOUND: DWORD = 2;
pub const ERROR_PATH_NOT_FOUND: DWORD = 3;
pub const STATUS_SUCCESS: LONG = 0;
pub const STATUS_BAD_COMPRESSION_BUFFER: LONG = @bitCast(@as(u32, 0xC0000242));
pub const STATUS_UNSUPPORTED_COMPRESSION: LONG = @bitCast(@as(u32, 0xC000025F));
pub const COMPRESSION_FORMAT_XPRESS_HUFF: USHORT = 0x0004;

pub const E_FAIL: HRESULT = @bitCast(@as(u32, 0x80004005));
pub const S_OK: HRESULT = 0;
pub const S_FALSE: HRESULT = 1;
pub const CLASS_E_CLASSNOTAVAILABLE: HRESULT = @bitCast(@as(u32, 0x80040111));

pub const MB_ICONERROR: UINT = 0x00000010;
pub const IDOK: i32 = 1;

pub const VK_SHIFT: i32 = 0x10;
pub const VK_CONTROL: i32 = 0x11;
pub const VK_MENU: i32 = 0x12;
pub const VK_F1: i32 = 0x70;
pub const VK_F9: i32 = 0x78;
pub const VK_F10: i32 = 0x79;

pub const MAX_PATH: usize = 260;

pub const IMAGE_DOS_SIGNATURE: WORD = 0x5A4D;
pub const IMAGE_NT_SIGNATURE: DWORD = 0x00004550;
pub const IMAGE_FILE_MACHINE_AMD64: WORD = 0x8664;
pub const IMAGE_NT_OPTIONAL_HDR64_MAGIC: WORD = 0x020B;
pub const IMAGE_DIRECTORY_ENTRY_EXPORT: usize = 0;
pub const IMAGE_DIRECTORY_ENTRY_IMPORT: usize = 1;
pub const IMAGE_DIRECTORY_ENTRY_DELAY_IMPORT: usize = 13;

pub const WTD_CHOICE_FILE: DWORD = 1;
pub const CERT_NAME_ATTR_TYPE: DWORD = 5;
pub const CERT_NAME_ISSUER_FLAG: DWORD = 0x1;

pub const SRWLOCK = extern struct {
    ptr: ?*anyopaque = null,
};

pub const INIT_ONCE = extern struct {
    ptr: ?*anyopaque = null,
};

pub const FILETIME = extern struct {
    dwLowDateTime: DWORD = 0,
    dwHighDateTime: DWORD = 0,
};

pub const SYSTEMTIME = extern struct {
    wYear: WORD = 0,
    wMonth: WORD = 0,
    wDayOfWeek: WORD = 0,
    wDay: WORD = 0,
    wHour: WORD = 0,
    wMinute: WORD = 0,
    wSecond: WORD = 0,
    wMilliseconds: WORD = 0,
};

pub const SYSTEM_INFO = extern struct {
    dwOemId: DWORD = 0,
    dwPageSize: DWORD = 0,
    lpMinimumApplicationAddress: ?*anyopaque = null,
    lpMaximumApplicationAddress: ?*anyopaque = null,
    dwActiveProcessorMask: ULONG_PTR = 0,
    dwNumberOfProcessors: DWORD = 0,
    dwProcessorType: DWORD = 0,
    dwAllocationGranularity: DWORD = 0,
    wProcessorLevel: WORD = 0,
    wProcessorRevision: WORD = 0,
};

pub const MEMORY_BASIC_INFORMATION = extern struct {
    BaseAddress: ?*anyopaque = null,
    AllocationBase: ?*anyopaque = null,
    AllocationProtect: DWORD = 0,
    PartitionId: WORD = 0,
    _pad0: WORD = 0,
    RegionSize: SIZE_T = 0,
    State: DWORD = 0,
    Protect: DWORD = 0,
    Type: DWORD = 0,
    _pad1: DWORD = 0,
};

pub const WIN32_FILE_ATTRIBUTE_DATA = extern struct {
    dwFileAttributes: DWORD = 0,
    ftCreationTime: FILETIME = .{},
    ftLastAccessTime: FILETIME = .{},
    ftLastWriteTime: FILETIME = .{},
    nFileSizeHigh: DWORD = 0,
    nFileSizeLow: DWORD = 0,
};

pub const BY_HANDLE_FILE_INFORMATION = extern struct {
    dwFileAttributes: DWORD = 0,
    ftCreationTime: FILETIME = .{},
    ftLastAccessTime: FILETIME = .{},
    ftLastWriteTime: FILETIME = .{},
    dwVolumeSerialNumber: DWORD = 0,
    nFileSizeHigh: DWORD = 0,
    nFileSizeLow: DWORD = 0,
    nNumberOfLinks: DWORD = 0,
    nFileIndexHigh: DWORD = 0,
    nFileIndexLow: DWORD = 0,
};

pub const GUID = extern struct {
    Data1: DWORD,
    Data2: WORD,
    Data3: WORD,
    Data4: [8]BYTE,
};

pub const ANSI_STRING = extern struct {
    Length: USHORT,
    MaximumLength: USHORT,
    Buffer: ?[*]u8,
};

pub const WINTRUST_FILE_INFO = extern struct {
    cbStruct: DWORD,
    pcwszFilePath: ?[*:0]const WCHAR,
    hFile: ?HANDLE,
    pgKnownSubject: ?*GUID,
};

pub const WINTRUST_DATA = extern struct {
    cbStruct: DWORD,
    pPolicyCallbackData: ?*anyopaque,
    pSIPClientData: ?*anyopaque,
    dwUIChoice: DWORD,
    fdwRevocationChecks: DWORD,
    dwUnionChoice: DWORD,
    pFile: ?*WINTRUST_FILE_INFO,
    dwStateAction: DWORD,
    hWVTStateData: ?HANDLE,
    pwszURLReference: ?[*:0]WCHAR,
    dwProvFlags: DWORD,
    dwUIContext: DWORD,
    pSignatureSettings: ?*anyopaque,
};

pub const IMAGE_DOS_HEADER = extern struct {
    e_magic: WORD,
    e_cblp: WORD,
    e_cp: WORD,
    e_crlc: WORD,
    e_cparhdr: WORD,
    e_minalloc: WORD,
    e_maxalloc: WORD,
    e_ss: WORD,
    e_sp: WORD,
    e_csum: WORD,
    e_ip: WORD,
    e_cs: WORD,
    e_lfarlc: WORD,
    e_ovno: WORD,
    e_res: [4]WORD,
    e_oemid: WORD,
    e_oeminfo: WORD,
    e_res2: [10]WORD,
    e_lfanew: LONG,
};

pub const IMAGE_FILE_HEADER = extern struct {
    Machine: WORD,
    NumberOfSections: WORD,
    TimeDateStamp: DWORD,
    PointerToSymbolTable: DWORD,
    NumberOfSymbols: DWORD,
    SizeOfOptionalHeader: WORD,
    Characteristics: WORD,
};

pub const IMAGE_DATA_DIRECTORY = extern struct {
    VirtualAddress: DWORD,
    Size: DWORD,
};

pub const IMAGE_OPTIONAL_HEADER64 = extern struct {
    Magic: WORD,
    MajorLinkerVersion: BYTE,
    MinorLinkerVersion: BYTE,
    SizeOfCode: DWORD,
    SizeOfInitializedData: DWORD,
    SizeOfUninitializedData: DWORD,
    AddressOfEntryPoint: DWORD,
    BaseOfCode: DWORD,
    ImageBase: u64,
    SectionAlignment: DWORD,
    FileAlignment: DWORD,
    MajorOperatingSystemVersion: WORD,
    MinorOperatingSystemVersion: WORD,
    MajorImageVersion: WORD,
    MinorImageVersion: WORD,
    MajorSubsystemVersion: WORD,
    MinorSubsystemVersion: WORD,
    Win32VersionValue: DWORD,
    SizeOfImage: DWORD,
    SizeOfHeaders: DWORD,
    CheckSum: DWORD,
    Subsystem: WORD,
    DllCharacteristics: WORD,
    SizeOfStackReserve: u64,
    SizeOfStackCommit: u64,
    SizeOfHeapReserve: u64,
    SizeOfHeapCommit: u64,
    LoaderFlags: DWORD,
    NumberOfRvaAndSizes: DWORD,
    DataDirectory: [16]IMAGE_DATA_DIRECTORY,
};

pub const IMAGE_NT_HEADERS64 = extern struct {
    Signature: DWORD,
    FileHeader: IMAGE_FILE_HEADER,
    OptionalHeader: IMAGE_OPTIONAL_HEADER64,
};

pub const IMAGE_EXPORT_DIRECTORY = extern struct {
    Characteristics: DWORD,
    TimeDateStamp: DWORD,
    MajorVersion: WORD,
    MinorVersion: WORD,
    Name: DWORD,
    Base: DWORD,
    NumberOfFunctions: DWORD,
    NumberOfNames: DWORD,
    AddressOfFunctions: DWORD,
    AddressOfNames: DWORD,
    AddressOfNameOrdinals: DWORD,
};

pub const IMAGE_IMPORT_DESCRIPTOR = extern struct {
    OriginalFirstThunk: DWORD,
    TimeDateStamp: DWORD,
    ForwarderChain: DWORD,
    Name: DWORD,
    FirstThunk: DWORD,
};

pub const IMAGE_DELAYLOAD_DESCRIPTOR = extern struct {
    Attributes: DWORD,
    DllNameRVA: DWORD,
    ModuleHandleRVA: DWORD,
    ImportAddressTableRVA: DWORD,
    ImportNameTableRVA: DWORD,
    BoundImportAddressTableRVA: DWORD,
    UnloadInformationTableRVA: DWORD,
    TimeDateStamp: DWORD,
};

pub const IMAGE_THUNK_DATA64 = extern struct {
    value: u64,
};

pub const IMAGE_IMPORT_BY_NAME = extern struct {
    Hint: WORD,
    Name: [1]u8,
};

pub const GetFileExInfoStandard: i32 = 0;

// ---- MinHook C API ----
pub const MH_OK: c_int = 0;
pub const MH_ALL_HOOKS: ?*anyopaque = null;

pub extern "c" fn MH_Initialize() callconv(.winapi) c_int;
pub extern "c" fn MH_EnableHook(pTarget: ?*anyopaque) callconv(.winapi) c_int;
pub extern "c" fn MH_CreateHookApi(
    pszModule: [*:0]const WCHAR,
    pszProcName: [*:0]const u8,
    pDetour: *const anyopaque,
    ppOriginal: ?*?*anyopaque,
) callconv(.winapi) c_int;

// ---- Kernel32 Win32 APIs (100% present in Proton) ----
pub extern "kernel32" fn AcquireSRWLockExclusive(lock: *SRWLOCK) callconv(.winapi) void;
pub extern "kernel32" fn ReleaseSRWLockExclusive(lock: *SRWLOCK) callconv(.winapi) void;
pub extern "kernel32" fn TryAcquireSRWLockExclusive(lock: *SRWLOCK) callconv(.winapi) u8;
pub extern "kernel32" fn AcquireSRWLockShared(lock: *SRWLOCK) callconv(.winapi) void;
pub extern "kernel32" fn ReleaseSRWLockShared(lock: *SRWLOCK) callconv(.winapi) void;

pub extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) BOOL;
pub extern "kernel32" fn CompareFileTime(a: *const FILETIME, b: *const FILETIME) callconv(.winapi) LONG;
pub extern "kernel32" fn CreateFileMappingW(
    hFile: HANDLE,
    lpAttributes: ?*anyopaque,
    flProtect: DWORD,
    dwMaxSizeHigh: DWORD,
    dwMaxSizeLow: DWORD,
    lpName: ?[*:0]const WCHAR,
) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn CreateFileW(
    lpFileName: [*:0]const WCHAR,
    dwDesiredAccess: DWORD,
    dwShareMode: DWORD,
    lpSecurityAttributes: ?*anyopaque,
    dwCreationDisposition: DWORD,
    dwFlagsAndAttributes: DWORD,
    hTemplateFile: ?HANDLE,
) callconv(.winapi) HANDLE;
pub extern "kernel32" fn CreateThread(
    lpThreadAttributes: ?*anyopaque,
    dwStackSize: SIZE_T,
    lpStartAddress: *const fn (?*anyopaque) callconv(.winapi) DWORD,
    lpParameter: ?*anyopaque,
    dwCreationFlags: DWORD,
    lpThreadId: ?*DWORD,
) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn DisableThreadLibraryCalls(hLibModule: HMODULE) callconv(.winapi) BOOL;
pub extern "kernel32" fn FlushInstructionCache(hProcess: HANDLE, lpBaseAddress: ?*const anyopaque, dwSize: SIZE_T) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetCommandLineW() callconv(.winapi) ?[*:0]const WCHAR;
pub extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
pub extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) DWORD;
pub extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) DWORD;
pub extern "kernel32" fn GetEnvironmentVariableW(lpName: [*:0]const WCHAR, lpBuffer: [*]WCHAR, nSize: DWORD) callconv(.winapi) DWORD;
pub extern "kernel32" fn GetFileAttributesExW(lpFileName: [*:0]const WCHAR, fInfoLevelId: i32, lpFileInformation: *WIN32_FILE_ATTRIBUTE_DATA) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetFileAttributesW(lpFileName: [*:0]const WCHAR) callconv(.winapi) DWORD;
pub extern "kernel32" fn GetFileInformationByHandle(hFile: HANDLE, lpFileInformation: *BY_HANDLE_FILE_INFORMATION) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetFileSizeEx(hFile: HANDLE, lpFileSize: *i64) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
pub extern "kernel32" fn SetLastError(dwErrCode: DWORD) callconv(.winapi) void;
pub extern "kernel32" fn GetLocalTime(lpSystemTime: *SYSTEMTIME) callconv(.winapi) void;
pub extern "kernel32" fn GetModuleFileNameW(hModule: ?HMODULE, lpFilename: [*]WCHAR, nSize: DWORD) callconv(.winapi) DWORD;
pub extern "kernel32" fn GetModuleHandleW(lpModuleName: ?[*:0]const WCHAR) callconv(.winapi) ?HMODULE;
pub extern "kernel32" fn GetPrivateProfileIntW(lpAppName: [*:0]const WCHAR, lpKeyName: [*:0]const WCHAR, nDefault: i32, lpFileName: [*:0]const WCHAR) callconv(.winapi) UINT;
pub extern "kernel32" fn GetPrivateProfileStringW(
    lpAppName: [*:0]const WCHAR,
    lpKeyName: [*:0]const WCHAR,
    lpDefault: [*:0]const WCHAR,
    lpReturnedString: [*]WCHAR,
    nSize: DWORD,
    lpFileName: [*:0]const WCHAR,
) callconv(.winapi) DWORD;
pub extern "kernel32" fn GetProcAddress(hModule: HMODULE, lpProcName: [*:0]const u8) callconv(.winapi) ?FARPROC;
pub extern "kernel32" fn GetSystemDirectoryW(lpBuffer: [*]WCHAR, uSize: UINT) callconv(.winapi) UINT;
pub extern "kernel32" fn GetSystemInfo(lpSystemInfo: *SYSTEM_INFO) callconv(.winapi) void;
pub extern "kernel32" fn GetSystemTimeAsFileTime(lpSystemTimeAsFileTime: *FILETIME) callconv(.winapi) void;
pub extern "kernel32" fn GetTempPathW(nBufferLength: DWORD, lpBuffer: [*]WCHAR) callconv(.winapi) DWORD;
pub extern "kernel32" fn GetTickCount() callconv(.winapi) DWORD;
pub extern "kernel32" fn GetTickCount64() callconv(.winapi) ULONGLONG;
pub extern "kernel32" fn InitOnceExecuteOnce(
    InitOnce: *INIT_ONCE,
    InitFn: *const fn (*INIT_ONCE, ?*anyopaque, *?*anyopaque) callconv(.winapi) BOOL,
    Parameter: ?*anyopaque,
    Context: ?*?*anyopaque,
) callconv(.winapi) BOOL;
pub extern "kernel32" fn LoadLibraryExW(lpLibFileName: [*:0]const WCHAR, hFile: ?HANDLE, dwFlags: DWORD) callconv(.winapi) ?HMODULE;
pub extern "kernel32" fn LoadLibraryW(lpLibFileName: [*:0]const WCHAR) callconv(.winapi) ?HMODULE;
pub extern "kernel32" fn MapViewOfFile(
    hFileMappingObject: HANDLE,
    dwDesiredAccess: DWORD,
    dwFileOffsetHigh: DWORD,
    dwFileOffsetLow: DWORD,
    dwNumberOfBytesToMap: SIZE_T,
) callconv(.winapi) ?*anyopaque;
pub extern "kernel32" fn UnmapViewOfFile(lpBaseAddress: *const anyopaque) callconv(.winapi) BOOL;
pub extern "kernel32" fn MultiByteToWideChar(
    CodePage: UINT,
    dwFlags: DWORD,
    lpMultiByteStr: [*]const u8,
    cbMultiByte: i32,
    lpWideCharStr: ?[*]WCHAR,
    cchWideChar: i32,
) callconv(.winapi) i32;
pub extern "kernel32" fn WideCharToMultiByte(
    CodePage: UINT,
    dwFlags: DWORD,
    lpWideCharStr: [*]const WCHAR,
    cchWideChar: i32,
    lpMultiByteStr: ?[*]u8,
    cbMultiByte: i32,
    lpDefaultChar: ?[*:0]const u8,
    lpUsedDefaultChar: ?*BOOL,
) callconv(.winapi) i32;
pub extern "kernel32" fn OutputDebugStringA(lpOutputString: [*:0]const u8) callconv(.winapi) void;
pub extern "kernel32" fn OutputDebugStringW(lpOutputString: [*:0]const WCHAR) callconv(.winapi) void;
pub extern "kernel32" fn QueryPerformanceCounter(lpPerformanceCount: *i64) callconv(.winapi) BOOL;
pub extern "kernel32" fn QueryPerformanceFrequency(lpFrequency: *i64) callconv(.winapi) BOOL;
pub extern "kernel32" fn ReadProcessMemory(
    hProcess: HANDLE,
    lpBaseAddress: LPCVOID,
    lpBuffer: LPVOID,
    nSize: SIZE_T,
    lpNumberOfBytesRead: ?*SIZE_T,
) callconv(.winapi) BOOL;
pub extern "kernel32" fn ReadFile(
    hFile: HANDLE,
    lpBuffer: LPVOID,
    nNumberOfBytesToRead: DWORD,
    lpNumberOfBytesRead: ?*DWORD,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) BOOL;
pub extern "kernel32" fn WriteFile(
    hFile: HANDLE,
    lpBuffer: LPCVOID,
    nNumberOfBytesToWrite: DWORD,
    lpNumberOfBytesWritten: ?*DWORD,
    lpOverlapped: ?*anyopaque,
) callconv(.winapi) BOOL;
pub extern "kernel32" fn SetFilePointerEx(hFile: HANDLE, liDistanceToMove: i64, lpNewFilePointer: ?*i64, dwMoveMethod: DWORD) callconv(.winapi) BOOL;
pub extern "kernel32" fn SetEndOfFile(hFile: HANDLE) callconv(.winapi) BOOL;
pub extern "kernel32" fn MoveFileExW(lpExistingFileName: [*:0]const WCHAR, lpNewFileName: ?[*:0]const WCHAR, dwFlags: DWORD) callconv(.winapi) BOOL;
pub extern "kernel32" fn Sleep(dwMilliseconds: DWORD) callconv(.winapi) void;
pub extern "kernel32" fn VirtualAlloc(lpAddress: ?LPVOID, dwSize: SIZE_T, flAllocationType: DWORD, flProtect: DWORD) callconv(.winapi) ?LPVOID;
pub extern "kernel32" fn VirtualFree(lpAddress: LPVOID, dwSize: SIZE_T, dwFreeType: DWORD) callconv(.winapi) BOOL;
pub extern "kernel32" fn VirtualProtect(lpAddress: LPVOID, dwSize: SIZE_T, flNewProtect: DWORD, lpflOldProtect: *DWORD) callconv(.winapi) BOOL;
pub extern "kernel32" fn VirtualQuery(lpAddress: ?LPCVOID, lpBuffer: *MEMORY_BASIC_INFORMATION, dwLength: SIZE_T) callconv(.winapi) SIZE_T;

pub const L = std.unicode.utf8ToUtf16LeStringLiteral;

const std = @import("std");

comptime {
    if (@sizeOf(IMAGE_DOS_HEADER) != 64) @compileError("IMAGE_DOS_HEADER size mismatch");
    if (@offsetOf(IMAGE_DOS_HEADER, "e_lfanew") != 0x3C) @compileError("e_lfanew offset mismatch");
    if (@sizeOf(IMAGE_OPTIONAL_HEADER64) != 240) @compileError("IMAGE_OPTIONAL_HEADER64 size mismatch");
    if (@sizeOf(IMAGE_NT_HEADERS64) != 264) @compileError("IMAGE_NT_HEADERS64 size mismatch");
    if (@sizeOf(IMAGE_EXPORT_DIRECTORY) != 40) @compileError("IMAGE_EXPORT_DIRECTORY size mismatch");
    if (@sizeOf(IMAGE_IMPORT_DESCRIPTOR) != 20) @compileError("IMAGE_IMPORT_DESCRIPTOR size mismatch");
}
