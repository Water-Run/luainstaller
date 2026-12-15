[CmdletBinding()]
param(
    [string]$SourceCache = (Join-Path $env:TEMP 'luainstaller-source-cache'),
    [string]$WorkRoot = (Join-Path $env:TEMP 'luainstaller-lua-matrix'),
    [string]$EvidenceDir = (Join-Path $env:TEMP 'luainstaller-lua-evidence'),
    [string]$HostLabel = $env:COMPUTERNAME,
    [string[]]$VersionFilter = @(),
    [switch]$PublicationDiagnostic
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$ProjectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$LuaRocksVersion = '3.13.0'
$LuaRocksArchive = "luarocks-$LuaRocksVersion-windows-64.zip"
$LuaRocksSha256 = '0897ADE5D459D55CD1962A948153745A6749FEB345403C68AAA9207388557AB9'
$CacheSchema = 'luainstaller-windows-matrix-cache-v2'
$MoonRocks = @(
    @{ File='luafilesystem-1.9.0-1.src.rock'; Sha256='3de68d619f6ad95a27f4728814375447d921305194b7050dee6199057c31282f' },
    @{ File='lpeg-1.1.0-2.src.rock'; Sha256='836d315b920a5cdd62e21786c6c9fad547c4faa131d5583ebca64f0b6595ee76' },
    @{ File='argparse-0.7.2-1.src.rock'; Sha256='c122a25224876e93bd380ceb51af28cd8a72296e098b2eed4f06d85f54f1a0b4' },
    @{ File='moonscript-0.6.0-1.src.rock'; Sha256='4fd3146d47e58ea75006e90d9a05e4a2983431dc1bc8951d9c7e344377570ac1' }
)
$Versions = @(
    @{ Version='5.1.5'; Sha256='2640fc56a795f29d28ef15e13c34a47e223960b0240e8cb0a82d9b0738695333' },
    @{ Version='5.2.4'; Sha256='b9e2e4aad6789b3b63a056d442f7b39f0ecfca3ae0f1fc0ae4e9614401b69f4b' },
    @{ Version='5.3.6'; Sha256='fc5fd69bb8736323f026672b1b7235da613d7177e72558893a0bdcd320466d60' },
    @{ Version='5.4.9'; Sha256='2335b6c582a52654f94612bf10d2f4672805d05329aa6568b1d8cd9e5c6fb8e6' },
    @{ Version='5.5.1'; Sha256='1c4b4068d67061f2a2231ad2b5422e77acea1487ea9890f6320af614f4373dce' }
)

function Assert-SafeRoot([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'temporary root is empty' }
    $full = [IO.Path]::GetFullPath($Path)
    $temp = [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\') + '\'
    if (-not $full.StartsWith($temp, [StringComparison]::OrdinalIgnoreCase) -or
        -not ([IO.Path]::GetFileName($full) -like 'luainstaller-*')) {
        throw "unsafe temporary root: $full"
    }
    $current = [IO.Path]::GetPathRoot($full)
    foreach ($component in $full.Substring($current.Length) -split '[\/]') {
        if ($component -eq '') { continue }
        $current = [IO.Path]::Combine($current, $component)
        $item = Get-Item -LiteralPath $current -Force -ErrorAction SilentlyContinue
        if ($null -eq $item) { break }
        if (-not ($item -is [IO.DirectoryInfo]) -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "unsafe temporary-path ancestor: $current"
        }
    }
    return $full
}

function Remove-SafeTree([string]$Path, [string]$Root) {
    $full = [IO.Path]::GetFullPath($Path)
    $safeRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    if (-not $full.StartsWith($safeRoot, [StringComparison]::OrdinalIgnoreCase)) {
        throw "refusing to remove path outside matrix root: $full"
    }
    if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Recurse -Force }
}

function Test-CacheMarker([string]$Marker, [string]$Expected) {
    $item = Get-Item -LiteralPath $Marker -Force -ErrorAction SilentlyContinue
    if ($null -eq $item -or -not ($item -is [IO.FileInfo]) -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        return $false
    }
    return [IO.File]::ReadAllText($Marker) -ceq $Expected
}

function Write-CacheMarker([string]$Marker, [string]$Value) {
    $temporary = "$Marker.tmp.$PID"
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    [IO.File]::WriteAllText($temporary, $Value, (New-Object Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $temporary -Destination $Marker -Force
}

function Test-ExactLuaRelease([string]$Lua, [string]$Version) {
    # Lua writes its version banner to stderr. Windows PowerShell 5.1 turns
    # redirected native stderr into an ErrorRecord, which becomes terminating
    # while this runner uses ErrorActionPreference=Stop. Capture both streams
    # through Process instead so a successful `lua -v` remains a normal probe.
    $startInfo = New-Object Diagnostics.ProcessStartInfo
    $startInfo.FileName = $Lua
    $startInfo.Arguments = '-v'
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) { return $false }
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        $exitCode = $process.ExitCode
    } finally {
        $process.Dispose()
    }
    if ($exitCode -ne 0) { return $false }
    $banner = ($stdout + $stderr).Trim()
    return $banner -eq "Lua $Version" -or $banner.StartsWith("Lua $Version ",
        [StringComparison]::Ordinal)
}

function Stage-Source([string]$Name, [string]$Uri, [string]$Expected, [string]$MirrorUri = '') {
    $destination = Join-Path $SourceCache $Name
    $item = Get-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue
    if ($null -ne $item -and ((-not ($item -is [IO.FileInfo])) -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)) {
        throw "unsafe source-cache entry: $destination"
    }
    if ($null -ne $item -and (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash -ne $Expected) {
        Remove-Item -LiteralPath $destination -Force
        $item = $null
    }
    if ($null -eq $item) {
        $part = "$destination.part.$PID"
        if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Force }
        try {
            $downloaded = $false
            $requestError = $null
            for ($attempt = 1; $attempt -le 3; $attempt++) {
                try {
                    Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $part -TimeoutSec 60
                    $downloaded = $true
                    break
                } catch {
                    $requestError = $_
                    if ($attempt -lt 3) { Start-Sleep -Seconds $attempt }
                }
            }
            if (-not $downloaded) {
                $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
                if ($null -eq $curl) { throw $requestError }
                & $curl --fail --location --silent --show-error --retry 2 --retry-all-errors `
                    --connect-timeout 20 --max-time 120 --output $part $Uri
                if ($LASTEXITCODE -ne 0 -and -not [string]::IsNullOrEmpty($MirrorUri)) {
                    Write-Host "Source fallback: $Name via $MirrorUri"
                    & $curl --fail --location --silent --show-error --retry 2 --retry-all-errors `
                        --connect-timeout 20 --max-time 120 --output $part $MirrorUri
                }
                if ($LASTEXITCODE -ne 0) { throw "Download failed for $Name (curl exit $LASTEXITCODE)" }
            }
            if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -ne $Expected) {
                throw "SHA-256 mismatch for $Name"
            }
            try {
                [IO.File]::Move($part, $destination)
            } catch [IO.IOException] {
                if (-not (Test-Path -LiteralPath $destination -PathType Leaf) -or
                    (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash -ne $Expected) {
                    throw
                }
            }
        } finally {
            if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Force }
        }
    }
}

