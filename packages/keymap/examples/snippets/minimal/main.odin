package snippet_minimal

import "core:fmt"
import "core:os"
import keymap "../../.."

SCOPE_EDITOR :: keymap.Scope(1)

CMD_SAVE     :: keymap.Command(1)
CMD_SAVE_ALL :: keymap.Command(2)

main :: proc() {
	km: keymap.Keymap
	if err := keymap.keymap_init(&km); err != nil {
		fmt.eprintfln("keymap_init failed: %v", err)
		os.exit(1)
	}
	defer keymap.keymap_destroy(&km)

	keymap.scope_register(&km, SCOPE_EDITOR, "editor")
	keymap.command_register(&km, CMD_SAVE, {name = "file.save", repeat = false})
	keymap.command_register(&km, CMD_SAVE_ALL, {name = "file.save_all", repeat = false})

	app_bindings := [?]keymap.Binding_Spec {
		{seq = "primary+s", command = CMD_SAVE, scope = SCOPE_EDITOR},
		{seq = "primary+k primary+s", command = CMD_SAVE_ALL, scope = keymap.ROOT},
	}
	layers := [?]keymap.Layer {
		{source = .App, name = "app", bindings = app_bindings[:]},
	}

	problems := keymap.keymap_build(&km, .Mac, layers[:])
	if !keymap.keymap_ready(&km) {
		for p in problems {
			fmt.eprintln(p.message)
		}
		os.exit(1)
	}

	resolver: keymap.Resolver
	path := [?]keymap.Scope{keymap.ROOT, SCOPE_EDITOR}

	// Single-chord match: Cmd+S on Mac.
	res := keymap.resolve(&km, &resolver, path[:], {key = keymap.K_S, mods = {.Super}, down = true})
	fmt.printfln("Cmd+S -> kind=%v command=%d scope=%d", res.kind, res.command, res.scope)

	// Two-chord sequence: Cmd+K then Cmd+S.
	r1 := keymap.resolve(&km, &resolver, path[:], {key = keymap.K_K, mods = {.Super}, down = true})
	r2 := keymap.resolve(&km, &resolver, path[:], {key = keymap.K_S, mods = {.Super}, down = true})
	fmt.printfln("Cmd+K -> %v; Cmd+S -> %v (command=%d)", r1.kind, r2.kind, r2.command)

	// Menu label from the live keymap.
	live: [4]keymap.Sequence
	n := keymap.bindings_of(&km, CMD_SAVE, path[:], live[:])
	if n > 0 {
		buf: [64]u8
		fmt.printfln("Save label: %s", keymap.sequence_format(live[0], .Mac, buf[:]))
	}
}
