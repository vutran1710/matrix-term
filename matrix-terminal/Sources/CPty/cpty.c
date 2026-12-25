// See include/cpty.h.
#include "cpty.h"
#include <fcntl.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>
#include <util.h>

static struct winsize winsize_of(cpty_size s) {
    return (struct winsize){.ws_row = s.rows, .ws_col = s.cols, .ws_xpixel = s.width_px, .ws_ypixel = s.height_px};
}

pid_t cpty_spawn(const char *path, char *const argv[], char *const envp[], const char *cwd,
                 cpty_size size, int *master) {
    struct winsize ws = winsize_of(size);
    // IUTF8 makes the kernel's line editing erase a whole accented letter, not one byte of it.
    struct termios tio = {
        .c_iflag = ICRNL | IXON | IXANY | IMAXBEL | BRKINT | IUTF8,
        .c_oflag = OPOST | ONLCR,
        .c_cflag = CREAD | CS8 | HUPCL,
        .c_lflag = ICANON | ISIG | IEXTEN | ECHO | ECHOE | ECHOK | ECHOKE | ECHOCTL,
        .c_cc = {[VEOF] = 4, [VEOL] = 255, [VEOL2] = 255, [VERASE] = 127, [VWERASE] = 23, [VKILL] = 21,
                 [VREPRINT] = 18, [VINTR] = 3, [VQUIT] = 28, [VSUSP] = 26, [VDSUSP] = 25, [VSTART] = 17,
                 [VSTOP] = 19, [VLNEXT] = 22, [VDISCARD] = 15, [VMIN] = 1, [VTIME] = 0, [VSTATUS] = 20},
    };
    cfsetspeed(&tio, B38400);

    pid_t pid = forkpty(master, NULL, &tio, &ws);
    if (pid == 0) {
        for (int s = 1; s < NSIG; s++) signal(s, SIG_DFL);
        sigset_t none;
        sigemptyset(&none);
        sigprocmask(SIG_SETMASK, &none, NULL);
        for (int fd = 3, max = getdtablesize(); fd < max && fd < 4096; fd++) close(fd);
        if (chdir(cwd) != 0) chdir("/");
        execve(path, argv, envp);
        _exit(127);
    }
    if (pid > 0) {
        fcntl(*master, F_SETFL, O_NONBLOCK);
        fcntl(*master, F_SETFD, FD_CLOEXEC);
    }
    return pid;
}

int cpty_resize(int master, cpty_size size) {
    struct winsize ws = winsize_of(size);
    return ioctl(master, TIOCSWINSZ, &ws);
}
