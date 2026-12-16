# iOS NFC App 调研报告

日期：2026-12-16 ・ 项目目录：E:\CodexTemp\2026-12-16\ios-nfc-nfc-app

## 一、结论摘要

1. **可以从零做 NFC App，而且不需要越狱**。Apple 官方 CoreNFC 框架即可读写 NFC 标签（iPhone 7 及以上，iOS 11+）。
2. **"适配已越狱设备"分两层**：
   - 普通 CoreNFC App 在越狱 iPhone 上直接可用，无需专门适配；
   - 越狱的真正价值在于突破 Apple 限制：**MIFARE Classic（M1/S50 门禁卡）读写、固定 UID 卡模拟、老机型（6s/SE1）支持、直连 NFC 芯片**。
3. **原厂 iOS 的"卡模拟"限制很多**（详见第二节），越狱生态（Aemulo、TrollNFC 等）正是为绕过这些限制而生。
4. **建议路线**：先做 CoreNFC 读写 App（原厂/越狱通用），再叠加越狱扩展层（Theos tweak 或自研驱动）实现门禁卡模拟与 MIFARE Classic。

## 二、硬件与 API 能力现状（已逐项核实 Apple 官方文档）

### 2.1 设备支持
- iPhone 6/6s/SE1 有 NFC 硬件（仅用于 Apple Pay），**Apple 未开放 CoreNFC 标签读写**；越狱后可通过直连芯片获得有限读取（Aemulo 的说法：6s/SE1 只能读、不能写）。
- **CoreNFC 完整支持：iPhone 7 及以后所有机型**（含 SE2 及以后）。

### 2.2 CoreNFC API 时间线（来自 developer.apple.com 文档元数据）
| API | 最低系统 | 说明 |
|---|---|---|
| NFCNDEFReaderSession | iOS 11 | NDEF 读写（URL/文本/vCard 等） |
| NFCTagReaderSession | iOS 13 | 读 ISO7816 / ISO15693 / FeliCa / MIFARE 标签 |
| NFCMiFareTag | iOS 13 | **仅 Ultralight / Plus / DESFire 三个家族，不含 Classic** |
| 后台标签读取 | iOS 13 | 不打开 App 也能读 NDEF |
| CardSession（HCE 卡模拟） | iOS 17.4 | ISO 7816 卡模拟；**仅限欧洲经济区（EEA）**，需 entitlement `com.apple.developer.nfc.hce` + AID 列表 |
| NFCWindowSceneDelegate | iOS 17.4 | NFC 事件驱动 UI |
| NFC & SE Platform | iOS 18.1 | 安全Element交易（支付/车钥匙/门禁工卡/ transit 等）；需与 Apple 签协议拿 entitlement；**iPhone XS 或更新**；**中国大陆不在资格地区名单**（港/澳/台在） |
| NFCPaymentTagReaderSession | iOS 26 | 支付标签读取（新） |
| 政府 ID（NFC & SE） | iOS 26.4 | 仅 EU / 新西兰 / 美国 |

### 2.3 原厂 iOS 的关键限制（对中国用户尤其重要）
1. **MIFARE Classic 不支持**：国内门禁卡绝大多数是 M1（S50）Classic 卡，CoreNFC 只认 Ultralight/Plus/DESFire。
2. **UID 随机化**：iPhone 刷卡时 UID 每次变化（除非安全 Element 卡模拟/快捷交通卡模式），纯 UID 验证的门禁系统不认。
3. **卡模拟要 entitlement + 地区**：CardSession 限 EEA；NFC & SE Platform 大陆开发者拿不到资格 entitlement。
4. 免越狱 workaround（kormax/apple-device-as-access-card，HN 237 分）：在 Wallet 里开通** China T-Union（交通联合）卡**，可获得固定 UID、对读卡器表现为"快捷交通卡"，适合 UID 型门禁；获取需要生物护照 + Visa/MC + 支付宝开通（流程较繁琐）。

## 三、越狱设备上的 NFC 生态（现成方案 = 最好的参考）

