--[[
Static preload, native resources and transitive private libraries.

Author:
    WaterRun
File:
    native_application.lua
Date:
    2026-12-12
Updated:
    2026-12-12
]]

local harness = dofile("test/support/harness.lua")
harness.install_loader()
local api = require("luainstaller")
local fs = require("luainstaller.fs")
local path = require("luainstaller.path")
local process = require("luainstaller.process")
local toolchain = require("luainstaller.toolchain")
local config, err = toolchain.resolve()
assert(config, err and err.error.message)
local windows = config.host.os == "windows"
local root = assert(fs.makePrivateDirectory("native-application"))
local source = path.join(root, "source files")
assert(fs.makeDirectory(source))
local clean = {PATH="", LUA_PATH="", LUA_CPATH="", LUA_INIT="", LD_LIBRARY_PATH="", TMPDIR=root, TMP=root, TEMP=root}
for minor = 1, 5 do
    for _, key in ipairs({"LUA_INIT", "LUA_PATH", "LUA_CPATH"}) do clean[key .. "_5_" .. minor] = "" end
end

local function write(file, text)
    local name = path.join(source, file)
    assert(fs.writeFile(name, text))
    return name
end

local function build(opts)
    local value = api.bundle(opts)
    if not value.ok then
        error(value.error.message .. " " .. tostring(value.error.output) .. " " .. tostring(value.error.command))
    end
    return value
end

