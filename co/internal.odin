#+private
package co

import "base:runtime"

Allocator :: runtime.Allocator

// Absorbs rounding, so that ten updates of 0.1 are enough for a wait of 1.
TIME_TOLERANCE :: 1e-5

ARENA_BLOCK_SIZE :: 16 * 1024

Coroutine :: struct {
	id:        u64, // 0 once ended, which is what makes handles to it stale.
	scheduler: ^Scheduler,
	owner:     rawptr,
	ctx:       runtime.Context,

	// Valid until the first pause: `args` lives on the stack of whoever called `start`.
	call: proc(args: rawptr),
	args: rawptr,

	fiber:          Fiber,
	return_to:      ^Fiber, // Whoever resumed this coroutine.
	status:         Status,
	returned:       bool,   // `call` ran to its end.
	refused_pauses: int,    // Since it was stopped.

	waiting: Waiting,
	arena:   runtime.Arena, // For `allocator`. Takes no memory until it is used.
}

// A stopped coroutine that tries to pause this often is not returning.
MAX_REFUSED_PAUSES :: 10_000

Status :: enum {
	Ended,
	Paused,
	Running, // Including when it is itself waiting for a coroutine it resumed.
}

// What a paused coroutine is waiting for.
Waiting :: union #no_nil {
	Next_Update,
	Timer,
	Signal_Fired,
	Others,
}

Next_Update :: struct {}

Timer :: struct {
	wake_at: f64,
}

Signal_Fired :: struct {
	signal:      ^Signal,
	times_fired: u64, // When the wait began.
	give_up_at:  f64,
}

Others :: struct {
	handles:      []Handle, // On the stack of the waiting coroutine.
	just_one:     bool,
	stop_with_me: bool,
}

Scheduler_State :: struct {
	next:      ^Scheduler, // In the thread's list of schedulers.
	active:    [dynamic]^Coroutine,
	unused:    [dynamic]^Coroutine,
	time:      f64,
	dt:        f32,
	updating:  bool,
	any_ended: bool,
}

State_Fields :: struct {
	default_scheduler: Scheduler,
	first_scheduler:   ^Scheduler,
	current:           ^Coroutine,
	current_fiber:     ^Fiber,
	thread_fiber:      Fiber,
	spare:             [dynamic]^Coroutine, // Records of destroyed schedulers, see `new_record`.
	last_id:           u64, // Of all schedulers, so that no id is given twice.
}

@(thread_local) own_state:    State
@(thread_local) chosen_state: ^State // nil means own_state

// Where this thread keeps everything that lasts between calls. Nothing else may be a global, since
// another build of this code would not see it.
shared :: proc "contextless" () -> ^State {
	return chosen_state if chosen_state != nil else &own_state
}

// ---------------------------------------------------------------------------
// Life of a coroutine: launch -> resume <-> pause -> end -> recycle
// ---------------------------------------------------------------------------

launch :: proc(call: proc(args: rawptr), args: rawptr, owner: rawptr, on: ^Scheduler, loc: runtime.Source_Code_Location) -> Handle {
	owner, s := owner, on
	if parent := shared().current; parent != nil {
		if s == nil {
			s = parent.scheduler
		}
		// What a stopped coroutine starts in a `defer` is not part of what is being stopped.
		if owner == nil && parent.id != 0 {
			owner = parent.owner
		}
	}
	if s == nil {
		s = &shared().default_scheduler
	}
	register(s)

	c: ^Coroutine
	if len(s.unused) > 0 {
		c = pop(&s.unused)
	} else {
		c = new_coroutine(s, loc)
	}

	shared().last_id += 1
	c.id             = shared().last_id
	c.owner          = owner
	c.ctx            = context
	c.call           = call
	c.args           = args
	c.returned       = false
	c.refused_pauses = 0
	c.waiting        = Next_Update{}
	append(&s.active, c)

	handle := Handle{c, c.id}
	resume(c)
	return handle
}

// Runs a coroutine until it pauses or returns.
resume :: proc(c: ^Coroutine) {
	state          := shared()
	previous       := state.current
	previous_fiber := state.current_fiber
	if state.current_fiber == nil {
		fiber_from_thread(&state.thread_fiber)
		state.current_fiber = &state.thread_fiber
	}

	c.status            = .Running
	c.return_to         = state.current_fiber
	state.current       = c
	state.current_fiber = &c.fiber
	fiber_switch(c.return_to, &c.fiber)
	state.current       = previous
	state.current_fiber = previous_fiber

	if !c.returned {
		c.status = .Paused
		return
	}
	c.id     = 0
	c.status = .Ended
	c.scheduler.any_ended = true
}

