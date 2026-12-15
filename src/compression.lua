--[[
Optional direct-start compression. The builder uses the selected compiler
and zlib, independently of Lua modules installed in the build interpreter.

Author:
    WaterRun
File:
    compression.lua
Date:
    2026-12-15
Updated:
    2026-12-15
]]

local binary = require("luainstaller.binary_info")
local fs = require("luainstaller.fs")
local hash = require("luainstaller.hash")
local path = require("luainstaller.path")
local process = require("luainstaller.process")
local result = require("luainstaller.result")
local M = {}

-- Both files live in the private compiler directory. A single process per
-- input bounds peak storage to one original and one compressed representation.
local COMPRESSOR = [=[
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>
#if ZLIB_VERNUM < 0x1290
#error zlib 1.2.9 or newer is required for uncompress2
#endif

int main(int argc, char **argv) {
    unsigned long size, start, omitted, digest;
    uLongf capacity;
    FILE *file;
    unsigned char *raw, *encoded;
    if (argc != 4) return 2;
    size = strtoul(argv[1], NULL, 10);
    start = strtoul(argv[2], NULL, 10);
    omitted = strtoul(argv[3], NULL, 10);
    if (size > 1073741824UL || start > size || omitted > size - start) return 3;
    raw = (unsigned char *)malloc(size ? size : 1);
    file = fopen("input.bin", "rb");
    if (!raw || !file || fread(raw, 1, size, file) != size
        || fgetc(file) != EOF || ferror(file) || fclose(file)) return 4;
    digest = crc32(0, raw, (uInt)size);
    if (omitted) memmove(raw + start, raw + start + omitted, size - start - omitted);
    capacity = compressBound(size - omitted);
    encoded = (unsigned char *)malloc(capacity);
    if (!encoded || compress2(encoded, &capacity, raw, size - omitted, Z_BEST_COMPRESSION) != Z_OK) return 5;
    free(raw);
    file = fopen("output.bin", "wb");
    if (!file || fprintf(file, "%08lx", digest) != 8
        || fwrite(encoded, 1, capacity, file) != capacity || fclose(file)) return 6;
    free(encoded);
    return 0;
}
]=]

