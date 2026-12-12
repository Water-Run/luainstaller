--[[
Lua bootstrap generation for luainstaller bundles.

Author:
    WaterRun
File:
    cgen.lua
Date:
    2026-06-16
Updated:
    2026-12-12
]]

local fs = require("luainstaller.fs")
local hash = require("luainstaller.hash")
local path = require("luainstaller.path")

local M = {}

local normalizePath = path.normalize
local absolutePath = path.absolute
local basename = path.basename
local dirname = path.dirname

local function contentHash(content, algorithm)
    if algorithm == "fnv1a32" then
        return hash.fnv1a32(content)
    end
    if algorithm == "sha256" then
        return hash.sha256(content)
    end
    error({
        type = "InvalidManifestError",
        message = "Unsupported source hash algorithm: " .. tostring(algorithm),
        hash_algorithm = algorithm,
    })
end

local function readFile(file_path, opts)
    local normalized = normalizePath(file_path)
    local canonical = normalizePath(absolutePath(file_path))
    local expected_hashes = opts and opts.source_hashes
    local expected_hash = expected_hashes
        and (expected_hashes[file_path] or expected_hashes[normalized] or expected_hashes[canonical])
    if expected_hashes and expected_hash == nil then
        error({
            type = "InvalidManifestError",
            message = "Manifest is missing a source hash: " .. tostring(file_path),
            source_path = canonical,
        })
    end

    local content, read_err, state = fs.readRegularFile(file_path, opts and opts.max_source_bytes or 8388608)
    if content == nil then
        if state and state.limit_exceeded then
            error({type="ResourceLimitExceededError", resource="source-bytes", limit=state.limit,
                path=file_path, message="Lua source exceeds its configured byte limit"})
        end
        if expected_hash ~= nil then
            error({
                type = "SourceChangedError",
                message = "Source changed during build: " .. tostring(file_path),
                source_path = canonical,
                expected_hash = expected_hash,
                actual_hash = nil,
                hash_algorithm = opts.source_hash_algorithm,
                cause = read_err,
            })
        end
        error({
            type = "ScriptNotFoundError",
            message = "Cannot read file: " .. tostring(file_path),
            path = file_path,
            cause = read_err,
        })
    end

    if expected_hash ~= nil then
        local actual_hash = contentHash(content, opts.source_hash_algorithm)
        if actual_hash ~= expected_hash then
            error({
                type = "SourceChangedError",
                message = "Source changed during build: " .. tostring(file_path),
                source_path = canonical,
                expected_hash = expected_hash,
                actual_hash = actual_hash,
                hash_algorithm = opts.source_hash_algorithm,
            })
        end
    end
    return content
end

local function quote(value)
    return string.format("%q", tostring(value or ""))
end