// The first procedure on every coroutine's stack.
coroutine_main :: proc "c" () -> ! {
	c := shared().current
	for {
		context = c.ctx
		c.call(c.args)
		c.returned = true
		fiber_switch(&c.fiber, c.return_to)
		// The coroutine was recycled, and has a new `call`.
	}
}

// Every way to pause goes through here. The tag lets RavenLS work out which procedures can pause.
//
// Returns false, without pausing, once the coroutine has been stopped.
@(tag="pauses", require_results)
pause :: proc(waiting: Waiting, loc: runtime.Source_Code_Location) -> (ok: bool) {
	c := require_current(loc)
	if c.id == 0 {
		c.refused_pauses += 1
		assert(c.refused_pauses < MAX_REFUSED_PAUSES, "a stopped coroutine must return when a pause returns false", loc)
		return false
	}
	c.waiting = waiting
	fiber_switch(&c.fiber, c.return_to)
	return c.id != 0
}

// Makes handles stale and lets the coroutine return, which runs its `defer`s. One that is running
// carries on, and finds out at its next pause.
end :: proc(c: ^Coroutine) {
	c.id = 0
	c.scheduler.any_ended = true

	if c.status != .Paused {
		return
	}
	if others, ok := c.waiting.(Others); ok && others.stop_with_me {
		for handle in others.handles {
			stop(handle)
		}
	}
	resume(c)
}

is_ready :: proc(c: ^Coroutine) -> bool {
	if c.status != .Paused {
		return false
	}
	now := c.scheduler.time + TIME_TOLERANCE
	switch w in c.waiting {
	case Next_Update:  return true
	case Timer:        return now >= w.wake_at
	case Signal_Fired: return w.signal.times_fired != w.times_fired || now >= w.give_up_at
	case Others:       return are_done(w)
	}
	return false
}

are_done :: proc(others: Others) -> bool {
	for handle in others.handles {
		if is_running(handle) != others.just_one {
			return others.just_one
		}
	}
	return !others.just_one || len(others.handles) == 0
}

require_current :: proc(loc: runtime.Source_Code_Location) -> ^Coroutine {
	c := shared().current
	assert(c != nil, "this can only be called from inside a coroutine", loc)
	return c
}

// ---------------------------------------------------------------------------
// Scheduler memory
// ---------------------------------------------------------------------------

register :: proc(s: ^Scheduler) {
	if s.active.allocator.procedure != nil {
		return
	}
	if s.allocator.procedure == nil {
		s.allocator = runtime.heap_allocator()
	}
	s.active.allocator = s.allocator
	s.unused.allocator = s.allocator
	state := shared()
	s.next = state.first_scheduler
	state.first_scheduler = s
}

// A handle points at the record of its coroutine and may be kept for any length of time, so records
// are never freed: those of a destroyed scheduler wait for the next coroutine. They are on the heap,
// since a scheduler's own allocator may be given up together with it.
new_record :: proc(loc: runtime.Source_Code_Location) -> ^Coroutine {
	state := shared()
	if len(state.spare) > 0 {
		return pop(&state.spare)
	}
	c := new(Coroutine, runtime.heap_allocator())
	assert(c != nil, "out of memory for a coroutine", loc)
	return c
}

retire_record :: proc(c: ^Coroutine) {
	state := shared()
	if state.spare.allocator.procedure == nil {
		state.spare.allocator = runtime.heap_allocator()
	}
	c^ = {} // Its id is now that of no handle.
	append(&state.spare, c)
}

new_coroutine :: proc(s: ^Scheduler, loc: runtime.Source_Code_Location) -> ^Coroutine {
	c := new_record(loc)
	c.scheduler = s
	c.arena.backing_allocator  = s.allocator
	c.arena.minimum_block_size = ARENA_BLOCK_SIZE
	ok := fiber_create(&c.fiber, s.stack_size if s.stack_size > 0 else DEFAULT_STACK_SIZE)
	assert(ok, "out of memory for a coroutine stack", loc)
	return c
}

