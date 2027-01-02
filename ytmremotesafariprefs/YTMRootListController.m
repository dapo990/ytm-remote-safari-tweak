#import "YTMRootListController.h"
#import <Preferences/PSSpecifier.h>
#import <UIKit/UIKit.h>
#import <spawn.h>
#import <sys/wait.h>

extern char **environ;

@interface PSSpecifier (YTMExtras)
- (void)setValues:(NSArray *)values titles:(NSArray *)titles shortTitles:(NSArray *)shortTitles;
@end

static NSString *const kPrefsSuite = @"com.youtubemusicremote.safari";

@implementation YTMRootListController

- (NSString *)currentLanguage {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];
    NSString *lang = [[defaults stringForKey:@"language"] lowercaseString];
    if ([lang isEqualToString:@"en"]) {
        return @"en";
    }
    return @"vi";
}

- (BOOL)isEnglish {
    return [[self currentLanguage] isEqualToString:@"en"];
}

- (void)applyLocalizationToSpecifiers:(NSArray *)specs {
    BOOL en = [self isEnglish];
    NSDictionary *labels = en ? @{
        @"groupLanguage": @"Language",
        @"groupSafari": @"Safari Player Tweak",
        @"swEnabled": @"Enable Safari Tweak",
        @"swAutoplay": @"Autoplay Audio",
        @"swBackground": @"Background Audio on Lock Screen",
        @"groupLockUnlock": @"Unlock on iPhone (Admin Lock)",
        @"swAllowBiometric": @"Touch ID / Face ID / Passcode",
        @"swAllowPassword": @"Unlock with Admin Password",
        @"selLockQueueCount": @"Up Next Count (Lock Screen)",
        @"groupServer": @"iPhone Server Controls",
        @"txtPort": @"Server Port",
        @"btnStart": @"Start Server",
        @"btnStop": @"Stop Server",
        @"btnStatus": @"Check Server Status",
        @"btnOpenPlayer": @"Open Player in Safari",
        @"btnRestartSafari": @"Restart Safari",
        @"groupInfo": @"Tweak Info",
        @"lblVersion": @"Version"
    } : @{
        @"groupLanguage": @"Ngôn ngữ / Language",
        @"groupSafari": @"Safari Player Tweak",
        @"swEnabled": @"Bật Tweak Safari",
        @"swAutoplay": @"Tự phát nhạc (Autoplay)",
        @"swBackground": @"Phát nhạc nền khi tắt màn hình",
        @"groupLockUnlock": @"Mở khóa trên iPhone (Admin Lock)",
        @"swAllowBiometric": @"Vân tay / Face ID / Mật mã iPhone",
        @"swAllowPassword": @"Mở khóa bằng mật khẩu Admin",
        @"selLockQueueCount": @"Số bài tiếp theo khi khóa",
        @"groupServer": @"Điều khiển Server trên iPhone",
        @"txtPort": @"Cổng Server",
        @"btnStart": @"Bật Server",
        @"btnStop": @"Tắt Server",
        @"btnStatus": @"Kiểm tra trạng thái Server",
        @"btnOpenPlayer": @"Mở trang Player trong Safari",
        @"btnRestartSafari": @"Khởi động lại Safari",
        @"groupInfo": @"Thông tin Tweak",
        @"lblVersion": @"Phiên bản"
    };

    NSDictionary *footers = en ? @{
        @"groupLanguage": @"Sync language across iPhone Settings, Player page, and all Remote clients.",
        @"groupSafari": @"Automatically unlock Autoplay (no initial tap needed) and keep audio playing when the screen locks in Safari.",
        @"groupLockUnlock": @"Allow unlocking directly on the iPhone Player screen with Touch ID/Face ID or Admin password while Admin Lock is active.",
        @"groupServer": @"Start or stop the Python 3 service (/var/mobile/YouTube-Music-Remote/server.py) directly from Settings.",
        @"groupInfo": @"YTMRemoteSafari · dapo990 (iOS 15+ Rootless)"
    } : @{
        @"groupLanguage": @"Đồng bộ ngôn ngữ giữa Cài đặt iPhone, trang Player và tất cả Remote.",
        @"groupSafari": @"Tự mở khóa Autoplay (không cần bấm Play lần đầu) và giữ âm thanh phát nền khi khóa màn hình trong Safari.",
        @"groupLockUnlock": @"Cho phép mở khóa trực tiếp trên màn hình Player iPhone bằng Vân tay/Face ID hoặc mật khẩu Admin khi chế độ khóa đang bật.",
        @"groupServer": @"Bật/tắt dịch vụ Python 3 (/var/mobile/YouTube-Music-Remote/server.py) ngay trong Cài đặt.",
        @"groupInfo": @"YTMRemoteSafari · dapo990 (iOS 15+ Rootless)"
    };

    for (PSSpecifier *spec in specs) {
        NSString *sid = [spec propertyForKey:@"id"];
        if (!sid.length) continue;
        NSString *name = labels[sid];
        if (name.length) {
            [spec setName:name];
        }
        NSString *footer = footers[sid];
        if (footer.length) {
            [spec setProperty:footer forKey:@"footerText"];
        }
        if ([sid isEqualToString:@"selLockQueueCount"]) {
            NSArray *vals = @[@"0", @"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"10"];
            NSArray *titles = en
                ? @[@"Hide (0)", @"1 track", @"2 tracks", @"3 tracks", @"4 tracks", @"5 tracks", @"6 tracks", @"7 tracks", @"8 tracks", @"10 tracks"]
                : @[@"Ẩn (0 bài)", @"1 bài", @"2 bài", @"3 bài", @"4 bài", @"5 bài", @"6 bài", @"7 bài", @"8 bài", @"10 bài"];
            [spec setValues:vals titles:titles shortTitles:titles];
        }
    }
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        [self applyLocalizationToSpecifiers:_specifiers];
    }
    return _specifiers;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self syncLanguageFromServer];
}

