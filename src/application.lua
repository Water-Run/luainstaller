--[[
Explicit application inputs shared by discovery and packaging.

Author:
    WaterRun
File:
    application.lua
Date:
    2026-12-12
Updated:
    2026-12-26
]]

local fs = require("luainstaller.fs")
local hash = require("luainstaller.hash")
local path = require("luainstaller.path")
local result = require("luainstaller.result")
local lua_abi = require("luainstaller.lua_abi")
local M = {}

local function invalid(key, message)
    return result.error("InvalidOptionsError", key .. " " .. message, {option=key})
end

local function validPath(value)
    return type(value) == "string" and value ~= "" and not value:find("%c")
        and not path.isDriveRelative(value)
end

local function moduleName(name)
    return type(name) == "string" and name:match("^[%w_][%w_.%-]*$")
        and not name:find("..", 1, true) and name:sub(-1) ~= "."
end

function M.normalize(opts, target)
    local windows = (target or (package.config:sub(1, 1) == "\\" and "windows" or "posix")) == "windows"
    for _, key in ipairs({"windows_subsystem", "windows_resource", "windows_utf8_args", "windows_version"}) do
        if opts[key] ~= nil and not windows then return invalid(key, "applies to Windows targets only") end
    end
    if opts.windows_version ~= nil then
        local platform = require("luainstaller.platform")
        local arch = platform.normalizeArch(opts.target_arch or platform.detectHost().arch)
        if opts.windows_version ~= "5.0" or arch ~= "x86" or opts.cc_family == "msvc" then
            return invalid("windows_version", "requires 5.0 and a native x86 MinGW toolchain")
        end
    end
    if opts.compression ~= nil and opts.compression ~= "none" and opts.compression ~= "zlib" then
        return invalid("compression", "must be none or zlib")
    end
    if opts.deduplicate ~= nil and (type(opts.deduplicate) ~= "boolean" or opts.compression ~= "zlib") then
        return invalid("deduplicate", "requires a boolean and compression set to zlib")
    end
    if opts.gc_sections ~= nil and type(opts.gc_sections) ~= "boolean" then
        return invalid("gc_sections", "must be a boolean")
    end
    if opts.windows_subsystem ~= nil and opts.windows_subsystem ~= "console" and opts.windows_subsystem ~= "gui" then
        return invalid("windows_subsystem", "must be console or gui")
    end
    if opts.windows_utf8_args ~= nil and type(opts.windows_utf8_args) ~= "boolean" then
        return invalid("windows_utf8_args", "must be a boolean")
    end
    if opts.windows_resource ~= nil then
        if not validPath(opts.windows_resource) or not opts.windows_resource:lower():match("%.rc$") then
            return invalid("windows_resource", "requires an .rc file")
        end
        opts.windows_resource = path.absolute(opts.windows_resource)
    end
    for index, dir in ipairs(opts.search_dirs) do
        if not validPath(dir) or dir:find("[;?]") then return invalid("search_dirs", "requires directory names") end
        opts.search_dirs[index] = path.absolute(dir)
    end
    for _, name in ipairs(opts.modules) do
        if not moduleName((name:gsub("%.%*$", ""))) then return invalid("modules", "invalid module " .. name) end
    end
    for _, name in ipairs(opts.link_libraries) do
        if not name:match("^[%w_][%w_.+%-]*$") then return invalid("link_libraries", "invalid name " .. name) end
    end
    local builtin = {}
    for _, name in ipairs(opts.builtins) do
        if not moduleName(name) then return invalid("builtins", "invalid module " .. name) end
        builtin[name] = true
    end
    for _, key in ipairs({"static_modules", "shared_libraries"}) do
        local files = {}
        if opts[key] ~= nil and type(opts[key]) ~= "table" then return invalid(key, "requires a map") end
        for name, filename in pairs(opts[key] or {}) do
            if not validPath(filename) or type(name) ~= "string" then return invalid(key, "requires name and path") end
            if key == "static_modules" then
                local ext = path.extension(filename:lower())
                if not moduleName(name) or (ext ~= ".c" and ext ~= ".a" and ext ~= ".lib") then
                    return invalid(key, "requires a module name and .c, .a or .lib file")
                end
                if builtin[name] or lua_abi.isBuiltin(lua_abi.validateInfo(), name) then
                    return invalid(key, "conflicts with builtin " .. name)
                end
            elseif not name:match("^[%w_][%w_.+%-]*$") or not path.validateTargetRelative(name, target) then
                return invalid(key, "requires a single library filename")
            end
            files[name] = path.absolute(filename)
        end
        opts[key] = files
    end
    local data = {}
    if opts.data ~= nil and type(opts.data) ~= "table" then return invalid("data", "requires a list") end
    for i, item in ipairs(opts.data or {}) do
        if type(item) ~= "table" or not validPath(item.source) or not validPath(item.dest)
            or (item.dest ~= "." and not path.validateTargetRelative(item.dest, target)) then
            return invalid("data", "requires source and safe relative dest at index " .. i)
        end
        data[i] = {dest=path.normalize(item.dest), source=path.absolute(item.source)}
    end
    for i in pairs(opts.data or {}) do
        if not data[i] then return invalid("data", "requires a sequence") end
    end
    opts.data = data
