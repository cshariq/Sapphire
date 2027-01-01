// Starts the user's shell for the notch terminal as its own "responsible process", so macOS asks
// for privacy permissions on the shell's behalf instead of lending it the ones granted to Sapphire.

#include <libgen.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern char **environ;
extern int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *attributes, int disclaim) __attribute__((weak_import));

int main(int argc, char **argv) {
    if (argc < 2 || argv[1][0] != '/') {
        fprintf(stderr, "usage: sapphire-terminal-shell /path/to/shell\n");
        return 64;
    }
    char copy[1024];
    char name[1024];
    if (strlcpy(copy, argv[1], sizeof(copy)) >= sizeof(copy)) return 64;
    snprintf(name, sizeof(name), "-%s", basename(copy));
    char *arguments[] = { name, NULL };

    posix_spawnattr_t attributes;
    if (responsibility_spawnattrs_setdisclaim != NULL && posix_spawnattr_init(&attributes) == 0) {
        if (posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETEXEC) == 0 &&
            responsibility_spawnattrs_setdisclaim(&attributes, 1) == 0) {
            posix_spawn(NULL, argv[1], NULL, &attributes, arguments, environ);
        }
    }
    execv(argv[1], arguments);
    perror(argv[1]);
    return 127;
}
