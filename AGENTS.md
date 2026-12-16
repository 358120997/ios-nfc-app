# AGENTS.md — ios-nfc-app 项目备忘

## 设备与环境
- iPhone 15 Pro（iPhone16,2）/ iOS 17.1 / RootHide Dopamine / TrollStore / OpenSSH。
- SSH：192.168.0.184，mobile/123456（sudo 同密码）。
- App 容器：/var/mobile/Containers/Data/Application/EC8CE3AC-D138-467D-85E5-E980040AB2F0/Documents/
  （nfc_session_log.txt、NFC环境探测.txt；日志前缀「[私有栈]」= 第二阶段私有栈路径）。
- 门禁卡：UID 80:42:BB:24，NFC Type 2（ISO 14443-3A），无加密无 NDEF。

## 构建链（重要）
- 本地仓库 → GitHub 358120997/ios-nfc-app；token 用 `git credential fill` 取。
- **commit 后必须先 `git push` 再 workflow dispatch**（第八轮曾没 push 构建了旧代码）。
- build-ipa.yml（workflow_dispatch，artifact trollstore-ipa，内层 NFCApp.trollstore.ipa 才是真 ipa）
  → build-deb.yml（input ipa_run_id，artifact rootless-deb，Architecture=iphoneos-arm64e）。
- macOS runner 排队不稳：被 cancelled（steps 为空）就重新 dispatch（chain16.py 模式）。
- 装机：rootless dpkg 远程代装（install_deb8.py），失败 fallback `dpkg -i --force-architecture`，
  之后 `killall SpringBoard` 刷图标。用户长期指令：新包直接装到手机。

## 技术结论（别再走回头路）
- CoreNFC 会话（NFCTagReaderSession/NDEFReaderSession）在本机 RootHide 第三方 App 下
  begin 后立即 code=2 作废；entitlement 运行时可见、no-sandbox 三键均无效——已证伪，勿再修。
- 能读卡的「巨魔NFC」= owngoal-dev/TrollNFC，走 libPN548_API 的 NFDriver* C API
  （NearFieldDriverCore SPM 包），不走 CoreNFC。第二阶段照此实现（NFCPrivateReader）。
- 关键签名（iOS 17 固件反编译 + TrollNFC 二进制核对）：
  NFDriverOpen(cfg96, &ok)；SetCallback(driver, slot, func, ctx)，回调 (ctx, name, a2, a3, a4)，
  槽 11 疑似 TagsDetected(count, _NFDriverRemoteTag[96B]*)；LoadStack(driver, 0)；
  SetPollingConfig(driver, 0xf, 0x6ff)；RemoteDevConnect/Disconnect(driver, tagHandle, opt)；
  GetMiFareInfo(driver, tagHandle, out48)；tagHandle = tag 结构 +0。
- 参考材料在 work/：trollnfc_src/（镜像源码）、NFACDriverWrapper_17/18.m、libPN548_API_17.m、
  sdk171/*.tbd、TrollNFC_bin（6MB 主二进制）、trollnfc_disasm_refs.txt、trollnfc_callers.txt。

## 工具坑
- PowerShell here-string 用 @' '@（双引号 @" 会插值 $ 和 $(...)）。
- 多行 python 一律写脚本文件再执行；iOS 设备无 python3/otool/strings，反汇编在 Windows 本地做
  （pip install capstone lief；lief 1.0 API：s.virtual_address/s.offset/s.content）。
- capstone 5.x 常量在 capstone.arm64（ARM64_OP_REG/IMM）；bl 目标 op_str 带 # 前缀。
- artifact 下载：302 后 Azure blob 拒 Bearer，用 NoRedirect handler 去掉 Authorization。
- 报告 outputs/iOS-NFC-调研报告.md 按 A–K 节推进；设备 rootless 工具在 /var/jb/usr/bin/。
