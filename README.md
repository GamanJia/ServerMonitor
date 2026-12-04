# ServerMonitor

ServerMonitor 是一款通过 SSH 监控远程 **Linux / NVIDIA GPU 服务器**的桌面应用，支持 **macOS** 和 **Windows**。两端均可查看服务器资源和进程，无需在服务器上部署 Agent。

macOS 版采用 Swift、SwiftUI 和 AppKit，提供桌面面板和菜单栏速览。Windows 版采用 .NET 和 WPF，安装程序包含所需运行时。

---

## 下载与安装

从 [GitHub Releases](https://github.com/GamanJia/ServerMonitor/releases/latest) 下载对应文件。

| 系统 | 下载文件 | 安装 |
| --- | --- | --- |
| Windows x64 | `ServerMonitor-v1.2.0-Windows-x64-Setup.exe` | 双击安装，随后从开始菜单打开 ServerMonitor |
| macOS 14+ · Apple Silicon | `ServerMonitor-v1.2.0-macOS-arm64.zip` | 解压后将 `ServerMonitor.app` 拖到「应用程序」 |
| macOS 14+ · Intel | `ServerMonitor-v1.2.0-macOS-x64.zip` | 解压后将 `ServerMonitor.app` 拖到「应用程序」 |

Windows 安装到当前用户，无需管理员权限或另行安装 .NET。打开桌面应用后添加 Linux 服务器的 SSH 连接即可。

## macOS 源码安装与配置

### 环境要求
- macOS 14 (Sonoma) 及以上（支持 Apple Silicon 与 Intel）
- 已安装 Xcode Command Line Tools（如未安装，运行 `xcode-select --install`）
- 远程服务器为 Linux 且支持 SSH 连接（有 `nvidia-smi` 自动展示 GPU 指标，无 GPU 也可正常监控 CPU/内存/硬盘）

### 一键编译、安装并启动
```bash
git clone https://github.com/GamanJia/ServerMonitor.git
cd ServerMonitor
./install.sh
```
> 若不想复制到 `/Applications`，可运行 `./install.sh --local-only`（或 `./build_app.sh && open ServerMonitor.app`）。

### 添加你的服务器（任选一种方式）
1. **图形界面添加（推荐）**：打开程序后点击「**手动添加服务器**」，支持 **SSH 密钥免密** 与 **密码认证**。
2. **一键导入 SSH 配置**：点击「**从 `~/.ssh/config` 导入**」（或菜单栏 `⌘I`），自动导入已配置的远程主机。
3. **手动编辑配置文件**：
   ```bash
   mkdir -p ~/Library/Application\ Support/ServerMonitor
   cp config/servers.example.json ~/Library/Application\ Support/ServerMonitor/servers.json
   chmod 600 ~/Library/Application\ Support/ServerMonitor/servers.json
   ```
   然后按需编辑 `~/Library/Application Support/ServerMonitor/servers.json` 即可。

---

## 核心功能

- **GPU 全维度监控**：
  - 自动识别多卡 / 异构显卡（A40 / L40 / L40S / A100 / RTX A6000 / 4090 等）。
  - 自动标注**空闲 GPU**（显存 `<10%` 且算力 `<15%` 高亮绿标），一眼挑卡跑实验。
  - 显示每张卡的算力利用率、显存已用/总量/**剩余**、温度和功耗，macOS 另有历史曲线。
  - 列出占用每张卡的用户、进程名和显存，支持从 GPU 卡片跳转到该卡的进程列表。
- **CPU 与内存监控**：
  - 基于 `/proc/stat` 差值精确计算 CPU 利用率，展示核心数、1/5/15 分钟负载与趋势曲线。
  - 基于 Linux `MemAvailable` 展示真实可用内存、已用占比、Swap 使用量与历史曲线。
- **进程查看**：点击服务器卡片上的「进程」，查看用户、PID、进程名及资源占用。支持搜索、按用户筛选和按列排序。
  - 用户汇总可按进程数、CPU、RSS 或显存排序。点击用户名可筛选下方的进程列表。RSS 合计可能重复计入共享内存。
  - 选中一条进程可查看状态、运行时长、可识别的任务名及各卡显存。从 GPU 卡片点击「查看进程」，直接筛选该卡的计算进程。
  - CPU `100%` 表示占满一个逻辑核心。内存显示常驻内存（RSS）及占比。有 NVIDIA 计算进程数据时，同时显示进程显存占用。
  - 支持手动刷新，也可在进程窗口内开启每 10 秒自动刷新。
- **硬盘剩余空间与告警**：
  - 醒目突出每个存储分区的**剩余容量**与使用率，自动高亮 `≥80%` 预警与 `≥90%` 严重不足告警。
  - 自动过滤 `tmpfs`/`overlay`/`efivarfs` 与 `/boot/efi` 等噪声挂载点（支持界面一键勾选查看）。
- **macOS 菜单栏速览与字号切换**：
  - 顶部菜单栏实时显示空闲 GPU 数量（如 `2/11空`），点击弹窗一眼看全集群各卡状态与硬盘告警。
  - 顶栏支持一键切换 **字号（紧凑 / 舒适 / 超大）**，也支持 `⌘+` / `⌘-` 缩放。
  - 每个节点支持一键复制 SSH 登录命令、单独刷新、暂停/启用监控。

---

## macOS 采集与节能

1. **单节点单持久 SSH 长连接**：每台服务器仅维护 1 条轻量 `ssh -T -o Compression=no` 管道，远程侧阻塞在 POSIX `read`（空闲时 0% 远程 CPU），每次采样仅写入 5 字节指令，**零重复 SSH 握手、零高频本地 `fork/exec`**。
2. **后台自动节能**：关闭主窗口（`⌘W`）不会退出，而是隐藏 Dock 图标静默驻留菜单栏，自动降频至 `60s` 采样（勾选顶栏「**隐藏暂停**」后后台完全 `0` 唤醒）；点击菜单栏或重新打开主面板时立即触发一次刷新（~200ms 返回）。
3. **联动 macOS 电源状态**：自动监听 macOS **低电量模式**（刷新周期自动翻倍）与**系统/屏幕休眠**（休眠立即挂起断开，唤醒后自动重连）。
4. **能效核调度与渲染合并**：采集与定时器运行在 `.utility` QoS 队列并设置 Timer Leeway 合并唤醒；多节点回包做 180ms 批次合并渲染，大幅减少 SwiftUI 重绘；历史曲线使用 60 点定长环形缓冲，长期常驻内存不增长。

---

## macOS 命令行快速模式

适合脚本检查或终端快速看一眼当前集群资源：

```bash
# 使用默认配置采集一次并退出
/Applications/ServerMonitor.app/Contents/MacOS/ServerMonitor --once

# 指定自定义配置文件
/Applications/ServerMonitor.app/Contents/MacOS/ServerMonitor --once --config /path/to/servers.json
```

---

## macOS 快捷键

| 快捷键 | 功能 |
|---|---|
| `⌘R` | 立即刷新全部节点 |
| `⌘+` / `⌘-` | 放大 / 缩小界面字体 |
| `⌘I` | 从 `~/.ssh/config` 导入服务器 |
| `⌘W` | 关闭主窗口并转入菜单栏后台省电模式 |
| `⌘Q` | 安全退出并清理全部 SSH 子进程 |

---

## 安全与隐私

- macOS 的服务器配置存储在 `~/Library/Application Support/ServerMonitor/servers.json`，文件权限为 `0600`。密码通过 `SSH_ASKPASS` 交给 SSH 子进程。
- Windows 将配置保存在当前用户目录，存储的密码使用 Windows DPAPI 加密。连接过的服务器会校验已记录的 SSH 主机密钥。
- 无需 root 权限，无需在远程服务器开放额外端口或运行常驻守护进程。

## 开发与测试

```bash
# 运行单元测试
swift test

# 仅编译打包到当前目录 ./ServerMonitor.app
./build_app.sh
```

Windows 项目位于 `windows/ServerMonitor.Windows`。GitHub Actions 构建自包含的 x64 应用并生成安装包，同时执行安装、启动和卸载验证。

## License

[MIT](LICENSE)
