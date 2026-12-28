# Empties the edge node between the automatic runs of the phone.
#
# Before a run the phone sends its log as m1_phone_log.csv (or m2, m3). When
# that file is there, this script deletes the received photos and moves the log
# to -Results. m2_phone_log.half.csv asks to delete every second photo only.
# The phone starts the run when the computer stores what the run needs.
#
#   powershell -ExecutionPolicy Bypass -File experiments\scripts\clear_between_runs.ps1 `
#     -Storage <storage folder> -Results <results folder>
#
# It only deletes files that the app itself listed in photo_bridge_index.txt.
# Nothing is deleted before the phone asks. Ctrl+C stops it.
param(
    [Parameter(Mandatory)][string]$Storage,
    [Parameter(Mandatory)][string]$Results
)
$ErrorActionPreference = 'Stop'
foreach ($dir in $Storage, $Results) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { throw "Folder not found: $dir" }
}
$own = '^m[123]_(phone_log(\.half)?|times)\.csv$'
$index = Join-Path $Storage 'photo_bridge_index.txt'

# Keeps Windows awake while the script runs.
$power = Add-Type -Name Power -Namespace PhotoBridge -PassThru -MemberDefinition `
    '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);'
[void]$power::SetThreadExecutionState([uint32]2147483649)

function Get-ReceivedPhotos {
    $names = foreach ($line in [IO.File]::ReadAllLines($index, [Text.Encoding]::UTF8)) {
        # The app only stores plain names, so anything else is not its file.
        if ($line -match '^[0-9a-f]{64} (.+)$' -and $Matches[1] -notmatch $own -and
            $Matches[1] -eq [IO.Path]::GetFileName($Matches[1])) { $Matches[1] }
    }
    # The index can list a name twice, because deleted photos stay in it.
    foreach ($name in $names | Sort-Object -Unique) {
        $path = Join-Path $Storage $name
        if (Test-Path -LiteralPath $path -PathType Leaf) { $path }
    }
}

# The app creates an empty file first and then puts the real one in its place.
function Get-OwnFiles([string]$pattern) {
    Get-ChildItem -LiteralPath $Storage -File |
        Where-Object { $_.Name -match $pattern -and $_.Length -gt 0 }
}

Write-Host "Waiting for the phone. Photos in $Storage are deleted between runs. Ctrl+C stops."
$problem = ''
$toDelete = $null
while ($true) {
    try {
        foreach ($log in @(Get-OwnFiles '^m[123]_phone_log(\.half)?\.csv$')) {
            # Chosen once per request. Choosing again after an error would
            # delete half of what is left.
            if ($null -eq $toDelete) {
                $photos = @(Get-ReceivedPhotos)
                $toDelete = if ($log.Name -like '*.half.csv') {
                    @(for ($i = 0; $i -lt $photos.Count; $i += 2) { $photos[$i] })
                } else { $photos }
            }
            foreach ($path in $toDelete) {
                if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
            }
            foreach ($file in @(Get-OwnFiles '^m[123]_times\.csv$')) {
                Move-Item -LiteralPath $file.FullName -Destination (Join-Path $Results $file.Name) -Force
            }
            # Last, because the phone waits until this file is gone too.
            $name = $log.Name -replace '\.half', ''
            Move-Item -LiteralPath $log.FullName -Destination (Join-Path $Results $name) -Force
            Write-Host ('{0:HH:mm:ss} Deleted {1} photos and saved {2}.' -f (Get-Date), @($toDelete).Count, $name)
            $toDelete = $null
            $problem = ''
        }
    } catch {
        # Usually a virus scanner that still reads a new file. Try again.
        if ($problem -ne "$_") { $problem = "$_"; Write-Warning $problem }
    }
    Start-Sleep -Milliseconds 500
}
