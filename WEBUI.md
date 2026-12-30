# sl0web — 一键利用页面 + 实时设备控制台

`sl0web.py` 在原版 `server.py` 之上加了一层 Web 控制面，**不修改链页面与利用逻辑**：

- `/` — 手机端漏洞利用界面（一个按钮启动完整链）
- `/admin` — 实时监控后台 + 远程工具台（8 个功能面板）
- `/sl0/agent.js` — 链完成后注入到已接管页面的远程控制 Agent
- `/sl0/api/*` — 状态、启动运行、Agent 长轮询、命令队列、SSE 推送

它复用原版服务器的 boringfail TLS、`/r/<tag>` 跳转、全部 levers、beacon 接收、静态素材与 `/tools/*`。链页面本身保持字节级不变；Agent 只在链到达 QEND、`nc-native.js` 自动加载 `/tools/halfboard_inject.js` 时被追加加载（`?halfauto=1&sysextras=1&nc=1` 全部显式开启）。

## 启动

```bash
cd /Volumes/COW/27krw/sl0pra1n

# 生产（默认 boringfail HTTPS；需要已连接的 iPhone 供 /params 读取 os/model/build）
W18_UDID=<device-udid> .venv/bin/python sl0web.py --port 8443

# 或显式参数 + 后台运行
nohup .venv/bin/python -u sl0web.py --udid <device-udid> --port 8443 \
  > data/logs/sl0web.log 2>&1 &
echo $! > data/state/sl0web.pid
```

常用选项：

| 选项 | 说明 |
|---|---|
| `--port N` | HTTPS 端口（默认 8443） |
| `--udid UDID` | 目标设备（不传则读 `W18_UDID`；`/params` 的 `os=` 依赖它） |
| `--data DIR` | 运行数据目录（默认 `./data`，beacons.log、events、hub 状态都在这里） |
| `--no-boringfail` | 改为自签/本地 CA 证书（桌面浏览器调试用；Chrome 需要 `--ignore-certificate-errors`） |
| `--host 0.0.0.0` | 绑定地址（默认） |
| `--check` | 只检查前端文件与 TLS 引导，然后退出 |

启动后终端会打印：

```
sl0web: https://<自动识别/入口地址>:8443/  landing  |  /admin  dashboard  (tls=boringfail)
sl0web: detected IPv4(s): <当前机器可用 IPv4 列表>
```

- 手机访问：`https://<当前识别到的地址>:8443/`
- 电脑后台：`https://<当前识别到的地址>:8443/admin`（或 `https://127.0.0.1:8443/admin`，忽略证书告警）

> **IP 自动识别**：服务端启动时调用 `local_ipv4s()` 探测当前机器的接口 IPv4（优先设备直连/USB 网卡，其次默认路由与其它网卡），用它生成 TLS SAN、启动日志与跳转地址；设备访问时 `request_origin()` 优先使用请求的 `Host` 头；`/admin` 顶部的“主机 / 当前地址 / 检测到的 IPv4”和 `/sl0/api/state` 返回的 `server.{host,localIPv4s,origin,url}` 都会实时反映当前网络，不需要在仓库里写死某台机器的 IP。WebTest 首次使用时按启动日志或 `/admin` 显示的实际地址填写即可。

> 本 Web 流程**不需要** Web Inspector、Remote Automation、Developer Mode、DDI：设备只需要用 Safari 打开页面并点按钮，页面通过 beacon 上报，QEND 后由页内 Agent 主动与服务器通信。服务器侧仍需 `usbmux` 读到设备信息来填 `os=27.0.1`；如果 `--udid` 不可用，`/r/<tag>` 也会生成无 `os=` 的 URL（链可能因此失败），所以请确保 `/sl0/api/params` 返回了 `os`。

## 设备端流程

1. iPhone 用 Safari 打开 `/`（必须 HTTPS；boringfail DNS 后缀与链路本地地址可达）。
2. 页面显示目标设备 `iPhone19,7 · iOS 27.0.1 (24A446)` 与扩展清单；点击 **“开始利用链”**。
3. 前端调用 `POST /sl0/api/run/start`：
   ```json
   {"mode": "full"}
   ```
   服务器分配新 tag，返回 `/r/<tag>?m=full&halfauto=1&sysextras=1`，前端跳转。302 后进入规范链 URL：
   `w18-gcquiet4-gck-quiet2-pq.html?u=<tag>&os=27.0.1&<完整 LEVERS>&halfauto=1&sysextras=1`。
