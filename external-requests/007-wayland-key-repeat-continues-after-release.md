# 007. Wayland key repeat continues after the key is released

## Status

- **Requested.** Blue Lava cannot work around this. Sulfur generates the repeats inside its Wayland backend and publishes them to every input subscriber.

## Defect

When a key is pressed and released, Sulfur's Wayland backend can keep publishing `SULFUR_INPUT_KEY_REPEATED` for that key after it has published `SULFUR_INPUT_KEY_RELEASED`. The repeats continue until another key is pressed. A focused `sulfur_ui_slider` treats each repeat as a step, so one tap on Left or Page Down keeps moving the slider to its minimum.

Evidence from the platformer sample (SDK 0.26.1209, GNOME Wayland, repeat delay 500 ms, interval 30 ms). The keys were tapped for 120 ms each. The log was taken by a temporary priority-150 `sulfur_input_event_type` subscriber, with times from `monotonic_ns` in milliseconds:

```text
KEY_PRESSED  28 t=766870830
KEY_RELEASED 28 t=766871307
KEY_REPEATED 28 t=766871646
KEY_REPEATED 28 t=766871978
KEY_REPEATED 28 t=766872313
...
KEY_PRESSED  15 t=766873339   (the next key press stops key 28's repeats)
KEY_RELEASED 15 t=766873689
KEY_REPEATED 15 t=766874102
```

In that run the Player's loop handled input about every 335 ms, so a press, its release and the timer's deadline often fell in one iteration.

## Likely cause

`repeat_keyboard_key` in `src/window/wayland.c` clears `repeat_timer`, publishes the repeat, and then arms the next timer without checking that the key is still held. Suppose the release is handled while that repeat is being published, or after the timer has been collected as due. Then `cancel_repeat` finds no timer to cancel, the callback re-arms, and the repeats never stop. Only the next press's `cancel_repeat` stops them.

## Proposed fix

- Record whether `repeat_key` is held. Clear that on its release, on keyboard leave and on keymap change.
- Do not publish or re-arm a repeat unless the key is still held.
- Add a test that publishes a press, a release before the repeat delay, and a late timer expiry, and asserts that no `KEY_REPEATED` follows the release.

## Ownership

Key repeat timing and cancellation belong to Sulfur's Wayland input backend. Blue Lava only consumes the published events.
