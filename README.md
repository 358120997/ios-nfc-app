# iOS NFC App（ios-nfc-nfc-app）

目标设备：iPhone 15 Pro（A17）・iOS 17.1・Dopamine 3 + RootHide（rootless 隐藏环境）
目标：从零做 NFC App，复刻 Aemulo 的门禁卡体验——读写标签、卡模拟（固定 UID）、加入钱包、锁屏刷卡。
最低系统：iOS 14.0。

## 状态（2026-12-16 更新）
- [x] 调研完成：见 outputs/iOS-NFC-调研报告.md
- [x] 云构建管线接入（ios-app-cloud-build skill → GitHub Actions macOS runner）
- [x] MVP App 代码（CoreNFC 标签诊断：标签类名/UID 探测/NDEF 状态与内容）
- [ ] 首次云构建产物（out/ipa/NFCApp.ipa）
- [ ] 装机实测门禁卡（判定 UID 型 / MIFARE 扇区加密型读卡器）
- [ ] 第二阶段：NFCDaemon 模拟引擎（Theos）+ 钱包桥接

## 架构
1. **ios/** — 主 App（ObjC + UIKit + CoreNFC），xcodegen 工程，云构建产物
2. **jailbreak/NFCApp/** — Theos deb 打包（与 ios/Sources 共享源码；无 TrollStore 时的安装通道）
3. **jailbreak/NFCDaemon/** — NFC 引擎 daemon（第二阶段）：底层 NFC 访问、卡模拟、RF 场检测
4. **钱包桥接** — .pkpass 生成 + 越狱组件把钱包卡与模拟引擎关联（Aemulo 形态）

## 构建管线
### 云构建（主通道，Windows 无需 Mac）
```bash
python tools/cloud_build.py --public --repo-name ios-nfc-app --ipa-name NFCApp.ipa
```
流程：git init/commit → 创建/复用 GitHub 仓库 → 推送 → GitHub Actions macOS runner
（xcodegen → xcodebuild archive 无签名 → ldid ad-hoc 预签 → zip 成 IPA）→ 下载到 out/ipa/。

- skill 来源：C:\Users\王飞\Desktop\ios-app-cloud-build（已安装到 .codex\skills 与 .workbuddy\skills）
- 已修复 skill 脚本 bug：build_ios.sh 的 IPA 校验段 has_icon 表达式（未定义变量 d + 多余右括号）
- workflow 的 app_name 输入默认值已改为 NFCApp（与 ios/project.yml 的 name 一致）
- 令牌：GCM 已存 github.com 凭据（账号 358120997），不落盘到仓库文件
- 注意：workflow 只保留 workflow_dispatch；公开仓库 macOS 分钟免费

### 装机（RootHide，无 TrollStore）
iOS 17.1 无 TrollStore（CoreTrust 漏洞 17.0.1 被修）。云构建 IPA 进设备的两条路：
- A. Theos deb：jailbreak/NFCApp `make package install`（与 ios/Sources 同源码），dpkg 安装
- B. AltStore/Sideloadly 重签（7 天有效）

### Theos（越狱组件）
- 方案 A（推荐）：Linux 服务器 192.168.0.164 构建 → scp 推送 iPhone
- 方案 B：本机 Windows 原生装 Theos
- rootless 路径前缀 /var/jb/；RootHide 随机化 root 需相应 Theos 配置

## 已核实的硬约束（2026-12）
- iPhone 卡模拟 = ISO-DEP/Type 4：可自定义 UID；ATQA/SAK 由 NFC 控制器决定，固定 SAK 0x20，不可改
- MIFARE Classic 的 Crypto1 任何 iPhone 都无法模拟 → 要求扇区认证的门禁会拒绝模拟卡；UID 型门禁正常
- 原生 HCE（CardSession）要 iOS 17.4+，NFC & SE Platform 要 18.1+ —— 17.1 都用不上，模拟必须走私有底层 API
- 钱包普通 pass 不参与 NFC 场响应；只有 SE 卡（交通卡）熄屏响应

## 目录
- ios/           主 App 源码 + xcodegen 工程（云构建）
- tools/         cloud_build.py / build_ios.sh（云构建驱动）
- .github/workflows/build-ipa.yml   GitHub Actions workflow（dispatch-only）
- jailbreak/     Theos 工程（NFCApp deb 打包 + NFCDaemon 引擎脚手架）
- outputs/       调研报告等交付物
- work/          本地草稿（不入库）