4. 链运行期间可在 `/admin` 实时看到阶段（`RUNNING → LANDING → READY → HELD` 或 `BAD-DRAW / LANDED-FAILED / NOFAKE / DIED`）。
5. 成功到达 QEND：
   - `nc-native.js` 包装的 `__ncFbBoot` 依次触发 `ncSysExtras()` 加载 `/native-call/sys_extras.js`（B2 + CoreIPC）与 `ncHalfboard()` 加载 `/tools/halfboard_inject.js`；
   - 后者的响应被 `sl0web.py` 追加了一段 loader，加载 `/sl0/agent.js`；
   - Agent 注册设备（`POST /sl0/api/agent/register`）并开始长轮询命令；
   - 设备端同时自动弹出 sl0pra1n 启动器（8 个 app）。
6. 若状态为 `BAD-DRAW`：需要**手动重启 iPhone**（网页无法远程重启），再回利用页点“重启后重试”。
   其他失败（`LANDED-FAILED / NOFAKE / DIED / STALLED`）：强制退出 Safari 后用新 tag 重试，**不需要重启**（同一启动保留抽签）。

“先检测启动抽签（Probe，不落地）”按钮走 `mode=probe` → `PROBE_LEVERS`，只 beacon `/probeD`；返回 `GOOD-DRAW` 后主按钮变为“运行完整利用链”。

## 后台 `/admin`

顶部：目标设备 chip、设备选择 chips、SSE 实时状态、站内链接。

| 标签 | 功能 |
|---|---|
| **监控** | 6 个统计卡；已运行设备卡片（在线/离线、型号、iOS、tag、IP、能力 chips：`sys N 方法 / B2 x0–x5 / CoreIPC / Halfboard / FileBrowser`）；运行记录表（状态、tag、模式、设备、IP、D、门禁 I/S/P、最近事件、时间、详情弹窗）；实时 Beacon 流（过滤、暂停、清空、点击展开 payload）。运行详情弹窗显示 kv 与完整 beacon 时间线。 |
| **控制台** | 在已接管页面全局作用域执行 JS（函数体，支持 `return` / `await`，等价 pwn eval 通道）；9 个快捷执行（页面概览、`sys.status()`、身份 id、`getcwd`、扩展状态、`getCapabilities`、`getStatus`、`getDeviceInfo`、`__log` 末尾）。 |
| **内存** | `read64Any` / `write64Any`（写入需勾选确认并读回校验）；字节读取（8 字节字循环 + hex/ascii）；`Target Flags`（commpage ASB，经 `sys.memmove`）；`addrof(document.body)` / `addrof(Uint8Array)`；`sys.memmove` / `sys.memset` / `sys.mmap` / `sys.munmap` 表单。 |
| **系统调用** | `window.sys.*` 全部方法下拉（来自设备注册的 `sysMethods`，离线回退完整 60+ 方法列表）+ JSON 数组参数 + 12 个快捷按钮；`sys.help()` 文档面板。 |
| **文件** | File Browser 等价功能：路径栏/面包屑/上一级、目录列表（点击进入/点击文件读取）、`stat64`、`mounts`、文本/Hex 视图、大小/截断/读取次数元数据、二进制自动回退 hex dump；读取上限 64 B–256 KiB。 |
| **浏览器** | 在已接管页面上下文 `fetch`（GET）与 `postUrl`（POST，支持 hex body），显示状态码、响应头、响应体。 |
| **CoreIPC** | `coreipcStatus`、注入 `sys_extras`、列出 `sys.coreipc` 方法；高层消息 `title / urlbar / clipboardString / clipboardURL / 原始 send`；沙盒扩展 `grantPaths / readGrantTokens / consume token / consumeGranted / issue`；通用 `sys.coreipc.<method>(...args)` 调用。 |
| **工具** | 10 个设备端工具卡 + 页面快照（沙盒 iframe 预览、新窗口打开、下载 HTML）+ 服务端只读页面链接 + 统计/可靠性面板。 |

设备端工具卡对应 Agent 命令：

| 工具 | 命令 |
|---|---|
| 打开/关闭 Halfboard 启动器 | `tools.openHalfboard` / `tools.closeHalfboard` |
| 链内 File Browser / 独立 `fb_inject` | `tools.openFileBrowser` / `tools.loadInjector {name:"fb"}` |
| 注入 `sys_extras` | `tools.sysextras` |
| 加载 Demo 覆盖层 | `tools.closeHalfboard` → `tools.loadInjector {name:"demo"}` |
| 页面快照 | `tools.snapshot`（`__halfHost.snapshotPage`，剥离 script 后返回 HTML） |
| 链路日志 / 能力 / 状态 / 设备信息 / Target Flags / ping | `chainlog` / `capabilities` / `status` / `deviceinfo` / `targetflags` / `ping` |

