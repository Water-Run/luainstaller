--[[
Main public interface module for luainstaller.
Provides a unified API for dependency analysis, log
management, and build orchestration.

Author:
    WaterRun
File:
    init.lua
Date:
    2026-02-22
Updated:
    2026-12-15
]]


local analyzer = require("luainstaller.analyzer")
local bundler  = require("luainstaller.bundler")
local compat   = require("luainstaller.compat")
local fs       = require("luainstaller.fs")
local hash     = require("luainstaller.hash")
local logger   = require("luainstaller.logger")
local manifest = require("luainstaller.manifest")
local onefile  = require("luainstaller.onefile")
local path     = require("luainstaller.path")
local platform = require("luainstaller.platform")
local discovery = require("luainstaller.discovery")
local result = require("luainstaller.result")
local process = require("luainstaller.process")


--[[
Public API module for luainstaller.
Re-exports essential functions from sub-modules and provides
convenience wrappers with simplified signatures.

Author:
    WaterRun
Module:
    luainstaller
]]
local M = {}
local moon_contexts = setmetatable({}, {__mode="k"})


--@description: Semantic version string of the package
--@const: VERSION
M.VERSION = "1.9.0"

--@description: Package author name
--@const: AUTHOR
M.AUTHOR = "WaterRun"

--@description: Package author email address
--@const: EMAIL
M.EMAIL = "linzhangrun49@gmail.com"

--@description: Project homepage URL
--@const: URL
M.URL = "https://github.com/Water-Run/luainstaller"


--@description: Re-exported log level constants
M.LogLevel = logger.LogLevel

--[[
Error type identifier strings for programmatic error handling.
The type field of error tables thrown by luainstaller functions
matches one of these values.

Enum:
    ErrorTypes
Values:
    SCRIPT_NOT_FOUND: Entry or dependency script missing
    CIRCULAR_DEPENDENCY: Cyclic require chain detected
    DYNAMIC_REQUIRE: Non-literal require argument
    DEPENDENCY_LIMIT: Dependency count exceeded
    MODULE_NOT_FOUND: Required module not locatable
    COMPILATION_FAILED: Compiler returned non-zero exit code
    DUPLICATE_MODULE: Two files map to the same bundled destination
    INVALID_OPTIONS: Invalid API or CLI option table
    INVALID_OUTPUT: Unsafe or unsupported output path
    TOOLCHAIN: Missing compiler, headers, runtime, or target profile dependency
    UNSUPPORTED_PLATFORM: Target profile is not supported from this host
    UNSUPPORTED_LUA_VERSION: Interpreter is not a supported official Lua 5.x
    FILESYSTEM: Required file operation failed
    DISCOVERY: Runtime dependency discovery failed
    LAUNCHER_GENERATION: Launcher source generation failed unexpectedly
    LUA_RUNTIME_NOT_FOUND: Linked Lua runtime could not be located
    LUA_SYNTAX: Entry or dependency contains invalid Lua syntax
    SOURCE_CHANGED: Source bytes changed after the manifest snapshot
    INVALID_MANIFEST: Manifest source or hash metadata is invalid
    BUILD_FAILED: An internal build step raised an unexpected error
    INTERRUPTED: A signal-visible build interruption was finalized
]]
M.ErrorTypes = {
    SCRIPT_NOT_FOUND      = "ScriptNotFoundError",
    CIRCULAR_DEPENDENCY   = "CircularDependencyError",
    DYNAMIC_REQUIRE       = "DynamicRequireError",
    DEPENDENCY_LIMIT      = "DependencyLimitExceededError",
    MODULE_NOT_FOUND      = "ModuleNotFoundError",
    COMPILATION_FAILED    = "CompilationFailedError",
    DUPLICATE_MODULE      = "DuplicateModuleError",
    INVALID_OPTIONS       = "InvalidOptionsError",
    INVALID_OUTPUT        = "InvalidOutputError",
    TOOLCHAIN             = "ToolchainError",
    UNSUPPORTED_PLATFORM  = "UnsupportedPlatformError",
    UNSUPPORTED_LUA_VERSION = "UnsupportedLuaVersionError",
    FILESYSTEM            = "FilesystemError",
    DISCOVERY             = "DiscoveryError",
    LAUNCHER_GENERATION   = "LauncherGenerationError",
    LUA_RUNTIME_NOT_FOUND = "LuaRuntimeNotFoundError",
    LUA_SYNTAX            = "LuaSyntaxError",
    SOURCE_CHANGED        = "SourceChangedError",
    INVALID_MANIFEST      = "InvalidManifestError",
    BUILD_FAILED          = "BuildFailedError",
    INTERRUPTED           = "InterruptedError",
    RESOURCE_LIMIT        = "ResourceLimitExceededError",
    RUNTIME_TIMEOUT       = "RuntimeTimeoutError",
    MOON_COMPILER_MISSING  = "MoonScriptCompilerNotFoundError",
    MOON_COMPILATION       = "MoonScriptCompilationError",
    MOON_COLLISION         = "MoonScriptCollisionError",
    STATIC_LUA_UNAVAILABLE = "StaticLuaUnavailableError",
    UNSUPPORTED_ONEFILE_MODE = "UnsupportedOnefileModeError",
}


