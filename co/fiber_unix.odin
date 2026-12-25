#+build !windows
#+private
package co

// macOS, iOS, Linux and Android: a stack of our own, and a few instructions to switch to it.

import "core:mem/virtual"

Fiber :: struct {
	saved_sp: rawptr, // Where to continue. Everything else is saved on the stack itself.
	is_new:   bool,   // Not entered yet, so there is nothing saved on the stack.
	memory:   []byte,
}

// The largest page size among the supported platforms.
PAGE_SIZE :: 16 * 1024

fiber_create :: proc(f: ^Fiber, stack_size: int) -> bool {
	usable := (stack_size + PAGE_SIZE - 1) &~ (PAGE_SIZE - 1)
	memory, err := virtual.reserve_and_commit(uint(PAGE_SIZE + usable))
	if err != nil {
		return false
	}
	// Stacks grow down. Make overflowing one crash instead of corrupting other memory.
	virtual.protect(raw_data(memory), PAGE_SIZE, virtual.Protect_No_Access)
	f.memory = memory
	fiber_reset(f)
	return true
}

// Makes the next switch enter `coroutine_main` from the start.
fiber_reset :: proc(f: ^Fiber) {
	f.saved_sp = rawptr(uintptr(raw_data(f.memory)) + uintptr(len(f.memory)))
	f.is_new   = true
}

fiber_destroy :: proc(f: ^Fiber) {
	virtual.release(raw_data(f.memory), uint(len(f.memory)))
	f^ = {}
}

fiber_from_thread :: proc(f: ^Fiber) {}

// Not inlined, so that callers treat it as an ordinary call that may overwrite registers.
fiber_switch :: #force_no_inline proc "contextless" (from, to: ^Fiber) {
	is_new := to.is_new
	to.is_new = false
	switch_stack(&from.saved_sp, to.saved_sp, uintptr(is_new))
}

// Saves the stack pointer, moves to the other stack, and continues where that one left off.
//
// The compiler saves the registers listed in #clobber around this. The two that it may not be able to
// save, because it can use them to address its own stack, are saved here.

when ODIN_ARCH == .arm64 {

	switch_stack :: asm(save_sp_to: ^rawptr, new_sp: rawptr, is_new: uintptr) [
		save_sp_to = %x0,
		new_sp     = %x1,
		is_new     = %x2,
		#volatile, #align_stack, #clobber memory, #clobber %x9,
		#preserve %x19, #preserve %x29,
		#clobber %x20, #clobber %x21, #clobber %x22, #clobber %x23, #clobber %x24,
		#clobber %x25, #clobber %x26, #clobber %x27, #clobber %x28, #clobber %x30,
		#clobber %v8,  #clobber %v9,  #clobber %v10, #clobber %v11,
		#clobber %v12, #clobber %v13, #clobber %v14, #clobber %v15,
	] {
		sub  %sp, %sp, 16
		stp  %x19, %x29, [%sp]
		mov  %x9, %sp
		str  %x9, [save_sp_to]

		mov  %sp, new_sp
		cbz  is_new, .carry_on
		mov  %x29, 0 // Ends stack traces here.
		bl   coroutine_main

	.carry_on:
		ldp  %x19, %x29, [%sp]
		add  %sp, %sp, 16
	}

} else when ODIN_ARCH == .amd64 {

	switch_stack :: asm(save_sp_to: ^rawptr, new_sp: rawptr, is_new: uintptr) [
		save_sp_to = %rdi,
		new_sp     = %rsi,
		is_new     = %rdx,
		#volatile, #align_stack, #clobber memory, #clobber %flags,
		#preserve %rbx, #preserve %rbp,
		#clobber %r12, #clobber %r13, #clobber %r14, #clobber %r15,
	] {
		push %rbx
		push %rbp
		mov  [save_sp_to], %rsp

		mov  %rsp, new_sp
		test is_new, is_new
		jz   .carry_on
		xor  %ebp, %ebp // Ends stack traces here.
		call coroutine_main

	.carry_on:
		pop  %rbp
		pop  %rbx
	}

} else {
	#panic("package co needs a 64-bit ARM or x86 processor")
}
