#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <objc/message.h>
#import <notify.h>

static NSString *const kPrefsSuite = @"com.youtubemusicremote.safari";
static NSString *const kPrefsPath = @"/var/mobile/Library/Preferences/com.youtubemusicremote.safari.plist";
static const char *const kAdminLockNotifyName = "com.youtubemusicremote.safari/AdminLockState";

static BOOL kEnabled = YES;
static BOOL kAutoplayEnabled = YES;
static BOOL kBackgroundAudioEnabled = YES;
static BOOL kAllowBiometricUnlock = YES;
static BOOL kAllowPasswordUnlock = YES;
static NSInteger kServerPort = 3006;
static BOOL kAdminLocked = NO;
static BOOL kUnlockAlertActive = NO;
static int kLockNotifyToken = -1;
static UIBackgroundTaskIdentifier kBgTaskId = 0;
static UIWindow *kLockShieldWindow = nil;
static NSHashTable<UIView *> *kHiddenSafariChromeViews = nil;

static void updateSafariLockShield(void);
static void applySafariChromeHidden(BOOL hidden);

static NSString *const kVisibilitySpoofJS =
@"(function(){"
"  try {"
"    Object.defineProperty(document, 'hidden', { get: function(){ return false; }, configurable: true });"
"    Object.defineProperty(document, 'webkitHidden', { get: function(){ return false; }, configurable: true });"
"    Object.defineProperty(document, 'visibilityState', { get: function(){ return 'visible'; }, configurable: true });"
"    Object.defineProperty(document, 'webkitVisibilityState', { get: function(){ return 'visible'; }, configurable: true });"
"    var block = function(e){ e.stopImmediatePropagation(); };"
"    ['visibilitychange','webkitvisibilitychange','pagehide','freeze'].forEach(function(ev){"
"      window.addEventListener(ev, block, true);"
"      document.addEventListener(ev, block, true);"
"    });"
"  } catch(e) {}"
"})();";

static BOOL isVietnameseLocale(void) {
    NSArray<NSString *> *langs = [NSLocale preferredLanguages];
    if (langs.count > 0 && [[langs firstObject] hasPrefix:@"vi"]) {
        return YES;
    }
    return NO;
}

static BOOL isAdminLocked(void) {
    if (kLockNotifyToken != -1) {
        uint64_t state = 0;
        if (notify_get_state(kLockNotifyToken, &state) == NOTIFY_STATUS_OK) {
            kAdminLocked = (state != 0);
            return kAdminLocked;
        }
    }
    return kAdminLocked;
}

static void reloadPrefs(void) {
    NSDictionary *fileDict = [NSDictionary dictionaryWithContentsOfFile:kPrefsPath];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];
    NSDictionary *dict = fileDict ?: [defaults dictionaryRepresentation];
    kEnabled = (dict[@"enabled"] != nil) ? [dict[@"enabled"] boolValue] : YES;
    kAutoplayEnabled = (dict[@"autoplayEnabled"] != nil) ? [dict[@"autoplayEnabled"] boolValue] : YES;
    kBackgroundAudioEnabled = (dict[@"backgroundAudioEnabled"] != nil) ? [dict[@"backgroundAudioEnabled"] boolValue] : YES;
    kAllowBiometricUnlock = (dict[@"allowBiometricUnlock"] != nil) ? [dict[@"allowBiometricUnlock"] boolValue] : YES;
    kAllowPasswordUnlock = (dict[@"allowPasswordUnlock"] != nil) ? [dict[@"allowPasswordUnlock"] boolValue] : YES;
    id portVal = dict[@"port"] ?: dict[@"serverPort"];
    if (portVal != nil && [portVal integerValue] > 0) {
        kServerPort = [portVal integerValue];
    } else {
        kServerPort = 3006;
    }
    if (dict[@"adminLocked"] != nil) {
        kAdminLocked = [dict[@"adminLocked"] boolValue];
    }
    // Prefer live kernel notify state when available
    if (kLockNotifyToken != -1) {
        uint64_t state = 0;
        if (notify_get_state(kLockNotifyToken, &state) == NOTIFY_STATUS_OK) {
            kAdminLocked = (state != 0);
        }
    }
}

