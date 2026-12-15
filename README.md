# Codex QuotaBar

中文 | [English](#english)

还在一次又一次地点进设置菜单里看剩余额度？

Codex QuotaBar 是一个原生 macOS 菜单栏小工具，用来显示 Codex 和 Antigravity 的剩余额度。

它会在菜单栏显示类似：

```text
[Codex 图标] 97% · [Antigravity 图标] 98%
```

点击菜单栏项目后，还可以查看：

- 一周额度剩余百分比与重置时间
- 使用限额重置次数，例如 `使用限额重置次数：2次`
- 最早 Full reset 到期时间（Mac 本地时区）
- 自动重置开关、下一次执行时间、最近一次结果及本机脱敏执行记录
- 最近更新时间

## Antigravity 额度与菜单栏选择

菜单栏可以选择「仅 Codex」「仅 Antigravity」「Codex + Antigravity」。同时显示时，顺序固定为 Codex 在前、Antigravity 在后，中间用 `·` 分隔；顶部只显示品牌图标和百分比，不额外添加名称或周期文字。

Codex 显示周额度；Antigravity 默认显示 Gemini 组的 5 小时额度，可在菜单中的「agy 显示指标」选择 Gemini / Claude 与 GPT 模型组，以及周 / 5 小时周期。详细菜单保留所有可读取的模型组和窗口，各自显示剩余百分比与本地时区的重置时间。

Antigravity 使用 Google 官方 `agy usage --json`（CLI 1.5.22 或以上），读取现有本机登录状态，不调用模型、不使用 API Key、不抓浏览器 Cookie。请按 [Google 官方安装指南](https://antigravity.google/docs/getting-started/) 安装 CLI；默认路径为 `~/.local/bin/agy`，也支持 `/opt/homebrew/bin/agy` 和 `/usr/local/bin/agy`。

两个服务独立刷新，默认间隔 5 分钟，手动刷新也会分别请求；单个服务失败不阻塞另一个。首次无数据时显示 `…`，读取失败且没有历史值时显示 `!`，旧数据以 `*` 标记，菜单注明上次成功时间及失败状态；超过 15 分钟未成功刷新的 Antigravity 数据同样标记为旧数据。缺失的额度不假定为 100%，尚未开始的窗口不显示 1970 年时间。

安装包不包含 agy 可执行文件或登录资料，用户需单独安装官方 CLI。额度响应只在内存中解析，不写入日志；本机仅保存显示选项及最近刷新状态/时间。Antigravity 功能不调用或更改 Codex 的 Full reset 调度。图标仅用于标识第三方服务，不代表与提供方存在官方合作；Antigravity 使用 [Google 官方品牌素材](https://antigravity.google/press/)中的单色标记，Codex 使用系统 SF Symbols 的终端线形标记。

验证：`./scripts/test-antigravity.sh`（模拟数据、异常响应、超时与输出大小限制）；`./scripts/test-antigravity.sh --live`（只读真实额度，不调用模型）；`./scripts/test-full-reset.sh`（原有自动重置模拟回归）；`./scripts/test-native-label.sh`（真实 NSStatusItem 的图像/按钮尺寸，临时创建并清理测试自己的菜单项）。

菜单栏标签采用固定 18 点高度的原生合成图像，图标、百分比和分隔符一起绘制。整张图像为透明背景的单色模板，由 macOS 统一处理深浅背景和选中时的颜色；不保留彩色渐变或应用图标底板。不依赖普通 SwiftUI 视图的 frame 去缩放原生菜单栏图标。

## Full reset 到期前自动使用

在菜单中勾选「到期前自动使用 Full reset」。App 会为最早到期的一张 Full reset 创建一次性定时任务，默认在到期前 2 小时执行。计划保存在本机，App 启动、Mac 唤醒或额度刷新后会重新校准；不另建每小时检查的任务。

执行前会通过 Codex 官方 app-server 重新核对登录账号、重置券编号和有效期，只使用计划中的那张券。请求状态在发出兑换前保存；只有收到本次请求的 `reset` 或 `alreadyRedeemed` 回执，才显示「本 App 重置成功」。收到成功回执后，即使后续额度刷新失败或短暂返回旧数据，也不会改判失败或重新兑换。

若兑换请求发出后超时、连接中断或响应无法解析，App 会保存「结果待确认」，改为有限次数的一次性只读核验，不再重发兑换请求。重启后仍延续只读核验。仅观察到额度时间或券状态变化时，会显示「来源未确认」；官方统一重置、其他客户端或手动操作不能据此算成本 App 的成功。

只有明确尚未提交请求，或服务明确返回 `nothingToReset`（没有可重置窗口）时，才在有效期内安排约 5 分钟后的单次重试，预留到期前 1 分钟。无法确认的请求可能最终保持「未确认」，不保证每张券都能成功兑换。最近一次结果不会被下一次计划覆盖，菜单可查看、复制最近 50 条脱敏执行记录（子菜单显示最新 12 条），不包含账号、券编号、请求编号或令牌。

此功能默认关闭，需要用户主动开启。Mac 必须开机、联网且 QuotaBar 正在运行；睡眠时不能执行，若在到期前唤醒会补执行，已过期的券不会再使用。需要支持按券编号兑换的新版 Codex 客户端；目前会优先使用 ChatGPT/Codex App 内置的 Codex CLI。

## 系统要求

- macOS 14 或更高版本
- 已安装并登录 Codex
- 普通使用不需要 Xcode；只有从源码构建时才需要 Xcode 或 Swift 工具链

## 使用方式

如果你拿到的是打包好的 `CodexQuotaBar.app`：

1. 解压下载的 zip。
2. 将 `CodexQuotaBar.app` 拖到“应用程序”文件夹。
3. 首次打开时，如果 macOS 提示无法验证开发者，请按住 Control 右键点击 App，选择“打开”。
4. 如果仍然被拦截，请打开“系统设置”→“隐私与安全性”，在安全提示里点击“仍要打开”。
5. App 启动后会出现在菜单栏，不会显示 Dock 图标。

## 从源码构建

使用 Swift Package 构建：

```zsh
./scripts/build-app.sh
```

构建完成后会生成：

```text
dist/CodexQuotaBar.app
```

你也可以用 Xcode 打开：

```text
Xcode/CodexQuotaBar.xcodeproj
```

然后选择 `CodexQuotaBar` scheme 和 `My Mac`，按 `⌘R` 运行。

## 数据来源与隐私

Codex QuotaBar 会读取本机 Codex 登录状态：

```text
~/.codex/auth.json
```

然后请求：

```text
https://chatgpt.com/backend-api/wham/usage
```

它不会把访问令牌写入项目文件，不会打印令牌，也不会发送到第三方服务。

自动重置的开关、账号关联计划及执行记录仅保存在用户自己的 Mac 上，不随源码或 App 分发。公开版默认关闭自动重置，不包含任何个人设备配置。

## 限制

这个工具依赖 Codex 当前使用的 ChatGPT 用量接口。该接口不是公开稳定 API；如果接口路径或返回字段发生变化，App 可能需要更新。

---

## English

Codex QuotaBar is a native macOS menu bar utility for Codex and Antigravity quotas.

It displays a compact status item like:

```text
[Codex icon] 97% · [Antigravity icon] 98%
```

Clicking the menu bar item shows:

- remaining weekly quota and reset time
- usage limit reset count, for example `使用限额重置次数：2次`
- earliest Full reset expiration in the Mac's local time zone
- optional scheduled redemption, next run time, last result, and local privacy-safe history
- last update time

## Antigravity and menu bar display

Choose Codex only, Antigravity only, or both. Both mode always places Codex first, then `·`, then Antigravity, using provider icons and percentages only. Codex shows weekly quota. Antigravity defaults to Gemini's five-hour quota; choose the model family and weekly/five-hour window in the menu. All available windows and local reset times remain visible in the details.

The fixed-height native label is a monochrome template image. macOS supplies its light, dark, and selection tint. Codex uses the SF Symbols terminal outline; Antigravity uses Google's official one-color mark.

Requires the separately installed official Antigravity CLI 1.5.22+ and its existing signed-in account. Only `agy usage --json` is invoked: no model prompts, API keys, browser cookies, or reset calls. Each provider refreshes independently every five minutes with bounded CLI execution. Unavailable data is `!`, initial loading is `…`, stale data is marked `*` with the last successful update, and missing values are never invented as 100%. Quota responses are kept in memory; preferences store only display choices and last refresh status/time. Codex Full reset scheduling is independent and unchanged.

## Redeem an expiring Full reset automatically

Enable the menu's automatic Full reset option. QuotaBar schedules a one-shot timer for the earliest-expiring credit, two hours before expiration. It persists the plan and reconciles it on launch, wake, or normal quota refresh. There is no separate hourly polling job. Redemption uses the official Codex app-server API with an explicit credit ID and persisted request state.

Only a `reset` or `alreadyRedeemed` reply for the submitted request counts as this app's confirmed success. A failed or stale follow-up GET cannot negate that receipt. If submission has an ambiguous outcome, subsequent checks are bounded, one-shot and read-only, including after restart; the app does not resubmit the uncertain redemption. Window or credit changes alone are labelled as unattributed, since an official reset or another client may have caused them.

Definitely unsent requests and explicit `nothingToReset` replies may schedule five-minute one-shot retries, stopping one minute before expiry. An uncertain result may remain unresolved; successful redemption is not guaranteed. The last result remains visible alongside future plans. The menu shows 12 recent events and can copy up to 50 privacy-safe local events, excluding account, credit and request IDs, credentials and raw backend messages.

This feature is off by default. The Mac must be awake and online, and QuotaBar must be running. A wake before expiry can trigger a missed run; expired credits are skipped. A recent Codex client supporting explicit credit IDs is required.

## Requirements

- macOS 14 or later
- Codex installed and signed in
- Xcode is not required to run the packaged app. It is only needed if you want to build from source.

## Usage

If you have a packaged `CodexQuotaBar.app`:

1. Unzip the downloaded archive.
2. Drag `CodexQuotaBar.app` to Applications.
3. On first launch, if macOS blocks the app because the developer cannot be verified, Control-click the app and choose “Open”.
4. If macOS still blocks it, open System Settings → Privacy & Security, then click “Open Anyway” in the security prompt.
5. The app runs in the menu bar and does not show a Dock icon.

## Build from source

Build with Swift Package Manager:

```zsh
./scripts/build-app.sh
```

The app will be generated at:

```text
dist/CodexQuotaBar.app
```

You can also open the Xcode project:

```text
Xcode/CodexQuotaBar.xcodeproj
```

Select the `CodexQuotaBar` scheme and `My Mac`, then press `⌘R`.

## Data source and privacy

Codex QuotaBar reads the local Codex login state from:

```text
~/.codex/auth.json
```

Then it requests:

```text
https://chatgpt.com/backend-api/wham/usage
```

It does not write your access token into the project, print it, or send it to any third-party service.

Automatic reset preferences, account-associated plans, and result history stay on each user's own Mac and are not distributed with the source or app. The public version defaults to automatic reset being off and includes no personal device configuration.

## Limitations

This app relies on the ChatGPT usage endpoint currently used by Codex. It is not a public stable API. If the endpoint path or response fields change, the app may need to be updated.