local makeError = result.error

local function invalidOption(option, message)
    return makeError("InvalidOptionsError", message or ("invalid option: " .. tostring(option)), {
        option = option,
    })
end

local function normalizeSequenceOption(opts, key)
    local value = opts[key]
    if value == nil then
        return {}
    end
    if type(value) ~= "table" then
        return nil, invalidOption(key, key .. " must be a list of strings")
    end
    local copy = {}
    for i, item_value in ipairs(value) do
        if type(item_value) ~= "string" then
            return nil, invalidOption(key, key .. " entries must be strings")
        end
        if item_value:find("\0", 1, true) then
            return nil, invalidOption(key, key .. " entries must not contain NUL bytes")
        end
        copy[i] = item_value
    end
    for item_key in pairs(value) do
        if type(item_key) ~= "number"
            or item_key < 1
            or item_key ~= math.floor(item_key)
            or item_key > #copy then
            return nil, invalidOption(key, key .. " must be a sequence")
        end
    end
    return copy
end

local function validateOptionalString(opts, key)
    local value = opts[key]
    if value ~= nil and type(value) ~= "string" then
        return invalidOption(key, key .. " must be a string")
    end
    if type(value) == "string" and value:find("\0", 1, true) then
        return invalidOption(key, key .. " must not contain NUL bytes")
    end
    return nil
end

local function validateOptionalBoolean(opts, key)
    local value = opts[key]
    if value ~= nil and type(value) ~= "boolean" then
        return invalidOption(key, key .. " must be a boolean")
    end
    return nil
end

local function validateNotDriveRelative(value, key)
    if type(value) == "string" and path.isDriveRelative(value) then
        return invalidOption(key, key .. " must not use a drive-relative path")
    end
    return nil
end

local function validateMaxDeps(opts)
    local value = opts.max_deps
    if value == nil then
        return nil
    end
    if type(value) ~= "number" or value ~= value
        or value == math.huge or value == -math.huge
        or value < 1 or value > 2147483583 or value ~= math.floor(value) then
        -- Runtime tracing reserves 64 extra records. Keep its generated integer
        -- literal within the signed 32-bit formatter range used by Lua 5.1.
        return invalidOption("max_deps", "max_deps must be a finite positive integer at most 2147483583")
    end
    return nil
end

local function targetOs(opts)
    local value = opts.target_os
    if value == nil or value == "" then value = os.getenv("LUAI_TARGET_OS") end
    if value == "" then return nil end
    return value
end

local function targetArch(opts)
    local value = opts.target_arch
    if value == nil or value == "" then value = os.getenv("LUAI_TARGET_ARCH") end
    if value == "" then return nil end
    return value
end

local COMPILER_FAMILIES = { msvc = true, gcc = true, clang = true, cc = true }

local function validateCompiler(opts)
    if type(opts.cc) == "string" and (opts.cc == "" or opts.cc:find("%c")) then
        return invalidOption("cc", "cc must be a non-empty compiler path or command without control bytes")
    end
    if opts.cc_family ~= nil and not COMPILER_FAMILIES[opts.cc_family] then
        return invalidOption("cc_family", "cc_family must be msvc, gcc, clang, or cc")
    end
    return nil
