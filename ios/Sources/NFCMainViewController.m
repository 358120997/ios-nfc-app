#import "NFCMainViewController.h"
#import "NFCTagDetailViewController.h"
#import "NFCProbe.h"
#import "NFCPrivateReader.h"
#import <CoreNFC/CoreNFC.h>

static void NFCAppendSessionLog(NSString *line) {
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"HH:mm:ss.SSS";
    NSString *stamp = [fmt stringFromDate:[NSDate date]];
    NSString *docs =
        [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *path = [docs stringByAppendingPathComponent:@"nfc_session_log.txt"];
    NSString *body = [NSString stringWithContentsOfFile:path
                                               encoding:NSUTF8StringEncoding
                                                  error:nil] ?: @"";
    NSString *next = body.length
        ? [body stringByAppendingFormat:@"\n%@ %@", stamp, line]
        : [NSString stringWithFormat:@"%@ %@", stamp, line];
    // 截断保留最近 500 行，避免诊断日志无界增长
    NSArray<NSString *> *allLines = [next componentsSeparatedByString:@"\n"];
    if (allLines.count > 500) {
        next = [[allLines subarrayWithRange:NSMakeRange(allLines.count - 500, 500)]
                componentsJoinedByString:@"\n"];
    }
    [next writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
static NSString *NFCFormatHex(NSData *data, BOOL colon) {
    if (data.length == 0) {
        return colon ? @"(空)" : @"";
    }
    const unsigned char *b = (const unsigned char *)data.bytes;
    NSMutableString *s = [NSMutableString stringWithCapacity:data.length * 3];
    for (NSUInteger i = 0; i < data.length; i++) {
        if (colon && i > 0) {
            [s appendString:@":"];
        }
        [s appendFormat:@"%02X", b[i]];
    }
    return s;
}

@interface NFCMainViewController () <NFCTagReaderSessionDelegate,
                                     UITableViewDataSource,
                                     UITableViewDelegate>
@property (nonatomic, strong) UIButton *scanButton;
@property (nonatomic, strong) UIButton *probeButton;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NFCTagReaderSession *session;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *lastDetectAt;
@property (nonatomic, copy) NSString *presentingUid;
@end

@implementation NFCMainViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"门禁卡 NFC";

    self.scanButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.scanButton setTitle:@"开始扫描" forState:UIControlStateNormal];
    self.scanButton.titleLabel.font = [UIFont boldSystemFontOfSize:18];
    self.scanButton.backgroundColor = [UIColor systemBlueColor];
    [self.scanButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.scanButton.layer.cornerRadius = 12;
    self.scanButton.layer.masksToBounds = YES;
    self.scanButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scanButton addTarget:self action:@selector(scanTapped)
              forControlEvents:UIControlEventTouchUpInside];
    UILongPressGestureRecognizer *lp =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                      action:@selector(scanLongPressed:)];
    [self.scanButton addGestureRecognizer:lp];

    self.probeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.probeButton setTitle:@"环境探测（越狱私有栈诊断）" forState:UIControlStateNormal];
    self.probeButton.titleLabel.font = [UIFont systemFontOfSize:15];
    self.probeButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.probeButton addTarget:self action:@selector(probeTapped)
              forControlEvents:UIControlEventTouchUpInside];

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.text = @"将门禁卡贴近手机背面顶部（摄像头附近）";
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.numberOfLines = 2;
    self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero
                                                  style:UITableViewStyleInsetGrouped];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.tableView registerClass:[UITableViewCell class]
            forCellReuseIdentifier:@"cell"];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        self.scanButton, self.statusLabel, self.probeButton, self.tableView]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-8],
        [stack.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:12],
        [stack.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-12],
        [self.scanButton.heightAnchor constraintEqualToConstant:52],
        [self.tableView.heightAnchor constraintGreaterThanOrEqualToConstant:180],
    ]];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

#pragma mark - 扫描

// 第二阶段主路径：Aemulo/TrollNFC 同款私有栈读卡（不依赖 CoreNFC 会话弹窗）
- (void)scanTapped {
    NFCPrivateReader *reader = [NFCPrivateReader shared];
    if (reader.running) {
        [reader stop];
        [self.scanButton setTitle:@"开始扫描" forState:UIControlStateNormal];
        self.statusLabel.text = @"未开始";
        NFCAppendSessionLog(@"私有栈已停止（按钮）");
        return;
    }
    __weak typeof(self) weakSelf = self;
    reader.onStatus = ^(NSString *msg) {
        weakSelf.statusLabel.text = msg;
    };
    reader.onTag = ^(NFCPrivateTag *tag) {
        [weakSelf privateTagDetected:tag];
    };
    [reader start];
    [self.scanButton setTitle:@"停止扫描" forState:UIControlStateNormal];
    self.statusLabel.text = @"私有栈启动中……";
    NFCAppendSessionLog(@"开始扫描（私有栈路径）");
}

