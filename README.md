# 码哨 Codewhistle

## 使用说明

码哨（英文名 Codewhistle，原名 SessionMonitor）是运行在 Apple Silicon Mac（macOS 14 及以上）上的悬浮窗与菜单栏应用，用于查看 Claude Code、Codex、Pi 和 Antigravity CLI（`agy`）会话状态，并配有 iPhone App。App 名称随系统语言显示为"码哨"或"Codewhistle"；应用文件为 `Codewhistle.app`（访达只有在文件名与英文名一致时才会显示中文名"码哨"）。

<table>
  <tr>
    <th>收起</th>
    <th>展开</th>
    <th>设置</th>
  </tr>
  <tr>
    <td valign="top"><img src="images/panel-collapsed.png" alt="收起状态：按状态显示会话数量的胶囊" width="119"></td>
    <td valign="top"><img src="images/panel-expanded.png" alt="展开状态：会话列表，显示代理类型、状态和运行时长" width="300"></td>
    <td valign="top"><img src="images/settings.png" alt="设置页面：安装 Claude Code 与 Codex 的 hook" width="380"></td>
  </tr>
</table>

### 安装与接入

1. 将 `Codewhistle.app` 放入 `/Applications`，然后启动。从旧版本升级时，先退出并删除原来的 `SessionMonitor.app`；配对、hook 和设置会保留。
2. 点击菜单栏图标 → **设置…** → **集成**，为需要监控的 CLI 点击 **安装**。
3. 使用 Codex 时，在 Codex 会话中输入 `/hooks`，批准码哨（sm-hook）的条目；安装后重启已打开的 Codex 会话。
   使用 Pi 时，安装会写入扩展 `~/.pi/agent/extensions/codewhistle.ts`；已打开的 Pi 会话输入 `/reload` 或重启后生效。Pi 没有权限确认，所以不会出现"需要授权"状态。
   使用 Antigravity CLI 时，安装会向 `~/.gemini/config/hooks.json` 添加 `codewhistle` 组；重启已打开的 `agy` 会话后生效。

   如需查看上下文占用，在同一页开启 **Antigravity 上下文占用**，再重启 `agy`。圆环使用 CLI 状态栏报告的当前 token 和窗口上限。已有自定义状态栏时，码哨会保留原配置。
4. 允许系统通知。需要调整权限时，打开 **系统设置 → 通知 → 码哨**。

安装 hook 会保留其他工具的配置，并在修改前备份到 `~/.session-monitor/backups/`。App 更新后会自动同步已安装的 hook 程序。

### 查看与操作会话

- 按 **⌥⌘S** 展开或收起主面板；收起状态下点击桌面宠物或状态底座即可展开，展开后宠物趴在面板顶边上（点击宠物或面板外部可收起）。
- 绿色表示工作中，蓝色表示完成未读，橙色表示需要授权，黄色表示等待输入，灰色表示空闲。
- 点击会话跳转到对应终端，并标记为已读；右键菜单可复制工作目录、复制会话 ID 或移除会话。
- 菜单栏提供全部已读、开机启动、设置、查看日志和退出。日志保存在 `~/.session-monitor/app.log`，只保留最近 3 天。
- 在设置中分别开启或关闭授权、输入和完成通知。
- 每个会话行末尾显示当前线程累计的 token 数和上下文占用；上下文超过 80% 变橙色，表示快要自动压缩。鼠标停在上面可以看到输入、缓存读写、输出的明细。
- 菜单栏 → **用量统计…** 汇总本机 Claude Code、Codex、Pi 和 Antigravity CLI 的 token 用量，包括码哨没运行时的会话：今天、近 7 天、近 30 天，每日柱状图，按模型和按项目排行。统计结果缓存在 `~/.session-monitor/usage/`，agent 删除旧记录后历史仍然保留。Antigravity 的累计用量来自 CLI 写入的完整会话日志；日志没有项目路径，因此项目归为未知。

tmux 会话可定位到对应窗格；使用该功能需要安装 tmux。首次切换终端标签页时，按系统提示允许自动化权限。无法完成跳转时，应用会显示错误并复制会话工作目录。

### 桌面宠物与自定义外观

在 **设置… → 宠物** 中开启“显示桌面小组件”，可在桌面角落展示随会话状态切换的悬浮宠物与状态底座（集成会话计数与 Antigravity 额度）：

- **状态与优先级**（`等待交互` > `运行中` > `休息中`）：
  - **等待交互**：有会话需要授权或等待输入时优先展示。
  - **运行中**：有会话正在执行任务时展示。
  - **休息中**：所有会话均处于空闲或已结束状态时展示。
- **收起与展开**：
  - **收起状态**：默认在宠物下方显示紧凑的 Midnight Liquid Glass 状态底座（显示非零会话计数与 Antigravity 额度）；关闭“收起时显示状态底座”后仅显示宠物，鼠标悬停时再显示底座。
  - **展开状态**：按屏幕四象限向内展开为 360pt 会话面板，宠物自动趴在面板顶边并随锚点对齐；面板底部可折叠查看 Antigravity 额度详情。
- **基础设置**：支持调节宠物尺寸（小 / 中 / 大）与窗口层级（**置顶悬浮** 或 **贴在桌面**，展开主面板时自动置顶）。

#### 替换图片要求

可在 **设置… → 宠物 → 自定义外观** 中为每个状态单独选择图片/GIF/序列帧文件夹，或点击 **导入宠物包文件夹…** 批量导入：