| 项目 | 形态 | 支持 | 能力 | 价格 |
|---|---|---|---|---|
| **Aemulo** | 越狱 tweak + TrollStore TiPA | iOS 13+（1.x 覆盖到 17.6.1） | 读/写/模拟标签（DESFire、ISO-Dep），发原始命令给芯片，Wallet 加卡，老机型后台读取 | 付费 |
| **Aemulo 2.0（beta，2025 底起）** | 同上 | TrollStore 支持 | **自研 NFC 驱动（不再依赖系统 nfcd）**，更精细的模拟与读取；修复 iPhone 12+ 连接问题 | beta 无 DRM |
| **TrollNFC** | TrollStore App | iOS 15+（需 TrollStore） | 读/写/模拟（UID+NDEF）、批量处理、卡库备份；有中文 README；路线图：raw 读写、Amiibo、加解密未做完 | 免费试用 + $9.99/年 |
| NFCTools / SimplyNFC | App | - | 读/模拟/整理标签 | 小项目 |
| hinata_go | 多平台 | Android/iPhone | 街机 NFC 卡（segatools/TAL/spicetool 生态，中文项目） | 开源 |
| metrodroid | App | iOS 13+ | 公共交通卡读取 | 开源 |

**开发层面的越狱优势**：
- Theos tweak 可 hook 系统 nfcd / 私有框架，或做注入式功能；
- 自研/直连 NFC 芯片驱动（Aemulo 2.0、TrollNFC 路线）→ 可做 MIFARE Classic、固定 UID 模拟。**注意：这两家的驱动目前都是闭源的，开源参考很少**（GitHub 上搜 nfcd/iphone 只有零星 demo）；
- 越狱/TrollStore 签名可注入任意 entitlement（ldid），有机会在大陆"骗过" CardSession/NFC & SE 的地区限制（未验证，Apple 后端可能校验）；
- 安装方式：SSH（scp + dpkg -i）、Sileo/Zebra、TrollStore IPA、AltStore/Sideloadly。

## 四、越狱现状（2026-12，决定适配路线）

| 工具 | 设备 | 系统版本 | 类型 |
|---|---|---|---|
| **Dopamine**（ellekit.space/dopamine） | A12/A13/A14+（arm64e）及 arm64 老设备 | iOS 15.0–17.3.1（arm64e）；15.0–18.7.1 与 26.0–26.0.1（A12/A13）；15.0–18.7.1（arm64） | rootless、半不 tethered |
| **palera1n**（palera.in） | A8–A11 + Apple T2（iPhone 6s~X、部分 iPad） | iOS 15+ | checkm8 引导，rootless/rootful 可选 |
| **TrollStore** | 依赖上述越狱安装 | - | 永久签名 + 系统级 entitlement 注入 |
| unc0ver / checkra1n（旧） | A7–A11 | iOS 12–14.8 | 老设备备用 |

> 你的设备具体是哪个型号 + 什么 iOS 版本，决定走 Dopamine 还是 palera1n，也决定 Aemulo/TrollNFC 哪条路线可行。

## 五、从零做 App 的可行性与建议路线

### 路线 A：标准 CoreNFC App（第一步，强烈建议）
- Swift + CoreNFC：NDEF 读写、标签信息、后台读取、ISO7816 原始 APDU。
- 构建：Xcode（需 Mac）；**无 Mac 也可**——Theos 在 Linux/Windows 交叉编译（Objective-C 成熟；Swift 支持较粗糙），产物用 TrollStore/AltStore/Sideloadly 安装。你的 Linux 服务器（192.168.0.164）可以直接跑 Theos 工具链，越狱 iPhone 开 SSH 后 scp 推送安装。
- 越狱设备上零适配直接运行。

### 路线 B：越狱深水路线（门禁卡模拟 / MIFARE Classic）
- Theos tweak：hook nfcd 或私有 API；
- 或自研芯片驱动（参考 Aemulo 2.0 / TrollNFC 的产品形态，但驱动本身闭源，逆向/自研成本较高）；
- 目标能力：MIFARE Classic 1K/4K 读写、固定 UID 模拟、老机型支持。

### 路线 C：系统级模拟（不写 App 也能用的兜底）
- Wallet T-Union 卡（固定 UID，免越狱）；
- iOS 17.4+ CardSession / iOS 18.1+ NFC & SE（entitlement + 地区限制，大陆需越狱注入尝试）。

### 建议的项目分期
1. **Phase 1**：CoreNFC 读写 App（SwiftUI/UIKit），原厂与越狱通用，先跑通"读标签→显示→写标签"；
2. **Phase 2**：越狱扩展（Theos），加 MIFARE Classic 与卡模拟（固定 UID）；
3. **Phase 3（可选）**：entitlement 注入尝试 CardSession/NFC & SE 原生模拟。

