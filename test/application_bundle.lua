--[[
Application inputs and isolated execution.

Author:
    WaterRun
File:
    application_bundle.lua
Date:
    2026-12-12
Updated:
    2026-12-26
]]

local harness = dofile("test/support/harness.lua")
harness.install_loader()
local api = require("luainstaller")
local fs = require("luainstaller.fs")
local path = require("luainstaller.path")
local process = require("luainstaller.process")
local root = assert(fs.makePrivateDirectory("application"))
local project = path.join(root, "source tree")
local vendor = path.join(project, "vendor")
local data = path.join(project, "data")
local clean = {PATH="", TEMP=root, TMP=root, TMPDIR=root, LUA_PATH="", LUA_CPATH="", LUA_INIT=""}
for minor = 1, 5 do
    for _, key in ipairs({"LUA_PATH", "LUA_CPATH", "LUA_INIT"}) do clean[key .. "_5_" .. minor] = "" end
end

local function write(relative, content)
    local filename = path.join(project, relative)
    assert(fs.makeDirectory(path.dirname(filename)))
    assert(fs.writeFile(filename, content))
    return filename
end

local function success(value)
    assert(value.ok, value.error and (value.error.message .. " " .. tostring(value.error.output or "")))
    return value
end

local function fails(value, kind)
    assert(not value.ok and value.error.type == kind, value.error and value.error.message or kind)
    return value.error
end

local ok, problem = pcall(function()
    local entry = write("main.lua", [[
local name = ...
local driver = require("drivers." .. name)
local file = assert(io.open(package.luai_resource_dir .. "/templates/txt", "rb"))
print(driver .. file:read("*a"))
assert(file:close())
]])
    write("vendor/drivers/csv.lua", "return require('helper') .. '-csv'")
    write("vendor/drivers/pdf/init.lua", "return require('helper') .. '-pdf'")
    write("vendor/helper.lua", "return 'first'")
    write("fallback/helper.lua", "return 'wrong'")
    write("data/txt", "-ok")
    for index = 1, 40 do write("data/" .. index, "") end
    local opts = {entry=entry, modules={"drivers.*"}, search_dirs={vendor, path.join(project, "fallback")},
        data={{dest="templates", source=data}}, run_args={"csv"}, max_input_entries=44}
    for _, command in ipairs({{"bin/luai.lua", "-a"}, {"bin/luainstaller.lua", "analyze"}}) do
        local ran, output = process.outputCommand(harness.lua_command(), {
            command[1], command[2], entry, "--search-dir=" .. vendor,
            "--module", "drivers.*", "--add-data", "templates=" .. data,
        })
        assert(ran and output:find("templates/txt", 1, true), output)
        local duplicate, reason = process.outputCommand(harness.lua_command(), {
            command[1], command[2], entry, "--static-module", "a=file.c", "--static-module=a=other.c",
        })
        assert(not duplicate and reason:find("--static-module", 1, true), reason)
    end
    local plan = success(api.trace(opts))
    assert(#plan.dependencies.scripts == 3 and #plan.dependencies.data == 41)
    local application = require("luainstaller.application")
    local data_opts = {entry=entry, data=opts.data, max_bundle_bytes=1024}
    local inputs = assert(application.collect(data_opts))
    local list = fs.listDirectory
    fs.listDirectory = function() error("interrupted!", 0) end
    local interrupted = application.verify(data_opts, nil, inputs)
    fs.listDirectory = list
    fails(interrupted, "InterruptedError")
    opts.entry = write("optional.lua", "local ok, driver = pcall(require, 'drivers.' .. ...)\n")
    local optional = success(api.trace(opts))
    local request = assert(harness.find_trace(optional.trace, "drivers.*"))
    assert(request.optional and request.classification == "dynamic" and #request.covered_by == 3)
    opts.entry = write("uncovered.lua", "pcall(require, 'other.' .. ...)\n")
    fails(api.analyze(opts), "DynamicRequireError")
    opts.entry = entry
    opts.modules = {"drivers.csv"}
    assert(#success(api.analyze(opts)).dependencies.scripts == 2)
    opts.modules = {"drivers.*"}
    opts.max_input_entries = 43
    assert(fails(api.analyze(opts), "ResourceLimitExceededError").limit == 43)
    opts.max_input_entries = 44
    opts.discovery_mode = "manual"
    assert(#success(api.analyze(opts)).dependencies.scripts == 2)
    opts.discovery_mode = "runtime"
    assert(#success(api.analyze(opts)).dependencies.scripts == 3)
    opts.discovery_mode = "static"
    opts.exclude = {path.join(vendor, "drivers/csv.lua")}
    fails(api.trace(opts), "InvalidOptionsError")
    opts.exclude = nil
    opts.entry = write("bad.lua", "require('drivers.' .. name)\nrequire('other.' .. name)")
    local err = fails(api.analyze(opts), "DynamicRequireError")
    assert(err.line_number == 2 or err.line == 2)
    opts.entry = entry
    opts.data[2] = {dest="templates/txt/child", source=path.join(data, "txt")}
    fails(api.analyze(opts), "DuplicateModuleError")
    opts.data[2] = nil
    opts.mode, opts.onefile_mode = "onefile", "no-extract"
    fails(api.bundle(opts), "UnsupportedOnefileModeError")
    opts.onefile_mode = nil
    local builds = {}
    for _, mode in ipairs({"onedir", "onefile"}) do
        opts.mode, opts.out = mode, path.join(root, "out " .. mode)
        local built = success(api.bundle(opts))
        assert(built.manifest.version == 3 and #built.manifest.data == 41)
        builds[#builds + 1] = built.executable
    end
    assert(fs.removeTree(project))
    for _, exe in ipairs(builds) do
        for _, name in ipairs({"csv", "pdf"}) do
            local ran, output = process.outputCommand(exe, {name}, clean, {working_directory=root})
            assert(ran and output:find("first-" .. name .. "-ok", 1, true), output)
        end
    end
end)
assert(fs.removeTree(root))
assert(ok, problem)
print("application bundle ok")
