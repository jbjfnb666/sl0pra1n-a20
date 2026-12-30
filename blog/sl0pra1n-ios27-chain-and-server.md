---
title: "sl0pra1n 技术全解：iOS 27 Safari 漏洞链、A20 移植与 sl0web 远程控制服务端"
slug: sl0pra1n-ios27-safari-chain-and-server
published: true
---

> 本文记录我们对 **sl0pra1n**（iOS 27 Safari WebContent 漏洞链）的二次开发、A20/24A446 移植、KASLR 信息泄漏模块接入，以及配套服务端 **sl0web / sl0hub** 与设备端 **WebTest** 的完整技术实现。
>
> 所有测试均在自己的测试设备（iPhone 18 Pro Max，`iPhone19,7`，A20，iOS 27.0.1 / `24A446`）与实验室环境中完成。文中涉及的漏洞在更高版本 iOS 中已修复；本文聚焦架构、原理与工程化实现，不包含可直接复用的武器化 payload。

---

## 一、项目目标与能力边界

### 1.1 目标环境

| 项目 | 配置 |
|---|---|
| 主测试设备 | iPhone 18 Pro Max（`iPhone19,7`，A20） |
| 系统版本 | iOS 27.0.1（`24A446`） |
| 浏览器 | Safari（系统 WebContent 进程） |
| 参考平台 | iPhone Air（`iPhone18,4`，A19 Pro，iOS 27.0 / `24A437`） |
| 服务端 | macOS + Python 3.14（`sl0web.py`，HTTPS 8443） |
| 设备端控制台 | 自建的 `WebTest` App（`com.jbjf.webtest`） |

需要特别注意：**必须使用 Safari 打开链页面**。内嵌 `WKWebView` 虽然能加载页面并看到部分阶段日志，但会触发 `NOFAKE`，无法完成原生调用阶段的落地。因此服务端把 Safari 作为唯一有效的链执行环境，WebTest 的 WebView 只用于调试与快速查看状态。

### 1.2 能力分层

这条链当前提供的是 **WebContent 用户态到原生调用** 的能力，不是完整越狱：

| 层级 | 能力 | 说明 |
|---|---|---|
| L1 | JS 对象地址泄漏、`addrof`、任意读/写 | Safari WebKit UAF + Brotli 越界写 |
| L2 | 原生调用 x0–x5 | 复用已签名的 dyld cache 槽位与 `std::function` 分发器 |
| L3 | 文件/syscall 原语 | 用 B2 分发器调用 `open`/`pread`/`fsetxattr` 等真实 libsystem 入口 |
| L4 | CoreIPC / 有限沙盒扩展 | `0x0c01` 消息链拿到并消费 `com.apple.app-sandbox.read` token |
| L5 | KASLR slide 恢复 | `decmpfs` 压缩页释放后泄漏（仅信息泄漏，不提供任意内核读写） |
| 扩展 | Halfboard 控制台、File Browser、Kernel Lab、ARW 测试页 | 均运行在已接管的 WebContent 上下文 |

刻意没有集成到当前链路中的部分：

- **Terminus（ANE 内核读写）** 未集成；KASLR 泄漏本身不会自动变成内核读写；
- 没有 PAC 绕过；
- 没有持久化越狱或内核补丁；
- ARW（CVE-2026-132519）只作为独立的 JSC 任意读写研究页，不参与主链。

---

## 二、总体架构

### 2.1 组件关系

```text
                    ┌──────────────────────────────────────────────┐
                    │              macOS 主机                        │
                    │                                              │
  Safari (iPhone)   │  server.py  ── HTTPS /r/<tag> /beacon/*       │
  ┌──────────────┐  │      │                                       │
  │ 链页面        │──┼──────┘                                       │
  │ 112615 UAF   │  │                                              │
  │ 111497 Brotli│  │  sl0web.py  ── / (手机落地页) /admin (后台)    │
  │ nc-native.js │  │      │                                       │
  │ sys_extras.js│  │  sl0hub.py  ── 状态机 / SSE / 命令队列          │
  │ Halfboard    │  │      │                                       │
  │ Agent        │◄─┼──────┘                                       │
  └──────┬───────┘  │                                              │
         │ USB/Wi-Fi│  WebTest.app（设备端日志/调试/手动起链）       │
         └──────────┤                                              │
                    └──────────────────────────────────────────────┘
```

### 2.2 关键文件职责

| 路径 | 职责 |
|---|---|
| `server.py` | 原始链页面服务器：TLS、`/r/<tag>` 302 规范化、levers 注入、`/beacon/*` 记录、静态资源 |
| `w18-gcquiet4-gck-quiet2-pq.html` | 主链页面（漏洞利用、状态机、beacon 上报） |
| `prims-portable-15.js` | 跨版本基础原语 |
| `nc-native.js` | 由 `native-call/airpage.py` 按 (SoC, Build) 生成的 A20/24A446 原生调用 glue 与证据面板 |
| `native-call/sys_extras.js` | 独立模块：`window.sys.b2`、`window.sys.coreipc`、`window.sys.kaslr`、B2 系统调用表 |
| `tools/halfboard.html` / `tools/halfboard_inject.js` | 接管的页面上的 launcher/控制台（File Browser、CoreIPC、Kernel 等） |
| `sl0web.py` | 在原 `server.py` 之上提供落地页、`/admin` 控制台、Agent 注入和 `/sl0/api/*` |
| `sl0hub.py` | 运行/设备状态机、beacon 处理、SSE 广播、远程命令队列 |
| `web/sl0-agent.js` | 链完成后注入页面的远程控制 Agent |
| `webtest/` | Swift/UIKit 设备端测试 App：WebView 调试、运行控制、双端日志、Agent 调试 |
| `tools/kaslr_*` + `tools/gen_kaslr_slide_data.py` | KASLR 新鲜文件泄漏、主机投票、候选缓存生成 |
| `tools/arw/` | CVE-2026-132519 ARW 独立测试页 |

