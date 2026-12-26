--[[
Unexpected interruptions unwind owned runtime and onefile workspaces.

Author:
    WaterRun
File:
    build_cleanup.lua
Date:
    2026-10-12
Updated:
    2026-12-26
]]

local harness = dofile("test/support/harness.lua")
harness.install_loader()
local fs = require("luainstaller.fs")
local path = require("luainstaller.path")
local process = require("luainstaller.process")
local api = require("luainstaller")
local root = assert(fs.makePrivateDirectory("build-cleanup"))
local entry = path.join(root, "main.lua")
assert(fs.writeFile(entry, "print('cleanup-check')\n"))
local original_private, original_output, original_chunks = fs.makePrivateDirectory,
    process.outputCommand, fs.writeChunks
local original_remove = fs.removeTree
local owned = {}
fs.makePrivateDirectory = function(label, parent)
    local directory, err = original_private(label, parent)
    if directory and (label == "require-trace" or label == "onefile-work" or label == "luai-output") then
        owned[#owned + 1] = directory
    end
    return directory, err
end
local function cleanup_failure(operation, options, matches)
    local directory
    fs.removeTree = function(candidate)
        if matches(candidate) then
            directory = candidate
            error("injected cleanup exception", 0)
        end
        return original_remove(candidate)
    end
    local returned, response = pcall(operation, options)
    fs.removeTree = original_remove
    if directory and fs.pathType(directory) == "directory" then assert(original_remove(directory)) end
    assert(returned and not response.ok, "cleanup exception escaped the public result boundary")
    assert(directory and response.error.cleanup_path == directory, "lost the failed cleanup path")
    return response.error
end

local checked, failure = pcall(function()
    local function trace_directory(filename) return filename:find("luainstaller-require-trace-", 1, true) end
    local trace_opts = {entry=entry, discovery_mode="runtime", lua=harness.lua_command()}
    local cleanup = cleanup_failure(api.analyze, trace_opts, trace_directory)
    assert(cleanup.type == "FilesystemError", cleanup.message)
    assert(fs.writeFile(entry, "error('primary discovery failure')\n"))
    cleanup = cleanup_failure(api.analyze, trace_opts, trace_directory)
    assert(cleanup.type == "DiscoveryError" and cleanup.cleanup_error and cleanup.command_status,
        "cleanup exception obscured the failed discovery")
    assert(fs.writeFile(entry, "print('cleanup-check')\n"))

    local launcher = require("luainstaller.launcher")
    local generate = launcher.generateSource
    launcher.generateSource = function()
        error({type="LauncherGenerationError", message="injected generation failure"}, 0)
    end
    local failed_out = path.join(root, "failed-generation")
    cleanup = cleanup_failure(api.bundle, {entry=entry, out=failed_out},
        function(filename) return path.dirname(filename) == root end)
    launcher.generateSource = generate
    assert(cleanup.type == "LauncherGenerationError" and cleanup.cleanup_error
        and fs.pathType(failed_out) == "missing", "cleanup exception obscured generation failure")
    assert(#assert(fs.listDirectory(root, 10)) == 1, "failed staging cleanup retained the output lock")

    fs.writeChunks = function(file, ...)
        if file:match("/launcher%.c$") then
            error({type="InterruptedError", message="cancelled", path=file}, 0)
        end
        return original_chunks(file, ...)
    end
    local cancelled = api.bundle({entry=entry, out=failed_out})
    fs.writeChunks = original_chunks
    assert(not cancelled.ok and cancelled.error.type == "InterruptedError" and cancelled.error.path
        and cancelled.error.output_path == failed_out and not cancelled.error.committed,
        "directory build lost a structured interruption")
    assert(#assert(fs.listDirectory(root, 10)) == 1, "interruption retained staging or the output lock")

    if package.config:sub(1, 1) == "\\" then
        local remove = fs.removeFile
        for _, mode in ipairs({"brief", "persistent", "denied"}) do
            local attempts = 0
            fs.removeFile = function(file)
                if path.basename(file) ~= "lua-abi-probe.exe" then return remove(file) end
                attempts = attempts + 1
                if mode == "denied" then return nil, "not shared", 5 end
                if attempts > 1 and mode == "brief" then return remove(file) end
                local handle = assert(io.open(file, "rb"))
                local removed, cause, code = remove(file)
                assert(handle:close())
                assert(not removed and cause)
                return nil, cause, code
            end
            local built = api.bundle({entry=entry, out=path.join(root, mode)})
            fs.removeFile = remove
            if mode == "brief" then
                assert(built.ok and attempts == 2, built.error and built.error.message)
            else
                assert(not built.ok and built.error.type == "FilesystemError")
                assert(attempts == (mode == "denied" and 1 or 6))
                assert(built.error.windows_error == (mode == "denied" and 5 or 32))
                assert(built.error.cause and built.error.path == built.error.executable)
                assert(fs.pathType(path.join(root, mode)) == "missing")
            end
        end
    end
    local first = "assert(debug.getinfo(1, 'S').source == '@' .. arg[0])\nrequire('first_read')\n"
    local module = path.join(root, "first_read.lua")
    assert(fs.writeFile(module, "return true\n"))
    assert(fs.writeFile(entry, first))
    local replaced = false
    process.outputCommand = function(executable, arguments, environment, options)
        if arguments and arguments[1] and arguments[1]:match("/trace%.lua$") then
            replaced = true
            assert(fs.writeFile(entry, "return false\n"))
            local ok, output, status = original_output(executable, arguments, environment, options)
            assert(fs.writeFile(entry, first))
            return ok, output, status
        end
        return original_output(executable, arguments, environment, options)
    end
    local snapshot = api.analyze({entry=entry, discovery_mode="runtime", lua=harness.lua_command()})
    process.outputCommand = original_output
    assert(replaced and snapshot.ok and snapshot.dependencies.scripts[1] == module,
        "runtime discovery did not use the validated entry bytes")
    process.outputCommand = function(executable, arguments, environment, options)
        if arguments and arguments[1] and arguments[1]:match("/trace%.lua$") then
            error({type="InterruptedError", message="injected runtime interruption"}, 0)
        end
        return original_output(executable, arguments, environment, options)
    end
    local called, traced = pcall(api.analyze, {entry=entry, discovery_mode="runtime", lua=harness.lua_command()})
    process.outputCommand = original_output
    assert(called and not traced.ok and traced.error.type == "InterruptedError",
        "runtime interruption escaped the public result boundary")
    for _, directory in ipairs(owned) do
        assert(fs.pathType(directory) == "missing", "interrupted trace left its workspace: " .. directory)
    end
    fs.writeChunks = function(file, producer, limit)
        if file:match("/payload%.inc$") then
            error({type="InterruptedError", message="injected payload interruption"}, 0)
        end
        return original_chunks(file, producer, limit)
    end
    local out = path.join(root, package.config:sub(1, 1) == "\\" and "app.exe" or "app")
    local bundled, built = pcall(api.bundle, {entry=entry, out=out, mode="onefile"})
    fs.writeChunks = original_chunks
    assert(bundled and not built.ok and built.error.type == "InterruptedError",
        "onefile interruption escaped the public result boundary")
    assert(fs.pathType(out) == "missing", "interrupted build published an output")
    local dependency = path.join(root, "dependency.lua")
    assert(fs.writeFile(entry, "print(require('dependency'))\n"))
    assert(fs.writeFile(dependency, "return 1\n"))
    local bundler = require("luainstaller.bundler")
    local original_bundle = bundler.bundleOnedir
    local options = {entry=entry, out=out, mode="onefile", onefile_mode="extract"}
    bundler.bundleOnedir = function(opts)
        local staged = original_bundle(opts)
        if staged.ok then assert(fs.writeFile(dependency, "return 2\n")) end
        return staged
    end
    local changed = api.bundle(options)
    bundler.bundleOnedir = original_bundle
    assert(not changed.ok and changed.error.type == "SourceChangedError"
        and changed.error.source_path == dependency and changed.error.expected_hash ~= changed.error.actual_hash
        and fs.pathType(out) == "missing", "source change during the outer build was accepted")

    bundler.bundleOnedir = function(opts)
        return {ok=false, error={type="FilesystemError", committed=true,
            message="inner cleanup failed", path=opts.out}}
    end
    local failed = api.bundle(options)
    bundler.bundleOnedir = original_bundle
    assert(not failed.ok and failed.error.type == "FilesystemError" and not failed.error.committed
        and failed.error.output_path == out and fs.pathType(out) == "missing",
        "private staging was reported as the final program")

    cleanup = cleanup_failure(api.bundle, options, function(filename)
        return path.basename(filename):find("luainstaller-onefile-work-", 1, true) == 1
    end)
    assert(cleanup.type == "FilesystemError" and cleanup.committed and cleanup.output_path == out,
        "cleanup failure hid the published program")
    assert(fs.removeFile(dependency))
    assert(fs.removeFile(entry))
    local ran, output = process.outputCommand(out, {}, {LUA_PATH="", LUA_CPATH="", TEMP=root, TMP=root, TMPDIR=root})
    assert(ran and output:match("^2"), "published program did not contain the new source: " .. tostring(output))
    for _, directory in ipairs(owned) do
        assert(fs.pathType(directory) == "missing", "interrupted build left its workspace: " .. directory)
    end
end)
fs.makePrivateDirectory, process.outputCommand, fs.writeChunks = original_private, original_output, original_chunks
fs.removeTree = original_remove
for _, directory in ipairs(owned) do
    if fs.pathType(directory) == "directory" then assert(fs.removeTree(directory)) end
end
assert(fs.removeTree(root))
assert(checked, failure)
print("protected build cleanup ok")
