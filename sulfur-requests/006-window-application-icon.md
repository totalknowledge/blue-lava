# 006: Application icon for compositor-drawn windows and task switchers

Requested by: Blue Lava window module (`bluelava.window.sulfur`, `WindowRequest.iconResource`).
Owner: Sulfur Windowing (`<sulfur/window.h>`, `src/window/wayland.c`).

## Problem

Blue Lava gives every window an icon resource (Blue Lava's icon by default, or the game's). The
Sulfur window provider decodes it with `sulfur_image_decode_memory` and passes it to
`sulfur_window_set_title_icon`.

`sulfur_window_set_title_icon` only reaches Sulfur's own Vulkan title bar:

1. When the window has no client decoration (the compositor draws the frame, or `decorated` is
   false), it returns `SULFUR_STATUS_UNSUPPORTED` and the icon is not shown anywhere.
2. Even with client decorations, the compositor's task switcher, dock and window list never see
   the icon. On Wayland they look up a desktop entry through `app_id`, which a portable game
   cannot rely on being installed.

Blue Lava treats `SULFUR_STATUS_UNSUPPORTED` from `sulfur_window_set_title_icon` as "this window
has no title icon" so the window still opens.

## Proposal

1. Add `sulfur_status sulfur_window_set_application_icon(sulfur_window *window,
   const sulfur_image *image)`, which sets the icon the platform shows for the window outside
   its own decorations. The image is borrowed for the call; Sulfur keeps whatever copy it needs.
   `NULL` clears it.
2. On Wayland, implement it with the `xdg-toplevel-icon-v1` protocol when the compositor
   advertises `xdg_toplevel_icon_manager_v1` (a `wl_shm` buffer per size the manager lists, or
   the image's own size). Return `SULFUR_STATUS_UNSUPPORTED` when the compositor lacks it.
3. Keep `sulfur_window_set_title_icon` for Sulfur's own title bar, or let it also call the new
   function, whichever Sulfur prefers. Either way, document which surfaces each one affects.
4. Leave room for the Windows (`WM_SETICON`) and Android backends to implement the same call.

## Blue Lava impact

`SulfurWindowModule.applyTitleIcon` (`modules/window/source/bluelava/modules/window/sulfur_provider.d`)
would call `sulfur_window_set_application_icon` with the same decoded image, still treating
`SULFUR_STATUS_UNSUPPORTED` as "not shown on this platform". `WindowRequest` and the Player's
icon precedence do not change.