recycle_ended :: proc(s: ^Scheduler) {
	kept := 0
	for c in s.active {
		if c.status != .Ended {
			s.active[kept] = c
			kept += 1
			continue
		}
		runtime.arena_free_all(&c.arena)
		append(&s.unused, c)
	}
	resize(&s.active, kept)
}

destroy_scheduler :: proc(s: ^Scheduler) {
	// Not a range loop, since a `defer` can start another coroutine.
	for i := 0; i < len(s.active); i += 1 {
		if c := s.active[i]; c.id != 0 {
			end(c)
		}
	}
	recycle_ended(s)

	for c in s.unused {
		fiber_destroy(&c.fiber)
		runtime.arena_destroy(&c.arena)
		retire_record(c)
	}
	delete(s.active)
	delete(s.unused)

	for link := &shared().first_scheduler; link^ != nil; link = &link^.next {
		if link^ == s {
			link^ = s.next
			break
		}
	}
	s^ = {stack_size = s.stack_size, allocator = s.allocator}
}

// ---------------------------------------------------------------------------
// Overloads
// ---------------------------------------------------------------------------

// `args` only has to live until `launch` returns, because the coroutine copies them to its own stack first.

start_0 :: proc(p: proc() -> bool, owner: rawptr = nil, on: ^Scheduler = nil, loc := #caller_location) -> Handle {
	p := p
	return launch(proc(args: rawptr) {
		p := (^proc() -> bool)(args)^
		_ = p()
	}, &p, owner, on, loc)
}

start_1 :: proc(p: proc(a: $A) -> bool, a: A, owner: rawptr = nil, on: ^Scheduler = nil, loc := #caller_location) -> Handle {
	Args :: struct { p: proc(a: A) -> bool, a: A }
	args := Args{p, a}
	return launch(proc(args: rawptr) {
		using args := (^Args)(args)^
		_ = p(a)
	}, &args, owner, on, loc)
}

start_2 :: proc(p: proc(a: $A, b: $B) -> bool, a: A, b: B, owner: rawptr = nil, on: ^Scheduler = nil, loc := #caller_location) -> Handle {
	Args :: struct { p: proc(a: A, b: B) -> bool, a: A, b: B }
	args := Args{p, a, b}
	return launch(proc(args: rawptr) {
		using args := (^Args)(args)^
		_ = p(a, b)
	}, &args, owner, on, loc)
}

start_3 :: proc(p: proc(a: $A, b: $B, c: $C) -> bool, a: A, b: B, c: C, owner: rawptr = nil, on: ^Scheduler = nil, loc := #caller_location) -> Handle {
	Args :: struct { p: proc(a: A, b: B, c: C) -> bool, a: A, b: B, c: C }
	args := Args{p, a, b, c}
	return launch(proc(args: rawptr) {
		using args := (^Args)(args)^
		_ = p(a, b, c)
	}, &args, owner, on, loc)
}

start_4 :: proc(p: proc(a: $A, b: $B, c: $C, d: $D) -> bool, a: A, b: B, c: C, d: D, owner: rawptr = nil, on: ^Scheduler = nil, loc := #caller_location) -> Handle {
	Args :: struct { p: proc(a: A, b: B, c: C, d: D) -> bool, a: A, b: B, c: C, d: D }
	args := Args{p, a, b, c, d}
	return launch(proc(args: rawptr) {
		using args := (^Args)(args)^
		_ = p(a, b, c, d)
	}, &args, owner, on, loc)
}

@(require_results)
wait_for_signal :: proc(signal: ^Signal, loc := #caller_location) -> (ok: bool) {
	return pause(Signal_Fired{signal, signal.times_fired, max(f64)}, loc)
}

@(require_results)
wait_for_signal_or_timeout :: proc(signal: ^Signal, timeout: f32, loc := #caller_location) -> (fired, ok: bool) {
	times_fired := signal.times_fired
	give_up_at  := require_current(loc).scheduler.time + f64(timeout)
	pause(Signal_Fired{signal, times_fired, give_up_at}, loc) or_return
	return signal.times_fired != times_fired, true
}

@(require_results)
wait_for_handle :: proc(handle: Handle, loc := #caller_location) -> (ok: bool) {
	handles := [1]Handle{handle}
	return pause_for(Others{handles = handles[:]}, loc)
}

// Does not pause for coroutines that are done already.
@(require_results)
pause_for :: proc(others: Others, loc: runtime.Source_Code_Location) -> (ok: bool) {
	if are_done(others) {
		return true
	}
	return pause(others, loc)
}
