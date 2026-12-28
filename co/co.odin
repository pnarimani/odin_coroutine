/*
Coroutines for game logic.

A coroutine is a normal procedure that can pause and carry on in a later frame.

	open_door :: proc(door: ^Door) -> bool {
		play_sound(.Creak)
		co.wait(0.5) or_return
		co.tween(&door.angle, 90, 1.5, .Bounce_Out) or_return
		play_sound(.Thud)
		return true
	}

	co.start(open_door, &door) // once
	co.update(dt)              // every frame

Everything that pauses returns false once the coroutine has been stopped. `or_return` passes that on
until the coroutine has returned, so that every `defer` on the way runs.
*/
package co

import "base:intrinsics"
import "base:runtime"
import "core:math/ease"

// Everything that co remembers between calls. You only need it for hot reloading: each build of a
// library has globals of its own, so old and new code agree on what is running only if both use the
// same State. The zero value is ready to use.
//
// Keep it with the rest of your game's state, where it does not move, and use it from one thread only.
State :: struct {
	using _: State_Fields,
}

// Makes this thread keep its coroutines in `state`, or in one of its own when nil.
// Call it before anything else, and again from every build that takes over:
//
//	co.use_state(&app.coroutines)
use_state :: proc(state: ^State, loc := #caller_location) {
	assert(shared().current == nil, "co.use_state cannot be called from a coroutine", loc)
	chosen_state = state
}

// ---------------------------------------------------------------------------
// Starting and stopping
// ---------------------------------------------------------------------------

// Refers to a started coroutine. Safe to keep after it has ended or its scheduler was destroyed, and
// the zero value refers to nothing.
Handle :: struct {
	coroutine: ^Coroutine,
	id:        u64,
}

// Starts a coroutine. It runs right away until its first pause, then continues in `update`.
//
//	co.start(blink)
//	co.start(patrol, enemy, owner = enemy)
//	co.start(fade_in, &menu, 0.3, on = &ui)
//
// Takes up to four arguments, which are copied. What the procedure returns is not used: the bool is there
// so that it can `or_return`.
// `owner` is any pointer to group coroutines by, for `stop_all`.
// `on` is the scheduler that updates it.
// Inside a coroutine, both default to those of the coroutine that calls `start`.
start :: proc{start_0, start_1, start_2, start_3, start_4}

// Stops a coroutine: the call it is paused in returns false, so that it returns and its `defer`s run.
// That has happened when `stop` returns. Does nothing if it has already ended.
// A coroutine that stops itself runs on until its next pause, which returns false.
stop :: proc(handle: Handle) {
	if is_running(handle) {
		end(handle.coroutine)
	}
}

// Stops every coroutine that was started with this owner, on all of this thread's schedulers.
stop_all :: proc(owner: rawptr) {
	if owner == nil {
		return
	}
	for s := shared().first_scheduler; s != nil; s = s.next {
		for i in 0..<len(s.active) {
			if c := s.active[i]; c.owner == owner && c.id != 0 {
				end(c)
			}
		}
	}
}

// Stops every coroutine on a scheduler.
stop_everything :: proc(on: ^Scheduler = nil) {
	s := on if on != nil else &shared().default_scheduler
	for i in 0..<len(s.active) {
		if c := s.active[i]; c.id != 0 {
			end(c)
		}
	}
}

// True until the coroutine returns or is stopped.
@(require_results)
is_running :: proc(handle: Handle) -> bool {
	return handle.id != 0 && handle.coroutine.id == handle.id
}

// ---------------------------------------------------------------------------
// Updating
// ---------------------------------------------------------------------------

// Runs a group of coroutines on its own clock. The zero value is ready to use.
// Do not move or copy it once it is in use, and use it from one thread only.
//
// You only need this for a second clock, such as a menu that animates while the game is paused.
// Wherever a scheduler is optional, leaving it out means the default one. Each thread has its own.
Scheduler :: struct {
	stack_size: int,       // Bytes per coroutine. 0 means DEFAULT_STACK_SIZE. Set it before starting any.
	allocator:  Allocator, // For bookkeeping. Unset means the heap allocator.
	using _:    Scheduler_State,
}

