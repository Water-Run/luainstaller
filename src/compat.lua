--[[
Compatibility diagnostics for luainstaller bundle planning.

Author:
    WaterRun
File:
    compat.lua
Date:
    2026-06-22
Updated:
    2026-12-12
]]

local platform = require("luainstaller.platform")
local lua_abi = require("luainstaller.lua_abi")

local M = {}
local UINT32 = 4294967296
local UINT32_MAX = UINT32 - 1

local function uint32(value)
    value = tonumber(value) or 0
    value = value % UINT32
    if value < 0 then
        value = value + UINT32
    end
    return value
end

M.uint32 = uint32

local runtime_identity = lua_abi.info()
local jit_bits = runtime_identity.supported and runtime_identity.kind == "luajit" and require("bit") or nil
local NIBBLE_BITS = { band = {}, bor = {}, bxor = {} }
local BYTE_BITS = { band = {}, bor = {}, bxor = {} }
local function initializePortableBits()
    for left = 0, 15 do
        for right = 0, 15 do
            local left_value = left
            local right_value = right
            local values = { band = 0, bor = 0, bxor = 0 }
            local place = 1
            for _ = 1, 4 do
                local left_bit = left_value % 2
                local right_bit = right_value % 2
                if left_bit == 1 and right_bit == 1 then
                    values.band = values.band + place
                end
                if left_bit == 1 or right_bit == 1 then
                    values.bor = values.bor + place
                end
                if left_bit ~= right_bit then
                    values.bxor = values.bxor + place
                end
                left_value = (left_value - left_bit) / 2
                right_value = (right_value - right_bit) / 2
                place = place * 2
            end
            local index = left * 16 + right + 1
            NIBBLE_BITS.band[index] = values.band
            NIBBLE_BITS.bor[index] = values.bor
            NIBBLE_BITS.bxor[index] = values.bxor
        end
    end

    local operations = { "band", "bor", "bxor" }
    for left = 0, 255 do
        for right = 0, 255 do
            local low_index = (left % 16) * 16 + (right % 16) + 1
            local high_index = math.floor(left / 16) * 16 + math.floor(right / 16) + 1
            local index = left * 256 + right + 1
            for _, operation in ipairs(operations) do
                BYTE_BITS[operation][index] = NIBBLE_BITS[operation][low_index]
                    + NIBBLE_BITS[operation][high_index] * 16
            end
        end
    end
end

if not jit_bits and (_VERSION == "Lua 5.1"
    or (_VERSION == "Lua 5.2" and type(bit32) ~= "table")) then
    initializePortableBits()
end

local function arithmeticBitOp(left, right, operation)
    left = uint32(left)
    right = uint32(right)
    local result = 0
    local bit_value = 1
    local lookup = BYTE_BITS[operation]
    for _ = 1, 4 do
        local left_byte = left % 256
        local right_byte = right % 256
        result = result + lookup[left_byte * 256 + right_byte + 1] * bit_value
        left = (left - left_byte) / 256
        right = (right - right_byte) / 256
        bit_value = bit_value * 256
    end
    return result
end

local native_bits = jit_bits
if not native_bits and _VERSION ~= "Lua 5.1" and _VERSION ~= "Lua 5.2" then
    local loader = loadstring or load
    local chunk = loader([[
return {
    band = function(a, b) return (a & b) & 0xffffffff end,
    bor = function(a, b) return (a | b) & 0xffffffff end,
    bxor = function(a, b) return (a ~ b) & 0xffffffff end,
    bnot = function(a) return (~a) & 0xffffffff end,
    lshift = function(a, n) return (a << n) & 0xffffffff end,
    rshift = function(a, n) return (a & 0xffffffff) >> n end,
}
]], "@luainstaller-native-bits")
    if chunk then
        native_bits = chunk()
    end
elseif type(bit32) == "table" then
    native_bits = bit32
end

local function foldBitOperation(name, first, second, ...)
    local operation = native_bits and native_bits[name]
    local result
    if operation then
        result = operation(first, second)
    else
        result = arithmeticBitOp(first, second, name)
    end
    for index = 1, select("#", ...) do
        local value = select(index, ...)
        if operation then
            result = operation(result, value)
        else
            result = arithmeticBitOp(result, value, name)
        end
    end
    return uint32(result)
end

function M.band(first, second, ...)
    return foldBitOperation("band", first, second, ...)
end

function M.bor(first, second, ...)
    return foldBitOperation("bor", first, second, ...)
end

function M.bxor(first, second, ...)
    return foldBitOperation("bxor", first, second, ...)
end

function M.bnot(value)
    if native_bits and native_bits.bnot then
        return uint32(native_bits.bnot(value))
    end
    return UINT32_MAX - uint32(value)
end

function M.lshift(value, count)
    count = tonumber(count) or 0
    if count < 0 then return M.rshift(value, -count) end
    if count >= 32 then return 0 end
    if native_bits and native_bits.lshift then
        return uint32(native_bits.lshift(value, count))
    end
    return uint32(uint32(value) * 2 ^ count)