end

local function validateTargetOs(opts)
    local profile, profile_err = platform.profile({
        target_os = targetOs(opts),
        target_arch = targetArch(opts),
        lua_prefix = opts.lua_prefix or os.getenv("LUAI_LUA_PREFIX"),
    })
    if not profile then
        return profile_err
    end
    return nil
end

local function validateLauncherProfile(opts)
    local value = opts.launcher_profile
    if value == nil or value == "" then return nil end
    local profile = platform.profile({
        target_os = targetOs(opts),
        target_arch = targetArch(opts),
        lua_prefix = opts.lua_prefix or os.getenv("LUAI_LUA_PREFIX"),
    })
    if not profile then return nil end
    if value ~= profile.launcher_profile then
        return invalidOption("launcher_profile", string.format(
            "launcher_profile is derived from the target and must be %s",
            tostring(profile.launcher_profile)
        ))
    end
    return nil
end

local ALLOWED_OPTIONS = {
    modules = true,
    search_dirs = true,
    builtins = true,
    static_modules = true,
    link_libraries = true,
    windows_subsystem = true,
    windows_version = true,
    gc_sections = true,
    compression = true,
    deduplicate = true,
    windows_resource = true,
    windows_utf8_args = true,
    shared_libraries = true,
    data = true,
    max_input_entries = true,
    action = true,
    cc = true,
    cc_family = true,
    depscan = true,
    discovery_mode = true,
    entry = true,
    exclude = true,
    include = true,
    ffi_libraries = true,
    launcher_profile = true,
    lua = true,
    lua_prefix = true,
    max_deps = true,
    max_source_bytes = true,
    max_bundle_bytes = true,
    max_trace_bytes = true,
    runtime_timeout = true,
    mode = true,
    onefile_mode = true,
    moon_detect = true,
    out = true,
    run_args = true,
    system_dlls = true,
    target_arch = true,
    target_os = true,
    verbose = true,
}

