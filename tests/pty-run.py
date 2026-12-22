#!/usr/bin/env python3
"""
pty-run.py: runs a command inside a pretend terminal and records its screen.

In plain words: some smoke-test checks must start omp.sh the way it runs when
you type it in a real terminal. On Linux the "script" program does that. The
"script" that ships with macOS cannot take keys from a pipe, so this small
program does the same job for it, using only what Python already has.

How to run it:
  pty-run.py <log file> <command> [arguments...]

What it does:
  - starts the command with a pretend terminal as its screen and keyboard;
  - writes everything the command prints to the log file, straight away, so
    another program can read the log while the command is still running;
  - passes the keys it reads on its own standard input to the command;
  - when its own input ends, sends the command an "end of input" (Ctrl+D),
    like "script" does;
  - stops when the command stops, and exits with the command's exit code.

It needs Python 3 and a system with pretend terminals (Linux, macOS, WSL).
It does not work in plain Windows, which is why the smoke test skips the checks
that need it when it is missing.
"""
import errno
import os
import pty
import select
import sys

BLOCK_SIZE = 4096
CTRL_D = b"\x04"


def read_block(file_descriptor):
    """Reads up to one block. Returns b"" when there is nothing more to read."""
    try:
        return os.read(file_descriptor, BLOCK_SIZE)
    except OSError as error:
        # Linux reports "the other side closed" as the error EIO, not as empty
        # data. Any other error is a real problem and is not hidden.
        if error.errno == errno.EIO:
            return b""
        raise


def send_to_command(terminal, data):
    """Types data into the command. Returns False if the command has already gone."""
    try:
        while data:
            written = os.write(terminal, data)
            data = data[written:]
    except OSError as error:
        # The command ended while we were typing (EIO on Linux, EPIPE on some
        # systems). That is normal at the end of a session; main() still collects
        # its exit code. Any other error is a real problem and is not hidden.
        if error.errno in (errno.EIO, errno.EPIPE):
            return False
        raise
    return True


def exit_code_of(wait_status):
    """Turns the status from waitpid into a normal exit code."""
    if os.WIFEXITED(wait_status):
        return os.WEXITSTATUS(wait_status)
    if os.WIFSIGNALED(wait_status):
        return 128 + os.WTERMSIG(wait_status)
    return 1


def copy_until_command_ends(terminal, log_file):
    """Copies the screen to the log and our keys to the command."""
    keys_input = sys.stdin.fileno()
    keys_are_open = True

    while True:
        watched = [terminal]
        if keys_are_open:
            watched.append(keys_input)
        ready, _, _ = select.select(watched, [], [])

        if terminal in ready:
            screen_text = read_block(terminal)
            if not screen_text:
                return
            log_file.write(screen_text)

        if keys_are_open and keys_input in ready:
            keys = read_block(keys_input)
            if keys:
                if not send_to_command(terminal, keys):
                    return
            else:
                keys_are_open = False
                if not send_to_command(terminal, CTRL_D):
                    return


def main():
    if len(sys.argv) < 3:
        sys.stderr.write("agent-airlock: usage: pty-run.py <log file> <command> [arguments...]\n")
        return 2

    log_path = sys.argv[1]
    command = sys.argv[2:]

    child_pid, terminal = pty.fork()
    if child_pid == 0:
        # This is the new process; it becomes the command.
        try:
            os.execvp(command[0], command)
        except OSError as error:
            sys.stderr.write("agent-airlock: could not start %s: %s\n" % (command[0], error))
            os._exit(127)

    # "buffering=0" writes every piece at once, so a reader of the log sees the
    # screen as it changes.
    with open(log_path, "wb", buffering=0) as log_file:
        copy_until_command_ends(terminal, log_file)

    _, wait_status = os.waitpid(child_pid, 0)
    return exit_code_of(wait_status)


sys.exit(main())
