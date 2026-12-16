#import "NFCPrivateReader.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <stdint.h>
#import <string.h>
#import <sys/mman.h>
#import <mach/mach.h>
#import <signal.h>
#import <sys/ucontext.h>
#import <unistd.h>
#import <IOKit/IOKitLib.h>

// ---------------------------------------------------------------------------
// 日志：与主界面共用 nfc_session_log.txt，前缀「私有栈」便于过滤
// ---------------------------------------------------------------------------
static NSLock *PrivLogLock(void) {
    static NSLock *lk; static dispatch_once_t once;
    dispatch_once(&once, ^{ lk = [[NSLock alloc] init]; });
    return lk;
}
static void PrivLog(NSString *line) {
    [PrivLogLock() lock];
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"HH:mm:ss.SSS";
    NSString *stamp = [fmt stringFromDate:[NSDate date]];
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                                          NSUserDomainMask, YES) firstObject];
    NSString *path = [docs stringByAppendingPathComponent:@"nfc_session_log.txt"];
    NSString *body = [NSString stringWithContentsOfFile:path
                                               encoding:NSUTF8StringEncoding
                                                  error:nil] ?: @"";
    NSString *next = body.length
        ? [body stringByAppendingFormat:@"\n%@ [私有栈] %@", stamp, line]
        : [NSString stringWithFormat:@"%@ [私有栈] %@", stamp, line];
    NSArray<NSString *> *allLines = [next componentsSeparatedByString:@"\n"];
    if (allLines.count > 500) {
        next = [[allLines subarrayWithRange:NSMakeRange(allLines.count - 500, 500)]
                componentsJoinedByString:@"\n"];
    }
    [next writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [PrivLogLock() unlock];
}

static NSString *HexBytes(const uint8_t *b, NSUInteger n, BOOL colon) {
    NSMutableString *s = [NSMutableString stringWithCapacity:n * 3];
    for (NSUInteger i = 0; i < n; i++) {
        if (colon && i > 0) [s appendString:@":"];
        [s appendFormat:@"%02X", b[i]];
    }
    return s;
}

static NSString *ColonHex(NSString *rawHex) {
    NSMutableString *s = [NSMutableString new];
    for (NSUInteger i = 0; i + 2 <= rawHex.length; i += 2) {
        if (s.length) [s appendString:@":"];
        [s appendString:[rawHex substringWithRange:NSMakeRange(i, 2)]];
    }
    return s;
}

// ---------------------------------------------------------------------------
// diag9：崩溃取证——信号处理器把 sig/si_addr/far/esr/pc 直接写进 nfc_crash.txt。
// 只用 open/write/close（异步信号安全），不依赖 NSString/锁。
// 判读：pc 落在补丁页区间且 far==pc → 取指故障（页丢执行权限）；
//       far!=pc → 数据访问故障（写坏了别的东西）。
// ---------------------------------------------------------------------------
static char gCrashLogPath[512];
static uint64_t gCrashFnOpen = 0, gCrashPageLo = 0, gCrashPageHi = 0;

static void NFCPCrashHandler(int sig, siginfo_t *si, void *ucp) {
    ucontext_t *uc = (ucontext_t *)ucp;
    uint64_t far = (uint64_t)uc->uc_mcontext.__es.__far;
    uint64_t esr = (uint64_t)uc->uc_mcontext.__es.__esr;
    uint64_t exc = (uint64_t)uc->uc_mcontext.__es.__exception;
#if defined(__DARWIN_OPAQUE_ARM_THREAD_STATE64)
    uint64_t pc = (uint64_t)(uintptr_t)uc->uc_mcontext.__ss.__opaque_pc;
    uint64_t lr = (uint64_t)(uintptr_t)uc->uc_mcontext.__ss.__opaque_lr;
    uint64_t sp = (uint64_t)(uintptr_t)uc->uc_mcontext.__ss.__opaque_sp;
#else
    uint64_t pc = uc->uc_mcontext.__ss.__pc;
    uint64_t lr = uc->uc_mcontext.__ss.__lr;
    uint64_t sp = uc->uc_mcontext.__ss.__sp;
#endif
    int inPage = (gCrashPageLo != 0 && pc >= gCrashPageLo && pc < gCrashPageHi);
    char buf[384];
    int n = snprintf(buf, sizeof(buf),
        "[crash] sig=%d code=%d si_addr=%#llx far=%#llx esr=%#llx ec=%#llx exc=%llu "
        "pc=%#llx lr=%#llx sp=%#llx fnOpen=%#llx pcInPatchPage=%d off=%#llx\n",
        sig, si->si_code,
        (unsigned long long)(uint64_t)(uintptr_t)si->si_addr,
        (unsigned long long)far, (unsigned long long)esr,
        (unsigned long long)(esr >> 26), (unsigned long long)exc,
        (unsigned long long)pc, (unsigned long long)lr, (unsigned long long)sp,
        (unsigned long long)gCrashFnOpen, inPage,
        (unsigned long long)(inPage ? (pc - gCrashPageLo) : 0));
    int fd = open(gCrashLogPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) { ssize_t wr = write(fd, buf, (size_t)n); (void)wr; close(fd); }
    _exit(70);
}

static void InstallCrashLogger(void) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                    NSUserDomainMask, YES) firstObject];
    snprintf(gCrashLogPath, sizeof(gCrashLogPath), "%s/nfc_crash.txt",
             [docs UTF8String]);
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = NFCPCrashHandler;
    sa.sa_flags = SA_SIGINFO;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGSEGV, &sa, NULL);
    sigaction(SIGBUS, &sa, NULL);
    sigaction(SIGILL, &sa, NULL);
}