---

## 三、漏洞利用链详解

### 3.1 CVE-2026-112615：Style::Scope UAF 与 TZone 抽签

**漏洞位置**：WebKit `Style::Scope::createOrFindSharedShadowTreeResolver` 的释放后使用问题（WebKit Bugzilla 324735，iOS/Safari 27.2 修复）。公开致谢记录为 OpenAI Codex Security（Amy Burnett、Euntae Jang、Chris Rohlf）与 Anthropic Research。

利用思路：

1. 页面构造大量 touch 对象与共享 shadow tree resolver 状态；
2. 在 font promise 重入窗口触发 `Style::Resolver`（416 字节）的引用计数递减与释放；
3. 通过一个已经失效但仍存活的 `JSTouch` 包装器，读取被释放的 416 字节块 `R`；
4. 用 `PointerEvent` 等 416 字节大小类的对象分配来复用 `R`。如果复用成功，伪造 `Touch` 的 getter 会读到新对象的字段，例如 `pageY` 对应 `Event::m_target`（偏移 `+0x38`），从而泄漏出 `#pD` 节点的真实 `Node*`（记为 `D`），并进一步派生出 `addrof` 能力。

#### 为什么需要“抽签”？

这一步的成败取决于 WebKit **TZone（DOM/样式对象分配器）的随机分桶**，而不是简单的堆喷数量。

根据逆向分析（`RESEARCH.md §1.1.1`）：

```text
seed = f(kern.boottime（秒+微秒）, processName, &s_heapRef)
bucket(type) = HMAC-SHA256(seed, &s_heapRef_of_type) % bucketCount
```

- 416 字节大小类在 iOS 27.0.x 上分为 **3 个 bucket**；
- 该大小类里约有 10 种类型：`PointerEvent`（408）、`CSSTransition`（408）、`PerformanceMonitor`（408）、`LegacyRenderSVGRoot`（408）、`SimulatedPointerEvent`（408）、`RenderButton`（416）、`WebProcessGraphicsContextGLCocoa`（416）、`WebCodecsAudioEncoder`（416）、`Style::BuilderState`（416）和 `Style::Resolver`（416）；
- 只有和 `Style::Resolver` 落在**同一个 bucket** 的 JS 可达载体（如 `PointerEvent`、`click()` 产生的 `SimulatedPointerEvent`、`SVGSVGElement`、`AudioEncoder`）才能真正复用 `R`；
- 如果 bucket 不匹配，页面再怎么 spray 也不会命中 `R`，伪造的 `Touch.pageY` 始终为 0，即 `D=0x0`，链在 `/batch3` 之后中止。这就是 `BAD-DRAW`，而 Safari 白屏正是 WebContent 渲染进程在该失败路径后崩溃/被清理的表现。

因为种子输入包含 `kern.boottime`，**重启会重新洗牌**；同一次启动里重复刷新，分桶结果基本不变。实测与上游文档记录（Air 24A437  overnight 样本）显示，只有约 **7% 的启动**能拿到好签，所以规范流程要求：

1. 先用 `?probe=1&skippool=1` 的快速 Probe 测 `/probeD`；
2. 同一启动间隔一段时间连续测两次；
3. 两次都非零才锁定为好签；两次都为 0 才确认坏签并重启；
4. 连续两次好签才进入完整链，因为开机后系统对时可能微调 `kern.boottime`，导致好签翻转。

另外，链必须通过 **HTTPS** 加载：iOS 27 下非回环 HTTP 会选择带 `WebContent.EnhancedSecurity` 的进程名，TZone 种子和堆行为都会不同；HTTPS 才能保持普通 WebContent 进程，获得预期的利用环境。

### 3.2 CVE-2026-111497：Brotli block-switch 越界写

**漏洞位置**：`libcompression` 1.0.9 的 Brotli 解码器 block-switch 越界写（公开致谢：OpenAI Codex Security 的 Khai Tran 与 Sylvie Mayer）。在 Safari 中可通过 `DecompressionStream('brotli')` 从 WebContent 触达。

它提供的是**受控的字节写原语**，链利用它完成：

- 在可控地址上构造伪造的 C++ DOM 节点、伪造 `StringImpl` 和伪造 `JSArray`；
- 锚点（anchor）校验：`JSType == 0x2e`（ArrayType）、`indexingType == 0x07`（ArrayWithDouble）、`publicLength == 4`、`bits(1.1)`/`bits(2.2)`；
- 通过三次 8 字节写重定向 `JSArray` 的 butterfly，获得任意读/写（ARR[0]/ARR[1] 的两次读取和恢复）；
- 通过 `stopPropagation()` 的无 spill u16 OR 写完成事件标志位的修改。

