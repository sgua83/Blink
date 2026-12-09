[CmdletBinding()]
param(
    [string]$SourceRoot = (Join-Path $PSScriptRoot '../..'),
    [string]$BootstrapSdk = $env:BLINK_BOOTSTRAP_SDK,
    [string]$OutputDirectory,
    [ValidateSet('Runtime', 'Linker', 'Compiler')]
    [string]$Role = 'Compiler'
)

$ErrorActionPreference = 'Stop'
$SourceRoot = (Resolve-Path -LiteralPath $SourceRoot).ProviderPath
if (!$BootstrapSdk) {
    $BootstrapSdk = Join-Path $env:ProgramFiles 'Blink'
}
$BootstrapSdk = (Resolve-Path -LiteralPath $BootstrapSdk).ProviderPath
if (!$OutputDirectory) {
    $OutputDirectory = Join-Path $SourceRoot 'Saved/BlinkNative'
}
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
[IO.Directory]::CreateDirectory($OutputDirectory) | Out-Null

function Invoke-SeedTool {
    param([string]$File, [string[]]$Arguments)
    & $File @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$File exited with $LASTEXITCODE"
    }
}

$driver = Join-Path $OutputDirectory ([IO.Path]::GetRandomFileName())
[IO.Directory]::CreateDirectory($driver) | Out-Null
$compilerSource = Join-Path $SourceRoot 'crates/blanguage/src'
$library = Join-Path $SourceRoot 'library'
Copy-Item -LiteralPath $compilerSource -Destination $driver -Recurse
$driverSource = Join-Path $driver 'src'
Copy-Item -LiteralPath (Join-Path $library 'blink') -Destination $driverSource -Recurse

$workers = [Environment]::ProcessorCount.ToString([Globalization.CultureInfo]::InvariantCulture)
$object = Join-Path $driver 'bootstrap.obj'
$program = Join-Path $driver 'bootstrap.exe'
$seedCompiler = Join-Path $BootstrapSdk 'bin/bc.exe'
$seedLinker = Join-Path $BootstrapSdk 'bin/blink.exe'
$seedVersion = [IO.File]::Open((Join-Path $BootstrapSdk 'VERSION'), [IO.FileMode]::Open,
    [IO.FileAccess]::Read, [IO.FileShare]::Read)
try {
    Write-Output "BOOTSTRAP SDK $BootstrapSdk"
    Invoke-SeedTool $seedCompiler @('--jobs', $workers, '-c', (Join-Path $driverSource 'bootstrap/bootstrap_entry.b'),
        '-I', $driverSource, '-o', $object)
    Invoke-SeedTool $seedLinker @($object, '-o', $program)
    Invoke-SeedTool $program @($Role.ToLowerInvariant(), $BootstrapSdk, $library, $compilerSource, $OutputDirectory,
        (Join-Path $compilerSource 'bootstrap/bootstrap-modules.tsv'), $workers)
} finally {
    $seedVersion.Dispose()
}

$libraries = @('blink_value_format.lib')
if ($Role -ne 'Runtime') { $libraries += 'blink_compiled_targets.lib' }
if ($Role -eq 'Compiler') { $libraries += 'blink_compiler_bootstrap.lib' }

$native = Join-Path $SourceRoot 'crates/blanguage/native'
[IO.Directory]::CreateDirectory($native) | Out-Null
foreach ($name in $libraries) {
    [IO.File]::Copy((Join-Path $OutputDirectory $name), (Join-Path $native $name), $true)
}
