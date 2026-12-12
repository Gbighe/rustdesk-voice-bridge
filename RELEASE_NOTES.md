# RustDesk Voice Bridge

## v0.1.1

### 中文

VocoType 1.6.3 打开虚拟麦克风时，Windows 监测器现在能用普通用户权限识别录音进程。桥接提前建立 SSH 控制连接，每次按键单独编号。快速松键再按时，迟到的旧回复会被丢弃，Mac 麦克风只在听写时启用。

已通过 RustDesk 验证中文听写上屏、短按与连按、闲置后首按和松键释放。包内附有五项离线回归测试。

从 v0.1.0 升级时，先更新 Mac 端，再更新 Windows 监测脚本。下载 `rustdesk-voice-bridge-v0.1.1.zip`，可用附件 `SHA256SUMS.txt` 校验。[中文安装与升级说明](https://github.com/Gbighe/rustdesk-voice-bridge/blob/v0.1.1/README.zh-CN.md)

### English

The Windows monitor now recognizes VocoType 1.6.3 recording sessions with a standard user account. The bridge opens its SSH control connection ahead of time and numbers each press. A late reply from a previous press is discarded, so releasing and quickly pressing again can start a new dictation. The Mac microphone stays idle between recordings.

Tests through RustDesk covered Chinese text insertion, short and repeated presses, the first press after idle, and microphone release. Five offline regression tests are included.

To upgrade from v0.1.0, update the Mac helper first, then the Windows monitor. Download `rustdesk-voice-bridge-v0.1.1.zip` and verify it against the attached `SHA256SUMS.txt`. [English installation and upgrade guide](https://github.com/Gbighe/rustdesk-voice-bridge/blob/v0.1.1/README.md)

## v0.1.0

### 中文

用一支 Mac 麦克风，在 Mac 本地听写，也能给 RustDesk 控制的 Windows 供音。Windows 输入法开始录音时自动接通，松键停录后释放 Mac 麦克风。

- Windows 监测指定输入法的录音会话，Mac 收到请求才开始采集。
- Mac 本地录音优先。断开控制连接或续期超时后，桥接会关闭采集。
- 提供 Windows 正式目录安装脚本、Mac 端配置入口及双语验证步骤。

这是首个面向公开部署的预发行版。需要两端另装 CapraLink，Windows 另装 VB-CABLE。原部署验证了实际听写、停止录音后释放麦克风与控制超时停采。通用安装流程已通过代码和组件检查，建议按文档在自己的设备上完成双端验收。 [中文安装说明](https://github.com/Gbighe/rustdesk-voice-bridge/blob/v0.1.0/README.zh-CN.md)

### English

Use the same Mac microphone for local dictation and dictation on a RustDesk-controlled Windows computer. Windows recording opens the bridge on demand. Releasing the dictation key releases the Mac microphone.

- The Windows monitor reacts to a recording session from the configured dictation app. The Mac captures audio only for an active request.
- Local Mac recording has priority. Capture ends when the control connection closes or its heartbeat expires.
- The release includes a Windows installer script, a Mac setup entry point, and bilingual verification steps.

This is the first public preview. Install CapraLink on both computers and VB-CABLE on Windows. The original deployment verified live dictation, microphone release after recording, and capture shutdown on a control timeout. The portable setup passed source and component checks. Follow the verification steps on your own devices. [English setup guide](https://github.com/Gbighe/rustdesk-voice-bridge/blob/v0.1.0/README.md)
