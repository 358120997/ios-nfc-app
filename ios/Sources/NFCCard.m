#import "NFCCard.h"

static NSString *const kCardsFileName = @"cards.plist";

@implementation NFCCard

+ (instancetype)cardWithDict:(NSDictionary *)dict {
    NFCCard *c = [[NFCCard alloc] init];
    c.uidHex = dict[@"uidHex"] ?: @"";
    c.uidRawHex = dict[@"uidRawHex"] ?: @"";
    c.name = dict[@"name"] ?: c.uidHex;
    c.techName = dict[@"techName"] ?: @"未知";
    c.typeName = dict[@"typeName"] ?: @"未知";
    c.ndefStatus = dict[@"ndefStatus"] ?: @"";
    c.rawClass = dict[@"rawClass"] ?: @"";
    c.source = dict[@"source"] ?: @"扫描";
    c.createdAt = dict[@"createdAt"] ?: @"";
    return c;
}

- (NSDictionary *)dictValue {
    return @{
        @"uidHex": self.uidHex ?: @"",
        @"uidRawHex": self.uidRawHex ?: @"",
        @"name": self.name ?: @"",
        @"techName": self.techName ?: @"",
        @"typeName": self.typeName ?: @"",
        @"ndefStatus": self.ndefStatus ?: @"",
        @"rawClass": self.rawClass ?: @"",
        @"source": self.source ?: @"",
        @"createdAt": self.createdAt ?: @"",
    };
}

- (NSString *)summaryLine {
    return [NSString stringWithFormat:@"%@ · %@ · %@", self.uidHex, self.typeName, self.createdAt];
}

@end

@implementation NFCCardStore

+ (instancetype)shared {
    static NFCCardStore *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[NFCCardStore alloc] init]; });
    return s;
}

- (NSString *)storePath {
    NSString *docs =
        [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    return [docs stringByAppendingPathComponent:kCardsFileName];
}

- (NSArray<NFCCard *> *)allCards {
    NSArray *arr = [NSArray arrayWithContentsOfFile:[self storePath]];
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *d in arr) {
        [out addObject:[NFCCard cardWithDict:d]];
    }
    return out;
}

- (void)writeCards:(NSArray<NFCCard *> *)cards {
    NSMutableArray *arr = [NSMutableArray array];
    for (NFCCard *c in cards) {
        [arr addObject:[c dictValue]];
    }
    [arr writeToFile:[self storePath] atomically:YES];
}

- (void)saveCard:(NFCCard *)card {
    NSMutableArray *all = [[self allCards] mutableCopy];
    [all filterUsingPredicate:[NSPredicate predicateWithFormat:@"uidRawHex != %@", card.uidRawHex]];
    [all addObject:card];
    [all sortUsingComparator:^NSComparisonResult(NFCCard *a, NFCCard *b) {
        return [b.createdAt compare:a.createdAt];
    }];
    [self writeCards:all];
}

- (void)removeCardWithUid:(NSString *)uidRawHex {
    NSMutableArray *all = [[self allCards] mutableCopy];
    [all filterUsingPredicate:[NSPredicate predicateWithFormat:@"uidRawHex != %@", uidRawHex]];
    [self writeCards:all];
}

@end