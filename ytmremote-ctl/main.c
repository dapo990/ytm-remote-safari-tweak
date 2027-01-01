#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <spawn.h>
#include <sys/wait.h>

extern char **environ;

static const char *PLIST_PATH = "/var/jb/Library/LaunchDaemons/com.youtubemusicremote.server.plist";

static int run_cmd(const char *path, char *const argv[]) {
    pid_t pid = 0;
    int status = 0;
    int rc = posix_spawn(&pid, path, NULL, NULL, argv, environ);
    if (rc != 0) return rc;
    waitpid(pid, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}

static const char *find_launchctl(void) {
    if (access("/var/jb/bin/launchctl", X_OK) == 0) return "/var/jb/bin/launchctl";
    return "/bin/launchctl";
}

int main(int argc, char *argv[]) {
    if (argc < 2) {
        fprintf(stderr, "Usage: ytmremote-ctl <start|stop|restart>\n");
        return 1;
    }

    setuid(0);
    setgid(0);

    const char *launchctl = find_launchctl();
    const char *cmd = argv[1];

    if (strcmp(cmd, "start") == 0) {
        char *args[] = { (char *)launchctl, "bootstrap", "system", (char *)PLIST_PATH, NULL };
        return run_cmd(launchctl, args);
    } else if (strcmp(cmd, "stop") == 0) {
        char *args[] = { (char *)launchctl, "bootout", "system", (char *)PLIST_PATH, NULL };
        return run_cmd(launchctl, args);
    } else if (strcmp(cmd, "restart") == 0) {
        char *stop_args[] = { (char *)launchctl, "bootout", "system", (char *)PLIST_PATH, NULL };
        run_cmd(launchctl, stop_args);
        usleep(300000);
        char *start_args[] = { (char *)launchctl, "bootstrap", "system", (char *)PLIST_PATH, NULL };
        return run_cmd(launchctl, start_args);
    }

    fprintf(stderr, "Unknown command: %s\n", cmd);
    return 1;
}
