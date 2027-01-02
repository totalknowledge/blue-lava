<p align="center"><img src="resources/branding/logo.png" alt="Blue Lava" width="500"></p>

# Blue Lava

[![Release](https://img.shields.io/github/v/release/totalknowledge/blue-lava)](https://github.com/totalknowledge/blue-lava/releases)
[![License: MIT and GPL-3.0-or-later](https://img.shields.io/badge/license-MIT%20%7C%20GPL--3.0--or--later-267dff)](LICENSE.md)
[![Documentation](https://img.shields.io/badge/docs-Blue%20Lava-267dff)](https://totalknowledge.github.io/blue-lava/)
[![Development status: pre-release](https://img.shields.io/badge/status-pre--release-586577)](https://totalknowledge.github.io/blue-lava/roadmap.html)

Blue Lava is an open-source D engine for games, scientific simulations, and interactive applications. Build a world in Designer, run it in a native window, or step through it one tick at a time on a headless machine.

[Website](https://totalknowledge.github.io/blue-lava/) · [Getting started](https://totalknowledge.github.io/blue-lava/getting-started.html) · [Documentation](https://totalknowledge.github.io/blue-lava/architecture.html) · [API reference](https://totalknowledge.github.io/blue-lava/api/) · [Changelog](https://totalknowledge.github.io/blue-lava/changelog.html)

## Download the complete suite · 0.26.1231

Built against [Sulfur 0.26.1231](https://github.com/totalknowledge/sulfur/releases/tag/v0.26.1231). **Choose one archive for your platform.** Each includes the SDK, Designer, CLI, windowed and headless Players, Server, Server Admin, and three editable games. The Linux archive also includes every script language.

| Windows x86-64 | Linux x86-64 |
| --- | --- |
| [**Download for Windows**](https://github.com/totalknowledge/blue-lava/releases/download/v0.26.1231/blue-lava-windows-x86_64.zip) · ZIP | [**Download for Linux**](https://github.com/totalknowledge/blue-lava/releases/download/v0.26.1231/blue-lava-linux-x86_64.tar.gz) · tar.gz |

[Checksums and optional individual downloads](https://totalknowledge.github.io/blue-lava/downloads.html) · [Package contents](project.md) · [Release notes](https://github.com/totalknowledge/blue-lava/releases/tag/v0.26.1231)

See [all releases](https://github.com/totalknowledge/blue-lava/releases) for available archives and checksums, including previous releases.

To [register desktop shortcuts](project.md#application-icons) in new builds, extract the archive to its permanent folder and run `./install.sh` on Linux or double-click `install.cmd` on Windows. Rerun the installer if you move the folder.

## What you can build today

<p align="center">
  <a href="examples/platformer/"><img src="website/assets/platformer-gameplay.png" width="52%" alt="A purple robot lines up a jump between floating platforms in Kenney’s 3D Platformer"></a>
  <a href="https://totalknowledge.github.io/blue-lava/showcase.html#scene-study"><img src="website/assets/scene-study.webp" width="44%" alt="Three illuminated shapes rendered offscreen by Blue Lava"></a>
</p>

### Games you can take apart

**[Causal Horizon](examples/causal-horizon/) · 2D arcade shooter.** Fire past a collapsing star and watch your shot curve back toward a rock. Every rock the star swallows makes its pull stronger. Try doubling `wellBaseMass` from 36 to 72 in [field.js](examples/causal-horizon/project/game/script/field.js), then see if you can still make the same shot.

**[Kenney’s 3D Platformer](examples/platformer/) · Movement and level design.** Double-jump between floating islands, break bricks from below, and ride a falling platform. Change `jumpStrength` in [player.js](examples/platformer/project/game/script/player.js) and see which gaps you can clear in one jump. The [camera script](examples/platformer/project/game/script/view.js) shows how to orbit the level while you play.

**[Classic Chess](examples/classic-chess/) · Turn-based strategy.** Pick up a piece with the mouse or type its square. The [rules](examples/classic-chess/project/game/script/rules.js) decide which moves are legal. The [computer opponent](examples/classic-chess/project/game/script/ai.js) searches a copy of the board over several updates, so you can rotate the view while it thinks. Save a position and return to it later.

### Simulations and visualizations

Turn the gravity experiment into an orbit visualizer. Use [Blue Lava Math](https://totalknowledge.github.io/blue-lava/api/math.html) to calculate trajectories on a fixed clock while the camera moves at the display rate. Pause the simulation near a close encounter and [advance one step at a time](https://totalknowledge.github.io/blue-lava/getting-started.html#embed-a-headless-domain) to see where the paths diverge.

Render a scene [offscreen](https://totalknowledge.github.io/blue-lava/showcase.html#offscreen-scene-presentation), switch cameras, and read back the pixels for a visual test. You can also [record the output](https://totalknowledge.github.io/blue-lava/video-and-cutscenes.html#presentation-and-recording) or play a video on a surface inside the scene.

### Shared worlds

Run the simulation on a [dedicated Server](https://totalknowledge.github.io/blue-lava/engine-internals.html#dedicated-server). On Linux, connect players over WebTransport and use Server Admin to inspect participants, pause one domain, adjust its time scale, or restore a saved session.

## Open, edit, and ship your first game

Extract the complete suite into a writable folder. In Bash or Git Bash, run this command from that folder to open Causal Horizon in Designer.

```bash
./bin/bluelava-designer examples/causal-horizon
```

In the Domain Modeler, select a component and change a value in the Property Inspector. Press **Ctrl+Z** to undo or **Ctrl+Y** to redo. Position, rotation and scale fields shorten a long number with an ellipsis. Click the field to edit the complete number, which also appears at the top of the inspector. Move the 2D–3D slider to change the view, or open the UI Designer to rearrange controls on the canvas.

Drags with the Move and Rotate tools are continuous unless you turn on snapping in the toolbar above the viewport. Check **Snap to grid** to bring the selection's pivot to multiples of the grid size, in world units, on the axis you drag. Check **Snap angle** to rotate in steps of the angle increment, in degrees. Type any number above 0, such as 0.25, for either step. Several selected entities keep their arrangement. Designer remembers these settings for every project, and changing them moves nothing.

### Build rooms, buildings and terrain

Select a prefab containing a scene instance in a 3D domain. Click **Build** or press **B** over the viewport. The Build panel takes the Property Inspector's place until you press **Esc** or choose **Close Build**. Five tools share its settings, keys, preview, snapping and undo:

- **Pieces** paints project models one by one. **Wall**, **Room** and **Building** generate walls, floors, doors, windows, storeys and ramps with their colliders. **Terrain** generates ground that you can sculpt.
- Choose a **Mode**. **Place** previews the result while you drag and saves it on release. **Generate again** and **Erase** act on what you click. Every press or drag is one undo step. **Esc** cancels a drag.
- **T** changes the tool, **M** the mode and **B** the definition or piece. **[** and **]** move the construction plane one step. **G** toggles the grid, and **-** and **+** halve or double its size. These are the toolbar's snapping settings. Opening Build turns the grid on, and closing it turns the grid off again unless you changed it yourself.

**Definitions** hold the rules to generate from, such as sizes, doors, share of windows, hill size, style, material and seed. The same definition always gives the same result. Each one is saved in `project/definitions/<name>.json` when you place it or choose **Save**. Type another name to make a copy, or choose **New seed** for another variation. Edit the numbers and choose **Generate again** in the panel to rebuild every use in the open prefab.

- Choose your own floor, wall, door or window mesh in a definition, or leave it empty for plain blocks. Generated meshes go to `scene/generated/` and `collision/generated/`.
- Generating again restores pieces that you erased from a generated room. Pieces that you changed with **Pieces → Replace** are kept and no longer belong to the definition.

**Terrain** saves its heights in `terrain/<name>.json`. The drawn surface and the collider are made from those heights in the same edit, and cooking refuses a project in which they differ.

- **Raise**, **Lower**, **Smooth** and **Flatten** sculpt under the pointer. In these modes **[** and **]** change the radius and **-** and **+** the strength.
- **Apply settings** gives every terrain of the definition its color, texture, scale and walk slope, and keeps the sculpted heights. **Generate again** replaces them. Undo brings them back.
- **Heightmap…** imports a grayscale PNG or a square 16-bit little-endian `.r16` or `.raw` file into the selected terrain, or as a new one. **Spacing** sets the distance between heights and **Height** the height of white.
- A terrain has at most 385 by 385 heights. Larger heightmaps are reduced to fit. Place several for a larger world.

The **Pieces** tool paints on a construction plane that starts perpendicular to the scene host's up axis (Y by default). Click a thumbnail to select a piece, or press **B** to cycle through local and linked project models. **M** cycles through paint, replace and erase, which affect only room pieces attached to that scene host.

- **P** cycles construction planes. **R** turns the piece 90 degrees around the plane normal.
- With the grid off, the first point stays under the cursor and the brush skips overlapping boxes. Replacements keep the original center and skip pieces that would overlap a neighbor.
- With the grid off in Paint mode, press **E** to toggle edge alignment. Start anywhere and drag along a plane axis. The first half-width crossed locks the direction for the stroke. The rotated piece dimensions set the spacing. Release and start another stroke to turn a corner.
- Center each mesh at its local origin. Preserve that pivot and the outer dimensions when updating a shared model. Use the scene host's axes and units for placement. Each piece gets a static box collider, one unit on each side by default.
- For a mesh at `project/game/scene/kit/wall.glb`, use `wall.glb.png` beside it for a thumbnail. Without a PNG, the palette shows its footprint on the active plane. To set full local X, Y and Z dimensions for preview, overlap tests and collision, put `{"kit/wall.glb":[1,3,0.2]}` in `project/room-kit.json`. Reopen Build to reload dimensions. Existing pieces keep their saved colliders until replaced.

To animate a scene, select an entity with a gameplay transform and choose **Timeline** in the Property Inspector. Use a prefab placed once in its domain. The timeline identifies each entity by prefab and local ID, so changing its display name does not break a track. Tracks show the display name, followed by the local ID when two entities share a name, with the stable ID below. Physics bodies keep control of their own transforms.

1. Choose **Position → X** from the property buttons. Enter a time in milliseconds and a value, then click **Set key**. The button names the time it will use and changes to **Replace key** when that time already has one. Try values 0, 6 and 8 at 0, 500 and 1000 ms. The interpolation button cycles through linear, step and smooth for the interval after the key.
2. Select another property or entity to add a track. **Next track** visits existing tracks. Use the key arrows to select a key, enter a new time and click **Move to ms**, or choose **Delete key**. **Undo** reverses the last edit.
3. To synchronize a sound, cycle through files from the project's `audio/` folder, enter 500 in the time field and set the sound duration in milliseconds. Click **Add sound**. To remove it, choose the same file and time and click **Remove sound**.
4. Drag the playhead to inspect poses. **Play** runs the tracks with sound. **Reset** restores the authored pose. Edits save to `cutscene/designer.timeline.json` without rewriting the prefab. Choose **Use at startup** to play this timeline when a new game starts. Designer keeps an existing, different startup cutscene intact.

To import an external model, choose **Add → Mesh / 3D Asset → Model file…** in the Domain Modeler, pick a file, and click **Add**. Expand the hierarchy, meshes, animation clips and dependencies before choosing **Apply import**. Designer uses files already in the project’s `scene/` folder in place.

To update every placement of a model, select one of its entities and choose **Reimport model…** in the Property Inspector. For older copies, use **Choose source…** to link the original file. The dialog lists the placements it will update. **Apply import** stays disabled until the source loads. **Reload preview** reads new edits. Review any missing node, mount parent or default animation references. **Apply import** keeps the resource ID and leaves prefab transforms and other placement settings alone. Cancel to leave the project unchanged. Built-in shapes such as spheres have no source file, so Designer does not offer to reimport them.

**Refresh textures and other dependencies from source** also updates files when the model itself has not changed. Clear it to keep the project’s existing dependencies. The game’s `.bluelava/imports/` folder stores this choice and the source path relative to the game folder. Keep it in version control and preserve the relative layout of the original files when moving the project. These settings stay out of cooked game content.

From the project directory, supply a source once to link an existing model. Omit it on subsequent runs, including after linking in Designer.

```sh
bluelavacli reimport . @scene:models/hero.glb ../art/hero.glb
bluelavacli reimport . @scene:models/hero.glb
```

For an animated model, select **scene.mount** in the hierarchy. Set **Skin mesh node** to a skinned node such as `Near` and **Skeleton root** to its imported joint ancestor, such as `Hip`. Sulfur keeps the imported bind matrices and joint weights. Set **Morphs** to `Smile=0.25, Blink=0.75` to override those channels after clip sampling. Clear the field to use the clip and asset defaults.

For distance-based detail, put independent mesh nodes from the same asset in **LOD meshes**, for example `Near,Mid,Far`. Enter `10,30` in **LOD distances**. Each threshold must be positive and greater than the previous one. Zoom the camera to see the active level in the inspector. At 10 host units from the mount origin, Sulfur selects Mid. At 30 it selects Far. Missing or ambiguous node names and invalid settings appear in the same inspector.

To inspect one entity, double-click it in the Domain Modeler hierarchy or select it and choose **Preview entity** in the Property Inspector. A single click still selects for editing. The preview shows the entity's fields beside the model. Click a field to see its full value. Drag to orbit, Shift-drag to pan, scroll to zoom and use **Frame** to recenter. Toggle individual meshes, the grid or **Isolate** to compare the entity with its surroundings.

Pick a named clip, set **Loop** and **Sound**, then press **Play**. Sound uses the entity's attached audio source with its volume and pitch. Choose **Sound only** to audition it separately. **Stop** ends playback. Closing the preview restores the editor camera and scene without writing to the prefab.

**Load material** tries a JSON surface on the preview's meshes. Save the following example as `copper.json` and select it. The three RGB channels, metallic and roughness each range from 0 to 1. **Original material** restores the authored surfaces.

```json
{"baseColor": [0.95, 0.47, 0.22], "metallic": 0.85, "roughness": 0.32}
```

To keep a color on one object, select it and enter `#RRGGBB` in **Color** in the Property Inspector. Only that placement changes. The shared material, the model or built-in shape and its other placements stay as they are. **Use shared color**, or an empty field, removes the override. The color is saved in the prefab as a `bluelava.scene.material` component, which the Player applies too. Textures and vertex colors combine with it as they do with the shared color.

Use the **Edit** menu or **Ctrl+X**, **Ctrl+C** and **Ctrl+V** to move text between Designer and other applications. Build output and status messages are read-only, but you can select and copy them.

At the 2D end of the slider, the Domain Modeler is in 2D mode. The view stays front-on, **Add** starts on **2D Quad** and leaves out cameras, 3D shapes and lights, and the inspector turns off the fields a flat scene does not use. Designer saves the slider position in the project's `project.json`.

To check the framing without starting the game, click **Game camera** in the Property Inspector. The viewport shows what the Player's window shows when the domain starts, inside an orange frame, and names the camera and window shape above it. Choose another shape under **Window**. The list starts with the project's own window size. A scene without a `Viewpoint` uses a default view that fits every object, so it moves when you move them. To use a camera you added with **Add → Camera**, select it and click **Use in game**. The hierarchy marks it as the game camera, and the preview and the Player both use it until you choose another camera or click **Stop using in game**. The preview follows edits in the inspector and changes to the scene's file. Click an object to select it. Keyboard shortcuts and camera movement stay off until you click **Editor view**, which returns to the editor view where you left it. The preview does not move the game's camera or save anything.

To give a 2D entity a picture, select it in the Domain Modeler and click **Choose artwork** in the Property Inspector. Pick a PNG or SVG. Designer copies files from outside the project into the game's `asset/artwork/` folder and reuses files already under `asset/`. The picture keeps its proportions and moves with the entity. **Replace** picks another file and **Clear** returns to the plain quad. Neither changes the entity's transform, audio or scripts. Designer draws an SVG to a PNG when you choose it, so choose it again after editing the file.

To animate a 2D quad, select it and open **Artwork → Clips**. Choose **Sheet**, enter the row and column counts, and press **Slice**. The cells must divide the image evenly. **Sequence folder** reads equal-size PNG and JPEG files in filename order. Use zero-padded names such as `walk-01.png` and `walk-02.png`.

- Name the clip and click source frames to insert them after the selected frame. Use **Clear frames** to start fresh. Select a timeline frame and use **Move left**, **Move right** or **Remove frame**. Drag the timeline to scrub.
- **New clip** adds a named sequence using the same source. **Frame ms** and **Loop** apply to the current clip. Origin X and Y apply to the whole sprite, measured from the upper left. Use `0.5, 1` for bottom center.
- **Play / Pause** previews the clip in Designer. Choose **Set default** and **Save clips** to start that clip when the entity is placed. Reopen **Clips** to edit it. Missing images, changes to image dimensions and references outside a resized grid are flagged. Select a replacement source and repair the affected frames before saving.

To paint a level, choose **Add → 2D Tile Map**. Give it a name, browse for a PNG, JPEG or WebP atlas, and enter the square cell size, outer margin and spacing in pixels, in that order. **Map size** sets the width and height in cells of a new map. Use a new prefab for the default 32 × 18 camera, or select a prefab with an existing 2D scene to mount the map in it.

- Pick a tile in the palette. The preview on the right shows its region. **Solid** marks every occurrence of that tile in the map. Orange lines show collisions.
- Choose a layer above the palette. A new map has **Floor**, **Walls** and **Decor**, ordered back to front. Paint or erase by dragging. **Fill** replaces connected matching cells. Drag **Select** over a rectangle and click to stamp a copy. **Undo** reverses one change and **Redo** repeats it.
- Scroll to zoom and drag with the right or middle mouse button to move a large map. **Fit** shows as much of it as possible.
- **Map…** changes the size and the layers. Pick the **Anchor**, the part of the map that stays in place, and cells are added or cut on the other sides. The cells that remain keep their place in the level. Add, rename, reorder or delete layers in the same dialog. **Apply** warns before it discards painted cells, and one **Undo** reverses all of it. A map can have up to 4096 cells on a side, 32 layers and 262,144 cells in all layers together. Saving needs the painted ones to fit in a 16 MB scene, which is about 65,000 cells or more.
- The coordinates below the canvas identify the lower-left corner of the hovered cell. A new 32 × 18 map spans X −16 through 15 and Y −9 through 8, with one world unit per cell. The camera still shows 32 × 18 units whatever the map's size, so move it to follow the action in a larger level.
- **Save** writes the editable map and generated scene under `project/game/asset/tiles/`. Adjacent solid cells in each row share a static box. Reopen the map by entering its name with the file field empty. To reuse the palette and solid flags in a fresh map, choose a new name and browse to the saved map JSON in the same project.

Objects are drawn in a scene. The first shape or model added to a prefab without one is not visible yet, and the viewport and the Property Inspector offer **Add 3D scene**, or **Add 2D scene** in the 2D view. It adds a scene with a camera, a light and a background to that prefab and puts the prefab's objects in it, without changing them, the view or the selection. When the prefab already has a scene, the Property Inspector offers that one, and asks which to use when it has several.

To show a game's 2D world behind its HUD, choose **Add** then **2D Scene** in the prefab that holds its entities. The player draws that scene behind the screens while the domain runs, and no script is needed. In a project made earlier, select the scene and click **Show in game**. **Hide from game** stops showing it. A domain shows one scene. To start the game from a menu, give the button a **New game** action followed by **Show** for the HUD screen, list the menu's domain in `session.menuDomains` and set `session.startInMainMenu` to `true` in `manifest.json`. Leave the HUD's background unset so the scene stays visible. Designer reports a missing step in the Property Inspector and the build log.

To start over with a game's artwork and audio, select it in **Projects** and choose **Clone**. Designer creates a separate project with the same files and paths under `asset/`, `audio/`, `font/` and `video/`, and a new manifest. Interfaces, scripts, scenes (including the 3D models in `scene/`), settings and build output are not copied, and the original project is not changed.

In **UI Designer**, select a control in the hierarchy and use **Visible** in the Property Inspector to set whether it appears in Player. Controls default to visible. To restore a hidden control, select its **(hidden)** row and check **Visible**. Use **Show hidden** to see hidden controls on the canvas without changing the saved screen. A hidden parent also hides its children in Player.

In **UI Designer**, open a screen and use **Screen background → Choose image** in the Property Inspector. PNGs fill the screen with a centered crop. SVGs are scaled to fit inside the screen and centered. Designer copies external artwork into the game's `asset/backgrounds/` folder and reuses files already under `asset/`. **Clear** removes the background from the screen. Shared images remain available.

In **UI Designer**, open the screen you want players to see first and check **Show at startup**. To verify the saved startup sequence, switch to **Projects** and choose **Build → Run**. Opening other screens leaves the choice alone. Check **Show at startup** on another screen to switch, or uncheck it on the startup screen to clear the choice. Designer saves this choice as the `bluelava.designer.startup` instance and leaves other startup entries in place. If the game has no UI capability, Designer adds `bluelava.ui` as optional so the game can still run headless.

To animate artwork separately from the background, select **Image** in the palette and choose a PNG or SVG. Drag its handles, or set fixed width and height in **Layout**, to resize it. Select the image, a label, a button, a checkbox or a text field and open **Motion**. Enter start and end offsets in pixels from its layout position. Positive X moves right and positive Y moves down. Choose **Once**, **Loop** or **Back and forth** and set the seconds for one trip. For falling food, try a start Y of `-100` and an end Y of `720` with **Loop**.

Choose **Apply**, then **Preview** to play all motion on the canvas. **Stop** restores the editing positions. To delete a path, choose **Remove motion** under **Playback** and apply it. The player keeps moving buttons clickable and lets clicks pass through moving artwork.

Select a button and choose **Click action** in the Property Inspector. **Show** opens another interface and hides the current one. To go back, give a button on the second screen a **Show** action targeting the first. **Quit game** requests a normal session exit. **None** clears the action. The **Binding** field controls the button’s value independently. Test with a click or focus the button with Tab and press Enter.

**Call** lists zero-argument functions declared by game scripts in the manifest’s `scripts` list. For example, a script definition named `menu` with `"handlers": ["startDive"]` offers **Call menu.startDive**. Implement `startDive` in the script program. The player calls it on the active script with its existing permissions. Designer checks the declaration and program file. The script runtime resolves the function when the button activates.

A script whose `update` needs longer than a frame, such as a computer player choosing a move, can set `"backgroundUpdate": true` in its script definition. The game keeps drawing while the update computes, and the next update starts once it has returned, with the time that has passed as its delta. Engine functions still work and take effect while the update runs, so other scripts and the player can see its changes before it has finished. The script's timers, events, handlers and other entry points wait for the update to return. One update may compute for up to five seconds, or for the processor time its sandbox allows. In a background update, pass callbacks to functions such as `timer_add` by name. Systems the script registers must be parallel.

To center a menu, select the column holding the buttons and open **Layout** in the Property Inspector. Set both **Children horizontally** and **Children vertically** to **Center**. Set **Gap between children** for spacing and **Padding** for the inset around the group, then click **Apply**. The column needs room around its children. The root column of a new screen already fills the screen.

To resize a control on the canvas, select it and drag a handle on its edge or corner. The opposite edge stays in place, and the inspector shows the size in design pixels while you drag. Press Esc before letting go to cancel. Each drag is one undo step. A control placed by its container has handles only on the edges that can move, and one that its container centers grows on both sides. A percentage, **Fill** or **Stretch** dimension has no handles because the layout sets it. To limit a control's size, add `minWidth`, `minHeight`, `maxWidth` or `maxHeight` in pixels to it in the screen's JSON file. The handles and the game both keep to these limits.

Select any control and open **Layout** to size it by content, fixed pixels, a percentage of available space, or a weighted share of remaining space (**Fill**). **Alignment in parent** overrides horizontal alignment in a column or vertical alignment in a row. **Stretch** expands content-sized controls across that axis.

Select a button and open **Button style**. Choose **Primary** to highlight the main action, or set the fill, border and caption colors for individual states. The focused border sets the keyboard focus ring. Enter `#RRGGBB` or `#RRGGBBAA`, or leave a field empty to inherit its color. Use **Choose SVG** on the Normal row to override the button background with a Sulfur skin. Hover, Pressed and Disabled can have their own SVGs. Focused sets the focus artwork. **Clear** removes one override. **Apply** imports external files and updates the button. Skins take precedence over fills and borders.

The samples update as you edit, including a chosen SVG and the button caption. Hover, Pressed and Disabled fall back to the Normal SVG. Focused shows the Normal SVG with the focus artwork. Invalid artwork is marked on the sample. Files are imported only on **Apply**. **Cancel** leaves the button unchanged. Click **Apply**, then use the dropdown beside **Button style** to preview Normal, Hover, Focused, Pressed or Disabled on the canvas. Previewing a state leaves the button's behavior unchanged. **Restore defaults** resets the variant and colors while keeping fonts, sizes, artwork and actions.

Select a label, button or other text control and open **Typography** in the Property Inspector. Choose Liberation Sans for regular and bold weights, or use **Choose TTF** to select a TrueType face. The weight list also offers matching files such as `Ocean-Regular.ttf` and `Ocean-Bold.ttf` in the same folder. **Apply** copies only the selected external face to `asset/fonts/`. Use a font you can distribute with your game.

Enter the size in pixels at the screen's reference resolution and a text color such as `#FFD65B` or `#FFD65BCC` with alpha. Leave either field blank to inherit its default. Labels stay transparent by default. Set **Label background** with a hex color or choose **Midnight blue** (`#191970`). Clear the field and click **Apply** to remove the override. **Restore defaults** followed by **Apply** clears the normal text overrides and keeps other styling and imported files.

In **UI Designer**, open **Sounds** to generate a **Bubbly click** (0.25 seconds) or **Whale call** (2 seconds), or use **Import audio** to select a WAV, OGG, FLAC, Opus or MP3 file. Give the effect a unique name and choose **Save sound**. Designer stores it in the game’s `audio/` folder and enables audio in the manifest. Select a button, choose **Play sound** under **Click action**, then pick the sound under **Target**. To keep an existing action, click **+ Add** before choosing **Play sound**. Use **<** and **>** to select a step and **Up** or **Down** to change its order. Choose **Remove this action** to delete the selected step. The player runs the steps once per activation and waits up to 750 ms for a click sound before quitting. Use **Build and Run** to try it.

In **Domain Modeler**, select an entity and choose **+ Add → Audio source** or **+ Add → Load file** to attach a sound directly. Pick the **Sound** from the game’s `audio/` folder and set its **Volume**, **Loop**, **Autoplay** and **Spatial (3D)** options. A spatial sound follows its entity when the entity shows a scene and otherwise plays from the position you enter. Scripts can start a source that does not play by itself. Designer enables audio in the manifest and declares the `bluelava.audio.output` setting, which the player needs to send a game’s sounds to the speakers. Select the source and choose **Remove component** to detach it.

#### Balance the game's sounds

Every sound plays in a group: the **Group** of its audio source, `ui` for the sounds of interfaces, or a name that a script chooses. Select an audio source or its entity and choose **Audio mixer…** to set how loud each group is.

- Pick a sound in several groups and choose **Play** to hear them together, for example a music loop under a button click. Drag a level while they play. Spatial sounds play without their position here.
- The meters show the peak of each group and of everything together. **Clip** and a red meter mean that the sound went over full scale and distorts; turn something down, then choose **Clear clip lights**.
- **Mute** and **Solo** help you listen. Like the sounds you play here, they are never saved.
- **Add group** adds a group that only scripts use, or one that other groups feed.
- **Routing and effects of** picks a group or the master. **goes to** sends the group into another group instead of straight to the master, so `music` and `ambience` can share the level and effects of one `world` group. Designer does not let you choose a group that would make a loop.
- **Add effect** adds an equalizer, compressor, reverb or limiter. Sound passes the effects from top to bottom, and then the group's level. The master's effects come after its level, so a limiter there catches everything. **Up** and **Down** change the order, and **Turn off** lets you compare. You hear each change at once.
- An effect that this version does not know is marked **not supported**. It is left out of the sound and kept in the file.
- **Save mix** writes the levels, routing and effects to `audio/mix.json`, and Undo takes them back. **Cancel** changes nothing.

There is one mix for the whole game, and the Player plays it with the same code as the mixer. The player's volume settings and the gains that scripts set multiply its levels and do not change them. A game without `audio/mix.json` plays every group at 100% without effects. A game reads the mix when it starts, so restart a running game to hear a saved change there.

In **Input**, choose **Add context**, **Add action** and **Add key** to set up a game’s keyboard controls. An action can use one key, two keys for an amount or four keys for a direction, each with optional Ctrl, Shift, Alt or Super. Designer refuses duplicate identifiers and marks keys that trigger two actions in the same context. The controls are stored in the game’s `input/` folder, and Designer lists them in the manifest. Gamepad and mouse bindings show in the list and stay as they are in the file. Scripts read an action by its identifier, for example with `input_action_active`, once `scripting.api.input` is on in the game’s configuration.

Select an action to see what triggers it and what uses it. **Triggered by** lists its keys, buttons and sticks. **Used by** lists the scripts and cutscenes that read it, with buttons that open the script at that line or show the entity it is attached to. **Not used** means that nothing in the project reads the action. **Use cannot be determined** means that a script works out the name of the action while it runs, or that the project has a compiled script without readable source or a native module. For an action that nothing receives, choose what should react and a script under **Connect it**, then **Continue on Script page**. Designer reads the script files without running them.

**Flow Editor** shows how a game moves from one step to the next: cutscenes, the main menu, the pages and dialogs of a screen, playing, pausing and quitting. Solid lines come from the project's JSON files, dashed lines were read from JavaScript and D scripts, and dotted lines lead to a script that Designer cannot follow, such as a Python script or a compiled script without its source. Drag the background to move the graph, scroll to zoom, or search for a screen or button. Select a step or a line to list what leads there and away. A way that a script makes opens the script at that line, and one from JSON shows its button. Similar steps are gathered into one; click it to show each. A page without a name of its own is Designer's reading of which parts of a screen take turns. If that reading is wrong, select the screen and correct it under **Pages**. Designer reads the files without running them, and the graph follows when you save a script or change a screen in UI Designer.

Build the flow in the same graph:

- **Add screen** creates a screen. Drag from the dot below the game's first step to a screen to open it at startup, or tick **Open when the game starts**.
- Drag from the dot below a screen, page or dialog to another step, then choose the button that leads there or let Designer add one. A step for a playing, paused or closed game gives the button the matching built-in action.
- Select a step and one of its buttons to change its text and every action of a click, as in UI Designer, or to remove one.
- Select a solid line and drag the dot at its end to lead the button somewhere else. Lines from scripts stay where they are: change them in the script.
- Drag a step to move it. From then on the steps stay where they are until you choose **Arrange again**.

These edits write the same screen files and `manifest.json` as UI Designer, and Undo and Redo on this page step through them. Where the steps are and which parts are pages is kept in `.bluelava/flow.json` in the game folder. Keep it in version control; it stays out of cooked game content.

In the Flow Editor, **All scripts** opens the script editor with every script of the project, and **Back to flow** returns to the same place in the graph. In the script editor, suggestions for Blue Lava functions and your project's functions appear under the code as you type JavaScript or Python. Click one, or press Ctrl+Space for the first. Inside a call, Designer shows the current argument and which API the function needs. It tells you when the script does not request that API or the project does not allow it, and never changes either. **Go to definition** (F12) opens the project function at the caret, and the button beside **Registered handlers** opens the function of a handler. **Find in project** (Ctrl+Shift+F) lists every line that holds the name, with its file and line number. Definitions cover JavaScript, TypeScript, Python, Java and D. Search covers every script file the page lists, up to 256 KB each. Save a file to find its new functions from other files. Designer reads the files without running them.

### Share a theme across UI screens

Select one control in UI Designer and edit its typography, spacing or button artwork.
Enter a **Screen theme** such as `Ocean` and choose **Publish style**. Leave **Variant**
empty to set defaults for that control type. To create a variant such as `Danger`,
edit just the fields that should differ, enter the variant name and publish again.
Publishing moves local appearance settings into the shared style and keeps the
control's text, position and actions on the screen.

On another screen, select a control, enter the same theme name and choose **Apply**.
The theme covers the whole screen. The variant applies only to the selected control.
The inspector lists inherited and local values. Local edits survive theme updates.
**Reset local style** clears the selected control's style, state artwork, padding
and gap so it inherits again. Clear both name fields and apply to detach the screen.

Use the button preview to check normal, hover, focused, pressed and disabled states.
Keep `.bluelava/themes/<name>.json` alongside the project's other source files in
version control. Cooking picks up changes to the theme even when the screen files
are unchanged. Rebuild the Player package to see the updated screens.

### Edit several UI controls together

In UI Designer, click rows in **Controls** to toggle them or Shift-click to
select a range. On the canvas, Shift-click adds a control and Ctrl-click
toggles it. Press Esc or choose **Clear selection** to start over.

Drag a selected control to move the absolutely positioned members together.
Controls laid out by their container stay in flow. Use **Move up** or
**Move down** to change sibling order. Moving, duplicating or deleting a
parent includes its selected descendants once.

The inspector shows **Mixed** for differing visibility or enabled states.
For a selection of text controls, **Mixed text** means the field starts blank.
Typing replaces the selected texts together. Leaving the field untouched
preserves them. Each group edit takes one undo step.

### Copy a selection to another domain or screen

In Domain Modeler, select entities in the hierarchy or viewport. In UI
Designer, select controls in the Controls tree. Use **Edit → Copy** (Ctrl+C),
choose a destination in the same project, then **Edit → Paste** (Ctrl+V).
Ctrl+D still duplicates in place. While typing, clipboard commands and
Select All apply to the text field.

- Select a destination prefab or scene for entities. Copying a scene host
  includes its placed entities. When moving a mount to a different scene,
  Designer places it at the scene root and reports any named parent it cleared.
- Select a container to paste controls inside it, or a leaf to paste after it.
  The screen root itself cannot be copied. Bindings, actions, handlers and
  layout travel with each copied subtree.

Each paste assigns new IDs and takes one undo step. Designer reports skipped
links to missing targets. Selecting both a parent and its child copies the
child once.

### Paint and test a navigation surface

Select one scene or mounted mesh in Domain Modeler and choose **Paint navigation**.
The grid follows the selected entity. Paint the walkable footprint yourself,
including walls and openings. The tool does not infer slopes, collisions or
clearance from triangles of a mesh. Each entity supports one plane of up to
16,384 cells.

Terrain is the exception. Cells lie on its ground, and ground steeper than the
definition's **Walk slope** is not walkable. Sculpting or changing the terrain
marks its navigation as stale. Choose **Cook & save** to paint it on the new
ground. Until then, `bluelavacli cook` warns about it.

1. Set **Basis** to the two local grid axes followed by the normal. Use `xzy`
   for a floor at constant Y or `xyz` for a floor at constant Z. **Plane** sets
   the coordinate along the normal. Set **m/unit** to the length of one local
   unit in meters. Cell spacing, radius, height and clearance use local units.
2. Drag **Walk** to fill a rectangle or **Block** to remove cells. Both ends
   snap to the nearest cell center. Repainting with Walk clears cost and ceiling.
   Use **Value** with **Cost** for a positive entry cost (default travel cost 1)
   or **Ceiling** for available headroom. Drag **Link** from one walkable cell
   to another for a one-way shortcut. **Unlink** removes links by their origin.
3. Place **Start** and **End**, enter actor radius and height, then choose
   **Cook & save** before changing selection or closing. **Undo stroke** removes
   the last brush operation. The saved prefab participates in Designer undo.
   Green cells fit the actor. Red cells have insufficient clearance and red
   crosses are obstacles. Cyan shows the route. Amber cells indicate stale data.
   Review the paint and cook again after changing the mesh or grid settings.
4. To test a doorway at spacing 1, paint from (-4,-3) to (4,3), block the column
   at 0 and reopen (0,0) with Walk. Set Start and End to (-2,0) and (2,0).
   Radius 0.25 gives five waypoints. Radius 0.6 gives `unreachable`.

Run `bluelavacli cook <project>` or `bluelavacli build <project>` to compile
the strokes into cells and links in the Wardrobe prefab. Gameplay can call
`SceneNavigationComponent.query` or use the scene script surface on the entity
that owns the grid. Queries take entity-local coordinates, project onto the
plane and snap to cell centers. They return local waypoints, including both ends.

```js
const route = JSON.parse(bluelava.scene_path(domain, entity, -2, 0, 0, 2, 0, 0, 0.25, 1.8));
if (route.status === "ok") follow(route.waypoints);
```

An endpoint outside the painted area or invalid dimensions give `invalid`.
A blocked route or insufficient clearance gives `unreachable`. The search uses
four neighbors plus explicit links. A link tests clearance at its ends and
charges the destination cost. The maximum supported radius is 64 cells.

### Adjust lighting, fog and post-processing

In Domain Modeler, select the entity that owns the scene and choose
**Fog and post-processing**. This adds or opens `bluelava.scene.effects`.
**Inherit** keeps the scene's global fog. Choose **off**, **linear** or
**exponential** to override it. Visibility range uses scene units and RGB
channels run from 0 to 1. Local fog in the scene still takes precedence.

Sulfur applies the built-in effects in a fixed order. Adjust ambient
occlusion and bloom, choose **none**, **reinhard** or **aces** for tone
mapping, then set brightness, contrast, saturation and tint. The effects
start disabled. Use **Game camera** to check the result from the Player's
viewpoint.

Add a point or directional light and select **Light settings** to open
`bluelava.scene.light`. Choose point, directional, spot, ambient or area.
Move the entity to position the light. Direction is a nonzero vector,
spot angles are in radians, and area lights support rectangle, disk and
sphere shapes. Shadows also depend on the Player's graphics settings.

Changes save to the prefab and refresh the viewport. Ctrl+Z and Ctrl+Y
undo and redo each change. Scenes without the new components keep their
existing settings. These are real-time effects and require no light bake.

### Edit a material while looking at the mesh

In the Domain Modeler select an entity, open **Entity preview** and choose **All sections** or a section number. A number selects that section on each mesh of the entity. Enter a color such as `#CF9343` and drag the sliders. The preview updates before you release the slider.

- **Lit · PBR** keeps the mesh's existing texture maps and uses color, roughness and metallic.
- **Multiply → Unlit** tints an image from the game's `asset` folder. Leave the texture empty for a solid color. **Add → Unlit** adds color to the image. Gain controls the strength of the color. The diagram shows how the inputs feed the output.
- **Save shared** writes the named material and binds it to this entity. Load that file on another entity and save shared to reuse it. **Save a copy** creates a separate resource and changes only the selected entity's binding. Closing without saving discards the preview. Undo restores the previous files.

Lit materials live in `asset/materials`. Unlit graphs and generated fragment shaders live in `shader`. Edit the JSON graph through Designer because saving regenerates its fragment source. The development tools compile it to SPIR-V. The production Player loads the cooked program.

### Translate and preview a menu

In **UI Designer**, save the interface and choose **Extract text**. Give each control with text a unique identifier first. Choose **Languages** to open every message of the project:

- **Add** or **Remove** a language and choose the **Project default**.
- The list shows what a player sees in the chosen language and marks a message that is missing, comes from another language or has wrong placeholders. **Only messages that need work** hides the rest.
- Choose a message to edit its **Translation**, or enter a new **Message key** for text that only scripts show. **Go to control** opens the interface that uses it. **Show in list** in the inspector leads back from a control to its message.

Select a language above the canvas to preview it, **Pseudo (+30%)** to stress the layout or **Source** to return to the original. The inspector names controls that are cut off and fonts that cannot be read. Previewing leaves saved preferences and UI files alone.

```sh
bluelavacli extract my-game
bluelavacli import-catalog my-game --catalog translated.json
bluelavacli validate my-game
bluelavacli run my-game --locale fr-CA
```

Send `project/game/asset/localization.json` to translators. Import replaces the whole catalog. Re-extracting updates source locations and keeps translations keyed by interface and control ID. Validation reports missing translations even when fallback can supply them. Existing projects need no catalog.

The game uses the first of these that applies:

1. The language that a script set with `bluelava.ui_set_locale("ja")`, for this run only. An empty text ends it.
2. The player's saved choice, the setting `ui.language`. Save it with `bluelava.settings_set("ui.language", "fr-CA")`. `run --locale` replaces it until the player chooses again.
3. The languages of the operating system, in the player's order, that the project has.
4. The project default.

A missing regional translation falls back to the parent language, then the project default and finally the source label. The Player reports it once on the console, and shows `[key]` when nothing supplies the text. Open menus, dialogs and score displays change at once and keep their focus and typed text.

A message can hold named arguments with a format, and plural forms with the categories of the language:

| In a message | Example in `en` and `de` |
| --- | --- |
| `{name}` | the argument as it is |
| `{points, number}`, `{ratio, number, 2}` | `1,234.5` and `1.234,5` |
| `{done, percent}` | `45%` and `45 %` |
| `{price, currency, EUR}` | `€9.50` and `9,50 €` |
| `{day, date, long}`, `{day, datetime}`, `{day, time}` | `January 1, 2027` and `1. Januar 2027` |
| `{"one":"{count} life","other":"{count} lives"}` | the form that `count` needs |

Dates are ISO text such as `2027-01-01T18:05:00Z` or seconds since 1970, and use the Gregorian calendar. Set **Arguments** of a control to sample values such as `{"count":3}` for the preview. A label with a data binding can use `{value}` or `{count}` in its message, as in `Score: {value, number}`. Scripts show a message with `ui_set_message(control, "lives", {count: 2})`, which follows later changes of language, or read it with `ui_localize("lives", {count: 2})`.

**Fonts** accepts an ordered list like `["content://@asset:fonts/menu.ttf"]`. Use TrueType fonts that cover the script. **Assets** maps images and icons, for example `{"content://@asset:play.png":"content://@asset:jouer.png"}`. For other resources, such as a sound, ask `ui_localized_resource` for the one to use. **Built-in labels** replaces the text of Sulfur's own buttons, as in `{"Cancel":"Annuler"}`. **Right to left** mirrors the layout. It starts checked for Arabic, Hebrew and similar languages.

### Preview and reuse a particle effect

Select an entity in Domain Modeler, open **Preview entity**, and switch to
**Particles**. Choose an emission shape and enter XYZ values separated by
spaces. For a one-shot effect, set **Per sec** to zero and give **Burst** a
positive count. Use `#RRGGBBAA` colors and three size multipliers for the
start, midpoint and end of each particle's lifetime.

Choose **Restart** to begin isolated playback. Valid changes update the
preview while you work. **Pause** freezes it, **Resume** continues it and
**Stop** clears it. The preview leaves gameplay scripts and physics inactive.

**Save effect** stores a named preset under `game/.bluelava/effects`.
**Attach** writes the settings to the selected entity. On another entity,
choose **Load effect** and **Attach** to create an independent copy.
Playback state stays in the preview. For image textures, Designer generates
a textured quad under `game/asset/designer/particles` on attachment.

### Playtest a level or screen

**Run** and **Build and Run** use the active editor selection. In **Domain Modeler**, select a domain or anything under it to play that level or menu. In **UI Designer**, open the screen to try. Switch to **Projects** or select the manifest to run the normal startup sequence. The Build menu and the bar under the page buttons name what Run starts, and the bar lists the startup screens and timeline that a selected level or screen skips. **Run project** runs the normal startup sequence without changing the selection. The bar also shows whether the last command failed, and **Show output** opens its log. Build and Run remembers your choice while the build runs. The bundle always uses the saved startup settings.

The development CLI accepts one domain ID or UI definition ID per run. For example, try the platformer level, its menu screen, then its normal startup.

```bash
./bin/bluelavacli run examples/platformer --domain level
./bin/bluelavacli run examples/platformer --interface platformer
./bin/bluelavacli run examples/platformer
```

The Player starts the persistent menu domains and the requested gameplay domain with its prefabs. Screens that belong to no domain open first, as in a normal launch, so the scripts of a level can find them as they start. A screen uses its startup instance or definition and any domains named by its bindings. Give the screen a `domainIdentifier` when its controls depend on a level. Interface playtests require a window. Choose a domain instead if the same interface has multiple startup instances. Playtest targets cannot be combined with save restoration or `--new-game`.

### Run a local multiplayer test

Choose **Build > Run local multiplayer** or run `bluelavacli run my-game --multiplayer`.
The default starts two independent Players from one cook. Each gets temporary saves and
preferences. Live reload is off. **Build > Stop multiplayer**, Ctrl+C, or the first
process exit ends the group and removes the temporary data. Output identifies processes
by name and PID. Child streams are discarded because they can contain credentials.

For a reusable setup, save a private JSON file outside the project and pass
`--launch-config PATH` in place of `--multiplayer`. To use the file in Designer,
set `BLUELAVA_LAUNCH_CONFIG` to its absolute path before starting Designer.
The same variable applies to CLI `--multiplayer`.

```json
{
  "players": 2,
  "instances": [
    {"name": "Alice", "args": ["--new-game"], "overrides": {"--size": "960x540"}},
    {"name": "Bob", "args": ["--new-game"], "overrides": {"--size": "800x450"}}
  ]
}
```

Use 1–16 players. Omitted entries get numbered names. Each argument is a separate
string. Overrides follow common arguments and accept string values for `--size`,
`--frames`, `--principal`, `--display-name`, `--connect`, `--network-ca`
and `--manifest`. The launcher owns `--save-store` and `--user-config`.

For a game supporting remote authority, replace each client's `--new-game` with
`["--connect", "localhost:4433", "--principal", "alice", "--credential-file", "/private/alice.token", "--network-ca", "/private/ca.pem"]`,
using distinct principals and credential files. To launch a compatible local server
first, add this top-level field to the private profile. Supply your own server binary,
certificate and deployment database with matching token grants. Use absolute paths.
Only load trusted profiles. Keep tokens and keys in private files.

```json
"authority": {
  "binary": "/opt/bluelava/bin/bluelava-server",
  "args": ["--network-listen", "127.0.0.1:4433",
           "--network-certificate", "/private/server.pem",
           "--network-private-key", "/private/server.key",
           "--deployment-config", "/private/deployment.wdb"]
}
```

### Look inside a running game

Choose **Run with Designer Overlay** from the Build menu, or add `--designer-overlay` on the command line. The development Player then shows a panel at the right edge of the game's window. It works the same when Designer is closed.

```bash
./bin/bluelavacli run examples/causal-horizon --designer-overlay
```

**F10** hides the panel and shows it again. Clicks on the panel, and typing in its text fields and lists, do not reach the game.

- **Pause**, **Step simulation** and **Resume** control every domain. One step advances each running domain by exactly one update, and nothing moves between steps.
- **Instances** lists the live entities of each domain. Select a domain to see its clock, or an instance to see its source prefab, where that is known, its physics and its component values. Select a value to change it.
- **Scripts** shows the source of the loaded scripts. Check a line to stop there. A stopped script shows its call stack, its locals and the variables of the script, and **Step into**, **Step over** and **Continue script** move it on. These buttons step the script. **Step simulation** steps the game.
- **Profile** measures frames from **Start capture** to **Stop capture**. Click a bar to see that frame and how it differs from the one before. **Export capture** writes the frames to `build/profile/` in the project as JSON.

The clock of a domain shows its mode, its simulation time and its current step or tick, and says whether **Pause** and **Step simulation** affect it. A domain with a manual clock moves only when the game advances it, so **Step simulation** does not.

**Physics body, live** shows where the body is now, how fast it moves and whether it sleeps. Its collider comes from the component's settings. **Interactions in step** lists the contacts, collisions and triggers that physics reported for the instance in the last completed step, with the other instance, points and normals. A normal points away from the selected instance. The list stays as it is while the game is paused and follows the next step.

Type a value and press **Apply** or Enter to change the selected instance in the running game. The change does not advance time, and the next step uses it. While the game runs, it takes effect before the next tick. The overlay then shows the value that the instance holds, or why the change was refused. For the position, rotation and velocity of a body, the value in the field is the live one. A script or the simulation can change any value again in the next step. Values marked **(fixed)** cannot change here, and the overlay says why. Nothing is written to the project, other instances of the prefab keep their values, and the next run starts from the project again.

A run that Designer started also shows its state and the same controls under Designer's page buttons. **Inspect** opens the same list of instances, clocks, physics and values there. In **Flow Editor → All scripts**, **Toggle breakpoint** sets or clears a breakpoint on the line of the caret, before or during the run. Designer forgets breakpoints when it closes or opens another project.

Breakpoints work in JavaScript that runs in the Player's own process. Python, Java, WebAssembly and sandboxed scripts run as usual, and the overlay says why they cannot stop. Sulfur does not report graphics card timings, so the profile shows them as unavailable. Sound goes on while the game is paused.

To measure a run without the overlay, also without a window, name a file for the capture. Nothing is measured unless you ask for it.

```bash
./bin/bluelavacli run my-game --headless --frames 600 --profile-output profile.json --profile-frames 300
```

Select a captured frame in **Profile** to see the simulation tick, domains and systems. In a connected Designer run, open **Profile** and use **Previous frame**, **Next frame** or **Latest** to inspect the same details. Domain elapsed time measures the whole advance. System rows accumulate calls by domain, system and phase. Their elapsed times can overlap on parallel workers, so don't add them to estimate frame duration. CPU time measures the calling thread.

In the JSON export, each frame includes `tick`, `domains`, `systems` and `workloads`. Match a Compute dispatch, Compute batch or Math job across frames by workload ID. `submittedTick` records submission and `completionObservedTick` records when the engine collected the result, which can be later than hardware completion. A job still pending at capture end has no completion observation. Sulfur reports participating device counts for Math, without individual device names. Times are nanoseconds and unavailable counters are `null`. Each frame retains up to 256 system/domain rows and 256 workload events, with smaller limits for long captures. `detailsDropped` counts omitted details.

Bundles and packages contain the production Player, which has none of these tools.

### Record a gameplay movie

Choose **Run with Designer Overlay** and open **Movie**. Enter a new `.webm`
path, width, height, frames per second and total frames. Turn **Game audio**
on to include the game's stereo mix. Choose **Record movie**, then use **F10**
to return input to the game. The overlay stays out of the movie even when
visible. The recording ends at the requested count. **Stop and save** ends it
early and leaves the game running. **Stop game** also finalizes the file.

To record four seconds from startup and exit, run

```bash
./bin/bluelavacli run examples/platformer --record trailer.webm --size 1280x720 --record-fps 30 --record-frames 120 --record-audio
```

Use an existing writable folder and a new filename. Relative paths start at
the Player's working directory. Use even dimensions from 16 to 8192 pixels,
1–120 fps and 1–1,000,000 frames. Recording uses the windowed development
Player and full-window game panes. Inset and split-screen panes are unsupported.
Match the window aspect ratio when recording an existing overlay session.

The movie clock advances game time by one frame interval per captured frame,
so encoding can take longer than playback. The file contains AV1 video and
optionally 48 kHz stereo Opus. Audio capture requires the game's audio module
and routes its mixer to the movie during recording. Omit `--record-audio` for
silent video. The runtime tick limit `--frames` cannot be combined with movie
recording.

### Run and build a project

Choose **Run** from the Build menu to play. Hold **Space** to fire and press **Left Shift** to push nearby rocks away. To try the same workflow from the terminal, run the game, close it, then build a standalone copy.

```bash
./bin/bluelavacli run examples/causal-horizon
./bin/bluelavacli build examples/causal-horizon
```

Share the entire `examples/causal-horizon/bundle/` folder. It contains the game executable, runtime libraries, cooked content, and license notices. Players can launch the game without installing Designer, Bazel, or a compiler. To make an installer or archive instead, choose **Package...** from the Build menu. See [game packages](project.md#game-packages) for the formats and the tools they need.

Use the Icon picker in Designer to give the game its own desktop icon. See [application icons](project.md#application-icons) for Windows executable branding and Linux desktop integration.

## Use a coding agent

The [Blue Lava skill](skill/blue-lava/SKILL.md) teaches a coding agent the engine architecture, capabilities, project conventions, and component boundaries. Copy the `skill/blue-lava/` folder into your agent’s skills folder.

## Architecture

**Core** owns the engine context, domain lifecycles, gameplay state, capability selection, and resource coordination. **Player** loads game content and activates the requested providers. Choose providers for the capabilities your application needs. Extend the runtime with embedded scripts or authorized native modules through the [versioned C interface](include/bluelava/module.h).

[Sulfur](https://github.com/totalknowledge/sulfur) supplies the native runtime, Math, Graphics, and language infrastructure. [Wardrobe](https://github.com/totalknowledge/wardrobe) supplies structured storage and binary resources. Read the [architecture guide](https://totalknowledge.github.io/blue-lava/architecture.html) and [design decisions](ARCHITECTURE.md).

## Platform support

Linux binaries require glibc 2.43. Windowed applications use Wayland on Linux and Win32 on Windows, with Vulkan on both. WebTransport, remote Server Admin sessions and script sandbox workers are available on Linux only in this release.

### Find and reorganize resources

Select an entity in **Domain Modeler** and use **+ Add**. Search for a component or preset, load a file, link another entity in the prefab or create a linked entity. The Inspector shows editable properties for the selected component. **Remove component** explains when another component requires it.

Search the **Entity Browser** by resource name or type, or search for “missing”. **Find next entity** cycles through matching owners, including entities in prefabs outside the startup domains. Select an assigned resource in the Inspector and choose **References…** to see other owners and the fields that use it.

| Resource | Where to inspect or change it |
| --- | --- |
| Model | Select the scene or mount and inspect its `scene` property. Preview the entity or choose **Reimport model** to review affected placements. |
| PNG or SVG artwork | The mount’s `scene` points to a generated quad. Use **Choose artwork**, **Replace** or **Clear**. |
| Sprite sheet or sequence | Open the mounted sprite clip to edit its frames and image list. |
| Tile atlas | Open the tile map to inspect the atlas image used by the mounted scene. |
| Audio | Edit the source’s `resource` or a button’s **Play sound** target. |
| Screen artwork, TTF fonts and SVG skins | Choose **Edit screen**. Use the background, image, typography and button style controls to change the root skin, image, font or state skins. |

Saving an unowned screen creates a matching prefab entity. Use **+ Add → Link screen** to associate it with an existing entity. The entity’s `interfaces` list records ownership without changing startup or navigation. Load files when assigning them. Designer removes unchanged copies it created when their last reference goes away. Original source files and pre-existing files are preserved.

To move or rename a file, enter its full destination, for example `asset/buttons/start.png`. Choose **Preview move**, review the report, then **Apply**. The destination folder must already exist within the same category (`asset`, `audio`, `font` or `scene`). **Preview delete** blocks files with known structured references. Definition and script files are searchable only. Dynamic references and non-JSON formats need manual review. Use **Undo** or **Redo** in the reference dialog to restore the file and affected documents together.

## Build from source

Use Bazel 9.3.3 or Bazelisk. Bazel selects LDC 1.43.0 on Linux and DMD on Windows.

**Windows x86-64** requires Git for Windows, Visual Studio 2026 C++ Build Tools, the Windows SDK, LLVM, Python 3 and Rust with the MSVC target. Run `bazelisk build --config=release //...` in the checkout. Bazel downloads and verifies the official Sulfur SDK (0.26.1231 or newer) and builds Wardrobe 0.26.1221 from source. The Sulfur SDK does not link with Visual Studio 2022.

**Linux x86-64** requires Clang, Python 3, pkg-config and binutils. Bazel fetches and verifies the official Wardrobe 0.26.1221 client and the latest compatible Sulfur SDK (pinned fallback 0.26.1231) in `external/`. Blue Lava requires Sulfur 0.26.1231 or newer.

```bash
git clone https://github.com/totalknowledge/blue-lava.git
cd blue-lava
bazel build //...
bazel test //...
bazel run //player:bluelava-player-headless -- --frames 10
```

See the [source build guide](https://totalknowledge.github.io/blue-lava/getting-started.html) for SDK paths, development prerequisites, the windowed Player, and targeted tests.

## Contributing

Open a [GitHub issue](https://github.com/totalknowledge/blue-lava/issues) with a small reproduction, or see the [contributor guide](https://totalknowledge.github.io/blue-lava/contributing.html) for setup and pull requests.

## Support Blue Lava

If you find Blue Lava useful, please consider making a donation to support its continued development. Your support helps fund new features, testing, documentation, and ongoing maintenance.

Blue Lava is free and open-source software. Donations, code contributions, bug reports, and GitHub stars are all greatly appreciated.

[**Donate through GitHub Sponsors**](https://github.com/sponsors/totalknowledge)

## Licensing

The redistributable runtime and reusable libraries are MIT-licensed. Development-only tooling uses GPL-3.0-or-later. Independently created games, assets, and scripts keep their own licenses. See the [licensing overview](LICENSE.md), [MIT license](LICENSES/MIT.txt), and [GPL-3.0-or-later license](LICENSES/GPL-3.0-or-later.txt).
