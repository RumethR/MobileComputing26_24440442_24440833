# Empties the edge node between the automatic runs of the phone.
#
# After each run the phone sends its log as m1_phone_log.csv. When that file is
# there, this script deletes the received photos and moves the log to -Results.
# The phone starts the next run when nothing is stored any more.
#
#   powershell -ExecutionPolicy Bypass -File experiments\scripts\clear_between_runs.ps1 `
#     -Storage <storage folder> -Results <results folder>
#
# It only deletes files that the app itself listed in photo_bridge_index.txt.
# Nothing is deleted before the phone asks. Ctrl+C stops it.
param(
    [Parameter(Mandatory)][string]$Storage,
    [Parameter(Mandatory)][string]$Results,
    [string]$LogName = 'm1_phone_log.csv'
)
$ErrorActionPreference = 'Stop'
foreach ($dir in $Storage, $Results) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { throw "Folder not found: $dir" }
}
$log = Join-Path $Storage $LogName
$index = Join-Path $Storage 'photo_bridge_index.txt'

# Keeps Windows awake while the script runs.
$power = Add-Type -Name Power -Namespace PhotoBridge -PassThru -MemberDefinition `
    '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);'
[void]$power::SetThreadExecutionState([uint32]2147483649)

function Clear-ReceivedPhotos {
    $count = 0
    $lines = [IO.File]::ReadAllLines($index, [Text.Encoding]::UTF8)
    foreach ($line in $lines) {
        if ($line -notmatch '^[0-9a-f]{64} (.+)$') { continue }
        $name = $Matches[1]
        # The app only stores plain names, so anything else is not its file.
        if ($name -eq $LogName -or $name -ne [IO.Path]::GetFileName($name)) { continue }
        $path = Join-Path $Storage $name
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            Remove-Item -LiteralPath $path -Force
            $count++
        }
    }
    $count
}

Write-Host "Waiting for the phone. Photos in $Storage are deleted after each run. Ctrl+C stops."
$problem = ''
while ($true) {
    try {
        $file = Get-Item -LiteralPath $log -ErrorAction SilentlyContinue
        # The app creates an empty file first and then puts the log in its place.
        if ($file -and $file.Length -gt 0) {
            $deleted = Clear-ReceivedPhotos
            # Last, because the phone waits until this file is gone too.
            Move-Item -LiteralPath $log -Destination (Join-Path $Results $LogName) -Force
            Write-Host ('{0:HH:mm:ss} Deleted {1} photos and saved the phone log.' -f (Get-Date), $deleted)
            $problem = ''
        }
    } catch {
        # Usually a virus scanner that still reads a new file. Try again.
        if ($problem -ne "$_") { $problem = "$_"; Write-Warning $problem }
    }
    Start-Sleep -Milliseconds 500
}
