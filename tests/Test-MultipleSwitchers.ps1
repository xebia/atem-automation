$ErrorActionPreference = 'Stop'
if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne 'MTA') {
    throw 'Run this test in Windows PowerShell with -MTA.'
}

Microsoft.PowerShell.Utility\Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
namespace AtemAutomation {
    public static class Uploader {
        public static readonly List<string> Calls = new List<string>();
        public static void Run(string address, string folder, string logPath, bool checkOnly) {
            Calls.Add(address + "|" + folder + "|" + checkOnly);
            if (address == "broken") throw new InvalidOperationException("Simulated connection failure.");
        }
    }
}
'@
function Add-Type {
    param($Path, $ReferencedAssemblies)
}

$directory = Join-Path ([System.IO.Path]::GetTempPath()) ("atem-multiple-" + [guid]::NewGuid())
$configPath = Join-Path $directory 'settings.txt'
$scriptPath = Join-Path $PSScriptRoot '..\Upload-AtemStills.ps1'
$originalLocalAppData = $env:LOCALAPPDATA
New-Item -ItemType Directory -Path $directory | Out-Null
$env:LOCALAPPDATA = $directory

function Invoke-Scenario([string]$settings, [string]$selectedSwitcher = '') {
    [System.IO.File]::WriteAllText($configPath, $settings)
    [AtemAutomation.Uploader]::Calls.Clear()
    $global:LASTEXITCODE = 0
    $parameters = @{ ConfigPath = $configPath; CheckOnly = $true }
    if ($selectedSwitcher) { $parameters['Switcher'] = $selectedSwitcher }
    $output = & $scriptPath @parameters 2>&1 | Out-String
    return [pscustomobject]@{
        ExitCode = $global:LASTEXITCODE
        Calls = @([AtemAutomation.Uploader]::Calls)
        Output = $output
    }
}

try {
    $single = Invoke-Scenario "ATEM_ADDRESS=first`nIMAGE_FOLDER=C:\images"
    if ($single.ExitCode -ne 0 -or ($single.Calls -join ',') -ne 'first|C:\images|True') {
        throw "The legacy single-switcher setting failed: $($single.Output)"
    }

    $multiple = Invoke-Scenario "ATEM_ADDRESSES= first, second `nIMAGE_FOLDER=C:\images"
    if ($multiple.ExitCode -ne 0 -or ($multiple.Calls -join ',') -ne 'first|C:\images|True,second|C:\images|True') {
        throw "Multiple switchers were not processed in order: $($multiple.Output)"
    }

    $separate = Invoke-Scenario "ATEM_2_ADDRESS=second`nATEM_2_IMAGE_FOLDER=C:\second images`nATEM_1_ADDRESS=first`nATEM_1_IMAGE_FOLDER=C:\first images"
    if ($separate.ExitCode -ne 0 -or ($separate.Calls -join ',') -ne 'first|C:\first images|True,second|C:\second images|True') {
        throw "Different folders were not passed to the correct switchers: $($separate.Output)"
    }

    $numberedSettings = "ATEM_1_ADDRESS=broken`nATEM_1_IMAGE_FOLDER=C:\first`nATEM_2_ADDRESS=working`nATEM_2_IMAGE_FOLDER=C:\second"
    $selected = Invoke-Scenario $numberedSettings '2'
    if ($selected.ExitCode -ne 0 -or ($selected.Calls -join ',') -ne 'working|C:\second|True') {
        throw "Selecting switcher 2 did not skip switcher 1: $($selected.Output)"
    }

    $selectedShared = Invoke-Scenario "ATEM_ADDRESSES=first,second`nIMAGE_FOLDER=C:\images" '2'
    if ($selectedShared.ExitCode -ne 0 -or ($selectedShared.Calls -join ',') -ne 'second|C:\images|True') {
        throw "Shared settings did not select the second address: $($selectedShared.Output)"
    }

    $all = Invoke-Scenario "ATEM_ADDRESSES=first,second`nIMAGE_FOLDER=C:\images" 'all'
    if ($all.ExitCode -ne 0 -or ($all.Calls -join ',') -ne 'first|C:\images|True,second|C:\images|True') {
        throw "Explicit all did not select both switchers: $($all.Output)"
    }

    $missing = Invoke-Scenario $numberedSettings '3'
    if ($missing.ExitCode -ne 1 -or $missing.Calls.Count -ne 0 -or $missing.Output -notmatch 'Switcher 3 is not\s+configured') {
        throw "An unconfigured switcher was not rejected: $($missing.Output)"
    }

    $numberedFailure = Invoke-Scenario "ATEM_1_ADDRESS=broken`nATEM_1_IMAGE_FOLDER=C:\first`nATEM_2_ADDRESS=working`nATEM_2_IMAGE_FOLDER=C:\second"
    if ($numberedFailure.ExitCode -ne 1 -or ($numberedFailure.Calls -join ',') -ne 'broken|C:\first|True,working|C:\second|True') {
        throw "A failed switcher prevented the other folder from being processed: $($numberedFailure.Output)"
    }

    $failure = Invoke-Scenario "ATEM_ADDRESSES=broken,working`nIMAGE_FOLDER=C:\images"
    if ($failure.ExitCode -ne 1 -or ($failure.Calls -join ',') -ne 'broken|C:\images|True,working|C:\images|True' -or
        $failure.Output -notmatch 'Failed switchers:\s*broken') {
        throw "Failure exit code: $($failure.ExitCode); calls: $($failure.Calls -join ','); output: $($failure.Output)"
    }
    $log = Get-Content -LiteralPath (Join-Path $directory 'AtemAutomation\upload.log') -Raw
    if ($log -notmatch '(?s)Switcher broken failed:.*Simulated connection failure' -or $log -notmatch 'Completed switcher working') {
        throw 'Individual switcher results were not logged.'
    }

    foreach ($settings in @(
        "ATEM_ADDRESSES=first,,second`nIMAGE_FOLDER=C:\images",
        "ATEM_ADDRESSES=first,FIRST`nIMAGE_FOLDER=C:\images",
        "ATEM_ADDRESS=first`nATEM_ADDRESSES=second`nIMAGE_FOLDER=C:\images",
        "ATEM_1_ADDRESS=first`nATEM_1_IMAGE_FOLDER=C:\first`nATEM_2_ADDRESS=second",
        "ATEM_1_ADDRESS=first`nATEM_1_IMAGE_FOLDER=C:\first`nATEM_2_ADDRESS=FIRST`nATEM_2_IMAGE_FOLDER=C:\second",
        "ATEM_1_ADDRESS=first`nATEM_1_IMAGE_FOLDER=C:\first`nATEM_ADDRESS=second`nIMAGE_FOLDER=C:\second"
    )) {
        $invalid = Invoke-Scenario $settings
        if ($invalid.ExitCode -ne 1 -or $invalid.Calls.Count -ne 0) {
            throw "Invalid settings were not rejected before connecting: $($invalid.Output)"
        }
    }

    Write-Output 'Multiple-switcher tests passed.'
}
finally {
    $env:LOCALAPPDATA = $originalLocalAppData
    Remove-Item -LiteralPath $directory -Recurse -Force
}