end

local function fail(kind, message, details)
    error(result.error(kind, message, details).error, 0)
end

local function collision(dest, a, b)
    fail("DuplicateModuleError", "Conflicting inputs for " .. dest .. ": " .. a .. " and " .. b,
        {destination_path=dest, first_source=a, second_source=b})
end

local function checkRoot(root, opts)
    local output = opts.out or ("build/" .. path.stem(opts.entry) .. (opts.mode == "onefile" and "-onefile" or ""))
    if opts.mode and path.isWithin(path.absolute(output), root) then
        fail("InvalidOutputError", "Output is inside an input directory: " .. root, {path=root, output=output})
    end
end

local function walk(root, state, callback)
    checkRoot(root, state.opts)
    local safe, reason = fs.guardOutputParents(path.join(root, "entry"))
    if not safe then fail("FilesystemError", "Unsafe input directory: " .. root, {path=root, cause=reason}) end
    local pending = {root}
    while #pending > 0 do
        local dir = table.remove(pending)
        local entries, err = fs.listDirectory(dir, state.limit - state.count)
        if not entries then fail("FilesystemError", "Cannot list " .. dir, {path=dir, cause=err}) end
        for _, item in ipairs(entries) do
            local file = path.join(dir, item.path)
            state.count = state.count + 1
            if state.count > state.limit then
                error(result.resourceLimit("input-entries", state.limit, file, state.count).error, 0)
            end
            if item.type == "directory" then
                pending[#pending + 1] = file
            elseif item.type == "file" then
                callback(file, file:sub(#root + 2))
            else
                fail("FilesystemError", "Linked or special input: " .. file, {path=file})
            end
        end
    end
end

local function plugins(resolver, name, state, add)
    local prefix = name:sub(1, -3)
    local fragment = prefix:gsub("%.", "/")
    local seen = {}
    for _, template in ipairs(resolver.lua_templates) do
        local base = template:match("^(.-)%?%.lua$") or template:match("^(.-)%?/init%.lua$")
        if base then
            local root = path.absolute(base .. fragment)
            local kind = fs.pathType(root)
            if kind == "reparse" then fail("FilesystemError", "Linked package: " .. root, {path=root}) end
            if kind == "directory" then
                local function register(module, filename)
                    if not moduleName(module) then fail("InvalidOptionsError", "Invalid plugin: " .. filename) end
                    if seen[module] and seen[module] ~= filename then collision(module, seen[module], filename) end
                    seen[module] = filename
                end
                walk(root, state, function(file, relative)
                    if relative:match("%.lua$") then
                        local module = prefix .. "." .. relative:sub(1, -5):gsub("/", ".")
                        register(module, file)
                        if module:match("%.init$") then register(module:sub(1, -6), file) end
                    end
                end)
                if fs.pathType(root .. ".lua") == "file" then register(prefix, root .. ".lua") end
                break
            end
        end
    end
    if not next(seen) then
        fail("ModuleNotFoundError", "No source modules in declared package " .. name,
            {module_name=name, declared_by="modules"})
    end
    local names = {}
    for module in pairs(seen) do names[#names + 1] = module end
    table.sort(names)
    for _, module in ipairs(names) do add(module, name, seen[module]) end
end

local function collect(opts, resolver)
    local state = {opts=opts, count=0, limit=opts.max_input_entries or 4096}
    local plan = {roots={}, data={}, shared_libraries={}, static_modules={}, bytes=0,
        compression=opts.compression, deduplicate=opts.deduplicate,
        windows_version=opts.windows_version, gc_sections=opts.gc_sections,
        windows_subsystem=opts.windows_subsystem, windows_utf8_args=opts.windows_utf8_args,
        link_libraries=opts.link_libraries, builtins=opts.builtins}
    local target = opts.target_os or require("luainstaller.platform").detectHost().os
    if target == "windows" then
        plan.windows_subsystem = plan.windows_subsystem or "console"
        if plan.windows_utf8_args == nil then plan.windows_utf8_args = plan.windows_subsystem == "gui" end
    end
    local function add(name, declaration, expected)
        local inspected = resolver:inspect(name, opts.entry)
        if not inspected.ok then
            inspected.error.declared_by = declaration
            inspected.error.message = "Declared module " .. declaration .. ": " .. inspected.error.message
            error(inspected.error, 0)
        end
        if expected and expected ~= inspected.path then collision(name, expected, inspected.path or "builtin") end
        plan.roots[#plan.roots + 1] = {name=name, declared_by=declaration, inspected=inspected, line=0}
    end
    local expanded = {}
    for _, name in ipairs(opts.modules or {}) do
        if not expanded[name] then
            if name:match("%.%*$") then plugins(resolver, name, state, add) else add(name, name) end
            expanded[name] = true
        end
    end
    local files, dirs, hashes = {}, {}, {}
    local function record(kind, name, source, dest)
        if dest then
            local valid, why = path.validateTargetRelative(dest, target)
            if not valid then fail("InvalidOptionsError", dest .. ": " .. why, {destination_path=dest}) end
            local key = path.targetKey(dest, target)
            if files[key] == source and kind == "data" then return end
            if files[key] or dirs[key] then collision(dest, files[key] or dirs[key], source) end
            files[key] = source
            for dir in key:gmatch("()/") do
                local parent = key:sub(1, dir - 1)
                if files[parent] then collision(dest, files[parent], source) end
                dirs[parent] = source
            end
        end
        local snapshot = hashes[source]
        if not snapshot then
            if fs.pathType(source) ~= "file" or not fs.guardOutputParents(source) then
                fail("FilesystemError", "Expected a regular input file: " .. source, {source_path=source, name=name})
            end
            local digest, err, size = hash.sha256File(source, opts.max_bundle_bytes)
            if size and size.limit_exceeded then
                error(result.resourceLimit("bundle-bytes", opts.max_bundle_bytes, source).error, 0)
            end
            if not digest then fail("FilesystemError", "Cannot read " .. source, {cause=err, source_path=source}) end
            snapshot = {digest=digest, bytes=size.bytes}
            hashes[source] = snapshot
        end
        if dest or not snapshot.counted then plan.bytes = plan.bytes + snapshot.bytes end
        snapshot.counted = true
        if plan.bytes > opts.max_bundle_bytes then
            error(result.resourceLimit("bundle-bytes", opts.max_bundle_bytes, source, plan.bytes).error, 0)
        end
        return {kind=kind, name=name, source_path=source, content_hash=snapshot.digest, destination_path=dest,
            source_id=kind .. "/" .. snapshot.digest .. "/" .. path.basename(source)}
    end
    for _, item in ipairs(opts.data or {}) do
        local function data(file, dest)
            local row = record("data", dest, file, ".luai/data/" .. dest)
            if row then plan.data[#plan.data + 1] = row end
        end
        if fs.pathType(item.source) == "directory" then
            local found = false
            walk(item.source, state, function(file, relative)
                found = true
                data(file, path.join(item.dest, relative))
            end)
            if not found then fail("InvalidOptionsError", "Empty data directory: " .. item.source, {option="data"}) end
        else
            data(item.source, item.dest)
        end
    end
    for name, file in pairs(opts.shared_libraries or {}) do
        local dest = target == "windows" and name or ".luai/native/" .. name
        plan.shared_libraries[#plan.shared_libraries + 1] = record("shared-library", name, file, dest)
    end
    for name, file in pairs(opts.static_modules or {}) do
        plan.static_modules[#plan.static_modules + 1] = record("static-module", name, file)
    end
    if opts.windows_resource then
        plan.windows_resource = record("windows-resource", "windows_resource", opts.windows_resource)
    end
    for _, rows in ipairs({plan.data, plan.shared_libraries, plan.static_modules}) do
        table.sort(rows, function(a, b) return a.name < b.name end)
    end
    return plan
end

function M.collect(opts, resolver)
    local ok, plan = pcall(collect, opts, resolver)
    if not ok then return nil, result.fromThrown(plan) end
    return plan
end

function M.verify(opts, resolver, plan)
    local current, err = M.collect(opts, resolver)
    if err and err.error.type == "InterruptedError" then return err end
    if current then
        local function same(a, b)
            if #a ~= #b then return false end
            for i, row in ipairs(a) do
                local other = b[i]
                if row.name ~= other.name or row.source_path ~= other.source_path
                    or row.content_hash ~= other.content_hash
                    or (row.inspected and row.inspected.path ~= other.inspected.path) then return false end
            end
            return true
        end
        if same(current.data, plan.data) and same(current.shared_libraries, plan.shared_libraries)
            and same(current.static_modules, plan.static_modules) and same(current.roots, plan.roots)
            and (not plan.windows_resource or current.windows_resource.content_hash == plan.windows_resource.content_hash) then
            return {ok=true}
        end
    end
    return result.error("SourceChangedError", "Application inputs changed during the build", {cause=err and err.error})
end

local function reserved(name, os_name)
    local lower = name:lower()
    if os_name == "windows" then
        return require("luainstaller.toolchain").isSystemDll(lower) or lower:match("^api%-ms%-win%-")
            or lower:match("^ext%-ms%-win%-") or lower:match("^lua%d+%.dll$")
    end
    return lower:match("^libc%.so") or lower:match("^libm%.so") or lower:match("^libdl%.so")
        or lower:match("^libpthread%.so") or lower:match("^ld%-linux") or lower:match("^libsystem%.")
end

function M.privateLayout(manifest, runtime, executable)
    local os_name = manifest.platform.target.os
    local owners = {}
    local function key(name) return path.targetKey(name, os_name) end
    if runtime then owners[key(runtime)] = "Lua runtime" end
    owners[key(executable)] = executable
    for _, row in ipairs(manifest.modules.native or {}) do
        local name = row.destination_path:match("^%.luai/native/([^/]+)$")
        if name then owners[key(name)] = row.source_path end
    end
    for _, row in ipairs(manifest.shared_libraries or {}) do
        local name = row.name
        if os_name == "windows" and not name:lower():match("%.dll$") then
            return invalid("shared_libraries", "requires a DLL name: " .. name)
        end
        local existing = owners[key(name)] or (reserved(name, os_name) and "system library")
        if existing then
            return result.error("DuplicateModuleError", "Private library " .. name .. " conflicts with " .. existing,
                {destination_path=row.destination_path, first_source=existing, second_source=row.source_path})
        end
        owners[key(name)] = row.source_path
    end
end

function M.inspectPrivate(manifest, config, root, warnings, bundled)
    local binary = require("luainstaller.binary_info")
    local toolchain = require("luainstaller.toolchain")
    local os_name, arch = config.host.os, config.profile.target_arch
    local providers, files = {}, {}
    local function key(name) return path.targetKey(name, os_name) end
    for _, row in ipairs(manifest.shared_libraries or {}) do
        files[#files + 1] = row
        providers[key(row.name)] = row
    end
    if #files == 0 then return end
    for _, row in ipairs(manifest.modules.native) do files[#files + 1] = row end
    local checked = true
    for _, row in ipairs(files) do
        local file = path.join(root, row.destination_path)
        local actual, cause = binary.executableMachine(file)
        if (actual and actual ~= arch) or (not actual and os_name ~= "macos") then
            return result.error("ToolchainError", "Incompatible private library or module: " .. row.source_path,
                {library_arch=actual, target_arch=arch, source_path=row.source_path, cause=cause})
        end
        local imports, reason, soname = toolchain.privateImports(config, file)
        if reason then
            checked = false
            warnings[#warnings + 1] = {type="NativeDependencyWarning", module=row.source_path,
                checked=false, message=reason, reason=reason, dependencies={}}
        end
        if soname and row.kind == "shared-library" and soname ~= row.name then
            return result.error("ToolchainError", "Private library name differs from SONAME: " .. soname,
                {name=row.name, soname=soname, source_path=row.source_path})
        end
        if imports then row.private_imports = {} end
        for _, edge in ipairs(imports or {}) do
            local provider = providers[key(path.basename(edge.name))]
            if provider then
                row.private_imports[#row.private_imports + 1] = provider.destination_path
            elseif os_name == "windows" and not reserved(edge.name, os_name)
                and key(edge.name) ~= key(config.runtime_name or "") then
                warnings[#warnings + 1] = {type="NativeDependencyWarning", module=row.source_path,
                    checked=true, dependencies={{name=edge.name}},
                    message=(row.name or row.destination_path) .. " imports external DLL " .. edge.name}
            end
            if provider and os_name ~= "windows" and edge.path ~= path.join(root, provider.destination_path) then
                return result.error("ToolchainError",
                    row.destination_path .. " cannot load " .. edge.name .. " from " .. provider.destination_path,
                    {source_path=row.source_path, name=edge.name, destination_path=provider.destination_path,
                        search_path=edge.path})
            end
        end
    end
    if checked then
        for _, row in ipairs(manifest.shared_libraries) do bundled[row.name] = true end
    end
end

return M
