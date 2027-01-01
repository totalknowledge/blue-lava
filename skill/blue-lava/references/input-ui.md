# Input and UI

| Capability | Provider id | Module |
| --- | --- | --- |
| `bluelava.input` | `bluelava.input.sulfur` | `modules/input` |
| `bluelava.ui` | `bluelava.ui.sulfur` | `modules/ui` |

Sulfur owns devices, key events, pointer and touch state, text sessions, clipboard access, and the control toolkit. Blue Lava owns action maps, bindings, and the connection from those actions to gameplay and UI.

## Actions

Keep physical controls separate from application actions. Bind `key.d` to an action; do not branch gameplay on a key code. Bindings are data in the game's input definition, not hardcoded device checks.

A named control matches its logical name. Do not treat a shared evdev code as the same control when the event already has a logical name (`key.7` and a scroll axis can share a code). Pointer motion is `pointer.move`. Do not resolve it through control index 0 on a pointer device; that slot is the scroll wheel.

If a press or release is dropped, reconcile keyboard levels from current device state so a binding cannot stay idle while the key is down or stuck after it is up. Edge-triggered gameplay (jump, pause) must observe a press once. A held action value is not a new press.

UI input is higher priority than gameplay while a control has the interaction. Do not deliver gameplay actions for a key that the text session or a focused control is using, except where the action is explicitly global.

## UI

Describe interfaces with the library-neutral UI model and let the Sulfur provider build them. Component bindings and declarative UI Flow actions are the default way for a control to change game state so authored menus can work without a script. Callbacks, including authorized script callbacks, are available when a binding is the wrong tool. Do not put a mandatory component write in front of every control.

- Translate menus with `bluelavacli extract` and `asset/localization.json`. Show text from scripts with `ui_set_message(control, key, arguments)` rather than joined strings, so that it follows a change of language. Save the player's language in the setting `ui.language`.
- Use `stackingOrder` on an interface or control (or `ui_set_stacking_order` / `ui_interface_set_stacking_order` from scripts) to control draw order. A control's order applies within its own interface.
- Text fields with `"password": true` mask their text; builds reject a password field that is also multiline.
- Do not implement a second widget set, layout system, or input backend. The window's default pane participates in Sulfur's stacking order. Game branding comes from content; the engine icon is the fallback when a window has no game icon.
