/*
 * wl_vkbd: minimal Wayland zwp_virtual_keyboard_v1 injector for e2e tests.
 * Compiles real xkeyboard-config XKB keymaps via libxkbcommon and injects
 * real Linux evdev keycodes + XKB modifier state into a Wayland compositor.
 *
 * Line protocol on stdin (replies "ok\n" after each wl_display_roundtrip):
 *   layout <xkb_layout>
 *   down <evdev_keycode>
 *   up <evdev_keycode>
 *   tap <evdev_keycode>
 *   quit
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "virtual-keyboard-unstable-v1-client-protocol.h"

struct state {
	struct wl_display *display;
	struct wl_registry *registry;
	struct wl_seat *seat;
	struct zwp_virtual_keyboard_manager_v1 *vkbd_mgr;
	struct zwp_virtual_keyboard_v1 *vkbd;
	struct xkb_context *xkb_ctx;
	struct xkb_keymap *xkb_keymap;
	struct xkb_state *xkb_state;
	uint32_t ts;
};

static void registry_global(
	void *data,
	struct wl_registry *registry,
	uint32_t name,
	const char *interface,
	uint32_t version
) {
	struct state *st = data;
	if (strcmp(interface, wl_seat_interface.name) == 0 && !st->seat) {
		st->seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
	} else if (strcmp(interface, zwp_virtual_keyboard_manager_v1_interface.name) == 0 && !st->vkbd_mgr) {
		uint32_t v = version < 1 ? version : 1;
		st->vkbd_mgr = wl_registry_bind(registry, name, &zwp_virtual_keyboard_manager_v1_interface, v);
	}
}

static void registry_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
	(void)data;
	(void)registry;
	(void)name;
}

static const struct wl_registry_listener registry_listener = {
	.global = registry_global,
	.global_remove = registry_global_remove,
};

static int set_layout(struct state *st, const char *layout) {
	struct xkb_rule_names names = {
		.rules = "evdev",
		.model = "pc105",
		.layout = layout,
		.variant = NULL,
		.options = NULL,
	};
	struct xkb_keymap *km = xkb_keymap_new_from_names(st->xkb_ctx, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
	if (!km) {
		fprintf(stderr, "wl_vkbd: xkb_keymap_new_from_names(%s) failed\n", layout);
		return -1;
	}
	struct xkb_state *xs = xkb_state_new(km);
	if (!xs) {
		xkb_keymap_unref(km);
		fprintf(stderr, "wl_vkbd: xkb_state_new failed\n");
		return -1;
	}
	char *km_str = xkb_keymap_get_as_string(km, XKB_KEYMAP_FORMAT_TEXT_V1);
	if (!km_str) {
		xkb_state_unref(xs);
		xkb_keymap_unref(km);
		fprintf(stderr, "wl_vkbd: xkb_keymap_get_as_string failed\n");
		return -1;
	}
	size_t size = strlen(km_str) + 1;
	int fd = memfd_create("wl-vkbd-keymap", MFD_CLOEXEC);
	if (fd < 0) {
		free(km_str);
		xkb_state_unref(xs);
		xkb_keymap_unref(km);
		perror("wl_vkbd: memfd_create");
		return -1;
	}
	size_t off = 0;
	while (off < size) {
		ssize_t n = write(fd, km_str + off, size - off);
		if (n < 0) {
			if (errno == EINTR) continue;
			perror("wl_vkbd: write keymap");
			close(fd);
			free(km_str);
			xkb_state_unref(xs);
			xkb_keymap_unref(km);
			return -1;
		}
		off += (size_t)n;
	}
	free(km_str);

	zwp_virtual_keyboard_v1_keymap(st->vkbd, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, (uint32_t)size);
	close(fd);

	if (st->xkb_state) xkb_state_unref(st->xkb_state);
	if (st->xkb_keymap) xkb_keymap_unref(st->xkb_keymap);
	st->xkb_keymap = km;
	st->xkb_state = xs;

	zwp_virtual_keyboard_v1_modifiers(st->vkbd, 0, 0, 0, 0);
	wl_display_roundtrip(st->display);
	return 0;
}

static void send_key(struct state *st, uint32_t evdev_code, int down) {
	st->ts += 10;
	zwp_virtual_keyboard_v1_key(st->vkbd, st->ts, evdev_code, down ? WL_KEYBOARD_KEY_STATE_PRESSED : WL_KEYBOARD_KEY_STATE_RELEASED);
	if (st->xkb_state) {
		xkb_state_update_key(st->xkb_state, evdev_code + 8, down ? XKB_KEY_DOWN : XKB_KEY_UP);
		uint32_t depressed = xkb_state_serialize_mods(st->xkb_state, XKB_STATE_MODS_DEPRESSED);
		uint32_t latched = xkb_state_serialize_mods(st->xkb_state, XKB_STATE_MODS_LATCHED);
		uint32_t locked = xkb_state_serialize_mods(st->xkb_state, XKB_STATE_MODS_LOCKED);
		uint32_t group = xkb_state_serialize_layout(st->xkb_state, XKB_STATE_LAYOUT_EFFECTIVE);
		zwp_virtual_keyboard_v1_modifiers(st->vkbd, depressed, latched, locked, group);
	}
}

int main(void) {
	struct state st;
	memset(&st, 0, sizeof(st));

	st.display = wl_display_connect(NULL);
	if (!st.display) {
		fprintf(stderr, "wl_vkbd: wl_display_connect failed\n");
		return 1;
	}
	st.registry = wl_display_get_registry(st.display);
	wl_registry_add_listener(st.registry, &registry_listener, &st);
	wl_display_roundtrip(st.display);

	if (!st.seat || !st.vkbd_mgr) {
		fprintf(stderr, "wl_vkbd: missing wl_seat or zwp_virtual_keyboard_manager_v1\n");
		return 1;
	}
	st.vkbd = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(st.vkbd_mgr, st.seat);
	if (!st.vkbd) {
		fprintf(stderr, "wl_vkbd: create_virtual_keyboard failed\n");
		return 1;
	}
	st.xkb_ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	if (!st.xkb_ctx) {
		fprintf(stderr, "wl_vkbd: xkb_context_new failed\n");
		return 1;
	}
	wl_display_roundtrip(st.display);

	char line[256];
	while (fgets(line, sizeof(line), stdin)) {
		char cmd[32];
		char arg[128];
		int n = sscanf(line, "%31s %127s", cmd, arg);
		if (n < 1) continue;
		if (strcmp(cmd, "quit") == 0) {
			break;
		} else if (strcmp(cmd, "layout") == 0 && n == 2) {
			if (set_layout(&st, arg) != 0) return 1;
		} else if (strcmp(cmd, "down") == 0 && n == 2) {
			send_key(&st, (uint32_t)strtoul(arg, NULL, 10), 1);
			wl_display_roundtrip(st.display);
		} else if (strcmp(cmd, "up") == 0 && n == 2) {
			send_key(&st, (uint32_t)strtoul(arg, NULL, 10), 0);
			wl_display_roundtrip(st.display);
		} else if (strcmp(cmd, "tap") == 0 && n == 2) {
			uint32_t code = (uint32_t)strtoul(arg, NULL, 10);
			send_key(&st, code, 1);
			send_key(&st, code, 0);
			wl_display_roundtrip(st.display);
		} else {
			fprintf(stderr, "wl_vkbd: unknown command: %s", line);
			return 1;
		}
		fputs("ok\n", stdout);
		fflush(stdout);
	}

	if (st.xkb_state) xkb_state_unref(st.xkb_state);
	if (st.xkb_keymap) xkb_keymap_unref(st.xkb_keymap);
	if (st.xkb_ctx) xkb_context_unref(st.xkb_ctx);
	if (st.vkbd) zwp_virtual_keyboard_v1_destroy(st.vkbd);
	if (st.vkbd_mgr) zwp_virtual_keyboard_manager_v1_destroy(st.vkbd_mgr);
	if (st.seat) wl_seat_destroy(st.seat);
	if (st.registry) wl_registry_destroy(st.registry);
	wl_display_disconnect(st.display);
	return 0;
}