static void sendLocalUnlockRequest(NSDictionary *payload, void (^completion)(BOOL ok, NSString *errMsg)) {
    NSString *urlStr = [NSString stringWithFormat:@"http://127.0.0.1:%ld/api/unlock-local", (long)kServerPort];
    NSURL *url = [NSURL URLWithString:urlStr];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 5.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSError *jsonErr = nil;
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:payload options:0 error:&jsonErr];

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];
    [[session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        BOOL ok = NO;
        NSString *errMsg = nil;
        if (!error && data) {
            NSDictionary *respObj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([respObj isKindOfClass:[NSDictionary class]]) {
                ok = [respObj[@"ok"] boolValue];
                if (!ok && [respObj[@"error"] isKindOfClass:[NSString class]]) {
                    errMsg = respObj[@"error"];
                }
            }
        } else if (error) {
            errMsg = isVietnameseLocale() ? @"Không kết nối được server cục bộ." : @"Cannot reach local server.";
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) {
                kAdminLocked = NO;
                kUnlockAlertActive = NO;
                updateSafariLockShield();
            }
            if (completion) {
                completion(ok, errMsg);
            }
        });
    }] resume];
}

@interface YTMUnlockShieldViewController : UIViewController
@property (nonatomic, strong) UIButton *unlockButton;
- (void)refreshUnlockButtonVisibility;
- (void)presentPasswordAlertWithError:(NSString *)errorMsg;
@end

@implementation YTMUnlockShieldViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    self.view.userInteractionEnabled = YES;

    UIView *bottomMask = [[UIView alloc] init];
    bottomMask.translatesAutoresizingMaskIntoConstraints = NO;
    bottomMask.backgroundColor = [UIColor colorWithRed:(9.0 / 255.0) green:(11.0 / 255.0) blue:(17.0 / 255.0) alpha:1.0];
    bottomMask.userInteractionEnabled = NO;
    [self.view addSubview:bottomMask];

    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    NSString *title = isVietnameseLocale() ? @"Mở khóa Player" : @"Unlock Player";
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
    btn.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.86];
    btn.layer.cornerRadius = 22.0;
    btn.layer.borderWidth = 1.0;
    btn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
    [btn addTarget:self action:@selector(handleUnlockTap) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:btn];
    self.unlockButton = btn;

    [NSLayoutConstraint activateConstraints:@[
        [bottomMask.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [bottomMask.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [bottomMask.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [bottomMask.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-76.0],

        [btn.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [btn.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-18.0],
        [btn.widthAnchor constraintGreaterThanOrEqualToConstant:176.0],
        [btn.heightAnchor constraintEqualToConstant:44.0]
    ]];

    [self refreshUnlockButtonVisibility];
}

- (void)refreshUnlockButtonVisibility {
    BOOL show = (kAllowBiometricUnlock || kAllowPasswordUnlock);
    self.unlockButton.hidden = !show;
}

- (void)handleUnlockTap {
    if (kUnlockAlertActive) return;
    if (kAllowBiometricUnlock) {
        LAContext *ctx = [[LAContext alloc] init];
        NSError *canEvalErr = nil;
        if ([ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&canEvalErr]) {
            NSString *reason = isVietnameseLocale()
                ? @"Xác thực Vân tay / Face ID / Mật mã iPhone để mở khóa Player"
                : @"Authenticate with Touch ID / Face ID / Passcode to unlock Player";
            kUnlockAlertActive = YES;
            [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthentication
                localizedReason:reason
                          reply:^(BOOL success, NSError *evalErr) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (success) {
                        sendLocalUnlockRequest(@{ @"biometricVerified": @YES }, ^(BOOL ok, NSString *errMsg) {
                            kUnlockAlertActive = NO;
                            if (!ok && kAllowPasswordUnlock) {
                                [self presentPasswordAlertWithError:errMsg];
                            }
                        });
                    } else {
                        kUnlockAlertActive = NO;
                        if (kAllowPasswordUnlock && evalErr.code != LAErrorUserCancel && evalErr.code != LAErrorSystemCancel) {
                            [self presentPasswordAlertWithError:nil];
                        }
                    }
                });
            }];
            return;
        }
    }
    if (kAllowPasswordUnlock) {
        [self presentPasswordAlertWithError:nil];
    }
}

