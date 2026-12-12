# RustDesk 语音桥接

[English](README.md)

用 Mac 的实体麦克风，在 RustDesk 控制的 Windows 上听写。Windows 端检测指定输入法是否打开虚拟麦克风。录音开始时，Mac 按需采集并传送语音。录音结束时，Mac 释放麦克风。

## 工作方式

RustDesk 负责远程桌面。CapraLink 把 Mac 音频送到 Windows 的 VB-CABLE 播放端，Windows 输入法从相应录音端取音。Windows 提前建立经密钥认证的 OpenSSH 控制连接，连接中断后会自动重连。两次听写之间，Mac 麦克风保持空闲。每次按键单独编号，迟到的旧回复会被丢弃。

Mac 已有本地录音时会拒绝远程请求。传输期间检测到本地录音时，桥接会断开。控制连接关闭或续期超时时，也会停止远程采集。本地录音状态按周期检查，两端同时开始录音时可能短暂重叠。

## 准备

| Windows | Mac |
|---|---|
| Windows 11、PowerShell 7、OpenSSH 客户端、Windows Script Host | macOS 15、Python 3、远程登录 |
| CapraLink 0.3.1、VB-CABLE、VocoType 或会随听写启停录音的输入法 | CapraLink 0.3.1、实体麦克风 |

两端从厂商获取软件。桥接使用指定发行版的 CapraLink 本机控制协议。 [CapraLink 0.3.1](https://github.com/CapraAudio/CapraLink/releases/tag/v0.3.1) · [VB-CABLE](https://vb-audio.com/Cable/) · [VocoType](https://vocotype.com/)

## 部署

### 配对与音频设置

1. 在两端安装 CapraLink。Mac 只发送实体麦克风，安装应用本体即可。Windows 按厂商说明安装 VB-CABLE，再检查常规扬声器仍是所需的默认播放设备。
2. 配对两端 CapraLink，启用应用自带的登录时运行功能。Mac 端只与用于桥接的 Windows 配对。在 Mac 上给 CapraLink 授予麦克风权限，用应用自带的测试功能确认能采到声音。配置桥接前先断开音频会话。
3. Windows 输入法选用 **CABLE Output**。如果输入法只读取系统默认录音设备，就把默认录音设备设为 CABLE Output。VocoType 的「保持麦克风活动」应关闭，使松键后录音会话结束。
4. 在 Windows 配置到 Mac 的密钥登录别名。示例使用 `mac-voice`。通过可信渠道核对 Mac 的主机密钥后，再验证能否无交互登录并调用 Python。

```powershell
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes mac-voice '/usr/bin/env python3 --version'
```

### Mac

以运行 CapraLink 的桌面账户执行，按列表中的完整名称选择实体麦克风。

```sh
python3 macos/microphone-lease.py --list-inputs
python3 macos/microphone-lease.py --install /Applications/CapraLink.app "你的麦克风名称"
```

应用如果装在个人 Applications 目录，替换上面的应用路径。脚本及配置安装到 `~/Library/Application Support/RustDeskVoiceBridge`。在 Windows 验证远程入口和麦克风是否可用。

```powershell
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes mac-voice 'python3 "$HOME/Library/Application Support/RustDeskVoiceBridge/microphone-lease.py" --check'
```

### Windows

在发布源码目录查询录音端点及 CapraLink 可用的虚拟播放端点。

```powershell
Get-PnpDevice -Class AudioEndpoint -PresentOnly |
    Where-Object FriendlyName -Like 'CABLE Output*' |
    Select-Object FriendlyName, InstanceId

. .\windows\CapraLink.ps1
(Invoke-CapraControl devices).outputs |
    Where-Object name -Like 'CapraLink Input*' |
    Select-Object name, id
```

将 `windows/config.example.json` 复制为 `windows/config.json`。`sshHost` 填已验证的别名，`peerName` 填 Windows 上 CapraLink 显示的 Mac 名称。`captureEndpoint` 填 CABLE Output 的实例标识，去掉开头的 `SWD\MMDEVAPI\`。如果列表里有多个虚拟播放端，在 `capralinkOutput` 填立体声播放端对应的标识。核对两个应用的可执行文件路径。

以听写用户登录桌面，使用有管理员权限的 PowerShell 7 执行安装。

```powershell
.\windows\Install.ps1 -Configuration .\windows\config.json
```

Windows 脚本安装到 `Program Files\RustDesk Voice Bridge`，监测任务以普通用户权限随登录启动。配置和日志位于 `%LOCALAPPDATA%\RustDeskVoiceBridge`。

## 从 v0.1.0 升级

1. 结束当前听写。在 Mac 上从本版解压目录重新运行上面的 `--install` 命令，沿用原来的 CapraLink 应用路径和麦克风名称。
2. 在 Windows 上，从本版解压目录打开管理员 PowerShell 7，将两个更新的文件复制到原安装目录。

```powershell
$bridgeDir = Join-Path $env:ProgramFiles 'RustDesk Voice Bridge'
Copy-Item -LiteralPath '.\windows\AudioSession.cs', '.\windows\Watch.ps1' -Destination $bridgeDir -ErrorAction Stop
```

现有的 **RustDesk Voice Bridge** 任务会在下次 Windows 登录时加载新版本。如需立即生效，停止该任务，等原监测进程退出后再启动任务。日志出现 `Mac control ready` 表示可以开始听写。

## 验证与停用

1. 从 Mac 用 RustDesk 打开 Windows 空白文本框。按住 Windows 输入法的听写快捷键，稍候再说一句测试语，松开后确认文字出现，并确认 Mac 停止采集。
2. Windows 空闲时在 Mac 测一次本地听写。Mac 已在本地录音时，再检查 Windows 的申请是否被拒绝。
3. 若按键后没有声音，检查 Windows 任务和日志。`Mac control ready` 表示待机连接就绪。每次按住后，应依次看到同一编号的 `Dictation started capture`、`Mac microphone ready` 和 `Audio link connected`。

```powershell
Get-ScheduledTask -TaskName 'RustDesk Voice Bridge'
Get-Content "$env:LOCALAPPDATA\RustDeskVoiceBridge\bridge.log" -Tail 20
```

用 `Stop-ScheduledTask -TaskName 'RustDesk Voice Bridge'` 停止监测。再用 `Disable-ScheduledTask -TaskName 'RustDesk Voice Bridge'` 禁止登录时启动。

录音会话打开后才会接通音频，按键后立即讲话可能丢失开头。松键后多久上屏还取决于输入法模型。桥接负责传音和释放麦克风，转录和上屏由 Windows 输入法完成。
