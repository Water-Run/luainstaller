--[[
Lua-version compatibility contract tests for luainstaller.

Author:
    WaterRun
File:
    version_contract.lua
Date:
    2026-07-14
Updated:
    2026-12-15
]]

local harness = dofile("test/support/harness.lua")
harness.install_loader()

local compat = require("luainstaller.compat")
local process = require("luainstaller.process")
local info = compat.luaVersion()
local version = require("luainstaller").VERSION
assert(version == "1.9.0", "unexpected product version: " .. tostring(version))
assert(loadfile("luainstaller-" .. version .. "-1.rockspec"))
local rockspec_text = harness.read_file("luainstaller-" .. version .. "-1.rockspec")
harness.assert_contains(rockspec_text, 'version = "' .. version .. '-1"')
harness.assert_contains(rockspec_text, 'tag = "v' .. version .. '"')
harness.assert_contains(harness.read_file("luainstaller.1"), "luainstaller " .. version)

local expected_host_arch = os.getenv("LUAI_EXPECT_HOST_ARCH")
if expected_host_arch and expected_host_arch ~= "" then
    local detected_arch = require("luainstaller.platform").detectHost().arch
    assert(detected_arch == expected_host_arch, string.format(
        "host architecture mismatch: expected %s, got %s",
        expected_host_arch,
        tostring(detected_arch)
    ))
end

assert(info.major == 5, "Lua 5.x is required")
assert(info.minor >= 1, "Lua 5.1 or newer is required")
assert(info.official == true, "the matrix must run an official Lua interpreter")
assert(info.abi == string.format("lua%d.%d", info.major, info.minor))
assert(info.num == info.major * 100 + info.minor)

local matrix_prefix = os.getenv("LUAI_LUA_PREFIX")
if type(matrix_prefix) == "string" and matrix_prefix ~= ""
    and package.config:sub(1, 1) == "/"
    and require("luainstaller.platform").detectHost().os == "linux" then
    local fs = require("luainstaller.fs")
    local runtime = string.format(
        "%s/lib/liblua.so.%d.%d",
        matrix_prefix,
        info.major,
        info.minor
    )
    local static_runtime
    for _, candidate in ipairs({
        matrix_prefix .. "/lib/liblua.a",
        matrix_prefix .. "/lib64/liblua.a",
        matrix_prefix .. "/lib32/liblua.a",
        matrix_prefix .. "/liblua.a",
    }) do
        if fs.isRegularFile(candidate) then static_runtime = candidate break end
    end
    assert(fs.isRegularFile(runtime) or static_runtime,
        "Linux matrix prefix has neither ABI-versioned shared liblua nor liblua.a: "
            .. matrix_prefix)
end

local interpreter = harness.lua_command()
assert(type(interpreter) == "string" and interpreter ~= "")
local output = harness.run_lua({ "-e", "io.write(_VERSION)" })
assert(output == _VERSION, string.format(
    "child interpreter mismatch: expected %s, got %s",
    _VERSION,
    tostring(output)
))

