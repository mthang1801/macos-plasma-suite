package main

import "unsafe"

// unsafePointer is for the one ioctl that takes a structure.
func unsafePointer(b []byte) unsafe.Pointer { return unsafe.Pointer(&b[0]) }
