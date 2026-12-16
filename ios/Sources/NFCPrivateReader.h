#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// 私有栈读到的一张卡（第二阶段：绕过 CoreNFC，直连 libPN548_API 的 NFDriver* C API）
@interface NFCPrivateTag : NSObject
@property (nonatomic, copy) NSString *uidRawHex;   // 连续大写 hex，如 8042BB24
@property (nonatomic, copy) NSString *uidHex;      // 冒号分隔，如 80:42:BB:24
@property (nonatomic, assign) NSInteger technology;// 标签技术字段（诊断用）
@property (nonatomic, copy) NSString *rawDumpHex;  // 96 字节原始结构 dump（诊断用）
@property (nonatomic, copy) NSString *mifareInfo;  // GetMiFareInfo 输出 dump（诊断用）
@end

// Aemulo/TrollNFC 同款私有栈读卡器：
// NFDriverOpen -> NFDriverSetCallback -> NFDriverLoadStack，
// 监听 TagsDetected 回调解析 UID，并可 Connect + GetMiFareInfo 补全信息。
@interface NFCPrivateReader : NSObject
+ (instancetype)shared;
@property (nonatomic, assign, readonly) BOOL running;
@property (nonatomic, copy, nullable) void (^onStatus)(NSString *message); // 主队列
@property (nonatomic, copy, nullable) void (^onTag)(NFCPrivateTag *tag);   // 主队列，可能多次
- (void)start;
- (void)stop;
@end

NS_ASSUME_NONNULL_END
