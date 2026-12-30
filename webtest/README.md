# WebTest — sl0pra1n 网页漏洞链测试 / 日志 / 调试 App（iOS）

`com.jbjf.webtest`，一个安装在测试 iPhone 上的 Swift/UIKit 便携调试台，用来配合 `sl0web.py` 服务端进行链运行控制、日志查看和远程 Agent 调试。

> **重要：实际漏洞利用必须在 Safari 中完成。** 内嵌 `WKWebView` 只适合查看页面状态和调试；在 WebView 中运行链会出现 `NOFAKE`，无法完成原生调用落地。WebTest 的 Debug 页提供“在 Safari 打开”按钮，把链 URL 交给系统 Safari 执行。

## 功能

- **Web**：内置 `WKWebView` 加载落地页，可改 URL、加载 `/r/<tag>`、刷新、清站点数据，或转交 Safari 打开。
- **日志**：同时查看设备端与服务端真实日志：
  - 设备端 `WebView`：App 本地记录的 `[APP] [WEB] [NAV] [HTTP] [PAGE] [LOG] [RESULT] [PANEL] [AIM] [EVAL] [CONSOLE]`（来自 WKNavigationDelegate、页面状态轮询、JS 执行与可选 console 注入）。
  - 设备端 `Agent 页`：已接管页面内 Agent 推送到服务端的 console / 初始 chainlog / 面板日志（Safari 或 WebView 跑链均可）。
  - 服务端 `服务端`：`data/logs/sl0web.log`（sl0web 的真实 stdout/stderr 日志）。
  - 服务端 `Beacon`：`data/beacons-decoded.log`（每个 beacon 解码后的 `<UTC> <IP> <tag> <event> <payload>`）。
  - 每栏都可暂停视图（后台照常采集/记录）、搜索过滤、自动滚动、清空视图；顶部显示服务器在线状态 / 目标设备 / 最近运行状态。
- **调试**：
  - 实时状态卡：Server、Target、最近运行的 tag/mode/state/D/gates/beacons/last event、已注册设备能力。
  - 运行控制：`开始完整链 (full)` / `Probe 抽签`（调 `/sl0/api/run/start` 生成新 tag 与 `/r/<tag>?m=full&halfauto=1&sysextras=1`），可一键在 WebView 或 Safari 打开。
  - 页内 JS 调试（WebView）：`callAsyncJavaScript` 执行任意 async 函数体（可 `return` / `await`），快捷脚本：页面状态、`sys.status()`、`capabilities`、`chainlog`、`__log 末尾`、`c43aim`、`w18ui 面板`；以及重载、清空站点数据。
  - 远程 Agent 调试：对已注册设备（如 Safari 里的已接管页）通过服务端下发 `eval / chainlog / status / capabilities` 等命令并看结果。
  - 日志记录/导出：分享日志文件、复制合并日志、新建会话。
- **设置**：服务端 API 地址、利用页地址、console 注入开关、页面轮询开关、轮询间隔。

## 预构建 IPA

仓库提供了未签名 IPA：

```text
webtest/dist/WebTest-unsigned.ipa
```

使用前需要用自己的 Apple 证书和 provisioning profile 重签名（例如 ESign、AltStore、SideStore、Xcode 或 `codesign`）。默认 Bundle ID 为 `com.jbjf.webtest`，重签名时可以保留，也可以改成自己的 ID。

## 从源码构建

要求：macOS + Xcode 命令行工具（`xcrun`、iOS SDK 17+）。

```bash
cd webtest

# 编译并打包未签名 app -> build/WebTest.app
./build_webtest.sh

# 额外生成 dist/WebTest-unsigned.ipa
./build_webtest.sh --ipa
```

### 使用自己的签名构建 / 安装

签名材料不随仓库分发；请使用自己的证书、描述文件和 entitlements：

```bash
SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" \
PROVISIONING_PROFILE=/path/to/profile.mobileprovision \
ENTITLEMENTS=/path/to/entitlements.plist \
./build_webtest.sh --ipa

# 直接安装到已连接且已信任的测试设备
UDID=<device-udid> \
SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" \
PROVISIONING_PROFILE=/path/to/profile.mobileprovision \
ENTITLEMENTS=/path/to/entitlements.plist \
./build_webtest.sh --install

# 启动（--console 可看 stdout/stderr）
xcrun devicectl device process launch --device <device-udid> \
  --terminate-existing com.jbjf.webtest
```

编译命令（脚本内）：

```bash
xcrun --sdk iphoneos swiftc -swift-version 5 -module-name WebTest \
  -target arm64-apple-ios17.0 -sdk "$SDK" -O -parse-as-library \
  Sources/*.swift -o build/WebTest \
  -framework UIKit -framework WebKit -framework Foundation
```

App 通过 `Info.plist` 使用 `com.jbjf.webtest`，并采用 `UIApplicationSceneManifest` + `SceneDelegate`（iOS 27 上 UIKit 会 trap 未采用 Scene 生命周期的 App）。

## 日志记录

App 启动即创建会话目录：

```text
Documents/Sessions/session-YYYYMMDD-HHMMSS/
  all.log           # 全源合并（带 source/level 标签）
  device-web.log    # 设备端 WebView 本地日志
  device-agent.log  # 服务端转发的 Agent 页日志（device-page.log 的镜像）
  server.log        # 服务端日志（sl0web.log）
  beacons.log       # 解码后的 beacon
  meta.json         # 会话元信息（bundle、iOS、serverBase、landingURL、开关状态…）
```

随时可导出：

