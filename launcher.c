// Tiny launcher so macOS gives Full Disk Access to "Muru Organizer.app" itself.
// Python runs as a child process, so macOS treats this app as the one asking.
#include <spawn.h>
#include <sys/wait.h>
#include <stdio.h>
extern char **environ;
#ifndef PY
#error "build with -DPY=... -DSCRIPT=..."
#endif
int main(int argc, char **argv) {
    char *args[argc + 3];
    args[0] = PY; args[1] = SCRIPT;
    int n = 2;
    if (argc == 1) args[n++] = "run";
    for (int i = 1; i < argc; i++) args[n++] = argv[i];
    args[n] = NULL;
    pid_t pid; int status = 1;
    if (posix_spawn(&pid, PY, NULL, NULL, args, environ) != 0) {
        perror("Muru Organizer: could not start Python");
        return 1;
    }
    waitpid(pid, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