// 长按扫描按钮：回退到 CoreNFC 会话模式（诊断用）
- (void)scanLongPressed:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan) {
        NFCAppendSessionLog(@"长按扫描按钮：切换 CoreNFC 会话模式");
        [self scanTappedCoreNFC];
    }
}

// 私有栈读到卡：节流 + 组卡 + 进详情（与 CoreNFC 路径同体验）
- (void)privateTagDetected:(NFCPrivateTag *)tag {
    NSDate *now = [NSDate date];
    NSDate *last = self.lastDetectAt[tag.uidRawHex];
    if (last && [now timeIntervalSinceDate:last] < 2.0) {
        NFCAppendSessionLog([NSString stringWithFormat:@"私有栈节流重复 uid=%@", tag.uidHex]);
        return;
    }
    self.lastDetectAt[tag.uidRawHex] = now;
    NFCAppendSessionLog([NSString stringWithFormat:@"私有栈读到卡 uid=%@ tech=%ld mifare=%@",
                         tag.uidHex, (long)tag.technology, tag.mifareInfo ?: @"(未补全)"]);

    NFCCard *card = [[NFCCard alloc] init];
    card.uidRawHex = tag.uidRawHex;
    card.uidHex = tag.uidHex;
    card.name = tag.uidHex;
    card.techName = @"NFC-A（13.56MHz）";
    card.typeName = @"私有栈读取（CoreNFC 旁路）";
    card.ndefStatus = @"第二阶段仅读 UID";
    card.rawClass = @"NFCPrivateTag";
    card.source = @"扫描（私有栈）";
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"yyyy-MM-dd HH:mm";
    card.createdAt = [fmt stringFromDate:[NSDate date]];

    self.statusLabel.text = [NSString stringWithFormat:@"读到卡：%@", tag.uidHex];
    [self pushCardDetail:card];
}

// 推送到详情页（含已收藏判断）
- (void)pushCardDetail:(NFCCard *)card {
    if (self.presentingUid && [self.presentingUid isEqualToString:card.uidRawHex]) {
        return;
    }
    self.presentingUid = card.uidRawHex;
    NFCTagDetailViewController *detail = [[NFCTagDetailViewController alloc] init];
    detail.card = card;
    for (NFCCard *c in [[NFCCardStore shared] allCards]) {
        if ([c.uidRawHex isEqualToString:card.uidRawHex]) {
            detail.alreadySaved = YES;
            break;
        }
    }
    [self.navigationController pushViewController:detail animated:YES];
}

- (void)scanTappedCoreNFC {
    if (self.session) {
        [self.session invalidateSession];
        self.session = nil;
        [self.scanButton setTitle:@"开始扫描" forState:UIControlStateNormal];
        self.statusLabel.text = @"未开始";
        return;
    }
    // 原始标签会话：可发现 MIFARE / ISO7816 / 15693 裸卡（含无 NDEF 的 Type 2 门禁卡）
    NFCPollingOption poll = (NFCPollingISO14443 | NFCPollingISO15693 | NFCPollingISO18092);
    NFCTagReaderSession *session =
        [[NFCTagReaderSession alloc] initWithPollingOption:poll
                                                  delegate:self
                                                     queue:dispatch_get_main_queue()];
    self.session = session;
    [session beginSession];
    NFCAppendSessionLog([NSString stringWithFormat:@"beginSession delegate=%p", (void *)self]);
    [self.scanButton setTitle:@"停止扫描" forState:UIControlStateNormal];
    self.statusLabel.text = @"扫描中……请贴近门禁卡";
}

- (void)tagReaderSessionDidBecomeActive:(NFCTagReaderSession *)session {
    NFCAppendSessionLog(@"didBecomeActive");
    self.statusLabel.text = @"扫描中……请贴近门禁卡";
}

