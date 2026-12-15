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
    2026-12-15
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
        -- x32 objects are 32-bit ELF with the x86_64 machine; leave them unclassified.
        if machine == 62 and data:byte(5) == 1 then return nil, "elf" end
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

local function longName(table_data, offset)
    if not table_data or offset < 0 or offset >= #table_data then return nil end
    -- GNU ends names with "/\n", MSVC with a NUL byte.
    local finish = offset + 1
    while finish <= #table_data do
        local byte = table_data:byte(finish)
        if byte == 47 or byte == 10 or byte == 0 then break end
        finish = finish + 1
    end
    return table_data:sub(offset + 1, finish - 1)
end

-- True when a COFF object has an .idata$ section (GNU dlltool import members).
local function hasImportSection(path, object_offset, object)
    local sections, optional_size = u16le(object, 2), u16le(object, 16)
    if not sections or sections == 0 or sections > 96 or not optional_size then return false end
    local table_offset = 20 + optional_size
    local data = fs.readRange(path, object_offset + table_offset, math.min(sections, 32) * 40)
    if not data then return false end
    for index = 0, math.floor(#data / 40) - 1 do
        if data:sub(index * 40 + 1, index * 40 + 7) == ".idata$" then return true end
    end
    return false
end

-- Inspect an ar archive. Returns { arch = string|nil, kind = "coff"|"import"|
-- "elf"|"unknown", member = name } or nil plus an error message. An archive is
-- an import library when any member is a short import record, is named after
-- a DLL (MSVC), or holds an .idata$ section (GNU dlltool); MSVC import
-- libraries start with ordinary COFF members, so every member is checked.
function M.archiveMachine(path)
    local is_archive, err = M.isArchive(path)
    if is_archive == nil then return nil, err end
    if not is_archive then return nil, "not an ar archive" end
    local offset = #AR_MAGIC
    local first, long_names
    for _ = 1, MAX_ARCHIVE_MEMBERS do
        local header, read_err = fs.readRange(path, offset, AR_HEADER_SIZE)
        if not header then return nil, read_err end
        if #header == 0 then break end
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
        elseif name == "//" then
            long_names = fs.readRange(path, data_offset, math.min(size, 1048576))
        elseif name:match("^/%d+$") then
            name = longName(long_names, tonumber(name:sub(2))) or name
        end
        if not SPECIAL_MEMBERS[name] then
            local member_name = name:gsub("/$", "")
            local object = fs.readRange(path, object_offset, 64)
            local arch, kind = nil, "unknown"
            if object and #object >= 20 then arch, kind = M.objectMachine(object) end
            if kind ~= "unknown" and not first then
                first = { arch = arch, kind = kind, member = name }
            end
            if kind == "import" or member_name:lower():match("%.dll$")
                or (kind == "coff" and hasImportSection(path, object_offset, object)) then
                return { arch = arch or (first and first.arch), kind = "import", member = name }
            end
        end
        offset = data_offset + size
        if offset % 2 == 1 then offset = offset + 1 end
    end
    return first or { kind = "unknown" }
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

-- Return the resource directory bytes only when they occupy a complete
-- mapped PE32 section. The unlinked object is always the authority.
local function resourceDirectory(image)
    if type(image) ~= "string" or #image < 64 or image:sub(1, 2) ~= "MZ" then return end
    local pe = u32le(image, 60)
    if pe < 64 or pe + 144 > #image or image:sub(pe + 1, pe + 4) ~= "PE\0\0"
        or u16le(image, pe + 4) ~= 332 or u16le(image, pe + 24) ~= 267 then return end
    local count, optional = u16le(image, pe + 6), u16le(image, pe + 20)
    if optional < 120 or count > 96 or u32le(image, pe + 116) < 3 then return end
    local rva, size = u32le(image, pe + 136), u32le(image, pe + 140)
    local first = pe + 24 + optional
    if first + count * 40 > #image or rva == 0 or rva + size > u32le(image, pe + 80) then return end
    for section = first, first + (count - 1) * 40, 40 do
        if u32le(image, section + 12) == rva and image:sub(section + 1, section + 8) == ".rsrc\0\0\0" then
            local offset = u32le(image, section + 20)
            if size <= u32le(image, section + 16) and size <= u32le(image, section + 8)
                and offset >= first + count * 40 and offset + size <= #image then
                return image:sub(offset + 1, offset + size), rva
            end
        end
    end
end

-- Prove that no changes except the declared i386 DIR32NB additions are
-- needed. Unknown layouts and link-time transformations use full storage.
function M.resourceSpan(object, image)
    local header = 60
    if #object < header or u16le(object, 0) ~= 332 or u16le(object, 2) ~= 1
        or u16le(object, 16) ~= 0 or object:sub(21, 28) ~= ".rsrc\0\0\0"
        or u32le(object, 40) ~= header then return nil, "unsupported-coff" end
    local length, reloc, count = u32le(object, 36), u32le(object, 44), u16le(object, 52)
    if length < 4 or reloc ~= header + length or count == 65535
        or reloc + count * 10 > #object then return nil, "invalid-relocation-table" end
    local linked, rva = resourceDirectory(image)
    if not linked or #linked < length then return nil, "unsupported-pe-resources" end
    local next_byte = 0
    for i = 0, count - 1 do
        local entry = reloc + 10 * i
        local pos = u32le(object, entry)
        if pos < next_byte or pos + 4 > length or u16le(object, entry + 8) ~= 7
            or u32le(object, entry + 4) ~= 0 then return nil, "unsupported-relocation" end
        if object:sub(header + next_byte + 1, header + pos) ~= linked:sub(next_byte + 1, pos)
            or u32le(object, header + pos) + rva ~= u32le(linked, pos) then
            return nil, "resource-bytes-differ"
        end
        next_byte = pos + 4
    end
    if object:sub(header + next_byte + 1, reloc) ~= linked:sub(next_byte + 1, length) then
        return nil, "resource-bytes-differ"
    end
    return {offset=header, length=length, method="resource"}
end

return M
