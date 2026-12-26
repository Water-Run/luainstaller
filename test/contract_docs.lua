--[[
@file test/contract_docs.lua
@brief Documentation-derived contract tests for luainstaller.

These tests exercise behavior promised in README.adoc and docs/*.adoc.
They intentionally build small fixtures in /tmp so the assertions are not
coupled to the implementation's sample applications.

Author:
    WaterRun
File:
    contract_docs.lua
Date:
    2026-06-27
Updated:
    2026-12-26
]]

dofile("test/release_docs_contract.lua")

local harness = dofile("test/support/harness.lua")
harness.install_loader()
local luainstaller = require("luainstaller")

local shell_quote = harness.shell_quote
local run = harness.run
local command_output_trimmed = harness.command_output_trimmed
local file_exists = harness.file_exists
local read_file = harness.read_file
local write_file = harness.write_file
local assert_contains = harness.assert_contains
local assert_not_contains = harness.assert_not_contains
local make_temp_dir = harness.make_temp_dir
local remove_tree = harness.remove_tree
local mkdir = harness.mkdir
local find_trace = harness.find_trace
local assert_error = harness.assert_error
local invoke_cli = harness.invoke_cli
local lua_command = harness.lua_command()

local function check_cli_surfaces_contract()
    local code, out, err = invoke_cli("luai", { "-h" })
    assert(code == 0)
    assert_contains(out, "Usage: luai")
    assert_contains(out, "luai -l [log options]")
    assert_contains(out, "--file-mode <mode>")
    assert_contains(out, "-M")
    local flags = read_file("src/cli.lua"):match("local application_options = {(.-)\n}")
    local modern = select(2, invoke_cli("luainstaller", {"help"}))
    local seen = 0
    for flag, key in flags:gmatch('{"(%-%-[%w%-]+)", "([%w_]+)"') do
        seen = seen + 1
        assert_contains(out, flag)
        assert_contains(modern, flag)
        assert_contains(read_file("src/init.lua"), key .. " = true")
        for _, prefix in ipairs({"docs/", "docs/zh-CN/"}) do
            local usage = read_file(prefix .. "USAGE.adoc")
            assert_contains(usage, flag)
            assert_contains(usage, key)
        end
        assert_contains((read_file("luainstaller.1"):gsub("\\%-", "-")), flag)
    end
    assert(seen == 16)
    for _, option in ipairs({"--runtime-timeout", "--max-source-bytes",
        "--max-bundle-bytes", "--max-trace-bytes"}) do
        assert_contains(out, option)
    end
    assert(err == "")

    assert_contains(read_file("docs/USAGE.adoc"), "luai -l --level error --limit 20")
    assert_contains(read_file("docs/zh-CN/USAGE.adoc"), "luai -l --level error --limit 20")
    assert_contains(read_file("docs/BUNDLING.adoc"), "same filename")
    assert_contains(read_file("docs/zh-CN/BUNDLING.adoc"), "同名 C 模块")
    assert_contains(read_file("docs/BUNDLING.adoc"),
        "Bundled C modules are loaded from their recorded file paths.")

    code, out, err = invoke_cli("luainstaller", { "help" })
    assert(code == 0)
    assert_contains(out, "Usage: luainstaller")
    assert_contains(out, "--runtime-timeout")
    assert_contains(out, "--file-mode <mode>")
    assert_contains(out, "--no-moon-detect")
    assert(err == "")

    code, out, err = invoke_cli("luai", { "build", "app.lua" })
    assert(code ~= 0)
    assert(out == "")
    assert_contains(err, "unknown luai command")

    code, out, err = invoke_cli("luainstaller", { "-b", "app.lua" })
    assert(code ~= 0)
    assert(out == "")
    assert_contains(err, "unknown luainstaller command")

    local root = make_temp_dir("cli-runtime-args")
    mkdir(root .. "/app")
    write_file(root .. "/app/main.lua", [[
local name = arg[1]
if name == "--plugin=alpha" then
    require("alpha")
else
    require("beta")
end
]])
    write_file(root .. "/app/alpha.lua", "return { name = 'alpha' }\n")
    write_file(root .. "/app/beta.lua", "return { name = 'beta' }\n")

    code, out, err = invoke_cli("luainstaller", {
        "analyze",
        root .. "/app/main.lua",
        "--discovery-mode",
        "runtime",
        "--lua",
        lua_command,
        "--",
        "--plugin=alpha",
    })
    assert(code == 0)
    assert_contains(out, "Analysis complete")
    assert_contains(out, "Lua scripts: 1")
    assert(err == "")
    remove_tree(root)

    print("cli surfaces contract ok")
end

local function check_resource_contracts()
    for _, file in ipairs({"README.adoc", "README.zh-CN.adoc"}) do
        assert_contains(read_file(file), "luarocks install --only-server=https://luarocks.org luainstaller")
    end
    for _, prefix in ipairs({"docs/", "docs/zh-CN/"}) do
        local usage = read_file(prefix .. "USAGE.adoc")
        assert_contains(usage, "[#usage-limits]")
        assert_contains(usage, "--runtime-timeout 120")
        assert_contains(usage, "8 MiB")
        assert_contains(usage, "128 MiB")
        assert_contains(usage, "32 MiB")
        for _, field in ipairs({"runtime_timeout", "max_source_bytes",
            "max_bundle_bytes", "max_trace_bytes", "ResourceLimitExceededError"}) do
            assert_contains(usage, field)
        end
        local troubleshooting = read_file(prefix .. "TROUBLESHOOTING.adoc")
        assert_contains(troubleshooting, "[#troubleshooting-install]")
        assert_contains(troubleshooting, "[#troubleshooting-limits]")
        assert_contains(troubleshooting, "--only-server=https://luarocks.org")
        assert_contains(troubleshooting, "check_certificates true")
        assert_contains(troubleshooting, "unable to get ModuleFileName")
    end
    local root = make_temp_dir("documented-resource-limit")
    local entry = root .. "/main.lua"
    write_file(entry, "return 'larger than eight bytes'\n")
    local rejected = luainstaller.analyze({entry=entry, discovery_mode="static",
        max_source_bytes=8})
    assert_error(rejected, "ResourceLimitExceededError")
    assert(rejected.error.resource == "source-bytes" and rejected.error.limit == 8)
    remove_tree(root)
    print("resource documentation contract ok")
end

local function check_discovery_contracts()
    local root = make_temp_dir("discovery")
    mkdir(root .. "/app/plugin")
    write_file(root .. "/app/main.lua", [[
local model = require("model")
local storage = require 'storage'
local reports = require([=[reports]=])
local ok, optional = pcall(require, "optional.missing")
print(model.name, storage.name, reports.name, ok, optional)
]])
    write_file(root .. "/app/model.lua", "return { name = 'model' }\n")
    write_file(root .. "/app/storage.lua", "return { name = 'storage' }\n")
    write_file(root .. "/app/reports.lua", "return { name = 'reports' }\n")
    write_file(root .. "/app/plugin/manual.lua", "return { name = 'manual' }\n")

    local analyzed = luainstaller.analyze({
        entry = root .. "/app/main.lua",
        max_deps = 20,
    })
    assert(analyzed.ok == true, analyzed.error and analyzed.error.message)
    assert(#analyzed.dependencies.scripts == 3, "static literal discovery should find three required Lua modules")
    assert(find_trace(analyzed.trace, "model"))
    assert(find_trace(analyzed.trace, "storage"))
    assert(find_trace(analyzed.trace, "reports"))
    local optional = assert(find_trace(analyzed.trace, "optional.missing"))
    assert(optional.optional == true)
    assert(optional.classification == "missing")
    assert(optional.reason == "optional-missing")

    local manual = luainstaller.analyze({
        entry = root .. "/app/main.lua",
        discovery_mode = "manual",
        include = { root .. "/app/plugin/manual.lua", root .. "/app/storage.lua" },
        exclude = { "storage.lua" },
        max_deps = 20,
    })
    assert(manual.ok == true, manual.error and manual.error.message)
    assert(#manual.dependencies.scripts == 1, "manual discovery should include explicit files after excludes")
    assert(manual.dependencies.scripts[1]:match("plugin/manual%.lua$"))

    local dynamic_root = root .. "/dynamic"
    mkdir(dynamic_root)
    write_file(dynamic_root .. "/main.lua", [[
local name = "dynamic"
require(name)
require("plugin." .. name)
]])
    local dynamic = luainstaller.analyze({
        entry = dynamic_root .. "/main.lua",
        max_deps = 20,
    })
    assert_error(dynamic, "DynamicRequireError")
    assert_contains(dynamic.error.message, "dynamic")
    mkdir(dynamic_root .. "/plugin")
    write_file(dynamic_root .. "/dynamic.lua", "return {}\n")
    write_file(dynamic_root .. "/plugin/dynamic.lua", "return {}\n")
    local dynamic_includes = { dynamic_root .. "/dynamic.lua", dynamic_root .. "/plugin/dynamic.lua" }
    assert_error(luainstaller.analyze({
        entry = dynamic_root .. "/main.lua",
        include = dynamic_includes,
    }), "DynamicRequireError")
    local explicit_dynamic = luainstaller.analyze({
        entry = dynamic_root .. "/main.lua",
        discovery_mode = "manual",
        include = dynamic_includes,
    })
    assert(explicit_dynamic.ok and #explicit_dynamic.dependencies.scripts == 2,
        "manual discovery with includes must support computed require names")
    write_file(dynamic_root .. "/optional.lua", "pcall(require, 'plugin.' .. name)\n")
    local declared = luainstaller.analyze({
        entry = dynamic_root .. "/optional.lua",
        modules = {"plugin.dynamic"},
    })
    assert(declared.ok and #declared.dependencies.scripts == 1)
    assert(find_trace(declared.trace, "plugin.*").optional)

    local limit_root = root .. "/limit"
    mkdir(limit_root)
    write_file(limit_root .. "/main.lua", "require('a')\n")
    write_file(limit_root .. "/a.lua", "require('b')\nreturn {}\n")
    write_file(limit_root .. "/b.lua", "return {}\n")
    local limited = luainstaller.analyze({
        entry = limit_root .. "/main.lua",
        max_deps = 1,
    })
    assert_error(limited, "DependencyLimitExceededError")

    local missing_include = luainstaller.analyze({
        entry = root .. "/app/main.lua",
        discovery_mode = "manual",
        include = { root .. "/app/no-such-plugin.lua" },
    })
    assert_error(missing_include, "ScriptNotFoundError")

    remove_tree(root)
    print("discovery contracts ok")
end

local function check_manual_exclude_contracts()
    local root = make_temp_dir("manual-exclude")
    mkdir(root .. "/app/auto")
    mkdir(root .. "/app/plugin")
    write_file(root .. "/app/main.lua", [[
require("auto.alpha")
require("auto.storage")
require("plugin.extra")
]])
    write_file(root .. "/app/auto/alpha.lua", "return { name = 'alpha' }\n")
    write_file(root .. "/app/auto/storage.lua", "return { name = 'storage' }\n")
    write_file(root .. "/app/plugin/extra.lua", "return { name = 'extra' }\n")

    local alpha = root .. "/app/auto/alpha.lua"
    local storage = root .. "/app/auto/storage.lua"
    local extra = root .. "/app/plugin/extra.lua"

    local automatic = luainstaller.analyze({
        entry = root .. "/app/main.lua",
        exclude = { alpha, "storage.lua", "plugin/extra.lua" },
        max_deps = 1,
    })
    assert(automatic.ok == true, automatic.error and automatic.error.message)
    assert(#automatic.dependencies.scripts == 0,
        "exclude must win over automatic discovery by exact path, basename, and path-suffix")

    local manual = luainstaller.analyze({
        entry = root .. "/app/main.lua",
        discovery_mode = "manual",
        include = { alpha, storage, extra },
        exclude = { alpha, "storage.lua", "plugin/extra.lua" },
        max_deps = 20,
    })
    assert(manual.ok == true, manual.error and manual.error.message)
    assert(#manual.dependencies.scripts == 0,
        "exclude must win over manual includes by exact path, basename, and path-suffix")

    local no_depscan = luainstaller.analyze({
        entry = root .. "/app/main.lua",
        depscan = false,
        include = { extra },
        max_deps = 20,
    })
    assert(no_depscan.ok == true, no_depscan.error and no_depscan.error.message)
    assert(#no_depscan.dependencies.scripts == 1,
        "--no-depscan/depscan=false must disable automatic scanning and keep manual includes")
    assert(no_depscan.dependencies.scripts[1]:match("plugin/extra%.lua$"))
    assert(not find_trace(no_depscan.trace, "auto.alpha"))
    assert(find_trace(no_depscan.trace, "plugin.extra"))

    -- Basename exclude must not match a longer suffix (util.lua vs myutil.lua).
    write_file(root .. "/app/main2.lua", "require('myutil')\n")
    write_file(root .. "/app/myutil.lua", "return { name = 'myutil' }\n")
    local suffix_trap = luainstaller.analyze({
        entry = root .. "/app/main2.lua",
        exclude = { "util.lua" },
        max_deps = 20,
    })
    assert(suffix_trap.ok == true, suffix_trap.error and suffix_trap.error.message)
    assert(#suffix_trap.dependencies.scripts == 1,
        "excluding util.lua must not drop myutil.lua")
    assert(suffix_trap.dependencies.scripts[1]:match("myutil%.lua$"))

    remove_tree(root)
    print("manual and exclude contracts ok")
end

local function check_runtime_discovery_contract()
    local root = make_temp_dir("runtime")
    mkdir(root .. "/app")
    write_file(root .. "/app/main.lua", [[
if arg[1] == "alpha" then
    require("alpha")
else
    require("beta")
end
]])
    write_file(root .. "/app/alpha.lua", "return { name = 'alpha' }\n")
    write_file(root .. "/app/beta.lua", "return { name = 'beta' }\n")

    local runtime = luainstaller.analyze({
        entry = root .. "/app/main.lua",
        discovery_mode = "runtime",
        run_args = { "alpha" },
        lua = lua_command,
        max_deps = 20,
    })
    assert(runtime.ok == true, runtime.error and runtime.error.message)
    assert(#runtime.dependencies.scripts == 1, "runtime discovery should record only the executed branch")
    assert(runtime.dependencies.scripts[1]:match("alpha%.lua$"))
    assert(find_trace(runtime.trace, "alpha"))
    assert(not find_trace(runtime.trace, "beta"))

    remove_tree(root)
    print("runtime discovery contract ok")
end

local function check_option_validation_contracts()
    assert_error(luainstaller.analyze(nil), "InvalidOptionsError")
    assert_error(luainstaller.analyze({}), "InvalidOptionsError")
    assert_error(luainstaller.analyze({ entry = "" }), "InvalidOptionsError")
    assert_error(luainstaller.analyze({
        entry = "test/runtime_bundle/main.lua",
        discovery_mode = "sideways",
    }), "InvalidOptionsError")
    assert_error(luainstaller.trace({
        entry = "test/runtime_bundle/main.lua",
        target_os = "plan9",
    }), "UnsupportedPlatformError")
    assert_error(luainstaller.analyze({
        entry = "test/runtime_bundle/main.lua",
        max_deps = 0,
    }), "InvalidOptionsError")
    assert_error(luainstaller.analyze({
        entry = "test/runtime_bundle/main.lua",
        include = { 42 },
    }), "InvalidOptionsError")
    assert_error(luainstaller.analyze({
        entry = "test/runtime_bundle/main.lua",
        exclude = { false },
    }), "InvalidOptionsError")
    assert_error(luainstaller.analyze({
        entry = "test/runtime_bundle/main.lua",
        run_args = { {} },
    }), "InvalidOptionsError")
    print("option validation contracts ok")
end

local function check_output_safety_contracts()
    assert_error(luainstaller.bundle({
        entry = "test/runtime_bundle/main.lua",
        out = "",
        max_deps = 20,
    }), "InvalidOutputError")
    assert_error(luainstaller.bundle({
        entry = "test/runtime_bundle/main.lua",
        out = ".",
        max_deps = 20,
    }), "InvalidOutputError")
    assert_error(luainstaller.bundle({
        entry = "test/runtime_bundle/main.lua",
        out = "/",
        max_deps = 20,
    }), "InvalidOutputError")

    local cwd = command_output_trimmed("pwd")
    assert_error(luainstaller.bundle({
        entry = "test/runtime_bundle/main.lua",
        out = cwd,
        max_deps = 20,
    }), "InvalidOutputError")

    local root = make_temp_dir("output-safety")
    local target = root .. "/target"
    local link = root .. "/link"
    mkdir(target)
    local linked = harness.command_result(
        "ln -s " .. shell_quote(target) .. " " .. shell_quote(link) .. " >/dev/null 2>&1")
    if linked and harness.command_result(
        "test -L " .. shell_quote(link) .. " >/dev/null 2>&1") then
        assert_error(luainstaller.bundle({
            entry = "test/runtime_bundle/main.lua",
            out = link,
            max_deps = 20,
        }), "InvalidOutputError")
        assert_error(luainstaller.bundle({
            entry = "test/runtime_bundle/main.lua",
            out = link,
            mode = "onefile",
            max_deps = 20,
        }), "InvalidOutputError")
    end
    remove_tree(root)
    print("output safety contracts ok")
end

local function check_manifest_and_marker_contracts()
    local root = make_temp_dir("manifest")
    local out = root .. "/runtime-demo"
    local bundled = luainstaller.bundle({
        entry = "test/runtime_bundle/main.lua",
        out = out,
        max_deps = 120,
    })
    assert(bundled.ok == true, bundled.error and bundled.error.message)

    local manifest_path = out .. "/.luai/manifest.lua"
    local marker_path = out .. "/.luai/generated-output.txt"
    assert(file_exists(manifest_path), "manifest must be inspectable Lua data")
    assert(file_exists(marker_path), "generated output marker must be written")
    assert_contains(read_file(manifest_path), "-- generated by luainstaller")
    local manifest = assert(loadfile(manifest_path))()
    assert(manifest.version == 3)
    assert(manifest.hash_algorithm == "sha256")
    assert(#manifest.entry.content_hash == 64)
    assert(type(manifest.entry.source_id) == "string")
    assert(manifest.entry.source_path == nil)
    assert(type(manifest.platform.host.os) == "string")
    assert(type(manifest.platform.host.arch) == "string")
    assert(type(manifest.platform.target.os) == "string")
    assert(type(manifest.platform.target.arch) == "string")
    assert(manifest.output.mode == "onedir")
    assert(type(manifest.modules.lua) == "table")
    assert(type(manifest.modules.native) == "table")
    assert(type(manifest.trace) == "table")
    assert(type(manifest.compatibility) == "table")
    assert(not file_exists(out .. "/.luai/lua"), "onedir embeds Lua sources instead of copying them as files")

    local marker = read_file(marker_path)
    assert_contains(marker, "luainstaller-generated-output-v2")
    assert_contains(marker, "output_dir=" .. out)
    assert_contains(marker, "dir\t.luai/build")
    assert_contains(marker, "file\t.luai/manifest.lua\t")
    local marked_executable = false
    for line in marker:gmatch("[^\n]+") do
        local kind, name, hash = line:match("^(file)\t([^\t]+)\t(%x+)$")
        if kind == "file" and name == out:match("([^/]+)$") and #hash == 64 then
            marked_executable = true
        end
    end
    assert(marked_executable, "generated marker must record a top-level generated file and hash")

    local exe = out .. "/" .. out:match("([^/]+)$")
    local empty_path = root .. "/empty-path"
    mkdir(empty_path)
    assert_contains(run("env -i PATH=" .. shell_quote(empty_path) .. " "
        .. shell_quote(exe) .. " contract"), "hello contract")
    remove_tree(root)
    print("manifest and marker contracts ok")
end

local function check_bundled_searcher_contract()
    local root = make_temp_dir("searcher")
    mkdir(root .. "/app")
    mkdir(root .. "/host")
    local entry = root .. "/app/main.lua"
    write_file(entry, [[
package.preload["preload_override"] = function()
    return { source = "preload" }
end
local shadow = require("shadow")
local override = require("preload_override")
print("shadow=" .. shadow.source)
print("override=" .. override.source)
]])
    write_file(root .. "/app/shadow.lua", "return { source = 'bundled' }\n")
    write_file(root .. "/app/preload_override.lua", "return { source = 'bundled-preload' }\n")
    write_file(root .. "/host/shadow.lua", "return { source = 'host' }\n")

    local out = root .. "/searcher-demo"
    local bundled = luainstaller.bundle({
        entry = entry,
        out = out,
        max_deps = 20,
    })
    assert(bundled.ok == true, bundled.error and bundled.error.message)

    local exe = out .. "/" .. out:match("([^/]+)$")
    local empty_path = root .. "/empty-path"
    mkdir(empty_path)
    local output = run("cd " .. shell_quote(root .. "/host")
        .. " && env -i PATH=" .. shell_quote(empty_path)
        .. " LUA_PATH='./?.lua;;' " .. shell_quote(exe))
    assert_contains(output, "shadow=bundled")
    assert_contains(output, "override=preload")
    assert_not_contains(output, "shadow=host")
    assert_not_contains(output, "override=bundled-preload")

    remove_tree(root)
    print("bundled searcher contract ok")
end

local function check_logging_contracts()
    local root = make_temp_dir("logs")
    local home = root .. "/home"
    mkdir(home)
    local script = harness.loader_prelude() .. [[
local luainstaller = require("luainstaller")
assert(luainstaller.clearLogs() == true)
assert(luainstaller.analyze({ entry = "test/no-such-file.lua" }).ok == false)
local all = luainstaller.getLogs({ limit = 10 })
assert(#all >= 1)
local errors = luainstaller.getLogs({ level = luainstaller.LogLevel.ERROR, limit = 1 })
assert(#errors == 1)
assert(errors[1].level == luainstaller.LogLevel.ERROR)
assert(errors[1].action == "analyze")
assert(errors[1].details.error_type == "ScriptNotFoundError")
local log_path = os.getenv("HOME") .. "/.luainstaller/logs.lua"
local input = assert(io.open(log_path, "rb"))
local persisted = assert(input:read("*a"))
assert(input:close())
local chunk = assert(require("luainstaller.compat").loadText(persisted, "@logs.lua", {}))
assert(type(chunk()) == "table", "persisted logs must remain loadable")
assert(require("luainstaller.process").output(
    "test ! -e " .. require("luainstaller.process").shellQuote(log_path .. ".lock")))
assert(luainstaller.clearLogs() == true)
assert(#luainstaller.getLogs({ limit = 10 }) == 0)
print("logging contract child ok")
]]
    assert_contains(run("HOME=" .. shell_quote(home) .. " "
        .. shell_quote(lua_command) .. " -e " .. shell_quote(script)),
        "logging contract child ok")
    remove_tree(root)
    print("logging contracts ok")
end

local function check_documentation_contract()
    local expected_docs = {
        "docs/BUNDLING.adoc",
        "docs/IMPLEMENTATION.adoc",
        "docs/INSTALL.adoc",
        "docs/LUAJIT.adoc",
        "docs/PLATFORMS-NATIVE-LIMITS.adoc",
        "docs/RELINKING.adoc",
        "docs/TESTING.adoc",
        "docs/TROUBLESHOOTING.adoc",
        "docs/USAGE.adoc",
    }
    local expected_zh_docs = {
        "docs/zh-CN/BUNDLING.adoc",
        "docs/zh-CN/IMPLEMENTATION.adoc",
        "docs/zh-CN/INSTALL.adoc",
        "docs/zh-CN/LUAJIT.adoc",
        "docs/zh-CN/PLATFORMS-NATIVE-LIMITS.adoc",
        "docs/zh-CN/RELINKING.adoc",
        "docs/zh-CN/TESTING.adoc",
        "docs/zh-CN/TROUBLESHOOTING.adoc",
        "docs/zh-CN/USAGE.adoc",
    }
    local docs, zh_docs = {}, {}
    local listing = run("find docs -type f -name '*.adoc' -print")
    for path in listing:gmatch("[^\r\n]+") do
        if path:match("^docs/zh%-CN/") then
            zh_docs[#zh_docs + 1] = path
        else
            docs[#docs + 1] = path
        end
    end
    table.sort(docs)
    table.sort(zh_docs)
    assert(#docs == #expected_docs, "docs/ must contain exactly the documented guides")
    for index, path in ipairs(expected_docs) do
        assert(docs[index] == path, "unexpected documentation path: " .. tostring(docs[index]))
        local text = read_file(path)
        assert_contains(text, "xref:../README.adoc#documentation-index[Back to documentation index]")
    end
    assert(#zh_docs == #expected_zh_docs, "docs/zh-CN/ must mirror the documented guides")
    for index, path in ipairs(expected_zh_docs) do
        assert(zh_docs[index] == path, "unexpected translation path: " .. tostring(zh_docs[index]))
        local text = read_file(path)
        assert_contains(text, "xref:../../README.zh-CN.adoc#documentation-index[返回文档索引]")
    end

    local implementation = read_file("docs/IMPLEMENTATION.adoc")
    assert_contains(implementation, "luainstaller-generated-output-v2")
    assert_contains(implementation, "SHA-256")
    assert_contains(implementation, "loader data")
    assert_contains(implementation, "SourceChangedError")

    local bundling = read_file("docs/BUNDLING.adoc")
    assert_contains(bundling, "one-time removal")
    assert_contains(bundling, "recursive")
    assert_contains(bundling, "exact file set")
    assert_contains(bundling, "source_id")
    assert_contains(bundling, "Build-host absolute")
    assert_contains(bundling, "arg[0]")
    assert_contains(bundling, "Lua-MIT.txt")
    assert_contains(bundling, "extractor.c")
    assert_not_contains(bundling, "32-bit FNV-1a")

    local usage = read_file("docs/USAGE.adoc")
    assert_contains(usage, "DynamicRequireError")
    assert_contains(usage, "--max-deps")
    assert_contains(usage, "limit the combined Lua and native dependency files")
    assert_contains(usage, "LUA_CPATH")
    assert_contains(usage, "Build results include a `warnings` list")
    assert_contains(usage, "luainstaller.VERSION")

    local testing = read_file("docs/TESTING.adoc")
    assert_contains(testing, "test/production_edges.lua")
    assert_contains(testing, "test/exclusive_directory.lua")
    assert_contains(testing, "tools/test-lua-versions.ps1")
    assert_contains(testing, "Windows with MSVC and the Windows SDK")
    assert_contains(testing, "`windows-2022`")
    assert_contains(testing, "GitHub-hosted runners are accepted")
    assert_contains(testing, "not release prerequisites")
    assert_not_contains(testing, "Windows 11")
    assert_not_contains(testing, "mandatory physical")
    assert_contains(testing, "SHA-256")
    assert_contains(testing, "private empty directory")
    assert_contains(testing, "lua-cjson-2.1.0.10-1.src.rock")
    assert_contains(testing, "LUAI_REQUIRE_FULL_EDGE_COVERAGE=1")
    assert_contains(testing, "do not substitute for the Windows MSVC job")
    assert_contains(testing, "tip of `main`")

    local ci = read_file(".github/workflows/ci.yml")
    assert_contains(ci, "runs-on: windows-2022")
    assert_contains(ci, "tools\\test-lua-versions.ps1")
    assert_contains(ci, "windows-lua-${{ matrix.lua }}-evidence")
    assert_contains(ci, "actions/upload-artifact@")
    assert_contains(ci, "linux-x86-native:")
    assert_contains(ci, "gcc-mingw-w64-i686")
    assert_contains(ci, "tools/cc-m32.sh")
    assert_contains(ci, "LUAI_EXPECT_HOST_ARCH=x86")

    local portable_host = read_file("tools/test-portable-host.sh")
    assert_contains(portable_host, "TERMUX__PREFIX")
    assert_contains(portable_host, "FreeBSD")

    local benchmark = read_file("tools/benchmark-real-world.sh")
    local realworld_cases = read_file("test/REALWORLD_CASES.txt")
    assert_not_contains(testing, "--require-engine")
    assert_not_contains(benchmark, "--require-engine")
    assert_not_contains(realworld_cases, "--require-engine")
    assert_contains(benchmark, [[-d "$discovery"]])
    assert_contains(benchmark, "https://github.com/lunarmodules/luacheck")
    assert_contains(benchmark, "tp.connect")
    assert_contains(benchmark, [[exit "$benchmark_status"]])
    assert_not_contains(benchmark, "adnzzzzZ/tinykeep")
    assert_not_contains(benchmark, "tp.gettime")
    assert_contains(testing, "\nbash tools/benchmark-real-world.sh")
    assert_contains(testing, "/tmp/luainstaller-benchmark-results-*/summary.txt")
    assert_contains(testing, "incomplete coverage")
    assert_contains(read_file("docs/zh-CN/TESTING.adoc"), "/tmp/luainstaller-benchmark-results-*/summary.txt")
    assert_contains(benchmark, "benchmark-command.lua")
    assert_not_contains(testing, "\nsh tools/benchmark-real-world.sh")
    assert_contains(realworld_cases, "-d static")
    assert_contains(realworld_cases, "-d <static|runtime>")
    assert_contains(realworld_cases, "bash tools/benchmark-real-world.sh")
    assert_not_contains(realworld_cases, " sh tools/benchmark-real-world.sh")
    assert_contains(realworld_cases, "https://github.com/lunarmodules/luacheck")
    assert_contains(realworld_cases, "tp.connect")
    assert_not_contains(realworld_cases, "adnzzzzZ/tinykeep")
    assert_not_contains(realworld_cases, "tp.gettime")

    local readme = read_file("README.adoc")
    assert_contains(readme, "luai")
    assert_contains(readme, "require(\"luainstaller\")")
    assert_contains(readme, "documentation-index")
    assert_contains(readme, "CHANGELOG.adoc")
    assert_contains(readme, "docs/RELINKING.adoc")
    assert_contains(readme, "LuaRocks is optional")
    assert_contains(readme, "Lua headers aren't needed")
    assert_contains(readme, "A Lua library that matches that interpreter's version")
    assert_not_contains(readme, "Lua headers and a Lua library")
    assert_contains(readme, "docs/INSTALL.adoc")
    assert_contains(readme, "README.zh-CN.adoc")
    assert_contains(readme, "https://www.youtube.com/watch?v=ctYfIRZeuYc")
    local readme_zh = read_file("README.zh-CN.adoc")
    assert_contains(readme_zh, "documentation-index")
    assert_contains(readme_zh, "docs/zh-CN/USAGE.adoc")
    assert_contains(readme_zh, "https://www.bilibili.com/video/BV1x6a16sEZx")
    assert_contains(harness.run_lua({ "bin/luai.lua", "-v" }), "luai " .. luainstaller.VERSION)
    assert_contains(harness.run_lua({ "bin/luainstaller.lua", "version" }),
        "luainstaller " .. luainstaller.VERSION)
    assert_contains(harness.run_lua({ "-e",
        'package.path = "./?.lua"; print(require("luainstaller").VERSION)',
    }), luainstaller.VERSION)

    local changelog = read_file("CHANGELOG.adoc")
    assert_contains(changelog, "== Unreleased")
    assert_contains(changelog, "== 1.1.1")
    assert_contains(changelog, "== 1.5.0")
    assert_contains(changelog, "This release reduces build setup")
    assert_contains(changelog, "== 1.1.0")
    assert_contains(changelog, "=== Upgrade notes")

    local platform_limits = read_file("docs/PLATFORMS-NATIVE-LIMITS.adoc")
    assert_contains(platform_limits, "LuaJIT")
    assert_contains(platform_limits, "evidence, not a platform allowlist")
    assert_contains(platform_limits, "doesn't cross-compile")
    assert_contains(platform_limits, "Lua headers aren't needed")
    assert_contains(platform_limits, "transitive dependencies")
    assert_contains(platform_limits, "weren't checked")
    assert_contains(platform_limits, "These warnings don't stop the build")

    assert_contains(read_file("docs/TESTING.adoc"), "pkg install bash")
    assert_contains(read_file("docs/TESTING.adoc"), "PID reuse")
    assert_contains(read_file("docs/zh-CN/TESTING.adoc"), "PID 复用")
    assert_contains(read_file("test/windows_native.lua"), "windows_process_identity.c")
    assert_contains(read_file("docs/zh-CN/TESTING.adoc"), "pkg install bash")
    local troubleshooting = read_file("docs/TROUBLESHOOTING.adoc")
    assert_contains(troubleshooting, "LuaSyntaxError")
    assert_contains(troubleshooting, "SourceChangedError")
    assert_contains(troubleshooting, "luainstaller-generated-output-v2")
    assert_contains(troubleshooting, "troubleshooting-native-dependencies")
    assert_contains(troubleshooting, "not found on build host")
    assert_contains(troubleshooting, "libstdc++")

    local manpage = read_file("luainstaller.1")
    assert_contains(manpage, "Lua 5.1")
    assert_contains(manpage, [[SHA\-256]])
    assert_contains(manpage, "luainstaller-generated-output-v2")

    local rockspec = read_file("luainstaller-1.9.2-1.rockspec")
    assert_contains(rockspec, '"lua >= 5.1, < 5.6"')

    local tool_scripts = table.concat({
        read_file("tools/test-lua-versions.sh"),
        read_file("tools/test-lua-versions.ps1"),
        read_file("tools/remote-test-linux.sh"),
        read_file("tools/remote-test-macos.sh"),
        read_file("tools/remote-test-windows.sh"),
        read_file("tools/benchmark-real-world.sh"),
    }, "\n")
    assert_not_contains(tool_scripts, "luainstaller-1.0.0-1.rockspec")
    assert_not_contains(tool_scripts, "luainstaller-1.1.0-1.rockspec")
    assert_contains(tool_scripts, "luainstaller-1.9.2-1.rockspec")

    local direct_output = run(harness.command(lua_command, {
        "test/runtime_bundle/main.lua",
        "docs",
    }))
    assert_contains(direct_output, "hello docs")

    local all_docs = table.concat({
        readme,
        read_file("docs/TESTING.adoc"),
        read_file("test/README.adoc"),
    }, "\n")
    assert_contains(all_docs, "test/contract_docs.lua")
    assert_contains(all_docs, "support/")
    assert_not_contains(all_docs, "xref:docs/README.adoc")
    assert_not_contains(all_docs, "link:docs/README.adoc")
    assert_not_contains(all_docs, "xref:docs/CLI.adoc")
    assert_not_contains(all_docs, "link:docs/CLI.adoc")
    print("documentation contract ok")
end

check_cli_surfaces_contract()
check_resource_contracts()
check_discovery_contracts()
check_manual_exclude_contracts()
check_runtime_discovery_contract()
check_option_validation_contracts()
check_output_safety_contracts()
check_manifest_and_marker_contracts()
check_bundled_searcher_contract()
check_logging_contracts()
check_documentation_contract()

print("documentation-derived contracts passed")
