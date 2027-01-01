#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>

static NSString *const kPrefsSuite = @"com.youtubemusicremote.safari";
static BOOL kEnabled = YES;
static BOOL kAutoplayEnabled = YES;
static BOOL kBackgroundAudioEnabled = YES;

static void reloadPrefs(void) {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];
    NSDictionary *dict = [defaults dictionaryRepresentation];
    kEnabled = (dict[@"enabled"] != nil) ? [dict[@"enabled"] boolValue] : YES;
    kAutoplayEnabled = (dict[@"autoplayEnabled"] != nil) ? [dict[@"autoplayEnabled"] boolValue] : YES;
    kBackgroundAudioEnabled = (dict[@"backgroundAudioEnabled"] != nil) ? [dict[@"backgroundAudioEnabled"] boolValue] : YES;
}

static void activatePlaybackAudioSession(void) {
    if (!kEnabled || !kBackgroundAudioEnabled) return;
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *err = nil;
    [session setCategory:AVAudioSessionCategoryPlayback error:&err];
    [session setActive:YES error:&err];
}

%hook WKWebViewConfiguration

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

%hook WKWebView

- (void)_applicationDidEnterBackground {
    if (kEnabled && kBackgroundAudioEnabled) {
        activatePlaybackAudioSession();
        return;
    }
    %orig;
}

%end

static void prefsChangedCallback(CFNotificationCenterRef center,
                                 void *observer,
                                 CFStringRef name,
                                 const void *object,
                                 CFDictionaryRef userInfo) {
    reloadPrefs();
}

%ctor {
    reloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        prefsChangedCallback,
        CFSTR("com.youtubemusicremote.safari/ReloadPrefs"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately
    );
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        activatePlaybackAudioSession();
    }];
}
