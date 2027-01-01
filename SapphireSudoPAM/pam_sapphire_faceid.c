//
//  pam_sapphire_faceid.c
//  Sapphire
//
//  Created by Shariq Charolia on 2026-12-19
//
//  PAM module that lets sudo accept Face ID from Sapphire instead of a password.
//
//  Installed by Sapphire as /Library/Sapphire/pam_sapphire_faceid.so and listed first in
//  /etc/pam.d/sudo_local as `auth sufficient`. Any failure here (Sapphire not running, no match,
//  user typed a password instead) returns a non-success code, and sudo goes on to the usual
//  password prompt.
//
//  sudo runs as root and this module decides whether it gets root without a password, so the
//  other end of the socket must prove it is Sapphire: the peer must run as the user being
//  authenticated and pass a code-signing requirement for Sapphire's bundle ID and team, checked
//  on the audit token (immune to pid reuse). Anyone can create a socket at the path; only a
//  correctly signed Sapphire of that user is believed.
//
//  With the `touchid` argument (Face ID and Touch ID chosen together), Sapphire shows its own Touch ID
//  prompt while the camera looks for a face, and whichever matches first answers. If Sapphire isn't
//  running, the request goes to the system's pam_tid.so so Touch ID still works on its own.
//
//  Protocol (lines):
//    module  → Sapphire: "SAPPHIRE-SUDO 1", "user <name>", "command <argv>", ["touchid 1"], "end"
//    Sapphire → module : "OK" (approved) | "MATCH <return|space|either>" (face matched, needs that key)
//                        | "NO <reason>"
//    after MATCH the module asks on the terminal for Return or Space, then sends "CONFIRM" (one of them
//    pressed) or "CANCEL" (anything else), and Sapphire answers "OK" only if it saw that key on a
//    physical keyboard.
//

#include <dlfcn.h>
#include <security/pam_appl.h>
#include <security/pam_modules.h>
#include <security/openpam.h>
#include <Security/Security.h>
#include <CoreFoundation/CoreFoundation.h>
#include <bsm/libbsm.h>
#include <crt_externs.h>
#include <errno.h>
#include <poll.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <termios.h>
#include <fcntl.h>
#include <unistd.h>

#ifndef SAPPHIRE_PAM_REQUIREMENT
#define SAPPHIRE_PAM_REQUIREMENT \
    "anchor apple generic and identifier \"com.cshariq.sapphire\" and certificate leaf[subject.OU] = \"KVQFWJ7C7S\""
#endif

#define SOCKET_SUBPATH "/Library/Application Support/Sapphire/faceid-sudo.sock"
/// Longest wait for Sapphire's answer: the Face ID scan, or the physical-Return check.
#define REPLY_TIMEOUT_MS 45000
#define CONNECT_TIMEOUT_MS 1500

static long long now_ms(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (long long)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

static int write_all(int fd, const char *text) {
    size_t left = strlen(text);
    while (left > 0) {
        ssize_t n = write(fd, text, left);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        text += n;
        left -= (size_t)n;
    }
    return 0;
}

/// Reads one line (without the newline) within `timeout_ms`. Returns 0 on success.
static int read_line(int fd, char *buf, size_t size, int timeout_ms) {
    size_t used = 0;
    long long deadline = now_ms() + timeout_ms;
    while (used + 1 < size) {
        long long remaining = deadline - now_ms();
        if (remaining <= 0) return -1;
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        int ready = poll(&pfd, 1, (int)remaining);
        if (ready < 0 && errno == EINTR) continue;
        if (ready <= 0) return -1;
        char c;
        ssize_t n = read(fd, &c, 1);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return -1;
        if (c == '\n') {
            buf[used] = '\0';
            return 0;
        }
        buf[used++] = c;
    }
    return -1;
}

/// True when the socket's peer runs as `uid` and is signed as Sapphire.
static int peer_is_sapphire(int fd, uid_t uid) {
    audit_token_t token;
    socklen_t length = sizeof(token);
    if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) != 0 || length != sizeof(token)) return 0;
    if (audit_token_to_euid(token) != uid) return 0;

    int trusted = 0;
    CFDataRef tokenData = CFDataCreate(NULL, (const UInt8 *)&token, sizeof(token));
    const void *keys[] = { kSecGuestAttributeAudit };
    const void *values[] = { tokenData };
    CFDictionaryRef attributes = CFDictionaryCreate(NULL, keys, values, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    SecCodeRef code = NULL;
    SecRequirementRef requirement = NULL;
    if (tokenData && attributes
        && SecCodeCopyGuestWithAttributes(NULL, attributes, kSecCSDefaultFlags, &code) == errSecSuccess
        && SecRequirementCreateWithString(CFSTR(SAPPHIRE_PAM_REQUIREMENT), kSecCSDefaultFlags, &requirement) == errSecSuccess
        && SecCodeCheckValidity(code, kSecCSDefaultFlags, requirement) == errSecSuccess) {
        trusted = 1;
    }
    if (requirement) CFRelease(requirement);
    if (code) CFRelease(code);
    if (attributes) CFRelease(attributes);
    if (tokenData) CFRelease(tokenData);
    return trusted;
}

