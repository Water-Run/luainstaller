--[[
Self-extracting onefile bundler for luainstaller.

Author:
    WaterRun
File:
    onefile.lua
Date:
    2026-06-21
Updated:
    2026-12-15
]]

local bundler = require("luainstaller.bundler")
local compat = require("luainstaller.compat")
local fs = require("luainstaller.fs")
local hash = require("luainstaller.hash")
local path = require("luainstaller.path")
local platform = require("luainstaller.platform")
local result = require("luainstaller.result")
local toolchain = require("luainstaller.toolchain")

local M = {}

local normalizePath = path.normalize
local absolutePath = path.absolute
local currentDirectory = path.currentDirectory
local dirname = path.dirname
local basename = path.basename
local stem = path.stem
local isSafeRelative = path.isSafeRelative
local validateTargetRelative = path.validateTargetRelative
local makeError = result.error

local function ensureDirectory(path)
    local ok, output = fs.makeDirectory(path)
    if not ok then
        return makeError("FilesystemError", "Cannot create directory: " .. tostring(path), {
            path = path,
            output = output,
        })
    end
    return nil
end

local function removeTree(path)
    if fs.pathType(path) == "missing" then return nil end
    local ok, output = fs.removeTree(path)
    if not ok then
        return makeError("FilesystemError", "Cannot remove path: " .. tostring(path), {
            path = path,
            output = output,
        })
    end
    return nil
end

local function writeFile(path, content)
    local err = ensureDirectory(dirname(path))
    if err then
        return err
    end
    local ok, write_err = fs.writeFile(path, content or "")
    if ok then return nil end
    return makeError("FilesystemError", "Cannot write file: " .. tostring(path), {
        path = path,
        cause = write_err,
    })
end

local function readFile(path, limit)
    local content, read_err, state = fs.readRegularFile(path, limit)
    if state and state.limit_exceeded then
        return nil, result.resourceLimit("bundle-bytes", limit, path)
    end
    if content == nil then
        return nil, makeError("FilesystemError", "Cannot read file: " .. tostring(path), {
            path = path,
            cause = read_err,
        })
    end
    return content
end

local function defaultOut(entry, profile)
    local suffix = profile.executable_suffix or ""
    return normalizePath("build/" .. stem(entry) .. "-onefile" .. suffix)
end

local function outputPath(opts, profile)
    local out = opts.out or defaultOut(opts.entry, profile)
    out = absolutePath(out)
    local suffix = profile.executable_suffix or ""
    if suffix ~= "" and not out:lower():match(suffix:gsub("%.", "%%.") .. "$") then
        out = out .. suffix
    end
    return out
end

local function unsafeOutputError(path)
    return makeError("InvalidOutputError", "Refusing to overwrite unsafe onefile output path: " .. tostring(path), {
        path = path,
    })
end

local function pathExists(path)
    return fs.pathType(path) ~= "missing"
end

local function directoryExists(path)
    return fs.pathType(path) == "directory"
end

local function isSymlink(path)
    return fs.pathType(path) == "reparse"
end

local function validateOutputPath(path)
    local normalized = normalizePath(path)
    if normalized == "/" or normalized == "//" or normalized == "." or normalized == ""
        or normalized:match("^%a:/$") then
        return unsafeOutputError(path)
    end
    if normalized == currentDirectory() then
        return unsafeOutputError(path)
    end
    if isSymlink(normalized) then
        return unsafeOutputError(path)
    end
    if pathExists(normalized) then
        if directoryExists(normalized) then
            return makeError("InvalidOutputError", "Onefile output path is an existing directory: " .. tostring(path), {
                path = path,
            })
        end
        return makeError("InvalidOutputError", "Onefile output path already exists: " .. tostring(path), {
            path = path,
        })
    end
    return nil
end

local function createPrivateDirectory(name, parent)
    if parent then
        local parent_err = ensureDirectory(parent)
        if parent_err then
            return nil, parent_err
        end
    end
    local candidate, output = fs.makePrivateDirectory(name, parent)
    if candidate then return normalizePath(candidate) end
    return nil, makeError("FilesystemError", "Cannot create private build directory", {
        path = parent or fs.temporaryRoot(),
        output = output,
    })
end

local function cleanupDirectory(path_value, failure)
    local cleanup_err = path_value and removeTree(path_value) or nil
    if cleanup_err and failure and failure.error then
        failure.error.cleanup_error = cleanup_err.error and cleanup_err.error.message or tostring(cleanup_err)
        failure.error.cleanup_path = path_value
    end
    return failure or cleanup_err
end