- (void)presentPasswordAlertWithError:(NSString *)errorMsg {
    kUnlockAlertActive = YES;
    NSString *title = isVietnameseLocale() ? @"Mở khóa Player" : @"Unlock Player";
    NSString *msg = errorMsg ?: (isVietnameseLocale()
        ? @"Nhập mật khẩu Admin để mở khóa màn hình."
        : @"Enter Admin password to unlock the screen.");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.secureTextEntry = YES;
        tf.placeholder = isVietnameseLocale() ? @"Mật khẩu Admin" : @"Admin Password";
        tf.returnKeyType = UIReturnKeyDone;
    }];
    NSString *cancelTitle = isVietnameseLocale() ? @"Hủy" : @"Cancel";
    NSString *okTitle = isVietnameseLocale() ? @"Mở khóa" : @"Unlock";
    [alert addAction:[UIAlertAction actionWithTitle:cancelTitle style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
        kUnlockAlertActive = NO;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:okTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *pwd = alert.textFields.firstObject.text ?: @"";
        sendLocalUnlockRequest(@{ @"password": pwd }, ^(BOOL ok, NSString *errMsg) {
            if (!ok) {
                NSString *fallbackErr = isVietnameseLocale() ? @"Mật khẩu Admin không đúng." : @"Incorrect Admin password.";
                [self presentPasswordAlertWithError:(errMsg ?: fallbackErr)];
            }
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

static void ytmApplyDarkBackdropToSafari(BOOL locked) {
    UIColor *lockBg = [UIColor colorWithRed:(9.0 / 255.0) green:(11.0 / 255.0) blue:(17.0 / 255.0) alpha:1.0];
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (!w || w == kLockShieldWindow) continue;
                if (locked) {
                    w.backgroundColor = lockBg;
                    if (w.rootViewController && w.rootViewController.view) {
                        w.rootViewController.view.backgroundColor = lockBg;
                    }
                } else {
                    w.backgroundColor = [UIColor systemBackgroundColor];
                    if (w.rootViewController && w.rootViewController.view) {
                        w.rootViewController.view.backgroundColor = [UIColor systemBackgroundColor];
                    }
                }
            }
        }
    }
}

static BOOL isSafariChromeView(UIView *v) {
    if (!v) return NO;
    NSString *cls = NSStringFromClass([v class]) ?: @"";
    return ([cls containsString:@"Capsule"] ||
            [cls containsString:@"NavigationBar"] ||
            [cls containsString:@"UnifiedBar"] ||
            [cls containsString:@"UnifiedTabBar"] ||
            [cls containsString:@"BrowserToolbar"] ||
            [cls containsString:@"BarBackground"] ||
            [cls isEqualToString:@"_SFToolbar"] ||
            [cls isEqualToString:@"TabBar"]);
}

static void hideSafariChromeInHierarchy(UIView *root) {
    if (!root) return;
    if (isSafariChromeView(root)) {
        if (!kHiddenSafariChromeViews) {
            kHiddenSafariChromeViews = [NSHashTable weakObjectsHashTable];
        }
        [kHiddenSafariChromeViews addObject:root];
        if (!root.hidden) root.hidden = YES;
        if (root.alpha > 0.0) root.alpha = 0.0;
        return;
    }
    for (UIView *sub in root.subviews) {
        hideSafariChromeInHierarchy(sub);
    }
}

static void applySafariChromeHidden(BOOL hidden) {
    ytmApplyDarkBackdropToSafari(hidden);
    if (hidden) {
        NSMutableSet<UIWindow *> *allWindows = [NSMutableSet set];
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                    if (w && w != kLockShieldWindow) {
                        [allWindows addObject:w];
                    }
                }
            }
        }
        for (UIWindow *w in allWindows) {
            hideSafariChromeInHierarchy(w);
        }
    } else if (kHiddenSafariChromeViews) {
        for (UIView *v in [kHiddenSafariChromeViews allObjects]) {
            if (v) {
                v.hidden = NO;
                v.alpha = 1.0;
            }
        }
        [kHiddenSafariChromeViews removeAllObjects];
    }
}

static void updateSafariLockShield(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL locked = (kEnabled && isAdminLocked());
        if (locked) {
            if (!kLockShieldWindow) {
                UIWindowScene *activeScene = nil;
                for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
                    if ([scene isKindOfClass:[UIWindowScene class]]) {
                        activeScene = (UIWindowScene *)scene;
                        if (scene.activationState == UISceneActivationStateForegroundActive) {
                            break;
                        }
                    }
                }
                if (activeScene) {
                    kLockShieldWindow = [[UIWindow alloc] initWithWindowScene:activeScene];
                } else {
                    kLockShieldWindow = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
                }
                kLockShieldWindow.windowLevel = UIWindowLevelAlert + 500.0;
                kLockShieldWindow.backgroundColor = [UIColor clearColor];
                kLockShieldWindow.userInteractionEnabled = YES;
                YTMUnlockShieldViewController *vc = [[YTMUnlockShieldViewController alloc] init];
                kLockShieldWindow.rootViewController = vc;
            } else if ([kLockShieldWindow.rootViewController isKindOfClass:[YTMUnlockShieldViewController class]]) {
                [(YTMUnlockShieldViewController *)kLockShieldWindow.rootViewController refreshUnlockButtonVisibility];
            }
            kLockShieldWindow.frame = [UIScreen mainScreen].bounds;
            kLockShieldWindow.hidden = NO;
            [kLockShieldWindow makeKeyAndVisible];
            applySafariChromeHidden(YES);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (kEnabled && isAdminLocked()) {
                    applySafariChromeHidden(YES);
                }
            });
        } else {
            kUnlockAlertActive = NO;
            applySafariChromeHidden(NO);
            if (kLockShieldWindow) {
                if (kLockShieldWindow.rootViewController.presentedViewController) {
                    [kLockShieldWindow.rootViewController dismissViewControllerAnimated:NO completion:nil];
                }
                kLockShieldWindow.hidden = YES;
                kLockShieldWindow = nil;
            }
        }
    });
}