// ---------------------------------------------------------------------------
// 私有栈 C 函数签名（依据 iOS 17 固件反编译 libPN548_API + TrollNFC 二进制核对）
//   NFDriverOpen(config*, okOut*)                -> driver 句柄
//   NFDriverSetCallback(driver, slot, func, ctx) -> 回调 (ctx, name, a2, a3, a4)
//   NFDriverLoadStack(driver, flags)
//   NFDriverRemoteDevConnect/Disconnect(driver, tagHandle, option)
//   NFDriverRemoteDevGetMiFareInfo(driver, tagHandle, tagInfoOut48)
// ---------------------------------------------------------------------------
typedef void *(*PFN_NFDriverOpen)(void *config, uint8_t *okOut);

// ---------------------------------------------------------------------------
// 诊断5：运行时补丁 NFDriverOpen——把 c934 返回的完整64位 status 写入 errAddr
// 原指令序列（fnOpen+0x5B0 起）：
//   cbz x0,#0x22178c2a8 ; ldrb w8,[x21,#0x24] ; cbz w8,#0x22178c150 ; ldr w21,[x22] ; mov x0,x19
// 补丁后：
//   cbz x0,#0x22178c2a8 ; adrp x16,page(errAddr) ; add x16,x16,off ; str x0,[x16] ; b #0x22178c150
// 跳过的是纯 os_log 日志块，不影响控制流。
// errAddr = &nfc_err（库内数据段，与代码同镜像，adrp ±4GB 必达，且8字节对齐）。
// status==0 的路径（cbz 命中）不保存，读回哨兵即可区分。
static void PatchOpenSaveStatus(uintptr_t fnOpen, uintptr_t errAddr) {
    if (!errAddr) { PrivLog(@"patch skipped: errAddr=0"); return; }
    uint32_t *w = (uint32_t *)(fnOpen + 0x5B0);
    if (w[0] != 0xB4000C60u) {
        PrivLog([NSString stringWithFormat:@"patch skipped: +0x5B0 word=%#x 期望0xb4000c60", w[0]]);
        return;
    }
    PrivLog([NSString stringWithFormat:@"patch 原指令: %08x %08x %08x %08x %08x errAddr=%#llx",
             w[0], w[1], w[2], w[3], w[4], (unsigned long long)errAddr]);
    uintptr_t p    = fnOpen + 0x5B4;
    uintptr_t tgt  = fnOpen + 0x5E4;                  // 0x22178c150
    // adrp 立即数以「4KB 页」为单位：先求页差（字节差>>12），再拆 immlo(2位)/immhi(19位)。
    // 上一版把字节差直接拆位，页偏移少乘了 1<<12，str 写到未映射地址导致崩溃。
    int64_t pageDiff = ((int64_t)(errAddr & ~0xFFFULL) - (int64_t)(p & ~0xFFFULL)) >> 12;
    if (pageDiff < -0x100000 || pageDiff > 0xFFFFF) {
        PrivLog([NSString stringWithFormat:@"patch skipped: 页差 %lld 超出 adrp 21 位范围", pageDiff]);
        return;
    }
    int64_t immlo = pageDiff & 3;
    int64_t immhi = (pageDiff >> 2) & 0x7FFFF;
    uint32_t iAdrp = 0x90000000u | ((uint32_t)immlo << 29) | ((uint32_t)immhi << 5) | 16u;
    uint32_t iAdd  = 0x91000000u | ((uint32_t)(errAddr & 0xFFF) << 10) | (16u << 5) | 16u;
    uint32_t iStr  = 0xF9000000u | (16u << 5);        // str x0, [x16]
    // B 的偏移相对「B 自身所在地址」（w[4] = p+12），上一版误用 p 导致落点偏 +12 字节，
    // 跳过了 ldr x0,[x23] 直接落在 cbz x0 上，把 status 当指针解引用而崩溃。
    uintptr_t bAddr = p + 12;
    int64_t boff = ((int64_t)tgt - (int64_t)bAddr) >> 2;
    if (boff < -0x2000000 || boff > 0x1FFFFFF) {
        PrivLog([NSString stringWithFormat:@"patch skipped: b 偏移 %lld 超出 26 位范围", boff]);
        return;
    }
    uint32_t iB   = 0x14000000u | ((uint32_t)boff & 0x3FFFFFFu);
    // 写入前自检：把 iAdrp 按机器解码规则还原，必须精确回到 errAddr 所在页
    {
        int64_t d21 = ((((int64_t)iAdrp >> 5) & 0x7FFFF) << 2) | (((int64_t)iAdrp >> 29) & 3);
        if (d21 & (1LL << 20)) d21 |= ~((1LL << 21) - 1);   // 符号扩展
        uint64_t gotPage = (uint64_t)((int64_t)(p & ~0xFFFULL) + (d21 << 12));
        uint64_t wantPage = errAddr & ~0xFFFULL;
        int64_t bImm = (int64_t)iB & 0x3FFFFFFu;
        if (bImm & (1LL << 25)) bImm |= ~((1LL << 26) - 1);   // 符号扩展
        uint64_t gotB = (uint64_t)((int64_t)(p + 12) + (bImm << 2));
        PrivLog([NSString stringWithFormat:@"自检: adrp页=%#llx/%#llx %@ b落点=%#llx/%#llx %@",
                 (unsigned long long)gotPage, (unsigned long long)wantPage,
                 gotPage == wantPage ? @"ok" : @"BAD",
                 (unsigned long long)gotB, (unsigned long long)tgt,
                 gotB == tgt ? @"ok" : @"BAD"]);
        if (gotPage != wantPage || gotB != tgt) return;
    }
    uintptr_t page = p & ~0x3FFFULL;
    // iOS 17.1 库 __TEXT 页 mprotect 被拒 EACCES；
    // vm_protect + VM_PROT_COPY 让该页变为私有的写时复制副本，绕开签名页限制。
    vm_address_t vaddr = (vm_address_t)page;
    // 关键修正（diag9）：必须显式带 VM_PROT_EXECUTE——若 XNU 按字面给 COW 副本设权限，
    // 缺 EXECUTE 会让整页失去可执行性，进入本页第一条指令即取指故障
    //（diag7/8 连续两轮「首次 Open 零日志」闪退的疑因）。
    kern_return_t kr = vm_protect(mach_task_self(), vaddr, 0x8000, FALSE,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE | VM_PROT_COPY);
    PrivLog([NSString stringWithFormat:@"vm_protect(RWX+COPY) kr=%d %s",
             kr, mach_error_string(kr) ? mach_error_string(kr) : "?"]);
    if (kr != KERN_SUCCESS) {
        kr = vm_protect(mach_task_self(), vaddr, 0x8000, FALSE,
                        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE);
        PrivLog([NSString stringWithFormat:@"vm_protect(RWX) kr=%d %s",
                 kr, mach_error_string(kr) ? mach_error_string(kr) : "?"]);
    }
    if (kr != KERN_SUCCESS) {
        PrivLog([NSString stringWithFormat:@"patch failed: vm_protect 两法均失败 kr=%d", kr]);
        return;
    }
    w[1] = iAdrp; w[2] = iAdd; w[3] = iStr; w[4] = iB;
    PrivLog([NSString stringWithFormat:@"patch applied: %08x %08x %08x %08x %08x",
             w[0], w[1], w[2], w[3], w[4]]);
}