页面在进入 native-call 前要求 `/pl/install`、`/pl/selftest`、`/pl/phasec` 全部返回真；任一失败即终止，避免在不确定的堆状态下继续。

### 3.3 原生调用：从 x0–x3 到 x0–x5

拿到 WebContent 内的任意读写后，目标是在不写内核代码的情况下复用进程中已经存在的已签名代码。链采用两级组合：

1. **invoke 分发器**：`std::function` 的 invoke 分发器读取 `[x1+0x30]` 作为控制字（`>=8`，bit1/bit2 选择不同间接寻址路径），并从控制结构里加载 callee 与参数寄存器；通过已签名的 cache 槽位进入目标函数，得到 `x0–x3` 控制。
2. **setter + dispatcher 组合**：libwebrtc 的 setter 从 `X8/X9` 加载 `x4/x5`、`x2/x3`，MediaToolbox 的分发器保留 `x2–x5` 并加载 callee。两级串联可以在最终目标处同时控制 `x0, x2, x3, x4, x5`，而 `x1` 保持为已签名的 callee qword。

A20/24A446 的关键原生槽位（均经设备 dyld cache 实测并用指令字节 gate 校验）：

| 能力 | 槽位 | A20 目标 | 说明 |
|---|---|---|---|
| JSC invoke | `0x1ec130448` | `0x1ab4aba18` | `std::function` invoke，x0–x3 |
| JSC memfill | `0x1eb025758` | `0x19b12fdb4` | 批量填充 |
| JSC memcopy | `0x1eb025748` | `0x19b12fdb0` | 批量拷贝 |
| JSC noop | `0x1e923e258` | `0x183e64ab4` | 空操作跳板 |
| JSC dispatch | `0x1e9242738` | `0x18400a9c4` | 间接分发 |
| B2 `open` | `0x271869138` | `0x235d4a668` | libsystem `_open` |
| B2 `pread` | `0x1e8738380` | `0x235d451b4` | 64 KiB 读 decmpfs 输出 |
| B2 `fsetxattr` | `0x271869080` | `0x235d4b8cc` | 写入 `com.apple.decmpfs` xattr |
| B2 `fsetattrlist` | `0x271869078` | `0x235d4da20` | 设置 `UF_COMPRESSED` |
| B2 `fstat64` | `0x1e8738320` | `0x235d453a4` | 校验文件状态 |
| B2 `close` | `0x271868fd0` | `0x235d452a8` | 关闭 fd |

`nc-native.js` 由 `native-call/airpage.py --model iPhone19,7 --build 24A446 --out nc-native.js` 生成，内部包含：

- 按 `(SoC family, BuildVersion)` 索引的槽位表（A20/24A446）；
- `PF_STATIC`、`JSC_OPS_BY_KEY`、`MUNMAP_OPS_BY_KEY` 等运行时数据；
- `?nc=1` 时由 `server.py` 注入页面的原生调用行和只读证据面板。

每个槽位在使用前都要通过 **instruction gate** 校验目标函数前若干字节（例如 A20 的部分 PAC prologue 是 `0xdac1a7fe`，与 Air 的 `0xd503237f` 不同；WebKit 的相对分支也有差异），避免把错误地址当成可调用目标。

#### `sys_extras`：B2 与系统调用桥

`native-call/sys_extras.js` 在已接管的页面里挂载：

- `window.sys.b2`：原始 x0–x5 分发器，支持 `slot/target/gates/prepare` 和返回读取；
- `window.sys.coreipc`：CoreIPC 发送端；
- `window.sys.kaslr`：decmpfs 文件原语与 KASLR 分析器；
- `window.sys.errno()` / `sys.errnoName(n)`：读取静态 `_errno`，帮助区分 `ENOSPC`/`EACCES`/`EPERM` 等失败原因。

在 A20 上还观察到并验证了：`sys.memset` 写入并读回 `0x4141414141414141`、`sys.memmove` 从实时 `pf` 复制 0x70 字节；B2 和 CoreIPC 的 gates 全部通过；`anchor()` / `netAnchor()` 正常。JSC ops 表则使用独立的 A20 实测目标值（`invoke`、`memfill`、`memcopy`、`noop`、`dispatch`），离线测试 `test_jsc_ops_table.py` 34 项通过。

### 3.4 CVE-2026-113897：CoreIPC 与有限沙盒扩展

**漏洞位置**：WebKit `0x0c01` `PropagateDragAndDrop` 进程模型问题（WebKit Bugzilla 328129，Safari 27.2 修复；公开致谢 Mohit Negi (RootXLabs.ai)、Stan S、Luke Francis、Jackson Kuja）。

在已接管的页面里，`sys.coreipc` 通过 `grantPaths([...])` 发送 `0x0c01` 消息，并解析返回的 `0x0dfb` 消息里的 sandbox extension token。A20 上的验证结果：