static void activatePlaybackAudioSession(void) {
    if (!kEnabled || !kBackgroundAudioEnabled) return;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *err = nil;
    [session setCategory:AVAudioSessionCategoryPlayback error:&err];
    [session setActive:YES error:&err];
}

static void beginBgTaskIfNeeded(void) {
    if (!kEnabled || !kBackgroundAudioEnabled) return;
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return;
    if (kBgTaskId != UIBackgroundTaskInvalid) {
        [app endBackgroundTask:kBgTaskId];
        kBgTaskId = UIBackgroundTaskInvalid;
    }
    kBgTaskId = [app beginBackgroundTaskWithName:@"YTMRemoteAudio" expirationHandler:^{
        if (kBgTaskId != UIBackgroundTaskInvalid) {
            [app endBackgroundTask:kBgTaskId];
            kBgTaskId = UIBackgroundTaskInvalid;
        }
    }];
}

static void attachVisibilitySpoofScript(WKUserContentController *controller) {
    if (!controller || !kEnabled || !kBackgroundAudioEnabled) return;
    for (WKUserScript *s in controller.userScripts) {
        if ([s.source containsString:@"webkitVisibilityState"]) return;
    }
    WKUserScript *script = [[WKUserScript alloc] initWithSource:kVisibilitySpoofJS
                                                  injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                               forMainFrameOnly:NO];
    [controller addUserScript:script];
}

static BOOL isDeviceLockedOrCoverSheetVisible(void) {
    Class lsMgrCls = NSClassFromString(@"SBLockScreenManager");
    if (lsMgrCls && [lsMgrCls respondsToSelector:@selector(sharedInstance)]) {
        id mgr = ((id (*)(id, SEL))objc_msgSend)(lsMgrCls, @selector(sharedInstance));
        if (mgr) {
            SEL uiLockedSel = NSSelectorFromString(@"isUILocked");
            if ([mgr respondsToSelector:uiLockedSel] && ((BOOL (*)(id, SEL))objc_msgSend)(mgr, uiLockedSel)) {
                return YES;
            }
            SEL lsVisSel = NSSelectorFromString(@"isLockScreenVisible");
            if ([mgr respondsToSelector:lsVisSel] && ((BOOL (*)(id, SEL))objc_msgSend)(mgr, lsVisSel)) {
                return YES;
            }
        }
    }
    Class csMgrCls = NSClassFromString(@"SBCoverSheetPresentationManager");
    if (csMgrCls && [csMgrCls respondsToSelector:@selector(sharedInstance)]) {
        id csMgr = ((id (*)(id, SEL))objc_msgSend)(csMgrCls, @selector(sharedInstance));
        if (csMgr) {
            SEL visSel = NSSelectorFromString(@"isVisible");
            if ([csMgr respondsToSelector:visSel] && ((BOOL (*)(id, SEL))objc_msgSend)(csMgr, visSel)) {
                return YES;
            }
        }
    }
    return NO;
}

static BOOL shouldBlockSpringBoardExit(void) {
    if (!kEnabled || !isAdminLocked()) return NO;
    // On Lock Screen / Screen Off, allow Home (Touch ID) and swipe-up unlock so user can enter Safari.
    if (isDeviceLockedOrCoverSheetVisible()) return NO;
    return YES;
}

static BOOL shouldBlockLockScreenMedia(void) {
    // Keep Lock Screen media controls and Control Center locked even when CoverSheet is visible.
    return kEnabled && isAdminLocked();
}

static BOOL isAllowedUnlockWindow(UIWindow *win) {
    if (!win) return NO;
    if (kLockShieldWindow && win == kLockShieldWindow) {
        return (kAllowBiometricUnlock || kAllowPasswordUnlock);
    }
    if (kUnlockAlertActive) {
        NSString *clsName = NSStringFromClass([win class]) ?: @"";
        if ([clsName containsString:@"Keyboard"] ||
            [clsName containsString:@"TextEffects"] ||
            [clsName containsString:@"Alert"] ||
            [clsName containsString:@"Dimming"] ||
            [clsName containsString:@"Modal"]) {
            return YES;
        }
    }
    return NO;
}

