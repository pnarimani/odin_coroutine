package tests

// Run with: odin test tests

import "base:intrinsics"
import "core:math"
import "core:mem"
import "core:testing"
import co "../co"

DT :: 1.0 / 60.0

State :: struct {
	a, b, c: int,
	value:   f32,
	signal:  co.Signal,
	handle:  co.Handle,
	log:     [dynamic]int,
}

frames :: proc(count: int) -> bool { return co.wait_frames(count) }

updates_until_done :: proc(h: co.Handle, dt: f32 = DT, on: ^co.Scheduler = nil) -> (count: int) {
	for co.is_running(h) && count < 100_000 {
		co.update(dt, on)
		count += 1
	}
	return
}

@(test)
starts_right_away_and_yields :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	h := co.start(proc(s: ^State) -> bool {
		s.a = 1
		co.yield() or_return
		s.a = 2
		co.wait_frames(3) or_return
		s.a = 3
		return true
	}, &s)
	testing.expect_value(t, s.a, 1)
	co.update(DT)
	testing.expect_value(t, s.a, 2)
	co.update(DT); co.update(DT)
	testing.expect_value(t, s.a, 2)
	co.update(DT)
	testing.expect_value(t, s.a, 3)
	testing.expect(t, !co.is_running(h))
	testing.expect(t, !co.is_running({}))
	co.stop({})
	co.stop(h)
}

@(test)
passes_all_arguments :: proc(t: ^testing.T) {
	defer co.destroy()
	@(thread_local) total: f64
	total = 0
	co.start(proc() -> bool { co.yield() or_return; total += 1; return true })
	co.start(proc(a: f32) -> bool { co.yield() or_return; total += f64(a); return true }, 10)
	co.start(proc(a: int, b: [64]f64) -> bool { co.yield() or_return; total += f64(a) + b[63]; return true }, 100, [64]f64{63 = 1000})
	co.start(proc(a: u8, b: string, c: f64) -> bool { co.yield() or_return; total += f64(len(b)) * c; return true }, 0, "ab", 5000)
	co.start(proc(a: u8, b: string, c: f64, d: ^f64) -> bool { co.yield() or_return; d^ += c; return true }, 0, "ab", 100000, &total)
	co.update(DT)
	testing.expect_value(t, total, 1 + 10 + 100 + 1000 + 10000 + 100000)
}

@(test)
time_past_the_end_of_a_wait_is_dropped :: proc(t: ^testing.T) {
	defer co.destroy()
	waits :: proc() -> bool {
		for _ in 0..<100 {
			co.wait(0.1) or_return
		}
		return true
	}
	// Every wait ends on a whole update: at 0.07 seconds each, a wait of 0.1 takes two.
	testing.expect_value(t, updates_until_done(co.start(waits), 1.0 / 60.0), 600)
	testing.expect_value(t, updates_until_done(co.start(waits), 1.0 / 30.0), 300)
	testing.expect_value(t, updates_until_done(co.start(waits), 0.07), 200)

	mixed :: proc() -> bool {
		x: f32
		for _ in 0..<10 {
			co.wait(0.13) or_return
			co.tween(&x, 1, 0.17) or_return
			co.tween(&x, 0, 0.2) or_return
		}
		return true
	}
	testing.expect_value(t, updates_until_done(co.start(mixed), 1.0 / 60.0), 310)
	testing.expect_value(t, updates_until_done(co.start(mixed), 1.0 / 25.0), 140)
}

@(test)
a_hitch_does_not_cause_a_rush :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	co.start(proc(s: ^State) -> bool {
		for {
			co.wait(0.1) or_return
			s.a += 1
		}
	}, &s)
	co.update(5)
	for _ in 0..<60 { co.update(DT) }
	testing.expect_value(t, s.a, 11)
}

@(test)
waits_always_pause :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	co.start(proc(s: ^State) -> bool {
		for {
			co.wait(0) or_return
			s.a += 1
		}
	}, &s)
	for _ in 0..<5 { co.update(DT) }
	testing.expect_value(t, s.a, 5)
}

