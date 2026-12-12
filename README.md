# RustDesk Voice Bridge

[简体中文](README.zh-CN.md)

Use a Mac microphone with a Windows dictation app during a RustDesk session. On Windows, the bridge watches for a recording session opened by the configured dictation app on a virtual microphone. On the Mac, CapraLink opens the physical microphone for the duration of that request and releases it when recording ends.

## How it works

RustDesk handles the remote desktop. CapraLink carries audio from the Mac to the Windows playback side of VB-CABLE. The dictation app reads the recording side of the cable. The Windows monitor keeps a key-authenticated OpenSSH control connection ready and reconnects it if it drops. The Mac microphone stays idle between dictations. Each press has its own request number so a late reply cannot start audio for an earlier press.

The Mac declines requests while a local app is recording. It checks for new local recording activity during the connection and disconnects when it sees one. Closure of the control connection or a missed heartbeat also ends capture. This arbitration checks periodically, so simultaneous starts can overlap briefly.

## Requirements

| Windows | Mac |
|---|---|
| Windows 11, PowerShell 7, OpenSSH client and Windows Script Host | macOS 15, Python 3 and Remote Login |
| CapraLink 0.3.1, VB-CABLE and VocoType or another dictation app with distinct recording start and stop | CapraLink 0.3.1 and a physical microphone |

Download the applications and driver directly from their publishers. The bridge uses CapraLink’s local control protocol from the listed release. [CapraLink 0.3.1](https://github.com/CapraAudio/CapraLink/releases/tag/v0.3.1) · [VB-CABLE](https://vb-audio.com/Cable/) · [VocoType](https://vocotype.com/)

## Setup

### Pair and test the audio devices

1. Install CapraLink on both computers. On the Mac, the application bundle is sufficient for sending a physical microphone. Install VB-CABLE on Windows using the vendor instructions. Recheck your normal Windows playback device after installation.
2. Pair the two CapraLink instances and enable their built-in **Run at login** option. Keep the Windows bridge computer as the only paired device on the Mac. Allow CapraLink microphone access on the Mac, then use CapraLink’s microphone test. Disconnect any audio session before setting up the bridge.
3. Select **CABLE Output** as the recording device in the Windows dictation app. For an app that uses the system default, set CABLE Output as the default recording device. Keep **Keep microphone active** off in VocoType so its audio session ends when you release the key.
4. On Windows, configure a key-authenticated OpenSSH alias targeting the Mac. The example configuration uses `mac-voice`. Verify the Mac host key through a trusted channel before accepting it and confirm the alias works without prompts.

```powershell
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes mac-voice '/usr/bin/env python3 --version'
```

### Mac

Run this as the Mac desktop user who paired CapraLink. Select your physical microphone by its exact name from the list.

```sh
python3 macos/microphone-lease.py --list-inputs
python3 macos/microphone-lease.py --install /Applications/CapraLink.app "Your microphone name"
```

If you installed the app under your personal Applications folder, supply that path. The script and configuration are copied to `~/Library/Application Support/RustDeskVoiceBridge`. The process running CapraLink keeps its microphone permission. Make sure the SSH alias can invoke Python and read the selected device before installing the Windows monitor.

```powershell
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes mac-voice 'python3 "$HOME/Library/Application Support/RustDeskVoiceBridge/microphone-lease.py" --check'
```

### Windows

From the release folder, list the Windows recording endpoint and the CapraLink playback destinations.

```powershell
Get-PnpDevice -Class AudioEndpoint -PresentOnly |
    Where-Object FriendlyName -Like 'CABLE Output*' |
    Select-Object FriendlyName, InstanceId

. .\windows\CapraLink.ps1
(Invoke-CapraControl devices).outputs |
    Where-Object name -Like 'CapraLink Input*' |
    Select-Object name, id
```

Copy `windows/config.example.json` to `windows/config.json`. Set `sshHost` to the verified alias and `peerName` to the Mac name shown by CapraLink on Windows. Set `captureEndpoint` to the CABLE Output instance identifier with the leading `SWD\MMDEVAPI\` removed. If CapraLink lists multiple cable playback destinations, use the identifier for the stereo playback endpoint in `capralinkOutput`. Check the two executable paths.

Run the installer in an elevated PowerShell 7 window under the same signed-in Windows account that runs dictation.

```powershell
.\windows\Install.ps1 -Configuration .\windows\config.json
```

The Windows bridge is installed under `Program Files\RustDesk Voice Bridge`. The monitor runs at login using a limited user token. Its settings and log are stored under `%LOCALAPPDATA%\RustDeskVoiceBridge`.

## Upgrade from v0.1.0

1. Finish any active dictation. On the Mac, run the `--install` command above from the new release folder, using the same CapraLink app path and microphone name as before.
2. On Windows, open an elevated PowerShell 7 session in the new release folder and copy both updated files to the existing installation.

```powershell
$bridgeDir = Join-Path $env:ProgramFiles 'RustDesk Voice Bridge'
Copy-Item -LiteralPath '.\windows\AudioSession.cs', '.\windows\Watch.ps1' -Destination $bridgeDir -ErrorAction Stop
```

The existing **RustDesk Voice Bridge** task loads the update at the next Windows sign-in. To apply it in the current session, stop that task, wait for its watcher to exit, then start the task again. The log entry `Mac control ready` confirms the bridge is ready for dictation.

## Verify and stop

1. Connect to Windows through RustDesk and open a scratch text editor. Press and hold the configured Windows dictation shortcut, give the link a moment to open, say a test phrase, and release the shortcut. Verify that the phrase appears in Windows and CapraLink stops using the Mac microphone.
2. With Windows idle, verify you can dictate locally on the Mac. With a Mac recording already active, verify that the Windows request does not receive the Mac audio.
3. If a press produces silence, check the Windows task and event log. `Mac control ready` indicates standby. For each hold, look for `Dictation started capture`, `Mac microphone ready` and `Audio link connected` with the same press number.

```powershell
Get-ScheduledTask -TaskName 'RustDesk Voice Bridge'
Get-Content "$env:LOCALAPPDATA\RustDeskVoiceBridge\bridge.log" -Tail 20
```

Use `Stop-ScheduledTask -TaskName 'RustDesk Voice Bridge'` followed by `Disable-ScheduledTask -TaskName 'RustDesk Voice Bridge'` to stop the monitor and keep it disabled at later sign-ins.

The audio link starts only after the recording session opens, so speaking immediately can clip the first syllable. Time from releasing the shortcut to text insertion also depends on the dictation model. The bridge handles audio transport and device release. Dictation inference and text insertion are performed by the selected Windows app.