%group WebHooks

%hook WKUserContentController

- (instancetype)init {
    self = %orig;
    if (self) {
        attachVisibilitySpoofScript(self);
    }
    return self;
}

%end

%hook WKWebViewConfiguration

- (instancetype)init {
    self = %orig;
    if (self) {
        if (kEnabled && kAutoplayEnabled) {
            self.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
            self.allowsInlineMediaPlayback = YES;
        }
        attachVisibilitySpoofScript(self.userContentController);
    }
    return self;
}

- (WKAudiovisualMediaTypes)mediaTypesRequiringUserActionForPlayback {
    if (kEnabled && kAutoplayEnabled) {
        return WKAudiovisualMediaTypeNone;
    }
    return %orig;
}

- (void)setMediaTypesRequiringUserActionForPlayback:(WKAudiovisualMediaTypes)types {
    if (kEnabled && kAutoplayEnabled) {
        %orig(WKAudiovisualMediaTypeNone);
        return;
    }
    %orig(types);
}

- (BOOL)allowsInlineMediaPlayback {
    if (kEnabled && kAutoplayEnabled) {
        return YES;
    }
    return %orig;
}

- (void)setAllowsInlineMediaPlayback:(BOOL)allows {
    if (kEnabled && kAutoplayEnabled) {
        %orig(YES);
        return;
    }
    %orig(allows);
}

%end

%hook WKWebView

- (void)pauseAllMediaPlaybackWithCompletionHandler:(void (^)(void))completionHandler {
    if (kEnabled && kBackgroundAudioEnabled) {
        activatePlaybackAudioSession();
        if (completionHandler) completionHandler();
        return;
    }
    %orig;
}

- (void)setAllMediaPlaybackSuspended:(BOOL)suspended completionHandler:(void (^)(void))completionHandler {
    if (suspended && kEnabled && kBackgroundAudioEnabled) {
        activatePlaybackAudioSession();
        if (completionHandler) completionHandler();
        return;
    }
    %orig;
}

- (void)_setAllMediaPlaybackSuspended:(BOOL)suspended completionHandler:(void (^)(void))completionHandler {
    if (suspended && kEnabled && kBackgroundAudioEnabled) {
        activatePlaybackAudioSession();
        if (completionHandler) completionHandler();
        return;
    }
    %orig;
}

- (void)_applicationDidEnterBackground {
    if (kEnabled && kBackgroundAudioEnabled) {
        activatePlaybackAudioSession();
        beginBgTaskIfNeeded();
        return;
    }
    %orig;
}

- (void)_didEnterBackground {
    if (kEnabled && kBackgroundAudioEnabled) {
        activatePlaybackAudioSession();
        return;
    }
    %orig;
}

%end

%hook AVAudioSession

- (BOOL)setCategory:(AVAudioSessionCategory)category error:(NSError **)outError {
    if (kEnabled && kBackgroundAudioEnabled &&
        ([category isEqualToString:AVAudioSessionCategoryAmbient] ||
         [category isEqualToString:AVAudioSessionCategorySoloAmbient])) {
        return %orig(AVAudioSessionCategoryPlayback, outError);
    }
    return %orig(category, outError);
}

- (BOOL)setCategory:(AVAudioSessionCategory)category
        withOptions:(AVAudioSessionCategoryOptions)options
              error:(NSError **)outError {
    if (kEnabled && kBackgroundAudioEnabled &&
        ([category isEqualToString:AVAudioSessionCategoryAmbient] ||
         [category isEqualToString:AVAudioSessionCategorySoloAmbient])) {
        return %orig(AVAudioSessionCategoryPlayback, options, outError);
    }
    return %orig(category, options, outError);
}

- (BOOL)setCategory:(AVAudioSessionCategory)category
               mode:(AVAudioSessionMode)mode
            options:(AVAudioSessionCategoryOptions)options
              error:(NSError **)outError {
    if (kEnabled && kBackgroundAudioEnabled &&
        ([category isEqualToString:AVAudioSessionCategoryAmbient] ||
         [category isEqualToString:AVAudioSessionCategorySoloAmbient])) {
        return %orig(AVAudioSessionCategoryPlayback, mode, options, outError);
    }
    return %orig(category, mode, options, outError);
}

%end

%end

%group SafariLockHooks

%hook UIApplication