所有命令通过同一队列下发：`POST /sl0/api/device/<id>/cmd` → Agent 长轮询 `GET /sl0/api/agent/poll` 取走 → 执行 → `POST /sl0/api/agent/result` → 面板轮询 `GET /sl0/api/cmd?cid=` 显示结果（超时 45 秒）。

## Agent 命令一览

| 类别 | 命令 type | 底层 |
|---|---|---|
| 基础 | `ping`, `eval`, `status`, `capabilities`, `chainlog`, `deviceinfo`, `targetflags` | `window.__halfHost.*` / 全局 eval |
| 内存 | `mem.read64`, `mem.write64`, `mem.read`, `mem.memmove`, `mem.memset`, `mem.mmap`, `mem.munmap` | `__halfHost.memRead/memWrite`、`read64Any`、`sys.*` |
| 系统调用 | `sys.call {name,args}`, `sys.help` | `window.sys[name](...args)` |
| 文件 | `files.list`, `files.read`, `files.stat`, `files.lstat`, `files.mounts`, `files.statfs` | `__halfHost.listFiles/readFile`、`sys.stat64/listdir/mounts/statfs` |
| 网络 | `net.fetch`, `net.post` | `__halfHost.netFetch/postUrl` |
| CoreIPC | `coreipc.status`, `coreipc.call`, `coreipc.sys`, `sandbox.readTokens/consume/consumeGranted/issue/grant` | `__halfHost.coreipc*`、`window.sys.coreipc.*` |
| 工具 | `tools.sysextras`, `tools.openFileBrowser`, `tools.openHalfboard`, `tools.closeHalfboard`, `tools.snapshot`, `tools.loadInjector` | 启动器/注入器/Fetch+eval |

Agent 注册时上报 `info / status / caps / extras`；`extras` 含 `sysExtrasAuto`、`sysExtrasB2`、`sysExtrasB2Ok`、`sysExtrasCoreipc`、`sysExtrasCoreipcOk`、`halfboard`、`filebrowser` 等。`sys_extras` 是异步加载的，Agent 会在 1.5s / 5s / 12s 后重新注册以刷新能力状态。

## HTTP API

| 方法 | 路径 | 用途 |
|---|---|---|
| GET | `/` `/pwn` | 利用界面（phone UI） |
| GET | `/admin` `/dashboard` | 监控后台 |
| GET | `/sl0/agent.js` | Agent 脚本 |
| GET | `/sl0/api/state` | 快照：`params / server / stats / runs / devices / events` |
| GET | `/sl0/api/params[?refresh=1]` | 目标设备参数（带缓存，失败时保留上次好值） |
| GET | `/sl0/api/runs` `/sl0/api/run/<tag>` | 运行列表 / 单个运行（含 beacon 时间线） |
| GET | `/sl0/api/devices` `/sl0/api/device/<id>` | 设备列表 / 设备详情（含命令历史） |
| GET | `/sl0/api/beacons?tag=&limit=` | 最近 beacon |
| GET | `/sl0/api/cmd?cid=` | 单条命令状态/结果 |
| GET | `/sl0/api/stream` | SSE：`snapshot / beacon / run / device / command / ping` |
| POST | `/sl0/api/run/start` | `{mode:"full"\|"probe"}` → 分配 tag、记 run、返回 `/r/<tag>?...` URL |
| POST | `/sl0/api/device/<id>/cmd` | `{type,args}` → 入队，返回 `cid` |
| POST | `/sl0/api/agent/register` | Agent 注册/刷新设备 |
| GET | `/sl0/api/agent/poll?id=&tag=&wait=15` | Agent 长轮询（最长 20s，命令入队立即唤醒） |
| POST | `/sl0/api/agent/result` | Agent 回传命令结果 |
| POST | `/sl0/api/agent/heartbeat` | Agent 心跳（可选） |

原始 `/status`、`/params`、`/params/levers`、`/live/summary`、`/live/log`、`/live/stream`、`/r/<tag>`、`/g`、`/guide.html`、`/index.html` 与 `/tools/*` 全部保留。

## 运行状态机

`PENDING → RUNNING → {GOOD-DRAW | BAD-DRAW | LANDING → READY → HELD}`；失败分支 `LANDED-FAILED / NOFAKE / DIED / STALLED / ABORTED / DEFUSE`。

