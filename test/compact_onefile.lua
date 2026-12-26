--[[
Exercise optional zlib single-file storage and exact offline recovery.

Author:
    WaterRun
File:
    compact_onefile.lua
Date:
    2026-12-15
Updated:
    2026-12-26
]]

local harness = dofile("test/support/harness.lua")
harness.install_loader()
local api = require("luainstaller")
local fs = require("luainstaller.fs")
local hash = require("luainstaller.hash")
local path = require("luainstaller.path")
local process = require("luainstaller.process")
local toolchain = require("luainstaller.toolchain")
local root = assert(fs.makePrivateDirectory("compact"))
local windows = package.config:sub(1, 1) == "\\"
local empty = path.join(root, "no-temp")
local clean = {PATH="", LUA_PATH="", LUA_CPATH="", LUA_INIT="", TEMP=empty, TMP=empty, TMPDIR=empty}
for minor = 1, 5 do
    for _, name in ipairs({"LUA_INIT", "LUA_CPATH", "LUA_PATH"}) do clean[name .. "_5_" .. minor] = "" end
end

local function command(exe, args, env, cwd)
    local ok, output = process.outputCommand(exe, args, env or {}, {working_directory=cwd or root, timeout_seconds=180})
    assert(ok, output)
    return output
end

local function check_export(exe, dir, report)
    local parent = path.join(root, dir)
    assert(fs.makeDirectory(parent))
    local folder = command(exe, {"--luainstaller-extract", parent}, clean):gsub("%s+$", "")
    assert(path.basename(folder) == report.id)
    local seen = {}
    for _, item in ipairs(report.files) do
        local f = path.join(folder, item.path)
        assert(not seen[item.path] and fs.fileSize(f) == item.original_bytes, item.path)
        assert(hash.sha256File(f) == item.sha256, item.path)
        seen[item.path] = true
    end
    for _, item in ipairs(assert(fs.listTree(folder))) do
        assert(item.type == "directory" or seen[item.path], item.path)
    end
    return folder
end

-- Alter a byte from an actual emitted C array inside a separate copy. This
-- tests the runtime checks rather than only validating the encoder in Lua.
local function damage(exe, array, name)
    local bytes = assert(fs.readRegularFile(exe))
    local index = assert(bytes:find(array, 1, true))
    assert(not bytes:find(array, index + 1, true))
    local file = path.join(root, name .. (windows and ".exe" or ""))
    assert(fs.writeFile(file, bytes:sub(1, index - 1) .. string.char((array:byte(1) + 1) % 256)
        .. bytes:sub(index + 1)))
    assert(fs.setExecutable(file))
    return file
end

