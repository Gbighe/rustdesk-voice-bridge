#Requires -Version 7.0
#Requires -RunAsAdministrator
param(
    [Parameter(Mandatory)][string]$Configuration
)

$ErrorActionPreference = 'Stop'
$config = Get-Content -LiteralPath $Configuration -Raw | ConvertFrom-Json
foreach ($key in 'sshHost','peerName','captureEndpoint','capralinkOutput','dictationExe','capralinkExe') {
    if ($config.$key -isnot [string] -or [string]::IsNullOrWhiteSpace($config.$key)) { throw "Invalid setting: $key" }
}
if ($config.sshHost -notmatch '^[a-z0-9][a-z0-9_.-]*$') { throw 'Set sshHost to a verified OpenSSH host alias' }
if ($config.captureEndpoint -notmatch '^\{0\.0\.1\.00000000\}\.\{[a-f0-9-]{36}\}$') { throw 'Set captureEndpoint to the Windows recording endpoint identifier' }

foreach ($key in 'dictationExe','capralinkExe') {
    $expanded = [Environment]::ExpandEnvironmentVariables($config.$key)
    if (![IO.Path]::IsPathFullyQualified($expanded)) { throw "$key must be an absolute path" }
    $file = Get-Item -LiteralPath $expanded
    if ($file.PSIsContainer -or $file.Extension -ne '.exe') { throw "$key must refer to an installed executable" }
    $config.$key = $file.FullName
}

$account = [Security.Principal.WindowsIdentity]::GetCurrent().Name
if ((Get-Process -Id $PID).SessionId -eq 0) { throw 'Run this from the signed-in desktop session used for dictation' }
$taskName = 'RustDesk Voice Bridge'
if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) { throw 'Stop and unregister the existing bridge task before reinstalling' }
$installDir = Join-Path $env:ProgramFiles 'RustDesk Voice Bridge'
$userDir = Join-Path $env:LOCALAPPDATA 'RustDeskVoiceBridge'
$null = New-Item -ItemType Directory -Path $installDir,$userDir -Force
foreach ($name in 'Watch.ps1','CapraLink.ps1','AudioSession.cs','RunHidden.vbs') {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $installDir $name)
}
$config | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $userDir 'config.json') -Encoding utf8
$principal = New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Limited
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $account
$options = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
$pwsh = (Get-Command pwsh.exe -ErrorAction Stop).Source
$launcher = Join-Path $installDir 'RunHidden.vbs'
$action = New-ScheduledTaskAction -Execute (Join-Path $env:WINDIR 'System32\wscript.exe') -Argument ('//B //Nologo "{0}" "{1}"' -f $launcher,$pwsh) -WorkingDirectory $installDir
$null = Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $options -Description 'Start the paired Mac microphone when the Windows dictation program records.'
Start-ScheduledTask -TaskName $taskName
Get-ScheduledTask -TaskName $taskName | Select-Object TaskName,State
