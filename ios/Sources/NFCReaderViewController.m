#import "NFCReaderViewController.h"
#import <CoreNFC/CoreNFC.h>
#import <objc/message.h>

static NSString *NFCHexString(NSData *data) {
    if (data.length == 0) {
        return @"(empty)";
    }
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSMutableString *hex = [NSMutableString stringWithCapacity:data.length * 3];
    for (NSUInteger i = 0; i < data.length; i++) {
        if (i > 0) {
            [hex appendString:@" "];
        }
        [hex appendFormat:@"%02X", bytes[i]];
    }
    return hex;
}

@interface NFCReaderViewController () <NFCNDEFReaderSessionDelegate>

@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) UIButton *scanButton;
@property (nonatomic, strong) NFCNDEFReaderSession *session;

@end

@implementation NFCReaderViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = @"门禁卡 NFC 诊断 (MVP)";
    titleLabel.font = [UIFont boldSystemFontOfSize:20];
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.text = @"未开始";
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;

    self.scanButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.scanButton setTitle:@"开始扫描" forState:UIControlStateNormal];
    [self.scanButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.scanButton.backgroundColor = [UIColor systemBlueColor];
    self.scanButton.layer.cornerRadius = 12;
    self.scanButton.layer.masksToBounds = YES;
    self.scanButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scanButton addTarget:self action:@selector(scanTapped)
              forControlEvents:UIControlEventTouchUpInside];

    self.logView = [[UITextView alloc] init];
    self.logView.editable = NO;
    self.logView.font = [UIFont systemFontOfSize:12];
    self.logView.layer.cornerRadius = 10;
    self.logView.layer.masksToBounds = YES;
    self.logView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    self.logView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.logView setContentHuggingPriority:250
                                    forAxis:UILayoutConstraintAxisVertical];

    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[titleLabel, self.statusLabel,
                                   self.logView, self.scanButton]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.distribution = UIStackViewDistributionFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor
                                       constant:16],
        [stack.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor
                                           constant:-16],
        [stack.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor
                                            constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor
                                             constant:-16],
        [self.scanButton.heightAnchor constraintEqualToConstant:56],
    ]];
}

- (void)logLine:(NSString *)line {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.logView.text.length > 0) {
            self.logView.text = [self.logView.text stringByAppendingFormat:@"\n%@", line];
        } else {
            self.logView.text = line;
        }
        NSRange range = NSMakeRange(self.logView.text.length, 1);
        [self.logView scrollRangeToVisible:range];
    });
}

- (void)scanTapped {
    if (self.session) {
        [self.session invalidateSession];
        self.session = nil;
        [self.scanButton setTitle:@"开始扫描" forState:UIControlStateNormal];
        self.statusLabel.text = @"未开始";
        [self logLine:@"— 已手动停止"];
        return;
    }

    NFCNDEFReaderSession *session =
        [[NFCNDEFReaderSession alloc] initWithDelegate:self
                                                 queue:nil
                                invalidateAfterFirstRead:NO];
    if (!session) {
        [self logLine:@"✗ NFCNDEFReaderSession 创建失败（设备可能无 NFC 控制器）"];
        return;
    }
    self.session = session;
    [self.scanButton setTitle:@"停止扫描" forState:UIControlStateNormal];
    self.statusLabel.text = @"扫描中…";
    [self logLine:[NSString stringWithFormat:@"开始扫描（iOS %@）",
                   [UIDevice currentDevice].systemVersion]];
    [self logLine:@"请把门禁卡贴近 iPhone 背部顶部（摄像头附近）。"];
    [session beginPolling];
}

#pragma mark - NFCNDEFReaderSessionDelegate

- (void)readerSessionDidBecomeActive:(NFCNDEFReaderSession *)session {
    [self logLine:@"· 会话已激活，轮询中…"];
}

- (void)readerSession:(NFCNDEFReaderSession *)session
        didDetectTags:(NSArray<NFCNDEFTag *> *)tags {
    [self logLine:[NSString stringWithFormat:@"检测到 %lu 个标签：",
                   (unsigned long)tags.count]];
    for (NFCNDEFTag *tag in tags) {
        [self diagnoseTag:tag];
    }
}

