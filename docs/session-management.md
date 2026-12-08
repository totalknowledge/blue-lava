# Blue Lava Game Session Management

Blue Lava provides reusable, library-neutral game session management in Core (`bluelava.core.session`), reusing existing `DomainManager`, `PrefabRegistry`, `PersistenceManager`, `ResourceCache`, `ConfigurationManager`, and Sulfur event infrastructure.

## Core Architecture (`EngineContext.session()`)

- **`GameSessionManager`** coordinates menu/gameplay transitions and session lifecycle without restarting the executable:
  - `enterMainMenu()` — creates/starts declared menu domains without starting gameplay.
  - `startNewGame(options)` — cleanly tears down any existing gameplay session (supporting repeated new-game operations without leaking domains, entities, or session resources), creates fresh gameplay domains, instantiates gameplay startup prefabs, runs game initialization hooks, and starts gameplay.
  - `listSavedGames(scope, saves, err, instanceKey, categoryFilter)` — lists complete saves newest-first via `PersistenceManager`.
  - `findLatestSavedGame(latest, err, scope, instanceKey, categoryFilter)` and `continueLatestGame(options)` — selects and restores the most recent applicable complete saved game.
  - `saveGame(saveId, options)` — completes pending async persistence operations, executes a verified synchronous save/commit, and leaves live state and existing saves intact if the save fails.
  - `loadGame(saveId, options)` — pre-validates the target save before tearing down live gameplay, tears down the current gameplay session cleanly, restores state via `PersistenceManager.restoreScope` without duplicating startup prefabs, and starts restored gameplay domains.
  - `pauseGameplay()` / `resumeGameplay()` — pauses/resumes gameplay domains while keeping menu domains running so pause menus and input remain responsive.
  - `endSession(options)` / `returnToMainMenu(options)` — optionally saves (aborting teardown on save failure by default), completes pending async persistence operations, stops and destroys gameplay domains (triggering `DomainModule` teardown and `domainDestroyedEventType` across Scene, Physics, Audio, Video, Input, UI, Cutscene, Compute, and GameplayScripting), clears session-scoped in-memory game data, collects unreferenced cache entries, preserves application-level resources, menu domains, and user preferences, and restores/activates menu domains.
  - `requestExit(options)` — optionally saves, executes `lifecycleShutdown` persistence triggers, completes pending async writes (`waitPendingAsyncChecked`), tears down active gameplay and menu domains, performs checked close on owned persistence stores (`closeOwnedProviders`), records the outcome in `lastExitResult()`, and requests Sulfur Runtime stop (`context.requestStop()`).

## Declarative Manifest Configuration (`SessionManifestConfig`)

Games declare optional session policy on `GameManifest.session` (serialized in Wardrobe `manifest` records when non-empty and parsed from `manifest.json` `"session"` during cooking):

- `menuDomains`: persistent menu/shell domains preserved across gameplay sessions and while gameplay is paused.
- `gameplayDomains`: session-owned gameplay domains recreated on new game, restored on load, and destroyed when ending a session.
- `sessionPersistenceScopes` / `defaultSaveScope` / `continueCategories`: applicable scopes and categories for saving, listing, loading, and continuing games.
- `startInMainMenu`: when `true`, `applyManifest` and Player initialize menu domains only until `startNewGame`, `loadGame`, or `continueLatestGame` runs.
- `autoSaveOnSessionEnd`, `autoSaveOnPause`, `allowScriptSessionControl`: declarative game session policies.

## Game-Defined Hooks (`SessionLifecycleHandler`)

Games and optional capability bridges register `SessionLifecycleHandler` (or subclass `SessionLifecycleHandlerBase`) on `context.session()` to customize initialization, restoration, cleanup, pause presentation, and menu/gameplay transitions (`onBeforeTransition`, `onInitializeNewSession`, `onRestoreSession`, `onAfterTransition`, `onCleanupSession`, `onPauseChanged`) without coupling Core to optional presentation modules.

Player registers `PlayerSessionPresentationHandler` to instantiate gameplay or menu `StartupUiInterface` declarations when session domains are created or restored.

## Execution Authority & Scripting (`scripting.api.session`)

- Non-authoritative clients (`client` environment with `localAuthority == false`) are rejected with `SessionStatus.authorityViolation` when attempting authoritative new-game creation, load/continue, authoritative saves, or pause/resume, while still being permitted to end client presentation, return to the main menu without authoritative save, and exit cleanly.
- `ScriptApiSurface.session` (`scripting.api.session`, disabled by default per PD-1) exposes authorized bindings (`session_state`, `session_generation`, `session_active_save`, `session_active_scope`, `session_has_authority`, `session_start_new_game`, `session_continue_game`, `session_save_count`, `session_save_at`, `session_save_game`, `session_load_game`, `session_pause`, `session_resume`, `session_end`, `session_return_to_menu`, `session_exit`) and the `"session_lifecycle"` event through `ScriptSessionApi`. Every call enforces `allowScriptSessionControl`, execution authority, and target scope script permissions (`allowScriptRead` / `allowScriptSave` / `allowScriptRestore`) in Core.