function Invoke-Native([string]$File, [string[]]$Arguments) {
    # PowerShell 5.1 wraps native stderr in ErrorRecord, including successful
    # tools' informational messages. Keep those messages and check exit status.
    $savedPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = $null
        & $File @Arguments 2>&1 | ForEach-Object {
            if ($_ -is [Management.Automation.ErrorRecord]) {
                $_.Exception.Message
            } else {
                $_.ToString()
            }
        }
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $savedPreference
    }
    if ($null -eq $exitCode -or $exitCode -ne 0) {
        throw "native command failed ($exitCode): $File $($Arguments -join ' ')"
    }
}

function Test-NativeRunner {
    $shell = Join-Path $env:SystemRoot 'System32\cmd.exe'
    Invoke-Native $shell @('/d','/c','echo native-runner-stderr-test 1>&2 & exit /b 0') | Out-Host
    $failed = $false
    try {
        Invoke-Native $shell @('/d','/c','exit /b 23') | Out-Host
    } catch {
        $failed = $true
    }
    if (-not $failed) { throw 'native runner accepted a nonzero exit status' }
}

function Initialize-Msvc {
    $programFiles = ${env:ProgramFiles(x86)}
    if ([string]::IsNullOrEmpty($programFiles)) { $programFiles = $env:ProgramFiles }
    $vswhere = Join-Path $programFiles 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path -LiteralPath $vswhere -PathType Leaf)) { throw 'vswhere.exe was not found' }
    $installation = (& $vswhere -latest -prerelease -products '*' `
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath).Trim()
    $toolVersion = (Get-Content -LiteralPath (Join-Path $installation `
        'VC\Auxiliary\Build\Microsoft.VCToolsVersion.default.txt') -Raw).Trim()
    $tools = Join-Path $installation "VC\Tools\MSVC\$toolVersion"
    $binary = Join-Path $tools 'bin\Hostx64\x64'
    $sdkRoot = Join-Path $programFiles 'Windows Kits\10'
    $sdkVersion = Get-ChildItem -LiteralPath (Join-Path $sdkRoot 'Include') -Directory |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'um\Windows.h') } |
        Sort-Object Name -Descending | Select-Object -First 1 -ExpandProperty Name
    if ([string]::IsNullOrEmpty($sdkVersion)) { throw 'Windows SDK was not found' }
    # LuaRocks selects its Windows/MSVC backend from VCINSTALLDIR. Merely
    # placing cl.exe on PATH leaves its default backend set to GCC.
    $env:VCINSTALLDIR = Join-Path $installation 'VC'
    $sdkBin = Join-Path $sdkRoot "bin\$sdkVersion\x64"
    $env:PATH = "$binary;$sdkBin;$env:SystemRoot\System32;$env:SystemRoot"
    $env:INCLUDE = @(
        (Join-Path $tools 'include'),
        (Join-Path $sdkRoot "Include\$sdkVersion\ucrt"),
        (Join-Path $sdkRoot "Include\$sdkVersion\shared"),
        (Join-Path $sdkRoot "Include\$sdkVersion\um")
    ) -join ';'
    $env:LIB = @(
        (Join-Path $tools 'lib\x64'),
        (Join-Path $sdkRoot "Lib\$sdkVersion\ucrt\x64"),
        (Join-Path $sdkRoot "Lib\$sdkVersion\um\x64")
    ) -join ';'
    return @{
        Cl=(Join-Path $binary 'cl.exe')
        Link=(Join-Path $binary 'link.exe')
        Dumpbin=(Join-Path $binary 'dumpbin.exe')
    }
}

