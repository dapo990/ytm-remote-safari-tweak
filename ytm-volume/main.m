#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

@interface AVSystemController : NSObject
+ (instancetype)sharedAVSystemController;
- (BOOL)getVolume:(float *)volume forCategory:(NSString *)category;
- (BOOL)setVolumeTo:(float)volume forCategory:(NSString *)category;
- (BOOL)setActiveCategoryVolumeTo:(float)volume;
- (BOOL)getActiveCategoryVolume:(float *)volume andName:(NSString **)name;
@end

static id get_controller(void) {
    dlopen("/System/Library/PrivateFrameworks/MediaExperience.framework/MediaExperience", RTLD_NOW);
    dlopen("/System/Library/PrivateFrameworks/Celestial.framework/Celestial", RTLD_NOW);
    Class cls = NSClassFromString(@"AVSystemController");
    if (!cls || ![cls respondsToSelector:@selector(sharedAVSystemController)]) {
        return nil;
    }
    return [cls sharedAVSystemController];
}

static int clamp_percent(int val) {
    if (val < 0) return 0;
    if (val > 100) return 100;
    return val;
}

static int read_media_volume(id ctrl, int *outPercent) {
    float vol = -1.0f;
    BOOL ok = NO;
    if (ctrl) {
        if ([ctrl respondsToSelector:@selector(getVolume:forCategory:)]) {
            ok = [ctrl getVolume:&vol forCategory:@"Audio/Video"];
        }
        if (!ok && [ctrl respondsToSelector:@selector(getActiveCategoryVolume:andName:)]) {
            NSString *cat = nil;
            ok = [ctrl getActiveCategoryVolume:&vol andName:&cat];
        }
    }
    if (!ok || vol < 0.0f) {
        AVAudioSession *session = [AVAudioSession sharedInstance];
        vol = [session outputVolume];
        ok = (vol >= 0.0f && vol <= 1.0f);
    }
    if (!ok) {
        return 0;
    }
    if (vol < 0.0f) vol = 0.0f;
    if (vol > 1.0f) vol = 1.0f;
    *outPercent = clamp_percent((int)lroundf(vol * 100.0f));
    return 1;
}

static int write_media_volume(id ctrl, int percent) {
    if (!ctrl) return 0;
    percent = clamp_percent(percent);
    float target = (float)percent / 100.0f;
    BOOL ok = NO;
    if ([ctrl respondsToSelector:@selector(setVolumeTo:forCategory:)]) {
        ok = [ctrl setVolumeTo:target forCategory:@"Audio/Video"];
    }
    if (!ok && [ctrl respondsToSelector:@selector(setActiveCategoryVolumeTo:)]) {
        ok = [ctrl setActiveCategoryVolumeTo:target];
    }
    return ok ? 1 : 0;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        id ctrl = get_controller();
        const char *cmd = (argc >= 2) ? argv[1] : "get";

        if (strcmp(cmd, "daemon") == 0) {
            setvbuf(stdout, NULL, _IOLBF, 0);
            char line[128];
            while (fgets(line, sizeof(line), stdin) != NULL) {
                @autoreleasepool {
                    char *p = line;
                    while (*p == ' ' || *p == '\t') p++;
                    if (strncmp(p, "get", 3) == 0) {
                        int pct = 0;
                        if (read_media_volume(ctrl, &pct)) {
                            printf("%d\n", pct);
                        } else {
                            printf("ERR\n");
                        }
                        fflush(stdout);
                    } else if (strncmp(p, "set", 3) == 0) {
                        char *arg = p + 3;
                        while (*arg == ' ' || *arg == '\t') arg++;
                        char *endptr = NULL;
                        double raw = strtod(arg, &endptr);
                        if (endptr == arg) {
                            printf("ERR\n");
                        } else {
                            int target = clamp_percent((int)llround(raw));
                            if (write_media_volume(ctrl, target)) {
                                printf("%d\n", target);
                            } else {
                                printf("ERR\n");
                            }
                        }
                        fflush(stdout);
                    } else if (strncmp(p, "quit", 4) == 0 || strncmp(p, "exit", 4) == 0) {
                        break;
                    } else {
                        printf("ERR\n");
                        fflush(stdout);
                    }
                }
            }
            return 0;
        }

        if (strcmp(cmd, "get") == 0) {
            int pct = 0;
            if (!read_media_volume(ctrl, &pct)) {
                fprintf(stderr, "ytm-volume: failed to read media volume\n");
                return 1;
            }
            printf("%d\n", pct);
            return 0;
        }

        if (strcmp(cmd, "set") == 0) {
            if (argc < 3) {
                fprintf(stderr, "Usage: ytm-volume set <0-100>\n");
                return 2;
            }
            char *endptr = NULL;
            double raw = strtod(argv[2], &endptr);
            if (endptr == argv[2]) {
                fprintf(stderr, "ytm-volume: invalid volume value '%s'\n", argv[2]);
                return 2;
            }
            int target = clamp_percent((int)llround(raw));
            if (!write_media_volume(ctrl, target)) {
                fprintf(stderr, "ytm-volume: failed to set media volume\n");
                return 1;
            }
            int actual = target;
            read_media_volume(ctrl, &actual);
            printf("%d\n", actual);
            return 0;
        }

        if (strcmp(cmd, "up") == 0 || strcmp(cmd, "down") == 0) {
            int step = 5;
            if (argc >= 3) {
                step = atoi(argv[2]);
                if (step <= 0) step = 5;
            }
            int cur = 0;
            if (!read_media_volume(ctrl, &cur)) {
                fprintf(stderr, "ytm-volume: failed to read media volume\n");
                return 1;
            }
            int target = clamp_percent(strcmp(cmd, "up") == 0 ? (cur + step) : (cur - step));
            if (!write_media_volume(ctrl, target)) {
                fprintf(stderr, "ytm-volume: failed to set media volume\n");
                return 1;
            }
            int actual = target;
            read_media_volume(ctrl, &actual);
            printf("%d\n", actual);
            return 0;
        }

        fprintf(stderr, "Usage: ytm-volume [get | set <0-100> | up [step] | down [step]]\n");
        return 2;
    }
}
