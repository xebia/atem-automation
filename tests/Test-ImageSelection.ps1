$ErrorActionPreference = 'Stop'
Add-Type -Path (Join-Path $PSScriptRoot '..\AtemStillUploader.cs') -ReferencedAssemblies 'System.Drawing'

$testDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ("atem-selection-" + [guid]::NewGuid())
$log = Join-Path $testDirectory 'test.log'
New-Item -ItemType Directory -Path $testDirectory | Out-Null

try {
    foreach ($name in @('setup_1.1.png', 'setup_1.2.png', 'setup_1.10.png', 'setup_1.40.png', 'setup_1.41.png', 'other.png')) {
        [System.IO.File]::WriteAllText((Join-Path $testDirectory $name), '')
    }

    $images = [AtemAutomation.Uploader]::FindImages($testDirectory, 40, $log)
    if (($images.Keys -join ',') -ne '0,1,9,39') {
        throw "Unexpected slot selection: $($images.Keys -join ',')"
    }
    if ((Get-Content -LiteralPath $log -Raw) -notmatch 'setup_1\.41\.png') {
        throw 'The skipped image was not reported.'
    }

    $duplicate = Join-Path $testDirectory 'setup_1.02.png'
    [System.IO.File]::WriteAllText($duplicate, '')
    $failed = $false
    try { [void][AtemAutomation.Uploader]::FindImages($testDirectory, 40, $log) }
    catch { $failed = $_.Exception.ToString().Contains('Multiple images specify slot 2') }
    if (-not $failed) { throw 'Duplicate slot numbers must be rejected.' }
    Remove-Item -LiteralPath $duplicate

    $zero = Join-Path $testDirectory 'setup_1.0.png'
    [System.IO.File]::WriteAllText($zero, '')
    $failed = $false
    try { [void][AtemAutomation.Uploader]::FindImages($testDirectory, 40, $log) }
    catch { $failed = $_.Exception.ToString().Contains('slots start at 1') }
    if (-not $failed) { throw 'Slot zero must be rejected.' }
    Remove-Item -LiteralPath $zero

    $emptyDirectory = Join-Path $testDirectory 'no-available-images'
    New-Item -ItemType Directory -Path $emptyDirectory | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $emptyDirectory 'setup_1.41.png'), '')
    $failed = $false
    try { [void][AtemAutomation.Uploader]::FindImages($emptyDirectory, 40, $log) }
    catch { $failed = $_.Exception.ToString().Contains('No images match') }
    if (-not $failed) { throw 'No available images must be reported as an error.' }

    Write-Output 'Image selection tests passed.'
}
finally {
    Remove-Item -LiteralPath $testDirectory -Recurse -Force
}
