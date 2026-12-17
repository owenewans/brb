import fcntl
import os
import re
import select
import sys
import termios
import time


def cursor(fd):
    saved = termios.tcgetattr(fd)
    attrs = saved.copy()
    attrs[3] &= ~(termios.ICANON | termios.ECHO)
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    try:
        if fcntl.ioctl(fd, termios.FIONREAD, bytes(4)) != bytes(4):
            return None
        os.write(fd, b"\x1b[6n")
        deadline = time.monotonic() + 0.06
        reply = bytearray()
        while len(reply) < 16:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([fd], [], [], remaining)[0]:
                break
            reply += os.read(fd, 1)
            if len(reply) <= 2 and not b"\x1b[".startswith(reply):
                break
            if reply.endswith(b"R"):
                match = re.fullmatch(rb"\x1b\[([1-9]\d*);([1-9]\d*)R", reply)
                if match:
                    return tuple(map(int, match.groups()))
                break
    finally:
        termios.tcsetattr(fd, termios.TCSANOW, saved)


def main(args):
    fd = os.open("/dev/tty", os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    try:
        rows, cols = termios.tcgetwinsize(fd)
        position = cursor(fd)
        if position is None:
            return
        row, col = position
        if args:
            if tuple(map(int, args)) == (rows, cols, row, col):
                os.write(fd, b"\r\n")
        elif rows > 1 and col == 1:
            if row == rows:
                # leave room to distinguish output from a stationary cursor
                os.write(fd, b"\r\n\x1b[A")
                row -= 1
            print(rows, cols, row, col, sep="\n")
    finally:
        os.close(fd)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (OSError, termios.error, KeyboardInterrupt):
        pass