- 对 `/System/Library/CoreServices/SystemVersion.plist` 发起 `grantPaths`，能收到带 `com.apple.app-sandbox.read` 的 token；
- 通过 `consumeGrantedToken(0)` 成功消费，返回 `handle=6`；
- 对 AddressBook 路径请求时拿不到 token，说明服务端只允许很窄的路径白名单，并不是任意文件读取。

这个能力被封装进 File Browser / CoreIPC 面板，用于在沙盒内读取允许的文件；它不提供内核权限。

### 3.5 KASLR slide 恢复：CVE-2026-132470 与 CVE-2026-113910

这是近期接入的重点模块。严格来说，它是 **KASLR 信息泄漏**，不是内核读写利用。

#### 两个 decmpfs 信息泄漏

| 模式 | CVE | 压缩类型 | xattr | 已知明文前缀 | 修复版本 |
|---|---|---|---|---|---|
| `lzfse`（默认） | CVE-2026-132470 | 11（LZFSE/LZVN） | 58 字节 `bvxn` | 698 字节 | iOS 27.3 |
| `lzbitmap`（可选） | CVE-2026-113910 | 13（LZBITMAP） | 370 字节 `ZBM\x09` period-0 | 0（全部为 stale page 字节） | iOS 27.2 |

漏洞位于 `libcompression` / `AppleFSCompressionTypeZlib` 对 `com.apple.decmpfs` 内联压缩文件的解压路径：构造一个截断的 LZFSE / LZBITMAP 流写入 xattr，设置 `UF_COMPRESSED` 后读取文件，解压输出中的页可能未被完整初始化，从而把**之前释放的内核页内容**泄漏到用户态读缓冲区里。公开 PoC 致谢 @ecc521。

在 WebContent 里，我们通过 B2 调用真实的 libsystem 入口完成全流程：

1. `sys.kaslr.containerPath()` 获取当前 WebContent 的 PluginKit 容器路径；
2. `mkstempDprotected` 创建**全新临时文件**（必须 fresh-file；复用同一文件会命中 UBC 头锁/LIFO，字节几乎不变）；
3. `fsetxattr` 写入 `com.apple.decmpfs` 的压缩流；
4. `fsetattrlist` 设置 `ATTR_CMN_FLAGS = UF_COMPRESSED`；
5. `fstat64` 校验大小/标志；
6. `pread(fd, 64 KiB, 0)` 读取解压结果到 JS 的 `ArrayBuffer`（显式 buffer 地址，性能稳定）；
7. `analyze()` 遍历 64 KiB 数据，统计 foreign 字节、`0xfffffe` 内核虚址带（KVA band）、指针计数、frame-chain 页等；
8. `close` 关闭 fd；清理时用 `ftruncate` 截到 1 字节而不是 `unlink`，因为 WebContent 沙盒对 `unlink` 返回 `EPERM`。

因为新文件的 4 个输出页会留在新文件的 UBC 里，连续采样会**沿着 VM 空闲链表向前走**，而不是反复读同一个刚释放的页；再叠加内存压力和 worker churn（约 700 MB/轮，受 8 GiB 剩余空间保护）可以显著提高命中率。压力文件在收尾时全部用 `ftruncate` 缩为 1 字节。

#### 主机投票（host voter）

单次泄漏的字里既有内核指针，也有噪声，不能直接当 slide 使用。主机侧 `tools/kaslr_slide_host.py` 的做法是：

1. 解析**完全匹配的 kernelcache**（校验 UUID、text exec 基址等；A20/24A446 使用约 75 MB 的精确 kernelcache 镜像，不能用其他构建替代）；
2. 构造候选集合：
   - `__TEXT_EXEC` 中每条 `call` 指令之后的返回地址（低 32 位）；
   - 链式 fixup 的 data-pointer 候选；
3. 对泄漏出的每个 64 位 word，取其低 32 位，在对应低 14 位（`slide_align=0x4000`）桶里与候选投票；
4. 判定条件：`best >= 4` 且（`runner_up == 0` 或 `best >= 2*runner_up` 或 `best >= 6`）；
5. 发布前再次检查 BootSession、页面 `S`、hold 标记与采集模式，通过 `window.setKaslrSlide({...})` 只写入内存（不落盘），并验证 parent/Halfboard iframe 显示一致。

A20/24A446 的缓存元数据（由 `tools/gen_kaslr_slide_data.py` 从本机 kernelcache 生成）：

- kernel UUID：`99771081-F0A2-3AA5-A97F-3A3FCEE987C3`
- 候选：884,774 个 `__TEXT_EXEC` 返回地址 + 143,033 个 data-pointer
- `kern_base = 0xfffffe000700c000`
- `text_exec_base = 0xfffffe0008504000`，`text_exec_size = 0x2f74000`
- `slide_align = 0x4000`，`nslides = 262144`

Air 24A437 则是另一组候选（875,601 text + 141,368 pointer，UUID `A5A62616-...`），所以页面会按 kernelcache 元数据 fail-closed，不匹配就拒绝发布。

#### 页面内 API

在已接管的页面上可直接使用：