// Bytes per coroutine of every scheduler that does not set its own `stack_size`, the default one
// included. A build changes it with -define:CO_DEFAULT_STACK_SIZE=524288.
// Memory is only used for the part of a stack that a coroutine touches.
DEFAULT_STACK_SIZE :: #config(CO_DEFAULT_STACK_SIZE, 256 * 1024)
#assert(DEFAULT_STACK_SIZE >= 16 * 1024, "CO_DEFAULT_STACK_SIZE is in bytes, at least 16 KiB")

// Continues every coroutine that is ready. Call it once per frame.
update :: proc(dt: f32, on: ^Scheduler = nil, loc := #caller_location) {
	s := on if on != nil else &shared().default_scheduler
	assert(!s.updating, "co.update was called from a coroutine on the same scheduler", loc)

	s.updating = true
	s.dt       = dt
	s.time    += f64(dt)

	// Coroutines started during this loop have already had their turn, so they are not visited.
	for i in 0..<len(s.active) {
		if c := s.active[i]; is_ready(c) {
			resume(c)
		}
	}

	// Coroutines waiting for one that just ended continue in the same frame.
	for s.any_ended {
		s.any_ended = false
		for i in 0..<len(s.active) {
			c := s.active[i]
			if _, waits_for_others := c.waiting.(Others); waits_for_others && is_ready(c) {
				resume(c)
			}
		}
	}

	recycle_ended(s)
	s.updating = false
}

// Stops every coroutine on a scheduler and frees its memory. The scheduler can be used again.
// Handles to its coroutines may be kept: they are those of ended coroutines.
destroy :: proc(on: ^Scheduler = nil, loc := #caller_location) {
	s := on if on != nil else &shared().default_scheduler
	caller := shared().current
	is_outside := caller == nil || caller.scheduler != s
	assert(!s.updating && is_outside, "co.destroy was called from a coroutine on the same scheduler", loc)
	destroy_scheduler(s)
}

// ---------------------------------------------------------------------------
// Inside a coroutine: pausing
//
// These can be called from any procedure, however deeply nested, as long as a coroutine is running.
//
// They return false, at once, when the coroutine has been stopped. Follow each with `or_return`.
// So a `defer` cannot pause in a stopped coroutine, only in one that returns by itself.
// ---------------------------------------------------------------------------

// Pauses until the next update.
//
//	for !door.is_open do co.yield() or_return
@(require_results)
yield :: proc(loc := #caller_location) -> (ok: bool) {
	return pause(Next_Update{}, loc)
}

// Pauses for a number of seconds, and always at least until the next update.
// As Unity's WaitForSeconds, it ends on the first update at which the time has passed, and what is
// left over is dropped: ten waits of 0.09 take one second at 60 updates per second, not 0.9.
@(require_results)
wait :: proc(seconds: f32, loc := #caller_location) -> (ok: bool) {
	s := require_current(loc).scheduler
	return pause(Timer{s.time + f64(seconds)}, loc)
}

// Pauses for a number of updates.
@(require_results)
wait_frames :: proc(count: int, loc := #caller_location) -> (ok: bool) {
	for _ in 0..<count {
		pause(Next_Update{}, loc) or_return
	}
	return true
}

// Pauses until `condition(arg)` is true. Checks right away, then once per update.
@(require_results)
wait_until :: proc(condition: proc(arg: $T) -> bool, arg: T, loc := #caller_location) -> (ok: bool) {
	for !condition(arg) {
		pause(Next_Update{}, loc) or_return
	}
	return true
}

// Pauses until a signal is fired or another coroutine has ended.
//
//	co.wait_for(&boss.died) or_return
//	pressed := co.wait_for(&jump_pressed, timeout = 2) or_return
//	co.wait_for(handle) or_return
wait_for :: proc{wait_for_signal, wait_for_signal_or_timeout, wait_for_handle}