static int connect_to_sapphire(const struct passwd *pw) {
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    int written = snprintf(address.sun_path, sizeof(address.sun_path), "%s%s", pw->pw_dir, SOCKET_SUBPATH);
    if (written <= 0 || (size_t)written >= sizeof(address.sun_path)) return -1;

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct timeval timeout = { .tv_sec = CONNECT_TIMEOUT_MS / 1000, .tv_usec = (CONNECT_TIMEOUT_MS % 1000) * 1000 };
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    int nosigpipe = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, sizeof(nosigpipe));
    if (connect(fd, (struct sockaddr *)&address, sizeof(address)) != 0 || !peer_is_sapphire(fd, pw->pw_uid)) {
        close(fd);
        return -1;
    }
    return fd;
}

/// sudo's own argv, one line, control characters replaced, for Sapphire to show.
static void describe_command(char *out, size_t size) {
    out[0] = '\0';
    int argc = *_NSGetArgc();
    char **argv = *_NSGetArgv();
    size_t used = 0;
    for (int i = 0; i < argc && argv[i] && used + 1 < size; i++) {
        if (i > 0) out[used++] = ' ';
        for (const char *c = argv[i]; *c && used + 1 < size; c++) {
            out[used++] = ((unsigned char)*c < 0x20 || *c == 0x7f) ? '?' : *c;
        }
    }
    out[used] = '\0';
}

enum key_result { KEY_CONFIRM, KEY_CANCEL, KEY_TYPED, KEY_SAPPHIRE };

/// Waits on the terminal for the confirm key (Return and/or Space), reading keys one at a time with
/// echo off. Anything else starts a password (finished by Return, put in `typed`); Escape or
/// Control-C cancels.
/// Returns KEY_SAPPHIRE if Sapphire closes the socket or answers first. Without a terminal there is
/// no one to press a key, so it cancels.
static enum key_result wait_for_key(int sock, int accept_return, int accept_space, char *typed, size_t size) {
    typed[0] = '\0';
    int tty = open("/dev/tty", O_RDWR | O_NOCTTY | O_CLOEXEC);
    if (tty < 0) return KEY_CANCEL;
    struct termios saved, raw;
    if (tcgetattr(tty, &saved) != 0) {
        close(tty);
        return KEY_CANCEL;
    }
    raw = saved;
    raw.c_lflag &= ~(ICANON | ECHO | ISIG | IEXTEN);
    raw.c_iflag &= ~(ICRNL);
    raw.c_cc[VMIN] = 1;
    raw.c_cc[VTIME] = 0;
    // TCSAFLUSH drops anything typed before this prompt, so an early Return can't count.
    if (tcsetattr(tty, TCSAFLUSH, &raw) != 0) {
        close(tty);
        return KEY_CANCEL;
    }
    const char *prompt = accept_return && accept_space
        ? "Face ID recognized you. Press Return or Space to continue, or type your password: "
        : accept_space ? "Face ID recognized you. Press Space to continue, or type your password: "
                       : "Face ID recognized you. Press Return to continue, or type your password: ";
    write_all(tty, prompt);

    enum key_result result = KEY_CANCEL;
    size_t used = 0;
    long long deadline = now_ms() + REPLY_TIMEOUT_MS;
    for (;;) {
        long long remaining = deadline - now_ms();
        if (remaining <= 0) break;
        struct pollfd fds[2] = { { .fd = tty, .events = POLLIN }, { .fd = sock, .events = POLLIN } };
        int ready = poll(fds, 2, (int)remaining);
        if (ready < 0 && errno == EINTR) continue;
        if (ready <= 0) break;
        if (fds[1].revents) {
            result = KEY_SAPPHIRE;
            break;
        }
        unsigned char c;
        ssize_t n = read(tty, &c, 1);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        if (c == 0x03 || c == 0x1b) break; // Control-C, Escape
        if (used == 0 && (((c == '\r' || c == '\n') && accept_return) || (c == ' ' && accept_space))) {
            result = KEY_CONFIRM;
            break;
        }
        // With Space as the key, an empty Return just isn't a confirmation; keep waiting.
        if (used == 0 && (c == '\r' || c == '\n')) continue;
        if (c == '\r' || c == '\n') {
            result = KEY_TYPED;
            break;
        }
        if (c == 0x7f || c == 0x08) {
            if (used > 0) used--;
        } else if (used + 1 < size) {
            typed[used++] = (char)c;
        }
    }
    typed[used] = '\0';
    if (result != KEY_TYPED) memset(typed, 0, size);
    tcsetattr(tty, TCSAFLUSH, &saved);
    write_all(tty, "\n");
    close(tty);
    return result;
}

#define SYSTEM_TOUCH_ID_MODULE "/usr/lib/pam/pam_tid.so.2"

