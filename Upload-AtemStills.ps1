[CmdletBinding()]
param(
    [switch]$CheckOnly,
    [string]$ConfigPath
)

$ErrorActionPreference = 'Stop'
if (-not [Environment]::Is64BitOperatingSystem) {
    throw 'This uploader requires 64-bit Windows.'
}
if ($PSVersionTable.PSEdition -ne 'Desktop' -or
    -not [Environment]::Is64BitProcess -or
    [System.Threading.Thread]::CurrentThread.ApartmentState -ne 'MTA') {
    $systemDirectory = if ([Environment]::Is64BitProcess) { 'System32' } else { 'Sysnative' }
    $powerShell = Join-Path $env:SystemRoot "$systemDirectory\WindowsPowerShell\v1.0\powershell.exe"
    $arguments = @('-NoProfile', '-MTA', '-File', $PSCommandPath)
    if ($CheckOnly) { $arguments += '-CheckOnly' }
    if ($ConfigPath) { $arguments += @('-ConfigPath', $ConfigPath) }
    & $powerShell @arguments
    exit $LASTEXITCODE
}

if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'atem-settings.txt' }
$logDirectory = Join-Path $env:LOCALAPPDATA 'AtemAutomation'
$logPath = Join-Path $logDirectory 'upload.log'
$mutex = [System.Threading.Mutex]::new($false, 'Local\AtemStillUploader')
$ownsMutex = $false

try {
    New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
    $ownsMutex = $mutex.WaitOne(0)
    if (-not $ownsMutex) {
        throw 'Another ATEM still upload is already running.'
    }
    Add-Content -LiteralPath $logPath -Value "`n$(Get-Date -Format o) Starting ATEM still upload (check only: $CheckOnly)"
    $config = @{}
    foreach ($line in Get-Content -LiteralPath $ConfigPath) {
        $line = $line.Trim()
        if (-not $line -or $line.StartsWith('#')) { continue }
        if ($line -notmatch '^([A-Z_]+)=(.*)$') {
            throw "Invalid configuration line in ${ConfigPath}: $line"
        }
        $key = $Matches[1]
        $value = $Matches[2].Trim()
        if ($key -notin @('ATEM_ADDRESS', 'IMAGE_FOLDER')) {
            throw "Unknown configuration key: $key"
        }
        if ($config.ContainsKey($key) -or -not $value) {
            throw "Configuration key $key is empty or duplicated."
        }
        $config[$key] = $value
    }
    foreach ($key in @('ATEM_ADDRESS', 'IMAGE_FOLDER')) {
        if (-not $config.ContainsKey($key)) { throw "Missing configuration key: $key" }
    }
    Add-Type -Path (Join-Path $PSScriptRoot 'AtemStillUploader.cs') -ReferencedAssemblies 'System.Drawing'
    [AtemAutomation.Uploader]::Run(
        $config['ATEM_ADDRESS'],
        $config['IMAGE_FOLDER'],
        $logPath,
        $CheckOnly.IsPresent
    )
    Add-Content -LiteralPath $logPath -Value "$(Get-Date -Format o) Completed successfully."
}
catch {
    $message = $_.Exception.ToString()
    if (Test-Path -LiteralPath $logDirectory) {
        Add-Content -LiteralPath $logPath -Value "$(Get-Date -Format o) ERROR: $message"
    }
    Write-Error $message -ErrorAction Continue
    exit 1
}
finally {
    if ($ownsMutex) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