local function static(builds)
    local c = write("widget.c", [[
#include <lua.h>
#ifdef _WIN32
#include <windows.h>
#endif
int luaopen_widget_part(lua_State *L) {
#ifdef _WIN32
    HRSRC data = FindResourceW(NULL, MAKEINTRESOURCEW(17), MAKEINTRESOURCEW(10));
    if (!data || SizeofResource(NULL, data) != 6) return 0;
#endif
    lua_pushstring(L, "static");
    return 1;
}
]])
    local entry = write("static.lua", [[
assert(require("widget.part") == "static")
if arg[1] == "fail" then error("widget failed") end
assert(arg[1] == "" and arg[2] == 'some "text"' and arg[3] == string.rep("x", 9000))
assert(select(2, ...) == arg[2])
print("widget ready")
]])
    local opts = {entry=entry, static_modules={["widget.part"]=c}}
    if windows then
        write("widget.bin", "widget")
        opts.windows_resource = write("widget.rc", '17 RCDATA "widget.bin"\n')
        opts.windows_subsystem = "gui"
        opts.link_libraries = {"gdi32", "comctl32"}
    end
    local object_hash
    for _, mode in ipairs({"onedir", "extract", "no-extract"}) do
        opts.mode = mode == "onedir" and "onedir" or "onefile"
        opts.out = path.join(root, "widget " .. mode)
        opts.onefile_mode = mode ~= "onedir" and mode or nil
        local value = build(opts)
        local row = value.manifest.static_modules[1]
        assert(row.symbol == "luaopen_widget_part" and #row.object_hash == 64)
        if object_hash then
            assert(row.object_hash == object_hash, "static object changed between staging directories")
        end
        object_hash = row.object_hash
        if windows then
            local pe = assert(fs.readRange(value.executable, 60, 4))
            local a, b, c1, d = pe:byte(1, 4)
            assert(fs.readRange(value.executable, a + b*256 + c1*65536 + d*16777216 + 92, 2) == "\2\0")
            assert(value.manifest.windows_utf8_args)
        end
        builds[#builds + 1] = {value.executable, {"", 'some "text"', string.rep("x", 9000)}, "widget ready"}
    end
end

local function shared(builds)
    local ext = windows and ".dll" or ".so"
    local function library(name, dependency, body)
        local code = write(name .. ".c", (windows and "#define EXPORT __declspec(dllexport)\n"
            or "#define EXPORT\n") .. body)
        local output = path.join(source, name .. ext)
        local args
        if windows then
            args = {"/nologo", "/LD", "/MT", code:gsub("/", "\\"), "/Fo" .. source .. "/" .. name .. ".obj",
                "/Fe:" .. output, "/link", "/IMPLIB:" .. source .. "/" .. name .. ".lib"}
            if dependency then args[#args + 1] = path.join(source, dependency .. ".lib") end
        else
            args = {"-shared", "-fPIC", code, "-o", output, "-Wl,-soname," .. name .. ext, "-Wl,-rpath,$ORIGIN"}
            if dependency then args[#args + 1] = path.join(source, dependency .. ext) end
        end
        local ok, text = process.outputCommand(config.cc, args, config.environment, {working_directory=source})
        assert(ok, text)
        return output
    end
    local leaf = library("luai_leaf", nil, "EXPORT int leaf(void) { return 36; }")
    local parent = library("luai_parent", "luai_leaf", [[
extern int leaf(void);
EXPORT int answer(void) { return leaf() + 1; }
]])
    library("consumer", "luai_parent", [[
#include <stdlib.h>
typedef struct lua_State lua_State;
extern int answer(void);
EXPORT int luaopen_consumer(lua_State *L) { (void)L; if (answer() != 37) abort(); return 0; }
]])
    local entry = write("dynamic.lua", [[
assert(require("consumer") == true)
print("chain ready")
]])
    local opts = {entry=entry, shared_libraries={["luai_leaf" .. ext]=leaf, ["luai_parent" .. ext]=parent}}
    for _, mode in ipairs({"onedir", "onefile"}) do
        opts.mode, opts.out = mode, path.join(root, "shared " .. mode)
        local value = build(opts)
        assert(#value.manifest.shared_libraries == 2)
        assert(#value.manifest.shared_libraries[2].private_imports == 1)
        assert(#value.manifest.modules.native[1].private_imports == 1)
        builds[#builds + 1] = {value.executable, {}, "chain ready"}
    end
    if config.lua_version.kind == "luajit" then
        opts.entry = write("ffi.lua", [[
local ffi = require("ffi")
ffi.cdef("int answer(void);")
assert(ffi.load("parent").answer() == 37)
print("ffi ready")
]])
        opts.ffi_libraries = {parent=parent}
        opts.shared_libraries = {["luai_leaf" .. ext]=leaf}
        opts.discovery_mode = "runtime"
        opts.out = path.join(root, "ffi application")
        local ffi_build = build(opts)
        builds[#builds + 1] = {ffi_build.executable, {}, "ffi ready"}
        opts.ffi_libraries, opts.discovery_mode = nil, nil
    end
    if windows then
        opts.entry = write("empty.lua", "print('new')")
        opts.mode, opts.out = "onedir", path.join(root, "replace")
        opts.shared_libraries = {["old.dll"]=leaf}
        build(opts)
        opts.shared_libraries = {["new.dll"]=leaf}
        build(opts)
        assert(fs.pathType(path.join(opts.out, "old.dll")) == "missing")
        assert(fs.pathType(path.join(opts.out, "new.dll")) == "file")
    end
end

local ok, problem = pcall(function()
    local builds = {}
    static(builds)
    if config.host.os == "linux" or (windows and config.compiler_family == "msvc") then shared(builds) end
    assert(fs.removeTree(source))
    for _, item in ipairs(builds) do
        local exe, args, expected = item[1], item[2], item[3]
        local ran, output, status = process.outputCommand(exe, args, clean, {working_directory=root})
        assert(ran and output:find(expected, 1, true), exe .. " " .. tostring(status.code) .. " " .. output)
        if expected == "widget ready" then
            local failed, text = process.outputCommand(exe, {"fail"}, clean, {working_directory=root})
            assert(not failed and text:find("widget failed", 1, true), text)
        end
    end
end)
assert(fs.removeTree(root))
assert(ok, problem)
print("native application ok")