typedef void (*PFN_NFDriverSetCallback)(void *driver, uint32_t slot,
                                        void *func, void *context);
typedef uint64_t (*PFN_NFDriverLoadStack)(void *driver, uint64_t flags);
typedef uint64_t (*PFN_NFDriverClose)(void *driver);
typedef uint64_t (*PFN_NFRemoteDevConnect)(void *driver, uint64_t tagHandle,
                                           uint64_t option);
typedef uint64_t (*PFN_NFRemoteDevDisconnect)(void *driver, uint64_t tagHandle,
                                              uint64_t option);
typedef uint64_t (*PFN_NFGetMiFareInfo)(void *driver, uint64_t tagHandle,
                                        void *tagInfoOut);
typedef uint64_t (*PFN_NFCheckPresence)(void *driver, uint64_t tagHandle);
typedef uint64_t (*PFN_NFSetPollingConfig)(void *driver, uint32_t a, uint32_t b);
typedef uint64_t (*PFN_NFRestartDiscovery)(void *driver, uint32_t a);

// config+24 处可放一个 C 函数指针（TrollNFC 的做法；置空同样合法）
static void NFCDriverConfigNoop(void) {}

@implementation NFCPrivateTag
@end

@interface NFCPrivateReader () {
    void *_hPN548;
    void *_hNfShared;
    void *_driver;
    PFN_NFDriverClose _fnClose;
    PFN_NFRemoteDevConnect _fnConnect;
    PFN_NFRemoteDevDisconnect _fnDisconnect;
    PFN_NFGetMiFareInfo _fnGetMiFareInfo;
    PFN_NFCheckPresence _fnCheckPresence;
    PFN_NFRestartDiscovery _fnRestartDiscovery;
}
- (void)handleEventWithName:(NSString *)name a2:(uint64_t)a2 a3:(uint64_t)a3 a4:(uint64_t)a4;
- (void)parseTagStruct:(const uint8_t *)tag source:(NSString *)source;
- (void)status:(NSString *)msg;
@end

// TagsDetected 等事件的统一 C 回调：(context, name, a2, a3, a4)
// TrollNFC 实测槽位 11 为 4 参数回调，疑似 (ctx, name, count, tagArray)
static void NFCPrivCallback(void *context, const char *name,
                            uint64_t a2, uint64_t a3, uint64_t a4) {
    NFCPrivateReader *reader = (__bridge NFCPrivateReader *)context;
    NSString *nameStr = @"(nil)";
    if (name) {
        size_t len = strnlen(name, 64);
        if (len > 0) {
            NSString *s = [NSString stringWithUTF8String:name];
            if (s.length > 0 && s.length <= 64) nameStr = s;
        }
    }
    PrivLog([NSString stringWithFormat:@"回调 name=%@ a2=0x%llx a3=0x%llx a4=0x%llx",
             nameStr, a2, a3, a4]);
    [reader handleEventWithName:nameStr a2:a2 a3:a3 a4:a4];
}

@implementation NFCPrivateReader

+ (instancetype)shared {
    static NFCPrivateReader *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[NFCPrivateReader alloc] init]; });
    return s;
}

- (void)handleEventWithName:(NSString *)name a2:(uint64_t)a2 a3:(uint64_t)a3 a4:(uint64_t)a4 {
    // 猜测 (count, arrayPtr) 组合：count 是小整数，arrayPtr 像堆指针
    NSUInteger count = 0;
    const uint8_t *arr = NULL;
    if (a2 <= 16 && a3 > 0x10000000ULL) { count = (NSUInteger)a2; arr = (const uint8_t *)(uintptr_t)a3; }
    else if (a3 <= 16 && a2 > 0x10000000ULL) { count = (NSUInteger)a3; arr = (const uint8_t *)(uintptr_t)a2; }

    if (!arr || count == 0) {
        for (NSNumber *p in @[@(a2), @(a3), @(a4)]) {
            uint64_t v = p.unsignedLongLongValue;
            if (v > 0x10000000ULL && v < 0x7000000000ULL) {
                PrivLog([NSString stringWithFormat:@"事件无标签数组，尝试按单结构 dump 指针 0x%llx", v]);
                [self parseTagStruct:(const uint8_t *)(uintptr_t)v source:@"单指针"];
            }
        }
        return;
    }
    PrivLog([NSString stringWithFormat:@"解析标签数组 count=%lu arr=%p",
             (unsigned long)count, (void *)arr]);
    for (NSUInteger i = 0; i < count; i++) {
        [self parseTagStruct:arr + i * 96
                      source:[NSString stringWithFormat:@"tag[%lu]", (unsigned long)i]];
    }
}