- (void)sendEvent:(UIEvent *)event {
    if (kEnabled && isAdminLocked() && event) {
        UIEventType t = event.type;
        if (t == UIEventTypeTouches || t == UIEventTypePresses || (NSInteger)t == 10) {
            if (kUnlockAlertActive) {
                %orig(event);
                return;
            }
            if ((kAllowBiometricUnlock || kAllowPasswordUnlock) && kLockShieldWindow && !kLockShieldWindow.hidden) {
                NSSet<UITouch *> *touches = [event allTouches];
                if (touches.count > 0) {
                    BOOL allInShield = YES;
                    for (UITouch *touch in touches) {
                        if (!isAllowedUnlockWindow(touch.window)) {
                            allInShield = NO;
                            break;
                        }
                    }
                    if (allInShield) {
                        %orig(event);
                        return;
                    }
                }
            }
            return;
        }
    }
    %orig(event);
}

- (void)terminateWithSuccess {
    if (kEnabled && isAdminLocked()) {
        return;
    }
    %orig;
}

%end

%hook UIWindow

- (void)sendEvent:(UIEvent *)event {
    if (kEnabled && isAdminLocked() && event) {
        UIEventType t = event.type;
        if (t == UIEventTypeTouches || t == UIEventTypePresses || (NSInteger)t == 10) {
            if (isAllowedUnlockWindow(self)) {
                %orig(event);
                return;
            }
            return;
        }
    }
    %orig(event);
}

%end

%hook TabController

- (void)closeTab:(id)tab animated:(BOOL)animated {
    if (kEnabled && isAdminLocked()) {
        return;
    }
    %orig;
}

- (void)closeAllOpenTabsAnimated:(BOOL)animated {
    if (kEnabled && isAdminLocked()) {
        return;
    }
    %orig;
}

%end

static void ytmTrackHiddenChromeView(UIView *v) {
    if (!v) return;
    if (!kHiddenSafariChromeViews) {
        kHiddenSafariChromeViews = [NSHashTable weakObjectsHashTable];
    }
    [kHiddenSafariChromeViews addObject:v];
}

%hook SFCapsuleCollectionView
- (void)layoutSubviews { %orig; if (kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); [(UIView *)self setHidden:YES]; [(UIView *)self setAlpha:0.0]; } }
- (void)setHidden:(BOOL)hidden { if (!hidden && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(YES); return; } %orig(hidden); }
- (void)setAlpha:(CGFloat)alpha { if (alpha > 0.0 && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(0.0); return; } %orig(alpha); }
%end

%hook SFCapsuleNavigationBar
- (void)layoutSubviews { %orig; if (kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); [(UIView *)self setHidden:YES]; [(UIView *)self setAlpha:0.0]; } }
- (void)setHidden:(BOOL)hidden { if (!hidden && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(YES); return; } %orig(hidden); }
- (void)setAlpha:(CGFloat)alpha { if (alpha > 0.0 && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(0.0); return; } %orig(alpha); }
%end

%hook _SFNavigationBar
- (void)layoutSubviews { %orig; if (kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); [(UIView *)self setHidden:YES]; [(UIView *)self setAlpha:0.0]; } }
- (void)setHidden:(BOOL)hidden { if (!hidden && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(YES); return; } %orig(hidden); }
- (void)setAlpha:(CGFloat)alpha { if (alpha > 0.0 && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(0.0); return; } %orig(alpha); }
%end

%hook _SFToolbar
- (void)layoutSubviews { %orig; if (kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); [(UIView *)self setHidden:YES]; [(UIView *)self setAlpha:0.0]; } }
- (void)setHidden:(BOOL)hidden { if (!hidden && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(YES); return; } %orig(hidden); }
- (void)setAlpha:(CGFloat)alpha { if (alpha > 0.0 && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(0.0); return; } %orig(alpha); }
%end

%hook SFUnifiedBar
- (void)layoutSubviews { %orig; if (kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); [(UIView *)self setHidden:YES]; [(UIView *)self setAlpha:0.0]; } }
- (void)setHidden:(BOOL)hidden { if (!hidden && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(YES); return; } %orig(hidden); }
- (void)setAlpha:(CGFloat)alpha { if (alpha > 0.0 && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(0.0); return; } %orig(alpha); }
%end

%hook BrowserToolbar
- (void)layoutSubviews { %orig; if (kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); [(UIView *)self setHidden:YES]; [(UIView *)self setAlpha:0.0]; } }
- (void)setHidden:(BOOL)hidden { if (!hidden && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(YES); return; } %orig(hidden); }
- (void)setAlpha:(CGFloat)alpha { if (alpha > 0.0 && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(0.0); return; } %orig(alpha); }
%end