typedef int (*pam_authenticate_fn)(pam_handle_t *, int, int, const char **);

/// Sapphire isn't there to run Touch ID, so let the system's own Touch ID module do it, exactly as
/// if `auth sufficient pam_tid.so` were the line in sudo_local.
static int system_touch_id(pam_handle_t *pamh, int flags) {
    void *module = dlopen(SYSTEM_TOUCH_ID_MODULE, RTLD_NOW | RTLD_LOCAL);
    if (module == NULL) return PAM_IGNORE;
    pam_authenticate_fn authenticate = (pam_authenticate_fn)dlsym(module, "pam_sm_authenticate");
    const char *no_arguments[] = { NULL };
    int result = authenticate ? authenticate(pamh, flags, 0, no_arguments) : PAM_IGNORE;
    dlclose(module);
    return result;
}

static int approve(pam_handle_t *pamh, int flags, const struct passwd *pw, const char *user, int touch_id) {
    int fd = connect_to_sapphire(pw);
    if (fd < 0) return touch_id ? system_touch_id(pamh, flags) : PAM_IGNORE;

    char command[512];
    describe_command(command, sizeof(command));
    char request[1024];
    snprintf(request, sizeof(request), "SAPPHIRE-SUDO 1\nuser %s\ncommand %s\n%send\n",
             user, command, touch_id ? "touchid 1\n" : "");
    if (write_all(fd, request) != 0) {
        close(fd);
        return PAM_IGNORE;
    }
    const char *label = touch_id ? "Face ID or Touch ID" : "Face ID";
    if (!(flags & PAM_SILENT)) {
        pam_info(pamh, touch_id ? "Face ID or Touch ID: look at your Mac or touch the sensor (Control-C to cancel)..."
                                : "Face ID: look at your Mac (Control-C to cancel)...");
    }

    int result = PAM_AUTH_ERR;
    char reply[256];
    if (read_line(fd, reply, sizeof(reply), REPLY_TIMEOUT_MS) != 0) {
        // Sapphire went away or never answered: let the password prompt take over.
    } else if (strcmp(reply, "OK") == 0) {
        result = PAM_SUCCESS;
    } else if (strncmp(reply, "MATCH", 5) == 0) {
        // "MATCH" alone (older Sapphire) or "MATCH either" accept both keys.
        const char *keys = reply[5] == ' ' ? reply + 6 : "either";
        int accept_return = strcmp(keys, "space") != 0;
        int accept_space = strcmp(keys, "return") != 0;
        char typed[512];
        enum key_result key = wait_for_key(fd, accept_return, accept_space, typed, sizeof(typed));
        if (key == KEY_CONFIRM) {
            if (write_all(fd, "CONFIRM\n") == 0 && read_line(fd, reply, sizeof(reply), REPLY_TIMEOUT_MS) == 0) {
                if (strcmp(reply, "OK") == 0) {
                    result = PAM_SUCCESS;
                } else if (strncmp(reply, "NO ", 3) == 0 && !(flags & PAM_SILENT)) {
                    pam_info(pamh, "%s: %s", label, reply + 3);
                }
            }
        } else if (key != KEY_SAPPHIRE) {
            write_all(fd, "CANCEL\n");
            // A typed password goes to the next module (pam_opendirectory) instead of being asked again.
            if (key == KEY_TYPED && typed[0] != '\0') pam_set_item(pamh, PAM_AUTHTOK, typed);
        }
        memset(typed, 0, sizeof(typed));
    } else if (strncmp(reply, "NO ", 3) == 0 && !(flags & PAM_SILENT)) {
        pam_info(pamh, "%s: %s", label, reply + 3);
    }
    close(fd);
    return result;
}

PAM_EXTERN int pam_sm_authenticate(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    int touch_id = 0;
    for (int i = 0; i < argc; i++) {
        if (argv[i] && strcmp(argv[i], "touchid") == 0) touch_id = 1;
    }
    const char *user = NULL;
    if (pam_get_user(pamh, &user, NULL) != PAM_SUCCESS || user == NULL || user[0] == '\0') return PAM_IGNORE;
    // Sapphire's own sudo (installing or removing this module) answers with the saved password instead.
    if (getenv("SAPPHIRE_SUDO_FACEID_SKIP")) return PAM_IGNORE;
    // A remote session has nobody in front of the camera, and its owner can't press the Return key Sapphire
    // checks. Touch ID behaves there exactly as the system module would.
    if (getenv("SSH_CONNECTION") || getenv("SSH_TTY")) return touch_id ? system_touch_id(pamh, flags) : PAM_IGNORE;

    struct passwd *pw = getpwnam(user);
    if (pw == NULL || pw->pw_dir == NULL) return PAM_IGNORE;
    return approve(pamh, flags, pw, user, touch_id);
}

PAM_EXTERN int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)pamh;
    (void)flags;
    (void)argc;
    (void)argv;
    return PAM_SUCCESS;
}