local function normalizeOptions(opts)
    if type(opts) ~= "table" then
        return nil, makeError("InvalidOptionsError", "options must be a table")
    end
    for key in pairs(opts) do
        if not ALLOWED_OPTIONS[key] then
            return nil, makeError("InvalidOptionsError", "unknown option: " .. tostring(key), {
                option = key,
            })
        end
    end
    if type(opts.entry) ~= "string" or opts.entry == "" then
        return nil, makeError("InvalidOptionsError", "entry is required")
    end
    if opts.entry:find("\0", 1, true) then
        return nil, invalidOption("entry", "entry must not contain NUL bytes")
    end
    local entry_path_err = validateNotDriveRelative(opts.entry, "entry")
    if entry_path_err then
        return nil, entry_path_err
    end
    local include, include_err = normalizeSequenceOption(opts, "include")
    if not include then
        return nil, include_err
    end
    local exclude, exclude_err = normalizeSequenceOption(opts, "exclude")
    if not exclude then
        return nil, exclude_err
    end
    local run_args, run_args_err = normalizeSequenceOption(opts, "run_args")
    if not run_args then
        return nil, run_args_err
    end
    local system_dlls, system_dlls_err = normalizeSequenceOption(opts, "system_dlls")
    if not system_dlls then
        return nil, system_dlls_err
    end
    for index, name in ipairs(system_dlls) do
        if not name:match("^[%w_][%w_.%-]*%.[dD][lL][lL]$") and not name:match("^[%w_][%w_.%-]*%.[dD][rR][vV]$") then
            return nil, invalidOption("system_dlls", "system_dlls entries must be DLL file names such as gdiplus.dll")
        end
        system_dlls[index] = name:lower()
    end
    if #system_dlls > 0 then
        local target = targetOs(opts) or platform.detectHost().os
        if target ~= "windows" then
            return nil, invalidOption("system_dlls", "system_dlls applies to Windows targets only")
        end
    end
    for _, item_value in ipairs(include) do
        local include_path_err = validateNotDriveRelative(item_value, "include")
        if include_path_err then
            return nil, include_path_err
        end
    end
    local max_deps_err = validateMaxDeps(opts)
    if max_deps_err then
        return nil, max_deps_err
    end
    for _, key in ipairs({ "action", "cc", "cc_family", "discovery_mode", "launcher_profile", "lua",
        "lua_prefix", "mode", "onefile_mode", "out", "target_arch", "target_os" }) do
        local err = validateOptionalString(opts, key)
        if err then
            return nil, err
        end
    end
    local compiler_err = validateCompiler(opts)
    if compiler_err then
        return nil, compiler_err
    end
    for _, key in ipairs({ "cc", "lua", "lua_prefix", "out" }) do
        local err = validateNotDriveRelative(opts[key], key)
        if err then
            return nil, err
        end
    end
    for _, binding in ipairs({
        { "lua", "LUAI_LUA" },
        { "lua_prefix", "LUAI_LUA_PREFIX" },
    }) do
        local key, environment_name = binding[1], binding[2]
        if opts[key] == nil then
            local err = validateNotDriveRelative(os.getenv(environment_name), key)
            if err then
                return nil, err
            end
        end
    end
    if type(opts.out) == "string" and opts.out:find("%c") then
        return nil, invalidOption("out", "out must not contain control bytes")
    end
    local target_os_err = validateTargetOs(opts)
    if target_os_err then
        return nil, target_os_err
    end
    local launcher_profile_err = validateLauncherProfile(opts)
    if launcher_profile_err then
        return nil, launcher_profile_err
    end
    for _, key in ipairs({ "depscan", "verbose", "moon_detect" }) do
        local err = validateOptionalBoolean(opts, key)
        if err then
            return nil, err
        end
    end

    local normalized = {}
    for key, value in pairs(opts) do
        normalized[key] = value
    end
    if normalized.target_os == "" then
        normalized.target_os = nil
    end
    if normalized.target_arch == "" then
        normalized.target_arch = nil
    end
    for _, key in ipairs({"modules", "search_dirs", "builtins", "link_libraries"}) do
        local list, list_error = normalizeSequenceOption(opts, key)
        if not list then return nil, list_error end
        normalized[key] = list
    end
    local app_error = require("luainstaller.application").normalize(normalized, targetOs(normalized))
    if app_error then return nil, app_error end
    normalized.include = include
    normalized.system_dlls = system_dlls
    normalized.ffi_libraries = {}
    if opts.ffi_libraries ~= nil and type(opts.ffi_libraries) ~= "table" then
        return nil, invalidOption("ffi_libraries", "ffi_libraries must map library names to file paths")
    end
    for name, filename in pairs(opts.ffi_libraries or {}) do
        if type(name) ~= "string" or not name:match("^[%w_.%-]+$")
            or name == "." or name == ".." or type(filename) ~= "string"
            or filename == "" or filename:find("%c") then
            return nil, invalidOption("ffi_libraries", "FFI libraries need a simple name and a file path")
        end
        local path_error = validateNotDriveRelative(filename, "ffi_libraries")
        if path_error then return nil, path_error end
        if compat.luaVersion().kind ~= "luajit" then
            return nil, invalidOption("ffi_libraries", "ffi_libraries requires LuaJIT")
        end
        normalized.ffi_libraries[name] = path.normalize(path.absolute(filename))
    end
    normalized.exclude = exclude
    normalized.run_args = run_args
    normalized.onefile_mode = opts.onefile_mode or "auto"
    if normalized.onefile_mode ~= "auto" and normalized.onefile_mode ~= "extract"
        and normalized.onefile_mode ~= "no-extract" then
        return nil, invalidOption("onefile_mode", "onefile_mode must be auto, extract or no-extract")
    end
    for _, budget in ipairs({
        {"max_input_entries", "LUAI_MAX_INPUT_ENTRIES", 4096},
        {"max_source_bytes", "LUAI_MAX_SOURCE_BYTES", 8388608},
        {"max_bundle_bytes", "LUAI_MAX_BUNDLE_BYTES", 134217728},
        {"max_trace_bytes", "LUAI_MAX_TRACE_BYTES", 33554432},
        {"runtime_timeout", "LUAI_RUNTIME_TIMEOUT", 30},
    }) do
        local key, environment_name, default = budget[1], budget[2], budget[3]
        local value = opts[key]
        if value == nil then
            local environment = os.getenv(environment_name)
            if key == "runtime_timeout" and environment == nil then
                environment = os.getenv("LUAI_CMD_TIMEOUT")
            end
            if environment ~= nil then value = tonumber(environment) else value = default end
        end
        local maximum = key == "runtime_timeout" and 86400 or 1073741824
        if type(value) ~= "number" or value ~= value or value <= 0 or value > maximum
            or (key ~= "runtime_timeout" and value ~= math.floor(value)) then
            return nil, invalidOption(key, key .. " must be finite, positive and within " .. maximum)
        end
        normalized[key] = value
    end
    return normalized
