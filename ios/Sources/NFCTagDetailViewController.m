#import "NFCTagDetailViewController.h"
#import "NFCCard.h"

@interface NFCTagDetailViewController () <UITextFieldDelegate>
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UIStackView *formStack;
@property (nonatomic, strong) UITextField *nameField;
@end

@implementation NFCTagDetailViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"标签详情";

    self.scroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.scroll.translatesAutoresizingMaskIntoConstraints = NO;
    self.scroll.alwaysBounceVertical = YES;
    [self.view addSubview:self.scroll];

    self.formStack = [[UIStackView alloc] init];
    self.formStack.axis = UILayoutConstraintAxisVertical;
    self.formStack.spacing = 14;
    self.formStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scroll addSubview:self.formStack];

    [self addRowTitle:@"基本信息"];
    [self addRow:@"标识符" value:self.card.uidHex monospace:YES];
    self.nameField = [self addRowField:@"名称" placeholder:self.card.uidHex];
    self.nameField.text = self.card.name;
    self.nameField.delegate = self;
    [self addRow:@"来源" value:self.card.source monospace:NO];
    [self addRow:@"创建于" value:self.card.createdAt monospace:NO];

    [self addRowTitle:@"技术与类型"];
    [self addRow:@"技术" value:self.card.techName monospace:NO];
    [self addRow:@"类型" value:self.card.typeName monospace:NO];
    [self addRow:@"NDEF" value:self.card.ndefStatus monospace:NO];
    [self addRow:@"原始类名" value:self.card.rawClass monospace:YES];
    [self addRow:@"UID（连续）" value:self.card.uidRawHex monospace:YES];

    [NSLayoutConstraint activateConstraints:@[
        [self.scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.scroll.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [self.scroll.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        [self.formStack.topAnchor constraintEqualToAnchor:self.scroll.contentLayoutGuide.topAnchor constant:16],
        [self.formStack.bottomAnchor constraintEqualToAnchor:self.scroll.contentLayoutGuide.bottomAnchor constant:-16],
        [self.formStack.leadingAnchor constraintEqualToAnchor:self.scroll.frameLayoutGuide.leadingAnchor constant:20],
        [self.formStack.trailingAnchor constraintEqualToAnchor:self.scroll.frameLayoutGuide.trailingAnchor constant:-20],
    ]];

    // 底部按钮条
    UIButton *saveButton = [self makeButton:@"收藏 / 更新收藏" color:[UIColor systemBlueColor]];
    [saveButton addTarget:self action:@selector(saveTapped) forControlEvents:UIControlEventTouchUpInside];
    UIButton *emuButton = [self makeButton:@"模拟（第二阶段：NFCDaemon）" color:[UIColor systemGrayColor]];
    [emuButton addTarget:self action:@selector(emulateTapped) forControlEvents:UIControlEventTouchUpInside];
    UIButton *deleteButton = [self makeButton:@"从收藏删除" color:[UIColor systemRedColor]];
    [deleteButton addTarget:self action:@selector(deleteTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[saveButton, emuButton, deleteButton]];
    buttons.axis = UILayoutConstraintAxisVertical;
    buttons.spacing = 10;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:buttons];
    [NSLayoutConstraint activateConstraints:@[
        [buttons.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:20],
        [buttons.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-20],
        [buttons.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
        [self.scroll.bottomAnchor constraintEqualToAnchor:buttons.topAnchor constant:-12],
        [saveButton.heightAnchor constraintEqualToConstant:44],
        [emuButton.heightAnchor constraintEqualToConstant:44],
        [deleteButton.heightAnchor constraintEqualToConstant:44],
    ]];
}

- (UIButton *)makeButton:(NSString *)title color:(UIColor *)color {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.backgroundColor = color;
    b.layer.cornerRadius = 10;
    b.layer.masksToBounds = YES;
    return b;
}

- (void)addRowTitle:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.font = [UIFont boldSystemFontOfSize:16];
    l.textColor = [UIColor labelColor];
    l.translatesAutoresizingMaskIntoConstraints = NO;
    [self.formStack addArrangedSubview:l];
}

- (UIStackView *)addRow:(NSString *)title value:(NSString *)value monospace:(BOOL)mono {
    UILabel *t = [[UILabel alloc] init];
    t.text = title;
    t.font = [UIFont systemFontOfSize:13];
    t.textColor = [UIColor secondaryLabelColor];
    t.translatesAutoresizingMaskIntoConstraints = NO;

    UILabel *v = [[UILabel alloc] init];
    v.text = value.length ? value : @"—";
    v.font = mono ? [UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightRegular]
                  : [UIFont systemFontOfSize:15];
    v.textColor = [UIColor labelColor];
    v.numberOfLines = 0;
    v.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[t, v]];
    row.axis = UILayoutConstraintAxisVertical;
    row.spacing = 2;
    [self.formStack addArrangedSubview:row];
    return row;
}

- (UITextField *)addRowField:(NSString *)title placeholder:(NSString *)placeholder {
    UILabel *t = [[UILabel alloc] init];
    t.text = title;
    t.font = [UIFont systemFontOfSize:13];
    t.textColor = [UIColor secondaryLabelColor];
    t.translatesAutoresizingMaskIntoConstraints = NO;

    UITextField *field = [[UITextField alloc] init];
    field.placeholder = placeholder;
    field.borderStyle = UITextBorderStyleRoundedRect;
    field.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[t, field]];
    row.axis = UILayoutConstraintAxisVertical;
    row.spacing = 2;
    [self.formStack addArrangedSubview:row];
    return field;
}

#pragma mark - 按钮动作

- (void)saveTapped {
    self.card.name = self.nameField.text.length ? self.nameField.text : self.card.uidHex;
    [[NFCCardStore shared] saveCard:self.card];
    self.alreadySaved = YES;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"已收藏"
                        message:[NSString stringWithFormat:@"UID %@ 已存入收藏库（Files App 可查看 cards.plist）",
                                 self.card.uidHex]
                 preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好"
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *a) {
        [self.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)emulateTapped {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"模拟（第二阶段）"
                        message:@"卡片模拟引擎 NFCDaemon 属第二阶段：通过 SSH 安装 daemon 后，"
                                @"此处将调用越狱私有栈复刻 NFC-A + Type 2 的 UID 应答，"
                                @"实现锁屏/双击侧键刷门禁。当前为占位。"
                 preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好"
                                             style:UIAlertActionStyleDefault
                                           handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)deleteTapped {
    if (!self.alreadySaved) {
        return;
    }
    [[NFCCardStore shared] removeCardWithUid:self.card.uidRawHex];
    self.alreadySaved = NO;
    [self.navigationController popViewControllerAnimated:YES];
}

@end