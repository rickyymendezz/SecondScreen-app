package main

import (
	"net"
	"runtime"
	"syscall"
	"time"
	"unsafe"
)

var kernel32 = syscall.NewLazyDLL("kernel32.dll")

// Both Apple Devices from the Microsoft Store and iTunes answer here.
func dialMux() (net.Conn, error) { return net.DialTimeout("tcp", "127.0.0.1:27015", 2*time.Second) }

// alreadyRunning claims a name that Windows gives up again when this program
// ends. Two copies would keep taking the iPad from each other.
func alreadyRunning() bool {
	name, _ := syscall.UTF16PtrFromString(`Local\SecondScreen`)
	_, _, err := kernel32.NewProc("CreateMutexW").Call(0, 0, uintptr(unsafe.Pointer(name)))
	return err == syscall.ERROR_ALREADY_EXISTS
}

// memoryInUse is how much memory this program has for itself, in MB.
func memoryInUse() float64 {
	counters := struct {
		size, pageFaults                                                     uint32
		peakWorkingSet, workingSet, peakPaged, paged, peakNonPaged, nonPaged uintptr
		pagefile, peakPagefile                                               uintptr
	}{}
	counters.size = uint32(unsafe.Sizeof(counters))
	process, _ := syscall.GetCurrentProcess()
	kernel32.NewProc("K32GetProcessMemoryInfo").Call(uintptr(process), uintptr(unsafe.Pointer(&counters)), uintptr(counters.size))
	return float64(counters.pagefile) / 1e6
}

// keepAwake stops the PC from going to sleep and its screen from turning off,
// because nobody may touch the PC while playing on the iPad. It lasts until the
// returned function runs on the same goroutine: Windows ties it to the thread.
func keepAwake() (end func()) {
	const continuous, systemRequired, displayRequired = 0x80000000, 1, 2
	set := kernel32.NewProc("SetThreadExecutionState").Call
	runtime.LockOSThread()
	set(continuous | systemRequired | displayRequired)
	return func() {
		set(continuous)
		runtime.UnlockOSThread()
	}
}
