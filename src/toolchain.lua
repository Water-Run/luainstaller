--[[
Native compiler and Lua runtime discovery for luainstaller.

Author:
    WaterRun
File:
    toolchain.lua
Date:
Updated:
    2026-12-15
]]

local compat = require("luainstaller.compat")
local lua_abi = require("luainstaller.lua_abi")
local binary_info = require("luainstaller.binary_info")
local fs = require("luainstaller.fs")
local native_profile = require("luainstaller.native_profile")
local path = require("luainstaller.path")
local platform = require("luainstaller.platform")
local process = require("luainstaller.process")
local result = require("luainstaller.result")

local M = {}

local IS_WINDOWS = package.config:sub(1, 1) == "\\"
local makeError = result.error
local normalizePath = path.normalize

-- External commands must not hang a build forever (compilers waiting on
-- stdin or license servers are the classic case). LUAI_CMD_TIMEOUT overrides
-- the compile default; probe runs keep a tighter bound.
local COMPILE_TIMEOUT_SECONDS = 900
local PROBE_TIMEOUT_SECONDS = 120
-- VS 2019 16.11 can report C5105 from the Windows 10 SDK's own winbase.h.
-- Keep project warnings strict while excluding that toolchain-header defect.
-- Generated sources intentionally stay within portable C99.  Do not require
-- MSVC's much newer /std:c11 switch: Lua itself still builds with toolchains
-- used for legacy Windows targets, including the XP-capable MinGW/MSVC era.
local MSVC_COMPILE_FLAGS = { "/nologo", "/W4", "/WX", "/wd5105", "/MT" }
local PORTABLE_C_FLAGS = {
    "-std=c99", "-Wall", "-Wextra", "-Werror=implicit-function-declaration",
}

-- Only the official API used by our generated sources belongs here. Keep
-- lua_State opaque and avoid lua_Number/lua_Integer: their configured widths
-- cannot be inferred from the runtime version. Signatures and macros follow
-- lua.org/source/{5.1,5.2,5.3,5.4,5.5}/{lua.h,lauxlib.h,lualib.h}.html.
local LUA_MIN_HEADER = [=[
#ifndef LUAI_LUA_MIN_H
#define LUAI_LUA_MIN_H

#include <stddef.h>
#define LUAI_LUA_ABI @LUA_ABI@

typedef struct lua_State lua_State;
typedef int (*lua_CFunction)(lua_State *L);

void lua_close(lua_State *L);
int lua_gettop(lua_State *L);
void lua_settop(lua_State *L, int idx);
int lua_type(lua_State *L, int idx);
const char *lua_tolstring(lua_State *L, int idx, size_t *len);
const char *lua_pushfstring(lua_State *L, const char *fmt, ...);
void lua_pushcclosure(lua_State *L, lua_CFunction fn, int n);
void lua_createtable(lua_State *L, int narr, int nrec);
void lua_rawset(lua_State *L, int idx);
void lua_setfield(lua_State *L, int idx, const char *k);
int luaL_callmeta(lua_State *L, int obj, const char *e);
int luaL_loadstring(lua_State *L, const char *s);
lua_State *luaL_newstate(void);
#if LUAI_LUA_ABI == 505
void luaL_openselectedlibs(lua_State *L, int load, int preload);
#define luaL_openlibs(L) luaL_openselectedlibs(L, ~0, 0)
#else
void luaL_openlibs(lua_State *L);
#endif

#if LUAI_LUA_ABI == 501
void lua_pushlstring(lua_State *L, const char *s, size_t len);
void lua_pushstring(lua_State *L, const char *s);
void lua_getfield(lua_State *L, int idx, const char *k);
void lua_call(lua_State *L, int nargs, int nresults);
int lua_pcall(lua_State *L, int nargs, int nresults, int errfunc);
int luaL_loadbuffer(lua_State *L, const char *buff, size_t sz, const char *name);
#define lua_getglobal(L,s) lua_getfield(L, -10002, (s))
#define lua_setglobal(L,s) lua_setfield(L, -10002, (s))
#define lua_pushliteral(L,s) lua_pushlstring(L, "" s, sizeof(s) - 1)
#else
const char *lua_pushlstring(lua_State *L, const char *s, size_t len);
const char *lua_pushstring(lua_State *L, const char *s);
void lua_setglobal(lua_State *L, const char *name);
int luaL_loadbufferx(lua_State *L, const char *buff, size_t sz,
                     const char *name, const char *mode);
void luaL_traceback(lua_State *L, lua_State *L1, const char *msg, int level);
#if LUAI_LUA_ABI == 502
void lua_getglobal(lua_State *L, const char *name);
void lua_getfield(lua_State *L, int idx, const char *k);
void lua_callk(lua_State *L, int nargs, int nresults, int ctx, lua_CFunction k);
int lua_pcallk(lua_State *L, int nargs, int nresults, int errfunc,
               int ctx, lua_CFunction k);
#else
typedef ptrdiff_t lua_KContext;
typedef int (*lua_KFunction)(lua_State *L, int status, lua_KContext ctx);
int lua_getglobal(lua_State *L, const char *name);
int lua_getfield(lua_State *L, int idx, const char *k);
void lua_callk(lua_State *L, int nargs, int nresults,
               lua_KContext ctx, lua_KFunction k);
int lua_pcallk(lua_State *L, int nargs, int nresults, int errfunc,
               lua_KContext ctx, lua_KFunction k);
#endif
#define lua_call(L,n,r) lua_callk(L, (n), (r), 0, NULL)
#define lua_pcall(L,n,r,f) lua_pcallk(L, (n), (r), (f), 0, NULL)
#define luaL_loadbuffer(L,s,sz,n) luaL_loadbufferx(L, (s), (sz), (n), NULL)
#define lua_pushliteral(L,s) lua_pushstring(L, "" s)
#endif

#define LUA_MULTRET (-1)
#define LUA_OK 0
#define LUA_ERRSYNTAX 3
#define LUA_TSTRING 4
#define LUA_TTABLE 5
#define LUA_TFUNCTION 6
#define lua_pop(L,n) lua_settop(L, -(n)-1)
#define lua_tostring(L,i) lua_tolstring(L, (i), NULL)
#define lua_istable(L,n) (lua_type(L, (n)) == LUA_TTABLE)
#define lua_isfunction(L,n) (lua_type(L, (n)) == LUA_TFUNCTION)
#define lua_pushcfunction(L,f) lua_pushcclosure(L, (f), 0)
#define luaL_dostring(L,s) (luaL_loadstring(L, (s)) || lua_pcall(L, 0, LUA_MULTRET, 0))

@RUNTIME_PREPARE@
#endif
]=]

-- MSVC delay imports let main select the adjacent DLL by its full path before
-- any Lua call. An application directory containing ';' cannot be represented
-- in Windows' ordinary DLL search-path list.
local WINDOWS_RUNTIME_PREPARE = [=[
#if defined(_WIN32) && defined(_MSC_VER) && defined(LUAI_EXECUTABLE)
#include <windows.h>
#include <stdio.h>
#include <string.h>
#pragma comment(lib, "delayimp.lib")
#ifdef LUAI_GUI
#define LUAI_DLL_ERROR(...) luai_gui_error(__VA_ARGS__)
#else
#define LUAI_DLL_ERROR(...) fprintf(stderr, __VA_ARGS__)
#endif
static int luai_prepare_runtime(void)
{
    wchar_t filename[32768];
    static const wchar_t dll_name[] = L@LUA_DLL@;
    DWORD length = GetModuleFileNameW(NULL, filename, 32768);
    size_t offset = (size_t)length;
    if (!length || length >= 32768) {
        LUAI_DLL_ERROR("luainstaller: cannot locate the executable's Lua runtime\n");
        return 0;
    }
    while (offset && filename[offset - 1] != L'\\' && filename[offset - 1] != L'/') --offset;
    if (!offset || offset + sizeof(dll_name) / sizeof(dll_name[0]) > 32768) {
        LUAI_DLL_ERROR("luainstaller: Lua runtime path is too long\n");
        return 0;
    }
    memcpy(filename + offset, dll_name, sizeof(dll_name));
    if (!LoadLibraryExW(filename, NULL, 0)) {
        LUAI_DLL_ERROR("luainstaller: cannot load %ls beside the executable (Windows error %lu)\n",
            dll_name, (unsigned long)GetLastError());
        return 0;
    }
    return 1;
}
#define LUAI_PREPARE_RUNTIME() if (!luai_prepare_runtime()) return 70
#else
#define LUAI_PREPARE_RUNTIME() ((void)0)
#endif
]=]
local configured_timeout = tonumber(os.getenv("LUAI_CMD_TIMEOUT"))
local function compileTimeout()
    if type(configured_timeout) == "number" and configured_timeout > 0 then
        return configured_timeout
    end
    return COMPILE_TIMEOUT_SECONDS
end
local function probeTimeout()
    if type(configured_timeout) == "number" and configured_timeout > 0 then
        return configured_timeout
    end
    return PROBE_TIMEOUT_SECONDS
end

local function trimmed(value)
    return (tostring(value or ""):gsub("%s+$", ""))
end