- (void)readerSession:(NFCNDEFReaderSession *)session
       didDetectNDEFs:(NSArray<NFCNDEFMessage *> *)messages {
    [self logLine:[NSString stringWithFormat:@"检测到 %lu 条 NDEF 消息：",
                   (unsigned long)messages.count]];
    for (NFCNDEFMessage *message in messages) {
        [self logMessage:message];
    }
}

- (void)readerSession:(NFCNDEFReaderSession *)session
didInvalidateWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (error) {
            [self logLine:[NSString stringWithFormat:@"会话结束：%@ (%ld) %@",
                           error.domain, (long)error.code,
                           error.localizedDescription]];
        } else {
            [self logLine:@"会话结束。"];
        }
        self.session = nil;
        [self.scanButton setTitle:@"开始扫描" forState:UIControlStateNormal];
        self.statusLabel.text = @"未开始";
    });
}

#pragma mark - 标签诊断

- (void)diagnoseTag:(NFCNDEFTag *)tag {
    [self logLine:[NSString stringWithFormat:@"◆ 标签类名: %@",
                   NSStringFromClass([tag class])]];

    id t = tag;
    NSData *uid = nil;
    for (NSString *selName in @[@"identifier", @"_identifier", @"uid",
                                @"_uid", @"_tagIdentifier"]) {
        SEL sel = NSSelectorFromString(selName);
        if ([t respondsToSelector:sel]) {
            @try {
                id v = ((id (*)(id, SEL))objc_msgSend)(t, sel);
                if ([v isKindOfClass:[NSData class]]) {
                    uid = v;
                    break;
                }
            } @catch (__unused NSException *e) {
            }
        }
    }
    if (!uid) {
        for (NSString *key in @[@"identifier", @"_identifier", @"uid", @"_uid"]) {
            @try {
                id v = [t valueForKey:key];
                if ([v isKindOfClass:[NSData class]]) {
                    uid = v;
                    break;
                }
            } @catch (__unused NSException *e) {
            }
        }
    }
    if (uid) {
        [self logLine:[NSString stringWithFormat:@"   UID（%lu 字节）: %@",
                       (unsigned long)uid.length, NFCHexString(uid)]];
    } else {
        [self logLine:@"   UID: 未取到（公开 API 不暴露 MIFARE UID；"
                       @"越狱侧可用私有 API 补齐）"];
    }

    [tag queryNDEFStatusWithCompletionHandler:^(NFCNDEFStatus status,
                                                NSUInteger capacity,
                                                NSError *error) {
        NSString *line;
        switch (status) {
            case NFCNDEFStatusNotSupported:
                line = @"   NDEF: 不支持（非 NDEF 标签——典型如 MIFARE Classic 门禁卡）";
                break;
            case NFCNDEFStatusReadOnly:
                line = [NSString stringWithFormat:@"   NDEF: 只读（容量 %lu 字节）",
                        (unsigned long)capacity];
                break;
            case NFCNDEFStatusReadWrite:
                line = [NSString stringWithFormat:@"   NDEF: 可读写（容量 %lu 字节）",
                        (unsigned long)capacity];
                break;
            default:
                line = [NSString stringWithFormat:@"   NDEF: 未知状态 %ld", (long)status];
                break;
        }
        [self logLine:line];
        if (error) {
            [self logLine:[NSString stringWithFormat:@"   NDEF 错误: %@",
                           error.localizedDescription]];
        }
        if (status == NFCNDEFStatusReadWrite) {
            [tag readNDEFWithCompletionHandler:^(NFCNDEFReaderReading reading,
                                                 NFCNDEFMessage *message,
                                                 NSError *readError) {
                [self logLine:[NSString
                    stringWithFormat:@"   readNDEF: reading=%ld, records=%lu, err=%@",
                               (long)reading,
                               (unsigned long)message.records.count,
                               readError.localizedDescription ?: @"无"]];
                if (message) {
                    [self logMessage:message];
                }
            }];
        }
    }];
}

- (void)logMessage:(NFCNDEFMessage *)message {
    NSArray<NFCNDEFPayload *> *records = message.records;
    [self logLine:[NSString stringWithFormat:@"   NDEF records: %lu",
                   (unsigned long)records.count]];
    for (NFCNDEFPayload *record in records) {
        [self logLine:[NSString stringWithFormat:@"     • TNF=%ld type=%@ id=%@ payload=%@",
                       (long)record.typeNameFormat,
                       NFCHexString(record.type),
                       NFCHexString(record.identifier),
                       NFCHexString(record.payload)]];
    }
}

@end