// 解析单个 96 字节 _NFDriverRemoteTag：+0 handle、+8 technology；UID 用 BCC 模式扫描
- (void)parseTagStruct:(const uint8_t *)tag source:(NSString *)source {
    if (!tag) return;
    uint64_t handle = 0;
    memcpy(&handle, tag, 8);
    int32_t tech = 0;
    memcpy(&tech, tag + 8, 4);
    NSString *dump = HexBytes(tag, 96, NO);
    PrivLog([NSString stringWithFormat:@"%@ handle=0x%llx tech=%d dump=%@",
             source, handle, tech, dump]);

    NSMutableArray<NSArray *> *candidates = [NSMutableArray array];
    for (NSUInteger i = 0; i + 2 < 96; i++) {
        NSUInteger L = tag[i];
        if (L != 4 && L != 7 && L != 10) continue;
        if (i + 1 + L + 1 > 96) continue;
        uint8_t bcc = 0;
        for (NSUInteger k = 0; k < L; k++) bcc ^= tag[i + 1 + k];
        if (bcc == tag[i + 1 + L]) {
            [candidates addObject:@[@(i), @(L), HexBytes(tag + i + 1, L, NO)]];
        }
    }
    for (NSArray *c in candidates) {
        PrivLog([NSString stringWithFormat:@"%@ UID 候选 off=%@ len=%@ uid=%@",
                 source, c[0], c[1], c[2]]);
    }
    NSArray *best = nil;
    for (NSArray *c in candidates) {
        if (!best || [c[1] unsignedIntegerValue] > [best[1] unsignedIntegerValue]) best = c;
    }
    if (!best) {
        PrivLog([NSString stringWithFormat:@"%@ 未发现 BCC 校验 UID，等待下一轮", source]);
        return;
    }
    NFCPrivateTag *pt = [NFCPrivateTag new];
    pt.uidRawHex = best[2];
    pt.uidHex = ColonHex(pt.uidRawHex);
    pt.technology = tech;
    pt.rawDumpHex = dump;
    PrivLog([NSString stringWithFormat:@"%@ 最终 UID=%@ (off=%@ len=%@)",
             source, pt.uidHex, best[0], best[1]]);

    if (_driver && handle) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [self enrichTag:pt handle:handle];
        });
    } else {
        [self deliverTag:pt];
    }
}

- (void)enrichTag:(NFCPrivateTag *)pt handle:(uint64_t)handle {
    if (_fnConnect) {
        uint64_t rc = _fnConnect(_driver, handle, 0);
        PrivLog([NSString stringWithFormat:@"Connect handle=0x%llx rc=%llu", handle, rc]);
    }
    if (_fnGetMiFareInfo) {
        uint8_t info[48];
        memset(info, 0, sizeof(info));
        uint64_t rc = _fnGetMiFareInfo(_driver, handle, info);
        pt.mifareInfo = [NSString stringWithFormat:@"rc=%llu dump=%@",
                         rc, HexBytes(info, sizeof(info), NO)];
        PrivLog([NSString stringWithFormat:@"GetMiFareInfo rc=%llu dump=%@", rc, pt.mifareInfo]);
    }
    if (_fnDisconnect) {
        uint64_t rc = _fnDisconnect(_driver, handle, 0);
        PrivLog([NSString stringWithFormat:@"Disconnect rc=%llu", rc]);
    }
    [self deliverTag:pt];
}

- (void)deliverTag:(NFCPrivateTag *)pt {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.onTag) self.onTag(pt);
    });
}

#pragma mark - 启停

- (void)start {
    if (_running) return;
    _running = YES;
    PrivLog([NSString stringWithFormat:@"start；iOS %@ 入口自检开始",
             [UIDevice currentDevice].systemVersion]);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self bootDriver];
    });
}