@(test)
each_state_has_its_own_coroutines :: proc(t: ^testing.T) {
	first, second: co.State
	defer co.use_state(nil)
	waits :: proc() -> bool { return co.yield() }

	co.use_state(&first)
	a := co.start(waits)

	co.use_state(&second)
	defer co.destroy()
	b := co.start(waits)
	co.update(DT)
	testing.expect(t, !co.is_running(b))
	testing.expect(t, co.is_running(a))

	co.use_state(&first)
	defer co.destroy()
	co.update(DT)
	testing.expect(t, !co.is_running(a))
}

@(test)
wait_until_a_condition :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	h := co.start(proc(s: ^State) -> bool {
		co.wait_until(proc(s: ^State) -> bool { return s.a == 3 }, s) or_return
		s.b = 1
		return true
	}, &s)
	co.update(DT)
	testing.expect_value(t, s.b, 0)
	s.a = 3
	co.update(DT)
	testing.expect_value(t, s.b, 1)
	testing.expect(t, !co.is_running(h))
}

@(test)
stopping_runs_the_defers_of_every_caller :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	defer delete(s.log)
	loop :: proc(s: ^State, forever: bool) -> bool {
		local := 2
		defer append(&s.log, local)
		for {
			co.yield() or_return
			if !forever { return true }
		}
	}
	body :: proc(s: ^State, forever: bool) -> bool {
		defer append(&s.log, 1)
		return loop(s, forever)
	}
	h := co.start(body, &s, true)
	co.update(DT)
	testing.expect_value(t, len(s.log), 0)
	co.stop(h)
	co.stop(h)
	testing.expect_value(t, len(s.log), 2)
	testing.expect_value(t, s.log[0], 2)
	testing.expect_value(t, s.log[1], 1)

	co.start(body, &s, false)
	co.update(DT)
	testing.expect_value(t, len(s.log), 4)
}

@(test)
stopping_itself_ends_at_the_next_pause :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	co.start(proc(s: ^State) -> bool {
		defer s.b += 1
		co.yield() or_return
		me := co.self()
		co.stop(me)
		s.a = 1
		assert(!co.is_running(me) && s.b == 0)
		co.yield() or_return
		s.a = 2
		return true
	}, &s)
	for _ in 0..<5 { co.update(DT) }
	testing.expect_value(t, s.a, 1)
	testing.expect_value(t, s.b, 1)
}

@(test)
a_child_can_stop_its_starter :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	co.start(proc(s: ^State) -> bool {
		s.handle = co.self()
		co.start(proc(s: ^State) -> bool {
			co.stop(s.handle)
			co.yield() or_return
			s.b = 1
			return true
		}, s)
		s.a = 1
		co.yield() or_return
		s.a = 2
		return true
	}, &s)
	for _ in 0..<5 { co.update(DT) }
	testing.expect_value(t, s.a, 1)
	testing.expect_value(t, s.b, 1)
}

@(test)
owners_are_inherited_and_span_schedulers :: proc(t: ^testing.T) {
	ui: co.Scheduler
	defer co.destroy()
	defer co.destroy(&ui)
	enemy, other: State

	count :: proc(n: ^int) -> bool { for { co.yield() or_return; n^ += 1 } }

	co.start(proc(s: ^State) -> bool {
		co.start(count, &s.a)
		return count(&s.b)
	}, &enemy, owner = &enemy)
	co.start(count, &enemy.c, owner = &enemy, on = &ui)
	co.start(count, &other.a, owner = &other)

	co.update(DT); co.update(DT, &ui)
	co.stop_all(&enemy)
	co.stop_all(nil)
	co.update(DT); co.update(DT, &ui)
	testing.expect_value(t, enemy.a, 1)
	testing.expect_value(t, enemy.b, 1)
	testing.expect_value(t, enemy.c, 1)
	testing.expect_value(t, other.a, 2)
}

