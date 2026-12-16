#import "NFCProbe.h"
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <sys/utsname.h>
#import <UIKit/UIKit.h>
#include <sys/types.h>
// iOS SDK 无 <sys/codesign.h>，直接声明 libSystem 导出的 csops
#ifndef CS_OPS_STATUS
#define CS_OPS_STATUS 0
#endif
extern int csops(pid_t pid, unsigned int cmds, void *useraddr, size_t usersize);
#import <unistd.h>

static BOOL fileExists(NSString *p) {
    return [[NSFileManager defaultManager] fileExistsAtPath:p];
}

static NSArray<NSString *> *listDir(NSString *p) {
    NSArray *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:p error:nil];
    return items ?: @[];
}

@implementation NFCProbe

+ (NSString *)runProbeReturningSummary:(NSString * _Nullable * _Nullable)summaryOut {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    void (^add)(NSString *) = ^(NSString *s) { [lines addObject:s]; };

    add(@"== 设备 ==");
    add([NSString stringWithFormat:@"系统: iOS %@ (%@)",
         [UIDevice currentDevice].systemVersion, [UIDevice currentDevice].model]);
    struct utsname u;
    uname(&u);
    add([NSString stringWithFormat:@"机器: %s / %s", u.machine, u.release]);

    add(@"== 越狱环境（RootHide / Dopamine 线索）==");
    for (NSString *p in @[@"/var/jb", @"/var/jb/usr/bin", @"/var/jb/Library",
                          @"/var/jb/Library/LaunchDaemons",
                          @"/var/jb/Library/MobileSubstrate/DynamicLibraries",
                          @"/var/jb/usr/libexec"]) {
        add([NSString stringWithFormat:@"%@ -> %@", p, fileExists(p) ? @"存在" : @"不存在"]);
    }
    NSArray<NSString *> *launchDaemons = listDir(@"/var/jb/Library/LaunchDaemons");
    add([NSString stringWithFormat:@"LaunchDaemons: %@",
         [launchDaemons componentsJoinedByString:@", "]]);
    NSArray<NSString *> *tweaks = listDir(@"/var/jb/Library/MobileSubstrate/DynamicLibraries");
    add([NSString stringWithFormat:@"越狱插件(DynamicLibraries): %@",
         [tweaks componentsJoinedByString:@", "]]);

    add(@"== NFC 相关镜像（dyld）==");
    int count = _dyld_image_count();
    for (int i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        NSString *s = [NSString stringWithUTF8String:name];
        if ([s rangeOfString:@"NFC" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            add([s substringFromIndex:[s hasPrefix:@"/"] ? 1 : 0]);
        }
    }

    add(@"== 运行时 NFC / 模拟相关类（objc runtime）==");
    unsigned int n = 0;
    Class *classes = objc_copyClassList(&n);
    NSMutableArray<NSString *> *hits = [NSMutableArray array];
    for (unsigned int i = 0; i < n; i++) {
        NSString *cn = [NSString stringWithUTF8String:class_getName(classes[i])];
        if ([cn hasPrefix:@"NFC"] || [cn containsString:@"Emul"]) {
            [hits addObject:cn];
        }
    }
    free(classes);
    [hits sortUsingSelector:@selector(compare:)];
    NSUInteger cap = MIN(hits.count, (NSUInteger)60);
    for (NSUInteger i = 0; i < cap; i++) {
        add([NSString stringWithFormat:@"  %@", hits[i]]);
    }
    add([NSString stringWithFormat:@"（命中 %lu 个，最多显示 60）", (unsigned long)hits.count]);

    add(@"== NFD 私有栈：dlopen 与类结构 ==");
    for (NSString *lib in @[@"libNFC_Comet.dylib", @"libnfshared.dylib", @"libPN548_API.dylib"]) {
        void *h = dlopen(lib.UTF8String, RTLD_NOW | RTLD_GLOBAL);
        add([NSString stringWithFormat:@"dlopen %@ -> %@", lib, h ? @"OK" : @"FAIL"]);
    }
    for (NSString *cn in @[@"NFDTagEmulator", @"NFDTagEmulatorSession", @"NFDStateMachine",
                           @"NFDBridge", @"NdefTagEmulator", @"NdefTagEmulatorSession",
                           @"TagEmulatorCore",
                           @"NFHostEmulationSessionCallbacks",
                           @"NFSecureElementAndHostCardEmulationSession",
                           @"NFContactlessSession", @"NFContactlessSessionCallbacks",
                           @"NFContactlessSessionInterface", @"NFContactlessPaymentSession",
                           @"NFCHardwareManager", @"NFCHardwareManagerInterface",
                           @"NFCHardwareManagerCallbacks", @"NFConnectionHandoverController"]) {
        Class cls = objc_getClass(cn.UTF8String);
        if (!cls) {
            add([NSString stringWithFormat:@"class %@ -> 缺失", cn]);
            continue;
        }
        add([NSString stringWithFormat:@"class %@ : %@", cn, NSStringFromClass([cls superclass])]);
        unsigned int n1 = 0;
        Method *m1 = class_copyMethodList(cls, &n1);
        for (unsigned int i = 0; i < n1; i++) {
            const char *enc = method_getTypeEncoding(m1[i]);
            add([NSString stringWithFormat:@"  -[%@ %@] %s", cn,
                 NSStringFromSelector(method_getName(m1[i])), enc ? enc : "?"]);

        }
        free(m1);
        unsigned int n2 = 0;
        Method *m2 = class_copyMethodList(object_getClass(cls), &n2);
        for (unsigned int i = 0; i < n2; i++) {
            const char *enc = method_getTypeEncoding(m2[i]);
            add([NSString stringWithFormat:@"  +[%@ %@] %s", cn,
                 NSStringFromSelector(method_getName(m2[i])), enc ? enc : "?"]);

        }
        free(m2);
    }
    add(@"== NFDriver C 符号 ==");
    for (NSString *sym in @[@"NFDriverOpen", @"NFDriverClose", @"NFDriverLoadStack",
                            @"NFDriverSetCardEmulationParams", @"NFDataCreateWithHexString",
                            @"NFDataRelease", @"NFDriverHostCardReaderDetected",
                            @"NFDriverFieldChanged"]) {
        add([NSString stringWithFormat:@"dlsym %@ -> %@", sym,
             dlsym(RTLD_DEFAULT, sym.UTF8String) ? @"OK" : @"缺失"]);
    }
    add(@"== 运行时 entitlement 自检（SecTask 动态符号）==");
    // iOS SDK 未公开 SecTask 头文件（SecTask.h 仅 macOS 有），用 dlopen+dlsym 动态取符号
    void *secH = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW);
    add([NSString stringWithFormat:@"dlopen Security.framework -> %@", secH ? @"OK" : @"FAIL"]);
    typedef const struct __OSecTask *OSecTaskRef;
    typedef OSecTaskRef (*SecTaskCreateFromSelfFn)(CFAllocatorRef);
    typedef CFTypeRef (*SecTaskCopyValueForEntitlementFn)(OSecTaskRef, CFStringRef, CFErrorRef *);
    SecTaskCreateFromSelfFn fnTaskCreate = secH ? (SecTaskCreateFromSelfFn)dlsym(secH, "SecTaskCreateFromSelf") : NULL;
    SecTaskCopyValueForEntitlementFn fnTaskCopy = secH ? (SecTaskCopyValueForEntitlementFn)dlsym(secH, "SecTaskCopyValueForEntitlement") : NULL;
    add([NSString stringWithFormat:@"dlsym SecTaskCreateFromSelf -> %@", fnTaskCreate ? @"OK" : @"缺失"]);
    add([NSString stringWithFormat:@"dlsym SecTaskCopyValueForEntitlement -> %@", fnTaskCopy ? @"OK" : @"缺失"]);
    OSecTaskRef task = (fnTaskCreate && fnTaskCopy) ? fnTaskCreate(NULL) : NULL;
    add([NSString stringWithFormat:@"SecTaskCreateFromSelf(NULL) -> %@", task ? @"OK" : @"NULL"]);
    if (task) {
        NSArray<NSString *> *keys = @[
            @"com.apple.developer.nfc.readersession.formats",
            @"application-identifier",
            @"com.apple.nfcd.event.notification",
            @"com.apple.nfcd.xpc.homed.uaevents",
            @"jb.pmap_cs.custom_trust",
            @"platform-application",
            @"get-task-allow",
        ];
        for (NSString *k in keys) {
            CFErrorRef cerr = NULL;
            CFTypeRef v = fnTaskCopy(task, (__bridge CFStringRef)k, &cerr);
            NSString *desc = @"(缺失)";
            if (v) {
                if (CFGetTypeID(v) == CFBooleanGetTypeID()) {
                    desc = CFBooleanGetValue((CFBooleanRef)v) ? @"true" : @"false";
                } else if (CFGetTypeID(v) == CFStringGetTypeID()) {
                    desc = [NSString stringWithFormat:@"string: %@", (__bridge NSString *)v];
                } else if (CFGetTypeID(v) == CFArrayGetTypeID()) {
                    CFArrayRef arr = (CFArrayRef)v;
                    NSMutableArray<NSString *> *parts = [NSMutableArray array];
                    for (CFIndex i = 0; i < CFArrayGetCount(arr); i++) {
                        CFTypeRef item = CFArrayGetValueAtIndex(arr, i);
                        if (CFGetTypeID(item) == CFStringGetTypeID()) {
                            [parts addObject:(__bridge NSString *)item];
                        } else {
                            [parts addObject:(__bridge_transfer NSString *)CFCopyDescription(item)];
                        }
                    }
                    desc = [NSString stringWithFormat:@"array: [%@]", [parts componentsJoinedByString:@", "]];
                } else {
                    desc = [NSString stringWithFormat:@"other: %@", (__bridge_transfer NSString *)CFCopyDescription(v)];
                }
                CFRelease(v);
            }
            add([NSString stringWithFormat:@"%@ = %@", k, desc]);
        }
    }
    uint32_t csFlags = 0;
    int csRc = csops(getpid(), CS_OPS_STATUS, &csFlags, sizeof(csFlags));
    add([NSString stringWithFormat:@"csops(CS_OPS_STATUS) rc=%d flags=0x%x", csRc, csFlags]);

    add(@"== 主可执行文件与内嵌 entitlements 片段 ==");
    NSString *exePath = [NSBundle mainBundle].executablePath;
    add([NSString stringWithFormat:@"路径: %@", exePath]);
    NSData *exeData = [NSData dataWithContentsOfFile:exePath];
    add([NSString stringWithFormat:@"大小: %lu 字节", (unsigned long)exeData.length]);
    if (exeData.length > 0) {
        const unsigned char *b = exeData.bytes;
        NSUInteger n = exeData.length;
        const char needle[] = "<!DOCTYPE plist";
        NSUInteger nlen = sizeof(needle) - 1;
        NSUInteger found = NSNotFound;
        for (NSUInteger i = 0; i + nlen <= n; i++) {
            if (memcmp(b + i, needle, nlen) == 0) { found = i; break; }
        }
        if (found != NSNotFound) {
            NSString *tailStr = [[NSString alloc] initWithBytes:b + found length:n - found
                                                       encoding:NSUTF8StringEncoding];
            if (tailStr) {
                NSRange close = [tailStr rangeOfString:@"</plist>"];
                NSUInteger len = (close.location != NSNotFound)
                    ? close.location + close.length
                    : MIN(tailStr.length, (NSUInteger)800);
                add([NSString stringWithFormat:@"内嵌 plist 片段（%lu 字符）: %@",
                     (unsigned long)len, [tailStr substringToIndex:len]]);
            } else {
                add(@"内嵌 plist 片段: UTF-8 解码失败");
            }
        } else {
            add(@"内嵌 plist 片段: 二进制中未找到 <!DOCTYPE plist");
        }
    }

    add(@"== 沙盒自检（容器外路径可见性）==");
    for (NSString *p in @[@"/usr/lib", @"/var/mobile/Library/Preferences",
                          @"/var/mobile/Containers/Shared", @"/Library/Preferences",
                          @"/dev/spmi.nfc", @"/private/var/containers/Bundle/Application",
                          @"/var/jb"]) {
        BOOL isDir = NO;
        BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:p isDirectory:&isDir];
        add([NSString stringWithFormat:@"%@ -> %@", p,
             exists ? (isDir ? @"可见(目录)" : @"可见(文件)") : @"不可见/不存在"]);
    }

    add(@"== 候选 NFC 守护进程 ==");
    for (NSString *d in @[@"nfcassertiond", @"nknd", @"nfcd", @"nfc"]) {
        for (NSString *base in @[@"/usr/libexec", @"/var/jb/usr/libexec"]) {
            NSString *p = [base stringByAppendingPathComponent:d];
            if (fileExists(p)) {
                add([NSString stringWithFormat:@"存在: %@", p]);
            }
        }
    }

    NSString *docs =
        [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *outPath = [docs stringByAppendingPathComponent:@"NFC环境探测.txt"];
    NSString *body = [lines componentsJoinedByString:@"\n"];
    [body writeToFile:outPath atomically:YES encoding:NSUTF8StringEncoding error:nil];

    NSUInteger sumCap = MIN(lines.count, (NSUInteger)30);
    if (summaryOut) {
        NSArray<NSString *> *head = [lines subarrayWithRange:NSMakeRange(0, sumCap)];
        NSString *joined = [head componentsJoinedByString:@"\n"];
        *summaryOut = [NSString stringWithFormat:@"%@\n…… 完整报告: Files App → NFCApp → %@",
                       joined, outPath.lastPathComponent];
    }
    return outPath;
}

@end