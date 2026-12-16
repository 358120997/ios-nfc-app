#import "NFCProbe.h"
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <sys/utsname.h>
#import <UIKit/UIKit.h>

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