## 六、待确认问题
1. 你的越狱设备型号和 iOS 版本？（决定 Dopamine/palera1n/TrollStore 路线）
2. App 目标：只读标签？读写标签？还是要**模拟门禁卡**（这是越狱价值最大的场景）？
3. 有没有 Mac？（决定 Xcode 路线还是 Theos/Linux 交叉编译路线）

## 来源（2026-12-16 核实）
- Apple CoreNFC 文档（developer.apple.com/tutorials/data/documentation/corenfc*.json，含各符号 introducedAt）
- Apple "NFC & SE Platform for Secure Contactless Transactions"（developer.apple.com/support/nfc-se-platform）
- Dopamine README（github.com/opa334/Dopamine）、palera.in
- Aemulo：github.com/Aemulo/Release（2.0 README）、idownloadblog.com/2021/10/27/aemulo
- TrollNFC：github.com/owngoal-dev/TrollNFC
- kormax/apple-device-as-access-card（HN #42759557）
- CardSession 文档：EEA + com.apple.developer.nfc.hce entitlement

---

# 追加：iPhone 15 Pro 专项评估（第二轮调查）

## A. 15 Pro（A17）的越狱现实 —— 一切的前提

**Dopamine 3.0/3.0.1**（2026-08-07 发布，官方站 ellekit.space/dopamine，2026-12 核实）：
- A14–A17 / M1–M2：**仅支持 iOS 15.0 – 17.3.1**
- A8–A13：iOS 15.0 – 18.7.1 及 26.0 – 26.0.1
- rootless、半 tethered、开源；beta 系统需经 TrollStore 安装

**TrollStore**（iOSGuides 安装表，2026-12 核实）：
- arm64e（A12–A17）：iOS 14.0b2 – 16.6.1 有各种安装器；**17.0 用 TrollRestore；17.0.1 及以上无安装方法**
- 即 15 Pro 想要 TrollStore，只能停留在 **iOS 17.0**

**结论（15 Pro / A17）**：
| 设备系统 | 越狱 | TrollStore | 备注 |
|---|---|---|---|
| iOS 17.0 – 17.3.1 | ✅ Dopamine 3 | 仅 17.0 可以 | 最现实的窗口期 |
| iOS 18.x | ❌ 无（A14+ 止步 17.3.1） | ❌ | 2026-12 无任何公开越狱 |
| iOS 26.x | ❌（26.0–26.0.1 仅 A12/A13） | ❌ | 同上 |

> 15 Pro 出厂即 iOS 17.0。若从未升级过系统，可能正停在可越狱版本；若已升 iOS 18/26，则目前无法越狱。

## B. "钱包 + 锁屏刷门禁"的目标拆解

目标 = ① 卡数据可被手机模拟（固定 UID + 卡内容）→ ② 出现在钱包 → ③ 锁屏状态碰读卡器即响应。

**原厂 iOS 的现实**：
- 钱包里的普通 pass（.pkpass）只是 UI 卡片，**不参与 NFC 场响应**——读卡器看不到它。
- 唯一例外：安全 Element（SE）卡——交通卡/快捷交通卡。SE 卡**屏幕熄灭也响应**，这是锁屏刷卡的原生机制。
- 免越狱方案（kormax/apple-device-as-access-card）：钱包开通 **China T-Union（交通联合）卡**后，手机对一切读卡器表现为"快捷交通卡"、**UID 固定**、锁屏可刷。限制：读卡器须为 UID 型验证；T-Union 卡获取需要生物护照 + Visa/MC + 支付宝（流程繁琐）；UID 不可自选，需物业登记。
- 背景标签读取（CoreNFC）官方文档：手机锁屏时检测到标签会提示解锁后才把数据交给 App；且背景读取仅 iPhone XS 及更新机型、仅"手机在使用中"才轮询。→ 对"锁屏刷门禁"帮助有限。

**越狱后**：
- Aemulo 正是这个形态：把卡加入钱包、**锁屏即可刷**（官方描述"even from the Lock Screen"）；其钱包 pass 依赖越狱注入才生效。
- 机制要点：钱包 pass 存卡数据 + 越狱组件在场检测时接管 NFC 芯片做模拟。具体实现闭源。

## C. 难度评估

