#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/message.h>
#import <notify.h>

static NSString *const kPrefsSuite = @"com.youtubemusicremote.safari";
static NSString *const kPrefsPath = @"/var/mobile/Library/Preferences/com.youtubemusicremote.safari.plist";
static const char *const kAdminLockNotifyName = "com.youtubemusicremote.safari/AdminLockState";

static BOOL kEnabled = YES;
static BOOL kAutoplayEnabled = YES;
static BOOL kBackgroundAudioEnabled = YES;
static BOOL kAdminLocked = NO;
static int kLockNotifyToken = -1;
static UIBackgroundTaskIdentifier kBgTaskId = 0;
static UIWindow *kLockShieldWindow = nil;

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
                UIViewController *vc = [[UIViewController alloc] init];
                vc.view.backgroundColor = [UIColor clearColor];
                vc.view.userInteractionEnabled = YES;
                kLockShieldWindow.rootViewController = vc;
            }
            kLockShieldWindow.frame = [UIScreen mainScreen].bounds;
            kLockShieldWindow.hidden = NO;
            [kLockShieldWindow makeKeyAndVisible];
        } else {
            if (kLockShieldWindow) {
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

static BOOL shouldBlockSpringBoardExit(void) {
    // Unconditionally block Home / App Switcher / Control Center while Admin Lock is active.
    // Server auto-unlocks immediately if /player disconnects, preventing any deadlock.
    return kEnabled && isAdminLocked();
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
    if (shouldBlockSpringBoardExit()) {
        return NO;
    }
    return %orig;
}

- (void)presentAnimated:(BOOL)animated completion:(id)completion {
    if (shouldBlockSpringBoardExit()) {
        return;
    }
    %orig;
}

%end

%hook MRUNowPlayingView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (shouldBlockSpringBoardExit()) {
        return nil;
    }
    return %orig;
}

%end

%hook MRUNowPlayingTimeControlsView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (shouldBlockSpringBoardExit()) {
        return nil;
    }
    return %orig;
}

%end

%hook MRUNowPlayingVolumeControlsView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (shouldBlockSpringBoardExit()) {
        return nil;
    }
    return %orig;
}

%end

%hook MRUNowPlayingTransportControlsView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (shouldBlockSpringBoardExit()) {
        return nil;
    }
    return %orig;
}

%end

%hook MRUCoverSheetViewController

- (void)viewDidLayoutSubviews {
    %orig;
    UIView *v = [(UIViewController *)self view];
    if (v) v.userInteractionEnabled = !shouldBlockSpringBoardExit();
}

%end

%hook CSMediaControlsViewController

- (void)viewDidLayoutSubviews {
    %orig;
    UIView *v = [(UIViewController *)self view];
    if (v) v.userInteractionEnabled = !shouldBlockSpringBoardExit();
}

%end

%hook MediaControlsPanelViewController

- (void)viewDidLayoutSubviews {
    %orig;
    UIView *v = [(UIViewController *)self view];
    if (v) v.userInteractionEnabled = !shouldBlockSpringBoardExit();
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
