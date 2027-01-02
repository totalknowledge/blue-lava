# Persistence, content, cooking, and packages

Core coordinates persistence scopes, schema versions, restore order, and migrations. Storage providers own transactions, durability, and checked close. Do not flush or checkpoint from application code to compensate for a provider. A remote replica must not write the authoritative save.

Optional modules persist their own state through participants and rebuild native resources on restore. Do not serialize Sulfur handles, entity pointers, or other transient runtime values. Use the same type metadata for persistence, scripting, replication, and tools.

## Databases

Installed game content is an embedded Wardrobe database opened read-only, including shared readers when more than one context uses it. User preferences and save games are different databases and different directories. Local applications must not require a Wardrobe server.

Manifests, prefabs, scripts, shaders, cutscenes, input maps, and UI descriptions are Wardrobe records. Bytes such as meshes, audio, and video are ordinary resources. Use singular drawer and resource names. Nested values without `_id` stay embedded. Do not split ordinary fields into extra drawers or stringify objects into JSON columns.

## Cooking

`//cooking` is the GPL library behind `bluelavacli`. It validates a project and writes cooked databases. Production players refuse `--project` and `--dev-trust`. Development players cook to `build/` and can reload while running.

- The cooker caches source file hashes by size and timestamps to keep live-reload polling off the main thread; files modified within the last two seconds are still re-hashed every check.
- `validate`, `cook`, `run`, and `build` load every X3D, glTF, GLB, OBJ, and FBX scene in `scene/` through Sulfur's loader and fail with file and line on errors.
- Cooking stamps `builtWith` in every cooked game, expansion, and mod manifest, and packaging adds `packagedWith` to the packaged copy. Source manifests cannot set either field.
- Content package discovery shares one read-only provider while inspecting and verifying digests and signatures.
- On Windows, cooking and building replace output folders that contain read-only files, and live reload can replace game content while the game is running.

Project sources live under `project/game/` (`configuration`, `prefab`, `entity`, `script`, `shader`, `domain`, `input`, `ui`, `cutscene`, `component`, `system`, `persistence`, `module`, and scene assets). `bluelavacli validate` checks that tree without writing. `bluelavacli clean` removes generated `build` and `bundle` output only.

Script build hooks run only with `--dev-trust` on a project the user has trusted.

## Packages and saves

- Packaging formats: `deb`, `rpm`, `tar.gz`, `tar.xz`, and `AppImage` on Linux; `msix`, `msi`, `exe`, and `zip` on Windows.
- Packaging rebuilds before packaging by default; `--no-build` refuses outdated bundles whose sources or Blue Lava version changed since the build. Windows bundles include the redistributable Visual C++ runtime DLLs when Visual Studio 2026 or its Build Tools are installed.
- For Microsoft Store `.msix` logos, pick one PNG, JPEG, WebP, or BMP image in Designer (**Build → Package...**) and packaging generates the required logo sizes (or provide a folder containing `StoreLogo.png`, `Square150x150Logo.png`, and `Square44x44Logo.png`).
- `includeReadme` in `project.json` controls copying a regular, non-symlink `README.md` into the bundle; override per build with `--include-readme` or `--no-readme`.
- A manifest scope whose provider is `saves` needs a writable store. The Player creates the default store when the user did not pass `--save-store saves=PATH`. Save and preference writes stay off the steady-state simulation path. Schema migrations belong to the participant that owns the data.

## Save versions

- When a change to a released game makes its older saves wrong (renamed domain, prefab, script, component, property or data key, different units, removed content), raise `persistence.saveVersion` in `manifest.json` by one and add a step `{"from": N, "to": N+1, "operations": [...]}` to `persistence.migrations`. Keep all earlier steps. A game without `saveVersion` is at version 1.
- Operations: `renameDomain`, `renameResource`, `renameScript`, `renameComponent` (`from`, `to`); `removeDomain` (`domain`), `removeResource` (`resource`), `removeComponent` (`component`), `upgradeComponent` (`component`, `version`); `renameProperty` (`component`, `from`, `to`); `removeProperty`, `setProperty`, `addProperty`, `scaleProperty` (`component`, `property`, and `value` or `factor` and `offset`); `renameData` (`from`, `to`), `removeData`, `setData`, `addData`, `scaleData` (`key`, and `value` or `factor` and `offset`). Data operations take `script` for values from `persistence_script_set_*`. Every operation takes an optional `scope`.
- Use `requiresCode` with `PersistenceManager.registerSaveMigration` only when the operations are not enough. Scripts cannot register migrations.
- Loading never changes the stored save. `upgradeSave` rewrites it atomically. Problems are reported as `missingMigration`, `migrationFailed`, `incompatibleVersion` (the save is newer) or `corruptedData`, and the running game and the save keep their state.
- Test with a save from the released game, as `tests/integration/fixtures/save_upgrade` does.
