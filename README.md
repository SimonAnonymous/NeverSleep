<p align="center"><img src="docs/icon.png" width="96" alt="NeverSleep 日出图标"></p>
<h1 align="center">NeverSleep</h1>

一款简体中文的 macOS 菜单栏工具。下载大文件时可以让系统保持运行、允许屏幕熄灭。演示时可以同时保持系统和显示器唤醒。会话到期或电量过低时，应用会释放本次防休眠请求。

[下载最新版本](https://github.com/SimonAnonymous/NeverSleep/releases/latest) · [MIT 许可证](LICENSE) · macOS 13 及以上

<p align="center">
  <img src="docs/menu.png" width="338" alt="深色外观，含快速开始、定时和指定时间">
  <img src="docs/menu-light.png" width="338" alt="浅色外观，含快速开始、定时和指定时间">
</p>

## 安装

从发布页下载 ZIP，解压后将 `NeverSleep.app` 放进「应用程序」，打开后点击菜单栏里的月亮图标。建议先退出其他防休眠工具，避免多份请求相互干扰。

发布包同时包含 Apple 芯片和 Intel 架构，使用本地临时签名，未经 Apple 公证。macOS 可能阻止直接打开下载的应用。可以按下文从源代码构建，无需关闭系统安全保护。

## 使用

| 想做的事 | 操作 |
| --- | --- |
| 下载、导出视频 | 打开「系统」，关闭「显示器」，点击常用时长 |
| 演示时屏幕常亮 | 打开「显示器」，选择「定时」或「指定时间」 |
| 录制或访问外置盘 | 同时打开「系统」和「磁盘」。磁盘选项作用于支持该请求的连接设备，不能单独保证系统保持唤醒 |
| 一直运行 | 点击「无限期保持唤醒」。完成后点「结束会话」 |
| 配置常用时长 | 点齿轮进入「快速开始」，最多保存 8 个时长，范围为 1 至 10080 分钟 |
| 使用电池时自动停止 | 在「通用」中设置停止阈值。默认使用电池且电量低于 20% 时结束，接电时忽略 |
| 查看当前请求 | 在「诊断」中查看本次运行创建、持有和释放的断言数，以及整机电源管理连接数 |

[设置面板](docs/settings.png)中的登录启动、通知和程序坞显示默认关闭。首次启用通知时会申请授权。意外退出后，如果上次会话尚未到期，应用会询问是否继续。恢复会话不会自动打开合盖模式。

### 合盖保持唤醒（实验性）

普通会话使用 [Apple 的空闲休眠断言](https://developer.apple.com/documentation/iokit/iopmlib_h/iopmassertiontypes)，系统仍可能因合盖、低电量或手动操作进入睡眠。使用外接显示器时，优先采用 [Apple 支持的合盖方式](https://support.apple.com/zh-cn/102501)。

实验选项只在会话期间显示，每次需手动确认。它会临时改变整机的合盖行为，系统可能覆盖或拒绝请求。合盖前请主动锁屏，确保通风，切勿让运行中的电脑在包内工作。

- 仅辅助进程会调用 SDK 中的低层接口 `kPMSetClamshellSleepState`。该接口与系统版本有关，详见 [Apple XNU 实现](https://github.com/apple-oss-distributions/xnu/blob/main/iokit/Kernel/RootDomainUserClient.cpp)。应用不写 `SleepDisabled`，不请求管理员权限。
- 默认不开启。整机 `RootDomainUserClient` 数量达到 900、计数不可用或无法确认原有合盖状态时拒绝开启。900 是本应用的保守阈值。
- 每个应用实例最多启动一个辅助进程，辅助进程最多尝试打开一次根域连接。只有切换状态时才发出设置请求。会话停止或主进程退出时，辅助进程尝试撤销自己的更改。
- 如果主程序和辅助进程同时异常退出，重开应用会检查同次开机内的恢复记录。系统状态由多个进程共享，无法保证与其他合盖工具并用时的恢复结果。出现恢复警告时保持开盖，退出其他同类工具，再重新打开应用复查。

## 从源代码构建

需要 Swift 6 和 macOS SDK，可使用 Xcode 或命令行开发工具。项目没有第三方包依赖。

```sh
git clone https://github.com/SimonAnonymous/NeverSleep.git
cd NeverSleep
./scripts/test.sh
./scripts/build.sh
open dist/NeverSleep.app
```

默认针对本机架构构建。使用 `./scripts/build.sh --universal` 可构建双架构应用和 ZIP，生成的校验值与安装包同在 `dist/`。

### 验证

- `./scripts/test.sh` 用模拟设备检查断言增删、失败回滚、倒计时边界、电池阈值、合盖开关去重和异常恢复。
- `./scripts/smoke.sh` 需要登录桌面并先退出正在运行的 NeverSleep。它会打开调试版，使用独立设置运行 6 秒真实会话，通过 `pmset -g assertions` 检查三类请求，并验证到期释放和退出。此测试不会开启合盖模式。加上 `--light` 或 `--dark` 可分别检查浅色与深色外观，不会改变系统设置。
- 使用 `ioclasscount RootDomainUserClient` 可查看整机计数。其他应用也会影响该数值，可通过 `ioreg -r -c RootDomainUserClient -w0 | grep -E 'NeverSleep|LidGuard'` 检查归属。

### 实现和隐私

`WakeCore` 负责会话、电量和防休眠断言。`NeverSleep` 用 SwiftUI 和 AppKit 实现界面，`LidGuard` 隔离实验性合盖操作。倒计时每秒仅刷新显示，到期由单次计时器处理，系统唤醒和时间变化时重新核对。电量变化由 IOPS 通知触发，仅在会话开启电池保护时每 60 秒补查一次。

设置和会话保存在本机。应用不包含网络请求、遥测或广告。项目独立实现，与其他同名应用无关联。
