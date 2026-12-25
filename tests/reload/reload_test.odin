// Swaps one build of a library for another while it has coroutines, as hot reloading does.
package reload_test

import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:testing"

Game :: struct {
	__handle:   dynlib.Library,
	open:       proc() -> rawptr,
	hook:       proc(app: rawptr),
	start:      proc(app: rawptr),
	update:     proc(app: rawptr),
	stop_all:   proc(app: rawptr),
	is_running: proc(app: rawptr) -> bool,
	steps:      proc(app: rawptr) -> int,
	close:      proc(app: rawptr),
}

// Without this, the builds would share their globals, and the tests would prove nothing.
// A Windows DLL always has its own.
when ODIN_OS == .Darwin {
	OWN_GLOBALS :: []string{"-extra-linker-flags:-Wl,-exported_symbol,_game_*"}
} else when ODIN_OS == .Windows {
	OWN_GLOBALS :: []string{}
} else {
	OWN_GLOBALS :: []string{"-extra-linker-flags:-Wl,-Bsymbolic"}
}

// Builds the game twice, so that the two have code and globals of their own, as before and after
// a change. The libraries stay loaded, as they must while anything points into them.
load_two_builds :: proc(t: ^testing.T) -> (old, new: Game, ok: bool) {
	folder, err := os.make_directory_temp("", "co-reload-*", context.temp_allocator)
	testing.expect_value(t, err, nil) or_return
	builds := [2]^Game{&old, &new}
	for build, i in builds {
		// Joined with the system's own separator, since Windows does not load a library from a path with /.
		name := fmt.tprintf("%d.%s", i, dynlib.LIBRARY_FILE_EXTENSION)
		path, path_err := os.join_path({folder, name}, context.temp_allocator)
		testing.expect_value(t, path_err, nil) or_return
		command := make([dynamic]string, context.temp_allocator)
		append(&command, ODIN_ROOT + "odin", "build", #directory + "game", "-build-mode:dll")
		append(&command, fmt.tprintf("-out:%s", path))
		append(&command, "-o:speed" if ODIN_OPTIMIZATION_MODE == .Speed else "-o:minimal")
		append(&command, ..OWN_GLOBALS)
		state, output, errors, run_err := os.process_exec({command = command[:]}, context.temp_allocator)
		testing.expect_value(t, run_err, nil) or_return
		testing.expectf(t, state.success, "the game does not build:\n%s", string(errors)) or_return
		testing.expectf(t, os.exists(path), "the build left no library at %s:\n%s%s", path, string(output), string(errors)) or_return
		count, _ := dynlib.initialize_symbols(build, path, "game_")
		testing.expectf(t, count == 8, "%s: found %d of 8 procedures, %s", path, count, dynlib.last_error()) or_return
	}
	return old, new, true
}

// A game in the old build, with a coroutine that has counted to one, taken over by the new build.
swap_builds :: proc(t: ^testing.T) -> (new: Game, app: rawptr, ok: bool) {
	old: Game
	old, new = load_two_builds(t) or_return
	app = old.open()
	old.start(app)
	new.hook(app)
	return new, app, true
}

@(test)
a_coroutine_continues_in_the_next_build :: proc(t: ^testing.T) {
	game, app, ok := swap_builds(t)
	if !ok do return
	defer game.close(app)

	game.update(app)
	testing.expect_value(t, game.steps(app), 2)
	game.update(app)
	game.update(app)
	testing.expect(t, !game.is_running(app))
}

@(test)
the_next_build_can_stop_a_coroutine_by_owner :: proc(t: ^testing.T) {
	game, app, ok := swap_builds(t)
	if !ok do return
	defer game.close(app)

	game.stop_all(app)
	testing.expect(t, !game.is_running(app))
}

@(test)
the_next_build_can_reuse_a_stack :: proc(t: ^testing.T) {
	game, app, ok := swap_builds(t)
	if !ok do return
	defer game.close(app)

	for _ in 0..<3 do game.update(app)
	game.start(app)
	game.update(app)
	testing.expect_value(t, game.steps(app), 2)
}

// The game is closed and opened again, on a thread that has had coroutines before.
@(test)
the_next_build_can_start_over :: proc(t: ^testing.T) {
	game, app, ok := swap_builds(t)
	if !ok do return
	game.close(app)

	app = game.open()
	defer game.close(app)
	game.start(app)
	game.update(app)
	testing.expect_value(t, game.steps(app), 2)
}
