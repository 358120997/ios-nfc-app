#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// 越狱环境探测：结果写入 Documents/NFC环境探测.txt，并返回摘要（无需 SSH 即可拿到设备侧信息）
@interface NFCProbe : NSObject
+ (NSString *)runProbeReturningSummary:(NSString * _Nullable * _Nullable)summaryOut;
@end

NS_ASSUME_NONNULL_END