- (void)tagReaderSession:(NFCTagReaderSession *)session
           didDetectTags:(NSArray<__kindof id<NFCTag>> *)tags {
    NFCAppendSessionLog([NSString stringWithFormat:@"didDetectTags count=%lu", (unsigned long)tags.count]);
    self.statusLabel.text = [NSString stringWithFormat:@"检测到 %lu 张标签，正在解析……",
                             (unsigned long)tags.count];
    for (id<NFCTag> tag in tags) {
        // 节流：同一张卡 2 秒内重复进场景视为同一次检出
        NSString *uidKey = [self logTagDiagnostic:tag];
        NSDate *now = [NSDate date];
        NSDate *last = uidKey.length ? self.lastDetectAt[uidKey] : nil;
        if (last && [now timeIntervalSinceDate:last] < 2.0) {
            NFCAppendSessionLog([NSString stringWithFormat:@"throttled duplicate uid=%@", uidKey]);
            continue;
        }
        if (uidKey.length) {
            self.lastDetectAt[uidKey] = now;
        }
        [self cardFromTag:tag completion:^(NFCCard *card) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.presentingUid && [self.presentingUid isEqualToString:card.uidRawHex]) {
                    return;
                }
                self.presentingUid = card.uidRawHex;
                NFCTagDetailViewController *detail = [[NFCTagDetailViewController alloc] init];
                detail.card = card;
                for (NFCCard *c in [[NFCCardStore shared] allCards]) {
                    if ([c.uidRawHex isEqualToString:card.uidRawHex]) {
                        detail.alreadySaved = YES;
                        break;
                    }
                }
                [self.navigationController pushViewController:detail animated:YES];
                // 1 秒后恢复轮询，便于连续扫下一张卡
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    [self.session restartPolling];
                });
            });
        }];
    }
}

- (void)tagReaderSession:(NFCTagReaderSession *)session
   didInvalidateWithError:(NSError *)error {
    NFCAppendSessionLog([NSString stringWithFormat:@"didInvalidate error=%@ code=%ld %@",
                         error.domain, (long)error.code, error.localizedDescription ?: @"nil"]);
    dispatch_async(dispatch_get_main_queue(), ^{
        self.session = nil;
        self.presentingUid = nil;
        [self.scanButton setTitle:@"开始扫描" forState:UIControlStateNormal];
        self.statusLabel.text = error
            ? [NSString stringWithFormat:@"会话结束：%@", error.localizedDescription ?: @""]
            : @"未开始";
    });
}

#pragma mark - 标签诊断日志

- (NSMutableDictionary<NSString *, NSDate *> *)lastDetectAt {
    if (!_lastDetectAt) {
        _lastDetectAt = [NSMutableDictionary dictionary];
    }
    return _lastDetectAt;
}

- (nullable NSString *)logTagDiagnostic:(id<NFCTag>)tag {
    NSString *cls = NSStringFromClass([tag class]);
    NSString *uid = nil;
    NSString *extra = @"";
    if ([tag respondsToSelector:@selector(asNFCMiFareTag)]) {
        id<NFCMiFareTag> mf = [tag asNFCMiFareTag];
        if (mf) {
            uid = NFCFormatHex(mf.identifier, YES);
            extra = [NSString stringWithFormat:@" family=%ld", (long)mf.mifareFamily];
        }
    }
    if (!uid && [tag respondsToSelector:@selector(asNFCISO7816Tag)]) {
        id<NFCISO7816Tag> iso = [tag asNFCISO7816Tag];
        if (iso) {
            uid = NFCFormatHex(iso.identifier, YES);
        }
    }
    if (!uid && [tag respondsToSelector:@selector(asNFCISO15693Tag)]) {
        id<NFCISO15693Tag> iso15 = [tag asNFCISO15693Tag];
        if (iso15) {
            uid = NFCFormatHex(iso15.identifier, YES);
        }
    }
    NFCAppendSessionLog([NSString stringWithFormat:@"detectTag class=%@ type=%ld uid=%@%@",
                         cls, (long)tag.type, uid ?: @"(nil)", extra]);
    return uid;
}

#pragma mark - 标签解析（公开 API：UID / 技术 / 类型）