- (void)bootDriver {
    InstallCrashLogger();
    _hPN548 = dlopen("libPN548_API.dylib", RTLD_NOW | RTLD_GLOBAL);
    if (!_hPN548) _hPN548 = dlopen("/usr/lib/libPN548_API.dylib", RTLD_NOW | RTLD_GLOBAL);
    _hNfShared = dlopen("libnfshared.dylib", RTLD_NOW | RTLD_GLOBAL);
    PrivLog([NSString stringWithFormat:@"dlopen libPN548_API=%p libnfshared=%p",
             _hPN548, _hNfShared]);
    if (!_hPN548) {
        _running = NO;
        [self status:@"私有栈加载失败：libPN548_API 打不开"];
        return;
    }
    PFN_NFDriverOpen fnOpen = (PFN_NFDriverOpen)dlsym(_hPN548, "NFDriverOpen");
    PFN_NFDriverSetCallback fnSetCb = (PFN_NFDriverSetCallback)dlsym(_hPN548, "NFDriverSetCallback");
    PFN_NFDriverLoadStack fnLoad = (PFN_NFDriverLoadStack)dlsym(_hPN548, "NFDriverLoadStack");
    _fnClose = (PFN_NFDriverClose)dlsym(_hPN548, "NFDriverClose");
    _fnConnect = (PFN_NFRemoteDevConnect)dlsym(_hPN548, "NFDriverRemoteDevConnect");
    _fnDisconnect = (PFN_NFRemoteDevDisconnect)dlsym(_hPN548, "NFDriverRemoteDevDisconnect");
    _fnGetMiFareInfo = (PFN_NFGetMiFareInfo)dlsym(_hPN548, "NFDriverRemoteDevGetMiFareInfo");
    _fnCheckPresence = (PFN_NFCheckPresence)dlsym(_hPN548, "NFDriverRemoteDevCheckPresence");
    _fnRestartDiscovery = (PFN_NFRestartDiscovery)dlsym(_hPN548, "NFDriverRestartDiscovery");
    PrivLog([NSString stringWithFormat:@"dlsym Open=%p SetCallback=%p LoadStack=%p Connect=%p GetMiFareInfo=%p",
             fnOpen, fnSetCb, fnLoad, _fnConnect, _fnGetMiFareInfo]);
    gCrashFnOpen = (uint64_t)(uintptr_t)fnOpen;
    gCrashPageLo = ((uint64_t)fnOpen + 0x5B4) & ~0x3FFFULL;
    gCrashPageHi = gCrashPageLo + 0x8000;
    PrivLog([NSString stringWithFormat:@"取证基线 fnOpen=%#llx 补丁页=%#llx..%#llx",
             (unsigned long long)gCrashFnOpen, (unsigned long long)gCrashPageLo,
             (unsigned long long)gCrashPageHi]);
    if (!fnOpen || !fnSetCb || !fnLoad) {
        _running = NO;
        [self status:@"私有栈符号缺失"];
        return;
    }
    // NFDriverOpen 配置变体阶梯（TrollNFC 风格 → 官方守护进程风格）
    uint8_t cfgV1[96]; memset(cfgV1, 0, sizeof(cfgV1));
    uint8_t cfgV2[96]; memcpy(cfgV2, cfgV1, sizeof(cfgV2));
    uint64_t noopFp = (uint64_t)(uintptr_t)&NFCDriverConfigNoop;
    memcpy(cfgV2 + 24, &noopFp, 8);
    uint8_t cfgV3[96]; memset(cfgV3, 0, sizeof(cfgV3));
    const char *devName = "com.apple.spmi.nfc.hammerfest";
    uint64_t devPtr = (uint64_t)(uintptr_t)devName;
    memcpy(cfgV3 + 0, &devPtr, 8);
    uint64_t flags80 = 0x80000;
    memcpy(cfgV3 + 24, &flags80, 8);
    uint8_t cfgV4[96]; memcpy(cfgV4, cfgV1, sizeof(cfgV4));
    memcpy(cfgV4 + 24, &flags80, 8);
    // V5：完全模仿 Apple 守护进程 _getDriverConfig（名字+flags|0x80000+轮询周期）
    uint8_t cfgV5[96]; memset(cfgV5, 0, sizeof(cfgV5));
    memcpy(cfgV5 + 0, &devPtr, 8);
    uint32_t pollPeriod = 100;
    memcpy(cfgV5 + 24, &flags80, 8);
    memcpy(cfgV5 + 32, &pollPeriod, 4);
    // V6：只给名字
    uint8_t cfgV6[96]; memset(cfgV6, 0, sizeof(cfgV6));
    memcpy(cfgV6 + 0, &devPtr, 8);

    // V7：模仿 TrollNFC —— +0/+8 为 NULL，+0x18 处放一个 __TEXT 指针（其低32位 bit19=1）
    uint8_t cfgV7[96]; memset(cfgV7, 0, sizeof(cfgV7));
    uint64_t trollish = 0x001876C8;
    memcpy(cfgV7 + 24, &trollish, 8);
    struct { NSString *desc; uint8_t *cfg; } variants[8] = {
        {@"V1 全零", cfgV1}, {@"V2 +24=空函数", cfgV2},
        {@"V3 设备名+flags", cfgV3}, {@"V4 +24=0x80000", cfgV4},
        {@"V5 守护进程全配置", cfgV5}, {@"V6 只给名字", cfgV6},
        {@"V7 TrollNFC式", cfgV7}, {@"V8 NULL配置", NULL},
    };
    uint64_t *pErrSent = (uint64_t *)dlsym(_hPN548, "nfc_err");
    PrivLog([NSString stringWithFormat:@"nfc_err 哨兵地址=%p", pErrSent]);
    PatchOpenSaveStatus((uintptr_t)fnOpen, pErrSent ? (uintptr_t)pErrSent : 0);
    for (int vi = 0; vi < 8 && !_driver; vi++) {
        if (pErrSent) *(uint64_t *)pErrSent = 0xDEADBEEFCAFEBABEULL;
        uint8_t ok = 0xFF;
        void *drv = fnOpen(variants[vi].cfg, &ok);
        uint64_t fullStatus = pErrSent ? *(uint64_t *)pErrSent : 0;
        PrivLog([NSString stringWithFormat:@"NFDriverOpen %@ -> drv=%p ok=%u status=%#llx",
                 variants[vi].desc, drv, ok, fullStatus]);
        if (drv) {
            _driver = drv;
            if (ok == 0) PrivLog(@"注意：ok=0 但句柄非空，继续尝试");
        }
    }
    if (!_driver) {
        _running = NO;
        [self status:@"NFDriverOpen 全部变体失败（详见日志）"];
        [self diagOpenFailure:fnOpen cfgV1:cfgV1];
        [self diagStubNames:fnOpen];
        // 主线程重试一次（排除线程环境因素）
        PFN_NFDriverOpen openFn = fnOpen;
        uint8_t *cfg = (uint8_t *)calloc(1, 96);
        const char *nm = "com.apple.spmi.nfc.hammerfest";
        uint64_t ptr = (uint64_t)(uintptr_t)nm;
        memcpy(cfg + 0, &ptr, 8);
        uint64_t fl = 0x80000;
        memcpy(cfg + 24, &fl, 8);
        dispatch_async(dispatch_get_main_queue(), ^{
            PrivLog(@"主线程重试：块已执行，准备调用 Open");
            if (pErrSent) *pErrSent = 0xDEADBEEFCAFEBABEULL;
            uint8_t ok2 = 0xFF;
            void *drv2 = openFn(cfg, &ok2);
            uint64_t err3 = pErrSent ? *pErrSent : 0;
            PrivLog([NSString stringWithFormat:@"主线程重试 Open -> drv=%p ok=%u nfc_err=%#llx", drv2, ok2, err3]);
            free(cfg);
        });
    }
    // 参数顺序交换试验（V7/V8 仅在前面全失败时才有意义，这里放兜底分支前无必要，略）
    // 注册 0..31 全部槽位回调（统一日志；槽 11 疑似 TagsDetected）
    for (uint32_t slot = 0; slot <= 31; slot++) {
        fnSetCb(_driver, slot, (void *)&NFCPrivCallback, (__bridge void *)self);
    }
    PrivLog(@"SetCallback 槽位 0..31 已注册");
    uint64_t rc = fnLoad(_driver, 0);
    PrivLog([NSString stringWithFormat:@"NFDriverLoadStack rc=%llu", rc]);
    if (_fnRestartDiscovery) {
        uint64_t rc2 = _fnRestartDiscovery(_driver, 1);
        PrivLog([NSString stringWithFormat:@"RestartDiscovery(1) rc=%llu", rc2]);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self status:@"私有栈已启动，请把门禁卡贴近手机背面顶部"];
    });
    PrivLog(@"私有栈启动完成，等待贴卡");
}