@(test)
children_stay_on_the_same_clock :: proc(t: ^testing.T) {
	ui: co.Scheduler
	defer co.destroy(&ui)
	defer co.destroy()
	s: State
	co.start(proc(s: ^State) -> bool {
		co.start(proc(s: ^State) -> bool { co.yield() or_return; s.a = 1; return true }, s)
		return true
	}, &s, on = &ui)
	co.update(DT)
	testing.expect_value(t, s.a, 0)
	co.update(DT, &ui)
	testing.expect_value(t, s.a, 1)
}

@(test)
wait_all_continues_in_the_same_frame :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	h := co.start(proc(s: ^State) -> bool {
		co.wait_all(co.start(frames, 2), co.start(frames, 5), co.start(proc() -> bool { return true })) or_return
		s.a = 1
		co.wait_all() or_return
		return co.wait_for(co.start(frames, 1))
	}, &s)
	testing.expect_value(t, updates_until_done(h), 6)
}

@(test)
race_stops_the_losers :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	h := co.start(proc(s: ^State) -> bool {
		slow :: proc(s: ^State) -> bool {
			defer s.b += 1
			return co.wait(100)
		}
		s.a = co.race(co.start(slow, s), co.timer(0.5), co.start(slow, s)) or_return
		s.c = co.race() or_return
		return true
	}, &s)
	testing.expect_value(t, updates_until_done(h), 30)
	testing.expect_value(t, s.a, 1)
	testing.expect_value(t, s.b, 2)
	testing.expect_value(t, s.c, -1)
}

@(test)
stopping_a_group_stops_its_members :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	forever :: proc(s: ^State) -> bool {
		defer s.a += 1
		for { co.yield() or_return }
	}
	h := co.start(proc(s: ^State) -> bool {
		return co.wait_all(
			co.start(forever, s),
			co.start(proc(s: ^State) -> bool { _ = co.race(co.start(forever, s)) or_return; return true }, s),
		)
	}, &s)
	co.update(DT)
	co.stop(h)
	testing.expect_value(t, s.a, 2)

	// Waiting for a coroutine does not make it a member.
	s = {}
	s.handle = co.start(forever, &s)
	h = co.start(proc(h: co.Handle) -> bool { return co.wait_for(h) }, s.handle)
	co.stop(h)
	testing.expect(t, co.is_running(s.handle))
}

@(test)
signals :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	co.fire(&s.signal) // Not remembered.
	co.start(proc(s: ^State) -> bool {
		co.wait_for(&s.signal) or_return
		s.a = 1
		s.b = int(co.wait_for(&s.signal, timeout = 0.5) or_return)
		s.c = 1
		return true
	}, &s)
	co.update(DT)
	testing.expect_value(t, s.a, 0)
	co.fire(&s.signal)
	co.update(DT)
	testing.expect_value(t, s.a, 1)
	for _ in 0..<29 { co.update(DT) }
	testing.expect_value(t, s.c, 0)
	co.update(DT)
	testing.expect_value(t, s.c, 1)
	testing.expect_value(t, s.b, 0)
}

@(test)
tweens :: proc(t: ^testing.T) {
	defer co.destroy()
	x: f32 = 10
	h := co.start(proc(x: ^f32) -> bool { return co.tween(x, 20, 1) }, &x)
	testing.expect_value(t, x, 10)
	for _ in 0..<30 { co.update(DT) }
	testing.expect(t, math.abs(x - 15) < 0.001)
	testing.expect_value(t, updates_until_done(h), 30)
	testing.expect_value(t, x, 20)

	v: [3]f64
	h = co.start(proc(v: ^[3]f64) -> bool { return co.tween(v, [3]f64{1, 2, 3}, 0.5, .Elastic_Out) }, &v)
	updates_until_done(h)
	testing.expect_value(t, v, [3]f64{1, 2, 3})
	h = co.start(proc(x: ^f32) -> bool { return co.tween(x, 5, 0) }, &x)
	testing.expect(t, !co.is_running(h))
	testing.expect_value(t, x, 5)
}