- (void)cardFromTag:(id<NFCTag>)t completion:(void (^)(NFCCard *))done {
    NSString *rawClass = NSStringFromClass([t class]);
    NSString *tech = @"NFC-A（13.56MHz）";
    switch (t.type) {
        case NFCTagTypeISO15693: tech = @"NFC-V（ISO 15693）"; break;
        case NFCTagTypeFeliCa: tech = @"NFC-F（FeliCa）"; break;
        case NFCTagTypeISO7816Compatible: tech = @"NFC-A（ISO-DEP/7816）"; break;
        case NFCTagTypeMiFare: tech = @"NFC-A（MIFARE）"; break;
        default: break;
    }
    NSData *uid = nil;
    NSString *typeName = @"未知";
    if ([t respondsToSelector:@selector(asNFCMiFareTag)]) {
        id<NFCMiFareTag> mf = [t asNFCMiFareTag];
        if (mf) {
            uid = mf.identifier;
            switch (mf.mifareFamily) {
                case NFCMiFareUltralight:
                    typeName = @"NFC Type 2（ISO 14443-3A）";
                    break;
                case NFCMiFarePlus:
                    typeName = @"MIFARE Plus（Type 4A）";
                    break;
                case NFCMiFareDESFire:
                    typeName = @"MIFARE DESFire（Type 4A）";
                    break;
                case NFCMiFareUnknown:
                default:
                    typeName = @"MIFARE 家族未知（NDEF 不支持时疑似 Classic）";
                    break;
            }
        }
    }
    if (!uid && [t respondsToSelector:@selector(asNFCISO7816Tag)]) {
        id<NFCISO7816Tag> iso = [t asNFCISO7816Tag];
        if (iso) {
            uid = iso.identifier;
            typeName = @"NDEF Type 4 / ISO-DEP";
        }
    }
    void (^makeCard)(NFCNDEFStatus, NSUInteger, NSError *) = ^(NFCNDEFStatus status,
                                                    NSUInteger capacity,
                                                    NSError *error) {
        NFCCard *card = [[NFCCard alloc] init];
        card.uidRawHex = NFCFormatHex(uid, NO);
        card.uidHex = NFCFormatHex(uid, YES);
        card.rawClass = rawClass;
        card.techName = tech;
        card.typeName = typeName;
        switch (status) {
            case NFCNDEFStatusReadWrite:
                card.ndefStatus = [NSString stringWithFormat:@"可读写（%lu 字节）",
                                   (unsigned long)capacity];
                break;
            case NFCNDEFStatusReadOnly:
                card.ndefStatus = [NSString stringWithFormat:@"只读（%lu 字节）",
                                   (unsigned long)capacity];
                break;
            case NFCNDEFStatusNotSupported:
                card.ndefStatus = @"不支持 NDEF（典型如 MIFARE Classic 门禁卡）";
                break;
            default:
                card.ndefStatus = @"未知";
                break;
        }
        card.source = @"扫描";
        NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"yyyy-MM-dd HH:mm";
        card.createdAt = [fmt stringFromDate:[NSDate date]];
        card.name = card.uidHex;
        done(card);
    };
    if ([t respondsToSelector:@selector(queryNDEFStatusWithCompletionHandler:)]) {
        [(id<NFCNDEFTag>)t queryNDEFStatusWithCompletionHandler:makeCard];
    } else {
        makeCard(NFCNDEFStatusNotSupported, 0, nil);
    }
}

#pragma mark - 环境探测

- (void)probeTapped {
    self.statusLabel.text = @"探测中……";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *summary = nil;
        [NFCProbe runProbeReturningSummary:&summary];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.statusLabel.text = @"探测完成，报告已存 Files App";
            UIAlertController *alert =
                [UIAlertController alertControllerWithTitle:@"环境探测结果"
                                                    message:summary
                                             preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好"
                                                     style:UIAlertActionStyleDefault
                                                   handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
        });
    });
}

#pragma mark - TableView

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    return [[NFCCardStore shared] allCards].count;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv {
    return 1;
}

- (UITableViewCell *)tableView:(UITableView *)tv
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"cell"
                                                     forIndexPath:indexPath];
    NSArray<NFCCard *> *cards = [[NFCCardStore shared] allCards];
    NFCCard *card = cards[indexPath.row];
    cell.textLabel.text = card.name.length ? card.name : card.uidHex;
    cell.detailTextLabel.text = [card summaryLine];
    return cell;
}

- (void)tableView:(UITableView *)tv
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tv deselectRowAtIndexPath:indexPath animated:YES];
    NSArray<NFCCard *> *cards = [[NFCCardStore shared] allCards];
    if (indexPath.row >= (NSInteger)cards.count) {
        return;
    }
    NFCTagDetailViewController *detail = [[NFCTagDetailViewController alloc] init];
    detail.card = cards[indexPath.row];
    detail.alreadySaved = YES;
    self.presentingUid = detail.card.uidRawHex;
    [self.navigationController pushViewController:detail animated:YES];
}

- (nullable NSString *)tableView:(UITableView *)tv
 titleForHeaderInSection:(NSInteger)section {
    return @"收藏的卡（点按查看详情，扫描新卡后自动进入详情）";
}

@end