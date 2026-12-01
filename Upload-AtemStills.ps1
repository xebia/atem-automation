[CmdletBinding()]
param(
    [switch]$CheckOnly,
    [string]$ConfigPath,
    [ValidatePattern('^(all|[1-9][0-9]*)$')]
    [string]$Switcher = 'all'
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
    if ($PSBoundParameters.ContainsKey('Switcher')) { $arguments += @('-Switcher', $Switcher) }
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
        if ($line -notmatch '^([A-Z0-9_]+)=(.*)$') {
            throw "Invalid configuration line in ${ConfigPath}: $line"
        }
        $key = $Matches[1]
        $value = $Matches[2].Trim()
        if ($key -notin @('ATEM_ADDRESS', 'ATEM_ADDRESSES', 'IMAGE_FOLDER') -and
            $key -notmatch '^ATEM_[1-9][0-9]*_(ADDRESS|IMAGE_FOLDER)$') {
            throw "Unknown configuration key: $key"
        }
        if ($config.ContainsKey($key) -or -not $value) {
            throw "Configuration key $key is empty or duplicated."
        }
        $config[$key] = $value
    }
    $indices = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($key in $config.Keys) {
        if ($key -match '^ATEM_([1-9][0-9]*)_(ADDRESS|IMAGE_FOLDER)$') {
            $index = 0
            if (-not [int]::TryParse($Matches[1], [ref]$index)) {
                throw "Switcher number is too large: $key"
            }
            [void]$indices.Add($index)
        }
    }
    $targets = [System.Collections.Generic.List[object]]::new()
    if ($indices.Count -gt 0) {
        if ($config.ContainsKey('ATEM_ADDRESS') -or $config.ContainsKey('ATEM_ADDRESSES') -or $config.ContainsKey('IMAGE_FOLDER')) {
            throw 'Do not mix numbered switcher settings with shared switcher settings.'
        }
        foreach ($index in ($indices | Sort-Object)) {
            $addressKey = "ATEM_${index}_ADDRESS"
            $folderKey = "ATEM_${index}_IMAGE_FOLDER"
            if (-not $config.ContainsKey($addressKey) -or -not $config.ContainsKey($folderKey)) {
                throw "Switcher $index requires both $addressKey and $folderKey."
            }
            if ($config[$addressKey].Contains(',')) {
                throw "$addressKey must contain only one switcher address."
            }
            $targets.Add([pscustomobject]@{ Number = $index; Address = $config[$addressKey]; ImageFolder = $config[$folderKey] })
        }
    }
    else {
        if (-not $config.ContainsKey('IMAGE_FOLDER')) { throw 'Missing configuration key: IMAGE_FOLDER' }
        $hasSingleAddress = $config.ContainsKey('ATEM_ADDRESS')
        $hasMultipleAddresses = $config.ContainsKey('ATEM_ADDRESSES')
        if ($hasSingleAddress -eq $hasMultipleAddresses) {
            throw 'Specify either ATEM_ADDRESS or ATEM_ADDRESSES, but not both.'
        }
        $addressValue = if ($hasSingleAddress) { $config['ATEM_ADDRESS'] } else { $config['ATEM_ADDRESSES'] }
        $addresses = @($addressValue.Split(',') | ForEach-Object { $_.Trim() })
        if ($hasSingleAddress -and $addresses.Count -ne 1) {
            throw 'Use ATEM_ADDRESSES for multiple switchers.'
        }
        foreach ($address in $addresses) {
            if (-not $address) { throw 'ATEM_ADDRESSES contains an empty address.' }
            $targets.Add([pscustomobject]@{ Number = $targets.Count + 1; Address = $address; ImageFolder = $config['IMAGE_FOLDER'] })
        }
    }

    $seenAddresses = @{}
    foreach ($target in $targets) {
        if ($seenAddresses.ContainsKey($target.Address)) { throw "Duplicate switcher address: $($target.Address)" }
        $seenAddresses[$target.Address] = $true
    }

    if ($Switcher -ne 'all') {
        $number = 0
        if (-not [int]::TryParse($Switcher, [ref]$number)) {
            throw "Switcher number is too large: $Switcher"
        }
        $targets = @($targets | Where-Object { $_.Number -eq $number })
        if ($targets.Count -eq 0) { throw "Switcher $Switcher is not configured." }
    }

    Add-Type -Path (Join-Path $PSScriptRoot 'AtemStillUploader.cs') -ReferencedAssemblies 'System.Drawing'
    $failedAddresses = [System.Collections.Generic.List[string]]::new()
    foreach ($target in $targets) {
        $address = $target.Address
        $message = "Processing switcher $($target.Number) ($address)."
        Write-Output $message
        Add-Content -LiteralPath $logPath -Value "$(Get-Date -Format o) $message"
        try {
            [AtemAutomation.Uploader]::Run(
                $address,
                $target.ImageFolder,
                $logPath,
                $CheckOnly.IsPresent
            )
            Add-Content -LiteralPath $logPath -Value "$(Get-Date -Format o) Completed switcher $address."
        }
        catch {
            $failedAddresses.Add($address)
            $message = "Switcher ${address} failed: $($_.Exception)"
            Add-Content -LiteralPath $logPath -Value "$(Get-Date -Format o) ERROR: $message"
            Write-Error $message -ErrorAction Continue
        }
    }
    if ($failedAddresses.Count -gt 0) {
        throw "Failed switchers: $($failedAddresses -join ', '). See the log for details."
    }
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
