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

开启会话后，点击「合盖保持唤醒」并选择本次使用方式。合盖期间额外保持系统空闲唤醒，结束时恢复原选项。**合盖前请锁屏、保持通风，切勿装包运行。**

| 使用方式 | 适用场景 | 对系统的影响 |
| --- | --- | --- |
| 主动接管 | 需要本应用明确发出合盖防休眠请求 | 向内核提交请求，在操作暂停或显示环境变化后按需补发。关闭开关、结束会话或退出时撤销。该设置由多个进程共享，请先退出同类工具，避免影响它们的设置 |
| 自动跟随 | 外接显示器或已有其他管理方式 | 系统报告合盖不触发休眠时只监听。若后续报告合盖会触发休眠，再尝试接管。只监听期间关闭不会写入合盖设置 |

**验证方法**　看到「已提交合盖防休眠请求」后，等待两秒，合盖至少 10 秒再开盖。再次打开面板，查看是否检测到系统睡眠。应用根据合盖通知、系统睡眠通知、两种时钟的差值以及内核的最近睡眠时间和原因判断。未检测到睡眠不能保证某个后台任务或网络连接正常，验证重要任务时请同时核对任务进度。

- [Apple 的电源管理实现](https://github.com/apple-oss-distributions/xnu/blob/main/iokit/Kernel/IOPMrootDomain.cpp)中，`AppleClamshellCausesSleep` 反映多个条件的组合。应用将本次请求、系统读数和实际合盖结果分开显示，避免因读数没有及时刷新而立刻撤销请求。
- 只有辅助进程调用 SDK 中的低层接口 `kPMSetClamshellSleepState`。该接口与系统版本有关，详见 [Apple XNU 实现](https://github.com/apple-oss-distributions/xnu/blob/main/iokit/Kernel/RootDomainUserClient.cpp)。应用不写 `SleepDisabled`，不请求管理员权限。
- 默认不开启。整机 `RootDomainUserClient` 数量达到 900、计数不可用或无法读取合盖状态时不允许新接管。900 是本应用的保守阈值。
- 每个应用实例最多启动一个辅助进程，辅助进程最多尝试打开一次根域连接。主动接管只读取距上次输入的时长，不读取按键内容。操作暂停时会合并补发请求，持续空闲时不反复写入。补发复用同一个连接，不能创建新连接。主进程退出时，辅助进程通过管道关闭信号尝试撤销请求。
- 主程序和辅助进程同时异常退出后，重新打开应用会检查同次开机内的恢复记录。出现恢复警告时请保持开盖并重试。macOS 仍可在低电量等情况下强制睡眠。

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
- `./scripts/smoke.sh` 需要登录桌面。它会打开调试版，使用独立设置运行 6 秒真实会话，通过 `pmset -g assertions` 检查三类请求，并验证到期释放和退出。测试辅助进程使用模拟合盖设备验证跟随、接管、补发和到期清理，不改动系统合盖设置。加上 `--light` 或 `--dark` 可分别检查浅色与深色外观，不会改变系统设置。
- 使用 `ioclasscount RootDomainUserClient` 可查看整机计数。其他应用也会影响该数值，可通过 `ioreg -r -c RootDomainUserClient -w0 | grep -E 'NeverSleep|LidGuard'` 检查归属。

### 实现和隐私

`WakeCore` 负责会话、电量和防休眠断言。`NeverSleep` 用 SwiftUI 和 AppKit 实现界面，`LidGuard` 隔离实验性合盖操作。倒计时每秒仅刷新显示，到期由单次计时器处理，系统唤醒和时间变化时重新核对。电量变化由 IOPS 通知触发，仅在会话开启电池保护时每 60 秒补查一次。

设置和会话保存在本机。应用不包含网络请求、遥测或广告。项目独立实现，与其他同名应用无关联。
