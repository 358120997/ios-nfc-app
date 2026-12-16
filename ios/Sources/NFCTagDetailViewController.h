#import <UIKit/UIKit.h>
#import "NFCCard.h"

NS_ASSUME_NONNULL_BEGIN

// 标签详情（对应截图"标签详情"页）：字段展示 + 收藏 / 模拟 / 删除
@interface NFCTagDetailViewController : UIViewController
@property (nonatomic, strong) NFCCard *card;          // 传入的卡草稿
@property (nonatomic, assign) BOOL alreadySaved;      // 是否已在收藏库中
@end

NS_ASSUME_NONNULL_END