- (void)syncLanguageFromServer {
    NSString *port = [self configuredPort];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%@/api/language", port]];
    if (!url) return;
    NSURLRequest *req = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:2.0];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err || !data) return;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![json isKindOfClass:[NSDictionary class]]) return;
        NSString *serverLang = [[json[@"language"] isKindOfClass:[NSString class]] ? json[@"language"] : @"" lowercaseString];
        if (![serverLang isEqualToString:@"en"] && ![serverLang isEqualToString:@"vi"]) return;
        if (![serverLang isEqualToString:[self currentLanguage]]) {
            NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];
            [defaults setObject:serverLang forKey:@"language"];
            [defaults synchronize];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self reloadSpecifiers];
            });
        }
    }] resume];
}

- (id)readLanguagePreference:(id)specifier {
    return [self currentLanguage];
}

- (void)setLanguagePreference:(id)value specifier:(id)specifier {
    NSString *lang = [[value isKindOfClass:[NSString class]] ? value : @"vi" lowercaseString];
    if (![lang isEqualToString:@"en"]) {
        lang = @"vi";
    }
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];
    [defaults setObject:lang forKey:@"language"];
    [defaults synchronize];

    // Push language change to server so Player and all Remotes update immediately
    NSString *port = [self configuredPort];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%@/api/language", port]];
    if (url) {
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:3.0];
        req.HTTPMethod = @"POST";
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"language": lang} options:0 error:nil];
        [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            (void)data; (void)resp; (void)err;
        }] resume];
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadSpecifiers];
    });
}

- (id)readLockQueueCount:(id)specifier {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];
    id val = [defaults objectForKey:@"lockQueueCount"];
    if (val == nil) return @"5";
    NSInteger n = [val integerValue];
    if (n < 0) n = 0;
    if (n > 10) n = 10;
    return [NSString stringWithFormat:@"%ld", (long)n];
}

- (void)setLockQueueCount:(id)value specifier:(id)specifier {
    NSInteger n = [value integerValue];
    if (n < 0) n = 0;
    if (n > 10) n = 10;
    NSString *strVal = [NSString stringWithFormat:@"%ld", (long)n];
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];
    [defaults setObject:strVal forKey:@"lockQueueCount"];
    [defaults synchronize];

    NSString *port = [self configuredPort];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%@/api/lock-queue-count", port]];
    if (url) {
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:3.0];
        req.HTTPMethod = @"POST";
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"lockQueueCount": @(n)} options:0 error:nil];
        [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            (void)data; (void)resp; (void)err;
        }] resume];
    }
}

