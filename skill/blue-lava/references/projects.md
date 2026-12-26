# Game projects

## Layout

```text
my-game/
  project.json            Project settings for the tools
  project/game/
    manifest.json         What the game is and what starts with it
    configuration/        Settings, including script permissions
    prefab/               Entities and their components
    scene/                X3D, glTF and other scene files
    script/               Script definitions (.json) and programs
    script/src/           Optional sources and build hook, never cooked
    ui/                   Interfaces
    input/                Actions and key bindings
    asset/ audio/ video/ shader/ cutscene/ persistence/ module/
  build/                  Cooked databases (generated)
  bundle/                 Finished game (generated)
```

A definition's address is `<provider>://@<folder>:<name>`. JSON definitions drop the extension and other files keep it: `content://@ui:main-menu`, `content://@scene:world.x3d`, `game://@script:game.js`. Inside the manifest and prefabs, scripts are listed as `@script:game`.

## manifest.json

```json
{
  "identifier": "demo",
  "title": "Demo",
  "version": "1.0.0",
  "packageKind": "game",
  "supportedEnvironments": ["client"],
  "requiredCapabilities": ["bluelava.window", "bluelava.ui", "bluelava.scene.presentation"],
  "startupDomains": [
    { "identifier": "world", "name": "World", "stepMode": "fixed", "fixedDeltaNanoseconds": 16666667 }
  ],
  "startupInstances": [{ "domainIdentifier": "world", "prefabIdentifier": "world" }],
  "startupInterfaces": [
    { "interfaceIdentifier": "content://@ui:main-menu", "instanceIdentifier": "main-menu", "visible": true }
  ],
  "inputDefinitions": ["content://@input:demo"],
  "scripts": ["@script:game"]
}
```

Leave out `inputDefinitions` until the input file exists. Add the capability for each feature the game cannot run without: `bluelava.input`, `bluelava.audio`, `bluelava.physics`, `bluelava.cutscene`.

For a game with a main menu, put menus and gameplay in separate domains and add a `session` object:

```json
"session": {
  "menuDomains": ["menu"],
  "gameplayDomains": ["field"],
  "startInMainMenu": true,
  "allowScriptSessionControl": true
}
```

### Headless runs

The headless Player has no window, UI or input. A game starts there only if:

- `supportedEnvironments` includes `headless`.
- `bluelava.window`, `bluelava.ui`, `bluelava.input` and any other display capability are in `optionalCapabilities`, not `requiredCapabilities`.
- No script that starts with the game lists the `ui` or `input` surface.

A project from `bluelavacli new` requires a window, so it does not run headless until you change its manifest. Games built around menus and input usually need a windowed run instead.

### Saves

Saves need a `persistence` object with `scopes` and `policies`. Copy it from `examples/causal-horizon/project/game/manifest.json` and adjust the names.

## configuration/*.json

```json
{
  "scopeLevel": "gameDeveloper",
  "sourceIdentifier": "demo-defaults",
  "entries": {
    "scripting.language.javascript": true,
    "scripting.api.domain": true,
    "scripting.api.entity": true,
    "scripting.api.component": true,
    "window.width": 1280,
    "window.height": 720
  }
}
```

When `project.json` has a `scriptPolicy`, its selected languages replace the `scripting.language.*` values at build time. Change languages there.

Sounds reach the speakers only when the Boolean setting `bluelava.audio.output` is `true`. Declare it in the manifest's `settings`. To limit it to one domain, use `bluelava.audio.<domain>.output`, as `examples/classic-chess/project/game/manifest.json` does.

## prefab/*.json

```json
{
  "identifier": "world",
  "entities": [
    {
      "localId": "player",
      "name": "Player",
      "scripts": ["@script:player"],
      "components": [
        { "typeIdentifier": "bluelava.scene.instance", "properties": { "scene": "content://@scene:world.x3d" } },
        { "typeIdentifier": "bluelava.scene.transform", "properties": { "translationY": 1 } }
      ]
    }
  ]
}
```

An entity with `"activation": "inactive"` starts hidden. Reuse a pool of inactive entities for shots, particles and enemies instead of creating them during play.

| Component | Purpose |
| --- | --- |
| `bluelava.scene.instance` | Shows a scene as its own presentation |
| `bluelava.scene.mount` | Places a scene inside another scene |
| `bluelava.scene.transform` | `translationX/Y/Z`, quaternion `rotationX/Y/Z/W`, `scaleX/Y/Z` |
| `bluelava.scene.node`, `.particles`, `.view`, `.environment` | Scene nodes, particles, cameras and lighting |
| `bluelava.physics.body`, `.collider`, `.material`, `.constraint` | Rigid-body physics |
| `bluelava.audio.source`, `.listener` | Sound |
| `bluelava.shader.material`, `bluelava.video.playback` | Custom shaders and video |

## ui/*.json

An interface has an `identifier`, a `scaling` object and a `root` control with `children`. Each control has a `kind` and an `identifier` that scripts use to find it.

Kinds: `column`, `row`, `pane`, `label`, `button`, `checkbox`, `slider`, `radioButton`, `toggleSwitch`, `textField`, `dropdown`, `modal`, `collection`, `progress`, `tabs`, `splitter`, `scrollbar`.

- Size a control with `placement.width` and `placement.height`, for example `{ "mode": "percent", "value": 100 }`.
- Space a container with `gap` and `padding`.
- Hide a control at startup with `"visible": false`.
- Set `stackingOrder` on an interface or control to choose what draws on top.
- Use `"password": true` on a single-line text field to mask it.

## input/*.json

List `contexts`, `actions` and `bindings`. Scripts read actions, never keys.

```json
{
  "identifier": "demo",
  "contexts": [{ "identifier": "gameplay", "displayName": "Gameplay", "activeByDefault": true, "globalContext": true }],
  "actions": [{ "identifier": "fire", "displayName": "Fire", "valueKind": "digital", "contextIdentifier": "gameplay" }],
  "bindings": [
    {
      "identifier": "fire-key", "action": "fire", "context": "gameplay", "kind": "control",
      "primary": { "deviceClass": "keyboard", "controlKind": "key", "control": "key.space" }
    }
  ]
}
```

## Bundles and packages

`bluelavacli build` writes the finished game to `bundle/`. Ship the whole folder, including `lib/` and `licenses/`. Players need no other software unless the game uses Java or Python. For those, pass `--script-runtime java=PATH` or `--script-runtime python=PATH` to include the runtime.

`bluelavacli package my-game --format zip` builds the game and makes a package in `dist/`. Repeat `--format` for more. Linux formats are made on Linux and Windows formats on Windows. Most need an outside tool, and the command names the one that is missing.