local exact_release = os.getenv("LUAI_LUA_RELEASE")
local source_sha256 = os.getenv("LUAI_LUA_SOURCE_SHA256")
if exact_release or source_sha256 then
    local pinned_sources = {
        ["5.1.5"] = "2640fc56a795f29d28ef15e13c34a47e223960b0240e8cb0a82d9b0738695333",
        ["5.2.4"] = "b9e2e4aad6789b3b63a056d442f7b39f0ecfca3ae0f1fc0ae4e9614401b69f4b",
        ["5.3.6"] = "fc5fd69bb8736323f026672b1b7235da613d7177e72558893a0bdcd320466d60",
        ["5.4.9"] = "2335b6c582a52654f94612bf10d2f4672805d05329aa6568b1d8cd9e5c6fb8e6",
        ["5.5.1"] = "1c4b4068d67061f2a2231ad2b5422e77acea1487ea9890f6320af614f4373dce",
    }
    assert(type(exact_release) == "string" and pinned_sources[exact_release],
        "matrix did not identify a pinned exact Lua release")
    assert(source_sha256 == pinned_sources[exact_release],
        "matrix Lua source digest does not match its exact release")
    local release_major, release_minor = exact_release:match("^(%d+)%.(%d+)%.")
    assert(tonumber(release_major) == info.major
            and tonumber(release_minor) == info.minor,
        "matrix exact Lua release does not match the running ABI")
    local banner_ok, banner = process.outputCommand(interpreter, { "-v" })
    assert(banner_ok, banner)
    local expected_prefix = "Lua " .. exact_release
    assert(banner:sub(1, #expected_prefix) == expected_prefix
            and banner:sub(#expected_prefix + 1, #expected_prefix + 1):match("%s"),
        "interpreter banner does not report the pinned patch release: " .. banner)
end

local output_succeeded, direct_output = process.output(harness.command(interpreter, {
    "-e",
    "io.write('process-output-ok')",
}))
assert(output_succeeded and direct_output == "process-output-ok",
    "child process success and output must be observable")
local child_succeeded = process.output(harness.command(interpreter, {
    "-e",
    "os.exit(7)",
}))
assert(child_succeeded == false, "child process failure must be observable")

assert(compat.band(0xf0, 0x3c) == 0x30)
assert(compat.bor(0xf0, 0x0f) == 0xff)
assert(compat.bxor(0xaa, 0xff) == 0x55)
assert(compat.bnot(0) == 0xffffffff)
assert(compat.lshift(0x12, 8) == 0x1200)
assert(compat.rshift(0x12345678, 8) == 0x00123456)
assert(compat.rrotate(0x12345678, 8) == 0x78123456)
assert(compat.packU32BE(0x12345678) == "\18\52\86\120")

local loaded = assert(compat.loadText("return value", "@compat", { value = 42 }))
assert(loaded() == 42)
local bytecode = string.dump(function() return true end)
local rejected, reject_error = compat.loadText(bytecode, "@bytecode", {})
assert(rejected == nil)
assert(type(reject_error) == "string" and reject_error ~= "")

local hash = require("luainstaller.hash")
assert(hash.sha256("abc") ==
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
if info.minor >= 3 then
    assert(hash.backend() == "native-operators")
    local started = os.clock()
    hash.sha256(string.rep("a", 1024 * 1024))
    local elapsed = os.clock() - started
    assert(elapsed < 3, string.format("native SHA-256 backend is too slow: %.2fs", elapsed))
else
    local started = os.clock()
    hash.sha256(string.rep("a", 128 * 1024))
    local elapsed = os.clock() - started
    assert(elapsed < 15, string.format("portable SHA-256 backend is too slow: %.2fs", elapsed))
end

local product_files = {
    "src/analyzer.lua",
    "src/bundler.lua",
    "src/cgen.lua",
    "src/cli.lua",
    "src/compat.lua",
    "src/discovery.lua",
    "src/distribution_files.lua",
    "src/fs.lua",
    "src/windows_fs.lua",
    "src/windows_host.lua",
    "src/windows_host_source.lua",
    "src/hash.lua",
    "src/init.lua",
    "src/launcher.lua",
    "src/logger.lua",
    "src/lock_owner.lua",
    "src/lua_abi.lua",
    "src/native_profile.lua",
    "src/binary_info.lua",
    "src/application.lua",
    "src/native_build.lua",
    "src/compression.lua",
    "src/manifest.lua",
    "src/moon.lua",
    "src/onefile.lua",
    "src/path.lua",
    "src/platform.lua",
    "src/process.lua",
    "src/posix_host.lua",
    "src/posix_host_source.lua",
    "src/result.lua",
    "src/runtime.lua",
    "src/toolchain.lua",
}
for _, path in ipairs(product_files) do
    local chunk, load_error = loadfile(path)
    assert(chunk, path .. ": " .. tostring(load_error))
end

local analyzed = require("luainstaller").analyze({
    entry = "test/runtime_bundle/main.lua",
    max_deps = 120,
})
assert(analyzed.ok, analyzed.error and analyzed.error.message)
assert(#analyzed.dependencies.scripts == 1)

local original_jit = rawget(_G, "jit")
rawset(_G, "jit", { version = "simulated LuaJIT", status = function() return true end })
local jit_result = require("luainstaller").analyze({
    entry = "test/runtime_bundle/main.lua",
})
rawset(_G, "jit", original_jit)
assert(not jit_result.ok and jit_result.error.type == "UnsupportedLuaVersionError",
    "LuaJIT-compatible runtimes must be rejected")

-- v1.1: compiler classification pins clang-cl to the MSVC flag family.
local toolchain = require("luainstaller.toolchain")
for _, name in ipairs({ "cl", "cl.exe", "CL.EXE", "clang-cl", "clang-cl.exe" }) do
    assert(toolchain.compilerFamily(name) == "msvc",
        "compiler must classify as MSVC-family: " .. tostring(name))
end
for _, name in ipairs({ "clang", "clang.exe", "clang++" }) do
    assert(toolchain.compilerFamily(name) == "clang",
        "compiler must classify as clang: " .. tostring(name))
end
assert(toolchain.compilerFamily("gcc") == "gcc")
assert(toolchain.compilerFamily("cc") == "gcc")

-- v1.1: the toolchain layer itself rejects LuaJIT and Lua >= 5.6 ABIs
-- (defense in depth below the analyze gate), before any compiler probe.
for _, synthetic in ipairs({
    { version = "Lua 5.6", major = 5, minor = 6, num = 506, official = true },
    { version = "Lua 5.1", major = 5, minor = 1, num = 501, official = false },
}) do
    local resolved, resolve_error = toolchain.resolve({ lua_version = synthetic })
    assert(resolved == nil, "toolchain must reject unsupported Lua versions")
    assert(resolve_error and resolve_error.error
        and resolve_error.error.type == "UnsupportedLuaVersionError",
        "toolchain must report UnsupportedLuaVersionError, got: "
            .. tostring(resolve_error and resolve_error.error and resolve_error.error.type))
end

-- v1.1: launcher generation applies the same ABI contract.
local launcher = require("luainstaller.launcher")
for _, synthetic in ipairs({
    { version = "Lua 5.6", major = 5, minor = 6, num = 506, official = true },
    { version = "Lua 5.1", major = 5, minor = 1, num = 501, official = false },
}) do
    local generated_ok, generated_error = pcall(launcher.generateSource, {
        entry = "test/runtime_bundle/main.lua",
        dependencies = { scripts = {}, libraries = {} },
        lua_version = synthetic,
    })
    assert(not generated_ok, "launcher must reject unsupported Lua versions")
    assert(type(generated_error) == "table"
        and generated_error.type == "UnsupportedLuaVersionError",
        "launcher must raise UnsupportedLuaVersionError")
end

local runtime = require("luainstaller.runtime")
local returned = compat.pack(runtime.run({
    entry = {
        path = "version-contract-entry.lua",
        source = "local m = require('version_contract_module'); return m.values()",
    },
    modules = {
        version_contract_module = {
            path = "version-contract-module.lua",
            source = "return { values = function() return 17, nil, 29 end }",
        },
    },
}))
assert(returned.n == 3 and returned[1] == 17 and returned[2] == nil and returned[3] == 29)

local cgen = require("luainstaller.cgen")
local bootstrap = cgen.generateBootstrap({
    entry = "test/runtime_bundle/main.lua",
    dependencies = {
        scripts = { "test/runtime_bundle/greeter.lua" },
        libraries = {},
    },
})
local generated = assert(compat.loadText(bootstrap, "@version-contract-bootstrap", _G))
local old_arg = _G.arg
_G.arg = { [0] = "version-contract-bundle", [1] = "embedded" }
local generated_ok, generated_error = pcall(generated)
_G.arg = old_arg
assert(generated_ok, generated_error)

if package.config:sub(1, 1) ~= "\\" then
    local trace_root = harness.make_temp_dir("version-trace")
    harness.write_file(trace_root .. "/main.lua", [[
local loaded = require("version_contract_trace_module")
assert(loaded.value == 41)
]])
    harness.write_file(trace_root .. "/version_contract_trace_module.lua",
        "return { value = 41 }\n")
    local traced = require("luainstaller").analyze({
        entry = trace_root .. "/main.lua",
        discovery_mode = "runtime",
        lua = interpreter,
        max_deps = 120,
    })
    harness.remove_tree(trace_root)
    assert(traced.ok, traced.error and (traced.error.message
        .. "\n" .. tostring(traced.error.output or "")))
    assert(#traced.dependencies.scripts == 1, string.format(
        "expected one runtime dependency, got %d (trace=%d): %s",
        #traced.dependencies.scripts,
        #(traced.trace or {}),
        table.concat(traced.dependencies.scripts, ", ")
    ))
end

print("version contract ok: " .. info.version)
