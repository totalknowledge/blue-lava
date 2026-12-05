# Sulfur request 012: a static text (label) control in Sulfur UI

## Requested by

Blue Lava's UI module (`bluelava.ui.sulfur`), which builds game-described interfaces with Sulfur UI (ARCHITECTURE.md PD-7).

## Need

Games describe interfaces as rows and columns of controls and bind them to gameplay state: a score, a health value, a timer, a menu heading. Most of that is text that the player reads but does not press. Sulfur UI has buttons, checkboxes, sliders and pane-based modals, and the latest Sulfur checkout adds radio buttons, switches and selection groups, but no control that only shows text.

Blue Lava could fake one with a disabled flat button, or draw text into a pane with Sulfur Graphics and `sulfur_text`, but that would mean Blue Lava implementing a control: measuring and wrapping text, participating in pane layout, theming, accessibility and redraw. Those belong to Sulfur UI. Until this ships, the provider refuses a `label` control with `UiStatus.unsupportedControl`.

## Proposed capability

A label control shaped like the existing ones, in `<sulfur/ui/label.h>`:

```c
typedef struct sulfur_ui_label sulfur_ui_label;

sulfur_status sulfur_ui_label_create(sulfur_ui_context *context, sulfur_ui_label **label);
void sulfur_ui_label_destroy(sulfur_ui_label *label);
sulfur_ui_control *sulfur_ui_label_control(sulfur_ui_label *label);

/* Copies the UTF-8 text. Changing it marks the control's layout and the context dirty. */
sulfur_status sulfur_ui_label_set_text(sulfur_ui_label *label, const char *text);
sulfur_status sulfur_ui_label_set_alignment(sulfur_ui_label *label,
    sulfur_ui_alignment horizontal, sulfur_ui_alignment vertical);
sulfur_status sulfur_ui_label_set_wrap(sulfur_ui_label *label, bool wrap);
sulfur_status sulfur_ui_label_set_style(sulfur_ui_label *label, const sulfur_ui_style *style);
sulfur_status sulfur_ui_label_measure(const sulfur_ui_label *label, double *width, double *height);
```

- It inserts into panes with `sulfur_pane_insert_control` and measures for content-sized layout items, including wrapped height for a given width.
- It is not focusable or activatable by default, takes its colors and font from the context theme, and reports `SULFUR_UI_ROLE_GENERIC` (or a new text role) with its text as the accessible name.
- Frequent text changes, such as a score updated every frame, only re-layout when the measured size changes.

## Blue Lava code waiting for it

`labelUnsupportedReason` and the `UiControlKind.label` refusal in `SulfurUiModule.build` (`modules/ui/source/bluelava/modules/ui/sulfur_provider.d`). With the label, `build` creates it like the other controls and `setText` forwards to `sulfur_ui_label_set_text`. The library-neutral bindings already push displayed properties to labels as text (`modules/ui/source/bluelava/modules/ui/binding.d`).

## Ownership

Text controls, their layout, theming and accessibility stay in Sulfur UI. Blue Lava owns only which labels a game describes and which gameplay state they show.