| 方案 | 难度 | 说明 |
|---|---|---|
| 直接用 Aemulo / TrollNFC | ★ 低 | 功能现成（Aemulo 就是"钱包+锁屏刷"）；需实测 15 Pro + Dopamine 3 + iOS 17.x 兼容性（有试用版；Aemulo 在 rootless 的 Havoc 源有包，2.0 beta 自称跨机型/版本/越狱测试） |
| 自建 CoreNFC 读写 App + 钱包 pass 管理 | ★★ 中 | Swift + CoreNFC + PassKit/.pkpass（zip+JSON+图片）；1–2 周量级；deployment target iOS 14 无碍 |
| 自建模拟引擎（固定 UID + MIFARE Classic + 锁屏响应 + 钱包桥接） | ★★★★ 高 | 真正的硬部分：rootless Dopamine 上无 MobileSubstrate（走 ElleKit/用户态 IOKit 驱动）；MIFARE Classic crypto1 认证是微秒级时序；Aemulo 做了 3 年才出 2.0 自研驱动，且 Aemulo/TrollNFC 驱动均闭源，开源参考少 |
| 免越狱 T-Union 卡 | ★ 低 | 前提：UID 型门禁 + 办得出 T-Union 卡 |

## D. 建议决策树

1. 查 15 Pro 系统版本（设置→通用→关于本机）：
   - **iOS 17.0–17.3.1** → 越狱（Dopamine 3.0.1）→ 先装 Aemulo 试用版验证最终效果 → 再决定是否自研 App 复刻该体验。
   - **iOS 18/26** → 目前无越狱 → 二选一：(a) T-Union 钱包卡实现锁屏刷（UID 型门禁）；(b) 自研 CoreNFC 读写 App（无模拟能力）。
2. 确认门禁读卡器类型：纯 UID 验证 / 需 MIFARE 扇区加密（crypto1）？后者必须越狱模拟且对驱动时序要求高。
3. 若确需 iOS 14 最低支持（其他老设备）：CoreNFC/Wallet 部分没问题（iOS 11/13/14+ API 均覆盖）；但模拟层各 iOS 代际越狱生态不同（iOS 14 = unc0ver/checkra1n rootful 时代，Aemulo 1.x 支持 iOS 13+）。

## E. 本轮新增来源
- ellekit.space/dopamine（Dopamine 支持矩阵，2026-12-16 抓取）
- github.com/iOSGuides/installing-trollstore（TrollStore 安装方法表）
- r/jailbreak "Dopamine 3.0" 主题、theapplewiki、知乎专栏（交叉验证 A14–A17 → 15.0–17.3.1）
- Apple CoreNFC 文档 "Adding support for background tag reading"（锁屏/背景读取限制、XS+ 要求）
- idownloadblog Aemulo 评测（钱包+锁屏机制）

## F. 落地记录（2026-12-16，第二轮）

**用户环境确认**：iPhone 15 Pro / iOS 17.1 / Dopamine 3 + RootHide（rootless）；用户确认"不用担心越狱"，门禁读卡可以复刻 Aemulo。

**越狱安装矩阵（iOS 17.1, arm64e）**：
- TrollStore ✗（CoreTrust CVE-2023-41991 在 17.0.1 被修；arm64e 仅到 17.0）
- Theos deb/dpkg ✓（rootless /var/jb 布局）
- AltStore/Sideloadly ✓（7 天重签）
- 云构建 IPA → 重打包 deb 安装 ✓（与 ios/Sources 同源码）

**模拟规格参考（Aemulo / TrollNFC / NFCTools，均闭源）**：
| 规格 | Aemulo | TrollNFC | NFCTools |
|---|---|---|---|
| 最低 iOS | 13+ | 15+（TrollStore） | — |
| RootHide | rootless 包（Havoc 源）；2.0 beta 自研驱动 | — | ✓ 明确支持 |
| 核心卖点 | 加卡到钱包 + 锁屏即刷 | Classic 读写 + 模拟 | 模拟限制文档最详细 |
| MIFARE Classic | 2.0 称可读 1K 卡号 | 支持（越狱私有栈） | — |