-- The inventory pass only needs filenames and modes. Read and hash the
-- originals once the list itself has been written into the staging tree.
local function collectFiles(root, target_os, limit, inventory_only)
    limit = limit or 134217728
    local inventory, inventory_err = fs.listTree(root)
    if not inventory then
        return nil, makeError("FilesystemError", "Cannot list staged files", {
            root = root,
            output = inventory_err,
        })
    end
    local relative_paths = {}
    for _, item in ipairs(inventory) do
        if item.type == "reparse" or item.type == "other" then
            return nil, makeError("FilesystemError", "Staged tree contains an unsafe entry", {
                root = root,
                path = item.path,
                entry_type = item.type,
            })
        end
        if item.type == "file" then
            local listed_rel = item.path:gsub("^%./", "")
            local rel = normalizePath(listed_rel)
            if listed_rel ~= rel or not isSafeRelative(rel) then
                return nil, makeError("FilesystemError", "Staged file path is not a safe relative path", {
                    path = listed_rel,
                    root = root,
                })
            end
            local target_ok, target_reason = validateTargetRelative(rel, target_os)
            if not target_ok then
                return nil, makeError("InvalidOptionsError", "Staged target path is not portable: " .. rel, {
                    path = rel,
                    target_os = target_os,
                    reason = target_reason,
                })
            end
            if rel ~= ".luai/generated-output.txt" then
                relative_paths[#relative_paths + 1] = rel
            end
        end
    end
    table.sort(relative_paths)

    local files = {}
    if inventory_only then
        for _, rel in ipairs(relative_paths) do
            files[#files + 1] = {path=rel, executable=fs.isExecutable(path.join(root, rel))}
        end
        return files
    end
    local payload_hash = hash.newSha256()
    local total_bytes = 0
    for _, rel in ipairs(relative_paths) do
        local abs = normalizePath(root .. "/" .. rel)
        if not path.isWithin(abs, root) then
            return nil, makeError("FilesystemError", "Staged file escapes staging directory", {
                path = rel,
                root = root,
            })
        end
        local content, err = readFile(abs, math.max(1, limit - total_bytes))
        if not content then
            return nil, err
        end
        total_bytes = total_bytes + #content
        if total_bytes > limit then return nil, result.resourceLimit("bundle-bytes", limit, abs, total_bytes) end
        local executable = fs.isExecutable(abs)
        files[#files + 1] = {
            path = rel,
            content = content,
            size = #content,
            executable = executable,
        }
        assert(hash.updateSha256(payload_hash, compat.packU32BE(#rel)))
        assert(hash.updateSha256(payload_hash, rel))
        assert(hash.updateSha256(payload_hash, executable and "\1" or "\0"))
        assert(hash.updateSha256(payload_hash, compat.packU32BE(math.floor(#content / 4294967296))))
        assert(hash.updateSha256(payload_hash, compat.packU32BE(#content % 4294967296)))
        assert(hash.updateSha256(payload_hash, content))
    end
    return files, hash.finalizeSha256(payload_hash)
end

local function cString(value)
    local escaped = {}
    value = tostring(value or "")
    for index = 1, #value do
        escaped[#escaped + 1] = string.format("\\%03o", value:byte(index))
    end
    return '"' .. table.concat(escaped) .. '"'
end

local function emitFileArrays(files, write)
    local lines, buffered = {}, 0
    local function line(value)
        lines[#lines + 1] = value
        buffered = buffered + #value + 1
        if buffered >= 65536 then write(table.concat(lines, "\n") .. "\n"); lines, buffered = {}, 0 end
    end
    for i, file in ipairs(files) do
        line(string.format("static const unsigned char luai_file_%d[] = {", i))
        if #file.content == 0 then line("    0x00,") end
        for j = 1, #file.content, 12 do
            local chunk = {}
            for k = j, math.min(j + 11, #file.content) do
                chunk[#chunk + 1] = string.format("0x%02X", file.content:byte(k))
            end
            line("    " .. table.concat(chunk, ", ") .. ",")
        end
        line("};")
        file.content = nil
    end
    write(table.concat(lines, "\n"))
end

local EXTRACTOR_TEMPLATE = [=[
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0501
#endif
#ifndef WINVER
#define WINVER _WIN32_WINNT
#endif
#include <direct.h>
#include <fcntl.h>
#include <io.h>
#include <process.h>
#include <sys/stat.h>
#include <windows.h>
#include <wchar.h>
#include <aclapi.h>
#include <sddl.h>
#if defined(_MSC_VER) && _MSC_VER < 1900
#define snprintf _snprintf
#endif
#ifndef JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
#define JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE 0x00002000
#endif
#define L_SEP "\\"
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#define L_SEP "/"
#endif

#ifdef _WIN32
static wchar_t *luai_windows_path(const char *path) {
    int length = MultiByteToWideChar(CP_ACP, 0, path, -1, NULL, 0);
    wchar_t *result, *body;
    size_t index;
    DWORD error;
    if (length <= 0) return NULL;
    if (length > 32759) { SetLastError(ERROR_FILENAME_EXCED_RANGE); return NULL; }
    result = (wchar_t *)malloc(((size_t)length + 8) * sizeof(wchar_t));
    if (!result) { SetLastError(ERROR_NOT_ENOUGH_MEMORY); return NULL; }
    body = result + 8;
    if (!MultiByteToWideChar(CP_ACP, 0, path, -1, body, length)) {
        error = GetLastError(); free(result); SetLastError(error); return NULL;
    }
    for (index = 0; body[index]; ++index) if (body[index] == L'/') body[index] = L'\\';
    if (length >= 5 && wcsncmp(body, L"\\\\?\\", 4) == 0) {
        memmove(result, body, (size_t)length * sizeof(wchar_t));
    } else if (length >= 3 && body[0] == L'\\' && body[1] == L'\\') {
        memcpy(result, L"\\\\?\\UNC\\", 8 * sizeof(wchar_t));
        memmove(result + 8, body + 2, ((size_t)length - 2) * sizeof(wchar_t));
    } else if (length >= 4 && body[1] == L':' && body[2] == L'\\') {
        memcpy(result, L"\\\\?\\", 4 * sizeof(wchar_t));
        memmove(result + 4, body, (size_t)length * sizeof(wchar_t));
    } else {
        memmove(result, body, (size_t)length * sizeof(wchar_t));
    }
    return result;
}

static HANDLE luai_open_file(const char *path, DWORD access, DWORD sharing,
                              SECURITY_ATTRIBUTES *security, DWORD disposition,
                              DWORD flags, HANDLE template_file) {
    wchar_t *wide = luai_windows_path(path);
    HANDLE result;
    DWORD error;
    if (!wide) return INVALID_HANDLE_VALUE;
    result = CreateFileW(wide, access, sharing, security, disposition, flags, template_file);
    error = GetLastError(); free(wide); SetLastError(error);
    return result;
}

static DWORD luai_file_attributes(const char *path) {
    wchar_t *wide = luai_windows_path(path);
    DWORD result, error;
    if (!wide) return INVALID_FILE_ATTRIBUTES;
    result = GetFileAttributesW(wide);
    error = GetLastError(); free(wide); SetLastError(error);
    return result;
}

static int luai_win_error(const char *stage, DWORD code) {
    fprintf(stderr, "luainstaller-onefile: %s (Windows error %lu)\n", stage, (unsigned long)code);
    SetLastError(code);
    return -1;
}

/* Resolve export-only APIs lazily. A direct-start program must not depend on
 * SDDL support until the caller explicitly requests the materials. */
static SECURITY_ATTRIBUTES luai_security;
static PSID luai_user_sid;
static PACL luai_private_dacl;

static SECURITY_ATTRIBUTES *luai_private_security(void) {
    typedef BOOL (WINAPI *sid_fn)(PSID, LPSTR *);
    typedef BOOL (WINAPI *descriptor_fn)(LPCSTR, DWORD, PSECURITY_DESCRIPTOR *, PULONG);
    union { FARPROC proc; sid_fn call; } sid;
    union { FARPROC proc; descriptor_fn call; } descriptor;
    HANDLE token = NULL;
    TOKEN_USER *user = NULL;
    DWORD size = 0, error = ERROR_SUCCESS;
    BOOL present, defaulted;
    PSECURITY_DESCRIPTOR sd = NULL;
    HMODULE module;
    LPSTR name = NULL;
    char sddl[1024];
    int length;
    const char *stage = "query current user";

    if (luai_security.lpSecurityDescriptor) return &luai_security;
    module = GetModuleHandleW(L"advapi32.dll");
    sid.proc = module ? GetProcAddress(module, "ConvertSidToStringSidA") : NULL;
    descriptor.proc = module ? GetProcAddress(module, "ConvertStringSecurityDescriptorToSecurityDescriptorA") : NULL;
    if (!sid.proc || !descriptor.proc) {
        luai_win_error("private export requires Windows SDDL support", ERROR_PROC_NOT_FOUND);
        return NULL;
    }
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) goto failed;
    GetTokenInformation(token, TokenUser, NULL, 0, &size);
    if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || !size) goto failed;
    user = (TOKEN_USER *)LocalAlloc(LPTR, size);
    if (!user || !GetTokenInformation(token, TokenUser, user, size, &size)) goto failed;
    stage = "prepare private security descriptor";
    if (!sid.call(user->User.Sid, &name)) goto failed;
    length = snprintf(sddl, sizeof(sddl), "O:%sD:P(A;OICI;FA;;;%s)(A;OICI;FA;;;SY)", name, name);
    if (length < 0 || (size_t)length >= sizeof(sddl)) {
        SetLastError(ERROR_INSUFFICIENT_BUFFER);
        goto failed;
    }
    if (!descriptor.call(sddl, SDDL_REVISION_1, &sd, NULL)
        || !GetSecurityDescriptorOwner(sd, &luai_user_sid, &defaulted)
        || !GetSecurityDescriptorDacl(sd, &present, &luai_private_dacl, &defaulted)) goto failed;
    if (!luai_user_sid || !EqualSid(user->User.Sid, luai_user_sid) || !present || !luai_private_dacl) {
        SetLastError(ERROR_INVALID_SECURITY_DESCR);
        goto failed;
    }
    luai_security.nLength = sizeof(luai_security);
    luai_security.lpSecurityDescriptor = sd;
    sd = NULL;
    goto done;
failed:
    error = GetLastError();
done:
    if (sd) LocalFree(sd);
    if (name) LocalFree(name);
    if (user) LocalFree(user);
    if (token) CloseHandle(token);
    if (!luai_security.lpSecurityDescriptor) {
        luai_win_error(stage, error);
        return NULL;
    }
    return &luai_security;
}

static BOOL luai_create_directory(const char *path) {
    wchar_t *wide = luai_windows_path(path);
    BOOL result;
    DWORD error;
    if (!wide) return FALSE;
    result = CreateDirectoryW(wide, &luai_security);
    error = GetLastError(); free(wide); SetLastError(error);
    return result;
}

static BOOL luai_delete_file(const char *path) {
    wchar_t *wide = luai_windows_path(path);
    BOOL result;
    DWORD error;
    if (!wide) return FALSE;
    result = DeleteFileW(wide);
    error = GetLastError(); free(wide); SetLastError(error);
    return result;
}

static BOOL luai_move_file(const char *source, const char *destination, DWORD flags) {
    wchar_t *from = luai_windows_path(source), *to;
    BOOL result;
    DWORD error;
    if (!from) return FALSE;
    to = luai_windows_path(destination);
    if (!to) { error = GetLastError(); free(from); SetLastError(error); return FALSE; }
    result = MoveFileExW(from, to, flags);
    error = GetLastError(); free(from); free(to); SetLastError(error);
    return result;
}

static BOOL luai_spawn(const char *image, const char *command, BOOL inherit, DWORD flags,
                       STARTUPINFOW *startup, PROCESS_INFORMATION *process) {
    wchar_t *application = luai_windows_path(image), *arguments;
    int length;
    BOOL result;
    DWORD error;
    if (!application) return FALSE;
    /* Forward the system command line verbatim to the inner launcher.
     * Only our private watchdog command is constructed in the ANSI code page. */
    length = command ? MultiByteToWideChar(CP_ACP, 0, command, -1, NULL, 0)
                     : (int)wcslen(GetCommandLineW()) + 1;
    if (length <= 0 || length > 32767) {
        error = length > 32767 ? ERROR_FILENAME_EXCED_RANGE : GetLastError();
        free(application); SetLastError(error); return FALSE;
    }
    arguments = (wchar_t *)malloc((size_t)length * sizeof(wchar_t));
    if (!arguments) { free(application); SetLastError(ERROR_NOT_ENOUGH_MEMORY); return FALSE; }
    if (!command) {
        memcpy(arguments, GetCommandLineW(), (size_t)length * sizeof(wchar_t));
    } else if (!MultiByteToWideChar(CP_ACP, 0, command, -1, arguments, length)) {
        error = GetLastError(); free(application); free(arguments); SetLastError(error); return FALSE;
    }
#ifdef LUAI_OUTER_GUI
    if (!command) {
        /* A GUI child has no console from which to recover redirected handles. */
        startup->dwFlags |= STARTF_USESTDHANDLES;
        startup->hStdInput = GetStdHandle(STD_INPUT_HANDLE);
        startup->hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
        startup->hStdError = GetStdHandle(STD_ERROR_HANDLE);
        inherit = TRUE;
    }
#endif
    result = CreateProcessW(application, arguments, NULL, NULL, inherit, flags,
                            NULL, NULL, startup, process);
    error = GetLastError(); free(application); free(arguments); SetLastError(error);
    return result;
}

static int luai_mkdir_one(const char *path) {
    DWORD error;
    if (luai_create_directory(path)) return 0;
    error = GetLastError();
    if (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS) {
        DWORD attrs = luai_file_attributes(path);
        if (attrs != INVALID_FILE_ATTRIBUTES &&
            (attrs & FILE_ATTRIBUTE_DIRECTORY) &&
            !(attrs & FILE_ATTRIBUTE_REPARSE_POINT)) return 0;
    }
    return -1;
}

#ifdef _WIN32
struct luai_pinned_objects {
    HANDLE *handles;
    size_t count;
    size_t capacity;
};

static int luai_harden_private_handle(HANDLE handle) {
    PSID owner = NULL;
    PSECURITY_DESCRIPTOR sd = NULL;
    DWORD status;
    if (!luai_private_security()) return -1;
    status = GetSecurityInfo(handle, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
                             &owner, NULL, NULL, NULL, &sd);
    if (status != ERROR_SUCCESS) return luai_win_error("inspect owner", status);
    if (!owner || !EqualSid(owner, luai_user_sid)) {
        LocalFree(sd);
        return luai_win_error("verify owner", ERROR_INVALID_OWNER);
    }
    LocalFree(sd);
    /* No ownership transfer. Apply the protected ACL to that same open object. */
    status = SetSecurityInfo(handle, SE_FILE_OBJECT,
                             DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
                             NULL, NULL, luai_private_dacl, NULL);
    if (status != ERROR_SUCCESS) return luai_win_error("protect DACL", status);
    return 0;
}

static void luai_close_pins(struct luai_pinned_objects *pins) {
    size_t index;
    if (!pins) return;
    for (index = 0; index < pins->count; ++index) {
        if (pins->handles[index] != INVALID_HANDLE_VALUE) CloseHandle(pins->handles[index]);
    }
    free(pins->handles);
    pins->handles = NULL;
    pins->count = 0;
    pins->capacity = 0;
    if (luai_security.lpSecurityDescriptor) LocalFree(luai_security.lpSecurityDescriptor);
    luai_security.lpSecurityDescriptor = NULL;
    luai_user_sid = NULL;
    luai_private_dacl = NULL;
}

static int luai_retain_pin(struct luai_pinned_objects *pins, HANDLE handle) {
    HANDLE *grown;
    size_t capacity;
    if (!pins || handle == INVALID_HANDLE_VALUE) return -1;
    if (pins->count == pins->capacity) {
        capacity = pins->capacity == 0 ? 16 : pins->capacity * 2;
        if (capacity < pins->capacity || capacity > ((size_t)-1) / sizeof(HANDLE)) {
            CloseHandle(handle);
            return -1;
        }
        grown = (HANDLE *)realloc(pins->handles, capacity * sizeof(HANDLE));
        if (!grown) {
            CloseHandle(handle);
            return -1;
        }
        pins->handles = grown;
        pins->capacity = capacity;
    }
    pins->handles[pins->count++] = handle;
    return 0;
}

static int luai_open_pinned_directory(const char *path, int make_private,
                                      struct luai_pinned_objects *pins) {
    HANDLE handle;
    BY_HANDLE_FILE_INFORMATION info;
    DWORD access = FILE_READ_ATTRIBUTES | FILE_TRAVERSE;
    if (make_private) access |= READ_CONTROL | WRITE_DAC;
    handle = luai_open_file(path, access, FILE_SHARE_READ | FILE_SHARE_WRITE,
                         NULL, OPEN_EXISTING,
                         FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
                         NULL);
    if (handle == INVALID_HANDLE_VALUE) return luai_win_error("open directory", GetLastError());
    if (!GetFileInformationByHandle(handle, &info)) {
        DWORD error = GetLastError();
        CloseHandle(handle);
        return luai_win_error("inspect directory", error);
    }
    if (!(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
        || (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
        CloseHandle(handle);
        return luai_win_error("reject unsafe directory", ERROR_DIRECTORY);
    }
    if (make_private && luai_harden_private_handle(handle) != 0) {
        CloseHandle(handle);
        return -1;
    }
    return luai_retain_pin(pins, handle);
}
#endif

static int luai_ensure_private_dir(const char *path) {
    if (luai_mkdir_one(path) != 0) return luai_win_error("create private directory", GetLastError());
#ifdef _WIN32
    {
        DWORD attrs = luai_file_attributes(path);
        if (attrs == INVALID_FILE_ATTRIBUTES ||
            !(attrs & FILE_ATTRIBUTE_DIRECTORY) ||
            (attrs & FILE_ATTRIBUTE_REPARSE_POINT)) return -1;
    }
#else
    {
        struct stat st;
        if (lstat(path, &st) != 0 || !S_ISDIR(st.st_mode) || S_ISLNK(st.st_mode)) return -1;
        if (st.st_uid != geteuid()) return -1;
        if ((st.st_mode & 0777) != 0700) return -1;
    }
#endif
    return 0;
}

static int luai_parent_dir(char *out, size_t out_size, const char *path) {
    const char *slash = strrchr(path, '/');
    const char *backslash = strrchr(path, '\\');
    const char *pos;
    size_t len;
    if (!slash) pos = backslash;
    else if (!backslash) pos = slash;
    else pos = slash > backslash ? slash : backslash;
    if (!pos) {
        if (out_size < 2) return -1;
        strcpy(out, ".");
        return 0;
    }
    len = (size_t)(pos - path);
    if (len + 1 > out_size) return -1;
    memcpy(out, path, len);
    out[len] = '\0';
    return 0;
}

static int luai_is_windows_separator(char value) {
    return value == '/' || value == '\\';
}

static int luai_append_windows_component(char *path, size_t path_size,
                                         const char *component, size_t length) {
    size_t used = strlen(path);
    size_t separator = used > 0 && !luai_is_windows_separator(path[used - 1]) ? 1 : 0;
    if (length == 0 || used + separator + length + 1 > path_size) return -1;
    if (separator) path[used++] = '\\';
    memcpy(path + used, component, length);
    path[used + length] = '\0';
    return 0;
}

static int luai_pin_absolute_chain(const char *path, struct luai_pinned_objects *pins) {
    char current[4096];
    const char *cursor;
    const char *component;
    const char *separator;
    size_t root_length;
    if (!path || !*path) return -1;
    if (((path[0] >= 'A' && path[0] <= 'Z') || (path[0] >= 'a' && path[0] <= 'z'))
        && path[1] == ':' && luai_is_windows_separator(path[2])) {
        current[0] = path[0];
        current[1] = ':';
        current[2] = '\\';
        current[3] = '\0';
        cursor = path + 3;
    } else if (luai_is_windows_separator(path[0])
               && luai_is_windows_separator(path[1])) {
        const char *server_end = path + 2;
        while (*server_end && !luai_is_windows_separator(*server_end)) server_end++;
        if (server_end == path + 2 || !*server_end) return -1;
        separator = server_end + 1;
        while (*separator && !luai_is_windows_separator(*separator)) separator++;
        if (separator == server_end + 1) return -1;
        root_length = (size_t)(separator - path);
        if (root_length + 1 > sizeof(current)) return -1;
        memcpy(current, path, root_length);
        current[root_length] = '\0';
        cursor = separator;
    } else {
        return -1;
    }
    if (luai_open_pinned_directory(current, 0, pins) != 0) return -1;
    while (*cursor) {
        while (luai_is_windows_separator(*cursor)) cursor++;
        if (!*cursor) break;
        component = cursor;
        while (*cursor && !luai_is_windows_separator(*cursor)) cursor++;
        if (luai_append_windows_component(current, sizeof(current), component,
                                          (size_t)(cursor - component)) != 0) return -1;
        if (luai_open_pinned_directory(current, 0, pins) != 0) return -1;
    }
    return 0;
}

static int luai_pin_relative_parents(const char *bundle_dir, const char *relative,
                                     const char *previous, struct luai_pinned_objects *pins) {
    char current[4096];
    const char *cursor = relative;
    const char *component;
    const char *separator;
    size_t bundle_length = strlen(bundle_dir);
    if (bundle_length + 1 > sizeof(current)) return -1;
    memcpy(current, bundle_dir, bundle_length + 1);
    for (;;) {
        component = cursor;
        separator = component;
        while (*separator && !luai_is_windows_separator(*separator)) separator++;
        if (!*separator) return component == cursor && *component ? 0 : -1;
        if (separator == component) return -1;
        if (luai_append_windows_component(current, sizeof(current), component,
                                          (size_t)(separator - component)) != 0) return -1;
        /* All earlier pins remain open until the child exits. Check each
         * component again, but avoid applying an inheritable ACL to every
         * sibling for each new file in an already pinned directory. */
        if (luai_ensure_private_dir(current) != 0) return -1;
        if ((!previous || strncmp(relative, previous, (size_t)(separator - relative) + 1) != 0)
            && luai_open_pinned_directory(current, 1, pins) != 0) return -1;
        cursor = separator + 1;
    }
}
#endif

#ifdef _WIN32
static HANDLE luai_open_regular_file(const char *path, DWORD access, DWORD sharing) {
    HANDLE handle = luai_open_file(path, access, sharing, NULL, OPEN_EXISTING,
                                FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN,
                                NULL);
    BY_HANDLE_FILE_INFORMATION info;
    if (handle == INVALID_HANDLE_VALUE) return INVALID_HANDLE_VALUE;
    if (!GetFileInformationByHandle(handle, &info)) {
        DWORD error = GetLastError();
        CloseHandle(handle);
        SetLastError(error);
        return INVALID_HANDLE_VALUE;
    }
    if (info.nNumberOfLinks != 1 || (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY
        | FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE))) {
        CloseHandle(handle);
        SetLastError(ERROR_INVALID_DATA);
        return INVALID_HANDLE_VALUE;
    }
    return handle;
}

static int luai_handle_matches(HANDLE handle, const unsigned char *expected,
                               size_t expected_size) {
    unsigned char buffer[8192];
    size_t offset = 0;
    if (SetFilePointer(handle, 0, NULL, FILE_BEGIN) != 0)
        return luai_win_error("rewind file", GetLastError());
    while (offset < expected_size) {
        size_t remaining = expected_size - offset;
        DWORD wanted = (DWORD)(remaining < sizeof(buffer) ? remaining : sizeof(buffer));
        DWORD got = 0;
        if (!ReadFile(handle, buffer, wanted, &got, NULL))
            return luai_win_error("read existing file", GetLastError());
        if (got != wanted || memcmp(buffer, expected + offset, wanted) != 0) return 0;
        offset += got;
    }
    {
        DWORD got = 0;
        if (!ReadFile(handle, buffer, 1, &got, NULL))
            return luai_win_error("read file end", GetLastError());
        return got == 0 ? 1 : 0;
    }
}

static int luai_pin_matching_file(const char *path, const unsigned char *expected,
                                  size_t expected_size,
                                  struct luai_pinned_objects *pins) {
    HANDLE handle = luai_open_regular_file(
        path,
        GENERIC_READ | FILE_READ_ATTRIBUTES | READ_CONTROL | WRITE_DAC,
        FILE_SHARE_READ
    );
    int matches;
    if (handle == INVALID_HANDLE_VALUE) {
        DWORD status = GetLastError();
        return status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND
            ? 0 : luai_win_error("open existing file", status);
    }
    if (luai_harden_private_handle(handle) != 0) {
        CloseHandle(handle);
        return -1;
    }
    matches = luai_handle_matches(handle, expected, expected_size);
    if (matches != 1) {
        CloseHandle(handle);
        return matches == 0 ? 0 : -1;
    }
    return luai_retain_pin(pins, handle) == 0 ? 1 : -1;
}

#endif

static int luai_join(char *out, size_t out_size, const char *left, const char *right) {
    int n = snprintf(out, out_size, "%s%s%s", left, L_SEP, right);
    return n >= 0 && (size_t)n < out_size ? 0 : -1;
}

/* Reject absolute paths and any empty/./.. segment (zip-slip prevention).
   Mirrors the build-time validator: on Windows it also rejects invalid
   characters, trailing spaces/dots, overlong segments, and reserved device
   names, so a tampered payload cannot reach console/device targets. */
#ifdef _WIN32
static int luai_segment_is_reserved(const char *start, size_t len) {
    char stem[16];
    size_t stem_len = 0;
    size_t i;
    while (stem_len < len && start[stem_len] != '.') stem_len++;
    while (stem_len > 0 && (start[stem_len - 1] == ' ' || start[stem_len - 1] == '.')) stem_len--;
    if (stem_len == 0 || stem_len >= sizeof(stem)) return 0;
    for (i = 0; i < stem_len; ++i) {
        char c = start[i];
        stem[i] = (c >= 'a' && c <= 'z') ? (char)(c - 'a' + 'A') : c;
    }
    stem[stem_len] = '\0';
    if (strcmp(stem, "CON") == 0 || strcmp(stem, "PRN") == 0
        || strcmp(stem, "AUX") == 0 || strcmp(stem, "NUL") == 0
        || strcmp(stem, "CONIN$") == 0 || strcmp(stem, "CONOUT$") == 0
        || strcmp(stem, "CLOCK$") == 0) return 1;
    if (stem_len == 4 && stem[3] >= '1' && stem[3] <= '9'
        && ((stem[0] == 'C' && stem[1] == 'O' && stem[2] == 'M')
            || (stem[0] == 'L' && stem[1] == 'P' && stem[2] == 'T'))) return 1;
    return 0;
}
#endif

static int luai_path_is_safe_relative(const char *path) {
    const char *p;
    if (!path || !*path) return 0;
    if (path[0] == '/' || path[0] == '\\') return 0;
    if (((path[0] >= 'A' && path[0] <= 'Z') || (path[0] >= 'a' && path[0] <= 'z')) && path[1] == ':') return 0;
    p = path;
    while (*p) {
        const char *start = p;
        size_t len;
        while (*p && *p != '/' && *p != '\\') {
            unsigned char byte = (unsigned char)*p;
            if (byte < 32 || byte == 127) return 0;
#ifdef _WIN32
            if (byte == '<' || byte == '>' || byte == ':' || byte == '"'
                || byte == '|' || byte == '?' || byte == '*') return 0;
#endif
            p++;
        }
        len = (size_t)(p - start);
        if (len == 0) return 0;
        if (len == 1 && start[0] == '.') return 0;
        if (len == 2 && start[0] == '.' && start[1] == '.') return 0;
        if (len > 255) return 0;
#ifdef _WIN32
        if (start[len - 1] == ' ' || start[len - 1] == '.') return 0;
        if (luai_segment_is_reserved(start, len)) return 0;
#endif
        if (*p) p++;
    }
    return 1;
}

#ifndef _WIN32
static int luai_directory_entry_is_stable(int fd) {
    struct stat st;
    mode_t shared_write;
    if (fstat(fd, &st) != 0 || !S_ISDIR(st.st_mode)) return 0;
#if defined(__ANDROID__)
    /* Android init owns /data and /data/data as AID_SYSTEM (1000).  They are
       part of the trusted platform boundary even though a Termux process has
       its own app UID; rejecting them makes every app-private prefix
       unreachable before the ownership check reaches com.termux itself. */
    if (st.st_uid == (uid_t)1000) return 1;
#endif
    if (st.st_uid != 0 && st.st_uid != geteuid()) return 0;
    shared_write = st.st_mode & (S_IWGRP | S_IWOTH);
    if (shared_write != 0) {
        if ((st.st_mode & S_ISVTX) == 0) return 0;
    }
    return 1;
}

static int luai_open_absolute_dir(const char *path) {
    const char *cursor;
    int current_fd;
    int parent_access = O_RDONLY;
#if defined(__ANDROID__) && defined(O_PATH)
    /* App sandboxes may search platform ancestors without reading them.
       O_PATH still pins each directory for fstat and no-follow openat. */
    parent_access = O_PATH;
#endif
    if (!path || path[0] != '/') return -1;
    current_fd = open("/", parent_access | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (current_fd < 0 || !luai_directory_entry_is_stable(current_fd)) {
        if (current_fd >= 0) close(current_fd);
        return -1;
    }
    cursor = path + 1;
    while (*cursor) {
        const char *separator = strchr(cursor, '/');
        size_t length = separator ? (size_t)(separator - cursor) : strlen(cursor);
        char component[256];
        struct stat st;
        int next_fd;
        if (length == 0) {
            cursor++;
            continue;
        }
        if (length >= sizeof(component)) {
            close(current_fd);
            return -1;
        }
        memcpy(component, cursor, length);
        component[length] = '\0';
        if ((length == 1 && component[0] == '.')
            || (length == 2 && component[0] == '.' && component[1] == '.')) {
            close(current_fd);
            return -1;
        }
        next_fd = openat(current_fd, component,
                         parent_access | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (next_fd < 0 || fstat(next_fd, &st) != 0 || !S_ISDIR(st.st_mode)
            || !luai_directory_entry_is_stable(next_fd)) {
            if (next_fd >= 0) close(next_fd);
            close(current_fd);
            return -1;
        }
        if (close(current_fd) != 0) {
            close(next_fd);
            return -1;
        }
        current_fd = next_fd;
        if (!separator) break;
        cursor = separator + 1;
    }
    return current_fd;
}

static int luai_open_private_dir_at(int parent_fd, const char *name) {
    struct stat st;
    int fd;
    if (!name || !*name || strchr(name, '/') || strchr(name, '\\')) return -1;
    if (mkdirat(parent_fd, name, 0700) != 0 && errno != EEXIST) return -1;
    fd = openat(parent_fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    if (fstat(fd, &st) != 0 || !S_ISDIR(st.st_mode)
        || st.st_uid != geteuid() || (st.st_mode & 0777) != 0700) {
        close(fd);
        return -1;
    }
    return fd;
}

static int luai_open_relative_parent(int root_fd, const char *relative,
                                     char *name, size_t name_size) {
    const char *cursor = relative;
    int current_fd = dup(root_fd);
    if (current_fd < 0 || fcntl(current_fd, F_SETFD, FD_CLOEXEC) != 0) {
        if (current_fd >= 0) close(current_fd);
        return -1;
    }
    while (*cursor) {
        const char *slash = strchr(cursor, '/');
        const char *backslash = strchr(cursor, '\\');
        const char *separator;
        size_t length;
        if (!slash) separator = backslash;
        else if (!backslash) separator = slash;
        else separator = slash < backslash ? slash : backslash;
        length = separator ? (size_t)(separator - cursor) : strlen(cursor);
        if (length == 0 || length >= name_size) {
            close(current_fd);
            return -1;
        }
        memcpy(name, cursor, length);
        name[length] = '\0';
        if (!separator) return current_fd;
        {
            int next_fd = luai_open_private_dir_at(current_fd, name);
            if (next_fd < 0 || close(current_fd) != 0) {
                if (next_fd >= 0) close(next_fd);
                return -1;
            }
            current_fd = next_fd;
        }
        cursor = separator + 1;
    }
    close(current_fd);
    return -1;
}

static int luai_remove_unsafe_existing_at(int parent_fd, const char *name) {
    struct stat st;
    if (fstatat(parent_fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0) {
        return errno == ENOENT ? 0 : -1;
    }
    if (S_ISLNK(st.st_mode)) return unlinkat(parent_fd, name, 0);
    if (!S_ISREG(st.st_mode) || st.st_uid != geteuid()) return -1;
    return 0;
}

/* Return 1 with an open matching fd, 0 for different/missing, -1 for unsafe. */
static int luai_file_matches_at(int parent_fd, const char *name,
                                const unsigned char *expected, size_t expected_size,
                                int *matching_fd) {
    struct stat st;
    unsigned char buffer[8192];
    size_t offset = 0;
    int fd = openat(parent_fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    *matching_fd = -1;
    if (fd < 0) return errno == ENOENT ? 0 : -1;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_uid != geteuid()) {
        close(fd);
        return -1;
    }
    while (offset < expected_size) {
        size_t remaining = expected_size - offset;
        size_t wanted = remaining < sizeof(buffer) ? remaining : sizeof(buffer);
        ssize_t got;
        do {
            got = read(fd, buffer, wanted);
        } while (got < 0 && errno == EINTR);
        if (got < 0 || (size_t)got != wanted
            || memcmp(buffer, expected + offset, wanted) != 0) {
            close(fd);
            return 0;
        }
        offset += wanted;
    }
    for (;;) {
        ssize_t got = read(fd, buffer, 1);
        if (got < 0 && errno == EINTR) continue;
        if (got != 0) {
            close(fd);
            return got < 0 ? -1 : 0;
        }
        break;
    }
    *matching_fd = fd;
    return 1;
}

static int luai_write_file_at(int parent_fd, const char *name,
                              const unsigned char *data, size_t size,
                              int executable) {
    char temporary[4096];
    unsigned int attempt;
    int fd = -1;
    int matching_fd = -1;
    int matches;
    size_t offset = 0;
    if (!name || !*name || strchr(name, '/') || strchr(name, '\\')) return -1;
    if (luai_remove_unsafe_existing_at(parent_fd, name) != 0) return -1;
    matches = luai_file_matches_at(parent_fd, name, data, size, &matching_fd);
    if (matches < 0) return -1;
    if (matches == 1) {
        int mode_ok = fchmod(matching_fd, executable ? 0700 : 0600);
        int close_ok = close(matching_fd);
        return mode_ok == 0 && close_ok == 0 ? 0 : -1;
    }
    for (attempt = 0; attempt < 100; ++attempt) {
        int name_length = snprintf(temporary, sizeof(temporary),
                                   ".luai-extract-%lu-%u.tmp",
                                   (unsigned long)getpid(), attempt);
        if (name_length < 0 || (size_t)name_length >= sizeof(temporary)) return -1;
        fd = openat(parent_fd, temporary,
                    O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd >= 0) break;
        if (errno != EEXIST) return -1;
    }
    if (fd < 0) return -1;
    while (offset < size) {
        ssize_t wrote = write(fd, data + offset, size - offset);
        if (wrote < 0 && errno == EINTR) continue;
        if (wrote <= 0) {
            close(fd);
            unlinkat(parent_fd, temporary, 0);
            return -1;
        }
        offset += (size_t)wrote;
    }
    {
        int persist_failed = 0;
        if (fchmod(fd, executable ? 0700 : 0600) != 0) persist_failed = 1;
        if (fsync(fd) != 0) persist_failed = 1;
        if (close(fd) != 0) persist_failed = 1;
        if (persist_failed) {
            unlinkat(parent_fd, temporary, 0);
            return -1;
        }
    }
    if (renameat(parent_fd, temporary, parent_fd, name) == 0) return 0;

    matches = luai_file_matches_at(parent_fd, name, data, size, &matching_fd);
    unlinkat(parent_fd, temporary, 0);
    if (matches == 1) {
        int mode_ok = fchmod(matching_fd, executable ? 0700 : 0600);
        int close_ok = close(matching_fd);
        return mode_ok == 0 && close_ok == 0 ? 0 : -1;
    }
    if (matching_fd >= 0) close(matching_fd);
    return -1;
}

static int luai_write_relative_file(int root_fd, const char *full_path,
                                    const char *relative,
                                    const unsigned char *data, size_t size,
                                    int executable) {
    char name[256];
    char parent[4096];
    const char *slash;
    size_t parent_length;
    int parent_fd;
    int write_result;
    parent_fd = luai_open_relative_parent(root_fd, relative, name, sizeof(name));
    if (parent_fd < 0) return -1;
    slash = strrchr(full_path, '/');
    if (!slash) {
        close(parent_fd);
        return -1;
    }
    parent_length = (size_t)(slash - full_path);
    if (parent_length == 0 || parent_length >= sizeof(parent)) {
        close(parent_fd);
        return -1;
    }
    memcpy(parent, full_path, parent_length);
    parent[parent_length] = '\0';
    write_result = luai_write_file_at(parent_fd, name, data, size, executable);
    if (close(parent_fd) != 0) return -1;
    return write_result;
}

#endif

#ifdef _WIN32
static int luai_write_file(struct luai_pinned_objects *pins, const char *bundle_dir,
                           const char *relative, const char *previous, const char *path,
                           const unsigned char *data, size_t size, int executable) {
    char parent[4096];
    char temporary[4096];
    HANDLE file = INVALID_HANDLE_VALUE;
    unsigned int attempt;
    int name_length;
    int matches;
    size_t offset = 0;
    (void)executable;
    if (luai_parent_dir(parent, sizeof(parent), path) != 0) return -1;
    if (luai_pin_relative_parents(bundle_dir, relative, previous, pins) != 0) return -1;
    matches = luai_pin_matching_file(path, data, size, pins);
    if (matches != 0) return matches == 1 ? 0 : -1;
    for (attempt = 0; attempt < 100; ++attempt) {
        name_length = snprintf(temporary, sizeof(temporary), "%s\\.luai-extract-%lu-%u.tmp", parent,
                               (unsigned long)_getpid(), attempt);
        if (name_length < 0 || (size_t)name_length >= sizeof(temporary)) return -1;
        file = luai_open_file(
            temporary,
            GENERIC_READ | GENERIC_WRITE | FILE_READ_ATTRIBUTES
                | READ_CONTROL | WRITE_DAC,
            FILE_SHARE_READ | FILE_SHARE_DELETE,
            &luai_security,
            CREATE_NEW,
            FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT,
            NULL
        );
        if (file != INVALID_HANDLE_VALUE) break;
        if (GetLastError() != ERROR_FILE_EXISTS && GetLastError() != ERROR_ALREADY_EXISTS)
            return luai_win_error("create private file", GetLastError());
    }
    if (file == INVALID_HANDLE_VALUE) return luai_win_error("reserve private file", ERROR_FILE_EXISTS);
    while (offset < size) {
        size_t remaining = size - offset;
        DWORD wanted = (DWORD)(remaining < 1048576 ? remaining : 1048576);
        DWORD wrote = 0;
        BOOL ok = WriteFile(file, data + offset, wanted, &wrote, NULL);
        if (!ok || wrote != wanted) {
            DWORD error = ok ? ERROR_WRITE_FAULT : GetLastError();
            CloseHandle(file);
            luai_delete_file(temporary);
            return luai_win_error("write private file", error);
        }
        offset += wrote;
    }
    if (!FlushFileBuffers(file)) {
        DWORD error = GetLastError();
        CloseHandle(file);
        luai_delete_file(temporary);
        return luai_win_error("flush private file", error);
    }
    if (luai_harden_private_handle(file) != 0) {
        CloseHandle(file);
        luai_delete_file(temporary);
        return -1;
    }
    if (!luai_move_file(temporary, path, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        DWORD error = GetLastError();
        CloseHandle(file);
        matches = luai_pin_matching_file(path, data, size, pins);
        luai_delete_file(temporary);
        return matches == 1 ? 0 : luai_win_error("publish private file", error);
    }
    if (!CloseHandle(file)) return -1;
    return luai_pin_matching_file(path, data, size, pins) == 1 ? 0 : -1;
}
#endif

static int luai_temp_root(char *out, size_t out_size) {
#ifdef _WIN32
    const char *value = getenv("TEMP");
    DWORD length;
    if (!value || !*value) value = getenv("TMP");
    if (!value || !*value) value = ".";
    if (out_size > (size_t)MAXDWORD) return -1;
    length = GetFullPathNameA(value, (DWORD)out_size, out, NULL);
    return length > 0 && (size_t)length < out_size ? 0 : -1;
#else
    const char *value = getenv("TMPDIR");
    char resolved[4096];
    if (!value || !*value) value = getenv("TEMP");
    if (!value || !*value) value = getenv("TMP");
    if (!value || !*value) value = "/tmp";
#if defined(__ANDROID__)
    if (strcmp(value, "/tmp") == 0) {
        char fallback[4096];
        const char *prefix = getenv("TERMUX__PREFIX");
        if (!prefix || !*prefix) prefix = getenv("PREFIX");
        if (!prefix || !*prefix) prefix = getenv("TERMUX_PREFIX");
        if (prefix && *prefix) {
            int length = snprintf(fallback, sizeof(fallback), "%s/tmp", prefix);
            if (length > 0 && (size_t)length < sizeof(fallback)
                && realpath(fallback, resolved) != NULL) {
                return strlen(resolved) < out_size
                    ? (memcpy(out, resolved, strlen(resolved) + 1), 0) : -1;
            }
        }
    }
#endif
    if (realpath(value, resolved) == NULL) return -1;
    return strlen(resolved) < out_size
        ? (memcpy(out, resolved, strlen(resolved) + 1), 0) : -1;
#endif
}

/* @RESTORE_SOURCE@ */
static const char *luai_material_root;

static int luai_extract_all(char *bundle_dir, size_t bundle_dir_size
#ifdef _WIN32
                            , struct luai_pinned_objects *pins
#endif
                            ) {
    char base[4096];
    char cache_name[128];
    char temp_root[4096];
    size_t i;
    size_t bundle_len;
    int extract_result = 0;
#ifndef _WIN32
    int temp_root_fd;
    int cache_fd;
    int payload_fd;
    struct stat material_info = {0};
#endif
#ifdef _WIN32
    if (snprintf(cache_name, sizeof(cache_name), "luainstaller-onefile") < 0) return -1;
#else
    if (snprintf(cache_name, sizeof(cache_name), "luainstaller-onefile-%lu",
                 (unsigned long)geteuid()) < 0) return -1;
#endif
    if (luai_material_root) {
#ifdef _WIN32
        DWORD length = GetFullPathNameA(luai_material_root, (DWORD)sizeof(temp_root), temp_root, NULL);
        if (!length || length >= sizeof(temp_root)) return -1;
#else
        int length;
        char resolved[4096];
        if (lstat(luai_material_root, &material_info) != 0
            || !S_ISDIR(material_info.st_mode) || S_ISLNK(material_info.st_mode)
            || realpath(luai_material_root, resolved) == NULL) return -1;
        length = snprintf(temp_root, sizeof(temp_root), "%s", resolved);
        if (length < 0 || (size_t)length >= sizeof(temp_root)) return -1;
#endif
    } else if (luai_temp_root(temp_root, sizeof(temp_root)) != 0) return -1;
    if (luai_join(base, sizeof(base), temp_root, cache_name) != 0) return -1;
    if (luai_join(bundle_dir, bundle_dir_size, base, LUAI_PAYLOAD_ID) != 0) return -1;
#ifdef _WIN32
    if (!luai_private_security()) return -1;
    if (luai_pin_absolute_chain(temp_root, pins) != 0) return -1;
    if (luai_ensure_private_dir(base) != 0
        || luai_open_pinned_directory(base, 1, pins) != 0) return -1;
    if (luai_material_root && !luai_create_directory(bundle_dir))
        return luai_win_error("create export directory", GetLastError());
    if (luai_ensure_private_dir(bundle_dir) != 0
        || luai_open_pinned_directory(bundle_dir, 1, pins) != 0) return -1;
#else
    temp_root_fd = luai_open_absolute_dir(temp_root);
    if (temp_root_fd < 0) return -1;
    if (luai_material_root) {
        struct stat opened;
        if (fstat(temp_root_fd, &opened) != 0
            || opened.st_dev != material_info.st_dev || opened.st_ino != material_info.st_ino) {
            close(temp_root_fd); return -1;
        }
    }
    cache_fd = luai_open_private_dir_at(temp_root_fd, cache_name);
    if (close(temp_root_fd) != 0) {
        if (cache_fd >= 0) close(cache_fd);
        return -1;
    }
    if (cache_fd < 0) return -1;
    if (luai_material_root && mkdirat(cache_fd, LUAI_PAYLOAD_ID, 0700) != 0) {
        close(cache_fd);
        return -1;
    }
    payload_fd = luai_open_private_dir_at(cache_fd, LUAI_PAYLOAD_ID);
    if (close(cache_fd) != 0) {
        if (payload_fd >= 0) close(payload_fd);
        return -1;
    }
    if (payload_fd < 0) return -1;
#endif
    bundle_len = strlen(bundle_dir);
    for (i = 0; i < LUAI_FILE_COUNT; ++i) {
        char target[4096];
        int write_status;
        const unsigned char *bytes = luai_files[i].data;
#ifdef LUAI_PACKED_EXPORT
        unsigned char *owned = NULL;
#endif
        if (!luai_path_is_safe_relative(luai_files[i].path)) {
            fprintf(stderr, "luainstaller-onefile: unsafe path %s\n", luai_files[i].path);
            extract_result = -1;
            break;
        }
        if (luai_join(target, sizeof(target), bundle_dir, luai_files[i].path) != 0) {
            extract_result = -1;
            break;
        }
        if (strncmp(target, bundle_dir, bundle_len) != 0 ||
            (target[bundle_len] != '\0' && target[bundle_len] != '/' && target[bundle_len] != '\\')) {
            fprintf(stderr, "luainstaller-onefile: path escapes extract root: %s\n", luai_files[i].path);
            extract_result = -1;
            break;
        }
#ifdef LUAI_PACKED_EXPORT
        if (!luai_material_root || luai_restore_material(i, &bytes, &owned) != 0) {
            free(owned);
            fprintf(stderr, "luainstaller-onefile: damaged export material %s\n", luai_files[i].path);
            extract_result = -1;
            break;
        }
#endif
#ifdef _WIN32
        write_status = luai_write_file(pins, bundle_dir, luai_files[i].path,
                                       i ? luai_files[i - 1].path : NULL, target,
                                       bytes, luai_files[i].size, luai_files[i].executable);
#else
        write_status = luai_write_relative_file(payload_fd, target, luai_files[i].path,
                                                bytes, luai_files[i].size, luai_files[i].executable);
#endif
#ifdef LUAI_PACKED_EXPORT
        free(owned);
#endif
        if (write_status != 0) {
            fprintf(stderr, "luainstaller-onefile: cannot extract %s\n", luai_files[i].path);
            extract_result = -1;
            break;
        }
    }
#ifndef _WIN32
    if (extract_result == 0 && fsync(payload_fd) != 0) {
        fprintf(stderr, "luainstaller-onefile: cannot persist extraction directory\n");
        extract_result = -1;
    }
#endif
    /* Published files belong to a shared, content-addressed cache. Another
       running instance may still need them. Each writer removes its own
       incomplete temporary file; retain all atomically published files on
       failure and let the next startup verify the entire payload again. */
#ifndef _WIN32
    if (close(payload_fd) != 0) extract_result = -1;
#endif
    return extract_result;
}

#ifdef _WIN32
static int luai_append_quoted(char *cmd, size_t cmd_size, const char *value) {
    size_t len = strlen(cmd);
    size_t i;
    if (len + 3 >= cmd_size) return -1;
    cmd[len++] = '"';
    i = 0;
    for (;;) {
        size_t backslashes = 0;
        size_t count;
        while (value[i] == '\\') {
            backslashes++;
            i++;
        }
        if (value[i] == '"') {
            count = backslashes * 2 + 1;
            if (len + count + 2 >= cmd_size) return -1;
            while (count-- > 0) cmd[len++] = '\\';
            cmd[len++] = '"';
            i++;
        } else if (value[i] == '\0') {
            count = backslashes * 2;
            if (len + count + 2 >= cmd_size) return -1;
            while (count-- > 0) cmd[len++] = '\\';
            break;
        } else {
            count = backslashes;
            if (len + count + 2 >= cmd_size) return -1;
            while (count-- > 0) cmd[len++] = '\\';
            cmd[len++] = value[i++];
        }
    }
    cmd[len++] = '"';
    cmd[len] = '\0';
    return 0;
}

#define LUAI_WATCHDOG_ARGUMENT "--luainstaller-internal-watchdog-v1"

static int luai_parse_inherited_handle(const char *text, HANDLE *handle) {
    void *value = NULL;
    int consumed = 0;
    if (!text || !handle || sscanf(text, "%p%n", &value, &consumed) != 1
        || consumed <= 0 || text[consumed] != '\0' || value == NULL) return -1;
    *handle = (HANDLE)value;
    return 0;
}

static int luai_watchdog_main(const char *parent_text, const char *job_text) {
    HANDLE parent = NULL;
    HANDLE job = NULL;
    DWORD waited;
    int result = 1;
    if (luai_parse_inherited_handle(parent_text, &parent) != 0
        || luai_parse_inherited_handle(job_text, &job) != 0) {
        fputs("luainstaller-onefile: invalid watchdog handles\n", stderr);
        return 1;
    }
    waited = WaitForSingleObject(parent, INFINITE);
    if (waited == WAIT_OBJECT_0 && TerminateJobObject(job, 1)) result = 0;
    CloseHandle(job);
    CloseHandle(parent);
    return result;
}

static int luai_start_legacy_watchdog(HANDLE job) {
    char self_path[4096];
    char command[32768] = "";
    char parent_text[2 * sizeof(void *) + 3];
    char job_text[2 * sizeof(void *) + 3];
    HANDLE process = GetCurrentProcess();
    HANDLE parent_copy = NULL;
    HANDLE job_copy = NULL;
    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    DWORD self_length;
    size_t command_length;
    size_t command_available;
    int length;
    int result = -1;
    self_length = GetModuleFileNameA(NULL, self_path, (DWORD)sizeof(self_path));
    if (self_length == 0 || (size_t)self_length >= sizeof(self_path)) return -1;
    if (!DuplicateHandle(process, process, process, &parent_copy,
                         SYNCHRONIZE, TRUE, 0)) return -1;
    if (!DuplicateHandle(process, job, process, &job_copy,
                         JOB_OBJECT_TERMINATE, TRUE, 0)) {
        CloseHandle(parent_copy);
        return -1;
    }
    length = snprintf(parent_text, sizeof(parent_text), "%p", (void *)parent_copy);
    if (length <= 0 || (size_t)length >= sizeof(parent_text)) goto cleanup;
    length = snprintf(job_text, sizeof(job_text), "%p", (void *)job_copy);
    if (length <= 0 || (size_t)length >= sizeof(job_text)) goto cleanup;
    if (luai_append_quoted(command, sizeof(command), self_path) != 0) goto cleanup;
    command_length = strlen(command);
    command_available = sizeof(command) - command_length;
    length = snprintf(command + command_length, command_available,
                      " %s %s %s", LUAI_WATCHDOG_ARGUMENT,
                      parent_text, job_text);
    if (length <= 0 || (size_t)length >= command_available) goto cleanup;
    ZeroMemory(&si, sizeof(si));
    ZeroMemory(&pi, sizeof(pi));
    si.cb = sizeof(si);
    if (!luai_spawn(self_path, command, TRUE, CREATE_NO_WINDOW, &si, &pi)) goto cleanup;
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    result = 0;

cleanup:
    CloseHandle(job_copy);
    CloseHandle(parent_copy);
    return result;
}

static int luai_run_inner(const char *exe_path, int argc, char **argv) {
    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION job_info;
    HANDLE job = NULL;
    DWORD exit_code = 1;
    DWORD job_error;
    int child_completed = 0;
    (void)argc;
    (void)argv;
    ZeroMemory(&si, sizeof(si));
    ZeroMemory(&pi, sizeof(pi));
    ZeroMemory(&job_info, sizeof(job_info));
    si.cb = sizeof(si);
    job = CreateJobObjectA(NULL, NULL);
    if (!job) {
        fprintf(stderr, "luainstaller-onefile: cannot create child-containment job\n");
        return 1;
    }
    job_info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation,
                                 &job_info, sizeof(job_info))) {
        job_error = GetLastError();
        if ((job_error != ERROR_INVALID_PARAMETER && job_error != ERROR_NOT_SUPPORTED)
            || luai_start_legacy_watchdog(job) != 0) {
            fprintf(stderr, "luainstaller-onefile: cannot configure child-containment job\n");
            CloseHandle(job);
            return 1;
        }
    }
    if (!luai_spawn(exe_path, NULL, FALSE, CREATE_SUSPENDED, &si, &pi)) {
        fprintf(stderr, "luainstaller-onefile: cannot start inner launcher\n");
        CloseHandle(job);
        return 1;
    }
    if (!AssignProcessToJobObject(job, pi.hProcess)) {
        fprintf(stderr, "luainstaller-onefile: cannot contain inner launcher\n");
        goto cleanup;
    }
    if (ResumeThread(pi.hThread) == (DWORD)-1) {
        fprintf(stderr, "luainstaller-onefile: cannot resume inner launcher\n");
        goto cleanup;
    }
    if (WaitForSingleObject(pi.hProcess, INFINITE) != WAIT_OBJECT_0
        || !GetExitCodeProcess(pi.hProcess, &exit_code)) {
        fprintf(stderr, "luainstaller-onefile: cannot wait for inner launcher\n");
        goto cleanup;
    }
    child_completed = 1;

cleanup:
    if (!child_completed) {
        TerminateProcess(pi.hProcess, 1);
        WaitForSingleObject(pi.hProcess, INFINITE);
        exit_code = 1;
    }
    if (!TerminateJobObject(job, 1)) {
        fprintf(stderr, "luainstaller-onefile: cannot terminate child-containment job\n");
        exit_code = 1;
    }
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    CloseHandle(job);
    return (int)exit_code;
}
#else
static int luai_run_inner(char *exe_path, int argc, char **argv) {
    char **child_argv = (char **)calloc((size_t)argc + 1, sizeof(char *));
    int i;
    if (!child_argv) return 1;
    child_argv[0] = argc > 0 && argv[0] != NULL ? argv[0] : exe_path;
    for (i = 1; i < argc; ++i) child_argv[i] = argv[i];
    child_argv[argc] = NULL;
    execv(exe_path, child_argv);
    perror("luainstaller-onefile: execv");
    free(child_argv);
    return 127;
}
#endif

int main(int argc, char **argv) {
    char bundle_dir[4096];
    char exe_path[4096];
    if (argc > 1 && strcmp(argv[1], "--luainstaller-extract") == 0) {
        if (argc != 3 || !argv[2][0]) {
            fputs("usage: application --luainstaller-extract <existing directory>\n", stderr);
            return 64;
        }
        luai_material_root = argv[2];
    }
#ifdef _WIN32
    struct luai_pinned_objects pins = { NULL, 0, 0 };
    int result;
    if (argc == 4 && strcmp(argv[1], LUAI_WATCHDOG_ARGUMENT) == 0) {
        return luai_watchdog_main(argv[2], argv[3]);
    }
    if (luai_extract_all(bundle_dir, sizeof(bundle_dir), &pins) != 0) {
        luai_close_pins(&pins);
#else
    if (luai_extract_all(bundle_dir, sizeof(bundle_dir)) != 0) {
#endif
        fputs("luainstaller-onefile: extraction failed\n", stderr);
        return 1;
    }
    if (luai_material_root) {
#ifdef _WIN32
        luai_close_pins(&pins);
#endif
        puts(bundle_dir);
        return 0;
    }
    if (luai_join(exe_path, sizeof(exe_path), bundle_dir, LUAI_INNER_EXE) != 0) {
        fputs("luainstaller-onefile: inner path is too long\n", stderr);
#ifdef _WIN32
        luai_close_pins(&pins);
#endif
        return 1;
    }
#ifdef _WIN32
    result = luai_run_inner(exe_path, argc, argv);
    luai_close_pins(&pins);
    return result;
#else
    return luai_run_inner(exe_path, argc, argv);
#endif
}
]=]

local function generateExtractorSource(inner_exe, app)
    local lines = {}
    lines[#lines + 1] = [[/* Generated by luainstaller.
 *
 * This is the exact extractor translation unit used for the onefile wrapper.
 * payload.inc is generated from the extracted payload files: sort normalized
 * safe relative paths bytewise; record path, executable mode, unsigned 64-bit
 * size, and exact bytes; then SHA-256 that concatenation for LUAI_PAYLOAD_ID.
 * The luainstaller source revision and RELINKING.adoc contain the generator.
 */]]
    lines[#lines + 1] = "#ifndef _WIN32"
    lines[#lines + 1] = "#if defined(__APPLE__) && defined(__MACH__)"
    lines[#lines + 1] = "#define _DARWIN_C_SOURCE 1"
    lines[#lines + 1] = "#endif"
    lines[#lines + 1] = "#define _POSIX_C_SOURCE 200809L"
    lines[#lines + 1] = "#define _XOPEN_SOURCE 700"
    lines[#lines + 1] = "#endif"
    lines[#lines + 1] = "#include <stddef.h>"
    lines[#lines + 1] = "struct luai_embedded_file {"
    lines[#lines + 1] = "    const char *path;"
    lines[#lines + 1] = "    const unsigned char *data;"
    lines[#lines + 1] = "    size_t size;"
    lines[#lines + 1] = "    int executable;"
    lines[#lines + 1] = "};"
    lines[#lines + 1] = "#define LUAI_INNER_EXE " .. cString(inner_exe)
    lines[#lines + 1] = '#include "payload.inc"'
    local source = EXTRACTOR_TEMPLATE
    if app and app.compression == "zlib" then
        source = source:gsub("/%* @RESTORE_SOURCE@ %*/", function()
            return require("luainstaller.compression").restoreSource
        end)
    end
    lines[#lines + 1] = app and app.windows_subsystem == "gui"
        and ("#define LUAI_OUTER_GUI 1\n" .. require("luainstaller.launcher").guiErrors(source))
        or source
    return table.concat(lines, "\n\n")
end

local function generatePayloadInclude(files, payload_id, write, packed)
    emitFileArrays(files, write)
    if packed then
        write("\n")
        require("luainstaller.compression").emitTable(files, write)
    end
    local lines = { "" }
    lines[#lines + 1] = "#define LUAI_PAYLOAD_ID " .. cString(payload_id)
    lines[#lines + 1] = "#define LUAI_FILE_COUNT " .. tostring(#files)
    lines[#lines + 1] = "static const struct luai_embedded_file luai_files[] = {"
    for i, file in ipairs(files) do
        lines[#lines + 1] = string.format(
            "    { %s, luai_file_%d, %d, %d },",
            cString(file.path),
            i,
            file.size,
            file.executable and 1 or 0
        )
    end
    lines[#lines + 1] = "};"
    write(table.concat(lines, "\n\n") .. "\n")
end

local function serializePayloadFiles(files)
    local lines = {
        "-- generated by luainstaller",
        "return {",
    }
    for _, file in ipairs(files) do
        lines[#lines + 1] = string.format(
            "    { path = %q, executable = %s },",
            file.path,
            file.executable and "true" or "false"
        )
    end
    lines[#lines + 1] = "}"
    lines[#lines + 1] = ""
    return table.concat(lines, "\n")
end

local function compileExtractor(c_path, exe_path, profile, opts, stage_dir)
    local compiler, compiler_err = toolchain.resolveCompiler(opts)
    if not compiler then return compiler_err end
    if compiler.host.os ~= profile.target_os
        or platform.normalizeArch(compiler.host.arch) ~= profile.target_arch then
        return makeError("UnsupportedPlatformError",
            "Onefile extractor compiler must target the native host", {
                host_os = compiler.host.os,
                host_arch = compiler.host.arch,
                target_os = profile.target_os,
                target_arch = profile.target_arch,
            })
    end
    local ok, output, command = toolchain.compileStandalone(
        compiler,
        c_path,
        exe_path,
        { work_dir = dirname(c_path), application = opts.manifest,
            objects = require("luainstaller.native_build").objects(opts.manifest, stage_dir, true) }
    )
    if not ok then
        return makeError("CompilationFailedError", "Onefile extractor compilation failed", {
            command = command,
            output = output,
        })
    end
    if profile.target_os ~= "windows" then
        local chmod_ok, chmod_output = fs.setExecutable(exe_path)
        if not chmod_ok then
            return makeError("FilesystemError", "Cannot mark onefile output executable", {
                path = exe_path,
                output = chmod_output,
            })
        end
    end
    return nil
end

local function storeMaterials(stage_dir, staged, limit, packer, linked)
    local files, identity = collectFiles(stage_dir, nil, limit)
    if not files then return nil, identity end
    if staged.materials and staged.materials.id ~= identity then
        return nil, makeError("SourceChangedError", "Relink materials changed before the fallback link")
    end
    staged.materials = require("luainstaller.compression").store(files, identity, packer, linked)
    local payload_path = path.join(stage_dir, ".luai/build/payload.inc")
    local written, write_error = fs.writeChunks(payload_path, function(write)
        generatePayloadInclude(files, identity, write, packer)
    end, math.min(1073741824, (limit or 134217728) * 7))
    if not written then return nil, type(write_error) == "table" and result.fromThrown(write_error)
        or makeError("FilesystemError", "Cannot embed relinking materials", {path=payload_path, cause=write_error}) end
    return true
end

local function noExtractSource(stage_dir, staged, limit, packer)
    local material_dir = path.join(stage_dir, ".luai/build")
    -- Avoid rewriting identifiers inside user-supplied module names.
    local glue = [[#if defined(_MSC_VER) && !defined(_CRT_SECURE_NO_WARNINGS)
#define _CRT_SECURE_NO_WARNINGS
#endif
#define main luai_materials_main
#define luai_gui_error luai_materials_gui_error
#include "materials-export.c"
#undef luai_gui_error
#undef main
#define main luai_program_main
#include "launcher.c"
#undef main
#ifdef LUAI_PACKED_EXPORT
static const unsigned char *luai_bootstrap_view(size_t *size) {
    *size = luai_bootstrap_size;
    return luai_bootstrap;
}
#endif
int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "--luainstaller-extract") == 0)
        return luai_materials_main(argc, argv);
    return luai_program_main(argc, argv);
}
]]
    local source_path = path.join(material_dir, "no-extract.c")
    local export_source = generateExtractorSource("application", staged.manifest)
    local err = writeFile(path.join(material_dir, "materials-export.c"), export_source)
        or writeFile(source_path, glue)
        or writeFile(path.join(material_dir, "payload-files.lua"), "return {}\n")
    if err then return nil, err end
    local linked
    if packer and packer.share and staged.manifest.windows_resource then
        linked, err = readFile(staged.executable, limit)
        if not linked then return nil, err end
    end
    local removed, remove_error = fs.removeFile(staged.executable)
    if not removed then return nil, makeError("FilesystemError", "Cannot remove the intermediate program", {
        path=staged.executable, cause=remove_error,
    }) end
    local manifest_path = path.join(material_dir, "payload-files.lua")
    local provisional, provisional_error = collectFiles(stage_dir, nil, limit, true)
    if not provisional then return nil, provisional_error end
    err = writeFile(manifest_path, serializePayloadFiles(provisional))
    if err then return nil, err end
    provisional = nil
    local written, failure = storeMaterials(stage_dir, staged, limit, packer, linked)
    if not written then return nil, failure end
    return source_path
end

local function selectFileMode(opts, profile)
    local requested = opts.onefile_mode or "auto"
    if requested == "extract" then return "extract", nil, nil, "requested-extract" end
    if next(opts.dependencies.ffi_libraries or {}) then
        if requested == "auto" then return "extract", nil, nil, "ffi-libraries" end
        return nil, makeError("UnsupportedOnefileModeError", "FFI libraries require extract mode", {
            onefile_mode=requested, reason="ffi-libraries",
        })
    end
    if #(opts.dependencies.libraries or {}) > 0 then
        if requested == "auto" then return "extract", nil, nil, "native-modules" end
        return nil, makeError("UnsupportedOnefileModeError", "Native C modules require extract mode", {
            onefile_mode=requested, reason="native-modules",
        })
    end
    for _, kind in ipairs({"shared_libraries", "data"}) do
        local first = (opts.dependencies[kind] or {})[1]
        if first then
            local reason = kind == "data" and "data-files" or "shared-libraries"
            if requested == "auto" then return "extract", nil, nil, reason end
            return nil, makeError("UnsupportedOnefileModeError", first.name .. " requires extract mode", {
                onefile_mode=requested, reason=reason, source_path=first.source_path,
                destination_path=first.destination_path,
            })
        end
    end
    local static, static_error = toolchain.resolve({target_os=profile.target_os,
        target_arch=profile.target_arch, lua_prefix=opts.lua_prefix,
        lua=opts.lua, cc=opts.cc, cc_family=opts.cc_family, system_dlls=opts.system_dlls,
        lua_version=opts.manifest and opts.manifest.lua,
        require_static=true})
    if static then
        local native = #(opts.dependencies.static_modules or {}) > 0
        return "no-extract", nil, static, native and "static-modules" or "pure-lua-static"
    end
    if requested == "auto" then return "extract", nil, nil, "static-lua-unavailable" end
    return nil, makeError("StaticLuaUnavailableError",
        "No matching static Lua runtime; use extract mode or install a matching static Lua archive", {
            onefile_mode=requested, cause=static_error and static_error.error,
        })
end

local function linkProgram(config, manifest, source, executable, work, root)
    local compiled, output, command = toolchain.compile(config, source, executable, {
        work_dir=work, exporter=true, application=manifest,
        libraries=manifest and manifest.link_libraries,
        objects=require("luainstaller.native_build").objects(manifest, root),
    })
    if not compiled then
        return makeError("CompilationFailedError", "Cannot compile the non-extracting program", {
            output=output, command=command,
        })
    end
end

-- The final link can move or transform a section. Only publish shared storage
-- if *both* images reproduce the original object, regardless of their RVAs.
local function verifySharedResource(packer, staged, executable, limit, root)
    local object, err = readFile(path.join(root, packer.resource), limit)
    if not object then return err end
    local image, image_err = readFile(executable, 1073741824)
    if not image then return image_err end
    local span, reason = require("luainstaller.binary_info").resourceSpan(object, image)
    if span then return end

    local payload = path.join(root, ".luai/build/payload.inc")
    if not fs.removeFile(payload) or not fs.removeFile(executable) then
        return makeError("FilesystemError", "Cannot replace the provisional resource link", {path=executable})
    end
    packer.resource, packer.resource_fallback = nil, "final-" .. reason
    local _, failure = storeMaterials(root, staged, limit, packer)
    return failure
end

local function bundleOnefile(opts, lifecycle)
    opts = opts or {}
    local profile, profile_err = platform.profile({
        target_os = opts.target_os,
        target_arch = opts.target_arch,
        lua_prefix = opts.lua_prefix,
    })
    if not profile then return profile_err end
    local out_path = outputPath(opts, profile)
    lifecycle.output_path = out_path
    local output_err = validateOutputPath(out_path)
    if output_err then
        return output_err
    end
    local parent_snapshot, parent_error = fs.guardOutputParents(out_path)
    if not parent_snapshot then
        return makeError("InvalidOutputError", "Onefile output has an unsafe ancestor", {
            path=out_path, cause=parent_error,
        })
    end
    local target_ok, target_reason = validateTargetRelative(basename(out_path), profile.target_os)
    if not target_ok then
        return makeError("InvalidOptionsError", "Onefile output name is not portable for the target", {
            path = out_path,
            target_path = basename(out_path),
            target_os = profile.target_os,
            reason = target_reason,
        })
    end
    local selected_mode, selection_error, static_toolchain, selection_reason = selectFileMode(opts, profile)
    if not selected_mode then return selection_error end
    local packer
    if opts.manifest and opts.manifest.compression == "zlib" then
        if selected_mode ~= "no-extract" then
            return makeError("UnsupportedOnefileModeError", "zlib compression requires no-extract mode", {
                option="compression", reason=selection_reason, onefile_mode=selected_mode,
            })
        end
    end
    if opts.manifest then opts.manifest.onefile_mode = selected_mode end
    local work_dir, work_err = createPrivateDirectory("onefile-work")
    if not work_dir then
        return work_err
    end
    lifecycle.work_dir = work_dir
    local stage_dir = normalizePath(work_dir .. "/inner")
    local build_dir = normalizePath(work_dir .. "/build")
    local c_path = normalizePath(build_dir .. "/extractor.c")
    local err = ensureDirectory(build_dir)
    if err then
        return cleanupDirectory(work_dir, err)
    end

    if opts.manifest and opts.manifest.compression == "zlib" then
        packer, err = require("luainstaller.compression").prepare(static_toolchain, build_dir, opts.manifest)
        if not packer then return cleanupDirectory(work_dir, err) end
    end
    local staged = bundler.bundleOnedir({
        packer = packer,
        native_toolchain = static_toolchain,
        -- Extracting applications may still link a static-only Lua prefix.
        static_fallback = selected_mode == "extract" and selection_reason ~= "static-lua-unavailable",
        entry = opts.entry,
        max_source_bytes = opts.max_source_bytes,
        max_bundle_bytes = opts.max_bundle_bytes,
        out = stage_dir,
        target_os = opts.target_os,
        target_arch = opts.target_arch,
        lua_prefix = opts.lua_prefix,
        lua = opts.lua,
        cc = opts.cc,
        cc_family = opts.cc_family,
        system_dlls = opts.system_dlls,
        dependencies = opts.dependencies,
        trace = opts.trace,
        manifest = opts.manifest,
        before_publish = opts.before_publish,
        additional_distribution_files = opts.additional_distribution_files,
    })
    if not staged.ok then
        return cleanupDirectory(work_dir, staged)
    end

    local stage_root = normalizePath(absolutePath(stage_dir))
    local staged_executable = normalizePath(absolutePath(staged.executable))
    if not path.isWithin(staged_executable, stage_root)
        or staged_executable == stage_root then
        return cleanupDirectory(work_dir, makeError(
            "FilesystemError", "Staged executable escapes the onefile payload root", {
                executable = staged_executable,
                root = stage_root,
            }
        ))
    end
    if selected_mode == "no-extract" then
        c_path, err = noExtractSource(stage_dir, staged, opts.max_bundle_bytes, packer)
        if not c_path then return cleanupDirectory(work_dir, err) end
    else
        local inner_exe = staged_executable:sub(#stage_root + 2)
        local c_source = generateExtractorSource(inner_exe, opts.manifest)
        local corresponding_c_path = normalizePath(
            stage_dir .. "/.luai/build/extractor.c"
        )
        err = ensureDirectory(dirname(corresponding_c_path))
        if not err then
            err = writeFile(corresponding_c_path, c_source)
        end
        if err then
            return cleanupDirectory(work_dir, err)
        end

        local payload_manifest_path = normalizePath(
            stage_dir .. "/.luai/build/payload-files.lua"
        )
        err = writeFile(payload_manifest_path, "-- generated by luainstaller\nreturn {}\n")
        if err then
            return cleanupDirectory(work_dir, err)
        end
        local provisional_files, provisional_err = collectFiles(stage_dir, profile.target_os, opts.max_bundle_bytes, true)
        if not provisional_files then
            return cleanupDirectory(work_dir, provisional_err)
        end
        err = writeFile(payload_manifest_path, serializePayloadFiles(provisional_files))
        if err then
            return cleanupDirectory(work_dir, err)
        end

        provisional_files = nil
        local files, payload_id = collectFiles(stage_dir, profile.target_os, opts.max_bundle_bytes)
        if not files then
            return cleanupDirectory(work_dir, payload_id)
        end

        local payload_path = normalizePath(build_dir .. "/payload.inc")
        local payload_written, payload_error = fs.writeChunks(payload_path, function(write)
            generatePayloadInclude(files, payload_id, write)
        end, math.min(1073741824, (opts.max_bundle_bytes or 134217728) * 7))
        if not payload_written then
            err = type(payload_error) == "table" and result.fromThrown(payload_error)
                or makeError("FilesystemError", "Cannot generate embedded payload", {path=payload_path, cause=payload_error})
        end
        if err then
            return cleanupDirectory(work_dir, err)
        end
        err = writeFile(c_path, c_source)
        if err then
            return cleanupDirectory(work_dir, err)
        end

    end

    local output_parent = dirname(out_path)
    err = ensureDirectory(output_parent)
    local output_stage
    if not err then
        output_stage, err = createPrivateDirectory("luai-output", output_parent)
        lifecycle.output_stage = output_stage
    end
    local staged_exe = output_stage and normalizePath(output_stage .. "/artifact" .. (profile.executable_suffix or "")) or nil
    if not err then
        if selected_mode == "no-extract" then
            err = linkProgram(static_toolchain, opts.manifest, c_path, staged_exe, build_dir, stage_dir)
            if not err and packer and packer.resource then
                err = verifySharedResource(packer, staged, staged_exe, opts.max_bundle_bytes, stage_dir)
                if not err and packer.resource_fallback then
                    err = linkProgram(static_toolchain, opts.manifest, c_path, staged_exe, build_dir, stage_dir)
                end
            end
            -- The probe proved the Lua link; the final program must import only
            -- Windows system DLLs as well, since nothing is extracted beside it.
            if not err and profile.target_os == "windows" then
                local image_ok, image_error = toolchain.verifyStaticWindowsImage(staged_exe, {
                    system_dlls = static_toolchain.system_dlls,
                    max_bytes = 1073741824,
                    label = "executable",
                })
                if not image_ok then
                    err = makeError("ToolchainError",
                        "The single-file program would need a DLL that is not part of Windows", {
                            path=out_path, cause=image_error,
                        })
                end
            end
        else
            err = compileExtractor(c_path, staged_exe, profile, opts, stage_dir)
        end
    end
    local published = false
    if not err then
        local parents_ok, parents_error = fs.guardOutputParents(out_path, parent_snapshot)
        if not parents_ok then
            err = makeError("InvalidOutputError", "Output ancestor changed before publication", {
                path=out_path, cause=parents_error,
            })
        end
    end
    if not err then
        -- Don't replace an output created by another process during the build.
        if opts.before_publish then
            local verified = opts.before_publish()
            if not verified.ok then err = verified end
        end
    end
    if not err then
        local committed, publish_output = fs.publishFile(staged_exe, out_path)
        if not committed then
            if pathExists(out_path) or isSymlink(out_path) then
                err = makeError("InvalidOutputError", "Onefile output appeared while the bundle was being built", {
                    path = out_path,
                    output = publish_output,
                })
            else
                err = makeError("FilesystemError", "Cannot publish onefile output atomically", {
                    path = out_path,
                    staging_path = staged_exe,
                    output = publish_output,
                })
            end
        else
            published = true
            lifecycle.committed = true
        end
    end
    if output_stage then
        err = cleanupDirectory(output_stage, err)
    end
    err = cleanupDirectory(work_dir, err)
    if err then
        if published and err.error then
            err.error.cleanup_path = err.error.cleanup_path or err.error.path
            err.error.committed = true
            err.error.output_path = out_path
            err.error.path = out_path
        end
        return err
    end

    return {
        ok = true,
        action = "bundle",
        mode = "onefile",
        onefile_mode = selected_mode,
        selection_reason = selection_reason,
        materials = staged.materials,
        entry = opts.entry,
        out = out_path,
        executable = out_path,
        manifest = opts.manifest,
        warnings = staged.warnings,
        toolchain = staged.toolchain,
    }
end

function M.bundleOnefile(opts)
    local lifecycle = {}
    local called, built = xpcall(function() return bundleOnefile(opts, lifecycle) end,
        function(failure) return failure end)
    if called then return built end
    local failure
    if type(built) == "table" then
        failure = result.fromThrown(built, "BuildFailedError")
    else
        local interrupted = tostring(built):lower():find("interrupted", 1, true) ~= nil
        failure = makeError(interrupted and "InterruptedError" or "BuildFailedError",
            interrupted and "Build interrupted" or "Single-file build was interrupted", {cause=tostring(built)})
    end
    failure.error.output_path = lifecycle.output_path
    failure.error.committed = lifecycle.committed or nil
    for _, directory in ipairs({lifecycle.output_stage or false, lifecycle.work_dir or false}) do
        if directory then
            local cleaned, cleanup_result = pcall(cleanupDirectory, directory, failure)
            if not cleaned then
                failure.error.cleanup_error = tostring(cleanup_result)
                failure.error.cleanup_path = directory
            end
        end
    end
    return failure
end

return M