// Pauses until all of these coroutines have ended.
// If the calling coroutine is stopped meanwhile, they are stopped too.
//
//	co.wait_all(
//		co.start(walk_to, hero, door),
//		co.start(walk_to, friend, door),
//	) or_return
@(require_results)
wait_all :: proc(handles: ..Handle, loc := #caller_location) -> (ok: bool) {
	return pause_for(Others{handles = handles, stop_with_me = true}, loc)
}

// Pauses until the first of these coroutines has ended, stops the rest, and returns the first one's index.
// If the calling coroutine is stopped meanwhile, they are all stopped.
//
//	winner := co.race(
//		co.start(wait_for_answer, &dialog),
//		co.timer(10),
//	) or_return
@(require_results)
race :: proc(handles: ..Handle, loc := #caller_location) -> (winner: int, ok: bool) {
	pause_for(Others{handles = handles, just_one = true, stop_with_me = true}, loc) or_return
	winner = -1
	for handle, i in handles {
		if winner == -1 && !is_running(handle) {
			winner = i
		}
		stop(handle)
	}
	return winner, true
}

// Starts a coroutine that only waits. Gives a `race` a time limit, or a `wait_all` a minimum time.
timer :: proc(seconds: f32, loc := #caller_location) -> Handle {
	require_current(loc)
	return start(proc(seconds: f32) -> bool { return wait(seconds) }, seconds)
}

// Moves a value to a target over time. Works on floats and arrays of floats.
//
//	co.tween(&camera.zoom, 2, 0.5) or_return
//	co.tween(&enemy.pos, [2]f32{100, 40}, 1, .Cubic_In_Out) or_return
@(require_results)
tween :: proc(value: ^$T, target: T, seconds: f32, curve := ease.Ease.Linear, loc := #caller_location) -> (ok: bool)
	where intrinsics.type_is_float(T) || (intrinsics.type_is_array(T) && intrinsics.type_is_float(intrinsics.type_elem_type(T))) {
	self    := require_current(loc)
	from    := value^
	elapsed := f64(0)

	for elapsed + TIME_TOLERANCE < f64(seconds) {
		amount := ease.ease(curve, f32(elapsed) / seconds)
		when intrinsics.type_is_array(T) {
			value^ = from + (target - from) * intrinsics.type_elem_type(T)(amount)
		} else {
			value^ = from + (target - from) * T(amount)
		}
		pause(Next_Update{}, loc) or_return
		elapsed += f64(self.scheduler.dt)
	}

	value^ = target
	return true
}

// ---------------------------------------------------------------------------
// Inside a coroutine: everything else
// ---------------------------------------------------------------------------

// The `dt` that was passed to the current update.
@(require_results)
delta_time :: proc(loc := #caller_location) -> f32 {
	return require_current(loc).scheduler.dt
}

// The handle of the running coroutine.
@(require_results)
self :: proc(loc := #caller_location) -> Handle {
	c := require_current(loc)
	return {c, c.id}
}

// Allocates memory that lives as long as this coroutine. It is all freed at once, after the coroutine
// has returned, also when it was stopped, so there is nothing to delete.
//
//	path := find_path(enemy, co.allocator())
//
// Do not give the memory to anything that lives longer. A coroutine that loops forever should not
// allocate from it on every pass, since nothing is freed until it ends.
@(require_results)
allocator :: proc(loc := #caller_location) -> Allocator {
	return runtime.arena_allocator(&require_current(loc).arena)
}

// ---------------------------------------------------------------------------
// Signals
// ---------------------------------------------------------------------------

// Lets coroutines wait for something to happen. The zero value is ready to use.
// It must stay in memory while coroutines wait for it.
Signal :: struct {
	times_fired: u64,
}

// Continues every coroutine that is waiting for this signal, at the latest in the next update.
// It is not remembered: a coroutine that starts waiting afterwards waits for the next one.
fire :: proc(signal: ^Signal) {
	signal.times_fired += 1
}