local function copyList(values)
    local copied = {}
    for _, value in ipairs(values or {}) do copied[#copied + 1] = value end
    return copied
end

local function luaVersionInfo(configured)
    local info, err = lua_abi.validateInfo(configured)
    if not info then
        return nil, makeError("UnsupportedLuaVersionError", err, {
            lua_version = configured and configured.version,
        })
    end
    return info
end

local function versionMatches(value, lua_version)
    if lua_version.kind == "luajit" then
        return trimmed(value):match("^2%.1[%.%-%+]") ~= nil or trimmed(value) == "2.1"
    end
    local expected = string.format("%d.%d", lua_version.major, lua_version.minor)
    value = trimmed(value)
    if value == expected then return true end
    local escaped = expected:gsub("%.", "%%.")
    return value:match("^" .. escaped .. "[%.%-%+][0-9A-Za-z%.%-%+]*$") ~= nil
end

local function safeFlagTokens(raw)
    local tokens = {}
    for token in tostring(raw or ""):gmatch("%S+") do
        if token:find("[\n\r;&|`$()<>]")
            or not token:match("^[%w%+%,%./=:_@%%%-]+$") then
            return nil, makeError("ToolchainError", "Toolchain flags contain unsafe characters", {
                token = token,
            })
        end
        tokens[#tokens + 1] = token
    end
    return tokens
end

local function compilerFamily(command)
    local name = path.basename(command):lower()
    if name == "cl" or name == "cl.exe"
        or name == "clang-cl" or name == "clang-cl.exe" then
        return "msvc"
    end
    if name:find("clang", 1, true) then return "clang" end
    if name:find("gcc", 1, true) or name == "cc" then return "gcc" end
    return "cc"
end

local WINDOWS_MACHINES = {
    x86 = "X86",
    x86_64 = "X64",
    arm = "ARM",
    arm64 = "ARM64",
}

local function windowsMachine(arch)
    return WINDOWS_MACHINES[platform.normalizeArch(arch)]
end

local function windowsVersionDefines(arch, family)
    local normalized = platform.normalizeArch(arch)
    -- Desktop x86/x64 artifacts use the XP API surface. Windows on ARM did
    -- not exist on XP, so its first generally usable desktop baseline is 6.2.
    local version = (normalized == "arm" or normalized == "arm64")
        and "0x0602" or "0x0501"
    if family == "msvc" then
        return { "/D_WIN32_WINNT=" .. version, "/DWINVER=" .. version }
    end
    return { "-D_WIN32_WINNT=" .. version, "-DWINVER=" .. version }
end

local WINDOWS_SUBSYSTEM_VERSIONS = {
    x86 = { major = "5", minor = "1", msvc = "5.01" },
    x86_64 = { major = "5", minor = "2", msvc = "5.02" },
    arm = { major = "6", minor = "2", msvc = "6.02" },
    arm64 = { major = "6", minor = "2", msvc = "6.02" },
}

local function windowsSubsystemFlags(arch, family, requested)
    if requested then
        if requested ~= "5.0" or platform.normalizeArch(arch) ~= "x86" or family == "msvc" then return nil end
        return {"-Wl,--major-os-version,5,--minor-os-version,0,--major-subsystem-version,5,--minor-subsystem-version,0"}
    end
    local version = WINDOWS_SUBSYSTEM_VERSIONS[platform.normalizeArch(arch)]
    if not version then return nil end
    if family == "msvc" then
        return { "/SUBSYSTEM:CONSOLE," .. version.msvc }
    end
    return {
        "-Wl,--major-subsystem-version," .. version.major
            .. ",--minor-subsystem-version," .. version.minor,
    }
end

--@description: Classify a compiler command into its flag family
--@param command: string - Compiler command name or path
--@return: string - "msvc", "clang", "gcc", or "cc"
M.compilerFamily = compilerFamily

local function commandAvailable(command, family, environment)
    local argument = family == "msvc" and "/?" or "--version"
    local ok, output, status = process.outputCommand(command, { argument }, environment)
    return ok == true, output, status
end

-- Identify a compiler from its --version or /? banner. Used when the command
-- name (a wrapper script, plain "cc") does not reveal the flag family.
local function familyFromBanner(output)
    local text = tostring(output or ""):lower()
    if text:find("microsoft (r) c/c++", 1, true) or text:find("microsoft (r) 32-bit c/c++", 1, true) then
        return "msvc"
    end
    if text:find("clang version", 1, true) then return "clang" end
    if text:find("free software foundation", 1, true) or text:find("gcc", 1, true) then return "gcc" end
    return nil
end
M.familyFromBanner = familyFromBanner

local function identifyCompiler(command, forced_family, environment)
    if forced_family then
        local available, output, status = commandAvailable(command, forced_family, environment)
        return available, forced_family, output, status
    end
    local family = compilerFamily(command)
    local available, output, status = commandAvailable(command, family, environment)
    if family ~= "cc" then return available, family, output, status end
    if available then return true, familyFromBanner(output) or "cc", output, status end
    -- MSVC rejects --version; its /? help starts with the same banner.
    local help_ok, help_output = process.outputCommand(command, { "/?" }, environment)
    if help_ok and familyFromBanner(help_output) == "msvc" then
        return true, "msvc", help_output, nil
    end
    return false, family, output, status
end

local function regularFile(candidate)
    return type(candidate) == "string" and fs.pathType(candidate) == "file"
end

local function whereProgram(name, environment)
    local host = require("luainstaller.windows_host")
    local ok, output
    if environment and environment.PATH then
        ok, output = host.call("which", name, environment.PATH)
    else
        ok, output = host.call("which", name)
    end
    return ok and normalizePath(output) or nil
end

local function linkerSupportsBrepro(linker, environment)
    if not linker then return false end
    local _, output = process.outputCommand(linker, { "/?" }, environment)
    if tostring(output):lower():find("/brepro", 1, true) then return true end

    -- /Brepro is intentionally absent from some modern link.exe help text.
    -- Probe the option itself: without input files a recognizing linker emits
    -- another stable LNK error, whereas legacy linkers report LNK4044/LNK1117.
    local _, probe_output = process.outputCommand(
        linker,
        { "/nologo", "/Brepro" },
        environment
    )
    local probe = tostring(probe_output or "")
    local lowered = probe:lower()
    if not probe:match("LNK%d%d%d%d")
        or probe:find("LNK4044", 1, true)
        or probe:find("LNK1117", 1, true)
        or (lowered:find("/brepro", 1, true)
            and (lowered:find("unrecognized", 1, true)
                or lowered:find("unknown", 1, true)
                or lowered:find("not supported", 1, true))) then
        return false
    end
    return true
end

local function compilerFromCommand(command, family, environment)
    local compiler = {
        cc = command,
        compiler_family = family,
        environment = environment or {},
    }
    -- A Developer Command Prompt exposes cl.exe before discovery reaches
    -- vswhere. Preserve its explicitly prepared environment, but retain the
    -- companion tools needed for import-library generation and PE auditing.
    if IS_WINDOWS and family == "msvc" then
        compiler.librarian = whereProgram("lib.exe", compiler.environment)
        compiler.dumpbin = whereProgram("dumpbin.exe", compiler.environment)
        compiler.linker = whereProgram("link.exe", compiler.environment)
        compiler.supports_brepro = linkerSupportsBrepro(
            compiler.linker,
            compiler.environment
        )
    end
    return compiler
end

local function discoverMsvc(host)
    local program_files = os.getenv("ProgramFiles(x86)") or os.getenv("ProgramFiles")
    local vswhere = program_files and normalizePath(
        program_files .. "/Microsoft Visual Studio/Installer/vswhere.exe"
    ) or nil
    if not regularFile(vswhere) then return nil, "vswhere.exe was not found" end
    local ok, output = process.outputCommand(vswhere, {
        "-latest", "-prerelease", "-products", "*",
        "-property", "installationPath",
    })
    local installation = ok and trimmed(output):match("[^\r\n]+") or nil
    if not installation or installation:find('[\r\n"&|<>]') then
        return nil, "Visual Studio installation discovery returned no safe path"
    end
    local version_path = normalizePath(
        installation .. "/VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt"
    )
    local version = regularFile(version_path) and trimmed(fs.readFile(version_path)) or nil
    if not version or not version:match("^%d+%.%d+%.%d+$") then
        return nil, "Visual C++ tools version metadata is unavailable"
    end
    local tools_root = normalizePath(installation .. "/VC/Tools/MSVC/" .. version)
    local target_arch = platform.normalizeArch(host and host.arch)
    local target_dir = ({
        x86 = "x86", x86_64 = "x64", arm = "arm", arm64 = "arm64",
    })[target_arch]
    if not target_dir then
        return nil, "Visual C++ does not recognize the native architecture " .. target_arch
    end
    local binary_dir
    for _, host_dir in ipairs({ "Host" .. target_dir, "Hostx64", "Hostx86" }) do
        local candidate = normalizePath(tools_root .. "/bin/" .. host_dir .. "/" .. target_dir)
        if regularFile(candidate .. "/cl.exe") then
            binary_dir = candidate
            break
        end
    end
    if not binary_dir then
        return nil, "Visual C++ tools for the native architecture are unavailable"
    end
    local cc = normalizePath(binary_dir .. "/cl.exe")
    local librarian = normalizePath(binary_dir .. "/lib.exe")
    local dumpbin = normalizePath(binary_dir .. "/dumpbin.exe")
    local linker = normalizePath(binary_dir .. "/link.exe")
    if not regularFile(cc) or not regularFile(librarian)
        or not regularFile(dumpbin) or not regularFile(linker) then
        return nil, "Visual C++ compiler tools for " .. target_arch .. " are incomplete"
    end
    local sdk_root = normalizePath(program_files .. "/Windows Kits/10/Include")
    local sdk_entries = fs.listDirectory(sdk_root)
    local sdk_version
    for _, entry in ipairs(sdk_entries or {}) do
        if entry.type == "directory" and entry.path:match("^%d+%.%d+%.%d+%.%d+$")
            and regularFile(sdk_root .. "/" .. entry.path .. "/um/Windows.h")
            and (not sdk_version or entry.path > sdk_version) then
            sdk_version = entry.path
        end
    end
    if not sdk_version or not sdk_version:match("^%d+%.%d+%.%d+%.%d+$") then
        return nil, "Windows SDK headers are unavailable"
    end
    local kits_root = normalizePath(program_files .. "/Windows Kits/10")
    local include_root = normalizePath(kits_root .. "/Include/" .. sdk_version)
    local library_root = normalizePath(kits_root .. "/Lib/" .. sdk_version)
    local environment = {
        INCLUDE = table.concat({
            tools_root .. "/include",
            include_root .. "/ucrt",
            include_root .. "/shared",
            include_root .. "/um",
            include_root .. "/winrt",
        }, ";"):gsub("/", "\\"),
        LIB = table.concat({
            tools_root .. "/lib/" .. target_dir,
            library_root .. "/ucrt/" .. target_dir,
            library_root .. "/um/" .. target_dir,
        }, ";"):gsub("/", "\\"),
        PATH = (binary_dir .. ";" .. kits_root .. "/bin/" .. sdk_version .. "/" .. target_dir
            .. ";" .. tostring(os.getenv("PATH") or "")):gsub("/", "\\"),
    }
    return {
        cc = cc,
        compiler_family = "msvc",
        environment = environment,
        librarian = librarian,
        dumpbin = dumpbin,
        linker = linker,
        supports_brepro = linkerSupportsBrepro(linker, environment),
        target_arch = target_arch,
        discovery_source = "visual-studio",
    }
end

local function discoverCompiler(opts, host)
    local configured = opts.cc or os.getenv("LUAI_CC") or os.getenv("CC")
    if configured and configured ~= "" then
        local available, family, output, status = identifyCompiler(configured, opts.cc_family)
        if available then
            return compilerFromCommand(configured, family, {})
        end
        return nil, makeError("ToolchainError", "The configured native C compiler is unavailable", {
            compiler = configured,
            output = output,
            command_status = status,
        })
    end
    if host.os == "windows" then
        for _, name in ipairs({ "cl.exe", "clang.exe", "gcc.exe" }) do
            local family = opts.cc_family or compilerFamily(name)
            if commandAvailable(name, family) then
                return compilerFromCommand(name, family, {})
            end
        end
        local msvc, discovery_err = discoverMsvc(host)
        if msvc then return msvc end
        return nil, makeError("ToolchainError", "A native Windows C compiler is required", {
            cause = discovery_err,
        })
    end
    local cc = "cc"
    local family = opts.cc_family or compilerFamily(cc)
    if not commandAvailable(cc, family) then
        return nil, makeError("ToolchainError", "A native C compiler is required", { compiler = cc })
    end
    return compilerFromCommand(cc, family, {})
end

local function prefixFromInterpreter(interpreter)
    if type(interpreter) ~= "string" or interpreter == "" then return nil end
    local located = interpreter
    if not regularFile(located) then
        if IS_WINDOWS then
            located = whereProgram(interpreter, {})
        else
            -- Android/Termux has a POSIX shell on PATH but normally no
            -- /bin/sh.  The command is fixed and argv remains validated.
            local ok, output = process.outputCommand("sh", {
                "-c", "command -v \"$1\"", "sh", interpreter,
            })
            located = ok and trimmed(output):match("[^\r\n]+") or nil
        end
    end
    local kind = located and fs.pathType(located)
    if kind ~= "file" and kind ~= "reparse" then return nil end
    if IS_WINDOWS then return path.dirname(normalizePath(located)), normalizePath(located) end
    return path.dirname(path.dirname(normalizePath(located))), normalizePath(located)
end

local function activeLuaPrefix(opts)
    local configured = opts.lua or os.getenv("LUAI_LUA")
    if configured and configured ~= "" then return prefixFromInterpreter(configured) end
    -- `lua -e ...` and library callers may put options at arg[-1], or have
    -- no launcher arguments at all. Look for the interpreter before options.
    for index = -1, -16, -1 do
        local candidate = arg and arg[index]
        if type(candidate) == "string" and candidate:sub(1, 1) ~= "-" then
            local prefix, interpreter = prefixFromInterpreter(candidate)
            if prefix then return prefix, interpreter end
        end
    end
    return prefixFromInterpreter(compat.luaVersion().kind == "luajit" and "luajit" or "lua")
end

local function luaNames(lua_version)
    if lua_version.kind == "luajit" then
        if IS_WINDOWS then return { "lua51", "luajit-5.1", "luajit" } end
        return { "luajit-5.1", "luajit" }
    end
    local dotted = string.format("lua%d.%d", lua_version.major, lua_version.minor)
    local compact = string.format("lua%d%d", lua_version.major, lua_version.minor)
    return { dotted, "lua-" .. lua_version.major .. "." .. lua_version.minor, compact, "lua" }
end

local function findFirst(paths)
    for _, candidate in ipairs(paths) do
        if regularFile(candidate) then return normalizePath(candidate) end
    end
    return nil
end

local function hasReparseAncestor(candidate, root)
    candidate = normalizePath(path.absolute(candidate))
    root = normalizePath(path.absolute(root))
    if not path.isWithin(candidate, root) or fs.pathType(root) == "reparse" then
        return true
    end
    if candidate == root then return false end
    local prefix = root == "/" and "/" or (root .. "/")
    local relative = candidate:sub(#prefix + 1)
    local current = root
    for segment in relative:gmatch("[^/]+") do
        current = path.join(current, segment)
        if current ~= candidate and fs.pathType(current) == "reparse" then
            return true
        end
    end
    return false
end

local function resolveContainedRegularFile(candidate, root)
    candidate = normalizePath(path.absolute(candidate))
    root = normalizePath(path.absolute(root))
    local current = candidate
    local seen = {}
    for _ = 1, 16 do
        if seen[current] or not path.isWithin(current, root)
            or hasReparseAncestor(current, root) then
            return nil, "library link escapes its declared prefix or forms a cycle"
        end
        seen[current] = true
        local kind = fs.pathType(current)
        if kind == "file" then return current end
        if kind ~= "reparse" or IS_WINDOWS then
            return nil, "library candidate is not a contained regular file"
        end
        local ok, target = process.outputCommand("readlink", { current })
        target = ok and tostring(target):gsub("[\r\n]+$", "") or nil
        if not target or target == ""
            or target:find("\0", 1, true)
            or target:find("\r", 1, true)
            or target:find("\n", 1, true) then
            return nil, "library link target is invalid"
        end
        current = path.isAbsolute(target)
            and normalizePath(target)
            or path.join(path.dirname(current), target)
        current = normalizePath(path.absolute(current))
    end
    return nil, "library link chain exceeds the safety limit"
end

local function findFirstAccepted(profile, paths, root)
    local rejection
    for _, candidate in ipairs(paths) do
        local usable = regularFile(candidate)
        if not usable and root and fs.pathType(candidate) == "reparse" then
            local resolved, resolve_err = resolveContainedRegularFile(candidate, root)
            usable = resolved ~= nil
            rejection = rejection or resolve_err
        elseif usable and root then
            usable = path.isWithin(path.absolute(candidate), path.absolute(root))
                and not hasReparseAncestor(candidate, root)
            if not usable then
                rejection = rejection
                    or "library candidate escapes its declared prefix"
            end
        end
        if usable then
            local accepted, reason = native_profile.acceptsLibrary(profile, candidate)
            if accepted then return normalizePath(candidate) end
            rejection = rejection or reason
        end
    end
    return nil, rejection
end

local function prefixCandidate(prefix, lua_version, source, config)
    if type(prefix) ~= "string" or prefix == "" then return nil end
    prefix = normalizePath(path.absolute(prefix))
    local version = string.format("%d.%d", lua_version.major, lua_version.minor)
    local include_dir
    for _, candidate in ipairs({
        lua_version.kind == "luajit" and (prefix .. "/include/luajit-2.1") or (prefix .. "/include"),
        prefix .. "/include",
        prefix .. "/include/lua" .. version,
        prefix .. "/include/lua-" .. version,
        prefix .. "/include/lua" .. lua_version.major .. lua_version.minor,
        prefix,
    }) do
        if regularFile(candidate .. "/lua.h") then include_dir = candidate break end
    end
    local names = luaNames(lua_version)
    local library_paths = {}
    local extensions
    if config.host.os == "windows" then
        extensions = config.compiler_family == "msvc"
            and { ".lib", ".dll.a", ".a" }
            or { ".dll.a", ".a", ".lib" }
    elseif config.host.os == "macos" then
        extensions = { ".a", ".dylib", ".so" }
    else
        extensions = { ".so", ".a", ".dylib" }
    end
    local library_directories = {
        prefix .. "/lib",
        prefix .. "/lib64",
        prefix .. "/lib32",
    }
    local multiarch = {
        x86 = "i386-linux-gnu",
        x86_64 = "x86_64-linux-gnu",
        arm = "arm-linux-gnueabihf",
        arm64 = "aarch64-linux-gnu",
        powerpc64le = "powerpc64le-linux-gnu",
        riscv64 = "riscv64-linux-gnu",
    }
    local triplet = multiarch[platform.normalizeArch(config.host.arch)]
    if triplet then
        library_directories[#library_directories + 1] = prefix .. "/lib/" .. triplet
    end
    library_directories[#library_directories + 1] = prefix
    if config.profile.require_static and config.host.os == "windows" then
        for _, directory in ipairs(library_directories) do
            for _, name in ipairs(names) do
                library_paths[#library_paths + 1] = directory .. "/" .. name .. "-static.lib"
                library_paths[#library_paths + 1] = directory .. "/" .. name .. "_static.lib"
            end
        end
    end
    for _, directory in ipairs(library_directories) do
        for _, name in ipairs(names) do
            for _, extension in ipairs(extensions) do
                library_paths[#library_paths + 1] = directory .. "/lib" .. name .. extension
                library_paths[#library_paths + 1] = directory .. "/" .. name .. extension
                if extension == ".so" then
                    if lua_version.kind == "luajit" then
                        library_paths[#library_paths + 1] = directory .. "/lib" .. name .. ".so.2"
                    end
                    -- Runtime packages commonly expose only a SONAME such
                    -- as liblua5.4.so.0, without a development linker symlink.
                    library_paths[#library_paths + 1] = directory .. "/lib"
                        .. name .. extension .. ".0"
                    library_paths[#library_paths + 1] = directory .. "/lib"
                        .. name .. extension .. ".0.0.0"
                    library_paths[#library_paths + 1] = directory .. "/lib"
                        .. name .. extension .. "." .. version
                    library_paths[#library_paths + 1] = directory .. "/"
                        .. name .. extension .. "." .. version
                    library_paths[#library_paths + 1] = directory .. "/lib"
                        .. name .. extension .. "." .. lua_version.major
                    library_paths[#library_paths + 1] = directory .. "/"
                        .. name .. extension .. "." .. lua_version.major
                end
            end
        end
    end
    local library_path, policy_err = findFirstAccepted(
        config.profile,
        library_paths,
        prefix
    )

    local runtime_path
    if config.host.os == "windows" and not config.profile.require_static then
        local runtime_paths = {}
        for _, directory in ipairs({ prefix .. "/bin", prefix }) do
            for _, name in ipairs(names) do
                runtime_paths[#runtime_paths + 1] = directory .. "/" .. name .. ".dll"
            end
        end
        runtime_path = findFirst(runtime_paths)
        if not runtime_path then return nil, "Windows prefix does not contain a matching Lua DLL" end
        local runtime_ok, runtime_err = native_profile.acceptsLibrary(config.profile, runtime_path)
        if not runtime_ok then return nil, runtime_err end
    elseif not library_path then
        return nil, policy_err or "Lua prefix does not contain a library for the required runtime profile"
    end
    return {
        source = source,
        prefix = prefix,
        include_dir = include_dir and normalizePath(include_dir) or nil,
        library_dir = library_path and path.dirname(library_path) or nil,
        library_path = library_path,
        runtime_path = runtime_path,
    }
end

local function commandConfigValue(name)
    local ok, output = process.outputCommand("luarocks", { "config", "variables." .. name })
    return ok and trimmed(output) or nil
end

local function luarocksCandidate(lua_version, config)
    if not commandAvailable("luarocks", "cc") then return nil end
    local include_dir = commandConfigValue("LUA_INCDIR")
    local library_dir = commandConfigValue("LUA_LIBDIR")
    local library_name = commandConfigValue("LUA_LIBNAME")
    if not library_dir then return nil end
    if include_dir and not regularFile(normalizePath(include_dir .. "/lua.h")) then
        include_dir = nil
    end
    local prefix = path.dirname(normalizePath(library_dir))
    local candidate = prefixCandidate(prefix, lua_version, "luarocks", config)
    if candidate then return candidate end
    local names = library_name and { library_name:gsub("^lib", ""):gsub("%.[^.]+$", "") }
        or luaNames(lua_version)
    local paths = {}
    for _, name in ipairs(names) do
        for _, extension in ipairs({ ".lib", ".dll.a", ".a", ".so", ".dylib" }) do
            paths[#paths + 1] = normalizePath(library_dir .. "/lib" .. name .. extension)
            paths[#paths + 1] = normalizePath(library_dir .. "/" .. name .. extension)
        end
    end
    local library_path = findFirstAccepted(config.profile, paths, prefix)
    if not library_path then return nil end
    return {
        source = "luarocks",
        include_dir = include_dir and normalizePath(include_dir) or nil,
        library_dir = normalizePath(library_dir),
        library_path = library_path,
    }
end

local function pkgConfigCandidate(lua_version, config)
    if not commandAvailable("pkg-config", "cc") then return nil end
    for _, module_name in ipairs(luaNames(lua_version)) do
        local version_ok, module_version = process.outputCommand(
            "pkg-config", { "--modversion", module_name }
        )
        if version_ok and versionMatches(module_version, lua_version) then
            local flags_ok, flags = process.outputCommand(
                "pkg-config", { "--cflags", "--libs", module_name }
            )
            local tokens
            local token_err
            if flags_ok then
                tokens, token_err = safeFlagTokens(trimmed(flags))
            end
            if tokens then
                local include_dir
                local library_dir
                local library_names = {}
                local absolute_libraries = {}
                for _, token in ipairs(tokens) do
                    include_dir = include_dir or token:match("^-I(.+)$")
                    library_dir = library_dir or token:match("^-L(.+)$")
                    local library_name = token:match("^-l(.+)$")
                    if library_name then library_names[#library_names + 1] = library_name end
                    if token:match("^[/\\]") or token:match("^%a:[/\\]") then
                        absolute_libraries[#absolute_libraries + 1] = token
                    end
                end
                if not library_dir then
                    local libdir_ok, libdir = process.outputCommand(
                        "pkg-config", { "--variable=libdir", module_name }
                    )
                    if libdir_ok and trimmed(libdir) ~= "" then
                        library_dir = trimmed(libdir)
                    end
                end
                local library_paths = copyList(absolute_libraries)
                if library_dir then
                    for _, library_name in ipairs(library_names) do
                        for _, extension in ipairs({ ".so", ".a", ".dylib", ".lib", ".dll.a" }) do
                            library_paths[#library_paths + 1] = normalizePath(
                                library_dir .. "/lib" .. library_name .. extension
                            )
                            library_paths[#library_paths + 1] = normalizePath(
                                library_dir .. "/" .. library_name .. extension
                            )
                        end
                    end
                end
                local library_path = findFirstAccepted(
                    config.profile,
                    library_paths,
                    library_dir
                )
                if library_path then
                    if native_profile.linkMode(library_path) == "static" then
                        local static_ok, static_flags = process.outputCommand(
                            "pkg-config",
                            { "--static", "--cflags", "--libs", module_name }
                        )
                        if static_ok then
                            local static_tokens, static_err = safeFlagTokens(
                                trimmed(static_flags)
                            )
                            if static_err then return nil, static_err end
                            if static_tokens then tokens = static_tokens end
                        end
                    end
                    return {
                        source = "pkg-config",
                        pkg_config_module = module_name,
                        pkg_config_version = trimmed(module_version),
                        flags = tokens,
                        include_dir = include_dir and normalizePath(include_dir) or nil,
                        library_dir = normalizePath(path.dirname(library_path)),
                        library_path = library_path,
                    }
                end
            end
            if token_err then return nil, token_err end
        end
    end
    return nil
end

local function cStringLiteral(value)
    value = tostring(value or "")
        :gsub("\\", "\\\\")
        :gsub('"', '\\"')
        :gsub("\r", "\\r")
        :gsub("\n", "\\n")
    return '"' .. value .. '"'
end

local function nativeModuleProbeSource()
    return [[
#include "lua_min.h"

#if defined(_WIN32)
#define LUAI_EXPORT __declspec(dllexport)
#else
#define LUAI_EXPORT
#endif

LUAI_EXPORT int luaopen_luai_native_probe(lua_State *state) {
    lua_pushliteral(state, "native-probe-ok");
    return 1;
}
]]
end

local function probeSource(lua_version, module_pattern)
    local module_script = module_pattern and ("package.cpath = " .. string.format("%q", module_pattern)
        .. "; assert(require('luai_native_probe') == 'native-probe-ok')") or "return true"
    module_script = "(function()\n" .. lua_abi.checkSource(lua_version) .. "\nend)(); " .. module_script
    local source = [[
#include <stdio.h>
#include <string.h>
#define LUAI_EXECUTABLE 1
#include "lua_min.h"

int main(void) {
    lua_State *state;
    const char *version;
    int matches;
    int module_status;
    LUAI_PREPARE_RUNTIME();
    state = luaL_newstate();
    if (!state) return 70;
    luaL_openlibs(state);
    lua_getglobal(state, "_VERSION");
    version = lua_tostring(state, -1);
    matches = version != NULL && strcmp(version, "@LUA_VERSION@") == 0;
    if (!matches) fprintf(stderr, "expected @LUA_VERSION@, got %s\n", version ? version : "unknown");
    module_status = matches ? luaL_dostring(state, @MODULE_SCRIPT@) : 1;
    if (module_status != 0) {
        const char *message = lua_tostring(state, -1);
        if (message) fprintf(stderr, "%s\n", message);
    }
    lua_close(state);
    return matches && module_status == 0 ? 0 : 42;
}
]]
    source = source:gsub("@LUA_VERSION@", lua_version.version)
    return (source:gsub("@MODULE_SCRIPT@", function()
        return cStringLiteral(module_script)
    end))
end

local function makeProbeDirectory()
    local directory, directory_err = fs.makePrivateDirectory("toolchain")
    if not directory then
        return nil, makeError("FilesystemError", "Cannot create a private toolchain probe directory", {
            cause = directory_err,
        })
    end
    return normalizePath(directory)
end

local function cleanupProbeDirectory(directory)
    return directory and fs.removeTree(directory) == true
end

local function candidateLinkArgs(config, candidate)
    local arguments = {}
    if candidate.flags then
        arguments = copyList(candidate.flags)
    elseif candidate.library_path then
        local extension = candidate.library_path:lower():match("(%.[^.]+)$")
        if config.compiler_family == "msvc" then
            if extension == ".lib" then arguments[#arguments + 1] = candidate.library_path end
        else
            arguments[#arguments + 1] = candidate.library_path
        end
    end
    if config.host.os ~= "windows" then
        for _, library in ipairs(config.profile.system_libraries or { "-lm" }) do
            local present = false
            for _, existing in ipairs(arguments) do
                if existing == library then present = true break end
            end
            if not present then arguments[#arguments + 1] = library end
        end
    end
    if native_profile.expectedLinkMode(config.profile, candidate) == "static"
        and config.host.os ~= "windows" and config.host.os ~= "macos" then
        -- Native Lua modules loaded by a statically linked interpreter resolve
        -- the Lua C API from the main executable.
        arguments[#arguments + 1] = "-Wl,-E"
    end
    return arguments
end

local function generateMsvcImportLibrary(config, work_dir)
    local output_path = normalizePath(work_dir .. "/lua-import.lib")
    if regularFile(output_path) then return output_path end
    if not config.runtime_path or not config.dumpbin or not config.librarian then
        return nil, makeError("ToolchainError", "MSVC requires a Lua import library or DLL export tools")
    end
    local ok, output = process.outputCommand(
        config.dumpbin,
        { "/nologo", "/exports", config.runtime_path },
        config.environment
    )
    if not ok then
        return nil, makeError("ToolchainError", "Cannot inspect Lua DLL exports", { output = output })
    end
    local exports = {}
    local seen = {}
    for line in tostring(output):gmatch("[^\r\n]+") do
        local name = line:match("^%s*%d+%s+[0-9A-Fa-f]+%s+[0-9A-Fa-f]+%s+([_%a][_%w@?]*)")
        if name and not seen[name] then seen[name] = true exports[#exports + 1] = name end
    end
    table.sort(exports)
    if #exports == 0 then
        return nil, makeError("ToolchainError", "Lua DLL has no usable exported C symbols")
    end
    local definition = { "LIBRARY " .. path.basename(config.runtime_path), "EXPORTS" }
    for _, name in ipairs(exports) do definition[#definition + 1] = "    " .. name end
    local definition_path = normalizePath(work_dir .. "/lua-import.def")
    local wrote, write_err = fs.writeFile(definition_path, table.concat(definition, "\n") .. "\n")
    if not wrote then
        return nil, makeError("FilesystemError", "Cannot write Lua import definition", {
            path = definition_path,
            cause = write_err,
        })
    end
    local machine = windowsMachine(config.profile.target_arch)
    if not machine then
        return nil, makeError("ToolchainError", "Unsupported Windows linker architecture", {
            target_arch = config.profile.target_arch,
        })
    end
    local made, make_output = process.outputCommand(config.librarian, {
        "/nologo",
        "/def:" .. definition_path:gsub("/", "\\"),
        "/out:" .. output_path:gsub("/", "\\"),
        "/MACHINE:" .. machine,
    }, config.environment)
    if not made or not regularFile(output_path) then
        return nil, makeError("ToolchainError", "Cannot generate the Lua import library", {
            output = make_output,
        })
    end
    return output_path
end

local function appendValues(target, values)
    for _, value in ipairs(values or {}) do target[#target + 1] = value end
end

local function appendPortableCompileFlags(arguments)
    appendValues(arguments, PORTABLE_C_FLAGS)
end

local function appendWindowsCompatibilityDefines(arguments, config)
    if config.host and config.host.os == "windows" then
        appendValues(arguments, windowsVersionDefines(
            config.profile and config.profile.target_arch or config.host.arch,
            config.compiler_family
        ))
    end
end

local function appendLinkOptions(arguments, config, app)
    if app and app.gc_sections then
        if config.compiler_family == "msvc" then
            arguments[#arguments + 1] = "/OPT:REF"
        elseif config.host.os == "macos" then
            arguments[#arguments + 1] = "-Wl,-dead_strip"
        else
            arguments[#arguments + 1] = "-Wl,--gc-sections"
        end
    end
    if not config.host or config.host.os ~= "windows" then return true end
    local flags = windowsSubsystemFlags(
        config.profile and config.profile.target_arch or config.host.arch,
        config.compiler_family, app and app.windows_version
    )
    if not flags then return false end
    if app and app.windows_subsystem == "gui" then
        if config.compiler_family == "msvc" then
            flags[1] = flags[1]:gsub("CONSOLE", "WINDOWS")
            flags[#flags + 1] = "/ENTRY:mainCRTStartup"
            flags[#flags + 1] = "user32.lib"
        else
            flags[#flags + 1] = "-mwindows"
            flags[#flags + 1] = "-luser32"
        end
    end
    if app and app.windows_utf8_args then
        flags[#flags + 1] = config.compiler_family == "msvc" and "shell32.lib" or "-lshell32"
    end
    if config.compiler_family ~= "msvc" and config.link_mode == "static" then
        flags[#flags + 1] = "-static"
        flags[#flags + 1] = "-static-libgcc"
    end
    appendValues(arguments, flags)
    return true
end

local function appendMsvcReproducibleLink(arguments, config)
    if config.supports_brepro then arguments[#arguments + 1] = "/Brepro" end
end

local function appendMsvcReproducibleCompile(arguments, config)
    if config.supports_brepro then arguments[#arguments + 1] = "/Brepro" end
end

local function freebsdRuntimeImport(config, directory, dependency)
    -- FreeBSD expands ORIGIN before splitting runpaths on ':' and ';'. A
    -- dependency containing '/' is expanded as one pathname instead. Link
    -- against a temporary import object; ship the original runtime unchanged.
    local symbols, seen = {}, {}
    for name in LUA_MIN_HEADER:gmatch("(lua[%w_]+)%s*%(") do
        if not seen[name] then
            seen[name] = true
            symbols[#symbols + 1] = "void " .. name .. "(void) {}"
        end
    end
    table.sort(symbols)
    local source = path.join(directory, "lua-runtime-import.c")
    local library = path.join(directory, "lua-runtime-import.so")
    local wrote, err = fs.writeFile(source, table.concat(symbols, "\n") .. "\n")
    if not wrote then return nil, err end
    local ok, output = process.outputCommand(config.cc, {
        "-std=c99", "-shared", "-fPIC", "-Xlinker", "-soname", "-Xlinker", dependency,
        source, "-o", library,
    }, config.environment, { timeout_seconds = compileTimeout() })
    if not ok then return nil, output end
    return library
end

local function delayedRuntimeName(config)
    if config.host and config.host.os == "windows" and config.compiler_family == "msvc"
        and config.runtime_path and config.link_mode ~= "static"
        and not (config.profile and config.profile.require_static) then
        return config.runtime_name or path.basename(config.runtime_path)
    end
end

function M.writeLuaHeader(config, directory)
    local lua_version, version_err = luaVersionInfo(config.lua_version)
    if not lua_version then return version_err end
    local header_path = path.join(directory, "lua_min.h")
    local kind = fs.pathType(header_path)
    if fs.pathType(directory) ~= "directory"
        or (kind ~= "file" and kind ~= "missing") then
        return makeError("FilesystemError", "Cannot safely write the minimal Lua header", {
            path = header_path,
        })
    end
    local content = LUA_MIN_HEADER:gsub("@LUA_ABI@", tostring(lua_version.num))
    local preparation = "#define LUAI_PREPARE_RUNTIME() ((void)0)\n"
    local dll_name = delayedRuntimeName(config)
    if dll_name then
        preparation = WINDOWS_RUNTIME_PREPARE:gsub("@LUA_DLL@", function()
            return cStringLiteral(dll_name)
        end)
    end
    content = content:gsub("@RUNTIME_PREPARE@", function() return preparation end)
    local wrote, write_err = fs.writeFile(header_path, content)
    if not wrote then
        return makeError("FilesystemError", "Cannot write the minimal Lua header", {
            path = header_path,
            cause = write_err,
        })
    end
    return { ok = true, path = header_path }
end

local function compileHeaderDirectory(config, output_path, opts)
    local directory = normalizePath(
        opts.lua_header_dir or opts.work_dir or path.dirname(output_path)
    )
    local written = M.writeLuaHeader(config, directory)
    if not written.ok then
        return nil, written.error.message .. ": " .. tostring(written.error.cause or written.error.path)
    end
    return directory
end

local function verifyMacosSharedRuntime(config, output_path)
    if not config.host or config.host.os ~= "macos"
        or config.link_mode ~= "shared" then
        return true
    end
    local runtime_name = config.runtime_name
    if type(runtime_name) ~= "string" or runtime_name == ""
        or runtime_name ~= path.basename(runtime_name) then
        return false, "the shared Lua dylib has no safe runtime filename"
    end
    local inspected, output = process.outputCommand(
        "otool", { "-L", output_path }, { LC_ALL = "C" }
    )
    if not inspected then
        return false, "cannot inspect the linked shared Lua dylib: " .. tostring(output)
    end
    local expected = "@rpath/" .. runtime_name
    for line in tostring(output):gmatch("[^\r\n]+") do
        local dependency = line:match("^%s*(.-)%s+%(compatibility version")
        if dependency == expected then return true end
    end
    return false, "the linked shared Lua dylib is not relocatable as " .. expected
end

local function checkApplicationImage(ok, output, command, file, opts)
    local app = opts.application
    if ok and app and app.windows_version then
        local verified, reason = M.verifyStaticWindowsImage(file, {
            imports={}, windows_version=app.windows_version, windows_subsystem=app.windows_subsystem,
            max_bytes=1073741824, application_imports=opts.application_imports,
            original_imports=app.windows_application_imports,
        })
        if not verified then return false, reason, command end
    end
    return ok, output, command
end

local function appendZlib(arguments, config)
    if config.host.os == "windows" or config.host.os == "macos" then
        -- MinGW uses -static. On macOS zlib is a system library.
        arguments[#arguments + 1] = "-lz"
    else
        appendValues(arguments, {"-Wl,-Bstatic", "-lz", "-Wl,-Bdynamic"})
    end
end

local function programArguments(config, source_path, output_path, opts, header_dir)
    local arguments = {}
    if config.compiler_family == "msvc" then
        appendValues(arguments, MSVC_COMPILE_FLAGS)
        appendWindowsCompatibilityDefines(arguments, config)
        appendMsvcReproducibleCompile(arguments, config)
        local object_dir = normalizePath(opts.work_dir or path.dirname(output_path))
        local object_name = path.basename(source_path):gsub("%.[^%.]+$", "") .. ".obj"
        arguments[#arguments + 1] = "/I" .. header_dir:gsub("/", "\\")
        arguments[#arguments + 1] = source_path:gsub("/", "\\")
        arguments[#arguments + 1] = "/Fo" .. normalizePath(
            object_dir .. "/" .. object_name
        ):gsub("/", "\\")
        arguments[#arguments + 1] = "/Fe:" .. output_path:gsub("/", "\\")
        for _, file in ipairs(opts.objects or {}) do
            arguments[#arguments + 1] = file:gsub("/", "\\")
        end
        local linked = false
        for _, value in ipairs(config.link_args or {}) do
            arguments[#arguments + 1] = value:gsub("/", "\\")
            linked = true
        end
        if not linked then
            local import, import_err = generateMsvcImportLibrary(
                config,
                normalizePath(opts.work_dir or path.dirname(output_path))
            )
            if not import then return false, import_err.error.message end
            arguments[#arguments + 1] = import:gsub("/", "\\")
        end
        if opts.exporter then arguments[#arguments + 1] = "advapi32.lib" end
        for _, name in ipairs(opts.libraries or {}) do
            arguments[#arguments + 1] = name .. ".lib"
        end
        if opts.application and opts.application.compression == "zlib" then
            arguments[#arguments + 1] = "zlibstatic.lib"
        end
        arguments[#arguments + 1] = "/link"
        if opts.application and opts.application.windows_resource then
            arguments[#arguments + 1] = "/MANIFEST:NO"
        end
        local delayed = delayedRuntimeName(config)
        if delayed then
            arguments[#arguments + 1] = "delayimp.lib"
            arguments[#arguments + 1] = "/DELAYLOAD:" .. delayed
            arguments[#arguments + 1] = "/DELAY:NOBIND"
        end
        arguments[#arguments + 1] = "/INCREMENTAL:NO"
        appendMsvcReproducibleLink(arguments, config)
        local machine = windowsMachine(config.profile.target_arch)
        if not machine then return false, "unsupported Windows linker architecture" end
        arguments[#arguments + 1] = "/MACHINE:" .. machine
        if not appendLinkOptions(arguments, config, opts.application) then
            return false, "unsupported Windows subsystem architecture"
        end
    else
        appendPortableCompileFlags(arguments)
        appendWindowsCompatibilityDefines(arguments, config)
        arguments[#arguments + 1] = "-I" .. header_dir
        arguments[#arguments + 1] = source_path
        arguments[#arguments + 1] = "-o"
        arguments[#arguments + 1] = output_path
        appendValues(arguments, opts.objects or {})
        if opts.rpath and opts.rpath ~= "" then
            arguments[#arguments + 1] = "-Wl,-rpath," .. opts.rpath
        end
        if opts.runtime_dependency and config.host.os == "freebsd" and config.link_mode == "shared" then
            local library, err = freebsdRuntimeImport(config,
                normalizePath(opts.work_dir or path.dirname(output_path)), opts.runtime_dependency)
            if not library then return false, err end
            arguments[#arguments + 1] = library
            appendValues(arguments, config.profile.system_libraries)
        else
            for _, value in ipairs(config.link_args or {}) do arguments[#arguments + 1] = value end
        end
        if opts.exporter and config.host.os == "windows" then arguments[#arguments + 1] = "-ladvapi32" end
        local compressed = opts.application and opts.application.compression == "zlib"
        local linked_zlib = false
        for _, name in ipairs(opts.libraries or {}) do
            if name == "z" and compressed then
                appendZlib(arguments, config)
                linked_zlib = true
            else
                arguments[#arguments + 1] = "-l" .. name
            end
        end
        if compressed and not linked_zlib then appendZlib(arguments, config) end
        if config.host and config.host.os == "windows" then
            arguments[#arguments + 1] = "-Wl,--no-insert-timestamp"
        end
        if not appendLinkOptions(arguments, config, opts.application) then
            return false, "unsupported Windows subsystem architecture"
        end
    end
    return arguments
end

-- Use the same argument builder for the relink instructions. Record portable
-- paths relative to the export root, with the matching Lua archive beside it.
function M.relinkRecipe(config, manifest, objects)
    local local_config = {}
    for key, value in pairs(config) do local_config[key] = value end
    local runtime = path.basename(config.static_library_path)
    local_config.link_args = {}
    for _, arg in ipairs(config.link_args) do
        local library = arg:match("^%-l(.+)$")
        if arg == config.static_library_path or (library and runtime == "lib" .. library .. ".a") then
            arg = runtime
        elseif arg:match("^%-[IL]") then
            -- The exported sources have their own headers. Require local
            -- archives or the target compiler's library search path.
            arg = nil
        elseif path.isAbsolute(arg) then
            arg = path.basename(arg)
        end
        if arg then local_config.link_args[#local_config.link_args + 1] = arg end
    end
    local output = "relinked" .. (config.executable_suffix or "")
    local args, reason = programArguments(local_config, ".luai/build/no-extract.c", output, {
        work_dir=".", application=manifest, libraries=manifest.link_libraries, exporter=true, objects=objects,
    }, ".luai/build")
    if not args then return nil, makeError("ToolchainError", reason) end
    return {compiler=path.basename(config.cc), arguments=args, runtime=runtime, output=output}
end

function M.compile(config, source_path, output_path, opts)
    opts = opts or {}
    local header_dir, header_err = compileHeaderDirectory(config, output_path, opts)
    if not header_dir then return false, header_err end
    local arguments, reason = programArguments(config, source_path, output_path, opts, header_dir)
    if not arguments then return false, reason end
    local ok, output = process.outputCommand(config.cc, arguments, config.environment, {
        timeout_seconds = compileTimeout(),
    })
    local descriptor = process.command(config.cc, arguments)
    if ok then
        local runtime_ok, runtime_output = verifyMacosSharedRuntime(config, output_path)
        if not runtime_ok then return false, runtime_output, descriptor end
    end
    return checkApplicationImage(ok, output, descriptor, output_path, opts)
end

function M.nativeModuleExtension(config)
    return config.host.os == "windows" and "dll" or "so"
end

function M.compileNativeModule(config, source_path, output_path, opts)
    opts = opts or {}
    local header_dir, header_err = compileHeaderDirectory(config, output_path, opts)
    if not header_dir then return false, header_err end
    local arguments = {}
    if config.compiler_family == "msvc" then
        appendValues(arguments, MSVC_COMPILE_FLAGS)
        appendWindowsCompatibilityDefines(arguments, config)
        appendMsvcReproducibleCompile(arguments, config)
        arguments[#arguments + 1] = "/LD"
        local object_dir = normalizePath(opts.work_dir or path.dirname(output_path))
        local object_name = path.basename(source_path):gsub("%.[^%.]+$", "") .. ".obj"
        arguments[#arguments + 1] = "/I" .. header_dir:gsub("/", "\\")
        if config.include_dir then
            arguments[#arguments + 1] = "/I" .. config.include_dir:gsub("/", "\\")
        end
        arguments[#arguments + 1] = source_path:gsub("/", "\\")
        arguments[#arguments + 1] = "/Fo" .. normalizePath(
            object_dir .. "/" .. object_name
        ):gsub("/", "\\")
        arguments[#arguments + 1] = "/Fe:" .. output_path:gsub("/", "\\")
        local linked = false
        for _, value in ipairs(config.link_args or {}) do
            arguments[#arguments + 1] = value:gsub("/", "\\")
            linked = true
        end
        if not linked then
            local import, import_err = generateMsvcImportLibrary(config, object_dir)
            if not import then
                return false, import_err.error.message
            end
            arguments[#arguments + 1] = import:gsub("/", "\\")
        end
        arguments[#arguments + 1] = "/link"
        arguments[#arguments + 1] = "/DLL"
        arguments[#arguments + 1] = "/INCREMENTAL:NO"
        appendMsvcReproducibleLink(arguments, config)
        local machine = windowsMachine(config.profile.target_arch)
        if not machine then return false, "unsupported Windows linker architecture" end
        arguments[#arguments + 1] = "/MACHINE:" .. machine
    else
        appendPortableCompileFlags(arguments)
        appendWindowsCompatibilityDefines(arguments, config)
        arguments[#arguments + 1] = "-I" .. header_dir
        if config.host.os == "macos" then
            arguments[#arguments + 1] = "-bundle"
            arguments[#arguments + 1] = "-undefined"
            arguments[#arguments + 1] = "dynamic_lookup"
        else
            arguments[#arguments + 1] = "-shared"
            if config.host.os ~= "windows" then
                arguments[#arguments + 1] = "-fPIC"
            end
        end
        if config.include_dir then
            arguments[#arguments + 1] = "-I" .. config.include_dir
        end
        arguments[#arguments + 1] = source_path
        arguments[#arguments + 1] = "-o"
        arguments[#arguments + 1] = output_path
        if config.host.os == "windows" or config.host.os == "android" then
            if config.host.os == "windows" then arguments[#arguments + 1] = "-Wl,--no-insert-timestamp" end
            -- Bionic resolves a module in its own dependency group. Give the
            -- module the same Lua dependency as its launcher, without relying
            -- on the executable's global symbol table.
            for _, value in ipairs(config.link_args or {}) do
                arguments[#arguments + 1] = value
            end
        end
    end
    local ok, output = process.outputCommand(config.cc, arguments, config.environment, {
        timeout_seconds = compileTimeout(),
    })
    return ok, output, process.command(config.cc, arguments)
end

function M.resolveCompiler(opts)
    opts = opts or {}
    local host = platform.detectHost()
    local compiler, compiler_err = discoverCompiler(opts, host)
    if not compiler then return nil, compiler_err end
    compiler.host = host
    compiler.profile = assert(platform.profile({
        host = host,
        target_os = host.os,
        target_arch = host.arch,
    }))
    return compiler
end

function M.compileStandalone(config, source_path, output_path, opts)
    opts = opts or {}
    local arguments = {}
    if config.compiler_family == "msvc" then
        appendValues(arguments, MSVC_COMPILE_FLAGS)
        appendWindowsCompatibilityDefines(arguments, config)
        appendMsvcReproducibleCompile(arguments, config)
        if config.host and config.host.os == "windows" then
            arguments[#arguments + 1] = "/D_CRT_SECURE_NO_WARNINGS"
        end
        local object_dir = normalizePath(opts.work_dir or path.dirname(output_path))
        local object_name = path.basename(source_path):gsub("%.[^%.]+$", "") .. ".obj"
        arguments[#arguments + 1] = source_path:gsub("/", "\\")
        arguments[#arguments + 1] = "/Fo" .. normalizePath(
            object_dir .. "/" .. object_name
        ):gsub("/", "\\")
        arguments[#arguments + 1] = "/Fe:" .. output_path:gsub("/", "\\")
        for _, file in ipairs(opts.objects or {}) do
            arguments[#arguments + 1] = file:gsub("/", "\\")
        end
        arguments[#arguments + 1] = "/link"
        if opts.application and opts.application.windows_resource then
            arguments[#arguments + 1] = "/MANIFEST:NO"
        end
        arguments[#arguments + 1] = "/INCREMENTAL:NO"
        appendMsvcReproducibleLink(arguments, config)
        local machine = windowsMachine(config.profile.target_arch)
        if not machine then return false, "unsupported Windows linker architecture" end
        arguments[#arguments + 1] = "/MACHINE:" .. machine
        if not appendLinkOptions(arguments, config, opts.application) then
            return false, "unsupported Windows subsystem architecture"
        end
        if config.host and config.host.os == "windows" then
            arguments[#arguments + 1] = "Advapi32.lib"
        end
    else
        appendPortableCompileFlags(arguments)
        appendWindowsCompatibilityDefines(arguments, config)
        arguments[#arguments + 1] = source_path
        arguments[#arguments + 1] = "-o"
        arguments[#arguments + 1] = output_path
        appendValues(arguments, opts.objects or {})
        if config.host and config.host.os == "windows" then
            arguments[#arguments + 1] = "-static-libgcc"
            arguments[#arguments + 1] = "-Wl,--no-insert-timestamp"
            arguments[#arguments + 1] = "-ladvapi32"
        end
        if not appendLinkOptions(arguments, config, opts.application) then
            return false, "unsupported Windows subsystem architecture"
        end
    end
    local ok, output = process.outputCommand(config.cc, arguments, config.environment, {
        timeout_seconds = compileTimeout(),
    })
    return checkApplicationImage(ok, output, process.command(config.cc, arguments), output_path, opts)
end

local function findLinkedRuntime(config, executable, environment)
    if config.host.os == "windows" then
        return config.runtime_path, nil, config.runtime_path
    end
    local tool = config.host.os == "macos" and "otool" or "ldd"
    local arguments = config.host.os == "macos" and { "-L", executable } or { executable }
    local ok, output = process.outputCommand(tool, arguments, environment)
    if not ok then return nil, output end
    for line in tostring(output):gmatch("[^\r\n]+") do
        local candidate
        if config.host.os == "macos" then
            candidate = line:match("^%s*(/[^%s]*[Ll]ua[^%s]*%.dylib)")
        else
            candidate = line:match("=>%s+([^%s]+)") or line:match("^%s*(/[^%s]+)")
            if candidate and candidate ~= "not"
                and not path.basename(candidate):lower():find("lua", 1, true) then
                candidate = nil
            end
        end
        if candidate and regularFile(candidate) then
            candidate = normalizePath(candidate)
            return candidate, nil, candidate
        end
        if candidate and config.library_dir
            and fs.pathType(candidate) == "reparse" then
            local resolved = resolveContainedRegularFile(
                candidate,
                config.library_dir
            )
            if resolved then
                return normalizePath(resolved), nil, normalizePath(candidate)
            end
        end
    end
    return nil, output
end

-- DLLs installed with Windows in System32. Membership says nothing about the
-- oldest Windows version that ships a DLL; that remains the application's call.
local SYSTEM_DLLS = {}
for _, name in ipairs({
    "kernel32.dll", "ntdll.dll", "msvcrt.dll", "advapi32.dll", "user32.dll", "shell32.dll",
    "ole32.dll", "ws2_32.dll", "ucrtbase.dll", "gdi32.dll", "comctl32.dll", "comdlg32.dll",
    "oleaut32.dll", "shlwapi.dll", "version.dll", "winmm.dll", "imm32.dll", "uxtheme.dll",
    "crypt32.dll", "secur32.dll", "iphlpapi.dll", "wininet.dll", "winhttp.dll", "psapi.dll",
    "dbghelp.dll", "userenv.dll", "netapi32.dll", "mpr.dll", "rpcrt4.dll", "setupapi.dll",
    "winspool.drv", "msimg32.dll", "wsock32.dll", "bcrypt.dll", "ncrypt.dll", "dwmapi.dll",
}) do SYSTEM_DLLS[name] = true end

function M.isSystemDll(name)
    return SYSTEM_DLLS[tostring(name):lower()] == true
end

-- opts.system_dlls adds accepted names; opts.max_bytes bounds the read;
-- opts.label names the image in messages ("probe" or "executable").
local function verifyStaticWindowsImage(executable, opts)
    opts = opts or {}
    local extra_dlls = {}
    for _, name in ipairs(opts.system_dlls or {}) do extra_dlls[tostring(name):lower()] = true end
    local label = opts.label or "probe"
    local data, read_error = fs.readRegularFile(executable, opts.max_bytes or 16 * 1024 * 1024)
    if not data then return nil, read_error end
    local function u16(position)
        local a, b = data:byte(position, position + 1)
        return b and a + b * 256 or nil
    end
    local function u32(position)
        local a, b, c, d = data:byte(position, position + 3)
        return d and a + b * 256 + c * 65536 + d * 16777216 or nil
    end
    local pe = u32(61)
    if data:sub(1, 2) ~= "MZ" or not pe or data:sub(pe + 1, pe + 4) ~= "PE\0\0" then
        return nil, "invalid PE image"
    end
    local count, optional_size = u16(pe + 7), u16(pe + 21)
    local optional = pe + 25
    local magic = u16(optional)
    local directories = magic == 267 and optional + 96 or magic == 523 and optional + 112
    if not directories or not count or count > 96 or not optional_size
        or optional + optional_size - 1 > #data then return nil, "invalid PE headers" end
    if opts.windows_version then
        if opts.windows_version ~= "5.0" or magic ~= 267 or u16(pe + 5) ~= 332
            or optional_size < 96 or u16(optional + 40) ~= 5 or u16(optional + 42) ~= 0
            or u16(optional + 48) ~= 5 or u16(optional + 50) ~= 0
            or u16(optional + 68) ~= (opts.windows_subsystem == "gui" and 2 or 3) then
            return nil, "Expected x86 PE32 with OS and subsystem versions 5.0"
        end
    end
    local directory_count = u32(directories - 4)
    local directory_offset = directories - optional
    if optional_size < directory_offset or not directory_count or directory_count > 16
        or directory_offset + directory_count * 8 > optional_size then
        return nil, "PE data directories exceed the optional header"
    end
    local sections = optional + optional_size
    local header_size = u32(optional + 60)
    if not header_size or header_size > #data or header_size < sections + count * 40 - 1
        or sections + count * 40 - 1 > #data then return nil, "invalid PE section table" end
    for index = 0, count - 1 do
        local section = sections + index * 40
        local size, raw = u32(section + 16), u32(section + 20)
        if size > 0 and (raw < header_size or raw + size > #data) then
            return nil, "PE section exceeds file bounds"
        end
    end
    local function offset(rva)
        if not rva or rva < 0 then return nil end
        if rva < header_size then return rva + 1, header_size - rva end
        for index = 0, count - 1 do
            local section = sections + index * 40
            local address, size, raw = u32(section + 12), u32(section + 16), u32(section + 20)
            if address and size and raw and rva >= address and rva - address < size
                and raw + rva - address < #data then
                return raw + rva - address + 1, size - (rva - address)
            end
        end
    end
    -- Inspect the PE32 name table, not the strings used by GetProcAddress.
    local function checkLegacyImports(descriptor)
        local table_rva = u32(descriptor)
        if table_rva == 0 then table_rva = u32(descriptor + 16) end
        local thunk, remaining = offset(table_rva)
        if not thunk or table_rva == 0 then return nil, "invalid PE32 import lookup table" end
        for _ = 1, math.min(65536, math.floor(remaining / 4)) do
            local value = u32(thunk)
            if value == 0 then return true end
            if value < 2147483648 then
                local start, bytes = offset(value)
                if not start or bytes <= 2 then return nil, "invalid PE32 import name RVA" end
                local name = data:sub(start + 2, start + math.min(bytes, 4096) - 1):match("^([^%z]+)%z")
                if not name then return nil, "invalid PE32 import name" end
                if name == "SetFilePointerEx" or name == "CreateWellKnownSid"
                    or name == "ConvertSidToStringSidA" or name == "ConvertStringSecurityDescriptorToSecurityDescriptorA" then
                    -- A third-party object may already use SetFilePointerEx. The
                    -- material exporter must not introduce it into a clean image.
                    if name == "SetFilePointerEx" and opts.application_imports then
                        opts.application_imports[name] = true
                    elseif name ~= "SetFilePointerEx" or not (opts.original_imports or {})[name] then
                        return nil, "PE 5.0 target imports " .. name
                    end
                end
            end
            thunk = thunk + 4
        end
        return nil, "unterminated PE32 import lookup table"
    end
    local delayed = directory_count > 13 and u32(directories + 13 * 8) or 0
    if delayed and delayed ~= 0 then
        if not opts.imports then return nil, "delayed DLL imports cannot verify static Lua" end
        opts.imports.delayed = true
    end
    if directory_count < 2 then return true end
    local imports = u32(directories + 8)
    local import_size = u32(directories + 12)
    if not imports then return nil, "missing PE import directory" end
    if imports == 0 then
        return import_size == 0 and true or nil, import_size ~= 0 and "invalid empty import directory" or nil
    end
    local position, available = offset(imports)
    if not position or not import_size or import_size < 20 or import_size > available then
        return nil, "invalid PE import directory"
    end
    local last = position + import_size - 1
    for _ = 1, 2048 do
        if position + 19 > last then return nil, "unterminated PE import directory" end
        local descriptor = data:sub(position, position + 19)
        if #descriptor ~= 20 then return nil, "truncated PE import descriptor" end
        if descriptor == string.rep("\0", 20) then return true end
        if opts.windows_version then
            local valid, error_message = checkLegacyImports(position)
            if not valid then return nil, error_message end
        end
        local name_offset, name_size = offset(u32(position + 12))
        local maximum = name_offset and name_offset + math.min(name_size, 257) - 1
        local finish = maximum and data:sub(name_offset, maximum):find("\0", 1, true)
        if not finish then return nil, "invalid imported DLL name" end
        finish = name_offset + finish - 1
        local name = data:sub(name_offset, finish - 1):lower()
        if opts.imports then
            opts.imports[#opts.imports + 1] = name
        elseif not SYSTEM_DLLS[name] and not extra_dlls[name] and not name:match("^api%-ms%-win%-%w[%w%-]*%.dll$")
            and not name:match("^ext%-ms%-win%-%w[%w%-]*%.dll$") then
            return nil, label .. " imports a non-system DLL: " .. name
        end
        position = position + 20
    end
    return nil, "PE import descriptor limit exceeded"
end

M.verifyStaticWindowsImage = verifyStaticWindowsImage

local function sharedRuntimeInstallName(config, candidate)
    local library_path = candidate and candidate.library_path
    if type(library_path) ~= "string" or library_path == "" then return nil end
    if config.host.os == "macos" then
        local ok, output = process.outputCommand(
            "otool", { "-D", library_path }, { LC_ALL = "C" }
        )
        if ok then
            local first = true
            for line in tostring(output):gmatch("[^\r\n]+") do
                if first then
                    first = false
                else
                    local install_name = trimmed(line)
                    local name = path.basename(install_name)
                    if name ~= "" and not name:find("[\\/]", 1) then return name, true end
                end
            end
        end
        return path.basename(library_path), false
    end
    for _, inspection in ipairs({
        { "readelf", { "-d", library_path } },
        { "llvm-readelf", { "-d", library_path } },
        { "objdump", { "-p", library_path } },
        { "llvm-objdump", { "-p", library_path } },
    }) do
        local ok, output = process.outputCommand(
            inspection[1], inspection[2], { LC_ALL = "C" }
        )
        if ok then
            for line in tostring(output):gmatch("[^\r\n]+") do
                local name = line:match("%(SONAME%)%s+Library soname:%s+%[([^%]]+)%]")
                    or line:match("^%s*SONAME%s+([^%s]+)")
                if name and name ~= "" and name == path.basename(name)
                    and not name:find("[%c/\\]") then
                    return name, true
                end
            end
        end
    end
    -- A shared object without DT_SONAME is loaded under the basename supplied
    -- to the linker. This is also the least-surprising fallback when a very
    -- small native environment has no object-file inspection utility.
    return path.basename(library_path), false
end

local LINUX_SYSTEM_LIBRARIES = {
    "^libc%.so", "^libm%.so", "^libdl%.so", "^libpthread%.so", "^librt%.so",
    "^libresolv%.so", "^libutil%.so", "^libanl%.so",
    "^ld%-linux", "^ld%-musl", "^linux%-vdso",
}

local function systemDependency(os_name, name, resolved)
    if os_name == "macos" then
        local function systemPath(value)
            return type(value) == "string" and
                (value:sub(1, 9) == "/usr/lib/" or value:sub(1, 8) == "/System/")
        end
        return systemPath(name) or systemPath(resolved)
    end
    for _, pattern in ipairs(LINUX_SYSTEM_LIBRARIES) do
        if path.basename(name):match(pattern) then return true end
    end
    -- libstdc++ and libgcc_s are deliberately reported. Bundling them can
    -- help some targets but can also conflict with the target's glibc. This
    -- diagnostic makes no automatic exclusion or shipping decision for them.
    return false
end

local function dependencyCommand(command, arguments)
    return process.outputCommand(command, arguments, { LC_ALL = "C" }, {
        timeout_seconds = math.min(probeTimeout(), 10),
    })
end

local function linuxDependencies(binary)
    local ok, output = dependencyCommand("ldd", { binary })
    local dependencies = {}
    for line in tostring(output or ""):gmatch("[^\r\n]+") do
        local name, target = line:match("^%s*(.-)%s+=>%s+(.-)%s*$")
        if name and target then
            local resolved = target:match("^(.-)%s+%([^)]+%)%s*$") or target
            local missing = resolved:match("^not found%s*$") ~= nil
            if missing or path.isAbsolute(resolved) then
                dependencies[#dependencies + 1] = {
                    name = name, path = not missing and normalizePath(resolved) or nil,
                    missing = missing,
                }
            end
        else
            local resolved = line:match("^%s*(/.-)%s+%([^)]+%)%s*$")
            if resolved then
                dependencies[#dependencies + 1] = {
                    name = path.basename(resolved), path = normalizePath(resolved), missing = false,
                }
            end
        end
    end
    -- Some ldd implementations return nonzero while still listing unresolved
    -- libraries. Preserve those useful records and mark incomplete scans.
    local complete = ok or tostring(output):find("statically linked", 1, true) ~= nil
    return dependencies, complete, not complete and tostring(output) or nil
end

local function macosExpandPath(value, binary, executable)
    if value == "@loader_path" then return path.dirname(binary) end
    if value:sub(1, 13) == "@loader_path/" then
        return path.join(path.dirname(binary), value:sub(14))
    end
    if executable and value == "@executable_path" then return path.dirname(executable) end
    if executable and value:sub(1, 17) == "@executable_path/" then
        return path.join(path.dirname(executable), value:sub(18))
    end
    return path.isAbsolute(value) and normalizePath(value) or nil
end

local function macosDependencies(binary, inherited_rpaths, executable)
    local ok, output = dependencyCommand("otool", { "-L", binary })
    if not ok then return {}, false, tostring(output), inherited_rpaths end
    local rpaths = {}
    local load_ok, load_output = dependencyCommand("otool", { "-l", binary })
    local is_rpath = false
    if load_ok then
        for line in tostring(load_output):gmatch("[^\r\n]+") do
            local command = line:match("^%s*cmd%s+(%S+)")
            if command then is_rpath = command == "LC_RPATH" end
            local value = is_rpath and line:match("^%s*path%s+(.-)%s+%(offset")
            local expanded = value and macosExpandPath(value, binary, executable)
            if expanded then rpaths[#rpaths + 1] = expanded end
        end
    end
    for _, inherited in ipairs(inherited_rpaths or {}) do rpaths[#rpaths + 1] = inherited end
    local id_ok, id_output = dependencyCommand("otool", { "-D", binary })
    local install_name = id_ok and tostring(id_output):match("[^\r\n]+[\r\n]+%s*([^\r\n]+)")
    local dependencies = {}
    local unresolved_rpath = false
    for line in tostring(output):gmatch("[^\r\n]+") do
        local name = line:match("^%s*(.-)%s+%(compatibility version")
        if name and name ~= install_name then
            local resolved = macosExpandPath(name, binary, executable)
            if name:sub(1, 7) == "@rpath/" then
                for _, root in ipairs(rpaths) do
                    local candidate = path.join(root, name:sub(8))
                    local kind = fs.pathType(candidate)
                    if kind == "file" or kind == "reparse" then resolved = candidate break end
                end
                if not load_ok then unresolved_rpath = true end
            end
            local kind = resolved and fs.pathType(resolved)
            dependencies[#dependencies + 1] = {
                name = name, path = resolved,
                missing = kind ~= "file" and kind ~= "reparse",
            }
        end
    end
    return dependencies, not unresolved_rpath,
        unresolved_rpath and "otool could not inspect LC_RPATH" or nil, rpaths
end

-- Check direct edges on the staged tree. ldd on the source machine cannot
-- establish which relative search paths still work after relocation.
function M.privateImports(config, file)
    if config.host.os == "windows" then
        local imports = {}
        local ok, reason = verifyStaticWindowsImage(file, {imports=imports, max_bytes=1073741824})
        if not ok then return nil, reason end
        local records = {}
        for _, name in ipairs(imports) do records[#records + 1] = {name=name} end
        return records, imports.delayed and "Delay-loaded DLLs were not checked" or nil
    end
    if config.host.os == "macos" then
        local records, checked, reason = macosDependencies(file, {})
        if not checked then return nil, reason end
        return records
    end
    local ok, text = process.outputCommand("readelf", {"-dW", file}, {LC_ALL="C"})
    if not ok then return nil, "Cannot inspect dynamic section with readelf" end
    local search = text:match("%(RUNPATH%)[^\n]*%[([^%]]*)%]") or text:match("%(RPATH%)[^\n]*%[([^%]]*)%]")
    local paths = {}
    for dir in (search or ""):gmatch("[^:]+") do
        local relative = dir:gsub("^%$%{ORIGIN%}", "$ORIGIN")
        if relative == "$ORIGIN" or relative:match("^%$ORIGIN/") then
            paths[#paths + 1] = path.join(path.dirname(file), relative:sub(9))
        end
    end
    local records = {}
    for name in text:gmatch("%(NEEDED%)[^\n]*%[([^%]]+)%]") do
        local selected
        if not name:find("/", 1, true) then
            for _, dir in ipairs(paths) do
                local candidate = path.join(dir, name)
                if fs.pathType(candidate) == "file" then selected = candidate break end
            end
        end
        records[#records + 1] = {name=name, path=selected}
    end
    return records, nil, text:match("%(SONAME%)[^\n]*%[([^%]]+)%]")
end

local function inspectNativeDependencies(config, module_path, opts)
    local os_name = config.host.os
    if os_name ~= "linux" and os_name ~= "macos" then
        return {
            ok = true, checked = false, dependencies = {},
            reason = os_name == "windows" and "Windows DLL dependencies were not checked"
                or "Native system dependencies were not checked on " .. tostring(os_name),
        }
    end
    local dependencies, seen_names, seen_paths = {}, {}, {}
    local queue = { { path = normalizePath(module_path), rpaths = {} } }
    local queued_paths = { [normalizePath(module_path)] = true }
    local unchecked = {}
    local bundled = opts.bundled_libraries or {}
    local index = 1
    while index <= #queue do
        local current = queue[index]
        index = index + 1
        if not seen_paths[current.path] then
            seen_paths[current.path] = true
            local records, complete, reason, rpaths
            if os_name == "macos" then
                records, complete, reason, rpaths = macosDependencies(
                    current.path, current.rpaths, opts.executable_path or config.lua_executable
                )
            else
                records, complete, reason = linuxDependencies(current.path)
            end
            if not complete then
                unchecked[#unchecked + 1] = current.path .. ": " .. tostring(reason)
            end
            for _, dependency in ipairs(records) do
                local name = dependency.name
                -- ldd's explicit failure takes precedence over the Linux
                -- baseline. macOS system libraries can live only in dyld's
                -- shared cache, so their absence from disk is not evidence
                -- that they are missing.
                if (os_name == "linux" and dependency.missing
                        or not systemDependency(os_name, name, dependency.path))
                    and not bundled[name] and not bundled[path.basename(name)]
                    and dependency.path ~= normalizePath(module_path) then
                    if not seen_names[name] then
                        seen_names[name] = true
                        dependency.parent = current.path
                        dependencies[#dependencies + 1] = dependency
                    end
                    if dependency.path and not dependency.missing
                        and not queued_paths[dependency.path] then
                        queued_paths[dependency.path] = true
                        queue[#queue + 1] = { path = dependency.path, rpaths = rpaths or {} }
                    end
                end
            end
        end
    end
    table.sort(dependencies, function(left, right) return left.name < right.name end)
    return {
        ok = true, checked = #unchecked == 0, dependencies = dependencies,
        reason = #unchecked > 0 and table.concat(unchecked, "\n") or nil,
    }
end

function M.inspectNativeDependencies(config, module_path, opts)
    local called, inspected = pcall(inspectNativeDependencies, config, module_path, opts or {})
    if called then return inspected end
    return {
        ok = true, checked = false, dependencies = {},
        reason = "Native dependency inspection failed: " .. tostring(inspected),
    }
end

-- Check a static Lua archive by its header and first object member only;
-- large archives are never read whole.
local function verifyStaticArchive(config, candidate)
    local library_path = candidate.library_path
    local is_archive, archive_error
    if fs.isRegularFile(library_path) then
        is_archive, archive_error = binary_info.isArchive(library_path)
    else
        archive_error = "path is not a regular file"
    end
    if not is_archive then
        return nil, makeError("ToolchainError", "A complete static Lua archive is required", {
            library_path=library_path, cause=archive_error,
        })
    end
    local info = binary_info.archiveMachine(library_path)
    if info and info.kind == "import" then
        return nil, makeError("ToolchainError",
            "The Lua library is an import library for a DLL, not a static archive", {
                library_path=library_path, library_arch=info.arch,
            })
    end
    local target_arch = platform.normalizeArch(config.profile.target_arch)
    if info and info.arch and target_arch ~= "unknown" and info.arch ~= target_arch then
        return nil, makeError("ToolchainError", string.format(
            "The static Lua archive is %s code but the target is %s", info.arch, target_arch), {
                library_path=library_path, library_arch=info.arch, target_arch=target_arch,
            })
    end
    return true
end
M.verifyStaticArchive = verifyStaticArchive

local function verifyCandidate(config, candidate)
    if config.profile.require_static then
        local static_ok, static_err = verifyStaticArchive(config, candidate)
        if not static_ok then return nil, static_err end
    end
    local directory, directory_err = makeProbeDirectory()
    if not directory then return nil, directory_err end
    local source_path = normalizePath(directory .. "/probe.c")
    local executable_path = normalizePath(directory .. "/probe" .. config.executable_suffix)
    local module_source_path = normalizePath(directory .. "/native-probe.c")
    local module_extension = M.nativeModuleExtension(config)
    local module_path = normalizePath(
        directory .. "/luai_native_probe." .. module_extension
    )
    local module_pattern = normalizePath(directory .. "/?." .. module_extension)
    local wrote, write_err = fs.writeFile(
        module_source_path,
        nativeModuleProbeSource()
    )
    if not wrote then
        cleanupProbeDirectory(directory)
        return nil, makeError("FilesystemError", "Cannot write the native-module probe", {
            path = module_source_path,
            cause = write_err,
        })
    end
    config.include_dir = candidate.include_dir
    config.library_dir = candidate.library_dir
    config.library_path = candidate.library_path
    config.runtime_path = candidate.runtime_path
    config.runtime_name = nil
    config.link_args = candidateLinkArgs(config, candidate)
    config.pkg_config_module = candidate.pkg_config_module
    config.discovery_source = candidate.source
    local module_compiled, module_output, module_command
    if config.profile.require_static then
        config.link_mode = "static"
        module_pattern = nil
        module_compiled = true
    else
        module_compiled, module_output, module_command = M.compileNativeModule(
        config,
        module_source_path,
        module_path,
        { work_dir = directory }
    )
    end
    if not module_compiled then
        cleanupProbeDirectory(directory)
        return nil, makeError("ToolchainError", "Lua C-module capability probe did not compile", {
            command = module_command,
            output = module_output,
            source = candidate.source,
        })
    end
    wrote, write_err = fs.writeFile(
        source_path,
        probeSource(config.lua_version, module_pattern)
    )
    if not wrote then
        cleanupProbeDirectory(directory)
        return nil, makeError("FilesystemError", "Cannot write the toolchain probe", {
            path = source_path,
            cause = write_err,
        })
    end
    local compiled, compile_output, command = M.compile(config, source_path, executable_path, {
        work_dir = directory,
    })
    if not compiled then
        cleanupProbeDirectory(directory)
        return nil, makeError("ToolchainError", "Lua runtime toolchain probe did not compile", {
            command = command,
            output = compile_output,
            source = candidate.source,
        })
    end
    if config.host.os == "windows" and config.runtime_path then
        local runtime_copy = normalizePath(directory .. "/" .. path.basename(config.runtime_path))
        if runtime_copy ~= normalizePath(config.runtime_path) then
            local copied, copy_err = fs.copyFile(config.runtime_path, runtime_copy)
            if not copied then
                cleanupProbeDirectory(directory)
                return nil, makeError("FilesystemError", "Cannot stage the Lua runtime probe DLL", {
                    cause = copy_err,
                })
            end
        end
    end
    local environment = { LC_ALL = "C" }
    local library_path_var = config.profile.runtime_library_path_var
    if library_path_var and config.library_dir then
        environment[library_path_var] = config.library_dir
    end
    local ran, run_output = process.outputCommand(executable_path, {}, environment, {
        timeout_seconds = probeTimeout(),
    })
    if not ran then
        -- A compiler for another architecture links fine but produces a probe
        -- that cannot run; name that instead of a bare failed run. Checked
        -- only after a failure: some mixes (x86 on x86_64) run correctly.
        local probe_arch = binary_info.executableMachine(executable_path)
        local target_arch = platform.normalizeArch(config.profile.target_arch)
        cleanupProbeDirectory(directory)
        if probe_arch and target_arch ~= "unknown" and probe_arch ~= target_arch then
            return nil, makeError("ToolchainError", string.format(
                "The C compiler builds %s code but the target is %s", probe_arch, target_arch), {
                    compiler = config.cc,
                    compiler_arch = probe_arch,
                    target_arch = target_arch,
                    output = run_output,
                })
        end
        return nil, makeError("ToolchainError", "Linked Lua runtime or C-module probe failed", {
            output = run_output,
            expected = config.lua_version.version,
        })
    end
    if config.profile.require_static and config.host.os == "windows" then
        local static_image, image_error = verifyStaticWindowsImage(executable_path, {
            system_dlls = config.system_dlls,
        })
        if not static_image then
            cleanupProbeDirectory(directory)
            return nil, makeError("ToolchainError", "Lua .lib is not a verified static runtime", {
                library_path=candidate.library_path, cause=image_error,
            })
        end
    end
    local runtime_path, runtime_output, runtime_identity = findLinkedRuntime(
        config,
        executable_path,
        environment
    )
    local expected_link_mode = native_profile.expectedLinkMode(config.profile, candidate)
    -- ldd is optional on small Android/Termux installations and its output is
    -- not standardized across the BSDs.  The exact accepted library candidate
    -- remains a valid identity fallback after the compile-and-run ABI probe.
    if expected_link_mode == "shared" and not runtime_path
        and candidate.library_path
        and native_profile.linkMode(candidate.library_path) == "shared" then
        local fallback_path = candidate.library_path
        if fs.pathType(fallback_path) == "reparse" then
            fallback_path = resolveContainedRegularFile(
                fallback_path,
                candidate.library_dir or path.dirname(fallback_path)
            )
        end
        runtime_path = fallback_path
        runtime_identity = candidate.library_path
    end
    if runtime_path and expected_link_mode == "shared" and config.host.os ~= "windows" then
        -- ldd can report a resolved versioned file. The loader still requests
        -- the library's declared install name, not that file's basename.
        local install_name, declared = sharedRuntimeInstallName(config, {
            library_path = runtime_path,
        })
        if declared then
            runtime_identity = normalizePath(path.dirname(runtime_path) .. "/" .. install_name)
        end
    end
    if runtime_path then
        local runtime_ok, runtime_err = native_profile.acceptsLibrary(
            config.profile,
            runtime_identity or runtime_path
        )
        if not runtime_ok then
            cleanupProbeDirectory(directory)
            return nil, makeError("ToolchainError", runtime_err, {
                runtime_path = runtime_path,
            })
        end
    end
    if expected_link_mode == "shared" and not runtime_path then
        cleanupProbeDirectory(directory)
        return nil, makeError("ToolchainError", "The native profile requires a linked shared liblua runtime", {
            output = runtime_output,
        })
    end
    if expected_link_mode == "static" and runtime_path then
        cleanupProbeDirectory(directory)
        return nil, makeError("ToolchainError", "The native profile requires static liblua.a", {
            runtime_path = runtime_path,
        })
    end
    if runtime_path then
        config.runtime_path = runtime_path
        config.runtime_name = path.basename(runtime_identity or runtime_path)
    end
    if not expected_link_mode then
        cleanupProbeDirectory(directory)
        return nil, makeError("ToolchainError", "Cannot determine the Lua runtime link mode", {
            library_path = candidate.library_path,
        })
    end
    config.link_mode = expected_link_mode
    config.static_library_path = expected_link_mode == "static"
        and candidate.library_path or nil
    config.native_module_verified = not config.profile.require_static
    if not cleanupProbeDirectory(directory) then
        return nil, makeError("FilesystemError", "Cannot remove the completed toolchain probe", {
            path = directory,
        })
    end
    return config
end

function M.resolve(opts)
    opts = opts or {}
    local profile, profile_err = platform.profile({
        target_os = opts.target_os,
        target_arch = opts.target_arch,
        lua_prefix = opts.lua_prefix,
    })
    if not profile then return nil, profile_err end
    local lua_version, version_err = luaVersionInfo(opts.lua_version)
    if not lua_version then return nil, version_err end
    local host = platform.detectHost()
    local configured_cc = opts.cc or os.getenv("LUAI_CC") or os.getenv("CC")
    local config = {
        host = host,
        profile = profile,
        lua_version = lua_version,
        compiler_family = opts.cc_family or (configured_cc and compilerFamily(configured_cc))
            or (host.os == "windows" and "msvc" or "cc"),
        executable_suffix = profile.executable_suffix,
        native_extensions = profile.native_extensions,
    }
    profile.require_static = opts.require_static == true
    config.system_dlls = opts.system_dlls or {}

    local active_prefix, active_interpreter = activeLuaPrefix(opts)
    config.lua_executable = active_interpreter
    local requested_prefix = opts.lua_prefix or os.getenv("LUAI_LUA_PREFIX")
    -- Candidate order depends on the compiler family (.lib before .a for
    -- MSVC), so the list is rebuilt when discovery identifies another family.
    local function collectCandidates()
        local candidates = {}
        if type(requested_prefix) == "string" and requested_prefix ~= "" then
            local explicit, prefix_err = prefixCandidate(
                requested_prefix,
                lua_version,
                "explicit-prefix",
                config
            )
            if not explicit then
                return nil, makeError(
                    "ToolchainError",
                    "Lua prefix does not contain a library for the selected Lua ABI",
                    {
                        lua_prefix = normalizePath(requested_prefix),
                        lua_abi = lua_version.abi,
                        cause = prefix_err,
                    }
                )
            end
            candidates[#candidates + 1] = explicit
        else
            local active = prefixCandidate(
                active_prefix,
                lua_version,
                "active-lua",
                config
            )
            if active then candidates[#candidates + 1] = active end
            local rock = luarocksCandidate(lua_version, config)
            if rock then candidates[#candidates + 1] = rock end
            if host.os ~= "windows" then
                local pkg, pkg_err = pkgConfigCandidate(lua_version, config)
                if pkg_err then return nil, pkg_err end
                if pkg then candidates[#candidates + 1] = pkg end
            end
        end
        if #candidates == 0 then
            return nil, makeError("ToolchainError", "No Lua library matches the selected ABI", {
                lua_abi = lua_version.abi,
            })
        end
        return candidates
    end

    local candidates, candidates_err = collectCandidates()
    if not candidates then return nil, candidates_err end
    local compiler, compiler_err = discoverCompiler(opts, host)
    if not compiler then return nil, compiler_err end
    config.cc = compiler.cc
    if compiler.compiler_family ~= config.compiler_family then
        config.compiler_family = compiler.compiler_family
        candidates, candidates_err = collectCandidates()
        if not candidates then return nil, candidates_err end
    end
    config.compiler_family = compiler.compiler_family
    config.environment = compiler.environment or {}
    config.librarian = compiler.librarian
    config.dumpbin = compiler.dumpbin
    config.linker = compiler.linker
    config.supports_brepro = compiler.supports_brepro

    local failures = {}
    for _, candidate in ipairs(candidates) do
        local verified, verify_err = verifyCandidate(config, candidate)
        if verified then return verified end
        failures[#failures + 1] = verify_err.error
    end
    return nil, makeError(
        "ToolchainError",
        "Cannot resolve a verified native toolchain for the linked Lua runtime",
        {
            lua_abi = lua_version.abi,
            compiler = config.cc,
            failures = failures,
        }
    )
end

return M
