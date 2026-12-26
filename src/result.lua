--[[
Structured result helpers for luainstaller.
Provides shared construction for public-style error result tables.

Author:
    WaterRun
File:
    result.lua
Date:
    2026-06-27
Updated:
    2026-12-26
]]

local M = {}

function M.error(err_type, message, details)
    local err = {
        type = err_type,
        message = message,
    }
    if details then
        for k, v in pairs(details) do
            if k ~= "type" and k ~= "message" then
                err[k] = v
            end
        end
    end
    return {
        ok = false,
        error = err,
    }
end

function M.fromThrown(err, default_type)
    default_type = default_type or "LuaInstallerError"
    local detail = type(err) == "table" and err or nil
    if detail and detail.ok == false and type(detail.error) == "table" then
        detail = detail.error
    end
    local message = detail and detail.message or tostring(err)
    if detail and detail.type then return M.error(detail.type, message, detail) end
    local lowered = tostring(message):lower()
    if lowered == "interrupted" or lowered:find("interrupted!", 1, true) then
        return M.error("InterruptedError", "Operation interrupted", {cause=message})
    end
    return M.error(default_type, message, detail)
end

function M.buildFailure(thrown, lifecycle)
    local failure = M.fromThrown(thrown, "BuildFailedError")
    if failure.error.type == "BuildFailedError" and type(thrown) ~= "table" then
        failure.error.cause = failure.error.message
        failure.error.message = "Build failed unexpectedly"
    end
    failure.error.output_path = lifecycle.output_path
    failure.error.committed = lifecycle.committed or nil
    return failure
end

-- The cleanup callback returns nil on success or an error result. A failed
-- cleanup must not replace the original failure or prevent further cleanup.
function M.cleanup(path, cleanup, failure)
    if not path then return failure end
    local called, problem = pcall(cleanup, path)
    if not called then problem = M.fromThrown(problem, "FilesystemError") end
    if not problem then return failure end
    local detail = problem.error
    if not failure then
        detail.path = detail.path or path
        detail.cleanup_path = path
        return problem
    end
    local primary = failure.error
    if primary.cleanup_path then
        primary.additional_cleanup_errors = primary.additional_cleanup_errors or {}
        primary.additional_cleanup_errors[#primary.additional_cleanup_errors + 1] = {
            path=path, message=detail.message,
        }
    else
        primary.cleanup_path = path
        primary.cleanup_error = detail.message
    end
    return failure
end

function M.resourceLimit(resource, limit, path, current)
    return M.error("ResourceLimitExceededError", resource .. " exceeds its configured limit", {
        resource = resource,
        limit = limit,
        path = path,
        current_bytes = current,
    })
end

return M
