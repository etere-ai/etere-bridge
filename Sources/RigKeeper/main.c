// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

// RigKeeper program arguments...
//
// Runs a program for as long as its own standard input stays open. The app
// holds the other end of that pipe: when the app quits, crashes or is killed,
// the system closes it, and the program goes with it. macOS has no way to ask
// for this directly, and a rigctld left behind would keep the serial port and
// a door to the transmitter.

#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <sys/event.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

static int gone(pid_t child) {
    int status = 0;
    waitpid(child, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}

int main(int argc, char **argv) {
    if (argc < 2) return 64;
    // A group for the two of them: if this process is killed, the app can still
    // reach the other one.
    setpgid(0, 0);
    int events = kqueue();
    struct kevent wanted[4];
    EV_SET(&wanted[0], STDIN_FILENO, EVFILT_READ, EV_ADD, 0, 0, 0);
    const int signals[] = {SIGTERM, SIGINT, SIGHUP};
    sigset_t defaults, none;
    sigemptyset(&defaults);
    sigemptyset(&none);
    for (int i = 0; i < 3; i++) {
        signal(signals[i], SIG_IGN);
        sigaddset(&defaults, signals[i]);
        EV_SET(&wanted[i + 1], signals[i], EVFILT_SIGNAL, EV_ADD, 0, 0, 0);
    }
    if (events < 0 || kevent(events, wanted, 4, 0, 0, 0) < 0) return 71;

    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t files;
    posix_spawnattr_init(&attributes);
    posix_spawnattr_setsigdefault(&attributes, &defaults);
    posix_spawnattr_setsigmask(&attributes, &none);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT);
    posix_spawn_file_actions_init(&files);
    posix_spawn_file_actions_addopen(&files, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addinherit_np(&files, STDOUT_FILENO);
    posix_spawn_file_actions_addinherit_np(&files, STDERR_FILENO);
    pid_t child;
    if (posix_spawn(&child, argv[1], &files, &attributes, argv + 1, environ) != 0) return 71;

    struct kevent exit_of_child, event;
    EV_SET(&exit_of_child, child, EVFILT_PROC, EV_ADD, NOTE_EXIT, 0, 0);
    // Too late to watch it: it has already finished.
    if (kevent(events, &exit_of_child, 1, 0, 0, 0) < 0) return gone(child);

    for (;;) {
        if (kevent(events, 0, 0, &event, 1, 0) < 1) continue;
        if (event.filter == EVFILT_PROC) return gone(child);
        if (event.filter == EVFILT_READ && !(event.flags & EV_EOF)) {
            char ignored[64];
            if (read(STDIN_FILENO, ignored, sizeof ignored) > 0) continue;
        }
        break;
    }

    // It closes the radio on SIGTERM, unless it is stuck waiting for one that
    // does not answer.
    close(STDIN_FILENO);
    kill(child, SIGTERM);
    struct timespec now = {0, 0}, pause = {0, 50 * 1000 * 1000};
    for (int i = 0; i < 40; i++) {
        struct kevent done;
        while (kevent(events, 0, 0, &done, 1, &now) > 0) {
            if (done.filter == EVFILT_PROC) return gone(child);
        }
        nanosleep(&pause, 0);
    }
    kill(child, SIGKILL);
    return gone(child);
}
