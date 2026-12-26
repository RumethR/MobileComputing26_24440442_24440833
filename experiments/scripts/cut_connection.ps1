# Cuts the connection once per upload at the same point of the file (M3).
#
# It watches the file arriving in the storage folder. When -Percent of it is
# there, it blocks the app's port in Windows Firewall for -Seconds. To the phone
# that looks like lost Wi-Fi: packets stop and there is no error. Leave it
# running for all M3 runs. Ctrl+C stops it and always unblocks the port.
#
# Needs PowerShell opened as administrator:
#   powershell -ExecutionPolicy Bypass -File experiments\scripts\cut_connection.ps1 `
#     -Storage <storage folder> -SizeBytes <size of the video> -Out <cuts.csv>
#
# -DryRun only watches and records. It blocks nothing and needs no administrator.
param(
    [Parameter(Mandatory)][string]$Storage,
    [Parameter(Mandatory)][long]$SizeBytes,
    [Parameter(Mandatory)][string]$Out,
    [int]$Percent = 50,
    [int]$Seconds = 20,
    [int]$Port = 5000,
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
$rule = 'Photo Bridge M3 cut'

if (-not (Test-Path -LiteralPath $Storage)) { throw "Folder not found: $Storage" }
if (-not $DryRun) {
    $me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Open PowerShell as administrator, or use -DryRun.'
    }
    if (Get-NetFirewallProfile | Where-Object { -not $_.Enabled }) {
        Write-Warning 'Windows Firewall is off for some networks. The cut only works where it is on.'
    }
}

# Folder listings show an old size while a file is still being written, so the
# file itself is asked. The sharing flags let the app rename or delete it.
function Get-ArrivedBytes($path) {
    try {
        $f = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite, Delete')
        try { $f.Length } finally { $f.Dispose() }
    } catch { 0L }
}

# Chunked: incomplete\<upload id>.part. Whole: <request id>-<n>.part, where a
# second try gets a new n. Both tries are one upload, so n is left out.
function Get-UploadId($file) { $file.BaseName -replace '^([0-9a-f]{32})-\d+$', '$1' }

function Get-PartFiles {
    foreach ($dir in $Storage, (Join-Path $Storage 'incomplete')) {
        if (Test-Path -LiteralPath $dir) {
            Get-ChildItem -LiteralPath $dir -Filter '*.part' -File -ErrorAction SilentlyContinue
        }
    }
}

function Set-Cut([bool]$on) {
    if ($DryRun) { return }
    $value = if ($on) { 'yes' } else { 'no' }
    # The rule exists already and is only switched, because creating one is slow.
    netsh advfirewall firewall set rule name="$rule" new enable=$value | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not switch the firewall rule.' }
}

function Get-UtcNow { [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.ffffffZ') }

$done = @{}
Get-PartFiles | ForEach-Object { $done[(Get-UploadId $_)] = $true }
if (-not (Test-Path -LiteralPath $Out)) {
    'id,size_bytes,bytes_at_cut,blocked_utc,restored_utc' | Out-File -LiteralPath $Out -Encoding ascii
}

try {
    if (-not $DryRun) {
        Remove-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue
        New-NetFirewallRule -DisplayName $rule -Direction Inbound -Action Block `
            -Protocol TCP -LocalPort $Port -Enabled False | Out-Null
    }
    $target = [long]($SizeBytes * $Percent / 100)
    Write-Host "Waiting for uploads. Cutting each at $target of $SizeBytes bytes. Ctrl+C stops."
    while ($true) {
        foreach ($file in @(Get-PartFiles)) {
            $id = Get-UploadId $file
            if ($done[$id] -or (Get-ArrivedBytes $file.FullName) -lt $target) { continue }
            $done[$id] = $true
            Set-Cut $true
            $blocked = Get-UtcNow
            # Read after blocking: this is where the file really stopped.
            $bytes = Get-ArrivedBytes $file.FullName
            Write-Host ("Cut at {0:N1}% for $Seconds seconds." -f (100 * $bytes / $SizeBytes))
            Start-Sleep -Seconds $Seconds
            Set-Cut $false
            $restored = Get-UtcNow
            "$id,$SizeBytes,$bytes,$blocked,$restored" | Out-File -LiteralPath $Out -Append -Encoding ascii
            Write-Host 'Connection is back. Waiting for the next upload.'
        }
        Start-Sleep -Milliseconds 50
    }
} finally {
    if (-not $DryRun) {
        Remove-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue
        Write-Host 'The port is open again.'
    }
}
