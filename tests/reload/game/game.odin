// A game as hot reloading sees it: a library that its host loads anew, with all of the state on the
// heap. reload_test.odin builds it twice.
package game

import "../../../co"

App :: struct {
	coroutines: co.State,
	handle:     co.Handle,
	steps:      int,
}

count_to_three :: proc(app: ^App) -> bool {
	for _ in 0..<3 {
		app.steps += 1
		co.yield() or_return
	}
	return true
}

@(export)
game_open :: proc() -> rawptr {
	app := new(App)
	co.use_state(&app.coroutines)
	return app
}

// Called on a build that takes over a game another one opened.
@(export)
game_hook :: proc(app: rawptr) {
	co.use_state(&(^App)(app).coroutines)
}

@(export)
game_start :: proc(app: rawptr) {
	app := (^App)(app)
	app.steps  = 0
	app.handle = co.start(count_to_three, app, owner = app)
}

@(export)
game_update :: proc(app: rawptr) {
	co.update(0.1)
}

@(export)
game_stop_all :: proc(app: rawptr) {
	co.stop_all(app)
}

@(export)
game_is_running :: proc(app: rawptr) -> bool {
	return co.is_running((^App)(app).handle)
}

@(export)
game_steps :: proc(app: rawptr) -> int {
	return (^App)(app).steps
}

@(export)
game_close :: proc(app: rawptr) {
	co.destroy()
	co.use_state(nil)
	free(app)
}
