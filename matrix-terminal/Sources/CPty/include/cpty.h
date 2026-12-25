// Starts a program on a new pseudo-terminal. It is C because only async-signal-safe
// calls are allowed between fork and exec, which Swift cannot promise.
#ifndef CPTY_H
#define CPTY_H
#include <sys/types.h>

typedef struct {
    unsigned short cols, rows, width_px, height_px;
} cpty_size;

// Returns the child's pid and stores the non-blocking master descriptor, or returns -1 with errno set.
pid_t cpty_spawn(const char *path, char *const argv[], char *const envp[], const char *cwd,
                 cpty_size size, int *master);
int cpty_resize(int master, cpty_size size);
#endif