```js
window.sys.kaslr.gates()                 // 检查 B2/slot gates
window.sys.kaslr.containerPath()         // PluginKit 容器
window.sys.kaslr.one({                   // 单次 fresh-file 采样
  mode: "lzfse",                         // 或 "lzbitmap"
  returnBytes: false
})
window.sys.kaslr.analyze(view, { mode: "lzfse" })
window.sys.kaslr.run(20, { mode: "lzfse", keep: true })
window.sys.errno()                       // 最近一次失败系统调用的 errno
```

现场工具链还包含 `tools/kaslr_fresh_exp.js`（`fresh_churn` 自动采样、压力与 worker 调度、hold 校验、统计输出）以及 `tools/kaslr_oneshot*.js` 等诊断脚本。机上验证流程是：Safari 完整链拿到 HELD → 确认 `sys.kaslr.gates()` → 跑 `fresh_churn` 采集 → 把 `words`/`chainDetails` 导出给主机 voter → 通过后发布 slide。KASLR 状态严格绑定当前 BootSession，不能跨启动复用。

### 3.6 ARW：CVE-2026-132519（独立研究）

`Safari-27.2.1-arw` 对应的 CVE-2026-132519（WebKit BZ 328108）是 JavaScriptCore FTL 中 `for-in` 的 `EnumeratorPutByVal` lane confusion。它在 Worker 中构造 JIT 代码，最终得到：

- `addrof`；
- 无检查的 `read64` / `write64`（通过 wasm portable-binding alias，覆盖整个地址空间）；
- 禁用 GC 以保持稳定性。

公开测试记录是 iOS 27.2.1（`24B156`）的 iPhone 16 Pro 与 macOS 27.2.1；作者声称适用于 Safari 27 全版本。它同样要求 HTTPS + JIT（HTTP 页面会触发 `LANE-DIED`）。目前我们把它放在 `tools/arw/` 作为独立研究页，尚未在 iOS 27.0.1 / 24A446 上完成验证；它是 ARW-only，不含 PAC 绕过。

---

## 四、A20 / 24A446 移植与验证

原项目主要面向 A19 Pro（iPhone18,4 / 24A437）与 24A446 的 A19 设备；移植到 A20（iPhone19,7 / 24A446）不是简单改型号，而是重做设备相关表。

### 4.1 移植要点

| 项目 | A20 / 24A446 处理 |
|---|---|
| SoC 自动识别 | 用 `window.__pg.pf`（实时 UText pFuncs）减去 `__pg.S` 得到静态 `pf`：A20 为 `0x1ea77a708`，Air 为 `0x1ea09d820`；据此选择 `USE_A20` 表 |
| B2 地址表 | 独立 `B2_ADDR_A20` / `COREIPC_ADDR_A20`，所有 slot/target 与 gate 指令字节均从设备 A20 dyld cache 实测 |
| JSC ops | `invoke`、`memfill`、`memcopy`、`noop`、`dispatch` 逐一换成 A20 目标 |
| KASLR 文件 syscall | 新增 `sandboxContainerPathForPid`、`open`、`mkstempDprotected`、`fsetxattr`、`fsetattrlist`、`pread`、`close`、`fstat64`、`unlink`、`writev` 十个 B2 条目，另有 A20 的 `ftruncate` 规格 |
| `_errno` | A20 静态 `_errno` 为 `0x27066c6c8n`，与 Air 不同；用于 `sys.errno()` 与失败诊断 |
| Halfboard Kernel | A20 kernelcache 元数据接入 `KASLR_DERIVE_EXPECT`；Kernel Lab 使用 A20 的候选缓存 |
| 页面生成 | `airpage.py --model iPhone19,7 --build 24A446` 重新生成 `nc-native.js`；保留 Air/A19 表作为离线测试默认值 |

### 4.2 验证记录

已完成的 A20 验证包括：

- **原生调用链**：23/23 行通过，`/pl/install`、`/pl/selftest`、`/pl/phasec`、`/budget`、QEND 全部成功，Agent 上线；
- **JSC / 内存原语**：A20 JSC ops 表通过，`sys.status().jscBad == []`；`sys.memset` 写入/读回 `0x4141414141414141` 一致，`sys.memmove` 成功复制 0x70 字节；
- **B2 / CoreIPC**：`b2.gates().ok == true`、`coreipc.gates().ok == true`，WebKit gates 4/4，`anchor()` / `netAnchor()` 正常；
- **CVE-2026-113897**：`grantPaths` → `0x0dfb` token → `consumeGrantedToken(0)` 返回 `ok=true handle=6`，且 AddressBook 路径拿不到 token；
- **ASB target flags**：通过 `sys.memmove` 读取 commpage 的 ASB USER/KERN 值，`Halfboard` 显示正常；
- **KASLR 模块**：LZFSE + LZBITMAP 两模式、A20 地址与候选缓存生成、离线测试全部通过；在设备侧做实际 slide 采集仍受 TZone 抽签限制（多次启动 `probeD=0x0`，属于 `BAD-DRAW`，不是链代码回归）。

离线测试覆盖（全部通过）：

| 测试 | 通过项 |
|---|---|
| `tests/test_kaslr_analyze.js` | 19 |
| `tests/test_sys_extras_a20.js` | 57 |
| `tests/test_sys_extras.js` | 151 |
| `tests/test_sys_extras_integration.js` | 19 |
| `tests/test_jsc_ops_table.py` | 34 |
| `native-call/test_ui.py` / `test_gate_analysis.py` / `airpage.py --check` | 全部通过 |