- App 内：调试 → 日志记录 → **分享日志文件**（UIActivityViewController）或 **复制合并日志**；Files App / Finder 文件共享（`UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`）可看到 `WebTest/Documents/Sessions`。
- Mac 上直接拉取整个会话目录：

```bash
xcrun devicectl device copy from --device <device-udid> \
  --domain-type appDataContainer --domain-identifier com.jbjf.webtest \
  --source Documents/Sessions --destination /tmp/wt-sessions
```

## 设备端 / 服务端日志来源

### 设备端（WebView 本地）

| 前缀 | 来源 |
|---|---|
| `[APP]` | 启动、bundle、Scene 前后台（后台会提示 JS 可能被挂起） |
| `[WEB]` | WKWebView 创建/加载/重建/清数据、consoleHook 状态 |
| `[NAV]` | 主/子导航 start/commit/finish/fail（`WKNavigationDelegate`） |
| `[HTTP]` | 主框架导航响应状态码 |
| `[PAGE]` | 页面状态轮询快照变化：`document`、`ready/status/sys/halfHost/gate`、`[WEB] WebContent process terminated`（崩溃/Jetsam 通过 `webViewWebContentProcessDidTerminate` 直接捕获） |
| `[LOG]` | 页面 `window.__log` 新增行（链自己的运行日志） |
| `[RESULT]` | `#result` 新增行（`stage()` 与早期日志） |
| `[PANEL]` | `#w18ui` 面板新增行 |
| `[AIM]` | `localStorage.c43aim` 新增的 aim 日志（自动保存的最后 200 行） |
| `[EVAL]` | 调试页每次 `callAsyncJavaScript` 的输入与结果 |
| `[ALERT]` | JS alert |
| `[CONSOLE:*]` | 可选 console 注入（`console.log/info/warn/error/debug` + `window.onerror` + `unhandledrejection`） |

> `consoleHook` 默认**关闭**：它在链页面脚本之前注入，可能扰动堆布局/时序。排障时在设置里打开；关闭时依然有导航、HTTP、页面状态轮询，以及链到 QEND 后 Agent 推来的 console / chainlog。
> “页面状态轮询”默认开启（1.0s），通过 `evaluateJavaScript` 读取页面状态；极度敏感的 roll 可在设置里关闭轮询。

### 服务端

- `GET /sl0/api/logs?src=server|beacons|decoded|events|page|pwn&offset=<byte>&max=<n>`：按字节偏移或 `tail=1` 拉取日志文件的追加内容（App 每 ~0.6s 轮询 `server`、`decoded`、`page`）。
- `POST /sl0/api/agent/log`：页内 Agent 上报 console/chainlog 条目；`sl0hub.append_page_logs()` 写入 `data/logs/device-page.log` 并通过 SSE 广播 `devlog`。
- App 的 `/sl0/api/*` 请求不会写进 `sl0web.log`（`log_message` 已静音），也不会记入 `w18-events.jsonl`（`_record` 跳过 `/sl0/`），不会污染链证据。

## 调试建议

- 真实链优先使用 Safari（原版 sl0pra1n 验证环境）：调试页 → “开始完整链” → “在 Safari 打开”（或“利用页 Safari”后点“开始利用链”）。App 保持在前台/后台均可；回到 App 看 `服务端 / Beacon` 与 `Agent 页`。
- 用内嵌 WebView 跑链时仅用于调试；切到“日志/调试”标签时 WKWebView 仍在视图层级中，但 App 进入后台时 WebKit 可能挂起 JS，长链注意保持前台。实际利用请确认使用 Safari。
- 失败 roll 看：`服务端` 请求/错误 → `Beacon` 的 `D/probeD/pl/*/done/xerr` → `设备端 WebView` 的 `[PAGE]` 变化 / `[NAV] FAIL` / `WebContent process terminated`；成功到 QEND 后看 `Agent 页` 的 chainlog/console，或调试页远程 `chainlog`、`sys.status()`。
- 远程 Agent 快捷脚本：`chainlog`、`status`、`capabilities`、`sys.status()`、页面扩展（b2/coreipc/sysExtras/HalfBoard 状态）。
- Mac 端还可以配合 `pymobiledevice3 syslog live` / `crash watch` 看系统级日志；App 侧重在页面侧与服务器侧对齐时间线。

## 默认设置

| 设置 | 默认 |
|---|---|
| 服务端 API 地址 | 首次为空（不写死 IP）；启动 `sl0web.py` 后，服务端会自动识别当前机器的 IPv4 并在终端、`/admin` 顶部与 `/sl0/api/state` 的 `server` 字段中显示实际地址（如 `https://<当前 Mac IP>:8443`），按实际网络填入 |
| 利用页 / WebView 地址 | 留空时自动使用 `serverBase + "/"`；也可显式填写当前服务的 HTTPS 地址（boringfail 主机名或带 IP SAN 的本地 CA 证书地址均可） |
| consoleHook | 关 |
| pagePoll | 开，1.0 s |
| 服务端日志轮询 | 0.6 s |

> 服务端不会固定使用某个 IP：`server.py` 通过当前接口列表/默认路由探测可用 IPv4（`local_ipv4s()`），设备访问时按 `Host` 头或检测到的 IP 生成跳转地址；WebTest 只需填服务端当前显示的实际地址即可。

API 客户端对自签 / 本地 CA / boringfail 证书均通过 `URLSessionDelegate` 信任；WKWebView 也通过 `WKNavigationDelegate` 的 challenge 回调接受服务器证书。
