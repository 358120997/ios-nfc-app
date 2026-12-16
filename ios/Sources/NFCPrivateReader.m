#import "NFCPrivateReader.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <sys/stat.h>
#import <stdint.h>
#import <string.h>

// ---------------------------------------------------------------------------
// 日志：与主界面共用 nfc_session_log.txt，前缀「私有栈」便于过滤
// ---------------------------------------------------------------------------
static void PrivLog(NSString *line) {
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
// 私有栈 C 函数签名（依据 iOS 17 固件反编译 libPN548_API + TrollNFC 二进制核对）
//   NFDriverOpen(config*, okOut*)                -> driver 句柄
//   NFDriverSetCallback(driver, slot, func, ctx) -> 回调 (ctx, name, a2, a3, a4)
//   NFDriverLoadStack(driver, flags)
//   NFDriverRemoteDevConnect/Disconnect(driver, tagHandle, option)
//   NFDriverRemoteDevGetMiFareInfo(driver, tagHandle, tagInfoOut48)
// ---------------------------------------------------------------------------
typedef void *(*PFN_NFDriverOpen)(void *config, uint8_t *okOut);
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

    struct { NSString *desc; uint8_t *cfg; } variants[6] = {
        {@"V1 全零", cfgV1}, {@"V2 +24=空函数", cfgV2},
        {@"V3 设备名+flags", cfgV3}, {@"V4 +24=0x80000", cfgV4},
        {@"V5 守护进程全配置", cfgV5}, {@"V6 只给名字", cfgV6},
    };
    for (int vi = 0; vi < 6 && !_driver; vi++) {
        uint8_t ok = 0xFF;
        void *drv = fnOpen(variants[vi].cfg, &ok);
        PrivLog([NSString stringWithFormat:@"NFDriverOpen %@ -> drv=%p ok=%u",
                 variants[vi].desc, drv, ok]);
        if (drv) {
            _driver = drv;
            if (ok == 0) PrivLog(@"注意：ok=0 但句柄非空，继续尝试");
        }
    }
    if (!_driver) {
        _running = NO;
        [self status:@"NFDriverOpen 全部变体失败（详见日志）"];
        [self diagOpenFailure:fnOpen cfgV1:cfgV1];
        return;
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
        if (v > 0x100000000ULL) { // 像个指针，尝试当字符串读
            const char *s = (const char *)(uintptr_t)v;
            PrivLog([NSString stringWithFormat:@"nfc_err 指针内容=%s", s]);
        }
    }
    // 4) dump NFDriverOpen 实现前 2048 字节机器码
    if (fnOpen) {
        const uint8_t *code = (const uint8_t *)fnOpen;
        NSMutableString *hex = [NSMutableString stringWithString:@""];
        for (int i = 0; i < 12288; i += 32) {
            for (int j = 0; j < 32; j++)
                [hex appendFormat:@"%02x", code[i + j]];
            [hex appendString:@"\n"];
        }
        PrivLog([NSString stringWithFormat:@"----- NFDriverOpen 机器码 dump 12KB（每行32字节）-----\n%@", hex]);
    }
    // 3) NFDriverGetControllerInfo（硬件在位探测）
    void *pCI = dlsym(_hPN548, "NFDriverGetControllerInfo");
    if (pCI) {
        uint32_t buf[8]; memset(buf, 0, sizeof(buf));
        uint32_t (*f)(uint32_t *) = (uint32_t (*)(uint32_t *))pCI;
        uint32_t r = f(buf);
        PrivLog([NSString stringWithFormat:@"GetControllerInfo r=%u buf=%u %u %u %u %u",
                 r, buf[0], buf[1], buf[2], buf[3], buf[4]]);
    } else {
        PrivLog(@"GetControllerInfo 符号缺失");
    }
    PrivLog(@"===== 诊断结束 =====");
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
