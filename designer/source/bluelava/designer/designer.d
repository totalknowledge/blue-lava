// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.designer;

import bluelava.cooking.cooker : ModelImport;
import bluelava.cooking.localization : UiCatalog;
import bluelava.cooking.packaging : packageFormats, defaultPackageDirectory, hostPackagePlatform,
    loadPackageProject, packageExecutable, packageFields, packageFieldValue, packageFileName, packageFormatUnavailable,
    PackageFormat, PackagePlatform, packageProblem, PackageProject, packageVersion, packageConfiguration, PackagingSettings, validPresetName;
import bluelava.cooking.project_model : resolveProjectPath;
import bluelava.core.scripting : ScriptApiSurface;
import bluelava.designer.build_command : DesignerCommand, DesignerCommandRequest, designerCommandArguments;
import bluelava.designer.edit_history : EditHistory, FileState, captureFiles;
import bluelava.designer.mixer : AudioMixer;
import bluelava.modules.audio.api : AudioCapability, SoundSourceComponent;
import bluelava.designer.assets;
import bluelava.designer.input_mapping;
import bluelava.designer.flow : FlowNode, FlowNodeKind;
import bluelava.designer.flow_edit : FlowEditing;
import bluelava.designer.flow_notes : FlowNotes;
import bluelava.designer.flow_panel : FlowCanvas, FlowPanel;
import bluelava.designer.interface_designer;
import bluelava.designer.modeling;
import bluelava.designer.build;
import bluelava.designer.build_edit;
import bluelava.designer.room;
import bluelava.designer.terrain;
import bluelava.designer.tiles;
import bluelava.designer.sprites;
import bluelava.designer.timeline;
import bluelava.modules.cutscene.api : transformProperties, TransformKey, KeyInterpolation, sampleKeys;
import core.time : MonoTime;
import bluelava.designer.pages;
import bluelava.designer.player_link : LinkedKey, LinkedValue, PlayerLink, RunInput, scriptName, scriptResource;
import bluelava.designer.particles;
import bluelava.core.type_registry : TypeRegistry;
import bluelava.designer.projects : attachmentProblem, authorableComponent, linkPrefabEntity, importSceneAsset,
    importProjectFile, linkScreen, updateScreenLinks, createSoundOwner;
import bluelava.designer.projects : CompositionNode, CompositionNodeKind, EntityClipboard, EntityEdit, ModFilesystemAccess,
    ModHostApis, ModScriptAccess,
    ProjectCatalog, ProjectComposition, ProjectDetails, ProjectRecord, ProjectScriptPolicy, ScriptLanguagePolicy,
    appendEntity, appendStartupDomain, appendStartupInstance, compositionDomain, compositionEntity,
    compositionLabel, createSelectionPrefab, createPrefabFile, duplicateEntity,
    designerSceneDirectory, assignTimeline, enableManifestAudio, ensureManifestCapability, ensureSourceFile, newComponent, newEntity,
    effectsType, lightType, appearanceChoices, appearanceProblem,
    sceneMountComponentType, slugIdentifier, baseColorText, sceneMaterialComponentType, writeBaseColor, writeSceneCamera,
    imageExtensions, importProjectIcon, importInterfaceFont, importScreenBackground, validateScreenArtwork, projectPrefabFiles, removeEntity,
    ComponentProperty, PropertyEditor, appendComponent, audioSourceComponentType, audioSourceProblem,
    compatibleCollider, colliderFromProperties, componentProperties, enableManifestPhysics, entityAudio, newAudioSource,
    newCollider, newRigidBody, physicsBodyComponentType, physicsColliderComponentType, physicsColliderProblem,
    physicsProblems, physicsTransformAuthority, gameplayTransformAuthority, propertyNumber,
    registerInputDefinition, syncBodyPose, writeTransformAuthority,
    domainShowsScene, entityComponent, entityWithoutScene, gameStartGuidance, isMenuDomain, newSceneView, placeEntitiesInScene,
    placedScene, prefabScenes, sceneInstanceComponentType, sceneShown, sceneViewComponentType, showsScenesInCutscenes,
    removeComponent, transformComponentType, writeComponentProperty, writeComponentProperties,
    writeEntityEdit, isProjectDirectory, modFilesystemAccessLabel, modScriptAccessLabel, readProjectComposition,
    readProjectDetails,
    artworkExtensions, artworkSize, importEntityArtwork, plainQuadScene, sceneArtwork,
    readGameWindowSize, readModelerDimension, writeModelerDimension,
    readIncludeReadme, writeIncludeReadme, writePackagingSettings, interfaceResource, readStartupInterface, writeStartupInterface,
    startupSkippedByRun,
    findStartupInterfaceReferences, renameStartupInterfaceReferences,
    projectAudioResources, saveProjectSound, soundExtensions, projectButtonActions, projectGameHandlers,
    projectSceneDomains, projectStateTargets, sessionActionPrerequisite,
    findScriptDescriptor, registerScriptHandler, unregisterScriptHandler,
    ScriptAttachmentKind, ScriptAttachmentTarget, listScriptAttachmentTargets, listScriptAttachments,
    InputActionConsumer, InputConsumerSource, inputActionConsumers, readInputConsumers,
    allowScriptApi, attachGameplayScript, callbackFunction, detachGameplayScript, listScriptArtifacts,
    projectScriptApis, requestScriptApi, savedScriptArtifact, ScriptArtifact, scriptRequestedApis,
    scriptRequestedNamedApis,
    readScriptPolicy, scriptsDisabled, scriptsNeedDevTrust, writeProjectDetails, writeScriptPolicy;
import bluelava.designer.script_api_catalog : findScriptApiFunction;
import bluelava.designer.script_assist;
import bluelava.designer.script_languages;
import bluelava.modules.physics.api : ColliderComponent, PhysicsMotion, PhysicsShape;
import bluelava.modules.input.api : InputActionDefinition, InputActionPhase, InputActionState,
    InputBindingDefinition, InputCapability, InputCaptureRequest, InputCaptureState, InputContextDefinition,
    InputControlInfo, InputControlKind, InputDeviceClassification, InputDeviceEvent, InputDeviceInfo,
    InputFailure, InputListener, InputModifier, InputStatus, canonicalControlName;
import bluelava.modules.ui.api;
import bluelava.modules.ui.rows : UiRow, UiRowList;
import std.algorithm.comparison : min;
import std.algorithm.iteration : map;
import std.algorithm.searching : canFind, countUntil, endsWith, findSplit, startsWith;
import std.algorithm.sorting : sort;
import std.array : array, join, replace;
import std.conv : to;
import std.file : mkdirRecurse, exists, getSize, isFile, readText, write;
import std.json : JSONOptions, JSONType, JSONValue, parseJSON;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName, extension, pathSeparator, stripExtension;
import std.string : indexOf, lastIndexOf, split, strip, toLower;
import std.uni : toUpper;
import std.utf : toUTF32, toUTF8;
import std.uuid : randomUUID;

enum designerApplicationName = "Blue Lava Designer";
enum designerWindowTitle = designerApplicationName;

enum projectMenuIdentifier = "designer.menu.project";
enum editMenuIdentifier = "designer.menu.edit";
enum buildMenuIdentifier = "designer.menu.build";
enum settingsMenuIdentifier = "designer.menu.settings";
enum actionBarIdentifier = "designer.action-bar";
enum projectListIdentifier = "designer.project-list";
enum projectsDirectoryIdentifier = "designer.projects-directory";
enum openProjectIdentifier = "designer.open-project";
enum outputFieldIdentifier = "designer.output";
enum outputBrowseIdentifier = "designer.output.browse";
enum includeReadmeIdentifier = "designer.include-readme";
enum headlessIdentifier = "designer.headless";
enum forceRecookIdentifier = "designer.force-recook";
enum projectNameIdentifier = "designer.project.name";
enum projectTitleIdentifier = "designer.project.title";
enum projectVersionIdentifier = "designer.project.version";
enum projectAuthorIdentifier = "designer.project.author";
enum projectDescriptionIdentifier = "designer.project.description";
enum projectLicenseIdentifier = "designer.project.license";
enum projectPackageIdentifier = "designer.project.package";
enum projectIconIdentifier = "designer.project.icon";
enum projectIconBrowseIdentifier = "designer.project.icon.browse";
enum ulong packageKindGameItem = 1;
enum ulong packageKindExpansionItem = 2;
enum ulong packageKindModItem = 3;
enum statusIdentifier = "designer.status";
enum logIdentifier = "designer.log";

enum cloneButtonIdentifier = "designer.project.clone";
enum exportButtonIdentifier = "designer.project.export";
enum moveButtonIdentifier = "designer.project.move";
enum deleteButtonIdentifier = "designer.project.delete";
enum removeButtonIdentifier = "designer.project.remove";

enum newDialogIdentifier = "designer.dialog.new";
enum newBrowseIdentifier = "designer.dialog.new.browse";
enum cloneBrowseIdentifier = "designer.dialog.clone.browse";
enum importBrowseIdentifier = "designer.dialog.import.browse";
enum exportBrowseIdentifier = "designer.dialog.export.browse";
enum moveBrowseIdentifier = "designer.dialog.move.browse";
enum directoryBrowseIdentifier = "designer.dialog.directory.browse";
enum browseDialogIdentifier = "designer.dialog.browse";
private enum editContextIdentifier = "designer.edit";
private enum copyAction = "designer.edit.copy";
private enum pasteAction = "designer.edit.paste";
private enum undoAction = "designer.edit.undo";
private enum redoAction = "designer.edit.redo";
private enum scriptContextIdentifier = "designer.script";
private enum scriptCompleteAction = "designer.script.complete";
private enum scriptDefinitionAction = "designer.script.definition";
private enum scriptUsesAction = "designer.script.uses";
private enum canvasContextIdentifier = "designer.canvas";
private enum canvasClearAction = "designer.canvas.clear";
private enum canvasDeleteAction = "designer.canvas.delete";
private enum canvasDuplicateAction = "designer.canvas.duplicate";
private enum canvasMoveUpAction = "designer.canvas.move-up";
private enum canvasMoveDownAction = "designer.canvas.move-down";
enum aboutDialogIdentifier = "designer.dialog.about";
enum aboutNameIdentifier = "designer.dialog.about.name";
enum aboutVersionIdentifier = "designer.dialog.about.version";
enum newNameIdentifier = "designer.dialog.new.name";
enum newDirectoryIdentifier = "designer.dialog.new.directory";
enum newLocationIdentifier = "designer.dialog.new.location";
enum newErrorIdentifier = "designer.dialog.new.error";
enum cloneDialogIdentifier = "designer.dialog.clone";
enum cloneMessageIdentifier = "designer.dialog.clone.message";
enum cloneNameIdentifier = "designer.dialog.clone.name";
enum cloneDirectoryIdentifier = "designer.dialog.clone.directory";
enum cloneLocationIdentifier = "designer.dialog.clone.location";
enum cloneErrorIdentifier = "designer.dialog.clone.error";
enum importDialogIdentifier = "designer.dialog.import";
enum importSourceIdentifier = "designer.dialog.import.source";
enum importDirectoryIdentifier = "designer.dialog.import.directory";
enum importErrorIdentifier = "designer.dialog.import.error";
enum exportDialogIdentifier = "designer.dialog.export";
enum exportDestinationIdentifier = "designer.dialog.export.destination";
enum exportErrorIdentifier = "designer.dialog.export.error";
enum moveDialogIdentifier = "designer.dialog.move";
enum moveDestinationIdentifier = "designer.dialog.move.destination";
enum moveErrorIdentifier = "designer.dialog.move.error";
enum deleteDialogIdentifier = "designer.dialog.delete";
enum deleteMessageIdentifier = "designer.dialog.delete.message";
enum deleteErrorIdentifier = "designer.dialog.delete.error";
enum directoryDialogIdentifier = "designer.dialog.directory";
enum directoryPathIdentifier = "designer.dialog.directory.path";
enum directoryErrorIdentifier = "designer.dialog.directory.error";

/// Images that can become an application icon or Store logo.
private immutable string[] iconExtensions = [".png", ".jpg", ".jpeg", ".webp", ".bmp"];

enum presetControl = "designer.dialog.package.preset";
enum packageDialogIdentifier = "designer.dialog.package";
enum packagePlatformIdentifier = "designer.dialog.package.platform";
enum packageVersionIdentifier = "designer.dialog.package.version";
enum packageFieldsIdentifier = "designer.dialog.package.fields";
enum packageRebuildIdentifier = "designer.dialog.package.rebuild";
enum packageOutputIdentifier = "designer.dialog.package.output";
enum packageBrowseIdentifier = "designer.dialog.package.browse";
enum packageErrorIdentifier = "designer.dialog.package.error";
enum packageDoneDialogIdentifier = "designer.dialog.package-done";
enum packageDoneMessageIdentifier = "designer.dialog.package-done.message";

/// The checkbox of one package format, by its name in `project.json`.
string packageFormatControl(string format)
{
    return "designer.dialog.package.format." ~ format;
}

/// The text field of one package value, by its key in `project.json`.
string packageFieldControl(string key)
{
    return "designer.dialog.package.field." ~ key;
}

enum ulong projectNewItem = 1;
enum ulong projectAddItem = 2;
enum ulong projectImportItem = 3;
enum ulong projectExportItem = 4;
enum ulong projectMoveItem = 5;
enum ulong projectRemoveItem = 6;
enum ulong projectDeleteItem = 7;
enum ulong projectDirectoryItem = 8;
enum ulong projectCloneItem = 9;

enum ulong editUndoItem = 5;
enum ulong editRedoItem = 6;
private enum uint undoAvailable = 1 << 16;
private enum uint redoAvailable = 1 << 17;
enum ulong editCutItem = 1;
enum ulong editCopyItem = 2;
enum ulong editPasteItem = 3;
enum ulong editSelectAllItem = 4;

enum ulong buildRunItem = 1;
enum ulong buildBuildAndRunItem = 2;
enum ulong buildBuildItem = 3;
enum ulong buildCleanItem = 4;
enum ulong buildPackageItem = 5;
enum ulong buildRunProjectItem = 6;
enum ulong buildBuildAndRunProjectItem = 7;
enum ulong buildRunOverlayItem = 8;
enum ulong buildMultiplayerItem = 9;
enum ulong stopMultiplayerItem = 10;
enum ulong packageLinuxItem = 1;
enum ulong packageWindowsItem = 2;
enum ulong settingsAboutItem = 1;
enum ulong settingsPageItem = 2;

enum ulong dialogAcceptAction = 1;
enum ulong dialogCancelAction = 2;

enum noOpenProject = "No project is open.";
enum idleStatus = "Open a project, then choose a Build command.";

enum ProjectCommand
{
    createProject,
    addProject,
    importProject,
    cloneProject,
    exportProject,
    moveProject,
    removeProject,
    deleteProject,
    chooseDirectory,
}

/// What Run starts: one domain, one interface, or the whole project when both are empty.
struct RunTarget
{
    string domain;
    string screen;
    /// How the menu, the run bar and the messages name it.
    string label = "project";
    /// Why it cannot start, or null.
    string problem;

    bool isSelection() const
    {
        return domain.length != 0 || screen.length != 0;
    }
}

/// The Build menu. `target` names what Run starts. A target `selected` in an editor adds the
/// commands that run the whole project instead.
UiDropdownItem[] buildMenuItems(string target, bool selected)
{
    string suffix = target.length == 0 ? "" : (selected ? " from " : " ") ~ target;
    UiDropdownItem[] items = [
        UiDropdownItem(buildRunItem, 0, buildRunItem, "Run" ~ suffix),
        UiDropdownItem(buildRunOverlayItem, 0, buildRunOverlayItem, "Run with Designer Overlay"),
        UiDropdownItem(buildBuildAndRunItem, 0, buildBuildAndRunItem, "Build and Run" ~ suffix),
    ];
    if (selected)
    {
        items ~= UiDropdownItem(buildRunProjectItem, 0, buildRunProjectItem, "Run project");
        items ~= UiDropdownItem(buildBuildAndRunProjectItem, 0, buildBuildAndRunProjectItem,
            "Build and Run project");
    }
    return items ~ [
        UiDropdownItem(buildBuildItem, 0, buildBuildItem, "Build"),
        UiDropdownItem(buildPackageItem, 0, buildPackageItem, "Package..."),
        UiDropdownItem(buildCleanItem, 0, buildCleanItem, "Clean"),
        UiDropdownItem(buildMultiplayerItem, 0, buildMultiplayerItem, "Run local multiplayer"),
        UiDropdownItem(stopMultiplayerItem, 0, stopMultiplayerItem, "Stop multiplayer"),
    ];
}

/// Starts a command and reports its output and exit status back to the window.
interface BuildRunner
{
    bool isRunning() const;
    bool start(const string[] arguments, out string error);
}

/// The Designer window: a project list, the open project, and the build log.
UiControlDescription designerInterface(string versionText = "", const double[string] splitterSizes = null)
{
    UiControlDescription projectMenu = {
        kind: UiControlKind.dropdown,
        identifier: projectMenuIdentifier,
        text: "Project",
        dropdownKind: UiDropdownKind.menu,
        dropdownItems: projectMenuItems(false),
        accessibilityName: "Project menu",
    };
    useFlatMenuStyle(projectMenu);
    UiControlDescription editMenu = {
        kind: UiControlKind.dropdown,
        identifier: editMenuIdentifier,
        text: "Edit",
        dropdownKind: UiDropdownKind.menu,
        dropdownItems: editMenuItems(UiTextEdit.none),
        accessibilityName: "Edit menu",
    };
    useFlatMenuStyle(editMenu);
    UiControlDescription buildMenu = {
        kind: UiControlKind.dropdown,
        identifier: buildMenuIdentifier,
        text: "Build",
        dropdownKind: UiDropdownKind.menu,
        dropdownItems: buildMenuItems(null, false),
        accessibilityName: "Build menu",
    };
    useFlatMenuStyle(buildMenu);
    UiControlDescription settingsMenu = {
        kind: UiControlKind.dropdown,
        identifier: settingsMenuIdentifier,
        icon: designerIconSettings,
        iconWidth: 16,
        iconHeight: 16,
        dropdownKind: UiDropdownKind.menu,
        dropdownItems: [
            UiDropdownItem(settingsAboutItem, 0, settingsAboutItem, "About"),
            UiDropdownItem(settingsPageItem, 0, settingsPageItem, "Settings"),
        ],
        accessibilityName: "Settings",
    };
    useFlatMenuStyle(settingsMenu);
    foreach (ref state; settingsMenu.style.states)
    {
        state.paddingX = 4;
    }
    settingsMenu.hasContentLayout = true;
    settingsMenu.contentLayout = UiContentLayout.imageOnly;
    settingsMenu.minWidth = 44;
    settingsMenu.maxWidth = 44;
    UiControlDescription menuSpacer = {
        kind: UiControlKind.pane,
        identifier: "designer.action-bar.spacer",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1)),
    };
    UiControlDescription menuBar = {
        kind: UiControlKind.row,
        identifier: actionBarIdentifier,
        padding: 2,
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [projectMenu, editMenu, buildMenu, menuSpacer, settingsMenu],
    };

    UiControlDescription list = {
        kind: UiControlKind.collection,
        identifier: projectListIdentifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Projects",
        minHeight: 160,
    };
    list.collection.activation = UiCollectionActivation.doubleClick;
    list.collection.allowEmpty = true;
    list.collection.emptyText = "No projects yet.";
    list.collection.itemExtent = 28;

    UiControlDescription copyActions = {
        kind: UiControlKind.row,
        identifier: "designer.project-actions.copy",
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            actionButton(cloneButtonIdentifier, "Clone",
                "Start a new project from the selected project's artwork and audio", false),
            actionButton(exportButtonIdentifier, "Export", "Export the selected project", false),
            actionButton(moveButtonIdentifier, "Move", "Move the selected project", false),
        ],
    };
    UiControlDescription removeActions = {
        kind: UiControlKind.row,
        identifier: "designer.project-actions.remove",
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            actionButton(removeButtonIdentifier, "Remove from list",
                "Remove the selected project from the list without deleting its files", false),
            actionButton(deleteButtonIdentifier, "Delete", "Delete the selected project's files", false),
        ],
    };
    UiControlDescription actions = {
        kind: UiControlKind.column,
        identifier: "designer.project-actions",
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [copyActions, removeActions],
    };

    UiPlacement sidePlacement;
    sidePlacement.width = UiSize(UiSizeMode.fixed, 340);
    sidePlacement.height = UiSize(UiSizeMode.fill, 1);
    UiControlDescription projects = {
        kind: UiControlKind.column,
        identifier: "designer.projects",
        padding: 12,
        gap: 8,
        placement: sidePlacement,
        children: [
            wrappedLabel(projectsDirectoryIdentifier, "Projects directory: not set"),
            list,
            wrappedLabel("designer.project-hint", "Click a project to select it. Double-click to open it."),
            actions,
        ],
    };

    UiControlDescription log = {
        kind: UiControlKind.textField,
        identifier: logIdentifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Build output",
    };
    log.textField.multiline = true;
    log.textField.readOnly = true;
    log.textField.wrap = UiTextWrap.character;
    log.minHeight = 120;

    UiControlDescription buildOptions = {
        kind: UiControlKind.row,
        identifier: "designer.build-options",
        gap: 24,
        wrap: true,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            checkbox(headlessIdentifier, "Headless Player"),
            checkbox(forceRecookIdentifier, "Clean Before Build"),
            checkbox(includeReadmeIdentifier, "Include README.md"),
        ],
    };

    UiControlDescription shortFields = {
        kind: UiControlKind.row,
        identifier: "designer.project.fields",
        gap: 16,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            fieldColumn("designer.project.fields.left", [
                inlineField(projectNameIdentifier, "Project Name", "Internal project name"),
                inlineField(projectVersionIdentifier, "Version", "1.0.0"),
                packageKindField(),
            ]),
            fieldColumn("designer.project.fields.right", [
                inlineField(projectTitleIdentifier, "Display Name", "Title shown in the project list"),
                inlineField(projectAuthorIdentifier, "Author", "Author"),
                inlineField(projectIconIdentifier, "Icon", "Icon resource", projectIconBrowseIdentifier),
            ]),
        ],
    };

    UiControlDescription details = {
        kind: UiControlKind.column,
        identifier: "designer.project-details",
        padding: 12,
        gap: 8,
        minHeight: 160,
        overflow: UiOverflow.scroll,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1)),
        children: [
            wrappedLabel(openProjectIdentifier, noOpenProject),
            shortFields,
            inlineTextArea(projectDescriptionIdentifier, "Description", "What this project is"),
            inlineTextArea(projectLicenseIdentifier, "License", "SPDX license expression"),
            wrappedLabel("designer.build-options.heading", "Build Options"),
            buildOptions,
            pathRow("designer.output-row", "Bundle Folder", outputFieldIdentifier, null,
                "Leave empty to use the project's bundle folder", outputBrowseIdentifier),
            verticalScrollbar("designer.project-details.scrollbar"),
        ],
    };

    UiControlDescription outputPane = {
        kind: UiControlKind.column,
        identifier: "designer.output-pane",
        padding: 8,
        gap: 4,
        minHeight: 140,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1)),
        children: [
            statusField(statusIdentifier, idleStatus),
            log,
        ],
    };

    UiControlDescription form = {
        kind: UiControlKind.column,
        identifier: "designer.form",
        padding: 0,
        gap: 0,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1)),
        children: [
            details,
            outputPane,
            paneSplitter("designer.form.splitter", "designer.project-details", "designer.output-pane"),
        ],
    };

    UiControlDescription body = {
        kind: UiControlKind.row,
        identifier: "designer.body",
        gap: 0,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1)),
        children: [
            projects,
            form,
            paneSplitter("designer.projects.splitter", "designer.projects", "designer.form"),
        ],
    };

    auto styleDialog = dialogShell(buttonStyleDialog, "Button style", "Apply", UiModalTone.information,
        buttonStyleFields());
    styleDialog.minWidth = 760;
    auto languages = dialogShell(languageDialog, "Languages", "Save", UiModalTone.information, languageFields());
    languages.minWidth = 760;
    languages.modalActions[1].label = "Close";
    UiControlDescription root = {
        kind: UiControlKind.column,
        identifier: "designer.root",
        placement: UiPlacement(UiSize(UiSizeMode.percent, 100), UiSize(UiSizeMode.percent, 100)),
        children: [
            menuBar,
            designerWorkspace(body),
            dialogShell(newDialogIdentifier, "New project", "Create", UiModalTone.information, [
                wrappedLabel("designer.dialog.new.name-label", "Display name"),
                dialogField(newNameIdentifier, "Name shown in the project list"),
                wrappedLabel("designer.dialog.new.directory-label", "Folder name"),
                dialogField(newDirectoryIdentifier, "Defaults to a name based on the display name"),
                wrappedLabel("designer.dialog.new.location-label", "Location"),
                dialogField(newLocationIdentifier, "Defaults to the projects directory"),
                browseButton(newBrowseIdentifier),
                wrappedLabel(newErrorIdentifier, ""),
            ]),
            dialogShell(cloneDialogIdentifier, "Clone project", "Clone", UiModalTone.information, [
                wrappedLabel(cloneMessageIdentifier, ""),
                wrappedLabel("designer.dialog.clone.hint",
                    "Interfaces, scripts, scenes and settings are not copied. The original project is not changed."),
                wrappedLabel("designer.dialog.clone.name-label", "Display name"),
                dialogField(cloneNameIdentifier, "Name shown in the project list"),
                wrappedLabel("designer.dialog.clone.directory-label", "Folder name"),
                dialogField(cloneDirectoryIdentifier, "Defaults to a name based on the display name"),
                wrappedLabel("designer.dialog.clone.location-label", "Location"),
                dialogField(cloneLocationIdentifier, "Defaults to the projects directory"),
                browseButton(cloneBrowseIdentifier),
                wrappedLabel(cloneErrorIdentifier, ""),
            ]),
            dialogShell(importDialogIdentifier, "Import project", "Import", UiModalTone.information, [
                wrappedLabel("designer.dialog.import.source-label", "Project folder"),
                dialogField(importSourceIdentifier, "Project folder to copy"),
                browseButton(importBrowseIdentifier),
                wrappedLabel("designer.dialog.import.directory-label", "Folder name"),
                dialogField(importDirectoryIdentifier, "Defaults to the source folder name"),
                wrappedLabel(importErrorIdentifier, ""),
            ]),
            dialogShell(exportDialogIdentifier, "Export project", "Export", UiModalTone.information, [
                wrappedLabel("designer.dialog.export.destination-label", "Destination"),
                dialogField(exportDestinationIdentifier, "New folder for the exported project"),
                browseButton(exportBrowseIdentifier),
                wrappedLabel(exportErrorIdentifier, ""),
            ]),
            dialogShell(moveDialogIdentifier, "Move project", "Move", UiModalTone.information, [
                wrappedLabel("designer.dialog.move.destination-label", "New location"),
                dialogField(moveDestinationIdentifier, "New folder path for the project"),
                browseButton(moveBrowseIdentifier),
                wrappedLabel(moveErrorIdentifier, ""),
            ]),
            dialogShell(deleteDialogIdentifier, "Delete project", "Delete", UiModalTone.confirmation, [
                wrappedLabel(deleteMessageIdentifier, ""),
                wrappedLabel(deleteErrorIdentifier, ""),
            ]),
            dialogShell(directoryDialogIdentifier, "Projects directory", "Save", UiModalTone.information, [
                wrappedLabel("designer.dialog.directory.hint",
                    "Projects in this folder are listed automatically. Leave the path empty to use the SDK projects directory."),
                wrappedLabel("designer.dialog.directory.path-label", "Folder"),
                dialogField(directoryPathIdentifier, "Folder that holds projects"),
                browseButton(directoryBrowseIdentifier),
                wrappedLabel(directoryErrorIdentifier, ""),
            ]),
            packageDialog(),
            packageDoneDialog(),
            modelerAddDialog(),
            entityAddDialog(), assetReferencesDialog(),
            modelImportWindow(),
            entityPreviewDialog(),
            spriteEditorDialog(),
            audioMixerDialog(),
            tileMapSettingsDialog(),
            dialogShell(designerNewDialogIdentifier, "New interface", "Create", UiModalTone.information, [
                wrappedLabel("designer.dialog.designer-new.hint",
                    "Creates ui/<name>.json with a full-screen root column."),
                dialogField(designerNewNameIdentifier, "Interface name, such as main-menu"),
                wrappedLabel(designerNewPreviewIdentifier, "Destination: ui/<name>.json"),
                wrappedLabel(designerNewErrorIdentifier, ""),
            ]),
            dialogShell(designerRenameDialogIdentifier, "Rename interface", "Rename", UiModalTone.information, [
                wrappedLabel("designer.dialog.designer-rename.hint",
                    "Updates the file name, identifier, startup entries, and screen navigation actions."),
                dialogField(designerRenameNameIdentifier, "New interface name"),
                wrappedLabel(designerRenamePreviewIdentifier, ""),
                wrappedLabel(designerRenameErrorIdentifier, ""),
            ]),
            dialogShell(designerDeleteDialogIdentifier, "Delete interface", "Delete", UiModalTone.confirmation, [
                wrappedLabel(designerDeleteMessageIdentifier, ""),
                wrappedLabel(designerDeleteErrorIdentifier, ""),
            ]),
            dialogShell(soundDialog, "Add sound", "Save sound", UiModalTone.information, soundFields()),
            scriptNewDialog(),
            languages,
            styleDialog,
            dialogShell(motionDialog, "Motion", "Apply", UiModalTone.information, motionFields()),
            dialogShell(layoutDialog, "Layout", "Apply", UiModalTone.information, layoutFields()),
            dialogShell(typographyDialog, "Typography", "Apply", UiModalTone.information, typographyFields()),
            aboutDialog(versionText),
        ],
    };
    applySavedSplitterSizes(root, splitterSizes);
    return root;
}

private struct SplitterPaneSpec
{
    string splitterIdentifier;
    string paneIdentifier;
    bool vertical;
    bool anchorSecond;
}

private static immutable SplitterPaneSpec[9] designerSplitters = [
    SplitterPaneSpec("designer.projects.splitter", "designer.projects", false, false),
    SplitterPaneSpec("designer.form.splitter", "designer.project-details", true, false),
    SplitterPaneSpec("designer.ui.palette.splitter", "designer.ui.palette", false, false),
    SplitterPaneSpec("designer.ui.canvas-column.splitter", "designer.ui.inspector", false, true),
    SplitterPaneSpec("designer.modeler.hierarchy-column.splitter", "designer.modeler.hierarchy-column", false, false),
    SplitterPaneSpec("designer.modeler.viewport.splitter", "designer.modeler.inspector", false, true),
    SplitterPaneSpec("designer.script.files.splitter", "designer.script.files", false, false),
    SplitterPaneSpec("designer.script.editor-column.splitter", "designer.script.trust", false, true),
    SplitterPaneSpec("designer.input.list.splitter", "designer.input.inspector", false, true),
];

private void applySavedSplitterSizes(ref UiControlDescription node, const double[string] sizes)
{
    if (sizes.length == 0)
    {
        return;
    }
    foreach (spec; designerSplitters)
    {
        if (node.identifier == spec.paneIdentifier)
        {
            if (auto saved = spec.splitterIdentifier in sizes)
            {
                if (*saved >= 1)
                {
                    if (spec.vertical)
                    {
                        node.placement.height = UiSize(UiSizeMode.fixed, *saved);
                    }
                    else
                    {
                        node.placement.width = UiSize(UiSizeMode.fixed, *saved);
                    }
                }
            }
            break;
        }
    }
    foreach (ref child; node.children)
    {
        applySavedSplitterSizes(child, sizes);
    }
}

private UiControlDescription packageDialog()
{
    UiControlDescription platform = {
        kind: UiControlKind.dropdown,
        identifier: packagePlatformIdentifier,
        dropdownKind: UiDropdownKind.select,
        dropdownItems: [
            UiDropdownItem(packageLinuxItem, 0, packageLinuxItem, "Linux"),
            UiDropdownItem(packageWindowsItem, 0, packageWindowsItem, "Windows"),
        ],
        selectedItemId: packageLinuxItem,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Target platform",
    };
    UiControlDescription platformRow = {
        kind: UiControlKind.row,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [inlineLabel("Platform", false), platform],
    };
    UiControlDescription[] formats;
    foreach (ref format; packageFormats)
    {
        string control = packageFormatControl(format.identifier);
        UiControlDescription hint = wrappedLabel(control ~ ".hint", "");
        hint.placement.alignVertical = true;
        hint.placement.vertical = UiAlignment.center;
        UiControlDescription row = {
            kind: UiControlKind.row,
            identifier: control ~ ".row",
            gap: 12,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            children: [checkbox(control, format.label), hint],
        };
        formats ~= row;
    }
    UiControlDescription[][2] fields;
    foreach (index, ref field; packageFields)
    {
        string control = packageFieldControl(field.key);
        UiControlDescription row = inlineField(control, field.label, field.placeholder,
            field.key == "assets" ? control ~ ".browse" : null);
        row.identifier = control ~ ".row";
        fields[index % 2] ~= row;
    }
    UiControlDescription formatList = fieldColumn("designer.dialog.package.formats", formats);
    formatList.gap = 2;
    UiControlDescription target = {
        kind: UiControlKind.row,
        gap: 16,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [platformRow, inlineField(packageVersionIdentifier, "Version", "1.0.0")],
    };
    UiControlDescription fieldList = {
        kind: UiControlKind.row,
        identifier: packageFieldsIdentifier,
        gap: 16,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            fieldColumn("designer.dialog.package.fields.left", fields[0]),
            fieldColumn("designer.dialog.package.fields.right", fields[1]),
        ],
    };
    UiControlDescription picker = {
        kind: UiControlKind.dropdown, identifier: presetControl,
        dropdownKind: UiDropdownKind.select, accessibilityName: "Export preset",
        dropdownItems: [UiDropdownItem(1, 0, 1, "Default")], selectedItemId: 1,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    UiControlDescription presetRow = {
        kind: UiControlKind.row, gap: 6, placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [picker, inlineField(presetControl ~ ".name", "Name", "Demo"),
            actionButton(presetControl ~ ".new", "New", "Create a blank preset", true),
            actionButton(presetControl ~ ".copy", "Duplicate", "Copy current settings to the new name", true),
            actionButton(presetControl ~ ".rename", "Rename", "Rename the selected preset", true),
            actionButton(presetControl ~ ".delete", "Delete", "Remove the selected preset", true)],
    };
    UiControlDescription filters = {
        kind: UiControlKind.row, identifier: presetControl ~ ".filters", gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [inlineField(presetControl ~ ".include", "Include IDs", "All packages by default"),
            inlineField(presetControl ~ ".exclude", "Exclude IDs", "Comma-separated package IDs")],
    };
    UiControlDescription flags = {
        kind: UiControlKind.row, gap: 8, placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [checkbox(presetControl ~ ".headless", "Headless"),
            checkbox(presetControl ~ ".force", "Force cook"),
            checkbox(presetControl ~ ".readme", "Include README"),
            actionButton(presetControl ~ ".save", "Save preset", "Save without exporting", true),
            actionButton(presetControl ~ ".all", "Package all", "Build saved presets for this host", true)],
    };
    auto dialog = dialogShell(packageDialogIdentifier, "Package game", "Package", UiModalTone.information, [
        presetRow,
        filters,
        flags,
        target,
        formatList,
        fieldList,
        checkbox(packageRebuildIdentifier, "Rebuild before packaging"),
        inlineField(packageOutputIdentifier, "Output folder", "Defaults to dist in the project",
            packageBrowseIdentifier),
        wrappedLabel(packageErrorIdentifier, ""),
    ]);
    dialog.minWidth = 920;
    return dialog;
}

private UiControlDescription packageDoneDialog()
{
    auto dialog = dialogShell(packageDoneDialogIdentifier, "Packages ready", "Open folder", UiModalTone.information, [
        wrappedLabel(packageDoneMessageIdentifier, ""),
    ]);
    dialog.modalActions[1].label = "Close";
    return dialog;
}

private UiControlDescription scriptNewDialog()
{
    UiDropdownItem[] items;
    foreach (index, language; creatableScriptLanguages())
    {
        ulong id = index + 1;
        items ~= UiDropdownItem(id, 0, id, language.displayName ~ " (" ~ language.extensions[0] ~ ")");
    }
    UiControlDescription languagePicker = {
        kind: UiControlKind.dropdown,
        identifier: scriptNewLanguageIdentifier,
        dropdownKind: UiDropdownKind.select,
        dropdownItems: items,
        selectedItemId: 1,
        accessibilityName: "Script language",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    return dialogShell(scriptNewDialogIdentifier, "New script", "Create", UiModalTone.information, [
        wrappedLabel("designer.dialog.script-new.hint",
            "Creates a script under project/game/script without overwriting existing files."),
        fieldColumn("designer.dialog.script-new.language-group", [
            wrappedLabel("designer.dialog.script-new.language-label", "Language"),
            languagePicker,
        ]),
        dialogField(scriptNewNameIdentifier, "Script name, such as player"),
        dialogField(scriptNewLocationIdentifier, defaultScriptFolder),
        wrappedLabel(scriptNewErrorIdentifier, ""),
    ]);
}

private UiControlDescription actionButton(string identifier, string text, string description, bool enabled)
{
    UiControlDescription control = {
        kind: UiControlKind.button,
        identifier: identifier,
        text: text,
        enabled: enabled,
        accessibilityDescription: description,
    };
    return control;
}

private UiDropdownItem menuItem(ulong id, string label, bool enabled)
{
    UiDropdownItem item;
    item.id = id;
    item.value = id;
    item.label = label;
    if (!enabled)
    {
        item.flags = UiDropdownItemFlag.disabled;
    }
    return item;
}

/// Project menu order. Clone, Export, Move, Remove from list, and Delete need a selected project.
UiDropdownItem[] projectMenuItems(bool hasSelection)
{
    return [
        menuItem(projectNewItem, "New", true),
        menuItem(projectAddItem, "Add", true),
        menuItem(projectImportItem, "Import", true),
        menuItem(projectCloneItem, "Clone", hasSelection),
        menuItem(projectExportItem, "Export", hasSelection),
        menuItem(projectMoveItem, "Move", hasSelection),
        menuItem(projectRemoveItem, "Remove from list", hasSelection),
        menuItem(projectDeleteItem, "Delete", hasSelection),
        menuItem(projectDirectoryItem, "Projects directory", true),
    ];
}

/// Edit menu order. `edits` are the `UiTextEdit` bits that apply to the text last focused.
UiDropdownItem[] editMenuItems(uint edits)
{
    UiDropdownItem[] items = [
        menuItem(editUndoItem, "Undo", (edits & undoAvailable) != 0),
        menuItem(editRedoItem, "Redo", (edits & redoAvailable) != 0),
        menuItem(editCutItem, "Cut", (edits & UiTextEdit.cut) != 0),
        menuItem(editCopyItem, "Copy", (edits & UiTextEdit.copy) != 0),
        menuItem(editPasteItem, "Paste", (edits & UiTextEdit.paste) != 0),
        menuItem(editSelectAllItem, "Select all", (edits & UiTextEdit.selectAll) != 0),
    ];
    foreach (index, shortcut; ["Ctrl+Z", "Ctrl+Y", "Ctrl+X", "Ctrl+C", "Ctrl+V", "Ctrl+A"])
    {
        items[index].shortcut = shortcut;
    }
    return items;
}

private UiControlDescription checkbox(string identifier, string text)
{
    UiControlDescription description = {
        kind: UiControlKind.checkbox,
        identifier: identifier,
        text: text,
    };
    return description;
}

private UiControlDescription wrappedLabel(string identifier, string text)
{
    UiControlDescription label = {
        kind: UiControlKind.label,
        identifier: identifier,
        text: text,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    label.textWrap = UiTextWrap.word;
    return label;
}

private UiControlDescription fieldColumn(string identifier, UiControlDescription[] children)
{
    UiControlDescription column = {
        kind: UiControlKind.column,
        identifier: identifier,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: children,
    };
    return column;
}

private UiControlDescription inlineLabel(string labelText, bool top)
{
    UiPlacement placement;
    placement.alignVertical = true;
    placement.vertical = top ? UiAlignment.start : UiAlignment.center;
    placement.width = UiSize(UiSizeMode.fixed, 124);
    UiControlDescription label = {
        kind: UiControlKind.label,
        text: labelText,
        placement: placement,
    };
    return label;
}

private UiControlDescription inlineField(string identifier, string labelText, string placeholder,
    string browseIdentifier = null)
{
    UiControlDescription input = {
        kind: UiControlKind.textField,
        identifier: identifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: labelText,
    };
    input.textField.placeholder = placeholder;
    UiControlDescription[] children = [inlineLabel(labelText, false), input];
    if (browseIdentifier.length != 0)
    {
        UiControlDescription browse = {
            kind: UiControlKind.button,
            identifier: browseIdentifier,
            text: "Browse",
            accessibilityName: "Browse for " ~ labelText,
        };
        children ~= browse;
    }
    UiControlDescription row = {
        kind: UiControlKind.row,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: children,
    };
    return row;
}

private UiControlDescription inlineTextArea(string identifier, string labelText, string placeholder)
{
    UiControlDescription input = {
        kind: UiControlKind.textField,
        identifier: identifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: labelText,
        minHeight: 72,
    };
    input.textField.multiline = true;
    input.textField.minLines = 3;
    input.textField.wrap = UiTextWrap.word;
    input.textField.placeholder = placeholder;
    UiControlDescription row = {
        kind: UiControlKind.row,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [inlineLabel(labelText, true), input],
    };
    return row;
}

private UiControlDescription packageKindField()
{
    UiControlDescription input = {
        kind: UiControlKind.dropdown,
        identifier: projectPackageIdentifier,
        text: "Package Kind",
        dropdownKind: UiDropdownKind.select,
        dropdownItems: [
            UiDropdownItem(packageKindGameItem, 0, packageKindGameItem, "Game"),
            UiDropdownItem(packageKindExpansionItem, 0, packageKindExpansionItem, "Expansion"),
            UiDropdownItem(packageKindModItem, 0, packageKindModItem, "Mod"),
        ],
        selectedItemId: packageKindGameItem,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Package Kind",
    };
    UiControlDescription row = {
        kind: UiControlKind.row,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [inlineLabel("Package Kind", false), input],
    };
    return row;
}

private UiControlDescription pathRow(string identifier, string labelText, string fieldIdentifier,
    string value, string placeholder, string browseIdentifier = null)
{
    UiPlacement centered;
    centered.alignVertical = true;
    centered.vertical = UiAlignment.center;

    UiControlDescription label = {
        kind: UiControlKind.label,
        text: labelText,
        placement: centered,
    };
    label.placement.width = UiSize(UiSizeMode.fixed, 124);

    UiControlDescription field = {
        kind: UiControlKind.textField,
        identifier: fieldIdentifier,
        text: value,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: labelText,
        preferredWidth: 320,
    };
    field.textField.placeholder = placeholder;

    UiControlDescription[] children = [label, field];
    if (browseIdentifier.length != 0)
    {
        UiControlDescription browse = {
            kind: UiControlKind.button,
            identifier: browseIdentifier,
            text: "Browse",
            accessibilityName: "Browse for " ~ labelText,
        };
        children ~= browse;
    }
    UiControlDescription row = {
        kind: UiControlKind.row,
        identifier: identifier,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: children,
    };
    return row;
}

private UiControlDescription browseButton(string identifier)
{
    UiControlDescription control = {
        kind: UiControlKind.button,
        identifier: identifier,
        text: "Browse",
        accessibilityDescription: "Choose a folder by navigating the directories",
    };
    return control;
}

private string selectorStart(string requested, string projectsDirectory)
{
    import std.file : isDir;
    import std.path : absolutePath, buildNormalizedPath, dirName;
    import std.process : environment;

    string path = requested.strip;
    if (path.length && path.indexOf("://") < 0)
    {
        if (!exists(path) || !isDir(path))
            path = dirName(path);
        if (path.length && exists(path) && isDir(path))
            return buildNormalizedPath(absolutePath(path));
    }
    version (Windows)
        string home = environment.get("USERPROFILE", environment.get("HOME"));
    else
        string home = environment.get("HOME");
    foreach (directory; [projectsDirectory, home])
    {
        if (directory.length && exists(directory) && isDir(directory))
            return buildNormalizedPath(absolutePath(directory));
    }
    return null; // Sulfur defaults to the working directory.
}

private UiControlDescription aboutDialog(string versionText)
{
    UiControlDescription dialog = {
        kind: UiControlKind.modal,
        identifier: aboutDialogIdentifier,
        minWidth: 360,
    };
    dialog.placement.absolute = true;
    dialog.modal.variant = UiModalVariant.dialog;
    dialog.modal.tone = UiModalTone.information;
    dialog.modal.title = "About";
    dialog.modal.blocking = true;
    dialog.modal.dimBackground = true;
    dialog.modal.acquireFocus = true;
    dialog.modal.contentSized = true;
    dialog.modalActions = [
        UiModalActionDescription(dialogCancelAction, "Close", true, true, true),
    ];
    dialog.modalBody = [
        wrappedLabel(aboutNameIdentifier, designerApplicationName),
        wrappedLabel(aboutVersionIdentifier, versionText.length == 0 ? "" : versionText),
    ];
    return dialog;
}

private UiControlDescription dialogField(string identifier, string placeholder)
{
    UiControlDescription field = {
        kind: UiControlKind.textField,
        identifier: identifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: placeholder,
        preferredWidth: 360,
    };
    field.textField.placeholder = placeholder;
    return field;
}

private UiControlDescription dialogShell(string identifier, string title, string acceptLabel,
    UiModalTone tone, UiControlDescription[] body)
{
    UiControlDescription dialog = {
        kind: UiControlKind.modal,
        identifier: identifier,
        minWidth: 480,
    };
    dialog.placement.absolute = true;
    dialog.modal.variant = UiModalVariant.dialog;
    dialog.modal.tone = tone;
    dialog.modal.title = title;
    dialog.modal.blocking = true;
    dialog.modal.dimBackground = true;
    dialog.modal.acquireFocus = true;
    dialog.modal.contentSized = true;
    dialog.modalActions = [
        UiModalActionDescription(dialogAcceptAction, acceptLabel, true, false, false),
        UiModalActionDescription(dialogCancelAction, "Cancel", false, true, true),
    ];
    dialog.modalBody = body;
    return dialog;
}

/// Drives the project list and the Build menu.
final class DesignerController : UiEventListener, InputListener, DomainViewportListener, RoomEditor, BuildEditor, InterfaceCanvasListener
{
    private UiCapability ui;
    private FlowPanel flowPanel;
    private BuildRunner runner;
    private string cliExecutable;
    private ProjectCatalog projects;
    private TypeRegistry componentTypes;
    private string log;
    private string pendingPath;
    private string pendingName;
    private ProjectRecord[string] recordsByPath;
    private string[ulong] pathsById;
    private ulong[string] idsByPath;
    private ulong[] listedIds;
    private ulong nextItemId = 1;
    private FoundScript[ulong] scriptsById;
    private ulong[] scriptListIds;
    private ProjectComposition composition;
    /// One row of the hierarchy. `key` names the same object in every reading of the project, so an
    /// edit keeps the item, and with it the expansion, selection and scroll position of the tree.
    private struct HierarchyRow
    {
        ulong id;
        size_t parent;
        string key;
        string text;
        CompositionNodeKind kind;
    }

    private HierarchyRow[] hierarchyRows;
    private ulong nextHierarchyId = 400_001;
    private size_t[] selectedEntities;
    private size_t selectedNode = size_t.max;
    private bool selectingFromViewport;
    private bool previewOpen;
    private bool particleMode, particleRunning, particlePaused, fillingParticles;
    private ParticleEffect particleDraft;
    private string particleShape;
    private PreviewMaterial surfaceGraph;
    private string openedSurface;
    private bool fillingSurface;
    private enum ulong previewFieldBase = 1_000_000;
    private string[] previewValues;
    private string[] previewClips;
    private string chosenClip;
    private PreviewAudio previewAudio;
    private DomainViewport viewport;
    private InterfaceCanvas canvas;
    private ButtonSkinPreviewFiles skinPreview;
    private InterfaceDocument uiDocument;
    private size_t buttonPreview;
    private bool previewingMotion;
    private size_t actionIndex;
    private ButtonAction[] buttonActions;
    private string[] buttonActionTargets;
    private string[] ambientSoundOptions;
    private string[] previewLanguages;
    /// The language manager: the locale and message shown, its rows and the fields as last saved.
    private string managedLocale, managedKey;
    private string[] managedLocales, managedKeys, managedRows;
    private string[] managedFields;
    private size_t uiSelected = size_t.max;
    private size_t[] uiRows;
    private bool groupText, mixedText;
    private string[] uiFiles;
    private enum ulong uiTreeIdBase = 500_000;
    private ulong[] uiTreeIds;
    private bool uiDirty;
    private bool selectingInterfaceTree;
    private bool uiShowHidden;
    private GizmoTool activeTool;
    private string shownPage;
    private InputCapability editInput;
    /// Undo and redo: one history for the Domain Modeler's project, one for each interface file.
    private EditHistory[string] histories;
    private AssetPlan pendingAsset;
    private AssetPlan[] assetPast, assetFuture;
    /// The Property Inspector's component property editors, in the order of `propertyKeys`.
    private UiControlHandle[] propertyRows;
    private string[] propertyKeys;
    private PropertyEditor[] propertyKinds;
    private size_t[] propertyWidths;
    /// The value each editor was filled with, the name messages use, and a dropdown's choices.
    private JSONValue[] propertyValues;
    private string[] propertyNames;
    private string[][] propertyChoices;
    /// A message to show above the editors the next time the Property Inspector fills, once.
    private string propertyNotice;
    /// The Input page: the project's files, the open one, the selected row and its editors.
    private string[] inputFiles;
    private InputDocument inputDocument;
    private size_t inputSelected = size_t.max;
    private string[] inputRowLabels;
    private InputSetting[] inputSettings;
    private UiControlHandle[] inputSettingRows;
    private string[] inputNotes;
    private UiControlHandle[] inputNoteRows;
    /// What can react to input actions in the project, and what the inspector shows of it.
    private InputConsumerSource[] inputConsumerSources;
    private InputActionConsumer[] inputConsumers;
    private string inputConsumersShown;
    private UiControlHandle inputConsumerList;
    private ScriptAttachmentTarget[] inputConnectTargets;
    private FoundScript[] inputConnectScripts;
    private enum ulong inputIdBase = 600_000;
    private bool inputListening;
    private string inputControllerTest;
    /// The input definitions listed in the manifest by an edit here, by the manifest's path.
    private string[string] listedInputs;
    private bool[string] openModals;
    private AudioMixer mixer;
    private string[] addPrefabs;
    private enum ulong addKindIdBase = 900_000;
    private ulong[] addKindIds;
    /// The kind chosen in the Add dialog (an Add item id), or 0 for a group row.
    private ulong addKind;
    private ModelImport pendingModel;
    private bool addingModel;
    private ulong modelRows;
    private string addDefaultName;
    private ulong nextScriptId = 100_000;
    private ScriptAttachmentTarget[] scriptTargets;
    private ScriptAttachmentTarget[] openScriptAttachments;
    /// The target chosen on the Input page for the next script to attach and what to do there, or null.
    private string requestedScriptTarget;
    private string requestedScriptStep;
    private ScriptArtifact[] scriptArtifacts;
    /// The engine APIs listed for the open script, and those it requests that the project does not allow.
    private string[] scriptApiNames;
    private string[] refusedScriptApis;
    private ProjectScriptPolicy scriptPolicy;
    /// Language of the file in the Script Editor. Highlighting applies only while `editorHighlighted`.
    private ScriptSyntax editorLanguage;
    private bool editorHighlighted;
    private FoundScript openScript;
    private bool hasOpenScript;
    private struct ScriptRevision
    {
        string text;
        size_t anchor, caret;
    }

    private static final class ScriptDocument
    {
        string saved;
        ScriptRevision[] revisions;
        size_t index;

        this(string text)
        {
            saved = text;
            revisions = [ScriptRevision(text)];
        }

        ref ScriptRevision current() { return revisions[index]; }
        bool dirty() { return current.text != saved; }
        bool canStep(bool backward) { return backward ? index > 0 : index + 1 < revisions.length; }

        void record(ScriptRevision revision)
        {
            if (revision.text == current.text)
            {
                current = revision;
                return;
            }
            revisions.length = index + 1;
            revisions ~= revision;
            // Bound retained snapshots even for long typing sessions.
            if (revisions.length > 101)
                revisions = revisions[1 .. $].dup;
            index = revisions.length - 1;
        }
    }

    private ScriptDocument[string] scriptDocuments;
    private ScriptDocument scriptDocument;
    private bool scriptDirty() { return scriptDocument !is null && scriptDocument.dirty; }
    private bool scriptReadOnly;
    private struct IndexedScript
    {
        ScriptSource source;
        ScriptSymbol[] symbols;
    }

    /// The Script Editor opens and searches files up to this size.
    private enum size_t maximumScriptSize = 256 * 1024;
    private enum size_t maximumSearchMatches = 200;
    /// What the caret is at in the Script Editor, and the text and caret it was found for.
    private ScriptAssist scriptAssist;
    private string assistedText;
    private size_t editorCaret;
    private size_t assistedCaret;
    private ulong[] suggestionIds;
    private string[] shownSuggestions;
    private ulong[] searchIds;
    /// The project's script files as last read, by project-relative path.
    private IndexedScript[string] scriptIndex;
    private size_t unreadScripts;
    private string searchedProject;
    private ScriptSearchMatch[ulong] searchPlaces;
    private ScriptAccess scriptAccess;
    private string[] openScriptHandlers;
    private ScriptSyntax[] newScriptLanguages;
    private bool applyingFields;
    private bool projectViewReady;
    private string projectViewPath;
    private DesignerCommand activeCommand;
    private bool runAfterBuild;
    /// The target and project of the command that runs, kept while the author works elsewhere.
    private RunTarget activeTarget;
    private string runProject;
    private bool multiplayer;
    private bool runOverlay;
    private PlayerLink player;
    private string breakpointProject;
    private string shownRunMenu;
    private bool hasRunResult;
    /// The viewport draws over menus. The Build menu names its target, so it can reach over it.
    private bool buildMenuOpen;
    private PackageProject packaging;
    private PackagingSettings defaultPackaging;
    private string[] presetNames;
    private bool exportingAll;
    private string[] requestedPackages;
    private string packageOutput;
    private bool delegate(string path, out string error) folderOpener;
    private string packageKindValue = "game";
    /// The text field the Edit menu works on, and its selection when it lost focus.
    private UiControlHandle editField;
    private string editFieldIdentifier;
    private bool editFieldFocused;
    /// Whether the viewport is handling a press, which replacing the property editors would interrupt.
    private bool pressingViewport;
    /// Whether an edit saved by a press still has to be loaded into the viewport, which happens on the
    /// release because loading replaces the pane that is handling the press. Until then the viewport
    /// numbers its objects by `pressedRows`.
    private bool viewportStale;
    private HierarchyRow[] pressedRows;
    private size_t editAnchor;
    private size_t editCaret;
    private uint shownEdits;
    private UiSelectionGroupHandle moduleGroup;
    private UiControlHandle selector;
    private UiControlHandle artworkPreview;
    private void delegate(string) onSelection;

    this(UiCapability ui, BuildRunner runner, string cliExecutable, ProjectCatalog projects,
        TypeRegistry componentTypes = null)
    {
        this.componentTypes = componentTypes;
        this.ui = ui;
        this.runner = runner;
        player = new PlayerLink(cast(RunInput) runner);
        this.cliExecutable = cliExecutable;
        this.projects = projects;
        flowPanel = new FlowPanel(ui, new FlowEdits, &openScriptAt, &openFlowNode);
        mixer = new AudioMixer(ui);
    }

    /// Gives the audio mixer a way to play sounds.
    void attachAudio(AudioCapability audio)
    {
        mixer.attach(audio);
    }

    /// Gives the Domain Modeler a live viewport. Without one it shows the hierarchy and Property
    /// Inspector only.
    void attachViewport(DomainViewport viewport)
    {
        this.viewport = viewport;
        if (viewport !is null)
        {
            viewport.setListener(this);
            viewport.setTool(activeTool);
            viewport.setSnapping(projects.snapping());
            viewport.setNaturalScrolling(projects.naturalScrolling());
            viewport.setDimension(modelerView);
            viewport.showGameFrame(gameCameraShown ? selectedGameFrame() : GameFrame.init);
            updateViewportVisibility();
        }
    }

    /// How Open folder shows finished packages.
    void attachFolderOpener(bool delegate(string path, out string error) opener)
    {
        folderOpener = opener;
    }

    /// The text of the build log shown in the window.
    string buildLog() const
    {
        return log;
    }

    /// Loads the command-line project, then fills the list from the saved catalog.
    void startup(string commandLineProject)
    {
        string openError;
        bool opened = commandLineProject.length == 0;
        if (commandLineProject.length != 0)
        {
            opened = projects.open(commandLineProject, openError);
        }
        string listError = refresh();
        installModuleBar();
        cast(void) ui.setNaturalScrolling(projects.naturalScrolling());
        setChecked(openProjectOnNewAddIdentifier, projects.openProjectOnNewAdd());
        setChecked(naturalScrollingIdentifier, projects.naturalScrolling());
        showSnapping();
        setField(packagingToolsIdentifier, projects.packagingToolDirectories());
        if (!opened)
        {
            showStatus(openError);
        }
        else if (projects.loadError.length != 0)
        {
            showStatus(projects.loadError);
        }
        else if (listError.length != 0)
        {
            showStatus(listError);
        }
    }

    void onUiEvent(const UiEvent event)
    {
        if (handleEditMenuEvent(event) || handleInspectionEvent(event))
        {
            return;
        }
        if (shownPage == flowPageIdentifier && flowPanel.handle(event))
        {
            return;
        }
        if (handleModelerEvent(event) || handleDesignerEvent(event) || handleInputEvent(event))
        {
            return;
        }
        if (event.kind == UiEventKind.modalClosed && selector.isValid() && event.control == selector)
        {
            finishSelection(event.text);
            return;
        }
        if (event.kind == UiEventKind.textChanged && event.controlIdentifier == scriptEditorIdentifier)
        {
            recordScript();
            highlightEditor();
            if (!applyingFields)
            {
                size_t anchor;
                cast(void) ui.getTextSelection(ui.findControl(scriptEditorIdentifier), anchor, editorCaret);
                refreshScriptAssist();
            }
            return;
        }
        if (event.kind == UiEventKind.textSelectionChanged && event.controlIdentifier == scriptEditorIdentifier)
        {
            if (applyingFields) return;
            recordScript();
            editorCaret = event.selectionCaret;
            refreshScriptAssist();
            return;
        }
        if (event.kind == UiEventKind.activated && event.controlIdentifier == scriptSearchIdentifier)
        {
            searchProject(fieldText(scriptSearchIdentifier));
            return;
        }
        if (event.kind == UiEventKind.dropdownAction && event.controlIdentifier == buildMenuIdentifier)
        {
            if (event.itemId == stopMultiplayerItem)
            {
                auto input = cast(RunInput) runner;
                if (multiplayer && runner.isRunning() && input !is null)
                    input.sendLine("stop");
                return;
            }
            if (runner.isRunning()) return;
            if (event.itemId == buildMultiplayerItem)
            {
                startDesignerCommand(DesignerCommand.run, false, true, false, true);
            }
            else if (event.itemId == buildRunItem)
            {
                startDesignerCommand(DesignerCommand.run);
            }
            else if (event.itemId == buildRunOverlayItem)
            {
                startDesignerCommand(DesignerCommand.run, false, false, true);
            }
            else if (event.itemId == buildBuildAndRunItem)
            {
                startDesignerCommand(DesignerCommand.build, true);
            }
            else if (event.itemId == buildRunProjectItem)
            {
                startDesignerCommand(DesignerCommand.run, false, true);
            }
            else if (event.itemId == buildBuildAndRunProjectItem)
            {
                startDesignerCommand(DesignerCommand.build, true, true);
            }
            else if (event.itemId == buildBuildItem)
            {
                startDesignerCommand(DesignerCommand.build);
            }
            else if (event.itemId == buildPackageItem)
            {
                beginPackage();
            }
            else if (event.itemId == buildCleanItem)
            {
                startDesignerCommand(DesignerCommand.clean);
            }
            return;
        }
        if (event.kind == UiEventKind.checkboxChanged && event.controlIdentifier == headlessIdentifier)
        {
            showRunTarget();
            return;
        }
        if (event.kind == UiEventKind.dropdownSelectionChanged && event.controlIdentifier == presetControl)
        {
            if (event.itemId && event.itemId <= presetNames.length)
                selectPreset(presetNames[cast(size_t) event.itemId - 1]);
            return;
        }
        if ((event.kind == UiEventKind.dropdownSelectionChanged &&
            event.controlIdentifier == packagePlatformIdentifier) ||
            (event.kind == UiEventKind.checkboxChanged && isPackageFormatControl(event.controlIdentifier)))
        {
            showPackageChoices();
            return;
        }
        if ((event.kind == UiEventKind.focusLost || event.kind == UiEventKind.activated) &&
            event.controlIdentifier == packagingToolsIdentifier)
        {
            projects.setPackagingToolDirectories(fieldText(packagingToolsIdentifier).strip);
            return;
        }
        if ((event.kind == UiEventKind.sliderValueChanged || event.kind == UiEventKind.sliderPreviewChanged) &&
            event.controlIdentifier == modelerDimensionIdentifier)
        {
            if (!showingDimension)
            {
                double dimension = event.value / 100;
                dimension = dimension < 0 ? 0 : dimension > 1 ? 1 : dimension;
                showGameCamera(false);
                showModelerDimension(dimension, false);
                string path = projects.openProjectPath();
                string error;
                if (event.kind == UiEventKind.sliderValueChanged && path.length != 0 &&
                    readModelerDimension(path) != dimension && !writeModelerDimension(path, dimension, error))
                {
                    showStatus("The view could not be saved in the project: " ~ error);
                }
            }
            return;
        }
        if (event.kind == UiEventKind.splitterResized && event.controlIdentifier.length != 0)
        {
            saveSplitterPosition(event);
            return;
        }
        if (event.kind == UiEventKind.checkboxChanged &&
            event.controlIdentifier == openProjectOnNewAddIdentifier)
        {
            projects.setOpenProjectOnNewAdd(event.value == 1);
            return;
        }
        if (event.kind == UiEventKind.checkboxChanged &&
            event.controlIdentifier == naturalScrollingIdentifier)
        {
            bool enabled = event.value == 1;
            projects.setNaturalScrolling(enabled);
            cast(void) ui.setNaturalScrolling(enabled);
            if (viewport !is null)
            {
                viewport.setNaturalScrolling(enabled);
            }
            return;
        }
        if (handleSnapEvent(event))
        {
            return;
        }
        if (!applyingFields && (event.kind == UiEventKind.focusLost || event.kind == UiEventKind.activated) &&
            isProjectDetailField(event.controlIdentifier))
        {
            saveProjectDetails();
            return;
        }
        if (!applyingFields && event.kind == UiEventKind.checkboxChanged &&
            event.controlIdentifier == includeReadmeIdentifier)
        {
            string path = projects.openProjectPath();
            string error;
            if (!writeIncludeReadme(path, event.value == 1, error))
            {
                applyingFields = true;
                setChecked(includeReadmeIdentifier, readIncludeReadme(path));
                applyingFields = false;
                showStatus(error);
            }
            return;
        }
        if (!applyingFields && event.kind == UiEventKind.checkboxChanged &&
            applyScriptToggle(event.controlIdentifier, event.value == 1))
        {
            storeScriptPolicy();
            return;
        }
        if (!applyingFields && event.kind == UiEventKind.dropdownSelectionChanged &&
            event.controlIdentifier == scriptArtifactIdentifier)
        {
            showEntryClasses(null);
            return;
        }
        if (!applyingFields && event.kind == UiEventKind.dropdownSelectionChanged &&
            event.controlIdentifier == scriptApiListIdentifier)
        {
            showScriptApiActions();
            return;
        }
        if (!applyingFields && event.kind == UiEventKind.dropdownSelectionChanged &&
            event.controlIdentifier == projectPackageIdentifier)
        {
            packageKindValue = packageKindForItem(event.itemId);
            saveProjectDetails();
            return;
        }
        if (!applyingFields && event.kind == UiEventKind.dropdownSelectionChanged &&
            event.controlIdentifier == scriptModAccessIdentifier)
        {
            if (event.itemId == scriptModAccessSandbox)
            {
                scriptPolicy.modAccess = ModScriptAccess.sandbox;
            }
            else if (event.itemId == scriptModAccessAllowed)
            {
                scriptPolicy.modAccess = ModScriptAccess.allowed;
            }
            else
            {
                scriptPolicy.modAccess = ModScriptAccess.untrusted;
            }
            storeScriptPolicy();
            return;
        }
        if (!applyingFields && event.kind == UiEventKind.dropdownSelectionChanged &&
            event.controlIdentifier == scriptModFilesystemIdentifier)
        {
            if (event.itemId == scriptModFilesystemDataDir)
            {
                scriptPolicy.modFilesystem = ModFilesystemAccess.modDataDir;
            }
            else if (event.itemId == scriptModFilesystemReadOnly)
            {
                scriptPolicy.modFilesystem = ModFilesystemAccess.readOnly;
            }
            else
            {
                scriptPolicy.modFilesystem = ModFilesystemAccess.none;
            }
            storeScriptPolicy();
            return;
        }
        if (event.kind == UiEventKind.dropdownAction && event.controlIdentifier == settingsMenuIdentifier)
        {
            if (event.itemId == settingsAboutItem)
            {
                openDialog(aboutDialogIdentifier);
            }
            else if (event.itemId == settingsPageItem)
            {
                showPage(settingsPageIdentifier);
                if (moduleGroup.isValid())
                {
                    cast(void) ui.clearSelectionGroup(moduleGroup);
                }
            }
            return;
        }
        if (event.kind == UiEventKind.dropdownAction && event.controlIdentifier == projectMenuIdentifier)
        {
            ProjectCommand command;
            if (commandForMenuItem(event.itemId, command))
            {
                runCommand(command);
            }
            return;
        }
        if (event.kind == UiEventKind.activated)
        {
            if (handlePageAction(event.controlIdentifier))
            {
                return;
            }
            ProjectCommand command;
            if (commandForButton(event.controlIdentifier, command))
            {
                runCommand(command);
            }
            return;
        }
        if (event.kind == UiEventKind.collectionSelectionChanged &&
            event.controlIdentifier == projectListIdentifier)
        {
            updateProjectActions();
            return;
        }
        if (event.kind == UiEventKind.collectionActivated && event.controlIdentifier == scriptListIdentifier)
        {
            requestedScriptTarget = null;
            requestedScriptStep = null;
            openListedScript(event.itemId);
            return;
        }
        if (event.kind == UiEventKind.collectionActivated && event.controlIdentifier == scriptSuggestionsIdentifier)
        {
            insertSuggestion(suggestionIds.countUntil(event.itemId));
            return;
        }
        if (event.kind == UiEventKind.collectionActivated && event.controlIdentifier == scriptSearchListIdentifier)
        {
            if (auto place = event.itemId in searchPlaces)
            {
                cast(void) openScriptAt(place.relative, place.line);
            }
            return;
        }
        if (event.kind == UiEventKind.collectionActivated && event.controlIdentifier == projectListIdentifier)
        {
            string path = pathsById.get(event.itemId, null);
            if (path.length != 0)
            {
                openPath(path);
            }
            return;
        }
        if (event.kind == UiEventKind.modalResult && event.actionId == dialogAcceptAction)
        {
            acceptDialog(event.controlIdentifier);
        }
    }

    /// Follows the focused text field and handles the Edit menu. True when the event was the menu's.
    private bool handleEditMenuEvent(const UiEvent event)
    {
        if (event.controlIdentifier != editMenuIdentifier)
        {
            if (event.kind == UiEventKind.focusGained)
            {
                UiControlKind kind;
                bool isText = ui.controlKind(event.control, kind) == UiStatus.success &&
                    kind == UiControlKind.textField;
                editField = isText ? event.control : UiControlHandle.init;
                editFieldIdentifier = isText ? event.controlIdentifier : null;
                editFieldFocused = isText;
            }
            else if (event.kind == UiEventKind.focusLost && event.control == editField)
            {
                cast(void) ui.getTextSelection(editField, editAnchor, editCaret);
                editFieldFocused = false;
            }
            return false;
        }
        if (event.kind == UiEventKind.pointerEnter || event.kind == UiEventKind.focusGained ||
            event.kind == UiEventKind.activated)
        {
            if (event.kind != UiEventKind.pointerEnter)
            {
                resumeTransformField();
            }
            showEditMenu();
        }
        else if (event.kind == UiEventKind.dropdownAction)
        {
            editSelectedText(event.itemId);
        }
        return true;
    }

    private EntityClipboard entityClip;
    private ControlClipboard controlClip;
    private string clipProject;

    private uint hierarchyEdits()
    {
        if (previewOpen || openModals.length || designerModalOpen()) return 0;
        uint edits;
        bool sameProject = clipProject == projects.openProjectPath();
        if (shownPage == modelerPageIdentifier)
        {
            if (selectedEntities.length) edits |= UiTextEdit.copy;
            if (sameProject && entityClip.entries.length && selectedNode < composition.nodes.length &&
                composition.nodes[selectedNode].kind != CompositionNodeKind.manifest && targetPrefab() != size_t.max)
                edits |= UiTextEdit.paste;
        }
        else if (shownPage == designerPageIdentifier && uiDocument !is null)
        {
            if (uiSelected > 0 && uiSelected < uiDocument.nodes.length) edits |= UiTextEdit.copy;
            if (sameProject && controlClip.roots.length) edits |= UiTextEdit.paste;
        }
        return edits;
    }

    private void hierarchyEdit(UiTextEdit edit)
    {
        if (!(hierarchyEdits() & edit))
        {
            showStatus(edit == UiTextEdit.copy ? "Select entities or non-root controls to copy." :
                "Choose a compatible prefab or interface in the same project.");
            return;
        }
        bool modeler = shownPage == modelerPageIdentifier;
        string error;
        if (edit == UiTextEdit.copy)
        {
            EntityClipboard entities;
            ControlClipboard controls;
            if (modeler)
            {
                entities = EntityClipboard.capture(composition, selectedEntities, error);
                if (error.length) { showStatus(error); return; }
            }
            else
            {
                commitInterfaceFields();
                size_t[] rows;
                foreach (id; ui.collectionSelectedItems(ui.findControl(designerTreeIdentifier)))
                    if (id > uiTreeIdBase && id - uiTreeIdBase <= uiDocument.nodes.length)
                        rows ~= cast(size_t)(id - uiTreeIdBase - 1);
                if (!rows.length) rows ~= uiSelected;
                controls = uiDocument.copyControls(rows);
                if (!controls.roots.length) { showStatus("Select controls below the root."); return; }
            }
            clipProject = projects.openProjectPath();
            entityClip = entities;
            controlClip = controls;
            showStatus(modeler ? "Copied entities." : "Copied controls.");
            return;
        }
        if (!modeler)
        {
            string warning;
            editInterface((out string issue) {
                auto row = uiDocument.pasteControls(controlClip, uiSelected, issue);
                if (row == size_t.max) return row;
                warning = issue;
                // Repeated pastes of a container should be siblings, never recursively nested.
                return uiDocument.nodes[row].container ? uiDocument.nodes[row].parent : row;
            }, "Pasted controls.");
            if (warning.length) showStatus(warning);
            return;
        }
        auto prefab = targetPrefab();
        string path = composition.nodes[prefab].prefabPath;
        auto selected = compositionEntity(composition, selectedNode);
        string host;
        if (selected < composition.nodes.length)
        {
            auto node = composition.nodes[selected];
            host = prefabScenes(composition, prefab).canFind(selected) ? node.localId : node.sceneHost;
        }
        if (!host.length) host = sceneHost(prefab);
        auto before = captureFiles([path]);
        string first;
        if (!entityClip.paste(path, host, first, error)) { showStatus(error); return; }
        recordModeler("Paste entities", before);
        reloadComposition(path, first, CompositionNodeKind.entity);
        showStatus("Pasted entities. " ~ error);
    }

    private void showEditMenu()
    {
        uint edits;
        if (!editFieldIdentifier.length)
            edits = hierarchyEdits();
        else if (auto editing = cast(UiTextEditing) ui)
        {
            restoreEditField();
            cast(void) editing.textEdits(editField, edits);
        }
        if (scriptHistoryFocused())
        {
            if (scriptDocument.canStep(true)) edits |= undoAvailable;
            if (scriptDocument.canStep(false)) edits |= redoAvailable;
        }
        if (edits != shownEdits)
        {
            shownEdits = edits;
            cast(void) ui.setDropdownItems(ui.findControl(editMenuIdentifier), editMenuItems(edits));
        }
    }

    private void editSelectedText(ulong item)
    {
        UiTextEdit edit;
        switch (item)
        {
            case editUndoItem: stepScript(true); return;
            case editRedoItem: stepScript(false); return;
            case editCutItem: edit = UiTextEdit.cut; break;
            case editCopyItem: edit = UiTextEdit.copy; break;
            case editPasteItem: edit = UiTextEdit.paste; break;
            case editSelectAllItem: edit = UiTextEdit.selectAll; break;
            default: return;
        }
        if (!editFieldIdentifier.length && (edit == UiTextEdit.copy || edit == UiTextEdit.paste))
        {
            hierarchyEdit(edit);
            return;
        }
        auto editing = cast(UiTextEditing) ui;
        if (editing is null)
        {
            return;
        }
        resumeTransformField();
        restoreEditField();
        if (editing.editText(editField, edit) != UiStatus.success)
        {
            showStatus("The text could not be edited. Select it again and use the keyboard shortcut.");
        }
    }

    /// Leaving a transform field shortens its number. Puts the complete number and its selection back,
    /// so the Edit menu works on what was selected.
    private void resumeTransformField()
    {
        if (transformField.length != 0 || !isTransformField(editFieldIdentifier))
        {
            return;
        }
        string text = fieldText(editFieldIdentifier);
        showTransformFocus(editFieldIdentifier, true);
        size_t length = fieldText(editFieldIdentifier).length;
        if (fieldText(editFieldIdentifier) != text)
        {
            cast(void) ui.setTextSelection(editField, min(editAnchor, length), min(editCaret, length));
        }
    }

    /// Leaving a property field saves it, which can build the field again. Finds the new field and
    /// selects the same text.
    private void restoreEditField()
    {
        UiControlKind kind;
        if (editFieldIdentifier.length == 0 || ui.controlKind(editField, kind) == UiStatus.success)
        {
            return;
        }
        editField = ui.findControl(editFieldIdentifier);
        size_t length = fieldText(editFieldIdentifier).length;
        cast(void) ui.setTextSelection(editField, min(editAnchor, length), min(editCaret, length));
    }

    /// What Run starts from the page shown. `wholeProject` passes over the editor's selection.
    private RunTarget currentRunTarget(bool wholeProject = false)
    {
        RunTarget target;
        if (wholeProject)
        {
            return target;
        }
        if (shownPage == modelerPageIdentifier)
        {
            size_t domain = compositionDomain(composition, selectedNode);
            if (domain != size_t.max)
            {
                const node = &composition.nodes[domain];
                target.domain = node.domainIdentifier;
                target.label = "domain " ~ node.name;
                foreach (index, other; composition.nodes)
                {
                    if (index != domain && other.kind == CompositionNodeKind.domain && other.name == node.name)
                    {
                        target.label = "domain " ~ node.name ~ " (" ~ node.domainIdentifier ~ ")";
                        break;
                    }
                }
            }
        }
        else if (shownPage == designerPageIdentifier && uiDocument !is null)
        {
            string file = relativeInterfacePath(uiDocument.path);
            string resource = interfaceResource(interfaceSourceRoot(), file, target.problem);
            target.screen = resource.length != 0 ? resource["content://@ui:".length .. $] : file;
            target.label = "screen " ~ target.screen;
            if (resource.length != 0 && isChecked(headlessIdentifier))
            {
                target.problem = "Turn off Headless to playtest an interface.";
            }
        }
        return target;
    }

    /// Names what Run starts from this page in the Build menu and the run bar.
    private void showRunTarget()
    {
        string project = projects.openProjectPath();
        RunTarget target = currentRunTarget();
        string text = "Open a project to run it.";
        if (project.length != 0)
        {
            text = "Run starts the whole project.";
            if (target.problem.length != 0)
            {
                text = "Run cannot start from " ~ target.label ~ ": " ~ target.problem;
            }
            else if (target.isSelection())
            {
                string[] skipped = startupSkippedByRun(project, target.domain, target.screen);
                text = "Run starts from " ~ target.label ~ (skipped.length != 0 ?
                    " and skips: " ~ skipped.join(", ") ~ "." : ", not the whole project.");
            }
        }
        setField(runTargetIdentifier, text);
        cast(void) ui.setVisible(ui.findControl(runProjectIdentifier), target.isSelection());
        if (shownRunMenu != target.label)
        {
            shownRunMenu = target.label;
            cast(void) ui.setDropdownItems(ui.findControl(buildMenuIdentifier),
                buildMenuItems(target.label, target.isSelection()));
        }
    }

    /// Reports a Build menu command on the Projects page and in the run bar of every other page.
    private void showRunResult(string text)
    {
        hasRunResult = text.length != 0;
        setField(runResultIdentifier, text);
        showRunResultBar();
        if (hasRunResult)
        {
            showStatus(text);
        }
    }

    /// The Projects page has its own status and output.
    private void showRunResultBar()
    {
        cast(void) ui.setVisible(ui.findControl(runLastIdentifier),
            hasRunResult && shownPage != projectsPageIdentifier);
    }

    private void setCommandsEnabled(bool enabled)
    {
        cast(void) ui.setEnabled(ui.findControl(buildMenuIdentifier), enabled);
        cast(void) ui.setEnabled(ui.findControl(runProjectIdentifier), enabled);
    }

    void startDesignerCommand(DesignerCommand command, bool thenRun = false, bool wholeProject = false,
        bool withOverlay = false, bool group = false)
    {
        if (runner.isRunning())
        {
            return;
        }
        string projectPath = projects.openProjectPath();
        if (projectPath.length == 0)
        {
            showRunResult("Open a project first.");
            return;
        }
        if (!isProjectDirectory(projectPath))
        {
            showRunResult("The open project is missing: " ~ projectPath);
            return;
        }
        if (command == DesignerCommand.run || command == DesignerCommand.build)
        {
            string[] problems = physicsProblems(readProjectComposition(projectPath));
            if (problems.length != 0)
            {
                showRunResult(commandName(command) ~ " not started: " ~ problems[0]);
                foreach (problem; problems)
                {
                    log ~= "physics: " ~ problem ~ "\n";
                }
                cast(void) ui.setText(ui.findControl(logIdentifier), log);
                return;
            }
        }
        // Capture both the project and the target before an asynchronous build. The user can
        // continue navigating while it runs. Only the development run receives the selection.
        string error;
        activeTarget = command == DesignerCommand.run || thenRun ? currentRunTarget(wholeProject) : RunTarget.init;
        runProject = projectPath;
        runOverlay = withOverlay;
        multiplayer = group;
        if (activeTarget.problem.length != 0)
        {
            showRunResult("Run from " ~ activeTarget.label ~ " not started: " ~ activeTarget.problem);
            return;
        }
        runAfterBuild = thenRun && command == DesignerCommand.build;
        activeCommand = command;
        if (!launchCommand(command, false, error))
        {
            runAfterBuild = false;
            showRunResult(resultName(command) ~ " not started: " ~ error);
        }
    }

    void appendOutput(const(char)[] text)
    {
        bool changed;
        text = player.receive(text, changed);
        if (changed)
        {
            showLiveRun();
        }
        if (text.length == 0)
        {
            return;
        }
        log ~= text;
        UiControlHandle logField = ui.findControl(logIdentifier);
        cast(void) ui.setText(logField, log);
        cast(void) ui.setTextSelection(logField, log.length, log.length);
    }

    void buildFinished(int status)
    {
        player.reset();
        showLiveRun();
        // The script build can create or change the artifacts a script can be attached to.
        refreshScriptAttachments();
        if (status == 0 && runAfterBuild)
        {
            runAfterBuild = false;
            string error;
            if (launchCommand(DesignerCommand.run, true, error, true))
            {
                return;
            }
            setCommandsEnabled(true);
            showRunResult(resultName(DesignerCommand.run) ~ " not started: " ~ error);
            return;
        }
        string unstarted = runAfterBuild ? (activeTarget.isSelection() ? " The run from " : " The ") ~ activeTarget.label ~ " was not started." : "";
        runAfterBuild = false;
        setCommandsEnabled(true);
        showRunTarget();
        string name = resultName(activeCommand);
        if (status == 0)
        {
            if (activeCommand == DesignerCommand.build)
            {
                showRunResult("Bundle built.");
            }
            else if (activeCommand == DesignerCommand.package_)
            {
                showPackages();
            }
            else if (activeCommand == DesignerCommand.clean)
            {
                showRunResult("Clean finished.");
            }
            else
            {
                showRunResult(name ~ " finished.");
            }
        }
        else if (status < 0)
        {
            showRunResult(name ~ " stopped by signal " ~ (-status).to!string ~ "." ~ unstarted);
        }
        else
        {
            showRunResult(name ~ " failed with exit status " ~ status.to!string ~ "." ~ unstarted);
        }
    }

    /// Names a command in a message, with the domain or screen of a run that starts one.
    private string resultName(DesignerCommand command)
    {
        return commandName(command) ~ (command == DesignerCommand.run && activeTarget.isSelection() ?
            " from " ~ activeTarget.label : "");
    }

    private bool inspecting;
    private UiRowList liveInstances, liveValues;
    private LinkedKey[ulong] liveKeys;
    private ulong[LinkedKey] liveIds;
    /// The value being edited and the instance it was chosen on.
    private LinkedKey editedInstance;
    private string editedComponent, editedProperty, shownEditMessage;

    private void showInspection()
    {
        const run = player.run();
        if (!run.connected && inspecting)
            inspecting = false;
        cast(void) ui.setVisible(ui.findControl(runInspect ~ "panel"), inspecting);
        if (!inspecting && liveInstances.shown.length == 0 && liveValues.shown.length == 0)
            return;
        UiRow[] rows;
        ulong identify(LinkedKey key)
        {
            if (auto known = key in liveIds)
                return *known;
            // Domains and instances get ids of their own, which stay while the run lasts.
            const ulong id = (1UL << 40) + liveIds.length + 1;
            liveIds[key] = id;
            liveKeys[id] = key;
            return id;
        }
        foreach (domain; run.domains)
        {
            const ulong parent = identify(LinkedKey(domain.domain));
            rows ~= UiRow(parent, 0, domain.text, UiCollectionItemFlag.branch);
            foreach (instance; domain.instances)
                rows ~= UiRow(identify(instance.key), parent, instance.text);
        }
        liveInstances.ui = liveValues.ui = ui;
        liveInstances.control = ui.findControl(runInspect ~ "instances");
        liveValues.control = ui.findControl(runInspect ~ "values");
        liveInstances.show(rows);
        rows = null;
        foreach (value; run.inspection.values)
            rows ~= UiRow(value.id, value.parent, value.text, value.branch ? UiCollectionItemFlag.branch : 0);
        liveValues.show(rows);
        if (!run.connected)
        {
            liveIds = null;
            liveKeys = null;
        }
        void line(string identifier, string text)
        {
            setField(runInspect ~ identifier, text);
            cast(void) ui.setVisible(ui.findControl(runInspect ~ identifier), text.length != 0);
        }
        line("more", run.moreInstances == 0 ? null : run.moreInstances.to!string ~
            " more. Type in the filter to find them.");
        line("clock", run.inspection.clock.length != 0 ? run.inspection.clock : "Select a domain or an instance.");
        line("title", run.inspection.title);

        if (run.inspection.key != editedInstance)
            editedProperty = null;
        const value = editedValue();
        cast(void) ui.setVisible(ui.findControl(runInspect ~ "edit"), value.property.length != 0);
        foreach (identifier; ["value", "apply"])
            cast(void) ui.setVisible(ui.findControl(runInspect ~ identifier), value.editable);
        setField(runInspect ~ "property", value.title);
        line("hint", value.hint);
        const bool own = value.property.length != 0 && run.inspection.editedComponent == value.component &&
            run.inspection.editedProperty == value.property;
        const string message = own ? run.inspection.editMessage : null;
        // The field takes the value the instance really holds.
        if (message != shownEditMessage && own && run.inspection.editApplied)
            setField(runInspect ~ "value", value.input);
        shownEditMessage = message;
        line("result", message);
    }

    private LinkedValue editedValue()
    {
        if (editedProperty.length != 0)
            foreach (value; player.run().inspection.values)
                if (value.component == editedComponent && value.property == editedProperty)
                    return value;
        return LinkedValue.init;
    }

    private bool handleInspectionEvent(const ref UiEvent event)
    {
        if (!event.controlIdentifier.startsWith(runInspect))
            return false;
        const string name = event.controlIdentifier[runInspect.length .. $];
        if (event.kind == UiEventKind.activated && name == "toggle")
        {
            inspecting = !inspecting;
            cast(void) player.inspect(inspecting, fieldText(runInspect ~ "filter").strip());
            showInspection();
        }
        else if (event.kind == UiEventKind.activated && (name == "apply" || name == "value"))
        {
            if (editedValue().editable)
                cast(void) player.edit(editedInstance, editedComponent, editedProperty,
                    fieldText(runInspect ~ "value"));
        }
        else if (event.kind == UiEventKind.textChanged && name == "filter" && inspecting)
            cast(void) player.inspect(true, event.text.strip());
        else if (event.kind == UiEventKind.collectionSelectionChanged || event.kind == UiEventKind.collectionActivated)
        {
            if (name == "instances")
            {
                if (auto key = event.itemId in liveKeys)
                    cast(void) player.select(*key);
            }
            else if (name == "values")
                foreach (value; player.run().inspection.values)
                    if (value.id == event.itemId && (value.component != editedComponent || value.property != editedProperty))
                    {
                        editedInstance = player.run().inspection.key;
                        editedComponent = value.component;
                        editedProperty = value.property;
                        setField(runInspect ~ "value", value.input);
                        showInspection();
                    }
        }
        return true;
    }

    private bool profileVisible;
    private string[] profileLines;

    private void showLinkedProfile()
    {
        const run = player.run();
        if (!run.connected) profileVisible = false;
        cast(void) ui.setEnabled(ui.findControl(runProfile ~ "toggle"), run.breakdown.length != 0);
        bool visible = profileVisible && run.breakdown.length != 0;
        cast(void) ui.setVisible(ui.findControl(runProfile ~ "panel"), visible);
        if (!visible) return;
        cast(void) ui.setEnabled(ui.findControl(runProfile ~ "previous"), run.selected > 0);
        cast(void) ui.setEnabled(ui.findControl(runProfile ~ "next"), run.selected + 1 < run.frames);
        string[] lines = ["Frame " ~ run.frame.to!string] ~ run.breakdown.dup;
        if (profileLines == lines) return;
        auto list = ui.findControl(runProfile ~ "rows");
        foreach_reverse (i; lines.length .. profileLines.length)
            cast(void) ui.removeCollectionItem(list, i + 1);
        foreach (i, line; lines)
        {
            UiCollectionItem item;
            item.id = i + 1;
            item.text = line;
            if (i >= profileLines.length) cast(void) ui.insertCollectionItem(list, item);
            else if (line != profileLines[i]) cast(void) ui.updateCollectionItem(list, item);
        }
        profileLines = lines;
    }

    /// Shows the state of a run with the Designer overlay, or hides its controls when none is connected.
    private void showLiveRun()
    {
        const run = player.run();
        showLinkedProfile();
        showInspection();
        cast(void) ui.setVisible(ui.findControl(runLiveIdentifier), run.connected);
        showBreakpoints();
        if (!run.connected)
        {
            return;
        }
        string text = "Running";
        if (run.stopped)
        {
            text = "Stopped at " ~ scriptName(run.resource) ~ ":" ~ run.line.to!string;
        }
        else if (run.paused)
        {
            text = run.steps == 0 ? "Paused" : "Paused, " ~ run.steps.to!string ~
                (run.steps == 1 ? " step taken" : " steps taken");
        }
        if (run.capturing)
        {
            text ~= ". Capturing, " ~ run.frames.to!string ~ " frames";
        }
        if (run.notice.length != 0)
        {
            text ~= ". " ~ run.notice;
        }
        setField(runStateIdentifier, text);
        foreach (identifier; [runContinueIdentifier, runStepIntoIdentifier, runStepOverIdentifier])
        {
            cast(void) ui.setVisible(ui.findControl(identifier), run.stopped);
        }
        setField(runPauseIdentifier, run.paused || run.stopped ? "Resume" : "Pause");
        cast(void) ui.setEnabled(ui.findControl(runStepIdentifier), run.paused && !run.stopped);
        setField(runCaptureIdentifier, run.capturing ? "Stop capture" : "Start capture");
    }

    /// Carries out a control of the connected run.
    private bool handleLiveRunAction(string identifier)
    {
        const run = player.run();
        switch (identifier)
        {
            case runPauseIdentifier:
                return player.send(run.paused || run.stopped ? "resume" : "pause");
            case runStepIdentifier:
                return player.send("step");
            case runContinueIdentifier:
                return player.send("continue");
            case runStepIntoIdentifier:
                return player.send("stepInto");
            case runStepOverIdentifier:
                return player.send("stepOver");
            case runProfile ~ "toggle":
                profileVisible = !profileVisible;
                showLinkedProfile();
                return true;
            case runProfile ~ "previous": return player.send("framePrevious");
            case runProfile ~ "next": return player.send("frameNext");
            case runProfile ~ "latest": return player.send("frameLatest");
            case runProfile ~ "export": return player.send("captureExport");
            case runCaptureIdentifier:
                return player.send(run.capturing ? "captureStop" : "captureStart");
            case runStopIdentifier:
                return player.send("stop");
            case scriptBreakpointIdentifier:
                toggleBreakpoint();
                return true;
            default:
                return false;
        }
    }

    /// The name that breakpoints of the open script have, or null when it cannot have any.
    private string breakpointResource()
    {
        string project = projects.openProjectPath();
        if (player.run().connected ? project != runProject : project != breakpointProject)
        {
            if (player.run().connected)
            {
                // The running game belongs to another project.
                return null;
            }
            player.forgetBreakpoints();
        }
        breakpointProject = project;
        ScriptSyntax language;
        return hasOpenScript && !scriptReadOnly && languageForPath(openScript.path, language) &&
            language.id == "javascript" ? scriptResource(openScriptRelative()) : null;
    }

    private void toggleBreakpoint()
    {
        string resource = breakpointResource();
        if (resource.length == 0)
        {
            return;
        }
        string text = fieldText(scriptEditorIdentifier);
        int line = 1;
        foreach (character; text[0 .. min(editorCaret, text.length)])
        {
            line += character == '\n';
        }
        player.toggleBreakpoint(resource, line);
        showBreakpoints();
    }

    /// Lists the breakpoints of the script in the editor.
    private void showBreakpoints()
    {
        string resource = breakpointResource();
        cast(void) ui.setEnabled(ui.findControl(scriptBreakpointIdentifier), resource.length != 0);
        string text;
        if (resource.length != 0)
        {
            int[] lines = player.breakpointLines(resource);
            if (auto reason = resource in player.run().unsupported)
            {
                text = *reason;
            }
            else if (lines.length != 0)
            {
                text = (lines.length == 1 ? "Breakpoint on line " : "Breakpoints on lines ") ~
                    lines.map!(line => line.to!string).join(", ") ~ (player.run().connected ? "."
                        : ". Choose Build > Run with Designer Overlay to stop there.");
            }
        }
        setField(scriptBreakpointsIdentifier, text);
        cast(void) ui.setVisible(ui.findControl(scriptBreakpointsIdentifier), text.length != 0);
    }

    private bool launchCommand(DesignerCommand command, bool continueLog, out string error,
        bool scriptsBuilt = false)
    {
        string projectPath = projects.openProjectPath();
        DesignerCommandRequest request;
        request.command = command;
        request.projectPath = projectPath;
        if (command == DesignerCommand.run)
        {
            if (projectPath != runProject)
            {
                error = "The open project changed during the build.";
                return false;
            }
            request.runDomain = activeTarget.domain;
            request.runInterface = activeTarget.screen;
            request.designerOverlay = runOverlay;
        }
        request.outputPath = fieldText(outputFieldIdentifier);
        request.headless = isChecked(headlessIdentifier);
        request.forceRecook = isChecked(forceRecookIdentifier);
        request.devTrust = scriptsNeedDevTrust(scriptPolicy);
        request.noScripts = scriptsDisabled(scriptPolicy);
        request.noScriptBuild = scriptsBuilt;
        request.allowMods = scriptPolicy.allowedMods;
        request.denyMods = scriptPolicy.deniedMods;
        if (command == DesignerCommand.package_)
        {
            request.preset = packaging.selectedPreset;
            request.allPresets = exportingAll;
            if (exportingAll || request.preset.length)
            {
                request.headless = false;
                request.forceRecook = false;
            }
            request.packageFormats = requestedPackages;
            request.packageOutputPath = packageOutput;
            request.toolDirectories = packagingTools();
            request.packageWithoutBuild = !exportingAll && !request.preset.length && !packaging.settings.rebuild;
        }
        string[] arguments;
        if (!designerCommandArguments(cliExecutable, request, arguments, error))
            return false;
        if (multiplayer && command == DesignerCommand.run)
            arguments ~= "--designer-multiplayer";
        if (!runner.start(arguments, error))
        {
            return false;
        }
        activeCommand = command;
        string target = request.runDomain.length ? " --domain " ~ request.runDomain :
            request.runInterface.length ? " --interface " ~ request.runInterface : "";
        if (request.designerOverlay)
        {
            target ~= " --designer-overlay";
        }
        string line = "$ bluelavacli " ~ commandVerb(command) ~ " " ~ projectPath ~ target ~ "\n";
        if (continueLog && log.length != 0)
        {
            log ~= "\n" ~ line;
        }
        else
        {
            log = line;
            if (command != DesignerCommand.clean)
            {
                foreach (problem; readProjectComposition(projectPath).problems)
                {
                    log ~= "warning: " ~ problem ~ "\n";
                }
            }
        }
        cast(void) ui.setText(ui.findControl(logIdentifier), log);
        setCommandsEnabled(false);
        if (multiplayer && command == DesignerCommand.run)
            cast(void) ui.setEnabled(ui.findControl(buildMenuIdentifier), true);
        string from = activeTarget.isSelection() ? " from " ~ activeTarget.label : "";
        string text = commandProgress(command) ~ " " ~ (command == DesignerCommand.run && from.length == 0 ?
            "project " : "") ~ projectName(projectPath);
        if (command == DesignerCommand.run)
        {
            text ~= from;
        }
        else if (runAfterBuild)
        {
            text ~= ", then running" ~ (from.length != 0 ? from : " the project");
        }
        showRunResult(text ~ "...");
        return true;
    }

    private string refresh()
    {
        string error;
        ProjectRecord[] records = projects.listProjects(error);
        recordsByPath = null;
        foreach (ProjectRecord record; records)
        {
            recordsByPath[record.path] = record;
        }
        UiControlHandle list = ui.findControl(projectListIdentifier);
        foreach (id; listedIds)
        {
            cast(void) ui.removeCollectionItem(list, id);
        }
        listedIds = null;
        foreach (ProjectRecord record; records)
        {
            ulong id = idsByPath.get(record.path, 0);
            if (id == 0)
            {
                id = nextItemId++;
                idsByPath[record.path] = id;
            }
            pathsById[id] = record.path;
            UiCollectionItem item;
            item.id = id;
            item.text = projectLabel(record);
            cast(void) ui.insertCollectionItem(list, item);
            listedIds ~= id;
        }
        showOpenProject();
        showProjectsDirectory();
        refreshScripts();
        refreshComposition();
        refreshInterfaces();
        refreshInput();
        if (shownPage == flowPageIdentifier)
        {
            flowPanel.refresh(projects.openProjectPath());
        }
        updateProjectActions();
        return error;
    }

    private void showOpenProject()
    {
        string path = projects.openProjectPath();
        string text = noOpenProject;
        if (path.length != 0)
        {
            string name = projectName(path);
            string identifier = name;
            if (auto record = path in recordsByPath)
            {
                identifier = record.identifier;
            }
            text = "Open Project: " ~ name;
            if (identifier.length != 0 && identifier != name)
            {
                text ~= " (" ~ identifier ~ ")";
            }
            text ~= " - " ~ path;
        }
        setField(openProjectIdentifier, text);
        if (!projectViewReady || projectViewPath != path)
        {
            projectViewReady = true;
            projectViewPath = path is null ? "" : path;
            if (!runner.isRunning())
            {
                showRunResult(null);
            }
            scriptPolicy = path.length == 0 ? ProjectScriptPolicy.init : readScriptPolicy(path);
            if (path.length != 0)
            {
                projects.loadUserScriptTrust(path, scriptPolicy);
            }
            showProjectDetails(path);
            showScriptPolicyControls();
        }
    }

    private void showProjectsDirectory()
    {
        string root = projects.projectsDirectory();
        string text = root.length == 0 ? "Projects directory: not set" : "Projects directory: " ~ root;
        setField(projectsDirectoryIdentifier, text);
        setField(settingsDirectoryIdentifier, text);
    }

    private void runCommand(ProjectCommand command)
    {
        final switch (command)
        {
            case ProjectCommand.createProject:
                beginCreate();
                return;
            case ProjectCommand.addProject:
                openSelector("Add project", UiFileSelectorMode.directory, null, null, &addProject);
                return;
            case ProjectCommand.importProject:
                beginImport();
                return;
            case ProjectCommand.cloneProject:
                beginClone();
                return;
            case ProjectCommand.exportProject:
                beginExport();
                return;
            case ProjectCommand.moveProject:
                beginMove();
                return;
            case ProjectCommand.deleteProject:
                beginDelete();
                return;
            case ProjectCommand.removeProject:
                removeSelected();
                return;
            case ProjectCommand.chooseDirectory:
                beginDirectory();
                return;
        }
    }

    private void acceptDialog(string identifier)
    {
        switch (identifier)
        {
            case newDialogIdentifier:
                confirmCreate();
                return;
            case importDialogIdentifier:
                confirmImport();
                return;
            case cloneDialogIdentifier:
                confirmClone();
                return;
            case exportDialogIdentifier:
                confirmExport();
                return;
            case moveDialogIdentifier:
                confirmMove();
                return;
            case deleteDialogIdentifier:
                confirmDelete();
                return;
            case directoryDialogIdentifier:
                confirmDirectory();
                return;
            case spriteDialog:
                spriteAction("save");
                return;
            case mixerDialog:
                saveMix();
                return;
            case tileMapDialog:
                applyTileSettings();
                return;
            case attachDialog:
                confirmAttachment();
                return;
            case modelerAddDialogIdentifier:
                confirmAddEntity();
                return;
            case buttonStyleDialog:
                applyButtonStyle();
                return;
            case motionDialog:
                applyMotion();
                return;
            case layoutDialog:
                applyLayout();
                return;
            case typographyDialog:
                applyTypography();
                return;
            case soundDialog:
                confirmSound();
                return;
            case languageDialog:
                cast(void) saveLanguage();
                return;
            case designerNewDialogIdentifier:
                confirmNewInterface();
                return;
            case designerRenameDialogIdentifier:
                confirmRenameInterface();
                return;
            case designerDeleteDialogIdentifier:
                confirmDeleteInterface();
                return;
            case scriptNewDialogIdentifier:
                confirmNewScript();
                return;
            case packageDialogIdentifier:
                confirmPackage();
                return;
            case packageDoneDialogIdentifier:
                openPackageFolder();
                return;
            default:
                return;
        }
    }

    private string[] packagingTools()
    {
        string[] directories;
        foreach (directory; projects.packagingToolDirectories().split(pathSeparator))
        {
            if (directory.strip.length != 0)
            {
                directories ~= directory.strip;
            }
        }
        return directories;
    }

    private void beginPackage()
    {
        string path = projects.openProjectPath();
        if (path.length == 0)
        {
            showStatus("Open a project first.");
            return;
        }
        if (buildInProgress())
        {
            return;
        }
        string error;
        if (!loadPackageProject(path, packaging, error))
        {
            showStatus("The project cannot be packaged: " ~ error);
            return;
        }
        defaultPackaging = packaging.settings;
        exportingAll = false;
        refreshPresets();
        openDialog(packageDialogIdentifier);
    }

    private void refreshPresets()
    {
        presetNames = [""] ~ packaging.presets.keys.sort.array;
        UiDropdownItem[] items;
        ulong selected = 1;
        foreach (i, name; presetNames)
        {
            items ~= UiDropdownItem(i + 1, 0, i + 1, i ? name : "Default");
            if (name == packaging.selectedPreset) selected = i + 1;
        }
        auto picker = ui.findControl(presetControl);
        cast(void) ui.setDropdownItems(picker, items);
        cast(void) ui.selectDropdownItem(picker, selected);
        selectPreset(presetNames[cast(size_t) selected - 1]);
    }

    private void selectPreset(string name)
    {
        packaging.selectedPreset = name;
        packaging.settings = name.length ? packaging.presets[name] : defaultPackaging;
        packaging.settings.fields = packaging.settings.fields.dup;
        setField(presetControl ~ ".name", name);
        setField(presetControl ~ ".include", packaging.settings.includePackages.join(", "));
        setField(presetControl ~ ".exclude", packaging.settings.excludePackages.join(", "));
        setChecked(presetControl ~ ".headless", packaging.settings.headless);
        setChecked(presetControl ~ ".force", packaging.settings.force);
        setChecked(presetControl ~ ".readme", packaging.settings.includeReadme);
        foreach (suffix; [".rename", ".delete", ".save", ".headless", ".force", ".readme"])
            cast(void) ui.setEnabled(ui.findControl(presetControl ~ suffix), name.length != 0);
        cast(void) ui.setEnabled(ui.findControl(presetControl ~ ".all"), packaging.presets.length != 0);
        cast(void) ui.setVisible(ui.findControl(presetControl ~ ".filters"), name.length != 0);
        cast(void) ui.setVisible(ui.findControl(packageRebuildIdentifier), name.length == 0);
        if (packageFieldValue(packaging, "upgradeCode").length == 0)
        {
            packaging.settings.fields["upgradeCode"] = randomUUID().toString().toUpper;
        }
        foreach (ref field; packageFields)
        {
            setField(packageFieldControl(field.key), packageFieldValue(packaging, field.key));
        }
        foreach (ref format; packageFormats)
        {
            setChecked(packageFormatControl(format.identifier),
                packaging.settings.formats.canFind(format.identifier) &&
                packageFormatUnavailable(format.format, packagingTools()).length == 0);
        }
        cast(void) ui.selectDropdownItem(ui.findControl(packagePlatformIdentifier),
            hostPackagePlatform() == PackagePlatform.windows ? packageWindowsItem : packageLinuxItem);
        setField(packageVersionIdentifier, packaging.versionText);
        setChecked(packageRebuildIdentifier, packaging.settings.rebuild);
        setField(packageOutputIdentifier, packaging.settings.outputDirectory);
        setField(packageErrorIdentifier, "");
        showPackageChoices();
    }

    private PackagePlatform packagePlatform()
    {
        UiDropdownChoice choice;
        cast(void) ui.dropdownSelection(ui.findControl(packagePlatformIdentifier), choice);
        return choice.itemId == packageWindowsItem ? PackagePlatform.windows : PackagePlatform.linux;
    }

    /// Lists the chosen platform's formats, explains the ones this computer cannot make, and shows
    /// only the fields that the checked formats need.
    private void showPackageChoices()
    {
        PackagePlatform platform = packagePlatform();
        PackageFormat[] chosen;
        foreach (ref format; packageFormats)
        {
            string control = packageFormatControl(format.identifier);
            string reason = packageFormatUnavailable(format.format, packagingTools());
            cast(void) ui.setVisible(ui.findControl(control ~ ".row"), format.platform == platform);
            cast(void) ui.setEnabled(ui.findControl(control), reason.length == 0);
            setField(control ~ ".hint", reason);
            if (format.platform == platform && reason.length == 0 && isChecked(control))
            {
                chosen ~= format.format;
            }
        }
        foreach (ref field; packageFields)
        {
            cast(void) ui.setVisible(ui.findControl(packageFieldControl(field.key) ~ ".row"),
                chosen.canFind!(format => field.formats.canFind(format)));
        }
        cast(void) ui.setVisible(ui.findControl(packageFieldsIdentifier), chosen.length != 0);
    }

    private PackagingSettings editedPreset()
    {
        PackagingSettings settings;
        foreach (ref format; packageFormats)
        {
            auto id = format.identifier;
            bool available = !packageFormatUnavailable(format.format, packagingTools()).length;
            if (available ? isChecked(packageFormatControl(id)) : packaging.settings.formats.canFind(id))
                settings.formats ~= id;
        }
        foreach (ref field; packageFields)
            settings.fields[field.key] = fieldText(packageFieldControl(field.key)).strip;
        settings.outputDirectory = fieldText(packageOutputIdentifier).strip;
        settings.headless = isChecked(presetControl ~ ".headless");
        settings.force = isChecked(presetControl ~ ".force");
        settings.includeReadme = isChecked(presetControl ~ ".readme");
        foreach (value; fieldText(presetControl ~ ".include").split(","))
            if (value.strip.length) settings.includePackages ~= value.strip;
        foreach (value; fieldText(presetControl ~ ".exclude").split(","))
            if (value.strip.length) settings.excludePackages ~= value.strip;
        return settings;
    }

    private void storePresets(PackageProject next)
    {
        string error;
        next.settings = defaultPackaging;
        if (!writePackagingSettings(projects.openProjectPath(), packageConfiguration(next), error))
        {
            failDialog(packageErrorIdentifier, error);
            return;
        }
        packaging = next;
        refreshPresets();
    }

    private void presetAction(string action)
    {
        if (buildInProgress()) return;
        auto next = packaging;
        next.presets = packaging.presets.dup;
        auto old = packaging.selectedPreset;
        auto name = fieldText(presetControl ~ ".name").strip;
        if (action == "all")
        {
            exportingAll = true;
            closeDialog(packageDialogIdentifier);
            startDesignerCommand(DesignerCommand.package_);
            return;
        }
        if (action == "delete")
        {
            if (!old.length) return;
            next.presets.remove(old);
            next.selectedPreset = null;
        }
        else if (action == "save")
        {
            if (!old.length) return;
            next.presets[old] = editedPreset();
        }
        else if (action == "new" || action == "copy" || action == "rename")
        {
            if (!validPresetName(name) || name in next.presets)
            {
                failDialog(packageErrorIdentifier, "Enter a unique name using letters, numbers, spaces, - or _.");
                return;
            }
            if (action == "rename")
            {
                if (!old.length) return;
                next.presets.remove(old);
            }
            auto settings = action == "new" ? PackagingSettings.init : editedPreset();
            if (action == "new" || !old.length)
            {
                settings.headless = isChecked(headlessIdentifier);
                settings.force = isChecked(forceRecookIdentifier);
                settings.includeReadme = readIncludeReadme(projects.openProjectPath());
            }
            next.presets[name] = settings;
            next.selectedPreset = name;
        }
        else return;
        storePresets(next);
    }

    private void confirmPackage()
    {
        if (buildInProgress())
        {
            return;
        }
        PackageFormat[] chosen;
        string[] names;
        string[] saved;
        foreach (ref format; packageFormats)
        {
            // A choice this computer cannot make stays saved for the one that can.
            if (packageFormatUnavailable(format.format, packagingTools()).length != 0)
            {
                if (packaging.settings.formats.canFind(format.identifier))
                {
                    saved ~= format.identifier;
                }
            }
            else if (format.platform == packagePlatform() && isChecked(packageFormatControl(format.identifier)))
            {
                chosen ~= format.format;
                names ~= format.identifier;
                saved ~= format.identifier;
            }
        }
        if (chosen.length == 0)
        {
            failDialog(packageErrorIdentifier, "Choose at least one package format.");
            return;
        }
        PackageProject next = packaging;
        next.settings.formats = saved;
        next.settings.rebuild = isChecked(packageRebuildIdentifier);
        next.settings.outputDirectory = fieldText(packageOutputIdentifier).strip;
        next.settings.fields = null;
        foreach (ref field; packageFields)
        {
            next.settings.fields[field.key] = fieldText(packageFieldControl(field.key)).strip;
        }
        next.versionText = fieldText(packageVersionIdentifier).strip;
        foreach (format; chosen)
        {
            string problem = packageProblem(format, next);
            if (problem.length != 0)
            {
                failDialog(packageErrorIdentifier, problem);
                return;
            }
        }
        string bundle = fieldText(outputFieldIdentifier).strip;
        if (bundle.length != 0)
        {
            next.bundleDirectory = buildNormalizedPath(absolutePath(bundle));
        }
        if (!next.settings.rebuild && !exists(buildPath(next.bundleDirectory, packageExecutable(next))))
        {
            failDialog(packageErrorIdentifier, "The game has not been built yet. Turn on Rebuild before packaging.");
            return;
        }
        string error;
        string path = projects.openProjectPath();
        if (next.versionText != packaging.versionText)
        {
            ProjectDetails details = readProjectDetails(path);
            details.versionName = packageVersion(PackageFormat.tarGz, next.versionText);
            if (!writeProjectDetails(path, details, error))
            {
                failDialog(packageErrorIdentifier, error);
                return;
            }
            next.versionText = details.versionName;
            setField(projectVersionIdentifier, details.versionName);
        }
        if (next.selectedPreset.length)
        {
            next.settings = editedPreset();
            next.presets = packaging.presets.dup;
            next.presets[next.selectedPreset] = next.settings;
        }
        auto savedProject = next;
        if (next.selectedPreset.length) savedProject.settings = defaultPackaging;
        if (!writePackagingSettings(path, packageConfiguration(savedProject), error))
        {
            failDialog(packageErrorIdentifier, error);
            return;
        }
        packaging = next;
        requestedPackages = names;
        string destination = next.settings.outputDirectory;
        if (!destination.length)
            destination = next.selectedPreset.length ? buildPath(defaultPackageDirectory, next.selectedPreset)
                : defaultPackageDirectory;
        packageOutput = resolveProjectPath(path, destination);
        closeDialog(packageDialogIdentifier);
        startDesignerCommand(DesignerCommand.package_);
    }

    private void showPackages()
    {
        if (exportingAll)
        {
            showRunResult("Packaged all compatible presets. See output for file paths.");
            return;
        }
        string[] files;
        foreach (ref format; packageFormats)
        {
            if (requestedPackages.canFind(format.identifier))
            {
                files ~= packageFileName(format.format, packaging);
            }
        }
        showRunResult("Packaged " ~ files.join(", ") ~ ".");
        setField(packageDoneMessageIdentifier, files.join(", ") ~ " saved in " ~ packageOutput ~ ".");
        openDialog(packageDoneDialogIdentifier);
    }

    private void openPackageFolder()
    {
        string error;
        if (folderOpener !is null && !folderOpener(packageOutput, error))
        {
            showStatus(error);
        }
    }

    private void openPath(string path, string action = null)
    {
        string error;
        if (!projects.open(path, error))
        {
            if (action.length)
            {
                cast(void) refresh();
                error = action ~ " " ~ baseName(path) ~ " but could not open it. " ~ error;
            }
            showStatus(error);
            return;
        }
        cast(void) refresh();
        showStatus(withWarning(action.length ? action ~ " " ~ baseName(path) ~ " and opened it."
            : "Opened " ~ nameOf(path) ~ "."));
    }

    private void finishNewOrAdd(string path, string action)
    {
        if (projects.openProjectOnNewAdd())
        {
            openPath(path, action);
            return;
        }
        cast(void) refresh();
        showStatus(withWarning(action ~ " " ~ baseName(path) ~ "."));
    }

    private void beginCreate()
    {
        setField(newNameIdentifier, "");
        setField(newDirectoryIdentifier, "");
        setField(newLocationIdentifier, projects.projectsDirectory());
        setField(newErrorIdentifier, "");
        openDialog(newDialogIdentifier);
    }

    private void confirmCreate()
    {
        string created;
        string error;
        if (!projects.createProject(fieldText(newNameIdentifier), fieldText(newDirectoryIdentifier),
            fieldText(newLocationIdentifier), created, error))
        {
            failDialog(newErrorIdentifier, error);
            return;
        }
        closeDialog(newDialogIdentifier);
        finishNewOrAdd(created, "Created");
    }

    private void addProject(string path)
    {
        string error;
        if (!projects.addProject(path, error))
        {
            showStatus(error);
            return;
        }
        finishNewOrAdd(path, "Added");
    }

    private void beginImport()
    {
        setField(importSourceIdentifier, "");
        setField(importDirectoryIdentifier, "");
        setField(importErrorIdentifier, "");
        openDialog(importDialogIdentifier);
    }

    private void confirmImport()
    {
        string imported;
        string error;
        if (!projects.importProject(fieldText(importSourceIdentifier), fieldText(importDirectoryIdentifier),
            true, imported, error))
        {
            failDialog(importErrorIdentifier, error);
            return;
        }
        closeDialog(importDialogIdentifier);
        cast(void) refresh();
        showStatus(withWarning("Imported " ~ baseName(imported) ~ "."));
    }

    private void beginClone()
    {
        if (!captureSelection())
        {
            return;
        }
        setField(cloneMessageIdentifier, "Starts a new project with the artwork, audio, fonts and video of " ~
            pendingName ~ ".");
        setField(cloneNameIdentifier, pendingName ~ " clone");
        setField(cloneDirectoryIdentifier, "");
        setField(cloneLocationIdentifier, projects.projectsDirectory());
        setField(cloneErrorIdentifier, "");
        openDialog(cloneDialogIdentifier);
    }

    private void confirmClone()
    {
        string cloned;
        size_t copied;
        string error;
        if (!projects.cloneProject(pendingPath, fieldText(cloneNameIdentifier), fieldText(cloneDirectoryIdentifier),
            fieldText(cloneLocationIdentifier), cloned, copied, error))
        {
            failDialog(cloneErrorIdentifier, error);
            return;
        }
        closeDialog(cloneDialogIdentifier);
        cast(void) refresh();
        showStatus(withWarning("Cloned " ~ pendingName ~ " to " ~ baseName(cloned) ~ " with " ~ copied.to!string ~
            (copied == 1 ? " file." : " files.")));
    }

    private void beginExport()
    {
        if (!captureSelection())
        {
            return;
        }
        setField(exportDestinationIdentifier, "");
        setField(exportErrorIdentifier, "");
        openDialog(exportDialogIdentifier);
    }

    private void confirmExport()
    {
        string exported;
        string error;
        if (!projects.exportProject(pendingPath, fieldText(exportDestinationIdentifier), exported, error))
        {
            failDialog(exportErrorIdentifier, error);
            return;
        }
        closeDialog(exportDialogIdentifier);
        cast(void) refresh();
        showStatus("Exported " ~ pendingName ~ " to " ~ exported ~ ".");
    }

    private void beginMove()
    {
        if (buildInProgress() || !captureSelection())
        {
            return;
        }
        setField(moveDestinationIdentifier, "");
        setField(moveErrorIdentifier, "");
        openDialog(moveDialogIdentifier);
    }

    private void confirmMove()
    {
        if (buildInProgress())
        {
            return;
        }
        string moved;
        string error;
        if (!projects.moveProject(pendingPath, fieldText(moveDestinationIdentifier), moved, error))
        {
            failDialog(moveErrorIdentifier, error);
            return;
        }
        closeDialog(moveDialogIdentifier);
        cast(void) refresh();
        showStatus(withWarning("Moved " ~ pendingName ~ " to " ~ moved ~ "."));
    }

    private void beginDelete()
    {
        if (buildInProgress() || !captureSelection())
        {
            return;
        }
        setField(deleteMessageIdentifier, "Delete " ~ pendingName ~ " and its files at " ~ pendingPath ~ "?");
        setField(deleteErrorIdentifier, "");
        openDialog(deleteDialogIdentifier);
    }

    private void confirmDelete()
    {
        if (buildInProgress())
        {
            return;
        }
        string error;
        if (!projects.deleteProject(pendingPath, error))
        {
            failDialog(deleteErrorIdentifier, error);
            return;
        }
        closeDialog(deleteDialogIdentifier);
        cast(void) refresh();
        showStatus(withWarning("Deleted " ~ pendingName ~ "."));
    }

    private void removeSelected()
    {
        if (!captureSelection())
        {
            return;
        }
        string error;
        if (!projects.removeFromList(pendingPath, error))
        {
            showStatus(error);
            return;
        }
        cast(void) refresh();
        showStatus(withWarning("Removed " ~ pendingName ~ " from the list."));
    }

    private void beginDirectory()
    {
        setField(directoryPathIdentifier, projects.projectsDirectory());
        setField(directoryErrorIdentifier, "");
        openDialog(directoryDialogIdentifier);
    }

    private void confirmDirectory()
    {
        string error;
        if (!projects.setProjectsDirectory(fieldText(directoryPathIdentifier), error))
        {
            failDialog(directoryErrorIdentifier, error);
            return;
        }
        closeDialog(directoryDialogIdentifier);
        cast(void) refresh();
        string root = projects.projectsDirectory();
        string message = root.length == 0 ? "Cleared the projects directory." : "Projects directory is " ~ root ~ ".";
        showStatus(withWarning(message));
    }

    private bool captureSelection()
    {
        pendingPath = selectedPath();
        if (pendingPath.length == 0)
        {
            showStatus("Select a project in the list.");
            return false;
        }
        pendingName = nameOf(pendingPath);
        return true;
    }

    private bool buildInProgress()
    {
        if (!runner.isRunning())
        {
            return false;
        }
        showStatus("Wait for the build to finish.");
        return true;
    }

    private string nameOf(string path)
    {
        if (auto record = path in recordsByPath)
        {
            return record.displayName;
        }
        return baseName(path);
    }

    private void updateProjectActions()
    {
        bool hasSelection = selectedPath().length != 0;
        foreach (identifier; [cloneButtonIdentifier, exportButtonIdentifier, moveButtonIdentifier,
            removeButtonIdentifier, deleteButtonIdentifier])
        {
            cast(void) ui.setEnabled(ui.findControl(identifier), hasSelection);
        }
        cast(void) ui.setDropdownItems(ui.findControl(projectMenuIdentifier), projectMenuItems(hasSelection));
    }

    private string selectedPath()
    {
        ulong[] selected = ui.collectionSelectedItems(ui.findControl(projectListIdentifier));
        if (selected.length == 0)
        {
            return null;
        }
        return pathsById.get(selected[0], null);
    }

    private void failDialog(string errorIdentifier, string error)
    {
        setField(errorIdentifier, error);
        showStatus(error);
    }

    private string withWarning(string message)
    {
        if (projects.settingsWarning().length == 0)
        {
            return message;
        }
        return message ~ " " ~ projects.settingsWarning();
    }

    private void openDialog(string identifier)
    {
        cast(void) ui.openModal(ui.findControl(identifier));
    }

    private void closeDialog(string identifier)
    {
        cast(void) ui.closeModal(ui.findControl(identifier));
    }

    private void showStatus(string text)
    {
        cast(void) ui.setText(ui.findControl(statusIdentifier), text);
        if (shownPage == inputPageIdentifier)
        {
            setField(inputStatusIdentifier, text);
        }
        if (shownPage == flowPageIdentifier)
        {
            setField(flowStatusIdentifier, text);
        }
        if (shownPage == scriptPageIdentifier)
        {
            setField(scriptStatusIdentifier, text);
        }
    }

    private void setField(string identifier, string text)
    {
        cast(void) ui.setText(ui.findControl(identifier), text is null ? "" : text);
    }

    private string fieldText(string identifier)
    {
        string text;
        if (ui.text(ui.findControl(identifier), text) != UiStatus.success || text is null)
        {
            return "";
        }
        return text;
    }

    private bool isChecked(string identifier)
    {
        double value;
        return ui.value(ui.findControl(identifier), value) == UiStatus.success && value == 1;
    }

    private string projectLabel(const ProjectRecord record)
    {
        string text = record.displayName;
        if (record.identifier.length != 0 && record.identifier != record.displayName)
        {
            text ~= " (" ~ record.identifier ~ ")";
        }
        if (record.missing)
        {
            text ~= " (missing)";
        }
        if (record.open)
        {
            text ~= " (open)";
        }
        return text ~ " - " ~ record.path;
    }

    private bool handlePageAction(string identifier)
    {
        if (identifier == assetFind || identifier == assetMove || identifier == assetDelete)
        {
            string file = fieldText(assetQuery).strip;
            if (file !in resources.owners)
            {
                setField(assetReport, "Select an assigned resource in the Property Inspector.");
                pendingAsset = AssetPlan.init;
                return true;
            }
            pendingAsset = previewAsset(interfaceSourceRoot(), file,
                identifier == assetMove ? fieldText(assetDestination).strip : "", identifier == assetDelete);
            setField(assetReport, pendingAsset.report ~ "\nOwners  " ~ resources.affected(file));
            return true;
        }
        if (identifier == assetApply || identifier == assetUndo || identifier == assetRedo)
        {
            changeAsset(identifier);
            return true;
        }
        if (handleLiveRunAction(identifier))
        {
            return true;
        }
        if (identifier == runProjectIdentifier)
        {
            startDesignerCommand(DesignerCommand.run, false, true);
            return true;
        }
        if (identifier == runDetailsIdentifier)
        {
            openModule(moduleProjectsIdentifier);
            return true;
        }
        if (identifier == scriptEmbeddedAllowIdentifier)
        {
            changeEmbeddedOrigin(fieldText(scriptEmbeddedOriginIdentifier), true);
            return true;
        }
        if (identifier == scriptEmbeddedDenyIdentifier)
        {
            changeEmbeddedOrigin(fieldText(scriptEmbeddedOriginIdentifier), false);
            return true;
        }
        if (identifier == scriptEmbeddedClearIdentifier)
        {
            scriptPolicy.embedded.allowedOrigins = null;
            scriptPolicy.embedded.deniedOrigins = null;
            storeScriptPolicy();
            return true;
        }
        if (handleBrowserAction(identifier))
        {
            return true;
        }
        if (showModule(identifier))
        {
            return true;
        }
        return false;
    }

    private void installModuleBar()
    {
        if (!moduleGroup.isValid())
        {
            UiSelectionGroupDescription group;
            group.identifier = moduleGroupIdentifier;
            group.policy = UiSelectionPolicy.optional;
            UiFailure failure;
            if (ui.createSelectionGroup(group, moduleGroup, failure) != UiStatus.success)
            {
                moduleGroup = UiSelectionGroupHandle.init;
            }
            else
            {
                foreach (identifier; [moduleProjectsIdentifier, moduleDesignerIdentifier,
                    moduleModelerIdentifier, moduleScriptIdentifier, moduleInputIdentifier])
                {
                    cast(void) ui.addToSelectionGroup(moduleGroup, ui.findControl(identifier));
                }
            }
        }
        if (moduleGroup.isValid())
        {
            cast(void) ui.selectInGroup(moduleGroup, ui.findControl(moduleProjectsIdentifier));
        }
        showPage(projectsPageIdentifier);
    }

    private bool showModule(string identifier)
    {
        if (identifier == resourceNext)
        {
            findResourceOwner();
            return true;
        }
        if (identifier == resourceInspect || identifier == resourceScreen)
        {
            ulong chosen = layoutChoice(resourceList);
            if (!chosen || chosen > assigned.length) return true;
            string path = assigned[chosen - 1].path;
            if (identifier == resourceScreen)
            {
                if (!path.startsWith("ui/"))
                {
                    foreach (item; assigned)
                        if (item.path.startsWith("ui/") && assigned[chosen-1].property.startsWith(item.path))
                            path = item.path;
                }
                if (!path.startsWith("ui/"))
                {
                    showStatus("Select a screen or one of its resources.");
                    return true;
                }
                cast(void) showModule(moduleDesignerIdentifier);
                foreach (i, file; uiFiles)
                    if (file == path || file == path[3 .. $]) { openInterfaceFile(i); break; }
                return true;
            }
            setField(assetQuery, path);
            setField(assetDestination, "");
            openDialog(assetsPageIdentifier);
            if (assetPast.length && assetPast[$-1].root != interfaceSourceRoot() ||
                assetFuture.length && assetFuture[$-1].root != interfaceSourceRoot())
            {
                assetPast = null;
                assetFuture = null;
            }
            return handlePageAction(assetFind);
        }
        if (identifier == moduleProjectsIdentifier)
        {
            showPage(projectsPageIdentifier);
            return true;
        }
        if (identifier == moduleDesignerIdentifier)
        {
            showPage(designerPageIdentifier);
            return true;
        }
        if (identifier == moduleModelerIdentifier)
        {
            if (shownPage != modelerPageIdentifier)
            {
                if (shownPage == designerPageIdentifier) commitInterfaceFields();
                refreshComposition();
            }
            showPage(modelerPageIdentifier);
            return true;
        }
        if (identifier == moduleScriptIdentifier)
        {
            showPage(flowPageIdentifier);
            flowPanel.refresh(projects.openProjectPath());
            return true;
        }
        if (identifier == moduleInputIdentifier)
        {
            refreshInput();
            setField(inputStatusIdentifier, "");
            showPage(inputPageIdentifier);
            return true;
        }
        return false;
    }

    private void saveSplitterPosition(const UiEvent event)
    {
        foreach (spec; designerSplitters)
        {
            if (spec.splitterIdentifier == event.controlIdentifier)
            {
                double size = spec.vertical
                    ? (spec.anchorSecond ? event.secondBounds.height : event.firstBounds.height)
                    : (spec.anchorSecond ? event.secondBounds.width : event.firstBounds.width);
                projects.setSplitterSize(spec.splitterIdentifier, size);
                return;
            }
        }
    }

    private void showPage(string page)
    {
        if (shownPage == inputPageIdentifier && page != inputPageIdentifier && inputListening)
        {
            cancelInputListen(null);
        }
        if (shownPage != page)
        {
            editFieldFocused = false;
            editFieldIdentifier = null;
            editField = UiControlHandle.init;
        }
        shownPage = page;
        scope (exit)
        {
            updateCanvasInputContext();
            updateViewportVisibility();
        }
        foreach (identifier; [projectsPageIdentifier, designerPageIdentifier, modelerPageIdentifier,
            flowPageIdentifier, scriptPageIdentifier, inputPageIdentifier, settingsPageIdentifier])
        {
            cast(void) ui.setVisible(ui.findControl(identifier), identifier == page);
        }
        showRunTarget();
        showRunResultBar();
    }

    private void updateCanvasInputContext()
    {
        if (editInput is null)
        {
            return;
        }
        if (shownPage == scriptPageIdentifier)
        {
            cast(void) editInput.activateContext(scriptContextIdentifier);
        }
        else
        {
            cast(void) editInput.deactivateContext(scriptContextIdentifier);
        }
        if (shownPage == designerPageIdentifier)
        {
            cast(void) editInput.activateContext(canvasContextIdentifier);
        }
        else
        {
            cast(void) editInput.deactivateContext(canvasContextIdentifier);
        }
    }

    private bool designerModalOpen()
    {
        if (selector.isValid())
        {
            return true;
        }
        foreach (identifier; [aboutDialogIdentifier, designerNewDialogIdentifier, designerRenameDialogIdentifier,
            designerDeleteDialogIdentifier, soundDialog, motionDialog, layoutDialog, buttonStyleDialog,
            typographyDialog, languageDialog, attachDialog, assetsPageIdentifier])
        {
            if (ui.isModalOpen(ui.findControl(identifier)))
            {
                return true;
            }
        }
        return false;
    }

    /// Ctrl+Z undoes the latest edit of the page shown, and Ctrl+Y or Ctrl+Shift+Z redoes it. On the
    /// UI Designer page, Delete, Ctrl+D, Alt+Up and Alt+Down edit the selected control. In a text
    /// field the keys stay the field's own. On the Script page, Ctrl+Space inserts the first suggestion,
    /// F12 goes to the definition of the name at the caret, and Ctrl+Shift+F finds it in the project.
    void attachEditKeys(InputCapability input)
    {
        if (input is null)
        {
            return;
        }
        InputFailure failure;
        InputContextDefinition context;
        context.identifier = editContextIdentifier;
        context.displayName = "Designer editing";
        context.priority = 250;
        context.consumesMatchedInputs = true;
        context.activeByDefault = true;
        context.globalContext = true;
        InputStatus status = input.registerContext(context, failure);
        if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
        {
            return;
        }
        foreach (identifier, name; [undoAction: "Undo", redoAction: "Redo", copyAction: "Copy", pasteAction: "Paste"])
        {
            InputActionDefinition action;
            action.identifier = identifier;
            action.displayName = name;
            action.contextIdentifier = editContextIdentifier;
            action.globalAction = true;
            action.consumeInput = true;
            action.allowDuringTextInput = identifier == undoAction || identifier == redoAction;
            status = input.registerAction(action, failure);
            if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
            {
                return;
            }
        }
        struct Key
        {
            string identifier;
            string context;
            string action;
            string control;
            uint required;
            uint forbidden;
        }
        enum uint control = InputModifier.control, shift = InputModifier.shift, alt = InputModifier.alt;
        foreach (key; [
            Key("designer.edit.copy.ctrl-c", editContextIdentifier, copyAction, "key.c", control, shift | alt),
            Key("designer.edit.paste.ctrl-v", editContextIdentifier, pasteAction, "key.v", control, shift | alt),
            Key("designer.edit.undo.ctrl-z", editContextIdentifier, undoAction, "key.z", control, shift),
            Key("designer.edit.redo.ctrl-y", editContextIdentifier, redoAction, "key.y", control, shift),
            Key("designer.edit.redo.ctrl-shift-z", editContextIdentifier, redoAction, "key.z", control | shift, 0),
        ])
        {
            InputBindingDefinition binding;
            binding.identifier = key.identifier;
            binding.action = key.action;
            binding.context = key.context;
            binding.primary.deviceClass = InputDeviceClassification.keyboard;
            binding.primary.controlKind = InputControlKind.key;
            binding.primary.control = key.control;
            binding.requiredModifiers = key.required;
            binding.forbiddenModifiers = key.forbidden;
            status = input.registerBinding(binding, failure);
            if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
            {
                return;
            }
        }
        cast(void) input.activateContext(editContextIdentifier);
        InputContextDefinition canvasContext;
        canvasContext.identifier = canvasContextIdentifier;
        canvasContext.displayName = "UI Designer canvas";
        canvasContext.priority = 240;
        canvasContext.consumesMatchedInputs = true;
        canvasContext.activeByDefault = false;
        canvasContext.globalContext = true;
        status = input.registerContext(canvasContext, failure);
        if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
        {
            return;
        }
        foreach (identifier, name; [
            canvasClearAction: "Clear control selection",
            canvasDeleteAction: "Delete control",
            canvasDuplicateAction: "Duplicate control",
            canvasMoveUpAction: "Move control up",
            canvasMoveDownAction: "Move control down",
        ])
        {
            InputActionDefinition action;
            action.identifier = identifier;
            action.displayName = name;
            action.contextIdentifier = canvasContextIdentifier;
            action.globalAction = true;
            action.consumeInput = true;
            action.allowDuringTextInput = false;
            status = input.registerAction(action, failure);
            if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
            {
                return;
            }
        }
        foreach (key; [
            Key("designer.canvas.clear.escape", canvasContextIdentifier, canvasClearAction, "key.escape",
                InputModifier.none, shift | control | alt),
            Key("designer.canvas.delete.key", canvasContextIdentifier, canvasDeleteAction, "key.delete",
                InputModifier.none, shift | control | alt),
            Key("designer.canvas.duplicate.ctrl-d", canvasContextIdentifier, canvasDuplicateAction, "key.d",
                control, shift | alt),
            Key("designer.canvas.move-up.alt-up", canvasContextIdentifier, canvasMoveUpAction, "key.up",
                alt, shift | control),
            Key("designer.canvas.move-down.alt-down", canvasContextIdentifier, canvasMoveDownAction, "key.down",
                alt, shift | control),
        ])
        {
            InputBindingDefinition binding;
            binding.identifier = key.identifier;
            binding.action = key.action;
            binding.context = key.context;
            binding.primary.deviceClass = InputDeviceClassification.keyboard;
            binding.primary.controlKind = InputControlKind.key;
            binding.primary.control = key.control;
            binding.requiredModifiers = key.required;
            binding.forbiddenModifiers = key.forbidden;
            status = input.registerBinding(binding, failure);
            if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
            {
                return;
            }
        }
        InputContextDefinition scriptContext;
        scriptContext.identifier = scriptContextIdentifier;
        scriptContext.displayName = "Script Editor";
        scriptContext.priority = 240;
        scriptContext.consumesMatchedInputs = true;
        scriptContext.activeByDefault = false;
        scriptContext.globalContext = true;
        status = input.registerContext(scriptContext, failure);
        if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
        {
            return;
        }
        foreach (identifier, name; [
            scriptCompleteAction: "Insert the first suggestion",
            scriptDefinitionAction: "Go to definition",
            scriptUsesAction: "Find in project",
        ])
        {
            InputActionDefinition action;
            action.identifier = identifier;
            action.displayName = name;
            action.contextIdentifier = scriptContextIdentifier;
            action.globalAction = true;
            action.consumeInput = true;
            // The caret is in the editor when these keys are pressed.
            action.allowDuringTextInput = true;
            status = input.registerAction(action, failure);
            if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
            {
                return;
            }
        }
        foreach (key; [
            Key("designer.script.complete.ctrl-space", scriptContextIdentifier, scriptCompleteAction, "key.space",
                control, shift | alt),
            Key("designer.script.definition.f12", scriptContextIdentifier, scriptDefinitionAction, "key.f12",
                0, shift | control | alt),
            Key("designer.script.uses.ctrl-shift-f", scriptContextIdentifier, scriptUsesAction, "key.f",
                control | shift, alt),
        ])
        {
            InputBindingDefinition binding;
            binding.identifier = key.identifier;
            binding.action = key.action;
            binding.context = key.context;
            binding.primary.deviceClass = InputDeviceClassification.keyboard;
            binding.primary.controlKind = InputControlKind.key;
            binding.primary.control = key.control;
            binding.requiredModifiers = key.required;
            binding.forbiddenModifiers = key.forbidden;
            status = input.registerBinding(binding, failure);
            if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
            {
                return;
            }
        }
        editInput = input;
        updateCanvasInputContext();
        input.addListener(this);
    }

    void detachEditKeys()
    {
        if (editInput !is null)
        {
            cast(void) editInput.deactivateContext(canvasContextIdentifier);
            cast(void) editInput.deactivateContext(scriptContextIdentifier);
            editInput.removeListener(this);
        }
        editInput = null;
    }

    void onInputAction(const InputActionState state)
    {
        if (state.phase != InputActionPhase.pressed || previewOpen)
        {
            return;
        }
        if (state.action == copyAction || state.action == pasteAction)
        {
            if (!editingText(ui) && !editFieldFocused && !openModals.length &&
                (shownPage == designerPageIdentifier || shownPage == modelerPageIdentifier))
                hierarchyEdit(state.action == copyAction ? UiTextEdit.copy : UiTextEdit.paste);
            return;
        }
        if (state.action == undoAction || state.action == redoAction)
        {
            if (openModals.length || (shownPage == scriptPageIdentifier
                ? !editFieldFocused || !scriptHistoryFocused() : editFieldFocused || editingText(ui)))
                return;
        }
        if (state.action == undoAction)
        {
            undo();
            return;
        }
        if (state.action == redoAction)
        {
            redo();
            return;
        }
        if (shownPage == designerPageIdentifier && (editFieldFocused || editingText(ui))) return;
        if (shownPage == scriptPageIdentifier && !designerModalOpen())
        {
            switch (state.action)
            {
                case scriptCompleteAction: insertSuggestion(0); return;
                case scriptDefinitionAction: goToDefinition(nameAtCaret()); return;
                case scriptUsesAction: findUses(); return;
                default: return;
            }
        }
        if (shownPage != designerPageIdentifier || uiDocument is null || designerModalOpen())
        {
            return;
        }
        switch (state.action)
        {
            case canvasClearAction:
                if (canvas is null || !canvas.cancelDrag())
                {
                    canvasSelected(size_t.max);
                }
                return;
            case canvasDeleteAction: interfaceCommand(CanvasCommand.deleteSelection); return;
            case canvasDuplicateAction: interfaceCommand(CanvasCommand.duplicateSelection); return;
            case canvasMoveUpAction: interfaceCommand(CanvasCommand.moveUp); return;
            case canvasMoveDownAction: interfaceCommand(CanvasCommand.moveDown); return;
            default: return;
        }
    }

    void onInputDevice(const InputDeviceEvent)
    {
    }

    private bool handleBrowserAction(string identifier)
    {
        if (identifier == newBrowseIdentifier)
        {
            openBrowser(newLocationIdentifier, UiFileSelectorMode.directory, "Select Folder", null);
            return true;
        }
        if (identifier == cloneBrowseIdentifier)
        {
            openBrowser(cloneLocationIdentifier, UiFileSelectorMode.directory, "Select Folder", null);
            return true;
        }
        if (identifier == importBrowseIdentifier)
        {
            openBrowser(importSourceIdentifier, UiFileSelectorMode.directory, "Import", null);
            return true;
        }
        if (identifier == exportBrowseIdentifier)
        {
            openBrowser(exportDestinationIdentifier, UiFileSelectorMode.directory, "Select Folder", null);
            return true;
        }
        if (identifier == moveBrowseIdentifier)
        {
            openBrowser(moveDestinationIdentifier, UiFileSelectorMode.directory, "Select Folder", null);
            return true;
        }
        if (identifier == directoryBrowseIdentifier)
        {
            openBrowser(directoryPathIdentifier, UiFileSelectorMode.directory, "Select Folder", null);
            return true;
        }
        if (identifier == outputBrowseIdentifier)
        {
            openBrowser(outputFieldIdentifier, UiFileSelectorMode.directory, "Select Folder", null);
            return true;
        }
        if (identifier.startsWith(presetControl ~ "."))
        {
            presetAction(identifier[presetControl.length + 1 .. $]);
            return true;
        }
        if (identifier == packageBrowseIdentifier)
        {
            openBrowser(packageOutputIdentifier, UiFileSelectorMode.directory, "Select Folder", null);
            return true;
        }
        if (identifier == packageFieldControl("assets") ~ ".browse")
        {
            openBrowser(packageFieldControl("assets"), UiFileSelectorMode.file, "Select Logo", iconExtensions);
            return true;
        }
        if (identifier == projectIconBrowseIdentifier)
        {
            openBrowser(projectIconIdentifier, UiFileSelectorMode.file, "Select Icon", iconExtensions);
            return true;
        }
        return false;
    }

    private void openBrowser(string target, UiFileSelectorMode mode, string title,
        const(string)[] extensions, string startDirectory = null)
    {
        string start = startDirectory.length && exists(startDirectory) ? startDirectory : fieldText(target);
        openSelector(title, mode, start, extensions, (string path) => applySelection(target, path));
    }

    private void openSelector(string title, UiFileSelectorMode mode, string start,
        const(string)[] extensions, void delegate(string) selected)
    {
        if (selector.isValid())
            return;
        UiControlDescription dialog;
        dialog.kind = UiControlKind.modal;
        dialog.identifier = browseDialogIdentifier;
        dialog.modal.title = title;
        dialog.modal.fileSelector = UiFileSelector(mode,
            selectorStart(start, projects.projectsDirectory()), extensions.idup);

        UiFailure failure;
        if (ui.createControl(UiControlHandle.init, dialog, selector, failure) != UiStatus.success)
        {
            showStatus(failure.describe());
            return;
        }
        onSelection = selected;
        auto status = ui.openModal(selector);
        if (status != UiStatus.success)
        {
            finishSelection(null);
            showStatus("Unable to open the filesystem selector (" ~ status.to!string ~ ").");
        }
    }

    private void finishSelection(string path)
    {
        auto selected = onSelection;
        onSelection = null;
        auto handle = selector;
        selector = UiControlHandle.init;
        ui.destroyControl(handle);
        if (path.length != 0)
            selected(path);
    }

    private void applySelection(string target, string path)
    {
        if (target == projectIconIdentifier)
        {
            string error;
            string uri = importProjectIcon(composition, path, error);
            if (uri.length == 0)
            {
                showStatus(error);
                return;
            }
            setField(target, uri);
            saveProjectDetails();
            return;
        }
        setField(target, path);
    }

    private void changeEmbeddedOrigin(string name, bool allow)
    {
        string entry = name.strip;
        if (entry.length == 0)
        {
            showStatus("Enter a document origin before changing its access.");
            return;
        }
        removeName(scriptPolicy.embedded.allowedOrigins, entry);
        removeName(scriptPolicy.embedded.deniedOrigins, entry);
        if (allow)
        {
            scriptPolicy.embedded.allowedOrigins ~= entry;
        }
        else
        {
            scriptPolicy.embedded.deniedOrigins ~= entry;
        }
        storeScriptPolicy();
    }

    private void refreshScripts()
    {
        string projectPath = projects.openProjectPath();
        UiControlHandle list = ui.findControl(scriptListIdentifier);
        foreach (id; scriptListIds)
        {
            cast(void) ui.removeCollectionItem(list, id);
        }
        scriptListIds = null;
        scriptsById = null;
        if (projectPath.length != 0)
        {
            foreach (FoundScript script; findProjectScripts(projectPath))
            {
                ulong id = nextScriptId++;
                scriptsById[id] = script;
                UiCollectionItem item;
                item.id = id;
                item.text = script.label;
                cast(void) ui.insertCollectionItem(list, item);
                scriptListIds ~= id;
            }
        }
        cast(void) ui.setEnabled(ui.findControl(scriptNewIdentifier), projectPath.length != 0);
        cast(void) ui.setEnabled(ui.findControl(scriptBuildCreateIdentifier),
            projectPath.length != 0 && projectBuildScript(projectPath).length == 0);
        if (hasOpenScript && !exists(openScript.path))
        {
            hasOpenScript = false;
            scriptDocuments.remove(openScript.path);
            scriptDocument = null;
            scriptReadOnly = true;
            openScript = FoundScript.init;
            cast(void) ui.setEnabled(ui.findControl(scriptSaveIdentifier), false);
            setField(scriptRegistrationIdentifier, "");
        }
        indexScripts();
        foreach (identifier; [scriptSearchIdentifier, scriptSearchRunIdentifier])
        {
            cast(void) ui.setEnabled(ui.findControl(identifier), projectPath.length != 0);
        }
        if (projectPath != searchedProject)
        {
            searchedProject = projectPath;
            showMatches(null, null);
        }
        refreshScriptHandlers();
        refreshScriptAttachments();
        showTrustPolicy();
    }

    /// Shows the open project in the Domain Modeler: its manifest, the domains it starts, the
    /// prefabs placed in each domain, and their entities with components and scripts. The live
    /// viewport shows the domain of the selection, or the domain with the most entities.
    private void refreshComposition()
    {
        reloadComposition(null, null, CompositionNodeKind.manifest);
    }

    /// Reads the project's composition again and selects the row of `kind` with `prefabPath` and
    /// `localId`. Without them the selection stays, or moves to what is nearest when its row is gone.
    private void reloadComposition(string prefabPath, string localId, CompositionNodeKind kind,
        size_t componentIndex = size_t.max)
    {
        if (timelineOpen)
            resetTimeline(true);
        string projectPath = projects.openProjectPath();
        composition = projectPath.length == 0 ? ProjectComposition.init : readProjectComposition(projectPath, true);
        resources = EntityResources.scan(composition.sourceRoot);
        HierarchyRow[] before = hierarchyRows;
        updateHierarchy();
        string status = "Open a project to model its domains.";
        if (projectPath.length != 0)
        {
            status = viewport is null
                ? "The live viewport needs the Sulfur graphics and scene presentation providers."
                : "Loading the domain…";
            foreach (problem; composition.problems)
            {
                status ~= "\n" ~ problem;
            }
        }
        setField(modelerViewportIdentifier, status);

        size_t target = prefabPath.length == 0 ? remainingRow(before, selectedNode) :
            requestedRow(before, prefabPath, localId, kind, componentIndex);
        size_t[] rows;
        if (target != size_t.max && selectedNode < before.length &&
            hierarchyRows[target].key == before[selectedNode].key && selectedEntities.length > 1)
        {
            foreach (row; selectedEntities)
            {
                size_t kept = row < before.length ? hierarchyRow(before[row].key) : size_t.max;
                if (kept != size_t.max)
                {
                    rows ~= kept;
                }
            }
        }
        size_t domain = target == size_t.max ? size_t.max : compositionDomain(composition, target);
        if (domain == size_t.max)
        {
            domain = busiestDomain();
        }
        if (viewport !is null)
        {
            if (pressingViewport && !viewportStale)
            {
                pressedRows = before;
                viewportStale = true;
            }
            if (!pressingViewport || domain == size_t.max || viewportDomain() != domain)
            {
                loadViewport(domain);
            }
        }
        selectedNode = size_t.max;
        selectNode(target, false, rows);
    }

    /// Shows the domain in row `domain` in the viewport, or nothing.
    private void loadViewport(size_t domain)
    {
        viewportStale = false;
        pressedRows = null;
        if (domain == size_t.max)
        {
            viewport.unload();
        }
        else
        {
            viewport.load(composition, domain);
        }
    }

    /// The row of the composition for row `row` of the viewport, or size_t.max when it is gone.
    private size_t rowFromViewport(size_t row)
    {
        if (!viewportStale)
        {
            return row;
        }
        return row < pressedRows.length ? hierarchyRow(pressedRows[row].key) : size_t.max;
    }

    /// The row of the domain that the viewport shows, or size_t.max.
    private size_t viewportDomain()
    {
        return viewport is null ? size_t.max : rowFromViewport(viewport.loadedDomain());
    }

    /// Brings the hierarchy to the rows of the composition: removes, renames, adds and moves only the
    /// items that differ.
    private void updateHierarchy()
    {
        UiControlHandle hierarchy = ui.findControl(modelerHierarchyIdentifier);
        HierarchyRow[string] shown;
        foreach (row; hierarchyRows)
        {
            shown[row.key] = row;
        }
        HierarchyRow[] next;
        bool[string] used;
        foreach (node; composition.nodes)
        {
            HierarchyRow row = {parent: node.parent, text: compositionLabel(node), kind: node.kind};
            string name;
            final switch (node.kind)
            {
                case CompositionNodeKind.manifest: name = composition.manifestPath; break;
                case CompositionNodeKind.domain: name = node.domainIdentifier; break;
                case CompositionNodeKind.prefab: name = node.prefabIdentifier; break;
                case CompositionNodeKind.entity: name = node.localId; break;
                case CompositionNodeKind.component: case CompositionNodeKind.script: name = node.name; break;
            }
            string key = (node.parent == size_t.max ? "" : next[node.parent].key) ~ "\n" ~ node.kind.to!string ~
                " " ~ name;
            row.key = key;
            for (size_t copy = 2; row.key in used; ++copy)
            {
                row.key = key ~ "\t" ~ copy.to!string;
            }
            used[row.key] = true;
            if (auto old = row.key in shown)
            {
                row.id = old.id;
            }
            else
            {
                row.id = nextHierarchyId++;
            }
            next ~= row;
        }
        ulong[][ulong] children;
        foreach_reverse (row; hierarchyRows)
        {
            if (row.key !in used)
            {
                cast(void) ui.removeCollectionItem(hierarchy, row.id);
            }
        }
        foreach (row; hierarchyRows)
        {
            if (row.key in used)
            {
                children[row.parent == size_t.max ? 0 : hierarchyRows[row.parent].id] ~= row.id;
            }
        }
        ulong[][ulong] wanted;
        foreach (row; next)
        {
            UiCollectionItem item;
            item.id = row.id;
            item.parentId = row.parent == size_t.max ? 0 : next[row.parent].id;
            item.text = row.text;
            wanted[item.parentId] ~= item.id;
            auto old = row.key in shown;
            if (old is null)
            {
                cast(void) ui.insertCollectionItem(hierarchy, item);
                children[item.parentId] ~= item.id;
            }
            else if (old.text != row.text)
            {
                cast(void) ui.updateCollectionItem(hierarchy, item);
            }
        }
        foreach (parent, ids; wanted)
        {
            if (children[parent] != ids)
            {
                foreach (id; ids)
                {
                    cast(void) ui.moveCollectionItem(hierarchy, id, parent, 0);
                }
            }
        }
        hierarchyRows = next;
    }

    private size_t hierarchyRow(string key)
    {
        return hierarchyRows.countUntil!(row => row.key == key);
    }

    private size_t hierarchyRow(ulong id)
    {
        return hierarchyRows.countUntil!(row => row.id == id);
    }

    /// The row that stands for row `row` of `before`: the same object, else for an entity the one next
    /// to it in its prefab, else the closest parent that is left. Another project starts at its manifest.
    private size_t remainingRow(const HierarchyRow[] before, size_t row)
    {
        if (row >= before.length)
        {
            bool sameProject = before.length != 0 && hierarchyRow(before[0].key) != size_t.max;
            return sameProject || hierarchyRows.length == 0 ? size_t.max : 0;
        }
        for (; row != size_t.max; row = before[row].parent)
        {
            size_t found = hierarchyRow(before[row].key);
            if (found != size_t.max)
            {
                return found;
            }
            if (before[row].kind != CompositionNodeKind.entity)
            {
                continue;
            }
            size_t previous = size_t.max;
            foreach (index, other; before)
            {
                if (other.parent != before[row].parent || other.kind != CompositionNodeKind.entity)
                {
                    continue;
                }
                size_t neighbor = hierarchyRow(other.key);
                if (neighbor != size_t.max && index > row)
                {
                    return neighbor;
                }
                if (neighbor != size_t.max)
                {
                    previous = neighbor;
                }
            }
            if (previous != size_t.max)
            {
                return previous;
            }
        }
        return hierarchyRows.length == 0 ? size_t.max : 0;
    }

    /// The row of an object an edit names. A prefab can be placed several times: a placement that is new
    /// comes first, then the one that held the selection, then one in the same domain.
    private size_t requestedRow(const HierarchyRow[] before, string prefabPath, string localId,
        CompositionNodeKind kind, size_t componentIndex)
    {
        string placement, domain;
        for (size_t row = selectedNode; row < before.length; row = before[row].parent)
        {
            if (before[row].kind == CompositionNodeKind.prefab)
            {
                placement = before[row].key;
            }
            else if (before[row].kind == CompositionNodeKind.domain)
            {
                domain = before[row].key;
            }
        }
        size_t best = size_t.max;
        int bestRank = -1;
        foreach (index, node; composition.nodes)
        {
            if (node.kind != kind || node.prefabPath != prefabPath || node.localId != localId ||
                (kind == CompositionNodeKind.component && componentIndex != size_t.max &&
                    node.componentIndex != componentIndex))
            {
                continue;
            }
            int rank;
            for (size_t row = index; row != size_t.max; row = hierarchyRows[row].parent)
            {
                string key = hierarchyRows[row].key;
                if (hierarchyRows[row].kind == CompositionNodeKind.prefab)
                {
                    rank += !before.canFind!(other => other.key == key) ? 4 : key == placement ? 2 : 0;
                }
                else if (hierarchyRows[row].kind == CompositionNodeKind.domain)
                {
                    rank += key == domain;
                }
            }
            if (rank > bestRank)
            {
                best = index;
                bestRank = rank;
            }
        }
        return best == size_t.max ? remainingRow(before, selectedNode) : best;
    }

    /// Selects row `row` in the tree and shows it with the least scrolling. The entity of a component
    /// stays in view too.
    private void revealRow(size_t row)
    {
        auto tree = ui.findControl(modelerHierarchyIdentifier);
        for (size_t parent = hierarchyRows[row].parent; parent != size_t.max; parent = hierarchyRows[parent].parent)
        {
            cast(void) ui.expandCollectionItem(tree, hierarchyRows[parent].id, true);
        }
        cast(void) ui.selectCollectionItem(tree, hierarchyRows[row].id, true);
        if (hierarchyRows[row].kind == CompositionNodeKind.component ||
            hierarchyRows[row].kind == CompositionNodeKind.script)
        {
            cast(void) ui.scrollCollectionToItem(tree, hierarchyRows[hierarchyRows[row].parent].id);
        }
    }

    /// Expanding or collapsing a row keeps the selection. A row that hides the selection by collapsing
    /// takes it over, and so does any row while nothing is selected.
    private void hierarchyRowToggled(ulong itemId, bool expanded)
    {
        size_t toggled = hierarchyRow(itemId);
        if (toggled == size_t.max)
        {
            return;
        }
        bool hidesSelection;
        if (!expanded)
        {
            foreach (chosen; selectedEntities ~ selectedNode)
            {
                for (size_t row = chosen; row < hierarchyRows.length && !hidesSelection; row = hierarchyRows[row].parent)
                {
                    hidesSelection = hierarchyRows[row].parent == toggled;
                }
            }
        }
        if (selectedNode >= composition.nodes.length || hidesSelection)
        {
            selectNode(toggled, false);
        }
    }

    /// The domain row with the most entities, which the viewport shows when nothing in a domain is selected.
    private size_t busiestDomain()
    {
        size_t best = size_t.max;
        size_t bestCount;
        foreach (index, node; composition.nodes)
        {
            if (node.kind != CompositionNodeKind.domain)
            {
                continue;
            }
            size_t count;
            foreach (other; composition.nodes)
            {
                count += other.kind == CompositionNodeKind.entity &&
                    other.domainIdentifier == node.domainIdentifier;
            }
            if (best == size_t.max || count > bestCount)
            {
                best = index;
                bestCount = count;
            }
        }
        return best;
    }

    private void refreshAddKinds()
    {
        string[string] prefabFiles = projectPrefabFiles(composition);
        addPrefabs = prefabFiles.keys;
        addPrefabs.sort();
        UiControlHandle list = ui.findControl(modelerAddKindsIdentifier);
        foreach (id; addKindIds)
        {
            cast(void) ui.removeCollectionItem(list, id);
        }
        addKindIds = null;
        foreach (UiCollectionItem item; modelerAddKinds(addPrefabs, twoDimensionalView(modelerView)))
        {
            // Offset so the rows never share ids with the Designer's other collections.
            item.id += addKindIdBase;
            if (item.parentId != 0)
            {
                item.parentId += addKindIdBase;
            }
            cast(void) ui.insertCollectionItem(list, item);
            addKindIds ~= item.id;
        }
        foreach (id; addKindIds)
        {
            cast(void) ui.expandCollectionItem(list, id, true);
        }
    }

    private void showCompositionNode(ulong itemId)
    {
        size_t row = hierarchyRow(itemId);
        if (row < composition.nodes.length)
        {
            // A click on the only selected row deselects it in the tree. Selecting the row again keeps
            // the highlighted row and the Property Inspector on the same object.
            auto ids = ui.collectionSelectedItems(ui.findControl(modelerHierarchyIdentifier));
            if (ids.length && !ids.canFind(itemId))
                row = hierarchyRow(ids[$-1]);
            size_t[] rows;
            if (row < composition.nodes.length && composition.nodes[row].kind == CompositionNodeKind.entity)
                foreach (id; ids)
                {
                    size_t other = hierarchyRow(id);
                    if (other < composition.nodes.length && composition.nodes[other].kind == CompositionNodeKind.entity &&
                        compositionDomain(composition, other) == compositionDomain(composition, row))
                        rows ~= other;
                }
            selectNode(row, false, rows);
        }
    }

    /// Selects row `index` in the hierarchy, the Property Inspector and the viewport. A row in
    /// another domain shows that domain in the viewport.
    private void selectNode(size_t index, bool fromViewport, size_t[] rows = null)
    {
        if (navigationDraft !is null) closeNavigation();
        selectingFromViewport = true;
        scope (exit) selectingFromViewport = false;
        scope (exit) showRunTarget();
        auto tree = ui.findControl(modelerHierarchyIdentifier);
        selectedEntities = rows.dup;
        if (!rows.length && index < composition.nodes.length)
        {
            auto entity = compositionEntity(composition, index);
            if (entity != size_t.max)
                selectedEntities ~= entity;
        }
        foreach (id; ui.collectionSelectedItems(tree))
            if (hierarchyRow(id) != index && !rows.canFind(hierarchyRow(id)))
                cast(void) ui.selectCollectionItem(tree, id, false);
        foreach (row; rows ~ index)
            if (row < hierarchyRows.length && !ui.isCollectionItemSelected(tree, hierarchyRows[row].id))
                revealRow(row);
        if (viewport !is null && !viewportStale && index >= composition.nodes.length)
            viewport.select(size_t.max);
        if (index >= composition.nodes.length)
        {
            selectedNode = size_t.max;
            showInspector();
            return;
        }
        selectedNode = index;
        if (timelineOpen)
        {
            if (composition.nodes[index].domainIdentifier != timeline.domain)
                resetTimeline(true);
            else
                showTimeline();
        }
        if (fromViewport)
            revealRow(index);
        if (viewport !is null && !viewportStale)
        {
            size_t domain = compositionDomain(composition, index);
            if (domain != size_t.max && domain != viewport.loadedDomain())
            {
                viewport.load(composition, domain);
            }
            viewport.select(compositionEntity(composition, index), selectedEntities);
        }
        showInspector();
    }

    private EntityResources resources;
    private ResourceEdit importing;

    private ResourceEdit beginResourceEdit()
    {
        importing = new ResourceEdit(interfaceSourceRoot());
        return importing;
    }

    private void endImport(ResourceEdit edit)
    {
        edit.rollback();
        if (importing is edit) importing = null;
    }

    private void recordResources(EditHistory edits, string label, const FileState[] before,
        ref EntityResources prior, bool generated = false)
    {
        auto edit = importing is null ? new ResourceEdit(interfaceSourceRoot()) : importing;
        string root = interfaceSourceRoot();
        edits.canRestore = (const FileState[] states, out string error) =>
            ResourceEdit.safeRestore(root, states, error);
        // Generated files stay Designer's own when they are generated again or sculpted.
        if (generated)
            foreach (state; before)
                edit.watch(state.path);
        auto states = edit.finish(prior, before);
        foreach (state; states[before.length .. $]) edits.protectAssetPath(state.path);
        cast(void) edits.record(label, states, generated);
    }

    private ResourceUse[] assigned;

    private void findResourceOwner()
    {
        string query = fieldText(resourceSearch).strip.toLower;
        auto current = compositionEntity(composition, selectedNode);
        auto count = composition.nodes.length;
        foreach (offset; 1 .. count + 1)
        {
            size_t i = (current == size_t.max ? offset - 1 : current + offset) % count;
            auto node = composition.nodes[i];
            if (node.kind != CompositionNodeKind.entity) continue;
            foreach (item; resources.uses.get(EntityResources.key(node.prefabPath, node.localId), null))
                if (!query.length || item.label.toLower.canFind(query))
                {
                    selectNode(i, true);
                    foreach (slot, use; assigned)
                        if (use.path == item.path)
                            cast(void) ui.selectDropdownItem(ui.findControl(resourceList), slot + 1);
                    showStatus(item.label);
                    return;
                }
        }
        showStatus("No entity has a matching resource.");
    }

    private void showAssigned()
    {
        auto i = compositionEntity(composition, selectedNode);
        assigned = null;
        if (i != size_t.max)
        {
            auto node = composition.nodes[i];
            assigned = resources.uses.get(EntityResources.key(node.prefabPath, node.localId), null);
        }
        UiDropdownItem[] items;
        bool screen;
        foreach (index, item; assigned)
        {
            screen |= item.kind == "Screen";
            items ~= UiDropdownItem(index+1, 0, index+1, item.label);
        }
        auto list = ui.findControl(resourceList);
        cast(void) ui.setDropdownItems(list, items);
        if (items.length) cast(void) ui.selectDropdownItem(list, 1);
        cast(void) ui.setVisible(list, items.length != 0);
        cast(void) ui.setVisible(ui.findControl(resourceInspect), items.length != 0);
        cast(void) ui.setVisible(ui.findControl(resourceScreen), screen);
    }

    private void showInspector()
    {
        showAssigned();
        applyingFields = true;
        scope (exit) applyingFields = false;
        string selection = "Select a domain, prefab, entity, or component to inspect it.";
        string details;
        string entity;
        EntityTransform transform;
        if (selectedNode < composition.nodes.length)
        {
            CompositionNode node = composition.nodes[selectedNode];
            selection = compositionLabel(node);
            foreach (line; node.details)
            {
                details ~= (details.length == 0 ? "" : "\n") ~ line;
            }
            if (node.kind == CompositionNodeKind.entity)
            {
                entity = node.name;
                transform = nodeTransform(node);
            }
        }
        cast(void) ui.setEnabled(ui.findControl(previewEntity),
            compositionEntity(composition, selectedNode) != size_t.max);
        string model = selectedModelResource();
        bool builtin = isBuiltinScene(model) && !ModelImport.linked(composition.sourceRoot, model);
        cast(void) ui.setEnabled(ui.findControl(reimportModel), model.length != 0 && !builtin);
        cast(void) ui.setVisible(ui.findControl(reimportNote), builtin);
        setField(modelerSelectionIdentifier, selection);
        setField(modelerDetailsIdentifier, details);
        setField(modelerEntityIdentifier, entity);
        showTransformFields(entity.length != 0, transform);
        showScenePlacement();
        showArtwork();
        showObjectColor();
        showSceneCamera();
        showComponentProperties(details);
    }

    // --- Scenes for entities that nothing shows ---

    /// The scenes of the Property Inspector's choice, as local identifiers.
    private string[] placementScenes;

    /// The prefab whose entities a new scene would show: the selection's, or the first of the domain
    /// in the viewport that has entities in no scene.
    private size_t prefabWithoutScene()
    {
        size_t selected = selectedNode;
        while (selected < composition.nodes.length && composition.nodes[selected].kind != CompositionNodeKind.prefab)
        {
            selected = composition.nodes[selected].parent;
        }
        if (selected < composition.nodes.length && entitiesWithoutScene(selected).length != 0)
        {
            return selected;
        }
        size_t domain = viewportDomain();
        foreach (index, node; composition.nodes)
        {
            if (domain != size_t.max && node.kind == CompositionNodeKind.prefab && node.parent == domain &&
                entitiesWithoutScene(index).length != 0)
            {
                return index;
            }
        }
        return size_t.max;
    }

    /// The entities of prefab row `prefab` that are in no scene, the selected ones first.
    private size_t[] entitiesWithoutScene(size_t prefab)
    {
        size_t[] chosen, others;
        foreach (index, node; composition.nodes)
        {
            if (node.parent == prefab && node.prefabPath.length != 0 && entityWithoutScene(composition, index))
            {
                if (selectedEntities.canFind(index))
                {
                    chosen ~= index;
                }
                else
                {
                    others ~= index;
                }
            }
        }
        return chosen ~ others;
    }

    private string entityNames(const(size_t)[] rows)
    {
        string first = composition.nodes[rows[0]].name;
        return rows.length == 1 ? first : rows.length == 2 ? first ~ " and " ~ composition.nodes[rows[1]].name :
            first ~ " and " ~ (rows.length - 1).to!string ~ " more objects";
    }

    /// Explains what `addMissingScene` adds to prefab row `prefab`.
    private string newSceneText(size_t prefab)
    {
        size_t[] rows = entitiesWithoutScene(prefab);
        return entityNames(rows) ~ (rows.length == 1 ? " needs" : " need") ~ " a scene to be visible. This adds " ~
            modelerAddDefaultName(missingSceneKind()) ~ " to the prefab " ~ composition.nodes[prefab].name ~
            ", with a camera, a light and a background, and shows " ~ (rows.length == 1 ? "the object" : "the objects") ~
            " in it.";
    }

    private ulong missingSceneKind()
    {
        return twoDimensionalView(modelerView) ? modelerAddWorld2D : modelerAddWorld3D;
    }

    /// Offers a scene for the selected entity in the Property Inspector, and in the viewport while the
    /// domain there has no scene, when nothing shows them.
    private void showScenePlacement()
    {
        string addText = twoDimensionalView(modelerView) ? "Add 2D scene" : "Add 3D scene";
        size_t domain = viewportDomain();
        size_t prefab = prefabWithoutScene();
        size_t component;
        bool empty = domain != size_t.max && prefab != size_t.max && composition.nodes[prefab].parent == domain;
        foreach (index, node; composition.nodes)
        {
            empty = empty && !(node.kind == CompositionNodeKind.entity &&
                compositionDomain(composition, index) == domain &&
                entityComponent(composition, index, sceneInstanceComponentType, component));
        }
        cast(void) ui.setVisible(ui.findControl(modelerEmptyIdentifier), empty);
        if (empty)
        {
            setField(modelerEmptyTextIdentifier, newSceneText(prefab));
            setField(modelerEmptyButtonIdentifier, addText);
        }

        size_t entity = compositionEntity(composition, selectedNode);
        bool offered = entity != size_t.max && composition.nodes[entity].prefabPath.length != 0 &&
            entityWithoutScene(composition, entity);
        cast(void) ui.setVisible(ui.findControl(modelerPlaceIdentifier), offered);
        placementScenes = null;
        if (!offered)
        {
            return;
        }
        prefab = composition.nodes[entity].parent;
        string name = composition.nodes[entity].name;
        const scenes = prefabScenes(composition, prefab);
        UiDropdownItem[] items;
        ulong shown = 1;
        foreach (index, scene; scenes)
        {
            CompositionNode node = composition.nodes[scene];
            bool visible = sceneShown(composition, scene);
            placementScenes ~= node.localId;
            items ~= UiDropdownItem(index + 1, 0, index + 1, node.name ~ (visible ? " (shown in game)" : ""));
            shown = visible ? index + 1 : shown;
        }
        string text, action;
        if (scenes.length == 1)
        {
            text = name ~ " is in no scene. This shows it in " ~ composition.nodes[scenes[0]].name ~
                ", the scene this prefab already has.";
            action = "Show in " ~ composition.nodes[scenes[0]].name;
        }
        else if (scenes.length != 0)
        {
            text = name ~ " is in no scene. Choose which of this prefab's scenes shows it.";
            action = "Show in this scene";
            cast(void) ui.setDropdownItems(ui.findControl(modelerPlaceChoiceIdentifier), items);
            cast(void) ui.selectDropdownItem(ui.findControl(modelerPlaceChoiceIdentifier), shown);
        }
        else if (domainShowsScene(composition, compositionDomain(composition, prefab)))
        {
            text = name ~ " is in no scene. Its domain already shows a scene from another prefab, and a domain shows " ~
                "one scene. Add the object to that prefab instead.";
        }
        else
        {
            text = newSceneText(prefab);
            action = addText;
        }
        setField(modelerPlaceTextIdentifier, text);
        setField(modelerPlaceButtonIdentifier, action);
        cast(void) ui.setVisible(ui.findControl(modelerPlaceChoiceIdentifier), scenes.length > 1);
        cast(void) ui.setVisible(ui.findControl(modelerPlaceButtonIdentifier), action.length != 0);
    }

    /// Adds a scene to the prefab whose entities nothing shows and puts them in it, keeping them, the
    /// view and the selection as they are.
    private void addMissingScene()
    {
        size_t prefab = prefabWithoutScene();
        if (prefab == size_t.max)
        {
            return;
        }
        size_t[] rows = entitiesWithoutScene(prefab);
        string[] localIds;
        foreach (row; rows)
        {
            localIds ~= composition.nodes[row].localId;
        }
        string names = entityNames(rows);
        string name = modelerAddDefaultName(missingSceneKind());
        string scene, error;
        if (!ensureBuiltinScene(newEntityKind(missingSceneKind()), scene, error) ||
            !addEntity(name, scene, [0, 0, 0], error, true, false, prefab, localIds))
        {
            showStatus(error);
            return;
        }
        showStatus("Added " ~ name ~ ", which shows " ~ names ~ ".");
    }

    /// Shows the selected entities that are in no scene in one their prefab already has.
    private void showInExistingScene()
    {
        size_t entity = compositionEntity(composition, selectedNode);
        ulong choice = placementScenes.length == 1 ? 1 : layoutChoice(modelerPlaceChoiceIdentifier);
        if (entity == size_t.max || choice == 0 || choice > placementScenes.length)
        {
            showStatus("Choose a scene first.");
            return;
        }
        CompositionNode node = composition.nodes[entity];
        string host = placementScenes[choice - 1];
        size_t scene = size_t.max;
        foreach (row; prefabScenes(composition, node.parent))
        {
            scene = composition.nodes[row].localId == host ? row : scene;
        }
        if (scene == size_t.max)
        {
            return;
        }
        size_t[] rows;
        string[] localIds;
        foreach (row; entitiesWithoutScene(node.parent))
        {
            if (row == entity || selectedEntities.canFind(row))
            {
                rows ~= row;
                localIds ~= composition.nodes[row].localId;
            }
        }
        string names = entityNames(rows);
        string sceneName = composition.nodes[scene].name;
        size_t domain = compositionDomain(composition, entity);
        bool cutscenes = showsScenesInCutscenes(composition.sourceRoot);
        bool view = !domainShowsScene(composition, domain) && !cutscenes;
        bool visible = view || cutscenes || sceneShown(composition, scene);
        FileState[] before = modelerSnapshot();
        size_t existing, index;
        string error;
        bool written = placeEntitiesInScene(node.prefabPath, host, error, localIds) &&
            ensureManifestCapability(composition.manifestPath, "bluelava.scene.presentation", error);
        if (written && view)
        {
            written = entityComponent(composition, scene, sceneViewComponentType, existing) ?
                writeComponentProperty(node.prefabPath, host, composition.nodes[existing].componentIndex, "enabled",
                    JSONValue(true), error) :
                appendComponent(node.prefabPath, host,
                    newSceneView(isMenuDomain(composition.manifestPath, node.domainIdentifier)), index, error);
        }
        if (!written)
        {
            showStatus(error);
            return;
        }
        recordModeler("Show " ~ names ~ " in " ~ sceneName, before);
        refreshComposition();
        showStatus(names ~ (rows.length == 1 ? " is" : " are") ~ " now in " ~ sceneName ~ (visible ? "." :
            ", which the game does not show. Its domain shows another scene."));
    }

    // --- One object's own color ---

    /// The selected entity when a color can be saved on it, because it shows a scene that can hold
    /// surfaces, or `size_t.max`.
    private size_t colorableEntity()
    {
        size_t entity = compositionEntity(composition, selectedNode);
        if (entity == size_t.max || composition.nodes[entity].prefabPath.length == 0)
        {
            return size_t.max;
        }
        foreach (node; composition.nodes)
        {
            if (node.kind == CompositionNodeKind.component && node.parent == entity &&
                (node.name == "bluelava.scene.node" || ((node.name == sceneMountComponentType ||
                    node.name == sceneInstanceComponentType) && !isSurfacelessScene(mountedScene(node)))))
            {
                return entity;
            }
        }
        return size_t.max;
    }

    private void showObjectColor()
    {
        size_t entity = colorableEntity();
        cast(void) ui.setVisible(ui.findControl(modelerColorIdentifier), entity != size_t.max);
        size_t component;
        bool own = entity != size_t.max &&
            entityComponent(composition, entity, sceneMaterialComponentType, component);
        size_t shader;
        bool linked = own && ("surface" in composition.nodes[component].properties) &&
            composition.nodes[component].properties["surface"].str.length != 0;
        if (entity != size_t.max && entityComponent(composition, entity, surfaceShaderType, shader))
        {
            auto properties = composition.nodes[shader].properties;
            linked = linked || (properties.type == JSONType.object && ("shader" in properties) &&
                properties["shader"].str.length != 0);
        }
        cast(void) ui.setEnabled(ui.findControl(modelerColorFieldIdentifier), !linked);
        if (linked)
        {
            setField(modelerColorFieldIdentifier, "");
            setField(modelerColorNoteIdentifier, "Open Entity preview to edit the linked material.");
            cast(void) ui.setVisible(ui.findControl(modelerColorClearIdentifier), false);
            cast(void) ui.setVisible(ui.findControl(modelerColorSampleIdentifier), false);
            return;
        }
        string text = own ? baseColorText(composition.nodes[component].properties) : "";
        setField(modelerColorFieldIdentifier, text);
        setField(modelerColorNoteIdentifier, own ?
            "Saved on this object only. The shared material is unchanged." :
            "Uses the shared material. Enter a color to change only this object.");
        cast(void) ui.setVisible(ui.findControl(modelerColorClearIdentifier), own);
        cast(void) ui.setVisible(ui.findControl(modelerColorSampleIdentifier), own);
        float[4] color;
        if (own && parseColor(text, color))
        {
            UiStyleStateOverride sample;
            sample.fields = UiStyleField.background | UiStyleField.border;
            sample.background = UiColor(color[0], color[1], color[2], 1);
            sample.border = UiColor(0.32f, 0.36f, 0.46f, 1);
            cast(void) ui.setStyle(ui.findControl(modelerColorSampleIdentifier),
                UiStyle(UiStyleVariant.standard, [sample]));
        }
    }

    /// Saves the Color field on the selected entity. An empty field removes the entity's own color.
    private void saveObjectColor()
    {
        size_t entity = colorableEntity();
        if (entity == size_t.max)
        {
            return;
        }
        string text = fieldText(modelerColorFieldIdentifier).strip;
        if (text.length == 0)
        {
            clearObjectColor();
            return;
        }
        size_t component;
        bool own = entityComponent(composition, entity, sceneMaterialComponentType, component);
        if (own && text == baseColorText(composition.nodes[component].properties))
        {
            return;
        }
        float[4] color;
        if (text.length > 7 || !parseColor(text, color))
        {
            showStatus("Color must be #RRGGBB, such as #00FFFF for cyan.");
            showObjectColor();
            return;
        }
        CompositionNode node = composition.nodes[entity];
        FileState[] before = modelerSnapshot();
        string error;
        if (!writeBaseColor(node.prefabPath, node.localId,
                own ? composition.nodes[component].componentIndex : size_t.max, color[0 .. 3], error))
        {
            showStatus(error);
            showObjectColor();
            return;
        }
        recordModeler("Color " ~ node.name, before);
        refreshComposition();
        showStatus("Saved the color of " ~ node.name ~ " only. Its shared material is unchanged.");
    }

    private void clearObjectColor()
    {
        size_t entity = colorableEntity();
        size_t component;
        if (entity == size_t.max || !entityComponent(composition, entity, sceneMaterialComponentType, component))
        {
            return;
        }
        CompositionNode node = composition.nodes[entity];
        FileState[] before = modelerSnapshot();
        string error;
        if (!removeComponent(node.prefabPath, node.localId, composition.nodes[component].componentIndex, error))
        {
            showStatus(error);
            return;
        }
        recordModeler("Remove the color of " ~ node.name, before);
        reloadComposition(node.prefabPath, node.localId, CompositionNodeKind.entity);
        showStatus(node.name ~ " uses its shared material's color again.");
    }

    // --- The camera the game uses ---

    /// The row of the scene that the selected camera is in, or `size_t.max` when no camera is selected.
    private size_t selectedCameraScene()
    {
        size_t entity = compositionEntity(composition, selectedNode);
        size_t mount;
        if (entity == size_t.max || composition.nodes[entity].prefabPath.length == 0 ||
            !entityComponent(composition, entity, sceneMountComponentType, mount) ||
            !isCameraScene(mountedScene(composition.nodes[mount])))
        {
            return size_t.max;
        }
        return placedScene(composition, entity);
    }

    private void showSceneCamera()
    {
        size_t scene = selectedCameraScene();
        cast(void) ui.setVisible(ui.findControl(modelerCameraIdentifier), scene != size_t.max);
        if (scene == size_t.max)
        {
            return;
        }
        bool used = composition.nodes[compositionEntity(composition, selectedNode)].gameCamera;
        string note = "The game does not use this camera. It uses the view of " ~ composition.nodes[scene].name ~ ".";
        foreach (index, node; composition.nodes)
        {
            if (node.gameCamera && placedScene(composition, index) == scene)
            {
                note = used ? "The game uses this camera." :
                    "The game does not use this camera. It uses " ~ node.name ~ ".";
            }
        }
        setField(modelerCameraNoteIdentifier, note);
        setField(modelerCameraUseIdentifier, used ? "Stop using in game" : "Use in game");
    }

    /// Makes the selected camera the one the game uses in its scene, or returns to the scene's own view.
    private void toggleSceneCamera()
    {
        size_t scene = selectedCameraScene();
        if (scene == size_t.max)
        {
            return;
        }
        CompositionNode node = composition.nodes[compositionEntity(composition, selectedNode)];
        CompositionNode host = composition.nodes[scene];
        FileState[] before = modelerSnapshot();
        string error;
        if (!writeSceneCamera(host.prefabPath, host.localId, node.gameCamera ? null : node.localId, error))
        {
            showStatus(error);
            return;
        }
        recordModeler((node.gameCamera ? "Stop using " : "Use ") ~ node.name ~ " in game", before);
        reloadComposition(node.prefabPath, node.localId, CompositionNodeKind.entity);
        showStatus(node.gameCamera ? "The game uses the view of " ~ host.name ~ " again." :
            "The game now uses " ~ node.name ~ " in " ~ host.name ~ ".");
    }

    // --- Artwork ---

    /// The row of the component that shows the selected entity as a 2D quad, plain or with artwork,
    /// or `size_t.max` when the selection is not a 2D entity.
    private size_t artworkMount()
    {
        size_t entity = compositionEntity(composition, selectedNode);
        foreach (index, node; composition.nodes)
        {
            if (entity != size_t.max && node.kind == CompositionNodeKind.component && node.parent == entity &&
                node.name == "bluelava.scene.mount" && node.prefabPath.length != 0)
            {
                string scene = mountedScene(node);
                return scene == plainQuadScene || spriteScene(scene) || sceneArtwork(scene).length != 0 ? index : size_t.max;
            }
        }
        return size_t.max;
    }

    private static string mountedScene(const CompositionNode node)
    {
        auto scene = node.properties.type == JSONType.object ? "scene" in node.properties : null;
        return scene !is null && scene.type == JSONType.string ? scene.str : null;
    }

    /// Shows the name and a preview of the selected 2D entity's artwork.
    private void showArtwork()
    {
        enum double previewSize = 96;

        if (artworkPreview.isValid())
        {
            cast(void) ui.destroyControl(artworkPreview);
            artworkPreview = UiControlHandle.init;
        }
        size_t mount = artworkMount();
        cast(void) ui.setVisible(ui.findControl(modelerArtworkIdentifier), mount != size_t.max);
        if (mount == size_t.max)
        {
            return;
        }
        string scene = mountedScene(composition.nodes[mount]);
        if (spriteScene(scene))
        {
            string label;
            try
            {
                auto book = loadSprites(scene);
                spritePaths(book);
                label = book.clips[book.primary].name ~ " (" ~ book.clips.length.to!string ~ " clips)";
            }
            catch (Exception ex)
            {
                label = ex.msg;
            }
            setField(modelerArtworkNameIdentifier, label);
            setField(modelerArtworkChooseIdentifier, "Replace");
            cast(void) ui.setEnabled(ui.findControl(modelerArtworkClearIdentifier), true);
            cast(void) ui.setVisible(ui.findControl(modelerArtworkPreviewIdentifier), false);
            return;
        }
        string artwork = sceneArtwork(scene);
        string path = artwork.length == 0 ? null : contentPath(composition.sourceRoot, artwork);
        bool found = path.length != 0 && exists(path);
        setField(modelerArtworkNameIdentifier, artwork.length == 0 ? "None" :
            (found ? "" : "Missing: ") ~ artwork["content://@asset:".length .. $]);
        setField(modelerArtworkChooseIdentifier, artwork.length == 0 ? "Choose artwork" : "Replace");
        cast(void) ui.setEnabled(ui.findControl(modelerArtworkClearIdentifier), artwork.length != 0);
        double width, height;
        string error;
        bool previewed = found && artworkSize(path, width, height, error);
        cast(void) ui.setVisible(ui.findControl(modelerArtworkPreviewIdentifier), previewed);
        if (!previewed)
        {
            return;
        }
        double scale = previewSize / (width > height ? width : height);
        UiControlDescription image = {
            kind: UiControlKind.label,
            identifier: modelerArtworkImageIdentifier,
            accessibilityName: "Preview of " ~ baseName(path),
            icon: artwork,
            iconWidth: width * scale,
            iconHeight: height * scale,
        };
        UiFailure failure;
        cast(void) ui.createControl(ui.findControl(modelerArtworkPreviewIdentifier), image, artworkPreview, failure);
    }

    private SceneTimeline timeline;
    private bool timelineOpen, timelinePlaying, syncingTime;
    private ulong cursor;
    private size_t channel, soundIndex;
    private string[] sounds;
    private KeyInterpolation curve;
    private MonoTime lastTick;

    private string timelinePath()
    {
        return buildPath(composition.sourceRoot, "cutscene", timelineId ~ ".json");
    }

    private void resetTimeline(bool close = false)
    {
        timelinePlaying = false;
        auto preview = cast(TimelinePreview) viewport;
        if (preview !is null)
        {
            preview.clearPose();
            preview.stopCues();
        }
        cursor = 0;
        if (close)
        {
            timelineOpen = false;
            cast(void) ui.setVisible(ui.findControl(timelinePanel), false);
        }
    }

    private void showTimeline(bool fields = true)
    {
        syncingTime = true;
        scope (exit) syncingTime = false;
        auto row = compositionEntity(composition, selectedNode);
        string summary = (cursor/ms).to!string ~ " / " ~ (timeline.duration/ms).to!string ~ " ms";
        auto property = transformProperties[channel];
        size_t active = size_t.max;
        double value;
        if (row < composition.nodes.length)
        {
            auto node = composition.nodes[row];
            active = timeline.find(node, property);
            value = channel < 3 ? node.translation[channel] : node.scale[channel-3];
            summary ~= "   " ~ trackEntityLabel(composition, node) ~ " → " ~ transformPropertyLabel(property);
            setField(tl ~ "binding", "Stable ID: " ~ trackBinding(node.prefabIdentifier, node.localId, property));
        }
        foreach (i, cue; timeline.cues)
        {
            if (i == active)
            {
                value = sampleKeys(cue.keys, cursor);
                foreach (key; cue.keys)
                {
                    summary ~= "   " ~ (key.timeNanoseconds == cursor ? "◆ " : "◇ ") ~
                        (key.timeNanoseconds/ms).to!string;
                    if (key.timeNanoseconds == cursor && fields)
                        curve = key.interpolation;
                }
            }
            if (!cue.keys.length)
                summary ~= "   ♪ " ~ baseName(cue.resource) ~ " @ " ~ (cue.startNanoseconds/ms).to!string;
        }
        setField(tl ~ "tracks", summary);
        setField(tl ~ "play", timelinePlaying ? "Pause" : "Play");
        cast(void) ui.setValue(ui.findControl(tl ~ "scrub"), 1000.0 * cursor / timeline.duration);
        showKeyTime();
        if (fields)
        {
            setField(tl ~ "value", value.to!string);
            foreach (name; transformProperties)
                cast(void) ui.setSelected(ui.findControl(timelineProperty ~ name), name == property);
            setField(tl ~ "curve", curve.to!string);
            setField(tl ~ "sound", sounds.length ? baseName(sounds[soundIndex]) ~ " ›" : "No audio");
        }
    }

    private ulong timelineField(string field)
    {
        import std.conv : ConvException;
        try
            return fieldText(tl ~ field).strip.to!uint * ms;
        catch (ConvException)
            throw new Exception("Enter the " ~ field ~ " in whole milliseconds.");
    }

    private void setKeyTime(ulong time)
    {
        setField(tl ~ "time", (time/ms).to!string);
        showKeyTime();
    }

    /// Names the time in the time field on the Set key button, and whether a key there will be replaced.
    private void showKeyTime()
    {
        string label = "Set key";
        auto row = compositionEntity(composition, selectedNode);
        try
        {
            ulong time = timelineField("time");
            label = (row < composition.nodes.length &&
                timeline.hasKey(composition.nodes[row], transformProperties[channel], time) ?
                "Replace key at " : "Set key at ") ~ (time/ms).to!string ~ " ms";
        }
        catch (Exception)
        {
        }
        setField(tl ~ "put", label);
    }

    private void sampleTimeline(ulong time, bool playing, bool first = false)
    {
        auto preview = cast(TimelinePreview) viewport;
        if (preview !is null)
        {
            if (!playing)
                preview.stopCues();
            else
                preview.tickCues(time - cursor);
            foreach (row, pose; timeline.pose(composition, time))
                preview.showPose(row, pose);
            if (playing)
                foreach (cue; timeline.cues)
                {
                    ulong start = cue.startNanoseconds;
                    ulong end = start + cue.durationNanoseconds;
                    if (!cue.keys.length && (start > cursor || (first && start == cursor)) &&
                        start <= time && time < end && !preview.playCue("content://" ~ cue.resource, end - time))
                        showStatus("Cannot play " ~ cue.resource ~ " at " ~ (start/ms).to!string ~ " ms.");
                }
        }
        cursor = time;
        timelinePlaying = playing && time < timeline.duration;
        showTimeline(!timelinePlaying);
        setKeyTime(cursor);
    }

    private void tickTimeline()
    {
        if (!timelineOpen || !timelinePlaying)
            return;
        auto now = MonoTime.currTime;
        ulong delta = (now - lastTick).total!"nsecs";
        lastTick = now;
        try
        {
            sampleTimeline(cursor + min(delta, timeline.duration - cursor), true);
        }
        catch (Exception ex)
        {
            resetTimeline();
            showStatus(ex.msg);
        }
    }

    private void timelineAction(string action, double slider = 0)
    {
        import std.exception : enforce;
        import std.file : mkdirRecurse;
        import std.path : dirName;
        import std.algorithm : remove;
        try
        {
            if (action == "toggleClose" || (timelineOpen && action == "toggle"))
            {
                resetTimeline(true);
                return;
            }
            if (action == "undo")
            {
                ulong shownTime = cursor;
                if (undo() && !timelineOpen)
                    timelineAction("toggle");
                if (timelineOpen)
                    sampleTimeline(min(shownTime, timeline.duration), false);
                return;
            }
            auto row = compositionEntity(composition, selectedNode);
            enforce(row < composition.nodes.length, "Select a transformed entity in the hierarchy.");
            auto node = composition.nodes[row];
            auto path = timelinePath();
            if (action == "toggle")
            {
                timeline = exists(path) ? SceneTimeline.decode(readText(path)) : SceneTimeline(node.domainIdentifier);
                enforce(timeline.domain == node.domainIdentifier, "Select an entity in domain " ~ timeline.domain);
                sounds = projectAudioResources(composition.sourceRoot);
                soundIndex = 0;
                timelineOpen = true;
                cast(void) ui.setVisible(ui.findControl(timelinePanel), true);
                setField(tl ~ "length", "1000");
                showTimeline();
                setKeyTime(cursor);
                timeline.pose(composition, 0);
                return;
            }
            if (!timelineOpen)
                return;
            auto preview = cast(TimelinePreview) viewport;
            if (action == "play")
            {
                if (timelinePlaying)
                    sampleTimeline(cursor, false);
                else
                {
                    if (cursor >= timeline.duration)
                        cursor = 0;
                    lastTick = MonoTime.currTime;
                    sampleTimeline(cursor, true, true);
                }
                return;
            }
            timelinePlaying = false;
            setField(tl ~ "play", "Play");
            if (preview !is null)
                preview.stopCues();
            auto property = transformProperties[channel];
            auto track = timeline.find(node, property);
            switch (action)
            {
                case "reset": resetTimeline(); showTimeline(); setKeyTime(cursor); return;
                case "scrub":
                    sampleTimeline(cast(ulong)(slider * timeline.duration / (1000.0 * ms) + 0.5) * ms, false);
                    return;
                case "go":
                    auto wanted = timelineField("time");
                    sampleTimeline(min(wanted, timeline.duration), false);
                    if (wanted > timeline.duration)
                    {
                        setKeyTime(wanted);
                        showStatus("The timeline ends at " ~ (timeline.duration/ms).to!string ~
                            " ms. Set a key at " ~ (wanted/ms).to!string ~ " ms to extend it.");
                    }
                    return;
                case "track":
                    foreach (step; 1 .. timeline.cues.length + 1)
                    {
                        auto cue = timeline.cues[(track == size_t.max ? step - 1 : track + step) % timeline.cues.length];
                        if (!cue.keys.length)
                            continue;
                        auto target = timeline.resolve(composition, cue);
                        foreach (i, name; transformProperties)
                            if (name == cue.target)
                                channel = i;
                        selectNode(target, true, [target]);
                        return;
                    }
                    showStatus("Set a key to create a track.");
                    return;
                case "property":
                    showTimeline();
                    return;
                case "curve":
                    curve = cast(KeyInterpolation)((curve + 1) % 3);
                    setField(tl ~ "curve", curve.to!string);
                    return;
                case "sound":
                    if (sounds.length)
                        soundIndex = (soundIndex + 1) % sounds.length;
                    showTimeline();
                    return;
                case "previous", "next":
                    enforce(track != size_t.max, "Set a key first.");
                    auto keys = timeline.cues[track].keys;
                    ulong next = action == "next" ? keys[0].timeNanoseconds : keys[$-1].timeNanoseconds;
                    foreach (key; keys)
                    {
                        if (action == "previous" && key.timeNanoseconds < cursor)
                            next = key.timeNanoseconds;
                        if (action == "next" && key.timeNanoseconds > cursor)
                        {
                            next = key.timeNanoseconds;
                            break;
                        }
                    }
                    sampleTimeline(next, false);
                    return;
                case "put", "move", "erase", "add", "remove", "startup": break;
                default: return;
            }
            auto edit = exists(path) ? SceneTimeline.decode(readText(path)) : SceneTimeline(timeline.domain);
            enforce(edit.domain == node.domainIdentifier, "Select an entity in domain " ~ edit.domain);
            ulong at = timelineField("time");
            if (action == "put" || action == "move")
                edit.put(node, property, TransformKey(at, fieldText(tl ~ "value").strip.to!double, curve),
                    action == "move" ? cursor : ulong.max);
            if (action == "erase")
                edit.erase(edit.find(node, property), cursor);
            if (action == "add" || action == "remove")
            {
                enforce(sounds.length, "Add a project sound to audio/ first.");
                if (action == "add")
                    edit.sound(at, sounds[soundIndex], timelineField("length"));
                else
                {
                    auto count = edit.cues.length;
                    foreach (i, cue; edit.cues)
                        if (cue.startNanoseconds == at && "content://" ~ cue.resource == sounds[soundIndex])
                        {
                            edit.cues = edit.cues.remove(i);
                            break;
                        }
                    enforce(count != edit.cues.length, "No matching sound at that time.");
                }
            }
            edit.pose(composition, at);
            string text = edit.encode();
            SceneTimeline.decode(text);
            auto manifest = composition.manifestPath;
            bool startup = action == "startup";
            bool audio = action == "add" || (startup && edit.cues.canFind!(c => !c.keys.length));
            auto before = captureFiles(startup ? [manifest] : audio ? [path, manifest] : [path]);
            foreach (state; before)
                enforce(state.exists || !exists(state.path), "Cannot read " ~ state.path);
            mkdirRecurse(dirName(path));
            string error;
            try
            {
                if (startup)
                {
                    enforce(edit.cues.length, "Add a key or sound first.");
                    if (!assignTimeline(manifest, timelineResource, edit.domain, error))
                        throw new Exception(error);
                }
                else
                    write(path, text);
                if (audio && !enableManifestAudio(manifest, error))
                    throw new Exception(error);
            }
            catch (Exception ex)
            {
                foreach (state; before)
                    state.restore(error);
                throw ex;
            }
            recordModeler("Timeline " ~ action, before);
            timeline = edit;
            if (preview !is null)
                preview.clearPose();
            sampleTimeline(min(at, timeline.duration), false);
            showRunTarget();
            showStatus(action == "startup" ? "Assigned startup cutscene." : "Saved timeline.");
        }
        catch (Exception ex)
        {
            showStatus(ex.msg);
        }
    }

    private SpriteBook sprites;
    private string[] spriteFiles;
    private CompositionNode spriteMount;

    private SpriteBook loadSprites(string scene)
    {
        auto path = contentPath(composition.sourceRoot, scene);
        if (!path.length || !exists(path))
            throw new Exception("Missing sprite animation.");
        return SpriteBook.decode(parseJSON(readText(path))["extras"]);
    }

    private string[] spritePaths(SpriteBook book)
    {
        string[] paths;
        foreach (image; book.images)
        {
            string path = contentPath(composition.sourceRoot, "content://@asset:" ~ image);
            checkSpriteImage(book, path);
            paths ~= path;
        }
        return paths;
    }

    private static void checkSpriteImage(SpriteBook book, string path)
    {
        double width, height;
        string error;
        if (!path.length || !artworkSize(path, width, height, error))
            throw new Exception("Missing frame image: " ~ baseName(path));
        if (book.width && (book.width != width || book.height != height))
            throw new Exception("Missing frames: image dimensions changed in " ~ baseName(path));
        book.width = cast(int)width;
        book.height = cast(int)height;
    }

    private void editSprites()
    {
        auto mount = artworkMount();
        if (mount == size_t.max)
            return;
        spriteMount = composition.nodes[mount];
        sprites = new SpriteBook;
        sprites.clips = [SpriteClip("Idle")];
        spriteFiles = null;
        string scene = mountedScene(spriteMount);
        openDialog(spriteDialog);
        showSpriteFields();
        try
        {
            if (spriteScene(scene))
            {
                sprites = loadSprites(scene);
                showSpriteFields();
                spriteFiles = spritePaths(sprites);
                displaySprites();
            }
            else if (sceneArtwork(scene).length)
                importSprites([contentPath(composition.sourceRoot, sceneArtwork(scene))]);
        }
        catch (Exception ex)
        {
            failDialog(spriteStatus, ex.msg);
        }
    }

    private void displaySprites()
    {
        sprites.playing = false;
        sprites.cursor = 0;
        auto preview = cast(SpritePreview)viewport;
        if (preview !is null && !preview.displaySprites(sprites, spriteFiles))
            throw new Exception("Cannot preview these images.");
        showSpriteFields();
    }

    private void showSpriteFields()
    {
        setField(spriteDialog ~ ".rows", sprites.rows.to!string);
        setField(spriteDialog ~ ".columns", sprites.columns.to!string);
        setField(spriteDialog ~ ".name", sprites.clip.name);
        setField(spriteDialog ~ ".ms", sprites.clip.milliseconds.to!string);
        setChecked(spriteDialog ~ ".loop", sprites.clip.loop);
        setField(spriteDialog ~ ".x", sprites.originX.to!string);
        setField(spriteDialog ~ ".y", sprites.originY.to!string);
        setField(spriteStatus, "Clip " ~ (sprites.active+1).to!string ~ " of " ~ sprites.clips.length.to!string ~
            "    Default: " ~ sprites.clips[sprites.primary].name ~ "    Click frames to insert. Drag timeline to scrub.");
    }

    private void importSprites(string[] paths)
    {
        import std.exception : enforce;
        enforce(paths.length && paths.length <= 256, "Choose 1–256 PNG or JPEG files.");
        auto next = new SpriteBook;
        next.images = paths.dup;
        foreach (path; paths)
            checkSpriteImage(next, path);
        next.clips = sprites.clips;
        next.active = sprites.active;
        next.primary = sprites.primary;
        next.originX = sprites.originX;
        next.originY = sprites.originY;
        if (paths.length == 1 && next.width % sprites.columns == 0 && next.height % sprites.rows == 0)
        {
            next.rows = sprites.rows;
            next.columns = sprites.columns;
        }
        next.checkGrid();
        sprites = next;
        spriteFiles = paths;
        if (sprites.clips.length == 1 && !sprites.clip.frames.length)
            allSpriteFrames();
        displaySprites();
        sprites.validate();
    }

    private void allSpriteFrames()
    {
        sprites.clip.frames = null;
        foreach (id; 0 .. sprites.count)
            sprites.clip.frames ~= id;
        sprites.cursor = 0;
    }

    private void spriteAction(string action)
    {
        import std.exception : enforce;
        import std.algorithm.mutation : remove;
        import std.file : dirEntries, SpanMode;
        if (sprites is null)
            return;
        try
        {
            sprites.clip.name = fieldText(spriteDialog ~ ".name").strip;
            sprites.clip.loop = isChecked(spriteDialog ~ ".loop");
            auto ms = fieldText(spriteDialog ~ ".ms").strip.to!int;
            enforce(ms > 0 && ms <= 60000, "Use 1–60000 ms per frame.");
            sprites.clip.milliseconds = ms;
            sprites.originX = fieldText(spriteDialog ~ ".x").strip.to!double;
            sprites.originY = fieldText(spriteDialog ~ ".y").strip.to!double;
            enforce(sprites.originX >= 0 && sprites.originX <= 1 && sprites.originY >= 0 && sprites.originY <= 1,
                "Origin must be between 0 and 1.");
            if (action == "sheet" || action == "sequence")
            {
                bool folder = action == "sequence";
                string[] extensions = [".png", ".jpg", ".jpeg"];
                openSelector(folder ? "Choose image sequence folder" : "Choose sprite sheet",
                    folder ? UiFileSelectorMode.directory : UiFileSelectorMode.file,
                    buildPath(composition.sourceRoot, "asset"), folder ? null : extensions, (string path) {
                        if (sprites is null || !path.length)
                            return;
                        try
                        {
                            string[] files;
                            if (folder)
                            {
                                foreach (entry; dirEntries(path, SpanMode.shallow))
                                    if (entry.isFile && extensions.canFind(extension(entry.name).toLower()))
                                        files ~= entry.name;
                                files.sort();
                            }
                            else
                                files = [path];
                            importSprites(files);
                        }
                        catch (Exception ex)
                        {
                            failDialog(spriteStatus, ex.msg);
                        }
                    });
                return;
            }
            enforce(spriteFiles.length, "Choose a sheet or sequence first.");
            if (action == "play")
            {
                sprites.validate();
                sprites.playing = !sprites.playing;
                return;
            }
            sprites.playing = false;
            switch (action)
            {
                case "slice":
                    enforce(spriteFiles.length == 1, "Choose a single sheet to slice.");
                    auto grid = new SpriteBook;
                    grid.width = sprites.width;
                    grid.height = sprites.height;
                    grid.images = sprites.images;
                    grid.rows = fieldText(spriteDialog ~ ".rows").strip.to!int;
                    grid.columns = fieldText(spriteDialog ~ ".columns").strip.to!int;
                    grid.checkGrid();
                    bool first = sprites.count == 1 && sprites.clips.length == 1 && sprites.clip.frames == [0];
                    sprites.rows = grid.rows;
                    sprites.columns = grid.columns;
                    if (first)
                        allSpriteFrames();
                    displaySprites();
                    sprites.validate();
                    return;
                case "all": allSpriteFrames(); break;
                case "clear": sprites.clip.frames = null; sprites.cursor = 0; break;
                case "left": sprites.move(-1); break;
                case "right": sprites.move(1); break;
                case "remove": sprites.removeFrame(); break;
                case "default": sprites.primary = sprites.active; break;
                case "new":
                    sprites.active = sprites.clips.length;
                    sprites.clips ~= SpriteClip("Clip " ~ (sprites.active+1).to!string);
                    sprites.cursor = 0;
                    break;
                case "delete":
                    enforce(sprites.clips.length > 1, "Keep at least one clip.");
                    sprites.clips = sprites.clips.remove(sprites.active);
                    if (sprites.primary == sprites.active)
                        sprites.primary = 0;
                    else if (sprites.primary > sprites.active)
                        --sprites.primary;
                    sprites.active = sprites.primary;
                    sprites.cursor = 0;
                    break;
                case "previous", "next":
                    auto n = sprites.clips.length;
                    sprites.active = (sprites.active + (action == "next" ? 1 : n-1)) % n;
                    sprites.cursor = 0;
                    break;
                case "save":
                    saveSprites();
                    return;
                default: return;
            }
            showSpriteFields();
        }
        catch (Exception ex)
        {
            failDialog(spriteStatus, ex.msg);
        }
    }

    private void saveSprites()
    {
        import bluelava.designer.projects : importProjectFile;
        import std.exception : enforce;
        import std.file : mkdirRecurse;
        import std.path : dirName;
        sprites.validate();
        auto mount = artworkMount();
        enforce(mount != size_t.max && composition.nodes[mount].prefabPath == spriteMount.prefabPath &&
            composition.nodes[mount].localId == spriteMount.localId, "The selected entity changed.");
        string error;
        auto transaction = beginResourceEdit();
        scope (exit) endImport(transaction);
        foreach (i, file; spriteFiles)
        {
            checkSpriteImage(sprites, file);
            auto resource = importProjectFile(composition, file, "asset", "sprites", error, &transaction.watch);
            if (!resource.length)
                throw new Exception(error);
            sprites.images[i] = resource["@asset:".length .. $];
        }
        string scene = mountedScene(spriteMount);
        // Duplicated entities may still refer to the original document.
        if (!spriteScene(scene) || composition.nodes.canFind!(node =>
            node.kind == CompositionNodeKind.component && mountedScene(node) == scene &&
            (node.prefabPath != spriteMount.prefabPath || node.localId != spriteMount.localId)))
            scene = animationPrefix ~ randomUUID().toString() ~ ".gltf";
        auto path = contentPath(composition.sourceRoot, scene);
        enforce(path.length && spriteScene(scene), "Invalid clip destination.");
        auto before = captureFiles([path, spriteMount.prefabPath]);
        foreach (state; before)
            enforce(state.exists || !exists(state.path), "Cannot read " ~ state.path);
        mkdirRecurse(dirName(path));
        auto primary = sprites.clips[sprites.primary];
        try
        {
            write(path, sprites.gltf());
            if (!writeComponentProperties(spriteMount.prefabPath, spriteMount.localId, spriteMount.componentIndex,
                ["scene", "defaultAnimation", "loopAnimation"],
                [JSONValue(scene), JSONValue(primary.name), JSONValue(primary.loop)], error))
                throw new Exception(error);
        }
        catch (Exception ex)
        {
            foreach (state; before)
                state.restore(error);
            throw ex;
        }
        recordModeler("Edit sprite clips", before);
        if (viewport !is null)
        {
            string[] changed = [scene];
            foreach (image; sprites.images)
                changed ~= "content://@asset:" ~ image;
            viewport.refreshResources(changed);
        }
        closeDialog(spriteDialog);
        reloadComposition(spriteMount.prefabPath, spriteMount.localId, CompositionNodeKind.entity);
        showStatus("Saved sprite clips. Default: " ~ primary.name);
    }

    private void chooseArtwork()
    {
        size_t mount = artworkMount();
        if (mount == size_t.max)
        {
            return;
        }
        string manifestPath = composition.manifestPath;
        string prefabPath = composition.nodes[mount].prefabPath;
        string localId = composition.nodes[mount].localId;
        string artwork = sceneArtwork(mountedScene(composition.nodes[mount]));
        string start = artwork.length == 0 ? null : contentPath(composition.sourceRoot, artwork);
        if (start.length == 0 || !exists(start))
        {
            start = buildPath(composition.sourceRoot, "asset");
        }
        openSelector("Choose artwork", UiFileSelectorMode.file, start, artworkExtensions, (string path) {
            size_t chosen = artworkMount();
            if (composition.manifestPath != manifestPath || chosen == size_t.max ||
                composition.nodes[chosen].prefabPath != prefabPath || composition.nodes[chosen].localId != localId)
            {
                showStatus("The selection changed. Select the entity and choose its artwork again.");
                return;
            }
            setArtwork(path);
        });
    }

    /// Shows the image file at `path` on the selected 2D entity.
    void setArtwork(string path)
    {
        bool drawSvg(string source, string destination, uint width, uint height, out string problem)
        {
            if (viewport is null)
            {
                problem = "SVG artwork needs the live viewport's graphics.";
                return false;
            }
            return viewport.drawSvg(source, destination, width, height, problem);
        }

        string error;
        string[] changed;
        auto transaction = beginResourceEdit();
        scope (exit) endImport(transaction);
        string scene = importEntityArtwork(composition, path, &drawSvg, changed, error, &transaction.watch);
        if (scene.length == 0)
        {
            showStatus(error);
            return;
        }
        if (viewport !is null)
        {
            viewport.refreshResources(changed);
        }
        mountArtwork(scene, "Set artwork of ", "Set the artwork of ");
    }

    private void clearArtwork()
    {
        string error;
        if (ensureSourceFile(composition, buildPath("scene", designerSceneDirectory, builtinSceneFile(NewEntity.quad2D)),
            builtinSceneText(NewEntity.quad2D), error) is null)
        {
            showStatus(error);
            return;
        }
        mountArtwork(plainQuadScene, "Clear artwork of ", "Cleared the artwork of ");
    }

    /// Changes only which scene the selected 2D entity mounts, so its transform, scripts, sounds and
    /// identity stay as they are.
    private void mountArtwork(string scene, string label, string notice)
    {
        size_t mount = artworkMount();
        if (mount == size_t.max)
        {
            return;
        }
        CompositionNode node = composition.nodes[mount];
        string entity = composition.nodes[node.parent].name;
        FileState[] before = modelerSnapshot();
        string error;
        bool animated = spriteScene(mountedScene(node));
        if (mountedScene(node) != scene && !(animated ?
            writeComponentProperties(node.prefabPath, node.localId, node.componentIndex,
                ["scene", "defaultAnimation", "loopAnimation"], [JSONValue(scene), JSONValue(""), JSONValue(false)], error) :
            writeComponentProperty(node.prefabPath, node.localId, node.componentIndex, "scene", JSONValue(scene), error)))
        {
            showStatus(error);
            return;
        }
        recordModeler(label ~ entity, before);
        showStatus(notice ~ entity ~ ".");
        reloadComposition(null, null, CompositionNodeKind.manifest);
    }

    // --- Component properties ---

    /// The identifier of the editor field for property `index`, and for its element `element` of
    /// a vector.
    static string propertyFieldIdentifier(size_t index, size_t element = size_t.max)
    {
        return modelerPropertyPrefix ~ index.to!string ~ (element == size_t.max ? "" : "." ~ element.to!string);
    }

    /// Replaces the component's read-only details with an editor for each of its properties: a
    /// checkbox, a number, a text, a field for each number of a vector or color, or the JSON of
    /// anything larger. The transform is edited with Position, Rotation and Scale instead.
    private void showComponentProperties(string details)
    {
        if (pressingViewport && refreshPropertyFields())
        {
            propertyNotice = null;
            return;
        }
        foreach (row; propertyRows)
        {
            cast(void) ui.destroyControl(row);
        }
        propertyRows = null;
        propertyKeys = null;
        propertyKinds = null;
        propertyWidths = null;
        propertyValues = null;
        propertyNames = null;
        propertyChoices = null;
        string notice = propertyNotice;
        propertyNotice = null;
        cast(void) ui.setVisible(ui.findControl(modelerDetailsIdentifier), true);
        showPropertyList(false);
        cast(void) ui.setVisible(ui.findControl(modelerMixerIdentifier), entityAudioGroup().length != 0);
        size_t entity = compositionEntity(composition, selectedNode);
        bool canAttach = entity != size_t.max && composition.nodes[entity].prefabPath.length != 0;
        cast(void) ui.setVisible(ui.findControl(entityAdd), canAttach);
        bool removable = canAttach && composition.nodes[selectedNode].kind == CompositionNodeKind.component;
        cast(void) ui.setVisible(ui.findControl(entityRemove), removable);
        if (removable)
        {
            size_t collider;
            bool pair = composition.nodes[selectedNode].name == physicsBodyComponentType &&
                entityComponent(composition, entity, physicsColliderComponentType, collider);
            setField(entityRemove, pair ? "Remove body and collider" : "Remove component");
        }
        size_t instance;
        cast(void) ui.setVisible(ui.findControl(editEffects), canAttach &&
            entityComponent(composition, entity, effectsType, instance));
        cast(void) ui.setVisible(ui.findControl(editLight), canAttach &&
            entityComponent(composition, entity, lightType, instance));
        cast(void) ui.setVisible(ui.findControl(modelerSceneViewIdentifier), entity != size_t.max &&
            entityComponent(composition, entity, sceneInstanceComponentType, instance));
        setField(modelerSceneViewIdentifier, entity != size_t.max && sceneShown(composition, entity) ?
            "Hide from game" : "Show in game");
        if (selectedNode >= composition.nodes.length)
        {
            return;
        }
        CompositionNode node = composition.nodes[selectedNode];
        if (node.kind != CompositionNodeKind.component || node.prefabPath.length == 0)
        {
            return;
        }
        if (node.name == transformComponentType)
        {
            setField(modelerDetailsIdentifier, "Edit the transform with Position, Rotation and Scale.");
            return;
        }
        ComponentProperty[] properties = componentProperties(node.name, node.properties, entityShowsScene(node.parent));
        if (properties.length == 0)
        {
            setField(modelerDetailsIdentifier, "This component has no properties.");
            return;
        }
        setField(modelerDetailsIdentifier, "");
        UiControlHandle parent = ui.findControl(modelerPropertiesIdentifier);
        if (!notice.length && node.name == effectsType)
            notice = "Sulfur applies occlusion, bloom, tone mapping, then color adjustment. Fog range is in scene units.";
        if (notice.length != 0)
        {
            UiControlHandle row;
            UiFailure failure;
            if (ui.createControl(parent, inspectorLines(modelerNoticeIdentifier, notice), row, failure) ==
                UiStatus.success)
            {
                propertyRows ~= row;
            }
        }
        foreach (property; properties)
        {
            size_t index = propertyKeys.length;
            string[] choices;
            UiDropdownItem[] items;
            ulong chosen;
            if (property.kind == PropertyEditor.choice)
            {
                if (node.name == effectsType || node.name == lightType)
                {
                    choices = appearanceChoices(property.key);
                    foreach (i, option; choices)
                    {
                        items ~= UiDropdownItem(i + 1, 0, i + 1, option);
                        if (property.value.type == JSONType.string && option == property.value.str) chosen = i + 1;
                    }
                }
                else items = soundChoices(property.value.str, choices, chosen);
            }
            UiControlHandle row;
            UiFailure failure;
            if (ui.createControl(parent, componentPropertyEditor(index, property.key, property.value, property.kind,
                property.label, items), row, failure) != UiStatus.success)
            {
                setField(modelerDetailsIdentifier, details);
                continue;
            }
            if (chosen != 0)
            {
                cast(void) ui.selectDropdownItem(ui.findControl(propertyFieldIdentifier(index)), chosen);
            }
            propertyRows ~= row;
            propertyKeys ~= property.key;
            propertyKinds ~= property.kind;
            propertyWidths ~= property.kind == PropertyEditor.vector ? property.value.array.length : 1;
            propertyValues ~= property.value;
            propertyNames ~= property.label.length != 0 ? property.label : property.key;
            propertyChoices ~= choices;
        }
        showPropertyList(propertyKeys.length != 0);
        // The editors stand in for the details; an empty details label would leave a blank box.
        cast(void) ui.setVisible(ui.findControl(modelerDetailsIdentifier), propertyKeys.length == 0);
    }

    /// Shows the saved values in the property editors without replacing them. False when the editors
    /// are not those of the selected component.
    private bool refreshPropertyFields()
    {
        if (propertyKeys.length == 0 || selectedNode >= composition.nodes.length)
        {
            return false;
        }
        CompositionNode node = composition.nodes[selectedNode];
        if (node.kind != CompositionNodeKind.component)
        {
            return false;
        }
        ComponentProperty[] properties = componentProperties(node.name, node.properties, entityShowsScene(node.parent));
        if (properties.length != propertyKeys.length)
        {
            return false;
        }
        foreach (index, property; properties)
        {
            if (property.key != propertyKeys[index] || property.kind != propertyKinds[index] ||
                (property.kind == PropertyEditor.vector && property.value.array.length != propertyWidths[index]))
            {
                return false;
            }
        }
        void show(const UiControlDescription control)
        {
            if (control.kind == UiControlKind.textField)
            {
                setField(control.identifier, control.text);
            }
            foreach (child; control.children)
            {
                show(child);
            }
        }
        foreach (index, property; properties)
        {
            show(componentPropertyEditor(index, property.key, property.value, property.kind, property.label));
            propertyValues[index] = property.value;
        }
        return true;
    }

    /// Gives the free height of the column to the property editors, which scroll in it, or to the
    /// spacer above the tool buttons.
    private void showPropertyList(bool shown)
    {
        cast(void) ui.setVisible(ui.findControl(modelerPropertiesIdentifier), shown);
        cast(void) ui.setVisible(ui.findControl(modelerInspectorSpacerIdentifier), !shown);
    }

    /// The items of a dropdown that chooses one of the project's sounds: no sound, each file in
    /// audio/, and `saved` when it is none of them. `chosen` is the item of `saved`.
    private UiDropdownItem[] soundChoices(string saved, out string[] resources, out ulong chosen)
    {
        enum audioPrefix = "content://@audio:";
        resources = [""] ~ projectAudioResources(composition.sourceRoot);
        UiDropdownItem[] items;
        foreach (index, resource; resources)
        {
            string caption = resource.length == 0 ? "None" :
                resource.startsWith(audioPrefix) ? resource[audioPrefix.length .. $] : resource;
            items ~= UiDropdownItem(index + 1, 0, index + 1, caption);
            if (resource == saved)
            {
                chosen = index + 1;
            }
        }
        if (chosen == 0)
        {
            resources ~= saved;
            chosen = resources.length;
            items ~= UiDropdownItem(chosen, 0, chosen, saved.startsWith(audioPrefix) ?
                "Missing: " ~ saved[audioPrefix.length .. $] : saved);
        }
        return items;
    }

    /// Whether the entity in row `entity` shows a scene, which a spatial sound on it follows.
    private bool entityShowsScene(size_t entity)
    {
        foreach (node; composition.nodes)
        {
            if (node.kind == CompositionNodeKind.component && node.parent == entity &&
                (node.name == "bluelava.scene.mount" || node.name == "bluelava.scene.instance"))
            {
                return true;
            }
        }
        return false;
    }

    private string worldScenePath()
    {
        return buildPath(composition.sourceRoot, "scene", designerSceneDirectory, builtinSceneFile(NewEntity.world2D));
    }

    /// Earlier Designers wrote the 2D scene without a light, which draws plain shapes black. Lights
    /// the project's copy when the author has not changed it.
    private void lightWorldScene()
    {
        string lit = builtinSceneText(NewEntity.world2D);
        string path = worldScenePath();
        try
        {
            if (exists(path) && readText(path) == lit.replace(`headlight="true"`, `headlight="false"`))
            {
                write(path, lit);
                if (viewport !is null)
                {
                    viewport.refreshResources(["content://@scene:" ~ designerSceneDirectory ~ "/" ~ baseName(path)]);
                }
            }
        }
        catch (Exception ex)
        {
            showStatus("Could not light " ~ path ~ ": " ~ ex.msg);
        }
    }

    /// Shows the selected entity's scene in the game behind the interfaces, or stops showing it.
    private void toggleSceneView()
    {
        size_t entity = compositionEntity(composition, selectedNode);
        size_t instance;
        if (entity == size_t.max || composition.nodes[entity].prefabPath.length == 0 ||
            !entityComponent(composition, entity, sceneInstanceComponentType, instance))
        {
            return;
        }
        CompositionNode node = composition.nodes[entity];
        bool show = !sceneShown(composition, entity);
        FileState[] before = modelerSnapshot() ~ captureFiles([worldScenePath()]);
        size_t view;
        bool existing = entityComponent(composition, entity, sceneViewComponentType, view);
        size_t index;
        string error;
        bool written;
        if (!show)
        {
            written = removeComponent(node.prefabPath, node.localId, composition.nodes[view].componentIndex, error);
        }
        else
        {
            written = existing ?
                writeComponentProperty(node.prefabPath, node.localId, composition.nodes[view].componentIndex, "enabled",
                    JSONValue(true), error) :
                appendComponent(node.prefabPath, node.localId,
                    newSceneView(isMenuDomain(composition.manifestPath, node.domainIdentifier)), index, error);
            written = written && placeEntitiesInScene(node.prefabPath, node.localId, error) &&
                ensureManifestCapability(composition.manifestPath, "bluelava.scene.presentation", error);
        }
        if (!written)
        {
            showStatus(error);
            return;
        }
        if (show)
        {
            lightWorldScene();
        }
        recordModeler((show ? "Show " : "Hide ") ~ node.name ~ (show ? " in game" : " from game"), before);
        showStatus(show ? "The game now shows " ~ node.name ~ " behind its screens." :
            "The game no longer shows " ~ node.name ~ ".");
        reloadComposition(node.prefabPath, node.localId, CompositionNodeKind.entity);
    }

    /// The group of the selected audio source, or of the selected entity's. Null without one.
    private string entityAudioGroup()
    {
        size_t source, entity = compositionEntity(composition, selectedNode);
        if (entity == size_t.max || !entityComponent(composition, entity, audioSourceComponentType, source))
            return null;
        auto properties = composition.nodes[source].properties;
        auto group = properties.type == JSONType.object ? "group" in properties : null;
        return group !is null && group.type == JSONType.string && group.str.length ? group.str :
            SoundSourceComponent.init.group;
    }

    private void beginMixer()
    {
        string group = entityAudioGroup();
        if (!group.length || openModals.length)
            return;
        // A sound's file can have changed since it last played.
        if (viewport !is null)
            viewport.refreshResources(projectAudioResources(composition.sourceRoot));
        openDialog(mixerDialog);
        mixer.show(composition, group);
    }

    private void saveMix()
    {
        if (mixer.save((FileState[] before) => recordModeler("Save audio mix", before)).length)
            return;
        closeDialog(mixerDialog);
        mixer.close();
        showStatus("Saved the audio mix to audio/mix.json.");
    }

    private enum Attachment { component, sound, body, collider, file, link, create, screen }
    private struct AttachmentChoice
    {
        string label;
        Attachment kind;
        string value;
        JSONValue component;
    }
    private AttachmentChoice[] choices;
    private AttachmentChoice[] matches;
    private size_t attachment = size_t.max;
    private enum ulong firstAttachment = 1_500_000;

    private void beginAttachment()
    {
        auto entity = compositionEntity(composition, selectedNode);
        if (entity == size_t.max || !composition.nodes[entity].prefabPath.length)
            return;
        auto owner = composition.nodes[entity];
        choices = [
            AttachmentChoice("Load file…   Model, image, sound or script", Attachment.file),
            AttachmentChoice("Create and link a new entity", Attachment.create),
            AttachmentChoice("Audio source", Attachment.sound, audioSourceComponentType),
            AttachmentChoice("Static body + collider", Attachment.body, "static"),
            AttachmentChoice("Dynamic body + collider", Attachment.body, "dynamic"),
            AttachmentChoice("Collider", Attachment.collider, physicsColliderComponentType),
            AttachmentChoice("Fog and post-processing", Attachment.component, effectsType),
            AttachmentChoice("Light settings", Attachment.component, lightType),
        ];
        if (componentTypes !is null)
            foreach (descriptor; componentTypes.enumerate())
            {
                string type = descriptor.identifier;
                if ([audioSourceComponentType, physicsBodyComponentType, physicsColliderComponentType,
                    lightType, effectsType].canFind(type))
                    continue;
                JSONValue component;
                if (!authorableComponent(descriptor, component))
                    continue;
                string title = descriptor.displayName;
                if (!title.length || title == type)
                    title = type.startsWith("bluelava.") ? type["bluelava.".length .. $] : type;
                choices ~= AttachmentChoice(title, Attachment.component, type, component);
            }
        foreach (node; composition.nodes)
            if (node.kind == CompositionNodeKind.entity && node.parent == owner.parent &&
                node.localId != owner.localId && node.localId.length)
                choices ~= AttachmentChoice("Link " ~ node.name ~ " (" ~ node.localId ~ ")", Attachment.link,
                    node.localId);
        foreach (id, file; resources.paths)
            if (id.startsWith("@ui:") && !id.endsWith(".json"))
                choices ~= AttachmentChoice("Link screen " ~ file, Attachment.screen, "content://" ~ id);
        setField(attachSearch, "");
        setField(attachName, "");
        setField(attachRelation, "");
        filterAttachments("");
        openDialog(attachDialog);
    }

    private void filterAttachments(string search)
    {
        auto list = ui.findControl(attachList);
        foreach (i; 0 .. matches.length)
            cast(void) ui.removeCollectionItem(list, firstAttachment + i);
        matches = null;
        search = search.strip.toLower;
        foreach (choice; choices)
        {
            string keywords = choice.label ~ " " ~ choice.value;
            if (choice.kind == Attachment.body) keywords ~= " " ~ physicsBodyComponentType ~ " rigid body";
            if (search.length && !keywords.toLower.canFind(search))
                continue;
            UiCollectionItem row;
            row.id = firstAttachment + matches.length;
            row.text = choice.label;
            matches ~= choice;
            cast(void) ui.insertCollectionItem(list, row);
        }
        selectAttachment(firstAttachment);
        if (matches.length)
            cast(void) ui.selectCollectionItem(list, firstAttachment, true);
    }

    private void selectAttachment(ulong id)
    {
        attachment = id >= firstAttachment ? cast(size_t)(id - firstAttachment) : size_t.max;
        bool valid = attachment < matches.length;
        bool create = valid && matches[attachment].kind == Attachment.create;
        bool link = valid && matches[attachment].kind == Attachment.link;
        cast(void) ui.setVisible(ui.findControl(attachRelation), create || link);
        cast(void) ui.setVisible(ui.findControl(attachName), create);
        setField(attachError, valid ? "" : "No matching choices.");
    }

    private void confirmAttachment()
    {
        if (attachment >= matches.length)
            return;
        auto choice = matches[attachment];
        auto entity = compositionEntity(composition, selectedNode);
        if (entity == size_t.max)
            return;
        auto owner = composition.nodes[entity];
        string error;
        if (choice.kind == Attachment.file)
        {
            closeDialog(attachDialog);
            openSelector("Load file for " ~ owner.name, UiFileSelectorMode.file, composition.sourceRoot,
                modelerAssetExtensions ~ artworkExtensions ~ soundExtensions ~ [".js", ".lua", ".py", ".wasm"],
                (string path) {
                    if (entity != compositionEntity(composition, selectedNode) ||
                        composition.nodes[entity].prefabPath != owner.prefabPath ||
                        composition.nodes[entity].localId != owner.localId)
                        return;
                    if (path.length) attachFile(entity, path);
                });
            return;
        }
        if (choice.kind == Attachment.create || choice.kind == Attachment.link)
        {
            auto before = modelerSnapshot();
            string relation = fieldText(attachRelation).strip;
            string name = choice.kind == Attachment.create ? fieldText(attachName).strip : null;
            if (!linkPrefabEntity(owner.prefabPath, owner.localId, relation, choice.value, name, error))
            {
                failDialog(attachError, error);
                return;
            }
            closeDialog(attachDialog);
            recordModeler("Link " ~ relation, before);
            reloadComposition(owner.prefabPath, owner.localId, CompositionNodeKind.entity);
            showStatus("Linked " ~ owner.name ~ " to " ~ (name.length ? name : choice.value) ~ " as " ~ relation ~ ".");
            return;
        }
        if (choice.kind == Attachment.screen)
        {
            auto before = modelerSnapshot();
            if (!linkScreen(composition.sourceRoot, choice.value, owner.prefabPath, owner.localId, error))
            {
                failDialog(attachError, error);
                return;
            }
            closeDialog(attachDialog);
            recordModeler("Link screen", before);
            reloadComposition(owner.prefabPath, owner.localId, CompositionNodeKind.entity);
            return;
        }
        if (choice.kind == Attachment.sound)
        {
            closeDialog(attachDialog);
            addAudioSource();
            return;
        }
        string type = choice.kind == Attachment.body ? physicsBodyComponentType : choice.value;
        error = attachmentProblem(composition, entity, type, false);
        if (error.length)
        {
            failDialog(attachError, error);
            return;
        }
        if (type == effectsType || type == lightType)
        {
            closeDialog(attachDialog);
            editAppearance(type);
            return;
        }
        if (type == sceneViewComponentType)
        {
            closeDialog(attachDialog);
            toggleSceneView();
            return;
        }
        auto before = modelerSnapshot();
        size_t index;
        bool ok;
        if (choice.kind == Attachment.body)
        {
            auto motion = choice.value == "static" ? PhysicsMotion.staticBody : PhysicsMotion.dynamicBody;
            ok = attachPhysics(owner, motion, true, error);
            index = componentCount(entity);
        }
        else
        {
            JSONValue component = choice.component;
            if (choice.kind == Attachment.collider)
                component = newCollider(compatibleCollider(composition, entity));
            ok = enableAttachment(type, error) &&
                appendComponent(owner.prefabPath, owner.localId, component, index, error);
        }
        if (!ok)
        {
            restoreAttachment(before);
            failDialog(attachError, error);
            return;
        }
        closeDialog(attachDialog);
        recordModeler("Add " ~ choice.label, before);
        reloadComposition(owner.prefabPath, owner.localId, CompositionNodeKind.component, index);
        showStatus(choice.kind == Attachment.body ? addedPhysicsStatus(owner.name,
            choice.value == "static" ? PhysicsMotion.staticBody : PhysicsMotion.dynamicBody) :
            "Added " ~ choice.label ~ " to " ~ owner.name ~ ".");
    }

    private size_t componentCount(size_t entity)
    {
        size_t count;
        foreach (node; composition.nodes)
            if (node.kind == CompositionNodeKind.component && node.parent == entity)
                ++count;
        return count;
    }

    private bool enableAttachment(string type, out string error)
    {
        if (type.startsWith("bluelava.audio."))
            return enableManifestAudio(composition.manifestPath, error);
        if (type.startsWith("bluelava.physics."))
            return enableManifestPhysics(composition.manifestPath, error);
        if (type.startsWith("bluelava.scene."))
            return ensureManifestCapability(composition.manifestPath, "bluelava.scene.presentation", error);
        return true;
    }

    private void restoreAttachment(FileState[] before)
    {
        string error;
        foreach (state; before)
            if (!state.restore(error))
                showStatus(error);
    }

    private void removeAttachment()
    {
        if (selectedNode >= composition.nodes.length)
            return;
        auto component = composition.nodes[selectedNode];
        if (component.kind != CompositionNodeKind.component || !component.prefabPath.length)
            return;
        auto entity = component.parent;
        auto problem = attachmentProblem(composition, entity, component.name, true);
        if (problem.length)
        {
            showStatus(problem);
            return;
        }
        auto before = modelerSnapshot();
        string error;
        auto path = component.prefabPath;
        auto id = component.localId;
        size_t collider;
        bool body = component.name == physicsBodyComponentType;
        size_t first = component.componentIndex, second = size_t.max;
        if (body && entityComponent(composition, entity, physicsColliderComponentType, collider))
        {
            second = composition.nodes[collider].componentIndex;
            if (second > first)
            {
                first = second;
                second = component.componentIndex;
            }
        }
        if (!removeComponent(path, id, first, error) ||
            (second != size_t.max && !removeComponent(path, id, second, error)) ||
            (body && !writeTransformAuthority(path, id, gameplayTransformAuthority, error)))
        {
            restoreAttachment(before);
            showStatus(error);
            return;
        }
        recordModeler("Remove " ~ component.name, before);
        reloadComposition(path, id, CompositionNodeKind.entity);
        showStatus("Removed " ~ component.name ~ ".");
    }

    private static string attachmentResource(CompositionNode node, string key)
    {
        if (node.properties.type == JSONType.object)
            if (auto value = key in node.properties)
                if (value.type == JSONType.string) return value.str;
        return null;
    }

    private void attachFile(size_t entity, string path)
    {
        auto owner = composition.nodes[entity];
        string ext = extension(path).toLower;
        bool audio = soundExtensions.canFind(ext);
        bool image = artworkExtensions.canFind(ext);
        bool model = modelerAssetExtensions.canFind(ext);
        auto before = modelerSnapshot();
        string error;
        auto transaction = beginResourceEdit();
        scope (exit) endImport(transaction);
        if (!audio && !image && !model)
        {
            ScriptSyntax language;
            if (!languageForPath(path, language) || !language.embedAdapter.length)
            {
                showStatus("Choose a supported model, image, sound or gameplay script.");
                return;
            }
            string resource = importProjectFile(composition, path, "script", "imports", error, &transaction.watch);
            if (!resource.length)
            {
                showStatus(error);
                return;
            }
            string relative = resource["@script:".length .. $];
            string descriptor = buildPath(composition.sourceRoot, "script", stripExtension(baseName(relative)) ~ ".json");
            before ~= captureFiles([descriptor]);
            string[string] callbacks;
            try
            {
                if (language.id != "webassembly")
                    callbacks = detectScriptEntryPoints(language, readText(path));
            }
            catch (Exception ex)
            {
                showStatus(ex.msg);
                return;
            }
            auto target = ScriptAttachmentTarget(ScriptAttachmentKind.entity, owner.name, owner.domainIdentifier,
                owner.prefabPath, owner.prefabIdentifier, owner.localId);
            string script;
            if (!attachGameplayScript(projects.openProjectPath(), relative, target, callbacks, script, error))
            {
                restoreAttachment(before);
                showStatus(error);
                return;
            }
            recordModeler("Attach " ~ baseName(path), before);
            reloadComposition(owner.prefabPath, owner.localId, CompositionNodeKind.entity);
            showStatus("Attached " ~ script ~ " to " ~ owner.name ~ ".");
            return;
        }
        if (image && artworkMount() != size_t.max)
        {
            setArtwork(path);
            return;
        }
        string type = audio ? audioSourceComponentType : sceneMountComponentType;
        size_t existing;
        bool fill = entityComponent(composition, entity, type, existing) &&
            !attachmentResource(composition.nodes[existing], audio ? "resource" : "scene").length;
        auto problem = fill ? null : attachmentProblem(composition, entity, type, false);
        if (problem.length)
        {
            showStatus(problem);
            return;
        }
        string resource;
        string[] changed;
        if (image)
        {
            bool draw(string source, string destination, uint width, uint height, out string reason)
            {
                if (viewport !is null)
                    return viewport.drawSvg(source, destination, width, height, reason);
                reason = "SVG artwork needs the live viewport.";
                return false;
            }
            resource = importEntityArtwork(composition, path, &draw, changed, error, &transaction.watch);
        }
        else
        {
            resource = audio ? importProjectFile(composition, path, "audio", "imports", error, &transaction.watch)
                : importSceneAsset(composition, path, error, &transaction.watch);
            if (resource.length) resource = "content://" ~ resource;
        }
        if (!resource.length)
        {
            showStatus(error);
            return;
        }
        auto component = audio ? newAudioSource([0, 0, 0]) : newComponent(type, "scene", resource);
        if (audio)
            component["properties"]["resource"] = resource;
        size_t index = fill ? composition.nodes[existing].componentIndex : size_t.max;
        string host = audio || owner.sceneHost.length ? null : sceneHost(owner.parent);
        if (!enableAttachment(type, error) ||
            !(fill ? writeComponentProperty(owner.prefabPath, owner.localId, index, audio ? "resource" : "scene",
                JSONValue(resource), error) : appendComponent(owner.prefabPath, owner.localId, component, index, error)) ||
            (host.length && !placeEntitiesInScene(owner.prefabPath, host, error, [owner.localId])))
        {
            restoreAttachment(before);
            showStatus(error);
            return;
        }
        if (viewport !is null)
            viewport.refreshResources(changed ~ resource);
        recordModeler("Attach " ~ baseName(path), before);
        reloadComposition(owner.prefabPath, owner.localId, CompositionNodeKind.component, index);
        showStatus("Attached " ~ baseName(path) ~ " to " ~ owner.name ~ ".");
    }

    private string lightResource(size_t entity)
    {
        size_t mount;
        return entity != size_t.max && (entityComponent(composition, entity, sceneMountComponentType, mount) ||
            entityComponent(composition, entity, sceneInstanceComponentType, mount)) ?
            mountedScene(composition.nodes[mount]) : null;
    }

    private void editAppearance(string type)
    {
        auto entity = compositionEntity(composition, selectedNode);
        if (entity == size_t.max) return;
        auto node = composition.nodes[entity];
        size_t row, index;
        if (entityComponent(composition, entity, type, row))
            index = composition.nodes[row].componentIndex;
        else
        {
            bool directional = lightResource(entity).endsWith("/directional-light.x3d");
            auto component = type == effectsType ? newComponent(type, "fogMode", "inherit") :
                newComponent(type, "lightType", directional ? "directional" : "point");
            if (type == lightType && directional)
            {
                import bluelava.designer.json_text : setMember;
                import std.json : JSONOptions;
                setMember(component, "properties", parseJSON(`{"lightType":"directional","directionX":-0.3,
                    "directionY":-1,"directionZ":-0.4}`, JSONOptions.preserveObjectOrder));
            }
            auto before = modelerSnapshot();
            string error;
            if (!appendComponent(node.prefabPath, node.localId, component, index, error))
            {
                showStatus(error);
                return;
            }
            recordModeler("Add " ~ type, before);
        }
        reloadComposition(node.prefabPath, node.localId, CompositionNodeKind.component, index);
    }

    private void addAudioSource()
    {
        size_t entity = compositionEntity(composition, selectedNode);
        string error;
        if (entity == size_t.max || composition.nodes[entity].prefabPath.length == 0) return;
        CompositionNode node = composition.nodes[entity];
        foreach (index, component; composition.nodes)
        {
            if (component.kind == CompositionNodeKind.component && component.parent == entity &&
                component.name == audioSourceComponentType)
            {
                reloadComposition(component.prefabPath, component.localId, component.kind, component.componentIndex);
                showStatus(node.name ~ " already has an audio source.");
                return;
            }
        }
        FileState[] before = modelerSnapshot();
        size_t componentIndex;
        if (!enableManifestAudio(composition.manifestPath, error) ||
            !appendComponent(node.prefabPath, node.localId, newAudioSource([0, 0, 0]), componentIndex, error))
        {
            showStatus(error);
            return;
        }
        recordModeler("Add audio source to " ~ node.name, before);
        propertyNotice = addedAudioSourceStatus(node.name);
        showStatus(propertyNotice);
        reloadComposition(node.prefabPath, node.localId, CompositionNodeKind.component, componentIndex);
    }

    private string addedAudioSourceStatus(string entity)
    {
        return "Added an audio source to " ~ entity ~ ". " ~
            (projectAudioResources(composition.sourceRoot).length != 0 ? "Choose its sound below." :
                "Choose + Add, then Load file to attach a sound.");
    }

    private bool applyBodyAuthority(const CompositionNode node, PhysicsMotion motion, out string error)
    {
        string authority = motion == PhysicsMotion.dynamicBody ? physicsTransformAuthority :
            gameplayTransformAuthority;
        return writeTransformAuthority(node.prefabPath, node.localId, authority, error) &&
            syncBodyPose(node.prefabPath, node.localId, node.translation, node.rotation, error);
    }

    private bool attachPhysics(const CompositionNode node, PhysicsMotion motion, bool addCollider, out string error)
    {
        size_t index;
        if (!enableManifestPhysics(composition.manifestPath, error) ||
            !appendComponent(node.prefabPath, node.localId,
                newRigidBody(motion, node.translation, node.rotation), index, error))
        {
            return false;
        }
        size_t collider;
        if (addCollider && !entityComponent(composition, compositionEntity(composition, selectedNode),
            physicsColliderComponentType, collider))
        {
            // Reload is deferred; read the prefab through a fresh composition after the body write.
            ProjectComposition latest = readProjectComposition(projects.openProjectPath());
            size_t entity = size_t.max;
            foreach (row, item; latest.nodes)
            {
                if (item.kind == CompositionNodeKind.entity && item.prefabPath == node.prefabPath &&
                    item.localId == node.localId)
                {
                    entity = row;
                    break;
                }
            }
            if (entity == size_t.max ||
                (!entityComponent(latest, entity, physicsColliderComponentType, collider) &&
                    !appendComponent(node.prefabPath, node.localId, newCollider(compatibleCollider(latest, entity)),
                        index, error)))
            {
                if (error.length == 0)
                {
                    error = "Could not add a collider to " ~ node.name ~ ".";
                }
                return false;
            }
        }
        return applyBodyAuthority(node, motion, error);
    }

    private string addedPhysicsStatus(string entity, PhysicsMotion motion)
    {
        return "Added a " ~ (motion == PhysicsMotion.dynamicBody ? "dynamic" : "static") ~ " body and a " ~
            "compatible collider to " ~ entity ~ ". " ~
            (motion == PhysicsMotion.dynamicBody ?
                "Transform authority is physics, so the body drives the entity in Player." :
                "Transform authority stays gameplay, so the Domain Modeler can still move it.");
    }

    private void confirmAddPhysics()
    {
        string name = fieldText(modelerAddNameIdentifier).strip;
        if (name.length == 0)
        {
            failDialog(modelerAddErrorIdentifier, "Give the entity a name.");
            return;
        }
        double[3] position;
        if (!readNumbers([modelerAddXIdentifier, modelerAddYIdentifier, modelerAddZIdentifier], position))
        {
            failDialog(modelerAddErrorIdentifier, "Position X, Y and Z must be numbers.");
            return;
        }
        string error;
        if (addKind == modelerAddStaticBody || addKind == modelerAddDynamicBody)
        {
            size_t entity = compositionEntity(composition, selectedNode);
            PhysicsMotion motion = addKind == modelerAddDynamicBody ? PhysicsMotion.dynamicBody :
                PhysicsMotion.staticBody;
            if (entity != size_t.max && composition.nodes[entity].prefabPath.length != 0)
            {
                FileState[] before = modelerSnapshot();
                CompositionNode node = composition.nodes[entity];
                size_t body;
                if (entityComponent(composition, entity, physicsBodyComponentType, body))
                {
                    failDialog(modelerAddErrorIdentifier, node.name ~ " already has a physics body.");
                    return;
                }
                if (!attachPhysics(node, motion, true, error))
                {
                    failDialog(modelerAddErrorIdentifier, error);
                    return;
                }
                recordModeler("Add physics to " ~ node.name, before);
                closeDialog(modelerAddDialogIdentifier);
                showStatus(addedPhysicsStatus(node.name, motion));
                reloadComposition(node.prefabPath, node.localId, CompositionNodeKind.entity);
                return;
            }
            if (!addPhysicsEntity(name, motion, position, false, error))
            {
                failDialog(modelerAddErrorIdentifier, error);
                return;
            }
            closeDialog(modelerAddDialogIdentifier);
            return;
        }
        bool crate = addKind == modelerAddFallingCrate;
        if (crate && position[1] == 0)
        {
            position[1] = 3;
        }
        if (!addPhysicsEntity(name, crate ? PhysicsMotion.dynamicBody : PhysicsMotion.staticBody, position, true,
            error, crate ? NewEntity.box : NewEntity.plane))
        {
            failDialog(modelerAddErrorIdentifier, error);
            return;
        }
        closeDialog(modelerAddDialogIdentifier);
    }

    private bool addPhysicsEntity(string name, PhysicsMotion motion, double[3] position, bool visual,
        out string error, NewEntity shape = NewEntity.box)
    {
        FileState[] before = modelerSnapshot();
        size_t prefab = ensureTargetPrefab(name, error);
        if (prefab == size_t.max)
        {
            return false;
        }
        JSONValue[] components;
        if (visual)
        {
            string file = builtinSceneFile(shape);
            if (ensureSourceFile(composition, buildPath("scene", designerSceneDirectory, file),
                builtinSceneText(shape), error) is null ||
                !ensureManifestCapability(composition.manifestPath, "bluelava.scene.presentation", error))
            {
                return false;
            }
            components ~= newComponent("bluelava.scene.mount", "scene",
                "content://@scene:" ~ designerSceneDirectory ~ "/" ~ file);
        }
        if (!enableManifestPhysics(composition.manifestPath, error))
        {
            return false;
        }
        string host = sceneHost(prefab);
        string localId;
        string base = name.toLower.replace(" ", "-");
        JSONValue entity = newEntity(name, components, position, host);
        if (!appendEntity(composition.nodes[prefab].prefabPath, entity, base, localId, error))
        {
            return false;
        }
        ProjectComposition latest = readProjectComposition(projects.openProjectPath());
        size_t row = size_t.max;
        foreach (index, node; latest.nodes)
        {
            if (node.kind == CompositionNodeKind.entity && node.prefabPath == composition.nodes[prefab].prefabPath &&
                node.localId == localId)
            {
                row = index;
                break;
            }
        }
        if (row == size_t.max)
        {
            error = "Could not read the new entity " ~ name ~ ".";
            return false;
        }
        CompositionNode node = latest.nodes[row];
        size_t bodyIndex, colliderIndex;
        if (!appendComponent(node.prefabPath, node.localId, newRigidBody(motion, position, node.rotation),
                bodyIndex, error) ||
            !appendComponent(node.prefabPath, node.localId, newCollider(compatibleCollider(latest, row)),
                colliderIndex, error) ||
            !applyBodyAuthority(node, motion, error))
        {
            return false;
        }
        if (shape == NewEntity.plane)
        {
            EntityEdit edit;
            edit.transform = true;
            edit.translation = node.translation;
            edit.rotation = node.rotation;
            edit.scale = [10, 1, 10];
            if (!writeEntityEdit(node.prefabPath, node.localId, edit, error))
            {
                return false;
            }
        }
        if (visual && !showHostScene(node.prefabPath, error))
        {
            return false;
        }
        recordModeler("Add " ~ name, before);
        showStatus(addedPhysicsStatus(name, motion));
        reloadComposition(node.prefabPath, localId, CompositionNodeKind.entity);
        return true;
    }

    /// Shows the host scene in the game when a physics shape is added and the domain is not already shown.
    private bool showHostScene(string prefabPath, out string error)
    {
        ProjectComposition current = readProjectComposition(projects.openProjectPath());
        size_t prefab = size_t.max;
        foreach (index, node; current.nodes)
        {
            if (node.kind == CompositionNodeKind.prefab && node.prefabPath == prefabPath)
            {
                prefab = index;
                break;
            }
        }
        if (prefab == size_t.max)
        {
            return true;
        }
        string host;
        foreach (node; current.nodes)
        {
            if (node.kind == CompositionNodeKind.component && node.name == "bluelava.scene.instance" &&
                current.nodes[node.parent].parent == prefab)
            {
                host = node.localId;
                break;
            }
        }
        if (host.length == 0)
        {
            return true;
        }
        size_t entity = size_t.max;
        foreach (index, node; current.nodes)
        {
            if (node.kind == CompositionNodeKind.entity && node.localId == host &&
                node.prefabPath == prefabPath)
            {
                entity = index;
                break;
            }
        }
        if (entity == size_t.max || sceneShown(current, entity))
        {
            return true;
        }
        size_t domain = compositionDomain(current, entity);
        if (domain != size_t.max && domainShowsScene(current, domain))
        {
            return true;
        }
        size_t view, index;
        bool existing = entityComponent(current, entity, sceneViewComponentType, view);
        bool written = existing ?
            writeComponentProperty(current.nodes[entity].prefabPath, host, current.nodes[view].componentIndex,
                "enabled", JSONValue(true), error) :
            appendComponent(current.nodes[entity].prefabPath, host,
                newSceneView(isMenuDomain(current.manifestPath, current.nodes[entity].domainIdentifier)),
                index, error);
        if (!written || !placeEntitiesInScene(current.nodes[entity].prefabPath, host, error) ||
            !ensureManifestCapability(current.manifestPath, "bluelava.scene.presentation", error))
        {
            return false;
        }
        lightWorldScene();
        return true;
    }

    /// The index of the property whose editor `identifier` names, or `size_t.max`.
    private size_t propertyIndex(string identifier)
    {
        import std.algorithm.searching : startsWith;

        if (!identifier.startsWith(modelerPropertyPrefix))
        {
            return size_t.max;
        }
        string rest = identifier[modelerPropertyPrefix.length .. $];
        ptrdiff_t dot = rest.indexOf('.');
        try
        {
            size_t index = (dot < 0 ? rest : rest[0 .. dot]).to!size_t;
            return index < propertyKeys.length ? index : size_t.max;
        }
        catch (Exception)
        {
            return size_t.max;
        }
    }

    /// Writes property `index` of the selected component from its editor, through the undo history,
    /// and shows the result in the viewport. A value that cannot be read is put back.
    private void commitComponentProperty(size_t index, double checkboxValue = double.nan, ulong choice = 0)
    {
        import std.json : JSONException, parseJSON;
        import std.math : isNaN;

        if (index >= propertyKeys.length || selectedNode >= composition.nodes.length)
        {
            return;
        }
        CompositionNode node = composition.nodes[selectedNode];
        string key = propertyKeys[index];
        string name = propertyNames[index];
        JSONValue value;
        string problem;
        final switch (propertyKinds[index])
        {
            case PropertyEditor.checkbox:
                double checked = checkboxValue;
                if (isNaN(checked))
                {
                    cast(void) ui.value(ui.findControl(propertyFieldIdentifier(index)), checked);
                }
                value = JSONValue(checked != 0);
                break;
            case PropertyEditor.number:
                double number;
                if (!readNumber(propertyFieldIdentifier(index), number))
                {
                    problem = name ~ " must be a number.";
                    break;
                }
                value = propertyNumber(number);
                break;
            case PropertyEditor.text:
                value = JSONValue(fieldText(propertyFieldIdentifier(index)));
                break;
            case PropertyEditor.vector:
                JSONValue[] numbers;
                foreach (element; 0 .. propertyWidths[index])
                {
                    double number;
                    if (!readNumber(propertyFieldIdentifier(index, element), number))
                    {
                        problem = name ~ " must be numbers.";
                        break;
                    }
                    numbers ~= propertyNumber(number);
                }
                value = JSONValue(numbers);
                break;
            case PropertyEditor.json:
                try
                {
                    value = parseJSON(fieldText(propertyFieldIdentifier(index)));
                }
                catch (JSONException)
                {
                    problem = name ~ " must be valid JSON.";
                }
                break;
            case PropertyEditor.choice:
                if (choice == 0 || choice > propertyChoices[index].length)
                {
                    return;
                }
                value = JSONValue(propertyChoices[index][choice - 1]);
                break;
        }
        bool audioSource = node.name == audioSourceComponentType;
        if (!problem.length && (node.name == effectsType || node.name == lightType))
        {
            auto preview = parseJSON(node.properties.type == JSONType.object ? node.properties.toString() : "{}");
            preview.object[key] = value;
            problem = appearanceProblem(node.name, preview);
        }
        bool motion = node.name == physicsBodyComponentType && key == "motion";
        if (!problem.length && motion && (value.type != JSONType.integer || value.integer < 0 ||
            value.integer > cast(long) PhysicsMotion.kinematicBody))
            problem = "Choose motion 0 (static), 1 (dynamic) or 2 (kinematic).";
        if (problem.length == 0 && audioSource)
        {
            string reason = audioSourceProblem(key, value);
            problem = reason.length == 0 ? null : name ~ " " ~ reason ~ ".";
        }
        if (problem.length == 0 && node.name == sceneMaterialComponentType && key.startsWith("baseColor") &&
            !(value.type == JSONType.integer ? value.integer >= 0 && value.integer <= 1 :
                value.type == JSONType.float_ && value.floating >= 0 && value.floating <= 1))
        {
            problem = "A color channel must be from 0 to 1.";
        }
        if (problem.length == 0 && node.name == physicsColliderComponentType)
        {
            JSONValue preview = parseJSON(node.properties.type == JSONType.object ? node.properties.toString() : `{}`);
            preview.object[key] = value;
            string reason = physicsColliderProblem(colliderFromProperties(preview));
            if (reason == "needs a collision resource")
            {
                auto resource = "resource" in preview.object;
                if (resource !is null && resource.type == JSONType.string && resource.str.length != 0)
                {
                    reason = null;
                }
            }
            problem = reason.length == 0 ? null : name ~ " " ~ reason ~ ".";
        }
        if (problem.length != 0)
        {
            showStatus(problem);
            propertyNotice = problem;
            showInspector();
            return;
        }
        if (value == propertyValues[index])
        {
            return;
        }
        FileState[] before = modelerSnapshot();
        string error;
        if ((audioSource && !enableManifestAudio(composition.manifestPath, error)) ||
            !writeComponentProperty(node.prefabPath, node.localId, node.componentIndex, key, value, error) ||
            (motion && !applyBodyAuthority(composition.nodes[node.parent], cast(PhysicsMotion) value.integer, error)))
        {
            if (motion) restoreAttachment(before);
            showStatus(error);
            showInspector();
            return;
        }
        recordModeler("Edit " ~ name, before);
        showStatus("Saved " ~ name ~ " in " ~ baseName(node.prefabPath) ~ ".");
        // The viewport presents the prefab files again, so a changed mount or scene shows at once.
        reloadComposition(node.prefabPath, node.localId, CompositionNodeKind.component, node.componentIndex);
    }

    private bool readNumber(string identifier, out double value)
    {
        string text = fieldText(identifier).strip;
        if (text.length == 0)
        {
            return false;
        }
        try
        {
            value = text.to!double;
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    // --- Input ---

    private string inputHistoryKey()
    {
        return "input:" ~ inputDocument.path;
    }

    private string relativeInput(string path)
    {
        import std.path : relativePath;
        return relativePath(path, composition.sourceRoot).replace("\\", "/");
    }

    /// Lists the project's input definition files and reads the open one again, or opens the first.
    private void refreshInput()
    {
        bool open = projects.openProjectPath().length != 0;
        inputFiles = open ? projectInputFiles(composition.sourceRoot) : null;
        inputConsumerSources = open ? readInputConsumers(projects.openProjectPath()) : null;
        UiDropdownItem[] items;
        foreach (index, file; inputFiles)
        {
            items ~= UiDropdownItem(index + 1, 0, index + 1, file);
        }
        UiControlHandle list = ui.findControl(inputFileIdentifier);
        cast(void) ui.setDropdownItems(list, items);
        cast(void) ui.setVisible(list, items.length != 0);
        cast(void) ui.setEnabled(ui.findControl(inputAddContextIdentifier), open);
        string keep = inputDocument is null ? null : inputDocument.path;
        foreach (file; inputFiles)
        {
            if (buildPath(composition.sourceRoot, file) == keep)
            {
                openInputFile(file);
                return;
            }
        }
        openInputFile(inputFiles.length == 0 ? null : inputFiles[0]);
    }

    /// Shows the input definition file `file`, relative to the project's source folder. The selected
    /// row stays selected when the same file is read again.
    private void openInputFile(string file)
    {
        if (inputListening)
        {
            cancelInputListen(null);
        }
        string previous = inputDocument is null ? null : inputDocument.path;
        string error;
        inputDocument = file.length == 0 ? null : InputDocument.load(buildPath(composition.sourceRoot, file), error);
        if (inputDocument is null || inputDocument.path != previous)
        {
            inputSelected = size_t.max;
        }
        applyingFields = true;
        scope (exit) applyingFields = false;
        foreach (index, listed; inputFiles)
        {
            if (listed == file)
            {
                cast(void) ui.selectDropdownItem(ui.findControl(inputFileIdentifier), index + 1);
            }
        }
        showInput(inputSelected, error);
    }

    /// Shows the open file with row `selected` selected.
    private void showInput(size_t selected, string problem = null)
    {
        applyingFields = true;
        scope (exit) applyingFields = false;
        InputNode[] nodes = inputDocument is null ? null : inputDocument.nodes;
        string[] labels;
        foreach (node; nodes)
        {
            labels ~= node.parent.to!string ~ " " ~ node.label;
        }
        UiControlHandle tree = ui.findControl(inputTreeIdentifier);
        if (labels != inputRowLabels)
        {
            foreach_reverse (index; 0 .. inputRowLabels.length)
            {
                cast(void) ui.removeCollectionItem(tree, inputIdBase + index + 1);
            }
            foreach (index, node; nodes)
            {
                UiCollectionItem item;
                item.id = inputIdBase + index + 1;
                item.parentId = node.parent == size_t.max ? 0 : inputIdBase + node.parent + 1;
                item.text = node.label;
                cast(void) ui.insertCollectionItem(tree, item);
            }
            foreach (index, node; nodes)
            {
                if (node.kind != InputNodeKind.binding)
                {
                    cast(void) ui.expandCollectionItem(tree, inputIdBase + index + 1, true);
                }
            }
            inputRowLabels = labels;
        }
        inputSelected = selected < nodes.length ? selected : nodes.length == 0 ? size_t.max : 0;
        if (inputSelected != size_t.max)
        {
            cast(void) ui.selectCollectionItem(tree, inputIdBase + inputSelected + 1, true);
            cast(void) ui.scrollCollectionToItem(tree, inputIdBase + inputSelected + 1);
        }
        bool editable = problem.length == 0;
        cast(void) ui.setEnabled(ui.findControl(inputAddContextIdentifier),
            editable && composition.nodes.length != 0);
        cast(void) ui.setEnabled(ui.findControl(inputAddActionIdentifier),
            editable && inputDocument !is null && inputDocument.contextOf(inputSelected) != size_t.max);
        cast(void) ui.setEnabled(ui.findControl(inputAddBindingIdentifier), inputActionRow() != size_t.max);
        cast(void) ui.setEnabled(ui.findControl(inputListenIdentifier),
            editable && inputDocument !is null && inputDocument.listenMember(inputSelected).length != 0);
        cast(void) ui.setEnabled(ui.findControl(inputCancelListenIdentifier), inputListening);
        cast(void) ui.setEnabled(ui.findControl(inputDeleteIdentifier), inputSelected != size_t.max);
        showInputSettings(problem);
        showInputConsumers();
        refreshControllerTest();
    }

    /// The action row that a new key goes to: the selected one, or the selected binding's.
    private size_t inputActionRow()
    {
        if (inputDocument is null || inputSelected >= inputDocument.nodes.length)
        {
            return size_t.max;
        }
        InputNode node = inputDocument.nodes[inputSelected];
        return node.kind == InputNodeKind.action ? inputSelected :
            node.kind == InputNodeKind.binding ? node.parent : size_t.max;
    }

    /// Shows the selected row's settings and what is wrong with it. Editors that still fit are
    /// filled in place, so a field that was just clicked keeps the keyboard.
    private void showInputSettings(string problem)
    {
        bool selected = inputDocument !is null && inputSelected < inputDocument.nodes.length;
        InputSetting[] settings = selected ? inputDocument.settings(inputSelected) : null;
        string[] notes = problem.length != 0 ? [problem] : selected ? inputDocument.notes(inputSelected) : null;
        setField(inputSelectionIdentifier, !selected ? "Nothing is selected." :
            ["Context", "Action", "Binding"][inputDocument.nodes[inputSelected].kind]);
        bool same = settings.length == inputSettings.length && notes == inputNotes;
        foreach (index, setting; settings)
        {
            same = same && setting.key == inputSettings[index].key && setting.kind == inputSettings[index].kind &&
                setting.choices == inputSettings[index].choices;
        }
        inputSettings = settings;
        if (!same)
        {
            foreach (row; inputNoteRows ~ inputSettingRows)
            {
                cast(void) ui.destroyControl(row);
            }
            inputNoteRows = null;
            inputSettingRows = null;
            inputNotes = notes;
            UiControlHandle parent = ui.findControl(inputSettingsIdentifier);
            UiControlHandle row;
            UiFailure failure;
            foreach (index, note; notes)
            {
                if (ui.createControl(parent, inspectorLines(inputNotePrefix ~ index.to!string, note, 280), row,
                    failure) == UiStatus.success)
                {
                    inputNoteRows ~= row;
                }
            }
            foreach (index, setting; settings)
            {
                UiDropdownItem[] items;
                foreach (position, caption; setting.captions)
                {
                    items ~= UiDropdownItem(position + 1, 0, position + 1, caption);
                }
                if (ui.createControl(parent, componentPropertyEditor(index, setting.key, setting.value, setting.kind,
                    setting.label, items, inputSettingPrefix), row, failure) == UiStatus.success)
                {
                    inputSettingRows ~= row;
                }
            }
        }
        foreach (index, setting; settings)
        {
            string identifier = inputSettingPrefix ~ index.to!string;
            if (setting.kind == PropertyEditor.choice)
            {
                foreach (position, choice; setting.choices)
                {
                    if (choice == setting.value.str)
                    {
                        cast(void) ui.selectDropdownItem(ui.findControl(identifier), position + 1);
                    }
                }
            }
            else if (setting.kind == PropertyEditor.checkbox)
            {
                setChecked(identifier, setting.value.boolean);
            }
            else
            {
                setField(identifier, setting.kind == PropertyEditor.text ? setting.value.str :
                    setting.kind == PropertyEditor.number && setting.value.type == JSONType.float_ ?
                    formatPropertyNumber(setting.value.floating) : setting.value.toString());
            }
        }
    }

    /// Shows what triggers the selected action and what in the game reacts to it. Without a consumer
    /// that works, offers the way to connect one.
    private void showInputConsumers()
    {
        size_t row = inputActionRow();
        UiControlDescription[] groups;
        inputConsumers = null;
        inputConnectTargets = null;
        inputConnectScripts = null;
        if (row != size_t.max)
        {
            string action = inputDocument.identifierOf(row);
            size_t contextRow = inputDocument.contextOf(row);
            string context = contextRow == size_t.max ? null : inputDocument.identifierOf(contextRow);
            inputConsumers = inputActionConsumers(inputConsumerSources, action, context);
            string[] controls;
            foreach (node; inputDocument.nodes)
            {
                if (node.kind == InputNodeKind.binding && node.parent == row)
                {
                    controls ~= node.label.replace("  (conflict)", "");
                }
            }
            groups ~= inputInspectorGroup("designer.input.triggers", "Triggered by", controls.length == 0 ?
                "No key, button or stick yet. Choose Add binding." : controls.join(", "));
            groups ~= inputConsumerGroups(action, context);
        }
        string shown;
        void describe(const UiControlDescription item)
        {
            shown ~= item.identifier ~ "\n" ~ item.text ~ "\n";
            foreach (choice; item.dropdownItems)
            {
                shown ~= choice.label ~ "\n";
            }
            foreach (child; item.children)
            {
                describe(child);
            }
        }
        foreach (group; groups)
        {
            describe(group);
        }
        if (shown == inputConsumersShown)
        {
            return;
        }
        inputConsumersShown = shown;
        if (inputConsumerList.isValid())
        {
            cast(void) ui.destroyControl(inputConsumerList);
            inputConsumerList = UiControlHandle.init;
        }
        if (groups.length == 0)
        {
            return;
        }
        UiControlDescription list = {
            kind: UiControlKind.column,
            identifier: inputConsumerListIdentifier,
            gap: 8,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            children: groups,
        };
        UiFailure failure;
        if (ui.createControl(ui.findControl(inputConsumersIdentifier), list, inputConsumerList, failure) !=
            UiStatus.success)
        {
            inputConsumerList = UiControlHandle.init;
            inputConsumersShown = null;
            showStatus(failure.describe());
            return;
        }
        if (inputConnectTargets.length != 0)
        {
            cast(void) ui.selectDropdownItem(ui.findControl(inputConnectTargetIdentifier), suggestedInputTarget() + 1);
            cast(void) ui.selectDropdownItem(ui.findControl(inputConnectScriptIdentifier), suggestedInputScript());
        }
    }

    private UiControlDescription[] inputConsumerGroups(string action, string context)
    {
        size_t working;
        size_t known;
        UiControlDescription[] confirmed;
        UiControlDescription[] possible;
        foreach (index, consumer; inputConsumers)
        {
            known += consumer.known;
            working += consumer.known && consumer.blocked.length == 0;
            if (consumer.known)
            {
                confirmed ~= inputConsumerCard(index, consumer);
            }
            else
            {
                possible ~= inputConsumerCard(index, consumer);
            }
        }
        UiControlDescription[] groups;
        if (known != 0)
        {
            groups ~= inputInspectorGroup("designer.input.used", "Used by", working != 0 ?
                "These react to the action in the game." :
                "The action is named here, but nothing receives it yet.", confirmed);
        }
        if (possible.length != 0)
        {
            groups ~= inputInspectorGroup("designer.input.unclear", known != 0 ? "May also be used by" :
                "Use cannot be determined", known != 0 ? "Designer cannot tell without running the game." :
                "Nothing names this action where Designer can follow it, but these may read it.", possible);
        }
        if (inputConsumers.length == 0)
        {
            groups ~= inputInspectorGroup("designer.input.unused", "Not used",
                "No script, cutscene or native module in this project reads this action. Its keys and buttons are " ~
                "saved, but nothing happens in the game when they are pressed.");
        }
        string elsewhere = sameInputAction(action, context);
        if (elsewhere.length != 0)
        {
            groups ~= inputInspectorGroup("designer.input.same-name", "Same name elsewhere", elsewhere);
        }
        if (working == 0)
        {
            groups ~= inputConnectGroup(action);
        }
        return groups;
    }

    private UiControlDescription inputConsumerCard(size_t index, const InputActionConsumer consumer)
    {
        enum size_t shownTargets = 3;
        string identifier = inputConsumerPrefix ~ index.to!string;
        UiControlDescription[] buttons;
        if (consumer.scriptRelative.length != 0)
        {
            buttons ~= inputInspectorButton(identifier ~ ".open", "Open " ~ consumer.label,
                "Open " ~ consumer.scriptRelative ~ " on the Script page");
        }
        foreach (position, target; consumer.targets)
        {
            if (position < shownTargets)
            {
                string name = target.kind == ScriptAttachmentKind.entity ? target.label["Entity: ".length .. $] :
                    target.label;
                buttons ~= inputInspectorButton(identifier ~ ".target." ~ position.to!string, "Show " ~ name,
                    "Select " ~ target.label ~ " in the Domain Modeler");
            }
        }
        string text = consumer.detail;
        if (consumer.targets.length > shownTargets)
        {
            text ~= " Attached to " ~ consumer.targets.length.to!string ~ " targets. The first " ~
                shownTargets.to!string ~ " are listed.";
        }
        if (consumer.blocked.length != 0)
        {
            text ~= " " ~ consumer.blocked;
        }
        return inputInspectorGroup(identifier, consumer.label, text, buttons);
    }

    /// Says where else the project defines `action`, or null. The game keeps one action per name.
    private string sameInputAction(string action, string context)
    {
        string[] places;
        foreach (file; inputFiles)
        {
            string path = buildPath(composition.sourceRoot, file);
            string error;
            if (path == inputDocument.path)
            {
                continue;
            }
            InputDocument other = InputDocument.load(path, error);
            if (other is null)
            {
                continue;
            }
            foreach (row, node; other.nodes)
            {
                if (node.kind == InputNodeKind.action && other.identifierOf(row) == action)
                {
                    size_t owner = other.contextOf(row);
                    places ~= (owner == size_t.max ? "no context" : "the context " ~ other.identifierOf(owner)) ~
                        " (" ~ file ~ ")";
                }
            }
        }
        return places.length == 0 ? null : "The action " ~ action ~ " is also in " ~ places.join(" and ") ~
            ". The game treats actions with one name as the same action, so a script that reads it reacts in " ~
            "each of these contexts unless it checks the event's context.";
    }

    /// The way from an action without a consumer to a target and a script for it.
    private UiControlDescription inputConnectGroup(string action)
    {
        string projectPath = projects.openProjectPath();
        inputConnectTargets = listScriptAttachmentTargets(projectPath);
        UiDropdownItem[] targets;
        foreach (index, target; inputConnectTargets)
        {
            targets ~= UiDropdownItem(index + 1, 0, index + 1, target.label);
        }
        UiDropdownItem[] scripts = [UiDropdownItem(1, 0, 1, "New script...")];
        foreach (script; findProjectScripts(projectPath))
        {
            if (!script.buildScript && !script.embeddedDocument)
            {
                inputConnectScripts ~= script;
                ulong id = inputConnectScripts.length + 1;
                scripts ~= UiDropdownItem(id, 0, id, script.label);
            }
        }
        if (targets.length == 0)
        {
            return inputInspectorGroup("designer.input.connect", "Connect it",
                "Add an entity in the Domain Modeler first, then attach a script to it that reads this action.");
        }
        return inputInspectorGroup("designer.input.connect", "Connect it",
            "Choose what should react and the script that makes it. In the script, read the action with " ~
            inputActionCall(action) ~ ". Save it, then choose Attach.", [
            inputInspectorChoice(inputConnectTargetIdentifier, "What reacts", targets),
            inputInspectorButton(inputConnectShowIdentifier, "Show target", "Select it in the Domain Modeler"),
            inputInspectorChoice(inputConnectScriptIdentifier, "Script", scripts),
            inputInspectorButton(inputConnectOpenIdentifier, "Continue on Script page",
                "Open or create the script with this target chosen under Attach target"),
        ]);
    }

    private string inputActionCall(string action)
    {
        string kind;
        foreach (setting; inputDocument.settings(inputActionRow()))
        {
            if (setting.key == "valueKind")
            {
                kind = setting.value.str;
            }
        }
        string argument = "(\"" ~ action ~ "\")";
        return kind == "scalar" ? "input_action_value" ~ argument : kind == "digital" ? "input_action_active" ~ argument :
            "input_action_x" ~ argument ~ " and input_action_y" ~ argument;
    }

    /// The entity selected in the Domain Modeler, or else the first entity.
    private size_t suggestedInputTarget()
    {
        size_t first = size_t.max;
        size_t entity = compositionEntity(composition, selectedNode);
        foreach (index, target; inputConnectTargets)
        {
            if (target.kind != ScriptAttachmentKind.entity)
            {
                continue;
            }
            first = first == size_t.max ? index : first;
            if (entity != size_t.max && composition.nodes[entity].prefabPath == target.prefabPath &&
                composition.nodes[entity].localId == target.localId)
            {
                return index;
            }
        }
        return first == size_t.max ? 0 : first;
    }

    /// The script that already names the action but does not receive it, or a new one.
    private ulong suggestedInputScript()
    {
        foreach (consumer; inputConsumers)
        {
            foreach (index, script; inputConnectScripts)
            {
                if (consumer.known && script.relative.replace("\\", "/") == consumer.scriptRelative)
                {
                    return index + 2;
                }
            }
        }
        return 1;
    }

    private void connectInputAction()
    {
        ulong target = layoutChoice(inputConnectTargetIdentifier);
        ulong script = layoutChoice(inputConnectScriptIdentifier);
        if (target == 0 || target > inputConnectTargets.length)
        {
            showStatus("Choose what should react to the action.");
            return;
        }
        requestedScriptStep = "Read the action with " ~ inputActionCall(inputDocument.identifierOf(inputActionRow())) ~
            ", save the script, then choose Attach.";
        requestedScriptTarget = inputConnectTargets[target - 1].label;
        if (script >= 2 && script - 2 < inputConnectScripts.length)
        {
            cast(void) openScriptAt(inputConnectScripts[script - 2].relative, 0);
            return;
        }
        if (unsavedScript(null)) return;
        showScriptPage();
        beginNewScript();
    }

    // Links from other editors and Go to Definition retain their save-first
    // behavior. Direct selection in the script list can switch between buffers.
    private bool unsavedScript(string relative)
    {
        if (!scriptDirty || openScript.relative.replace("\\", "/") == relative)
            return false;
        showStatus("Save " ~ openScript.relative ~ " on the Script page first. It has unsaved changes.");
        return true;
    }

    /// Shows a module's page and its button as chosen.
    private void openModule(string identifier)
    {
        if (moduleGroup.isValid())
        {
            cast(void) ui.selectInGroup(moduleGroup, ui.findControl(identifier));
        }
        cast(void) showModule(identifier);
    }

    /// Shows the script editor, which belongs to the Flow Editor's module.
    private void showScriptPage()
    {
        if (moduleGroup.isValid())
        {
            cast(void) ui.selectInGroup(moduleGroup, ui.findControl(moduleScriptIdentifier));
        }
        showPage(scriptPageIdentifier);
    }

    /// Opens what a step of the flow was read from: its screen, or its domain.
    private void openFlowNode(const FlowNode node, string control)
    {
        if (node.kind == FlowNodeKind.domain)
        {
            openModule(moduleModelerIdentifier);
            return;
        }
        foreach (index, file; uiFiles)
        {
            if ("project/game/" ~ file != node.relative)
            {
                continue;
            }
            if (uiDocument is null || relativeInterfacePath(uiDocument.path) != file)
            {
                openInterfaceFile(index);
            }
            string wanted = control.length != 0 || node.kind == FlowNodeKind.screen ? control :
                node.id[node.id.lastIndexOf('/') + 1 .. $];
            foreach (row, ref item; uiDocument is null ? null : uiDocument.nodes)
            {
                if (wanted.length != 0 && item.identifier == wanted)
                {
                    selectInterfaceRow(row, false);
                    break;
                }
            }
            openModule(moduleDesignerIdentifier);
            return;
        }
        if (node.relative.length != 0)
        {
            showStatus("This comes from " ~ node.relative ~ ".");
        }
    }

    /// Writes what the Flow Editor changes, with the UI Designer's documents and edit history.
    private final class FlowEdits : FlowEditing
    {
        InterfaceDocument open(string relative, out string error)
        {
            // While another page is shown its fields may be in use.
            if (shownPage == flowPageIdentifier)
            {
                commitInterfaceFields();
            }
            return InterfaceDocument.load(buildNormalizedPath(projects.openProjectPath(), relative), error);
        }

        bool save(InterfaceDocument document, string label, out string error)
        {
            FileState before = FileState.capture(document.path);
            if (!document.save(error))
            {
                return false;
            }
            if (!ensureScreenOwner(document, error))
            {
                string ignored;
                before.restore(ignored);
                return false;
            }
            recordFlow("ui:" ~ document.path, label, [before]);
            if (uiDocument !is null && uiDocument.path == document.path)
            {
                reloadInterface();
            }
            showStatus("Saved " ~ relativeInterfacePath(document.path) ~ ".");
            return true;
        }

        ButtonAction[] actions(InterfaceDocument document)
        {
            return projectButtonActions(interfaceSourceRoot(), relativeInterfacePath(document.path), uiFiles);
        }

        string[] targets(InterfaceDocument document, string kind, out string[] labels)
        {
            return flowActionTargetOptions(document, kind, labels);
        }

        string advice(InterfaceDocument document, size_t row)
        {
            foreach (index; 0 .. document.buttonActionCount(row))
            {
                string kind = document.buttonAction(row, index).kind;
                string missing = actionIsSessionFlow(kind) ? sessionActionAdvice(document, row, kind) : null;
                if (missing.length != 0)
                {
                    return missing;
                }
            }
            return null;
        }

        void newScreen()
        {
            beginNewInterface();
        }

        string startup()
        {
            string error;
            return readStartupInterface(projects.openProjectPath(), error);
        }

        bool setStartup(string relative, out string error)
        {
            string project = projects.openProjectPath();
            string manifest = buildPath(interfaceSourceRoot(), "manifest.json");
            string resource = relative.length == 0 ? null :
                interfaceResource(interfaceSourceRoot(), relative["project/game/".length .. $], error);
            FileState before = FileState.capture(manifest);
            if (error.length != 0 || !writeStartupInterface(project, resource, error))
            {
                return false;
            }
            // The Domain Modeler edits the same file, so the edit belongs in its history.
            recordFlow(composition.manifestPath.length == 0 ? "modeler:" ~ manifest : modelerHistoryKey(),
                resource.length == 0 ? "Clear the startup screen" : "Change the startup screen", [before]);
            refreshStartupInterface();
            showStatus(resource.length == 0 ? "No screen opens when the game starts." :
                "The game starts with " ~ resource["content://@ui:".length .. $] ~ ".");
            return true;
        }

        bool saveNotes(string text, string label, out string error)
        {
            string path = FlowNotes.file(interfaceSourceRoot());
            FileState before = FileState.capture(path);
            FileState after = FileState(path, true, text);
            try
            {
                mkdirRecurse(dirName(path));
            }
            catch (Exception failure)
            {
                error = failure.msg;
                return false;
            }
            if (!after.restore(error))
            {
                return false;
            }
            recordFlow("flow:" ~ path, label, [before]);
            return true;
        }

        void say(string message)
        {
            showStatus(message);
        }
    }

    private void recordFlow(string key, string label, const FileState[] before)
    {
        if (history(key).record(label, before, false, true))
        {
            // What was undone in another file cannot come back after a new edit.
            foreach (edits; histories)
            {
                if (edits.flowStep(false) != 0)
                {
                    edits.clearRedo();
                }
            }
        }
    }

    /// The history with the latest edit of the Flow Editor, or the earliest one that was undone.
    private EditHistory flowHistory(bool backward)
    {
        EditHistory found;
        ulong best;
        foreach (edits; histories)
        {
            ulong order = edits.flowStep(backward);
            if (order != 0 && (found is null || (backward ? order > best : order < best)))
            {
                found = edits;
                best = order;
            }
        }
        return found;
    }

    /// The Flow Editor's page, for tests and for the program's end.
    FlowPanel flow()
    {
        return flowPanel;
    }

    /// Opens the project-relative script `relative` in the Script Editor and selects `line`, unless it is 0.
    private bool openScriptAt(string relative, size_t line)
    {
        relative = relative.replace("\\", "/");
        if (unsavedScript(relative)) return false;
        ulong found;
        foreach (pass; 0 .. 2)
        {
            foreach (id, script; scriptsById)
            {
                if (script.relative.replace("\\", "/") == relative)
                {
                    found = id;
                }
            }
            if (found != 0)
            {
                break;
            }
            refreshScripts();
        }
        if (found == 0)
        {
            showStatus("Missing script: " ~ relative);
            return false;
        }
        if (!scriptDirty)
        {
            openListedScript(found);
        }
        else
        {
            refreshScriptAttachments();
        }
        cast(void) ui.selectCollectionItem(ui.findControl(scriptListIdentifier), found, true);
        showScriptPage();
        if (line != 0 && !scriptReadOnly)
        {
            string text = fieldText(scriptEditorIdentifier);
            size_t start;
            foreach (skipped; 1 .. line)
            {
                ptrdiff_t end = text[start .. $].indexOf('\n');
                if (end < 0)
                {
                    break;
                }
                start += end + 1;
            }
            ptrdiff_t length = text[start .. $].indexOf('\n');
            size_t end = length < 0 ? text.length : start + length;
            auto editor = ui.findControl(scriptEditorIdentifier);
            cast(void) ui.setTextSelection(editor, start, end);
            cast(void) ui.focusControl(editor);
            editorCaret = end;
            refreshScriptAssist();
        }
        return true;
    }

    /// Selects the row of `target` in the Domain Modeler.
    private void showScriptTarget(const ScriptAttachmentTarget target)
    {
        foreach (row, node; composition.nodes)
        {
            bool matches;
            final switch (target.kind)
            {
                case ScriptAttachmentKind.game:
                    matches = node.kind == CompositionNodeKind.manifest;
                    break;
                case ScriptAttachmentKind.domain:
                    matches = node.kind == CompositionNodeKind.domain &&
                        node.domainIdentifier == target.domainIdentifier;
                    break;
                case ScriptAttachmentKind.entity:
                    matches = node.kind == CompositionNodeKind.entity && node.prefabPath == target.prefabPath &&
                        node.localId == target.localId;
                    break;
            }
            if (matches)
            {
                openModule(moduleModelerIdentifier);
                selectNode(row, true);
                return;
            }
        }
        showStatus(target.label ~ " is not in the Domain Modeler. Add its prefab to a domain first.");
    }

    /// Follows a link of the consumer list. True when `identifier` is one.
    private bool openInputConsumer(string identifier)
    {
        if (!identifier.startsWith(inputConsumerPrefix))
        {
            return false;
        }
        foreach (index, consumer; inputConsumers)
        {
            string prefix = inputConsumerPrefix ~ index.to!string;
            if (identifier == prefix ~ ".open")
            {
                cast(void) openScriptAt(consumer.scriptRelative, consumer.line);
                return true;
            }
            foreach (position, target; consumer.targets)
            {
                if (identifier == prefix ~ ".target." ~ position.to!string)
                {
                    showScriptTarget(target);
                    return true;
                }
            }
        }
        return true;
    }

    /// Makes an edit of the open file undoable. `change` returns whether it changed the file and the
    /// row to select. The manifest lists the file from its first edit on. False when nothing changed.
    private bool changeInput(string label, string done, scope bool delegate(out size_t, out string) change)
    {
        FileState[] before = captureFiles([inputDocument.path]);
        size_t selected = inputSelected;
        string error;
        if (!registerInputDefinition(composition.manifestPath, inputDocument.identifier(), error) ||
            !change(selected, error))
        {
            openInputFile(relativeInput(inputDocument.path));
            showStatus(error);
            return false;
        }
        listedInputs[composition.manifestPath] = inputDocument.identifier();
        cast(void) history(inputHistoryKey()).record(label, before);
        showInput(selected);
        showStatus(done);
        return true;
    }

    private void commitInputSetting(size_t index, JSONValue value)
    {
        InputSetting setting = inputSettings[index];
        if (value == setting.value)
        {
            return;
        }
        InputNode node = inputDocument.nodes[inputSelected];
        bool renamed = setting.key == "identifier" && node.kind != InputNodeKind.binding;
        changeInput("Edit " ~ setting.label, "Saved " ~ setting.label ~ " in " ~ baseName(inputDocument.path) ~ "." ~
            (renamed ? " Scripts that use the old identifier need the new one." : ""),
            (out size_t selected, out string error) {
                bool changed = inputDocument.set(inputSelected, setting.key, value, error);
                selected = changed ? inputDocument.nodeOf(node.kind, node.index) : inputSelected;
                return changed;
            });
    }

    private void addInputContext()
    {
        if (inputDocument is null)
        {
            string path = buildPath(composition.sourceRoot, "input", "controls.json");
            string error;
            if (!createInputFile(path, "controls", error))
            {
                showStatus(error);
                return;
            }
            refreshInput();
            if (inputDocument is null)
            {
                return;
            }
        }
        changeInput("Add context", "Added a context. Give it actions with Add action.",
            (out size_t selected, out string error) => inputDocument.addContext(selected, error));
    }

    /// Handles the Input page. True when handled.
    private bool handleInputEvent(const UiEvent event)
    {
        if (event.controlIdentifier == inputTreeIdentifier)
        {
            if (event.kind == UiEventKind.collectionSelectionChanged && !applyingFields &&
                event.itemId > inputIdBase && event.itemId - inputIdBase != inputSelected + 1)
            {
                if (inputListening)
                {
                    cancelInputListen(null);
                }
                showInput(cast(size_t)(event.itemId - inputIdBase - 1));
            }
            return true;
        }
        if (event.controlIdentifier == inputFileIdentifier)
        {
            if (event.kind == UiEventKind.dropdownSelectionChanged && !applyingFields && event.itemId != 0 &&
                event.itemId <= inputFiles.length &&
                (inputDocument is null || relativeInput(inputDocument.path) != inputFiles[event.itemId - 1]))
            {
                openInputFile(inputFiles[event.itemId - 1]);
            }
            return true;
        }
        if (event.controlIdentifier.startsWith(inputSettingPrefix))
        {
            size_t index = size_t.max;
            try
            {
                index = event.controlIdentifier[inputSettingPrefix.length .. $].to!size_t;
            }
            catch (Exception)
            {
                return true;
            }
            if (applyingFields || index >= inputSettings.length)
            {
                return true;
            }
            InputSetting setting = inputSettings[index];
            bool left = event.kind == UiEventKind.focusLost || event.kind == UiEventKind.activated;
            if (setting.kind == PropertyEditor.checkbox && event.kind == UiEventKind.checkboxChanged)
            {
                commitInputSetting(index, JSONValue(event.value != 0));
            }
            else if (setting.kind == PropertyEditor.choice && event.kind == UiEventKind.dropdownSelectionChanged &&
                event.itemId != 0 && event.itemId <= setting.choices.length)
            {
                commitInputSetting(index, JSONValue(setting.choices[event.itemId - 1]));
            }
            else if (setting.kind == PropertyEditor.text && left)
            {
                commitInputSetting(index, JSONValue(fieldText(event.controlIdentifier)));
            }
            else if (setting.kind == PropertyEditor.number && left)
            {
                double number;
                if (readNumber(event.controlIdentifier, number))
                {
                    commitInputSetting(index, propertyNumber(number));
                }
                else
                {
                    showInputSettings(null);
                    showStatus(setting.label ~ " must be a number.");
                }
            }
            return true;
        }
        if (event.kind != UiEventKind.activated)
        {
            return false;
        }
        if (openInputConsumer(event.controlIdentifier))
        {
            return true;
        }
        switch (event.controlIdentifier)
        {
            case inputConnectShowIdentifier:
                ulong target = layoutChoice(inputConnectTargetIdentifier);
                if (target != 0 && target <= inputConnectTargets.length)
                {
                    showScriptTarget(inputConnectTargets[target - 1]);
                }
                return true;
            case inputConnectOpenIdentifier:
                connectInputAction();
                return true;
            case inputAddContextIdentifier:
                if (projects.openProjectPath().length != 0)
                {
                    addInputContext();
                }
                return true;
            case inputAddActionIdentifier:
                if (inputDocument !is null && inputDocument.contextOf(inputSelected) != size_t.max)
                {
                    changeInput("Add action", "Added an action. Give it a key with Add key.",
                        (out size_t selected, out string error) =>
                            inputDocument.addAction(inputDocument.contextOf(inputSelected), selected, error));
                }
                return true;
            case inputAddBindingIdentifier:
                if (inputActionRow() != size_t.max)
                {
                    changeInput("Add binding",
                        "Added a binding. Choose a key, mouse button or controller control, or press Listen.",
                        (out size_t selected, out string error) =>
                            inputDocument.addBinding(inputActionRow(), selected, error));
                }
                return true;
            case inputListenIdentifier:
                startInputListen();
                return true;
            case inputCancelListenIdentifier:
                cancelInputListen("Stopped listening.");
                return true;
            case inputDeleteIdentifier:
                if (inputDocument !is null && inputSelected < inputDocument.nodes.length)
                {
                    size_t above = inputDocument.nodes[inputSelected].parent;
                    string removed;
                    if (changeInput("Delete", null, (out size_t selected, out string error) {
                        selected = above;
                        return inputDocument.remove(inputSelected, removed, error);
                    }))
                    {
                        showStatus("Deleted the " ~ removed ~ ". Press Ctrl+Z to undo.");
                    }
                }
                return true;
            default:
                return false;
        }
    }

    /// Starts capture of the next key, mouse button or controller control for the selected binding.
    private void startInputListen()
    {
        if (editInput is null)
        {
            showStatus("Listening needs the Designer's input devices.");
            return;
        }
        if (inputDocument is null || inputDocument.listenMember(inputSelected).length == 0)
        {
            showStatus("Select a binding before listening.");
            return;
        }
        InputCaptureRequest request;
        request.action = inputDocument.identifierOf(inputSelected);
        request.bindingIdentifier = request.action;
        request.allowKeyboard = true;
        request.allowMouse = true;
        request.allowController = true;
        request.captureModifiers = true;
        request.applyImmediately = false;
        InputFailure failure;
        if (editInput.beginBindingCapture(request, failure) != InputStatus.success)
        {
            showStatus(failure.describe());
            return;
        }
        inputListening = true;
        cast(void) ui.setEnabled(ui.findControl(inputCancelListenIdentifier), true);
        showStatus("Press a key, mouse button or controller control. Escape or Cancel stops listening.");
    }

    /// Stops an active Listen without changing the binding.
    private void cancelInputListen(string message)
    {
        if (editInput !is null)
        {
            editInput.cancelBindingCapture();
        }
        inputListening = false;
        cast(void) ui.setEnabled(ui.findControl(inputCancelListenIdentifier), false);
        if (message.length != 0)
        {
            showStatus(message);
        }
    }

    /// Applies a finished capture and refreshes the controller test while the Input page is shown.
    void pollInput()
    {
        tickTimeline();
        mixer.poll();
        if (viewport !is null && selectedNode < composition.nodes.length &&
            composition.nodes[selectedNode].name == "bluelava.scene.mount")
        {
            string status = viewport.meshStatus(compositionEntity(composition, selectedNode));
            if (fieldText(modelerDetailsIdentifier) != status)
                setField(modelerDetailsIdentifier, status);
            cast(void) ui.setVisible(ui.findControl(modelerDetailsIdentifier), status.length != 0);
        }
        flowPanel.poll();
        checkNavigationSource();
        bool menuOpen = ui.isDropdownOpen(ui.findControl(buildMenuIdentifier));
        if (menuOpen != buildMenuOpen)
        {
            buildMenuOpen = menuOpen;
            updateViewportVisibility();
        }
        if (inputListening && editInput !is null)
        {
            auto capture = editInput.bindingCaptureState();
            if (capture.state == InputCaptureState.captured)
            {
                string control = capture.capturedControl.control;
                if (control.length == 0)
                {
                    control = canonicalControlName(capture.capturedControl.deviceClass,
                        capture.capturedControl.controlKind, capture.capturedControl.meaning,
                        capture.capturedControl.nativeCode);
                }
                inputListening = false;
                cast(void) ui.setEnabled(ui.findControl(inputCancelListenIdentifier), false);
                size_t row = inputSelected;
                changeInput("Listen", "Bound " ~ inputControlCaption(control) ~ ".",
                    (out size_t selected, out string error) {
                        bool changed = inputDocument.applyCapture(row, control, capture.modifiers, error);
                        selected = changed ? inputDocument.nodeOf(InputNodeKind.binding,
                            inputDocument.nodes[row].index) : row;
                        return changed;
                    });
            }
            else if (capture.state == InputCaptureState.cancelled)
            {
                cancelInputListen("Stopped listening.");
            }
            else if (capture.state == InputCaptureState.timedOut)
            {
                cancelInputListen("Listening timed out.");
            }
        }
        if (shownPage == inputPageIdentifier)
        {
            refreshControllerTest();
        }
    }

    /// Shows connected controllers and the live value of each button, stick and trigger.
    private void refreshControllerTest()
    {
        import std.format : format;
        string text;
        if (editInput is null)
        {
            text = "Controller testing needs the Designer's input devices.";
        }
        else
        {
            size_t found;
            foreach (device; editInput.devices())
            {
                if (device.classification != InputDeviceClassification.controller)
                {
                    continue;
                }
                ++found;
                text ~= (device.name.length == 0 ? "Controller" : device.name) ~ "\n";
                foreach (control; editInput.deviceControls(device.handle))
                {
                    double value;
                    if (!editInput.controlState(device.handle, control.index, value))
                    {
                        continue;
                    }
                    string caption = control.logicalName.length == 0 ? control.kind.to!string :
                        control.logicalName;
                    text ~= "  " ~ caption ~ "  " ~ format("%.2f", value) ~ "\n";
                }
            }
            if (found == 0)
            {
                text = "No controller is connected. Plug one in, then press its buttons or move its sticks.";
            }
        }
        if (text != inputControllerTest)
        {
            inputControllerTest = text;
            setField(inputControllerTestIdentifier, text);
        }
    }

    // --- Undo and redo ---

    private EditHistory history(string key)
    {
        if (auto found = key in histories)
        {
            return *found;
        }
        auto created = new EditHistory();
        histories[key] = created;
        return created;
    }

    /// The files a Domain Modeler edit can change: the manifest and every prefab file.
    private FileState[] modelerSnapshot()
    {
        string[] paths = [composition.manifestPath];
        foreach (node; composition.nodes)
        {
            if (node.kind == CompositionNodeKind.prefab)
            {
                paths ~= node.prefabPath;
            }
        }
        return captureFiles(paths);
    }

    private string modelerHistoryKey()
    {
        return "modeler:" ~ composition.manifestPath;
    }

    private void recordModeler(string label, const FileState[] before)
    {
        if (composition.manifestPath.length != 0)
        {
            recordResources(history(modelerHistoryKey()), label, before, resources);
        }
    }

    /// The history the page shown undoes, or null.
    private EditHistory pageHistory()
    {
        if (shownPage == modelerPageIdentifier && composition.manifestPath.length != 0)
        {
            return history(modelerHistoryKey());
        }
        if (shownPage == designerPageIdentifier && uiDocument !is null)
        {
            return history("ui:" ~ uiDocument.path);
        }
        if (shownPage == inputPageIdentifier && inputDocument !is null)
        {
            return history(inputHistoryKey());
        }
        return null;
    }

    /// Undoes the latest edit of the page shown: its files are written back as they were, and the
    /// page shows them again. False when there was nothing to undo.
    bool undo()
    {
        auto painter = cast(TilePainter) viewport;
        if (shownPage == modelerPageIdentifier && painter !is null &&
            (editedTiles !is null || painter.undoTileStroke()))
            return true;
        return step(true);
    }

    /// Redoes the latest undone edit of the page shown.
    bool redo()
    {
        auto painter = cast(TilePainter) viewport;
        if (shownPage == modelerPageIdentifier && painter !is null &&
            (editedTiles !is null || painter.redoTileStroke()))
            return true;
        return step(false);
    }

    private bool changeAsset(string action)
    {
        bool back = action == assetUndo;
        bool again = action == assetRedo;
        AssetPlan plan = back ? (assetPast.length ? assetPast[$-1] : AssetPlan.init) :
            again ? (assetFuture.length ? assetFuture[$-1] : AssetPlan.init) : pendingAsset;
        if (!plan.ready || plan.root != interfaceSourceRoot() || (!back && !again &&
            (plan.query != fieldText(assetQuery).strip ||
             (!plan.deleting && plan.destination != fieldText(assetDestination).strip))))
        {
            setField(assetReport, back || again ? "No matching edit." : "Preview the change first.");
            return false;
        }
        bool unsaved;
        foreach (document; scriptDocuments)
            unsaved = unsaved || document.dirty;
        if (uiDirty || unsaved || timelineOpen)
        {
            setField(assetReport, "Save pending edits and close the timeline first.");
            return false;
        }
        string error;
        if (!applyAsset(plan, back, error))
        {
            setField(assetReport, error);
            return false;
        }
        pendingAsset = AssetPlan.init;
        foreach (edits; histories) plan.protectHistory(edits);
        if (back)
        {
            assetPast = assetPast[0 .. $-1];
            assetFuture ~= plan;
        }
        else
        {
            assetFuture = again ? assetFuture[0 .. $-1] : null;
            assetPast ~= plan;
            if (assetPast.length > EditHistory.limit) assetPast = assetPast[1 .. $].dup;
        }
        string path = back ? plan.source : plan.destination;
        setField(assetQuery, path);
        setField(assetDestination, "");
        refreshComposition();
        if (uiDocument !is null) reloadInterface();
        refreshInterfaces();
        refreshInput();
        setField(assetReport, (back ? "Undid " : again ? "Redid " : "Applied ") ~
            (plan.deleting ? "deletion of " ~ plan.source : plan.source ~ " → " ~ plan.destination) ~ error);
        return true;
    }

    private void recordScript()
    {
        if (applyingFields || scriptDocument is null) return;
        ScriptRevision revision;
        revision.text = fieldText(scriptEditorIdentifier);
        cast(void) ui.getTextSelection(ui.findControl(scriptEditorIdentifier), revision.anchor, revision.caret);
        scriptDocument.record(revision);
        cast(void) ui.setEnabled(ui.findControl(scriptSaveIdentifier), scriptDirty);
    }

    private bool scriptHistoryFocused()
    {
        return shownPage == scriptPageIdentifier && editFieldIdentifier == scriptEditorIdentifier &&
            scriptDocument !is null;
    }

    private bool stepScript(bool backward)
    {
        if (!scriptHistoryFocused() || !scriptDocument.canStep(backward))
            return false;
        if (backward) --scriptDocument.index;
        else ++scriptDocument.index;
        displayScript(scriptDocument.current);
        refreshScriptAssist();
        highlightEditor();
        return true;
    }

    private void displayScript(ScriptRevision revision)
    {
        applyingFields = true;
        scope (exit) applyingFields = false;
        editorCaret = revision.caret;
        setField(scriptEditorIdentifier, revision.text);
        cast(void) ui.setTextSelection(ui.findControl(scriptEditorIdentifier), revision.anchor, revision.caret);
        cast(void) ui.setEnabled(ui.findControl(scriptSaveIdentifier), scriptDirty);
    }

    private bool step(bool backward)
    {
        if (shownPage == scriptPageIdentifier) return stepScript(backward);
        // A field being typed in keeps Ctrl+Z for itself, and the Modeler's fields write when they
        // lose focus; the UI Designer's are written here, so the undo starts from what is shown.
        if (shownPage == designerPageIdentifier)
        {
            commitInterfaceFields();
        }
        EditHistory edits = shownPage == flowPageIdentifier ? flowHistory(backward) : pageHistory();
        string label;
        string error;
        const(string)[] changing = edits is null ? null : edits.nextPaths(backward);
        if (edits is null || !(backward ? edits.undo(label, error) : edits.redo(label, error)))
        {
            showStatus(error.length != 0 ? error : backward ? "Nothing to undo." : "Nothing to redo.");
            return false;
        }
        if (shownPage == modelerPageIdentifier)
        {
            // The Modeler puts back the whole manifest, also from before the Input page was used.
            if (auto listed = composition.manifestPath in listedInputs)
            {
                string problem;
                if (!registerInputDefinition(composition.manifestPath, *listed, problem))
                {
                    showStatus(problem);
                    return false;
                }
            }
            refreshSceneFiles(changing);
            reloadComposition(null, null, CompositionNodeKind.manifest);
            if (buildState.open)
            {
                readBuildDefinitions();
                showBuild();
                pushBuild();
            }
        }
        else if (shownPage == inputPageIdentifier)
        {
            openInputFile(relativeInput(inputDocument.path));
        }
        else
        {
            if (uiDocument !is null && !exists(uiDocument.path))
            {
                // The edit that was undone had created the file.
                uiDocument = null;
                uiDirty = false;
            }
            if (uiDocument !is null)
            {
                reloadInterface();
            }
            refreshInterfaces();
            if (shownPage == flowPageIdentifier)
            {
                flowPanel.refresh(projects.openProjectPath());
            }
        }
        showStatus((backward ? "Undid " : "Redid ") ~ label ~ ".");
        return true;
    }

    /// Makes the viewport read scene files again that were written back.
    private void refreshSceneFiles(const(string)[] paths)
    {
        string root = buildPath(composition.sourceRoot, "scene") ~ "/";
        string[] resources;
        foreach (path; paths)
            if (path.replace("\\", "/").startsWith(root.replace("\\", "/")))
                resources ~= "content://@scene:" ~ path[root.length .. $].replace("\\", "/");
        if (viewport !is null && resources.length)
            viewport.refreshResources(resources);
    }

    /// Reads the open interface file again after undo or redo, keeping the selected row.
    private void reloadInterface()
    {
        string loadError;
        InterfaceDocument loaded = InterfaceDocument.load(uiDocument.path, loadError);
        if (loaded is null)
        {
            showStatus(loadError);
            return;
        }
        size_t keep = uiSelected;
        size_t[] restored;
        if (uiRows.length > 1)
        {
            foreach (row; uiRows)
            {
                auto id = uiDocument.nodes[row].identifier;
                auto next = id.length ? loaded.findIdentifier(id) : size_t.max;
                if (next != size_t.max) restored ~= next;
                if (row == uiSelected) keep = next;
            }
            if (restored.length && !restored.canFind(keep)) keep = restored[$-1];
        }
        uiDocument = loaded;
        uiDirty = false;
        showInterface(keep < loaded.nodes.length ? keep : loaded.nodes.length == 0 ? size_t.max : 0, restored);
    }

    /// The transform field with the keyboard focus, or null.
    private string transformField;

    /// Shows `transform` in the Property Inspector. The field being edited shows its complete number.
    private void showTransformFields(bool shown, EntityTransform transform)
    {
        double[3][3] numbers = transformNumbers(transform);
        foreach (group, fields; transformFields)
        {
            foreach (axis, identifier; fields)
            {
                double value = numbers[group][axis];
                string text = !shown ? "" : identifier == transformField ? completeNumber(value) : fieldNumber(value);
                if (fieldText(identifier) != text)
                {
                    setField(identifier, text);
                }
            }
        }
        if (shown)
        {
            showCompleteNumber();
        }
    }

    /// The angles typed for each rotation. A rotation is saved as a quaternion, which gives back other
    /// angles for the same direction, such as -179.75 for 180.25.
    private double[3][double[4]] typedRotations;

    /// The numbers of the transform fields, in the order of `transformFields`. Rotations read back
    /// from a quaternion are rounded to hide the error of the conversion.
    private double[3][3] transformNumbers(const EntityTransform transform)
    {
        import std.math : round;
        if (auto typed = transform.rotation in typedRotations)
        {
            return [transform.translation, *typed, transform.scale];
        }
        double[3] euler = quaternionToEulerDegrees(transform.rotation);
        foreach (ref angle; euler)
        {
            angle = round(angle * 1e9) / 1e9;
        }
        return [transform.translation, euler, transform.scale];
    }

    /// Shows a number being edited that is too wide for its field in place of the selection's name,
    /// above the fields.
    private void showCompleteNumber()
    {
        static immutable string[3] names = ["Position", "Rotation°", "Scale"];
        string line = compositionLabel(composition.nodes[selectedNode]);
        foreach (group, fields; transformFields)
        {
            foreach (axis, identifier; fields)
            {
                if (identifier == transformField && !fitsTransformField(fieldText(identifier)))
                {
                    line = names[group] ~ " " ~ ["X", "Y", "Z"][axis] ~ ": " ~ fieldText(identifier);
                }
            }
        }
        if (fieldText(modelerSelectionIdentifier) != line)
        {
            setField(modelerSelectionIdentifier, line);
        }
    }

    /// Shows the complete number of a transform field that gained the focus, unless its text was
    /// already changed, or the short form of one that lost it. Leaves the other fields alone, because
    /// the next one can already hold new text.
    private void showTransformFocus(string identifier, bool focused)
    {
        transformField = focused ? identifier : null;
        if (selectedNode >= composition.nodes.length ||
            composition.nodes[selectedNode].kind != CompositionNodeKind.entity)
        {
            return;
        }
        double[3][3] numbers = transformNumbers(nodeTransform(composition.nodes[selectedNode]));
        foreach (group, fields; transformFields)
        {
            foreach (axis, field; fields)
            {
                double value = numbers[group][axis];
                string text = focused ? completeNumber(value) : fieldNumber(value);
                if (field == identifier && fieldText(field) != text &&
                    (!focused || fieldText(field) == fieldNumber(value)))
                {
                    setField(field, text);
                }
            }
        }
        showCompleteNumber();
    }

    private static bool isTransformField(string identifier)
    {
        foreach (fields; transformFields)
        {
            if (fields[].canFind(identifier))
            {
                return true;
            }
        }
        return false;
    }

    /// The Property Inspector's position, rotation and scale fields, by axis.
    private static immutable string[3][3] transformFields = [
        [modelerXIdentifier, modelerYIdentifier, modelerZIdentifier],
        [modelerRotationXIdentifier, modelerRotationYIdentifier, modelerRotationZIdentifier],
        [modelerScaleXIdentifier, modelerScaleYIdentifier, modelerScaleZIdentifier],
    ];

    private static EntityTransform nodeTransform(const CompositionNode node)
    {
        EntityTransform transform;
        transform.translation = node.translation;
        transform.rotation = node.rotation;
        transform.scale = node.scale;
        return transform;
    }

    private bool isInspectorField(string identifier)
    {
        return identifier == modelerEntityIdentifier || isTransformField(identifier);
    }

    /// Writes the Property Inspector's entity name and transform to the selected entity's prefab
    /// file, and moves the entity in the viewport. A field that is not a number is restored.
    private void saveInspector()
    {
        if (selectedNode >= composition.nodes.length ||
            composition.nodes[selectedNode].kind != CompositionNodeKind.entity)
        {
            return;
        }
        CompositionNode* node = &composition.nodes[selectedNode];
        if (node.prefabPath.length == 0)
        {
            return;
        }
        EntityEdit edit;
        string name = fieldText(modelerEntityIdentifier).strip;
        if (name.length != 0 && name != node.name)
        {
            edit.rename = true;
            edit.name = name;
        }
        EntityTransform current = nodeTransform(*node);
        EntityTransform transform = current;
        double[3][3] shown = transformNumbers(current);
        double[3][3] numbers = shown;
        if (!readTransformFields(numbers))
        {
            showStatus("Position, rotation and scale must be numbers.");
            showInspector();
            return;
        }
        transform.translation = numbers[0];
        transform.scale = numbers[2];
        if (numbers[1] != shown[1])
        {
            transform.rotation = eulerDegreesToQuaternion(numbers[1]);
            typedRotations[transform.rotation] = numbers[1];
        }
        if (transform != current)
        {
            edit.transform = true;
            edit.translation = transform.translation;
            edit.rotation = transform.rotation;
            edit.scale = transform.scale;
        }
        if (!edit.rename && !edit.transform)
        {
            return;
        }
        string error;
        FileState[] before = modelerSnapshot();
        if (!writeEntityEdit(node.prefabPath, node.localId, edit, error) ||
            (edit.transform && !syncBodyPose(node.prefabPath, node.localId, edit.translation, edit.rotation, error)))
        {
            showStatus(error);
            showInspector();
            return;
        }
        recordModeler(edit.rename ? "Rename " ~ node.name : "Edit the transform of " ~ node.name, before);
        if (edit.rename)
        {
            node.name = name;
            UiCollectionItem item;
            item.id = hierarchyRows[selectedNode].id;
            item.parentId = node.parent == size_t.max ? 0 : hierarchyRows[node.parent].id;
            item.text = compositionLabel(*node);
            hierarchyRows[selectedNode].text = item.text;
            cast(void) ui.updateCollectionItem(ui.findControl(modelerHierarchyIdentifier), item);
            setField(modelerSelectionIdentifier, item.text);
            if (viewport !is null)
            {
                viewport.setName(selectedNode, name);
            }
            if (timelineOpen)
                showTimeline(false);
        }
        if (edit.transform)
        {
            node.hasTransform = true;
            if (navigationDraft !is null) invalidateNavigation();
            node.translation = transform.translation;
            node.rotation = transform.rotation;
            node.scale = transform.scale;
            if (viewport !is null)
            {
                viewport.setTransform(selectedNode, transform);
            }
        }
        showStatus("Saved " ~ baseName(node.prefabPath) ~ ".");
    }

    /// Reads the transform fields into `numbers`, which holds the current ones. A field at rest that
    /// shows its current number leaves it alone, so the short form never replaces the saved precision.
    private bool readTransformFields(ref double[3][3] numbers)
    {
        foreach (group, fields; transformFields)
        {
            foreach (axis, identifier; fields)
            {
                bool atRest = identifier != transformField;
                if (atRest && fieldText(identifier).strip == fieldNumber(numbers[group][axis]))
                {
                    continue;
                }
                if (!readNumber(identifier, numbers[group][axis]))
                {
                    return false;
                }
            }
        }
        return true;
    }

    private bool readNumbers(const string[3] identifiers, ref double[3] values)
    {
        foreach (axis; 0 .. 3)
        {
            string text = fieldText(identifiers[axis]).strip;
            if (text.length == 0)
            {
                return false;
            }
            try
            {
                values[axis] = text.to!double;
            }
            catch (Exception)
            {
                return false;
            }
        }
        return true;
    }

    private void showPreviewFields(size_t entity, string[] parts)
    {
        auto list = ui.findControl(previewFields);
        foreach_reverse (index; 0 .. previewValues.length)
            cast(void) ui.removeCollectionItem(list, previewFieldBase + index + 1);
        previewValues = null;
        ulong add(string text, ulong parent = 0, ulong part = 0)
        {
            UiCollectionItem row;
            previewValues ~= text;
            if (part)
            {
                import bluelava.sulfur.native : SULFUR_UI_ITEM_CHECKBOX, SULFUR_UI_ITEM_CHECKED;
                row.flags = SULFUR_UI_ITEM_CHECKBOX | SULFUR_UI_ITEM_CHECKED;
                row.value = part;
            }
            row.id = previewFieldBase + previewValues.length;
            row.parentId = parent;
            row.text = text;
            cast(void) ui.insertCollectionItem(list, row);
            return row.id;
        }
        auto owner = composition.nodes[entity];
        add("ID  " ~ owner.localId);
        if (parts.length)
        {
            ulong group = add("Mesh visibility (" ~ parts.length.to!string ~ ")");
            foreach (index, name; parts)
                add(name, group, index + 1);
            if (parts.length <= 2)
                cast(void) ui.expandCollectionItem(list, group, true);
        }
        foreach (node; composition.nodes)
        {
            if (node.parent != entity || node.kind != CompositionNodeKind.component)
                continue;
            ulong group = add(compositionLabel(node));
            foreach (property; componentProperties(node.name, node.properties, owner.sceneHost.length != 0))
            {
                import bluelava.designer.json_text : compactJson;
                string label = property.label.length ? property.label : propertyDisplayName(property.key);
                string value = property.value.type == JSONType.string ? property.value.str :
                    property.value.type == JSONType.float_ ? formatPropertyNumber(property.value.floating) :
                    compactJson(property.value);
                add(label ~ "  " ~ value, group);
            }
            cast(void) ui.expandCollectionItem(list, group, true);
        }
    }

    private string selectedModelResource()
    {
        size_t entity = compositionEntity(composition, selectedNode);
        size_t index;
        if (entity == size_t.max ||
            (!entityComponent(composition, entity, sceneMountComponentType, index) &&
             !entityComponent(composition, entity, sceneInstanceComponentType, index)))
        {
            return null;
        }
        auto properties = composition.nodes[index].properties;
        auto scene = properties.type == JSONType.object ? "scene" in properties : null;
        if (scene is null || scene.type != JSONType.string)
        {
            return null;
        }
        string path = scene.str;
        return path.startsWith("content://@scene:") || path.startsWith("game://@scene:") ||
            path.startsWith("@scene:") ? path : null;
    }

    private void beginModelImport(ModelImport model, bool adding)
    {
        pendingModel = model;
        addingModel = adding;
        setChecked(modelImportDialog ~ ".refresh", model.refreshDependencies);
        cast(void) ui.setEnabled(ui.findControl(modelImportDialog ~ ".choose"), !adding);
        openDialog(modelImportDialog);
        previewModelImport();
    }

    private void previewModelImport()
    {
        enum id = modelImportDialog;
        auto model = pendingModel;
        auto list = ui.findControl(id ~ ".tree");
        while (modelRows)
        {
            cast(void) ui.removeCollectionItem(list, modelRows--);
        }
        ulong add(string text, ulong parent = 0)
        {
            UiCollectionItem row;
            row.id = ++modelRows;
            row.parentId = parent;
            row.text = text;
            cast(void) ui.insertCollectionItem(list, row);
            return row.id;
        }
        void group(string label, string[] names, bool expand = false)
        {
            ulong parent = add(label ~ " (" ~ names.length.to!string ~ ")");
            foreach (index, name; names)
            {
                add(name.length ? name : "Unnamed " ~ (index + 1).to!string, parent);
            }
            if (expand)
            {
                cast(void) ui.expandCollectionItem(list, parent, true);
            }
        }
        auto apply = ui.findControl(id ~ ".apply");
        cast(void) ui.setEnabled(apply, false);
        setField(id ~ ".source", !model.source.length ? "No source linked" :
            (exists(model.source) ? "" : "Source missing: ") ~ model.source);
        try
        {
            string[] placements;
            foreach (placement; model.placements())
            {
                placements ~= placement.name ~ " (" ~ placement.localId ~ ") in prefab " ~ placement.prefab;
            }
            setField(id ~ ".target", model.resource() ~ "   ·   " ~ (placements.length == 0 ? "No placements yet" :
                "Updates " ~ placements.length.to!string ~ (placements.length == 1 ? " placement" : " placements")));
            if (placements.length)
            {
                group("Placements to update", placements, true);
            }
            model.refreshDependencies = isChecked(id ~ ".refresh");
            model.prepare();
        }
        catch (Exception ex)
        {
            setField(id ~ ".status", ex.msg);
            return;
        }
        if (model.warnings.length)
        {
            group("Reference warnings", model.warnings, true);
        }
        auto inventory = model.inventory;
        ulong root = add("Hierarchy (" ~ inventory.nodes.length.to!string ~ ")");
        ulong[] rows = new ulong[inventory.nodes.length];
        foreach (index; 0 .. rows.length)
        {
            size_t[] chain;
            size_t current = index;
            while (current < rows.length && !rows[current])
            {
                rows[current] = root;
                chain ~= current;
                current = inventory.parents[current];
            }
            ulong parent = current < rows.length ? rows[current] : root;
            foreach_reverse (node; chain)
            {
                string name = inventory.nodes[node];
                parent = rows[node] = add(name.length ? name : "Node " ~ (node + 1).to!string, parent);
            }
        }
        cast(void) ui.expandCollectionItem(list, root, true);
        group("Meshes", inventory.meshes);
        group("Animation clips", inventory.clips);
        group("Dependencies", model.dependencies);
        setField(id ~ ".status", model.warnings.length ? "Review unresolved references before applying." :
            "Ready to import. Placement settings stay unchanged.");
        cast(void) ui.setEnabled(apply, true);
    }

    private void applyModelImport()
    {
        auto model = pendingModel;
        if (model is null)
        {
            return;
        }
        auto transaction = beginResourceEdit();
        scope (exit) endImport(transaction);
        try
        {
            foreach (file; model.outputPaths) transaction.watch(file);
            model.apply();
        }
        catch (Exception ex)
        {
            setField(modelImportDialog ~ ".status", ex.msg);
            cast(void) ui.setEnabled(ui.findControl(modelImportDialog ~ ".apply"), false);
            return;
        }
        if (viewport !is null)
        {
            string[] changed = ["content://" ~ model.resource()];
            string folder = "content://" ~ model.dependencyPrefix();
            foreach (dependency; model.dependencies)
            {
                changed ~= folder ~ dependency;
            }
            viewport.refreshResources(changed);
        }
        closeDialog(modelImportDialog);
        pendingModel = null;
        if (addingModel)
        {
            confirmAddEntity(model.resource());
            return;
        }
        transaction.finish(resources, null);
        reloadComposition(null, null, CompositionNodeKind.entity);
        showStatus("Reimported " ~ model.resource() ~ "." ~
            (model.warnings.length ? " " ~ model.warnings[0] : ""));
    }

    private void showSurface(PreviewMaterial graph, string path = null)
    {
        import std.format : format;
        import std.math : round;
        fillingSurface = true;
        scope (exit) fillingSurface = false;
        surfaceGraph = graph;
        openedSurface = path;
        string name = path.length ? stripExtension(baseName(path)) : "material";
        if (graph.output != SurfaceOutput.pbr && name.startsWith("surface-")) name = name[8 .. $];
        setField(surfaceName, name);
        string rgb = "#";
        foreach (channel; graph.color) rgb ~= format!"%02X"(cast(uint) round(channel * 255));
        setField(surfaceColor, rgb);
        setField(surfaceTexture, graph.texture);
        cast(void) ui.selectDropdownItem(ui.findControl(surfaceSection), graph.section + 2);
        cast(void) ui.selectDropdownItem(ui.findControl(surfaceOutput), cast(ulong) graph.output + 1);
        cast(void) ui.setValue(ui.findControl(surfaceRoughness), graph.roughness * 100);
        cast(void) ui.setValue(ui.findControl(surfaceMetallic), graph.metallic * 100);
        cast(void) ui.setValue(ui.findControl(surfaceGain), graph.gain * 100);
        enableSurfaceInputs();
    }

    private void enableSurfaceInputs()
    {
        bool lit = surfaceGraph.output == SurfaceOutput.pbr;
        setField(surfaceFlow, lit ? "Mesh maps × Color → PBR (roughness, metallic)" :
            surfaceGraph.output == SurfaceOutput.add ? "Texture + (Color × Gain) → Unlit" :
            "Texture × (Color × Gain) → Unlit");
        foreach (id; [surfaceRoughness, surfaceMetallic])
            cast(void) ui.setEnabled(ui.findControl(id), lit);
        cast(void) ui.setEnabled(ui.findControl(surfaceGain), !lit);
    }

    private void reopenSurface(size_t entity, EntityPreview preview)
    {
        UiDropdownItem[] items = [UiDropdownItem(1, 0, 1, "All sections")];
        foreach (i; 0 .. preview.previewSectionCount())
            items ~= UiDropdownItem(i + 2, 0, i + 2, "Section " ~ i.to!string);
        cast(void) ui.setDropdownItems(ui.findControl(surfaceSection), items);
        showSurface(PreviewMaterial.init);
        foreach (type; [surfaceShaderType, sceneMaterialComponentType])
        {
            size_t index;
            if (!entityComponent(composition, entity, type, index)) continue;
            auto properties = composition.nodes[index].properties;
            bool shader = type == surfaceShaderType;
            string field = shader ? "shader" : "surface";
            if (properties.type != JSONType.object || !(field in properties))
            {
                if (!shader) setField(surfaceColor, baseColorText(properties));
                continue;
            }
            string resource = properties[field].str;
            string prefix = shader ? surfaceShaderPrefix : surfaceAssetPrefix;
            if (!resource.startsWith(prefix)) continue;
            string file = resource[prefix.length .. $];
            if (file != baseName(file) || file.canFind("..")) continue;
            string path = shader ? buildPath(composition.sourceRoot, "shader", "surface-" ~ file ~ ".json") :
                buildPath(composition.sourceRoot, "asset", "materials", file);
            PreviewMaterial graph;
            string error;
            if (readPreviewMaterial(path, graph, error))
            {
                if ("section" in properties) graph.section = cast(int) properties["section"].integer;
                showSurface(graph, path);
                string problem = preview.previewMaterial(&graph);
                setField(previewStatus, problem.length ? problem : "Editing " ~ baseName(path));
            }
            else setField(previewStatus, error);
            break;
        }
    }

    private void updateSurface(EntityPreview preview, string action)
    {
        import std.exception : enforce;
        try
        {
            float[4] rgb;
            string hex = fieldText(surfaceColor).strip;
            enforce(hex.length == 7 && parseColor(hex, rgb), "Color input needs #RRGGBB.");
            surfaceGraph.color[] = rgb[0 .. 3];
            surfaceGraph.texture = fieldText(surfaceTexture).strip;
            surfaceGraph.validate();
            string status = preview.previewMaterial(&surfaceGraph);
            setField(previewStatus, status.length ? status : "Previewing material. Save to keep changes.");
            if (status.length || (action != surfaceSave && action != surfaceCopy)) return;
            size_t entity = compositionEntity(composition, selectedNode);
            enforce(entity < composition.nodes.length, "Select an entity to save its material.");
            auto resource = saveSurface(composition, entity, surfaceGraph, fieldText(surfaceName).strip,
                action == surfaceCopy, openedSurface, (FileState[] before) => recordModeler("Save material", before));
            endEntityPreview();
            closeDialog(previewDialog);
            viewport.refreshResources([resource]);
            refreshComposition();
            showStatus("Saved " ~ resource);
        }
        catch (Exception ex) { setField(previewStatus, ex.msg); }
    }

    private void beginEntityPreview()
    {
        size_t entity = compositionEntity(composition, selectedNode);
        if (entity == size_t.max || previewOpen || openModals.length != 0)
            return;
        auto preview = cast(EntityPreview) viewport;
        previewAudio = entityAudio(composition, entity);
        setField(previewName, composition.nodes[entity].name ~ "    /    " ~ composition.nodes[entity].prefabIdentifier);
        string[] parts;
        previewClips = null;
        bool visual = preview !is null && preview.beginPreview(previewClips, parts);
        showPreviewFields(entity, parts);
        bool sound = preview !is null && previewAudio.resource.length != 0;
        chosenClip = previewClips.length ? previewClips[0] : null;
        UiDropdownItem[] items;
        foreach (index, clip; previewClips)
            items ~= UiDropdownItem(index + 1, 0, index + 1, clip);
        if (!items.length)
            items ~= UiDropdownItem(1, 0, 1, "No animation clips");
        else if (sound)
        {
            previewClips ~= cast(string) null;
            items ~= UiDropdownItem(previewClips.length, 0, previewClips.length, "Sound only");
        }
        auto list = ui.findControl(previewClip);
        cast(void) ui.setDropdownItems(list, items);
        cast(void) ui.selectDropdownItem(list, 1);
        cast(void) ui.setEnabled(list, previewClips.length != 0);
        foreach (id; [previewLoad, previewReset])
            cast(void) ui.setEnabled(ui.findControl(id), parts.length != 0);
        foreach (id; [previewGrid, previewSolo, previewFrame])
            cast(void) ui.setEnabled(ui.findControl(id), visual);
        foreach (id; [previewPlay, previewStop, previewLoop])
            cast(void) ui.setEnabled(ui.findControl(id), sound || previewClips.length != 0);
        cast(void) ui.setEnabled(ui.findControl(previewSound), sound);
        setChecked(previewGrid, false);
        setChecked(previewSolo, visual);
        setChecked(previewLoop, previewAudio.looping);
        setChecked(previewSound, sound);
        setField(previewStatus, visual ? "Drag to orbit or pan. Scroll to zoom. Changes are temporary." :
            sound ? "Play the attached audio source." : "Fields only. No scene or sound available.");
        if (visual) reopenSurface(entity, preview);
        foreach (id; [surfaceCopy, surfaceSave])
            cast(void) ui.setEnabled(ui.findControl(id), parts.length != 0);
        particleMode = particleRunning = particlePaused = false;
        cast(void) ui.setVisible(ui.findControl(previewMainPanel), true);
        cast(void) ui.setVisible(ui.findControl(particlePanel), false);
        cast(void) ui.selectDropdownItem(ui.findControl(previewMode), 1);
        cast(void) ui.setEnabled(ui.findControl(fx ~ "restart"), visual && cast(ParticlePreview) viewport !is null);
        previewOpen = true;
        if (ui.openModal(ui.findControl(previewDialog)) != UiStatus.success)
            endEntityPreview();
    }

    private void endEntityPreview()
    {
        if (!previewOpen)
            return;
        stopParticlePreview();
        particleDraft = ParticleEffect.init;
        previewOpen = particleMode = false;
        if (auto preview = cast(EntityPreview) viewport)
            preview.endPreview(composition);
    }

    private void showParticleDraft(ParticleEffect effect, string name)
    {
        fillingParticles = true;
        scope (exit) fillingParticles = false;
        particleDraft = effect;
        particleShape = effect.shape;
        foreach (i, shape; particleShapes)
            if (shape == particleShape) cast(void) ui.selectDropdownItem(ui.findControl(fx ~ "shape"), i + 1);
        foreach (key; particleFields) setField(fx ~ key, effect.field(key));
        setField(fx ~ "name", name);
        setField(fx ~ "pause", "Pause");
        foreach (id; ["pause", "stop"]) cast(void) ui.setEnabled(ui.findControl(fx ~ id), false);
    }

    private ParticleEffect readParticleDraft()
    {
        auto next = ParticleEffect(parseJSON(particleDraft.properties.toString()));
        next.properties["shape"] = particleShape;
        foreach (key; particleFields)
        {
            string value = fieldText(fx ~ key).strip;
            if (value != particleDraft.field(key)) next.setField(key, value);
        }
        next.validate(composition.sourceRoot);
        return next;
    }

    private void stopParticlePreview()
    {
        if (particleRunning)
            if (auto target = cast(ParticlePreview) viewport)
                target.particles(ParticleAction.stop, ParticleEffect.init);
        particleRunning = particlePaused = false;
        setField(fx ~ "pause", "Pause");
        foreach (id; ["pause", "stop"]) cast(void) ui.setEnabled(ui.findControl(fx ~ id), false);
    }

    private void runParticlePreview(ParticleAction action)
    {
        import std.exception : enforce;
        auto target = cast(ParticlePreview) viewport;
        enforce(target !is null, "A live scene viewport is required.");
        auto effect = readParticleDraft();
        auto error = target.particles(action, effect);
        enforce(!error.length, error);
        particleRunning = true;
        if (action != ParticleAction.change) particlePaused = action == ParticleAction.pause;
        foreach (id; ["pause", "stop"]) cast(void) ui.setEnabled(ui.findControl(fx ~ id), true);
        setField(fx ~ "pause", particlePaused ? "Resume" : "Pause");
        setField(previewStatus, particlePaused ? "Particles paused." :
            "Playing particles. Attach to keep these settings on the entity.");
    }

    private void particleEvent(const UiEvent event, EntityPreview preview)
    {
        import std.exception : enforce;
        string id = event.controlIdentifier;
        try
        {
            if (id == previewMode && event.kind == UiEventKind.dropdownSelectionChanged)
            {
                if (event.itemId != 1 && event.itemId != 2) return;
                bool particles = event.itemId == 2;
                if (particles == particleMode) return;
                if (particles)
                {
                    size_t entity = compositionEntity(composition, selectedNode);
                    enforce(entity != size_t.max, "Select an entity.");
                    preview.stopPreview();
                    if (particleDraft.properties.type != JSONType.object)
                        showParticleDraft(ParticleEffect.forEntity(composition, entity), "sparks");
                    setField(previewStatus, "Restart to preview. Enter XYZ and size scales as three numbers.");
                }
                else
                {
                    stopParticlePreview();
                    setField(previewStatus, "Particle preview stopped.");
                }
                particleMode = particles;
                cast(void) ui.setVisible(ui.findControl(previewMainPanel), !particles);
                cast(void) ui.setVisible(ui.findControl(particlePanel), particles);
                return;
            }
            if (!particleMode || fillingParticles || !id.startsWith(fx)) return;
            if (id == fx ~ "shape" && event.kind == UiEventKind.dropdownSelectionChanged)
            {
                if (!event.itemId || event.itemId > particleShapes.length) return;
                particleShape = particleShapes[event.itemId - 1];
                if (particleRunning) runParticlePreview(ParticleAction.change);
            }
            if (event.kind == UiEventKind.textChanged && id != fx ~ "name" && particleRunning)
                runParticlePreview(ParticleAction.change);
            if (event.kind != UiEventKind.activated) return;
            string root = composition.sourceRoot;
            switch (id)
            {
                case fx ~ "restart": runParticlePreview(ParticleAction.restart); break;
                case fx ~ "pause":
                    if (particleRunning)
                        runParticlePreview(particlePaused ? ParticleAction.resume : ParticleAction.pause);
                    break;
                case fx ~ "stop":
                    stopParticlePreview();
                    setField(previewStatus, "Particle preview stopped.");
                    break;
                case fx ~ "choose":
                    string assets = buildPath(root, "asset");
                    openSelector("Choose a particle texture", UiFileSelectorMode.file, assets, imageExtensions,
                        (string path) {
                            import std.path : relativePath;
                            import std.string : replace;
                            if (!previewOpen || !particleMode) return;
                            try
                            {
                                string file = relativePath(path, assets).replace("\\", "/");
                                enforce(!file.startsWith("../") && !file.canFind(':'), "Choose an image under game/asset.");
                                setField(fx ~ "texture", "content://@asset:" ~ file);
                                if (particleRunning) runParticlePreview(ParticleAction.change);
                            }
                            catch (Exception ex) { setField(previewStatus, ex.msg); }
                        });
                    break;
                case fx ~ "load":
                    openSelector("Load an effect", UiFileSelectorMode.file,
                        buildPath(root, ".bluelava", "effects"), [".json"], (string path) {
                            if (!previewOpen || !particleMode) return;
                            try
                            {
                                auto effect = ParticleEffect.load(root, path);
                                stopParticlePreview();
                                showParticleDraft(effect, stripExtension(baseName(path)));
                                setField(previewStatus, "Loaded " ~ baseName(path) ~ ". Restart to preview.");
                            }
                            catch (Exception ex) { setField(previewStatus, ex.msg); }
                        });
                    break;
                case fx ~ "save":
                    FileState[] saved;
                    auto path = readParticleDraft().save(root, fieldText(fx ~ "name").strip, saved);
                    recordModeler("Save effect", saved);
                    setField(previewStatus, "Saved .bluelava/effects/" ~ baseName(path));
                    break;
                case fx ~ "attach":
                    FileState[] before;
                    size_t entity = compositionEntity(composition, selectedNode);
                    enforce(entity < composition.nodes.length, "Select an entity.");
                    auto effect = readParticleDraft();
                    effect.attach(composition, entity, before);
                    recordModeler("Attach particle emitter", before);
                    endEntityPreview();
                    closeDialog(previewDialog);
                    if (effect.mesh.length) viewport.refreshResources([effect.mesh]);
                    refreshComposition();
                    showStatus("Attached particle settings to the entity.");
                    break;
                default: break;
            }
        }
        catch (Exception ex) { setField(previewStatus, ex.msg); }
    }

    private bool handlePreviewEvent(const UiEvent event)
    {
        if (event.kind == UiEventKind.activated && event.controlIdentifier == previewEntity)
        {
            beginEntityPreview();
            return true;
        }
        if (previewOpen && event.controlIdentifier == previewFields &&
            event.kind == UiEventKind.collectionSelectionChanged && event.itemId > previewFieldBase &&
            event.itemId - previewFieldBase <= previewValues.length)
        {
            setField(previewStatus, previewValues[cast(size_t)(event.itemId - previewFieldBase - 1)]);
            return true;
        }
        auto preview = cast(EntityPreview) viewport;
        if (!previewOpen || preview is null || !event.controlIdentifier.startsWith(previewDialog ~ "."))
            return false;
        if (event.controlIdentifier == previewMode || event.controlIdentifier.startsWith(fx))
        {
            particleEvent(event, preview);
            return true;
        }
        if (fillingSurface || particleMode) return true;
        string id = event.controlIdentifier;
        if (event.kind == UiEventKind.dropdownSelectionChanged && id == surfaceSection && event.itemId)
        {
            surfaceGraph.section = cast(int) event.itemId - 2;
            updateSurface(preview, id);
        }
        if (event.kind == UiEventKind.dropdownSelectionChanged && id == surfaceOutput &&
            event.itemId >= 1 && event.itemId <= 3)
        {
            surfaceGraph.output = cast(SurfaceOutput) (event.itemId - 1);
            if (surfaceGraph.output == SurfaceOutput.pbr) setField(surfaceTexture, "");
            enableSurfaceInputs();
            updateSurface(preview, id);
        }
        if (event.kind == UiEventKind.sliderPreviewChanged || event.kind == UiEventKind.sliderValueChanged)
        {
            float amount = cast(float)(event.value / 100);
            if (id == surfaceRoughness) surfaceGraph.roughness = amount;
            else if (id == surfaceMetallic) surfaceGraph.metallic = amount;
            else if (id == surfaceGain) surfaceGraph.gain = amount;
            else return true;
            updateSurface(preview, id);
        }
        if (event.kind == UiEventKind.textChanged &&
            (id == surfaceColor || id == surfaceTexture))
            updateSurface(preview, id);
        if (event.kind == UiEventKind.collectionCheckChanged && event.controlIdentifier == previewFields &&
            event.integerValue > 0)
            preview.showPreviewPart(cast(size_t) event.integerValue - 1, event.flag);
        if (event.kind == UiEventKind.dropdownSelectionChanged && event.controlIdentifier == previewClip &&
            event.itemId && event.itemId <= previewClips.length)
            chosenClip = previewClips[cast(size_t) event.itemId - 1];
        if (event.kind == UiEventKind.checkboxChanged)
            preview.previewOptions(isChecked(previewSolo), isChecked(previewGrid), isChecked(previewSound));
        if (event.kind != UiEventKind.activated)
            return true;
        switch (event.controlIdentifier)
        {
            case previewFrame: viewport.frameSelection(); break;
            case previewPlay:
                setField(previewStatus, preview.playPreview(chosenClip, isChecked(previewLoop),
                    isChecked(previewSound) ? previewAudio : PreviewAudio.init));
                break;
            case previewStop:
                preview.stopPreview();
                setField(previewStatus, "Playback stopped.");
                break;
            case surfaceSave:
            case surfaceCopy: updateSurface(preview, id); break;
            case previewReset:
                showSurface(PreviewMaterial.init);
                auto problem = preview.previewMaterial(null);
                setField(previewStatus, problem.length ? problem : "Original surfaces restored.");
                break;
            case surfaceChoose:
                string assets = buildPath(composition.sourceRoot, "asset");
                openSelector("Choose a project texture", UiFileSelectorMode.file, assets, imageExtensions,
                    (string path) {
                        import std.path : relativePath;
                        import std.string : replace;
                        if (!previewOpen) return;
                        string file = relativePath(path, assets).replace("\\", "/");
                        if (file.startsWith("../") || file.canFind(':'))
                        {
                            setField(previewStatus, "Choose an image under the project asset folder.");
                            return;
                        }
                        if (surfaceGraph.output == SurfaceOutput.pbr)
                        {
                            surfaceGraph.output = SurfaceOutput.multiply;
                            cast(void) ui.selectDropdownItem(ui.findControl(surfaceOutput), 2);
                            enableSurfaceInputs();
                        }
                        setField(surfaceTexture, "content://@asset:" ~ file);
                        updateSurface(preview, surfaceTexture);
                    });
                break;
            case previewLoad:
                openSelector("Load preview material", UiFileSelectorMode.file, composition.sourceRoot, [".json"],
                    (string path) {
                        if (!previewOpen)
                            return;
                        PreviewMaterial material;
                        string error;
                        if (!readPreviewMaterial(path, material, error)) setField(previewStatus, error);
                        else
                        {
                            showSurface(material, path);
                            auto issue = preview.previewMaterial(&material);
                            setField(previewStatus, issue.length ? issue : "Previewing " ~ baseName(path));
                        }
                    });
                break;
            default: break;
        }
        return true;
    }

    /// Handles the Domain Modeler's toolbar, Add menu and Property Inspector. True when handled.
    private NavigationOverlay navigationDraft;
    private JSONValue navData;
    private string navTool;
    private bool fillingNavigation;

    private void closeNavigation()
    {
        if (auto painter = cast(NavigationPainter) viewport) painter.navigation(null);
        navigationDraft = null;
        cast(void) ui.setVisible(ui.findControl(navPrefix ~ "panel"), false);
        setField(navPrefix ~ "toggle", "Paint navigation");
    }

    private MonoTime lastNavigationCheck;
    private long sourceTime;

    private string navigationFile()
    {
        import std.array : replace;
        return contentPath(composition.sourceRoot, selectedModelResource().replace("game://@", "@"));
    }

    private long navigationTime()
    {
        import std.file : timeLastModified;
        auto file = navigationFile();
        return file.length && exists(file) ? timeLastModified(file).stdTime : 0;
    }

    private void invalidateNavigation()
    {
        navigationDraft.cooked = false;
        navigationDraft.route = Route.init;
        (cast(NavigationPainter) viewport).navigation(navigationDraft);
        setField(navPrefix ~ "status", "Geometry changed · Stale · Review and cook again");
    }

    private void checkNavigationSource()
    {
        if (navigationDraft is null || !navigationDraft.cooked) return;
        auto now = MonoTime.currTime;
        if ((now - lastNavigationCheck).total!"msecs" < 500) return;
        lastNavigationCheck = now;
        try
        {
            if (sourceTime != navigationTime()) invalidateNavigation();
        }
        catch (Exception) { invalidateNavigation(); }
    }

    private string geometryStamp(size_t row)
    {
        import std.digest.sha : sha256Of;
        import std.digest : toHexString;
        import std.file : read;
        auto node = composition.nodes[row];
        string terrain = terrainName(composition, row);
        if (terrain.length)
        {
            // The place of the terrain and its color do not change where one can walk on it.
            auto ground = readTerrain(terrain);
            return toHexString(sha256Of(ground.field.json() ~ ground.walkableSlope.to!string)).idup;
        }
        auto path = navigationFile();
        auto mesh = path.length && exists(path) ? toHexString(sha256Of(read(path))).idup : "";
        return mesh ~ selectedModelResource() ~ node.translation.to!string ~
            node.rotation.to!string ~ node.scale.to!string;
    }

    private void paintNavigation(Cell a, Cell b)
    {
        auto old = navData["strokes"].array;
        try
        {
            auto value = fieldText(navPrefix ~ "value").strip.to!double;
            navData["strokes"] = old ~ JSONValue([JSONValue(navTool), JSONValue(a[]), JSONValue(b[]), JSONValue(value)]);
            refreshNavigation(false);
        }
        catch (Exception ex)
        {
            navData["strokes"] = old;
            setField(navPrefix ~ "status", "Invalid stroke: " ~ ex.msg);
        }
    }

    /// Whether a field has another text than the one last used. Filling the fields reports changes too, and those
    /// arrive later.
    private bool navigationEdited()
    {
        foreach (key; navSettings)
            if (fieldText(navPrefix ~ key) != navigationTexts.get(key, null))
                return true;
        return false;
    }

    private string[string] navigationTexts;

    private void refreshNavigation(bool cook)
    {
        import std.exception : enforce;
        import std.math : isFinite;
        auto draft = navigationDraft;
        draft.cooked = false;
        draft.route = Route.init;
        draft.allowed = null;
        auto painter = cast(NavigationPainter) viewport;
        scope (exit) painter.navigation(draft);
        foreach (key; navSettings)
        {
            string text = fieldText(navPrefix ~ key).strip;
            navigationTexts[key] = fieldText(navPrefix ~ key);
            if (key == "basis") navData[key] = text;
            else
            {
                auto number = text.to!double;
                enforce(isFinite(number), "Expected a finite number for " ~ key);
                navData[key] = number;
            }
        }
        auto grid = followGround();
        draft.grid = grid;
        if (cook)
        {
            auto radius = navData["radius"].get!double, height = navData["height"].get!double;
            enforce(radius >= 0 && radius <= grid.step * 64 && height > 0,
                "Use a positive height and a radius of 0 to 64 cells.");
            auto surface = Navigation.load(grid.cook());
            foreach (c; surface.tiles.byKey)
                if (surface.fits(c, radius, height)) draft.allowed[c] = true;
            if (grid.hasStart && grid.hasGoal)
                draft.route = surface.path(grid.start, grid.goal, radius, height);
            sourceTime = navigationTime();
            draft.cooked = true;
        }
        setField(navPrefix ~ "status", navTool ~ " · " ~ (!cook ? "Stale · Cook & save before leaving" :
            grid.hasStart && grid.hasGoal ? "Route " ~ draft.route.status : "Cooked · Set Start and End"));
    }

    /// Paints the strokes. On a terrain the cells get the height of the ground, and ones that are too steep to walk
    /// on are left out.
    private Navigation followGround()
    {
        import std.exception : enforce;
        navData.object.remove("ground");
        auto grid = Navigation.paint(navData);
        navigationDraft.ground = Heightfield.init;
        string name = terrainName(composition, compositionEntity(composition, selectedNode));
        if (!name.length)
            return grid;
        auto terrain = readTerrain(name);
        enforce(grid.axis(2) == terrain.field.up, "The ground of this terrain needs the basis " ~
            terrainBasis[terrain.field.up] ~ ".");
        navigationDraft.ground = terrain.field;
        JSONValue[] ground;
        foreach (c; grid.tiles.keys.sort())
        {
            auto point = grid.point(c);
            double height;
            if (terrain.walkable(point, grid.step / 2) && terrain.field.heightAt(point, height))
                ground ~= JSONValue([JSONValue(c[]), JSONValue(height)]);
        }
        navData["ground"] = ground;
        return Navigation.paint(navData);
    }

    /// The grid axes and the normal of navigation on a terrain that rises along X, Y or Z.
    private static immutable string[3] terrainBasis = ["yzx", "xzy", "xyz"];

    private void navigationAction(string action)
    {
        import std.exception : enforce;
        auto row = compositionEntity(composition, selectedNode);
        if (action == "toggle" && navigationDraft !is null) { closeNavigation(); return; }
        enforce(row < composition.nodes.length && selectedEntities.length == 1 && selectedModelResource().length,
            "Select one placed scene mesh first.");
        auto node = composition.nodes[row];
        size_t index;
        bool existing = entityComponent(composition, row, navigationType, index);
        if (action == "toggle")
        {
            enforce(cast(NavigationPainter) viewport !is null, "Open the live viewport to paint.");
            closeBuild();
            navData = existing ? parseJSON(composition.nodes[index].properties["surface"].str) :
                parseJSON(`{"basis":"xzy","unitMeters":1,"step":1,"elevation":0,"radius":0.25,
                    "height":1.8,"value":2,"strokes":[]}`);
            string terrain = terrainName(composition, row);
            if (!existing && terrain.length)
                navData["basis"] = terrainBasis[readTerrain(terrain).field.up];
            fillingNavigation = true;
            scope (exit) fillingNavigation = false;
            foreach (key; navSettings)
                setField(navPrefix ~ key, key == "basis" ? navData[key].str : navData[key].toString());
            navigationDraft = new NavigationOverlay;
            navigationDraft.stroke = &paintNavigation;
            navTool = "Walk";
            cast(void) ui.setVisible(ui.findControl(navPrefix ~ "panel"), true);
            setField(navPrefix ~ "toggle", "Close navigation");
            refreshNavigation(existing && "stale" !in navData && "geometry" in navData &&
                navData["geometry"].str == geometryStamp(row));
            return;
        }
        if (navigationDraft is null) return;
        if (action == "Cook & save")
        {
            refreshNavigation(true);
            navData["geometry"] = geometryStamp(row);
            navData.object.remove("stale");
            auto before = modelerSnapshot();
            string error;
            auto source = JSONValue(navData.toString());
            if (existing)
            {
                enforce(writeComponentProperty(node.prefabPath, node.localId, composition.nodes[index].componentIndex,
                    "surface", source, error), error);
                composition.nodes[index].properties["surface"] = source;
            }
            else
            {
                auto component = parseJSON(`{"typeIdentifier":"bluelava.scene.navigation","properties":{"surface":""}}`,
                    JSONOptions.preserveObjectOrder);
                component["properties"]["surface"] = source;
                enforce(appendComponent(node.prefabPath, node.localId, component, index, error), error);
            }
            recordModeler("Cook navigation", before);
            if (!existing)
            {
                reloadComposition(node.prefabPath, node.localId, CompositionNodeKind.entity);
                if (navigationDraft is null) navigationAction("toggle");
            }
            return;
        }
        if (action == "Undo stroke")
        {
            auto strokes = navData["strokes"].array;
            if (strokes.length) navData["strokes"] = strokes[0 .. $-1];
            refreshNavigation(false);
            return;
        }
        navTool = action;
        setField(navPrefix ~ "status", action ~ " · Drag on the grid" ~
            (navigationDraft.cooked ? "" : " · Stale"));
    }

    // --- Build tools ---

    private BuildState buildState;
    /// The definition in the panel, for each tool, so that going back to a tool finds its settings again.
    private BuildDefinition[BuildTool.max + 1] buildDrafts;
    private BuildDefinition[] savedDefinitions;
    private string[] buildMeshes;
    /// Why the panel's settings cannot be used.
    private string buildProblem;
    private bool fillingBuild;
    private string numberedDefinition;
    private int numberedNext;
    /// Terrains read before, by file, which are read again after the file changed.
    private struct ReadTerrain
    {
        long modified;
        Terrain terrain;
    }
    private ReadTerrain[string] readTerrains;

    private ref BuildDefinition buildDraft()
    {
        return buildDrafts[buildState.tool];
    }

    void openBuild()
    {
        if (composition.nodes.length == 0)
        {
            showStatus("Open a project before building.");
            return;
        }
        auto painter = cast(BuildPainter) viewport;
        if (painter is null)
        {
            showStatus("Building needs the live viewport.");
            return;
        }
        if (navigationDraft !is null)
            closeNavigation();
        readBuildDefinitions();
        // Without a mesh to paint, the tools that make their own come first.
        if (!buildState.open && buildState.tool == BuildTool.pieces && !hasPieces())
            buildState.tool = BuildTool.room;
        buildState.open = true;
        showBuild();
        if (!painter.build(buildState))
        {
            buildState.open = false;
            showBuild();
        }
    }

    /// Whether the project has a mesh other than the scenes that things are placed in.
    private bool hasPieces()
    {
        string[] hosts;
        foreach (node; composition.nodes)
            if (node.kind == CompositionNodeKind.component && node.name == sceneInstanceComponentType &&
                node.properties.type == JSONType.object)
                if (auto scene = "scene" in node.properties)
                    if (scene.type == JSONType.string)
                        hosts ~= scene.str;
        foreach (name; paintableMeshes())
            if (!hosts.canFind("content://@scene:" ~ name))
                return true;
        return false;
    }

    private void closeBuild()
    {
        if (!buildState.open)
            return;
        buildState.open = false;
        if (auto painter = cast(BuildPainter) viewport)
            cast(void) painter.build(buildState);
        showBuild();
    }

    void buildChanged(BuildState state)
    {
        bool tool = state.tool != buildState.tool;
        buildState = state;
        showBuild();
        if (tool)
            pushBuild();
    }

    void buildSnapping(SnapSettings settings)
    {
        projects.setSnapping(settings);
        showSnapping();
    }

    /// Gives the viewport what the panel shows.
    private void pushBuild()
    {
        if (auto painter = cast(BuildPainter) viewport)
            if (buildState.open)
                cast(void) painter.build(buildState);
    }

    private void readBuildDefinitions()
    {
        import std.algorithm : filter;
        string[] problems;
        savedDefinitions = readDefinitions(composition.sourceRoot, problems);
        try
            buildMeshes = roomMeshNames(composition.sourceRoot, modelerAssetExtensions)
                .filter!(name => !name.startsWith("terrain/")).array;
        catch (Exception ex)
            problems ~= ex.msg;
        if (problems.length)
            showStatus("Could not read " ~ problems.join("; "));
    }

    /// The saved definitions of the tool in use.
    private BuildDefinition[] toolDefinitions()
    {
        import std.algorithm : filter;
        return savedDefinitions.filter!(saved => saved.tool == buildState.tool).array;
    }

    private BuildDefinition newDefinition(BuildTool tool)
    {
        import std.algorithm : any;
        string base = buildToolNames[tool].toLower, name = base;
        for (int number = 2; savedDefinitions.any!(saved => saved.name == name); ++number)
            name = base ~ "-" ~ number.to!string;
        return BuildDefinition.create(tool, name);
    }

    /// Shows the panel in place of the Property Inspector, with the controls that the tool and the mode use.
    private void showBuild()
    {
        fillingBuild = true;
        scope (exit) fillingBuild = false;
        void visible(string name, bool shown)
        {
            cast(void) ui.setVisible(ui.findControl(buildPrefix ~ name), shown);
        }
        void choices(string name, const(string)[] labels, size_t chosen)
        {
            UiDropdownItem[] items;
            foreach (index, label; labels)
                items ~= UiDropdownItem(index + 1, 0, index + 1, label);
            auto control = ui.findControl(buildPrefix ~ name);
            cast(void) ui.setDropdownItems(control, items);
            cast(void) ui.selectDropdownItem(control, chosen + 1);
        }
        visible("panel", buildState.open);
        cast(void) ui.setVisible(ui.findControl("designer.modeler.inspector"), !buildState.open);
        if (!buildState.open)
            return;
        bool generator = buildState.tool != BuildTool.pieces, terrain = buildState.tool == BuildTool.terrain;
        bool sculpt = sculpts(buildState.tool, buildState.mode), defines = generator && !sculpt;
        choices("tool", buildToolNames[], buildState.tool);
        choices("mode", buildModes(buildState.tool), buildState.mode);
        visible("row.radius", sculpt);
        visible("row.strength", sculpt);
        visible("row.definition", defines);
        visible("settings", defines);
        visible("spacer", !defines);
        visible("row.save", defines);
        visible("row.again", defines);
        visible("row.terrain", defines && terrain);
        setField(buildPrefix ~ "radius", completeNumber(buildState.radius));
        setField(buildPrefix ~ "strength", completeNumber(buildState.strength));
        setField(buildPrefix ~ "status", "");
        if (!generator)
            return;
        if (!buildDraft.name.length)
        {
            auto saved = toolDefinitions();
            buildDraft = saved.length ? copyOf(saved[0]) : newDefinition(buildState.tool);
        }
        auto draft = buildDraft;
        string[] names;
        size_t current = size_t.max;
        foreach (saved; toolDefinitions())
        {
            if (saved.name == draft.name)
                current = names.length;
            names ~= saved.name;
        }
        if (current == size_t.max)
        {
            current = names.length;
            names ~= draft.name ~ " (not saved)";
        }
        choices("definition", names ~ "New definition", current);
        setField(buildPrefix ~ "name", draft.name);
        foreach (field; buildFields)
        {
            visible("row.number." ~ field.key, field.used(buildState.tool));
            if (field.used(buildState.tool))
                setField(buildPrefix ~ "number." ~ field.key, completeNumber(draft[field.key]));
        }
        visible("row.style", terrain);
        if (terrain)
            choices("style", terrainStyles, draft.style);
        bool covers = buildState.tool == BuildTool.room || buildState.tool == BuildTool.building;
        visible("row.covered", covers);
        cast(void) ui.setText(ui.findControl(buildPrefix ~ "covered"), buildState.tool == BuildTool.room ? "Ceiling" : "Roof");
        setChecked(buildPrefix ~ "covered", draft.covered);
        foreach (part; buildParts)
        {
            visible("row.mesh." ~ part, !terrain && (part != "floor" || covers));
            if (terrain)
                continue;
            string chosen;
            if (auto scene = part in draft.meshes)
                chosen = *scene;
            size_t index;
            foreach (position, name; paintableMeshes())
                if ("content://@scene:" ~ name == chosen)
                    index = position + 1;
            choices("mesh." ~ part, "Plain block" ~ paintableMeshes() ~
                (index == 0 && chosen.length ? [chosen ~ " (missing)"] : null),
                index == 0 && chosen.length ? paintableMeshes().length + 1 : index);
        }
        setField(buildPrefix ~ "color", colorText(draft.material.color));
        setField(buildPrefix ~ "roughness", completeNumber(draft.material.roughness));
        setField(buildPrefix ~ "texture", draft.material.texture);
        setField(buildPrefix ~ "texture-size", completeNumber(draft.material.textureSize));
        buildState.definition = draft.name;
        buildState.cell = draft[terrain ? "spacing" : "cell"];
        buildProblem = null;
    }

    /// The project's own meshes, without the ones that definitions generate.
    private string[] paintableMeshes()
    {
        import std.algorithm : filter;
        return buildMeshes.filter!(name => !name.startsWith(generatedFolder)).array;
    }

    private static BuildDefinition copyOf(BuildDefinition source)
    {
        auto copy = source;
        copy.numbers = source.numbers.dup;
        copy.meshes = source.meshes.dup;
        return copy;
    }

    private static string colorText(const double[3] color)
    {
        import std.format : format;
        import std.math : round;
        return format("#%02X%02X%02X", cast(int) round(color[0] * 255), cast(int) round(color[1] * 255),
            cast(int) round(color[2] * 255));
    }

    /// Reads the panel into the draft. Throws with the reason when its settings cannot be used.
    private void readBuild()
    {
        import std.exception : enforce;
        auto draft = copyOf(buildDraft);
        double number(string name, string label)
        {
            double value;
            try
                value = fieldText(buildPrefix ~ name).strip.to!double;
            catch (Exception)
                throw new Exception(label ~ " must be a number.");
            return value;
        }
        draft.name = fieldText(buildPrefix ~ "name").strip;
        foreach (field; buildFields)
            if (field.used(buildState.tool))
                draft.numbers[field.key] = number("number." ~ field.key, field.label);
        if (buildState.tool == BuildTool.terrain)
            draft.style = cast(int) layoutChoice(buildPrefix ~ "style") - 1;
        else
        {
            draft.covered = isChecked(buildPrefix ~ "covered");
            auto meshes = paintableMeshes();
            foreach (part; buildParts)
            {
                auto chosen = layoutChoice(buildPrefix ~ "mesh." ~ part);
                // An item after the meshes stands for one that is missing, which stays as it is.
                if (chosen <= 1)
                    draft.meshes.remove(part);
                else if (chosen - 2 < meshes.length)
                    draft.meshes[part] = "content://@scene:" ~ meshes[chosen - 2];
            }
        }
        string color = fieldText(buildPrefix ~ "color").strip;
        // A color that was not touched keeps digits that the text does not show.
        if (color != colorText(draft.material.color))
        {
            enforce(color.length == 7 && color[0] == '#', "Write the color as #RRGGBB.");
            foreach (index, ref channel; draft.material.color)
            {
                try
                    channel = color[1 + index * 2 .. 3 + index * 2].to!int(16) / 255.0;
                catch (Exception)
                    throw new Exception("Write the color as #RRGGBB.");
            }
        }
        draft.material.roughness = number("roughness", "Roughness");
        draft.material.texture = fieldText(buildPrefix ~ "texture").strip;
        draft.material.textureSize = number("texture-size", "The tile size");
        enforce(!draft.material.texture.length ||
            exists(buildPath(composition.sourceRoot, "asset", draft.material.texture)),
            "There is no " ~ draft.material.texture ~ " in the asset folder.");
        draft.validate();
        foreach (saved; savedDefinitions)
            enforce(saved.name != draft.name || saved.tool == draft.tool,
                draft.name ~ " is the name of a " ~ buildToolNames[saved.tool].toLower ~ " definition. Choose another.");
        buildDraft = draft;
    }

    private void usableBuild()
    {
        import std.exception : enforce;
        enforce(!buildProblem.length, buildProblem);
    }

    void nextDefinition()
    {
        auto saved = toolDefinitions();
        if (!saved.length)
        {
            showStatus("Saved " ~ buildToolNames[buildState.tool].toLower ~ " definitions appear here. Place one first.");
            return;
        }
        auto at = saved.countUntil!(item => item.name == buildDraft.name);
        chooseDefinition(saved[(at + 1) % $]);
    }

    private void chooseDefinition(BuildDefinition definition)
    {
        buildDraft = copyOf(definition);
        showBuild();
        pushBuild();
    }

    /// Where the tools put things. Throws when the selection has no scene.
    private BuildTarget buildTarget()
    {
        import std.exception : enforce;
        BuildTarget target;
        auto prefab = targetPrefab();
        enforce(prefab != size_t.max && sceneHost(prefab).length,
            "Select a prefab with a scene instance before building.");
        target.prefab = composition.nodes[prefab].prefabPath;
        target.host = sceneHost(prefab);
        target.up = roomUpAxis();
        return target;
    }

    BuildPlan buildPreview(Point from, Point to)
    {
        usableBuild();
        auto target = buildTarget();
        if (buildState.tool == BuildTool.terrain)
        {
            cast(void) terrainSamples(buildDraft["spacing"], from, to, target.up);
            return BuildPlan.init;
        }
        if (numberedDefinition != buildDraft.name)
        {
            numberedNext = nextBuildNumber(composition, buildDraft.name);
            numberedDefinition = buildDraft.name;
        }
        return BuildPlan.make(buildDraft, BuildArea(buildDraft.name, numberedNext, from, to, target.up));
    }

    /// Runs one change of the Build tools as one step to undo, and says what it did or why it did not.
    private void changeBuild(string label, BuildChange delegate() change)
    {
        try
        {
            auto done = change();
            recordResources(history(modelerHistoryKey()), label, done.before, resources, true);
            numberedDefinition = null;
            if (viewport !is null)
                viewport.refreshResources(done.resources);
            readBuildDefinitions();
            // Saving a definition alone leaves the scene as it is.
            if (done.prefab.length || done.resources.length)
                reloadComposition(done.prefab, done.localId, done.localId.length ? CompositionNodeKind.entity :
                    CompositionNodeKind.prefab);
            if (buildState.open)
                showBuild();
            setField(buildPrefix ~ "status", done.message);
            showStatus(done.message);
        }
        catch (Exception ex)
        {
            setField(buildPrefix ~ "status", ex.msg);
            showStatus(ex.msg);
        }
    }

    private Point[string] meshSizes()
    {
        Point[string] sizes;
        foreach (item; roomPalette())
            sizes[item.scene] = item.size;
        return sizes;
    }

    void placeBuild(Point from, Point to)
    {
        changeBuild("Place " ~ buildDraft.name, {
            usableBuild();
            auto target = buildTarget();
            if (buildState.tool != BuildTool.terrain)
                return bluelava.designer.build_edit.placeBuild(composition, target, buildDraft, from, to, meshSizes());
            Point center;
            center[] = (from[] + to[]) / 2;
            return addTerrain(composition, target, buildDraft, generatedTerrain(buildDraft, from, to, target.up), center);
        });
    }

    BuiltArea[] buildAreas()
    {
        import std.algorithm : filter;
        bool[string] shown;
        auto domain = viewportDomain();
        foreach (node; composition.nodes)
            if (node.kind == CompositionNodeKind.prefab && node.parent == domain)
                shown[node.prefabPath] = true;
        return builtAreas(composition).filter!(built => built.prefab in shown).array;
    }

    private Terrain readTerrain(string name)
    {
        import std.file : timeLastModified;
        auto path = terrainFile(composition.sourceRoot, name);
        auto modified = timeLastModified(path).stdTime;
        if (auto known = path in readTerrains)
            if (known.modified == modified)
                return known.terrain;
        auto terrain = Terrain.parse(readText(path));
        readTerrains[path] = ReadTerrain(modified, terrain);
        return terrain;
    }

    TerrainSurface[] buildTerrains()
    {
        TerrainSurface[] surfaces;
        foreach (row; terrainRows(composition, viewportDomain()))
        {
            TerrainSurface surface;
            surface.row = row;
            surface.name = terrainName(composition, row);
            try
                surface.terrain = readTerrain(surface.name);
            catch (Exception ex)
            {
                showStatus("Could not read the terrain " ~ surface.name ~ ": " ~ ex.msg);
                continue;
            }
            surfaces ~= surface;
        }
        return surfaces;
    }

    /// The definition that made something: the one in the panel when it has that name, with its latest settings.
    private BuildDefinition definitionNamed(string name)
    {
        import std.exception : enforce;
        if (buildDraft.name == name)
        {
            usableBuild();
            return buildDraft;
        }
        foreach (saved; savedDefinitions)
            if (saved.name == name)
                return saved;
        throw new Exception(name.length ? "The definition " ~ name ~ " is not in the project's definitions folder." :
            "No definition made this.");
    }

    void pickBuild(BuiltArea area)
    {
        bool again = buildState.mode == 1;
        changeBuild((again ? "Generate again " : "Erase ") ~ area.area.definition, () => again ?
            regenerateBuild(composition, definitionNamed(area.area.definition), meshSizes(), area.tag) :
            eraseBuild(composition, area));
    }

    void pickTerrain(TerrainSurface surface)
    {
        bool erase = buildState.mode + 1 == buildModes(BuildTool.terrain).length;
        changeBuild((erase ? "Erase " : "Generate again ") ~ surface.name, () => erase ?
            eraseTerrain(composition, rowFromViewport(surface.row)) :
            updateTerrains(composition, definitionNamed(surface.terrain.definition), [surface.name], false));
    }

    void sculptTerrain(TerrainSurface surface, string label)
    {
        changeBuild(label ~ " " ~ surface.name, () => changeTerrain(composition, surface.name, surface.terrain,
            "Sculpted " ~ surface.name ~ "."));
    }

    /// A heightmap becomes the heights of the selected terrain, or a new terrain in the middle of the scene.
    private void importHeights(string path)
    {
        changeBuild("Import " ~ baseName(path), {
            import std.exception : enforce;
            usableBuild();
            auto target = buildTarget();
            auto row = selectedNode < composition.nodes.length ? compositionEntity(composition, selectedNode) :
                size_t.max;
            string name = terrainName(composition, row);
            auto terrain = name.length ? readTerrain(name) : Terrain.init;
            terrain.field = importHeightmap(path, buildDraft["spacing"], buildDraft["height"],
                name.length ? terrain.field.up : target.up);
            if (!name.length)
                return addTerrain(composition, target, buildDraft, terrain, [0, 0, 0]);
            terrain.height = buildDraft["height"];
            return changeTerrain(composition, name, terrain, "Imported " ~ baseName(path) ~ " into " ~ name ~ ".");
        });
    }

    private void buildAction(string action)
    {
        import std.exception : enforce;
        switch (action)
        {
            case "close": closeBuild(); return;
            case "save":
                changeBuild("Save " ~ buildDraft.name, {
                    usableBuild();
                    return storeDefinition(composition, buildDraft);
                });
                return;
            case "seed":
                import std.random : uniform;
                setField(buildPrefix ~ "number.seed", uniform(1, 1_000_000).to!string);
                editedBuild();
                return;
            case "again":
                changeBuild("Generate again " ~ buildDraft.name, {
                    usableBuild();
                    return buildState.tool == BuildTool.terrain ? updateTerrains(composition, buildDraft,
                        terrainsOf(composition, buildDraft.name), false) :
                        regenerateBuild(composition, buildDraft, meshSizes());
                });
                return;
            case "apply":
                changeBuild("Apply " ~ buildDraft.name, {
                    usableBuild();
                    return updateTerrains(composition, buildDraft, terrainsOf(composition, buildDraft.name), true);
                });
                return;
            case "import":
                openSelector("Choose a heightmap", UiFileSelectorMode.file, composition.sourceRoot,
                    heightmapExtensions, (string path) => importHeights(path));
                return;
            case "texture-choose":
                openSelector("Choose a texture", UiFileSelectorMode.file, buildPath(composition.sourceRoot, "asset"),
                    imageExtensions, (string path) {
                        import std.path : relativePath;
                        string file = relativePath(path, buildPath(composition.sourceRoot, "asset")).replace("\\", "/");
                        if (file.startsWith("../") || file.canFind(':'))
                        {
                            setField(buildPrefix ~ "status", "Choose an image in the project's asset folder.");
                            return;
                        }
                        setField(buildPrefix ~ "texture", file);
                        editedBuild();
                    });
                return;
            default: return;
        }
    }

    /// Takes over what was typed or chosen in the panel.
    private void editedBuild()
    {
        buildProblem = null;
        try
        {
            readBuild();
            buildState.definition = buildDraft.name;
            buildState.cell = buildDraft[buildState.tool == BuildTool.terrain ? "spacing" : "cell"];
            numberedDefinition = null;
            pushBuild();
        }
        catch (Exception ex)
            buildProblem = ex.msg;
        setField(buildPrefix ~ "status", buildProblem);
    }

    private bool handleBuildEvent(const UiEvent event)
    {
        if (!event.controlIdentifier.startsWith(buildPrefix))
            return false;
        if (fillingBuild)
            return true;
        string name = event.controlIdentifier[buildPrefix.length .. $];
        if (event.kind == UiEventKind.dropdownSelectionChanged && event.itemId != 0)
        {
            if (name == "tool" && event.itemId <= buildToolNames.length)
            {
                buildState.tool = cast(BuildTool) (event.itemId - 1);
                buildState.mode = 0;
                showBuild();
                pushBuild();
                return true;
            }
            if (name == "mode" && event.itemId <= buildModes(buildState.tool).length)
            {
                buildState.mode = cast(int) event.itemId - 1;
                showBuild();
                pushBuild();
                return true;
            }
            if (name == "definition")
            {
                auto saved = toolDefinitions();
                if (event.itemId <= saved.length)
                    chooseDefinition(saved[event.itemId - 1]);
                else if (!saved.canFind!(item => item.name == buildDraft.name) && event.itemId == saved.length + 1)
                    showBuild();
                else
                    chooseDefinition(newDefinition(buildState.tool));
                return true;
            }
            editedBuild();
            return true;
        }
        if (name == "radius" || name == "strength")
        {
            if (event.kind != UiEventKind.textChanged)
                return true;
            double value;
            try
                value = fieldText(event.controlIdentifier).strip.to!double;
            catch (Exception)
            {
            }
            if (!(value > 0) || !(value < double.infinity))
            {
                setField(buildPrefix ~ "status", "The brush needs a " ~ name ~ " above 0.");
                return true;
            }
            (name == "radius" ? buildState.radius : buildState.strength) = value;
            setField(buildPrefix ~ "status", "");
            pushBuild();
            return true;
        }
        if (event.kind == UiEventKind.textChanged || event.kind == UiEventKind.checkboxChanged)
            editedBuild();
        else if (event.kind == UiEventKind.activated)
            buildAction(name);
        return true;
    }

    private bool handleModelerEvent(const UiEvent event)
    {
        if (handleBuildEvent(event))
            return true;
        if (event.controlIdentifier == attachSearch && event.kind == UiEventKind.textChanged)
        {
            filterAttachments(fieldText(attachSearch));
            return true;
        }
        if (event.controlIdentifier == attachList &&
            (event.kind == UiEventKind.collectionSelectionChanged || event.kind == UiEventKind.collectionActivated))
        {
            selectAttachment(event.itemId);
            if (event.kind == UiEventKind.collectionActivated)
                confirmAttachment();
            return true;
        }
        if (event.controlIdentifier.startsWith(navPrefix))
        {
            try
            {
                if (event.kind == UiEventKind.activated && !navSettings.canFind(event.controlIdentifier[navPrefix.length .. $]))
                    navigationAction(event.controlIdentifier[navPrefix.length .. $]);
                else if (event.kind == UiEventKind.textChanged && !fillingNavigation && navigationDraft !is null &&
                    navigationEdited())
                    refreshNavigation(false);
            }
            catch (Exception ex)
            {
                setField(navPrefix ~ "status", "Invalid: " ~ ex.msg);
                showStatus(ex.msg);
            }
            return true;
        }
        if (event.controlIdentifier.startsWith(tl))
        {
            if (event.kind == UiEventKind.activated && event.controlIdentifier.startsWith(timelineProperty))
            {
                channel = transformProperties.countUntil(event.controlIdentifier[timelineProperty.length .. $]);
                timelineAction("property");
            }
            else if (event.kind == UiEventKind.activated)
                timelineAction(event.controlIdentifier[tl.length .. $]);
            else if (!syncingTime && event.controlIdentifier == tl ~ "scrub" &&
                (event.kind == UiEventKind.sliderPreviewChanged || event.kind == UiEventKind.sliderValueChanged))
                timelineAction("scrub", event.value);
            else if (event.controlIdentifier == tl ~ "time" && event.kind == UiEventKind.textChanged)
                showKeyTime();
            return true;
        }
        if (event.kind == UiEventKind.modalOpened)
        {
            openModals[event.controlIdentifier] = true;
            updateViewportVisibility();
            return false;
        }
        if (event.kind == UiEventKind.modalClosed || event.kind == UiEventKind.modalDismissed)
        {
            openModals.remove(event.controlIdentifier);
            if (event.controlIdentifier == modelImportDialog)
            {
                pendingModel = null;
            }
            if (event.controlIdentifier == previewDialog)
                endEntityPreview();
            if (event.controlIdentifier == mixerDialog)
                mixer.close();
            if (event.controlIdentifier == spriteDialog)
            {
                auto preview = cast(SpritePreview)viewport;
                if (preview !is null)
                    preview.closeSprites();
                sprites = null;
            }
            if (event.controlIdentifier == tileMapDialog)
                editedTiles = null;
            updateViewportVisibility();
            return false;
        }
        if (mixer.handle(event))
            return true;
        if (editedTiles !is null && handleTileSettings(event))
            return true;
        if (sprites !is null && event.kind == UiEventKind.activated &&
            event.controlIdentifier.startsWith(spriteDialog ~ "."))
        {
            spriteAction(event.controlIdentifier[spriteDialog.length + 1 .. $]);
            return true;
        }
        if (pendingModel !is null && event.kind == UiEventKind.checkboxChanged &&
            event.controlIdentifier == modelImportDialog ~ ".refresh")
        {
            previewModelImport();
            return true;
        }
        if (handlePreviewEvent(event))
            return true;
        if ((event.kind == UiEventKind.collectionSelectionChanged || event.kind == UiEventKind.collectionActivated) &&
            event.controlIdentifier == modelerHierarchyIdentifier)
        {
            if (!selectingFromViewport && event.source != UiActivationSource.programmatic)
            {
                showCompositionNode(event.itemId);
                if (event.kind == UiEventKind.collectionActivated && selectedNode < composition.nodes.length &&
                    event.itemId == hierarchyRows[selectedNode].id &&
                    composition.nodes[selectedNode].kind == CompositionNodeKind.entity)
                    beginEntityPreview();
            }
            return true;
        }
        if ((event.kind == UiEventKind.collectionExpanded || event.kind == UiEventKind.collectionCollapsed) &&
            event.controlIdentifier == modelerHierarchyIdentifier)
        {
            if (event.source != UiActivationSource.programmatic)
            {
                hierarchyRowToggled(event.itemId, event.kind == UiEventKind.collectionExpanded);
            }
            return true;
        }
        if (event.controlIdentifier == modelerAddKindsIdentifier &&
            (event.kind == UiEventKind.collectionSelectionChanged || event.kind == UiEventKind.collectionActivated))
        {
            chooseAddKind(event.itemId > addKindIdBase ? event.itemId - addKindIdBase : 0);
            if (event.kind == UiEventKind.collectionActivated && addKind != 0)
            {
                confirmAddEntity();
            }
            return true;
        }
        if (!applyingFields && (event.kind == UiEventKind.focusLost || event.kind == UiEventKind.activated) &&
            isInspectorField(event.controlIdentifier))
        {
            saveInspector();
            if (event.kind == UiEventKind.focusLost && isTransformField(event.controlIdentifier))
            {
                showTransformFocus(event.controlIdentifier, false);
            }
            return true;
        }
        if (isTransformField(event.controlIdentifier) &&
            (event.kind == UiEventKind.focusGained || event.kind == UiEventKind.textChanged))
        {
            if (event.kind == UiEventKind.focusGained)
            {
                showTransformFocus(event.controlIdentifier, true);
            }
            else if (selectedNode < composition.nodes.length)
            {
                showCompleteNumber();
            }
            return true;
        }
        if (!applyingFields && event.kind == UiEventKind.dropdownSelectionChanged &&
            event.controlIdentifier == modelerGameFrameIdentifier && event.itemId != 0 &&
            event.itemId <= windowShapes.length)
        {
            windowShape = cast(size_t) event.itemId - 1;
            showGameCamera(true);
            return true;
        }
        if (!applyingFields && (event.kind == UiEventKind.focusLost || event.kind == UiEventKind.activated) &&
            event.controlIdentifier == modelerColorFieldIdentifier)
        {
            saveObjectColor();
            return true;
        }
        size_t property = propertyIndex(event.controlIdentifier);
        if (property != size_t.max)
        {
            if (applyingFields)
            {
                return true;
            }
            if (event.kind == UiEventKind.checkboxChanged)
            {
                commitComponentProperty(property, event.value);
            }
            else if (event.kind == UiEventKind.dropdownSelectionChanged)
            {
                commitComponentProperty(property, double.nan, event.itemId);
            }
            else if ((event.kind == UiEventKind.focusLost || event.kind == UiEventKind.activated) &&
                propertyKinds[property] != PropertyEditor.checkbox)
            {
                commitComponentProperty(property);
            }
            return true;
        }
        if (event.kind != UiEventKind.activated)
        {
            return false;
        }
        switch (event.controlIdentifier)
        {
            case modelerSelectToolIdentifier: chooseTool(GizmoTool.select); return true;
            case modelerMoveToolIdentifier: chooseTool(GizmoTool.move); return true;
            case modelerRotateToolIdentifier: chooseTool(GizmoTool.rotate); return true;
            case modelerScaleToolIdentifier: chooseTool(GizmoTool.scale); return true;
            case modelerGameCameraIdentifier:
                showGameCamera(!gameCameraShown);
                showStatus(gameCameraShown ? "Showing the game camera." : "Showing the editor view.");
                return true;
            case modelerRoomToolIdentifier:
                showGameCamera(false);
                openBuild();
                return true;
            case modelerFrameIdentifier:
                showGameCamera(false);
                if (viewport !is null)
                {
                    viewport.frameSelection();
                }
                return true;
            case modelerDuplicateIdentifier: duplicateSelection(); return true;
            case modelerDeleteIdentifier: deleteSelection(); return true;
            case spriteButton: editSprites(); return true;
            case modelerArtworkChooseIdentifier: chooseArtwork(); return true;
            case modelerArtworkClearIdentifier: clearArtwork(); return true;
            case modelerColorClearIdentifier: clearObjectColor(); return true;
            case modelerSceneViewIdentifier: toggleSceneView(); return true;
            case modelerCameraUseIdentifier: toggleSceneCamera(); return true;
            case modelerEmptyButtonIdentifier: addMissingScene(); return true;
            case modelerPlaceButtonIdentifier:
                if (placementScenes.length != 0)
                {
                    showInExistingScene();
                }
                else
                {
                    addMissingScene();
                }
                return true;
            case editEffects: editAppearance(effectsType); return true;
            case editLight: editAppearance(lightType); return true;
            case modelerMixerIdentifier: beginMixer(); return true;
            case entityAdd: beginAttachment(); return true;
            case entityRemove: removeAttachment(); return true;
            case modelerAddButtonIdentifier: beginAddEntity(); return true;
            case reimportModel:
                try
                {
                    beginModelImport(ModelImport.forResource(composition.sourceRoot, selectedModelResource()), false);
                }
                catch (Exception ex)
                {
                    showStatus(ex.msg);
                }
                return true;
            case modelImportDialog ~ ".choose":
                openSelector("Choose the original model", UiFileSelectorMode.file, pendingModel.source,
                    modelerAssetExtensions, (string path) {
                        pendingModel.source = path;
                        previewModelImport();
                    });
                return true;
            case modelImportDialog ~ ".apply":
                applyModelImport();
                return true;
            case modelImportDialog ~ ".reload":
                previewModelImport();
                return true;
            case modelerAddBrowseIdentifier:
                if (addKind == modelerAddTiles)
                {
                    openBrowser(modelerAddFileIdentifier, UiFileSelectorMode.file, "Choose atlas or saved map",
                        [".png", ".jpg", ".jpeg", ".webp", ".json"], buildPath(composition.sourceRoot, "asset"));
                    return true;
                }
                openBrowser(modelerAddFileIdentifier, UiFileSelectorMode.file, "Select", modelerAssetExtensions,
                    buildPath(composition.sourceRoot, "scene"));
                return true;
            default: return false;
        }
    }

    /// The snapping toggles and steps of the viewport's tools. They are preferences, so they touch neither
    /// the project nor its edit history.
    private bool handleSnapEvent(const UiEvent event)
    {
        SnapSettings settings = projects.snapping();
        bool grid = event.controlIdentifier == modelerSnapGridIdentifier ||
            event.controlIdentifier == modelerSnapGridSizeIdentifier;
        if (!grid && event.controlIdentifier != modelerSnapAngleIdentifier &&
            event.controlIdentifier != modelerSnapAngleStepIdentifier)
        {
            return false;
        }
        if (event.kind == UiEventKind.checkboxChanged)
        {
            (grid ? settings.grid : settings.angle) = event.value == 1;
        }
        else if ((event.kind == UiEventKind.focusLost || event.kind == UiEventKind.activated) &&
            (event.controlIdentifier == modelerSnapGridSizeIdentifier ||
            event.controlIdentifier == modelerSnapAngleStepIdentifier))
        {
            import std.conv : ConvException, to;

            double step;
            try
            {
                step = fieldText(event.controlIdentifier).strip.to!double;
            }
            catch (ConvException)
            {
            }
            if (!SnapSettings.validStep(step))
            {
                showSnapping();
                showStatus(grid ? "The grid size must be a number above 0." :
                    "The angle increment must be a number of degrees above 0.");
                return true;
            }
            (grid ? settings.gridSize : settings.angleStep) = step;
        }
        else
        {
            return true;
        }
        if (settings == projects.snapping())
        {
            showSnapping();
            return true;
        }
        projects.setSnapping(settings);
        if (viewport !is null)
        {
            viewport.setSnapping(settings);
        }
        showSnapping();
        if (projects.settingsWarning().length != 0)
        {
            showStatus(projects.settingsWarning());
        }
        else if (grid)
        {
            showStatus(settings.grid ? "Moves snap to a grid of " ~ completeNumber(settings.gridSize) ~ " units." :
                "Grid snapping is off. Moves are continuous.");
        }
        else
        {
            showStatus(settings.angle ? "Rotation snaps to steps of " ~ completeNumber(settings.angleStep) ~
                " degrees." : "Angle snapping is off. Rotation is continuous.");
        }
        return true;
    }

    private void showSnapping()
    {
        SnapSettings settings = projects.snapping();
        setChecked(modelerSnapGridIdentifier, settings.grid);
        setChecked(modelerSnapAngleIdentifier, settings.angle);
        setField(modelerSnapGridSizeIdentifier, completeNumber(settings.gridSize));
        setField(modelerSnapAngleStepIdentifier, completeNumber(settings.angleStep));
    }

    private void chooseTool(GizmoTool tool)
    {
        activeTool = tool;
        if (viewport !is null)
        {
            viewport.setTool(tool);
        }
        showStatus(gizmoToolName(tool) ~ " tool.");
    }

    private void updateViewportVisibility()
    {
        if (timelineOpen && (shownPage != modelerPageIdentifier || openModals.length))
            resetTimeline(true);
        if (viewport !is null)
        {
            auto preview = cast(SpritePreview)viewport;
            if (preview !is null)
                preview.showSprites(openModals.length == 1 && spriteDialog in openModals);
            viewport.setVisible(shownPage == modelerPageIdentifier && !buildMenuOpen && (openModals.length == 0 ||
                (previewOpen && openModals.length == 1 && previewDialog in openModals)));
        }
        if (canvas !is null)
        {
            if (shownPage != designerPageIdentifier || openModals.length != 0)
            {
                setMotionPreview(false);
            }
            canvas.setVisible(shownPage == designerPageIdentifier && openModals.length == 0);
        }
        flowPanel.setVisible(shownPage == flowPageIdentifier && !buildMenuOpen && openModals.length == 0);
    }

    /// The prefab row that new entities go into: the selection's prefab, otherwise the first
    /// prefab of the viewport's domain or of the project.
    private size_t targetPrefab()
    {
        for (size_t index = selectedNode; index < composition.nodes.length; index = composition.nodes[index].parent)
        {
            if (composition.nodes[index].kind == CompositionNodeKind.prefab)
            {
                return composition.nodes[index].prefabPath.length == 0 ? size_t.max : index;
            }
            if (composition.nodes[index].kind == CompositionNodeKind.domain)
            {
                break;
            }
        }
        size_t domain = selectedNode < composition.nodes.length ? compositionDomain(composition, selectedNode) :
            viewportDomain();
        foreach (index, node; composition.nodes)
        {
            if (node.kind == CompositionNodeKind.prefab && node.prefabPath.length != 0 &&
                (domain == size_t.max || node.parent == domain))
            {
                return index;
            }
        }
        return size_t.max;
    }

    /// The local identifier of the entity in prefab row `prefab` that holds a scene instance, which
    /// new entities are placed in: the one the game shows, otherwise the first.
    private string sceneHost(size_t prefab)
    {
        const scenes = prefabScenes(composition, prefab);
        foreach (scene; scenes)
        {
            if (sceneShown(composition, scene))
            {
                return composition.nodes[scene].localId;
            }
        }
        return scenes.length == 0 ? null : composition.nodes[scenes[0]].localId;
    }

    private size_t firstDomain()
    {
        foreach (index, node; composition.nodes)
        {
            if (node.kind == CompositionNodeKind.domain)
            {
                return index;
            }
        }
        return size_t.max;
    }

    private size_t ensureTargetDomain(out string error)
    {
        size_t domain = selectedNode < composition.nodes.length ? compositionDomain(composition, selectedNode) :
            viewportDomain();
        if (domain == size_t.max)
        {
            domain = firstDomain();
        }
        if (domain != size_t.max)
        {
            return domain;
        }
        if (!appendStartupDomain(composition.manifestPath, "world", "World", true, error))
        {
            return size_t.max;
        }
        composition = readProjectComposition(projects.openProjectPath());
        return firstDomain();
    }

    private size_t ensureTargetPrefab(string preferredName, out string error)
    {
        size_t prefab = targetPrefab();
        if (prefab != size_t.max)
        {
            return prefab;
        }
        size_t domain = ensureTargetDomain(error);
        if (domain == size_t.max)
        {
            return size_t.max;
        }
        string domainId = composition.nodes[domain].domainIdentifier;
        string baseId = slugIdentifier(domainId.length != 0 ? domainId : preferredName, "scene");
        auto existing = projectPrefabFiles(composition);
        string prefabId = baseId;
        size_t suffix = 2;
        while ((prefabId in existing) !is null ||
            exists(buildPath(composition.sourceRoot, "prefab", prefabId ~ ".json")))
        {
            prefabId = baseId ~ "-" ~ suffix.to!string;
            ++suffix;
        }
        string prefabPath;
        if (!createPrefabFile(composition, prefabId, composition.nodes[domain].name, null, prefabPath, error) ||
            !appendStartupInstance(composition.manifestPath, domainId, prefabId, error))
        {
            return size_t.max;
        }
        composition = readProjectComposition(projects.openProjectPath());
        foreach (index, node; composition.nodes)
        {
            if (node.kind == CompositionNodeKind.prefab && node.prefabPath == prefabPath)
            {
                return index;
            }
        }
        error = "Could not locate newly created prefab '" ~ prefabId ~ "'.";
        return size_t.max;
    }

    private void selectDomainById(string domainId)
    {
        foreach (index, node; composition.nodes)
        {
            if (node.kind == CompositionNodeKind.domain && node.domainIdentifier == domainId)
            {
                selectNode(index, false);
                return;
            }
        }
    }

    private string[3] savedAddPosition;

    /// Opens the Add dialog even when the project contains only its manifest.
    private void beginAddEntity()
    {
        if (projects.openProjectPath().length == 0)
        {
            showStatus("Open a project before adding to it.");
            return;
        }
        refreshAddKinds();
        double[3] position = [0, 0, 0];
        size_t entity = compositionEntity(composition, selectedNode);
        if (entity != size_t.max)
        {
            position = composition.nodes[entity].translation;
            position[0] += 1;
        }
        setField(modelerAddXIdentifier, formatNumber(position[0]));
        setField(modelerAddYIdentifier, formatNumber(position[1]));
        setField(modelerAddZIdentifier, formatNumber(position[2]));
        setField(modelerAddFileIdentifier, "");
        setField(modelerAddErrorIdentifier, "");
        setField(modelerAddNameIdentifier, "");
        addDefaultName = null;
        addKind = 0;
        ulong initial = firstDomain() == size_t.max ? modelerAddGameplayDomain
            : targetPrefab() == size_t.max ? modelerAddNewPrefab
            : twoDimensionalView(modelerView) ? modelerAddQuad2D : modelerAddEmpty;
        if (entity != size_t.max && composition.nodes[entity].localId.startsWith("tiles-") &&
            exists(buildPath(composition.sourceRoot, "asset", "tiles",
                "tiles-" ~ slugIdentifier(composition.nodes[entity].name, "level") ~ ".json")))
        {
            initial = modelerAddTiles;
            setField(modelerAddNameIdentifier, composition.nodes[entity].name);
        }
        cast(void) ui.selectCollectionItem(ui.findControl(modelerAddKindsIdentifier), addKindIdBase + initial, true);
        chooseAddKind(initial);
        openDialog(modelerAddDialogIdentifier);
    }

    /// Follows the kind chosen in the Add dialog: offers its default name, enables only the
    /// relevant fields, and explains what will be created or placed.
    private void chooseAddKind(ulong kind)
    {
        bool wasTiles = addKind == modelerAddTiles;
        bool prefab = kind >= modelerAddPrefabBase;
        bool isDomain = kind == modelerAddGameplayDomain || kind == modelerAddMenuDomain;
        bool isNewPrefab = kind == modelerAddNewPrefab || kind == modelerAddSelection;
        bool isEntity = !prefab && !isDomain && !isNewPrefab;
        string defaultName = prefab ? null : modelerAddDefaultName(kind);
        addKind = prefab || defaultName !is null ? kind : 0;
        string name = fieldText(modelerAddNameIdentifier);
        if (!prefab && defaultName !is null && (name.length == 0 || name == addDefaultName))
        {
            setField(modelerAddNameIdentifier, defaultName);
            addDefaultName = defaultName;
        }
        bool asset = kind == modelerAddAssetFile || kind == modelerAddTiles;
        setField(modelerAddDialogIdentifier ~ ".coordinates", kind == modelerAddTiles ? "Tile set" : "Position");
        if ((kind == modelerAddTiles) != wasTiles)
        {
            foreach (i, field; [modelerAddXIdentifier, modelerAddYIdentifier, modelerAddZIdentifier])
            {
                if (!wasTiles)
                    savedAddPosition[i] = fieldText(field);
                setField(field, wasTiles ? savedAddPosition[i] : i == 0 ? "16" : "0");
            }
            cast(void) ui.setVisible(ui.findControl(modelerAddDialogIdentifier ~ ".size"), !wasTiles);
            if (!wasTiles)
            {
                setField(modelerAddWidthIdentifier, defaultMapWidth.to!string);
                setField(modelerAddHeightIdentifier, defaultMapHeight.to!string);
            }
        }
        cast(void) ui.setEnabled(ui.findControl(modelerAddNameIdentifier), !prefab);
        foreach (identifier; [modelerAddXIdentifier, modelerAddYIdentifier, modelerAddZIdentifier])
        {
            cast(void) ui.setEnabled(ui.findControl(identifier), isEntity);
        }
        cast(void) ui.setEnabled(ui.findControl(modelerAddFileIdentifier), asset);
        cast(void) ui.setEnabled(ui.findControl(modelerAddBrowseIdentifier), asset);
        string hint;
        size_t domain = selectedNode < composition.nodes.length ? compositionDomain(composition, selectedNode) :
            viewportDomain();
        if (domain == size_t.max)
        {
            domain = firstDomain();
        }
        if (isDomain)
        {
            hint = kind == modelerAddGameplayDomain
                ? "Creates a gameplay domain and registers it in manifest.json."
                : "Creates a menu domain and registers it in manifest.json.";
        }
        else if (kind == modelerAddTiles)
            hint = "Cell size, margin, spacing (px). Map size is in cells, for a new map. " ~
                "Choose an image or map JSON. Reopen by name.";
        else if (kind == modelerAddSelection)
            hint = "Copies selected entities and their internal relationships to a reusable prefab. Originals stay in place.";
        else if (isNewPrefab)
        {
            hint = domain == size_t.max
                ? "Creates a World gameplay domain, a prefab file, and places it at startup."
                : "Creates a prefab file and places it in " ~ composition.nodes[domain].name ~ " at startup.";
        }
        else if (prefab)
        {
            hint = domain == size_t.max
                ? "Creates a World gameplay domain and places the prefab in it at startup."
                : "Places the whole prefab in " ~ composition.nodes[domain].name ~ " at startup.";
        }
        else if (asset)
        {
            size_t target = targetPrefab();
            hint = target == size_t.max
                ? "Imports the model file as an entity (creates a domain and prefab if needed)."
                : "Imports the model file as an entity in " ~ baseName(composition.nodes[target].prefabPath) ~ ".";
        }
        else if (addKind != 0)
        {
            size_t target = targetPrefab();
            hint = target == size_t.max
                ? "Creates a domain and prefab if needed, then adds the entity."
                : "Adds to " ~ baseName(composition.nodes[target].prefabPath) ~ ".";
        }
        else
        {
            hint = "Choose what to add.";
        }
        setField(modelerAddHintIdentifier, hint);
    }

    private int mapSide(string field)
    {
        import std.exception : enforce;
        string text = fieldText(field).strip;
        long value = -1;
        try
            value = text.to!long;
        catch (Exception) {}
        enforce(value >= 1 && value <= maxMapSide,
            "Enter the map width and height as whole numbers from 1 to " ~ maxMapSide.to!string ~ ".");
        return cast(int) value;
    }

    /// The map whose size and layers are shown, and the copy of its state that the dialog edits. Nothing changes in
    /// the map until Apply, which is a single change for undo.
    private TileMap editedTiles;
    private TileState tileDraft;
    private int tileDraftLayer;
    private TileAnchor tileDraftAnchor;
    private size_t tileRows;
    /// Painted cells in the layers deleted from the draft, and the loss that Apply last warned about.
    private size_t deletedCells;
    private string acceptedLoss;

    private void openTileSettings(TileMap map)
    {
        editedTiles = map;
        tileDraft = map.state.dup;
        tileDraftLayer = map.layer;
        tileDraftAnchor = TileAnchor.center;
        deletedCells = 0;
        acceptedLoss = null;
        setField(tileMapWidth, map.state.width.to!string);
        setField(tileMapHeight, map.state.height.to!string);
        cast(void) ui.selectDropdownItem(ui.findControl(tileMapAnchor), tileDraftAnchor + 1);
        openDialog(tileMapDialog);
        showTileLayers();
    }

    private void showTileLayers()
    {
        auto list = ui.findControl(tileMapLayers);
        while (tileRows)
            cast(void) ui.removeCollectionItem(list, tileRows--);
        foreach (i, ref layer; tileDraft.layers)
        {
            UiCollectionItem row;
            row.id = ++tileRows;
            size_t painted = layer.painted();
            row.text = row.id.to!string ~ "  " ~ layer.name ~ "   ·   " ~
                (painted ? painted.to!string ~ " painted" : "empty");
            cast(void) ui.insertCollectionItem(list, row);
        }
        cast(void) ui.selectCollectionItem(list, tileDraftLayer + 1, true);
        setField(tileMapName, tileDraft.layers[tileDraftLayer].name);
        setField(tileMapStatus, "");
    }

    /// True when the event belongs to the map dialog.
    private bool handleTileSettings(const UiEvent event)
    {
        if (!event.controlIdentifier.startsWith(tileMapDialog ~ "."))
            return false;
        // Any edit can change what Apply discards, so it warns again.
        if (event.kind == UiEventKind.activated || event.kind == UiEventKind.textChanged ||
            event.kind == UiEventKind.dropdownSelectionChanged)
            acceptedLoss = null;
        bool chosen = event.controlIdentifier == tileMapLayers &&
            (event.kind == UiEventKind.collectionSelectionChanged || event.kind == UiEventKind.collectionActivated);
        if (event.controlIdentifier == tileMapAnchor && event.kind == UiEventKind.dropdownSelectionChanged &&
            event.itemId >= 1 && event.itemId <= TileAnchor.max + 1)
            tileDraftAnchor = cast(TileAnchor)(event.itemId - 1);
        else if (event.kind == UiEventKind.activated || (chosen && event.itemId >= 1 && event.itemId <= tileRows &&
            event.itemId != tileDraftLayer + 1))
            editTileLayers(chosen ? null : event.controlIdentifier[tileMapDialog.length + 1 .. $],
                cast(int) event.itemId - 1);
        return true;
    }

    /// Takes the name typed for the chosen layer, then does `action`, or chooses the layer `next` without one.
    private void editTileLayers(string action, int next)
    {
        try
        {
            // A layer about to be deleted does not need a valid name.
            if (action != "delete")
                tileDraft.renameLayer(tileDraftLayer, fieldText(tileMapName));
            switch (action)
            {
                case null: tileDraftLayer = next; break;
                case "add":
                    string name;
                    for (size_t number = tileDraft.layers.length + 1; ; ++number)
                    {
                        name = "Layer " ~ number.to!string;
                        if (!tileDraft.layers.canFind!(layer => layer.name == name))
                            break;
                    }
                    tileDraftLayer = tileDraft.addLayer(name);
                    break;
                case "back": tileDraftLayer = tileDraft.moveLayer(tileDraftLayer, -1); break;
                case "forward": tileDraftLayer = tileDraft.moveLayer(tileDraftLayer, 1); break;
                case "delete":
                    size_t painted = tileDraft.layers[tileDraftLayer].painted();
                    tileDraft.removeLayer(tileDraftLayer);
                    deletedCells += painted;
                    tileDraftLayer = min(tileDraftLayer, cast(int) tileDraft.layers.length - 1);
                    break;
                default: return;
            }
            showTileLayers();
        }
        catch (Exception ex)
        {
            cast(void) ui.selectCollectionItem(ui.findControl(tileMapLayers), tileDraftLayer + 1, true);
            failDialog(tileMapStatus, ex.msg);
        }
    }

    private void applyTileSettings()
    {
        if (editedTiles is null)
            return;
        try
        {
            tileDraft.renameLayer(tileDraftLayer, fieldText(tileMapName));
            auto next = tileDraft.resized(mapSide(tileMapWidth), mapSide(tileMapHeight), tileDraftAnchor);
            size_t cut;
            foreach (i, ref layer; tileDraft.layers)
                cut += layer.painted() - next.layers[i].painted();
            string loss;
            if (cut)
                loss ~= cut.to!string ~ " painted outside the new size";
            if (deletedCells)
                loss ~= (cut ? " and " : "") ~ deletedCells.to!string ~ " painted in deleted layers";
            if (loss.length && loss != acceptedLoss)
            {
                acceptedLoss = loss;
                failDialog(tileMapStatus, "This discards cells: " ~ loss ~
                    ". Press Apply again to continue. Undo brings them back.");
                return;
            }
            if (next != editedTiles.state)
                editedTiles.apply(next, tileDraftLayer);
            else
                editedTiles.layer = tileDraftLayer;
            editedTiles = null;
            (cast(TilePainter) viewport).tilesChanged();
            closeDialog(tileMapDialog);
            showStatus("Map is " ~ next.width.to!string ~ " × " ~ next.height.to!string ~ " cells in " ~
                next.layers.length.to!string ~ (next.layers.length == 1 ? " layer." : " layers."));
        }
        catch (Exception ex)
        {
            failDialog(tileMapStatus, ex.msg);
        }
    }

    private void openTileMap()
    {
        import bluelava.designer.projects : importProjectFile, writeTileEntities;
        import std.exception : enforce;
        import std.file : readText, write, mkdirRecurse;
        import std.path : dirName;
        auto painter = cast(TilePainter) viewport;
        try
        {
            enforce(painter !is null, "Tile painting needs the live viewport.");
            string name = fieldText(modelerAddNameIdentifier).strip;
            enforce(name.length, "Give the map a name.");
            string id = "tiles-" ~ slugIdentifier(name, "level");
            string root = composition.sourceRoot;
            string data = buildPath(root, "asset", "tiles", id ~ ".json");
            string scenePath = buildPath(root, "asset", "tiles", id ~ ".x3d");
            string scene = "content://@asset:tiles/" ~ id ~ ".x3d";
            string file = fieldText(modelerAddFileIdentifier).strip;
            bool existing = exists(data);
            enforce(!existing || !file.length, "Map already exists. Clear File to reopen or choose a new name.");
            string error;
            TileMap map;
            TileState size;
            if (!existing)
                size = TileState.create(mapSide(modelerAddWidthIdentifier), mapSide(modelerAddHeightIdentifier));
            if (existing || extension(file) == ".json")
            {
                try
                    map = TileMap.decode(readText(existing ? data : file), !existing);
                catch (Exception ex)
                    throw new Exception(baseName(existing ? data : file) ~ ": " ~ ex.msg);
            }
            else
            {
                double w, h;
                if (!artworkSize(file, w, h, error))
                    throw new Exception(error);
                auto atlas = TileSet("atlas", cast(int)w, cast(int)h,
                    fieldText(modelerAddXIdentifier).strip.to!int, fieldText(modelerAddYIdentifier).strip.to!int,
                    fieldText(modelerAddZIdentifier).strip.to!int);
                atlas.validate();

                map = new TileMap(atlas);
            }
            if (!existing)
            {
                size.solid = map.state.solid;
                map.state = size;
            }
            bool importAtlas = !existing && extension(file) != ".json";
            string image = importAtlas ? file : buildPath(root, "asset", map.atlas.image);
            double width, height;
            enforce(artworkSize(image, width, height, error) && width == map.atlas.width &&
                height == map.atlas.height, "Missing atlas or changed image dimensions.");
            size_t prefab = targetPrefab();
            if (existing)
            {
                prefab = size_t.max;
                foreach (row, node; composition.nodes)
                    if (node.kind == CompositionNodeKind.entity && node.localId == id)
                        prefab = node.parent;
                enforce(prefab != size_t.max, "Cannot locate the original tile map prefab.");
            }
            else
                enforce(!exists(scenePath), "Scene file already exists.");

            string manifest = composition.manifestPath;
            bool save()
            {
                if (root != composition.sourceRoot)
                    return false;
                auto transaction = beginResourceEdit();
                scope (exit) endImport(transaction);
                auto before = captureFiles([data, scenePath, manifest]);
                foreach (state; before)
                    if (!state.exists && exists(state.path))
                    {
                        showStatus("Cannot read " ~ state.path);
                        return false;
                    }
                string path;
                try
                {
                    if (prefab == size_t.max)
                        prefab = targetPrefab();
                    if (prefab == size_t.max)
                    {
                        prefab = ensureTargetPrefab(name, error);
                        if (prefab == size_t.max)
                            throw new Exception(error);
                        path = composition.nodes[prefab].prefabPath;
                        before ~= FileState(path, false, null);
                    }
                    else
                    {
                        path = composition.nodes[prefab].prefabPath;
                        auto prior = FileState.capture(path);
                        enforce(prior.exists, "Cannot read the target prefab.");
                        before ~= prior;
                    }
                    if (importAtlas)
                    {
                        string pointer = importProjectFile(composition, file, "asset", "atlases", error, &transaction.watch);
                        if (!pointer.length)
                            throw new Exception(error);
                        map.atlas.image = pointer["@asset:".length .. $];
                        map.atlas.validate();
                    }
                    string host = sceneHost(prefab);
                    bool standalone = !host.length || host == id;
                    bool menu = isMenuDomain(manifest, composition.nodes[prefab].domainIdentifier);
                    mkdirRecurse(dirName(data));
                    string xml = map.scene(standalone ? builtinSceneText(NewEntity.world2D) : null);
                    enforce(xml.length <= maxLevelFile, "The painted cells make a scene of " ~
                        (xml.length / 1_000_000).to!string ~ " MB, and a game can hold at most " ~
                        (maxLevelFile / 1_000_000).to!string ~ " MB in one. Erase some or split the level into two maps.");
                    write(data, map.encode());
                    write(scenePath, xml);
                    if (!writeTileEntities(path, id, name, host, scene, menu, existing, map, error) ||
                        !ensureManifestCapability(manifest, "bluelava.scene.presentation", error) ||
                        (map.runs().length && !enableManifestPhysics(manifest, error)))
                        throw new Exception(error);
                    enforce(getSize(path) <= maxLevelFile, "The map has " ~ map.runs().length.to!string ~
                        " separate solid runs, too many for one prefab. Join solid cells in rows or split the level.");
                }
                catch (Exception ex)
                {
                    foreach (state; before)
                        state.restore(error);
                    if (path.length && !exists(path))
                    {
                        prefab = size_t.max;
                        composition = readProjectComposition(projects.openProjectPath());
                    }
                    showStatus(ex.msg);
                    return false;
                }
                recordModeler("Save " ~ name, before);
                viewport.refreshResources([scene, "content://@asset:" ~ map.atlas.image]);
                reloadComposition(path, id, CompositionNodeKind.entity);
                showStatus("Saved " ~ name ~ " and its collision geometry.");
                return true;
            }
            enforce(painter.openTiles(map, image, &save, () { openTileSettings(map); }), "Cannot open atlas in the viewport.");
            closeDialog(modelerAddDialogIdentifier);
            showStatus(name ~ " • Paint on the active layer. Select a rectangle to stamp it.");
        }
        catch (Exception ex)
        {
            failDialog(modelerAddErrorIdentifier, ex.msg);
        }
    }

    private void confirmAddEntity(string preparedScene = null)
    {
        if (addKind == 0)
        {
            failDialog(modelerAddErrorIdentifier, "Choose what to add.");
            return;
        }
        if (addKind == modelerAddTiles)
        {
            openTileMap();
            return;
        }
        if (addKind == modelerAddStaticBody || addKind == modelerAddDynamicBody ||
            addKind == modelerAddStaticFloor || addKind == modelerAddFallingCrate)
        {
            confirmAddPhysics();
            return;
        }
        if (addKind == modelerAddGameplayDomain || addKind == modelerAddMenuDomain)
        {
            bool gameplay = addKind == modelerAddGameplayDomain;
            string name = fieldText(modelerAddNameIdentifier).strip;
            if (name.length == 0)
            {
                failDialog(modelerAddErrorIdentifier, "Give the domain a name.");
                return;
            }
            string identifier = slugIdentifier(name, gameplay ? "world" : "menu");
            string error;
            FileState[] before = modelerSnapshot();
            if (!appendStartupDomain(composition.manifestPath, identifier, name, gameplay, error))
            {
                failDialog(modelerAddErrorIdentifier, error);
                return;
            }
            recordModeler("Add domain " ~ name, before);
            closeDialog(modelerAddDialogIdentifier);
            showStatus("Created " ~ (gameplay ? "gameplay" : "menu") ~ " domain " ~ name ~ ".");
            reloadComposition(null, null, CompositionNodeKind.domain);
            selectDomainById(identifier);
            return;
        }
        if (addKind == modelerAddSelection)
        {
            string name = fieldText(modelerAddNameIdentifier).strip;
            string id = slugIdentifier(name, "assembly");
            string path, error;
            auto before = captureFiles([buildPath(composition.sourceRoot, "prefab", id ~ ".json")]);
            if (!name.length || !createSelectionPrefab(composition, selectedEntities, id, name, path, error))
            {
                failDialog(modelerAddErrorIdentifier, name.length ? error : "Give the prefab a name.");
                return;
            }
            recordModeler("Create prefab " ~ name, before);
            closeDialog(modelerAddDialogIdentifier);
            showStatus("Created @prefab:" ~ id);
            return;
        }
        if (addKind == modelerAddNewPrefab)
        {
            string name = fieldText(modelerAddNameIdentifier).strip;
            if (name.length == 0)
            {
                failDialog(modelerAddErrorIdentifier, "Give the prefab a name.");
                return;
            }
            string identifier = slugIdentifier(name, "scene");
            string error;
            FileState[] before = modelerSnapshot();
            size_t domain = ensureTargetDomain(error);
            if (domain == size_t.max)
            {
                failDialog(modelerAddErrorIdentifier, error);
                return;
            }
            string domainId = composition.nodes[domain].domainIdentifier;
            string prefabPath;
            if (!createPrefabFile(composition, identifier, name, null, prefabPath, error) ||
                !appendStartupInstance(composition.manifestPath, domainId, identifier, error))
            {
                failDialog(modelerAddErrorIdentifier, error);
                return;
            }
            recordModeler("Add prefab " ~ name, before);
            closeDialog(modelerAddDialogIdentifier);
            showStatus("Created prefab " ~ name ~ " in " ~ composition.nodes[domain].name ~ ".");
            reloadComposition(prefabPath, null, CompositionNodeKind.prefab);
            return;
        }
        if (addKind >= modelerAddPrefabBase)
        {
            size_t index = cast(size_t)(addKind - modelerAddPrefabBase);
            if (index >= addPrefabs.length)
            {
                failDialog(modelerAddErrorIdentifier, "Choose a prefab to place.");
                return;
            }
            string placeError;
            FileState[] before = modelerSnapshot();
            size_t domain = ensureTargetDomain(placeError);
            if (domain == size_t.max)
            {
                failDialog(modelerAddErrorIdentifier, placeError);
                return;
            }
            if (!appendStartupInstance(composition.manifestPath, composition.nodes[domain].domainIdentifier,
                addPrefabs[index], placeError))
            {
                failDialog(modelerAddErrorIdentifier, placeError);
                return;
            }
            recordModeler("Place " ~ addPrefabs[index], before);
            closeDialog(modelerAddDialogIdentifier);
            showStatus("Placed prefab " ~ addPrefabs[index] ~ " in " ~ composition.nodes[domain].name ~ ".");
            reloadComposition(projectPrefabFiles(composition).get(addPrefabs[index], null), null,
                CompositionNodeKind.prefab);
            return;
        }
        string name = fieldText(modelerAddNameIdentifier).strip;
        if (name.length == 0)
        {
            failDialog(modelerAddErrorIdentifier, "Give the entity a name.");
            return;
        }
        double[3] position;
        if (!readNumbers([modelerAddXIdentifier, modelerAddYIdentifier, modelerAddZIdentifier], position))
        {
            failDialog(modelerAddErrorIdentifier, "Position X, Y and Z must be numbers.");
            return;
        }
        string scene;
        string error;
        bool asSceneInstance;
        if (preparedScene.length)
        {
            scene = preparedScene;
        }
        else if (addKind == modelerAddAssetFile)
        {
            string file = fieldText(modelerAddFileIdentifier).strip;
            if (file.length == 0)
            {
                failDialog(modelerAddErrorIdentifier, "Choose a model file.");
                return;
            }
            try
            {
                auto model = ModelImport.forSource(composition.sourceRoot, file);
                if (!model.inProject)
                {
                    beginModelImport(model, true);
                    return;
                }
                scene = model.resource();
            }
            catch (Exception ex)
            {
                failDialog(modelerAddErrorIdentifier, ex.msg);
                return;
            }
        }
        else
        {
            NewEntity kind = newEntityKind(addKind);
            asSceneInstance = kind == NewEntity.world2D || kind == NewEntity.world3D;
            if (!ensureBuiltinScene(kind, scene, error))
            {
                failDialog(modelerAddErrorIdentifier, error);
                return;
            }
        }
        if (addEntity(name, scene, position, error, asSceneInstance, addKind == modelerAddAudioSource))
        {
            closeDialog(modelerAddDialogIdentifier);
        }
        else
        {
            failDialog(modelerAddErrorIdentifier, error);
        }
    }

    /// Writes the project's copy of the built-in scene for `kind` unless it has one, and gives its
    /// resource, or null for a kind without a scene.
    private bool ensureBuiltinScene(NewEntity kind, out string scene, out string error)
    {
        string file = builtinSceneFile(kind);
        if (file.length == 0)
        {
            return true;
        }
        if (ensureSourceFile(composition, buildPath("scene", designerSceneDirectory, file), builtinSceneText(kind),
            error) is null)
        {
            return false;
        }
        if (kind == NewEntity.world2D)
        {
            lightWorldScene();
        }
        scene = "@scene:" ~ designerSceneDirectory ~ "/" ~ file;
        return true;
    }

    /// Appends an entity named `name` at `position` to prefab row `prefab`, or to the target prefab
    /// (creating the first domain and prefab if needed), mounting `scene` or instantiating it as the
    /// prefab's scene host, or giving it an audio source. A scene host added to show the entities
    /// `shown` leaves the selection as it is; otherwise the new entity is selected.
    private bool addEntity(string name, string scene, double[3] position, out string error,
        bool asSceneInstance = false, bool asAudioSource = false, size_t prefab = size_t.max,
        const(string)[] shown = null)
    {
        FileState[] before = modelerSnapshot();
        if (prefab == size_t.max)
        {
            prefab = ensureTargetPrefab(name, error);
        }
        if (prefab == size_t.max)
        {
            return false;
        }
        string host = asSceneInstance ? null : sceneHost(prefab);
        JSONValue[] components;
        if (scene.length != 0)
        {
            // The scene module resolves `content://` resources through the project's provider.
            string componentType = asSceneInstance ? "bluelava.scene.instance" : "bluelava.scene.mount";
            components ~= newComponent(componentType, "scene", "content://" ~ scene);
            size_t domain = compositionDomain(composition, prefab);
            if (asSceneInstance && !domainShowsScene(composition, domain))
            {
                components ~= newSceneView(isMenuDomain(composition.manifestPath,
                    composition.nodes[domain].domainIdentifier));
            }
            if (!ensureManifestCapability(composition.manifestPath, "bluelava.scene.presentation", error))
            {
                return false;
            }
        }
        if (asAudioSource)
        {
            components ~= newAudioSource(position);
            if (!enableManifestAudio(composition.manifestPath, error))
            {
                return false;
            }
        }
        string localId;
        string base = name.toLower.replace(" ", "-");
        if (!appendEntity(composition.nodes[prefab].prefabPath, newEntity(name, components, position, host), base,
            localId, error) ||
            (asSceneInstance && !placeEntitiesInScene(composition.nodes[prefab].prefabPath, localId, error, shown)))
        {
            return false;
        }
        recordModeler("Add " ~ name, before);
        showStatus("Added " ~ name ~ " to " ~ baseName(composition.nodes[prefab].prefabPath) ~ "." ~
            (isCameraScene("content://" ~ scene) && host.length != 0 ?
                " Choose Use in game to see the game through it." : ""));
        if (shown.length != 0)
        {
            refreshComposition();
        }
        else if (asAudioSource)
        {
            propertyNotice = addedAudioSourceStatus(name);
            showStatus(propertyNotice);
            reloadComposition(composition.nodes[prefab].prefabPath, localId, CompositionNodeKind.component, 0);
        }
        else
        {
            reloadComposition(composition.nodes[prefab].prefabPath, localId, CompositionNodeKind.entity);
        }
        return true;
    }

    private void duplicateSelection()
    {
        size_t entity = compositionEntity(composition, selectedNode);
        if (entity == size_t.max || composition.nodes[entity].prefabPath.length == 0)
        {
            showStatus("Select an entity to duplicate.");
            return;
        }
        CompositionNode node = composition.nodes[entity];
        string copy;
        string error;
        FileState[] before = modelerSnapshot();
        if (!duplicateEntity(node.prefabPath, node.localId, copy, error))
        {
            showStatus(error);
            return;
        }
        recordModeler("Duplicate " ~ node.name, before);
        showStatus("Duplicated " ~ node.name ~ ".");
        reloadComposition(node.prefabPath, copy, CompositionNodeKind.entity);
    }

    private void deleteSelection()
    {
        size_t entity = compositionEntity(composition, selectedNode);
        if (entity == size_t.max || composition.nodes[entity].prefabPath.length == 0)
        {
            showStatus("Select an entity to delete.");
            return;
        }
        CompositionNode node = composition.nodes[entity];
        string error;
        FileState[] before = modelerSnapshot();
        foreach (item; resources.uses.get(EntityResources.key(node.prefabPath, node.localId), null))
            if (item.kind == "Screen" && resources.owners[item.path].length == 1 &&
                item.details != "Missing")
            {
                showStatus("Link " ~ item.path ~ " to another entity or delete the screen in UI Designer first.");
                return;
            }
        if (!removeEntity(node.prefabPath, node.localId, error))
        {
            showStatus(error);
            return;
        }
        recordModeler("Delete " ~ node.name, before);
        showStatus("Deleted " ~ node.name ~ ".");
        refreshComposition();
    }

    // --- UI Designer ---

    /// Serves files chosen in Button style before Apply copies them into the project.
    interface ButtonSkinPreviewFiles
    {
        void setPreviewFile(string key, string path);
    }

    /// Gives Button style a preview provider for files that are not yet project assets.
    void attachSkinPreview(ButtonSkinPreviewFiles files)
    {
        skinPreview = files;
    }

    /// Gives the UI Designer its live canvas. Without one it edits through the control tree and
    /// Property Inspector only.
    void attachCanvas(InterfaceCanvas canvas)
    {
        this.canvas = canvas;
        if (canvas !is null)
        {
            canvas.setListener(this);
            showCanvas();
            updateViewportVisibility();
        }
    }

    /// Gives the Flow Editor its canvas. Without one it shows the flow as lists only.
    void attachFlowCanvas(FlowCanvas canvas)
    {
        flowPanel.attach(canvas);
        updateViewportVisibility();
    }

    /// The interface file open in the UI Designer, for tests.
    InterfaceDocument openInterface()
    {
        return uiDocument;
    }

    private string interfaceSourceRoot()
    {
        string path = projects.openProjectPath();
        return path.length == 0 ? null : buildPath(path, "project", "game");
    }

    /// Lists the project's interface files in the file switcher and keeps the open one, or opens
    /// the first.
    private void refreshInterfaces()
    {
        string root = interfaceSourceRoot();
        uiFiles = projectInterfaceFiles(root);
        UiDropdownItem[] items;
        foreach (index, file; uiFiles)
        {
            UiDropdownItem item;
            item.id = index + 1;
            item.value = index + 1;
            item.label = file;
            items ~= item;
        }
        cast(void) ui.setDropdownItems(ui.findControl(designerFileIdentifier), items);
        scope (exit) refreshStartupInterface();
        string keep = uiDocument is null || root.length == 0 ? null : relativeInterfacePath(uiDocument.path);
        size_t chosen = size_t.max;
        foreach (index, file; uiFiles)
        {
            if (file == keep)
            {
                chosen = index;
            }
        }
        if (chosen == size_t.max && uiFiles.length != 0)
        {
            chosen = 0;
        }
        if (chosen == size_t.max)
        {
            uiDocument = null;
            showInterface(size_t.max);
            return;
        }
        if (keep != uiFiles[chosen])
        {
            openInterfaceFile(chosen);
        }
        else
        {
            selectInterfaceFileItem(chosen);
        }
    }

    private void refreshStartupInterface()
    {
        scope (exit) showRunTarget();
        string project = projects.openProjectPath();
        string error;
        string resource = project.length == 0 ? null : readStartupInterface(project, error);
        string current = uiDocument is null ? null : relativeInterfacePath(uiDocument.path);
        string startupFile;
        if (resource.length != 0)
        {
            foreach (file; uiFiles)
            {
                string fileError;
                if (interfaceResource(interfaceSourceRoot(), file, fileError) == resource)
                {
                    startupFile = file;
                    break;
                }
            }
        }
        applyingFields = true;
        scope (exit) applyingFields = false;
        setChecked(designerStartupIdentifier, current.length != 0 && current == startupFile);
        cast(void) ui.setEnabled(ui.findControl(designerStartupIdentifier),
            error.length == 0 && uiDocument !is null);
        cast(void) ui.setVisible(ui.findControl(designerClearMissingStartup),
            resource.length != 0 && startupFile.length == 0);
        if (error.length != 0)
        {
            setField(designerProblemIdentifier, error);
        }
    }

    private void changeStartupInterface(bool enabled)
    {
        if (projects.openProjectPath().length == 0 || (enabled && uiDocument is null))
        {
            return;
        }
        string error;
        string resource;
        if (enabled)
        {
            resource = interfaceResource(interfaceSourceRoot(), relativeInterfacePath(uiDocument.path), error);
        }
        if (error.length != 0 || !writeStartupInterface(projects.openProjectPath(), resource, error))
        {
            refreshStartupInterface();
            setField(designerProblemIdentifier, error);
            return;
        }
        setField(designerProblemIdentifier, "");
        refreshStartupInterface();
    }

    private string relativeInterfacePath(string path)
    {
        import std.path : relativePath;
        string root = interfaceSourceRoot();
        return root.length == 0 ? baseName(path) : relativePath(path, root).replace("\\", "/");
    }

    private void selectInterfaceFileItem(size_t index)
    {
        applyingFields = true;
        scope (exit) applyingFields = false;
        cast(void) ui.selectDropdownItem(ui.findControl(designerFileIdentifier), index + 1);
    }

    private void openInterfaceFile(size_t index)
    {
        if (index >= uiFiles.length)
        {
            return;
        }
        commitInterfaceFields();
        string error;
        InterfaceDocument loaded = InterfaceDocument.load(
            buildNormalizedPath(interfaceSourceRoot(), uiFiles[index]), error);
        uiDocument = loaded;
        uiDirty = false;
        selectInterfaceFileItem(index);
        showInterface(loaded is null ? size_t.max : 0);
        if (loaded is null)
        {
            setField(designerCanvasStatusIdentifier, error);
            showStatus(error);
        }
    }

    private string soundPath;
    private bool whaleCall;

    private void chooseSound(string path, bool whale)
    {
        soundPath = path;
        whaleCall = whale;
        setField(soundSource, path.length ? "Import " ~ baseName(path) :
            whale ? "Whale call · 2 seconds" : "Bubbly click · 0.25 seconds");
        setField(soundName, path.length ? stripExtension(baseName(path)).replace(" ", "-") :
            whale ? "whale-call" : "bubbly-click");
        setField(soundError, "");
    }

    private void confirmSound()
    {
        string problem;
        auto transaction = beginResourceEdit();
        scope (exit) endImport(transaction);
        auto resource = saveProjectSound(interfaceSourceRoot(), fieldText(soundName), soundPath, whaleCall, problem, &transaction.watch);
        if (!resource.length)
        {
            setField(soundError, problem);
            return;
        }
        if (!createSoundOwner(interfaceSourceRoot(), resource, problem))
        {
            setField(soundError, problem);
            return;
        }
        auto prior = EntityResources.init;
        transaction.finish(prior, null);
        closeDialog(soundDialog);
        showInterfaceInspector();
        setField(designerProblemIdentifier, "Saved " ~ resource["content://@audio:".length .. $] ~
            ". Choose Play sound on a button to use it.");
    }

    private void beginNewInterface()
    {
        if (interfaceSourceRoot().length == 0)
        {
            showStatus("Open a project before creating an interface.");
            return;
        }
        setField(designerNewNameIdentifier, "");
        setField(designerNewPreviewIdentifier, InterfaceDocument.destinationPreview(interfaceSourceRoot(), ""));
        setField(designerNewErrorIdentifier, "");
        openDialog(designerNewDialogIdentifier);
        cast(void) ui.focusControl(ui.findControl(designerNewNameIdentifier));
    }

    private void updateNewInterfacePreview()
    {
        setField(designerNewPreviewIdentifier,
            InterfaceDocument.destinationPreview(interfaceSourceRoot(), fieldText(designerNewNameIdentifier)));
        setField(designerNewErrorIdentifier, "");
    }

    private void confirmNewInterface()
    {
        commitInterfaceFields();
        string error;
        InterfaceDocument created = InterfaceDocument.create(interfaceSourceRoot(),
            fieldText(designerNewNameIdentifier), error);
        if (created is null)
        {
            setField(designerNewErrorIdentifier, error);
            return;
        }
        string ownerPath;
        if (!ensureScreenOwner(created, error, &ownerPath))
        {
            string ignored;
            created.removeFile(ignored);
            setField(designerNewErrorIdentifier, error);
            return;
        }
        closeDialog(designerNewDialogIdentifier);
        uiDocument = created;
        uiDirty = false;
        refreshInterfaces();
        showInterface(0);
        showStatus("Created " ~ relativeInterfacePath(created.path) ~ ".");
        if (shownPage == flowPageIdentifier)
        {
            auto before = [FileState(created.path, false)];
            if (ownerPath.length) before ~= FileState(ownerPath, false);
            recordFlow("ui:" ~ created.path, "Add screen " ~ created.identifier(), before);
            flowPanel.screenAdded(projects.openProjectPath(), "screen/" ~ created.identifier());
        }
    }

    private string[] collectInterfaceReferences(string resource, string excludeFile = null)
    {
        string error;
        string[] refs = findStartupInterfaceReferences(projects.openProjectPath(), resource, error);
        refs ~= findInterfaceNavigationReferences(interfaceSourceRoot(), resource, excludeFile);
        return refs;
    }

    private void updateRenameInterfacePreview()
    {
        if (uiDocument is null)
        {
            return;
        }
        string preview = InterfaceDocument.destinationPreview(interfaceSourceRoot(),
            fieldText(designerRenameNameIdentifier), uiDocument.path);
        string[] refs = collectInterfaceReferences(uiDocument.resourceIdentifier());
        if (refs.length != 0)
        {
            preview ~= "\nWill update " ~ to!string(refs.length) ~ " reference" ~
                (refs.length == 1 ? "" : "s") ~ ": " ~ refs.join(", ");
        }
        setField(designerRenamePreviewIdentifier, preview);
        setField(designerRenameErrorIdentifier, "");
    }

    private void beginRenameInterface()
    {
        if (uiDocument is null || interfaceSourceRoot().length == 0)
        {
            showStatus("Choose an interface file before renaming.");
            return;
        }
        commitInterfaceFields();
        setField(designerRenameNameIdentifier, uiDocument.identifier());
        setField(designerRenameErrorIdentifier, "");
        updateRenameInterfacePreview();
        openDialog(designerRenameDialogIdentifier);
        cast(void) ui.focusControl(ui.findControl(designerRenameNameIdentifier));
    }

    private void confirmRenameInterface()
    {
        if (uiDocument is null)
        {
            closeDialog(designerRenameDialogIdentifier);
            return;
        }
        commitInterfaceFields();
        string error;
        if (uiDirty && !uiDocument.save(error))
        {
            setField(designerRenameErrorIdentifier, error);
            return;
        }
        string sourceRoot = interfaceSourceRoot();
        string oldRelative = relativeInterfacePath(uiDocument.path);
        string oldResource;
        string newResource;
        if (!uiDocument.renameTo(sourceRoot, fieldText(designerRenameNameIdentifier),
            oldResource, newResource, error))
        {
            setField(designerRenameErrorIdentifier, error);
            return;
        }
        size_t startupUpdated;
        size_t navUpdated;
        string refError;
        bool refsOk = renameStartupInterfaceReferences(projects.openProjectPath(), oldResource, newResource,
            startupUpdated, refError);
        if (refsOk)
        {
            refsOk = updateInterfaceNavigationReferences(sourceRoot, oldResource, newResource, navUpdated, refError);
        }
        string reloadError;
        InterfaceDocument reloaded = InterfaceDocument.load(uiDocument.path, reloadError);
        if (reloaded !is null)
        {
            uiDocument = reloaded;
        }
        uiDirty = false;
        closeDialog(designerRenameDialogIdentifier);
        refreshInterfaces();
        showInterface(0);
        if (refsOk) refsOk = updateScreenLinks(sourceRoot, oldResource, newResource, refError) &&
            ensureScreenOwner(uiDocument, refError);
        size_t totalUpdated = startupUpdated + navUpdated;
        enum uiFolder = "ui/";
        auto notes = FlowNotes.load(sourceRoot);
        if (notes.renameScreen(oldRelative[uiFolder.length .. $ - ".json".length],
            relativeInterfacePath(uiDocument.path)[uiFolder.length .. $ - ".json".length]))
        {
            try
            {
                write(FlowNotes.file(sourceRoot), notes.text());
            }
            catch (Exception failure)
            {
                refError = failure.msg;
                refsOk = false;
            }
        }
        string message = "Renamed " ~ oldRelative ~ " to " ~ relativeInterfacePath(uiDocument.path);
        if (totalUpdated != 0)
        {
            message ~= " (updated " ~ to!string(totalUpdated) ~ " reference" ~
                (totalUpdated == 1 ? "" : "s") ~ ")";
        }
        message ~= ".";
        if (!refsOk)
        {
            setField(designerProblemIdentifier, refError);
            message ~= " Warning: " ~ refError;
        }
        else
        {
            setField(designerProblemIdentifier, "");
        }
        showStatus(message);
    }

    private void beginDeleteInterface()
    {
        if (uiDocument is null || interfaceSourceRoot().length == 0)
        {
            showStatus("Choose an interface file before deleting.");
            return;
        }
        string relative = relativeInterfacePath(uiDocument.path);
        string resource = uiDocument.resourceIdentifier();
        string message = "Delete " ~ relative ~ " (" ~ resource ~ ")? This cannot be undone.";
        string[] refs = collectInterfaceReferences(resource, relative);
        if (refs.length != 0)
        {
            message ~= "\n\nAffected references that will need updating:\n- " ~ refs.join("\n- ");
        }
        setField(designerDeleteMessageIdentifier, message);
        setField(designerDeleteErrorIdentifier, "");
        openDialog(designerDeleteDialogIdentifier);
    }

    private void confirmDeleteInterface()
    {
        if (uiDocument is null)
        {
            closeDialog(designerDeleteDialogIdentifier);
            return;
        }
        string relative = relativeInterfacePath(uiDocument.path);
        string resource = uiDocument.resourceIdentifier();
        string[] refs = collectInterfaceReferences(resource, relative);
        string error;
        auto prior = EntityResources.scan(interfaceSourceRoot());
        if (!uiDocument.removeFile(error))
        {
            setField(designerDeleteErrorIdentifier, error);
            return;
        }
        if (!updateScreenLinks(interfaceSourceRoot(), resource, null, error)) refs ~= error;
        else (new ResourceEdit(interfaceSourceRoot())).finish(prior, null);
        closeDialog(designerDeleteDialogIdentifier);
        uiDocument = null;
        uiDirty = false;
        refreshInterfaces();
        string message = "Deleted " ~ relative ~ ".";
        if (refs.length != 0)
        {
            string warning = "Missing interface " ~ resource ~ " is still referenced by: " ~ refs.join(", ") ~ ".";
            setField(designerProblemIdentifier, warning);
            message ~= " " ~ warning;
        }
        showStatus(message);
    }

    /// Rebuilds the control tree and selects row `select` in it, the canvas and the Property Inspector.
    private void showInterface(size_t select, size_t[] rows = null)
    {
        selectingInterfaceTree = true;
        scope (exit) selectingInterfaceTree = false;
        setMotionPreview(false);
        cast(void) ui.setEnabled(ui.findControl(designerRenameIdentifier), uiDocument !is null);
        cast(void) ui.setEnabled(ui.findControl(designerDeleteInterfaceIdentifier), uiDocument !is null);
        cast(void) ui.setEnabled(ui.findControl(designerAddImage), uiDocument !is null);
        cast(void) ui.setEnabled(ui.findControl(motionPreview), uiDocument !is null && uiDocument.hasMotion());
        UiControlHandle tree = ui.findControl(designerTreeIdentifier);
        foreach (id; uiTreeIds)
        {
            cast(void) ui.removeCollectionItem(tree, id);
        }
        uiTreeIds = null;
        string location = "Open a project to edit its interface.";
        string status = location;
        if (uiDocument !is null)
        {
            foreach (index, node; uiDocument.nodes)
            {
                UiCollectionItem item;
                item.id = uiTreeIdBase + index + 1;
                item.parentId = node.parent == size_t.max ? 0 : uiTreeIdBase + node.parent + 1;
                item.text = interfaceNodeLabel(node);
                cast(void) ui.insertCollectionItem(tree, item);
                uiTreeIds ~= item.id;
            }
            cast(void) ui.expandAllCollectionItems(tree, true);
            location = "File: " ~ relativeInterfacePath(uiDocument.path);
            status = canvas is null ? "The live canvas needs the Sulfur graphics provider." : "";
        }
        else if (interfaceSourceRoot().length != 0)
        {
            location = "No interface files in ui/ yet.";
            status = "Choose New to create an interface file.";
        }
        setField(designerUiRootIdentifier, location);
        bool supported = uiDocument !is null && uiDocument.supportsBackground();
        string background = supported ? uiDocument.background() : null;
        setField(designerBackgroundIdentifier, background.length == 0 ? "Screen background" :
            "Background: " ~ baseName(contentPath(uiDocument.sourceRoot(), background)));
        cast(void) ui.setEnabled(ui.findControl(designerChooseBackgroundIdentifier), supported);
        cast(void) ui.setEnabled(ui.findControl(designerClearBackgroundIdentifier), background.length != 0);
        refreshLanguages();
        setField(designerCanvasStatusIdentifier, status);
        uiSelected = size_t.max;
        actionIndex = 0;
        selectInterfaceRow(select, false, rows);
    }

    /// Selects row `row` of the open interface. `fromTree` is true when the control tree chose it.
    private void selectInterfaceRow(size_t row, bool fromTree, size_t[] rows = null)
    {
        if (uiDocument is null || row >= uiDocument.nodes.length)
        {
            row = size_t.max;
        }
        if (row != uiSelected)
        {
            actionIndex = 0;
            buttonPreview = 0;
        }
        uiSelected = row;
        uiRows = row == size_t.max ? null : rows.length ? rows.dup : [row];
        if (!fromTree)
        {
            selectingInterfaceTree = true;
            scope (exit) selectingInterfaceTree = false;
            UiControlHandle tree = ui.findControl(designerTreeIdentifier);
            foreach (id; ui.collectionSelectedItems(tree))
                if (id > uiTreeIdBase && !uiRows.canFind(cast(size_t)(id - uiTreeIdBase - 1)))
                    cast(void) ui.selectCollectionItem(tree, id, false);
            foreach (index; uiRows)
                cast(void) ui.selectCollectionItem(tree, uiTreeIdBase + index + 1, true);
            if (row != size_t.max)
                cast(void) ui.scrollCollectionToItem(tree, uiTreeIdBase + row + 1);
        }
        showInterfaceInspector();
        if (canvas !is null)
        {
            showCanvas();
        }
    }

    private void refreshLanguages()
    {
        import bluelava.cooking.localization : readCatalog;
        bool previous = applyingFields;
        applyingFields = true;
        scope (exit) applyingFields = previous;
        previewLanguages = ["", "pseudo"];
        if (uiDocument !is null)
        {
            uiDocument.previewCatalog = null;
            try
            {
                auto catalog = readCatalog(uiDocument.sourceRoot());
                uiDocument.previewCatalog = catalog.data.toString();
                previewLanguages ~= catalog.locales;
            }
            catch (Exception ex) { showStatus(ex.msg); }
        }
        UiDropdownItem[] items;
        ulong selected = 1;
        foreach (i, name; previewLanguages)
        {
            items ~= UiDropdownItem(i + 1, 0, i + 1, i == 0 ? "Source" : i == 1 ? "Pseudo (+30%)" : name);
            if (uiDocument !is null && name == uiDocument.previewLocale) selected = i + 1;
        }
        auto control = ui.findControl(languageSelector);
        cast(void) ui.setDropdownItems(control, items);
        cast(void) ui.selectDropdownItem(control, selected);
    }

    private void showLanguageFields(string id, string literal)
    {
        if (uiDocument is null || !uiDocument.previewCatalog.length) return;
        auto catalog = UiCatalog(uiDocument.previewCatalog);
        string locale = uiDocument.previewLocale;
        if (!(locale in catalog.data["locales"])) locale = catalog.fallback;
        auto entry = catalog.data["locales"][locale];
        string address = uiDocument.identifier() ~ "." ~ id;
        string key = catalog.keyFor(address);
        auto translation = address in catalog.data["bindings"];
        setField(languageArguments, translation && ("arguments" in *translation) ?
            (*translation)["arguments"].toString(JSONOptions.doNotEscapeSlashes) : "");
        string origin;
        string resolved = catalog.label(address, locale, literal, origin);
        string value;
        if (auto field = key in entry["messages"])
            value = field.type == JSONType.string ? field.str : field.toString(JSONOptions.doNotEscapeSlashes);
        setField(languageName, locale);
        setField(languageDefault, catalog.fallback);
        setField(languageKey, key);
        setField(languageValue, value);
        setField(languageFonts, "fonts" in entry ? entry["fonts"].toString(JSONOptions.doNotEscapeSlashes) : "");
        setField(languageAssets, "assets" in entry ? entry["assets"].toString(JSONOptions.doNotEscapeSlashes) : "");
        string status = !key.length ? "Unbound" : origin == locale ? "Explicit" :
            origin.length ? "Missing · inherited from " ~ origin : "Missing · source";
        setField(languageStatus, (resolved.length ? status ~ " · " ~ resolved : "No text") ~
            uiDocument.localizationWarning);
    }

    private void editLanguage(bool extract)
    {
        import bluelava.cooking.localization : readCatalog, saveCatalog, extractCatalog;
        import std.json : JSONValue, parseJSON;
        import std.exception : enforce;
        import std.algorithm : startsWith;
        if (uiDocument is null) return;
        try
        {
            string root = uiDocument.sourceRoot();
            auto catalog = readCatalog(root);
            extractCatalog(root, catalog);
            string name = fieldText(languageName);
            if (!extract)
            {
                enforce(name.length && name != "pseudo", "Enter a locale");
                auto locales = catalog.data["locales"];
                auto entry = name in locales ? locales[name] : parseJSON(`{"messages":{}}`);
                catalog.data["default"] = fieldText(languageDefault);
                foreach (i, field; [languageFonts, languageAssets])
                {
                    string json = fieldText(field);
                    string property = i ? "assets" : "fonts";
                    if (json.length) entry[property] = parseJSON(json);
                    else entry.object.remove(property);
                }
                string key = fieldText(languageKey);
                if (key.length && uiSelected < uiDocument.nodes.length)
                {
                    string id = uiDocument.identifier() ~ "." ~ uiDocument.nodes[uiSelected].identifier;
                    enforce(id in catalog.data["bindings"], "Save a label before binding it");
                    catalog.data["bindings"][id]["key"] = key;
                    string args = fieldText(languageArguments);
                    if (args.length) catalog.data["bindings"][id]["arguments"] = parseJSON(args);
                    else catalog.data["bindings"][id].object.remove("arguments");
                    string value = fieldText(languageValue);
                    if (!value.length) entry["messages"].object.remove(key);
                    else entry["messages"][key] = value.startsWith("{\"") ? parseJSON(value) : JSONValue(value);
                }
                catalog.data["locales"][name] = entry;
            }
            saveCatalog(root, catalog);
            if (!extract) uiDocument.previewLocale = name;
            showInterface(uiSelected);
            showStatus(extract ? "Extracted UI text into asset/localization.json" : "Saved translations for " ~ name);
        }
        catch (Exception ex) { showStatus(ex.msg); }
    }

    private enum ulong languageRowBase = 900_000;
    private enum managedText = [languageMessageKey, languageText, languageFontChain, languageAssetMap, languageWidgets];

    private void openLanguages(string key)
    {
        if (!interfaceSourceRoot().length)
        {
            showStatus("Open a project to edit its languages.");
            return;
        }
        managedLocale = uiDocument is null || uiDocument.previewLocale == "pseudo" ? null : uiDocument.previewLocale;
        managedKey = key;
        setField(languageFilter, "");
        setField(languageNew, "");
        cast(void) ui.setValue(ui.findControl(languageUntranslated), 0);
        if (showLanguages()) openDialog(languageDialog);
    }

    /// Fills the language manager from the saved catalog.
    private bool showLanguages()
    {
        import bluelava.cooking.localization : catalogRows, readCatalog;
        import std.json : JSONType;
        bool previous = applyingFields;
        applyingFields = true;
        scope (exit) applyingFields = previous;
        setField(languageError, "");
        try
        {
            auto catalog = readCatalog(interfaceSourceRoot());
            auto locales = catalog.locales;
            managedLocales = locales;
            if (!locales.canFind(managedLocale)) managedLocale = catalog.fallback;
            foreach (i, field; [languageLocale, languageProjectDefault])
            {
                UiDropdownItem[] items;
                foreach (n, name; locales) items ~= UiDropdownItem(n + 1, 0, n + 1, name);
                auto control = ui.findControl(field);
                cast(void) ui.setDropdownItems(control, items);
                cast(void) ui.selectDropdownItem(control,
                    locales.countUntil(i ? catalog.fallback : managedLocale) + 1);
            }
            cast(void) ui.setEnabled(ui.findControl(languageRemove), managedLocale != catalog.fallback);

            auto list = ui.findControl(languageMessages);
            string[] keys, texts;
            auto rows = catalogRows(catalog, managedLocale);
            string wanted = fieldText(languageFilter).toLower;
            bool untranslated = isChecked(languageUntranslated);
            size_t missing, broken;
            string detail = "Choose a message, or enter a new key and its text.", text;
            foreach (row; rows)
            {
                bool absent = row.origin != managedLocale;
                if (absent) ++missing;
                else if (row.problems.length) ++broken;
                string state = absent ? (row.origin.length ? "Missing, shows " ~ row.origin : "Missing, shows source") :
                    row.problems.join(", ");
                bool current = row.key == managedKey;
                if (current)
                {
                    detail = (state.length ? state : "Translated in " ~ managedLocale) ~
                        (row.source.length ? "\nSource: " ~ row.source : "\nUsed by scripts") ~
                        (row.bindings.length ? "\nControls: " ~ row.bindings.join(", ") : "");
                    if (auto value = row.key in catalog.data["locales"][managedLocale]["messages"])
                        text = value.type == JSONType.string ? value.str : value.toString(JSONOptions.doNotEscapeSlashes);
                }
                if (!current && ((untranslated && !row.problems.length) ||
                    !(row.key ~ " " ~ row.shown ~ " " ~ row.source).toLower.canFind(wanted))) continue;
                keys ~= row.key;
                texts ~= row.key ~ "    " ~ row.shown ~ (state.length ? "    (" ~ state ~ ")" : "");
            }
            // The list keeps its scroll position while it holds the same messages.
            bool same = keys == managedKeys;
            if (!same)
                foreach (i; 0 .. managedKeys.length)
                    cast(void) ui.removeCollectionItem(list, languageRowBase + i);
            foreach (i, row; texts)
            {
                UiCollectionItem item;
                item.id = languageRowBase + i;
                item.text = row;
                if (!same) cast(void) ui.insertCollectionItem(list, item);
                else if (row != managedRows[i]) cast(void) ui.updateCollectionItem(list, item);
            }
            managedKeys = keys;
            managedRows = texts;
            auto chosen = keys.countUntil(managedKey);
            if (chosen >= 0) cast(void) ui.selectCollectionItem(list, languageRowBase + chosen, true);
            cast(void) ui.setEnabled(ui.findControl(languageGo), rows.canFind!(row =>
                row.key == managedKey && row.location.length));
            setField(languageSummary, managedLocale ~ ": " ~ rows.length.to!string ~ " messages, " ~
                missing.to!string ~ " missing, " ~ broken.to!string ~ " with problems");
            setField(languageMessage, detail);
            setField(languageMessageKey, managedKey);
            setField(languageText, text);
            auto entry = catalog.data["locales"][managedLocale];
            foreach (i, name; ["fonts", "assets", "widgets"])
                setField(managedText[2 + i], name in entry ? entry[name].toString(JSONOptions.doNotEscapeSlashes) : "");
            cast(void) ui.setValue(ui.findControl(languageRtl),
                ("rtl" in entry ? entry["rtl"].boolean : UiCatalog.isRightToLeft(managedLocale)) ? 1 : 0);
            managedFields = languageFieldValues();
            return true;
        }
        catch (Exception ex)
        {
            failDialog(languageError, ex.msg);
            return false;
        }
    }

    private string[] languageFieldValues()
    {
        string[] values;
        foreach (field; managedText) values ~= fieldText(field);
        return values ~ (isChecked(languageRtl) ? "1" : "0");
    }

    /// Changes the saved catalog, then refreshes the manager and the canvas.
    private bool changeLanguages(scope void delegate(ref UiCatalog catalog) change, string done)
    {
        import bluelava.cooking.localization : readCatalog, saveCatalog;
        try
        {
            string root = interfaceSourceRoot();
            auto catalog = readCatalog(root);
            change(catalog);
            saveCatalog(root, catalog);
        }
        catch (Exception ex)
        {
            failDialog(languageError, ex.msg);
            return false;
        }
        if (uiDocument !is null)
        {
            refreshLanguages();
            if (!previewLanguages.canFind(uiDocument.previewLocale)) uiDocument.previewLocale = "";
            if (canvas !is null) canvas.show(uiDocument, uiSelected, uiShowHidden, buttonPreview);
            showInterfaceInspector();
        }
        cast(void) showLanguages();
        showStatus(done);
        return true;
    }

    /// Saves the fields of the manager when they differ from the catalog.
    private bool saveLanguage()
    {
        import std.exception : enforce;
        import std.json : JSONValue, parseJSON;
        auto values = languageFieldValues();
        if (values == managedFields) return true;
        string key = values[0].strip;
        bool message = key.length && (key != managedFields[0] || values[1] != managedFields[1]);
        string shown = managedKey;
        if (message) managedKey = key;
        bool saved = changeLanguages((ref catalog) {
            enforce(key.length || !values[1].length, "Enter a message key");
            auto entry = catalog.data["locales"][managedLocale];
            foreach (i, name; ["fonts", "assets", "widgets"])
                if (values[2 + i].length) entry[name] = parseJSON(values[2 + i]);
                else entry.object.remove(name);
            bool rtl = values[$ - 1] == "1";
            if (rtl != UiCatalog.isRightToLeft(managedLocale)) entry["rtl"] = rtl;
            else entry.object.remove("rtl");
            if (message)
            {
                if (!values[1].length) entry["messages"].object.remove(key);
                else entry["messages"][key] = values[1].startsWith(`{"`) ? parseJSON(values[1]) : JSONValue(values[1]);
            }
            catalog.data["locales"][managedLocale] = entry;
        }, "Saved " ~ managedLocale ~ " translations");
        if (!saved) managedKey = shown;
        return saved;
    }

    private void addLanguage()
    {
        import bluelava.modules.ui.localization : canonicalLocale;
        import std.exception : enforce;
        import std.json : parseJSON;
        if (!saveLanguage()) return;
        string name = canonicalLocale(fieldText(languageNew).strip);
        string before = managedLocale;
        managedLocale = name;
        if (changeLanguages((ref catalog) {
            enforce(name.length && name != "pseudo", "Enter a language such as fr-CA");
            enforce(!catalog.locales.canFind!(other => canonicalLocale(other) == name), name ~ " is already in the project");
            catalog.data["locales"][name] = parseJSON(`{"messages":{}}`);
        }, "Added " ~ name)) setField(languageNew, "");
        else managedLocale = before;
    }

    private void removeLanguage()
    {
        import std.exception : enforce;
        string name = managedLocale;
        cast(void) changeLanguages((ref catalog) {
            enforce(name != catalog.fallback, "Choose another project default first");
            catalog.data["locales"].object.remove(name);
        }, "Removed " ~ name);
    }

    /// Opens the interface with the first control that shows the message, and selects the control.
    private void goToMessage()
    {
        import bluelava.cooking.localization : catalogRows, readCatalog;
        if (!saveLanguage()) return;
        try
        {
            foreach (row; catalogRows(readCatalog(interfaceSourceRoot()), managedLocale))
            {
                if (row.key != managedKey || !row.location.length) continue;
                auto file = uiFiles.countUntil(row.location.findSplit("#")[0]);
                if (file < 0) break;
                string locale = managedLocale;
                if (uiDocument is null || relativeInterfacePath(uiDocument.path) != uiFiles[file])
                    openInterfaceFile(file);
                if (uiDocument is null) break;
                uiDocument.previewLocale = locale;
                refreshLanguages();
                string control = row.bindings[0].findSplit("#")[0];
                foreach (index, node; uiDocument.nodes)
                    if (uiDocument.identifier() ~ "." ~ node.identifier == control)
                    {
                        closeDialog(languageDialog);
                        selectInterfaceRow(index, false);
                        return;
                    }
            }
        }
        catch (Exception ex)
        {
            failDialog(languageError, ex.msg);
            return;
        }
        failDialog(languageError, "The control is not in the project any more. Use Extract text to update the list.");
    }

    private bool handleLanguageEvent(const UiEvent event)
    {
        if (applyingFields) return true;
        if (event.controlIdentifier == languageMessages && event.kind == UiEventKind.collectionSelectionChanged)
        {
            if (event.itemId < languageRowBase || event.itemId - languageRowBase >= managedKeys.length) return true;
            string key = managedKeys[cast(size_t) (event.itemId - languageRowBase)];
            if (key == managedKey || !saveLanguage()) return true;
            managedKey = key;
            cast(void) showLanguages();
            return true;
        }
        if (event.kind == UiEventKind.dropdownSelectionChanged && event.itemId)
        {
            if (event.itemId > managedLocales.length) return true;
            string name = managedLocales[cast(size_t) event.itemId - 1];
            if (event.controlIdentifier == languageLocale && name != managedLocale && saveLanguage())
            {
                managedLocale = name;
                cast(void) showLanguages();
            }
            else if (event.controlIdentifier == languageProjectDefault && saveLanguage())
                cast(void) changeLanguages((ref catalog) { catalog.data["default"] = name; },
                    "The project default is " ~ name);
            return true;
        }
        if ((event.controlIdentifier == languageFilter && event.kind == UiEventKind.textChanged) ||
            (event.controlIdentifier == languageUntranslated && event.kind == UiEventKind.checkboxChanged))
        {
            if (saveLanguage()) cast(void) showLanguages();
            return true;
        }
        return false;
    }

    private void showThemeFields()
    {
        bool single = uiDocument !is null && uiRows.length == 1;
        foreach (id; [themeNameField, themeVariantField, themePublish, themeApply, themeReset])
            cast(void) ui.setEnabled(ui.findControl(id), single);
        setField(themeNameField, uiDocument is null ? null : uiDocument.projectTheme);
        setField(themeVariantField, single ? uiDocument.themeVariant(uiSelected) : null);
        string summary = "Select one control to edit a shared style.";
        if (single)
        {
            try
            {
                summary = uiDocument.appearanceSummary(uiSelected);
                string folder = buildPath(uiDocument.sourceRoot(), ".bluelava", "themes");
                import std.file : dirEntries, SpanMode;
                import std.array : join;
                string[] names;
                if (exists(folder))
                    foreach (entry; dirEntries(folder, "*.json", SpanMode.shallow))
                        names ~= stripExtension(baseName(entry.name));
                if (names.length) summary = "Themes · " ~ names.sort().join(", ") ~ "\n" ~ summary;
            }
            catch (Exception ex) { summary = ex.msg; }
        }
        setField(themeSummary, summary);
    }

    private void themeAction(string action)
    {
        import bluelava.cooking.source_parser : projectThemePath, parseUiDefinitionJson;
        import bluelava.modules.ui.api : UiDefinition, validateUiDefinition;
        import std.exception : enforce;
        if (uiDocument is null || uiRows.length != 1) return;
        string name = fieldText(themeNameField).strip;
        string variant = fieldText(themeVariantField).strip;
        bool publish = action == themePublish;
        commitInterfaceFields();
        if (uiDirty) return;
        string error;
        try
        {
            auto path = uiDocument.path;
            auto draft = InterfaceDocument.load(path, error);
            enforce(draft !is null, error);
            auto before = captureFiles([path, publish ? projectThemePath(path, name) : null]);
            scope (failure) foreach (state; before) state.restore(error);
            if (action == themeReset) draft.resetAppearance(uiSelected);
            else draft.applyTheme(uiSelected, name, variant, publish);
            UiDefinition definition;
            enforce(parseUiDefinitionJson(draft.toJsonText(), baseName(path), definition, error, path), error);
            UiFailure failure;
            enforce(validateUiDefinition(definition, failure) == UiStatus.success, failure.describe());
            enforce(draft.save(error) && ensureScreenOwner(draft, error), error);
            string label = publish ? "Publish shared style" : action == themeApply ? "Apply theme" : "Reset local style";
            cast(void) history("ui:" ~ path).record(label, before);
            reloadInterface();
            showStatus(label ~ " saved.");
        }
        catch (Exception ex)
        {
            setField(designerProblemIdentifier, ex.msg);
            showStatus(ex.msg);
        }
    }

    private void showInterfaceInspector()
    {
        applyingFields = true;
        scope (exit) applyingFields = false;
        string selection = uiDocument is null ? "No interface open." : "No control selected.";
        string identifier, text, binding;
        if (uiDocument !is null && uiSelected < uiDocument.nodes.length)
        {
            InterfaceNode node = uiDocument.nodes[uiSelected];
            selection = node.displayKind() ~ (node.parent == size_t.max ? " (root)" : "");
            identifier = node.identifier;
            text = uiDocument.text(uiSelected);
            binding = uiDocument.binding(uiSelected);
        }
        bool group = uiRows.length > 1;
        groupText = group;
        mixedText = false;
        bool single = uiDocument !is null && uiRows.length == 1 && uiSelected < uiDocument.nodes.length;
        cast(void) ui.setVisible(ui.findControl(designerVisibleIdentifier), single);
        if (single)
            setChecked(designerVisibleIdentifier, uiDocument.controlFlag(uiSelected, "visible"));
        cast(void) ui.setVisible(ui.findControl(groupFlags), group);
        cast(void) ui.setEnabled(ui.findControl(clearControls), uiRows.length != 0);
        cast(void) ui.setEnabled(ui.findControl(designerTextField), uiRows.length != 0);
        cast(void) ui.setEnabled(ui.findControl(designerBindingField), uiRows.length != 0);
        foreach (id; [designerIdentifierField, languageSave, designerDeleteIdentifier, designerDuplicateIdentifier,
            designerMoveUpIdentifier, designerMoveDownIdentifier])
            cast(void) ui.setEnabled(ui.findControl(id), uiRows.length != 0 &&
                (!group || (id != designerIdentifierField && id != languageSave)));
        if (group)
        {
            selection = uiRows.length.to!string ~ " controls selected";
            foreach (row; uiRows)
            {
                auto kind = uiDocument.nodes[row].kind;
                groupText &= ["button", "label", "textField", "checkbox"].canFind(kind) && !uiDocument.isImage(row);
                mixedText |= uiDocument.text(row) != text;
            }
            if (groupText && mixedText) selection ~= " · Mixed text";
            if (mixedText || !groupText) text = null;
            identifier = binding = null;
            foreach (key; ["visible", "enabled"])
            {
                bool first = uiDocument.controlFlag(uiSelected, key);
                bool mixed = uiRows.canFind!(row => uiDocument.controlFlag(row, key) != first);
                cast(void) ui.selectDropdownItem(ui.findControl(key == "visible" ? groupVisible : groupEnabled),
                    mixed ? 1 : first ? 2 : 3);
            }
        }
        setField(designerSelectionIdentifier, selection);
        showThemeFields();
        setField(designerIdentifierField, identifier);
        showLanguageFields(identifier, text);
        setField(designerTextField, text);
        setField(designerBindingField, binding);
        bool image = !group && uiDocument !is null && uiDocument.isImage(uiSelected);
        cast(void) ui.setVisible(ui.findControl(designerImageGroupIdentifier), image);
        cast(void) ui.setVisible(ui.findControl(designerTextField ~ ".group"), !image && (!group || groupText));
        cast(void) ui.setVisible(ui.findControl(designerBindingField ~ ".group"), !image && !group);
        cast(void) ui.setVisible(ui.findControl(typographyButton), !image);
        if (image)
        {
            string source = formatImageSource(uiDocument.imageSource(uiSelected));
            setField(designerImageSourceIdentifier, source.length == 0 ? "Source: none" : "Source: " ~ source);
        }
        showSize();
        bool button = !group && uiDocument !is null && uiDocument.isButton(uiSelected);
        setField(designerProblemIdentifier, "");
        cast(void) ui.setVisible(ui.findControl(buttonActionField ~ ".group"), button);
        cast(void) ui.setVisible(ui.findControl(buttonStyleRow), button);
        if (button)
        {
            showButtonAction();
            cast(void) ui.selectDropdownItem(ui.findControl(buttonStatePreview), buttonPreview + 1);
        }
        else
        {
            cast(void) ui.setVisible(ui.findControl(actionTools), false);
            cast(void) ui.setVisible(ui.findControl(buttonActionTargetField ~ ".group"), false);
            cast(void) ui.setVisible(ui.findControl(buttonActionValueField ~ ".group"), false);
        }
        cast(void) ui.setEnabled(ui.findControl(motionButton),
            !group && uiDocument !is null && uiDocument.supportsMotion(uiSelected));
        cast(void) ui.setEnabled(ui.findControl(layoutButton),
            !group && uiDocument !is null && uiSelected < uiDocument.nodes.length);
        cast(void) ui.setEnabled(ui.findControl(typographyButton),
            !group && !image && uiDocument !is null && uiDocument.supportsTypography(uiSelected));
        showAmbientSound();
    }

    /// Draws the open interface again, then shows the size that gave the selected control.
    private void showCanvas()
    {
        canvas.show(uiDocument, uiSelected, uiShowHidden, buttonPreview, uiRows);
        showSize();
    }

    private void showSize()
    {
        bool single = uiDocument !is null && uiRows.length == 1 && uiSelected < uiDocument.nodes.length;
        cast(void) ui.setVisible(ui.findControl(designerSizeIdentifier), single);
        if (!single)
        {
            return;
        }
        double x, y, width, height;
        auto placement = uiDocument.controlLayout(uiSelected);
        bool measured = canvas !is null && canvas.controlBounds(uiSelected, x, y, width, height);
        showGeometry(placement, measured ? sizeText(width) : authoredSize(placement.width),
            measured ? sizeText(height) : authoredSize(placement.height));
    }

    private void showGeometry(const PreviewPlacement placement, string width, string height)
    {
        string position = placement.absolute ?
            "Position: " ~ layoutText(placement.x) ~ ", " ~ layoutText(placement.y) ~ " px" : "";
        bool image = uiDocument.isImage(uiSelected);
        if (image)
        {
            setField(designerImagePositionIdentifier, position);
        }
        string text = "Size: " ~ width ~ " × " ~ height ~ " px" ~
            (position.length && !image ? "\n" ~ position : "");
        auto axes = uiDocument.resizeAxes(uiSelected);
        if (uiSelected != 0 && !(axes[0].enabled && axes[1].enabled))
        {
            text ~= "\nLayout sets the " ~ (axes[1].enabled ? "width" : axes[0].enabled ? "height" :
                "width and height");
        }
        setField(designerSizeIdentifier, text);
    }

    private static string sizeText(double number)
    {
        import std.math : round;
        return layoutText(round(number * 100) / 100);
    }

    private static string authoredSize(const PreviewSize size)
    {
        return size.kind == UiSizeKind.fixed ? layoutText(size.value) : size.kind == UiSizeKind.percent ?
            layoutText(size.value) ~ "%" : size.kind == UiSizeKind.fill ? "fill" : "auto";
    }

    private void showAmbientSound()
    {
        import std.algorithm.searching : canFind;
        enum audioPrefix = "content://@audio:";
        auto soundControl = ui.findControl(designerAmbientSoundField);
        auto intervalRow = ui.findControl(designerAmbientIntervalRow);
        if (uiDocument is null)
        {
            ambientSoundOptions = null;
            cast(void) ui.setDropdownItems(soundControl, [UiDropdownItem(1, 0, 1, "None")]);
            cast(void) ui.selectDropdownItem(soundControl, 1);
            cast(void) ui.setEnabled(soundControl, false);
            cast(void) ui.setVisible(intervalRow, false);
            return;
        }
        UiAmbientSound saved = uiDocument.ambientSound();
        ambientSoundOptions = [""];
        UiDropdownItem[] items = [UiDropdownItem(1, 0, 1, "None")];
        ulong selected = saved.resource.length == 0 ? 1 : 0;
        foreach (resource; projectAudioResources(interfaceSourceRoot()))
        {
            ulong id = items.length + 1;
            string caption = resource.startsWith(audioPrefix) ? resource[audioPrefix.length .. $] : resource;
            ambientSoundOptions ~= resource;
            items ~= UiDropdownItem(id, 0, id, caption);
            if (resource == saved.resource)
            {
                selected = id;
            }
        }
        if (selected == 0)
        {
            selected = items.length + 1;
            string shortName = saved.resource.startsWith(audioPrefix)
                ? saved.resource[audioPrefix.length .. $] : saved.resource;
            items ~= UiDropdownItem(selected, 0, selected, "Missing: " ~ shortName);
            if (fieldText(designerProblemIdentifier).length == 0)
            {
                setField(designerProblemIdentifier,
                    "Ambient sound '" ~ shortName ~ "' is missing from audio/.");
            }
        }
        cast(void) ui.setEnabled(soundControl, true);
        cast(void) ui.setDropdownItems(soundControl, items);
        cast(void) ui.selectDropdownItem(soundControl, selected);
        bool hasSound = saved.resource.length != 0;
        cast(void) ui.setVisible(intervalRow, hasSound);
        if (hasSound)
        {
            setField(designerAmbientMinField, layoutText(saved.minIntervalSeconds));
            setField(designerAmbientMaxField, layoutText(saved.maxIntervalSeconds));
        }
    }

    private void changeAmbientSound(ulong id)
    {
        if (uiDocument is null || id == 0 || id > ambientSoundOptions.length)
        {
            return;
        }
        commitInterfaceFields();
        UiAmbientSound next = uiDocument.ambientSound();
        string selectedResource = ambientSoundOptions[id - 1];
        if (selectedResource == next.resource)
        {
            return;
        }
        if (selectedResource.length == 0)
        {
            next = UiAmbientSound.init;
        }
        else
        {
            if (next.resource.length == 0)
            {
                next = UiAmbientSound.init;
            }
            next.resource = selectedResource;
        }
        string error;
        if (uiDocument.setAmbientSound(next, error))
        {
            uiDirty = true;
            saveInterface("Change ambient sound");
        }
        showInterfaceInspector();
        if (error.length != 0)
        {
            setField(designerProblemIdentifier, error);
        }
    }

    private void commitAmbientSound(ref string problem)
    {
        import std.conv : ConvException;
        if (uiDocument is null)
        {
            return;
        }
        UiAmbientSound current = uiDocument.ambientSound();
        if (current.resource.length == 0)
        {
            return;
        }
        string minRaw = fieldText(designerAmbientMinField).strip;
        string maxRaw = fieldText(designerAmbientMaxField).strip;
        double minSeconds;
        double maxSeconds;
        try
        {
            minSeconds = minRaw.to!double;
            maxSeconds = maxRaw.to!double;
        }
        catch (ConvException)
        {
            string message = "Ambient sound intervals must be numbers in seconds.";
            problem = problem.length == 0 ? message : problem ~ " " ~ message;
            return;
        }
        if (minSeconds == current.minIntervalSeconds && maxSeconds == current.maxIntervalSeconds)
        {
            return;
        }
        UiAmbientSound next = current;
        next.minIntervalSeconds = minSeconds;
        next.maxIntervalSeconds = maxSeconds;
        string error;
        if (uiDocument.setAmbientSound(next, error))
        {
            uiDirty = true;
        }
        else
        {
            problem = problem.length == 0 ? error : problem ~ " " ~ error;
        }
    }

    private string[] flowActionTargetOptions(InterfaceDocument document, string kind, out string[] labels)
    {
        import std.algorithm.searching : canFind;
        string sourceRoot = interfaceSourceRoot();
        string current = relativeInterfacePath(document.path);
        string[] values;
        labels = null;
        if (kind == "pushOverlay" || kind == "popOverlay")
        {
            if (kind == "popOverlay")
            {
                values ~= "";
                labels ~= "Top overlay";
            }
            string error;
            string currentResource = interfaceResource(sourceRoot, current, error);
            foreach (file; uiFiles)
            {
                if (file == current)
                {
                    continue;
                }
                string resource = interfaceResource(sourceRoot, file, error);
                if (resource.length != 0 && resource != currentResource)
                {
                    enum uiPrefix = "content://@ui:";
                    values ~= resource;
                    labels ~= resource.startsWith(uiPrefix) ? resource[uiPrefix.length .. $] : resource;
                }
            }
            return values;
        }
        if (kind == "loadScene")
        {
            foreach (domainId; projectSceneDomains(sourceRoot))
            {
                values ~= domainId;
                labels ~= domainId;
            }
            return values;
        }
        if (actionTargetsControl(kind))
        {
            bool needMotion = actionTargetsAnimation(kind);
            foreach (row, node; document.nodes)
            {
                if (node.identifier.length == 0)
                {
                    continue;
                }
                if (needMotion && !document.motion(row).enabled)
                {
                    continue;
                }
                if (!values.canFind(node.identifier))
                {
                    values ~= node.identifier;
                    labels ~= node.identifier ~ " (" ~ node.displayKind() ~ ")";
                }
            }
            return values;
        }
        if (kind == "playSound")
        {
            foreach (resource; projectAudioResources(sourceRoot))
            {
                enum audioPrefix = "content://@audio:";
                values ~= resource;
                labels ~= resource.startsWith(audioPrefix) ? resource[audioPrefix.length .. $] : resource;
            }
            return values;
        }
        if (kind == "resetSettings")
        {
            values = ["", "audio", "graphics", "window", "ui", "accessibility"];
            labels = ["All options", "Audio", "Graphics", "Window", "UI", "Accessibility"];
            return values;
        }
        if (actionTargetsState(kind))
        {
            foreach (stateTarget; projectStateTargets(sourceRoot))
            {
                values ~= stateTarget;
                labels ~= stateTarget;
            }
            // Also include any custom `state:<key>` already referenced by bindings or actions in this file.
            foreach (row; 0 .. document.nodes.length)
            {
                string bound = document.binding(row);
                if (bound.startsWith("script:"))
                {
                    string key = "state:" ~ bound["script:".length .. $];
                    if (!values.canFind(key))
                    {
                        values ~= key;
                        labels ~= key;
                    }
                }
                else if (bound.startsWith("setting:") && !values.canFind(bound))
                {
                    values ~= bound;
                    labels ~= bound;
                }
            }
            return values;
        }
        return values;
    }

    /// What the project lacks for the button's action `kind` to work, or null.
    private string sessionActionAdvice(InterfaceDocument document, size_t row, string kind)
    {
        string prerequisite = sessionActionPrerequisite(interfaceSourceRoot(), kind);
        if (prerequisite.length == 0 && (kind == "newGame" || kind == "continueGame"))
        {
            ButtonAction[] actions;
            foreach (index; 0 .. document.buttonActionCount(row))
            {
                actions ~= document.buttonAction(row, index);
            }
            prerequisite = gameStartGuidance(interfaceSourceRoot(), actions);
        }
        return prerequisite;
    }

    private void showButtonAction()
    {
        import std.algorithm.searching : canFind;
        buttonActions = projectButtonActions(interfaceSourceRoot(), relativeInterfacePath(uiDocument.path), uiFiles);
        size_t count = uiDocument.buttonActionCount(uiSelected);
        if (actionIndex > count)
            actionIndex = 0;
        bool adding = count && actionIndex == count;
        setField(actionCaption, adding ? "New click action" : count > 1 ?
            "Click action " ~ (actionIndex + 1).to!string ~ " of " ~ count.to!string : "Click action");
        cast(void) ui.setVisible(ui.findControl(actionTools), count > 0);
        cast(void) ui.setEnabled(ui.findControl(actionPrevious), actionIndex > 0);
        cast(void) ui.setEnabled(ui.findControl(actionNext), actionIndex + 1 < count);
        cast(void) ui.setEnabled(ui.findControl(actionAdd), !adding);
        cast(void) ui.setEnabled(ui.findControl(actionEarlier), !adding && actionIndex > 0);
        cast(void) ui.setEnabled(ui.findControl(actionLater), actionIndex + 1 < count);
        auto saved = uiDocument.buttonAction(uiSelected, actionIndex);
        bool isFlow = flowActionKinds.canFind(saved.kind);
        UiDropdownItem[] items;
        ulong selected;
        foreach (index, action; buttonActions)
        {
            ulong id = index + 1;
            string caption = flowActionKinds.canFind(action.kind) ? action.kindLabel() : action.label();
            if (!action.kind.length && count > 0)
                caption = adding ? "Choose an action" : "Remove this action";
            items ~= UiDropdownItem(id, 0, id, caption);
            if (isFlow ? saved.kind == action.kind : saved == action)
            {
                selected = id;
            }
        }
        if (selected == 0)
        {
            selected = items.length + 1;
            items ~= UiDropdownItem(selected, 0, selected, "Missing: " ~ saved.label());
            string message = "Choose an available action or None.";
            if (saved.kind == "handler")
            {
                foreach (item; projectGameHandlers(interfaceSourceRoot()))
                {
                    if (item.scriptIdentifier == saved.target && item.handlerName == saved.handler)
                    {
                        if (!item.scriptExists || !item.functionExists)
                        {
                            message = "Handler '" ~ saved.target ~ "." ~ saved.handler ~
                                "' is missing or renamed in " ~ item.scriptRelative ~
                                ". Update or unregister it in the Script Editor.";
                        }
                        else if (!item.compatible)
                        {
                            message = "Handler '" ~ saved.target ~ "." ~ saved.handler ~
                                "' in " ~ item.scriptRelative ~
                                " takes arguments. UI handlers must take zero arguments.";
                        }
                        break;
                    }
                }
            }
            setField(designerProblemIdentifier, message);
        }
        auto control = ui.findControl(buttonActionField);
        cast(void) ui.setDropdownItems(control, items);
        cast(void) ui.selectDropdownItem(control, selected);

        bool showTarget = actionUsesTargetDropdown(saved.kind);
        bool showValue = saved.kind == "setState";
        cast(void) ui.setVisible(ui.findControl(buttonActionTargetField ~ ".group"), showTarget);
        cast(void) ui.setVisible(ui.findControl(buttonActionValueField ~ ".group"), showValue);
        buttonActionTargets = null;
        if (showTarget)
        {
            string[] targetLabels;
            buttonActionTargets = flowActionTargetOptions(uiDocument, saved.kind, targetLabels);
            UiDropdownItem[] targetItems;
            ulong targetSelected;
            foreach (index, target; buttonActionTargets)
            {
                ulong id = index + 1;
                targetItems ~= UiDropdownItem(id, 0, id, targetLabels[index]);
                if (target == saved.target)
                {
                    targetSelected = id;
                }
            }
            if (targetSelected == 0)
            {
                if (saved.target.length != 0)
                {
                    targetSelected = targetItems.length + 1;
                    targetItems ~= UiDropdownItem(targetSelected, 0, targetSelected,
                        "Missing: " ~ saved.target);
                    setField(designerProblemIdentifier,
                        "Action target '" ~ saved.target ~ "' is missing or renamed.");
                }
                else if (targetItems.length == 0)
                {
                    targetSelected = 1;
                    targetItems ~= UiDropdownItem(1, 0, 1, "No available targets");
                    setField(designerProblemIdentifier, "No valid targets available for this action.");
                }
            }
            auto targetControl = ui.findControl(buttonActionTargetField);
            cast(void) ui.setDropdownItems(targetControl, targetItems);
            cast(void) ui.selectDropdownItem(targetControl, targetSelected);
        }
        if (showValue)
        {
            setField(buttonActionValueField, saved.value);
        }
        if (selected != 0 && actionIsSessionFlow(saved.kind) && fieldText(designerProblemIdentifier).length == 0)
        {
            string prerequisite = sessionActionAdvice(uiDocument, uiSelected, saved.kind);
            if (prerequisite.length != 0)
            {
                setField(designerProblemIdentifier, prerequisite);
            }
        }
    }

    private void navigateAction(string command)
    {
        if (uiDocument is null || !uiDocument.isButton(uiSelected))
            return;
        commitInterfaceFields();
        size_t count = uiDocument.buttonActionCount(uiSelected);
        if (command == actionAdd)
            actionIndex = count;
        else
        {
            bool earlier = command == actionPrevious || command == actionEarlier;
            if (earlier ? actionIndex == 0 : actionIndex + 1 >= count)
                return;
            size_t next = earlier ? actionIndex - 1 : actionIndex + 1;
            if (command == actionEarlier || command == actionLater)
            {
                string error;
                if (!uiDocument.moveButtonAction(uiSelected, actionIndex, next, error))
                {
                    setField(designerProblemIdentifier, error);
                    return;
                }
                uiDirty = true;
                saveInterface("Move click action");
            }
            actionIndex = next;
        }
        showInterfaceInspector();
    }

    private void changeButtonAction(ulong id)
    {
        import std.algorithm.searching : canFind;
        if (uiDocument is null || !uiDocument.isButton(uiSelected) || id == 0 || id > buttonActions.length)
        {
            return;
        }
        ButtonAction action = buttonActions[id - 1];
        auto current = uiDocument.buttonAction(uiSelected, actionIndex);
        if (flowActionKinds.canFind(action.kind))
        {
            if (current.kind == action.kind)
            {
                return;
            }
            if (actionUsesTargetDropdown(action.kind))
            {
                string[] labels;
                string[] options = flowActionTargetOptions(uiDocument, action.kind, labels);
                if (action.kind == "playSound" && !options.length)
                {
                    showInterfaceInspector();
                    setField(designerProblemIdentifier, "Use Sounds to add an effect first.");
                    return;
                }
                if (options.length != 0)
                {
                    action.target = options[0];
                }
            }
            if (action.kind == "setState")
            {
                action.value = "true";
            }
        }
        else if (action == current)
        {
            return;
        }
        commitInterfaceFields();
        string error;
        if (!buttonActions.canFind(ButtonAction(action.kind,
            flowActionKinds.canFind(action.kind) ? "" : action.target, action.handler)))
        {
            error = "The action target is no longer available.";
        }
        else if (uiDocument.setButtonAction(uiSelected, action, error, actionIndex))
        {
            uiDirty = true;
            if (!action.kind.length && actionIndex)
                --actionIndex;
            saveInterface("Change button action");
        }
        showInterfaceInspector();
        if (error.length != 0)
        {
            setField(designerProblemIdentifier, error);
        }
    }

    private void changeButtonActionTarget(ulong id)
    {
        if (uiDocument is null || !uiDocument.isButton(uiSelected) || id == 0 || id > buttonActionTargets.length)
        {
            return;
        }
        auto current = uiDocument.buttonAction(uiSelected, actionIndex);
        if (!actionUsesTargetDropdown(current.kind))
        {
            return;
        }
        string nextTarget = buttonActionTargets[id - 1];
        if (nextTarget == current.target)
        {
            return;
        }
        commitInterfaceFields();
        current.target = nextTarget;
        string error;
        if (uiDocument.setButtonAction(uiSelected, current, error, actionIndex))
        {
            uiDirty = true;
            saveInterface("Change button action target");
        }
        showInterfaceInspector();
        if (error.length != 0)
        {
            setField(designerProblemIdentifier, error);
        }
    }

    private bool isInterfaceField(string identifier)
    {
        return identifier == designerIdentifierField || identifier == designerTextField ||
            identifier == designerBindingField || identifier == buttonActionValueField ||
            identifier == designerAmbientMinField || identifier == designerAmbientMaxField;
    }

    /// Shows an edit of the Text or Identifier field on the canvas as it is typed. The file is
    /// written when the field is committed.
    private void previewInterfaceField(string identifier)
    {
        if (uiDocument is null || uiSelected >= uiDocument.nodes.length)
        {
            return;
        }
        if (uiRows.length > 1)
        {
            if (groupText && identifier == designerTextField)
            {
                applyGroupText(fieldText(identifier));
                if (canvas !is null) showCanvas();
            }
            return;
        }
        if (identifier == designerTextField)
        {
            string text = fieldText(designerTextField);
            if (text != uiDocument.text(uiSelected))
            {
                uiDocument.setText(uiSelected, text);
                uiDirty = true;
            }
        }
        else if (identifier == designerIdentifierField)
        {
            string error;
            string before = uiDocument.nodes[uiSelected].identifier;
            if (uiDocument.setIdentifier(uiSelected, fieldText(designerIdentifierField), error))
            {
                uiDirty = uiDirty || before != uiDocument.nodes[uiSelected].identifier;
                setField(designerProblemIdentifier, "");
            }
            else
            {
                setField(designerProblemIdentifier, error);
            }
        }
        else
        {
            return;
        }
        refreshTreeLabel(uiSelected);
        if (canvas !is null)
        {
            showCanvas();
        }
    }

    private void refreshTreeLabel(size_t row)
    {
        if (uiDocument is null || row >= uiDocument.nodes.length)
        {
            return;
        }
        UiCollectionItem item;
        item.id = uiTreeIdBase + row + 1;
        InterfaceNode node = uiDocument.nodes[row];
        item.parentId = node.parent == size_t.max ? 0 : uiTreeIdBase + node.parent + 1;
        item.text = interfaceNodeLabel(node);
        cast(void) ui.updateCollectionItem(ui.findControl(designerTreeIdentifier), item);
    }

    /// Applies the Property Inspector's fields to the selected control and writes the file when
    /// anything changed. A refused identifier or binding is restored and explained.
    private void applyGroupText(string value)
    {
        foreach (row; uiRows)
        {
            if (uiDocument.text(row) == value) continue;
            uiDocument.setText(row, value);
            refreshTreeLabel(row);
            uiDirty = true;
        }
        mixedText = false;
    }

    private void commitInterfaceFields()
    {
        if (applyingFields || uiDocument is null)
        {
            return;
        }
        string problem;
        string error;
        commitAmbientSound(problem);
        if (uiRows.length > 1)
        {
            string text = fieldText(designerTextField);
            if (groupText && (!mixedText || text.length)) applyGroupText(text);
            saveInterface("Edit controls");
            showInterfaceInspector();
            setField(designerProblemIdentifier, problem);
            if (canvas !is null) showCanvas();
            return;
        }
        if (uiSelected >= uiDocument.nodes.length)
        {
            saveInterface();
            showInterfaceInspector();
            if (problem.length != 0)
            {
                setField(designerProblemIdentifier, problem);
            }
            return;
        }
        string before = uiDocument.nodes[uiSelected].identifier;
        if (uiDocument.setIdentifier(uiSelected, fieldText(designerIdentifierField), error))
        {
            uiDirty = uiDirty || before != uiDocument.nodes[uiSelected].identifier;
        }
        else
        {
            problem = error;
        }
        if (uiDocument.isButton(uiSelected))
        {
            auto action = uiDocument.buttonAction(uiSelected, actionIndex);
            if (action.kind == "setState")
            {
                string nextValue = fieldText(buttonActionValueField);
                if (nextValue != action.value)
                {
                    action.value = nextValue;
                    if (uiDocument.setButtonAction(uiSelected, action, error, actionIndex))
                    {
                        uiDirty = true;
                    }
                    else if (problem.length == 0)
                    {
                        problem = error;
                    }
                }
            }
        }
        if (!uiDocument.isImage(uiSelected))
        {
            string text = fieldText(designerTextField);
            if (text != uiDocument.text(uiSelected))
            {
                uiDocument.setText(uiSelected, text);
                uiDirty = true;
            }
            string binding = fieldText(designerBindingField).strip;
            if (binding != uiDocument.binding(uiSelected))
            {
                if (uiDocument.setBinding(uiSelected, binding, error))
                {
                    uiDirty = true;
                }
                else
                {
                    problem = problem.length == 0 ? error : problem ~ " " ~ error;
                }
            }
        }
        saveInterface();
        refreshTreeLabel(uiSelected);
        showInterfaceInspector();
        setField(designerProblemIdentifier, problem);
        if (canvas !is null)
        {
            showCanvas();
        }
    }

    private bool ensureScreenOwner(InterfaceDocument document, out string error, string* createdPath = null)
    {
        auto root = interfaceSourceRoot();
        auto index = EntityResources.scan(root);
        string id = document.resourceIdentifier();
        auto path = index.paths.get(id["content://".length .. $], null);
        return path in index.owners || linkScreen(root, id, null, null, error, createdPath);
    }

    private void saveInterface(string label = null)
    {
        if (uiDocument is null || !uiDirty)
        {
            return;
        }
        string error;
        auto prior = EntityResources.scan(interfaceSourceRoot());
        FileState before = FileState.capture(uiDocument.path);
        bool saved = uiDocument.save(error);
        if (saved && ensureScreenOwner(uiDocument, error))
        {
            recordResources(history("ui:" ~ uiDocument.path), label.length != 0 ? label :
                "Edit " ~ relativeInterfacePath(uiDocument.path), [before], prior);
            uiDirty = false;
            showStatus("Saved " ~ relativeInterfacePath(uiDocument.path) ~ ".");
        }
        else
        {
            if (saved)
            {
                string ignored;
                before.restore(ignored);
                reloadInterface();
            }
            showStatus(error);
        }
    }

    /// Runs a structural edit: `edit` returns the row to select, or `size_t.max` with `error` set.
    private void editInterface(size_t delegate(out string error) edit, string done)
    {
        if (uiDocument is null)
        {
            showStatus("Choose or create an interface file first.");
            return;
        }
        commitInterfaceFields();
        string error;
        size_t row = edit(error);
        if (error.length != 0)
        {
            showStatus(error);
            if (row == size_t.max)
            {
                return;
            }
        }
        if (row == size_t.max)
        {
            return;
        }
        uiDirty = true;
        saveInterface(done.length != 0 && done[$ - 1] == '.' ? done[0 .. $ - 1] : done);
        showInterface(row);
        if (error.length == 0 && done.length != 0)
        {
            showStatus(done);
        }
    }

    private string[buttonStates.length] buttonSkins;
    private bool[buttonStates.length] pickedSkin;
    private PreviewSkin[buttonStates.length] buttonSkinArt;
    private bool[buttonStates.length] invalidSkin;

    private void showButtonSkin(size_t index, string path, bool picked)
    {
        buttonSkins[index] = path;
        pickedSkin[index] = picked;
        invalidSkin[index] = false;
        string prefix = buttonStylePrefix ~ buttonStates[index] ~ ".";
        string file = picked ? path : contentPath(composition.sourceRoot, path);
        setField(prefix ~ "skin", file.length ? baseName(file) : "Choose SVG");
        cast(void) ui.setEnabled(ui.findControl(prefix ~ "clear"), path.length != 0);
        if (picked)
        {
            buttonSkinArt[index] = PreviewSkin.init;
            buttonSkinArt[index].resource = path;
            if (skinPreview !is null)
            {
                skinPreview.setPreviewFile(buttonStates[index], path);
            }
            string problem;
            if (path.length != 0 && !validateScreenArtwork(path, problem))
            {
                invalidSkin[index] = true;
                setField(buttonStyleError, problem);
            }
        }
        else if (uiDocument !is null && uiDocument.isButton(uiSelected) && path.length != 0)
        {
            buttonSkinArt[index] = uiDocument.buttonSkinArtwork(uiSelected, buttonStates[index]);
        }
        else
        {
            buttonSkinArt[index] = PreviewSkin.init;
            buttonSkinArt[index].resource = path;
        }
        previewButtonSkins();
    }

    private void chooseButtonSkin(size_t index)
    {
        string start = pickedSkin[index] ? buttonSkins[index] :
            contentPath(composition.sourceRoot, buttonSkins[index]);
        if (!start.length)
        {
            start = buildPath(composition.sourceRoot, "asset", "backgrounds");
        }
        openSelector("Choose " ~ buttonStateLabels[index].toLower ~ " button skin", UiFileSelectorMode.file,
            start, [".svg"], (string path) {
                setField(buttonStyleError, "");
                showButtonSkin(index, path, true);
                ButtonAppearance draft;
                if (readButtonStyle(draft))
                {
                    showSkinErrors();
                }
            });
    }

    private UiSkinSizing skinSizing(string sizing)
    {
        switch (sizing)
        {
            case "contain": return UiSkinSizing.contain;
            case "cover": return UiSkinSizing.cover;
            case "natural": return UiSkinSizing.natural;
            case "nineSlice": return UiSkinSizing.nineSlice;
            default: return UiSkinSizing.stretch;
        }
    }

    private UiSkinDescription sampleSkin(PreviewSkin artwork, UiArtworkLayer layer)
    {
        UiSkinDescription skin;
        skin.layer = layer;
        skin.resource = artwork.resource;
        skin.elementId = artwork.elementId;
        skin.sizing = skinSizing(artwork.sizing);
        skin.nineSlice = UiInsets(artwork.nineSlice[0], artwork.nineSlice[1], artwork.nineSlice[2],
            artwork.nineSlice[3]);
        string preview = samplePreviewResource(artwork.resource);
        if (preview.length != 0)
        {
            skin.resource = preview;
        }
        return skin;
    }

    /// Serves a picked file or an assigned project asset through the preview provider, so the
    /// samples can load SVG before Apply without depending on the modeler viewport's game root.
    private string samplePreviewResource(string resource)
    {
        string picked = pickedPreviewResource(resource);
        if (picked.length != 0)
        {
            return picked;
        }
        if (skinPreview is null || resource.length == 0)
        {
            return null;
        }
        string path = contentPath(composition.sourceRoot, resource);
        if (path.length == 0)
        {
            return null;
        }
        string key = resource.startsWith("content://") ? "assigned/" ~ resource["content://".length .. $] :
            "assigned/" ~ resource;
        skinPreview.setPreviewFile(key, path);
        return "preview://" ~ key;
    }

    private string pickedPreviewResource(string path)
    {
        foreach (index, picked; pickedSkin)
        {
            if (picked && buttonSkins[index] == path)
            {
                return "preview://" ~ buttonStates[index];
            }
        }
        return null;
    }

    private bool sampleUsesInvalidArtwork(size_t index)
    {
        PreviewSkin background;
        PreviewSkin focus;
        buttonSampleArtwork(buttonSkinArt, index, background, focus);
        foreach (state, artwork; buttonSkinArt)
        {
            if (!invalidSkin[state] || artwork.resource.length == 0)
            {
                continue;
            }
            if (artwork.resource == background.resource || artwork.resource == focus.resource)
            {
                return true;
            }
        }
        return false;
    }

    private void previewButtonSkins()
    {
        foreach (index, state; buttonStates)
        {
            auto handle = ui.findControl(buttonStylePrefix ~ state ~ ".sample");
            UiSkinDescription[] skins;
            if (!sampleUsesInvalidArtwork(index))
            {
                PreviewSkin background;
                PreviewSkin focus;
                buttonSampleArtwork(buttonSkinArt, index, background, focus);
                if (background.resource.length != 0)
                {
                    skins ~= sampleSkin(background, UiArtworkLayer.background);
                }
                if (focus.resource.length != 0)
                {
                    // The samples are not focused, so the focus artwork is drawn as an overlay.
                    skins ~= sampleSkin(focus, UiArtworkLayer.overlay);
                }
            }
            cast(void) ui.setSkins(handle, skins);
            string caption = buttonStateLabels[index];
            if (uiDocument !is null && uiDocument.isButton(uiSelected))
            {
                string text = uiDocument.nodes[uiSelected].text;
                if (text.length != 0)
                {
                    caption = text;
                }
            }
            if (sampleUsesInvalidArtwork(index))
            {
                caption = "Invalid SVG";
            }
            cast(void) ui.setText(handle, caption);
        }
    }

    private void showButtonStyle(ButtonAppearance appearance)
    {
        applyingFields = true;
        scope (exit) applyingFields = false;
        ulong choice = 1;
        foreach (index, name; buttonVariants)
        {
            if (name == appearance.variant)
            {
                choice = index + 1;
                break;
            }
        }
        cast(void) ui.selectDropdownItem(ui.findControl(buttonStyleVariant), choice);
        foreach (index, state; buttonStates)
        {
            foreach (column, field; buttonColors)
            {
                setField(buttonStylePrefix ~ state ~ "." ~ field, appearance.colors[index][column]);
            }
        }
        setField(buttonStyleError, "");
        previewButtonStyle(appearance);
    }

    private void previewButtonStyle(const ref ButtonAppearance appearance)
    {
        static UiColor color(float[4] channels)
        {
            return UiColor(channels[0], channels[1], channels[2], channels[3]);
        }

        foreach (index, state; buttonStates)
        {
            auto paint = buttonPaint(appearance, index);
            UiStyleStateOverride sample;
            sample.fields = UiStyleField.background | UiStyleField.border | UiStyleField.text |
                UiStyleField.radius | UiStyleField.padding | UiStyleField.fontSize;
            sample.background = color(paint.fill);
            sample.border = color(paint.edge);
            sample.text = color(paint.text);
            sample.radius = paint.radius;
            sample.fontSize = 12;
            if (sampleUsesInvalidArtwork(index))
            {
                sample.border = UiColor(0.86f, 0.22f, 0.22f, 1);
                sample.background = UiColor(0.28f, 0.08f, 0.08f, 1);
            }
            auto handle = ui.findControl(buttonStylePrefix ~ state ~ ".sample");
            cast(void) ui.setStyle(handle, UiStyle(UiStyleVariant.standard, [sample]));
        }
        previewButtonSkins();
    }

    private static bool validStyleColor(string value)
    {
        import std.algorithm.searching : all;
        import std.ascii : isHexDigit;
        return !value.length || ((value.length == 7 || value.length == 9) &&
            value[0] == '#' && value[1 .. $].all!isHexDigit);
    }

    private bool readButtonStyle(out ButtonAppearance appearance)
    {
        ulong choice = layoutChoice(buttonStyleVariant);
        if (choice == 0 || choice > buttonVariants.length)
        {
            setField(buttonStyleError, "Choose a base style.");
            return false;
        }
        appearance.variant = buttonVariants[choice - 1];
        foreach (index, state; buttonStates)
        {
            foreach (column, field; buttonColors)
            {
                string value = fieldText(buttonStylePrefix ~ state ~ "." ~ field).strip;
                if (!validStyleColor(value))
                {
                    setField(buttonStyleError, buttonStateLabels[index] ~ " " ~ field ~
                        " needs #RRGGBB or #RRGGBBAA.");
                    return false;
                }
                if (state == "focus" && field == "border" && value.length == 9 && value[$ - 2 .. $] == "00")
                {
                    setField(buttonStyleError, "Use a visible focus ring or leave it blank.");
                    return false;
                }
                appearance.colors[index][column] = value;
            }
        }
        setField(buttonStyleError, "");
        previewButtonStyle(appearance);
        showSkinErrors();
        return true;
    }

    private void showSkinErrors()
    {
        foreach (index, invalid; invalidSkin)
        {
            if (!invalid)
            {
                continue;
            }
            string problem;
            cast(void) validateScreenArtwork(buttonSkins[index], problem);
            if (problem.length != 0)
            {
                setField(buttonStyleError, problem);
                return;
            }
        }
    }

    private void applyButtonStyle()
    {
        ButtonAppearance appearance;
        if (uiDocument is null || !uiDocument.isButton(uiSelected) || !readButtonStyle(appearance))
        {
            return;
        }
        string error;
        auto transaction = beginResourceEdit();
        scope (exit) endImport(transaction);
        auto resources = buttonSkins;
        foreach (index, picked; pickedSkin)
        {
            if (picked)
            {
                resources[index] = importScreenBackground(composition, buttonSkins[index], error, &transaction.watch);
                if (!resources[index].length)
                {
                    setField(buttonStyleError, error);
                    return;
                }
            }
        }
        bool changed = uiDocument.setButtonAppearance(uiSelected, appearance, error);
        if (error.length)
        {
            setField(buttonStyleError, error);
            return;
        }
        foreach (index, state; buttonStates)
        {
            changed |= uiDocument.setButtonSkin(uiSelected, state, resources[index]);
        }
        closeDialog(buttonStyleDialog);
        if (changed)
        {
            uiDirty = true;
            saveInterface("Change button style");
            showThemeFields();
            if (canvas !is null)
            {
                showCanvas();
            }
        }
    }

    private enum alignmentNames = ["start", "center", "end", "stretch", ""];

    private void showAlignment(string identifier, string current, bool horizontal, bool stretch, bool inherit)
    {
        auto handle = ui.findControl(identifier);
        string[] labels = horizontal ? ["Left", "Center", "Right", "Stretch"] :
            ["Top", "Center", "Bottom", "Stretch"];
        UiDropdownItem[] items;
        if (inherit)
        {
            items ~= UiDropdownItem(5, 0, 5, "Inherit from parent");
        }
        ulong selected = 1;
        foreach (index, name; alignmentNames)
        {
            if (name == current)
            {
                selected = index + 1;
            }
            if (index < 3 || (index == 3 && (stretch || current == "stretch")))
            {
                items ~= UiDropdownItem(index + 1, 0, index + 1, labels[index]);
            }
        }
        cast(void) ui.setDropdownItems(handle, items);
        cast(void) ui.selectDropdownItem(handle, selected);
    }

    private void enableLayoutValue(string identifier, UiSizeKind kind)
    {
        string field = identifier ~ ".value";
        cast(void) ui.setEnabled(ui.findControl(field), kind != UiSizeKind.content);
        if (kind == UiSizeKind.content)
        {
            setField(field, "");
        }
        else if (kind == UiSizeKind.fill && !fieldText(field).length)
        {
            setField(field, "1");
        }
    }

    private static string layoutText(double number)
    {
        import std.format : format;
        return format!"%.15g"(number);
    }

    private void showDimension(string identifier, PreviewSize size)
    {
        cast(void) ui.selectDropdownItem(ui.findControl(identifier), cast(ulong) size.kind + 1);
        setField(identifier ~ ".value", layoutText(size.value));
        enableLayoutValue(identifier, size.kind);
    }

    private string flowParent(bool absolute)
    {
        size_t parent = uiDocument.nodes[uiSelected].parent;
        if (parent == size_t.max || absolute)
        {
            return null;
        }
        string kind = uiDocument.nodes[parent].kind;
        return kind == "column" || kind == "row" ? kind : null;
    }

    private void setMotionPreview(bool playing)
    {
        if (previewingMotion == playing || canvas is null)
        {
            return;
        }
        previewingMotion = playing;
        canvas.previewMotion(playing);
        setField(motionPreview, playing ? "Stop" : "Preview");
    }

    private double motionBaseX;
    private double motionBaseY;

    private void updateMotionSummary()
    {
        import std.conv : ConvException;
        import std.math : isFinite;

        UiMotion draft;
        static bool parseOffset(string text, ref double value)
        {
            try
            {
                double parsed = text.strip.to!double;
                if (!isFinite(parsed))
                {
                    return false;
                }
                value = parsed;
                return true;
            }
            catch (ConvException)
            {
                return false;
            }
        }

        if (parseOffset(fieldText(motionStartX), draft.startX) &&
            parseOffset(fieldText(motionStartY), draft.startY) &&
            parseOffset(fieldText(motionEndX), draft.endX) &&
            parseOffset(fieldText(motionEndY), draft.endY))
        {
            setField(motionRange, motionPositionSummary(motionBaseX, motionBaseY, draft));
        }
        else
        {
            setField(motionRange, "");
        }
    }

    private void beginMotion()
    {
        if (uiDocument is null || !uiDocument.supportsMotion(uiSelected))
        {
            return;
        }
        commitInterfaceFields();
        double width, height;
        if (canvas is null || !canvas.controlBounds(uiSelected, motionBaseX, motionBaseY, width, height))
        {
            auto boxes = layoutInterface(uiDocument, uiSelected, null, uiShowHidden, buttonPreview);
            motionBaseX = uiSelected < boxes.length ? boxes[uiSelected].x : 0;
            motionBaseY = uiSelected < boxes.length ? boxes[uiSelected].y : 0;
        }
        auto value = uiDocument.motion(uiSelected);
        if (!value.enabled)
        {
            value.endX = 100;
        }
        applyingFields = true;
        scope (exit) applyingFields = false;
        setField(motionBase, "Base position: (" ~ layoutText(motionBaseX) ~ ", " ~ layoutText(motionBaseY) ~ ") px.");
        setField(motionStartX, layoutText(value.startX));
        setField(motionStartY, layoutText(value.startY));
        setField(motionEndX, layoutText(value.endX));
        setField(motionEndY, layoutText(value.endY));
        setField(motionDuration, layoutText(value.duration));
        updateMotionSummary();
        cast(void) ui.selectDropdownItem(ui.findControl(motionRepeat), cast(ulong) value.repeat + 1);
        setField(motionError, "");
        openDialog(motionDialog);
    }

    private void applyMotion()
    {
        if (uiDocument is null || !uiDocument.supportsMotion(uiSelected))
        {
            closeDialog(motionDialog);
            return;
        }
        ulong choice = layoutChoice(motionRepeat);
        if (choice < 1 || choice > 4)
        {
            setField(motionError, "Choose a playback mode.");
            return;
        }
        UiMotion value;
        if (choice != 4)
        {
            value.enabled = true;
            value.repeat = cast(UiMotionRepeat) (choice - 1);
            if (!layoutNumber(motionStartX, "Start X", value.startX, motionError, true) ||
                !layoutNumber(motionStartY, "Start Y", value.startY, motionError, true) ||
                !layoutNumber(motionEndX, "End X", value.endX, motionError, true) ||
                !layoutNumber(motionEndY, "End Y", value.endY, motionError, true) ||
                !layoutNumber(motionDuration, "Duration", value.duration, motionError))
            {
                return;
            }
            if (!value.valid())
            {
                setField(motionError, "Duration must be greater than zero.");
                return;
            }
        }
        closeDialog(motionDialog);
        editInterface((out string error) {
            return uiDocument.setMotion(uiSelected, value, error) ? uiSelected : size_t.max;
        }, value.enabled ? "Saved motion." : "Removed motion.");
    }

    private void beginLayout()
    {
        if (uiDocument is null || uiSelected >= uiDocument.nodes.length)
        {
            return;
        }
        commitInterfaceFields();
        auto value = uiDocument.controlLayout(uiSelected);
        string kind = uiDocument.nodes[uiSelected].kind;
        bool flow = kind == "column" || kind == "row";
        string parent = flowParent(value.absolute);
        applyingFields = true;
        scope (exit) applyingFields = false;
        showDimension(layoutWidth, value.width);
        showDimension(layoutHeight, value.height);
        cast(void) ui.setVisible(ui.findControl(layoutPosition), value.absolute);
        setField(layoutX, layoutText(value.x));
        setField(layoutY, layoutText(value.y));
        cast(void) ui.setVisible(ui.findControl(layoutInParent ~ ".group"), parent.length != 0);
        if (parent.length)
        {
            showAlignment(layoutInParent, parent == "column" ? value.horizontal : value.vertical,
                parent == "column", true, true);
        }
        cast(void) ui.setVisible(ui.findControl(layoutChildren), flow);
        cast(void) ui.setVisible(ui.findControl(layoutSpacing), flow || kind == "pane" || kind == "tabs");
        cast(void) ui.setEnabled(ui.findControl(layoutGap), flow);
        if (flow)
        {
            showAlignment(layoutHorizontal, value.paneHorizontal, true, kind == "column", false);
            showAlignment(layoutVertical, value.paneVertical, false, kind == "row", false);
        }
        setField(layoutGap, layoutText(value.gap));
        setField(layoutPadding, layoutText(value.padding));
        cast(void) ui.setVisible(ui.findControl(styleInsets), kind == "button" || kind == "label");
        setField(styleInsetX, uiDocument.stylePadding(uiSelected, "paddingX"));
        setField(styleInsetY, uiDocument.stylePadding(uiSelected, "paddingY"));
        setField(layoutError, "");
        openDialog(layoutDialog);
    }

    private ulong layoutChoice(string identifier)
    {
        UiDropdownChoice choice;
        if (ui.dropdownSelection(ui.findControl(identifier), choice) != UiStatus.success)
        {
            return 0;
        }
        return choice.itemId;
    }

    private bool layoutNumber(string identifier, string label, ref double number,
        string problem = layoutError, bool allowNegative = false)
    {
        import std.math : isFinite;
        import std.conv : ConvException;

        string text = fieldText(identifier).strip;
        try
        {
            if (text != layoutText(number))
            {
                number = text.to!double;
            }
        }
        catch (ConvException)
        {
            setField(problem, "Enter a number for " ~ label.toLower ~ ".");
            return false;
        }
        if (!isFinite(number) || number < (allowNegative ? -int.max : 0) || number > int.max)
        {
            setField(problem, label ~ (allowNegative ? " is outside the supported range." :
                " must be between 0 and 2,147,483,647."));
            return false;
        }
        return true;
    }

    private bool readDimension(string identifier, string label, ref PreviewSize size)
    {
        ulong choice = layoutChoice(identifier);
        if (choice < 1 || choice > 4)
        {
            setField(layoutError, "Choose a sizing mode for " ~ label.toLower ~ ".");
            return false;
        }
        size.kind = cast(UiSizeKind) (choice - 1);
        if (size.kind == UiSizeKind.content)
        {
            size.value = 0;
            return true;
        }
        if (!layoutNumber(identifier ~ ".value", label, size.value))
        {
            return false;
        }
        if (size.kind == UiSizeKind.percent && size.value > 100)
        {
            setField(layoutError, label ~ " cannot exceed 100 percent.");
            return false;
        }
        if (size.kind == UiSizeKind.fill && size.value == 0)
        {
            setField(layoutError, label ~ " fill weight must be greater than zero.");
            return false;
        }
        return true;
    }

    private bool readAlignment(string identifier, ref string value)
    {
        ulong choice = layoutChoice(identifier);
        if (choice < 1 || choice > alignmentNames.length)
        {
            setField(layoutError, "Choose an alignment.");
            return false;
        }
        value = alignmentNames[choice - 1];
        return true;
    }

    private void applyLayout()
    {
        if (uiDocument is null || uiSelected >= uiDocument.nodes.length)
        {
            closeDialog(layoutDialog);
            return;
        }
        auto value = uiDocument.controlLayout(uiSelected);
        if (!readDimension(layoutWidth, "Width", value.width) ||
            !readDimension(layoutHeight, "Height", value.height))
        {
            return;
        }
        if (value.absolute && (!layoutNumber(layoutX, "X", value.x, layoutError, true) ||
            !layoutNumber(layoutY, "Y", value.y, layoutError, true)))
        {
            return;
        }
        string parent = flowParent(value.absolute);
        if ((parent == "column" && !readAlignment(layoutInParent, value.horizontal)) ||
            (parent == "row" && !readAlignment(layoutInParent, value.vertical)))
        {
            return;
        }
        string kind = uiDocument.nodes[uiSelected].kind;
        bool flow = kind == "column" || kind == "row";
        if (flow && (!readAlignment(layoutHorizontal, value.paneHorizontal) ||
            !readAlignment(layoutVertical, value.paneVertical) || !layoutNumber(layoutGap, "Gap", value.gap)))
        {
            return;
        }
        if ((flow || kind == "pane" || kind == "tabs") && !layoutNumber(layoutPadding, "Padding", value.padding))
        {
            return;
        }
        bool insets = kind == "button" || kind == "label";
        string x = fieldText(styleInsetX).strip, y = fieldText(styleInsetY).strip;
        double checked;
        if (insets && ((x.length && !layoutNumber(styleInsetX, "Content padding X", checked)) ||
            (y.length && !layoutNumber(styleInsetY, "Content padding Y", checked)))) return;
        closeDialog(layoutDialog);
        editInterface((out string error) {
            bool changed = uiDocument.setLayout(uiSelected, value, error);
            if (!error.length && insets) changed |= uiDocument.setStylePadding(uiSelected, x, y);
            return changed ? uiSelected : size_t.max;
        }, "Changed layout.");
    }

    private enum ulong themeFamily = 1, liberationFamily = 2, customFamily = 3;
    private ulong fontChoice, weightChoice;
    private string customFont;
    private bool pickedFont;
    private string[] customFaces;

    private void populateTypography(Typography value)
    {
        setField(typographySize, value.size == 0 ? "" : value.size.to!string);
        setField(typographyColor, value.color);
        cast(void) ui.setVisible(ui.findControl(typographySurface), uiDocument.supportsLabelBackground(uiSelected));
        setField(typographyBackground, value.background);
        setField(typographyError, "");
        showFont(value.font);
    }

    private void showFont(string font, bool picked = false)
    {
        pickedFont = picked;
        customFont = font == regularFont || font == boldFont ? null : font;
        UiDropdownItem[] items = [
            UiDropdownItem(themeFamily, 0, themeFamily, "Theme default"),
            UiDropdownItem(liberationFamily, 0, liberationFamily, "Liberation Sans"),
        ];
        if (customFont.length != 0)
            items ~= UiDropdownItem(customFamily, 0, customFamily, baseName(customFont));
        applyingFields = true;
        cast(void) ui.setDropdownItems(ui.findControl(typographyFont), items);
        applyingFields = false;
        ulong family = customFont.length != 0 ? customFamily : font.length == 0 ? themeFamily : liberationFamily;
        selectFont(family, font == boldFont ? 2 : 1);
    }

    private void selectFont(ulong choice, ulong weight)
    {
        import std.algorithm.searching : endsWith;

        applyingFields = true;
        scope (exit) applyingFields = false;
        fontChoice = choice;
        weightChoice = weight;
        UiDropdownItem[] weights;
        customFaces = null;
        if (choice == customFamily)
        {
            string path = pickedFont ? customFont : contentPath(composition.sourceRoot, customFont);
            string stem = path.length == 0 ? null : stripExtension(path);
            string family = stem;
            enum faceNames = ["Thin", "ExtraLight", "Light", "Regular", "Medium", "SemiBold",
                "Bold", "ExtraBold", "Black"];
            string current = "As supplied";
            foreach (name; faceNames)
            {
                if (stem.toLower.endsWith("-" ~ name.toLower))
                {
                    current = name;
                    family = stem[0 .. $ - name.length - 1];
                    break;
                }
            }
            if (stem.length && current == "As supplied" && exists(stem ~ "-Bold.ttf"))
                current = "Regular";
            customFaces ~= customFont;
            weights ~= UiDropdownItem(1, 0, 1, current);
            foreach (name; faceNames)
            {
                if (family.length == 0)
                    break;
                string face = family ~ "-" ~ name ~ ".ttf";
                if (name == "Regular" && !exists(face))
                    face = family ~ ".ttf";
                if (name != current && face != path && exists(face) && isFile(face))
                {
                    customFaces ~= face;
                    weights ~= UiDropdownItem(customFaces.length, 0, customFaces.length, name);
                }
            }
        }
        else
        {
            weights = [UiDropdownItem(1, 0, 1, choice == themeFamily ? "Default" : "Regular"),
                UiDropdownItem(2, 0, 2, "Bold")];
        }
        cast(void) ui.selectDropdownItem(ui.findControl(typographyFont), choice);
        auto handle = ui.findControl(typographyWeight);
        cast(void) ui.setDropdownItems(handle, weights);
        cast(void) ui.selectDropdownItem(handle, weight);
        cast(void) ui.setEnabled(handle, weights.length > 1);
    }

    private void chooseFont()
    {
        string start = pickedFont ? customFont : contentPath(composition.sourceRoot, customFont);
        if (start.length == 0)
            start = buildPath(composition.sourceRoot, "asset", "fonts");
        openSelector("Choose TrueType font", UiFileSelectorMode.file, start, [".ttf"],
            (string path) {
                showFont(path, true);
                setField(typographyError, "");
            });
    }

    private void applyTypography()
    {
        import std.math : isFinite;
        import std.conv : ConvException;

        Typography value;
        string size = fieldText(typographySize).strip;
        if (size.length != 0)
        {
            try
            {
                value.size = size.to!double;
            }
            catch (ConvException)
            {
                value.size = 0;
            }
            if (!isFinite(value.size) || value.size <= 0 || value.size > 1024)
            {
                setField(typographyError, "Enter a size above 0 and up to 1024 px, or leave it empty.");
                return;
            }
        }
        value.color = fieldText(typographyColor).strip;
        if (!validStyleColor(value.color))
        {
            setField(typographyError, "Enter #RRGGBB or #RRGGBBAA, or leave the color empty.");
            return;
        }
        if (uiDocument.supportsLabelBackground(uiSelected))
        {
            value.background = fieldText(typographyBackground).strip;
            if (!validStyleColor(value.background))
            {
                setField(typographyError, "Use #RRGGBB or #RRGGBBAA for the background, or leave it empty.");
                return;
            }
        }
        auto transaction = beginResourceEdit();
        scope (exit) endImport(transaction);
        if (fontChoice == liberationFamily)
            value.font = weightChoice == 2 ? boldFont : regularFont;
        else if (fontChoice == customFamily)
        {
            if (weightChoice == 0 || weightChoice > customFaces.length)
                return;
            value.font = customFaces[weightChoice - 1];
            if (pickedFont || weightChoice != 1)
            {
                string problem;
                value.font = importInterfaceFont(composition, value.font, problem, &transaction.watch);
                if (value.font.length == 0)
                {
                    setField(typographyError, problem);
                    return;
                }
            }
        }
        closeDialog(typographyDialog);
        editInterface((out string error) {
            return uiDocument.setTypography(uiSelected, value, error) ? uiSelected : size_t.max;
        }, "Changed typography.");
    }

    private static string formatImageSource(string resource)
    {
        enum assetPrefix = "content://@asset:";
        return resource.startsWith(assetPrefix) ? resource[assetPrefix.length .. $] : resource;
    }

    private void chooseImageReplacement()
    {
        if (uiDocument is null || !uiDocument.isImage(uiSelected))
        {
            return;
        }
        commitInterfaceFields();
        auto document = uiDocument;
        size_t targetRow = uiSelected;
        string targetIdentifier = document.nodes[targetRow].identifier;
        string start = contentPath(document.sourceRoot(), document.imageSource(targetRow));
        if (start.length == 0 || !exists(start))
        {
            start = buildPath(document.sourceRoot(), "asset");
        }
        openSelector("Replace image", UiFileSelectorMode.file, start, imageExtensions,
            (string path) {
                if (uiDocument !is document)
                {
                    return;
                }
                size_t row = targetIdentifier.length != 0 ? document.findIdentifier(targetIdentifier) : targetRow;
                if (!document.isImage(row))
                {
                    return;
                }
                string error;
                auto transaction = beginResourceEdit();
                scope (exit) endImport(transaction);
                string resource = importScreenBackground(composition, path, error, &transaction.watch);
                if (resource.length == 0)
                {
                    setField(designerProblemIdentifier, error);
                    return;
                }
                editInterface((out string issue) {
                    return document.setImageSource(row, resource, issue) ? row : size_t.max;
                }, "Replaced image.");
            });
    }

    private void chooseBackground(bool addImage = false)
    {
        if (uiDocument is null || (!addImage && !uiDocument.supportsBackground()))
        {
            return;
        }
        commitInterfaceFields();
        auto document = uiDocument;
        string start = contentPath(document.sourceRoot(), document.background());
        if (start.length == 0 || !exists(start))
        {
            start = buildPath(document.sourceRoot(), "asset");
        }
        openSelector(addImage ? "Add image" : "Choose screen background", UiFileSelectorMode.file,
            start, imageExtensions,
            (string path) {
                if (uiDocument !is document)
                {
                    return;
                }
                string error;
                auto transaction = beginResourceEdit();
                scope (exit) endImport(transaction);
                string resource = importScreenBackground(composition, path, error, &transaction.watch);
                if (resource.length == 0)
                {
                    setField(designerProblemIdentifier, error);
                    return;
                }
                if (addImage)
                {
                    editInterface((out string issue) => uiDocument.insert(uiSelected, "label", issue, resource),
                        "Added an image.");
                }
                else
                {
                    changeBackground(resource);
                }
            });
    }

    private void changeBackground(string resource)
    {
        if (uiDocument is null || !uiDocument.supportsBackground() || uiDocument.background() == resource)
        {
            return;
        }
        editInterface((out string error) {
            uiDocument.setBackground(resource);
            return uiSelected;
        }, resource.length == 0 ? "Cleared screen background." : "Set screen background.");
    }

    private void insertInterfaceControl(string kind)
    {
        editInterface((out string error) => uiDocument.insert(uiSelected, kind, error),
            "Added a " ~ kindLabel(kind).toLower ~ ".");
    }

    private void editControlGroup(CanvasCommand command)
    {
        commitInterfaceFields();
        size_t[] next;
        string error, label;
        final switch (command)
        {
            case CanvasCommand.duplicateSelection:
                next = uiDocument.duplicateSelection(uiRows, error);
                label = "Duplicate controls";
                break;
            case CanvasCommand.deleteSelection:
                auto row = uiDocument.removeSelection(uiRows, error);
                if (row != size_t.max) next = [row];
                label = "Delete controls";
                break;
            case CanvasCommand.moveUp:
            case CanvasCommand.moveDown:
                next = uiDocument.reorderSelection(uiRows, command == CanvasCommand.moveUp ? -1 : 1, error);
                label = "Reorder controls";
                break;
        }
        if (next.length)
        {
            uiDirty = true;
            saveInterface(label);
            showInterface(next[$-1], next);
        }
        if (error.length) showStatus(error);
    }

    private void interfaceCommand(CanvasCommand command)
    {
        if (uiRows.length > 1)
        {
            editControlGroup(command);
            return;
        }
        final switch (command)
        {
            case CanvasCommand.deleteSelection:
                editInterface((out string error) => uiDocument.remove(uiSelected, error), "Deleted the control.");
                return;
            case CanvasCommand.duplicateSelection:
                editInterface((out string error) => uiDocument.duplicate(uiSelected, error),
                    "Duplicated the control.");
                return;
            case CanvasCommand.moveUp:
            case CanvasCommand.moveDown:
                size_t before = uiSelected;
                int delta = command == CanvasCommand.moveUp ? -1 : 1;
                editInterface((out string error) {
                    size_t row = uiDocument.move(uiSelected, delta, error);
                    return error.length != 0 && row == before ? size_t.max : row;
                }, "Moved the control.");
                return;
        }
    }

    private bool handleDesignerEvent(const UiEvent event)
    {
        if (event.controlIdentifier == designerVisibleIdentifier && event.kind == UiEventKind.checkboxChanged)
        {
            bool visible = event.value == 1;
            if (!applyingFields && event.source != UiActivationSource.programmatic &&
                uiDocument !is null && uiRows.length == 1 && uiSelected < uiDocument.nodes.length &&
                uiDocument.controlFlag(uiSelected, "visible") != visible)
            {
                commitInterfaceFields();
                uiDocument.setControlFlag(uiSelected, "visible", visible);
                uiDirty = true;
                saveInterface(visible ? "Show control" : "Hide control");
                showInterface(uiSelected);
            }
            return true;
        }
        if (event.kind == UiEventKind.dropdownSelectionChanged &&
            (event.controlIdentifier == groupVisible || event.controlIdentifier == groupEnabled))
        {
            if (!applyingFields && uiRows.length > 1 && (event.itemId == 2 || event.itemId == 3))
            {
                commitInterfaceFields();
                string key = event.controlIdentifier == groupVisible ? "visible" : "enabled";
                foreach (row; uiRows)
                {
                    if (uiDocument.controlFlag(row, key) == (event.itemId == 2)) continue;
                    uiDocument.setControlFlag(row, key, event.itemId == 2);
                    uiDirty = true;
                }
                saveInterface("Change " ~ key ~ " on controls");
                showInterface(uiSelected, uiRows);
            }
            else if (!applyingFields && event.itemId == 1 && uiRows.length > 1)
                showInterfaceInspector();
            return true;
        }
        if (event.controlIdentifier == designerTreeIdentifier &&
            event.kind == UiEventKind.collectionSelectionChanged)
        {
            if (!selectingInterfaceTree && event.source != UiActivationSource.programmatic && uiDocument !is null)
            {
                commitInterfaceFields();
                auto tree = ui.findControl(designerTreeIdentifier);
                auto ids = ui.collectionSelectedItems(tree);
                size_t[] rows;
                foreach (id; ids)
                    if (id > uiTreeIdBase && id - uiTreeIdBase <= uiDocument.nodes.length)
                        rows ~= cast(size_t)(id - uiTreeIdBase - 1);
                size_t hit = event.itemId > uiTreeIdBase ? cast(size_t)(event.itemId - uiTreeIdBase - 1) : size_t.max;
                if (!rows.length && hit < uiDocument.nodes.length && (event.flag || !uiRows.canFind(hit)))
                    rows ~= hit;
                if (hit == 0 && rows.canFind(size_t(0)) && rows.length > 1)
                {
                    selectInterfaceRow(0, false);
                    return true;
                }
                // The initially selected screen root cannot participate in a group.
                if (rows.length > 1 && rows.canFind(size_t(0)))
                {
                    import std.algorithm.mutation : remove;
                    rows = rows.remove!(r => r == 0);
                    selectingInterfaceTree = true;
                    cast(void) ui.selectCollectionItem(tree, uiTreeIdBase + 1, false);
                    selectingInterfaceTree = false;
                }
                auto active = rows.canFind(hit) ? hit : rows.length ? rows[$-1] : size_t.max;
                selectInterfaceRow(active, true, rows);
            }
            return true;
        }
        if (event.kind == UiEventKind.activated &&
            [themeApply, themePublish, themeReset].canFind(event.controlIdentifier))
        {
            themeAction(event.controlIdentifier);
            return true;
        }
        if (event.controlIdentifier == languageSelector && event.kind == UiEventKind.dropdownSelectionChanged)
        {
            if (!applyingFields && uiDocument !is null && event.itemId && event.itemId <= previewLanguages.length)
            {
                uiDocument.previewLocale = previewLanguages[event.itemId - 1];
                if (canvas !is null) showCanvas();
                showInterfaceInspector();
            }
            return true;
        }
        if (event.controlIdentifier.startsWith(languageDialog ~ ".") && handleLanguageEvent(event)) return true;
        if (event.controlIdentifier == designerShowHiddenIdentifier && event.kind == UiEventKind.checkboxChanged)
        {
            uiShowHidden = event.value == 1;
            if (canvas !is null)
            {
                showCanvas();
            }
            return true;
        }
        if (!applyingFields && ((event.kind == UiEventKind.textChanged &&
            event.controlIdentifier.startsWith(buttonStylePrefix)) ||
            (event.kind == UiEventKind.dropdownSelectionChanged && event.controlIdentifier == buttonStyleVariant)))
        {
            ButtonAppearance draft;
            readButtonStyle(draft);
            return true;
        }
        if (event.kind == UiEventKind.dropdownSelectionChanged && event.itemId != 0 && !applyingFields)
        {
            if (event.controlIdentifier == buttonActionField)
            {
                changeButtonAction(event.itemId);
                return true;
            }
            if (event.controlIdentifier == buttonActionTargetField)
            {
                changeButtonActionTarget(event.itemId);
                return true;
            }
            if (event.controlIdentifier == designerAmbientSoundField)
            {
                changeAmbientSound(event.itemId);
                return true;
            }
            if (event.controlIdentifier == scriptHandlerListIdentifier)
            {
                size_t idx = cast(size_t) event.itemId - 1;
                if (idx < openScriptHandlers.length)
                {
                    setField(scriptHandlerNameIdentifier, openScriptHandlers[idx]);
                }
                return true;
            }
            if (event.controlIdentifier == buttonStatePreview && event.itemId <= buttonStates.length)
            {
                buttonPreview = cast(size_t) event.itemId - 1;
                if (canvas !is null)
                {
                    showCanvas();
                }
                return true;
            }
            if (event.controlIdentifier == layoutWidth || event.controlIdentifier == layoutHeight)
            {
                enableLayoutValue(event.controlIdentifier, cast(UiSizeKind) (event.itemId - 1));
                return true;
            }
            if (event.controlIdentifier == typographyFont)
            {
                selectFont(event.itemId, 1);
                return true;
            }
            if (event.controlIdentifier == typographyWeight)
            {
                if (fontChoice == themeFamily && event.itemId == 2)
                    selectFont(liberationFamily, 2);
                else
                    weightChoice = event.itemId;
                return true;
            }
        }
        if (event.controlIdentifier == designerStartupIdentifier && event.kind == UiEventKind.checkboxChanged)
        {
            if (!applyingFields && uiDocument !is null)
            {
                changeStartupInterface(event.value == 1);
            }
            return true;
        }
        if (event.controlIdentifier == designerFileIdentifier &&
            event.kind == UiEventKind.dropdownSelectionChanged)
        {
            if (!applyingFields && event.itemId != 0)
            {
                openInterfaceFile(cast(size_t) (event.itemId - 1));
                refreshStartupInterface();
            }
            return true;
        }
        if (event.kind == UiEventKind.textChanged && !applyingFields &&
            event.controlIdentifier == designerNewNameIdentifier)
        {
            updateNewInterfacePreview();
            return true;
        }
        if (event.kind == UiEventKind.textChanged && !applyingFields &&
            event.controlIdentifier == designerRenameNameIdentifier)
        {
            updateRenameInterfacePreview();
            return true;
        }
        if (event.kind == UiEventKind.textChanged && !applyingFields &&
            (event.controlIdentifier == motionStartX || event.controlIdentifier == motionStartY ||
            event.controlIdentifier == motionEndX || event.controlIdentifier == motionEndY))
        {
            updateMotionSummary();
            return true;
        }
        if (event.kind == UiEventKind.textChanged && !applyingFields &&
            (event.controlIdentifier == designerTextField || event.controlIdentifier == designerIdentifierField))
        {
            previewInterfaceField(event.controlIdentifier);
            return true;
        }
        if ((event.kind == UiEventKind.focusLost || event.kind == UiEventKind.activated) &&
            isInterfaceField(event.controlIdentifier))
        {
            commitInterfaceFields();
            return true;
        }
        if (event.kind != UiEventKind.activated)
        {
            return false;
        }
        string identifier = event.controlIdentifier;
        if (identifier.length > designerToolPrefix.length &&
            identifier[0 .. designerToolPrefix.length] == designerToolPrefix)
        {
            insertInterfaceControl(identifier[designerToolPrefix.length .. $]);
            return true;
        }
        foreach (index, state; buttonStates)
        {
            string prefix = buttonStylePrefix ~ state ~ ".";
            if (identifier == prefix ~ "skin")
            {
                chooseButtonSkin(index);
                return true;
            }
            if (identifier == prefix ~ "clear")
            {
                showButtonSkin(index, null, false);
                setField(buttonStyleError, "");
                ButtonAppearance draft;
                if (readButtonStyle(draft))
                {
                    previewButtonStyle(draft);
                }
                return true;
            }
        }
        switch (identifier)
        {
            case actionPrevious:
            case actionNext:
            case actionAdd:
            case actionEarlier:
            case actionLater:
                navigateAction(identifier);
                return true;
            case soundsButton:
                if (!interfaceSourceRoot().length)
                    showStatus("Open a project before adding sounds.");
                else
                {
                    chooseSound(null, false);
                    openDialog(soundDialog);
                }
                return true;
            case soundBubble: chooseSound(null, false); return true;
            case soundWhale: chooseSound(null, true); return true;
            case soundImport:
                openSelector("Import audio", UiFileSelectorMode.file, buildPath(interfaceSourceRoot(), "audio"),
                    soundExtensions, (string path) { chooseSound(path, false); });
                return true;
            case languageExtract: editLanguage(true); return true;
            case languageSave: editLanguage(false); return true;
            case languageManage: openLanguages(null); return true;
            case languageFind: openLanguages(fieldText(languageKey)); return true;
            case languageAdd: addLanguage(); return true;
            case languageRemove: removeLanguage(); return true;
            case languageGo: goToMessage(); return true;
            case designerNewIdentifier: beginNewInterface(); return true;
            case designerRenameIdentifier: beginRenameInterface(); return true;
            case designerDeleteInterfaceIdentifier: beginDeleteInterface(); return true;
            case flowScriptsIdentifier: showScriptPage(); return true;
            case scriptFlowIdentifier: openModule(moduleScriptIdentifier); return true;
            case scriptNewIdentifier: beginNewScript(); return true;
            case scriptBuildCreateIdentifier: createBuildScript(); return true;
            case scriptSaveIdentifier: saveOpenScript(); return true;
            case scriptDefinitionIdentifier: goToDefinition(nameAtCaret()); return true;
            case scriptUsesIdentifier: findUses(); return true;
            case scriptSearchRunIdentifier: searchProject(fieldText(scriptSearchIdentifier)); return true;
            case scriptHandlerDefinitionIdentifier: goToHandlerDefinition(); return true;
            case scriptHandlerRegisterIdentifier: registerOpenScriptHandler(); return true;
            case scriptHandlerUnregisterIdentifier: unregisterOpenScriptHandler(); return true;
            case scriptAttachIdentifier: attachOpenScript(); return true;
            case scriptDetachIdentifier: detachOpenScript(); return true;
            case scriptApiRequestIdentifier: requestSelectedApi(true); return true;
            case scriptApiRemoveIdentifier: requestSelectedApi(false); return true;
            case scriptApiAllowIdentifier: allowRequestedApis(); return true;
            case designerClearMissingStartup: changeStartupInterface(false); return true;
            case buttonStyleEdit:
                if (uiDocument !is null && uiDocument.isButton(uiSelected))
                {
                    commitInterfaceFields();
                    string hint = "Use #RRGGBB or #RRGGBBAA. Leave blank to inherit. " ~
                        "Focused sets the keyboard ring.";
                    if (uiDocument.hasButtonArtwork(uiSelected))
                    {
                        hint = "Use #RRGGBB or #RRGGBBAA. Existing skins override fills and borders.";
                    }
                    setField(buttonStyleHint, hint);
                    foreach (index, state; buttonStates)
                    {
                        showButtonSkin(index, uiDocument.buttonSkin(uiSelected, state), false);
                    }
                    showButtonStyle(uiDocument.buttonAppearance(uiSelected));
                    openDialog(buttonStyleDialog);
                }
                return true;
            case buttonStyleReset: showButtonStyle(ButtonAppearance.init); return true;
            case designerAddImage: chooseBackground(true); return true;
            case designerReplaceImageIdentifier: chooseImageReplacement(); return true;
            case motionButton: beginMotion(); return true;
            case motionPreview:
                if (uiDocument !is null && uiDocument.hasMotion())
                {
                    setMotionPreview(!previewingMotion);
                }
                return true;
            case layoutButton: beginLayout(); return true;
            case typographyButton:
                if (uiDocument !is null && uiDocument.supportsTypography(uiSelected))
                {
                    commitInterfaceFields();
                    populateTypography(uiDocument.typography(uiSelected));
                    openDialog(typographyDialog);
                }
                return true;
            case typographyBrowse: chooseFont(); return true;
            case typographyMidnight:
                setField(typographyBackground, "#191970");
                return true;
            case typographyReset:
                Typography defaults;
                defaults.background = fieldText(typographyBackground);
                populateTypography(defaults);
                return true;
            case designerChooseBackgroundIdentifier: chooseBackground(); return true;
            case designerClearBackgroundIdentifier: changeBackground(null); return true;
            case designerDeleteIdentifier: interfaceCommand(CanvasCommand.deleteSelection); return true;
            case clearControls: canvasSelected(size_t.max); return true;
            case designerDuplicateIdentifier: interfaceCommand(CanvasCommand.duplicateSelection); return true;
            case designerMoveUpIdentifier: interfaceCommand(CanvasCommand.moveUp); return true;
            case designerMoveDownIdentifier: interfaceCommand(CanvasCommand.moveDown); return true;
            default: return false;
        }
    }

    // --- InterfaceCanvasListener ---

    void canvasSelected(size_t row, bool toggle = false, bool additive = false)
    {
        if (editingText(ui)) cast(void) ui.focusControl(UiControlHandle.init);
        editFieldIdentifier = null;
        editFieldFocused = false;
        commitInterfaceFields();
        if ((!toggle && !additive) || row == size_t.max || row == 0)
        {
            selectInterfaceRow(row, false);
            return;
        }
        size_t[] rows;
        foreach (index; uiRows)
            if (index && index != row) rows ~= index;
        if (!toggle || !uiRows.canFind(row)) rows ~= row;
        selectInterfaceRow(rows.length ? rows[$-1] : size_t.max, false, rows);
    }

    void canvasMove(size_t row, double x, double y)
    {
        if (uiDocument is null || !uiDocument.isAbsolute(row))
        {
            return;
        }
        if (uiRows.length > 1 && uiRows.canFind(row))
        {
            commitInterfaceFields();
            auto start = uiDocument.controlLayout(row);
            string problem;
            if (uiDocument.translateSelection(uiRows, x - start.x, y - start.y, problem))
            {
                uiDirty = true;
                saveInterface("Move controls");
            }
            selectInterfaceRow(uiSelected, false, uiRows);
            if (problem.length) showStatus(problem);
            return;
        }
        editInterface((out string error) {
            return uiDocument.setPosition(row, x, y, error) ? row : size_t.max;
        }, "Moved the control.");
    }

    void canvasResizing(size_t row, const PreviewPlacement placement, double width, double height)
    {
        if (uiDocument !is null && row == uiSelected && row < uiDocument.nodes.length)
        {
            showGeometry(placement, sizeText(width), sizeText(height));
        }
    }

    void canvasResized(size_t row, const PreviewPlacement placement)
    {
        editInterface((out string error) {
            return uiDocument.setLayout(row, placement, error) ? row : size_t.max;
        }, "Resized the control.");
    }

    void canvasMotionChanged(size_t row, UiMotion value)
    {
        if (uiDocument is null || !uiDocument.supportsMotion(row))
        {
            return;
        }
        if (uiDocument.motion(row) == value)
        {
            return;
        }
        editInterface((out string error) {
            return uiDocument.setMotion(row, value, error) ? row : size_t.max;
        }, "Saved motion.");
    }

    void canvasMoveInto(size_t row, size_t container)
    {
        editInterface((out string error) => uiDocument.moveInto(row, container, error), "Moved the control.");
    }

    void canvasCommand(CanvasCommand command)
    {
        interfaceCommand(command);
    }

    // --- DomainViewportListener ---

    /// Pressing the viewport does not leave the focused field by itself. Save what was typed there before
    /// the press selects something else and fills the fields again, and give up the keyboard so that
    /// shortcuts such as Undo work on the project.
    void viewportPressed()
    {
        scope (exit) editFieldIdentifier = null;
        if (!editFieldFocused || applyingFields)
        {
            return;
        }
        UiEvent left;
        left.kind = UiEventKind.focusLost;
        left.control = editField;
        left.controlIdentifier = editFieldIdentifier;
        pressingViewport = true;
        scope (exit) pressingViewport = false;
        onUiEvent(left);
        cast(void) ui.focusControl(UiControlHandle.init);
    }

    void viewportReleased()
    {
        if (!viewportStale)
        {
            return;
        }
        size_t domain = selectedNode < composition.nodes.length ? compositionDomain(composition, selectedNode) :
            size_t.max;
        loadViewport(domain == size_t.max ? viewportDomain() : domain);
        viewport.select(compositionEntity(composition, selectedNode), selectedEntities);
    }

    void viewportPick(size_t[] hits, bool additive, bool range, bool box = false)
    {
        import std.algorithm.mutation : remove;
        import std.algorithm.searching : countUntil;
        import std.algorithm.comparison : max;
        hits = hits.dup;
        foreach (ref row; hits)
            row = rowFromViewport(row);
        size_t[] rows = additive ? selectedEntities.dup : null;
        if (range && hits.length == 1 && hits[0] < composition.nodes.length &&
            selectedNode < composition.nodes.length)
        {
            auto end = hits[0];
            hits = null;
            foreach (i; min(selectedNode, end) .. max(selectedNode, end) + 1)
                if (composition.nodes[i].kind == CompositionNodeKind.entity &&
                    compositionDomain(composition, i) == compositionDomain(composition, end))
                    hits ~= i;
            if (end < selectedNode)
            {
                import std.algorithm.mutation : reverse;
                hits.reverse();
            }
        }
        foreach (row; hits)
        {
            if (row >= composition.nodes.length)
                continue;
            auto pos = rows.countUntil(row);
            if (pos < 0)
                rows ~= row;
            else if (!range && !box && hits.length == 1)
                rows = rows.remove(cast(size_t) pos);
        }
        selectNode(rows.length ? rows[$-1] : size_t.max, true, rows);
    }

    void viewportSelected(size_t node)
    {
        selectNode(rowFromViewport(node), true);
    }

    void viewportTransformChanged(size_t viewportRow, EntityTransform transform, bool committed)
    {
        size_t index = rowFromViewport(viewportRow);
        if (index >= composition.nodes.length || composition.nodes[index].kind != CompositionNodeKind.entity)
        {
            return;
        }
        CompositionNode* node = &composition.nodes[index];
        node.hasTransform = true;
        node.translation = transform.translation;
        node.rotation = transform.rotation;
        node.scale = transform.scale;
        if (index == selectedNode)
        {
            applyingFields = true;
            showTransformFields(true, transform);
            applyingFields = false;
        }
        if (committed)
            viewportCommit([TransformEdit(viewportRow, transform)]);
    }

    void viewportCommit(TransformEdit[] edits)
    {
        if (!edits.length)
            return;
        edits = edits.dup;
        foreach (ref change; edits)
            change.row = rowFromViewport(change.row);
        string[] paths;
        foreach (change; edits)
        {
            if (change.row >= composition.nodes.length ||
                composition.nodes[change.row].kind != CompositionNodeKind.entity)
                return;
            paths ~= composition.nodes[change.row].prefabPath;
        }
        auto before = captureFiles(paths);
        foreach (state; before)
        {
            if (!state.exists)
            {
                showStatus("Cannot read " ~ state.path);
                return;
            }
        }
        string error;
        foreach (change; edits)
        {
            auto node = composition.nodes[change.row];
            EntityEdit edit;
            edit.transform = true;
            edit.translation = change.value.translation;
            edit.rotation = change.value.rotation;
            edit.scale = change.value.scale;
            if (!writeEntityEdit(node.prefabPath, node.localId, edit, error) ||
                !syncBodyPose(node.prefabPath, node.localId, edit.translation, edit.rotation, error))
            {
                string failure;
                foreach (state; before)
                    if (!state.restore(failure))
                        error ~= " " ~ failure;
                reloadComposition(null, null, CompositionNodeKind.manifest);
                showStatus(error);
                return;
            }
        }
        recordModeler("Transform selection", before);
        showStatus("Saved selection.");
    }

    void viewportColliderChanged(size_t index, ColliderEdit edit, bool committed)
    {
        index = rowFromViewport(index);
        size_t entity = compositionEntity(composition, index);
        size_t collider;
        if (entity == size_t.max || !entityComponent(composition, entity, physicsColliderComponentType, collider))
        {
            return;
        }
        CompositionNode node = composition.nodes[collider];
        if (index == selectedNode || entity == selectedNode || collider == selectedNode)
        {
            applyingFields = true;
            showInspector();
            applyingFields = false;
        }
        if (!committed || node.prefabPath.length == 0)
        {
            return;
        }
        FileState[] before = modelerSnapshot();
        string error;
        if (!writeComponentProperty(node.prefabPath, node.localId, node.componentIndex, "radius",
                propertyNumber(edit.radius), error) ||
            !writeComponentProperty(node.prefabPath, node.localId, node.componentIndex, "halfX",
                propertyNumber(edit.half[0]), error) ||
            !writeComponentProperty(node.prefabPath, node.localId, node.componentIndex, "halfY",
                propertyNumber(edit.half[1]), error) ||
            !writeComponentProperty(node.prefabPath, node.localId, node.componentIndex, "halfZ",
                propertyNumber(edit.half[2]), error) ||
            !writeComponentProperty(node.prefabPath, node.localId, node.componentIndex, "x",
                propertyNumber(edit.offset[0]), error) ||
            !writeComponentProperty(node.prefabPath, node.localId, node.componentIndex, "y",
                propertyNumber(edit.offset[1]), error) ||
            !writeComponentProperty(node.prefabPath, node.localId, node.componentIndex, "z",
                propertyNumber(edit.offset[2]), error))
        {
            showStatus(error);
            return;
        }
        recordModeler("Edit the collider of " ~ composition.nodes[entity].name, before);
        showStatus("Saved " ~ baseName(node.prefabPath) ~ ".");
        reloadComposition(node.prefabPath, node.localId, CompositionNodeKind.component, node.componentIndex);
    }

    int roomUpAxis()
    {
        auto prefab = targetPrefab();
        if (prefab == size_t.max) return 1;
        auto host = sceneHost(prefab);
        foreach (node; composition.nodes)
        {
            if (node.kind != CompositionNodeKind.component || node.name != sceneInstanceComponentType ||
                node.prefabPath != composition.nodes[prefab].prefabPath ||
                node.parent >= composition.nodes.length || composition.nodes[node.parent].localId != host ||
                node.properties.type != JSONType.object) continue;
            auto up = "upAxis" in node.properties;
            // SceneAxis encodes each positive/negative pair consecutively.
            if (up && up.type == JSONType.integer && up.integer >= 1 && up.integer <= 6)
                return cast(int)((up.integer - 1) / 2);
        }
        return 1;
    }

    RoomPiece[] roomPalette()
    {
        import std.path : dirName;
        import std.math : isFinite;
        import std.json : parseJSON;
        RoomPiece[] scenes;
        string root = buildPath(composition.sourceRoot, "scene");
        string kit = buildPath(dirName(composition.sourceRoot), "room-kit.json");
        JSONValue dimensions;
        if (composition.sourceRoot.length && exists(kit) && isFile(kit))
            dimensions = parseJSON(readText(kit));
        string[] problems;
        auto definitions = readDefinitions(composition.sourceRoot, problems);
        foreach (key; roomMeshNames(composition.sourceRoot, modelerAssetExtensions))
        {
            // The ground is not a piece, and its tool changes it.
            if (key.startsWith("terrain/"))
                continue;
            RoomPiece item;
            item.scene = "content://@scene:" ~ key;
            item.thumbnail = buildPath(root, key) ~ ".png";
            if (dimensions.type == JSONType.object)
                if (auto size = key in dimensions)
                {
                    if (size.type != JSONType.array || size.array.length != 3)
                        throw new Exception("Expected [width, height, depth] for " ~ key);
                    foreach (i, value; size.array)
                    {
                        double length = value.toString.to!double;
                        if (!isFinite(length) || length <= 0)
                            throw new Exception("Invalid room dimensions for " ~ key);
                        item.size[i] = length;
                    }
                }
            if (key.startsWith(generatedFolder))
                generatedPiece(key, definitions, item);
            scenes ~= item;
        }
        return scenes;
    }

    /// The size and the collision of a piece that a definition generates, so that it can be painted by hand too.
    private void generatedPiece(string key, BuildDefinition[] definitions, ref RoomPiece item)
    {
        auto parts = key.split("/");
        if (parts.length != 3)
            return;
        string file = stripExtension(parts[2]);
        int up = file.endsWith("-x") ? 0 : file.endsWith("-z") ? 2 : 1;
        string part = up == 1 ? file : file[0 .. $ - 2];
        foreach (definition; definitions)
            if (definition.name == parts[1] && definition.tool != BuildTool.terrain)
                item.size = partSize(partBoxes(definition, part, up));
        if (exists(buildPath(composition.sourceRoot, "collision", stripExtension(key) ~ ".json")))
            item.collision = "content://@collision:" ~ stripExtension(key) ~ ".json";
    }

    void commitRoom(RoomStroke stroke)
    {
        import bluelava.designer.projects : applyRoomStroke;
        auto prefab = targetPrefab();
        if (prefab == size_t.max || !sceneHost(prefab).length)
        {
            showStatus("Select a prefab with a scene instance before building.");
            return;
        }
        string path = composition.nodes[prefab].prefabPath;
        auto before = captureFiles([path, composition.manifestPath]);
        string error;
        if (!applyRoomStroke(path, sceneHost(prefab), stroke, error))
        {
            showStatus(error);
            return;
        }
        if (stroke.mode != RoomMode.erase && !enableManifestPhysics(composition.manifestPath, error))
        {
            string restoreError;
            foreach (state; before)
                if (!state.restore(restoreError))
                    error ~= " " ~ restoreError;
            showStatus(error);
            return;
        }
        history(modelerHistoryKey()).recordStroke("Room " ~ stroke.mode.to!string, before);
        reloadComposition(path, null, CompositionNodeKind.prefab);
    }

    void viewportToolChanged(GizmoTool tool)
    {
        activeTool = tool;
        showStatus(gizmoToolName(tool) ~ " tool.");
    }

    void viewportCommand(ViewportCommand command)
    {
        if (editingText(ui) || editFieldFocused || openModals.length) return;
        final switch (command)
        {
            case ViewportCommand.deleteSelection: deleteSelection(); break;
            case ViewportCommand.duplicateSelection: duplicateSelection(); break;
            case ViewportCommand.reloadScene: refreshComposition(); break;
        }
    }

    void viewportStatus(string text)
    {
        setField(modelerViewportIdentifier, text);
    }

    private void beginNewScript()
    {
        if (projects.openProjectPath().length == 0)
        {
            showStatus("Open a project before creating a script.");
            return;
        }
        newScriptLanguages = creatableScriptLanguages();
        setField(scriptNewNameIdentifier, "");
        setField(scriptNewLocationIdentifier, defaultScriptFolder);
        setField(scriptNewErrorIdentifier, "");
        cast(void) ui.selectDropdownItem(ui.findControl(scriptNewLanguageIdentifier), 1);
        openDialog(scriptNewDialogIdentifier);
    }

    private void confirmNewScript()
    {
        string projectPath = projects.openProjectPath();
        if (newScriptLanguages.length == 0)
        {
            newScriptLanguages = creatableScriptLanguages();
        }
        ulong choice = layoutChoice(scriptNewLanguageIdentifier);
        if (choice == 0 || choice > newScriptLanguages.length)
        {
            choice = 1;
        }
        string languageId = newScriptLanguages[choice - 1].id;
        FoundScript created;
        string error;
        if (!createProjectScript(projectPath, fieldText(scriptNewNameIdentifier),
            fieldText(scriptNewLocationIdentifier), languageId, created, error))
        {
            setField(scriptNewErrorIdentifier, error);
            return;
        }
        closeDialog(scriptNewDialogIdentifier);
        // Creating a script in a language selects that language for the project.
        ScriptLanguagePolicy* policy = languagePolicy(
            newScriptLanguages[choice - 1].embedAdapter.length == 0 ? scriptRuntimeWasm : languageId);
        if (policy !is null && !policy.enabled)
        {
            policy.enabled = true;
            showScriptPolicyControls();
            storeScriptPolicy();
        }
        refreshScripts();
        foreach (id, script; scriptsById)
        {
            if (script.path == created.path)
            {
                openListedScript(id);
                break;
            }
        }
        showStatus("Created " ~ created.relative ~ ".");
    }

    private void createBuildScript()
    {
        string projectPath = projects.openProjectPath();
        FoundScript created;
        string error;
        if (!createScriptBuildScript(projectPath, created, error))
        {
            showStatus(error);
            return;
        }
        refreshScripts();
        foreach (id, script; scriptsById)
        {
            if (script.path == created.path)
            {
                openListedScript(id);
                break;
            }
        }
        showStatus("Created " ~ created.relative ~ ". Enable \"Compile during cook and build\" under Execution trust to run it.");
    }

    private void saveOpenScript()
    {
        if (!hasOpenScript || scriptReadOnly)
        {
            return;
        }
        try
        {
            recordScript();
            write(openScript.path, scriptDocument.current.text);
            scriptDocument.saved = scriptDocument.current.text;
            cast(void) ui.setEnabled(ui.findControl(scriptSaveIdentifier), false);
            indexScripts();
            refreshScriptHandlers();
            if (uiDocument !is null && uiDocument.isButton(uiSelected))
            {
                showButtonAction();
            }
            showStatus("Saved " ~ openScript.relative ~ ".");
            flowPanel.scriptSaved(projects.openProjectPath());
        }
        catch (Exception ex)
        {
            showStatus("Could not save " ~ openScript.relative ~ ": " ~ ex.msg);
        }
    }

    private string scriptHandlerTrustNote(const FoundScript script, bool hasUiSurface)
    {
        if (script.buildScript)
        {
            return "Build scripts cannot expose UI handlers.";
        }
        if (script.embeddedDocument)
        {
            return "Embedded X3D scripts are governed by the Embedded / X3D trust tab and cannot register UI handlers.";
        }
        ScriptSyntax language;
        if (!languageForPath(script.path, language))
        {
            return "Unsupported script file type.";
        }
        if (language.embedAdapter.length == 0)
        {
            return language.displayName ~ " must be compiled to WebAssembly before registering UI handlers.";
        }
        string runtime = gameRuntimeLabel(script);
        string policyKey;
        switch (language.id)
        {
            case "javascript": policyKey = scriptRuntimeJavaScript; break;
            case "python": policyKey = scriptRuntimePython; break;
            case "java": policyKey = scriptRuntimeJava; break;
            case "webassembly": policyKey = scriptRuntimeWasm; break;
            default: policyKey = null; break;
        }
        ScriptLanguagePolicy* policy = policyKey.length != 0 ? languagePolicy(policyKey) : null;
        if (policy is null)
        {
            return "Check Execution trust under Project / Game before running.";
        }
        if (!policy.enabled)
        {
            return "Permission: " ~ runtime ~ " is disabled in Execution trust. " ~
                "Enable it under Project / Game before running.";
        }
        if (!policy.ui)
        {
            return "Permission: " ~ runtime ~ " is enabled, but UI access is turned off in Execution trust.";
        }
        if (!hasUiSurface)
        {
            return "Permission: " ~ runtime ~ " and UI are enabled, but this script's descriptor does not include \"ui\" in requiredSurfaces.";
        }
        return "Permission: " ~ runtime ~ " and UI access are enabled in Execution trust.";
    }

    private void refreshScriptHandlers()
    {
        openScriptHandlers = null;
        auto nameControl = ui.findControl(scriptHandlerNameIdentifier);
        auto registerControl = ui.findControl(scriptHandlerRegisterIdentifier);
        auto listControl = ui.findControl(scriptHandlerListIdentifier);
        auto unregisterControl = ui.findControl(scriptHandlerUnregisterIdentifier);
        if (!hasOpenScript)
        {
            cast(void) ui.setEnabled(nameControl, false);
            cast(void) ui.setEnabled(registerControl, false);
            cast(void) ui.setEnabled(listControl, false);
            cast(void) ui.setEnabled(unregisterControl, false);
            cast(void) ui.setEnabled(ui.findControl(scriptHandlerDefinitionIdentifier), false);
            cast(void) ui.setDropdownItems(listControl, null);
            setField(scriptHandlerStatusIdentifier, "");
            return;
        }
        ScriptSyntax language;
        bool known = languageForPath(openScript.path, language);
        bool canExpose = known && !openScript.buildScript && !openScript.embeddedDocument &&
            language.embedAdapter.length != 0;
        string projectPath = projects.openProjectPath();
        string descriptorPath;
        string scriptId;
        string[] declared;
        bool inManifest;
        bool hasUiSurface = true;
        bool hasDescriptor = projectPath.length != 0 && findScriptDescriptor(projectPath,
            openScript.relative, descriptorPath, scriptId, declared, inManifest, hasUiSurface);

        UiDropdownItem[] items;
        string[] warnings;
        if (hasDescriptor && declared.length != 0)
        {
            string source;
            bool canInspect = known && language.id != "webassembly" && exists(openScript.path) && isFile(openScript.path);
            ScriptFunctionInfo[] functions;
            if (canInspect)
            {
                try
                {
                    source = readText(openScript.path);
                    functions = discoverScriptFunctions(language, source);
                }
                catch (Exception)
                {
                    canInspect = false;
                }
            }
            foreach (index, name; declared)
            {
                string label = name;
                if (canInspect)
                {
                    bool found = false;
                    bool compatible = false;
                    foreach (fn; functions)
                    {
                        if (fn.name == callbackFunction(name))
                        {
                            found = true;
                            compatible = fn.compatible;
                            break;
                        }
                    }
                    if (!found)
                    {
                        label ~= " (missing or renamed)";
                        warnings ~= "Registered handler '" ~ name ~ "' is missing or renamed.";
                    }
                    else if (!compatible)
                    {
                        label ~= " (takes arguments)";
                        warnings ~= "Registered handler '" ~ name ~ "' takes arguments (must take zero).";
                    }
                }
                openScriptHandlers ~= name;
                ulong id = index + 1;
                items ~= UiDropdownItem(id, 0, id, label);
            }
        }
        cast(void) ui.setEnabled(nameControl, canExpose);
        cast(void) ui.setEnabled(registerControl, canExpose);
        cast(void) ui.setEnabled(listControl, items.length != 0);
        cast(void) ui.setEnabled(unregisterControl, items.length != 0);
        cast(void) ui.setEnabled(ui.findControl(scriptHandlerDefinitionIdentifier), items.length != 0);
        cast(void) ui.setDropdownItems(listControl, items);
        if (items.length != 0)
        {
            cast(void) ui.selectDropdownItem(listControl, 1);
        }

        string status;
        if (hasDescriptor && !inManifest && declared.length != 0)
        {
            warnings ~= "Script '@script:" ~ scriptId ~ "' is not listed in manifest.json.";
        }
        foreach (warning; warnings)
        {
            if (status.length != 0) status ~= " ";
            status ~= "Warning: " ~ warning;
        }
        string trustNote = scriptHandlerTrustNote(openScript, hasUiSurface);
        if (trustNote.length != 0)
        {
            if (status.length != 0) status ~= " ";
            status ~= trustNote;
        }
        setField(scriptHandlerStatusIdentifier, status);
    }

    private void registerOpenScriptHandler()
    {
        if (!hasOpenScript)
        {
            showStatus("Open a project script before registering a handler.");
            return;
        }
        if (scriptDirty && !scriptReadOnly)
        {
            saveOpenScript();
            if (scriptDirty)
            {
                return;
            }
        }
        string handlerName = fieldText(scriptHandlerNameIdentifier);
        string scriptId;
        string error;
        if (!registerScriptHandler(projects.openProjectPath(), openScript.relative, handlerName,
            scriptId, error))
        {
            setField(scriptHandlerStatusIdentifier, error);
            showStatus(error);
            return;
        }
        if (!allowTrustedApis(error))
        {
            showStatus(error);
            return;
        }
        refreshScriptHandlers();
        refreshScriptApis();
        if (uiDocument !is null && uiDocument.isButton(uiSelected))
        {
            showButtonAction();
        }
        showStatus("Registered UI handler " ~ scriptId ~ "." ~ handlerName.strip ~ ".");
    }

    private void unregisterOpenScriptHandler()
    {
        if (!hasOpenScript)
        {
            showStatus("Open a project script before unregistering a handler.");
            return;
        }
        string target = fieldText(scriptHandlerNameIdentifier).strip;
        if (target.length == 0)
        {
            ulong choice = layoutChoice(scriptHandlerListIdentifier);
            if (choice >= 1 && choice <= openScriptHandlers.length)
            {
                target = openScriptHandlers[choice - 1];
            }
            else if (openScriptHandlers.length != 0)
            {
                target = openScriptHandlers[0];
            }
        }
        string error;
        if (!unregisterScriptHandler(projects.openProjectPath(), openScript.relative, target, error))
        {
            setField(scriptHandlerStatusIdentifier, error);
            showStatus(error);
            return;
        }
        refreshScriptHandlers();
        if (uiDocument !is null && uiDocument.isButton(uiSelected))
        {
            showButtonAction();
        }
        showStatus("Unregistered UI handler " ~ target ~ ".");
    }

    /// Lists the compiled artifacts a bytecode script can run from. Selects the saved one, or the first
    /// that holds a class named after the open source file.
    private void showScriptArtifacts(bool compiled)
    {
        cast(void) ui.setVisible(ui.findControl(scriptArtifactRowIdentifier), compiled);
        string projectPath = projects.openProjectPath();
        scriptArtifacts = compiled ? listScriptArtifacts(projectPath) : null;
        string artifact;
        string entryClass;
        if (compiled)
        {
            savedScriptArtifact(projectPath, openScript.relative, artifact, entryClass);
            bool listed;
            foreach (item; scriptArtifacts)
            {
                listed |= item.path == artifact;
            }
            if (artifact.length != 0 && !listed)
            {
                scriptArtifacts = ScriptArtifact(artifact, null, "It has not been compiled yet.") ~ scriptArtifacts;
            }
        }
        UiDropdownItem[] items;
        ulong selected;
        foreach (index, item; scriptArtifacts)
        {
            ulong id = index + 1;
            items ~= UiDropdownItem(id, 0, id, item.path ~ (item.problem.length == 0 ? "" : " (unusable)"));
            if (artifact.length != 0 ? item.path == artifact :
                selected == 0 && classForSource(item.entryClasses) != 0)
            {
                selected = id;
            }
        }
        auto control = ui.findControl(scriptArtifactIdentifier);
        applyingFields = true;
        cast(void) ui.setDropdownItems(control, items);
        cast(void) ui.setEnabled(control, items.length != 0);
        if (items.length != 0)
        {
            cast(void) ui.selectDropdownItem(control, selected == 0 ? 1 : selected);
        }
        applyingFields = false;
        showEntryClasses(entryClass);
    }

    /// The item number of the class named after the open source file, or 0.
    private ulong classForSource(const string[] classes)
    {
        string stem = openScript.path.baseName.stripExtension;
        foreach (index, name; classes)
        {
            if (name == stem || name.endsWith("." ~ stem))
            {
                return index + 1;
            }
        }
        return 0;
    }

    private void showEntryClasses(string saved)
    {
        ulong choice = layoutChoice(scriptArtifactIdentifier);
        ScriptArtifact artifact = choice >= 1 && choice <= scriptArtifacts.length
            ? scriptArtifacts[choice - 1] : ScriptArtifact.init;
        UiDropdownItem[] items;
        ulong selected = classForSource(artifact.entryClasses);
        foreach (index, name; artifact.entryClasses)
        {
            ulong id = index + 1;
            items ~= UiDropdownItem(id, 0, id, name);
            if (name == saved)
            {
                selected = id;
            }
        }
        auto control = ui.findControl(scriptEntryClassIdentifier);
        cast(void) ui.setDropdownItems(control, items);
        cast(void) ui.setEnabled(control, items.length != 0);
        if (items.length != 0)
        {
            cast(void) ui.selectDropdownItem(control, selected == 0 ? 1 : selected);
        }
        if (artifact.problem.length != 0)
        {
            showStatus(artifact.path ~ ": " ~ artifact.problem);
        }
    }

    /// The Execution trust permission of the open script's language for `api`, or null when none covers it.
    private bool* scriptPermission(ref ScriptLanguagePolicy policy, string api)
    {
        switch (api)
        {
            case "scene": return &policy.scene;
            case "ui": return &policy.ui;
            case "input": return &policy.input;
            case "physics": return &policy.physics;
            default: return null;
        }
    }

    private ScriptLanguagePolicy* openScriptPolicy()
    {
        ScriptSyntax language;
        if (!hasOpenScript || !languageForPath(openScript.path, language))
        {
            return null;
        }
        return languagePolicy(language.embedAdapter == "webassembly" ? scriptRuntimeWasm : language.embedAdapter);
    }

    /// Lists every engine API with what the open script asks for and what the project does not allow.
    private void refreshScriptApis()
    {
        string projectPath = projects.openProjectPath();
        string[] requested;
        bool described = hasOpenScript && !openScript.buildScript && !openScript.embeddedDocument &&
            scriptRequestedApis(projectPath, openScript.relative, requested);
        refusedScriptApis = null;
        scriptApiNames = null;
        // A mod or expansion runs with the settings of its base game.
        const bool[string] allowed = projectScriptApis(projectPath);
        scriptAccess = ScriptAccess(described, packageKindValue == "game",
            described ? requested ~ scriptRequestedNamedApis(projectPath, openScript.relative) : null, allowed.dup);
        assistedText = null;
        refreshScriptAssist();
        UiDropdownItem[] items;
        if (described)
        {
            foreach (name; __traits(allMembers, ScriptApiSurface))
            {
                scriptApiNames ~= name;
                string label = name;
                if (requested.canFind(name))
                {
                    label ~= " (requested)";
                    if (packageKindValue == "game" && !allowed.get(name, false))
                    {
                        refusedScriptApis ~= name;
                        label = name ~ " (requested, not allowed)";
                    }
                }
                ulong id = scriptApiNames.length;
                items ~= UiDropdownItem(id, 0, id, label);
            }
        }
        auto list = ui.findControl(scriptApiListIdentifier);
        ulong choice = layoutChoice(scriptApiListIdentifier);
        applyingFields = true;
        cast(void) ui.setDropdownItems(list, items);
        cast(void) ui.setEnabled(list, items.length != 0);
        if (items.length != 0)
        {
            cast(void) ui.selectDropdownItem(list, choice >= 1 && choice <= items.length ? choice : 1);
        }
        applyingFields = false;
        cast(void) ui.setEnabled(ui.findControl(scriptApiAllowIdentifier), refusedScriptApis.length != 0);
        showScriptApiActions();
        string status;
        if (described)
        {
            status = "Requested APIs: " ~ joinNames(requested) ~ ".";
            if (refusedScriptApis.length != 0)
            {
                status = "Not allowed in this project: " ~ joinNames(refusedScriptApis) ~ ". Choose Allow in project " ~
                    "or remove the request, or this script will not start. " ~ status;
            }
            else if (packageKindValue != "game")
            {
                status ~= " The base game's settings decide which of them are allowed.";
            }
        }
        else if (hasOpenScript && !openScript.buildScript && !openScript.embeddedDocument)
        {
            status = "Attach this script to choose the APIs it requests.";
        }
        setField(scriptApiStatusIdentifier, status);
    }

    private string selectedScriptApi()
    {
        ulong choice = layoutChoice(scriptApiListIdentifier);
        return choice >= 1 && choice <= scriptApiNames.length ? scriptApiNames[choice - 1] : null;
    }

    private void showScriptApiActions()
    {
        string api = selectedScriptApi();
        string[] requested;
        bool described = api.length != 0 &&
            scriptRequestedApis(projects.openProjectPath(), openScript.relative, requested);
        cast(void) ui.setEnabled(ui.findControl(scriptApiRequestIdentifier), described && !requested.canFind(api));
        cast(void) ui.setEnabled(ui.findControl(scriptApiRemoveIdentifier), described && requested.canFind(api));
    }

    private void requestSelectedApi(bool requested)
    {
        string api = selectedScriptApi();
        string error;
        if (api.length == 0 ||
            !requestScriptApi(projects.openProjectPath(), openScript.relative, api, requested, error))
        {
            showStatus(api.length == 0 ? "Attach this script before choosing its APIs." : error);
            return;
        }
        if (!allowTrustedApis(error))
        {
            showStatus(error);
        }
        else
        {
            showStatus((requested ? "Requested the " : "Removed the ") ~ api ~ " API.");
        }
        refreshScriptHandlers();
        refreshScriptApis();
    }

    /// Allows the APIs the open script requests that the project already trusts: domain and entity access,
    /// which attaching a script needs, and the permissions ticked for its language. A setting the project
    /// already has stays as it is.
    private bool allowTrustedApis(out string error)
    {
        string projectPath = projects.openProjectPath();
        ScriptLanguagePolicy* policy = openScriptPolicy();
        string[] requested;
        if (packageKindValue != "game" || policy is null ||
            !scriptRequestedApis(projectPath, openScript.relative, requested))
        {
            return true;
        }
        const bool[string] settings = projectScriptApis(projectPath);
        foreach (api; requested)
        {
            const bool* permission = scriptPermission(*policy, api);
            bool trusted = api == "domain" || api == "entity" || (permission !is null && *permission);
            if (trusted && api !in settings && !allowScriptApi(projectPath, api, true, error))
            {
                return false;
            }
        }
        return true;
    }

    private void allowRequestedApis()
    {
        string[] apis = refusedScriptApis;
        foreach (api; apis)
        {
            string error;
            if (!setProjectApi(api, true, error))
            {
                showStatus(error);
                return;
            }
        }
        showScriptPolicyControls();
        storeScriptPolicy();
        showStatus("Allowed " ~ joinNames(apis) ~ " for this project's scripts.");
    }

    /// Saves a project API permission where the Player reads it. It covers every language, so the
    /// Execution trust permissions of all languages follow it.
    private bool setProjectApi(string api, bool allowed, out string error)
    {
        if (!allowScriptApi(projects.openProjectPath(), api, allowed, error))
        {
            return false;
        }
        foreach (policy; [&scriptPolicy.wasm, &scriptPolicy.javascript, &scriptPolicy.python, &scriptPolicy.java])
        {
            if (bool* permission = scriptPermission(*policy, api))
            {
                *permission = allowed;
            }
        }
        return true;
    }

    private void refreshScriptAttachments()
    {
        auto targetControl = ui.findControl(scriptAttachTargetIdentifier);
        auto attachControl = ui.findControl(scriptAttachIdentifier);
        auto attachedControl = ui.findControl(scriptAttachedListIdentifier);
        auto detachControl = ui.findControl(scriptDetachIdentifier);

        string projectPath = projects.openProjectPath();
        scriptTargets = projectPath.length != 0 ? listScriptAttachmentTargets(projectPath) : null;
        UiDropdownItem[] targetItems;
        foreach (index, target; scriptTargets)
        {
            ulong id = index + 1;
            targetItems ~= UiDropdownItem(id, 0, id, target.label);
        }
        cast(void) ui.setDropdownItems(targetControl, targetItems);
        if (targetItems.length != 0)
        {
            ulong chosen = 1;
            foreach (index, target; scriptTargets)
            {
                if (target.label == requestedScriptTarget)
                {
                    chosen = index + 1;
                }
            }
            cast(void) ui.selectDropdownItem(targetControl, chosen);
        }

        ScriptSyntax language;
        bool known = hasOpenScript && languageForPath(openScript.path, language);
        showScriptArtifacts(known && language.compilesToBytecode);
        bool canAttach = hasOpenScript && !openScript.buildScript && !openScript.embeddedDocument &&
            known && language.embedAdapter.length != 0 && scriptTargets.length != 0 &&
            (!language.compilesToBytecode || scriptArtifacts.length != 0);

        openScriptAttachments = (hasOpenScript && projectPath.length != 0)
            ? listScriptAttachments(projectPath, openScript.relative) : null;
        UiDropdownItem[] attachedItems;
        foreach (index, target; openScriptAttachments)
        {
            ulong id = index + 1;
            attachedItems ~= UiDropdownItem(id, 0, id, target.label);
        }
        cast(void) ui.setDropdownItems(attachedControl, attachedItems);
        if (attachedItems.length != 0)
        {
            cast(void) ui.selectDropdownItem(attachedControl, 1);
        }

        cast(void) ui.setEnabled(targetControl, canAttach);
        cast(void) ui.setEnabled(attachControl, canAttach);
        cast(void) ui.setEnabled(attachedControl, attachedItems.length != 0);
        cast(void) ui.setEnabled(detachControl, attachedItems.length != 0);

        string status;
        if (hasOpenScript && !openScript.buildScript && !openScript.embeddedDocument && known)
        {
            string buildScript = projectBuildScript(projectPath);
            if (language.compilesToBytecode && scriptArtifacts.length == 0)
            {
                status = "No compiled class or JAR in project/game/script/ yet. Build the project with " ~
                    (buildScript.length != 0 ? buildScript : scriptBuildScript) ~ " to compile this script, then attach it. ";
            }
            if (language.embedAdapter.length == 0)
            {
                status = language.displayName ~ " must be compiled to WebAssembly before attaching.";
            }
            else
            {
                string runtime = gameRuntimeLabel(openScript);
                string policyKey;
                switch (language.id)
                {
                    case "javascript": policyKey = scriptRuntimeJavaScript; break;
                    case "python": policyKey = scriptRuntimePython; break;
                    case "java": policyKey = scriptRuntimeJava; break;
                    case "webassembly": policyKey = scriptRuntimeWasm; break;
                    default: policyKey = null; break;
                }
                ScriptLanguagePolicy* policy = policyKey.length != 0 ? languagePolicy(policyKey) : null;
                if (policy !is null && !policy.enabled)
                {
                    status ~= "Warning: " ~ runtime ~
                        " is disabled in Execution trust; attached script will not run until enabled.";
                }
                else if (usesScriptBuildScript(language) && !scriptsNeedDevTrust(scriptPolicy))
                {
                    if (buildScript.length != 0)
                    {
                        status ~= "Note: Enable \"Compile during cook and build\" under Execution trust to run " ~
                            buildScript ~ ".";
                    }
                }
            }
        }
        if (canAttach && requestedScriptStep.length != 0)
        {
            status = requestedScriptStep ~ (status.length == 0 ? "" : " " ~ status);
        }
        setField(scriptAttachStatusIdentifier, status);
        refreshScriptApis();
    }

    private void attachOpenScript()
    {
        if (!hasOpenScript)
        {
            showStatus("Open a project script before attaching.");
            return;
        }
        if (scriptDirty && !scriptReadOnly)
        {
            saveOpenScript();
            if (scriptDirty)
            {
                return;
            }
        }
        if (scriptTargets.length == 0)
        {
            showStatus("Open a project before attaching a script.");
            return;
        }
        ulong choice = layoutChoice(scriptAttachTargetIdentifier);
        size_t idx = (choice >= 1 && choice <= scriptTargets.length) ? cast(size_t) (choice - 1) : 0;
        ScriptAttachmentTarget target = scriptTargets[idx];

        string[string] entryPoints;
        ScriptSyntax language;
        if (languageForPath(openScript.path, language) && language.id != "webassembly" &&
            exists(openScript.path) && isFile(openScript.path))
        {
            try
            {
                entryPoints = detectScriptEntryPoints(language, readText(openScript.path));
            }
            catch (Exception)
            {
            }
        }

        ulong artifactChoice = layoutChoice(scriptArtifactIdentifier);
        ScriptArtifact chosenArtifact = artifactChoice >= 1 && artifactChoice <= scriptArtifacts.length
            ? scriptArtifacts[artifactChoice - 1] : ScriptArtifact.init;
        ulong classChoice = layoutChoice(scriptEntryClassIdentifier);
        string entryClass = classChoice >= 1 && classChoice <= chosenArtifact.entryClasses.length
            ? chosenArtifact.entryClasses[classChoice - 1] : null;

        string scriptId;
        string error;
        if (!attachGameplayScript(projects.openProjectPath(), openScript.relative, target,
            entryPoints, scriptId, error, chosenArtifact.path, entryClass) || !allowTrustedApis(error))
        {
            setField(scriptAttachStatusIdentifier, error);
            showStatus(error);
            return;
        }
        requestedScriptTarget = null;
        requestedScriptStep = null;
        refreshScriptAttachments();
        refreshComposition();
        showStatus("Attached @script:" ~ scriptId ~ " to " ~ target.label ~ ".");
    }

    private void detachOpenScript()
    {
        if (!hasOpenScript || openScriptAttachments.length == 0)
        {
            showStatus("Select an attached target to detach.");
            return;
        }
        ulong choice = layoutChoice(scriptAttachedListIdentifier);
        size_t idx = (choice >= 1 && choice <= openScriptAttachments.length)
            ? cast(size_t) (choice - 1) : 0;
        ScriptAttachmentTarget target = openScriptAttachments[idx];
        string error;
        if (!detachGameplayScript(projects.openProjectPath(), openScript.relative, target, error))
        {
            setField(scriptAttachStatusIdentifier, error);
            showStatus(error);
            return;
        }
        refreshScriptAttachments();
        refreshComposition();
        showStatus("Detached script from " ~ target.label ~ ".");
    }

    private void openListedScript(ulong itemId)
    {
        if ((itemId in scriptsById) is null)
        {
            return;
        }
        FoundScript script = scriptsById[itemId];
        showScriptContext(script);
        editorHighlighted = false;
        scriptReadOnly = false;
        string lower = script.path.toLower();
        string source;
        if (lower.extension == ".wasm")
        {
            source = "Compiled WebAssembly. Edit the matching source; cook writes this file.";
            scriptReadOnly = true;
        }
        else
        {
            try
            {
                if (getSize(script.path) > maximumScriptSize)
                {
                    source = "This file is too large to show in the editor.";
                    scriptReadOnly = true;
                }
                else
                {
                    source = readText(script.path);
                    editorHighlighted = languageForPath(script.path, editorLanguage);
                }
            }
            catch (Exception)
            {
                source = "Could not read " ~ script.relative ~ ".";
                scriptReadOnly = true;
            }
        }
        openScript = script;
        hasOpenScript = true;
        scriptDocument = null;
        if (!scriptReadOnly)
        {
            scriptDocument = scriptDocuments.get(script.path, null);
            if (scriptDocument is null || (!scriptDocument.dirty && scriptDocument.saved != source))
                scriptDocuments[script.path] = scriptDocument = new ScriptDocument(source);
        }
        displayScript(scriptDocument is null ? ScriptRevision(source) : scriptDocument.current);
        assistedText = null;
        ScriptSyntax language;
        if (languageForPath(script.path, language))
        {
            string projectPath = projects.openProjectPath();
            setField(scriptRegistrationIdentifier,
                scriptRegistrationGuidance(script, language, projectBuildScript(projectPath),
                    scriptsNeedDevTrust(scriptPolicy)));
        }
        else
        {
            setField(scriptRegistrationIdentifier, "");
        }
        highlightEditor();
        refreshScriptHandlers();
        refreshScriptAttachments();
        showBreakpoints();
    }

    /// Colors the Script Editor's keywords, strings, comments, numbers, and type names for the
    /// language detected from the open file, or clears the colors when no language applies.
    private void highlightEditor()
    {
        UiTextRange[] ranges;
        if (editorHighlighted)
        {
            size_t offset;
            foreach (token; tokenize(editorLanguage, fieldText(scriptEditorIdentifier)))
            {
                UiColor color;
                if (scriptTokenColor(token.kind, color))
                {
                    ranges ~= UiTextRange(offset, token.text.length, color);
                }
                offset += token.text.length;
            }
        }
        cast(void) ui.setTextRanges(ui.findControl(scriptEditorIdentifier), ranges);
    }

    // --- Suggestions, definitions and search on the Script page ---

    /// Reads the project's scripts that changed since the last time. Only their text is read: nothing in
    /// them runs.
    private void indexScripts()
    {
        IndexedScript[string] found;
        unreadScripts = 0;
        foreach (script; findProjectScripts(projects.openProjectPath()))
        {
            ScriptSyntax language;
            if (!languageForPath(script.path, language) || script.path.extension.toLower == ".wasm")
            {
                continue;
            }
            string relative = script.relative.replace("\\", "/");
            try
            {
                if (getSize(script.path) > maximumScriptSize)
                {
                    ++unreadScripts;
                    continue;
                }
                string text = readText(script.path);
                auto known = relative in scriptIndex;
                found[relative] = known !is null && known.source.text == text ? *known :
                    indexedScript(ScriptSource(relative, language, text));
            }
            catch (Exception)
            {
                ++unreadScripts;
            }
        }
        scriptIndex = found;
        assistedText = null;
    }

    private static IndexedScript indexedScript(ScriptSource source)
    {
        return IndexedScript(source, findScriptSymbols(source));
    }

    private string openScriptRelative()
    {
        return hasOpenScript ? openScript.relative.replace("\\", "/") : null;
    }

    /// The project's script files in the order of their paths, with the editor's text for the open one.
    private IndexedScript[] currentScripts()
    {
        IndexedScript[] scripts;
        string[] paths = scriptIndex.keys;
        paths.sort();
        string edited = hasOpenScript && !scriptReadOnly ? openScriptRelative() : null;
        foreach (path; paths)
        {
            if (path == edited)
            {
                string text = fieldText(scriptEditorIdentifier);
                if (text != scriptIndex[path].source.text)
                {
                    scripts ~= indexedScript(ScriptSource(path, scriptIndex[path].source.language, text));
                    continue;
                }
            }
            scripts ~= scriptIndex[path];
        }
        return scripts;
    }

    /// Shows the suggestions for the name at the caret and the call around it.
    private void refreshScriptAssist()
    {
        string text = hasOpenScript && !scriptReadOnly ? fieldText(scriptEditorIdentifier) : null;
        ScriptSyntax language;
        bool known = text.length != 0 && languageForPath(openScript.path, language);
        if (known && text == assistedText && editorCaret == assistedCaret)
        {
            return;
        }
        assistedText = text;
        assistedCaret = editorCaret;
        scriptAssist = ScriptAssist.init;
        string hint;
        if (known && assistsLanguage(language))
        {
            ScriptSymbol[] symbols;
            foreach (script; currentScripts())
            {
                symbols ~= script.symbols;
            }
            scriptAssist = assistScript(language, openScriptRelative(), text, editorCaret, symbols);
            hint = describeScriptCall(scriptAssist, scriptAssist.api is null ? null :
                describeScriptAccess(*scriptAssist.api, scriptAccess));
        }
        else if (known && !openScript.embeddedDocument && !openScript.buildScript)
        {
            hint = "Suggestions and argument hints cover JavaScript and Python.";
        }
        setField(scriptHintIdentifier, hint);
        string name = nameAtCaret();
        cast(void) ui.setEnabled(ui.findControl(scriptDefinitionIdentifier), name.length != 0);
        cast(void) ui.setEnabled(ui.findControl(scriptUsesIdentifier), name.length != 0);

        string[] labels;
        foreach (suggestion; scriptAssist.suggestions)
        {
            string access = suggestion.api is null ? null : shortScriptAccess(*suggestion.api, scriptAccess);
            // The note goes before the parameters, where a narrow list still shows it.
            size_t open = suggestion.label.indexOf('(');
            labels ~= access.length != 0 ? suggestion.label[0 .. open] ~ " [" ~ access ~ "] " ~
                suggestion.label[open .. $] : suggestion.label;
        }
        if (labels == shownSuggestions)
        {
            return;
        }
        shownSuggestions = labels;
        auto list = ui.findControl(scriptSuggestionsIdentifier);
        foreach (id; suggestionIds)
        {
            cast(void) ui.removeCollectionItem(list, id);
        }
        suggestionIds = null;
        foreach (label; labels)
        {
            UiCollectionItem item;
            item.id = nextScriptId++;
            item.text = label;
            cast(void) ui.insertCollectionItem(list, item);
            suggestionIds ~= item.id;
        }
    }

    /// Replaces the name being typed with the suggestion at `index`.
    private void insertSuggestion(ptrdiff_t index)
    {
        string text = fieldText(scriptEditorIdentifier);
        if (index < 0 || index >= scriptAssist.suggestions.length || text != assistedText || scriptReadOnly)
        {
            return;
        }
        auto suggestion = scriptAssist.suggestions[index];
        size_t start = scriptAssist.start;
        size_t end = scriptAssist.end;
        size_t caret = start + suggestion.caret;
        auto editor = ui.findControl(scriptEditorIdentifier);
        auto typing = cast(UiTextInsertion) ui;
        cast(void) ui.setTextSelection(editor, start, end);
        if (typing is null || typing.insertText(editor, suggestion.insert) != UiStatus.success)
        {
            setField(scriptEditorIdentifier, text[0 .. start] ~ suggestion.insert ~ text[end .. $]);
        }
        highlightEditor();
        cast(void) ui.setTextSelection(editor, caret, caret);
        recordScript();
        cast(void) ui.focusControl(editor);
        editorCaret = caret;
        refreshScriptAssist();
    }

    /// The name at the caret, or else the function of the call around it.
    private string nameAtCaret()
    {
        if (!hasOpenScript || scriptReadOnly)
        {
            return null;
        }
        string name = scriptNameAt(fieldText(scriptEditorIdentifier), editorCaret);
        return name.length != 0 ? name : scriptAssist.callName;
    }

    /// Opens the project function called `name`. Lists every one when several have that name.
    private void goToDefinition(string name)
    {
        if (name.length == 0)
        {
            showStatus("Put the caret in the name of a function first.");
            return;
        }
        indexScripts();
        ScriptSymbol[] symbols;
        foreach (script; currentScripts())
        {
            symbols ~= script.symbols;
        }
        ScriptSyntax language;
        cast(void) languageForPath(openScript.path, language);
        auto found = findScriptDefinitions(symbols, name, openScriptRelative(), language.id);
        if (found.length == 0)
        {
            auto api = findScriptApiFunction(name);
            showStatus(api !is null ? name ~ " is a Blue Lava function. " ~ describeScriptAccess(*api, scriptAccess) :
                "No project function is called " ~ name ~
                ". Go to definition reads JavaScript, TypeScript, Python, Java, and D files.");
            return;
        }
        if (found.length != 1)
        {
            ScriptSearchMatch[] places;
            foreach (symbol; found)
            {
                places ~= ScriptSearchMatch(symbol.relative, symbol.line,
                    symbol.name ~ "(" ~ symbol.parameters.join(", ") ~ ")");
            }
            showMatches(places, found.length.to!string ~ " functions are called " ~ name ~ ".");
        }
        if (openScriptAt(found[0].relative, found[0].line))
        {
            showStatus(name ~ " is defined at " ~ found[0].relative ~ ":" ~ found[0].line.to!string ~
                (found.length == 1 ? "." : ". The search results list " ~ (found.length - 1).to!string ~ " more."));
        }
    }

    private void goToHandlerDefinition()
    {
        ulong choice = layoutChoice(scriptHandlerListIdentifier);
        if (choice >= 1 && choice <= openScriptHandlers.length)
        {
            goToDefinition(callbackFunction(openScriptHandlers[choice - 1]));
        }
    }

    private void findUses()
    {
        string name = nameAtCaret();
        if (name.length == 0)
        {
            showStatus("Put the caret in a name first, or type what to find.");
            return;
        }
        setField(scriptSearchIdentifier, name);
        searchProject(name);
    }

    /// Lists the lines of the project's scripts that hold `query`.
    private void searchProject(string query)
    {
        query = query.strip;
        if (query.length == 0)
        {
            showMatches(null, null);
            return;
        }
        indexScripts();
        ScriptSearchMatch[] matches;
        bool[string] files;
        foreach (script; currentScripts())
        {
            size_t before = matches.length;
            searchScript(script.source, query, maximumSearchMatches + 1, matches);
            if (matches.length != before)
            {
                files[script.source.relative] = true;
            }
        }
        string status;
        if (matches.length > maximumSearchMatches)
        {
            matches = matches[0 .. maximumSearchMatches];
            status = "Showing the first " ~ maximumSearchMatches.to!string ~ " lines. Type more to narrow the search.";
        }
        else if (matches.length == 0)
        {
            status = "Nothing found.";
        }
        else
        {
            status = matches.length.to!string ~ (matches.length == 1 ? " line in " : " lines in ") ~
                files.length.to!string ~ (files.length == 1 ? " file." : " files.");
        }
        if (unreadScripts != 0)
        {
            status ~= " Left out " ~ unreadScripts.to!string ~ (unreadScripts == 1 ? " file" : " files") ~
                " over 256 KB or not readable as text.";
        }
        showMatches(matches, status);
    }

    private void showMatches(const ScriptSearchMatch[] matches, string status)
    {
        auto list = ui.findControl(scriptSearchListIdentifier);
        foreach (id; searchIds)
        {
            cast(void) ui.removeCollectionItem(list, id);
        }
        searchIds = null;
        searchPlaces = null;
        foreach (match; matches)
        {
            // Every script is in the game's folder, so the list leaves that part out.
            string file = match.relative;
            foreach (folder; ["project/game/script/", "project/game/"])
            {
                if (file.startsWith(folder))
                {
                    file = file[folder.length .. $];
                }
            }
            UiCollectionItem item;
            item.id = nextScriptId++;
            item.text = file ~ ":" ~ match.line.to!string ~ "  " ~
                (match.text.length > 200 ? match.text.toUTF32[0 .. min($, 200)].toUTF8 : match.text);
            cast(void) ui.insertCollectionItem(list, item);
            searchPlaces[item.id] = match;
            searchIds ~= item.id;
        }
        setField(scriptSearchStatusIdentifier, status);
    }

    /// Shows what is true about `script`: its language detected from the file extension, and the
    /// execution trust tab that governs it.
    private void showScriptContext(const FoundScript script)
    {
        string details;
        string buildScript = projectBuildScript(projects.openProjectPath());
        ScriptSyntax language;
        if (languageForPath(script.path, language))
        {
            details = scriptLanguageSummary(language, buildScript);
            if (usesScriptBuildScript(language) && buildScript.length == 0)
            {
                details ~= " Missing " ~ scriptBuildScript ~ " (use Create build script to add it).";
            }
            else if (usesScriptBuildScript(language) && !scriptsNeedDevTrust(scriptPolicy))
            {
                details ~= " Enable \"Compile during cook and build\" under Execution trust to run " ~
                    buildScript ~ ".";
            }
        }
        else
        {
            details = "Language: not detected from the file extension.";
        }
        if (script.buildScript && script.relative != buildScript)
        {
            details ~= " Cook, build, and bundle do not run this script on this computer.";
        }
        else if (script.buildScript)
        {
            details ~= scriptsNeedDevTrust(scriptPolicy)
                ? " Cook, build, and bundle run this script (compiling WebAssembly, Java bytecode, or other artifacts)."
                : " Enable \"Compile during cook and build\" under Execution trust so cook, build, and bundle run this script.";
        }
        else if (script.embeddedDocument)
        {
            details ~= " Embedded document script. It stays sandboxed unless this origin is allowed, and --no-scripts disables it.";
        }
        setField(scriptDetailsIdentifier, details);

        string tab;
        string context;
        if (script.embeddedDocument)
        {
            tab = scriptTrustEmbeddedTabIdentifier;
            context = script.relative ~ " is an embedded X3D document. Embedded / X3D settings apply.";
        }
        else if (packageKindValue == "mod")
        {
            tab = scriptTrustModTabIdentifier;
            context = script.relative ~ " is a mod script. Mods settings apply.";
        }
        else
        {
            tab = scriptTrustGameTabIdentifier;
            string runtime = gameRuntimeLabel(script);
            context = runtime.length != 0
                ? script.relative ~ " is a project script. The " ~ runtime ~ " settings under Project / Game apply."
                : script.relative ~ " is a project script. Project / Game settings apply.";
        }
        setField(scriptTrustContextIdentifier, context);
        cast(void) ui.selectTab(ui.findControl(scriptTrustTabsIdentifier), ui.findControl(tab));
    }

    /// The Project / Game runtime group that runs `script`, or empty when no single group does.
    private static string gameRuntimeLabel(const FoundScript script)
    {
        switch (script.languageId)
        {
            case "d":
            case "typescript":
            case "webassembly":
                return "WASM";
            case "javascript":
                return "JavaScript";
            case "python":
                return "Python";
            case "java":
                return "Java";
            default:
                return null;
        }
    }

    private void showTrustPolicy()
    {
        string text = "Languages this project permits and includes in builds: ";
        text ~= scriptPolicy.wasm.enabled ? "WASM on" : "WASM off";
        text ~= scriptPolicy.javascript.enabled ? ", JavaScript on" : ", JavaScript off";
        text ~= scriptPolicy.python.enabled ? ", Python on" : ", Python off";
        text ~= scriptPolicy.java.enabled ? ", Java on" : ", Java off";
        text ~= ". Mod scripts: " ~ modScriptAccessLabel(scriptPolicy.modAccess);
        text ~= ", filesystem: " ~ modFilesystemAccessLabel(scriptPolicy.modFilesystem);
        if (scriptPolicy.modNetwork)
        {
            text ~= ", network allowed";
        }
        string[] modApis = enabledModApiNames(scriptPolicy.modApis);
        if (modApis.length != 0)
        {
            text ~= ", APIs: " ~ modApis.join(", ");
        }
        if (scriptPolicy.modNativeModules)
        {
            text ~= ", native modules allowed";
        }
        if (scriptPolicy.modShaders)
        {
            text ~= ", shaders allowed";
        }
        text ~= ". Embedded X3D scripts are ";
        text ~= scriptPolicy.embedded.enabled ? "sandboxed" : "disabled";
        if (scriptPolicy.embedded.network)
        {
            text ~= ", network allowed";
        }
        if (scriptPolicy.embedded.filesystem)
        {
            text ~= ", filesystem allowed";
        }
        if (scriptPolicy.embedded.nativeModules)
        {
            text ~= ", native modules allowed";
        }
        text ~= ". Allowed origins: " ~ joinNames(scriptPolicy.embedded.allowedOrigins);
        text ~= ". Denied origins: " ~ joinNames(scriptPolicy.embedded.deniedOrigins) ~ ".";
        if (scriptsDisabled(scriptPolicy))
        {
            text ~= " --no-scripts is on.";
        }
        setField(scriptPolicyIdentifier, text);
    }

    private static string[] enabledModApiNames(const ModHostApis apis)
    {
        string[] names;
        if (apis.scene)
        {
            names ~= "Scene";
        }
        if (apis.ui)
        {
            names ~= "UI";
        }
        if (apis.input)
        {
            names ~= "Input";
        }
        if (apis.physics)
        {
            names ~= "Physics";
        }
        if (apis.audio)
        {
            names ~= "Audio";
        }
        return names;
    }

    private void showPackageKind(string kind)
    {
        string normal = kind.strip.toLower;
        if (normal != "expansion" && normal != "mod")
        {
            normal = "game";
        }
        packageKindValue = normal;
        cast(void) ui.selectDropdownItem(ui.findControl(projectPackageIdentifier), packageKindItem(normal));
    }

    private ulong packageKindItem(string kind)
    {
        if (kind == "expansion")
        {
            return packageKindExpansionItem;
        }
        if (kind == "mod")
        {
            return packageKindModItem;
        }
        return packageKindGameItem;
    }

    private string packageKindForItem(ulong item)
    {
        if (item == packageKindExpansionItem)
        {
            return "expansion";
        }
        if (item == packageKindModItem)
        {
            return "mod";
        }
        return "game";
    }

    private void showProjectDetails(string path)
    {
        ProjectDetails details;
        if (path.length != 0)
        {
            details = readProjectDetails(path);
        }
        showModelerDimension(readModelerDimension(path), true);
        showGameFrames(path);
        applyingFields = true;
        setChecked(includeReadmeIdentifier, readIncludeReadme(path));
        cast(void) ui.setEnabled(ui.findControl(includeReadmeIdentifier), path.length != 0);
        setField(projectNameIdentifier, details.identifier);
        setField(projectTitleIdentifier, details.title);
        setField(projectVersionIdentifier, details.versionName);
        setField(projectAuthorIdentifier, details.author);
        setField(projectDescriptionIdentifier, details.description);
        setField(projectLicenseIdentifier, details.license);
        setField(projectIconIdentifier, details.icon);
        showPackageKind(details.packageKind);
        foreach (identifier; projectDetailFields)
        {
            cast(void) ui.setEnabled(ui.findControl(identifier), path.length != 0);
        }
        cast(void) ui.setEnabled(ui.findControl(projectIconBrowseIdentifier), path.length != 0);
        applyingFields = false;
    }

    private void saveProjectDetails()
    {
        string path = projects.openProjectPath();
        if (path.length == 0 || applyingFields)
        {
            return;
        }
        ProjectDetails details;
        details.identifier = fieldText(projectNameIdentifier);
        details.title = fieldText(projectTitleIdentifier);
        details.versionName = fieldText(projectVersionIdentifier);
        details.author = fieldText(projectAuthorIdentifier);
        details.description = fieldText(projectDescriptionIdentifier);
        details.license = fieldText(projectLicenseIdentifier);
        details.packageKind = packageKindValue;
        details.icon = fieldText(projectIconIdentifier);
        ProjectDetails current = readProjectDetails(path);
        if (sameDetails(details, current))
        {
            return;
        }
        string error;
        if (!writeProjectDetails(path, details, error))
        {
            showStatus(error);
            return;
        }
        bool renamed = details.identifier.strip != current.identifier ||
            details.title.strip != current.title;
        if (renamed)
        {
            cast(void) refresh();
        }
        showStatus(withWarning("Saved project details."));
    }

    private void showScriptPolicyControls()
    {
        applyingFields = true;
        showLanguagePolicy(scriptRuntimeWasm, scriptPolicy.wasm, true);
        showLanguagePolicy(scriptRuntimeJavaScript, scriptPolicy.javascript, true);
        showLanguagePolicy(scriptRuntimePython, scriptPolicy.python, false);
        showLanguagePolicy(scriptRuntimeJava, scriptPolicy.java, true);
        bool anyEnabled = scriptPolicy.wasm.enabled || scriptPolicy.javascript.enabled ||
            scriptPolicy.python.enabled || scriptPolicy.java.enabled;
        cast(void) ui.setVisible(ui.findControl(scriptGameMatrixIdentifier), anyEnabled);
        cast(void) ui.setVisible(ui.findControl(scriptGameMatrixEmptyIdentifier), !anyEnabled);
        setChecked(scriptModNetworkIdentifier, scriptPolicy.modNetwork);
        setChecked(scriptModNativeIdentifier, scriptPolicy.modNativeModules);
        setChecked(scriptModShaderIdentifier, scriptPolicy.modShaders);
        setChecked(scriptModApiSceneIdentifier, scriptPolicy.modApis.scene);
        setChecked(scriptModApiUiIdentifier, scriptPolicy.modApis.ui);
        setChecked(scriptModApiInputIdentifier, scriptPolicy.modApis.input);
        setChecked(scriptModApiPhysicsIdentifier, scriptPolicy.modApis.physics);
        setChecked(scriptModApiAudioIdentifier, scriptPolicy.modApis.audio);
        setChecked(scriptEmbeddedEnabledIdentifier, scriptPolicy.embedded.enabled);
        setChecked(scriptEmbeddedNetworkIdentifier, scriptPolicy.embedded.network);
        setChecked(scriptEmbeddedFilesIdentifier, scriptPolicy.embedded.filesystem);
        setChecked(scriptEmbeddedNativeIdentifier, scriptPolicy.embedded.nativeModules);
        ulong access = scriptModAccessUntrusted;
        if (scriptPolicy.modAccess == ModScriptAccess.sandbox)
        {
            access = scriptModAccessSandbox;
        }
        else if (scriptPolicy.modAccess == ModScriptAccess.allowed)
        {
            access = scriptModAccessAllowed;
        }
        cast(void) ui.selectDropdownItem(ui.findControl(scriptModAccessIdentifier), access);
        ulong filesystem = scriptModFilesystemNone;
        if (scriptPolicy.modFilesystem == ModFilesystemAccess.modDataDir)
        {
            filesystem = scriptModFilesystemDataDir;
        }
        else if (scriptPolicy.modFilesystem == ModFilesystemAccess.readOnly)
        {
            filesystem = scriptModFilesystemReadOnly;
        }
        cast(void) ui.selectDropdownItem(ui.findControl(scriptModFilesystemIdentifier), filesystem);
        applyingFields = false;
        showTrustPolicy();
    }

    private void showLanguagePolicy(string runtime, ScriptLanguagePolicy policy, bool compile)
    {
        setChecked(scriptGameControl(runtime), policy.enabled);
        cast(void) ui.setVisible(ui.findControl(scriptGameHeaderControl(runtime)), policy.enabled);
        static foreach (permission; ["scene", "ui", "input", "physics", "compile"])
        {
            cast(void) ui.setVisible(ui.findControl(scriptGameCellControl(runtime, permission)), policy.enabled);
        }
        setChecked(scriptGameControl(runtime, "scene"), policy.scene);
        setChecked(scriptGameControl(runtime, "ui"), policy.ui);
        setChecked(scriptGameControl(runtime, "input"), policy.input);
        setChecked(scriptGameControl(runtime, "physics"), policy.physics);
        setChecked(scriptGameControl(runtime, "compile"), compile && policy.compile);
        cast(void) ui.setEnabled(ui.findControl(scriptGameControl(runtime, "compile")), compile);
    }

    private bool applyScriptToggle(string identifier, bool enabled)
    {
        if (applyGameToggle(identifier, enabled))
        {
            return true;
        }
        if (identifier == scriptModNetworkIdentifier)
        {
            scriptPolicy.modNetwork = enabled;
            return true;
        }
        if (identifier == scriptModApiSceneIdentifier)
        {
            scriptPolicy.modApis.scene = enabled;
            return true;
        }
        if (identifier == scriptModApiUiIdentifier)
        {
            scriptPolicy.modApis.ui = enabled;
            return true;
        }
        if (identifier == scriptModApiInputIdentifier)
        {
            scriptPolicy.modApis.input = enabled;
            return true;
        }
        if (identifier == scriptModApiPhysicsIdentifier)
        {
            scriptPolicy.modApis.physics = enabled;
            return true;
        }
        if (identifier == scriptModApiAudioIdentifier)
        {
            scriptPolicy.modApis.audio = enabled;
            return true;
        }
        if (identifier == scriptModNativeIdentifier)
        {
            scriptPolicy.modNativeModules = enabled;
            return true;
        }
        if (identifier == scriptModShaderIdentifier)
        {
            scriptPolicy.modShaders = enabled;
            return true;
        }
        if (identifier == scriptEmbeddedEnabledIdentifier)
        {
            scriptPolicy.embedded.enabled = enabled;
            return true;
        }
        if (identifier == scriptEmbeddedNetworkIdentifier)
        {
            scriptPolicy.embedded.network = enabled;
            return true;
        }
        if (identifier == scriptEmbeddedFilesIdentifier)
        {
            scriptPolicy.embedded.filesystem = enabled;
            return true;
        }
        if (identifier == scriptEmbeddedNativeIdentifier)
        {
            scriptPolicy.embedded.nativeModules = enabled;
            return true;
        }
        return false;
    }

    private bool applyGameToggle(string identifier, bool enabled)
    {
        enum prefix = "designer.script.game.";
        if (identifier.length <= prefix.length || identifier[0 .. prefix.length] != prefix)
        {
            return false;
        }
        string rest = identifier[prefix.length .. $];
        ptrdiff_t dot = indexOf(rest, '.');
        string runtime = dot >= 0 ? rest[0 .. dot] : rest;
        string permission = dot >= 0 ? rest[dot + 1 .. $] : null;
        ScriptLanguagePolicy* policy = languagePolicy(runtime);
        if (policy is null)
        {
            return false;
        }
        if (permission.length == 0)
        {
            policy.enabled = enabled;
            showScriptPolicyControls();
        }
        else if (scriptPermission(*policy, permission) !is null)
        {
            string error;
            if (projects.openProjectPath().length != 0 && packageKindValue == "game")
            {
                if (!setProjectApi(permission, enabled, error))
                {
                    showStatus(error);
                }
                showScriptPolicyControls();
            }
            else
            {
                *scriptPermission(*policy, permission) = enabled;
            }
        }
        else if (permission == "compile" && runtime != scriptRuntimePython)
        {
            policy.compile = enabled;
        }
        else
        {
            return false;
        }
        return true;
    }

    private ScriptLanguagePolicy* languagePolicy(string runtime)
    {
        switch (runtime)
        {
            case scriptRuntimeWasm:
                return &scriptPolicy.wasm;
            case scriptRuntimeJavaScript:
                return &scriptPolicy.javascript;
            case scriptRuntimePython:
                return &scriptPolicy.python;
            case scriptRuntimeJava:
                return &scriptPolicy.java;
            default:
                return null;
        }
    }

    private void storeScriptPolicy()
    {
        showTrustPolicy();
        refreshScriptHandlers();
        refreshScriptAttachments();
        string path = projects.openProjectPath();
        if (path.length == 0)
        {
            return;
        }
        string error;
        bool wrote = writeScriptPolicy(path, scriptPolicy, error);
        projects.saveUserScriptTrust(path, scriptPolicy);
        if (!wrote)
        {
            showStatus(error);
        }
    }

    private bool gameCameraShown;
    private GameFrame[] windowShapes;
    private size_t windowShape;

    private GameFrame selectedGameFrame()
    {
        return windowShape < windowShapes.length ? windowShapes[windowShape] : GameFrame.init;
    }

    /// Shows the scene through the game's camera, or through the editor camera where it was left.
    /// Neither is saved.
    private void showGameCamera(bool shown)
    {
        gameCameraShown = shown;
        setField(modelerGameCameraIdentifier, shown ? "Editor view" : "Game camera");
        if (viewport !is null)
        {
            viewport.showGameFrame(shown ? selectedGameFrame() : GameFrame.init);
        }
    }

    /// Offers the window shapes for the project at `path` and starts in the editor view.
    private void showGameFrames(string path)
    {
        uint width, height;
        readGameWindowSize(path, width, height);
        windowShapes = gameFrames(width, height);
        windowShape = 0;
        UiDropdownItem[] items;
        foreach (index, shape; windowShapes)
        {
            items ~= UiDropdownItem(index + 1, 0, index + 1, shape.name);
        }
        bool applying = applyingFields;
        applyingFields = true;
        UiControlHandle list = ui.findControl(modelerGameFrameIdentifier);
        cast(void) ui.setDropdownItems(list, items);
        cast(void) ui.selectDropdownItem(list, 1);
        applyingFields = applying;
        showGameCamera(false);
    }

    private bool showingDimension;
    /// How 2D or 3D the Domain Modeler's view is, from 0 (2D) to 1 (3D).
    private double modelerView = 1;

    /// Shows the Domain Modeler's view at `dimension`, from 0 (2D) to 1 (3D): the stage name,
    /// the viewport, and, when `moveSlider`, the slider. In 2D mode the Property Inspector does not
    /// offer to turn an entity out of the XY plane or scale its depth.
    private void showModelerDimension(double dimension, bool moveSlider)
    {
        showingDimension = true;
        scope (exit) showingDimension = false;
        if (moveSlider)
        {
            cast(void) ui.setValue(ui.findControl(modelerDimensionIdentifier), dimension * 100);
        }
        cast(void) ui.setText(ui.findControl(modelerDimensionLabelIdentifier), modelerDimensionName(dimension));
        modelerView = dimension;
        foreach (identifier; [modelerRotationXIdentifier, modelerRotationYIdentifier, modelerScaleZIdentifier])
        {
            cast(void) ui.setEnabled(ui.findControl(identifier), !twoDimensionalView(dimension));
        }
        if (viewport !is null)
        {
            viewport.setDimension(dimension);
        }
        showScenePlacement();
    }

    private void setChecked(string identifier, bool enabled)
    {
        cast(void) ui.setValue(ui.findControl(identifier), enabled ? 1 : 0);
    }

    private string projectName(string path)
    {
        if (auto record = path in recordsByPath)
        {
            if (record.displayName.length != 0)
            {
                return record.displayName;
            }
        }
        return baseName(path);
    }
}

private void removeName(ref string[] names, string name)
{
    string[] kept;
    foreach (existing; names)
    {
        if (existing != name)
        {
            kept ~= existing;
        }
    }
    names = kept;
}

private string joinNames(const string[] names)
{
    if (names.length == 0)
    {
        return "none";
    }
    string text = names[0];
    foreach (name; names[1 .. $])
    {
        text ~= ", " ~ name;
    }
    return text;
}

private bool isProjectDetailField(string identifier)
{
    switch (identifier)
    {
        case projectNameIdentifier:
        case projectTitleIdentifier:
        case projectVersionIdentifier:
        case projectAuthorIdentifier:
        case projectDescriptionIdentifier:
        case projectLicenseIdentifier:
        case projectPackageIdentifier:
        case projectIconIdentifier:
            return true;
        default:
            return false;
    }
}

private immutable string[] projectDetailFields = [
    projectNameIdentifier, projectTitleIdentifier, projectVersionIdentifier, projectAuthorIdentifier,
    projectDescriptionIdentifier, projectLicenseIdentifier, projectPackageIdentifier, projectIconIdentifier,
];

private bool sameDetails(ProjectDetails left, ProjectDetails right)
{
    return left.identifier.strip == right.identifier && left.title.strip == right.title &&
        left.versionName.strip == right.versionName && left.author.strip == right.author &&
        left.description.strip == right.description && left.license.strip == right.license &&
        left.packageKind.strip == right.packageKind && left.icon.strip == right.icon;
}

private string commandName(DesignerCommand command)
{
    final switch (command)
    {
        case DesignerCommand.run:
            return "Run";
        case DesignerCommand.build:
            return "Build";
        case DesignerCommand.package_:
            return "Packaging";
        case DesignerCommand.clean:
            return "Clean";
    }
}

private string commandProgress(DesignerCommand command)
{
    final switch (command)
    {
        case DesignerCommand.run:
            return "Running";
        case DesignerCommand.build:
            return "Building";
        case DesignerCommand.package_:
            return "Packaging";
        case DesignerCommand.clean:
            return "Cleaning";
    }
}

private string commandVerb(DesignerCommand command)
{
    final switch (command)
    {
        case DesignerCommand.run:
            return "run";
        case DesignerCommand.build:
            return "build";
        case DesignerCommand.package_:
            return "package";
        case DesignerCommand.clean:
            return "clean";
    }
}

private bool isPackageFormatControl(string identifier)
{
    foreach (ref format; packageFormats)
    {
        if (identifier == packageFormatControl(format.identifier))
        {
            return true;
        }
    }
    return false;
}

private bool commandForMenuItem(ulong item, out ProjectCommand command)
{
    switch (item)
    {
        case projectNewItem:
            command = ProjectCommand.createProject;
            return true;
        case projectAddItem:
            command = ProjectCommand.addProject;
            return true;
        case projectImportItem:
            command = ProjectCommand.importProject;
            return true;
        case projectCloneItem:
            command = ProjectCommand.cloneProject;
            return true;
        case projectExportItem:
            command = ProjectCommand.exportProject;
            return true;
        case projectMoveItem:
            command = ProjectCommand.moveProject;
            return true;
        case projectDeleteItem:
            command = ProjectCommand.deleteProject;
            return true;
        case projectRemoveItem:
            command = ProjectCommand.removeProject;
            return true;
        case projectDirectoryItem:
            command = ProjectCommand.chooseDirectory;
            return true;
        default:
            return false;
    }
}

private bool commandForButton(string identifier, out ProjectCommand command)
{
    switch (identifier)
    {
        case cloneButtonIdentifier:
            command = ProjectCommand.cloneProject;
            return true;
        case exportButtonIdentifier:
            command = ProjectCommand.exportProject;
            return true;
        case moveButtonIdentifier:
            command = ProjectCommand.moveProject;
            return true;
        case deleteButtonIdentifier:
            command = ProjectCommand.deleteProject;
            return true;
        case removeButtonIdentifier:
            command = ProjectCommand.removeProject;
            return true;
        default:
            return false;
    }
}