- `D` 非零 → `LANDING`；`pl/install.ret && pl/selftest.ok && pl/phasec.ok` 全真 → `READY`；Agent 注册（tag 关联）→ `HELD`。
- `D == 0x0` 或 `probeD == 0x0` → `BAD-DRAW`。
- `nofake` 或 `done err=no-fake` → `NOFAKE`。
- `D` 已落地但任一门禁 false / `done` / `abort` / 超过 300s 无进展 → `LANDED-FAILED`。
- 未落地且超过 300s 无 beacon → `STALLED`。

Hub 状态持久化到 `<data>/sl0/state.json`（设备、命令、尚无 beacon 的 pending run）；启动时从 `beacons.log` 尾部（最多 4 MiB）重建运行记录，因此重启不丢历史。

## 扩展启用情况与说明

- **全部显式开启**：`nc=1`（在 `LEVERS` 内）、`halfauto=1`、`sysextras=1`；链完成后自动加载 Halfboard 启动器、File Browser 钩子、`sys_extras`、Demo 注入器可用。`boringfail` 为默认 TLS 路径。
- **`sys_extras.js` 同时支持 Air 24A437 与 A20/24A446**：模块按现场静态 `pf`（Air `0x1ea09d820` / A20 `0x1ea77a708`）自动选表；A20 表在 iPhone19,7/24A446 实测通过（B2 必需门禁 `ok=true`、CoreIPC 门禁 `ok=true` + WebKit 4 个 gate、`anchor/netAnchor` 通过、0x0c01→0x0dfb 返回 `com.apple.app-sandbox.read` token 并成功 consume、`targetflags` 经 `sys.memmove` 读到 commpage ASB）。仅可选的 `b2Backup` gate 在 A20 上读回空（不影响 B2，主/备 dispatcher 均通过）。后台能力 chips 以 `*Ok` 门禁结果为准（`B2 x0–x5 ✓/✗`、`CoreIPC ✓/✗`），Console 的“扩展状态”和 Tools 的输出可看到原始 gates。
- 写入类系统调用仍由 `window.sys` 的 tmp 守卫限制在 PluginKit 容器目录；原始 CoreIPC `send`、内存写入、沙盒扩展调用属于强副作用操作，面板按钮已按危险操作样式区分。
- `/admin` 没有登录鉴权，默认监听 `0.0.0.0`；仅在可信隔离网络使用。

## 新增文件

| 文件 | 说明 |
|---|---|
| `sl0web.py` | Web 服务器入口（继承 `server.Handler`）+ API/SSE/Agent 注入 |
| `sl0hub.py` | 运行状态机、设备注册、命令队列、SSE 分发、持久化、beacons.log 重建 |
| `web/pwn.html` | 手机端利用界面 |
| `web/dashboard.html` | 监控后台 + 8 个工具面板 |
| `web/sl0-agent.js` | 页内远程控制 Agent |
| `tests/test_sl0hub.py` | Hub 离线自测（状态机/命令/持久化/SSE） |

离线验证：

```bash
python3 tests/test_sl0hub.py          # SL0HUB TESTS PASS
node --check web/sl0-agent.js
```

## A20 / 24A446 移植验证记录

- **`nc-native.js`（A20|24A446）**：`pf=0x1ea77a708`、slide gate `conf=1`、JSC ops 5/5（`invoke=0x1ec130448→0x1ab4aba18`、`memfill=0x1eb025758→0x19b12fdb4`、`memcopy=0x1eb025748→0x19b12fdb0`、`noop=0x1e923e258→0x183e64ab4`、`dispatch=0x1e9242738→0x18400a9c4`）、`_munmap` A20 code gate（`0xa9be4ff4dac1a7fe`）。
- **真机全链 `wmy6as8yo.h`（iPhone19,7 / 24A446，S=0x1f874000）**：
  - `sys.status()`：32 slots / `bad=[]` / `jsc=dispatch,invoke,memcopy,memfill,noop` / `jscBad=[]`；
  - `sys.memset` 实写 `0x41×8` 读回 `0x4141414141414141`（`match=true`）；`sys.memmove` 从 `pf` 复制 `0x70` 成功；
  - `b2.gates().ok=true`、`coreipc.gates().ok=true`（`webkit` 4/4 checks 通过）；
  - `coreipc.anchor()` / `netAnchor()` ok；0x0c01 `grantPaths(["/System/Library/CoreServices/SystemVersion.plist"])` → `delivered=true` → `0x0dfb` 携带 `com.apple.app-sandbox.read` / 目标路径 token → `consumeGrantedToken(0)` ok（handle=6）；
  - Halfboard `targetflags` 经 `sys.memmove` 读取 commpage ASB 成功（`note="gate open · boot-random · sys.memmove"`）。
