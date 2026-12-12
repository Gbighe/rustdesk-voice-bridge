#Requires -Version 7.0
param([string]$Configuration = (Join-Path $env:LOCALAPPDATA 'RustDeskVoiceBridge\config.json'))

$ErrorActionPreference = 'Stop'
$controlFile = Join-Path $PSScriptRoot 'CapraLink.ps1'
Add-Type -Path (Join-Path $PSScriptRoot 'AudioSession.cs')

$settings = Get-Content -LiteralPath $Configuration -Raw | ConvertFrom-Json
$microphone = $settings.captureEndpoint
$dictation = $settings.dictationExe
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
        if ([AudioSessionProbe]::MatchesProcessImage($id, $dictation)) { return $true }
    }
    return $false
}

$remoteCommand = 'exec /usr/bin/env python3 "$HOME/Library/Application Support/RustDeskVoiceBridge/microphone-lease.py" --standby'

function Start-Controller {
    $start = [Diagnostics.ProcessStartInfo]::new($ssh)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardInputEncoding = [Text.UTF8Encoding]::new($false)
    foreach ($arg in @('-T','-o','BatchMode=yes','-o','StrictHostKeyChecking=yes','-o','ConnectTimeout=3',
                        '-o','ServerAliveInterval=3','-o','ServerAliveCountMax=2',$sshHost,$remoteCommand)) {
        $start.ArgumentList.Add($arg)
    }
    $process = [Diagnostics.Process]::Start($start)
    $process.StandardInput.NewLine = "`n"
    $process.StandardInput.AutoFlush = $true
    return @{
        Process = $process; Line = $process.StandardOutput.ReadLineAsync()
        Errors = $process.StandardError.ReadToEndAsync(); Ready = $false
    }
}

function Close-Controller($controller) {
    if (!$controller) { return }
    try {
        $controller.Process.StandardInput.Close()
    } catch {} finally {
        if (!$controller.Process.HasExited -and !$controller.Process.WaitForExit(150)) {
            $controller.Process.Kill($true)
        }
        $controller.Process.Dispose()
    }
}

# The audio driver's connect call can block. The recording monitor must still see
# releases and new presses, and keep renewing only the currently held press.
$linkWork = {
    param($controlFile, $settings, $cancel, $admitted, $events)
    $ErrorActionPreference = 'Stop'
    . $controlFile
    $attempted = $false
    try {
        $state = Invoke-CapraControl state
        $peer = @($state.devices | Where-Object { $_.name -eq $settings.peerName -and $_.paired })
        if ($peer.Count -ne 1 -or $state.stats) { throw 'Paired peer unavailable or audio link occupied' }
        $output = $settings.capralinkOutput
        $outputs = (Invoke-CapraControl devices).outputs
        if (@($outputs | Where-Object { $_.id -eq $output -and $_.name -like 'CapraLink Input*' }).Count -ne 1) {
            throw 'Configured virtual playback endpoint unavailable'
        }
        if ($state.settings.input -ne 'none' -or $state.settings.output -ne $output -or $state.settings.auto_reconnect) {
            $null = Invoke-CapraControl patch_settings @{patch=@{input='none';output=$output;auto_reconnect=$false}}
        }
        # Local device checks run while the Mac arbitrates its microphone.
        $gate = [Threading.WaitHandle]::WaitAny(@($cancel.WaitHandle, $admitted.WaitHandle))
        if ($gate -eq 0 -or $cancel.IsSet) { return }
        $attempted = $true
        $null = Invoke-CapraControl connect @{id=$peer[0].id}
        if ($cancel.IsSet) { return }
        $events.Enqueue('connected')
        while (!$cancel.Wait(800)) {
            if (!(Invoke-CapraControl state).stats) { throw 'Audio link ended' }
        }
    } catch {
        if (!$cancel.IsSet) { $events.Enqueue('failed ' + $_.Exception.GetBaseException().Message) }
    } finally {
        if ($attempted) { $null = Invoke-CapraControl disconnect }
    }
}

function Start-Link([long]$number) {
    $cancel = [Threading.ManualResetEventSlim]::new($false)
    $admitted = [Threading.ManualResetEventSlim]::new($false)
    $events = [Collections.Concurrent.ConcurrentQueue[string]]::new()
    $pipeline = [PowerShell]::Create()
    $pipeline.RunspacePool = $pool
    $null = $pipeline.AddScript($linkWork.ToString()).AddArgument($controlFile).AddArgument($settings).AddArgument($cancel).AddArgument($admitted).AddArgument($events)
    try {
        return @{Number=$number; Cancel=$cancel; Admitted=$admitted; Events=$events; Pipeline=$pipeline; Task=$pipeline.BeginInvoke()}
    } catch {
        $pipeline.Dispose()
        $cancel.Dispose(); $admitted.Dispose()
        throw
    }
}

function Close-Link($link) {
    try { $null = $link.Pipeline.EndInvoke($link.Task) }
    catch { Write-BridgeLog "Audio control finished with an error: $($_.Exception.GetBaseException().Message)" }
    finally { $link.Pipeline.Dispose(); $link.Cancel.Dispose(); $link.Admitted.Dispose() }
}

