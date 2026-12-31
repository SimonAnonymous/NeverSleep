# NeverSleep CLI · 别大睡了！

适用于 macOS 13 及以上。只需要一个 `neversleep` 可执行文件。无需安装或打开菜单栏应用，不需要管理员权限。

[下载双架构压缩包](https://github.com/SimonAnonymous/NeverSleep/releases/download/cli-v1.0.0/NeverSleep-CLI-1.0.0-macos-universal.tar.gz) · [SHA-256 校验文件](https://github.com/SimonAnonymous/NeverSleep/releases/download/cli-v1.0.0/NeverSleep-CLI-1.0.0-macos-universal.tar.gz.sha256) · [安装说明](#安装)

## 常用命令

```sh
neversleep start 2h
neversleep status
neversleep stop
```

第一条命令让电脑在接下来两小时内不因闲置而休眠，允许屏幕自动熄灭。命令返回后可以关闭终端。后两条命令可在需要时查看状态或提前停止。没有任务时，命令行版没有常驻进程。重启后不会自动重新开启。

| 想做的事 | 命令 |
| --- | --- |
| 持续运行，直到手动停止或触发电量保护 | `neversleep start` |
| 下载 30 分钟，允许屏幕熄灭 | `neversleep start 30m` |
| 60 分钟演示，屏幕常亮 | `neversleep start 1h --display` |
| 录音时减少硬盘休眠 | `neversleep start 2h --disk` |
| 运行到下一个本地时间 22:30 | `neversleep start --until 22:30` |
| 电池低于 35% 停止 | `neversleep start --min-battery 35` |
| 在前台运行，按 Ctrl+C 结束 | `neversleep start --foreground` |
| 获取脚本可读取的状态 | `neversleep status --json` |
| 查看帮助 | `neversleep --help` |

时长可用正整数加 `s`、`m`、`h`，最长 7 天。时长和 `--until` 二选一。选项可以组合，例如 `neversleep start 90m --display --disk`。默认使用电池且低于 20% 时停止，可设为 5 至 95。电量约每 15 秒检查一次，接电时不触发低电量停止。电量读数不可用时会停止。

同一用户只运行一个命令行任务。重复启动会报错，保留现有任务。更换选项或升级前先执行 `neversleep stop`。命令行版独立管理自己的任务，`status` 和 `stop` 都不控制菜单栏版。两者同时运行时，其他程序仍可能保持屏幕或电脑唤醒。

## 合盖后继续运行（实验性）

先退出菜单栏版和其他防休眠工具。合盖前请锁屏，保持机身通风，切勿装包运行。

```sh
neversleep start 2h --lid
```

只有显式加上 `--lid` 才会申请合盖保护，并额外启动同一可执行文件的一个辅助进程。图形版和命令行版共用合盖锁。若助手已被占用，本次启动会失败，不能将普通防空闲休眠当成合盖保护。合盖请求约每秒通过原连接更新，结束或断开后尝试撤销。系统和第三方工具也可能修改该共享状态。系统更新、供电变化、低电量等仍可能中断工作。

## 安装

**推荐从源码安装。** 在已安装 Swift 6、macOS SDK 和 Git 的 Mac 上，运行以下命令。需要时可用 `xcode-select --install` 安装 Apple 命令行工具。

```sh
git clone https://github.com/SimonAnonymous/NeverSleep.git
cd NeverSleep
./scripts/install-cli.sh
"$HOME/.local/bin/neversleep" --help
```

脚本只编译命令行产品及其依赖，安装到 `~/.local/bin/neversleep`。不修改 shell 配置、不注册登录项。若终端找不到命令，可在当前终端执行 `export PATH="$HOME/.local/bin:$PATH"`，或直接用完整路径。已存在的仓库可在更新源码后直接运行安装脚本。

**从压缩包安装。** 双架构压缩包同时支持 Apple 芯片和 Intel。请在同一目录保存压缩包和对应的校验文件，并先确认下载来源可信。

```sh
shasum -a 256 -c NeverSleep-CLI-1.0.0-macos-universal.tar.gz.sha256
```

确认结果为 `OK` 后，在空目录中解压并安装。若目标位置已存在同名程序，请先核对来源，避免误覆盖。

```sh
tar -xzf NeverSleep-CLI-1.0.0-macos-universal.tar.gz
mkdir -p "$HOME/.local/bin"
install -m 755 neversleep "$HOME/.local/bin/neversleep"
"$HOME/.local/bin/neversleep" --help
```

预编译版本采用临时签名，未经 Apple 公证。通过互联网下载时仍可能受到 [macOS 安全检查](https://support.apple.com/zh-cn/102445)。出现拦截时可改用可审查的源码在本机编译，无需关闭系统安全保护。

## 卸载

如果使用上述默认安装路径，先执行 `"$HOME/.local/bin/neversleep" stop`，再删除 `~/.local/bin/neversleep`。请保留菜单栏版共用的应用支持目录。