// ---------------------------------------------------------------------------
// 诊断：Open 全失败时收集系统状态 + dump NFDriverOpen 实现机器码
// ---------------------------------------------------------------------------
- (void)diagOpenFailure:(void *)fnOpen cfgV1:(uint8_t *)cfgV1 {
    PrivLog(@"===== 诊断开始 =====");
    // 1) /dev 节点探测
    const char *nodes[] = {"/dev/spmi.nfc", "/dev/nfc.log", "/dev/tty.stockholm"};
    for (int i = 0; i < 3; i++) {
        struct stat st;
        int rc = stat(nodes[i], &st);
        int en = errno;
        int fd = (rc == 0) ? open(nodes[i], O_RDWR) : -1;
        int en2 = errno;
        PrivLog([NSString stringWithFormat:@"节点 %s stat rc=%d errno=%d openfd=%d errno=%d",
                 nodes[i], rc, en, fd, fd >= 0 ? 0 : en2]);
        if (fd >= 0) close(fd);
    }
    // 2) nfc_err 符号：先看内容再决定怎么用
    void *pErr = dlsym(_hPN548, "nfc_err");
    PrivLog([NSString stringWithFormat:@"nfc_err 符号=%p", pErr]);
    if (pErr) {
        uint64_t v = 0; memcpy(&v, pErr, 8);
        PrivLog([NSString stringWithFormat:@"nfc_err 处 8 字节值=%#llx", v]);
        if (v > 0x100000000ULL && v < 0x0000800000000000ULL) { // 像个指针，尝试当字符串读
            const char *s = (const char *)(uintptr_t)v;
            PrivLog([NSString stringWithFormat:@"nfc_err 指针内容=%s", s]);
        }
    }
    // （12KB dump 已完成历史使命，移除以节省日志行数）
    // 3) GetControllerInfo 在部分上下文会闪退，暂不调用，只记录符号
    void *pCI = dlsym(_hPN548, "NFDriverGetControllerInfo");
    PrivLog([NSString stringWithFormat:@"GetControllerInfo 符号=%p（本轮跳过调用）", pCI]);
    PrivLog(@"===== 诊断结束 =====");
}



// ---------------------------------------------------------------------------
// 工具：解析 GOT stub（adrp+add / adrp+ldr → slot → dladdr）
// ---------------------------------------------------------------------------
static uint64_t ResolveStubSlot(const uint8_t *stubAddr) {
    const uint32_t *ins = (const uint32_t *)stubAddr;
    uint64_t page = 0; int have = 0; uint32_t reg = 0;
    for (int j = 0; j < 4; j++) {
        uint32_t w = ins[j];
        if ((w & 0x9F000000u) == 0x90000000u) { // adrp
            int64_t immlo = (w >> 29) & 3;
            int64_t immhi = (int64_t)(w >> 5) & 0x7FFFF;
            int64_t imm = (immhi << 2) | immlo;
            if (imm & (1LL << 20)) imm |= ~((1LL << 21) - 1);
            page = ((uint64_t)((uintptr_t)stubAddr + (uintptr_t)j * 4) & ~0xFFFULL) + ((uint64_t)imm << 12);
            reg = w & 0x1F; have = 1;
        } else if (have) {
            uint32_t rn = (w >> 5) & 0x1F;
            if ((w & 0xFF800000u) == 0x91000000u) { // add x,[x,#imm]
                if ((w & 0x1F) == reg && rn == reg) {
                    uint64_t imm12 = (w >> 10) & 0xFFF;
                    if (w & (1u << 22)) imm12 <<= 12;
                    return page + imm12;
                }
            } else if ((w & 0xFFC00000u) == 0xF9400000u) { // ldr x,[x,#imm]
                if ((w & 0x1F) == reg) return page + (((w >> 10) & 0xFFF) * 8);
            }
            return 0;
        }
    }
    return 0;
}

static NSString *NameOfSlot(uint64_t slot) {
    if (!slot) return @"slot解析失败";
    void *fn = *(void **)slot;
    Dl_info di; memset(&di, 0, sizeof(di));
    if (fn && dladdr(fn, &di) && di.dli_sname)
        return [NSString stringWithFormat:@"%s", di.dli_sname];
    return [NSString stringWithFormat:@"?（fn=%p）", fn];
}