function Assert-PeClosure([string]$Dumpbin, [string]$Artifact) {
    $dependencies = & $Dumpbin /nologo /dependents $Artifact | Out-String
    if ($LASTEXITCODE -ne 0) { throw "dumpbin failed for $Artifact" }
    if ($dependencies -match '(?im)^\s*(VCRUNTIME\d+|MSVCP\d+|ucrtbase)\.dll\s*$') {
        throw "unexpected dynamic CRT dependency in ${Artifact}: $dependencies"
    }
}

function Get-LuaDefaultCompilerFlags([string]$Version) {
    # Match the compatibility defines in each official source Makefile. The
    # Windows matrix invokes cl.exe directly, so those defaults are not picked
    # up implicitly as they are by the POSIX make-based build.
    switch ($Version) {
        '5.2.4' { return @('/DLUA_COMPAT_ALL') }
        '5.3.6' { return @('/DLUA_COMPAT_5_2') }
        '5.4.9' { return @('/DLUA_COMPAT_5_3') }
        default { return @() }
    }
}

function Build-Lua([hashtable]$Spec, [hashtable]$Msvc) {
    $version = $Spec.Version
    $abi = ($version -split '\.')[0..1] -join '.'
    $compact = $abi.Replace('.', '')
    $compatibilityFlags = @(Get-LuaDefaultCompilerFlags $version)
    $compatibilityId = if ($compatibilityFlags.Count -eq 0) {
        'none'
    } else {
        $compatibilityFlags -join ','
    }
    $prefix = Join-Path $WorkRoot "lua-$version"
    $lua = Join-Path $prefix 'lua.exe'
    $marker = Join-Path $prefix '.luainstaller-matrix-cache'
    $compilerHash = (Get-FileHash -LiteralPath $Msvc.Cl -Algorithm SHA256).Hash
    $buildId = "$CacheSchema|component=lua|version=$version|source=$($Spec.Sha256)|host=windows-x86_64|cl=$compilerHash|compat=$compatibilityId|recipe=official-msvc-v5-static-and-shared"
    $luac = Join-Path $prefix 'luac.exe'
    $required = @(
        $lua,
        $luac,
        (Join-Path $prefix "lua$compact.dll"),
        (Join-Path $prefix "lua$compact.lib"),
        (Join-Path $prefix 'lua-static.lib'),
        (Join-Path $prefix 'include\lua.h'),
        (Join-Path $prefix 'include\luaconf.h'),
        (Join-Path $prefix 'include\lualib.h'),
        (Join-Path $prefix 'include\lauxlib.h')
    )
    $complete = (Test-CacheMarker $marker $buildId) -and @($required | Where-Object {
        -not (Test-Path -LiteralPath $_ -PathType Leaf)
    }).Count -eq 0
    if ($complete) {
        $reported = (& $lua -e 'io.write(_VERSION)')
        if ($reported -eq "Lua $abi" -and
            (Test-ExactLuaRelease $lua $version) -and
            (Test-ExactLuaRelease $luac $version)) {
            try {
                Assert-PeClosure $Msvc.Dumpbin (Join-Path $prefix "lua$compact.dll")
                Assert-PeClosure $Msvc.Dumpbin $lua
                Assert-PeClosure $Msvc.Dumpbin $luac
                return $prefix
            } catch {
                $complete = $false
            }
        }
    }
    $sourceParent = Join-Path $WorkRoot "source-lua-$version"
    Remove-SafeTree $prefix $WorkRoot
    Remove-SafeTree $sourceParent $WorkRoot
    $null = New-Item -ItemType Directory -Path $sourceParent
    Invoke-Native (Join-Path $env:SystemRoot 'System32\tar.exe') `
        @('-xzf', (Join-Path $SourceCache "lua-$version.tar.gz"), '-C', $sourceParent) | Out-Host
    $source = Join-Path $sourceParent "lua-$version\src"
    $objects = Join-Path $sourceParent 'objects'
    $null = New-Item -ItemType Directory -Path $objects
    $objectFiles = @()
    foreach ($file in Get-ChildItem -LiteralPath $source -Filter '*.c' -File |
        Where-Object { $_.Name -notin @('lua.c', 'luac.c') }) {
        $object = Join-Path $objects ($file.BaseName + '.obj')
        Invoke-Native $Msvc.Cl (@('/nologo','/c','/O2','/MT','/DLUA_BUILD_AS_DLL') +
            $compatibilityFlags + @("/I$source", "/Fo$object", $file.FullName)) | Out-Host
        $objectFiles += $object
    }
    $null = New-Item -ItemType Directory -Path $prefix
    $null = New-Item -ItemType Directory -Path (Join-Path $prefix 'bin')
    $null = New-Item -ItemType Directory -Path (Join-Path $prefix 'include')
    $dll = Join-Path $prefix "lua$compact.dll"
    $library = Join-Path $prefix "lua$compact.lib"
    Invoke-Native $Msvc.Link (@('/nologo','/DLL','/INCREMENTAL:NO','/Brepro','/MACHINE:X64',
        "/OUT:$dll", "/IMPLIB:$library") + $objectFiles) | Out-Host
    $staticObjects = Join-Path $sourceParent 'static-objects'
    $null = New-Item -ItemType Directory -Path $staticObjects
    $staticObjectFiles = @()
    foreach ($file in Get-ChildItem -LiteralPath $source -Filter '*.c' -File |
        Where-Object { $_.Name -notin @('lua.c', 'luac.c') }) {
        $object = Join-Path $staticObjects ($file.BaseName + '.obj')
        Invoke-Native $Msvc.Cl (@('/nologo','/c','/O2','/MT') + $compatibilityFlags +
            @("/I$source", "/Fo$object", $file.FullName)) | Out-Host
        $staticObjectFiles += $object
    }
    $librarian = Join-Path (Split-Path -Parent $Msvc.Cl) 'lib.exe'
    if (-not (Test-Path -LiteralPath $librarian -PathType Leaf)) { throw 'MSVC lib.exe is required for static Lua' }
    Invoke-Native $librarian (@('/nologo','/MACHINE:X64',"/OUT:$(Join-Path $prefix 'lua-static.lib')") +
        $staticObjectFiles) | Out-Host
    $luaObject = Join-Path $objects 'lua.obj'
    Invoke-Native $Msvc.Cl (@('/nologo','/c','/O2','/MT') + $compatibilityFlags +
        @("/I$source", "/Fo$luaObject", (Join-Path $source 'lua.c'))) | Out-Host
    Invoke-Native $Msvc.Link @('/nologo','/INCREMENTAL:NO','/Brepro','/MACHINE:X64',
        "/OUT:$lua",$luaObject,$library) | Out-Host
    $luacObject = Join-Path $objects 'luac.obj'
    Invoke-Native $Msvc.Cl (@('/nologo','/c','/O2','/MT') + $compatibilityFlags +
        @("/I$source", "/Fo$luacObject", (Join-Path $source 'luac.c'))) | Out-Host
    Invoke-Native $Msvc.Link (@('/nologo','/INCREMENTAL:NO','/Brepro','/MACHINE:X64',
        "/OUT:$luac",$luacObject) + $objectFiles) | Out-Host
    Copy-Item -LiteralPath $dll -Destination (Join-Path $prefix "bin\lua$compact.dll")
    foreach ($header in @('lua.h','luaconf.h','lualib.h','lauxlib.h','lua.hpp')) {
        $headerPath = Join-Path $source $header
        if (Test-Path -LiteralPath $headerPath -PathType Leaf) {
            Copy-Item -LiteralPath $headerPath -Destination (Join-Path $prefix 'include')
        }
    }
    if ((& $lua -e 'io.write(_VERSION)') -ne "Lua $abi" -or
        -not (Test-ExactLuaRelease $lua $version) -or
        -not (Test-ExactLuaRelease $luac $version)) {
        throw "Lua $version build mismatch"
    }
    Assert-PeClosure $Msvc.Dumpbin $dll
    Assert-PeClosure $Msvc.Dumpbin $lua
    Assert-PeClosure $Msvc.Dumpbin $luac
    Write-CacheMarker $marker $buildId
    return $prefix
}

function Write-LuaRocksConfig([string]$Version, [string]$LuaPrefix) {
    $abi = ($Version -split '\.')[0..1] -join '.'
    $compact = $abi.Replace('.', '')
    $config = Join-Path $WorkRoot "luarocks-$Version-config.lua"
    $root = $LuaPrefix.Replace('\','/')
    [IO.File]::WriteAllText($config, @"
lua_version = "$abi"
variables = {
   LUA_DIR = [[$root]], LUA_BINDIR = [[$root]],
   LUA_INCDIR = [[$root/include]], LUA_LIBDIR = [[$root]],
   LUA_LIBNAME = [[lua$compact]],
   CFLAGS = [[/nologo /MT /O2]],
}
"@, (New-Object Text.UTF8Encoding($false)))
    return $config
}

function Run-Version([hashtable]$Spec, [hashtable]$Msvc, [string]$LuaRocks) {
    $version = $Spec.Version
    $abi = ($version -split '\.')[0..1] -join '.'
    $luaPrefix = Build-Lua $Spec $Msvc
    $lua = Join-Path $luaPrefix 'lua.exe'
    $luac = Join-Path $luaPrefix 'luac.exe'
    $config = Write-LuaRocksConfig $version $luaPrefix
    $env:LUAROCKS_CONFIG = $config
    $env:LUAI_TEST_LUA = $lua
    $env:LUAI_TEST_LUAC = $luac
    $env:LUAI_LUA_PREFIX = $luaPrefix
    $env:LUAI_LUA_RELEASE = $version
    $env:LUAI_LUA_SOURCE_SHA256 = $Spec.Sha256.ToLowerInvariant()
    $env:LUA_PATH = ''
    $env:LUA_CPATH = ''
    $env:PATH = "$(Split-Path -Parent $LuaRocks);$luaPrefix;$luaPrefix\bin;$env:PATH"
    Set-Location $ProjectRoot
    if ($PublicationDiagnostic) {
        Invoke-Native $lua @('test/lock_identity.lua')
        Invoke-Native $lua @('test/output_transaction.lua')
        return
    }
    $moonTree = Join-Path $WorkRoot "moon-deps-$version"
    foreach ($rock in $MoonRocks) {
        Invoke-Native $LuaRocks @('install','--tree',$moonTree,'--deps-mode=none',
            (Join-Path $SourceCache $rock.File)) | Out-Host
    }
    $moonPath = $moonTree.Replace('\','/')
    $env:LUA_PATH = "$moonPath/share/lua/$abi/?.lua;$moonPath/share/lua/$abi/?/init.lua;;"
    $env:LUA_CPATH = "$moonPath/lib/lua/$abi/?.dll;;"
    $env:PATH = "$(Join-Path $moonTree 'bin');$env:PATH"
    Invoke-Native $luac @('-p','luainstaller.lua')
    foreach ($tree in @('src','test','tools','bin')) {
        foreach ($file in Get-ChildItem -LiteralPath $tree -Recurse -Filter '*.lua' -File) {
            Invoke-Native $luac @('-p',$file.FullName)
        }
    }
    foreach ($test in @('lua_abi.lua','version_contract.lua','cli_split_smoke.lua','cli_surface.lua',
        'cli_boundaries.lua','cli_lifecycle.lua','progress_lifecycle.lua','publish_noreplace.lua','doc_payload.lua','release_docs_contract.lua',
        'windows_native.lua','toolchain_native.lua','headerless_build.lua','native_dependencies.lua',
        'luarocks_install.lua','standalone_install.lua','native_bundle.lua','onefile_compile_native.lua','native_onefile.lua',
        'onefile_lifecycle.lua','output_transaction.lua','lock_identity.lua',
        'build_cleanup.lua','process_bounds.lua','process_working_directory.lua','resource_bounds.lua','output_parents.lua',
        'dependency_limits.lua','source_normalization.lua','entry_arguments.lua','packaging_paths.lua',
        'application_bundle.lua','native_application.lua','logger_order.lua',
        'distribution_licenses.lua','reproducible_artifacts.lua','static_windows_image.lua','arch_checks.lua','moonscript.lua',
        'moon_boundaries.lua','moon_case_aliases.lua','moon_compiler_bounds.lua','moon_failure_cleanup.lua',
        'moon_interruption.lua','moon_reproducibility.lua','onefile_modes.lua')) {
        Invoke-Native $lua @((Join-Path 'test' $test))
    }
    if ($env:LUAI_ZLIB_PREFIX) {
        $oldInclude, $oldLib = $env:INCLUDE, $env:LIB
        try {
            $env:INCLUDE = "$(Join-Path $env:LUAI_ZLIB_PREFIX 'include');$oldInclude"
            $env:LIB = "$(Join-Path $env:LUAI_ZLIB_PREFIX 'lib');$oldLib"
            Invoke-Native $lua @('test/compact_onefile.lua')
        } finally {
            $env:INCLUDE, $env:LIB = $oldInclude, $oldLib
        }
    }
    Invoke-Native $LuaRocks @('lint','luainstaller-1.9.1-1.rockspec')
    "PASS host=$HostLabel lua=$version abi=Lua $abi"
}

$SourceCache = Assert-SafeRoot $SourceCache
$WorkRoot = Assert-SafeRoot $WorkRoot
$EvidenceDir = Assert-SafeRoot $EvidenceDir
if ($HostLabel -notmatch '^[A-Za-z0-9._-]+$') { throw "unsafe host label: $HostLabel" }
foreach ($root in @($SourceCache,$WorkRoot,$EvidenceDir)) {
    if (-not (Test-Path -LiteralPath $root)) { $null = New-Item -ItemType Directory -Path $root }
}
Stage-Source $LuaRocksArchive `
    "https://luarocks.github.io/luarocks/releases/$LuaRocksArchive" $LuaRocksSha256
foreach ($rock in $MoonRocks) {
    Stage-Source $rock.File `
        "https://raw.githubusercontent.com/rocks-moonscript-org/moonrocks-mirror/978861950d939eca8e38a4c3a477379b0e5f817e/$($rock.File)" $rock.Sha256
}
$SelectedVersions = if ($VersionFilter.Count -eq 0) {
    $Versions
} else {
    foreach ($requested in $VersionFilter) {
        if ($requested -notin @($Versions | ForEach-Object { $_.Version })) {
            throw "VersionFilter contains an unpinned Lua release: $requested"
        }
    }
    $Versions | Where-Object { $_.Version -in $VersionFilter }
}
if (@($SelectedVersions).Count -eq 0) { throw 'VersionFilter selected no pinned Lua version' }
foreach ($spec in $SelectedVersions) {
    $mirror = switch ($spec.Version) {
        '5.1.5' { 'https://distfiles.macports.org/lua/lua-5.1.5.tar.gz' }
        '5.2.4' { 'https://distfiles.macports.org/lua/lua-5.2.4.tar.gz' }
        '5.3.6' { 'https://distfiles.macports.org/lua/lua-5.3.6.tar.gz' }
        '5.4.9' { 'https://deb.debian.org/debian/pool/main/l/lua5.4/lua5.4_5.4.9.orig.tar.gz' }
        '5.5.1' { 'https://deb.debian.org/debian/pool/main/l/lua5.5/lua5.5_5.5.1.orig.tar.gz' }
        default { '' }
    }
    Stage-Source "lua-$($spec.Version).tar.gz" `
        "https://www.lua.org/ftp/lua-$($spec.Version).tar.gz" $spec.Sha256 $mirror
}
$luaRocksRoot = Join-Path $WorkRoot "luarocks-$LuaRocksVersion-windows-64"
$luaRocksMarker = Join-Path $luaRocksRoot '.luainstaller-matrix-cache'
$luaRocksBuildId = "$CacheSchema|component=luarocks|version=$LuaRocksVersion|source=$LuaRocksSha256|host=windows-x86_64|recipe=official-archive-v2"
if (-not (Test-CacheMarker $luaRocksMarker $luaRocksBuildId) -or
    -not (Test-Path -LiteralPath (Join-Path $luaRocksRoot 'luarocks.exe') -PathType Leaf)) {
    Remove-SafeTree $luaRocksRoot $WorkRoot
    Expand-Archive -LiteralPath (Join-Path $SourceCache $LuaRocksArchive) -DestinationPath $WorkRoot
    if (-not (Test-Path -LiteralPath (Join-Path $luaRocksRoot 'luarocks.exe') -PathType Leaf)) {
        throw 'LuaRocks archive did not contain luarocks.exe'
    }
    Write-CacheMarker $luaRocksMarker $luaRocksBuildId
}
$luaRocks = Join-Path $luaRocksRoot 'luarocks.exe'
$msvc = Initialize-Msvc
Test-NativeRunner
foreach ($spec in $SelectedVersions) {
    $log = Join-Path $EvidenceDir "$HostLabel-lua-$($spec.Version).log"
    $previousTemp, $previousTmp = $env:TEMP, $env:TMP
    try {
        $versionTemp = Assert-SafeRoot (Join-Path $previousTemp "luainstaller-test-$($spec.Version)-$PID")
        $null = [IO.Directory]::CreateDirectory($versionTemp)
        $env:TEMP, $env:TMP = $versionTemp, $versionTemp
        $result = Run-Version $spec $msvc $luaRocks 2>&1 | Tee-Object -FilePath $log
        $result | Select-Object -Last 1
    } catch {
        $_ | Out-String | Add-Content -LiteralPath $log
        Get-Content -LiteralPath $log
        throw
    } finally {
        $env:TEMP, $env:TMP = $previousTemp, $previousTmp
    }
}
