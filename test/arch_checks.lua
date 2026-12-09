--[[
Architecture checks read small ranges of archives, objects and executables.

Author:
    WaterRun
File:
    arch_checks.lua
Date:
    2026-12-09
Updated:
    2026-12-09
]]

local harness = dofile("test/support/harness.lua")
harness.install_loader()
local fs = require("luainstaller.fs")
local path = require("luainstaller.path")
local binary_info = require("luainstaller.binary_info")

local root = assert(fs.makePrivateDirectory("arch-checks"))

local function little(value, size)
    local bytes = {}
    for _ = 1, size do
        bytes[#bytes + 1] = string.char(value % 256)
        value = math.floor(value / 256)
    end
    return table.concat(bytes)
end

local function write(name, content)
    local filename = path.join(root, name)
    assert(fs.writeFile(filename, content))
    return filename
end

local function pad(text, width)
    return text .. string.rep(" ", width - #text)
end

local function member(name, data)
    local header = pad(name, 16) .. pad("0", 12) .. pad("0", 6) .. pad("0", 6)
        .. pad("644", 8) .. pad(tostring(#data), 10) .. "`\n"
    assert(#header == 60)
    local body = header .. data
    if #data % 2 == 1 then body = body .. "\n" end
    return body
end

local function coff_object(machine)
    return little(machine, 2) .. string.rep("\0", 62)
end

local function import_object(machine)
    return little(0, 2) .. little(0xFFFF, 2) .. little(0, 2) .. little(machine, 2) .. string.rep("\0", 56)
end

local function elf_object(machine)
    return "\127ELF\2\1\1" .. string.rep("\0", 9) .. little(1, 2) .. little(machine, 2) .. string.rep("\0", 44)
end

-- readRange returns exact slices and short reads at the end of a file.
local ranged = write("range.bin", "0123456789")
assert(fs.readRange(ranged, 0, 4) == "0123")
assert(fs.readRange(ranged, 7, 10) == "789")
assert(fs.readRange(ranged, 20, 4) == "")
assert(fs.readRange(ranged, 0, 0) == "")
assert(fs.readRange(ranged, -1, 4) == nil)
assert(fs.readRange(ranged, 0, 16777217) == nil)

-- The archive magic check reads only the first bytes, not the whole library.
local symbol_table = string.rep("S", 70000)
local x86_archive = write("x86.a", "!<arch>\n" .. member("/", symbol_table)
    .. member("//", "long names\n") .. member("lapi.o/", coff_object(0x014c)))
local saved_read_file = fs.readFile
fs.readFile = function() error("archive checks must not read whole files") end
assert(binary_info.isArchive(x86_archive) == true)
local info = assert(binary_info.archiveMachine(x86_archive))
fs.readFile = saved_read_file
assert(info.arch == "x86" and info.kind == "coff" and info.member == "lapi.o/", info.member)

local x64_archive = write("x64.lib", "!<arch>\n" .. member("lapi.obj/", coff_object(0x8664)))
assert(binary_info.archiveMachine(x64_archive).arch == "x86_64")

local import_library = write("lua55.lib", "!<arch>\n" .. member("/", "x") .. member("lua55.dll/", import_object(0x8664)))
local import_info = binary_info.archiveMachine(import_library)
assert(import_info.kind == "import" and import_info.arch == "x86_64")

-- MSVC import libraries start with ordinary COFF members named after the DLL.
local msvc_import = write("msvc-import.lib", "!<arch>\n" .. member("/", "x") .. member("//", "x")
    .. member("lua54.dll/", coff_object(0x014c)) .. member("lua54.dll/", import_object(0x014c)))
local msvc_info = binary_info.archiveMachine(msvc_import)
assert(msvc_info.kind == "import" and msvc_info.arch == "x86", msvc_info.kind)
-- Long DLL names live in the "//" member and are referenced as "/offset".
local long_import = write("long-import.lib", "!<arch>\n" .. member("//", "some_rather_long_name.dll/\n")
    .. member("/0", coff_object(0x8664)))
assert(binary_info.archiveMachine(long_import).kind == "import")
-- GNU dlltool import libraries hold ordinary COFF members with .idata$ sections.
local function coff_with_section(machine, section)
    return little(machine, 2) .. little(1, 2) .. string.rep("\0", 12) .. little(0, 2) .. little(0, 2)
        .. section .. string.rep("\0", 8 - #section) .. string.rep("\0", 32)
end
local gnu_import = write("libgdi32.a", "!<arch>\n" .. member("/", "x")
    .. member("d000001.o/", coff_with_section(0x8664, ".idata$7")))
assert(binary_info.archiveMachine(gnu_import).kind == "import")
local plain_static = write("libplain.a", "!<arch>\n" .. member("lapi.o/", coff_with_section(0x8664, ".text"))
    .. member("lcode.o/", coff_with_section(0x8664, ".rdata")))
local plain_info = binary_info.archiveMachine(plain_static)
assert(plain_info.kind == "coff" and plain_info.member == "lapi.o/", plain_info.kind)

local elf_archive = write("liblua.a", "!<arch>\n" .. member("lapi.o/", elf_object(62)))
local elf_info = binary_info.archiveMachine(elf_archive)
assert(elf_info.kind == "elf" and elf_info.arch == "x86_64")

local bsd_archive = write("libbsd.a", "!<arch>\n" .. member("#1/20", "__.SYMDEF SORTED\0\0\0\0")
    .. member("#1/8", "lapi.o\0\0" .. elf_object(183)))
assert(binary_info.archiveMachine(bsd_archive).arch == "arm64")

local not_archive = write("plain.txt", "hello")
assert(binary_info.isArchive(not_archive) == false)
assert(binary_info.archiveMachine(not_archive) == nil)
local broken = write("broken.a", "!<arch>\n" .. string.rep("x", 70))
local broken_info, broken_err = binary_info.archiveMachine(broken)
assert(broken_info == nil and broken_err:find("malformed", 1, true), broken_err)

-- Static Lua archives must be real archives for the target architecture.
local toolchain = require("luainstaller.toolchain")
local x86_config = { profile = { target_arch = "x86" } }
assert(toolchain.verifyStaticArchive(x86_config, { library_path = x86_archive }) == true)
local _, mismatch = toolchain.verifyStaticArchive(x86_config, { library_path = x64_archive })
assert(mismatch.error.type == "ToolchainError", mismatch.error.type)
assert(mismatch.error.library_arch == "x86_64" and mismatch.error.target_arch == "x86")
assert(mismatch.error.message:find("x86_64 code but the target is x86", 1, true), mismatch.error.message)
local _, imported = toolchain.verifyStaticArchive({ profile = { target_arch = "x86_64" } },
    { library_path = import_library })
assert(imported.error.message:find("import library", 1, true), imported.error.message)
local _, plain = toolchain.verifyStaticArchive(x86_config, { library_path = not_archive })
assert(plain.error.message == "A complete static Lua archive is required")
local _, missing = toolchain.verifyStaticArchive(x86_config, { library_path = path.join(root, "missing.a") })
assert(missing.error.cause == "path is not a regular file")

-- PE and ELF executables.
local function pe_image(machine)
    local bytes = "MZ" .. string.rep("\0", 58) .. little(64, 4) .. "PE\0\0" .. little(machine, 2) .. string.rep("\0", 64)
    return bytes
end
assert(binary_info.peMachine(write("x86.exe", pe_image(0x014c))) == "x86")
assert(binary_info.executableMachine(write("x64.exe", pe_image(0x8664))) == "x86_64")
assert(binary_info.executableMachine(write("arm64.exe", pe_image(0xaa64))) == "arm64")
local unknown_pe, unknown_err = binary_info.peMachine(write("odd.exe", pe_image(0x1234)))
assert(unknown_pe == nil and unknown_err:find("0x1234", 1, true), unknown_err)
assert(binary_info.elfMachine(write("prog", elf_object(3))) == "x86")
assert(binary_info.executableMachine(not_archive) == nil)

-- The Windows helper loader explains architecture mismatches. The function
-- only reads the DLL header, so synthetic images cover it on every host.
local windows_host = dofile("src/windows_host.lua")
local x86_dll = write("x86-host.dll", pe_image(0x014c))
local message, details = windows_host.describeLoadFailure(x86_dll, "%1 is not a valid Win32 application.",
    "open", "gcc.exe (LUAI_CC)", "x86_64")
assert(message:find("builds x86 code, but the Lua interpreter running luainstaller is x86_64", 1, true), message)
assert(message:find("LUAI_HOST_CC", 1, true), message)
assert(details.step == "load" and details.reason == "architecture-mismatch")
assert(details.compiler_arch == "x86" and details.interpreter_arch == "x86_64")
assert(details.path == x86_dll and details.compiler == "gcc.exe (LUAI_CC)")
local same_message, same_details = windows_host.describeLoadFailure(x86_dll, "missing dependency", "open",
    "gcc.exe (LUAI_CC)", "x86")
assert(same_message == "Cannot load luainstaller's native Windows helper", same_message)
assert(same_details.cause == "missing dependency" and same_details.reason == "open")
local _, unreadable = windows_host.describeLoadFailure(path.join(root, "missing.dll"), "gone", "open", "cl", "x86")
assert(unreadable.reason == "open" and unreadable.compiler_arch == nil)

assert(fs.removeTree(root))
print("architecture checks ok")
