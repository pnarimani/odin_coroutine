package cutscene

// Run with: odin run examples/cutscene

import "core:fmt"
import "core:time"
import co "../../co"

Vec2 :: [2]f32

Actor :: struct {
	name: string,
	pos:  Vec2,
}

Game :: struct {
	hero, guard:  Actor,
	gate_height:  f32,
	input_locked: bool,
	gate_opened:  co.Signal,
}

intro :: proc(game: ^Game) {
	game.input_locked = true
	co.on_exit(unlock_input, game)

	say(&game.guard, "Halt! Who goes there?")
	co.wait(0.5)

	co.start(open_gate, game)
	co.wait_for(&game.gate_opened)

	co.wait_all(
		co.start(walk_to, &game.hero,  Vec2{10, 0}),
		co.start(walk_to, &game.guard, Vec2{12, 0}),
	)
	say(&game.hero, "Finally inside.")
}

open_gate :: proc(game: ^Game) {
	co.tween(&game.gate_height, 3, 1, .Bounce_Out)
	fmt.println("* the gate is open *")
	co.fire(&game.gate_opened)
}

walk_to :: proc(actor: ^Actor, target: Vec2) {
	co.tween(&actor.pos, target, 1.5, .Sine_In_Out)
	fmt.printfln("* %s arrives at %v *", actor.name, actor.pos)
}

// Pauses too, without being a coroutine of its own.
say :: proc(actor: ^Actor, text: string) {
	fmt.printf("%s: ", actor.name)
	for letter in text {
		fmt.print(letter)
		co.wait(0.03)
	}
	fmt.println()
}

unlock_input :: proc(game: ^Game) {
	game.input_locked = false
}

main :: proc() {
	game := Game{hero = {name = "Hero"}, guard = {name = "Guard", pos = {8, 0}}}
	defer co.destroy()

	scene := co.start(intro, &game)
	for co.is_running(scene) {
		co.update(1.0 / 60.0)
		time.sleep(time.Second / 60)
	}
}