**项目形态（本轮落地）**：
- `ios/` xcodegen ObjC App（云构建 → IPA）：CoreNFC NDEF 会话 + 标签诊断（类名/私有 UID 探测/NDEF 状态与内容）
- `jailbreak/NFCApp/` Theos deb（共享 ios/Sources 源码）；`jailbreak/NFCDaemon/` 引擎 daemon 脚手架
- `tools/cloud_build.py` + `.github/workflows/build-ipa.yml`：GitHub Actions macOS runner 云构建
- 修复 skill 的 build_ios.sh 校验脚本 bug（has_icon 表达式未定义 `d` + 多余右括号）

**MVP 诊断目的**：判定"UID 型 vs MIFARE 扇区加密"门禁读卡器的第一步——
- 能读到 NDEF 状态（读/写/只读）+ UID → 大概率 UID 型/UL 型，模拟可行
- 标签完全不被检测或 NDEF 不支持 → MIFARE Classic，需走越狱私有栈（Aemulo 式）

---

## G. 云构建结果（2026-12-16）

**状态：构建成功，包级校验通过，未装机验证。**

| 项目 | 值 |
|---|---|
| 仓库 | github.com/358120997/ios-nfc-app（公开） |
| 成功 run | 49715175581（commit 9b2cf89） |
| 产物 | `outputs/NFCApp.ipa`（113,301 字节） |
| sha256 | c1d95aff0c59adeedf190c4135dad0c4e1bf8ffa3c6dc9f1807974f943d2635a |
| 包内校验 | Info.plist 关键键全过（UIFileSharingEnabled / ATS / CFBundleIconName=AppIcon / MinimumOSVersion=14.0）；Assets.car 104,735 B；AppIcon PNG；arm64 Mach-O 二进制 88,272 B |

**构建过程中修复的问题（已入库）**：
1. skill `build_ios.sh` 校验脚本 bug：`has_icon` 表达式未定义变量 + 多余右括号 → 必然 SyntaxError，已修复（桌面原件 + 两处安装副本 + 项目 tools/ 副本）。
2. xcodegen `resources:` 键被忽略 → Assets.xcassets 移入 `sources:`。
3. CoreNFC API 三处错误：`NFCNDEFTag` 是协议（改用 `id<NFCNDEFTag>`）、轮询方法是 `beginSession`（非 beginPolling）、`readNDEFWithCompletionHandler:` 只有 2 参。
4. AppIcon `Contents.json` 单尺寸 universal 条目缺 `filename` → actool 报 "unassigned child" 不产出 Assets.car → 补 filename 后通过。

**迭代史**：run 49710269356 排队 15 分钟被取消（macOS 池瞬时枯竭，重发即可）→ 49712793835 编译错误 → 49714140287 编译/归档/打包成功但图标校验失败 → 49715175581 全绿。

**签名形态**：无描述文件，ldid ad-hoc 签名（TrollStore 风格）。iOS 17.1 RootHide 无 TrollStore，装机需 Theos deb 或 AltStore/Sideloadly/爱思助手 重签。

---

## H. 第二轮决策：UID 型确认 + App 形态升级（2026-12-16）

**用户实测确认**：截图 App（巨魔环境 NFC 模拟）扫描门禁卡得 UID `80:42:BB:24`、
技术 NFC_RF_TECHNOLOGY_A、类型 NFC Type 2 (ISO 14443-3A)；用户判定 UID 型、无加密。

**技术含义**：模拟端只需复刻 NFC-A 防冲突层 + Type 2 应答（UID 字节正确即可），
无需 MIFARE Classic 扇区密钥运算 → 第二阶段难度由"高"降为"中"。

**公开 API 新核实（iPhoneOS17.1 SDK CoreNFC 头文件）**：
- `NFCTag.type`（NFCTagType：ISO15693=1 / FeliCa=2 / ISO7816Compatible=3 / MiFare=4）
- `asNFCMiFareTag` → `NFCMiFareTag.identifier`（UID）+ `mifareFamily`
  （Unknown=1 / Ultralight=2=Type 2 / Plus=3 / DESFire=4）
- `asNFCISO7816Tag` → `NFCISO7816Tag.identifier`
- 结论：UID 与 Type 2 判定**无需私有 API**，MVP 扫描版即可给出截图同款字段。

**App 升级（commit bb28a62）**：
- 主界面：扫描按钮 + 收藏列表（Documents/cards.plist，Files App 可见）+ 环境探测按钮
- 标签详情页：标识符/名称/来源/创建于/技术/类型/NDEF/原始类名/UID（连续），
  按钮：收藏 / 模拟（第二阶段占位）/ 删除 —— 对齐截图"标签详情"形态
