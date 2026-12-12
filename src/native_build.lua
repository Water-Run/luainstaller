--[[
Prepare and verify application link inputs. Only relative material names go
into the distribution manifest, even when the compiler needs absolute paths.

Author:
    WaterRun
File:
    native_build.lua
Date:
    2026-12-12
Updated:
    2026-12-12
]]

local binary = require("luainstaller.binary_info")
local fs = require("luainstaller.fs")
local hash = require("luainstaller.hash")
local path = require("luainstaller.path")
local process = require("luainstaller.process")
local result = require("luainstaller.result")
local toolchain = require("luainstaller.toolchain")
local M = {}

local function failure(row, config, message, output, command)
    return result.error("ToolchainError", message .. ": " .. row.name .. " (" .. row.source_path .. ")", {
        module_name=row.name, source_path=row.source_path, target_arch=config.profile.target_arch,
        output=output, command=command,
    })
end

local function run(config, row, tool, args, cwd)
    if cwd and not path.isAbsolute(tool) and tool:find("[/\\\\]") then tool = path.absolute(tool) end
    local ok, output = process.outputCommand(tool, args, config.environment,
        {working_directory=cwd, timeout_seconds=tonumber(os.getenv("LUAI_COMPILE_TIMEOUT")) or 120})
    if not ok then
        return failure(row, config, "Cannot compile link input", output, process.command(tool, args))
    end
end

local function resource(config, row, input, object)
    local cwd = path.dirname(row.source_path)
    if config.compiler_family == "msvc" then
        return run(config, row, "rc.exe", {"/nologo", "/fo", object:gsub("/", "\\"), (input:gsub("/", "\\"))}, cwd)
    end
    local name = path.basename(config.cc):gsub("%.[eE][xX][eE]$", "")
    local prefix = name:match("^(.-)gcc[%d%.%-]*$") or name:match("^(.-)clang[%d%.%-]*$") or ""
    local tool = prefix .. "windres.exe"
    if path.isAbsolute(config.cc) then tool = path.join(path.dirname(config.cc), tool) end
    return run(config, row, tool, {"-I", cwd, "-O", "coff", "-i", input, "-o", object}, cwd)
end

local function compileSource(config, row, input, object)
    local dir = config.include_dir
    if not dir or not fs.isRegularFile(path.join(dir, "lua.h")) then
        return failure(row, config, "Static C source needs matching Lua development headers")
    end
    local project = path.dirname(row.source_path)
    if config.compiler_family == "msvc" then
        local args = {"/nologo", "/MT", "/c", "/I" .. dir, "/I" .. project,
            "/Fo" .. object:gsub("/", "\\"), (input:gsub("/", "\\"))}
        if config.supports_brepro then
            -- /Brepro hashes the object name stored in CodeView. Map the
            -- staging root before that hash is computed.
            args[#args + 1] = "/Brepro"
            args[#args + 1] = "/experimental:deterministic"
            args[#args + 1] = "/pathmap:" .. path.dirname(object):gsub("/", "\\") .. "=."
            args[#args + 1] = "/pathmap:" .. project:gsub("/", "\\") .. "=."
        end
        return run(config, row, config.cc, args)
    end
    return run(config, row, config.cc, {"-I" .. dir, "-I" .. project, "-c", path.basename(input),
        "-o", path.basename(object)}, path.dirname(object))
end

local function prepareFile(config, root, row, base)
    local ext = path.extension(row.source_path:lower())
    local msvc = config.compiler_family == "msvc"
    row.destination_path = ".luai/build/" .. base .. ext
    local input = path.join(root, row.destination_path)
    local copied, reason = fs.copyFile(row.source_path, input)
    if not copied or hash.sha256File(input) ~= row.content_hash then
        return result.error("SourceChangedError", "Cannot snapshot " .. row.source_path,
            {source_path=row.source_path, cause=reason})
    end
    if ext == ".a" or ext == ".lib" then
        local info, err = binary.archiveMachine(input)
        if not info or info.kind == "import" or (info.arch and info.arch ~= config.profile.target_arch) then
            return failure(row, config, "Expected a matching static archive, got "
                .. (info and (info.kind .. " " .. tostring(info.arch)) or tostring(err)))
        end
        row.object_path, row.object_hash = row.destination_path, row.content_hash
        return
    end
    local suffix = msvc and (ext == ".rc" and ".res" or ".obj") or ".o"
    row.object_path = ".luai/build/" .. base .. suffix
    local object = path.join(root, row.object_path)
    local compile = ext == ".rc" and resource or compileSource
    local err = compile(config, row, input, object)
    if err then return err end
    row.object_hash = hash.sha256File(object)
    if not row.object_hash then return failure(row, config, "Missing compiler output") end
end

function M.objects(manifest, root, outer)
    if not manifest then return {} end
    local files, seen = {}, {}
    if not outer then
        for _, row in ipairs(manifest.static_modules or {}) do
            if not seen[row.object_path] then
                files[#files + 1] = path.join(root, row.object_path)
                seen[row.object_path] = true
            end
        end
    end
    if manifest.windows_resource then
        files[#files + 1] = path.join(root, manifest.windows_resource.object_path)
    end
    return files
end

local function probe(config, row, work, root, manifest)
    local name = row.name:gsub("%.", "_")
    local before, after = name:match("^(.-)%-(.*)$")
    local symbols = {}
    if before and manifest.lua.num ~= 501 then symbols[1] = before end
    symbols[#symbols + 1] = after or name
    local source = path.join(work, "module-probe.c")
    local exe = path.join(work, "module-probe" .. config.executable_suffix)
    local output, command
    for _, suffix in ipairs(symbols) do
        if suffix:match("^[%w_]+$") then
            local symbol = "luaopen_" .. suffix
            local wrote, reason = fs.writeFile(source, "typedef struct lua_State lua_State;\n"
                .. "extern int " .. symbol .. "(lua_State *);\n"
                .. "int main(void) { return " .. symbol .. "((lua_State *)0); }\n")
            if not wrote then return failure(row, config, "Cannot write module link probe", reason) end
            local ok
            ok, output, command = toolchain.compile(config, source, exe, {
                work_dir=work, objects={path.join(root, row.object_path)}, libraries=manifest.link_libraries,
            })
            if ok then row.symbol = symbol return end
        end
    end
    return failure(row, config, "Cannot link luaopen function for static module", output, command)
end

function M.prepare(config, manifest, root, work)
    local owners = {}
    for i, row in ipairs(manifest.static_modules or {}) do
        local owner = owners[row.source_path]
        if owner then
            row.destination_path = owner.destination_path
            row.object_path, row.object_hash = owner.object_path, owner.object_hash
        else
            local err = prepareFile(config, root, row, "module-" .. i)
            if err then return err end
            owners[row.source_path] = row
        end
        local err = probe(config, row, work, root, manifest)
        if err then return err end
    end
    if manifest.windows_resource then
        return prepareFile(config, root, manifest.windows_resource, "application")
    end
end

return M