end

local function recordFailure(action, failure)
    if failure and failure.ok == false and failure.error then
        logger.logError("api", action, failure.error.message or "operation failed", {
            error_type = failure.error.type,
            entry = failure.error.script_path,
            option = failure.error.option,
        })
    end
    return failure
end

local function dependencyPlan(opts, initial_source_hashes)
    return discovery.plan(opts, {
        initial_source_hashes = initial_source_hashes,
    })
end

local function validateBundleMode(mode)
    if mode == "onedir" or mode == "onefile" then
        return nil
    end
    return makeError("InvalidOptionsError", string.format("Unknown bundle mode: %s", tostring(mode)))
end

local function analyzeContext(opts, config)
    config = config or {}
    local lua_version = compat.luaVersion()
    if not lua_version.supported then
        return nil, makeError(
            "UnsupportedLuaVersionError",
            "luainstaller requires official Lua 5.1 through 5.5 or LuaJIT 2.1 with FFI",
            {
                version = lua_version.version,
                abi = lua_version.abi,
            }
        )
    end
    local normalized, err = normalizeOptions(opts)
    if not normalized then
        return nil, err
    end
    moon_contexts[normalized] = moon_contexts[opts]
    if package.config:sub(1, 1) == "\\" then
        local native = require("luainstaller.windows_host")
        native.configure(normalized.cc, normalized.cc_family)
        local ready, native_error = native.call("pid")
        if not ready then
            return nil, makeError("ToolchainError", native_error, native.failureDetails())
        end
    end
    if config.default_mode and (normalized.mode == nil or normalized.mode == "") then
        normalized.mode = config.default_mode
    end
    if normalized.mode ~= nil then
        local mode_err = validateBundleMode(normalized.mode)
        if mode_err then
            return nil, mode_err
        end
    end
    if normalized.compression == "zlib" and config.default_mode and normalized.mode ~= "onefile" then
        return nil, invalidOption("compression", "zlib compression requires single-file mode")
    end
    if config.recover_output and normalized.mode == "onedir" then
        local recovered = bundler.recoverOutput(normalized)
        if not recovered.ok then return nil, recovered end
    end
    local entry_content, entry_read_err, entry_state = fs.readRegularFile(normalized.entry,
        normalized.max_source_bytes)
    if entry_content == nil then
        if entry_state and entry_state.limit_exceeded then
            return nil, result.resourceLimit("source-bytes", normalized.max_source_bytes, normalized.entry)
        end
        return nil, makeError("ScriptNotFoundError", string.format("Lua script not found: %s", normalized.entry), {
            script_path = normalized.entry,
            cause = entry_read_err,
        })
    end
    if package.config:sub(1, 1) ~= "\\" and (config.default_mode
        or normalized.discovery_mode == "runtime") then
        local ready, native_err = process.prepareNative()
        if not ready then return nil, makeError("ToolchainError", native_err) end
    end
    local syntax_ok, syntax_err = pcall(analyzer.validateSource, entry_content, normalized.entry)
    if not syntax_ok then
        return nil, result.fromThrown(syntax_err)
    end

    local entry_path = path.normalize(path.absolute(normalized.entry))
    local dependencies, dep_err = dependencyPlan(normalized, {
        [entry_path] = hash.sha256(entry_content),
    })
    if not dependencies then
        return nil, dep_err
    end

    return {
        options = normalized,
        entry = normalized.entry,
        dependencies = dependencies,
        trace = dependencies.trace or {},
    }
