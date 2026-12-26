--[[
Regression cases for native destinations, module search paths and Windows argv.

Author:
    WaterRun
File:
    packaging_paths.lua
Date:
    2026-12-10
Updated:
    2026-12-26
]]

local harness = dofile("test/support/harness.lua")
harness.install_loader()
local api = require("luainstaller")
local fs = require("luainstaller.fs")
local path = require("luainstaller.path")
local hash = require("luainstaller.hash")
local process = require("luainstaller.process")
local toolchain = require("luainstaller.toolchain")

local root = assert(fs.makePrivateDirectory("packaging-paths"))
local windows = package.config:sub(1, 1) == "\\"
local clean = { LUA_PATH = "", LUA_CPATH = "", PATH = "", TEMP = root, TMP = root, TMPDIR = root }
for minor = 1, 5 do
    clean["LUA_PATH_5_" .. minor] = ""
    clean["LUA_CPATH_5_" .. minor] = ""
end
local errors = {}
local function check(name, test)
    local old_path, old_cpath = package.path, package.cpath
    local dir = path.join(root, name)
    assert(fs.makeDirectory(dir))
    local ok, err = pcall(test, dir)
    package.path, package.cpath = old_path, old_cpath
    if not ok then errors[#errors + 1] = name .. ": " .. tostring(err) end
end

local function build(entry, out, options)
    options = options or {}
    options.entry, options.out = entry, out
    local built = api.bundle(options)
    assert(built.ok, built.error and built.error.message)
    return built
end

local function run(executable, args)
    local ok, output = process.outputCommand(executable, args or {}, clean, {working_directory = root})
    assert(ok, output)
    return output
end

local config, config_err = toolchain.resolve()
assert(config, config_err and config_err.error.message)
local extension = "." .. toolchain.nativeModuleExtension(config)
if config.host.os == "android" then clean.LD_LIBRARY_PATH = assert(os.getenv("PREFIX")) .. "/lib" end

local function nativeModule(dir, symbol, value, filename)
    local source = path.join(dir, "module.c")
    assert(fs.writeFile(source, string.format([[
#include "lua_min.h"
#ifdef _WIN32
__declspec(dllexport)
#endif
int luaopen_%s(lua_State *L) { lua_pushliteral(L, "%s"); return 1; }
]], symbol, value)))
    local library = path.join(dir, filename .. extension)
    local ok, output = toolchain.compileNativeModule(config, source, library, {work_dir = dir})
    assert(ok, output)
    return library
end

check("namespaces", function(dir)
    local entry = path.join(dir, "main.lua")
    assert(fs.writeFile(entry, [[
assert(require("alpha.core") == "alpha")
assert(require("beta.core") == "beta")
print("both loaded")
]]))
    local hashes = {}
    for _, name in ipairs({"alpha", "beta"}) do
        local subdir = path.join(dir, name)
        assert(fs.makeDirectory(subdir))
        local file = nativeModule(subdir, name .. "_core", name, "core")
        hashes[".luai/native/" .. name .. "/core" .. extension] = assert(hash.sha256File(file))
    end
    local traced = api.trace({entry = entry})
    assert(traced.ok, traced.error and traced.error.message)
    for _, name in ipairs({"alpha", "beta"}) do
        local record = assert(harness.find_trace(traced.trace, name .. ".core"))
        assert(record.selected_path == path.join(dir, name .. "/core" .. extension))
    end
    local manifest = require("luainstaller.manifest")
    local alpha = path.join(dir, "alpha/core" .. extension)
    local beta = path.join(dir, "beta/core" .. extension)
    local ffi_collision = manifest.build({entry = entry, trace = traced.trace,
        dependencies = {libraries = {alpha, beta}, ffi_libraries = {core = alpha}}})
    assert(not ffi_collision.ok and ffi_collision.error.type == "DuplicateModuleError")
    local programs = {}
    for _, mode in ipairs({"onedir", "onefile"}) do
        local built = build(entry, path.join(dir, mode), {mode = mode})
        if mode == "onefile" then assert(built.onefile_mode == "extract") end
        local entries = built.manifest.modules.native
        assert(#entries == 2, "ambiguous flat native alias")
        for _, item in ipairs(entries) do
            assert(hashes[item.destination_path] == item.content_hash, item.destination_path)
            if mode == "onedir" then
                assert(hash.sha256File(path.join(dir, mode .. "/" .. item.destination_path)) == item.content_hash)
            end
        end
        programs[#programs + 1] = built.executable
    end
    assert(fs.removeTree(path.join(dir, "alpha")))
    assert(fs.removeTree(path.join(dir, "beta")))
    assert(fs.removeFile(entry))
    for _, executable in ipairs(programs) do assert(run(executable):find("both loaded", 1, true)) end
end)

check("excluded-alias", function(dir)
    local project = path.join(dir, "project")
    assert(fs.makeDirectory(project))
    local entry = path.join(project, "main.lua")
    local original = path.join(project, "choice.lua")
    local replacement = path.join(dir, "choice.lua")
    assert(fs.writeFile(entry, "print(require('choice'))\n"))
    assert(fs.writeFile(original, "return 'original'\n"))
    assert(fs.writeFile(replacement, "return 'replacement'\n"))
    local built = build(entry, path.join(dir, "app"), {exclude={original}, include={replacement}})
    assert(fs.removeTree(project))
    assert(fs.removeFile(replacement))
    assert(run(built.executable):find("replacement", 1, true))
end)

check("fixed-path", function(dir)
    local entry, module = path.join(dir, "main.lua"), path.join(dir, "actual.lua")
    assert(fs.writeFile(entry, [[assert(require("fixed_alias") == "fixed Lua")]]))
    assert(fs.writeFile(module, [[return "fixed Lua"]]))
    package.path = module
    local traced = api.trace({entry = entry})
    assert(traced.ok and harness.find_trace(traced.trace, "fixed_alias").selected_path == module,
        traced.error and traced.error.message)
    local built = build(entry, path.join(dir, "app"))
    assert(fs.removeFile(module))
    run(built.executable)
end)

check("fixed-cpath", function(dir)
    local entry = path.join(dir, "main.lua")
    local module = nativeModule(dir, "fixed_native", "fixed C", "actual")
    assert(fs.writeFile(entry, [[assert(require("fixed_native") == "fixed C")]]))
    package.cpath = module
    local traced = api.trace({entry = entry})
    assert(traced.ok and harness.find_trace(traced.trace, "fixed_native").selected_path == module,
        traced.error and traced.error.message)
    local built = build(entry, path.join(dir, "app"))
    assert(fs.removeFile(module))
    run(built.executable)
end)

if windows then
    local function manualCase(dir)
        local project = path.join(dir, "project")
        local pkg = path.join(project, "pkg")
        assert(fs.makeDirectory(project))
        assert(fs.makeDirectory(pkg))
        local entry = path.join(project, "main.lua")
        assert(fs.writeFile(entry, [[
assert(require("pkg.part") == "part")
assert(require("pkg") == "init" and require("pkg.init") == "init")
]]))
        assert(fs.writeFile(path.join(pkg, "part.lua"), [[return "part"]]))
        assert(fs.writeFile(path.join(pkg, "init.lua"), [[return "init"]]))
        local alias = path.join(dir, "PROJECT/pkg")
        local inputs = {path.join(pkg, "part.lua"), path.join(pkg, "init.lua")}
        if not fs.isRegularFile(path.join(alias, "part.lua")) then
            -- On a case-sensitive Windows directory these are separate inputs.
            assert(fs.makeDirectory(alias))
            local other = path.join(alias, "part.lua")
            assert(fs.writeFile(other, [[return "external"]]))
            inputs[#inputs + 1] = other
            assert(fs.writeFile(entry, [[
assert(require("pkg.part") == "part" and require("part") == "external")
assert(require("pkg") == "init" and require("pkg.init") == "init")
]]))
        else
            inputs = {path.join(alias, "part.lua"), path.join(alias, "init.lua")}
        end
        local built = build(entry, path.join(dir, "app"), {discovery_mode = "manual",
            include = inputs})
        assert(fs.removeTree(project))
        if fs.isRegularFile(path.join(alias, "part.lua")) then assert(fs.removeTree(path.dirname(alias))) end
        run(built.executable)
    end
    check("manual-case", manualCase)
    check("case-sensitive", function(dir)
        local enabled = process.outputCommand("fsutil.exe", {"file", "SetCaseSensitiveInfo", dir, "enable"})
        if enabled then manualCase(dir) end
    end)

    check("long-command", function(dir)
        local entry = path.join(dir, "main.lua")
        assert(fs.writeFile(entry, [[
assert(arg[0] == arg[1] and arg[2] == "" and arg[3] == '"quote\\')
assert(arg[4] == string.rep("\\", 17000) or arg[4] == "short")
for i = 5, #arg do assert(arg[i] == "x") end
io.stderr:write("stderr-ok\n")
print("argc=" .. #arg)
os.exit(23)
]]))
        for _, mode in ipairs({"onedir", "extract"}) do
            local built = build(entry, path.join(dir, mode), mode == "extract"
                and {mode = "onefile", onefile_mode = mode} or {})
            local args = {built.executable, "", '"quote\\', string.rep("\\", 17000)}
            local ok, output, status = process.outputCommand(built.executable, args, clean)
            assert(not ok and status and status.code == 23 and output:find("stderr-ok", 1, true)
                and output:find("argc=4", 1, true), output)
            if _VERSION == "Lua 5.5" then
                args[4] = "short"
                for i = 5, 9004 do args[i] = "x" end
                ok, output, status = process.outputCommand(built.executable, args, clean)
                assert(not ok and status and status.code == 23 and output:find("argc=9004", 1, true), output)
            end
        end
    end)
end

assert(fs.removeTree(root))
assert(#errors == 0, table.concat(errors, "\n"))
print("packaging paths ok")