---

## 五、服务端技术实现

### 5.1 数据面：`server.py`

原版 `server.py` 负责链页面和证据流，核心设计：

- **TLS 引导**：默认使用 boringfail（CVE-2026-114015）方式：伪造叶子证书 + 真实公网通配符链 + 解析链路本地 IPv4 的虚线域名，仅用 DNS/SNI 定位，不实际访问第三方服务器；也可切换 `--no-boringfail` + 本地 CA/自签证书。HTTPS 是链可用的前提。
- **路由与 levers**：`GET /r/<tag>?...` 302 跳转到规范页面 URL，把 `os=27.0.1` 与完整 levers（`iso=1`、`gc=1`、`stages=...`、`stages2=uc1,uc2,pe`、`cap=1`、`probe` 等）拼好；`?m=probe` 对应 `PROBE_LEVERS`（`probe=1&skippool=1`），只上报 `/probeD`，用于快速判断 TZone 抽签。
- **参数探测**：通过 `pymobiledevice3 usbmux` 读取所连设备信息填充 `os/model/build/udid`，`/params` 带 TTL 缓存与失败回退，避免 usbmux 抖动导致页面 URL 缺 `os=`。
- **Beacon 证据链**：所有 `/beacon/<tag>/<stage>` 请求追加到 `data/beacons.log` 与 `data/w18-events.jsonl`；原始页面行为、beacon 名称和 payload 结构都不变。
- **链完成后扩展**：`?nc=1` 时仅向页面注入一个 `<script src="/nc-native.js">`，其余链页面字节保持不变；这是后续 native-call、QEND 面板、自动加载 Halfboard/Agent 的入口。

### 5.2 控制面：`sl0web.py` + `sl0hub.py`

`sl0web.py` 继承原 `server.py` 的 Handler，在不改动链逻辑的前提下增加 Web 控制面：

```text
GET  /                        手机端一键利用页（开始利用链 / 先检测抽签）
GET  /admin                   实时监控 + 远程工具台
GET  /sl0/agent.js            链接管后注入的远程控制 Agent
*    /sl0/api/*               状态、运行、设备、Agent、SSE API
GET  /tools/halfboard_inject.js  原文件 + Agent loader 追加
```

主要 API：

| 方法/路径 | 作用 |
|---|---|
| `GET /sl0/api/state` | 快照：`params / server / stats / runs / devices / events` |
| `GET /sl0/api/runs`、`/sl0/api/run/<tag>` | 运行列表 / 单次运行详情与 beacon 时间线 |
| `POST /sl0/api/run/start` | 分配新 tag、创建运行并返回 `/r/<tag>?m=full|probe&halfauto=1&sysextras=1` |
| `GET /sl0/api/beacons?tag=&limit=` | 已解析 payload 的最近 beacon |
| `POST /sl0/api/device/<id>/cmd` | 下发 Agent 命令（入队并返回 `cid`） |
| `GET /sl0/api/cmd?cid=` | 查询命令状态/结果 |
| `GET /sl0/api/agent/poll` | Agent 长轮询（最长约 20 秒，入队立即唤醒） |
| `POST /sl0/api/agent/register` / `heartbeat` / `result` | 设备注册、心跳、结果回传 |
| `POST /sl0/api/agent/log` | Agent 页 console/chainlog 上报 |
| `GET /sl0/api/logs?src=...&offset=` | 按字节偏移增量拉取服务端/解码 beacon/事件/设备日志 |
| `GET /sl0/api/stream` | SSE：`snapshot / beacon / run / device / command / ping / devlog` |

`sl0hub.py` 是进程内的状态机与事件总线，围绕四类对象：

- **runs**：`tag -> {phase, D, gates, beacons, agent, state}`；启动时从 `beacons.log` 尾部重建，避免重启丢失历史；
- **devices**：`deviceId -> {tag, info, status, caps, extras, commands, lastSeen}`；
- **feed**：全局最近 beacon 流；
- **subs / commands**：SSE 订阅队列与设备命令队列。

运行状态判定严格基于真实证据：

```text
PENDING → RUNNING → { GOOD-DRAW | BAD-DRAW | LANDING → READY → HELD }
                                  └→ LANDED-FAILED / NOFAKE / DIED / STALLED / ABORTED / DEFUSE
```

- `D` 非零 → `LANDING`；
- `/pl/install.ret`、`/pl/selftest.ok`、`/pl/phasec.ok` 全真 → `READY`；
- Agent 注册并按 tag 关联成功 → `HELD`；
- `D == 0x0` 或 `probeD == 0x0` → `BAD-DRAW`；
- `nofake` 或 `done err=no-fake` → `NOFAKE`；
- 超时无 beacon → `STALLED`；渲染进程崩溃/连接断开 → `DIED`。

### 5.3 QEND 注入链与页面隔离

整个设计最关键的约束是：**在链运行期间不向页面引入任何额外分配、定时器或 DOM**，否则会改变 WebContent 堆布局和 TZone 时序。因此 Agent 与扩展只在 QEND 之后注入：