end

local function compatibilityDiagnostics(context)
    local normalized = context.options
    return compat.diagnose({
        entry = context.entry,
        mode = normalized.mode or "onedir",
        target_os = targetOs(normalized),
        target_arch = targetArch(normalized),
        lua_prefix = normalized.lua_prefix or os.getenv("LUAI_LUA_PREFIX"),
        launcher_profile = normalized.launcher_profile,
        dependencies = context.dependencies,
        trace = context.trace,
    })
end

--@description: Perform dependency analysis on a Lua entry script
--@param opts: table - Options table with entry
--@return: table - Structured result table
function M.analyze(opts)
    local context, err = analyzeContext(opts)
    if not context then
        return recordFailure("analyze", err)
    end

    return {
        ok           = true,
        action       = "analyze",
        entry        = context.entry,
        dependencies = context.dependencies,
        trace        = context.trace,
    }
end

--@description: Retrieve operation logs with optional filtering
--@param opts: table|nil - Query options forwarded to logger.getLogs (limit, level, source, action, descending)
--@return: table - List of log entry tables
--@usage: local logs = luainstaller.getLogs({limit = 50, level = "error"})
function M.getLogs(opts)
    return logger.getLogs(opts)
end

--@description: Remove all stored operation logs
--@return: boolean - True when the operation succeeds
--@usage: luainstaller.clearLogs()
function M.clearLogs()
    return logger.clearLogs()
end

--@description: Produce trace-oriented dependency diagnostics
--@param opts: table - Options table with entry
--@return: table - Structured trace result
function M.trace(opts)
    local context, err = analyzeContext(opts)
    if not context then
        return recordFailure("trace", err)
    end

    return {
        ok            = true,
        action        = "trace",
        entry         = context.entry,
        dependencies  = context.dependencies,
        trace         = context.trace,
        compatibility = compatibilityDiagnostics(context),
    }
end

--@description: Report host/target compatibility diagnostics without building a bundle
--@param opts: table - Options table with entry and optional target_os, lua_prefix
--@return: table - Structured result with host, target, Lua ABI, notes, and warnings
function M.compatibility(opts)
    local context, err = analyzeContext(opts)
    if not context then
        return recordFailure("compatibility", err)
    end
    return {
        ok = true,
        action = "compatibility",
        entry = context.entry,
        compatibility = compatibilityDiagnostics(context),
    }
end

