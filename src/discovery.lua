--[[
Dependency discovery mode selection for luainstaller.

Author:
    WaterRun
File:
    discovery.lua
Date:
    2026-06-21
Updated:
    2026-12-26
]]

local analyzer = require("luainstaller.analyzer")
local fs = require("luainstaller.fs")
local hash = require("luainstaller.hash")
local lua_abi = require("luainstaller.lua_abi")
local path = require("luainstaller.path")
local process = require("luainstaller.process")
local result = require("luainstaller.result")

local M = {}

local DEFAULT_MAX_DEPS = 36

local normalizePath = path.normalize
local absolutePath = path.absolute
local dirname = path.dirname
local basename = path.basename
local makeError = result.error

local function fromThrownError(err)
    return result.fromThrown(err)
end

local function sourceChanged(source_path, expected_hash, actual_hash, details)
    details = details or {}
    details.source_path = normalizePath(absolutePath(source_path))
    details.expected_hash = expected_hash
    details.actual_hash = actual_hash
    details.hash_algorithm = "sha256"
    return makeError(
        "SourceChangedError",
        "Source changed during dependency discovery: " .. tostring(source_path),
        details
    )
end

local function recordSourceHash(source_hashes, source_path, content)
    local canonical = normalizePath(absolutePath(source_path))
    local digest = hash.sha256(content)
    local previous = source_hashes[canonical]
    if previous and previous ~= digest then
        return nil, sourceChanged(canonical, previous, digest)
    end
    source_hashes[canonical] = digest
    return true
end

local function writeFile(path, content)
    local ok, write_err = fs.writeFile(path, content)
    if ok then return nil end
    return makeError("FilesystemError", "Cannot write file: " .. tostring(path), {
        path = path,
        cause = write_err,
    })
end

local function removeTree(path)
    local ok, output = fs.removeTree(path)
    if not ok then
        return makeError("FilesystemError", "Cannot remove runtime trace directory", {
            path = path,
            output = output,
        })
    end
    return nil
end

local function cleanupWorkDir(path_value, failure)
    return result.cleanup(path_value, removeTree, failure)
end

local function validateLuaInterpreter(interpreter, expected_abi)
    local expected = lua_abi.info()
    local probe = "(function()\n" .. lua_abi.checkSource(expected) .. "\nend)(); io.write(_VERSION)"
    local ok, output, status = process.outputCommand(interpreter, {
        "-e", probe,
    }, {}, {timeout_seconds=10, max_output_bytes=4096})
    local actual_abi = lua_abi.normalize(output)
    if not ok or actual_abi ~= expected_abi then
        return nil, makeError(
            "ToolchainError",
            "Runtime discovery interpreter must match the active runtime kind, version and build",
            {
                interpreter = interpreter,
                expected_abi = expected_abi,
                expected_runtime = expected,
                actual_abi = actual_abi,
                output = output,
                command_status = status,
            }
        )
    end
    local version = tostring(output):match("^%s*(.-)%s*$")
    return {
        path = interpreter,
        abi = actual_abi,
        version = version,
    }
end

local function luaInterpreter(opts, expected_abi)
    opts = opts or {}

    local function explicit(candidate)
        local identity, validation_err = validateLuaInterpreter(candidate, expected_abi)
        if not identity then return nil, validation_err end
        return identity
    end

    if type(opts.lua) == "string" and opts.lua ~= "" then
        return explicit(opts.lua)
    end
    local env_lua = os.getenv("LUAI_LUA")
    if env_lua and env_lua ~= "" then
        return explicit(env_lua)
    end

    local seen = {}
    if type(arg) == "table" then
        for index = -1, -16, -1 do
            local candidate = arg[index]
            if type(candidate) == "string" and candidate ~= "" and not seen[candidate] then
                seen[candidate] = true
                local identity = validateLuaInterpreter(candidate, expected_abi)
                if identity then return identity end
            end
        end
    end

    local fallback = lua_abi.info().kind == "luajit" and "luajit" or "lua"
    if not seen[fallback] then
        local identity = validateLuaInterpreter(fallback, expected_abi)
        if identity then return identity end
    end

    return nil, makeError(
        "ToolchainError",
        "Cannot find a verified runtime discovery interpreter; use --lua with the active Lua ABI",
        {
            expected_abi = expected_abi,
        }
    )
end

local function listContains(list, value)
    for i = 1, #list do
        if list[i] == value then
            return true
        end
    end
    return false
end