// dump 区域机器码 + 扫描其中的 adrp+add/ldr GOT 引用并解析名字
static void DumpRegionScanGOT(const uint8_t *rg, size_t len, uintptr_t regionBase, NSString *title) {
    NSMutableString *hex = [NSMutableString stringWithString:@""];
    for (size_t i = 0; i < len; i += 32) {
        for (size_t j = 0; j < 32 && i + j < len; j++)
            [hex appendFormat:@"%02x", rg[i + j]];
        [hex appendString:@"\n"];
    }
    NSMutableString *refs = [NSMutableString string];
    const uint32_t *ins = (const uint32_t *)rg;
    int n = (int)(len / 4);
    uint64_t page = 0; int have = 0; uint32_t reg = 0;
    for (int i = 0; i < n; i++) {
        uint32_t w = ins[i];
        uintptr_t addr = regionBase + (uintptr_t)i * 4;
        if ((w & 0x9F000000u) == 0x90000000u) {
            int64_t immlo = (w >> 29) & 3;
            int64_t immhi = (int64_t)(w >> 5) & 0x7FFFF;
            int64_t imm = (immhi << 2) | immlo;
            if (imm & (1LL << 20)) imm |= ~((1LL << 21) - 1);
            page = ((uint64_t)addr & ~0xFFFULL) + ((uint64_t)imm << 12);
            reg = w & 0x1F; have = 1;
        } else if (have) {
            uint32_t rn = (w >> 5) & 0x1F;
            uint64_t slot = 0;
            if ((w & 0xFF800000u) == 0x91000000u && (w & 0x1F) == reg && rn == reg) {
                uint64_t imm12 = (w >> 10) & 0xFFF;
                if (w & (1u << 22)) imm12 <<= 12;
                slot = page + imm12;
            } else if ((w & 0xFFC00000u) == 0xF9400000u && (w & 0x1F) == reg) {
                slot = page + (((w >> 10) & 0xFFF) * 8);
            }
            if (slot) {
                [refs appendFormat:@"  引用@+%#zx → slot=%#llx = %@", (uintptr_t)(addr - regionBase),
                 (unsigned long long)slot, NameOfSlot(slot)];
            }
            have = 0;
        }
    }
    PrivLog([NSString stringWithFormat:@"----- %@（%#llx，%#zx字节）-----\n%@\nGOT引用:%@",
             title, (unsigned long long)regionBase, len, hex, refs]);
}