function M.prepare(config, work, manifest)
    local src = path.join(work, "compress.c")
    local exe = path.join(work, "compress" .. config.executable_suffix)
    local wrote, err = fs.writeFile(src, COMPRESSOR)
    if not wrote then return nil, result.error("FilesystemError", "Cannot write compressor", {path=src, cause=err}) end
    local args
    if config.compiler_family == "msvc" then
        args = {"/nologo", "/MT", "/D_CRT_SECURE_NO_WARNINGS", (src:gsub("/", "\\")),
            "/Fo" .. path.join(work, "compress.obj"):gsub("/", "\\"),
            "/Fe:" .. exe:gsub("/", "\\"), "zlibstatic.lib"}
    else
        args = {"-std=c99", src, "-o", exe, "-lz"}
        if config.host.os == "windows" then args[#args + 1] = "-static" end
    end
    local ok, output = process.outputCommand(config.cc, args, config.environment, {timeout_seconds=120})
    if not ok then
        return nil, result.error("ToolchainError", "Compression needs matching zlib headers and a static library", {
            option="compression", command=process.command(config.cc, args), output=output,
        })
    end
    local input, packed = path.join(work, "input.bin"), path.join(work, "output.bin")
    local packer = {share=manifest.deduplicate ~= false, report={}}
    function packer.compress(content, span)
        if fs.pathType(input) ~= "missing" or fs.pathType(packed) ~= "missing" then
            error({type="FilesystemError", message="Unexpected file in the compression workspace", path=work}, 0)
        end
        local written, reason = fs.writeFile(input, content)
        if not written then error({type="FilesystemError", message="Cannot stage compression input",
            path=input, cause=reason}, 0) end
        local values = {tostring(#content), tostring(span and span.offset or 0), tostring(span and span.length or 0)}
        local ran, log, status = process.outputCommand(exe, values, {}, {working_directory=work, timeout_seconds=120})
        if not ran then error({type="ToolchainError", message="zlib compression failed",
            output=log, command_status=status}, 0) end
        local bytes, read_error = fs.readRegularFile(packed, math.min(1073741824, #content * 2 + 64))
        if not bytes or #bytes <= 8 or not bytes:sub(1, 8):match("^%x+$") then
            error({type="FilesystemError", message="Invalid compressor output", path=packed, cause=read_error}, 0)
        end
        if not fs.removeFile(input) or not fs.removeFile(packed) then
            error({type="FilesystemError", message="Cannot remove temporary compression files", path=work}, 0)
        end
        return bytes:sub(9), bytes:sub(1, 8)
    end
    return packer
end

local function sharedSpan(packer, file, linked)
    if file.path == ".luai/build/launcher.c" then
        if not packer.share then return nil, "sharing-disabled" end
        return require("luainstaller.launcher").bootstrapSpan(file.content, packer.bootstrap)
    end
    if file.path == ".luai/build/application.o" or file.path == ".luai/build/application.res" then
        if not packer.share then return nil, "sharing-disabled" end
        if packer.resource_fallback then return nil, packer.resource_fallback end
        return binary.resourceSpan(file.content, linked)
    end
end

local methods = {raw=0, zlib=1, bootstrap=2, resource=3}

-- The build report is not a payload member. It can cover the whole tree,
-- including the inventory itself, without an impossible recursive digest.
function M.store(files, id, packer, linked)
    local report = packer and packer.report or {}
    report.id, report.files = id, {}
    report.original_bytes, report.stored_bytes = 0, 0
    for i, file in ipairs(files) do
        local item = {path=file.path, original_bytes=file.size, sha256=hash.sha256(file.content), method="raw"}
        if packer then
            local span, reason = sharedSpan(packer, file, linked)
            local compressed, crc = packer.compress(file.content, span)
            file.crc = crc
            if #compressed < file.size then
                if span and span.method == "resource" then packer.resource = file.path end
                item.method = span and span.method or "zlib"
                item.shared_bytes = span and span.length or 0
                file.span = span
                file.content = compressed
            else
                reason = reason or "not-smaller"
            end
            item.fallback_reason = reason
        end
        file.method, file.stored = methods[item.method], #file.content
        item.stored_bytes = #file.content
        report.original_bytes = report.original_bytes + file.size
        report.stored_bytes = report.stored_bytes + item.stored_bytes
        report.files[i] = item
    end
    return report
end

function M.emitTable(files, write)
    write([[
#define LUAI_PACKED_EXPORT 1
struct luai_storage {
    size_t capacity, stored, original, prefix, shared;
    unsigned long crc;
    unsigned int method;
};
static const struct luai_storage luai_storage_table[] = {
]])
    for i, file in ipairs(files) do
        local span = file.span or {}
        write(string.format("    { sizeof(luai_file_%d), %d, %d, %d, %d, 0x%sUL, %d },\n",
            i, file.stored, file.size, span.offset or 0, span.length or 0, file.crc, file.method))
    end
    write("};\n")
end

-- The ordinary standalone payload generator emits all originals without
-- LUAI_PACKED_EXPORT. Rebuilding from those bytes needs no build helper.
M.restoreSource = [=[
#ifdef LUAI_PACKED_EXPORT
#include <zlib.h>
static const unsigned char *luai_bootstrap_view(size_t *size);

static int luai_restore_initializer(unsigned char *out, size_t length) {
    static const char digits[] = "0123456789ABCDEF";
    size_t count, i, used = 0;
    const unsigned char *data = luai_bootstrap_view(&count);
    if (count > length / 6 || length - count * 6 != ((count + 11) / 12) * 4) return -1;
    for (i = 0; i < count; ++i) {
        if (i % 12 == 0) { memset(out + used, ' ', 4); used += 4; }
        out[used++] = '0';
        out[used++] = 'x';
        out[used++] = digits[data[i] >> 4];
        out[used++] = digits[data[i] & 15];
        out[used++] = ',';
        out[used++] = (i % 12 == 11 || i + 1 == count) ? '\n' : ' ';
    }
    return used == length ? 0 : -1;
}

#ifdef _WIN32
/* Read only committed pages in our own mapped executable. */
static int luai_mapped_span(const unsigned char *base, size_t rva, size_t length) {
    MEMORY_BASIC_INFORMATION info;
    const unsigned char *cursor;
    if (rva > (size_t)-1 - length || (size_t)base > (size_t)-1 - rva - length) return 0;
    cursor = base + rva;
    while (length > 0) {
        size_t available;
        if (VirtualQuery(cursor, &info, sizeof(info)) != sizeof(info)
            || info.AllocationBase != base || info.State != MEM_COMMIT
            || (info.Protect & (PAGE_NOACCESS | PAGE_GUARD))) return 0;
        available = info.RegionSize - (size_t)(cursor - (const unsigned char *)info.BaseAddress);
        if (!available) return 0;
        if (available >= length) return 1;
        length -= available;
        cursor += available;
    }
    return 1;
}

static int luai_restore_resources(unsigned char *data, size_t size, size_t length) {
    const unsigned char *base = (const unsigned char *)GetModuleHandleW(NULL);
    IMAGE_DOS_HEADER dos;
    IMAGE_NT_HEADERS32 nt;
    IMAGE_DATA_DIRECTORY dir;
    DWORD raw_size, table, offset, rva, previous = 0;
    WORD count;
    size_t i;
    if (!base || size < 60 || length < 4 || length > size - 60
        || !luai_mapped_span(base, 0, sizeof(dos))) return -1;
    memcpy(&dos, base, sizeof(dos));
    if (dos.e_magic != IMAGE_DOS_SIGNATURE || dos.e_lfanew < 64
        || !luai_mapped_span(base, (size_t)dos.e_lfanew, sizeof(nt))) return -1;
    memcpy(&nt, base + dos.e_lfanew, sizeof(nt));
    if (nt.Signature != IMAGE_NT_SIGNATURE || nt.FileHeader.Machine != IMAGE_FILE_MACHINE_I386
        || nt.OptionalHeader.Magic != IMAGE_NT_OPTIONAL_HDR32_MAGIC
        || nt.OptionalHeader.NumberOfRvaAndSizes <= IMAGE_DIRECTORY_ENTRY_RESOURCE) return -1;
    dir = nt.OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_RESOURCE];
    if (!dir.VirtualAddress || dir.Size < length || dir.VirtualAddress >= nt.OptionalHeader.SizeOfImage
        || dir.Size > nt.OptionalHeader.SizeOfImage - dir.VirtualAddress
        || !luai_mapped_span(base, dir.VirtualAddress, length)) return -1;
    memcpy(&raw_size, data + 36, 4);
    memcpy(&offset, data + 40, 4);
    memcpy(&table, data + 44, 4);
    memcpy(&count, data + 52, 2);
    if (offset != 60 || raw_size != length || table != 60 + length || count > (size - table) / 10) return -1;
    memcpy(data + offset, base + dir.VirtualAddress, length);
    for (i = 0; i < count; ++i) {
        const unsigned char *record = data + table + 10 * i;
        DWORD pos, index;
        WORD type;
        memcpy(&pos, record, 4);
        memcpy(&index, record + 4, 4);
        memcpy(&type, record + 8, 2);
        if (index != 0 || type != IMAGE_REL_I386_DIR32NB || pos < previous || pos > length - 4) return -1;
        memcpy(&rva, data + offset + pos, 4);
        if (rva < dir.VirtualAddress) return -1;
        rva -= dir.VirtualAddress;
        memcpy(data + offset + pos, &rva, 4);
        previous = pos + 4;
    }
    return 0;
}
#endif

static int luai_restore_material(size_t index, const unsigned char **bytes, unsigned char **owned) {
    const struct luai_storage *s;
    const struct luai_embedded_file *file;
    unsigned char *data;
    uLongf unpacked;
    uLong used;
    if (index >= sizeof(luai_storage_table) / sizeof(luai_storage_table[0])
        || index >= sizeof(luai_files) / sizeof(luai_files[0])) return -1;
    s = &luai_storage_table[index];
    file = &luai_files[index];
    if (s->original != file->size || s->original > 1073741824UL
        || s->stored > s->capacity || s->prefix > file->size
        || s->shared > file->size - s->prefix) return -1;
    *bytes = file->data;
    if (s->method == 0) {
        if (s->stored != file->size || s->shared || s->prefix) return -1;
    } else {
        if (!s->stored || s->stored >= file->size || s->stored != s->capacity) return -1;
        *owned = data = (unsigned char *)malloc(file->size);
        if (!data) return -1;
        unpacked = (uLongf)(file->size - s->shared);
        used = (uLong)s->stored;
        if (uncompress2(data, &unpacked, file->data, &used) != Z_OK
            || unpacked != file->size - s->shared || used != s->stored) return -1;
        if (s->shared) {
            memmove(data + s->prefix + s->shared, data + s->prefix, unpacked - s->prefix);
            if (s->method == 2) {
                if (luai_restore_initializer(data + s->prefix, s->shared) != 0) return -1;
#ifdef _WIN32
            } else if (s->method == 3 && s->prefix == 60) {
                if (luai_restore_resources(data, file->size, s->shared) != 0) return -1;
#endif
            } else return -1;
        } else if (s->method != 1 || s->prefix != 0) return -1;
        *bytes = data;
    }
    return crc32(0, *bytes, (uInt)file->size) == s->crc ? 0 : -1;
}
#endif
]=]

return M