%hook NavigationBar
- (void)layoutSubviews { %orig; if (kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); [(UIView *)self setHidden:YES]; [(UIView *)self setAlpha:0.0]; } }
- (void)setHidden:(BOOL)hidden { if (!hidden && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(YES); return; } %orig(hidden); }
- (void)setAlpha:(CGFloat)alpha { if (alpha > 0.0 && kEnabled && isAdminLocked()) { ytmTrackHiddenChromeView((UIView *)self); %orig(0.0); return; } %orig(alpha); }
%end

%end

%group SpringBoardLockHooks

%hook SBHomeHardwareButton

- (void)initialButtonDown:(id)arg1 {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)initialButtonUp:(id)arg1 {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)singlePressUp:(id)arg1 {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)acceleratedSinglePressUp:(id)arg1 {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)doublePressDown:(id)arg1 {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)doublePressUp:(id)arg1 {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)longPress:(id)arg1 {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)triplePressUp:(id)arg1 {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

%end

%hook SBHomeHardwareButtonActions

- (void)performInitialButtonDownActions {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)performInitialButtonUpActions {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)performSinglePressUpActions {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)performSinglePressUpActionsWithSourceType:(unsigned long long)sourceType {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)performDoublePressDownActions {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)performLongPressActions {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

- (void)performTriplePressUpActions {
    if (shouldBlockSpringBoardExit()) return;
    %orig;
}

%end

%hook SBUIController

- (BOOL)handleHomeButtonSinglePressUp {
    if (shouldBlockSpringBoardExit()) return YES;
    return %orig;
}

- (BOOL)handleHomeButtonSinglePressUpForWindowScene:(id)scene {
    if (shouldBlockSpringBoardExit()) return YES;
    return %orig;
}

- (BOOL)handleHomeButtonDoublePressDown {
    if (shouldBlockSpringBoardExit()) return YES;
    return %orig;
}

- (BOOL)handleHomeButtonDoublePressDownForWindowScene:(id)scene {
    if (shouldBlockSpringBoardExit()) return YES;
    return %orig;
}

%end

%hook SBMainSwitcherViewController

- (BOOL)toggleMainSwitcherNoninteractivelyWithSource:(long long)source {
    if (shouldBlockSpringBoardExit()) return NO;
    return %orig;
}

- (BOOL)_toggleSwitcherNoninteractivelyWithSource:(long long)source {
    if (shouldBlockSpringBoardExit()) return NO;
    return %orig;
}

- (BOOL)activateMainSwitcherWithSource:(long long)source animated:(BOOL)animated {
    if (shouldBlockSpringBoardExit()) return NO;
    return %orig;
}

- (void)_quitAppRepresentedByDisplayItem:(id)item forReason:(long long)reason {
    if (shouldBlockSpringBoardExit()) {
        return;
    }
    %orig;
}

%end

%hook SBFluidSwitcherViewController

- (void)killContainer:(id)container forReason:(long long)reason {
    if (shouldBlockSpringBoardExit()) {
        return;
    }
    %orig;
}

%end

%hook SBFluidSwitcherGestureManager

- (BOOL)gestureRecognizerShouldBegin:(id)gr {
    if (shouldBlockSpringBoardExit()) {
        return NO;
    }
    return %orig;
}

- (void)_handleFluidGesture:(id)gr {
    if (shouldBlockSpringBoardExit()) {
        return;
    }
    %orig;
}

- (void)homeGestureInteractionBegan:(id)arg1 {
    if (shouldBlockSpringBoardExit()) {
        return;
    }
    %orig;
}

%end

%hook SBHomeGestureInteraction

- (BOOL)gestureRecognizerShouldBegin:(id)gr {
    if (shouldBlockSpringBoardExit()) {
        return NO;
    }
    return %orig;
}

%end

%hook SBHomeGesturePanGestureRecognizer

- (BOOL)shouldBegin {
    if (shouldBlockSpringBoardExit()) {
        return NO;
    }
    return %orig;
}

- (void)touchesBegan:(id)touches withEvent:(id)event {
    if (shouldBlockSpringBoardExit()) {
        return;
    }
    %orig;
}

%end

%hook SBFloatingDockController

- (void)presentFloatingDockIfDismissedAnimated:(BOOL)animated completionHandler:(id)completion {
    if (shouldBlockSpringBoardExit()) {
        return;
    }
    %orig;
}

%end

%hook SBControlCenterController

- (BOOL)canBePresented {
    if (shouldBlockLockScreenMedia()) {
        return NO;
    }
    return %orig;
}

- (void)presentAnimated:(BOOL)animated completion:(id)completion {
    if (shouldBlockLockScreenMedia()) {
        return;
    }
    %orig;
}

%end

%hook MRUNowPlayingView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (shouldBlockLockScreenMedia()) {
        return nil;
    }
    return %orig;
}

%end

%hook MRUNowPlayingTimeControlsView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (shouldBlockLockScreenMedia()) {
        return nil;
    }
    return %orig;
}