- 环境探测（无需 SSH）：/var/jb 线索、LaunchDaemons、越狱插件列表、
  dyld 中 NFC 镜像、objc runtime 中 NFC*/Emul* 类、候选守护进程存在性 →
  写 Documents/NFC环境探测.txt + 弹窗摘要
- 全中文 UI 与注释（用户要求输出必须中文）

**设备连通性**：iPhone = 192.168.0.121（路由器 DHCP 租约 ca:6e:72:f3:86:18），
锁屏休眠时 Windows 侧 ping/TCP 全静默属正常；用户确认**未装 OpenSSH**。
第二阶段（daemon 安装 + 私有栈探测 + 真机日志）必须 SSH；扫描版装机不需要。

---

## I. 第二轮云构建成功 + App 新形态（2026-12-16 12:41）

**run 49719961569（commit bd6ccea）全绿**：编译/归档/actool/ldid/校验/上传全过。

| 项目 | 值 |
|---|---|
| 产物 | `outputs/NFCApp.ipa`（126,207 字节） |
| sha256 | 0325de0108ef991404bdc5e7f200705892204fb2ec2bf7469d0237c69d965f9e |
| 包级校验 | Info.plist（bundle id / 0.1.0 / 文件共享 / AppIcon）、Assets.car、arm64 二进制 全过 |

**两次编译失败修复**：
1. NFCProbe.m 无外括号消息链 `[x y] z:w` → clang "expected ':'" → 改中间变量。
2. NFCMainViewController.m 点语法带多参数 `self.tableView.registerClass(...forCellReuseIdentifier:...)`
   → 改方括号消息形式。

**新形态（对齐用户截图）**：扫描 → 解析（UID/技术/类型/NDEF，全公开 API）→ 标签详情页
（标识符/名称/来源/创建于/技术/类型/NDEF/原始类名/UID 连续）→ 收藏（Documents/cards.plist）；
主界面含"环境探测"按钮（越狱私有栈诊断，写 Documents/NFC环境探测.txt，无需 SSH）。
全中文 UI 与注释。

**待办**：① 用户装 OpenSSH（第二阶段必需）；② 确认是否有 TrollStore（决定 IPA 装机路径）；
③ 第二阶段 NFCDaemon 模拟引擎（UID 型确认后可做，难度中）。
---

## J. 扫描失败根因定位：NDEF 会话不上报 Type 2 裸卡（2026-12-16 13:20）

**现象**：e1f9d8a 包（TrollStore 装机）系统"已准备好扫描"面板正常（会话存活、在轮询），
门禁卡贴卡无任何回调；用户已点"环境探测"，容器内 `NFC环境探测.txt` 已读回（见上轮）。

**卡指纹**（TrollNFC 标签详情截图）：UID `80:42:BB:24`、技术 `NFC_RF_TECHNOLOGY_A`、
类型 **NFC Type 2（ISO 14443-3A）**、无加密 → 无 NDEF 消息的裸卡。

**根因**：公开 `NFCNDEFReaderSession` 只在 NDEF 层上报标签；Type 2 裸卡（无 NDEF TLV）
不触发 `didDetectTags/didDetectNDEFs`。TrollNFC 走私有栈（NFDriver C API，读器层）所以能扫。

**17.1 SDK 公开头文件核对**（xybp888 iOS-SDKs iPhoneOS17.1.sdk）：
- 正解 = `NFCTagReaderSession`（iOS 13+ 原始标签会话）+ `NFCPollingISO14443|15693|18092`；
  检出返回 `NFCTag`，MiFare 家族含 `NFCMiFareUltralight`（Type 2 系），
  `NFCMiFareTag.identifier` 直接给 UID，无需 NDEF。
- 前提 entitlement `com.apple.developer.nfc.readersession.formats`（含 `TAG`）
  + Info.plist 非空 `NFCReaderUsageDescription`；仓库二者俱备，云构建 ldid 预签写入。
- 头文件另证：`NFCISO7816Tag` 路径需 `iso7816.select-identifiers`（AID 白名单），
  Type 2/MiFare 路径不需要。

**修复（commit 9f9d526，run 49725826368）**：
1. 扫描会话 `NFCNDEFReaderSession` → `NFCTagReaderSession`（polling A/B+15693+FeliCa）。
2. 新增 `logTagDiagnostic`：每次检出写 `Documents/nfc_session_log.txt`
   （rawClass / NFCTagType / UID / mifareFamily），会话生命周期全埋点。
