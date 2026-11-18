#Requires -Version 7.0
param([string]$Configuration = (Join-Path $env:LOCALAPPDATA 'RustDeskVoiceBridge\config.json'))

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'CapraLink.ps1')
Add-Type -Path (Join-Path $PSScriptRoot 'AudioSession.cs')

$settings = Get-Content -LiteralPath $Configuration -Raw | ConvertFrom-Json
$microphone = $settings.captureEndpoint
$dictation = $settings.dictationExe
$engine = $settings.capralinkExe
$sshHost = $settings.sshHost
$ssh = Join-Path $env:WINDIR 'System32\OpenSSH\ssh.exe'
$log = Join-Path (Split-Path -Parent $Configuration) 'bridge.log'

if ($sshHost -notmatch '^[a-z0-9][a-z0-9_.-]*$') { throw 'Use a host name or an OpenSSH host alias' }
if ($microphone -notmatch '^\{0\.0\.1\.00000000\}\.\{[a-f0-9-]{36}\}$') { throw 'Select a Windows capture endpoint identifier' }

function Write-BridgeLog([string]$Message) {
    Add-Content -LiteralPath $log -Value "$(Get-Date -Format o) $Message" -Encoding utf8
}

function Test-Recording {
    foreach ($id in [AudioSessionProbe]::ActiveProcesses($microphone)) {
        $process = Get-Process -Id $id -ErrorAction SilentlyContinue
        if ($process) {
            try { if ($process.Path -eq $dictation) { return $true } }
            finally { $process.Dispose() }
        }
    }
    return $false
}

function Start-MacLease {
    $start = [Diagnostics.ProcessStartInfo]::new($ssh)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $remote = 'exec /usr/bin/env python3 "$HOME/Library/Application Support/RustDeskVoiceBridge/microphone-lease.py"'
    foreach ($argument in @('-T','-o','BatchMode=yes','-o','StrictHostKeyChecking=yes','-o','ConnectTimeout=3',$sshHost,$remote)) {
        $start.ArgumentList.Add($argument)
    }
    return [Diagnostics.Process]::Start($start)
}

function Stop-AudioLink {
    $start = [Diagnostics.ProcessStartInfo]::new($engine)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.ArgumentList.Add('--disconnect')
    $process = [Diagnostics.Process]::Start($start)
    try {
        $process.StandardInput.Close()
        if (!$process.WaitForExit(700)) { $process.Kill($true); $process.WaitForExit() }
    } finally { $process.Dispose() }
}

function Invoke-Recording {
    $state = Invoke-CapraControl state
    $peer = @($state.devices | Where-Object { $_.name -eq $settings.peerName -and $_.paired })
    if ($peer.Count -ne 1) { throw 'Expected one paired Mac with the configured name' }
    if ($state.stats) { throw 'Disconnect the existing CapraLink session before using the bridge' }

    $output = $settings.capralinkOutput
    $outputs = (Invoke-CapraControl devices).outputs
    if (@($outputs | Where-Object { $_.id -eq $output -and $_.name -like 'CapraLink Input*' }).Count -ne 1) {
        throw 'The configured virtual playback endpoint is unavailable'
    }
    if ($state.settings.input -ne 'none' -or $state.settings.output -ne $output -or $state.settings.auto_reconnect) {
        $null = Invoke-CapraControl patch_settings @{patch=@{input='none';output=$output;auto_reconnect=$false}}
    }

    $lease = Start-MacLease
    $errors = $lease.StandardError.ReadToEndAsync()
    $connectionRequested = $false
    try {
        $reply = $lease.StandardOutput.ReadLineAsync()
        if (!$reply.Wait(3600)) { throw 'Mac microphone request timed out' }
        if ($reply.Result -eq 'busy') { Write-BridgeLog 'Mac local recording is active'; return }
        if ($reply.Result -ne 'ready') { throw 'Mac microphone request was refused' }
        if (!(Test-Recording)) { return }

        $lease.StandardInput.WriteLine('.')
        $lease.StandardInput.Flush()
        $connectionRequested = $true
        $null = Invoke-CapraControl connect @{id=$peer[0].id}
        Write-BridgeLog 'Audio link connected'
        while (!$lease.HasExited -and (Test-Recording)) {
            $lease.StandardInput.WriteLine('.')
            $lease.StandardInput.Flush()
            Start-Sleep -Milliseconds 125
        }
    } finally {
        try { $lease.StandardInput.Close() } catch {}
        try { if ($connectionRequested) { Stop-AudioLink } } finally {
            if (!$lease.WaitForExit(800)) { $lease.Kill($true); $lease.WaitForExit() }
            $details = $errors.GetAwaiter().GetResult().Trim()
            if ($details) { Write-BridgeLog "Mac request error: $details" }
            $lease.Dispose()
        }
    }
}

if ((Get-Item -LiteralPath $log -ErrorAction SilentlyContinue).Length -gt 524288) {
    Move-Item -LiteralPath $log -Destination "$log.previous" -Force
}
Write-BridgeLog 'Background monitor started'
$wasRecording = $false
$audioError = $false
while ($true) {
    try {
        $recording = Test-Recording
        $audioError = $false
    } catch {
        if (!$audioError) { Write-BridgeLog "Audio endpoint query failed: $($_.Exception.Message)" }
        $audioError = $true
        $wasRecording = $true
        Start-Sleep -Seconds 1
        continue
    }
    if ($recording -and !$wasRecording) {
        Write-BridgeLog 'Dictation app started capture'
        try { Invoke-Recording } catch { Write-BridgeLog "Bridge request failed: $($_.Exception.Message)" }
        Write-BridgeLog 'Bridge capture ended'
    }
    $wasRecording = $recording
    Start-Sleep -Milliseconds 125
}