%end

%hook MRUNowPlayingVolumeControlsView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (shouldBlockLockScreenMedia()) {
        return nil;
    }
    return %orig;
}

%end

%hook MRUNowPlayingTransportControlsView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (shouldBlockLockScreenMedia()) {
        return nil;
    }
    return %orig;
}

%end

%hook MRUCoverSheetViewController

- (void)viewDidLayoutSubviews {
    %orig;
    UIView *v = [(UIViewController *)self view];
    if (v) v.userInteractionEnabled = !shouldBlockLockScreenMedia();
}

%end

%hook CSMediaControlsViewController

- (void)viewDidLayoutSubviews {
    %orig;
    UIView *v = [(UIViewController *)self view];
    if (v) v.userInteractionEnabled = !shouldBlockLockScreenMedia();
}

%end

%hook MediaControlsPanelViewController

- (void)viewDidLayoutSubviews {
    %orig;
    UIView *v = [(UIViewController *)self view];
    if (v) v.userInteractionEnabled = !shouldBlockLockScreenMedia();
}

%end

%end

static void prefsChangedCallback(CFNotificationCenterRef center,
                                 void *observer,
                                 CFStringRef name,
                                 const void *object,
                                 CFDictionaryRef userInfo) {
    reloadPrefs();
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
    if ([bundleId isEqualToString:@"com.apple.mobilesafari"]) {
        updateSafariLockShield();
    }
}

static void adminLockOnCallback(CFNotificationCenterRef center,
                                void *observer,
                                CFStringRef name,
                                const void *object,
                                CFDictionaryRef userInfo) {
    kAdminLocked = YES;
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
    if ([bundleId isEqualToString:@"com.apple.mobilesafari"]) {
        updateSafariLockShield();
    }
}

static void adminLockOffCallback(CFNotificationCenterRef center,
                                 void *observer,
                                 CFStringRef name,
                                 const void *object,
                                 CFDictionaryRef userInfo) {
    kAdminLocked = NO;
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
    if ([bundleId isEqualToString:@"com.apple.mobilesafari"]) {
        updateSafariLockShield();
    }
}

%ctor {
    kBgTaskId = UIBackgroundTaskInvalid;

    int token = -1;
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
    BOOL isSafari = [bundleId isEqualToString:@"com.apple.mobilesafari"];
    BOOL isSpringBoard = [bundleId isEqualToString:@"com.apple.springboard"];

    if (notify_register_dispatch(kAdminLockNotifyName, &token, dispatch_get_main_queue(), ^(int t) {
        uint64_t state = 0;
        if (notify_get_state(t, &state) == NOTIFY_STATUS_OK) {
            kAdminLocked = (state != 0);
        }
        if (isSafari) {
            updateSafariLockShield();
        }
    }) == NOTIFY_STATUS_OK) {
        kLockNotifyToken = token;
    }

    reloadPrefs();

    CFNotificationCenterRef darwin = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(
        darwin, NULL, prefsChangedCallback,
        CFSTR("com.youtubemusicremote.safari/ReloadPrefs"),
        NULL, CFNotificationSuspensionBehaviorDeliverImmediately
    );
    CFNotificationCenterAddObserver(
        darwin, NULL, adminLockOnCallback,
        CFSTR("com.youtubemusicremote.safari/AdminLockOn"),
        NULL, CFNotificationSuspensionBehaviorDeliverImmediately
    );
    CFNotificationCenterAddObserver(
        darwin, NULL, adminLockOffCallback,
        CFSTR("com.youtubemusicremote.safari/AdminLockOff"),
        NULL, CFNotificationSuspensionBehaviorDeliverImmediately
    );

    if (isSpringBoard) {
        %init(SpringBoardLockHooks);
    } else {
        %init(WebHooks);
        if (isSafari) {
            %init(SafariLockHooks);
            updateSafariLockShield();
            [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                              object:nil
                                                               queue:[NSOperationQueue mainQueue]
                                                          usingBlock:^(NSNotification *note) {
                isAdminLocked();
                updateSafariLockShield();
            }];
        }
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            activatePlaybackAudioSession();
            beginBgTaskIfNeeded();
        }];
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillResignActiveNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            activatePlaybackAudioSession();
        }];
    }
}
