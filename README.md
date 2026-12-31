# SwiftLogi

**Windows 10/11 x64** · [下载 Windows 版](https://github.com/zyf6mnjphy-sys/SwiftLogi/releases?q=windows-) · [构建记录](https://github.com/zyf6mnjphy-sys/SwiftLogi/actions/workflows/windows-release.yml)

解压 SwiftLogi-windows-x64.zip 后双击 Install.cmd，安装到当前用户。需要 .NET Framework 4.8。主窗口或托盘面板按 Ctrl+Shift+U 手动检查更新。运行中每日匿名检查，确认后核对 GitHub 资产大小与 SHA-256，退出、安装并重启。请先保存工作并等待任务结束。安装包未做 Authenticode 签名。

**SwiftLogi · macOS**　[下载 Apple Silicon 版](https://github.com/zyf6mnjphy-sys/SwiftLogi/releases/latest) · [检查更新与发布说明](MacUpdates.md) · [自动构建](https://github.com/zyf6mnjphy-sys/SwiftLogi/actions/workflows/mac-release.yml)

## Windows 10 / 11 x64

The native Windows tray app uses .NET Framework 4.8, SetupAPI and the Windows HID driver. No extra device driver is required. From the repository root in PowerShell, run the following command.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\windows\install.ps1 -Launch
```

- The installer compiles and tests the app, adds a per-user Start menu shortcut and registers an uninstaller. Closing the panel keeps the tray app running. Choose **退出** before updating or uninstalling via Settings. For build and tests alone use `windows\build.ps1 -Test`.
- Hover over the tray icon for device status and battery levels. Click the icon or the SwiftLogi name in ToolHub to open the interactive panel. Select a device, adjust a supported setting, then choose **应用** to write it. Refreshing or switching devices clears a pending adjustment.
- Running the executable with no arguments or with `--panel` opens the tray panel. The Start menu shortcut, ToolHub arrow and `--show` open the full device window.
- In the full window, use the device list to compare charge levels and select a device. The detail pane shows its connection, battery state, host and available settings. Changes stay local until you click **应用** next to a setting. Sleeping devices remain visible when reported by a receiver.
- Wake the device and choose **刷新设备**. The app scans each minute and reads device names, pairing slots, battery, host, resolution, reporting rate, Fn lock and backlight where supported. The interface only offers changes supported by live feature queries. Choose **应用** to send a setting. The app rechecks the device and reads back the result. Reporting rate is read-only when onboard profiles are active.
- For read-only inventories, run `& "$env:LOCALAPPDATA\Programs\SwiftLogi\SwiftLogi.exe" --json | Out-String` or use `--list`. ToolHub uses `--refresh`, `--tray`, `--show` and `--quit`.
- Requires an accessible 20-byte HID++ collection. A paired sleeping device can appear without live values. Some older receivers, Bluetooth interfaces and devices controlled exclusively by other drivers may expose no compatible endpoint. The Windows build does not switch hosts, change profiles or modify wheel modes. It supports unified and legacy percentage battery reports. Voltage-only devices show no percentage.
- Automated tests cover report matching, device errors, malformed replies, DPI step decoding and panel startup. These tests do not write hardware settings.

## macOS


SwiftLogi is a native macOS 14+ menu-bar companion for Logitech HID++ devices. It
opens receiver and direct-device HID interfaces through IOKit and uses each
device's HID++ feature table to select the controls in its panel.

```sh
swift test
./build.sh
open /Applications/SwiftLogi.app
/Applications/SwiftLogi.app/Contents/MacOS/SwiftLogi --list
/Applications/SwiftLogi.app/Contents/MacOS/SwiftLogi --json
/Applications/SwiftLogi.app/Contents/MacOS/SwiftLogi --permission-status
```

Set `MAC_TOOLS_SIGN_IDENTITY` to a certificate’s 40-character SHA-1 fingerprint or
use the ToolHub preference `SigningIdentitySHA1`. Without a pin, the installer
requires the existing Apple signer or a single valid Apple signing identity.
A signing failure leaves the installed app intact.

The `--list` and `--json` modes perform read-only device scans. A sleeping device
can appear in the paired inventory before its battery and settings are readable.
The `--permission-status` probe prints `granted` or `missing` before GUI startup.
It never opens devices or requests authorization.

## Input Monitoring

SwiftLogi waits for Input Monitoring access before opening HID devices. Opening
the standalone menu icon for the first time requests missing access once.
A previous request from ToolHub or the **申请授权** button counts as that attempt.
Automatic startup and background status checks stay silent. For an explicit
launch-time request, quit SwiftLogi first and run
`open /Applications/SwiftLogi.app --args --request-input-monitoring`.

macOS may suppress the system dialog after a recent denial. If access is still
missing, a small guide appears in the corner without taking keyboard focus.
**打开设置** brings up
the help window alongside the Input Monitoring pane. If the list is empty, drag
the SwiftLogi icon from that window into the list and approve the change.
SwiftLogi checks for approval for two minutes and reconnects once access is
available. Reopen the panel to refresh after that.

## ToolHub

The bridge matches SwiftDown's distributed notification protocol with tool
identifier `swiftlogi`. SwiftLogi publishes `deviceCount`, `onlineCount`,
`summary`, `lowestBattery`, `legacyConflict`, `inputMonitoring` and `inputMonitoringRequired` on
`com.personal.toolhub.statusUpdate`. The status report uses `-1` when no live
battery percentage is available.

Send `openPanel`, `closePanel`, `refresh`, `requestPermission` or `quit` in the `action` field of
`com.personal.toolhub.command`. For `openPanel`, pass the anchor in AppKit
screen coordinates as `anchorX`, `anchorY`, `anchorW` and `anchorH`.
Use `requestPermission` only in response to a user action.
SwiftLogi restores its status item when ToolHub leaves merged mode or exits.

[Logitech HID++ 2.0 protocol](https://github.com/Logitech/cpg-docs/tree/master/hidpp20)