1. 页面到达 QEND 时调用 `__ncFbBoot`；
2. `nc-native.js` 在 QEND 包装了该函数，依次触发：
   - `ncSysExtras()` → 加载 `/native-call/sys_extras.js`（B2/CoreIPC/KASLR）；
   - `ncHalfboard()` → 加载 `/tools/halfboard_inject.js`；
3. `sl0web.py` 对 `/tools/halfboard_inject.js` 的响应追加 Agent loader；
4. loader 动态插入 `/sl0/agent.js`，Agent 在已接管的页面上注册并开始长轮询；
5. Halfboard 通过同源 `srcdoc` iframe 挂载，宿主页面暴露 `window.__halfHost` 适配器（文件、内存、网络、CoreIPC、快照等）。

Agent 在注册时上报 `info / status / caps / extras`；由于 `sys_extras.js` 是异步加载的，Agent 会在 1.5s / 5s / 12s 后重新注册，刷新 `sysExtrasB2`、`sysExtrasCoreipc`、`Kaslr` 等能力状态。

Agent 命令按类别统一封装：

- `eval`：把字符串包成 `(async () => { ... })()`，支持 `await`/`return`，结果做 `jsonSafe` 序列化；
- 内存：`mem.read64`、`mem.write64`、`mem.read`、`mem.memmove`、`mem.memset`、`mem.mmap`、`mem.munmap`；
- 系统调用：`sys.call` / `sys.help`，通过 `window.sys[name](...args)` 执行；
- 文件：`files.list` / `files.read` / `files.stat` / `lstat` / `mounts` / `statfs`；
- 网络：`net.fetch` / `net.post`；
- CoreIPC/沙盒：`coreipc.status` / `coreipc.call` / `coreipc.sys` / `sandbox.*`；
- 工具：`tools.sysextras`、`tools.openHalfboard`、`tools.openFileBrowser`、`tools.snapshot`、`tools.loadInjector`。

### 5.4 WebTest：设备端调试与日志工作台

Safari 的远程调试需要 Web Inspector / Remote Automation / DDI，现场操作成本高。我们在设备上部署了一个自建的 Swift UIKit App `WebTest`（`com.jbjf.webtest`），它把整个测试流程收拢到一台手机里：

| 标签 | 能力 |
|---|---|
| **Web** | 内嵌 `WKWebView` 打开落地页，支持改 URL、加载 `/r/<tag>`、刷新、清站点数据、转交 Safari 打开 |
| **日志** | 四栏同时看设备端 WebView 日志、Agent 页日志、服务端 `sl0web.log`、解码 beacon；支持搜索、暂停、清空、导出 |
| **调试** | 实时状态卡（Server/Target/Run/D/gates/beacons/last event/设备能力）；创建 full/probe 运行；在 WebView 或 Safari 打开；页内 JS `callAsyncJavaScript`；对已注册 Agent 下发远程命令 |

实现细节：

- 日志来源：本地 `WKNavigationDelegate`、导航/HTTP 状态、页面状态轮询（1.0s）、`__log`/`#result`/`#panel`/`localStorage.c43aim` 增量、可选 console hook；服务端日志通过 `/sl0/api/logs` 按字节偏移约 0.6s 轮询；
- `consoleHook` 默认关闭：它在页面脚本前注入，可能扰动堆布局和抽签结果；排查问题时才在设置中开启；
- 会话目录：`Documents/Sessions/session-YYYYMMDD-HHMMSS/` 保存 `all.log`、`device-web.log`、`device-agent.log`、`server.log`、`beacons.log` 与 `meta.json`，可 App 内分享或从 Mac 拉取；
- App 的 `/sl0/api/*` 请求不会写进 `sl0web.log` / `w18-events.jsonl`，不污染链证据；`WebTest` 由本地测试签名配置构建并在测试设备上安装运行；
- 在 iOS 27 上 UIKit 会直接 trap 未采用 Scene 生命周期的 App，因此 WebTest 使用 `UIApplicationSceneManifest` + `SceneDelegate`。

### 5.5 可观测性与证据链

服务端保留四类独立证据文件：

| 文件 | 内容 |
|---|---|
| `data/beacons.log` | 原始 `/beacon/` 请求行 |
| `data/beacons-decoded.log` | 解码后的 `<UTC> <IP> <tag> <event> <payload>` |
| `data/logs/sl0web.log` | 服务端真实 stdout/stderr 与请求日志 |
| `data/logs/device-page.log` | Agent 上报的页面 console/chainlog |
| `data/sl0/state.json` | hub 状态持久化（runs/devices/commands） |

配合 SSE 实时推送和 `/admin` 的设备卡片、运行详情弹窗，整个链从“点按钮 → 302 → 链阶段 → beacon → 门禁 → QEND → Agent 注册 → HELD”可以完整回放。

---

## 六、工程化经验

### 6.1 确定性优先：用 gate 对所有地址 fail-closed

A20 移植的最大风险不是“能不能跑”，而是“会不会悄悄调用到错误地址”。所有槽位在调用前都必须通过指令字节 gate（例如检查 prologue 与关键分支），并在离线测试里逐项比对 slot/target/gates 三个字段。地址不匹配、gate 不匹配、kernelcache UUID 不匹配时，宁可直接拒绝，也不继续执行。

