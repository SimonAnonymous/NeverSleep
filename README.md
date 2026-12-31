<p align="center"><img src="docs/icon.png" width="96" alt="NeverSleep 日出图标"></p>
<h1 align="center">NeverSleep · 别大睡了！</h1>

简体中文的 macOS 菜单栏工具，界面固定为深色。下载或导出时，可以让电脑继续运行、屏幕自动熄灭。演示时，打开「屏幕保持常亮」即可。

[下载菜单栏版](https://github.com/SimonAnonymous/NeverSleep/releases/latest) · [下载命令行版](https://github.com/SimonAnonymous/NeverSleep/releases/tag/cli-v1.0.0) · [首次安装指南](#安装) · [MIT 许可证](LICENSE) · macOS 13 及以上

> **遇到「Apple 无法验证」？** 先点「完成」，核对安装包后，按[安装指南](#安装)在「隐私与安全性」中确认打开。

<p align="center">
  <img src="docs/menu.png" width="338" alt="深色外观，含快速开始、自定时长和结束时间">
  <img src="docs/lid.png" width="338" alt="运行中，开启合盖后继续运行">
</p>

## 命令行版

可直接[下载 CLI 1.0.0](https://github.com/SimonAnonymous/NeverSleep/releases/tag/cli-v1.0.0)，不需要安装或运行 `.app`。如需从源码安装，请在仓库根目录执行 `./scripts/install-cli.sh`。

```sh
neversleep start 2h    # 保持电脑运行两小时，允许屏幕熄灭
neversleep status      # 查看 CLI 任务
neversleep stop        # 提前结束 CLI 任务
```

关闭终端后任务继续，到期后后台进程退出。另支持屏幕常亮、硬盘防休眠、指定结束时间和实验性合盖模式。两版的普通任务相互独立。使用 `--lid` 前请先退出菜单栏版，避免争用合盖设置。见[安装、常用命令与卸载](docs/CLI.md)。

## 安装

在 [GitHub Releases](https://github.com/SimonAnonymous/NeverSleep/releases/latest) 的 **Assets** 中下载 `NeverSleep-版本号.zip` 和同名的 `.sha256` 校验文件。安装包支持 Apple 芯片和 Intel Mac。核对下载文件后，解压 ZIP，将 `NeverSleep.app` 拖入「应用程序」。升级前请先开盖，结束当前任务并退出旧版。

### 首次打开时提示「Apple 无法验证」怎么办？

v1.1.7 使用临时签名，未经 Apple 公证。**仅在确认下载来源可信、[校验通过](#核对安装包)后**，才按以下步骤允许这一个应用打开。

1. 双击「应用程序」里的 NeverSleep。若看到「Apple 无法验证」提示，点 **「完成」**。
2. 打开 **「系统设置」→「隐私与安全性」**，向下滚动到「安全性」。
3. 找到刚才被阻止的 NeverSleep，点 **「仍要打开」**。按提示验证身份，再点「打开」。
4. 点击屏幕顶部菜单栏的月亮图标，选择时长即可开始。

没看到「仍要打开」？该按钮通常只在尝试打开后 **1 小时内** 出现。可以再双击一次应用，然后回到「隐私与安全性」。如果是受管理的 Mac，请联系管理员。

**如果提示「将损坏你的电脑」「应用已损坏」，或校验失败，请停止安装。** 不需要关闭系统安全保护。参见 [Apple 的安全打开说明](https://support.apple.com/zh-cn/102445)和[按钮显示时限](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。

### 核对安装包

以 v1.1.7 为例，保留下载的两个文件的原名，放在「下载」文件夹。在「终端」执行以下命令。其他版本请替换命令中的版本号。

```sh
cd "$HOME/Downloads" && shasum -a 256 -c NeverSleep-1.1.7.zip.sha256
```

如果浏览器自动解压，请先在「下载」文件夹或废纸篓中找回原 ZIP。

看到 `NeverSleep-1.1.7.zip: OK` 表示文件与发布包一致。校验只能检查文件是否一致，无法替代 Apple 公证。若文件名带有空格或序号，请先确认下载的是哪一份，避免误用旧副本。

<details>
<summary>终端检查时遇到 invalid API object reference</summary>

如果应用名带空格，例如 `NeverSleep 2.app`，需要给整个路径加引号。也可以输入命令和一个空格后，直接把应用拖到终端窗口。

```sh
spctl --assess --type execute --verbose=4 "/Applications/NeverSleep 2.app"
```

这条命令只查询 macOS 的评估结果。临时签名的版本可能显示 `rejected`。普通安装不需要运行它。

</details>

### 首次使用

打开菜单栏里的 NeverSleep 即可选择时长。普通防休眠和合盖运行不要求预先授予辅助功能、屏幕录制、输入监控或管理员权限。程序不在首次启动时集中请求权限。

- **系统通知**　只有在设置里打开「开始和结束时通知」后，才会请求[通知权限](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications)。不允许通知仍可使用全部防休眠功能，也可改用菜单栏提醒。
- **登录时启动**　可选。若 macOS 要求确认，点击「打开登录项」，在系统设置中允许 NeverSleep 启动。

## 使用

菜单栏图标移位或倒计时改变宽度时，打开的面板会跟随图标重新定位，并保留当前操作。会话中读取到电池信息时，面板右侧显示「剩余电量：xx%」。将鼠标停在电量文字上可查看供电方式。

| 想做的事 | 操作 |
| --- | --- |
| 下载、导出视频 | 关闭「屏幕保持常亮」，确认「电脑保持运行」已开启，点击常用时长 |
| 演示时屏幕常亮 | 打开「屏幕保持常亮」，选择「自定时长」或[「结束时间」](docs/end-time.png)，再点击「开始保持唤醒」 |
| 录制或访问外置盘 | 开启「防止硬盘休眠」，减少硬盘再次读写时的等待。仅对支持的设备生效，需要电脑继续运行时也要打开「电脑保持运行」 |
| 一直运行 | 点击「一直保持唤醒」，完成后点「停止」 |
| 合盖时保持电脑运行 | 打开[「合盖后继续运行」](docs/lid.png)，再选时长。已经开始时也能直接打开或关闭 |
| 配置常用时长 | 点齿轮进入「快速开始」，最多保存 8 个时长，范围为 1 至 10080 分钟 |
| 使用电池时自动停止 | 在「电池保护」中设置停止阈值。默认使用电池且电量低于 20% 时结束，接电时忽略 |
| 查看当前请求 | 点齿轮，在「合盖」下展开「技术详情」查看连接数和唤醒请求 |

开启「屏幕保持常亮」时，[电脑也会保持运行](https://developer.apple.com/documentation/iokit/kiopmassertiontypepreventuseridledisplaysleep)，第一项会提示「屏幕常亮时必选」。如只开启「防止硬盘休眠」，电脑仍可能自动休眠。

[设置面板](docs/settings.png)中的登录启动、通知和程序坞显示默认关闭。意外退出后，如果上次会话尚未到期，应用会询问是否继续。合盖开关只对一次运行生效，恢复时可先打开它，再点「继续」。

### 会话提醒

- 开启「开始和结束时通知」后可点击「测试通知」。如果 macOS 已禁止通知，点击「打开通知设置」，选择 NeverSleep 并打开「允许通知」，再切回应用设置。应用会重新检查权限，不会自行更改系统授权。
- 也可选择「改用菜单栏提醒」，开始、结束时在现有菜单栏图标旁显示 5 秒文字。这种方式不申请系统通知权限。选择「关闭菜单栏提醒」可停用。
- 通知状态只显示在设置页。即使没有通知权限，三项防休眠请求和合盖开关仍可独立使用。

### 合盖后继续运行

**先退出其他防休眠工具。合盖前请锁屏、保持通风，切勿装包运行。**

- 还没开始时，可先打开「合盖后继续运行」。选择快捷时长，或点「一直保持唤醒」，两项设置就会一起生效。
- 已经开始时，点击开关即可直接开启或关闭。打开后，「电脑保持运行」会提示「合盖运行时必选」。关闭合盖开关后，原来选中的项目继续运行。
- 结束或退出应用会清除本次选择。使用电池时建议保留低电量保护。该功能无法唤醒已休眠的电脑。

macOS 的[防空闲休眠机制](https://developer.apple.com/documentation/iokit/kiopmassertiontypepreventuseridlesystemsleep)仍允许合盖、低电量等原因触发休眠。合盖运行是额外的实验性功能，受系统版本、供电与系统策略影响。使用外接显示器时，优先采用 [Apple 支持的合盖方式](https://support.apple.com/zh-cn/102501)。系统注销和更新重启都会中断任务。

#### 查看合盖结果

点齿轮，进入「合盖 → 查看合盖记录」，可刷新或复制[本次记录](docs/lid-history.png)。短于 10 秒的合盖不用于判断成功。要验证长任务，建议合盖至少 3 分钟再打开，并同时检查任务进度。系统准备休眠、进入后台唤醒（DarkWake）和完整休眠是不同事件。

「核对系统」会查询本机相关的电源事件，最多覆盖 5 分钟，优先核对本次最近一次确认的合盖休眠。应用在内存保留当前或最近一次运行的 48 条关键事件。开始新任务或退出应用前可复制记录。应用不会上传或保存系统日志原文。

<details>
<summary>技术详情与兼容选项</summary>

- 默认开启合盖功能后，应用会在开盖、合盖、接电和电池供电时维持同一个电源管理连接，约每秒更新一次请求。也可在「设置 → 合盖 → 技术详情」启用「优先沿用系统设置」，下次开启时生效。若系统已允许合盖运行，应用仅监听变化，需要时再申请保护，不做周期更新。
- 系统与其他程序共享合盖策略。只有助手调用 `kPMSetClamshellSleepState`，不写 `SleepDisabled`，不申请管理员权限。关停和异常恢复可能影响其他工具的设置。参见 [XNU](https://github.com/apple-oss-distributions/xnu/blob/main/iokit/Kernel/RootDomainUserClient.cpp) 和 [电源服务](https://github.com/apple-oss-distributions/PowerManagement/blob/main/pmconfigd/PMAssertions.c)。
- 主程序短暂停顿时，助手约 1.2 秒后开始代为更新。连续约 5 秒没有指令、主程序退出或管道关闭时，助手尝试撤销并退出。断开后可重新打开一次开关以重试。若仍失败，请保持开盖并重启应用。
- 整机 `RootDomainUserClient` 数量达到 900、计数不可用或无法读取合盖状态时不允许新接管。900 是应用的保守阈值。返回码 `0x00000000` 表示该次调用成功。计数只包括主程序收到成功回执的补发，不含助手自行维持的请求。
- 合盖运行期间只读取距上次输入的时长，不读取按键内容。系统更改策略时应用会提前补发，等待回执期间只保留最新状态。

</details>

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

<details>
<summary>维护者发布双架构公证版</summary>

先在本机钥匙串中安装带私钥的 Developer ID Application 证书，按 [Apple 公证流程](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)使用 `xcrun notarytool store-credentials` 保存公证凭据。不要把密码、私钥或证书提交到仓库。

```sh
export DEVELOPER_ID_APPLICATION="Developer ID Application: 证书中的完整名称 (团队 ID)"
export NOTARY_PROFILE="你的钥匙串配置名称"
./scripts/build.sh --notarize
```

这条命令会签名并将构建产物提交给 Apple。公证通过后，脚本将票据附加到应用，验证签名和 Gatekeeper 评估，最后在 `dist/notarized/` 生成新的 ZIP 和校验文件。只有本次命令成功时才使用该目录内的产物。默认构建和 `--universal` 仍使用临时签名，不提交公证。

</details>

命令行版单独执行 `./scripts/build-cli.sh` 构建双架构二进制、压缩包和校验文件。此命令不提交 Apple 公证，不替换现有菜单栏版。

### 验证

- `python3 scripts/test-cli.py` 在独立的测试通信路径上运行 CLI，检查关闭终端、定时到期、重复启动、前台中断和异常退出清理。测试短暂申请真实防空闲请求，合盖仅用模拟设备。

- `./scripts/test.sh` 用模拟设备检查断言增删、失败回滚、倒计时边界、电池阈值、补发时序、合盖开关去重、回执解析、记录容量、系统事件筛选和异常恢复。
- `python3 scripts/test-lid-helper.py` 通过真实管道测试模拟合盖助手，覆盖短时卡顿、超时退出、模式切换、断开和撤销。
- `./scripts/stress-lid.sh` 在临时目录对模拟设备运行固定种子的随机操作、故障注入和补发压力测试。输出中的 `PEER_CLEARED` 是独立记录的已知共享状态风险，不计入通过用例。
- `./scripts/smoke.sh` 需要登录桌面。它会打开调试版，使用独立设置运行 6 秒真实会话，通过 `pmset -g assertions` 检查三类请求，并验证到期释放和退出。测试还会临时移动测试版自身的图标，核对弹窗位置、倒计时宽度变化和剩余电量文字。测试辅助进程使用模拟合盖设备验证待机预选、一次点击开关、快速合盖、开合盖与供电的四种组合、跨日定时、技术详情和到期清理，不改动系统合盖设置。同时检查主面板、设置和合盖记录均为深色。
- 使用 `ioclasscount RootDomainUserClient` 可查看整机计数。其他应用也会影响该数值，可通过 `ioreg -r -c RootDomainUserClient -w0 | grep -E 'NeverSleep|LidGuard'` 检查归属。

### 常驻开销复测

运行要测试的版本，选择需要的会话与合盖模式。打开并关闭菜单和设置窗口，再执行 `./scripts/measure.sh`。脚本只读采样 60 秒，原始数据写入 `.build/measurement.csv`。采样期间保持面板和设置关闭。程序不会主动改变会话或系统配置。

内存采用主进程与现有合盖助手的 `ri_phys_footprint` 总和，CPU 以单个逻辑核心为 100%。中断唤醒反映进程的调度情况。它与笔记本从系统睡眠唤醒是两个指标。对比版本时请保持相同的供电、显示器、会话、合盖和菜单栏设置。

### 实现和隐私

`WakeCore` 负责会话、电量和防休眠断言。`NeverSleep` 采用 Swift 和 AppKit，首次打开面板时加载界面，关闭时释放。设置窗口在临时进程中打开，通过本地管道与主进程同步，关窗即退出。偏好写入与防休眠由主进程管理，通知授权由前台设置窗口申请，`LidGuard` 单独处理实验性合盖操作。

只在面板、菜单栏或程序坞需要显示时间时刷新倒计时。到期由单次计时器处理，系统唤醒和时间变化时重新核对。电量变化由 IOPS 通知触发，只在会话开启电池保护或使用默认合盖功能时每 60 秒补查一次。默认合盖功能开启时，距上次输入不足 2 秒时每 0.25 秒采样，持续空闲时改为每 0.70 秒。合盖后暂停输入时长采样。开盖恢复输入时长采样。默认合盖功能只使用一个周期计时器，优先沿用系统设置时不启动该计时器。

设置和会话保存在本机。应用不包含网络请求、遥测或广告。项目独立实现，与其他同名应用无关联。
