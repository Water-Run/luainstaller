--[[
Read the architecture of executables, objects and static archives.
Covers ar archives with COFF or ELF members, PE images and ELF files, by
reading small byte ranges, so large libraries are never loaded whole.

Author:
    WaterRun
File:
    binary_info.lua
Date:
    2026-12-09
Updated:
    2026-12-09
]]

local fs = require("luainstaller.fs")

local M = {}

local AR_MAGIC = "!<arch>\n"
local AR_HEADER_SIZE = 60
local MAX_ARCHIVE_MEMBERS = 4096

-- IMAGE_FILE_MACHINE_* values.
local COFF_MACHINES = {
    [0x014c] = "x86",
    [0x8664] = "x86_64",
    [0x01c0] = "arm",
    [0x01c2] = "arm",
    [0x01c4] = "arm",
    [0xaa64] = "arm64",
}

-- ELF e_machine values.
local ELF_MACHINES = {
    [3] = "x86",
    [62] = "x86_64",
    [40] = "arm",
    [183] = "arm64",
    [243] = "riscv64",
    [21] = "powerpc64",
}

-- ar members that hold symbol tables or long names rather than objects.
local SPECIAL_MEMBERS = {
    ["/"] = true,
    ["//"] = true,
    ["/SYM64/"] = true,
    ["/<ECSYMBOLS>/"] = true,
    ["__.SYMDEF"] = true,
    ["__.SYMDEF SORTED"] = true,
}

local function u16le(data, offset)
    local a, b = data:byte(offset + 1, offset + 2)
    if not b then return nil end
    return a + b * 256
end

local function u16(data, offset, big_endian)
    local a, b = data:byte(offset + 1, offset + 2)
    if not b then return nil end
    if big_endian then return a * 256 + b end
    return a + b * 256
end

local function u32le(data, offset)
    local a, b, c, d = data:byte(offset + 1, offset + 4)
    if not d then return nil end
    return a + b * 256 + c * 65536 + d * 16777216
end

-- Classify the first bytes of an object file.
-- Returns architecture (or nil), kind ("coff", "import", "elf", "unknown").
function M.objectMachine(data)
    if type(data) ~= "string" or #data < 20 then return nil, "unknown" end
    if data:sub(1, 4) == "\127ELF" then
        local big_endian = data:byte(6) == 2
        local machine = u16(data, 18, big_endian)
        local arch = ELF_MACHINES[machine]
        if arch == "powerpc64" and not big_endian then arch = "powerpc64le" end
        return arch, "elf"
    end
    local sig1, sig2 = u16le(data, 0), u16le(data, 2)
    if sig1 == 0 and sig2 == 0xFFFF then
        -- Short import members (version 0) and big-object COFF (version >= 1)
        -- share this header; both store the machine at offset 6.
        local version, machine = u16le(data, 4), u16le(data, 6)
        return COFF_MACHINES[machine], version == 0 and "import" or "coff"
    end
    local machine = u16le(data, 0)
    if COFF_MACHINES[machine] then return COFF_MACHINES[machine], "coff" end
    return nil, "unknown"
end

-- True when the file starts with the ar magic. Reads only eight bytes.
function M.isArchive(path)
    local head, err = fs.readRange(path, 0, #AR_MAGIC)
    if not head then return nil, err end
    return head == AR_MAGIC
end

-- Inspect the first object member of an ar archive.
-- Returns a table { arch = string|nil, kind = "coff"|"import"|"elf"|"unknown",
-- member = name } or nil plus an error message.
function M.archiveMachine(path)
    local is_archive, err = M.isArchive(path)
    if is_archive == nil then return nil, err end
    if not is_archive then return nil, "not an ar archive" end
    local offset = #AR_MAGIC
    for _ = 1, MAX_ARCHIVE_MEMBERS do
        local header, read_err = fs.readRange(path, offset, AR_HEADER_SIZE)
        if not header then return nil, read_err end
        if #header == 0 then return { kind = "unknown" } end
        if #header < AR_HEADER_SIZE or header:sub(59, 60) ~= "`\n" then
            return nil, "malformed ar member header at offset " .. offset
        end
        local name = header:sub(1, 16):gsub("%s+$", "")
        local size = tonumber((header:sub(49, 58):gsub("%s+$", "")))
        if not size or size < 0 then
            return nil, "malformed ar member size at offset " .. offset
        end
        local data_offset = offset + AR_HEADER_SIZE
        local bsd_name_length = name:match("^#1/(%d+)$")
        local object_offset = data_offset + (tonumber(bsd_name_length) or 0)
        if bsd_name_length then
            name = fs.readRange(path, data_offset, tonumber(bsd_name_length)) or ""
            while name:sub(-1) == "\0" do name = name:sub(1, -2) end
        end
        if not SPECIAL_MEMBERS[name] then
            local object = fs.readRange(path, object_offset, 64)
            if object and #object >= 20 then
                local arch, kind = M.objectMachine(object)
                if kind ~= "unknown" then
                    return { arch = arch, kind = kind, member = name }
                end
            end
        end
        offset = data_offset + size
        if offset % 2 == 1 then offset = offset + 1 end
    end
    return { kind = "unknown" }
end

-- Architecture of a PE image (exe or dll). Returns arch or nil plus a message.
function M.peMachine(path)
    local dos, err = fs.readRange(path, 0, 64)
    if not dos then return nil, err end
    if #dos < 64 or dos:sub(1, 2) ~= "MZ" then return nil, "not a PE image" end
    local pe_offset = u32le(dos, 0x3c)
    if not pe_offset or pe_offset > 0x10000000 then return nil, "not a PE image" end
    local header = fs.readRange(path, pe_offset, 6)
    if not header or header:sub(1, 4) ~= "PE\0\0" then return nil, "not a PE image" end
    local machine = u16le(header, 4)
    if not COFF_MACHINES[machine] then
        return nil, string.format("unknown PE machine 0x%04x", machine or 0)
    end
    return COFF_MACHINES[machine]
end

-- Architecture of an ELF file. Returns arch or nil plus a message.
function M.elfMachine(path)
    local header, err = fs.readRange(path, 0, 20)
    if not header then return nil, err end
    if #header < 20 or header:sub(1, 4) ~= "\127ELF" then return nil, "not an ELF file" end
    local arch = M.objectMachine(header)
    if not arch then return nil, "unknown ELF machine" end
    return arch
end

-- Architecture of an executable in the host's native format.
function M.executableMachine(path)
    local head = fs.readRange(path, 0, 4)
    if head and head:sub(1, 2) == "MZ" then return M.peMachine(path) end
    if head and head == "\127ELF" then return M.elfMachine(path) end
    return nil, "unrecognized executable format"
end

return M
