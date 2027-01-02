#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/message.h>

static NSString *const kPrefsSuite = @"com.youtubemusicremote.safari";
static BOOL kEnabled = YES;
static BOOL kAutoplayEnabled = YES;
static BOOL kBackgroundAudioEnabled = YES;
static BOOL kAdminLocked = NO;
static UIBackgroundTaskIdentifier kBgTaskId = 0;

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

static void reloadPrefs(void) {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];
    NSDictionary *dict = [defaults dictionaryRepresentation];
    kEnabled = (dict[@"enabled"] != nil) ? [dict[@"enabled"] boolValue] : YES;
    kAutoplayEnabled = (dict[@"autoplayEnabled"] != nil) ? [dict[@"autoplayEnabled"] boolValue] : YES;
    kBackgroundAudioEnabled = (dict[@"backgroundAudioEnabled"] != nil) ? [dict[@"backgroundAudioEnabled"] boolValue] : YES;
    if (dict[@"adminLocked"] != nil) {
        kAdminLocked = [dict[@"adminLocked"] boolValue];
    }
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

static BOOL isSafariFrontmost(void) {
    id app = [UIApplication sharedApplication];
    SEL frontSel = NSSelectorFromString(@"_accessibilityFrontMostApplication");
    if (app && [app respondsToSelector:frontSel]) {
        id front = ((id (*)(id, SEL))objc_msgSend)(app, frontSel);
        SEL bidSel = NSSelectorFromString(@"bundleIdentifier");
        if (front && [front respondsToSelector:bidSel]) {
            id bid = ((id (*)(id, SEL))objc_msgSend)(front, bidSel);
            if ([bid isKindOfClass:[NSString class]]) {
                return [(NSString *)bid isEqualToString:@"com.apple.mobilesafari"];
            }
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
    if (kEnabled && (kBackgroundAudioEnabled || kAdminLocked)) {
        activatePlaybackAudioSession();
        if (completionHandler) completionHandler();
        return;
    }
    %orig;
}

- (void)setAllMediaPlaybackSuspended:(BOOL)suspended completionHandler:(void (^)(void))completionHandler {
    if (suspended && kEnabled && (kBackgroundAudioEnabled || kAdminLocked)) {
        activatePlaybackAudioSession();
        if (completionHandler) completionHandler();
        return;
    }
    %orig;
}

- (void)_setAllMediaPlaybackSuspended:(BOOL)suspended completionHandler:(void (^)(void))completionHandler {
    if (suspended && kEnabled && (kBackgroundAudioEnabled || kAdminLocked)) {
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
    if (kEnabled && kAdminLocked && event && event.type == UIEventTypeTouches) {
        return;
    }
    %orig(event);
}

- (void)terminateWithSuccess {
    if (kEnabled && kAdminLocked) {
        return;
    }
    %orig;
}

%end

%end

%group SpringBoardLockHooks

%hook SBHomeHardwareButtonActions

- (void)performSinglePressUpActions {
    if (kEnabled && kAdminLocked && isSafariFrontmost()) {
        return;
    }
    %orig;
}

- (void)performDoublePressDownActions {
    if (kEnabled && kAdminLocked && isSafariFrontmost()) {
        return;
    }
    %orig;
}

- (void)performLongPressActions {
    if (kEnabled && kAdminLocked && isSafariFrontmost()) {
        return;
    }
    %orig;
}

%end

%hook SBMainSwitcherViewController

- (void)_quitAppRepresentedByDisplayItem:(id)item forReason:(long long)reason {
    if (kEnabled && kAdminLocked && item) {
        SEL bidSel = NSSelectorFromString(@"bundleIdentifier");
        if ([item respondsToSelector:bidSel]) {
            id bid = ((id (*)(id, SEL))objc_msgSend)(item, bidSel);
            if ([bid isKindOfClass:[NSString class]] && [(NSString *)bid isEqualToString:@"com.apple.mobilesafari"]) {
                return;
            }
        }
    }
    %orig;
}

%end

%hook SBHomeGesturePanGestureRecognizer

- (BOOL)shouldBegin {
    if (kEnabled && kAdminLocked && isSafariFrontmost()) {
        return NO;
    }
    return %orig;
}

%end

%end

static void prefsChangedCallback(CFNotificationCenterRef center,
                                 void *observer,
                                 CFStringRef name,
                                 const void *object,
                                 CFDictionaryRef userInfo) {
    reloadPrefs();
}

static void adminLockOnCallback(CFNotificationCenterRef center,
                                void *observer,
                                CFStringRef name,
                                const void *object,
                                CFDictionaryRef userInfo) {
    reloadPrefs();
    kAdminLocked = YES;
}

static void adminLockOffCallback(CFNotificationCenterRef center,
                                 void *observer,
                                 CFStringRef name,
                                 const void *object,
                                 CFDictionaryRef userInfo) {
    reloadPrefs();
    kAdminLocked = NO;
}

%ctor {
    kBgTaskId = UIBackgroundTaskInvalid;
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

    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
    if ([bundleId isEqualToString:@"com.apple.springboard"]) {
        %init(SpringBoardLockHooks);
    } else {
        %init(WebHooks);
        if ([bundleId isEqualToString:@"com.apple.mobilesafari"]) {
            %init(SafariLockHooks);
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
