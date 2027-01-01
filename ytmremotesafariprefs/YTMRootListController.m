#import "YTMRootListController.h"
#import <UIKit/UIKit.h>
#import <spawn.h>
#import <sys/wait.h>

extern char **environ;

static NSString *const kPrefsSuite = @"com.youtubemusicremote.safari";

@implementation YTMRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (id)tweakVersion:(id)specifier {
    NSString *ver = [[NSBundle bundleForClass:[self class]] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return ver.length ? [NSString stringWithFormat:@"v%@", ver] : @"v1.2.2";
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
    if (rc == 0) {
        [self showAlertTitle:@"YouTube Music Remote" message:@"Đã bật server thành công."];
    } else {
        [self showAlertTitle:@"YouTube Music Remote"
                     message:[NSString stringWithFormat:@"Server có thể đã chạy sẵn hoặc gặp lỗi (mã %d). Hãy bấm 'Kiểm tra trạng thái Server'.", rc]];
    }
}

- (void)stopServer {
    int rc = [self runHelperWithArg:@"stop"];
    if (rc == 0) {
        [self showAlertTitle:@"YouTube Music Remote" message:@"Đã tắt server."];
    } else {
        [self showAlertTitle:@"YouTube Music Remote"
                     message:[NSString stringWithFormat:@"Server có thể đã tắt sẵn (mã %d).", rc]];
    }
}

- (void)checkServerStatus {
    NSString *port = [self configuredPort];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%@/api/network", port]];
    NSURLRequest *req = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:3.0];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err || !data) {
            [self showAlertTitle:@"Trạng thái Server"
                         message:[NSString stringWithFormat:@"Server đang TẮT trên cổng %@.", port]];
            return;
        }
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSDictionary *preferred = [json isKindOfClass:[NSDictionary class]] ? json[@"preferred"] : nil;
        NSString *remoteUrl = [preferred isKindOfClass:[NSDictionary class]] ? preferred[@"url"] : nil;
        NSString *msg = remoteUrl.length
            ? [NSString stringWithFormat:@"Server đang CHẠY (cổng %@).\nLink Remote:\n%@", port, remoteUrl]
            : [NSString stringWithFormat:@"Server đang CHẠY trên cổng %@.", port];
        [self showAlertTitle:@"Trạng thái Server" message:msg];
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
    [self showAlertTitle:@"Đã khởi động lại Safari" message:@"Mở lại Safari để áp dụng cài đặt mới."];
}

@end