3. `cardFromTag` 改收 `id<NFCTag>`；无 NDEF 接口的标签直接建卡（ndefStatus=不支持）。
4. 检出后 1 秒 `restartPolling`，支持连续扫卡。

**验证判据**（装机后 SSH 读 nfc_session_log.txt）：
- 出现 `detectTag class=... uid=80:42:BB:24...` → 修复生效；
- `didInvalidate ... code=1`（SecurityViolation）→ entitlement 未被 TrollStore 保留，另处理；
- 仍零回调 → 读器层问题，进第二阶段私有栈（NFDriver C API，dlsym 已验证存在）。


## K. 第三轮：entitlement 身份假设 + 安装通道排除（2026-12-16 14:00–16:40）

### K.1 J 节误诊更正
- J 节认为失败源于「NDEF 会话不上报 Type 2 裸卡」。第六轮换用 `NFCTagReaderSession`（TAG 会话）后依旧秒死，且日志 18/18 次均为 `beginSession → ~50ms → didInvalidate error=NFCError code=2 Missing required entitlement`。
- 更正：与卡片类型/过滤无关，是**会话本身被系统拒绝**。`code=2` = `NFCReaderErrorSecurityViolation`，NFCError.h 官方注释：「Missing required entitlement **and/or privacy settings** from the client app」。错误文本为系统 `localizedDescription` 原样输出，非 App 自造。

### K.2 安装通道排除（rootless dpkg 实验）
- 第六轮新增 rootless dpkg 安装通道（`build-deb.yml`，装到 `/var/jb/Applications/NFCApp.app`），与 TrollStore 副本同 bundle id。
- SpringBoard 按 bundle id 去重，桌面只显示一个图标；14:08 环境探测的 dyld 镜像路径为 `private/var/containers/Bundle/Application/.jbroot-694D7FD5723DB071/Applications/NFCApp.app/NFCApp`，证明启动的正是 rootless 副本 → 实验有效。
- 结果：rootless 副本仍 `code=2` 秒死。**安装通道（TrollStore vs rootless dpkg）被排除**，问题与安装方式无关。

### K.3 TrollNFC 对照（关键新证据）
| 项目 | 本 App | TrollNFC（可扫卡） |
| --- | --- | --- |
| `com.apple.developer.nfc.readersession.formats` | 有 [NDEF,TAG] | **无此键** |
| `application-identifier` | 无 | `GXZ23M5TP2.wiki.qaq.trnfc` |
| `com.apple.nfcd.event.notification` | 无 | true |
| `com.apple.nfcd.xpc.homed.uaevents` | 无 | true |
| `jb.pmap_cs.custom_trust` | TrollStore 副本被注入 / rootless 副本无 | `PMAP_CS_APP_STORE` |
| `platform-application` | 有 | 有 |
| `get-task-allow` | 有 | 无 |

- 新假设：系统服务层（nfcd / AMFI）校验的不是单一 formats 键，而是进程的**「合法 App 身份」entitlement 集**。本 App 的 3～4 个键不足以让系统认账。

### K.4 对策（提交 709d296 → 00c7697 → a202e9a）
1. `entitlements.plist` 对齐 TrollNFC 身份集：补 `application-identifier`、`com.apple.nfcd.event.notification`、`com.apple.nfcd.xpc.homed.uaevents`、`jb.pmap_cs.custom_trust`，去 `get-task-allow`。
2. `NFCProbe.m` 新增「运行时 entitlement 自检」：`SecTaskCopyValueForEntitlement` 实读各键、`csops(CS_OPS_STATUS)` 签名状态、扫描主二进制内嵌 plist 片段。下次探测日志可直接判定「运行时到底看不看得到 entitlement」。
3. 编译修复：iOS SDK 无 `<sys/codesign.h>`，改为手动声明 `csops`/`CS_OPS_STATUS` 并补 `sys/types.h`。

### K.5 构建链记录
- run 49733900918（709d296）失败：`NFCProbe.m:8:9: error: 'sys/codesign.h' file not found`（exit 65）。
- 修复后 a202e9a 重新触发 ipa+deb 链（chain9），产物待下载验证。
- `build-deb.yml` 架构已改 `iphoneos-arm64e`（3174a97），匹配 A17，dpkg 不再需要 `--force-architecture`。