@(test)
a_defer_can_start_a_coroutine :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	h := co.start(proc(s: ^State) -> bool {
		defer co.start(proc(s: ^State) -> bool { co.yield() or_return; s.a += 1; return true }, s)
		return co.wait(10)
	}, &s, owner = &s)
	_ = h
	// Also when another coroutine stops it.
	co.start(proc(s: ^State) -> bool {
		x := 1.5
		co.stop_all(s)
		co.yield() or_return
		s.value = f32(x)
		return true
	}, &s)
	co.update(DT)
	testing.expect_value(t, s.a, 1)
	testing.expect_value(t, s.value, 1.5)
}

@(test)
memory_is_freed_and_stacks_are_reused :: proc(t: ^testing.T) {
	// The test runner reports anything that context.allocator leaks.
	s := co.Scheduler{allocator = context.allocator, stack_size = 64 * 1024}
	n: int
	for round in 0..<200 {
		for i in 0..<50 {
			co.start(proc(n: ^int, frames: int) -> bool {
				buffer: [1024]int
				for &b in buffer { b = frames }
				defer n^ += 1
				co.wait_frames(frames) or_return
				for b in buffer { assert(b == frames) }
				return true
			}, &n, i % 7, on = &s)
		}
		co.update(DT, &s)
		if round % 3 == 0 { co.stop_everything(&s) }
	}
	testing.expect(t, len(s.unused) + len(s.active) < 500)
	co.destroy(&s)
	testing.expect_value(t, n, 200 * 50)
	// Usable again.
	co.start(proc() -> bool { return co.yield() }, on = &s)
	co.destroy(&s)
}

@(test)
its_allocator_lives_as_long_as_the_coroutine :: proc(t: ^testing.T) {
	// The test runner reports anything that context.allocator leaks.
	s := co.Scheduler{allocator = context.allocator}
	defer co.destroy(&s)
	sum: int

	body :: proc(sum: ^int, stop_itself, forever: bool) -> bool {
		Data :: struct { sum: ^int, numbers: [dynamic]int }
		data := new(Data, co.allocator())
		assert(data.sum == nil && data.numbers == nil, "recycled memory must be zeroed")
		data.sum = sum
		data.numbers.allocator = co.allocator()
		defer for n in data.numbers { data.sum^ += n }

		for i in 0..<5000 {
			append(&data.numbers, 1)
			if i % 1000 == 0 { co.yield() or_return }
		}
		if stop_itself {
			co.stop(co.self())
			// Still running, so the memory must still be there.
			append(&data.numbers, 1)
			assert(len(data.numbers) == 5001 && data.numbers[4999] == 1)
			co.yield() or_return
		}
		for forever { co.yield() or_return }
		return true
	}

	for _ in 0..<3 {
		sum = 0
		returns     := co.start(body, &sum, false, false, on = &s)
		stops_self  := co.start(body, &sum, true,  false, on = &s)
		is_stopped  := co.start(body, &sum, false, true,  on = &s)
		for _ in 0..<10 { co.update(DT, &s) }
		testing.expect(t, !co.is_running(returns) && !co.is_running(stops_self))
		co.stop(is_stopped)
		testing.expect_value(t, sum, 15001) // Its defer also sees what was added after it stopped itself.
		co.update(DT, &s)
		for c in s.unused {
			testing.expect_value(t, c.arena.total_used, 0)
			testing.expect(t, c.arena.curr_block == nil || c.arena.curr_block.prev == nil)
		}
	}
	co.start(body, &sum, false, true, on = &s) // Left for destroy to free.
}

