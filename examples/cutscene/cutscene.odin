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

intro :: proc(game: ^Game) -> bool {
	game.input_locked = true
	defer game.input_locked = false

	say(&game.guard, "Halt! Who goes there?") or_return
	co.wait(0.5) or_return

	co.start(open_gate, game)
	co.wait_for(&game.gate_opened) or_return

	co.wait_all(
		co.start(walk_to, &game.hero,  Vec2{10, 0}),
		co.start(walk_to, &game.guard, Vec2{12, 0}),
	) or_return
	return say(&game.hero, "Finally inside.")
}

open_gate :: proc(game: ^Game) -> bool {
	co.tween(&game.gate_height, 3, 1, .Bounce_Out) or_return
	fmt.println("* the gate is open *")
	co.fire(&game.gate_opened)
	return true
}

walk_to :: proc(actor: ^Actor, target: Vec2) -> bool {
	co.tween(&actor.pos, target, 1.5, .Sine_In_Out) or_return
	fmt.printfln("* %s arrives at %v *", actor.name, actor.pos)
	return true
}

// Pauses too, without being a coroutine of its own.
say :: proc(actor: ^Actor, text: string) -> bool {
	fmt.printf("%s: ", actor.name)
	for letter in text {
		fmt.print(letter)
		co.wait(0.03) or_return
	}
	fmt.println()
	return true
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