### K.6 运行时自检结果（第八轮，提交 709d296）

App 内 SecTask 动态符号自检（iOS SDK 无 SecTask.h，dlopen Security.framework + dlsym）：
运行时 entitlement 全部可见（formats=[NDEF,TAG]、application-identifier、nfcd 通知键），
`csops(CS_OPS_STATUS) rc=0 flags=0x26003305`。「运行时看不到 entitlement」理论被证伪。

### K.7 no-sandbox 三键实验失败（第九轮，提交 1bcbe97 → deb 569b364）

补齐 TrollNFC/Sileo/Filza 同款 `platform-application`、`container-manager`、
`MobileContainerManager.allowed` 后重测（2026-12-16 15:06–15:07），CoreNFC 会话仍 4 次 code=2 秒死。
沙盒自检：容器外路径可见、`/dev/spmi.nfc` 与 `/var/jb` 不可见（RootHide 隐藏，属正常）。
「沙盒阻断」理论被证伪。CoreNFC 路线在 RootHide Dopamine + 第三方 App 组合下判定为死路。

### K.8 决定性证据：能读卡的 TrollNFC 根本不走 CoreNFC（第十轮）

对设备上可用的「巨魔NFC」（owngoal-dev/TrollNFC，TrollStore 安装）二进制做符号/字符串分析：

- 无 `NFCTagReaderSession`/`NFCNDEFReaderSession` 引用；
- 有 `NearFieldDriver`/`NearFieldDriverCore`（自带 SPM 包，App 内有
  `NearFieldDriver_NearFieldDriverCore.bundle`）、`NFDBridge`、`NFDStateMachine`、`NFDTagEmulator`；
- C 符号引用：`NFDriverOpen/LoadStack/SetCallback/FieldChanged/HostCardReaderDetected/
  RemoteDevConnect/Disconnect/Send/Receive/GetMiFareInfo/RestartDiscovery/SetPollingConfig` 等。

即它绕开 CoreNFC，直接调 `libPN548_API.dylib` 的 NFDriver* C API（Aemulo 同款私有栈）。

### K.9 私有栈签名逆向（本轮，第二阶段依据）

- `libPN548_API.tbd`（iOS 17.1 SDK）确认全部 NFDriver* 符号存在；设备探测 dlopen
  libPN548_API/libNFC_Comet/libnfshared 全 OK，NFDriverOpen 等 dlsym OK。
- TrollNFC 二进制反汇编（capstone，本地）还原调用序列：
  `NFDriverOpen(&cfg,&ok)`（cfg 96 字节，+24 可放函数指针）→ `NFDriverSetCallback(driver,
  slot, func, ctx)` 槽 1/6/11/24/26 → `NFDriverLoadStack(driver,0)` →
  `SetPollingConfig(driver,0xf,0x6ff)`；回调签名 `(ctx, name, a2, a3, a4)`，
  槽 11 为 4 参回调（疑似 TagsDetected：count + `_NFDriverRemoteTag[96B]` 数组）。
- libPN548_API 反编译（iOS 17.6.1 dump）确认：
  `SetCallback` 写入 driver+248 表的 +192+8*slot（func）/+432+8*slot（ctx）；
  回调以 `(ctx, "事件名")` 形式触发；`RemoteDevConnect/GetMiFareInfo/CheckPresence`
  第二参为 tagHandle（取自 tag 结构 +0），GetMiFareInfo 输出 48 字节、首 DWORD 为 MIFARE 类型。
- 官方 nfcd（NFACDriverWrapper 反编译）：config 设备名 `com.apple.spmi.nfc.hammerfest`、
  flags|0x80000；`_NFDriverRemoteTag` 96 字节/张，含 handle、technology、UID(+BCC)、ATQA、SAK。

### K.10 转段决策：第二阶段私有栈读卡（2026-12-16）

新增 `ios/Sources/NFCPrivateReader.{h,m}`：dlopen libPN548_API → 配置变体阶梯
NFDriverOpen → 注册 0..31 全槽回调（日志）→ LoadStack → TagsDetected 解析
（BCC 模式扫描 UID + Connect/GetMiFareInfo 补全）。主界面「开始扫描」改走私有栈，
长按回退 CoreNFC 会话模式。CoreNFC 代码保留作诊断兜底。