### 6.2 先把抽签与链结果拆开

调试早期很容易把 `BAD-DRAW` 误认为代码回归：页面白屏、Safari 无响应，看似“页面挂了”。引入快速 Probe 后，链路被拆成：

1. Probe：只测 TZone 分桶，得到 `probeD`，失败即重启换签；
2. 完整链：只在好签上跑，任何阶段失败都有明确 beacon 和门禁；
3. 保持：`HELD` 后通过 Agent 做后续操作，不再 reload 页面。

同时，抽签要求同一启动连续两次 Probe 结果一致，避免把系统对时造成的翻转误判为好签，或把偶发 landing miss 误判为坏签。

### 6.3 Fresh-file、证据边界与资源卫生

KASLR 泄漏严格使用新建文件，避免 UBC 复用导致“每次读到同一页”；压力文件和临时文件使用 `ftruncate` 收缩而不是 `unlink`，因为 WebContent 沙盒拒绝 `unlink`。每轮采样都检查 `S`、`w18status`、`__pg.g` 基线，页内 slide 仅存在内存中且在发布前重新读取 boot/Session，防止跨启动误用。

### 6.4 控制面与利用面解耦

`sl0web` 不改链页面字节，只在 QEND 后注入 Agent/界面；`server.py` 继续保持原始 beacon 格式与 levers 结构。即便控制面崩溃或重启，`sl0hub` 也能从 `beacons.log` 尾部重建运行历史。这种解耦让“调试控制台”和“漏洞链本身”可以独立演进，也降低了 UI 变化影响抽签/堆布局的风险。

### 6.5 自动化踩坑：坐标会漂移

在自动重启 → Probe → 判定的过程中，早期脚本使用固定归一化坐标点击“完整链”和“Probe”按钮，但 iOS 状态栏（时间、月亮/定位图标）变化会让 Debug 页按钮整体轻微上下移动，固定坐标偶尔点空，甚至误判为“未创建运行”。最终改为：

- 截图后用颜色带检测金色主按钮的实际 y 坐标；
- OCR 识别“在 Safari 打开”按钮的真实包围盒；
- 点击后检查是否真的创建了新的 probe run；失败则重试并保存诊断截图；
- Safari 打开后通过 beacon API 轮询 `probeD`，而不是假设固定延迟。

这类“看似漏洞失败、实为自动化点击偏移”的问题，和抽签失败一样必须通过证据链区分。

---

## 七、版本与修复状态

| 漏洞/CVE | 组件 | 修复版本 |
|---|---|---|
| CVE-2026-112615 | WebKit `Style::Scope` UAF | iOS/Safari 27.2 |
| CVE-2026-111497 | `libcompression` Brotli block-switch OOB | iOS 27.2.1 |
| CVE-2026-113897 | WebKit `ProcessModel` `0x0c01` / CoreIPC | iOS/Safari 27.2 |
| CVE-2026-114015 | `boringfail` TLS 引导辅助 | iOS 27.3.1 |
| CVE-2026-132470 | `libcompression` LZFSE/LZVN freed-page 泄漏 | iOS 27.3 |
| CVE-2026-113910 | `libcompression` LZBITMAP freed-page 泄漏 | iOS 27.2 |
| CVE-2026-132519 | JSC FTL `for-in` lane confusion（ARW） | Safari 27.3 |

这些测试版本（iOS 27.0 / 27.0.1）均位于受影响范围内。项目仅用于自有设备的安全研究、漏洞验证和防御性分析；所有实验都在隔离测试设备上进行，不面向生产设备或未授权目标。

---

## 八、当前状态与后续计划

已完成：

- A20 / 24A446 的原生调用链、B2/CoreIPC、JSC ops、`sys.memset`/`sys.memmove`、CVE-2026-113897 有限沙盒扩展、ASB targetflags 全部验证；
- KASLR LZFSE + LZBITMAP 模块（3.1）合并到 A20 表，A20 kernelcache 候选缓存、主机 voter、Halfboard Kernel Lab 接入，离线测试通过；
- `sl0web` + `sl0hub` + WebTest + Agent 的控制面与证据链完整可用；
- ARW 页面已纳入 `tools/arw/`，等待在 27.0.1 / 24A446 上验证。

待完成：

1. 在 A20 上抽到稳定好签（连续两次非零 `probeD`）→ 完整链 HELD；
2. 在 HELD 页面上执行 `sys.kaslr.gates()` / `sys.kaslr.one()` / `fresh_churn`，分别验证 LZFSE 与 LZBITMAP 两种模式的 `words` 采集；
3. 使用 A20 24A446 kernelcache 运行主机 voter，验证 slide 投票结果与发布门禁；
4. 在 Safari 27.0.1 上验证 ARW（CVE-2026-132519）的 `addrof` / `read64` / `write64`，评估是否能与现有 native-call 链互补。

需要再次强调边界：**KASLR slide 恢复只解决“内核基址未知”，不等于内核任意读写，更不是越狱完成态**。从信息泄漏到内核代码执行还需要独立的内核原语；现阶段我们保持 fail-closed，不把未验证的内核组件（例如 Terminus）混入主链。