local function prefix(source, name)
    local marker = "static const unsigned char " .. name .. "[] = {"
    local _, start = assert(source:find(marker, 1, true))
    local data = {}
    for value in source:sub(start + 1, start + 512):gmatch("0x(%x%x)") do
        data[#data + 1] = string.char(tonumber(value, 16))
        if #data == 32 then return table.concat(data) end
    end
    error("array too short: " .. name)
end

local ok, problem = pcall(function()
    local binary = require("luainstaller.binary_info")
    local unsupported = string.rep("x", 256)
    local span, reason = binary.resourceSpan(unsupported, "invalid")
    assert(not span and reason == "unsupported-coff")
    assert(not require("luainstaller.launcher").bootstrapSpan("unknown initializer", "value"))
    local compression = require("luainstaller.compression")
    local files = {{path=".luai/build/application.o", size=#unsupported, content=unsupported}}
    local fallback = compression.store(files, "sample", {report={}, share=true,
        compress=function(raw, omitted)
            assert(not omitted and raw == unsupported)
            return "zlib", "00000000"
        end}, "invalid")
    assert(fallback.files[1].method == "zlib" and fallback.files[1].fallback_reason == reason)
    local entry = path.join(root, "main.lua")
    assert(fs.writeFile(entry, "local data = [[" .. string.rep("compressible", 9000)
        .. "]]\nassert(#data == 108000 and (...) == 'run')\nprint('compact-ok')\n"))
    local opts = {entry=entry, mode="onefile", onefile_mode="no-extract", compression="zlib",
        out=path.join(root, "compact")}
    for _, bad in ipairs({{compression=true}, {compression="invalid"}, {deduplicate=true},
        {compression="zlib", mode="onedir"}}) do
        bad.entry = entry
        local result = api.bundle(bad)
        assert(not result.ok and result.error.type == "InvalidOptionsError")
    end
    local compiler = assert(toolchain.resolveCompiler({}))
    local i686 = windows and compiler.profile.target_arch == "x86" and compiler.compiler_family ~= "msvc"
    if windows then
        opts.windows_resource = path.join(root, "app.rc")
        assert(fs.writeFile(path.join(root, "resource.dat"), string.rep("application-resource", 1500)))
        -- Without an explicit manifest some linkers merge a second .rsrc,
        -- for which the correct behavior is full-object storage.
        assert(fs.writeFile(path.join(root, "app.manifest"), [[<?xml version="1.0" encoding="UTF-8"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
<assemblyIdentity name="luai.fixture" version="1.0.0.0" type="win32" processorArchitecture="*"/>
</assembly>
]]))
        assert(fs.writeFile(opts.windows_resource, '1 24 "app.manifest"\n17 RCDATA "resource.dat"\n'))
        if i686 then opts.windows_version = "5.0" end
    end
    opts.gc_sections = true
    local compile = toolchain.compile
    local payload, bootstrap
    toolchain.compile = function(config, source, ...)
        if path.basename(source) == "no-extract.c" then
            local dir = path.dirname(source)
            payload = assert(fs.readRegularFile(path.join(dir, "payload.inc")))
            bootstrap = prefix(assert(fs.readRegularFile(path.join(dir, "launcher.c"))), "luai_bootstrap")
        end
        return compile(config, source, ...)
    end
    local result = api.bundle(opts)
    toolchain.compile = compile
    assert(result.ok, result.error and (result.error.message .. " " .. tostring(result.error.output)))
    local report = assert(result.materials)
    local launcher, launcher_index, resource
    for i, item in ipairs(report.files) do
        assert(item.stored_bytes <= item.original_bytes and #item.sha256 == 64)
        if item.path == ".luai/build/launcher.c" then launcher, launcher_index = item, i end
        if item.path:match("/application%.o$") or item.path:match("/application%.res$") then resource = item end
    end
    assert(launcher.method == "bootstrap" and launcher.stored_bytes < launcher.original_bytes)
    assert(report.bootstrap.stored_bytes < report.bootstrap.original_bytes)
    if i686 then
        assert(resource.method == "resource" and resource.shared_bytes > 0, resource.fallback_reason)
        assert(toolchain.verifyStaticWindowsImage(result.executable, {windows_version="5.0"}))
        -- Simulate a linker whose final resource layout differs from the first.
        -- The rebuilt exporter must still yield byte-identical originals.
        local inspect, calls = binary.resourceSpan, 0
        binary.resourceSpan = function(...)
            calls = calls + 1
            if calls == 2 then return nil, "layout-changed" end
            return inspect(...)
        end
        opts.out = path.join(root, "fallback")
        local alternate = api.bundle(opts)
        binary.resourceSpan = inspect
        assert(alternate.ok and calls == 2, alternate.error and alternate.error.message)
        assert(alternate.materials.id == report.id)
        local fallback_reason
        for _, item in ipairs(alternate.materials.files) do
            if item.path == resource.path then fallback_reason = item.fallback_reason end
        end
        assert(fallback_reason == "final-layout-changed")
        check_export(alternate.executable, "fallback-export", report)
    elseif windows then
        assert(resource.method ~= "resource" and resource.fallback_reason)
    end
    assert(fs.removeFile(entry))
    assert(command(result.executable, {"run"}, clean):find("compact-ok", 1, true))
    assert(fs.pathType(empty) == "missing")
    local broken = damage(result.executable, bootstrap, "bad-bootstrap")
    local ran, text = process.outputCommand(broken, {"run"}, clean, {working_directory=root})
    assert(not ran and text:find("compressed application bootstrap", 1, true), text)
    local broken_export = damage(result.executable, prefix(payload, "luai_file_" .. launcher_index), "bad-export")
    assert(command(broken_export, {"run"}, clean):find("compact-ok", 1, true))
    local damaged = path.join(root, "damaged")
    assert(fs.makeDirectory(damaged))
    ran, text = process.outputCommand(broken_export, {"--luainstaller-extract", damaged}, clean)
    assert(not ran and text:find("damaged export material", 1, true), text)
    -- Move the complete export before relinking. The original
    -- digest directory can exceed the path limit of an external lua.exe.
    local exported = check_export(result.executable, "first", report)
    local folder = path.join(root, "relink")
    assert(fs.rename(exported, folder))
    local manifest = assert(loadfile(path.join(folder, ".luai/manifest.lua")))()
    local recipe = manifest.relink
    assert(recipe and manifest.compression == "zlib" and manifest.gc_sections)
    if i686 then
        local object = assert(fs.readRegularFile(path.join(folder, resource.path)))
        local image = assert(fs.readRegularFile(result.executable))
        local reuse = assert(binary.resourceSpan(object, image))
        assert(not binary.resourceSpan(object:sub(1, 60), image))
        local at = reuse.offset + reuse.length + 9
        local changed = object:sub(1, at - 1) .. string.char(6) .. object:sub(at + 1)
        assert(not binary.resourceSpan(changed, image))
        assert(not binary.resourceSpan(object, image:sub(1, 120)))
    end
    local config = assert(toolchain.resolve({require_static=true}))
    assert(fs.copyFile(config.static_library_path, path.join(folder, recipe.runtime)))
    assert(command(harness.lua_command(), {".luai/build/generate-onefile-payload.lua", "."},
        {}, folder):find(report.id, 1, true))
    command(config.cc, recipe.arguments, config.environment, folder)
    local rebuilt = path.join(folder, recipe.output)
    assert(command(rebuilt, {"run"}, clean):find("compact-ok", 1, true))
    check_export(rebuilt, "second", report)
    if windows then
        local export_source = path.join(folder, ".luai/build/materials-export.c")
        local original = assert(fs.readRegularFile(export_source))
        local missing, count = original:gsub('GetModuleHandleW%(L"advapi32.dll"%)', "NULL")
        assert(count == 1 and fs.writeFile(export_source, missing))
        assert(fs.removeFile(rebuilt))
        command(config.cc, recipe.arguments, config.environment, folder)
        assert(command(rebuilt, {"run"}, clean):find("compact-ok", 1, true))
        local refused = path.join(root, "refused")
        assert(fs.makeDirectory(refused))
        ran, text = process.outputCommand(rebuilt, {"--luainstaller-extract", refused}, clean)
        assert(not ran and text:find("SDDL", 1, true) and text:find("127", 1, true), text)
        assert(#assert(fs.listTree(refused)) == 0)
    end
end)
assert(fs.removeTree(root))
assert(ok, problem)
print("compressed bootstrap, exact export and offline relink ok")
