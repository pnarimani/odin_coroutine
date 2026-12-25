#+private
package co

// Windows has stacks to switch between built in, which also keeps debuggers and stack growth working.

import win32 "core:sys/windows"

Fiber :: struct {
	handle:     rawptr,
	stack_size: uint,
}

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
	CreateFiberEx :: proc(commit_size, reserve_size: win32.SIZE_T, flags: win32.DWORD, start: win32.LPFIBER_START_ROUTINE, parameter: rawptr) -> rawptr ---
	IsThreadAFiber :: proc() -> win32.BOOL ---
}

// GetCurrentFiber is not exported by any library: C compilers read it from the thread's information
// block, where FiberData is at 0x20 on x64.
current_fiber_handle :: asm() -> (handle: rawptr) [handle = %rax, #volatile] {
	mov handle, [%gs:0x20]
}

fiber_create :: proc(f: ^Fiber, stack_size: int) -> bool {
	f.stack_size = uint(stack_size)
	f.handle     = CreateFiberEx(0, f.stack_size, 0, fiber_main, nil)
	return f.handle != nil
}

fiber_main :: proc "system" (_: rawptr) {
	coroutine_main()
}

// Makes the next switch enter `coroutine_main` from the start.
fiber_reset :: proc(f: ^Fiber) {
	win32.DeleteFiber(f.handle)
	ok := fiber_create(f, int(f.stack_size))
	assert(ok, "out of memory for a coroutine stack")
}

fiber_destroy :: proc(f: ^Fiber) {
	win32.DeleteFiber(f.handle)
	f^ = {}
}

// The thread may be a fiber already, made one by other code or for another co.State.
fiber_from_thread :: proc(f: ^Fiber) {
	if f.handle != nil {
		return
	}
	if IsThreadAFiber() {
		f.handle = current_fiber_handle()
		return
	}
	f.handle = win32.ConvertThreadToFiber(nil)
	assert(f.handle != nil, "could not turn this thread into a fiber")
}

fiber_switch :: proc "contextless" (from, to: ^Fiber) {
	win32.SwitchToFiber(to.handle)
}