-- Match exact path, basename-only exclude, or path suffix with a "/" boundary.
-- Excluding "util.lua" must not match "myutil.lua".
local function isExcluded(file_path, excludes)
    if not excludes or #excludes == 0 then return false end
    local normalized = normalizePath(file_path)
    local name = basename(normalized)
    for i = 1, #excludes do
        local exclude = normalizePath(tostring(excludes[i]))
        if exclude ~= "" then
            if normalized == exclude then
                return true
            end
            if not exclude:find("/", 1, true) then
                if name == exclude then
                    return true
                end
            elseif normalized:sub(-(#exclude + 1)) == "/" .. exclude then
                return true
            end
        end
    end
    return false
end

local function moduleNameFromLuaPath(lua_path, entry)
    return path.moduleNameFromLuaPath(lua_path, entry)
end

local function decodeHex(encoded)
    if type(encoded) ~= "string" or #encoded % 2 ~= 0
        or encoded:find("[^0-9a-f]", 1) then
        return nil
    end
    return (encoded:gsub("(%x%x)", function(byte)
        return string.char(tonumber(byte, 16))
    end))
end

local function makePrivateWorkDir(prefix)
    local dir, output = fs.makePrivateDirectory(prefix)
    if dir then return normalizePath(dir) end
    return nil, makeError("FilesystemError", "Cannot create private temp directory", {
        prefix = prefix,
        output = output,
    })
end

local function applyManualInputs(discovered, opts)
    local scripts = {}
    local libraries = {}
    local trace = {}
    local source_hashes = {}
    local excludes = opts.exclude or {}
    local counted = { [normalizePath(absolutePath(opts.entry))] = true }
    local dependency_count = 0
    local limit = opts.max_deps or DEFAULT_MAX_DEPS

    local function countDependency(source_path)
        local canonical = normalizePath(absolutePath(source_path))
        if counted[canonical] then return true end
        local prospective = dependency_count + 1
        if prospective > limit then
            return nil, makeError("DependencyLimitExceededError", string.format(
                "Dependency count (%d) exceeds limit (%d)", prospective, limit), {
                current_count = prospective, limit = limit,
            })
        end
        counted[canonical] = true
        dependency_count = prospective
        return true
    end

    for _, group in ipairs({opts.static_modules or {}, opts.shared_libraries or {}}) do
        for _, filename in pairs(group) do
            local added, count_err = countDependency(filename)
            if not added then return nil, count_err end
        end
    end
    for _, filename in pairs(opts.ffi_libraries or {}) do
        local added, count_err = countDependency(filename)
        if not added then return nil, count_err end
    end

    for source_path, digest in pairs(discovered.source_hashes or {}) do
        source_hashes[normalizePath(absolutePath(source_path))] = digest
    end

    for _, item in ipairs(discovered.trace or {}) do
        if item.selected_path and isExcluded(item.selected_path, excludes) then
            if item.declared_by then
                return nil, makeError("InvalidOptionsError", "Excluded declared module " .. item.requested,
                    {option="exclude", module_name=item.requested, source_path=item.selected_path})
            end
            item.reason = "excluded"
        end
        trace[#trace + 1] = item
    end

    local function addManualAlias(source_path, module_name)
        for _, item in ipairs(trace) do
            if item.selected_path == source_path and item.requested == module_name then
                return
            end
        end
        trace[#trace + 1] = {
            requiring_file = opts.entry,
            source_line = 0,
            requested = module_name,
            optional = false,
            selected_path = source_path,
            selected_type = "lua",
            classification = "lua",
            reason = "manual-include",
            candidates = { source_path },
        }
    end

    for _, path in ipairs(discovered.scripts or {}) do
        if not isExcluded(path, excludes) and not listContains(scripts, path) then
            local added, count_err = countDependency(path)
            if not added then return nil, count_err end
            scripts[#scripts + 1] = path
        end
    end

    for _, path in ipairs(discovered.libraries or {}) do
        if not isExcluded(path, excludes) and not listContains(libraries, path) then
            local added, count_err = countDependency(path)
            if not added then return nil, count_err end
            libraries[#libraries + 1] = path
        end
    end

    for _, path in ipairs(opts.include or {}) do
        local normalized = absolutePath(path)
        if not normalized:lower():match("%.lua$") then
            return nil, makeError("InvalidOptionsError", string.format(
                "Manual include must be a Lua source file: %s",
                normalized
            ), {
                option = "include",
                script_path = normalized,
            })
        end
        if not isExcluded(normalized, excludes) then
            local added, count_err = countDependency(normalized)
            if not added then return nil, count_err end
        end
        local content, read_err, state = fs.readRegularFile(normalized, opts.max_source_bytes)
        if content == nil then
            if state and state.limit_exceeded then
                return nil, result.resourceLimit("source-bytes", opts.max_source_bytes, normalized)
            end
            return nil, makeError("ScriptNotFoundError", string.format("Included path not found: %s", normalized), {
                script_path = normalized,
                cause = read_err,
            })
        end
        local syntax_ok, syntax_err = pcall(analyzer.validateSource, content, normalized)
        if not syntax_ok then
            return nil, fromThrownError(syntax_err)
        end
        local recorded, snapshot_err = recordSourceHash(source_hashes, normalized, content)
        if not recorded then
            return nil, snapshot_err
        end
        if not isExcluded(normalized, excludes) then
            if not listContains(scripts, normalized) then
                scripts[#scripts + 1] = normalized
            end
            local module_name = moduleNameFromLuaPath(normalized, opts.entry)
            addManualAlias(normalized, module_name)
            if normalized:lower():match("/init%.lua$") then
                addManualAlias(normalized, module_name .. ".init")
            end
        end
    end

    return {
        scripts = scripts,
        libraries = libraries,
        trace = trace,
        source_hashes = source_hashes,
        discovery = discovered.discovery,
    }
end

local function staticPlan(opts, mode)
    local ok, result = pcall(analyzer.traceDependencies, opts.entry, {
        search_dirs = opts.search_dirs,
        builtins = opts.builtins,
        static_modules = opts.static_modules,
        roots = opts.application.roots,
        roots_only = mode ~= "static",
        manual = mode == "manual",
        is_excluded = function(filename) return isExcluded(filename, opts.exclude) end,
        max_dependencies = opts.max_deps or DEFAULT_MAX_DEPS,
        max_source_bytes = opts.max_source_bytes,
        max_bundle_bytes = opts.max_bundle_bytes,
    })
    if not ok then
        return nil, fromThrownError(result)
    end
    return result
end

local function finalizeSourceSnapshots(plan, opts, initial_source_hashes)
    local source_hashes = plan.source_hashes or {}
    plan.source_hashes = source_hashes

    for source_path, initial_hash in pairs(initial_source_hashes or {}) do
        local canonical = normalizePath(absolutePath(source_path))
        local discovered_hash = source_hashes[canonical]
        if discovered_hash and discovered_hash ~= initial_hash then
            return nil, sourceChanged(canonical, initial_hash, discovered_hash)
        end
        source_hashes[canonical] = initial_hash
    end

    local selected = { opts.entry }
    for _, source_path in ipairs(plan.scripts or {}) do
        selected[#selected + 1] = source_path
    end
    for _, source_path in ipairs(plan.libraries or {}) do
        selected[#selected + 1] = source_path
    end

    local verified = {}
    local total_bytes = opts.application and opts.application.bytes or 0
    for _, source_path in ipairs(selected) do
        local canonical = normalizePath(absolutePath(source_path))
        if not verified[canonical] then
            verified[canonical] = true
            local expected_hash = source_hashes[canonical]
            if fs.pathType(canonical) ~= "file" then
                return nil, sourceChanged(canonical, expected_hash, nil, {
                    cause = "path is not a regular file",
                })
            end
            local source_limit = canonical:lower():match("%.lua$")
                and (opts.max_source_bytes or 8388608) or (opts.max_bundle_bytes or 134217728)
            local actual_hash, hash_err, state = hash.sha256File(canonical, source_limit)
            if actual_hash == nil then
                if state and state.limit_exceeded then
                    return nil, result.resourceLimit(canonical:lower():match("%.lua$")
                        and "source-bytes" or "bundle-bytes", source_limit, canonical)
                end
                return nil, sourceChanged(canonical, expected_hash, nil, {
                    cause = hash_err,
                })
            end
            total_bytes = total_bytes + state.bytes
            if total_bytes > (opts.max_bundle_bytes or 134217728) then
                return nil, result.resourceLimit("bundle-bytes", opts.max_bundle_bytes or 134217728,
                    canonical, total_bytes)
            end
            if expected_hash and expected_hash ~= actual_hash then
                return nil, sourceChanged(canonical, expected_hash, actual_hash)
            end
            source_hashes[canonical] = actual_hash
        end
    end
    return plan
end

local function traceLimits(opts)
    return {
        ["source-bytes"] = opts.max_source_bytes or 8388608,
        ["bundle-bytes"] = opts.max_bundle_bytes or 134217728,
        ["trace-bytes"] = opts.max_trace_bytes or 33554432,
        ["trace-records"] = (opts.max_deps or DEFAULT_MAX_DEPS) + 64,
    }
end

-- Generated tracer for --discovery-mode runtime.
-- Limits: modules that capture require before this patch runs are not traced;
-- use --include for those. os.exit is wrapped so records are flushed first.
local function traceScript(entry_snapshot, output_path, opts, limits)
    local entry = opts.entry
    local entry_dir = dirname(absolutePath(entry))
    local builtin_names = {}
    for _, name in ipairs(lua_abi.builtinNames()) do
        builtin_names[#builtin_names + 1] = string.format("%q", name)
    end
    for _, name in ipairs(opts.builtins or {}) do builtin_names[#builtin_names + 1] = string.format("%q", name) end
    for name in pairs(opts.static_modules or {}) do builtin_names[#builtin_names + 1] = string.format("%q", name) end
    local search, native = {}, {}
    for _, dir in ipairs(opts.search_dirs or {}) do
        search[#search + 1] = dir .. "/?.lua;" .. dir .. "/?/init.lua;"
        for _, ext in ipairs(package.config:sub(1, 1) == "\\" and {".dll"} or {".so", ".dylib"}) do
            native[#native + 1] = dir .. "/?" .. ext .. ";" .. dir .. "/?/init" .. ext .. ";"
        end
    end
    local ffi_bindings = {}
    for name, filename in pairs(opts.ffi_libraries or {}) do
        ffi_bindings[#ffi_bindings + 1] = "[" .. string.format("%q", name) .. "]=" .. string.format("%q", filename)
    end
    table.sort(ffi_bindings)
    return string.format([[
local builtin_preloads = {}
local builtin_loaded = {}
for _, name in ipairs({%s}) do
    local global_value = _G
    for part in name:gmatch("[^.]+") do
        global_value = type(global_value) == "table" and rawget(global_value, part) or nil
    end
    local loaded = package.loaded[name]
    if type(loaded) == "table" and loaded == global_value then builtin_loaded[name] = loaded end
    local loader = package.preload[name]
    if type(loader) == "function" and debug.getinfo(loader, "S").what == "C" then
        builtin_preloads[name] = loader
        -- LuaJIT can load ffi while compiling an LL/ULL/complex literal,
        -- before the first observed require. Bind its trusted builtin now.
        if not loaded then builtin_loaded[name] = require(name) end
    end
end
local ffi_bindings = {%s}
if next(ffi_bindings) then
    local ffi = require("ffi")
    local original_ffi_load = ffi.load
    ffi.load = function(name, ...)
        return original_ffi_load(ffi_bindings[name] or name, ...)
    end
end
local output_path = %q
local entry = %q
local entry_snapshot = %q
local entry_dir = %q
local source_limit = %d
local bundle_limit = %d
local trace_limit = %d
local record_limit = %d
local snapshot_bytes = %d
local written_bytes = 0
local original_require = require
local original_exit = os.exit
local original_load = load
local original_loadstring = loadstring
local original_setfenv = setfenv
local original_getfenv = getfenv
local original_string_dump = string.dump
local original_debug_getupvalue = debug.getupvalue
local original_debug_getinfo = debug.getinfo
local original_io_open = io.open
local original_global = _G
local recorded_names = {}
local inflight_names = {}
local records = {}
local active_records = {}
local wrapped_searchers = setmetatable({}, { __mode = "k" })
local completion = "LUAINSTALLER_TRACE_V4_COMPLETE"
local trace_failure
-- An application can catch require errors. Preserve tracer failures through
-- both normal return and os.exit, separately from application stdout/stderr.
local function stop_trace(reason, path, detail)
    if not trace_failure then
        trace_failure = detail or (reason .. " exceeds its configured limit")
        local out, open_err = original_io_open(output_path .. ".error", "wb")
        if not out then error(open_err, 0) end
        local written, write_err = out:write(reason, "\n", type(path) == "string" and path or entry)
        local closed, close_err = out:close()
        if not written or not closed then error(write_err or close_err, 0) end
    end
    error(trace_failure, 0)
end
local unpack_values = table.unpack or unpack
local function pack_values(...)
    return { n = select("#", ...), ... }
end
local function load_text(source, chunk_name, environment)
    if type(source) ~= "string" then return nil, "source must be a string" end
    if source:byte(1) == 27 then return nil, "binary chunks are not accepted" end
    if _VERSION == "Lua 5.1" then
        local loader, load_err = original_loadstring(source, chunk_name)
        if loader and environment then original_setfenv(loader, environment) end
        return loader, load_err
    end
    return original_load(source, chunk_name, "t", environment)
end
local hex_digits = {}
for byte = 0, 255 do hex_digits[string.char(byte)] = string.format("%%02x", byte) end
local function hex(value)
    return ((value or ""):gsub(".", hex_digits))
end
local function write_all(out, ...)
    local added = 0
    for index = 1, select("#", ...) do added = added + #select(index, ...) end
    written_bytes = written_bytes + added
    if written_bytes > trace_limit then
        stop_trace("trace-bytes")
    end
    local wrote, write_err = out:write(...)
    if not wrote then error(tostring(write_err or "trace write failed"), 0) end
end
local function flush_records()
    if trace_failure then error(trace_failure, 0) end
    written_bytes = 0
    local out, open_err = io.open(output_path, "wb")
    if not out then error(tostring(open_err or "cannot open trace output"), 0) end
    local ok, write_err = pcall(function()
        for _, record in ipairs(records) do
            local snapshot_kind = record.snapshot_kind or "none"
            local state = record.cached and "cached" or "loaded"
            -- Check the encoded size before allocating two bytes per input byte.
            local size = 2 * (#record.name + #record.source + #(record.loader_path or "")
                + #(record.loader_snapshot or "")) + #snapshot_kind + #state + 6
            if written_bytes + size > trace_limit then stop_trace("trace-bytes") end
            write_all(
                out,
                hex(record.name), "\t",
                hex(record.source), "\t",
                hex(record.loader_path), "\t",
                snapshot_kind, "\t",
                hex(record.loader_snapshot), "\t",
                state, "\n"
            )
        end
        write_all(out, completion, "\n")
        local flushed, flush_err = out:flush()
        if not flushed then error(tostring(flush_err or "trace flush failed"), 0) end
    end)
    local closed, close_err = out:close()
    if not ok then error(write_err, 0) end
    if not closed then error(tostring(close_err or "trace close failed"), 0) end
end
local function discard_record(record)
    if record then
        for index = #records, 1, -1 do
            if records[index] == record then
                table.remove(records, index)
                return
            end
        end
    end
end
local function strip_source(source)
    source = tostring(source or "")
    if source:sub(1, 3) == "\239\187\191" then source = source:sub(4) end
    if source:sub(1, 2) == "#!" then
        local newline_start, newline_end = source:find("[\r\n]")
        if newline_start then
            local pair = source:sub(newline_end, newline_end + 1)
            if pair == "\r\n" or pair == "\n\r" then newline_end = newline_end + 1 end
            source = "\n" .. source:sub(newline_end + 1)
        else source = "" end
    end
    return source
end
local function read_all(source_path, original_path)
    if trace_failure then error(trace_failure, 0) end
    local input, open_err = original_io_open(source_path, "rb")
    if not input then return nil, open_err end
    local content, read_err = input:read(math.min(source_limit, bundle_limit - snapshot_bytes) + 1)
    local closed, close_err = input:close()
    if content == nil and read_err then return nil, read_err end
    if not closed then return nil, close_err end
    content = content or ""
    if #content > source_limit then
        stop_trace("source-bytes", original_path or source_path)
    end
    snapshot_bytes = snapshot_bytes + #content
    if snapshot_bytes > bundle_limit then
        stop_trace("bundle-bytes", original_path or source_path)
    end
    return content
end
local function capture_loader_snapshot(record, loader, loader_path)
    if type(record) ~= "table" then return end
    if builtin_preloads[record.name] == loader then
        record.builtin = true
        return
    end
    if type(loader_path) ~= "string" then
        error("LUAINSTALLER_RUNTIME_LOADER_UNVERIFIABLE: missing loader data", 0)
    end
    local extension = loader_path:lower():match("(%%.[^%%.]+)$")
    if extension ~= ".lua" then
        error("LUAINSTALLER_RUNTIME_LOADER_UNVERIFIABLE: unsupported loader data "
            .. loader_path, 0)
    end
    local snapshot, read_err = read_all(loader_path)
    if snapshot == nil then
        error("cannot snapshot runtime loader " .. loader_path .. ": " .. tostring(read_err), 0)
    end
    local rebuilt, rebuild_err = load_text(
        strip_source(snapshot),
        "@" .. loader_path,
        original_global
    )
    if not rebuilt then
        error("cannot validate runtime source " .. loader_path .. ": " .. tostring(rebuild_err), 0)
    end
    local loader_ok, loader_dump = pcall(original_string_dump, loader, true)
    local rebuilt_ok, rebuilt_dump = pcall(original_string_dump, rebuilt, true)
    if not loader_ok or not rebuilt_ok or loader_dump ~= rebuilt_dump then
        error("runtime source changed while its loader was created: " .. loader_path, 0)
    end
    local environment_ok
    local extra_upvalue
    if _VERSION == "Lua 5.1" then
        environment_ok = original_getfenv(loader) == original_global
        extra_upvalue = original_debug_getupvalue(loader, 1)
    else
        local environment_name, environment = original_debug_getupvalue(loader, 1)
        extra_upvalue = original_debug_getupvalue(loader, 2)
        environment_ok = environment_name == "_ENV" and environment == original_global
    end
    if not environment_ok or extra_upvalue ~= nil then
        error(
            "LUAINSTALLER_RUNTIME_LOADER_UNVERIFIABLE: non-reproducible loader environment "
                .. loader_path,
            0
        )
    end
    record.snapshot_kind = "lua"
    record.loader_snapshot = snapshot
end
local function wrap_searchers()
    local searchers = package.searchers or package.loaders
    for index = 1, #searchers do
        local original_searcher = searchers[index]
        if not wrapped_searchers[original_searcher] then
            local wrapper = function(name)
                local returned = pack_values(original_searcher(name))
                local active = active_records[#active_records]
                if type(active) == "table" and active.name == tostring(name)
                    and type(returned[1]) == "function" then
                    local loader_path = returned[2]
                    if type(loader_path) ~= "string" then
                        local loader_info = original_debug_getinfo(returned[1], "S") or {}
                        local loader_source = tostring(loader_info.source or "")
                        if loader_source:sub(1, 1) == "@" then
                            loader_path = loader_source:sub(2)
                        end
                    end
                    if type(loader_path) == "string" then
                        active.loader_path = loader_path
                    end
                    local captured, problem = pcall(capture_loader_snapshot, active, returned[1], loader_path)
                    if not captured then stop_trace("loader", loader_path, problem) end
                end
                return unpack_values(returned, 1, returned.n)
            end
            wrapped_searchers[wrapper] = true
            searchers[index] = wrapper
        end
    end
end
package.luai_resource_dir = %s
package.path = entry_dir .. "/?.lua;" .. entry_dir .. "/?/init.lua;" .. %q .. package.path
package.cpath = table.concat({
    entry_dir .. "/?.so",
    entry_dir .. "/?/init.so",
    entry_dir .. "/?.dylib",
    entry_dir .. "/?/init.dylib",
    entry_dir .. "/?.dll",
    entry_dir .. "/?/init.dll",
}, ";") .. ";" .. %q .. package.cpath
require = function(name)
    if builtin_loaded[name] and package.loaded[name] == builtin_loaded[name] then
        return original_require(name)
    end
    local info = debug.getinfo(2, "S") or {}
    local source = tostring(info.source or "")
    if source:sub(1, 1) == "@" then
        source = source:sub(2)
    else
        source = entry
    end
    local module_key = tostring(name)
    local loaded_value = package.loaded[name]
    local cached = loaded_value ~= nil and loaded_value ~= false
    local record
    -- A cached module has no loader data. Record its first observed call so
    -- the parent process can reject any unverifiable filesystem fallback.
    -- Calls cached from a load already seen by this tracer are already bound
    -- to the earlier loader snapshot and do not get recorded twice.
    if not inflight_names[module_key]
        and (not cached or not recorded_names[module_key]) then
        if #records >= record_limit then
            stop_trace("trace-records")
        end
        record = { name = module_key, source = source, cached = cached }
        records[#records + 1] = record
    end
    inflight_names[module_key] = (inflight_names[module_key] or 0) + 1
    active_records[#active_records + 1] = record or false
    local result = pack_values(pcall(function()
        wrap_searchers()
        return original_require(name)
    end))
    active_records[#active_records] = nil
    inflight_names[module_key] = inflight_names[module_key] - 1
    if inflight_names[module_key] == 0 then inflight_names[module_key] = nil end
    if not result[1] then
        discard_record(record)
        error(result[2], 0)
    end
    if record and record.builtin then
        builtin_loaded[name] = package.loaded[name]
        discard_record(record)
    end
    if record then
        recorded_names[module_key] = true
    end
    return unpack_values(result, 2, result.n)
end
os.exit = function(code, close)
    flush_records()
    return original_exit(code, close)
end
arg = { [0] = entry }
local entry_arguments = pack_values(...)
for i = 1, entry_arguments.n do arg[i] = entry_arguments[i] end
local ok, err = pcall(function()
    local source = assert(read_all(entry_snapshot, entry))
    local chunk = assert(load_text(strip_source(source), "@" .. entry, original_global))
    return chunk(unpack_values(entry_arguments, 1, entry_arguments.n))
end)
flush_records()
if not ok then
    error(err)
end
]], table.concat(builtin_names, ","), table.concat(ffi_bindings, ","),
        output_path, entry, entry_snapshot, entry_dir, limits["source-bytes"],
        limits["bundle-bytes"], limits["trace-bytes"], limits["trace-records"], opts.application.bytes,
        opts.trace_data and string.format("%q", opts.trace_data) or "nil", table.concat(search), table.concat(native))
end

local function parseTraceOutput(path, opts)
    local content, read_err, state = fs.readRegularFile(path, opts.max_trace_bytes or 33554432)
    if content == nil then
        if state and state.limit_exceeded then
            return nil, result.resourceLimit("trace-bytes", opts.max_trace_bytes or 33554432, path)
        end
        return nil, makeError("DiscoveryError", "Runtime require trace output was not written", {
            path = path,
            cause = read_err,
        })
    end
    local records = {}
    local complete = false
    for line in (content .. "\n"):gmatch("([^\n]*)\n") do
        if line == "LUAINSTALLER_TRACE_V4_COMPLETE" then
            if complete then
                return nil, makeError("DiscoveryError", "Runtime trace contains duplicate completion markers", {
                    path = path,
                })
            end
            complete = true
        elseif line ~= "" then
            if complete then
                return nil, makeError("DiscoveryError", "Runtime trace contains data after completion", {
                    path = path,
                })
            end
            local name_hex, source_hex, loader_hex, snapshot_kind, snapshot_hex, cache_state =
                line:match("^([0-9a-f]*)\t([0-9a-f]*)\t([0-9a-f]*)\t([a-z]+)\t([0-9a-f]*)\t([a-z]+)$")
            local name = decodeHex(name_hex)
            local source = decodeHex(source_hex)
            local loader_path = decodeHex(loader_hex)
            local loader_snapshot = decodeHex(snapshot_hex)
            if name == nil or source == nil or loader_path == nil
                or loader_snapshot == nil
                or (snapshot_kind ~= "lua" and snapshot_kind ~= "none")
                or (snapshot_kind == "none" and loader_snapshot ~= "")
                or (cache_state ~= "cached" and cache_state ~= "loaded") then
                return nil, makeError("DiscoveryError", "Runtime trace contains an invalid record", {
                    path = path,
                    record = line,
                })
            end
            records[#records + 1] = {
                name = name,
                source = source,
                loader_path = loader_path ~= "" and loader_path or nil,
                snapshot_kind = snapshot_kind,
                loader_snapshot = snapshot_kind ~= "none" and loader_snapshot or nil,
                cached = cache_state == "cached",
            }
        end
    end
    if not complete then
        return nil, makeError("DiscoveryError", "Runtime require trace output is incomplete", {
            path = path,
        })
    end
    return records
end

local function runtimePlan(opts, lifecycle, entry_content)
    local expected_abi, abi_err = lua_abi.current()
    if not expected_abi then
        return nil, makeError("ToolchainError", tostring(abi_err), {
            expected_abi = "official Lua 5.1 through 5.5 or LuaJIT 2.1",
        })
    end
    local identity, interpreter_err = luaInterpreter(opts, expected_abi)
    if not identity then
        return nil, interpreter_err
    end
    local work_dir, work_err = makePrivateWorkDir("require-trace")
    if not work_dir then
        return nil, work_err
    end
    lifecycle.work_dir = work_dir
    local environment = {}
    for _, row in ipairs(opts.application.data) do
        opts.trace_data = path.join(work_dir, "data")
        local dest = path.join(opts.trace_data, row.name)
        if not fs.makeDirectory(path.dirname(dest)) or not fs.copyFile(row.source_path, dest)
            or hash.sha256File(dest) ~= row.content_hash then
            return nil, cleanupWorkDir(work_dir, sourceChanged(row.source_path, row.content_hash))
        end
    end
    for _, row in ipairs(opts.application.shared_libraries) do
        local libs = path.join(work_dir, "private")
        local dest = path.join(libs, row.name)
        if not fs.makeDirectory(libs) then
            return nil, cleanupWorkDir(work_dir, makeError("FilesystemError", "Cannot create " .. libs))
        end
        if not fs.copyFile(row.source_path, dest) or hash.sha256File(dest) ~= row.content_hash then
            return nil, cleanupWorkDir(work_dir, sourceChanged(row.source_path, row.content_hash))
        end
        local windows = package.config:sub(1, 1) == "\\"
        local key = windows and "PATH" or (require("luainstaller.platform").detectHost().os == "macos"
            and "DYLD_LIBRARY_PATH" or "LD_LIBRARY_PATH")
        local old = os.getenv(key)
        environment[key] = libs .. (old and old ~= "" and ((windows and ";" or ":") .. old) or "")
    end
    local script_path = normalizePath(work_dir .. "/trace.lua")
    local output_path = normalizePath(work_dir .. "/trace.txt")
    -- Run the exact entry bytes already validated by the public API. Keep
    -- the original chunk name, arg[0] and search paths for application code.
    local entry_snapshot = opts.entry
    if entry_content then
        entry_snapshot = path.join(work_dir, "entry.lua")
        local copy_err = writeFile(entry_snapshot, entry_content)
        if copy_err then return nil, cleanupWorkDir(work_dir, copy_err) end
    end
    local limits = traceLimits(opts)
    local err = writeFile(script_path, traceScript(entry_snapshot, output_path, opts, limits))
    if err then
        return nil, cleanupWorkDir(work_dir, err)
    end

    local args = { script_path }
    for _, value in ipairs(opts.run_args or {}) do
        args[#args + 1] = value
    end
    local command = process.command(identity.path, args) or identity.path

    local timeout = opts.runtime_timeout or 30
    local ok, output, status = process.outputCommand(identity.path, args, environment, {timeout_seconds=timeout})
    if not ok then
        if status and status.reason == "timeout" then
            return nil, cleanupWorkDir(work_dir, makeError("RuntimeTimeoutError",
                "Runtime discovery exceeded its time limit; use static discovery or increase runtime_timeout", {
                    command=command, output=output, timeout_seconds=timeout, command_status=status,
                }))
        end
        if status and status.reason == "output-limit" then
            local limited = result.resourceLimit("command-output-bytes", status.max_output_bytes, opts.entry)
            limited.error.command_status = status
            return nil, cleanupWorkDir(work_dir, limited)
        end
        local diagnostic = fs.readRegularFile(output_path .. ".error", 131072)
        local reason, filename = (diagnostic or ""):match("^([a-z%-]+)\n(.+)$")
        if limits[reason] then
            return nil, cleanupWorkDir(work_dir, result.resourceLimit(reason, limits[reason], filename))
        end
        local message = "Runtime require tracing failed"
        if reason == "loader" then
            message = "Runtime discovery requires a verified Lua source loader; use static discovery for other loaders"
        end
        local trace_err = makeError("DiscoveryError", message, {
            command = command,
            output = output,
            command_status = status,
        })
        return nil, cleanupWorkDir(work_dir, trace_err)
    end

    local records, parse_err = parseTraceOutput(output_path, opts)
    local cleanup_err = cleanupWorkDir(work_dir, parse_err)
    if cleanup_err then
        return nil, cleanup_err
    end

    local resolver = analyzer.ModuleResolver.new(dirname(absolutePath(opts.entry)), opts)
    local scripts = {}
    local libraries = {}
    local script_seen = {}
    local trace = {}
    local source_hashes = {}
    local max_dependencies = opts.max_deps or DEFAULT_MAX_DEPS

    local function addScript(source_path)
        if script_seen[source_path] or isExcluded(source_path, opts.exclude) then return true end
        if #scripts >= max_dependencies then
            return nil, makeError(
                "DependencyLimitExceededError",
                string.format(
                    "Dependency count (%d) exceeds limit (%d)",
                    #scripts + 1,
                    max_dependencies
                ),
                {
                    current_count = #scripts + 1,
                    limit = max_dependencies,
                }
            )
        end
        script_seen[source_path] = true
        scripts[#scripts + 1] = source_path
        return true
    end

    local function inspectRecord(record)
        if type(record.loader_path) == "string" and record.loader_path ~= "" then
            local selected_path = absolutePath(record.loader_path)
            local extension = selected_path:lower():match("(%.[^%.]+)$")
            local selected_type
            if extension == ".lua" and record.snapshot_kind == "lua" then
                selected_type = "lua"
            elseif fs.isRegularFile(selected_path)
                and (extension == ".so" or extension == ".dylib" or extension == ".dll") then
                selected_type = "native"
            elseif fs.isRegularFile(selected_path) and extension == ".lua" then
                selected_type = "lua"
            end
            if selected_type then
                return {
                    ok = true,
                    type = selected_type,
                    path = selected_path,
                    classification = selected_type,
                    reason = "runtime-loader-data",
                    candidates = {
                        {
                            type = selected_type,
                            template = record.loader_path,
                            path = selected_path,
                        },
                    },
                }
            end
        end
        return resolver:inspect(record.name, record.source or opts.entry)
    end

    for _, record in ipairs(records) do
        if record.cached then
            return nil, makeError(
                "DiscoveryError",
                "Runtime module was already loaded before tracing and has no verified loader snapshot; use static discovery",
                {
                    module_name = record.name,
                    cached_before_trace = true,
                }
            )
        end
        if record.snapshot_kind ~= "lua" or record.loader_snapshot == nil then
            return nil, makeError(
                "DiscoveryError",
                "Runtime require completed without a verified Lua source loader; use static discovery",
                {
                    module_name = record.name,
                    loader_path = record.loader_path,
                    snapshot_kind = record.snapshot_kind,
                }
            )
        end
        local inspected = inspectRecord(record)
        trace[#trace + 1] = {
            requiring_file = record.source or opts.entry,
            source_line = 0,
            requested = record.name,
            optional = false,
            candidates = inspected.candidates or {},
            selected_path = inspected.path,
            selected_type = inspected.type,
            classification = inspected.classification,
            reason = inspected.reason,
            loader_path = record.loader_path,
        }
        if inspected.ok
            and (inspected.type == "lua" or inspected.type == "native")
            and inspected.reason ~= "runtime-loader-data" then
            return nil, makeError(
                "DiscoveryError",
                "Runtime module has no filesystem loader snapshot; resolved fallback bytes were not executed",
                {
                    source_path = inspected.path,
                    module_name = record.name,
                    cached_before_trace = record.cached and true or false,
                }
            )
        end
        if inspected.ok and inspected.type == "lua" then
            if inspected.reason == "runtime-loader-data"
                and (record.snapshot_kind ~= "lua" or record.loader_snapshot == nil) then
                return nil, makeError(
                    "DiscoveryError",
                    "Runtime loader source could not be snapshotted before execution",
                    {
                        source_path = inspected.path,
                        module_name = record.name,
                    }
                )
            end
            if record.loader_snapshot ~= nil then
                local recorded, snapshot_err = recordSourceHash(
                    source_hashes,
                    inspected.path,
                    record.loader_snapshot
                )
                if not recorded then
                    return nil, snapshot_err
                end
            end
            local added, add_err = addScript(inspected.path)
            if not added then return nil, add_err end
        elseif inspected.ok and inspected.type == "native" then
            return nil, makeError(
                "DiscoveryError",
                "Runtime discovery cannot prove the exact bytes executed by a native loader; use static discovery",
                {
                    source_path = inspected.path,
                    module_name = record.name,
                }
            )
        elseif not inspected.ok then
            return nil, fromThrownError(inspected.error)
        end
    end

    return {
        scripts = scripts,
        libraries = libraries,
        trace = trace,
        source_hashes = source_hashes,
        discovery = {
            mode = "runtime",
            interpreter = identity,
        },
    }
end

function M.plan(opts, config)
    opts = opts or {}
    config = config or {}
    local mode = opts.discovery_mode
    if opts.depscan == false then
        mode = "manual"
    end
    mode = mode or "static"

    local application = require("luainstaller.application")
    local resolver = analyzer.ModuleResolver.new(dirname(absolutePath(opts.entry)), opts)
    local inputs, collect_error = application.collect(opts, resolver)
    if not inputs then return nil, collect_error end
    opts.application = inputs
    opts.verify_inputs = function() return application.verify(opts, resolver, inputs) end
    local initial_source_hashes = config.initial_source_hashes
    if next(opts.ffi_libraries or {}) then
        local selected, names = {}, 0
        for _, filename in pairs(opts.ffi_libraries) do
            names = names + 1
            if not listContains(selected, filename) then selected[#selected + 1] = filename end
        end
        if names > (opts.max_deps or DEFAULT_MAX_DEPS) then
            return nil, makeError("DependencyLimitExceededError", "FFI library count exceeds max_deps", {
                current_count=names, limit=opts.max_deps or DEFAULT_MAX_DEPS,
            })
        end
        local snapshot, snapshot_err = finalizeSourceSnapshots({scripts={}, libraries=selected}, opts,
            initial_source_hashes)
        if not snapshot then return nil, snapshot_err end
        initial_source_hashes = snapshot.source_hashes
    end

    local raw
    local err
    if mode == "static" or mode == "manual" then
        raw, err = staticPlan(opts, mode)
    elseif mode == "runtime" then
        local lifecycle = {}
        local called, runtime_result, runtime_error = pcall(runtimePlan, opts, lifecycle, config.entry_content)
        if called then
            raw, err = runtime_result, runtime_error
        else
            return nil, cleanupWorkDir(lifecycle.work_dir, fromThrownError(runtime_result))
        end
    else
        return nil, makeError("InvalidOptionsError", "Unknown discovery mode: " .. tostring(mode), {
            discovery_mode = mode,
        })
    end
    if not raw then
        return nil, err
    end
    if mode == "runtime" and #inputs.roots > 0 then
        local extra, extra_error = staticPlan(opts, mode)
        if not extra then return nil, extra_error end
        for _, key in ipairs({"scripts", "libraries", "trace"}) do
            for _, item in ipairs(extra[key]) do raw[key][#raw[key] + 1] = item end
        end
        for filename, digest in pairs(extra.source_hashes) do
            local prior = raw.source_hashes[filename]
            if prior and prior ~= digest then return nil, sourceChanged(filename, prior, digest) end
            raw.source_hashes[filename] = digest
        end
    end
    raw.discovery = raw.discovery or { mode = mode }

    local planned, manual_err = applyManualInputs(raw, opts)
    if not planned then
        return nil, manual_err
    end
    for _, item in ipairs(planned.trace) do
        local provider = (opts.static_modules or {})[item.requested]
        if provider and item.selected_path and item.reason ~= "excluded" then
            return nil, makeError("DuplicateModuleError", "Conflicting providers for " .. item.requested, {
                module_name=item.requested, first_source=provider, second_source=item.selected_path,
            })
        end
    end
    planned.data = inputs.data
    planned.shared_libraries = inputs.shared_libraries
    planned.static_modules = inputs.static_modules
    planned.windows_resource = inputs.windows_resource
    for _, rows in ipairs({inputs.data, inputs.shared_libraries, inputs.static_modules, {inputs.windows_resource}}) do
        for _, row in ipairs(rows) do
            planned.trace[#planned.trace + 1] = {
                requested=row.name, classification=row.kind, selected_type=row.kind,
                requiring_file=opts.entry, source_line=0, selected_path=row.source_path,
                reason="declared-input", destination_path=row.destination_path, candidates={},
            }
        end
    end
    planned.ffi_libraries = {}
    for name, filename in pairs(opts.ffi_libraries or {}) do
        planned.ffi_libraries[name] = filename
        if not listContains(planned.libraries, filename) then
            planned.libraries[#planned.libraries + 1] = filename
        end
    end
    table.sort(planned.libraries)
    return finalizeSourceSnapshots(planned, opts, initial_source_hashes)
end

return M