// Keeps many values alive across switches, so that the compiler puts them in every register it has.
@(test)
registers_survive_a_switch :: proc(t: ^testing.T) {
	defer co.destroy()
	churn :: proc(seed: int, result: ^f64) -> bool {
		i: [12]int
		f: [12]f64
		for &x, n in i { x = seed + n }
		for &x, n in f { x = f64(seed) * 0.5 + f64(n) }
		a, b, c, d, e, g, h, j, k, l := i[0], i[1], i[2], i[3], i[4], i[5], i[6], i[7], i[8], i[9]
		p, q, r, s, u, v, w, x, y, z := f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8], f[9]
		for _ in 0..<1000 {
			a += 1; b += a; c ~= b; d += c; e ~= d; g += e; h ~= g; j += h; k ~= j; l += k
			p += 1; q += p * 0.5; r -= q; s += r * 0.25; u -= s; v += u * 0.125; w -= v; x += w * 0.5; y -= x; z += y * 0.5
			if result != nil && seed >= 0 { co.yield() or_return }
		}
		sum := a ~ b ~ c ~ d ~ e ~ g ~ h ~ j ~ k ~ l
		result^ = f64(sum % 1000003) + p + q + r + s + u + v + w + x + y + z
		return true
	}
	// Eight at once must give the same as each one alone.
	together, alone: [8]f64
	for &result, n in together { co.start(churn, n, &result) }
	for _ in 0..<1001 { co.update(DT) }
	for &result, n in alone { updates_until_done(co.start(churn, n, &result)) }
	testing.expect_value(t, together, alone)
	testing.expect(t, together[0] != together[1] && together[0] != 0)
}

@(test)
nested_calls_can_pause :: proc(t: ^testing.T) {
	defer co.destroy()
	depth :: proc(n: int) -> (result: int, ok: bool) {
		co.yield() or_return
		if n == 0 { return 0, true }
		below := depth(n - 1) or_return
		return 1 + below, true
	}
	result: int
	h := co.start(proc(r: ^int) -> bool { r^ = depth(200) or_return; return true }, &result)
	testing.expect_value(t, updates_until_done(h), 201)
	testing.expect_value(t, result, 200)
}

// The arena makes sure that what the scheduler frees is used again at once.
@(test)
old_handles_stay_ended_after_destroy :: proc(t: ^testing.T) {
	buffer: [64 * 1024]byte
	arena: mem.Arena
	mem.arena_init(&arena, buffer[:])
	first := co.Scheduler{allocator = mem.arena_allocator(&arena)}
	second: co.Scheduler
	defer co.destroy(&first)
	defer co.destroy(&second)

	old := co.start(proc() -> bool { return co.yield() }, on = &first)
	co.destroy(&first)
	mem.arena_free_all(&arena)
	testing.expect(t, !co.is_running(old))

	later := [2]co.Handle {
		co.start(proc() -> bool { return co.yield() }, on = &first),
		co.start(proc() -> bool { return co.yield() }, on = &second),
	}
	testing.expect(t, !co.is_running(old), "the old handle refers to a later coroutine")
	co.stop(old)
	testing.expect(t, co.is_running(later[0]), "the old handle stopped a later coroutine")
	testing.expect(t, co.is_running(later[1]), "the old handle stopped a later coroutine")
}

// Writes at least `bytes` of the stack it runs on.
use_stack :: proc(bytes: int) -> int {
	frame: [1024]u8
	intrinsics.volatile_store(&frame[0], 1)
	if bytes <= len(frame) do return int(intrinsics.volatile_load(&frame[0]))
	below := use_stack(bytes - len(frame))
	return below + int(intrinsics.volatile_load(&frame[0]))
}

// Overflows, and so crashes, if the stack is smaller than the build asked for.
@(test)
stacks_have_the_default_size :: proc(t: ^testing.T) {
	defer co.destroy()
	s: State
	co.start(proc(s: ^State) -> bool {
		s.a = use_stack(co.DEFAULT_STACK_SIZE / 4 * 3)
		return true
	}, &s)
	testing.expect(t, s.a > 0)
}
