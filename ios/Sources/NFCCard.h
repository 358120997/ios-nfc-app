#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// 单张门禁卡记录（对应截图中"标签收藏"的一条）
@interface NFCCard : NSObject
@property (nonatomic, copy) NSString *uidHex;      // 冒号分隔大写，如 80:42:BB:24
@property (nonatomic, copy) NSString *uidRawHex;   // 连续 hex，供模拟引擎使用
@property (nonatomic, copy) NSString *name;        // 用户自定义名称
@property (nonatomic, copy) NSString *techName;    // 技术：NFC-A / NFC-V / NFC-F
@property (nonatomic, copy) NSString *typeName;    // 类型：NFC Type 2 (ISO 14443-3A) 等
@property (nonatomic, copy) NSString *ndefStatus;  // NDEF 状态描述
@property (nonatomic, copy) NSString *rawClass;    // 运行时标签类名（诊断用）
@property (nonatomic, copy) NSString *source;      // 来源：扫描/手动
@property (nonatomic, copy) NSString *createdAt;   // 创建时间
+ (instancetype)cardWithDict:(NSDictionary *)dict;
- (NSDictionary *)dictValue;
- (NSString *)summaryLine;
@end

// 本地卡收藏库（Documents/cards.plist，Files App 可直接查看）
@interface NFCCardStore : NSObject
+ (instancetype)shared;
- (NSArray<NFCCard *> *)allCards;
- (void)saveCard:(NFCCard *)card;
- (void)removeCardWithUid:(NSString *)uidRawHex;
- (NSString *)storePath;
@end

NS_ASSUME_NONNULL_END