if ((Get-Item -LiteralPath $log -ErrorAction SilentlyContinue).Length -gt 524288) {
    Move-Item -LiteralPath $log -Destination "$log.previous" -Force
}
$clock = [Diagnostics.Stopwatch]::StartNew()
$pool = [RunspaceFactory]::CreateRunspacePool(1,1)
$pool.Open()
# Warm the PowerShell and Windows audio query paths without opening a recording device.
$warm = [PowerShell]::Create()
$warm.RunspacePool = $pool
$null = $warm.AddScript({ param($file) . $file; try { $null = Invoke-CapraControl state; $null = Invoke-CapraControl devices } catch {} }).AddArgument($controlFile)
$warmTask = $warm.BeginInvoke()
$controller = $link = $null
$number = $target = $ready = 0L
$lastSent = -1L
$nextStart = $heartbeat = $pressTime = 0L
$backoff = 350
$held = $audioError = $retried = $false
Write-BridgeLog 'Background monitor started (standby control)'
try {
    while ($true) {
        if ($warm -and $warmTask.IsCompleted) {
            $null = $warm.EndInvoke($warmTask); $warm.Dispose(); $warm = $null
        }
        $now = $clock.ElapsedMilliseconds
        try { $recording = Test-Recording; $audioError = $false }
        catch {
            if (!$audioError) { Write-BridgeLog 'Unable to query capture endpoint' }
            $audioError = $true; $recording = $false
        }
        if ($recording -ne $held) {
            $held = $recording
            if ($held) {
                $number++; $target = $number; $pressTime = $now
                $retried = $false; $nextStart = 0
                Write-BridgeLog "Dictation started capture $target"
            } else {
                $target = 0L
                Write-BridgeLog 'Bridge capture ended'
            }
        }

        if ($link) {
            if ($link.Number -ne $target) { $link.Cancel.Set() }
            $event = ''
            while ($link.Events.TryDequeue([ref]$event)) {
                if ($link.Number -ne $target) { continue }
                if ($event -eq 'connected') {
                    Write-BridgeLog "Audio link connected $target after $($now - $pressTime) ms"
                } else {
                    Write-BridgeLog "Audio link $target $event"
                    if (!$retried) { $retried = $true; $number++; $target = $number }
                    else { $target = 0L }
                }
            }
            if ($link.Task.IsCompleted) { Close-Link $link; $link = $null }
        }

        try {
            if (!$controller -and $now -ge $nextStart) {
                $controller = Start-Controller
                $lastSent = -1L; $ready = 0L; $opened = $now
            }
            if ($controller) {
                if ($controller.Process.HasExited) { throw 'Control channel closed' }
                if (!$controller.Ready -and $now - $opened -gt 6000) { throw 'Control startup timed out' }
                while ($controller.Line.IsCompleted) {
                    $message = $controller.Line.GetAwaiter().GetResult()
                    if ($null -eq $message) { throw 'Control channel closed' }
                    if ($message -eq 'standby') {
                        $controller.Ready = $true; $backoff = 350
                        Write-BridgeLog 'Mac control ready'
                    } elseif ($message -match '^(ready|busy|expired|failed|idle) ([1-9][0-9]*)$') {
                        $reply = $Matches[1]; $replyNumber = [long]$Matches[2]
                        if ($replyNumber -eq $target) {
                            if ($reply -eq 'ready') {
                                $ready = $target
                                Write-BridgeLog "Mac microphone ready $target after $($now - $pressTime) ms"
                            } else {
                                Write-BridgeLog "Mac microphone $reply $target"
                                if ($reply -in 'expired','failed' -and !$retried) {
                                    $retried = $true; $number++; $target = $number
                                } else { $target = 0L }
                            }
                        }
                    } else { throw 'Unrecognized control response' }
                    $controller.Line = $controller.Process.StandardOutput.ReadLineAsync()
                }
                if ($controller.Ready -and ($lastSent -ne $target -or ($target -and $now -ge $heartbeat))) {
                    $controller.Process.StandardInput.WriteLine([string]$target)
                    $lastSent = $target; $heartbeat = $now + 150
                }
                if ($controller.Ready -and $target -and !$link) { $link = Start-Link $target }
                if ($link -and $target -eq $link.Number -and $ready -eq $target) {
                    $link.Admitted.Set(); $ready = 0L
                }
            }
        } catch {
            if ($link) { $link.Cancel.Set() }
            if ($target) { $number++; $target = $number }
            Close-Controller $controller; $controller = $null; $ready = 0L
            Write-BridgeLog "Mac control unavailable: $($_.Exception.GetBaseException().Message)"
            $nextStart = $now + $backoff; $backoff = [Math]::Min(30000,2 * $backoff)
        }
        Start-Sleep -Milliseconds 30
    }
} finally {
    if ($link) { $link.Cancel.Set() }
    Close-Controller $controller
    if ($link) { Close-Link $link }
    if ($warm) { $warm.Dispose() }
    $pool.Dispose()
}