- **支持格式**：单文件支持 `GIF`、`APNG`、`WebP`（含动图）、`PNG`、`JPEG`、`HEIC`；也支持选择包含序列帧图片的文件夹（`png`/`jpg`/`webp`/`gif`，按文件名如 `01.png`、`02.png` 自然排序播放）。
- **推荐尺寸与背景**：桌面窗口完全透明无边框，建议使用 **透明背景（Alpha 通道）**、`1:1` 正方形画布，推荐 **`192×192`～`256×256 px`**（非正方形会等比缩放居中，不拉伸变形）。
- **大小与帧数限制**：单个文件不超过 **`20 MB`**，动图或序列帧最多 **`120 帧`**（动图帧间隔最短 `0.04s`；序列帧默认 `0.12s/帧`；单张静图会自动附带轻微呼吸/跳动与状态角标）。
- **宠物包批量命名规则**：“导入宠物包文件夹…”会按文件或子文件夹名前缀（不区分大小写）自动匹配三种状态：
  - 运行中：`running`、`working`、`work`（如 `running.gif` 或 `running/`）
  - 休息中：`resting`、`idle`、`sleep`（如 `resting.gif` 或 `idle.png`）
  - 等待交互：`waiting`、`interaction`、`attention`（如 `waiting.gif`）
- **存储位置**：导入后素材会拷贝至 `~/.session-monitor/pet/` 独立保存，移动或删除原文件不影响显示。

### 手机访问

在 **设置… → 手机** 中开启"允许手机访问"，用码哨手机 App 扫描页面上的二维码完成配对。手机和 Mac 需要在同一局域网，或都连接 Tailscale。

Mac 换了网络不需要重新配对：手机连不上原来的地址时，会在当前局域网里自动找到这台 Mac，或者改走 Tailscale；每次连上后还会更新存下的地址。同一部手机重新配对时，会替换 Mac 上原来那条记录，不会重复出现。

- 手机上可以查看会话状态、token 用量以及所有已接入代理的对话内容；右上角菜单 → **用量统计** 查看 Mac 上的汇总。
- 会话在 tmux 中运行时，还可以在手机上查看终端画面、发送消息、响应选择菜单或按 Esc 中断。终端正在显示选择菜单时，不能发送文字，以免回车误选默认项。
- 不在 tmux 中的会话只能查看。

只接受局域网和 Tailscale 地址的连接，通信经 TLS 加密，证书指纹在配对时固定；配对码 5 分钟内有效、只能使用一次。已配对的设备可在同一页面吊销。每次远程操作都会记录到日志。

### 卸载

在 **设置… → 集成** 中卸载相应 hook。

卸载 hook 会保留其他工具的配置与备份。移除应用前，先关闭开机启动、卸载 hook、退出应用，再删除 `Codewhistle.app`。

## 编译与打包说明

### 编译环境

- macOS 14 或以上版本。
- Xcode，包含 Swift 6、macOS SDK 和资源编译工具 `actool`。

以下命令均在项目根目录执行。

### 本地编译

```bash
scripts/build-app.sh
open build/Codewhistle.app
```

产物为 `build/Codewhistle.app`，包含应用和 `sm-hook`，默认使用 ad-hoc 签名。只构建 Apple Silicon（arm64）版本，需在 Apple Silicon Mac 上编译。

### iOS App

需要 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。

```bash
cd ios && xcodegen generate
open SessionMonitorMobile.xcodeproj
```

在 Xcode 中选择模拟器或真机运行；装到真机需要在 target 的 Signing 中选择自己的开发团队。命令行测试客户端：`swift run sm-remote`（用法见 `Sources/sm-remote/main.swift`）。

### 发布打包

准备 Developer ID Application 签名证书，并将公证凭据保存到钥匙串。将示例占位符替换为自己的 Apple ID 和 Team ID：

```bash
xcrun notarytool store-credentials sessionmonitor-notary \
  --apple-id "YOUR_APPLE_ID" \
  --team-id "YOUR_TEAM_ID"
```

构建、签名、公证并生成 ZIP 和 DMG：

```bash
scripts/package-release.sh \
  --version 1.0.0 \
  --notary-profile sessionmonitor-notary
```

产物位于 `dist/`：

- `Codewhistle.app`
- `Codewhistle-1.0.0.zip`
- `Codewhistle-1.0.0.dmg`

脚本默认选择钥匙串中唯一的 Developer ID Application 证书；有多个证书时，用 `--identity "签名身份名称"` 指定。`--build` 设置构建号，`--no-dmg` 仅生成 ZIP。省略 `--notary-profile` 时只签名，不提交公证。

DMG 由 `scripts/make-dmg.sh` 生成：打开后是带背景和箭头的拖拽安装窗口，App 在左、Applications 在右；挂载后的磁盘和 `.dmg` 文件都显示 App 图标（`.dmg` 文件的图标只在本机可见，下载后显示系统的磁盘映像图标）。窗口布局由 Finder 写入，首次打包时需要允许终端控制 Finder。

### 发布到 GitHub

打包并公证后发布：

```bash
scripts/publish-release.sh 1.1.3
```

或者一步完成打包、公证和发布：

```bash
scripts/publish-release.sh 1.1.4 --build sessionmonitor-notary
```

脚本发布前会检查：工作区干净且已推送；`dist/` 里有对应版本的 DMG 和 zip；zip 里的 App 版本号正确；DMG 和 App 都已公证并能通过 Gatekeeper。任何一项不满足都会停止。检查通过后，给 HEAD 打 `v<版本>` 标签并推送，再创建 Release，上传 DMG 和 zip。说明自动生成：上一个 `v*` 标签以来的提交标题作为变更列表，附比较链接、安装说明和 SHA-256。`--notes 文件` 用自定义说明，`--draft` 创建草稿。