- (id)tweakVersion:(id)specifier {
    NSString *ver = [[NSBundle bundleForClass:[self class]] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return ver.length ? [NSString stringWithFormat:@"v%@", ver] : @"v1.5.7";
}

- (NSString *)configuredPort {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:kPrefsSuite];
    NSString *port = [[defaults stringForKey:@"port"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (port.length == 0 || [port integerValue] <= 0) {
        return @"3006";
    }
    return port;
}

- (int)runHelperWithArg:(NSString *)arg {
    const char *ctlPath = "/var/jb/usr/bin/ytmremote-ctl";
    char *argv[] = { (char *)ctlPath, (char *)arg.UTF8String, NULL };
    pid_t pid = 0;
    int status = 0;
    int rc = posix_spawn(&pid, ctlPath, NULL, NULL, argv, environ);
    if (rc != 0) return rc;
    waitpid(pid, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}

- (void)showAlertTitle:(NSString *)title message:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)startServer {
    int rc = [self runHelperWithArg:@"start"];
    BOOL en = [self isEnglish];
    if (rc == 0) {
        [self showAlertTitle:@"YouTube Music Remote"
                     message:en ? @"Server started successfully." : @"Đã bật server thành công."];
    } else {
        [self showAlertTitle:@"YouTube Music Remote"
                     message:en
                        ? [NSString stringWithFormat:@"Server may already be running or returned an error (code %d). Tap 'Check Server Status'.", rc]
                        : [NSString stringWithFormat:@"Server có thể đã chạy sẵn hoặc gặp lỗi (mã %d). Hãy bấm 'Kiểm tra trạng thái Server'.", rc]];
    }
}

- (void)stopServer {
    int rc = [self runHelperWithArg:@"stop"];
    BOOL en = [self isEnglish];
    if (rc == 0) {
        [self showAlertTitle:@"YouTube Music Remote"
                     message:en ? @"Server stopped." : @"Đã tắt server."];
    } else {
        [self showAlertTitle:@"YouTube Music Remote"
                     message:en
                        ? [NSString stringWithFormat:@"Server may already be stopped (code %d).", rc]
                        : [NSString stringWithFormat:@"Server có thể đã tắt sẵn (mã %d).", rc]];
    }
}

- (void)checkServerStatus {
    NSString *port = [self configuredPort];
    BOOL en = [self isEnglish];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%@/api/network", port]];
    NSURLRequest *req = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:3.0];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err || !data) {
            [self showAlertTitle:en ? @"Server Status" : @"Trạng thái Server"
                         message:en
                            ? [NSString stringWithFormat:@"Server is STOPPED on port %@.", port]
                            : [NSString stringWithFormat:@"Server đang TẮT trên cổng %@.", port]];
            return;
        }
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSDictionary *preferred = [json isKindOfClass:[NSDictionary class]] ? json[@"preferred"] : nil;
        NSString *remoteUrl = [preferred isKindOfClass:[NSDictionary class]] ? preferred[@"url"] : nil;
        NSString *msg;
        if (en) {
            msg = remoteUrl.length
                ? [NSString stringWithFormat:@"Server is RUNNING (port %@).\nRemote URL:\n%@", port, remoteUrl]
                : [NSString stringWithFormat:@"Server is RUNNING on port %@.", port];
        } else {
            msg = remoteUrl.length
                ? [NSString stringWithFormat:@"Server đang CHẠY (cổng %@).\nLink Remote:\n%@", port, remoteUrl]
                : [NSString stringWithFormat:@"Server đang CHẠY trên cổng %@.", port];
        }
        [self showAlertTitle:en ? @"Server Status" : @"Trạng thái Server" message:msg];
    }] resume];
}

- (void)openPlayerInSafari {
    NSString *port = [self configuredPort];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%@/player", port]];
    if (url) {
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    }
}

- (void)restartSafari {
    const char *killall = access("/var/jb/usr/bin/killall", X_OK) == 0 ? "/var/jb/usr/bin/killall" : "/usr/bin/killall";
    char *argv[] = { (char *)killall, "-9", "MobileSafari", NULL };
    pid_t pid = 0;
    posix_spawn(&pid, killall, NULL, NULL, argv, environ);
    BOOL en = [self isEnglish];
    [self showAlertTitle:en ? @"Safari Restarted" : @"Đã khởi động lại Safari"
                 message:en ? @"Reopen Safari to apply the new settings." : @"Mở lại Safari để áp dụng cài đặt mới."];
}

@end
