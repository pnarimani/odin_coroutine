# co: coroutines for Odin games

A coroutine is a normal procedure that can pause and carry on in a later frame.

```odin
import "co"

open_door :: proc(door: ^Door) -> bool {
	play_sound(.Creak)
	co.wait(0.5) or_return
	co.tween(&door.angle, 90, 1.5, .Bounce_Out) or_return
	play_sound(.Thud)
	return true
}

co.start(open_door, &door) // once
co.update(dt)              // every frame
```

Everything that pauses returns false once the coroutine has been stopped. Follow each with `or_return`, and a stopped coroutine returns through all of its callers and runs every `defer` on the way. The compiler reports a pause whose result is ignored.

Copy the `co` folder into your project. Try it with `odin run examples/cutscene`, and test it with `odin test tests` and `odin test tests/reload`.

## Everything there is

| Outside or inside a coroutine | |
|---|---|
| `co.start(p, args..., owner, on)` | Start a coroutine with up to four arguments. It runs right away until its first pause. |
| `co.stop(handle)` | Stop one. Its `defer`s have run when this returns. |
| `co.stop_all(owner)` | Stop everything started with this owner, such as an enemy that died. |
| `co.is_running(handle)` | False once it has returned or been stopped. |
| `co.fire(&signal)` | Continue everything that waits for a `co.Signal`. |
| `co.update(dt, on)` | Continue everything that is ready. |
| `co.use_state(&state)` | Keep everything co remembers in your own `co.State`, for hot reloading. |
| `co.stop_everything(on)`, `co.destroy(on)` | Stop all coroutines on a scheduler; `destroy` also frees its memory. |

| Only inside a coroutine | |
|---|---|
| **These pause, so follow them with `or_return`** | |
| `co.yield()` | Pause until the next update. |
| `co.wait(seconds)`, `co.wait_frames(count)` | Pause for a while. |
| `co.wait_until(condition, arg)` | Pause until a procedure returns true. |
| `co.wait_for(&signal, timeout)`, `co.wait_for(handle)` | Pause until a signal is fired or a coroutine ends. |
| `co.wait_all(handles...)` | Run several together, and continue when all have ended. |
| `co.race(handles...)` | Continue when the first ends, stop the rest, and return its index. |
| `co.tween(&value, target, seconds, curve)` | Move a float or an array of floats over time. |
| **These do not** | |
| `co.timer(seconds)` | Start a coroutine that only waits, as a time limit in a `race`. |
| `co.allocator()` | Allocate memory that is freed when this coroutine ends. |
| `co.delta_time()`, `co.self()` | The current `dt`, and this coroutine's handle. |

## Recipes

Tie coroutines to an enemy. Coroutines they start get the same owner.

```odin
co.start(patrol, enemy, owner = enemy)
co.start(blink,  enemy, owner = enemy)

co.stop_all(enemy) // when it dies
```

Give the player ten seconds to answer.

```odin
winner := co.race(
	co.start(wait_for_answer, &dialog),
	co.timer(10),
) or_return
if winner == 1 do say("Too slow!")
```

Keep menus moving while the game is paused.

```odin
ui: co.Scheduler // global, or somewhere else that does not move

co.start(fade_in, &menu, on = &ui)

if !paused do co.update(dt)
co.update(dt, &ui)
```

Keep coroutines running across a hot reload. Each build of your game's library has globals of its own, so give them all the same `co.State`, kept with the rest of the game's state.

```odin
App :: struct {
	coroutines: co.State,
	// ...
}

co.use_state(&app.coroutines) // before anything else, and again in every new build
```

A coroutine that is paused during a reload finishes on the old code, and ones started afterwards run the new code. Old libraries must stay loaded, and a change to the layout of your types or co's needs a restart.

## Things to know

- **Waits are timed like Unity's `WaitForSeconds`.** A wait ends on the first update at which its time has passed, and the next one starts from zero, so a chain of short waits takes a little longer than their sum.
- **Use `defer` for anything that must happen.** It runs whether the coroutine returns by itself or is stopped. In a stopped coroutine a `defer` cannot pause: every pause returns false at once.
- **A coroutine that stops itself carries on until its next pause**, which returns false.
- **Do not swallow the false.** A stopped coroutine that goes on trying to pause, as in `for { _ = co.yield() }`, would never return, and co reports it with an assertion.
- **Do not keep temporary memory across a pause.** If you call `free_all(context.temp_allocator)` every frame, whatever a coroutine allocated there is gone when it continues. Use `co.allocator()` instead.
- **Do not free something that a coroutine still uses.** Give it an owner, and call `stop_all` first.
- **Each thread has its own coroutines.** Start and update them on the same one.
- **Handles may be kept for any length of time**, also after `co.destroy`. For that, `destroy` frees the stacks but keeps a small record for each coroutine, which the next one reuses. There are never more records than the most coroutines you had at once.
- **Stacks are 256 KB.** Only the part that is used takes up memory. Overflowing a stack crashes right away. To change the size without editing co, build with `-define:CO_DEFAULT_STACK_SIZE=524288` (bytes), or set `stack_size` on a scheduler before starting coroutines on it.

## Platforms

Needs a compiler with `asm` templates. Developed with `dev-2026-12`, which is also what [the CI](.github/workflows/test.yml) uses to test Windows, Linux and macOS on every push.

| Platform | Status |
|---|---|
| macOS, ARM and x64 | All tests pass (x64 through Rosetta) |
| iOS, Android, 64-bit ARM | Smoke test passes on the simulator and the emulator |
| Linux, x64 and ARM | All tests pass |
| Windows, x64 | All tests pass |
| Web | Not supported, since WebAssembly cannot switch stacks |