end

function M.rshift(value, count)
    count = tonumber(count) or 0
    if count < 0 then return M.lshift(value, -count) end
    if count >= 32 then return 0 end
    if native_bits and native_bits.rshift then
        return uint32(native_bits.rshift(value, count))
    end
    return math.floor(uint32(value) / 2 ^ count)
end

function M.rrotate(value, count)
    count = (tonumber(count) or 0) % 32
    if count == 0 then return uint32(value) end
    return M.bor(M.rshift(value, count), M.lshift(value, 32 - count))
end

function M.packU32BE(value)
    value = uint32(value)
    return string.char(
        math.floor(value / 0x1000000) % 0x100,
        math.floor(value / 0x10000) % 0x100,
        math.floor(value / 0x100) % 0x100,
        value % 0x100
    )
end

function M.loadText(source, chunk_name, environment)
    if type(source) ~= "string" then
        return nil, "source must be a string"
    end
    if source:byte(1) == 27 then
        return nil, "binary chunks are not accepted"
    end
    if _VERSION == "Lua 5.1" then
        local loader, err = loadstring(source, chunk_name)
        if loader and environment then
            setfenv(loader, environment)
        end
        return loader, err
    end
    if environment == nil then
        return load(source, chunk_name, "t")
    end
    return load(source, chunk_name, "t", environment)
end

M.unpack = table.unpack or unpack

function M.pack(...)
    return { n = select("#", ...), ... }
end

function M.searchpath(name, search_path, separator, replacement)
    if package.searchpath then
        return package.searchpath(name, search_path, separator, replacement)
    end
    separator = separator or "."
    replacement = replacement or package.config:sub(1, 1)
    local escaped_separator = separator:gsub("([^%w])", "%%%1")
    local module_path = tostring(name):gsub(escaped_separator, replacement)
    local errors = {}
    for template in tostring(search_path or ""):gmatch("[^;]+") do
        local candidate = template:gsub("%?", module_path)
        local handle = io.open(candidate, "rb")
        if handle then
            handle:close()
            return candidate
        end
        errors[#errors + 1] = "\n\tno file '" .. candidate .. "'"
    end
    return nil, table.concat(errors)
end

function M.luaVersion()
    return lua_abi.info()
end

local function modeName(opts)
    return opts and opts.mode or "onedir"
end

local function countLibraries(dependencies)
    return #(dependencies and dependencies.libraries or {})
end

function M.diagnose(opts)
    opts = opts or {}
    local host = platform.detectHost()
    local profile, profile_err = platform.profile({
        target_os = opts.target_os,
        target_arch = opts.target_arch,
        lua_prefix = opts.lua_prefix,
    })
    if not profile then
        return profile_err
    end
    local lua = M.luaVersion()
    local library_count = countLibraries(opts.dependencies)
    local notes = {
        "does not claim universal cross-platform output",
        "requires same OS, same architecture, same ABI, and same Lua ABI",
        "runtime require discovery only covers build-time executed code paths",
    }
    local warnings = {}

    local dependencies = opts.dependencies or {}
    if #(dependencies.data or {}) > 0 then
        notes[#notes + 1] = "Bundled data needs a directory or an extracting single file"
    end
    if #(dependencies.static_modules or {}) > 0 then
        notes[#notes + 1] = "Static modules need a matching archive or C source and Lua headers"
    end
    if #(dependencies.shared_libraries or {}) > 0 then
        notes[#notes + 1] = "Test private library dependencies on a clean target"
    end
    if library_count > 0 then
        warnings[#warnings + 1] = "native Lua C modules may require external shared libraries that are not automatically closed over"
    end

    if profile.target_os == "windows" then
        notes[#notes + 1] = "Windows needs a matching compiler, runtime and resource compiler for .rc inputs"
    elseif profile.target_os == "macos" then
        notes[#notes + 1] = "macOS prefers static Lua and can use a matching dylib when verified"
    elseif profile.target_os == "android" then
        notes[#notes + 1] = "Android/Termux uses its app-private prefix and native Bionic ABI"
    elseif profile.target_os == "freebsd" then
        notes[#notes + 1] = "FreeBSD uses sysctl/PATH executable discovery and libc dlopen"
    else
        notes[#notes + 1] = "POSIX bundles select shared or static Lua through compile-and-run capability probes"
    end

    return {
        summary = "same OS, same architecture, same ABI, same Lua ABI",
        host = host,
        target = {
            os = profile.target_os,
            arch = profile.target_arch,
            executable_suffix = profile.executable_suffix,
            launcher_profile = profile.launcher_profile,
            supported_link_modes = profile.supported_link_modes,
        },
        lua = lua,
        mode = modeName(opts),
        native_library_count = library_count,
        notes = notes,
        warnings = warnings,
    }
end

return M