local function sortedKeys(tbl)
    local keys = {}
    for key in pairs(tbl or {}) do
        keys[#keys + 1] = key
    end
    table.sort(keys)
    return keys
end

local function logicalSourceId(source_path, entry_root, content)
    local canonical = normalizePath(absolutePath(source_path))
    local relative = path.relativeSourcePath(canonical, entry_root)
    if relative then return normalizePath(relative) end
    local name = basename(canonical):gsub("[^%w._-]", "_")
    if name == "" or name == "." or name == ".." then name = "source" end
    return normalizePath("external/" .. hash.sha256(content) .. "/" .. name)
end

local function moduleAliases(configured, fallback, source_path)
    local aliases = {}
    local seen = {}
    local function add(alias)
        if type(alias) ~= "string" or alias == "" or alias:find("\0", 1, true) then
            error({
                type = "InvalidOptionsError",
                message = "Invalid generated module alias for " .. tostring(source_path),
                source_path = source_path,
                module_name = alias,
            })
        end
        if not seen[alias] then
            seen[alias] = true
            aliases[#aliases + 1] = alias
        end
    end

    if type(configured) == "string" then
        add(configured)
    elseif type(configured) == "table" then
        for key, value in pairs(configured) do
            if type(key) == "number" and type(value) == "string" then
                add(value)
            elseif value then
                add(key)
            end
        end
    elseif configured ~= nil then
        error({
            type = "InvalidOptionsError",
            message = "Generated module aliases must be a string or table",
            source_path = source_path,
        })
    else
        add(fallback)
    end

    if #aliases == 0 then
        add(fallback)
    end
    table.sort(aliases)
    return aliases
end

function M.moduleNameFromPath(file_path, entry)
    if entry and entry ~= "" then
        return path.moduleNameFromLuaPath(file_path, entry)
    end
    file_path = normalizePath(file_path)
    if file_path:match("/init%.lua$") then
        return file_path:match("([^/]+)/init%.lua$") or "init"
    end
    local name = basename(file_path)
    return (name:gsub("%.lua$", ""))
end

function M.buildPayload(opts)
    opts = opts or {}
    if not opts.entry then
        error({
            type = "InvalidOptionsError",
            message = "entry is required",
        })
    end

    local dependencies = opts.dependencies or { scripts = {}, libraries = {} }
    local entry_root = dirname(normalizePath(absolutePath(opts.entry)))
    local entry_source = readFile(opts.entry, opts)
    local entry_id = logicalSourceId(opts.entry, entry_root, entry_source)
    local payload = {
        entry = {
            id = "__entry__",
            path = entry_id,
            source_id = entry_id,
            source = entry_source,
        },
        modules = {},
        native_modules = {},
        ffi_libraries = {},
        module_records = {},
    }

    local records_by_path = {}
    local alias_owners = {}
    for _, script_path in ipairs(dependencies.scripts or {}) do
        local normalized = normalizePath(script_path)
        local canonical = normalizePath(absolutePath(script_path))
        local record = records_by_path[canonical]
        if not record then
            local source = readFile(script_path, opts)
            local source_id = logicalSourceId(script_path, entry_root, source)
            record = {
                path = source_id,
                source_id = source_id,
                source = source,
                index = #payload.module_records + 1,
            }
            records_by_path[canonical] = record
            payload.module_records[#payload.module_records + 1] = record
        end
        local configured = opts.module_names
            and (opts.module_names[script_path]
                or opts.module_names[normalized]
                or opts.module_names[canonical])
        local aliases = moduleAliases(
            configured,
            M.moduleNameFromPath(script_path, opts.entry),
            canonical
        )
        for _, module_name in ipairs(aliases) do
            local owner = alias_owners[module_name]
            if owner and owner ~= canonical then
                error({
                    type = "DuplicateModuleError",
                    message = "Duplicate generated module name: " .. module_name,
                    module_name = module_name,
                    first_source = owner,
                    second_source = canonical,
                })
            end
            alias_owners[module_name] = canonical
            payload.modules[module_name] = record
        end
    end

    local ffi_paths = {}
    for name, library in pairs(dependencies.ffi_libraries or {}) do
        ffi_paths[normalizePath(absolutePath(library))] = true
        payload.ffi_libraries[name] = { path = basename(library) }
    end
    for _, library in ipairs(dependencies.libraries or {}) do
        local canonical = normalizePath(absolutePath(library))
        local configured = opts.native_module_names
            and (opts.native_module_names[library]
                or opts.native_module_names[normalizePath(library)]
                or opts.native_module_names[canonical])
        local filename = basename(library)
        local destinations = opts.native_destinations and opts.native_destinations[canonical]
        local aliases = (not ffi_paths[canonical] or configured)
            and moduleAliases(configured, filename:gsub("%.[^%.]+$", ""), canonical) or {}
        for _, name in ipairs(aliases) do
            if payload.modules[name] or (payload.native_modules[name]
                and payload.native_modules[name].source_path ~= canonical) then
                error({
                    type = "DuplicateModuleError",
                    message = "Duplicate generated module name: " .. name,
                    module_name = name,
                })
            end
            payload.native_modules[name] = {
                path = destinations and destinations[1] or filename,
                source_path = canonical,
            }
        end
    end
    return payload
end

local function emitPayload(payload)
    local lines = {}
    lines[#lines + 1] = "local module_records = {"
    for index, record in ipairs(payload.module_records or {}) do
        lines[#lines + 1] = "  [" .. tostring(index) .. "] = {"
        lines[#lines + 1] = "    path = " .. quote(record.path) .. ","
        lines[#lines + 1] = "    source = " .. quote(record.source) .. ","
        lines[#lines + 1] = "  },"
    end
    lines[#lines + 1] = "}"
    lines[#lines + 1] = "local payload = {"
    lines[#lines + 1] = "  entry = {"
    lines[#lines + 1] = "    id = " .. quote(payload.entry.id) .. ","
    lines[#lines + 1] = "    path = " .. quote(payload.entry.path) .. ","
    lines[#lines + 1] = "    source = " .. quote(payload.entry.source) .. ","
    lines[#lines + 1] = "  },"
    lines[#lines + 1] = "  modules = {"
    for _, name in ipairs(sortedKeys(payload.modules or {})) do
        local record = payload.modules[name]
        lines[#lines + 1] = "    [" .. quote(name) .. "] = module_records["
            .. tostring(record.index) .. "],"
    end
    lines[#lines + 1] = "  },"
    lines[#lines + 1] = "  native_modules = {"
    for _, name in ipairs(sortedKeys(payload.native_modules)) do
        lines[#lines + 1] = "    [" .. quote(name) .. "] = { path = "
            .. quote(payload.native_modules[name].path) .. " },"
    end
    lines[#lines + 1] = "  },"
    lines[#lines + 1] = "  ffi_libraries = {"
    for _, name in ipairs(sortedKeys(payload.ffi_libraries)) do
        lines[#lines + 1] = "    [" .. quote(name) .. "] = { path = "
            .. quote(payload.ffi_libraries[name].path) .. " },"
    end
    lines[#lines + 1] = "  },"
    lines[#lines + 1] = "}"
    return table.concat(lines, "\n")
end

-- RUNTIME_SOURCE is embedded into the C launcher bootstrap.
-- Functionally similar to src/runtime.lua (Lua API / tests) but maintained
-- independently. When changing bootstrap behavior, check both files; the
-- equivalence contract lives in test/production_edges.lua.
local RUNTIME_SOURCE = [=[
local function pathDirname(path)
  path = tostring(path or ""):gsub("\\", "/")
  return path:match("^(.*)/[^/]+$") or "."
end

local function joinPath(left, right)
  left = tostring(left or "")
  right = tostring(right or "")
  if right:sub(1, 1) == "/" or right:match("^%a:/") then return right end
  if left == "" or left == "." then return right end
  return left:gsub("/+$", "") .. "/" .. right
end

local function configureNativePath(native_dir, launcher_path)
  if not native_dir or native_dir == "" then return end
  local resolved = joinPath(pathDirname(launcher_path), native_dir)
  local patterns = table.concat({
    resolved .. "/?.so",
    resolved .. "/?/init.so",
    resolved .. "/?.dylib",
    resolved .. "/?/init.dylib",
    resolved .. "/?.dll",
    resolved .. "/?/init.dll",
  }, ";")
  package.cpath = patterns .. ";" .. package.cpath
  return resolved
end

local function stripSource(source)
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

local function loaderTable()
  return package.searchers or package.loaders
end

local unpackValues = table.unpack or unpack

local function packValues(...)
  return { n = select("#", ...), ... }
end

local function loadText(source, chunk_name)
  if type(source) ~= "string" then return nil, "source must be a string" end
  if source:byte(1) == 27 then return nil, "binary chunks are not accepted" end
  if _VERSION == "Lua 5.1" then return loadstring(source, chunk_name) end
  return load(source, chunk_name, "t")
end

local function loadPayloadSource(record, chunk_name)
  local loader, err = loadText(stripSource(record.source or ""), chunk_name or ("@" .. tostring(record.path or "bundle")))
  if not loader then error(err) end
  return loader
end

local function loadNativeModule(record, module_name, native_root)
  local filename = joinPath(native_root or ".", record.path)
  local symbol = module_name:gsub("%.", "_")
  local before, after = symbol:match("^(.-)%-(.*)$")
  local loader, err, stage
  if before and _VERSION ~= "Lua 5.1" then
    loader, err, stage = package.loadlib(filename, "luaopen_" .. before)
    if loader then return loader, filename end
    if stage ~= "init" then error(err, 0) end
  end
  loader, err = package.loadlib(filename, "luaopen_" .. (after or symbol))
  if not loader then
    error("error loading bundled module '" .. module_name .. "' from file '"
      .. filename .. "':\n\t" .. tostring(err), 0)
  end
  return loader, filename
end

local function restoreLoadedModules(loaded, previous_modules)
  for name, previous in pairs(previous_modules) do
    if previous.present then rawset(loaded, name, previous.value)
    else rawset(loaded, name, nil) end
  end
end

local function install(payload)
  local modules = payload.modules or {}
  local native_modules = payload.native_modules or {}
  local searchers = loaderTable()
  local searcher
  local ffi, original_ffi_load
  if next(payload.ffi_libraries or {}) then
    ffi = require("ffi")
    original_ffi_load = ffi.load
  end
  searcher = function(module_name)
    local native = native_modules[module_name]
    if native then return loadNativeModule(native, module_name, payload.native_root) end
    local record = modules[module_name]
    if not record then return "\n\tno bundled module '" .. tostring(module_name) .. "'" end
    return loadPayloadSource(record, "@" .. tostring(record.path or module_name)), record.path
  end
  table.insert(searchers, 2, searcher)
  if ffi then
    ffi.load = function(name, ...)
      local record = payload.ffi_libraries[name]
      return original_ffi_load(record and joinPath(payload.native_root or ".", record.path) or name, ...)
    end
  end
  return function()
    if ffi then ffi.load = original_ffi_load end
    for i = #searchers, 1, -1 do
      if searchers[i] == searcher then table.remove(searchers, i); break end
    end
  end
end

local function run(payload, run_args, application_arg0)
  local loaded = package.loaded
  local previous_modules = {}
  for name in pairs(payload.modules or {}) do
    local value = rawget(loaded, name)
    previous_modules[name] = { present = value ~= nil, value = value }
    rawset(loaded, name, nil)
  end
  for name in pairs(payload.native_modules or {}) do
    local value = rawget(loaded, name)
    previous_modules[name] = { present = value ~= nil, value = value }
    rawset(loaded, name, nil)
  end
  local install_ok, uninstall = pcall(install, payload)
  if not install_ok then
    restoreLoadedModules(loaded, previous_modules)
    error(uninstall, 0)
  end
  local old_arg = _G.arg
  local entry = payload.entry
  local runtime_arg = { [0] = application_arg0
      or (type(old_arg) == "table" and old_arg[0])
      or entry.path or entry.id or "__entry__" }
  for i = 1, #(run_args or {}) do runtime_arg[i] = run_args[i] end
  local old_root = package.luai_resource_dir
  package.luai_resource_dir = payload.resource_dir
  _G.arg = runtime_arg
  local results = packValues(pcall(function()
    return loadPayloadSource(entry, "@" .. tostring(entry.path or entry.id or "__entry__"))(
        unpackValues(run_args or {}, 1, #(run_args or {})))
  end))
  package.luai_resource_dir = old_root
  _G.arg = old_arg
  local uninstall_ok, uninstall_err = pcall(uninstall)
  restoreLoadedModules(loaded, previous_modules)
  if not results[1] then error(results[2], 0) end
  if not uninstall_ok then error(uninstall_err, 0) end
  return unpackValues(results, 2, results.n)
end
]=]

-- Exposed for the runtime-pair equivalence contract in production_edges.
M.runtimeSource = RUNTIME_SOURCE

function M.generateBootstrap(opts)
    local payload = M.buildPayload(opts)
    local source = {}
    source[#source + 1] = "-- luainstaller generated bootstrap"
    if opts.lua_version and opts.lua_version.abi then
        local abi = tostring(opts.lua_version.abi)
        if not abi:match("^lua5%.[1-9][0-9]*$") then
            error({
                type = "InvalidOptionsError",
                message = "Invalid Lua ABI for generated bootstrap: " .. abi,
                lua_abi = abi,
            })
        end
        source[#source + 1] = "-- Lua ABI: " .. abi
    end
    source[#source + 1] = emitPayload(payload)
    source[#source + 1] = RUNTIME_SOURCE
    source[#source + 1] = "local application_arg0 = arg and arg[0] or \"\""
    source[#source + 1] = "local launcher_path = rawget(_G, \"__luai_executable_path\") or application_arg0"
    source[#source + 1] = "rawset(_G, \"__luai_executable_path\", nil)"
    source[#source + 1] = "payload.native_root = configureNativePath("
        .. quote(opts.native_dir or "") .. ", launcher_path)"
    if opts.has_data then
        source[#source + 1] = 'payload.resource_dir = joinPath(pathDirname(launcher_path), ".luai/data")'
    end
    source[#source + 1] = "local run_args = {}"
    source[#source + 1] = "if arg then for i = 1, #arg do run_args[i] = arg[i] end end"
    source[#source + 1] = "return run(payload, run_args, application_arg0)"
    return table.concat(source, "\n")
end

return M
