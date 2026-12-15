--[[
Same-platform and profiled onedir bundler for luainstaller.

Author:
    WaterRun
File:
    bundler.lua
Date:
    2026-06-21
Updated:
    2026-12-15
]]

local launcher = require("luainstaller.launcher")
local compat = require("luainstaller.compat")
local lua_abi = require("luainstaller.lua_abi")
local distribution_files = require("luainstaller.distribution_files")
local fs = require("luainstaller.fs")
local hash_mod = require("luainstaller.hash")
local lock_owner = require("luainstaller.lock_owner")
local manifest_mod = require("luainstaller.manifest")
local path = require("luainstaller.path")
local platform = require("luainstaller.platform")
local process = require("luainstaller.process")
local result = require("luainstaller.result")
local toolchain = require("luainstaller.toolchain")
local logger = require("luainstaller.logger")

local M = {}

local PATH_SEP = package.config:sub(1, 1)
local IS_WINDOWS = PATH_SEP == "\\"

local normalizePath = path.normalize
local absolutePath = path.absolute
local currentDirectory = path.currentDirectory
local dirname = path.dirname
local basename = path.basename
local stem = path.stem
local isWithin = path.isWithin
local isSafeRelative = path.isSafeRelative
local validateTargetRelative = path.validateTargetRelative
local targetKey = path.targetKey
local makeError = result.error
local GENERATED_MARKER = "luainstaller-generated-output-v2"
local GENERATED_MARKER_RELATIVE = ".luai/generated-output.txt"
local OUTPUT_LOCK_STALE_SECONDS = 120
local writeFile
local validateOutputDirectory

local function fromThrownError(err)
    return result.fromThrown(err, "LauncherGenerationError")
end

local function ensureDirectory(path)
    local ok, output = fs.makeDirectory(path)
    if not ok then
        return makeError("FilesystemError", "Cannot create directory: " .. tostring(path), {
            output = output,
            path = path,
        })
    end
    return nil
end

local function removeTree(path)
    if fs.pathType(path) == "missing" then return nil end
    local ok, output = fs.removeTree(path)
    if not ok then
        return makeError("FilesystemError", "Cannot remove directory: " .. tostring(path), {
            output = output,
            path = path,
        })
    end
    return nil
end

local function contentHash(content, algorithm)
    if algorithm == "fnv1a32" then
        return hash_mod.fnv1a32(content)
    end
    if algorithm == "sha256" then
        return hash_mod.sha256(content)
    end
    return nil, makeError("InvalidManifestError", "Unsupported manifest hash algorithm: " .. tostring(algorithm), {
        hash_algorithm = algorithm,
    })
end

local function fileContentHash(file_path, algorithm)
    if fs.pathType(file_path) ~= "file" then
        return nil, "path is not a regular file"
    end
    if algorithm == "sha256" then
        return hash_mod.sha256File(file_path)
    end
    local content, read_err = fs.readRegularFile(file_path)
    if content == nil then return nil, read_err end
    return contentHash(content, algorithm)
end

local function sourceChangedError(source_path, expected_hash, actual_hash, algorithm, details)
    details = details or {}
    details.source_path = normalizePath(source_path)
    details.expected_hash = expected_hash
    details.actual_hash = actual_hash
    details.hash_algorithm = algorithm
    return makeError("SourceChangedError", "Source changed during build: " .. tostring(source_path), details)
end

