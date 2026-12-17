package main

import (
	"fmt"
	"regexp"
	"strconv"
	"syscall"
	"time"
	"unsafe"
)

// promptSpacing keeps a command's output apart from the next prompt. fish runs
// it before a command, with no arguments: it prints where the cursor is (and
// makes room on the last row); and after, with that position: if the cursor
// has not moved, the command printed nothing, and the prompt goes one row
// down. It runs twice per command, so it must start in a millisecond or two:
// that is why it is here and not a script.
func promptSpacing(args []string) {
	fd, err := syscall.Open("/dev/tty", syscall.O_RDWR|syscall.O_NOCTTY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return
	}
	defer syscall.Close(fd)
	var ws struct{ rows, cols, x, y uint16 }
	if ioctl(fd, syscall.TIOCGWINSZ, unsafe.Pointer(&ws)) != nil {
		return
	}
	rows, cols := int(ws.rows), int(ws.cols)
	row, col, ok := cursorAt(fd)
	if !ok {
		return
	}
	if len(args) == 4 {
		if fmt.Sprintf("%d %d %d %d", rows, cols, row, col) == args[0]+" "+args[1]+" "+args[2]+" "+args[3] {
			syscall.Write(fd, []byte("\r\n"))
		}
		return
	}
	if rows > 1 && col == 1 {
		if row == rows {
			// room to tell the output from a cursor that stayed put
			syscall.Write(fd, []byte("\r\n\x1b[A"))
			row--
		}
		fmt.Printf("%d\n%d\n%d\n%d\n", rows, cols, row, col)
	}
}

var cursorReply = regexp.MustCompile(`^\x1b\[([1-9][0-9]*);([1-9][0-9]*)R$`)

// cursorAt asks the terminal where the cursor is. Not when the person has
// already typed ahead: the answer would get mixed with their keys.
func cursorAt(fd int) (row, col int, ok bool) {
	var saved syscall.Termios
	if ioctl(fd, syscall.TCGETS, unsafe.Pointer(&saved)) != nil {
		return
	}
	quiet := saved
	quiet.Lflag &^= syscall.ICANON | syscall.ECHO
	if ioctl(fd, syscall.TCSETS, unsafe.Pointer(&quiet)) != nil {
		return
	}
	defer ioctl(fd, syscall.TCSETS, unsafe.Pointer(&saved))
	var pending int32
	if ioctl(fd, syscall.TIOCINQ, unsafe.Pointer(&pending)) != nil || pending != 0 {
		return
	}
	syscall.Write(fd, []byte("\x1b[6n"))
	deadline := time.Now().Add(60 * time.Millisecond)
	reply := make([]byte, 0, 16)
	b := make([]byte, 1)
	for len(reply) < 16 {
		left := time.Until(deadline)
		if left <= 0 {
			return
		}
		var set syscall.FdSet
		set.Bits[fd/64] |= 1 << (uint(fd) % 64)
		tv := syscall.NsecToTimeval(left.Nanoseconds())
		if n, err := syscall.Select(fd+1, &set, nil, nil, &tv); err != nil || n == 0 {
			if err == syscall.EINTR {
				continue
			}
			return
		}
		if n, _ := syscall.Read(fd, b); n != 1 {
			continue
		}
		reply = append(reply, b[0])
		if len(reply) <= 2 && string(reply) != "\x1b["[:len(reply)] {
			return
		}
		if b[0] == 'R' {
			m := cursorReply.FindSubmatch(reply)
			if m == nil {
				return
			}
			row, _ = strconv.Atoi(string(m[1]))
			col, _ = strconv.Atoi(string(m[2]))
			return row, col, true
		}
	}
	return
}