--@description: Validate bundle options and return the current planned result
--@param opts: table - Options table with entry
--@return: table - Structured bundle result or structured error
function M.bundle(opts)
    local context, err = analyzeContext(opts, { default_mode = "onedir", recover_output = true })
    if not context then
        return recordFailure("bundle", err)
    end

    local normalized = context.options

    local built_manifest = manifest.build({
        application = normalized.application,
        entry = normalized.entry,
        mode = normalized.mode,
        out = normalized.out,
        dependencies = context.dependencies,
        trace = context.trace,
        include = normalized.include,
        exclude = normalized.exclude,
        depscan = normalized.depscan,
        discovery = context.dependencies.discovery,
        launcher_profile = normalized.launcher_profile,
        target_os = targetOs(normalized),
        target_arch = targetArch(normalized),
        lua_prefix = normalized.lua_prefix or os.getenv("LUAI_LUA_PREFIX"),
        source_hashes = context.dependencies.source_hashes,
    })
    if not built_manifest.ok then
        return recordFailure("bundle", built_manifest)
    end

    local bundle_opts = {
        onefile_mode = normalized.onefile_mode,
        max_source_bytes = normalized.max_source_bytes,
        max_bundle_bytes = normalized.max_bundle_bytes,
        entry = normalized.entry,
        out = normalized.out,
        target_os = targetOs(normalized),
        target_arch = targetArch(normalized),
        lua_prefix = normalized.lua_prefix or os.getenv("LUAI_LUA_PREFIX"),
        lua = normalized.lua,
        cc = normalized.cc,
        cc_family = normalized.cc_family,
        system_dlls = normalized.system_dlls,
        dependencies = context.dependencies,
        trace = context.trace,
        manifest = built_manifest.manifest,
    }
    bundle_opts.before_publish = normalized.verify_inputs
    local moon_context = moon_contexts[normalized]
    if moon_context then
        bundle_opts.before_publish = function()
            local verified = normalized.verify_inputs()
            if not verified.ok then return verified end
            return moon_context.verify()
        end
        bundle_opts.additional_distribution_files = {}
        local used = {[moon_context.preparedPath(normalized.entry)]=true}
        for _, filename in ipairs(context.dependencies.scripts or {}) do
            used[moon_context.preparedPath(filename)] = true
        end
        for _, material in ipairs(moon_context.materials) do
            if used[material.prepared_path] then
                bundle_opts.additional_distribution_files[#bundle_opts.additional_distribution_files + 1] = material
            end
        end
    end

    if normalized.mode == "onefile" then
        return recordFailure("bundle", onefile.bundleOnefile(bundle_opts))
    end

    return recordFailure("bundle", bundler.bundleOnedir(bundle_opts))
end

for _, action in ipairs({"analyze", "trace", "compatibility", "bundle"}) do
    local original, action_name = M[action], action
    M[action] = function(opts)
        if type(opts) ~= "table" or type(opts.entry) ~= "string" or opts.moon_detect == false
            or not opts.entry:lower():match("%.moon$") then return original(opts) end
        local version = compat.luaVersion()
        if not version.supported then
            return original(opts)
        end
        local normalized, invalid = normalizeOptions(opts)
        if not normalized then return recordFailure(action_name, invalid) end
        if action_name == "bundle" then
            normalized.mode = normalized.mode or "onedir"
            local mode_error = validateBundleMode(normalized.mode)
            if mode_error then return recordFailure(action_name, mode_error) end
            if not normalized.out then
                normalized.out = path.join("build", path.basename(normalized.entry):gsub("%.[mM][oO][oO][nN]$", "")
                    .. (normalized.mode == "onefile" and "-onefile" or ""))
            end
            if normalized.mode == "onedir" then
                local recovered = bundler.recoverOutput(normalized)
                if not recovered.ok then return recordFailure(action_name, recovered) end
            end
        end
        local moon = require("luainstaller.moon")
        local prepared, context, prepare_error = pcall(moon.prepare, normalized)
        if not prepared then return recordFailure(action_name, moon.fromThrown(context, "LuaInstallerError")) end
        if not context then return recordFailure(action_name, prepare_error) end
        moon_contexts[context.options] = context
        local published = false
        local called, value = xpcall(function()
            local response = original(context.options)
            published = action_name == "bundle"
                and (response.ok or (response.error and response.error.committed == true)) or false
            if response.ok and action_name ~= "bundle" then
                local verified = context.verify()
                if not verified.ok then response = verified end
            end
            response = moon.remap(response, context)
            if response.dependencies and response.dependencies.source_hashes then
                for filename in pairs(response.dependencies.source_hashes) do
                    if context.originals[filename] then
                        response.dependencies.source_hashes[filename] = context.originals[filename]
                    end
                end
            end
            return response
        end, function(error_value) return error_value end)
        moon_contexts[context.options] = nil
        local response = called and value or moon.fromThrown(value, "LuaInstallerError")
        if not called and published then response.error.committed = true end
        local cleanup_called, cleaned, cleanup_error = pcall(context.cleanup)
        if not cleanup_called then cleanup_error, cleaned = cleaned, false end
        if not cleaned then
            if response.ok then
                local cleanup_failure = not cleanup_called and moon.fromThrown(cleanup_error) or nil
                if cleanup_failure and cleanup_failure.error.type == "InterruptedError" then
                    response = cleanup_failure
                    response.error.cleanup_path = context.workspace
                    response.error.committed = published
                else
                    response = makeError("FilesystemError", "Cannot remove MoonScript workspace", {
                        cleanup_path=context.workspace, cause=cleanup_error, committed=published,
                    })
                end
            else
                response.error.cleanup_error = cleanup_error
                response.error.cleanup_path = context.workspace
            end
        end
        return recordFailure(action_name, response)
    end
end

return M