local function manifestSourceEntries(manifest)
    if type(manifest) ~= "table" or type(manifest.entry) ~= "table"
        or type(manifest.modules) ~= "table" then
        return nil, makeError("InvalidManifestError", "Manifest is missing source metadata")
    end
    local entries = {}
    entries[#entries + 1] = manifest.entry
    for _, group_name in ipairs({ "lua", "native", "external" }) do
        local group = manifest.modules[group_name]
        if group ~= nil and type(group) ~= "table" then
            return nil, makeError("InvalidManifestError", "Manifest module group must be a table", {
                module_group = group_name,
            })
        end
        for _, entry in ipairs(group or {}) do
            if type(entry) ~= "table" then
                return nil, makeError("InvalidManifestError", "Manifest source entry must be a table", {
                    module_group = group_name,
                })
            end
            entries[#entries + 1] = entry
        end
    end
    return entries
end

local function manifestSourceHashes(manifest)
    local algorithm = manifest and manifest.hash_algorithm
    local _, algorithm_err = contentHash("", algorithm)
    if algorithm_err then return nil, algorithm_err end
    local hashes = {}
    local entries, entries_err = manifestSourceEntries(manifest)
    if not entries then return nil, entries_err end
    for _, entry in ipairs(entries) do
        if type(entry.source_path) ~= "string" or entry.source_path == ""
            or type(entry.content_hash) ~= "string" or entry.content_hash == "" then
            return nil, makeError("InvalidManifestError", "Manifest source entry is missing a path or hash", {
                source_path = entry.source_path,
            })
        end
        local source_path = normalizePath(entry.source_path)
        local previous = hashes[source_path]
        if previous and previous ~= entry.content_hash then
            return nil, makeError("InvalidManifestError", "Manifest has conflicting hashes for one source", {
                source_path = source_path,
                first_hash = previous,
                second_hash = entry.content_hash,
            })
        end
        hashes[source_path] = entry.content_hash
    end
    return hashes
end

local function verifyManifestSources(manifest)
    local algorithm = manifest and manifest.hash_algorithm
    local entries, entries_err = manifestSourceEntries(manifest)
    if not entries then return entries_err end
    local verified = {}
    for _, entry in ipairs(entries) do
        local source_path = entry.source_path
        local source_key = normalizePath(source_path)
        local actual_hash = verified[source_key]
        if actual_hash == nil then
            local hash_err
            actual_hash, hash_err = fileContentHash(source_path, algorithm)
            if actual_hash == nil then
                if type(hash_err) == "table" and hash_err.ok == false then
                    return hash_err
                end
                return sourceChangedError(source_path, entry.content_hash, nil, algorithm, {
                    cause = hash_err,
                })
            end
            verified[source_key] = actual_hash
        end
        if actual_hash ~= entry.content_hash then
            return sourceChangedError(source_path, entry.content_hash, actual_hash, algorithm)
        end
    end
    return nil
end

local function pathExists(path)
    return fs.pathType(path) ~= "missing"
end

local function directoryExists(path)
    return fs.pathType(path) == "directory"
end

local function isSymlink(path)
    return fs.pathType(path) == "reparse"
end

local function invalidOutputInventory(path, message, details)
    details = details or {}
    details.path = details.path or path
    return makeError("InvalidOutputError", message, details)
end

local function validInventoryPath(value)
    return type(value) == "string"
        and value ~= ""
        and value == normalizePath(value)
        and isSafeRelative(value)
        and not value:find("\0", 1, true)
        and not value:find("[\t\r\n]")
end

local function listTree(root, hash_contents)
    root = normalizePath(root)
    local listed, list_err = fs.listTree(root)
    if not listed then
        return nil, invalidOutputInventory(root, "Cannot inspect output tree safely", {
            output = list_err,
        })
    end
    local entries = {}
    local seen = {}
    for _, listed_item in ipairs(listed) do
        local relative = normalizePath(listed_item.path)
        local absolute = normalizePath(root .. "/" .. relative)
        if not validInventoryPath(relative) then
            return nil, invalidOutputInventory(root, "Output tree contains an unsafe path", {
                unexpected_path = absolute,
            })
        end
        if seen[relative] then
            return nil, invalidOutputInventory(root, "Output tree contains duplicate normalized paths", {
                unexpected_path = absolute,
            })
        end
        seen[relative] = true

        local item = { path = relative }
        if listed_item.type == "reparse" then
            return nil, invalidOutputInventory(root, "Output tree contains a symbolic link", {
                unexpected_path = absolute,
            })
        elseif listed_item.type == "directory" then
            item.kind = "dir"
        elseif listed_item.type == "file" then
            item.kind = "file"
            if hash_contents ~= false then
                local file_hash, hash_err = hash_mod.sha256File(absolute)
                if file_hash == nil then
                    return nil, invalidOutputInventory(root, "Cannot hash generated output file", {
                        unexpected_path = absolute,
                        cause = hash_err,
                    })
                end
                item.hash = file_hash
            end
        else
            return nil, invalidOutputInventory(root, "Output tree contains an unsupported file type", {
                unexpected_path = absolute,
            })
        end
        entries[#entries + 1] = item
    end
    table.sort(entries, function(left, right)
        return left.path < right.path
    end)
    return entries
end

local function parseGeneratedMarker(path, content)
    local marker_path = normalizePath(path .. "/" .. GENERATED_MARKER_RELATIVE)
    if content:sub(-1) ~= "\n" then
        return nil, invalidOutputInventory(path, "Generated output marker is incomplete", {
            unexpected_path = marker_path,
        })
    end

    local lines = {}
    for line in content:gmatch("([^\n]*)\n") do
        if line == "" then
            return nil, invalidOutputInventory(path, "Generated output marker contains an empty record", {
                unexpected_path = marker_path,
            })
        end
        lines[#lines + 1] = line
    end
    if lines[1] == "luainstaller-generated-output-v1" then
        return nil, invalidOutputInventory(path, "Legacy v1 output requires explicit migration and will not be overwritten", {
            unexpected_path = marker_path,
            legacy_version = 1,
            migration_required = true,
        })
    end
    if lines[1] ~= GENERATED_MARKER then
        return nil, invalidOutputInventory(path, "Generated output marker has an unsupported version", {
            unexpected_path = marker_path,
        })
    end

    local marker = { entries = {} }
    for index = 2, #lines do
        local line = lines[index]
        if line:sub(1, #"output_dir=") == "output_dir=" then
            if marker.output_dir ~= nil then
                return nil, invalidOutputInventory(path, "Generated output marker repeats output_dir", {
                    unexpected_path = marker_path,
                })
            end
            marker.output_dir = normalizePath(line:sub(#"output_dir=" + 1))
        else
            local kind, relative, digest = line:match("^(dir)\t([^\t]+)$")
            if not kind then
                kind, relative, digest = line:match("^(file)\t([^\t]+)\t([0-9a-f]+)$")
            end
            if not kind or not validInventoryPath(relative)
                or relative == GENERATED_MARKER_RELATIVE
                or (kind == "file" and (type(digest) ~= "string" or #digest ~= 64))
                or marker.entries[relative] ~= nil then
                return nil, invalidOutputInventory(path, "Generated output marker contains an invalid inventory record", {
                    unexpected_path = marker_path,
                    record = line,
                })
            end
            marker.entries[relative] = {
                kind = kind,
                path = relative,
                hash = digest,
            }
        end
    end
    if marker.output_dir == nil or marker.output_dir == "" then
        return nil, invalidOutputInventory(path, "Generated output marker is missing output_dir", {
            unexpected_path = marker_path,
        })
    end
    return marker
end

local function readGeneratedMarker(path)
    local marker_path = normalizePath(path .. "/" .. GENERATED_MARKER_RELATIVE)
    local content, read_err = fs.readRegularFile(marker_path)
    if content == nil then
        return nil, invalidOutputInventory(path, "Generated output marker is missing or unreadable", {
            unexpected_path = marker_path,
            cause = read_err,
        })
    end
    return parseGeneratedMarker(path, content)
end

-- A replacement can drop or rename a DLL. Match only the old manifest's
-- private-library rows and still check the complete marker inventory.
-- Never execute Lua from an existing output directory.
local function ownedPrivateDll(root, item, marker)
    if not IS_WINDOWS or item.kind ~= "file" or not item.path:lower():match("^[%w_.+%-]+%.dll$") then
        return false
    end
    local record = marker.entries[".luai/manifest.lua"]
    if not record then return false end
    local text = fs.readRegularFile(root .. "/.luai/manifest.lua", 16777216)
    if not text or hash_mod.sha256(text) ~= record.hash then return false end
    local rows = text:match("\n    shared_libraries = {(.-)\n    },")
    if not rows or not text:find("\n    version = 3,\n", 1, true) then return false end
    local declaration = '            content_hash = "' .. item.hash .. '",\n'
        .. '            destination_path = "' .. item.path .. '",\n'
        .. '            kind = "shared-library",\n'
        .. '            name = "' .. item.path .. '",\n'
    return rows:find(declaration, 1, true) ~= nil
end

local function generatedMarkerMatches(path, allowed, declared_output_dir)
    local marker, marker_err = readGeneratedMarker(path)
    if not marker then return false, marker_err end
    local expected_output_dir = normalizePath(declared_output_dir or path)
    if marker.output_dir ~= expected_output_dir then
        return false, invalidOutputInventory(path, "Generated output marker belongs to another directory", {
            unexpected_path = normalizePath(path .. "/" .. GENERATED_MARKER_RELATIVE),
            declared_output_dir = marker.output_dir,
            expected_output_dir = expected_output_dir,
        })
    end

    local inventory, inventory_err = listTree(path)
    if not inventory then return false, inventory_err end
    local actual = {}
    local marker_file_seen = false
    for _, item in ipairs(inventory) do
        local top_level = item.path:match("^[^/]+")
        if not allowed[top_level] and not ownedPrivateDll(path, item, marker) then
            return false, invalidOutputInventory(path, "Generated output contains an unexpected top-level entry", {
                unexpected_path = normalizePath(path .. "/" .. item.path),
            })
        end
        if item.path == GENERATED_MARKER_RELATIVE then
            if item.kind ~= "file" then
                return false, invalidOutputInventory(path, "Generated output marker is not a regular file", {
                    unexpected_path = normalizePath(path .. "/" .. item.path),
                })
            end
            marker_file_seen = true
        else
            actual[item.path] = item
        end
    end
    if not marker_file_seen then
        return false, invalidOutputInventory(path, "Generated output marker is absent from the output tree")
    end

    for relative, expected in pairs(marker.entries) do
        local item = actual[relative]
        if not item or item.kind ~= expected.kind
            or (item.kind == "file" and item.hash ~= expected.hash) then
            return false, invalidOutputInventory(path, "Generated output no longer matches its ownership marker", {
                unexpected_path = normalizePath(path .. "/" .. relative),
            })
        end
    end
    for relative in pairs(actual) do
        if marker.entries[relative] == nil then
            return false, invalidOutputInventory(path, "Generated output contains unowned nested content", {
                unexpected_path = normalizePath(path .. "/" .. relative),
            })
        end
    end
    return true, marker
end

local function writeGeneratedMarker(path, declared_output_dir)
    local marker_path = normalizePath(path .. "/" .. GENERATED_MARKER_RELATIVE)
    if pathExists(marker_path) or isSymlink(marker_path) then
        return makeError("FilesystemError", "Staging output already contains a generated marker", {
            path = marker_path,
        })
    end
    local inventory, inventory_err = listTree(path)
    if not inventory then return inventory_err end
    local lines = {
        GENERATED_MARKER,
        "output_dir=" .. normalizePath(declared_output_dir or path),
    }
    for _, item in ipairs(inventory) do
        if item.kind == "dir" then
            lines[#lines + 1] = "dir\t" .. item.path
        else
            lines[#lines + 1] = "file\t" .. item.path .. "\t" .. item.hash
        end
    end
    return writeFile(marker_path, table.concat(lines, "\n") .. "\n")
end

writeFile = function(path, content)
    local ok, write_err = fs.writeFile(path, content or "")
    if ok then return nil end
    return makeError("FilesystemError", "Cannot write file: " .. tostring(path), {
        path = path,
        cause = write_err,
    })
end

local function copyFile(source, destination, expected_hash, hash_algorithm)
    local dir_err = ensureDirectory(dirname(destination))
    if dir_err then
        return dir_err
    end
    local ok, output = fs.copyFile(source, destination)
    if not ok then
        return makeError("FilesystemError", "Cannot copy file: " .. tostring(source), {
            source = source,
            destination = destination,
            output = output,
        })
    end
    if expected_hash ~= nil then
        local actual_hash, hash_err = fileContentHash(destination, hash_algorithm)
        if actual_hash == nil then
            if type(hash_err) == "table" and hash_err.ok == false then
                return hash_err
            end
            return sourceChangedError(source, expected_hash, nil, hash_algorithm, {
                destination_path = destination,
                cause = hash_err,
            })
        end
        if actual_hash ~= expected_hash then
            return sourceChangedError(source, expected_hash, actual_hash, hash_algorithm, {
                destination_path = destination,
            })
        end
    end
    return nil
end

local function writeDistributionFiles(root, target_os, additional)
    local records = {}
    local files = {}
    for _, item in ipairs(distribution_files) do files[#files + 1] = item end
    for _, item in ipairs(additional or {}) do files[#files + 1] = item end
    for _, item in ipairs(files) do
        local relative = normalizePath(item.destination)
        local valid, reason = validateTargetRelative(relative, target_os)
        if not valid then
            return nil, makeError(
                "InvalidOptionsError",
                "Distribution material path is not portable: " .. relative,
                {
                    path = relative,
                    target_os = target_os,
                    reason = reason,
                }
            )
        end
        local destination = normalizePath(root .. "/" .. relative)
        if not isWithin(destination, root) or destination == normalizePath(root) then
            return nil, makeError("FilesystemError", "Distribution material escapes the bundle", {
                path = relative,
                root = root,
            })
        end
        if pathExists(destination) or isSymlink(destination) then
            return nil, makeError(
                "DuplicateModuleError",
                "Distribution material collides with generated output",
                { path = relative }
            )
        end
        local directory_err = ensureDirectory(dirname(destination))
        if directory_err then return nil, directory_err end
        local content = item.content
        if content == nil and item.source_path then
            local read_error
            content, read_error = fs.readRegularFile(item.source_path)
            if content == nil or hash_mod.sha256(content) ~= item.content_hash then
                return nil, makeError("SourceChangedError", "Cannot verify original MoonScript material", {
                    source_path=item.source_path, cause=read_error,
                })
            end
        end
        local write_err = writeFile(destination, content)
        if write_err then return nil, write_err end
        local copied, read_err = fs.readRegularFile(destination)
        if copied == nil then
            return nil, makeError("FilesystemError", "Cannot verify distribution material", {
                path = destination,
                cause = read_err,
            })
        end
        records[#records + 1] = {
            destination_path = relative,
            content_hash = hash_mod.sha256(copied),
        }
    end
    return records
end

local function copyLuaRuntime(lua_path, native_dir, runtime_name)
    if not lua_path then
        return makeError("LuaRuntimeNotFoundError", "Cannot locate linked Lua shared library", {
            output = "verified toolchain did not report a runtime path",
        })
    end
    local lua_name = runtime_name or basename(lua_path)
    local destination = normalizePath(native_dir .. "/" .. lua_name)
    if pathExists(destination) or isSymlink(destination) then
        return makeError("DuplicateModuleError", "Lua runtime destination collides with a native module", {
            source_path = normalizePath(lua_path),
            destination_path = destination,
        })
    end
    local err = copyFile(lua_path, destination)
    if err then
        return err
    end
    return nil, {
        source_path = normalizePath(lua_path),
        source_id = normalizePath("runtime/" .. lua_name),
        destination_path = normalizePath(".luai/native/" .. lua_name),
    }
end

local function nativeDependencyWarning(config, module_path, bundled_libraries)
    local inspected = toolchain.inspectNativeDependencies(config, module_path, {
        bundled_libraries = bundled_libraries,
    })
    local names, runtime_names = {}, {}
    for _, dependency in ipairs(inspected.dependencies) do
        local name = dependency.name .. (dependency.missing and " (not found on build host)" or "")
        if path.basename(dependency.name):match("^libstdc%+%+")
            or path.basename(dependency.name):match("^libgcc_s") then
            runtime_names[#runtime_names + 1] = name
        else
            names[#names + 1] = name
        end
    end
    if #names == 0 and #runtime_names == 0 and inspected.checked then return nil end
    local messages = { "C module " .. module_path .. ":" }
    if #names > 0 then
        messages[#messages + 1] = "external library dependencies require attention: " .. table.concat(names, ", ") .. "."
        messages[#messages + 1] = "Install these libraries on the target machine, or rebuild the module with static dependencies."
    end
    if #runtime_names > 0 then
        messages[#messages + 1] = "C/C++ runtime libraries: " .. table.concat(runtime_names, ", ")
            .. ". Review compatibility with the target's system runtime."
    end
    if not inspected.checked then
        messages[#messages + 1] = "System dependencies were not fully checked: " .. tostring(inspected.reason) .. "."
    end
    messages[#messages + 1] = "See docs/TROUBLESHOOTING.adoc#troubleshooting-native-dependencies."
    local warning = {
        type = "NativeDependencyWarning",
        module = module_path,
        message = table.concat(messages, " "),
        checked = inspected.checked,
        dependencies = inspected.dependencies,
        reason = inspected.reason,
    }
    -- Dependency diagnostics and persistence are advisory. An unavailable
    -- inspection utility or an unwritable log does not fail the transaction.
    pcall(logger.logWarning, "bundler", "native-dependencies", warning.message, warning)
    return warning
end

local function sortedKeys(tbl)
    local keys = {}
    for key in pairs(tbl) do
        keys[#keys + 1] = key
    end
    table.sort(keys, function(left, right)
        if type(left) == type(right) then
            return left < right
        end
        return tostring(left) < tostring(right)
    end)
    return keys
end

local function isArray(tbl)
    local count = 0
    local max_index = 0
    for key in pairs(tbl) do
        if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
            return false
        end
        count = count + 1
        if key > max_index then
            max_index = key
        end
    end
    return max_index == count
end

local function serializeValue(value, indent)
    indent = indent or ""
    local value_type = type(value)
    if value_type == "string" then
        return string.format("%q", value)
    end
    if value_type == "number" or value_type == "boolean" then
        return tostring(value)
    end
    if value_type == "nil" then
        return "nil"
    end
    if value_type ~= "table" then
        return string.format("%q", tostring(value))
    end

    local child_indent = indent .. "    "
    local lines = { "{" }
    if isArray(value) then
        for i = 1, #value do
            lines[#lines + 1] = child_indent .. serializeValue(value[i], child_indent) .. ","
        end
    else
        for _, key in ipairs(sortedKeys(value)) do
            local key_text
            if type(key) == "string" and key:match("^[%a_][%w_]*$") then
                key_text = key
            else
                key_text = "[" .. serializeValue(key, child_indent) .. "]"
            end
            lines[#lines + 1] = child_indent .. key_text .. " = " .. serializeValue(value[key], child_indent) .. ","
        end
    end
    lines[#lines + 1] = indent .. "}"
    return table.concat(lines, "\n")
end

local function serializeManifest(manifest)
    return "-- generated by luainstaller\nreturn " .. serializeValue(manifest, "")
end

local function selectedLuaVersion(manifest)
    local info, err = lua_abi.validateInfo(manifest and manifest.lua)
    if not info then
        return nil, makeError("UnsupportedLuaVersionError", err, {
            lua_version = manifest and manifest.lua and manifest.lua.version,
        })
    end
    return info
end

local function abiProbeSource(lua_version)
    local source = [[
#include <stdio.h>
#include <string.h>
#define LUAI_EXECUTABLE 1
#include "lua_min.h"

int main(void) {
    lua_State *state;
    const char *version;
    int matches;
    LUAI_PREPARE_RUNTIME();
    state = luaL_newstate();
    if (!state) return 70;
    luaL_openlibs(state);
    lua_getglobal(state, "_VERSION");
    version = lua_tostring(state, -1);
    matches = version != NULL && strcmp(version, "@LUA_VERSION@") == 0;
    if (!matches) {
        fprintf(stderr, "expected linked @LUA_VERSION@ runtime, got %s\n",
                version != NULL ? version : "unknown");
    }
    lua_pop(state, 1);
    if (matches) {
        matches = luaL_dostring(state, @RUNTIME_CHECK@) == 0;
        if (!matches) fprintf(stderr, "%s\n", lua_tostring(state, -1));
        lua_pop(state, 1);
    }
    lua_close(state);
    return matches ? 0 : 42;
}
]]
    source = source:gsub("@LUA_VERSION@", lua_version.version)
    source = source:gsub("@RUNTIME_CHECK@", function()
        return lua_abi.checkCString(lua_version)
    end)
    return source
end

local function executableName(out_path, entry, profile)
    local name = basename(out_path or "")
    if name == "" or name == "." then
        name = stem(entry)
    end
    local suffix = profile and profile.executable_suffix or ""
    local lower_name = name:lower()
    local plain_end = suffix ~= "" and lower_name:sub(-#suffix) == suffix:lower()
    if suffix ~= "" and not plain_end then
        name = name .. suffix
    elseif IS_WINDOWS and suffix == "" and lower_name:sub(-4) ~= ".exe" then
        name = name .. ".exe"
    end
    return name
end

local function defaultOut(entry)
    return normalizePath("build/" .. stem(entry))
end

local function secureToken(context)
    return lock_owner.secureToken(context)
end

local function compactWindowsToken(value)
    value = tostring(value or "")
    if #value <= 24 then return value end
    return value:sub(1, 12) .. value:sub(-12)
end

local WINDOWS_TRANSACTION_LABELS = {
    backup = "b",
    lock = "l",
    ["lock-owner-stale"] = "xo",
    release = "r",
    remove = "d",
    staging = "s",
    ["staging-stale"] = "xs",
    stale = "x",
}

local POSIX_TRANSACTION_LABELS = {
    backup = "backup",
    lock = "lock",
    ["lock-owner-stale"] = "lock-owner-stale",
    release = "lock-release",
    remove = "remove",
    staging = "staging",
    ["staging-stale"] = "staging-stale",
    stale = "lock-stale",
}

local function transactionSiblingName(label, token)
    if IS_WINDOWS then
        return ".luai-" .. assert(WINDOWS_TRANSACTION_LABELS[label]) .. "-"
            .. compactWindowsToken(token)
    end
    return ".luai-" .. assert(POSIX_TRANSACTION_LABELS[label]) .. "-" .. token
end

local function outputStageName(output_hash, token)
    if IS_WINDOWS then return transactionSiblingName("staging", token) end
    return ".luai-staging-" .. output_hash:sub(1, 24) .. "-" .. token
end

local function uniqueSiblingPath(final_path, label)
    local parent = dirname(final_path)
    local output_id = hash_mod.sha256(normalizePath(final_path)):sub(1, 24)
    for _ = 1, 20 do
        local candidate
        if IS_WINDOWS then
            local token = secureToken(final_path .. "\0" .. label)
            if not token then return nil end
            candidate = normalizePath(parent .. "/"
                .. transactionSiblingName(label, token))
        else
            local suffix = tostring(os.time())
                .. tostring(os.clock()):gsub("%.", "")
                .. "-"
                .. tostring({}):gsub("[^%w]", "")
            candidate = normalizePath(parent .. "/.luai-" .. label .. "-"
                .. output_id .. "-" .. suffix)
        end
        if not pathExists(candidate) then
            return candidate
        end
    end
    return nil
end

local function renamePath(source, destination)
    if IS_WINDOWS then return fs.rename(source, destination) end
    return os.rename(source, destination)
end

local function removeFile(path_value)
    return fs.removeFile(path_value)
end

local function removeDirectoryOnly(path_value)
    local ok, output = fs.removeDirectory(path_value)
    if ok then
        return true
    end
    return nil, output
end

local function createStagingDirectory(final_path, lock)
    local parent_err = ensureDirectory(dirname(final_path))
    if parent_err then
        return nil, parent_err
    end
    if lock and lock.stage_path then
        local ok, output = fs.createDirectory(lock.stage_path)
        if ok then return lock.stage_path end
        return nil, makeError("FilesystemError", "Cannot create owned staging directory", {
            path = lock.stage_path,
            output = output,
        })
    end
    for _ = 1, 20 do
        local candidate = uniqueSiblingPath(final_path, "staging")
        if not candidate then
            break
        end
        local ok, output = fs.createDirectory(candidate)
        if ok then
            return candidate
        end
        if not pathExists(candidate) then
            return nil, makeError("FilesystemError", "Cannot create staging directory", {
                path = candidate,
                output = output,
            })
        end
    end
    return nil, makeError("FilesystemError", "Cannot create unique staging directory", {
        path = final_path,
    })
end

local recoverStaleOutputLock
local restoreMovedOutputLock
local recoverJournalData
local recoverJournalLock
local releaseRecoveryLease

local function discardUnpublishedOutputLock(lock_path, token, release_token, expected_content)
    local release_path = normalizePath(dirname(lock_path)
        .. "/" .. transactionSiblingName("release", release_token))
    if pathExists(release_path) or isSymlink(release_path)
        or not renamePath(lock_path, release_path) then
        return false
    end
    local entries = fs.listTree(release_path)
    if type(entries) == "table" and #entries == 0 then
        local removed = removeDirectoryOnly(release_path)
        if removed then return true end
        restoreMovedOutputLock(release_path, lock_path)
        return false
    end
    if type(entries) == "table" and #entries == 1 then
        local expected_name = "owner." .. token
        local entry = entries[1]
        local owner_path = normalizePath(release_path .. "/" .. expected_name)
        if entry.type == "file" and entry.path == expected_name
            and fs.readRegularFile(owner_path) == expected_content
            and removeFile(owner_path) then
            local removed = removeDirectoryOnly(release_path)
            return removed and true or false
        end
    end
    restoreMovedOutputLock(release_path, lock_path)
    return false
end

local function acquireOutputLock(final_path)
    local parent_err = ensureDirectory(dirname(final_path))
    if parent_err then
        return nil, parent_err
    end
    local lock_id = hash_mod.sha256(normalizePath(final_path))
    local lock_path = normalizePath(dirname(final_path) .. "/"
        .. transactionSiblingName("lock", lock_id))
    local token, token_err = secureToken(final_path)
    local release_token, release_token_err = secureToken(final_path .. "\0release")
    if not token or not release_token then
        return nil, makeError("FilesystemError", "Cannot generate secure output lock ownership", {
            path = final_path,
            lock_path = lock_path,
            output = token_err or release_token_err,
        })
    end
    local pid, pid_err = lock_owner.currentPid()
    if not pid then
        return nil, makeError("FilesystemError", "Cannot identify output lock owner process", {
            path = final_path,
            lock_path = lock_path,
            output = pid_err,
        })
    end
    local stage_name = outputStageName(lock_id, token)
    local stage_path = normalizePath(dirname(final_path) .. "/" .. stage_name)
    local owner = {
        token = token,
        pid = pid,
        created = os.time(),
        identity = lock_owner.currentIdentity(),
        output_hash = lock_id,
        staging = stage_name,
    }
    local owner_content, owner_encode_err = lock_owner.encode(owner)
    if not owner_content then
        return nil, makeError("FilesystemError", "Cannot encode output lock ownership", {
            path = final_path,
            lock_path = lock_path,
            output = owner_encode_err,
        })
    end
    local ok, output
    for attempt = 1, 2 do
        ok, output = fs.createDirectory(lock_path)
        if ok then break end
        if attempt == 1 and recoverStaleOutputLock
            and recoverStaleOutputLock(final_path, lock_path, lock_id) then
            -- Retry once after atomically reclaiming an unchanged dead owner.
        else
            return nil, makeError("FilesystemError", "Another build is using this output path, or a stale build lock remains", {
                path = final_path,
                lock_path = lock_path,
                output = output,
            })
        end
    end
    local owner_path = normalizePath(lock_path .. "/owner." .. token)
    local write_called, wrote, write_err = pcall(fs.writeFile, owner_path, owner_content)
    if not write_called then
        write_err = wrote
        wrote = nil
    end
    if not wrote then
        local cleaned = discardUnpublishedOutputLock(
            lock_path,
            token,
            release_token,
            owner_content
        )
        return nil, makeError("FilesystemError", "Cannot record output lock ownership", {
            path = final_path,
            lock_path = lock_path,
            owner_path = owner_path,
            output = write_err,
            cleanup_error = cleaned and nil
                or "lock retained because ownership could not be proven",
        })
    end
    return {
        path = lock_path,
        output_path = final_path,
        owner_path = owner_path,
        owner_content = owner_content,
        owner = owner,
        token = token,
        release_token = release_token,
        stage_name = stage_name,
        stage_path = stage_path,
    }
end

restoreMovedOutputLock = function(release_path, lock_path)
    if pathExists(lock_path) or isSymlink(lock_path) then
        return false, "public lock path is already occupied"
    end
    if IS_WINDOWS then return renamePath(release_path, lock_path) end
    local reserved, reserve_err = fs.createDirectory(lock_path)
    if not reserved then return false, reserve_err end
    local restored, restore_err = os.rename(release_path, lock_path)
    if not restored then
        removeDirectoryOnly(lock_path)
        return false, restore_err
    end
    return true
end

local function readOutputLockOwner(lock_path, expected_output_hash)
    if isSymlink(lock_path) or not directoryExists(lock_path) then return nil end
    local entries = fs.listTree(lock_path)
    if type(entries) ~= "table" then return nil end
    local entry
    for _, item in ipairs(entries) do
        if item.type == "file" and item.path:match("^owner%.[A-Za-z0-9_.-]+$") then
            if entry then return nil end
            entry = item
        elseif item.type == "file" and (item.path == "transaction"
            or item.path == "transaction.tmp" or item.path == "released"
            or item.path:match("^recovery/owner%.[A-Za-z0-9_.-]+$")) then
            -- Fixed transaction metadata and a separately owned recovery lease.
        elseif item.type == "directory" and item.path == "recovery" then
            -- The lease prevents two dead-owner recoveries running together.
        else
            return nil
        end
    end
    if not entry then return nil end
    local token = type(entry.path) == "string"
        and entry.path:match("^owner%.([A-Za-z0-9_.-]+)$") or nil
    if entry.type ~= "file" or not token then return nil end
    local owner_path = normalizePath(lock_path .. "/" .. entry.path)
    local content = fs.readRegularFile(owner_path)
    local owner = content and lock_owner.decode(content) or nil
    if not owner or owner.token ~= token or owner.output_hash ~= expected_output_hash then
        return nil
    end
    local expected_stage = outputStageName(expected_output_hash, owner.token)
    if owner.staging ~= expected_stage then return nil end
    return {
        content = content,
        owner = owner,
        owner_path = owner_path,
        journal = fs.pathType(lock_path .. "/transaction") == "file"
            and fs.readRegularFile(lock_path .. "/transaction") or nil,
        released = fs.readRegularFile(lock_path .. "/released") == content,
    }
end

local function directoryIdentity(path_value)
    if IS_WINDOWS then return nil end
    local quoted = process.shellQuote(path_value)
    local identity = process.firstLine("stat -c '%d:%i' " .. quoted .. " 2>/dev/null")
    if not tostring(identity or ""):match("^%d+:%d+$") then
        identity = process.firstLine("stat -f '%d:%i' " .. quoted .. " 2>/dev/null")
    end
    if tostring(identity or ""):match("^%d+:%d+$") then return identity end
    return nil
end

local function recoverEmptyOutputLock(final_path, lock_path)
    if IS_WINDOWS or isSymlink(lock_path) or not directoryExists(lock_path) then
        return false
    end
    local identity = directoryIdentity(lock_path)
    local modified = fs.modifiedAt(lock_path)
    local entries = fs.listTree(lock_path)
    if not identity or not modified or modified > os.time() - OUTPUT_LOCK_STALE_SECONDS
        or type(entries) ~= "table" or #entries ~= 0
        or directoryIdentity(lock_path) ~= identity then
        return false
    end
    local recovery_token = secureToken(final_path .. "\0empty-stale")
    if not recovery_token then return false end
    local tombstone = normalizePath(dirname(lock_path)
        .. "/" .. transactionSiblingName("stale", recovery_token))
    if pathExists(tombstone) or isSymlink(tombstone)
        or not renamePath(lock_path, tombstone) then
        return false
    end
    local moved_entries = fs.listTree(tombstone)
    if directoryIdentity(tombstone) ~= identity or type(moved_entries) ~= "table"
        or #moved_entries ~= 0 then
        restoreMovedOutputLock(tombstone, lock_path)
        return false
    end
    local removed = removeDirectoryOnly(tombstone)
    if not removed then
        restoreMovedOutputLock(tombstone, lock_path)
        return false
    end
    return true
end

recoverStaleOutputLock = function(final_path, lock_path, expected_output_hash)
    local observed = readOutputLockOwner(lock_path, expected_output_hash)
    if not observed then return recoverEmptyOutputLock(final_path, lock_path) end
    local alive = lock_owner.isAlive(observed.owner.pid, observed.owner.identity)
    if alive ~= false and not observed.released then return false end

    if observed.journal then
        return recoverJournalLock(final_path, lock_path, expected_output_hash, observed)
    end

    local checked = readOutputLockOwner(lock_path, expected_output_hash)
    if not checked or checked.content ~= observed.content
        or not lock_owner.same(checked.owner, observed.owner) then
        return false
    end
    local recovery_token = secureToken(final_path .. "\0stale")
    if not recovery_token then return false end
    local tombstone = normalizePath(dirname(lock_path)
        .. "/" .. transactionSiblingName("stale", recovery_token))
    if pathExists(tombstone) or isSymlink(tombstone)
        or not renamePath(lock_path, tombstone) then
        return false
    end

    local moved = readOutputLockOwner(tombstone, expected_output_hash)
    if not moved or moved.content ~= observed.content
        or not lock_owner.same(moved.owner, observed.owner) then
        restoreMovedOutputLock(tombstone, lock_path)
        return false
    end

    local stage_path = normalizePath(dirname(final_path) .. "/" .. moved.owner.staging)
    if pathExists(stage_path) or isSymlink(stage_path) then
        if isSymlink(stage_path) or not directoryExists(stage_path) then
            restoreMovedOutputLock(tombstone, lock_path)
            return false
        end
        local stage_tombstone = normalizePath(dirname(final_path)
            .. "/" .. transactionSiblingName("staging-stale", recovery_token))
        if pathExists(stage_tombstone) or isSymlink(stage_tombstone)
            or not renamePath(stage_path, stage_tombstone) then
            restoreMovedOutputLock(tombstone, lock_path)
            return false
        end
        local stage_cleanup_err = removeTree(stage_tombstone)
        if stage_cleanup_err then
            if not pathExists(stage_path) and not isSymlink(stage_path)
                and pathExists(stage_tombstone) then
                renamePath(stage_tombstone, stage_path)
            end
            restoreMovedOutputLock(tombstone, lock_path)
            return false
        end
    end

    local stale_owner_path = normalizePath(tombstone .. "/owner." .. moved.owner.token)
    for _, name in ipairs({ "transaction.tmp", "released" }) do
        local candidate = tombstone .. "/" .. name
        if fs.pathType(candidate) == "file" and not removeFile(candidate) then
            restoreMovedOutputLock(tombstone, lock_path)
            return false
        end
    end
    local owner_quarantine = normalizePath(dirname(lock_path)
        .. "/" .. transactionSiblingName("lock-owner-stale", recovery_token))
    if pathExists(owner_quarantine) or isSymlink(owner_quarantine)
        or fs.readRegularFile(stale_owner_path) ~= moved.content
        or not renamePath(stale_owner_path, owner_quarantine) then
        restoreMovedOutputLock(tombstone, lock_path)
        return false
    end
    if fs.readRegularFile(owner_quarantine) ~= moved.content then
        renamePath(owner_quarantine, stale_owner_path)
        restoreMovedOutputLock(tombstone, lock_path)
        return false
    end
    local removed = removeDirectoryOnly(tombstone)
    if not removed then
        renamePath(owner_quarantine, stale_owner_path)
        restoreMovedOutputLock(tombstone, lock_path)
        return false
    end
    removeFile(owner_quarantine)
    return true
end

local function releaseOutputLock(lock, failure)
    local cleanup_err
    if lock and lock.journal and not lock.transaction_complete then
        local recovered, recovery_err, committed = recoverJournalData(
            lock.output_path, lock, lock.journal
        )
        if not recovered then
            if fs.readRegularFile(lock.owner_path) == lock.owner_content
                and fs.pathType(lock.path .. "/released") == "missing" then
                fs.writeFile(lock.path .. "/released", lock.owner_content)
            end
            failure = failure or recovery_err
            failure.error = failure.error or {}
            failure.error.recovery_required = true
            failure.error.lock_path = lock.path
            failure.error.recovery_error = recovery_err and recovery_err.error.message
            return failure
        end
        lock.transaction_complete = true
        if failure and failure.error and committed then failure.error.committed = true end
    end
    if lock then
        if fs.readRegularFile(lock.owner_path) ~= lock.owner_content then
            return failure or makeError("FilesystemError", "Output lock ownership changed before release", {
                lock_path=lock.path,
            })
        end
        local release_path = normalizePath(dirname(lock.path)
            .. "/" .. transactionSiblingName("release", lock.release_token))
        if pathExists(release_path) or isSymlink(release_path) then
            cleanup_err = makeError("FilesystemError", "Output lock release path already exists", {
                lock_path = lock.path,
                release_path = release_path,
            })
        else
            local moved, move_err = renamePath(lock.path, release_path)
            if not moved then
                cleanup_err = makeError("FilesystemError", "Cannot bind output lock for release", {
                    lock_path = lock.path,
                    release_path = release_path,
                    output = tostring(move_err),
                })
            end
        end
        local release_owner = normalizePath(release_path .. "/owner." .. lock.token)
        local owner_content, read_err
        if not cleanup_err then
            owner_content, read_err = fs.readRegularFile(release_owner)
        end
        if not cleanup_err and owner_content ~= lock.owner_content then
            local restored, restore_err
            restored, restore_err = restoreMovedOutputLock(release_path, lock.path)
            cleanup_err = makeError("FilesystemError", "Output lock ownership changed before release", {
                lock_path = lock.path,
                release_path = release_path,
                owner_path = release_owner,
                output = read_err,
                restored = restored and true or false,
                restore_error = restored and nil or tostring(restore_err),
            })
        elseif not cleanup_err then
            if lock.recovery and not releaseRecoveryLease(lock.recovery, release_path) then
                restoreMovedOutputLock(release_path, lock.path)
                return makeError("FilesystemError", "Cannot release output recovery lease", {
                    lock_path=lock.path, release_path=release_path,
                })
            end
            for _, name in ipairs({ "transaction", "transaction.tmp", "released" }) do
                local candidate = release_path .. "/" .. name
                if fs.pathType(candidate) ~= "missing" then
                    local content = fs.readRegularFile(candidate)
                    local expected = name == "transaction" and lock.journal
                        or name == "released" and lock.owner_content or content
                    if content == nil or content ~= expected or not removeFile(candidate) then
                        restoreMovedOutputLock(release_path, lock.path)
                        return makeError("FilesystemError", "Cannot release transaction metadata", {
                            lock_path = lock.path, path = candidate,
                        })
                    end
                end
            end
            local removed_owner, owner_err = removeFile(release_owner)
            if not removed_owner then
                cleanup_err = makeError("FilesystemError", "Cannot remove output lock owner record", {
                    lock_path = lock.path,
                    release_path = release_path,
                    owner_path = release_owner,
                    output = tostring(owner_err),
                })
            else
                local removed_lock, lock_err = removeDirectoryOnly(release_path)
                if not removed_lock then
                    cleanup_err = makeError("FilesystemError", "Cannot remove non-empty or replaced output lock", {
                        lock_path = lock.path,
                        release_path = release_path,
                        output = tostring(lock_err),
                    })
                end
            end
        end
    end
    if cleanup_err and failure and failure.error then
        failure.error.cleanup_error = cleanup_err.error and cleanup_err.error.message or tostring(cleanup_err)
        failure.error.cleanup_path = lock and lock.path or nil
        return failure
    end
    return failure or cleanup_err
end

local function captureOutputSnapshot(path_value)
    if not pathExists(path_value) then
        return { kind = "absent" }
    end
    -- Content is checked by validateOutputDirectory before each snapshot.
    -- The snapshot only retains the directory state and ownership marker.
    local inventory, inventory_err = listTree(path_value, false)
    if not inventory then return nil, inventory_err end
    if #inventory == 0 then
        return { kind = "empty" }
    end
    local marker, read_err = fs.readFile(normalizePath(path_value .. "/" .. GENERATED_MARKER_RELATIVE))
    if marker == nil then
        return nil, invalidOutputInventory(path_value, "Cannot snapshot generated output marker", {
            cause = read_err,
        })
    end
    return {
        kind = "generated",
        marker_hash = hash_mod.sha256(marker),
    }
end

local function outputSnapshotMatches(path_value, allowed, snapshot, declared_output_dir)
    local validation_err = validateOutputDirectory(path_value, allowed, declared_output_dir)
    if validation_err then
        return false, validation_err
    end
    local current, snapshot_err = captureOutputSnapshot(path_value)
    if not current then return false, snapshot_err end
    if current.kind ~= snapshot.kind
        or current.marker_hash ~= snapshot.marker_hash then
        return false, makeError("InvalidOutputError", "Output changed while the bundle was being built", {
            path = path_value,
            initial_state = snapshot.kind,
            current_state = current.kind,
        })
    end
    return true
end

local function backupQuarantine(relative, digest, token)
    local identity = hash_mod.sha256(token .. "\0" .. relative .. "\0" .. digest):sub(1, 24)
    return path.join(dirname(relative), transactionSiblingName("remove", identity))
end

local function removeGeneratedBackup(path_value, allowed, snapshot, declared_output_dir,
    saved_marker, cleanup_token)
    if snapshot.kind == "empty" then
        local removed, remove_err = removeDirectoryOnly(path_value)
        if not removed then
            return makeError("FilesystemError", "Previous empty output backup is no longer empty", {
                path = path_value,
                output = tostring(remove_err),
            })
        end
        return nil
    end
    if snapshot.kind ~= "generated" then
        return makeError("InvalidOutputError", "Refusing to remove a backup with an unknown ownership state", {
            path = path_value,
            snapshot_kind = snapshot.kind,
        })
    end

    local marker
    local remaining
    local quarantines = {}
    if saved_marker then
        marker = parseGeneratedMarker(path_value, saved_marker)
        if not marker or marker.output_dir ~= normalizePath(declared_output_dir)
            or hash_mod.sha256(saved_marker) ~= snapshot.marker_hash or not cleanup_token then
            return invalidOutputInventory(path_value, "Recovery inventory is not valid for this output")
        end
        local inventory, inventory_err = listTree(path_value)
        if not inventory then return inventory_err end
        local expected_quarantines = {}
        for relative, item in pairs(marker.entries) do
            if item.kind == "file" then
                expected_quarantines[backupQuarantine(relative, item.hash, cleanup_token)] = item.hash
            end
        end
        expected_quarantines[backupQuarantine(GENERATED_MARKER_RELATIVE,
            snapshot.marker_hash, cleanup_token)] = snapshot.marker_hash
        remaining = {}
        for _, item in ipairs(inventory) do
            local expected = marker.entries[item.path]
            local quarantine_hash = expected_quarantines[item.path]
            if item.path == GENERATED_MARKER_RELATIVE then
                if item.kind ~= "file" or item.hash ~= snapshot.marker_hash then
                    return invalidOutputInventory(path_value, "Recovery marker changed")
                end
            elseif expected and item.kind == expected.kind
                and (item.kind == "dir" or item.hash == expected.hash) then
                remaining[item.path] = true
            elseif quarantine_hash and item.kind == "file" and item.hash == quarantine_hash then
                quarantines[#quarantines + 1] = item
            else
                return invalidOutputInventory(path_value, "Recovery backup contains changed or unowned content", {
                    unexpected_path = path.join(path_value, item.path),
                })
            end
        end
    else
        local matches, marker_or_err = generatedMarkerMatches(path_value, allowed, declared_output_dir)
        if not matches then return marker_or_err end
        marker = marker_or_err
    end
    local marker_path = normalizePath(path_value .. "/" .. GENERATED_MARKER_RELATIVE)
    local marker_content, marker_read_err = fs.readRegularFile(marker_path)
    local marker_absent = saved_marker and fs.pathType(marker_path) == "missing"
    if not marker_absent and (marker_content == nil
        or hash_mod.sha256(marker_content) ~= snapshot.marker_hash) then
        return invalidOutputInventory(path_value, "Generated output marker changed before backup cleanup", {
            unexpected_path = marker_path,
            cause = marker_read_err,
        })
    end

    local cleanup_nonce, nonce_err = cleanup_token
    if not cleanup_nonce then cleanup_nonce, nonce_err = secureToken(path_value) end
    if not cleanup_nonce then
        return makeError("FilesystemError", "Cannot generate a secure backup quarantine name", {
            path = path_value,
            output = nonce_err,
        })
    end
    local function removeOwnedRegular(candidate, expected_hash)
        local relative = candidate:sub(#normalizePath(path_value) + 2)
        local quarantine_path = path.join(path_value,
            backupQuarantine(relative, expected_hash, cleanup_nonce))
        if pathExists(quarantine_path) or isSymlink(quarantine_path) then
            return makeError("FilesystemError", "Cannot allocate a backup-file quarantine path", {
                path = candidate,
            })
        end
        local moved, move_err = renamePath(candidate, quarantine_path)
        if not moved then
            return makeError("FilesystemError", "Cannot quarantine an owned backup file", {
                path = candidate,
                quarantine_path = quarantine_path,
                output = tostring(move_err),
            })
        end
        local content, read_err = fs.readRegularFile(quarantine_path)
        if content == nil or hash_mod.sha256(content) ~= expected_hash then
            return invalidOutputInventory(path_value, "Backup file changed while it was quarantined", {
                unexpected_path = candidate,
                preserved_path = quarantine_path,
                cause = read_err,
            })
        end
        local removed, remove_err = removeFile(quarantine_path)
        if not removed then
            return makeError("FilesystemError", "Cannot remove a verified quarantined backup file", {
                path = candidate,
                quarantine_path = quarantine_path,
                output = tostring(remove_err),
            })
        end
        return nil
    end

    local files = {}
    local directories = {}
    for _, item in pairs(marker.entries) do
        if remaining and not remaining[item.path] then
            -- A previous cleanup already removed this owned entry.
        elseif item.kind == "file" then
            files[#files + 1] = item
        else
            directories[#directories + 1] = item
        end
    end
    table.sort(files, function(left, right)
        return left.path < right.path
    end)
    table.sort(directories, function(left, right)
        local left_depth = select(2, left.path:gsub("/", ""))
        local right_depth = select(2, right.path:gsub("/", ""))
        if left_depth ~= right_depth then
            return left_depth > right_depth
        end
        return left.path > right.path
    end)

    for _, item in ipairs(quarantines) do
        local candidate = path.join(path_value, item.path)
        local content = fs.readRegularFile(candidate)
        if content == nil or hash_mod.sha256(content) ~= item.hash or not removeFile(candidate) then
            return invalidOutputInventory(path_value, "Recovery quarantine changed during cleanup", {
                unexpected_path = candidate,
            })
        end
    end

    for _, item in ipairs(files) do
        local candidate = normalizePath(path_value .. "/" .. item.path)
        local content, read_err = fs.readRegularFile(candidate)
        if content == nil or hash_mod.sha256(content) ~= item.hash then
            return invalidOutputInventory(path_value, "Generated backup file changed during cleanup", {
                unexpected_path = candidate,
                cause = read_err,
            })
        end
        local remove_err = removeOwnedRegular(candidate, item.hash)
        if remove_err then return remove_err end
    end

    local current_marker, current_marker_err = fs.readRegularFile(marker_path)
    if not marker_absent and (current_marker == nil
        or hash_mod.sha256(current_marker) ~= snapshot.marker_hash) then
        return invalidOutputInventory(path_value, "Generated output marker changed during backup cleanup", {
            unexpected_path = marker_path,
            cause = current_marker_err,
        })
    end
    local marker_remove_err = not marker_absent
        and removeOwnedRegular(marker_path, snapshot.marker_hash) or nil
    if marker_remove_err then return marker_remove_err end

    for _, item in ipairs(directories) do
        local candidate = normalizePath(path_value .. "/" .. item.path)
        local removed, remove_err = removeDirectoryOnly(candidate)
        if not removed then
            return makeError("FilesystemError", "Cannot remove a non-empty or changed backup directory", {
                path = candidate,
                output = tostring(remove_err),
            })
        end
    end
    local removed_root, root_remove_err = removeDirectoryOnly(path_value)
    if not removed_root then
        return makeError("FilesystemError", "Cannot remove a non-empty or changed output backup", {
            path = path_value,
            output = tostring(root_remove_err),
        })
    end
    return nil
end

local function decodeOutputJournal(content, lock)
    if type(content) ~= "string" or #content > 4 * 1024 * 1024 then return nil end
    local token, output_hash, backup, kind, before_hash, after_hash, marker = content:match(
        "^luainstaller%-output%-transaction%-v1\ntoken=([%w_.-]+)\noutput=([0-9a-f]+)\n"
        .. "backup=([%w_.-]+)\nbefore=(%a+)\nbefore_hash=([0-9a-f%-]+)\n"
        .. "after_hash=([0-9a-f]+)\n\n(.*)$"
    )
    if token ~= lock.owner.token or output_hash ~= lock.owner.output_hash
        or type(after_hash) ~= "string" or #after_hash ~= 64 then return nil end
    if kind ~= "absent" and kind ~= "empty" and kind ~= "generated" then return nil end
    if backup ~= (kind == "absent" and "-" or transactionSiblingName("backup", token)) then
        return nil
    end
    if kind == "generated" then
        local parsed = parseGeneratedMarker(lock.output_path, marker)
        if not parsed or parsed.output_dir ~= normalizePath(lock.output_path)
            or #before_hash ~= 64 or hash_mod.sha256(marker) ~= before_hash then return nil end
    elseif before_hash ~= "-" or marker ~= "" then
        return nil
    end
    return {
        backup_path = backup ~= "-" and path.join(dirname(lock.output_path), backup) or nil,
        before = { kind = kind, marker_hash = kind == "generated" and before_hash or nil },
        after = { kind = "generated", marker_hash = after_hash },
        marker = kind == "generated" and marker or nil,
    }
end

local function prepareOutputJournal(lock, stage_path, snapshot)
    local before_marker = ""
    if snapshot.kind == "generated" then
        before_marker = fs.readRegularFile(path.join(lock.output_path, GENERATED_MARKER_RELATIVE))
        if not before_marker or hash_mod.sha256(before_marker) ~= snapshot.marker_hash then
            return makeError("InvalidOutputError", "Output marker changed before transaction preparation", {
                path = lock.output_path,
            })
        end
    end
    local after_marker = fs.readRegularFile(path.join(stage_path, GENERATED_MARKER_RELATIVE))
    if not after_marker then
        return makeError("FilesystemError", "Cannot snapshot the completed staging marker", {
            path = stage_path,
        })
    end
    local content = table.concat({
        "luainstaller-output-transaction-v1",
        "token=" .. lock.token,
        "output=" .. lock.owner.output_hash,
        "backup=" .. (snapshot.kind == "absent" and "-" or transactionSiblingName("backup", lock.token)),
        "before=" .. snapshot.kind,
        "before_hash=" .. (snapshot.marker_hash or "-"),
        "after_hash=" .. hash_mod.sha256(after_marker),
        "", before_marker,
    }, "\n")
    if not decodeOutputJournal(content, lock) then
        return makeError("FilesystemError", "Cannot encode output recovery inventory", {path=lock.path})
    end
    local temporary, published = lock.path .. "/transaction.tmp", lock.path .. "/transaction"
    if fs.pathType(temporary) ~= "missing" or fs.pathType(published) ~= "missing" then
        return makeError("FilesystemError", "Output transaction metadata already exists", {path=lock.path})
    end
    local wrote, write_err = fs.writeFile(temporary, content)
    if not wrote or fs.readRegularFile(temporary) ~= content then
        return makeError("FilesystemError", "Cannot write output recovery inventory", {
            path=temporary, cause=write_err,
        })
    end
    lock.journal = content
    local moved, move_err = fs.rename(temporary, published)
    if not moved then
        return makeError("FilesystemError", "Cannot publish output recovery inventory", {
            path=published, cause=move_err,
        })
    end
    return nil
end

local function journalSnapshotMatches(candidate, snapshot, final_path)
    local allowed = { [".luai"] = true }
    if snapshot.kind == "generated" then
        local marker = readGeneratedMarker(candidate)
        if not marker then return false end
        for relative in pairs(marker.entries) do allowed[relative:match("^[^/]+")] = true end
    end
    return outputSnapshotMatches(candidate, allowed, snapshot, final_path)
end

recoverJournalData = function(final_path, lock, content)
    local journal = decodeOutputJournal(content, lock)
    local function failed(message, candidate)
        return false, makeError("FilesystemError", message, {
            path=final_path, lock_path=lock.path,
            backup_path=journal and journal.backup_path or nil,
            recovery_path=candidate,
        })
    end
    if not journal or fs.readRegularFile(lock.owner_path) ~= lock.owner_content then
        return failed("Output recovery ownership or inventory changed", lock.path)
    end
    local committed = journalSnapshotMatches(final_path, journal.after, final_path)
    local backup_exists = journal.backup_path and fs.pathType(journal.backup_path) ~= "missing"
    if committed then
        if backup_exists then
            local cleanup_err = removeGeneratedBackup(journal.backup_path, {}, journal.before,
                final_path, journal.marker, lock.token)
            if cleanup_err then return false, cleanup_err end
        end
    elseif fs.pathType(final_path) == "missing" and backup_exists then
        if not journalSnapshotMatches(journal.backup_path, journal.before, final_path) then
            return failed("Previous output changed before recovery", journal.backup_path)
        end
        local restored, restore_err = fs.rename(journal.backup_path, final_path)
        if not restored then
            return failed("Cannot restore previous output: " .. tostring(restore_err), journal.backup_path)
        end
    elseif backup_exists or not journalSnapshotMatches(final_path, journal.before, final_path) then
        return failed("Output no longer matches either recorded generation", final_path)
    end
    local stage = path.join(dirname(final_path), lock.owner.staging)
    local cleanup_err = removeTree(stage)
    if cleanup_err then return false, cleanup_err end
    return true, nil, committed
end

releaseRecoveryLease = function(lease, parent)
    local root = parent and (parent .. "/recovery") or lease.path
    local owner_path = root .. "/owner." .. lease.token
    if fs.readRegularFile(owner_path) ~= lease.content then return false end
    return removeFile(owner_path) and removeDirectoryOnly(root) and true or false
end

local function claimRecoveryLease(lock_path)
    local lease_path = lock_path .. "/recovery"
    if fs.pathType(lease_path) == "directory" then
        local entries = fs.listTree(lease_path)
        if not entries then return nil end
        if #entries == 0 then
            local modified = fs.modifiedAt(lease_path)
            if not modified or modified > os.time() - OUTPUT_LOCK_STALE_SECONDS
                or not removeDirectoryOnly(lease_path) then return nil end
        elseif #entries == 1 and entries[1].type == "file" then
            local token = entries[1].path:match("^owner%.([A-Za-z0-9_.-]+)$")
            local content = token and fs.readRegularFile(lease_path .. "/" .. entries[1].path)
            local owner = content and lock_owner.decode(content)
            if not owner or owner.token ~= token
                or lock_owner.isAlive(owner.pid, owner.identity) ~= false then
                return nil
            end
            local nonce = secureToken(lease_path)
            local quarantine = nonce and path.join(dirname(lock_path), transactionSiblingName("stale", nonce))
            if not quarantine or fs.pathType(quarantine) ~= "missing"
                or not fs.rename(lease_path, quarantine) then return nil end
            if fs.readRegularFile(quarantine .. "/" .. entries[1].path) ~= content then
                fs.rename(quarantine, lease_path)
                return nil
            end
            if not removeFile(quarantine .. "/" .. entries[1].path)
                or not removeDirectoryOnly(quarantine) then return nil end
        else
            return nil
        end
    end
    local token = secureToken(lease_path)
    local pid = lock_owner.currentPid()
    if not token or not pid or not fs.createDirectory(lease_path) then return nil end
    local content = lock_owner.encode({token=token, pid=pid, created=os.time(),
        identity=lock_owner.currentIdentity()})
    local owner_path = lease_path .. "/owner." .. token
    if not content or not fs.writeFile(owner_path, content)
        or fs.readRegularFile(owner_path) ~= content then
        local actual = fs.readRegularFile(owner_path)
        if content and actual and content:sub(1, #actual) == actual then removeFile(owner_path) end
        removeDirectoryOnly(lease_path)
        return nil
    end
    return {path=lease_path, token=token, content=content}
end

recoverJournalLock = function(final_path, lock_path, output_hash, observed)
    local lease = claimRecoveryLease(lock_path)
    if not lease then return false end
    local checked = readOutputLockOwner(lock_path, output_hash)
    if not checked or checked.content ~= observed.content or checked.journal ~= observed.journal then
        releaseRecoveryLease(lease)
        return false
    end
    local lock = {
        path=lock_path, output_path=final_path,
        owner=observed.owner, token=observed.owner.token,
        owner_path=observed.owner_path, owner_content=observed.content,
        journal=observed.journal,
        release_token=secureToken(lock_path .. "\0recovered"),
    }
    local called, recovered = pcall(function()
        return lock.release_token and recoverJournalData(final_path, lock, observed.journal)
    end)
    if not called or not recovered then
        releaseRecoveryLease(lease)
        return false
    end
    -- Keep the recovery lease while moving the public lock for release. The
    -- original lock name stays occupied throughout every data recovery step.
    lock.transaction_complete = true
    lock.recovery = lease
    return releaseOutputLock(lock) == nil
end

local function commitStagingDirectory(stage_path, final_path, allowed, snapshot, lock)
    local unchanged, changed_err = outputSnapshotMatches(final_path, allowed, snapshot)
    if not unchanged then
        return changed_err
    end
    local journal_err = prepareOutputJournal(lock, stage_path, snapshot)
    if journal_err then return journal_err end
    local backup_path
    if pathExists(final_path) then
        backup_path = path.join(dirname(final_path), transactionSiblingName("backup", lock.token))
        if pathExists(backup_path) then
            return makeError("FilesystemError", "Cannot allocate output backup path", {
                path = final_path,
            })
        end
        local renamed, rename_err = renamePath(final_path, backup_path)
        if not renamed then
            return makeError("FilesystemError", "Cannot preserve previous output directory", {
                path = final_path,
                backup_path = backup_path,
                output = tostring(rename_err),
            })
        end
        local moved_unchanged, moved_err = outputSnapshotMatches(
            backup_path,
            allowed,
            snapshot,
            final_path
        )
        if not moved_unchanged then
            local restored, restore_err = renamePath(backup_path, final_path)
            if moved_err and moved_err.error then
                moved_err.error.path = final_path
                moved_err.error.backup_path = backup_path
                moved_err.error.restored = restored and true or false
                moved_err.error.restore_error = restored and nil or tostring(restore_err)
            end
            return moved_err or makeError(
                "InvalidOutputError",
                "Output changed while it was being moved to a backup",
                {
                    path = final_path,
                    backup_path = backup_path,
                    restored = restored and true or false,
                    restore_error = restored and nil or tostring(restore_err),
                }
            )
        end
    end

    local committed, commit_err = renamePath(stage_path, final_path)
    if not committed then
        local restore_err
        if backup_path then
            local restored
            restored, restore_err = renamePath(backup_path, final_path)
            if restored then
                restore_err = nil
            end
        end
        return makeError("FilesystemError", "Cannot install completed output directory", {
            path = final_path,
            staging_path = stage_path,
            output = tostring(commit_err),
            restore_error = restore_err and tostring(restore_err) or nil,
        })
    end

    if backup_path then
        local still_unchanged, backup_changed_err = outputSnapshotMatches(
            backup_path,
            allowed,
            snapshot,
            final_path
        )
        if not still_unchanged then
            local staged_again, stage_restore_err = renamePath(final_path, stage_path)
            local restored, restore_err
            if staged_again then
                restored, restore_err = renamePath(backup_path, final_path)
            end
            if backup_changed_err and backup_changed_err.error then
                backup_changed_err.error.path = final_path
                backup_changed_err.error.backup_path = backup_path
                backup_changed_err.error.restored = restored and true or false
                backup_changed_err.error.committed = not staged_again
                backup_changed_err.error.restore_error = restored and nil
                    or tostring(restore_err or stage_restore_err)
            end
            return backup_changed_err or makeError(
                "InvalidOutputError",
                "Previous output changed before its backup could be removed",
                {
                    path = final_path,
                    backup_path = backup_path,
                    restored = restored and true or false,
                    committed = not staged_again,
                    restore_error = restored and nil
                        or tostring(restore_err or stage_restore_err),
                }
            )
        end
        local cleanup_err = removeGeneratedBackup(backup_path, allowed, snapshot, final_path,
            nil, lock.token)
        if cleanup_err then
            cleanup_err.error = cleanup_err.error or {}
            cleanup_err.error.path = final_path
            cleanup_err.error.backup_path = backup_path
            cleanup_err.error.committed = true
            return cleanup_err
        end
    end
    lock.transaction_complete = true
    return nil
end

local function unsafeOutputError(path)
    return makeError("InvalidOutputError", "Refusing to overwrite unsafe output directory: " .. tostring(path), {
        path = path,
    })
end

local function validateOutputLocation(path)
    local normalized = normalizePath(path)
    if normalized == "/" or normalized == "//" or normalized == "." or normalized == ""
        or normalized:match("^%a:/$") then
        return unsafeOutputError(path)
    end
    if normalized == currentDirectory() then
        return unsafeOutputError(path)
    end
    if isSymlink(normalized) then
        return unsafeOutputError(path)
    end
    if pathExists(normalized) then
        if not directoryExists(normalized) then
            return makeError("InvalidOutputError", "Output path exists and is not a directory: " .. tostring(path), {
                path = path,
            })
        end
    end
    return nil
end

validateOutputDirectory = function(path, allowed_generated_entries, declared_output_dir)
    local location_err = validateOutputLocation(path)
    if location_err then
        return location_err
    end

    local normalized = normalizePath(path)
    if pathExists(normalized) then
        local inventory, inventory_err = listTree(normalized)
        if not inventory then return inventory_err end
        if #inventory > 0 then
            local marker_ok, marker_or_err = generatedMarkerMatches(
                normalized,
                allowed_generated_entries or {},
                declared_output_dir
            )
            if not marker_ok then return marker_or_err end
        end
    end
    return nil
end

local function traceModuleMaps(trace)
    local lua_names = {}
    local native_names = {}
    local function addAlias(target, source_path, requested)
        if type(requested) ~= "string" or requested == "" then
            return
        end
        source_path = normalizePath(source_path)
        local aliases = target[source_path]
        if not aliases then
            aliases = {}
            target[source_path] = aliases
        end
        aliases[requested] = true
    end
    for _, item in ipairs(trace or {}) do
        if item.selected_path and item.requested then
            if item.classification == "lua" or item.selected_type == "lua" then
                addAlias(lua_names, item.selected_path, item.requested)
            elseif item.classification == "native" or item.selected_type == "native" then
                addAlias(native_names, item.selected_path, item.requested)
            end
        end
    end
    return lua_names, native_names
end

local function validateModuleAliasOwners(lua_names, native_names)
    local owners = {}
    local function addAliases(kind, aliases_by_source)
        local sources = {}
        for source_path in pairs(aliases_by_source) do
            sources[#sources + 1] = source_path
        end
        table.sort(sources)
        for _, source_path in ipairs(sources) do
            local aliases = {}
            for module_name, enabled in pairs(aliases_by_source[source_path]) do
                if enabled then aliases[#aliases + 1] = module_name end
            end
            table.sort(aliases)
            for _, module_name in ipairs(aliases) do
                local owner = owners[module_name]
                if owner and (owner.source ~= source_path or owner.kind ~= kind) then
                    return makeError(
                        "DuplicateModuleError",
                        "Module alias is owned by multiple sources: " .. module_name,
                        {
                            module_name = module_name,
                            first_source = owner.source,
                            first_kind = owner.kind,
                            second_source = source_path,
                            second_kind = kind,
                        }
                    )
                end
                owners[module_name] = {
                    source = source_path,
                    kind = kind,
                }
            end
        end
        return nil
    end
    return addAliases("lua", lua_names) or addAliases("native", native_names)
end

local function nativeDestinations(library, module_names, primary, target_os)
    local destinations, seen = {}, {}
    local function add(relative)
        local valid, reason = validateTargetRelative(relative, target_os)
        if not valid then
            return makeError("InvalidOptionsError", "Invalid native target path: " .. tostring(relative), {
                target_path = relative, target_os = target_os, reason = reason,
            })
        end
        if not seen[relative] then
            seen[relative] = true
            destinations[#destinations + 1] = relative
        end
    end
    local err = add(primary)
    if err then return nil, err end
    local aliases = {}
    for name in pairs(module_names or {}) do aliases[#aliases + 1] = name end
    table.sort(aliases)
    for _, name in ipairs(aliases) do
        local relative, alias_err = manifest_mod.nativeAliasPath(name, library)
        if not relative then return nil, alias_err end
        err = add(relative)
        if err then return nil, err end
    end
    return destinations
end

local function validateTargetTree(root, target_os)
    local inventory, inventory_err = listTree(root)
    if not inventory then return inventory_err end
    local owners = {}
    for _, item in ipairs(inventory) do
        local valid, reason = validateTargetRelative(item.path, target_os)
        if not valid then
            return makeError("InvalidOptionsError", "Generated target path is not portable: " .. item.path, {
                target_path = item.path,
                target_os = target_os,
                reason = reason,
            })
        end
        local key = targetKey(item.path, target_os)
        local owner = owners[key]
        if owner and owner ~= item.path then
            return makeError("DuplicateModuleError", "Generated target paths collide: "
                .. owner .. " and " .. item.path, {
                first_destination = owner,
                second_destination = item.path,
                target_os = target_os,
            })
        end
        owners[key] = item.path
    end
    return nil
end

local function bundleOnedir(opts, lifecycle)
    if type(io.popen) ~= "function" then
        return makeError("ToolchainError", "io.popen is required to build onedir bundles")
    end
    opts = opts or {}
    local manifest = opts.manifest
    local dependencies = opts.dependencies or { scripts = {}, libraries = {} }
    local entry = opts.entry
    if type(manifest) ~= "table" then
        return makeError("InvalidOptionsError", "manifest is required")
    end
    if type(entry) ~= "string" or entry == "" then
        return makeError("InvalidOptionsError", "entry is required")
    end
    local lua_version, lua_version_err = selectedLuaVersion(manifest)
    if not lua_version then
        return lua_version_err
    end
    local lua_names, native_names = traceModuleMaps(opts.trace or manifest.trace or {})
    local alias_err = validateModuleAliasOwners(lua_names, native_names)
    if alias_err then
        return alias_err
    end

    local final_out_dir = absolutePath(opts.out or defaultOut(entry))
    local location_err = validateOutputLocation(final_out_dir)
    if location_err then
        return location_err
    end

    local parent_snapshot, parent_error = fs.guardOutputParents(final_out_dir)
    if not parent_snapshot then
        return makeError("InvalidOutputError", "Output directory has an unsafe ancestor", {
            path=final_out_dir, cause=parent_error,
        })
    end

    local profile, profile_err = platform.profile({
        target_os = opts.target_os,
        target_arch = opts.target_arch,
        lua_prefix = opts.lua_prefix,
    })
    if not profile then return profile_err end
    local native_toolchain, toolchain_err = opts.native_toolchain, nil
    if not native_toolchain then native_toolchain, toolchain_err = toolchain.resolve({
        target_os = profile.target_os,
        target_arch = profile.target_arch,
        lua_prefix = profile.lua_prefix,
        lua_version = lua_version,
        lua = opts.lua,
        cc = opts.cc,
        cc_family = opts.cc_family,
        system_dlls = opts.system_dlls,
        require_static = opts.require_static,
    }) end
    -- Without native C modules nothing needs the Lua API from a DLL, so an
    -- explicit prefix that only holds a static Lua archive can still build
    -- the directory launcher (Windows otherwise insists on a Lua DLL). Other
    -- failures keep their own error; nothing is switched silently.
    local prefix_without_library = toolchain_err and toolchain_err.error
        and toolchain_err.error.message == "Lua prefix does not contain a library for the selected Lua ABI"
    if not native_toolchain and prefix_without_library and opts.static_fallback ~= false
        and not opts.require_static and #((opts.dependencies or {}).libraries or {}) == 0 then
        local static_toolchain, static_err = toolchain.resolve({
            target_os = profile.target_os,
            target_arch = profile.target_arch,
            lua_prefix = profile.lua_prefix,
            lua_version = lua_version,
            lua = opts.lua,
            cc = opts.cc,
            cc_family = opts.cc_family,
            system_dlls = opts.system_dlls,
            require_static = true,
        })
        if static_toolchain then
            native_toolchain, toolchain_err = static_toolchain, nil
        elseif toolchain_err and toolchain_err.error and static_err and static_err.error then
            local failures = toolchain_err.error.failures or {}
            failures[#failures + 1] = static_err.error
            toolchain_err.error.failures = failures
        end
    end
    if not native_toolchain then return toolchain_err end
    if manifest.windows_version and native_toolchain.compiler_family == "msvc" then
        return makeError("InvalidOptionsError", "windows_version requires native x86 MinGW",
            {option="windows_version"})
    end

    local exe_name = executableName(final_out_dir, entry, profile)
    local exe_valid, exe_reason = validateTargetRelative(exe_name, profile.target_os)
    if not exe_valid then
        return makeError("InvalidOptionsError", "Executable name is not portable for the target: " .. exe_name, {
            target_path = exe_name,
            target_os = profile.target_os,
            reason = exe_reason,
        })
    end
    if targetKey(exe_name, profile.target_os) == targetKey(".luai", profile.target_os)
        or targetKey(exe_name, profile.target_os)
            == targetKey("THIRD_PARTY_NOTICES.md", profile.target_os) then
        return makeError("InvalidOptionsError", "Executable name collides with reserved bundle metadata", {
            target_path = exe_name,
            target_os = profile.target_os,
        })
    end
    local allowed_generated_entries = {
        [".luai"] = true,
        ["THIRD_PARTY_NOTICES.md"] = true,
        [exe_name] = true,
    }
    local runtime_name = native_toolchain.runtime_name
        or (native_toolchain.runtime_path
            and basename(native_toolchain.runtime_path) or nil)
    if profile.target_os == "windows" and runtime_name then
        allowed_generated_entries[runtime_name] = true
    end
    local application = require("luainstaller.application")
    if #(manifest.shared_libraries or {}) > 0 then
        local layout_err = application.privateLayout(manifest, runtime_name, exe_name)
        if layout_err then return layout_err end
    end
    local output_err = validateOutputDirectory(final_out_dir, allowed_generated_entries)
    if output_err then
        return output_err
    end
    local output_lock, lock_err = acquireOutputLock(final_out_dir)
    if not output_lock then
        return lock_err
    end
    lifecycle.lock = output_lock
    lifecycle.output_path = final_out_dir
    output_err = validateOutputDirectory(final_out_dir, allowed_generated_entries)
    if output_err then
        return releaseOutputLock(output_lock, output_err)
    end
    local output_snapshot, snapshot_err = captureOutputSnapshot(final_out_dir)
    if not output_snapshot then
        return releaseOutputLock(output_lock, snapshot_err)
    end

    local out_dir, stage_err = createStagingDirectory(final_out_dir, output_lock)
    if not out_dir then
        return releaseOutputLock(output_lock, stage_err)
    end
    lifecycle.stage = out_dir
    local function abandon(failure)
        local cleanup_err = removeTree(out_dir)
        if cleanup_err and failure and failure.error then
            failure.error.cleanup_error = cleanup_err.error and cleanup_err.error.message or tostring(cleanup_err)
            failure.error.cleanup_path = out_dir
        end
        return releaseOutputLock(output_lock, failure or cleanup_err)
    end

    local exe_path = normalizePath(out_dir .. "/" .. exe_name)
    local luai_dir = normalizePath(out_dir .. "/.luai")
    local native_dir = normalizePath(luai_dir .. "/native")
    local build_dir = normalizePath(luai_dir .. "/build")
    local compiler_work_dir = normalizePath(build_dir .. "/tmp")
    local c_path = normalizePath(build_dir .. "/launcher.c")

    local err = ensureDirectory(native_dir)
        or ensureDirectory(build_dir)
        or ensureDirectory(compiler_work_dir)
    if err then
        return abandon(err)
    end

    local source_hashes, source_hash_err = manifestSourceHashes(manifest)
    if not source_hashes then
        return abandon(source_hash_err)
    end
    local native_destinations, native_entries, alias_entries = {}, {}, {}
    for _, entry in ipairs(manifest.modules.native or {}) do
        local source = absolutePath(entry.source_path)
        if not native_destinations[source] then
            local primary = entry.destination_path and entry.destination_path:match("^%.luai/native/(.+)$")
            local destinations, dest_err = nativeDestinations(source, native_names[source], primary, profile.target_os)
            if not destinations then return abandon(dest_err) end
            if profile.target_os ~= "windows" and native_toolchain.link_mode == "shared" and runtime_name
                and targetKey(basename(source), profile.target_os) == targetKey(runtime_name, profile.target_os) then
                return abandon(makeError("DuplicateModuleError", "Lua runtime destination collides with a native module", {
                    source_path = source, destination_path = native_dir .. "/" .. runtime_name,
                }))
            end
            native_destinations[source] = destinations
            native_entries[#native_entries + 1] = entry
            for index = 2, #destinations do
                alias_entries[#alias_entries + 1] = {
                    source_path = entry.source_path, source_id = entry.source_id,
                    destination_path = ".luai/native/" .. destinations[index], content_hash = entry.content_hash,
                }
            end
        end
    end
    local native_build = require("luainstaller.native_build")
    err = native_build.prepare(native_toolchain, manifest, out_dir, compiler_work_dir)
    if err then return abandon(err) end
    if manifest.onefile_mode == "no-extract" then
        manifest.relink, err = toolchain.relinkRecipe(native_toolchain, manifest, native_build.objects(manifest, "."))
        if err then return abandon(err) end
    end
    local generation_opts = {
        packer = opts.packer,
        application = manifest,
        entry = entry,
        dependencies = dependencies,
        module_names = lua_names,
        native_module_names = native_names,
        native_destinations = native_destinations,
        source_hashes = source_hashes,
        source_hash_algorithm = manifest.hash_algorithm,
        has_data = #(manifest.data or {}) > 0,
        native_dir = ".luai/native",
        lua_version = lua_version,
        max_source_bytes = opts.max_source_bytes,
    }
    local written, generation_err = fs.writeChunks(c_path, function(write)
        local called_generate, generated = pcall(launcher.generateSource, generation_opts, write)
        if not called_generate then error(fromThrownError(generated).error, 0) end
        if type(generated) == "string" then write(generated) end
    end, opts.max_bundle_bytes or 134217728)
    if not written then
        return abandon(type(generation_err) == "table" and fromThrownError(generation_err)
            or makeError("FilesystemError", "Cannot generate launcher source", {
                path=c_path, cause=generation_err,
            }))
    end
    for _, row in ipairs(manifest.data or {}) do
        err = copyFile(row.source_path, path.join(out_dir, row.destination_path), row.content_hash, "sha256")
        if err then return abandon(err) end
    end
    local material_records
    material_records, err = writeDistributionFiles(out_dir, profile.target_os, opts.additional_distribution_files)
    if err then
        return abandon(err)
    end
    manifest.distribution_files = material_records

    local native_owners = {}
    for _, path in ipairs(dependencies.libraries or {}) do
        local normalized = normalizePath(path)
        local canonical = normalizePath(absolutePath(path))
        local expected_hash = source_hashes[canonical]
        if expected_hash == nil then
            return abandon(makeError("InvalidManifestError", "Manifest is missing a native source hash", {
                source_path = canonical,
            }))
        end
        local destinations = native_destinations[canonical]
        if not destinations then
            return abandon(makeError("InvalidManifestError", "Manifest is missing a native destination", {
                source_path = canonical,
            }))
        end
        for _, relative in ipairs(destinations) do
            local destination = normalizePath(native_dir .. "/" .. relative)
            local destination_key = targetKey(destination, profile.target_os)
            local owner = native_owners[destination_key]
            if owner and (owner.source ~= canonical or owner.path ~= destination) then
                return abandon(makeError("DuplicateModuleError", "Duplicate native destination: " .. destination, {
                    destination_path = destination,
                    first_destination = owner.path,
                    first_source = owner.source,
                    second_source = canonical,
                    target_os = profile.target_os,
                }))
            end
            native_owners[destination_key] = {
                source = canonical,
                path = destination,
            }
            err = copyFile(
                normalized,
                destination,
                expected_hash,
                manifest.hash_algorithm
            )
            if err then
                return abandon(err)
            end
        end
    end

    for _, row in ipairs(manifest.shared_libraries or {}) do
        local dest = path.join(out_dir, row.destination_path)
        if native_owners[targetKey(dest, profile.target_os)] then
            return abandon(makeError("DuplicateModuleError", "Private library collides with " .. dest,
                {source_path=row.source_path, destination_path=row.destination_path}))
        end
        err = copyFile(row.source_path, dest, row.content_hash, "sha256")
        if err then return abandon(err) end
    end
    local bundled_libraries = {}
    -- Only the verified Lua runtime is loaded by the launcher itself.
    -- Copying a C module (even one with the needed SONAME) does not put it
    -- on another module's loader search path. Keep those dependencies in
    -- the diagnostics instead of suppressing them by basename.
    if native_toolchain.link_mode == "shared" and runtime_name then
        bundled_libraries[runtime_name] = true
    end
    local bundle_warnings, inspected_modules = {}, {}
    for _, alias_entry in ipairs(alias_entries) do
        native_entries[#native_entries + 1] = alias_entry
    end
    manifest.modules.native = native_entries
    err = application.inspectPrivate(manifest, native_toolchain, out_dir, bundle_warnings, bundled_libraries)
    if err then return abandon(err) end
    for _, module_path in ipairs(dependencies.libraries or {}) do
        local canonical = normalizePath(absolutePath(module_path))
        if not inspected_modules[canonical] then
            inspected_modules[canonical] = true
            local warning = nativeDependencyWarning(native_toolchain, canonical, bundled_libraries)
            if warning then bundle_warnings[#bundle_warnings + 1] = warning end
        end
    end

    local application_imports = manifest.windows_version and {}
    local compile_ok, compile_output, compile_cmd = toolchain.compile(
        native_toolchain,
        c_path,
        exe_path,
        { work_dir = compiler_work_dir, lua_header_dir = build_dir, rpath = profile.loader_rpath,
          objects = native_build.objects(manifest, out_dir), libraries = manifest.link_libraries,
          application = manifest, application_imports = application_imports,
          runtime_dependency = profile.target_os == "freebsd" and native_toolchain.link_mode == "shared"
            and "$ORIGIN/.luai/native/" .. runtime_name or nil }
    )
    if not compile_ok then
        return abandon(makeError("CompilationFailedError", "C launcher compilation failed", {
            command = compile_cmd,
            output = compile_output,
        }))
    end

    if application_imports and next(application_imports) then
        manifest.windows_application_imports = application_imports
        bundle_warnings[#bundle_warnings + 1] = {
            type="NativeDependencyWarning",
            message="The application already imports SetFilePointerEx before the exporter is linked",
        }
    end

    if profile.target_os ~= "windows" then
        local chmod_ok, chmod_output = process.outputCommand("chmod", { "+x", exe_path })
        if not chmod_ok then
            return abandon(makeError("FilesystemError", "Cannot mark launcher executable", {
                path = exe_path,
                output = chmod_output,
            }))
        end
    end

    if native_toolchain.link_mode == "shared" and profile.target_os == "windows" then
        local exe_dll = normalizePath(out_dir .. "/" .. runtime_name)
        err = copyFile(native_toolchain.runtime_path, exe_dll)
        if err then
            return abandon(err)
        end
        manifest.launcher.lua_runtime = {
            source_path = normalizePath(native_toolchain.runtime_path),
            source_id = normalizePath("runtime/" .. runtime_name),
            destination_path = runtime_name,
            link_mode = "shared-dll",
        }
    elseif native_toolchain.link_mode == "static" then
        manifest.launcher.lua_runtime = {
            source_path = normalizePath(native_toolchain.static_library_path),
            source_id = normalizePath("runtime/" .. basename(native_toolchain.static_library_path)),
            destination_path = nil,
            link_mode = "static",
        }
    else
        local runtime_record
        err, runtime_record = copyLuaRuntime(
            native_toolchain.runtime_path,
            native_dir,
            runtime_name
        )
        if err then
            return abandon(err)
        end
        manifest.launcher.lua_runtime = runtime_record
    end

    local runtime = manifest.launcher.lua_runtime
    if runtime.source_path then
        runtime.content_hash, err = hash_mod.sha256File(runtime.source_path)
        if not runtime.content_hash then
            return abandon(makeError("FilesystemError", "Cannot hash Lua runtime", {cause=err}))
        end
    end
    local abi_probe_c = normalizePath(build_dir .. "/lua-abi-probe.c")
    local abi_probe_exe = normalizePath(
        build_dir .. "/lua-abi-probe" .. (profile.target_os == "windows" and ".exe" or "")
    )
    err = writeFile(abi_probe_c, abiProbeSource(lua_version))
    if err then
        return abandon(err)
    end
    local abi_compile_ok, abi_compile_output, abi_compile_cmd = toolchain.compile(
        native_toolchain,
        abi_probe_c,
        abi_probe_exe,
        { work_dir = compiler_work_dir, lua_header_dir = build_dir, rpath = profile.loader_rpath }
    )
    if not abi_compile_ok then
        return abandon(makeError("ToolchainError", "Cannot compile the linked Lua runtime ABI probe", {
            command = abi_compile_cmd,
            output = abi_compile_output,
        }))
    end
    local compiler_cleanup_err = removeTree(compiler_work_dir)
    if compiler_cleanup_err then
        return abandon(makeError("FilesystemError", "Cannot remove compiler intermediates", {
            path = compiler_work_dir,
            cause = compiler_cleanup_err.error and compiler_cleanup_err.error.message
                or tostring(compiler_cleanup_err),
        }))
    end
    if profile.target_os ~= "windows" then
        local probe_mode_ok, probe_mode_output = process.outputCommand(
            "chmod", { "+x", abi_probe_exe }
        )
        if not probe_mode_ok then
            return abandon(makeError("FilesystemError", "Cannot mark the Lua ABI probe executable", {
                path = abi_probe_exe,
                output = probe_mode_output,
            }))
        end
    end
    local abi_probe_runtime
    if profile.target_os == "windows" and native_toolchain.runtime_path then
        abi_probe_runtime = normalizePath(build_dir .. "/" .. runtime_name)
        err = copyFile(native_toolchain.runtime_path, abi_probe_runtime)
        if err then return abandon(err) end
    end
    local abi_environment = {}
    if native_toolchain.link_mode == "shared"
        and profile.runtime_library_path_var then
        abi_environment[profile.runtime_library_path_var] = native_dir
    end
    local abi_ok, abi_output = process.outputCommand(
        abi_probe_exe,
        {},
        abi_environment
    )
    if not abi_ok then
        return abandon(makeError("ToolchainError", "The linked Lua runtime does not match the selected Lua ABI", {
            command = process.command(abi_probe_exe, {}),
            output = abi_output,
            expected = lua_version.version,
        }))
    end
    for _, probe_path in ipairs({abi_probe_exe, abi_probe_c, abi_probe_runtime}) do
        local remove = IS_WINDOWS and fs.removeProbeFile or removeFile
        local removed, cause, code = remove(probe_path)
        if not removed then
            return abandon(makeError("FilesystemError", "Cannot remove the completed Lua ABI probe", {
                executable = abi_probe_exe, source = abi_probe_c, runtime = abi_probe_runtime,
                path = probe_path, cause = cause, windows_error = code,
            }))
        end
    end

    err = verifyManifestSources(manifest)
    if err then
        return abandon(err)
    end
    err = writeFile(
        normalizePath(luai_dir .. "/manifest.lua"),
        serializeManifest(manifest_mod.distribution(manifest))
    )
    if err then
        return abandon(err)
    end
    err = validateTargetTree(out_dir, profile.target_os)
    if err then
        return abandon(err)
    end
    local inventory, inventory_error = fs.listTree(out_dir)
    if not inventory then
        return abandon(makeError("FilesystemError", "Cannot measure staged bundle", {cause=inventory_error}))
    end
    local staged_bytes, byte_limit = 0, opts.max_bundle_bytes or 134217728
    for _, item in ipairs(inventory) do
        if item.type == "file" then
            local size, size_error = fs.fileSize(path.join(out_dir, item.path))
            if not size then
                return abandon(makeError("FilesystemError", "Cannot measure staged file", {
                    path=item.path, cause=size_error,
                }))
            end
            staged_bytes = staged_bytes + size
            if staged_bytes > byte_limit then
                return abandon(result.resourceLimit("bundle-bytes", byte_limit, out_dir, staged_bytes))
            end
        end
    end
    err = writeGeneratedMarker(out_dir, final_out_dir)
    if err then
        return abandon(err)
    end

    local parents_ok, parents_error = fs.guardOutputParents(final_out_dir, parent_snapshot)
    if not parents_ok then
        return abandon(makeError("InvalidOutputError", "Output ancestor changed before publication", {
            path=final_out_dir, cause=parents_error,
        }))
    end
    if opts.before_publish then
        local verified = opts.before_publish()
        if not verified.ok then return abandon(verified) end
    end
    err = commitStagingDirectory(out_dir, final_out_dir, allowed_generated_entries, output_snapshot, output_lock)
    if err then
        if not err.error or err.error.committed ~= true then
            return abandon(err)
        end
        lifecycle.stage = nil
        lifecycle.committed = true
        return releaseOutputLock(output_lock, err)
    end
    lifecycle.stage = nil
    lifecycle.committed = true

    local success = {
        ok = true,
        action = "bundle",
        mode = "onedir",
        entry = entry,
        out = final_out_dir,
        executable = normalizePath(final_out_dir .. "/" .. exe_name),
        manifest = manifest,
        warnings = bundle_warnings,
        toolchain = {
            source = native_toolchain.discovery_source,
            lua_header = "lua_min.h",
            library_path = native_toolchain.library_path or native_toolchain.runtime_path,
            link_mode = native_toolchain.link_mode,
        },
    }
    local release_err = releaseOutputLock(output_lock)
    if release_err then
        release_err.error.committed = true
        return release_err
    end
    return success
end

function M.recoverOutput(opts)
    local final_path = absolutePath(opts.out or defaultOut(opts.entry))
    local location_err = validateOutputLocation(final_path)
    if location_err then return location_err end
    local lock_id = hash_mod.sha256(normalizePath(final_path))
    local lock_path = path.join(dirname(final_path), transactionSiblingName("lock", lock_id))
    if fs.pathType(lock_path) == "missing" then return {ok=true} end
    local parents_ok, parents_error = fs.guardOutputParents(final_path)
    if not parents_ok then
        return makeError("InvalidOutputError", "Cannot recover output through an unsafe ancestor", {
            path=final_path, cause=parents_error,
        })
    end
    local called, recovered = pcall(recoverStaleOutputLock, final_path, lock_path, lock_id)
    if called and recovered then return {ok=true} end
    return makeError("FilesystemError", "Output has an active or unrecoverable build transaction", {
        path=final_path, lock_path=lock_path,
        cause=not called and tostring(recovered) or nil,
        recovery_required=true,
    })
end

function M.bundleOnedir(opts)
    local lifecycle = {}
    local called, value = xpcall(function()
        return bundleOnedir(opts, lifecycle)
    end, function(failure)
        return failure
    end)
    if called then return value end

    local cause = type(value) == "table" and value.message or tostring(value)
    local lowered_cause = tostring(cause or ""):lower()
    local interrupted = lowered_cause == "interrupted"
        or lowered_cause:find("interrupted!", 1, true) ~= nil
    local failure = makeError(
        interrupted and "InterruptedError" or "BuildFailedError",
        interrupted and "Build interrupted" or "Build transaction was interrupted",
        {
        cause = tostring(cause or "unknown failure"),
        output_path = lifecycle.output_path,
        committed = lifecycle.committed and true or nil,
        }
    )
    if lifecycle.stage then
        local stage_cleanup_err = removeTree(lifecycle.stage)
        if stage_cleanup_err then
            failure.error.cleanup_error = stage_cleanup_err.error
                and stage_cleanup_err.error.message or tostring(stage_cleanup_err)
            failure.error.cleanup_path = lifecycle.stage
        end
    end
    if lifecycle.lock then
        failure = releaseOutputLock(lifecycle.lock, failure)
    end
    return failure
end

return M