// ---------------------------------------------------------------------------
// 诊断2：解析 libPN548_API 内部 stub（adrp+ldr GOT）→ dladdr 真实符号名
// ---------------------------------------------------------------------------
- (void)diagStubNames:(void *)fnOpen {
    struct { const char *label; long off; } stubs[] = {
        {"alloc1@bbc4", 0x30877A4},   // 0x224813310
        {"memset@bc1c", 0x3087644},   // 0x2248131b0
        {"query@bc28",  0x3087494},   // 0x224813000
        {"check@bd68",  0x30877E4},   // 0x224813350
        {"default@bc74",0x3087444},   // 0x224812fb0
        {"oslog_c@bd28",0x30874A4},   // 0x224813010
        {"oslog_r@bd5c",0x3087504},   // 0x224813070
        {"oslog_e@bd98",0x3087614},   // 0x224813180
        {"ioctl@c14c",  0x3087B94},   // 0x224813700
        {"stackchk@cf8",0x30875F4},   // 0x224813160
    };
    uintptr_t base = (uintptr_t)fnOpen; // 0x22178bb6c（本次会话实测值）
    NSMutableString *out = [NSMutableString string];
    for (int i = 0; i < (int)(sizeof(stubs)/sizeof(stubs[0])); i++) {
        void *p = (void *)(base + stubs[i].off);
        uint32_t *ins = (uint32_t *)p;
        uint64_t adrpPage = 0; int haveAdrp = 0; uint32_t adrpReg = 0;
        uint64_t slot = 0;
        for (int j = 0; j < 6; j++) {
            uint32_t w = ins[j];
            if ((w & 0x9F000000u) == 0x90000000u) { // adrp
                int64_t immlo = (w >> 29) & 3;
                int64_t immhi = (int64_t)(w >> 5) & 0x7FFFF;
                int64_t imm = (immhi << 2) | immlo;
                if (imm & (1LL << 20)) imm |= ~((1LL << 21) - 1);
                adrpPage = (uint64_t)((int64_t)(base + stubs[i].off + (uint64_t)j * 4) & ~0xFFFULL) + ((uint64_t)imm << 12);
                adrpReg = w & 0x1F;
                haveAdrp = 1;
            } else if (haveAdrp && (w & 0xFF800000u) == 0x91000000u) { // add x,[x,#imm]
                uint32_t b = w & 0x1F;
                uint32_t rn = (w >> 5) & 0x1F;
                if (b == adrpReg && rn == adrpReg) {
                    uint64_t imm12 = (w >> 10) & 0xFFF;
                    if (w & (1u << 22)) imm12 <<= 12;
                    slot = adrpPage + imm12;
                    break;
                }
            } else if (haveAdrp && (w & 0xFFC00000u) == 0xF9400000u) { // ldr x,[x,#imm]
                uint32_t b = w & 0x1F;
                if (b == adrpReg) {
                    slot = adrpPage + (((w >> 10) & 0xFFF) * 8);
                    break;
                }
            }
        }
        const char *nm = "?";
        if (slot) {
            // adrp+add 形态：slot 即目标函数地址；ldr 形态：slot 内是指针
            void *target = (void *)slot;
            Dl_info di; memset(&di, 0, sizeof(di));
            if (dladdr(target, &di) && di.dli_sname) nm = di.dli_sname;
            const char *nm2 = "?";
            void *inner = *(void **)slot;
            Dl_info di2; memset(&di2, 0, sizeof(di2));
            if (dladdr(inner, &di2) && di2.dli_sname) nm2 = di2.dli_sname;
            [out appendFormat:@"\n%@ stub=%p addr=%#llx 直解=%s 内容解=%s",
             @(stubs[i].label), p, slot, nm, nm2];
        } else {
            [out appendFormat:@"\n%@ stub=%p slot解析失败", @(stubs[i].label), p];
        }
    }
    PrivLog([NSString stringWithFormat:@"===== stub 符号解析 =====%@", out]);
    // stub 原始字节 dump（每 stub 16 字节，供离线解码）
    for (int i = 0; i < (int)(sizeof(stubs)/sizeof(stubs[0])); i++) {
        void *p = (void *)(base + stubs[i].off);
        PrivLog([NSString stringWithFormat:@"STUBBYTES %@ %@", @(stubs[i].label), HexBytes((const uint8_t *)p, 16, NO)]);
    }
    // —— 诊断4：GOT stub 名字 + 异步块/完成函数 dump + 硬件链路探测 ——
    // 1) Open 用到的助手 stub（0x2217ABxxx，GOT 在 0x257248xxx）真实名字
    {
        struct { const char *label; long off; } hs[] = {
            {"ab158", 0x1F5EC}, {"ab178", 0x1F60C}, {"ab198", 0x1F62C},
            {"ab1d8(助手)", 0x1F66C}, {"ab218", 0x1F6AC}, {"ab228", 0x1F6BC},
            {"ab248", 0x1F6DC}, {"ab6f8(锁)", 0x1FB2C}, {"ab708(解锁)", 0x1FB3C},
            {"ab788", 0x1FBBC},
        };
        NSMutableString *out = [NSMutableString string];
        for (int i = 0; i < (int)(sizeof(hs)/sizeof(hs[0])); i++) {
            uint64_t slot = ResolveStubSlot((const uint8_t *)(base + hs[i].off));
            [out appendFormat:@"\n%@ → %@", @(hs[i].label), NameOfSlot(slot)];
        }
        PrivLog([NSString stringWithFormat:@"===== 助手stub名字 =====%@", out]);
    }
    // 2) 异步块 invoke（0x2217A5D68 = base+0x1A1FC）区域 dump + GOT 解析
    DumpRegionScanGOT((const uint8_t *)(base + 0x1A1FC), 0x600, base + 0x1A1FC, @"异步块invoke区");
    // 3) 完成函数（0x22177C828 = base-0xF344，strb 只写 status 低1字节处）dump + GOT 解析
    DumpRegionScanGOT((const uint8_t *)(base - 0xF344), 0x180, base - 0xF344, @"完成函数区");
    // 4) c934 尾部（0x22177CC00 起，前次 dump 未覆盖）
    DumpRegionScanGOT((const uint8_t *)(base - 0xEF6C), 0x180, base - 0xEF6C, @"c934尾部");
    // 5) 硬件链路探测：MW 版本 / 默认接口类型 / IOKit 服务存在性
    {
        void *hComet = dlopen("/usr/lib/libNFC_Comet.dylib", RTLD_NOW | RTLD_GLOBAL);
        void *hHal = dlopen("/usr/lib/libNFC_HAL.dylib", RTLD_NOW | RTLD_GLOBAL);
        PrivLog([NSString stringWithFormat:@"dlopen libNFC_Comet=%p libNFC_HAL=%p", hComet, hHal]);
        const char *(*mwStr)(void) = (const char *(*)(void))dlsym(hComet, "phLibNfc_Mgt_GetMwVersionStr");
        if (mwStr) {
            const char *s = mwStr();
            PrivLog([NSString stringWithFormat:@"MW Version=%s", s ? s : "(NULL)"]);
        } else {
            PrivLog(@"dlsym phLibNfc_Mgt_GetMwVersionStr 失败");
        }
        int (*defIface)(void) = (int (*)(void))dlsym(hHal, "NFHardwareSerialGetDefaultInterfaceType");
        if (defIface) PrivLog([NSString stringWithFormat:@"默认接口类型=%d", defIface()]);
        else PrivLog(@"dlsym NFHardwareSerialGetDefaultInterfaceType 失败");
        io_service_t svc1 = IOServiceGetMatchingService(0, IOServiceMatching("com.apple.spmi.nfc"));
        io_service_t svc2 = IOServiceGetMatchingService(0, IOServiceMatching("com.apple.spmi.nfc.hammerfest"));
        PrivLog([NSString stringWithFormat:@"IOKit com.apple.spmi.nfc=%#x hammerfest=%#x",
                 svc1 ? 1 : 0, svc2 ? 1 : 0]);
        if (svc1) IOObjectRelease(svc1);
        if (svc2) IOObjectRelease(svc2);
    }
    // 6) c454/c88c(2秒超时)/c934 直调（放最后，崩了也不丢前面的数据）
    {
        void *(*helperObj)(uint64_t) = (void *(*)(uint64_t))(void *)(base + 0x1F66C);
        void *(*c454)(void *) = (void *(*)(void *))(void *)(base - 0xF718);
        void (*c88c)(void *, double) = (void (*)(void *, double))(void *)(base - 0xF2E0);
        void *(*c934)(void *) = (void *(*)(void *))(void *)(base - 0xF238);
        void *obj = helperObj(1);
        void *ctx = c454(obj);
        PrivLog([NSString stringWithFormat:@"直调复现：obj=%p ctx=%p", obj, ctx]);
        if (ctx) {
            c88c(ctx, 2.0);
            // c88c 是对 deadline 的累加而非重置，c934 入口又会 +60 秒；
            // 先回拨 61 秒使最终超时约 1 秒，避免上一轮 62 秒卡死假象。
            c88c(ctx, -61.0);
            PrivLog(@"即将 c934（约1秒超时）…");
            void *st = c934(ctx);
            uint32_t first = 0; memcpy(&first, ctx, 4);
            PrivLog([NSString stringWithFormat:@"c934=%p 调用后首字=%u", st, first]);
        }
        PrivLog(@"===== 诊断4结束 =====");
    }
}

- (void)stop {
    if (!_running) return;
    _running = NO;
    PrivLog(@"stop 请求");
    if (_driver && _fnClose) {
        uint64_t rc = _fnClose(_driver);
        PrivLog([NSString stringWithFormat:@"NFDriverClose rc=%llu", rc]);
    }
    _driver = NULL;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self status:@"已停止"];
    });
}

- (void)status:(NSString *)msg {
    PrivLog([NSString stringWithFormat:@"状态：%@", msg]);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.onStatus) self.onStatus(msg);
    });
}

@end
