// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.builder.builder;

import bluelava.builder.build_command : DesignerCommand, DesignerCommandRequest, designerCommandArguments;
import bluelava.builder.filesystem_browser;
import bluelava.builder.pages;
import bluelava.builder.projects : ModScriptAccess, ProjectCatalog, ProjectDetails,
    ProjectRecord, ProjectScriptPolicy, ScriptLanguagePolicy, isProjectDirectory, modScriptAccessLabel,
    readProjectDetails, readScriptPolicy, scriptsDisabled, scriptsNeedDevTrust, writeProjectDetails,
    writeScriptPolicy;
import bluelava.builder.script_languages;
import bluelava.modules.input.api : InputActionDefinition, InputActionPhase, InputActionState,
    InputBindingDefinition, InputCapability, InputContextDefinition, InputControlKind,
    InputDeviceClassification, InputDeviceEvent, InputFailure, InputListener, InputStatus;
import bluelava.modules.ui.api;
import bluelava.sulfur.native : sulfur_event_loop;
import std.conv : to;
import std.file : exists, getSize, isFile, readText;
import std.path : baseName, buildPath, extension;
import std.string : indexOf, strip, toLower;

enum designerApplicationName = "Blue Lava Designer";
enum builderWindowTitle = designerApplicationName;

enum projectMenuIdentifier = "builder.menu.project";
enum buildMenuIdentifier = "builder.menu.build";
enum settingsMenuIdentifier = "builder.menu.settings";
enum actionBarIdentifier = "builder.action-bar";
enum projectListIdentifier = "builder.project-list";
enum projectsDirectoryIdentifier = "builder.projects-directory";
enum openProjectIdentifier = "builder.open-project";
enum outputFieldIdentifier = "builder.output";
enum outputBrowseIdentifier = "builder.output.browse";
enum headlessIdentifier = "builder.headless";
enum forceRecookIdentifier = "builder.force-recook";
enum projectNameIdentifier = "builder.project.name";
enum projectTitleIdentifier = "builder.project.title";
enum projectVersionIdentifier = "builder.project.version";
enum projectAuthorIdentifier = "builder.project.author";
enum projectDescriptionIdentifier = "builder.project.description";
enum projectLicenseIdentifier = "builder.project.license";
enum projectPackageIdentifier = "builder.project.package";
enum projectIconIdentifier = "builder.project.icon";
enum projectIconBrowseIdentifier = "builder.project.icon.browse";
enum ulong packageKindGameItem = 1;
enum ulong packageKindExpansionItem = 2;
enum ulong packageKindModItem = 3;
enum statusIdentifier = "builder.status";
enum logIdentifier = "builder.log";

enum exportButtonIdentifier = "builder.project.export";
enum moveButtonIdentifier = "builder.project.move";
enum deleteButtonIdentifier = "builder.project.delete";
enum removeButtonIdentifier = "builder.project.remove";

enum newDialogIdentifier = "builder.dialog.new";
enum newBrowseIdentifier = "builder.dialog.new.browse";
enum addBrowseIdentifier = "builder.dialog.add.browse";
enum importBrowseIdentifier = "builder.dialog.import.browse";
enum exportBrowseIdentifier = "builder.dialog.export.browse";
enum moveBrowseIdentifier = "builder.dialog.move.browse";
enum directoryBrowseIdentifier = "builder.dialog.directory.browse";
enum browseDialogIdentifier = "builder.dialog.browse";
enum browsePathIdentifier = "builder.dialog.browse.path";
enum browseErrorIdentifier = "builder.dialog.browse.error";
enum browseUpIdentifier = "builder.dialog.browse.up";
enum browseBackIdentifier = "builder.dialog.browse.back";
enum browseForwardIdentifier = "builder.dialog.browse.forward";
enum browseNewFolderIdentifier = "builder.dialog.browse.new-folder";
enum browseHiddenIdentifier = "builder.dialog.browse.hidden";
enum browseSidebarIdentifier = "builder.dialog.browse.sidebar";
enum browseNameHeaderIdentifier = "builder.dialog.browse.name";
enum browseTypeHeaderIdentifier = "builder.dialog.browse.type";
enum browseSizeHeaderIdentifier = "builder.dialog.browse.size";
enum browseDateHeaderIdentifier = "builder.dialog.browse.modified";
enum browseListIdentifier = "builder.dialog.browse.list";
enum browseSelectionIdentifier = "builder.dialog.browse.selection";
enum browseFilterIdentifier = "builder.dialog.browse.filter";
enum browseAcceptIdentifier = "builder.dialog.browse.accept";
enum browseCancelIdentifier = "builder.dialog.browse.cancel";
enum ulong browseFilterAllItem = 1;
private enum browserContextIdentifier = "builder.browser";
private enum browserParentAction = "builder.browser.parent";
enum aboutDialogIdentifier = "builder.dialog.about";
enum aboutNameIdentifier = "builder.dialog.about.name";
enum aboutVersionIdentifier = "builder.dialog.about.version";
enum newNameIdentifier = "builder.dialog.new.name";
enum newDirectoryIdentifier = "builder.dialog.new.directory";
enum newLocationIdentifier = "builder.dialog.new.location";
enum newErrorIdentifier = "builder.dialog.new.error";
enum addDialogIdentifier = "builder.dialog.add";
enum addPathIdentifier = "builder.dialog.add.path";
enum addErrorIdentifier = "builder.dialog.add.error";
enum importDialogIdentifier = "builder.dialog.import";
enum importSourceIdentifier = "builder.dialog.import.source";
enum importDirectoryIdentifier = "builder.dialog.import.directory";
enum importErrorIdentifier = "builder.dialog.import.error";
enum exportDialogIdentifier = "builder.dialog.export";
enum exportDestinationIdentifier = "builder.dialog.export.destination";
enum exportErrorIdentifier = "builder.dialog.export.error";
enum moveDialogIdentifier = "builder.dialog.move";
enum moveDestinationIdentifier = "builder.dialog.move.destination";
enum moveErrorIdentifier = "builder.dialog.move.error";
enum deleteDialogIdentifier = "builder.dialog.delete";
enum deleteMessageIdentifier = "builder.dialog.delete.message";
enum deleteErrorIdentifier = "builder.dialog.delete.error";
enum directoryDialogIdentifier = "builder.dialog.directory";
enum directoryPathIdentifier = "builder.dialog.directory.path";
enum directoryErrorIdentifier = "builder.dialog.directory.error";

enum ulong projectNewItem = 1;
enum ulong projectAddItem = 2;
enum ulong projectImportItem = 3;
enum ulong projectExportItem = 4;
enum ulong projectMoveItem = 5;
enum ulong projectRemoveItem = 6;
enum ulong projectDeleteItem = 7;
enum ulong projectDirectoryItem = 8;

enum ulong buildRunItem = 1;
enum ulong buildBuildAndRunItem = 2;
enum ulong buildBuildItem = 3;
enum ulong buildCleanItem = 4;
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
    exportProject,
    moveProject,
    removeProject,
    deleteProject,
    chooseDirectory,
}

/// Starts a command and reports its output and exit status back to the window.
interface BuildRunner
{
    bool isRunning() const;
    bool start(const string[] arguments, out string error);
}

/// The Designer window: a project list, the open project, and the build log.
UiControlDescription builderInterface(string versionText = "")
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
    UiControlDescription buildMenu = {
        kind: UiControlKind.dropdown,
        identifier: buildMenuIdentifier,
        text: "Build",
        dropdownKind: UiDropdownKind.menu,
        dropdownItems: [
            UiDropdownItem(buildRunItem, 0, buildRunItem, "Run"),
            UiDropdownItem(buildBuildAndRunItem, 0, buildBuildAndRunItem, "Build and Run"),
            UiDropdownItem(buildBuildItem, 0, buildBuildItem, "Build"),
            UiDropdownItem(buildCleanItem, 0, buildCleanItem, "Clean"),
        ],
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
        identifier: "builder.action-bar.spacer",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1)),
    };
    UiControlDescription menuBar = {
        kind: UiControlKind.row,
        identifier: actionBarIdentifier,
        padding: 2,
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [projectMenu, buildMenu, menuSpacer, settingsMenu],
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

    UiControlDescription actions = {
        kind: UiControlKind.row,
        identifier: "builder.project-actions",
        gap: 8,
        wrap: true,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            actionButton(exportButtonIdentifier, "Export", "Export the selected project", false),
            actionButton(moveButtonIdentifier, "Move", "Move the selected project", false),
            actionButton(removeButtonIdentifier, "Remove from list",
                "Remove the selected project from the list without deleting its files", false),
            actionButton(deleteButtonIdentifier, "Delete", "Delete the selected project's files", false),
        ],
    };

    UiPlacement sidePlacement;
    sidePlacement.width = UiSize(UiSizeMode.fixed, 340);
    sidePlacement.height = UiSize(UiSizeMode.fill, 1);
    UiControlDescription projects = {
        kind: UiControlKind.column,
        identifier: "builder.projects",
        padding: 12,
        gap: 8,
        placement: sidePlacement,
        children: [
            wrappedLabel(projectsDirectoryIdentifier, "Projects directory: not set"),
            list,
            wrappedLabel("builder.project-hint", "Click a project to select it. Double-click to open it."),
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
        identifier: "builder.build-options",
        gap: 24,
        wrap: true,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            checkbox(headlessIdentifier, "Headless Player"),
            checkbox(forceRecookIdentifier, "Clean Before Build"),
        ],
    };

    UiControlDescription shortFields = {
        kind: UiControlKind.row,
        identifier: "builder.project.fields",
        gap: 16,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            fieldColumn("builder.project.fields.left", [
                inlineField(projectNameIdentifier, "Project Name", "Internal project name"),
                inlineField(projectVersionIdentifier, "Version", "1.0.0"),
                packageKindField(),
            ]),
            fieldColumn("builder.project.fields.right", [
                inlineField(projectTitleIdentifier, "Display Name", "Title shown in the project list"),
                inlineField(projectAuthorIdentifier, "Author", "Author"),
                inlineField(projectIconIdentifier, "Icon", "Icon resource", projectIconBrowseIdentifier),
            ]),
        ],
    };

    UiControlDescription details = {
        kind: UiControlKind.column,
        identifier: "builder.project-details",
        gap: 8,
        overflow: UiOverflow.scroll,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1)),
        children: [
            wrappedLabel(openProjectIdentifier, noOpenProject),
            shortFields,
            inlineTextArea(projectDescriptionIdentifier, "Description", "What this project is"),
            inlineTextArea(projectLicenseIdentifier, "License", "SPDX license expression"),
            wrappedLabel("builder.build-options.heading", "Build Options"),
            buildOptions,
            pathRow("builder.output-row", "Bundle Folder", outputFieldIdentifier, null,
                "Leave empty to use the project's bundle folder", outputBrowseIdentifier),
        ],
    };

    UiControlDescription form = {
        kind: UiControlKind.column,
        identifier: "builder.form",
        padding: 16,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1)),
        children: [
            details,
            wrappedLabel(statusIdentifier, idleStatus),
            log,
        ],
    };

    UiControlDescription body = {
        kind: UiControlKind.row,
        identifier: "builder.body",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1)),
        children: [projects, form],
    };

    UiControlDescription root = {
        kind: UiControlKind.column,
        identifier: "builder.root",
        placement: UiPlacement(UiSize(UiSizeMode.percent, 100), UiSize(UiSizeMode.percent, 100)),
        children: [
            menuBar,
            builderWorkspace(body),
            dialogShell(newDialogIdentifier, "New project", "Create", UiModalTone.information, [
                wrappedLabel("builder.dialog.new.name-label", "Display name"),
                dialogField(newNameIdentifier, "Name shown in the project list"),
                wrappedLabel("builder.dialog.new.directory-label", "Folder name"),
                dialogField(newDirectoryIdentifier, "Defaults to a name based on the display name"),
                wrappedLabel("builder.dialog.new.location-label", "Location"),
                dialogField(newLocationIdentifier, "Defaults to the projects directory"),
                browseButton(newBrowseIdentifier),
                wrappedLabel(newErrorIdentifier, ""),
            ]),
            dialogShell(addDialogIdentifier, "Add project", "Add", UiModalTone.information, [
                wrappedLabel("builder.dialog.add.path-label", "Project folder"),
                dialogField(addPathIdentifier, "Existing project folder to add in place"),
                browseButton(addBrowseIdentifier),
                wrappedLabel(addErrorIdentifier, ""),
            ]),
            dialogShell(importDialogIdentifier, "Import project", "Import", UiModalTone.information, [
                wrappedLabel("builder.dialog.import.source-label", "Project folder"),
                dialogField(importSourceIdentifier, "Project folder to copy"),
                browseButton(importBrowseIdentifier),
                wrappedLabel("builder.dialog.import.directory-label", "Folder name"),
                dialogField(importDirectoryIdentifier, "Defaults to the source folder name"),
                wrappedLabel(importErrorIdentifier, ""),
            ]),
            dialogShell(exportDialogIdentifier, "Export project", "Export", UiModalTone.information, [
                wrappedLabel("builder.dialog.export.destination-label", "Destination"),
                dialogField(exportDestinationIdentifier, "New folder for the exported project"),
                browseButton(exportBrowseIdentifier),
                wrappedLabel(exportErrorIdentifier, ""),
            ]),
            dialogShell(moveDialogIdentifier, "Move project", "Move", UiModalTone.information, [
                wrappedLabel("builder.dialog.move.destination-label", "New location"),
                dialogField(moveDestinationIdentifier, "New folder path for the project"),
                browseButton(moveBrowseIdentifier),
                wrappedLabel(moveErrorIdentifier, ""),
            ]),
            dialogShell(deleteDialogIdentifier, "Delete project", "Delete", UiModalTone.confirmation, [
                wrappedLabel(deleteMessageIdentifier, ""),
                wrappedLabel(deleteErrorIdentifier, ""),
            ]),
            dialogShell(directoryDialogIdentifier, "Projects directory", "Save", UiModalTone.information, [
                wrappedLabel("builder.dialog.directory.hint",
                    "Projects in this folder are listed automatically. Leave the path empty to use the SDK projects directory."),
                wrappedLabel("builder.dialog.directory.path-label", "Folder"),
                dialogField(directoryPathIdentifier, "Folder that holds projects"),
                browseButton(directoryBrowseIdentifier),
                wrappedLabel(directoryErrorIdentifier, ""),
            ]),
            browseDialog(),
            aboutDialog(versionText),
        ],
    };
    return root;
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

/// Project menu order. Export, Move, Remove from list, and Delete need a selected project.
UiDropdownItem[] projectMenuItems(bool hasSelection)
{
    return [
        menuItem(projectNewItem, "New", true),
        menuItem(projectAddItem, "Add", true),
        menuItem(projectImportItem, "Import", true),
        menuItem(projectExportItem, "Export", hasSelection),
        menuItem(projectMoveItem, "Move", hasSelection),
        menuItem(projectRemoveItem, "Remove from list", hasSelection),
        menuItem(projectDeleteItem, "Delete", hasSelection),
        menuItem(projectDirectoryItem, "Projects directory", true),
    ];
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

private UiControlDescription browseTool(string identifier, string text)
{
    UiControlDescription control = {
        kind: UiControlKind.button,
        identifier: identifier,
        text: text,
    };
    return control;
}

private UiControlDescription browseDialog()
{
    UiPlacement fillWidth = UiPlacement(UiSize(UiSizeMode.fill, 1));
    UiPlacement fillBoth = UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1));
    UiControlDescription path = {
        kind: UiControlKind.textField,
        identifier: browsePathIdentifier,
        placement: fillWidth,
        accessibilityName: "Current directory",
    };
    path.textField.placeholder = "Directory path";
    UiControlDescription hidden = {
        kind: UiControlKind.checkbox,
        identifier: browseHiddenIdentifier,
        text: "Show hidden files",
    };
    UiControlDescription header = {
        kind: UiControlKind.row,
        identifier: "builder.dialog.browse.header",
        gap: 8,
        placement: fillWidth,
        children: [
            browseTool(browseUpIdentifier, "Up"),
            browseTool(browseBackIdentifier, "Back"),
            browseTool(browseForwardIdentifier, "Forward"),
            path,
            browseTool(browseNewFolderIdentifier, "New Folder"),
            hidden,
        ],
    };
    UiControlDescription sidebar = {
        kind: UiControlKind.collection,
        identifier: browseSidebarIdentifier,
        accessibilityName: "Quick access",
        minWidth: 160,
        minHeight: 240,
    };
    sidebar.placement.width = UiSize(UiSizeMode.fixed, 180);
    sidebar.placement.height = UiSize(UiSizeMode.fill, 1);
    sidebar.collection.allowEmpty = true;
    sidebar.collection.emptyText = "No locations";
    sidebar.collection.activation = UiCollectionActivation.singleClick;
    UiControlDescription files = {
        kind: UiControlKind.collection,
        identifier: browseListIdentifier,
        placement: fillBoth,
        accessibilityName: "Directory contents",
        minHeight: 240,
    };
    files.collection.allowEmpty = true;
    files.collection.emptyText = "This folder is empty.";
    files.collection.activation = UiCollectionActivation.doubleClick;
    UiControlDescription columns = {
        kind: UiControlKind.row,
        identifier: "builder.dialog.browse.columns",
        gap: 8,
        placement: fillWidth,
        children: [
            browseTool(browseNameHeaderIdentifier, "Name"),
            browseTool(browseTypeHeaderIdentifier, "Type"),
            browseTool(browseSizeHeaderIdentifier, "Size"),
            browseTool(browseDateHeaderIdentifier, "Modified"),
        ],
    };
    UiControlDescription listColumn = {
        kind: UiControlKind.column,
        identifier: "builder.dialog.browse.files",
        gap: 6,
        placement: fillBoth,
        children: [columns, files],
    };
    UiControlDescription browser = {
        kind: UiControlKind.row,
        identifier: "builder.dialog.browse.body",
        gap: 8,
        placement: fillBoth,
        children: [sidebar, listColumn],
    };
    UiDropdownItem allFiles;
    allFiles.id = browseFilterAllItem;
    allFiles.value = browseFilterAllItem;
    allFiles.label = "All Files (*.*)";
    UiControlDescription filter = {
        kind: UiControlKind.dropdown,
        identifier: browseFilterIdentifier,
        dropdownKind: UiDropdownKind.select,
        dropdownItems: [allFiles],
        selectedItemId: browseFilterAllItem,
        accessibilityName: "File filter",
    };
    UiControlDescription selection = {
        kind: UiControlKind.textField,
        identifier: browseSelectionIdentifier,
        placement: fillWidth,
        accessibilityName: "Selected path",
    };
    selection.textField.placeholder = "Selected path";
    UiControlDescription accept = browseTool(browseAcceptIdentifier, "Select Folder");
    accept.enabled = false;
    UiControlDescription footer = {
        kind: UiControlKind.row,
        identifier: "builder.dialog.browse.footer",
        gap: 8,
        placement: fillWidth,
        children: [selection, filter, accept, browseTool(browseCancelIdentifier, "Cancel")],
    };
    UiControlDescription dialog = {
        kind: UiControlKind.modal,
        identifier: browseDialogIdentifier,
        minWidth: 760,
        minHeight: 520,
    };
    dialog.placement.absolute = true;
    dialog.modal.variant = UiModalVariant.dialog;
    dialog.modal.tone = UiModalTone.information;
    dialog.modal.title = "Browse";
    dialog.modal.blocking = true;
    dialog.modal.dimBackground = true;
    dialog.modal.acquireFocus = true;
    dialog.modal.contentSized = true;
    dialog.modalBody = [
        header,
        wrappedLabel(browseErrorIdentifier, ""),
        browser,
        footer,
    ];
    return dialog;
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
final class BuilderController : UiEventListener, InputListener
{
    private UiCapability ui;
    private BuildRunner runner;
    private string cliExecutable;
    private ProjectCatalog projects;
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
    private ulong nextScriptId = 100_000;
    private ProjectScriptPolicy scriptPolicy;
    private bool applyingFields;
    private bool projectViewReady;
    private string projectViewPath;
    private DesignerCommand activeCommand;
    private bool runAfterBuild;
    private string packageKindValue = "game";
    private string languageSample;
    private UiSelectionGroupHandle moduleGroup;
    private bool browseOpen;
    private string browseTarget;
    private BrowseMode browseMode;
    private string browseActionLabel;
    private ulong browseFilterId = browseFilterAllItem;
    private string[ulong] browseFilterExtensions;
    private string browseDirectory;
    private BrowseHistory browseHistoryStack;
    private bool browseHidden;
    private BrowseSortColumn browseSort = BrowseSortColumn.name;
    private bool browseSortAscending = true;
    private BrowseEntry[] browseEntries;
    private BrowseRow[ulong] browseRows;
    private ulong[] browseFileIds;
    private ulong[] browseShortcutIds;
    private ulong nextBrowseId = 700_000;
    private string browseProgrammedSelection;
    private string browsePendingSelection;
    private bool browseOverwriteArmed;
    private string browseArmedPath;
    private ulong browseGeneration;
    private DirectoryReadSession browseReads;
    private InputCapability browseInput;
    private bool browseKeysReady;

    this(UiCapability ui, BuildRunner runner, string cliExecutable, ProjectCatalog projects)
    {
        this.ui = ui;
        this.runner = runner;
        this.cliExecutable = cliExecutable;
        this.projects = projects;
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
        setChecked(naturalScrollingIdentifier, projects.naturalScrolling());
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
        if (event.kind == UiEventKind.modalClosed && event.controlIdentifier == browseDialogIdentifier)
        {
            dismissBrowser(false, null);
            return;
        }
        if (event.kind == UiEventKind.textChanged && event.controlIdentifier == browseSelectionIdentifier)
        {
            noteBrowseSelectionEdit(event.text);
            return;
        }
        if (event.kind == UiEventKind.checkboxChanged && event.controlIdentifier == browseHiddenIdentifier)
        {
            setBrowseHidden(event.value != 0);
            return;
        }
        if (event.kind == UiEventKind.dropdownSelectionChanged &&
            event.controlIdentifier == browseFilterIdentifier)
        {
            setBrowseFilter(event.itemId);
            return;
        }
        if (event.kind == UiEventKind.collectionSelectionChanged &&
            event.controlIdentifier == browseListIdentifier)
        {
            selectBrowseRow(event.itemId);
            return;
        }
        if (event.kind == UiEventKind.collectionActivated && event.controlIdentifier == browseListIdentifier)
        {
            activateBrowseRow(event.itemId);
            return;
        }
        if (event.kind == UiEventKind.collectionActivated &&
            event.controlIdentifier == browseSidebarIdentifier)
        {
            activateBrowseShortcut(event.itemId);
            return;
        }
        if (event.kind == UiEventKind.dropdownAction && event.controlIdentifier == buildMenuIdentifier)
        {
            if (event.itemId == buildRunItem)
            {
                startDesignerCommand(DesignerCommand.run);
            }
            else if (event.itemId == buildBuildAndRunItem)
            {
                startDesignerCommand(DesignerCommand.build, true);
            }
            else if (event.itemId == buildBuildItem)
            {
                startDesignerCommand(DesignerCommand.build);
            }
            else if (event.itemId == buildCleanItem)
            {
                startDesignerCommand(DesignerCommand.clean);
            }
            return;
        }
        if (event.kind == UiEventKind.checkboxChanged &&
            event.controlIdentifier == naturalScrollingIdentifier)
        {
            bool enabled = event.value == 1;
            projects.setNaturalScrolling(enabled);
            cast(void) ui.setNaturalScrolling(enabled);
            return;
        }
        if (!applyingFields && (event.kind == UiEventKind.focusLost || event.kind == UiEventKind.activated) &&
            isProjectDetailField(event.controlIdentifier))
        {
            saveProjectDetails();
            return;
        }
        if (!applyingFields && event.kind == UiEventKind.checkboxChanged &&
            applyScriptToggle(event.controlIdentifier, event.value == 1))
        {
            storeScriptPolicy();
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
        if (event.kind == UiEventKind.dropdownSelectionChanged &&
            event.controlIdentifier == scriptLanguageIdentifier)
        {
            showLanguage(event.itemId);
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
            openListedScript(event.itemId);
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

    void startDesignerCommand(DesignerCommand command, bool thenRun = false)
    {
        if (runner.isRunning())
        {
            return;
        }
        string projectPath = projects.openProjectPath();
        if (projectPath.length == 0)
        {
            showStatus("Open a project first.");
            return;
        }
        if (!isProjectDirectory(projectPath))
        {
            showStatus("The open project is missing: " ~ projectPath);
            return;
        }
        runAfterBuild = thenRun && command == DesignerCommand.build;
        activeCommand = command;
        string error;
        if (!launchCommand(command, false, error))
        {
            runAfterBuild = false;
            showStatus(commandName(command) ~ " not started: " ~ error);
        }
    }

    void appendOutput(const(char)[] text)
    {
        log ~= text;
        UiControlHandle logField = ui.findControl(logIdentifier);
        cast(void) ui.setText(logField, log);
        cast(void) ui.setTextSelection(logField, log.length, log.length);
    }

    void buildFinished(int status)
    {
        if (status == 0 && runAfterBuild)
        {
            runAfterBuild = false;
            string error;
            if (launchCommand(DesignerCommand.run, true, error))
            {
                return;
            }
            cast(void) ui.setEnabled(ui.findControl(buildMenuIdentifier), true);
            showStatus("Run not started: " ~ error);
            return;
        }
        runAfterBuild = false;
        cast(void) ui.setEnabled(ui.findControl(buildMenuIdentifier), true);
        string name = commandName(activeCommand);
        if (status == 0)
        {
            if (activeCommand == DesignerCommand.build)
            {
                showStatus("Bundle built.");
            }
            else if (activeCommand == DesignerCommand.clean)
            {
                showStatus("Clean finished.");
            }
            else
            {
                showStatus("Run finished.");
            }
        }
        else if (status < 0)
        {
            showStatus(name ~ " stopped by signal " ~ (-status).to!string ~ ".");
        }
        else
        {
            showStatus(name ~ " failed with exit status " ~ status.to!string ~ ".");
        }
    }

    private bool launchCommand(DesignerCommand command, bool continueLog, out string error)
    {
        string projectPath = projects.openProjectPath();
        DesignerCommandRequest request;
        request.command = command;
        request.projectPath = projectPath;
        request.outputPath = fieldText(outputFieldIdentifier);
        request.headless = isChecked(headlessIdentifier);
        request.forceRecook = isChecked(forceRecookIdentifier);
        request.devTrust = scriptsNeedDevTrust(scriptPolicy);
        request.noScripts = scriptsDisabled(scriptPolicy);
        request.allowMods = scriptPolicy.allowedMods;
        request.denyMods = scriptPolicy.deniedMods;
        string[] arguments;
        if (!designerCommandArguments(cliExecutable, request, arguments, error) ||
            !runner.start(arguments, error))
        {
            return false;
        }
        activeCommand = command;
        string line = "$ bluelavacli " ~ commandVerb(command) ~ " " ~ projectPath ~ "\n";
        if (continueLog && log.length != 0)
        {
            log ~= "\n" ~ line;
        }
        else
        {
            log = line;
        }
        cast(void) ui.setText(ui.findControl(logIdentifier), log);
        cast(void) ui.setEnabled(ui.findControl(buildMenuIdentifier), false);
        showStatus(commandProgress(command) ~ " " ~ projectName(projectPath) ~ "...");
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
        updateProjectActions();
        return error;
    }

    private void showOpenProject()
    {
        string path = projects.openProjectPath();
        string text = noOpenProject;
        string interfaceText = "Open a project to edit its interface.";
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
            interfaceText = "Interface definitions: " ~ buildPath(path, "project", "game", "ui");
        }
        setField(openProjectIdentifier, text);
        setField(designerUiRootIdentifier, interfaceText);
        if (!projectViewReady || projectViewPath != path)
        {
            projectViewReady = true;
            projectViewPath = path is null ? "" : path;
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
                beginAdd();
                return;
            case ProjectCommand.importProject:
                beginImport();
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
            case browseDialogIdentifier:
                confirmBrowse();
                return;
            case newDialogIdentifier:
                confirmCreate();
                return;
            case addDialogIdentifier:
                confirmAdd();
                return;
            case importDialogIdentifier:
                confirmImport();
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
            default:
                return;
        }
    }

    private void openPath(string path)
    {
        string error;
        if (!projects.open(path, error))
        {
            showStatus(error);
            return;
        }
        cast(void) refresh();
        showStatus(withWarning("Opened " ~ nameOf(path) ~ "."));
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
        cast(void) refresh();
        showStatus(withWarning("Created " ~ baseName(created) ~ "."));
    }

    private void beginAdd()
    {
        setField(addPathIdentifier, "");
        setField(addErrorIdentifier, "");
        openDialog(addDialogIdentifier);
    }

    private void confirmAdd()
    {
        string error;
        string path = fieldText(addPathIdentifier);
        if (!projects.addProject(path, error))
        {
            failDialog(addErrorIdentifier, error);
            return;
        }
        closeDialog(addDialogIdentifier);
        cast(void) refresh();
        showStatus(withWarning("Added " ~ baseName(path) ~ "."));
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
        foreach (identifier; [exportButtonIdentifier, moveButtonIdentifier, removeButtonIdentifier,
            deleteButtonIdentifier])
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
        enum toolPrefix = "builder.designer.tool.";
        if (identifier.length > toolPrefix.length && identifier[0 .. toolPrefix.length] == toolPrefix)
        {
            setField(designerSelectionIdentifier,
                "Selected " ~ identifier[toolPrefix.length .. $] ~
                ". Placement on the canvas is not wired yet.");
            return true;
        }
        if (identifier == scriptModAllowIdentifier)
        {
            changeNamedEntry(fieldText(scriptModIdIdentifier), true, true);
            return true;
        }
        if (identifier == scriptModDenyIdentifier)
        {
            changeNamedEntry(fieldText(scriptModIdIdentifier), false, true);
            return true;
        }
        if (identifier == scriptModClearIdentifier)
        {
            scriptPolicy.allowedMods = null;
            scriptPolicy.deniedMods = null;
            storeScriptPolicy();
            return true;
        }
        if (identifier == scriptEmbeddedAllowIdentifier)
        {
            changeNamedEntry(fieldText(scriptEmbeddedOriginIdentifier), true, false);
            return true;
        }
        if (identifier == scriptEmbeddedDenyIdentifier)
        {
            changeNamedEntry(fieldText(scriptEmbeddedOriginIdentifier), false, false);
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
                    moduleSceneIdentifier, moduleScriptIdentifier])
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
        if (identifier == moduleSceneIdentifier)
        {
            showPage(scenePageIdentifier);
            return true;
        }
        if (identifier == moduleScriptIdentifier)
        {
            showPage(scriptPageIdentifier);
            return true;
        }
        return false;
    }

    private void showPage(string page)
    {
        foreach (identifier; [projectsPageIdentifier, designerPageIdentifier, scenePageIdentifier,
            scriptPageIdentifier, settingsPageIdentifier])
        {
            cast(void) ui.setVisible(ui.findControl(identifier), identifier == page);
        }
    }

    private struct BrowseRow
    {
        string name;
        string path;
        bool directory;
    }

    /// Opens the filesystem browser on `targetField`. Confirm writes one absolute path back.
    void openBrowser(string targetField, BrowseMode mode, string actionLabel, const(string)[] extensions)
    {
        browseTarget = targetField;
        browseMode = mode;
        browseActionLabel = actionLabel.length != 0 ? actionLabel : defaultBrowseLabel(mode);
        browseFilterExtensions = null;
        browseFilterExtensions[browseFilterAllItem] = null;
        UiDropdownItem[] filters;
        UiDropdownItem allFiles;
        allFiles.id = browseFilterAllItem;
        allFiles.value = browseFilterAllItem;
        allFiles.label = "All Files (*.*)";
        filters ~= allFiles;
        ulong nextFilter = browseFilterAllItem + 1;
        foreach (extensionText; extensions)
        {
            string normalized = normalizedExtension(extensionText);
            if (normalized.length == 0)
            {
                continue;
            }
            browseFilterExtensions[nextFilter] = normalized;
            UiDropdownItem item;
            item.id = nextFilter;
            item.value = nextFilter;
            item.label = "*" ~ normalized;
            filters ~= item;
            ++nextFilter;
        }
        browseFilterId = browseFilterAllItem;
        browseHidden = false;
        browseSort = BrowseSortColumn.name;
        browseSortAscending = true;
        browseHistoryStack.reset();
        browseEntries = null;
        browseOverwriteArmed = false;
        browseArmedPath = null;
        browsePendingSelection = null;
        browseDirectory = null;
        clearBrowseRows();
        cast(void) ui.setDropdownItems(ui.findControl(browseFilterIdentifier), filters);
        cast(void) ui.selectDropdownItem(ui.findControl(browseFilterIdentifier), browseFilterAllItem);
        cast(void) ui.setValue(ui.findControl(browseHiddenIdentifier), 0);
        cast(void) ui.setText(ui.findControl(browseAcceptIdentifier), browseActionLabel);
        cast(void) ui.setVisible(ui.findControl(browseFilterIdentifier), mode != BrowseMode.selectDirectory);
        cast(void) ui.setVisible(ui.findControl(browseNewFolderIdentifier), mode != BrowseMode.selectFile);
        setBrowseError("");
        fillBrowseShortcuts();
        browseOpen = true;
        setBrowserKeysActive(true);
        openDialog(browseDialogIdentifier);
        navigateBrowser(browseStartDirectory(fieldText(targetField), projects.projectsDirectory()),
            BrowseNavigation.visit);
    }

    void watchDirectories(sulfur_event_loop* loop)
    {
        if (browseReads !is null)
        {
            browseReads.stop();
        }
        browseReads = new DirectoryReadSession(loop, &applyBrowseRead);
    }

    void stopDirectoryWatch()
    {
        if (browseReads !is null)
        {
            browseReads.stop();
            browseReads = null;
        }
    }

    void attachBrowserKeys(InputCapability input)
    {
        if (input is null)
        {
            return;
        }
        browseInput = input;
        InputFailure failure;
        InputContextDefinition context;
        context.identifier = browserContextIdentifier;
        context.displayName = "Filesystem browser";
        context.priority = 200;
        InputStatus status = input.registerContext(context, failure);
        if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
        {
            return;
        }
        InputActionDefinition action;
        action.identifier = browserParentAction;
        action.displayName = "Parent folder";
        action.contextIdentifier = browserContextIdentifier;
        action.consumeInput = true;
        action.allowDuringTextInput = false;
        status = input.registerAction(action, failure);
        if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
        {
            return;
        }
        InputBindingDefinition binding;
        binding.identifier = "builder.browser.parent.backspace";
        binding.action = browserParentAction;
        binding.context = browserContextIdentifier;
        binding.primary.deviceClass = InputDeviceClassification.keyboard;
        binding.primary.controlKind = InputControlKind.key;
        binding.primary.control = "key.backspace";
        status = input.registerBinding(binding, failure);
        if (status != InputStatus.success && status != InputStatus.duplicateIdentifier)
        {
            return;
        }
        browseKeysReady = true;
        input.addListener(this);
    }

    void detachBrowserKeys()
    {
        if (browseInput !is null && browseKeysReady)
        {
            setBrowserKeysActive(false);
            browseInput.removeListener(this);
        }
        browseKeysReady = false;
        browseInput = null;
    }

    void onInputAction(const InputActionState state)
    {
        if (!browseKeysReady || !browseOpen || state.action != browserParentAction ||
            state.phase != InputActionPhase.pressed)
        {
            return;
        }
        browseUp();
    }

    void onInputDevice(const InputDeviceEvent)
    {
    }

    private bool handleBrowserAction(string identifier)
    {
        if (identifier == newBrowseIdentifier)
        {
            openBrowser(newLocationIdentifier, BrowseMode.selectDirectory, "Select Folder", null);
            return true;
        }
        if (identifier == addBrowseIdentifier)
        {
            openBrowser(addPathIdentifier, BrowseMode.selectDirectory, "Select Folder", null);
            return true;
        }
        if (identifier == importBrowseIdentifier)
        {
            openBrowser(importSourceIdentifier, BrowseMode.selectDirectory, "Import", null);
            return true;
        }
        if (identifier == exportBrowseIdentifier)
        {
            openBrowser(exportDestinationIdentifier, BrowseMode.selectDirectory, "Select Folder", null);
            return true;
        }
        if (identifier == moveBrowseIdentifier)
        {
            openBrowser(moveDestinationIdentifier, BrowseMode.selectDirectory, "Select Folder", null);
            return true;
        }
        if (identifier == directoryBrowseIdentifier)
        {
            openBrowser(directoryPathIdentifier, BrowseMode.selectDirectory, "Select Folder", null);
            return true;
        }
        if (identifier == outputBrowseIdentifier)
        {
            openBrowser(outputFieldIdentifier, BrowseMode.selectDirectory, "Select Folder", null);
            return true;
        }
        if (identifier == projectIconBrowseIdentifier)
        {
            openBrowser(projectIconIdentifier, BrowseMode.selectFile, "Select Icon",
                [".png", ".svg", ".jpg", ".jpeg", ".webp"]);
            return true;
        }
        if (!browseOpen)
        {
            return false;
        }
        if (identifier == browseUpIdentifier)
        {
            browseUp();
            return true;
        }
        if (identifier == browseBackIdentifier)
        {
            moveBrowseHistory(false);
            return true;
        }
        if (identifier == browseForwardIdentifier)
        {
            moveBrowseHistory(true);
            return true;
        }
        if (identifier == browseNewFolderIdentifier)
        {
            createBrowseFolder();
            return true;
        }
        if (identifier == browseAcceptIdentifier || identifier == browseSelectionIdentifier)
        {
            confirmBrowse();
            return true;
        }
        if (identifier == browseCancelIdentifier)
        {
            dismissBrowser(false, null);
            return true;
        }
        if (identifier == browsePathIdentifier)
        {
            navigateBrowser(fieldText(browsePathIdentifier), BrowseNavigation.visit);
            return true;
        }
        if (identifier == browseNameHeaderIdentifier)
        {
            toggleBrowseSort(BrowseSortColumn.name);
            return true;
        }
        if (identifier == browseTypeHeaderIdentifier)
        {
            toggleBrowseSort(BrowseSortColumn.type);
            return true;
        }
        if (identifier == browseSizeHeaderIdentifier)
        {
            toggleBrowseSort(BrowseSortColumn.size);
            return true;
        }
        if (identifier == browseDateHeaderIdentifier)
        {
            toggleBrowseSort(BrowseSortColumn.modified);
            return true;
        }
        return false;
    }

    private void navigateBrowser(string path, BrowseNavigation navigation)
    {
        if (!browseOpen)
        {
            return;
        }
        string requested = path.strip;
        if (requested.length == 0)
        {
            return;
        }
        ++browseGeneration;
        BrowseRead read;
        read.generation = browseGeneration;
        read.requested = requested;
        read.from = browseDirectory;
        read.navigation = navigation;
        read.showHidden = browseHidden;
        if (browseReads is null)
        {
            read.snapshot = readDirectoryListing(read.requested, read.showHidden);
            applyBrowseRead(read);
            return;
        }
        browseReads.request(read);
    }

    private void applyBrowseRead(BrowseRead read)
    {
        if (!browseOpen || read.generation != browseGeneration)
        {
            return;
        }
        if (read.snapshot.error.length != 0)
        {
            setBrowseError(read.snapshot.error);
            setBrowseText(browsePathIdentifier, browseDirectory.length != 0 ? browseDirectory : read.requested);
            updateBrowseChrome();
            return;
        }
        final switch (read.navigation)
        {
            case BrowseNavigation.visit:
                browseHistoryStack.record(read.from, read.snapshot.directory);
                browsePendingSelection = null;
                break;
            case BrowseNavigation.back:
                cast(void) browseHistoryStack.retreat(read.from);
                browsePendingSelection = null;
                break;
            case BrowseNavigation.forward:
                cast(void) browseHistoryStack.advance(read.from);
                browsePendingSelection = null;
                break;
            case BrowseNavigation.refresh:
                break;
        }
        browseDirectory = read.snapshot.directory;
        browseEntries = read.snapshot.entries;
        browseOverwriteArmed = false;
        setBrowseError("");
        setBrowseText(browsePathIdentifier, browseDirectory);
        showBrowseEntries(read.navigation != BrowseNavigation.refresh);
        updateBrowseChrome();
    }

    private void showBrowseEntries(bool resetSelection)
    {
        clearBrowseFiles();
        string[] filters = activeBrowseExtensions();
        BrowseEntry[] visible;
        foreach (BrowseEntry entry; browseEntries)
        {
            if (entry.directory || matchesBrowseFilter(entry.name, filters))
            {
                visible ~= entry;
            }
        }
        foreach (BrowseEntry entry; sortBrowseEntries(visible, browseSort, browseSortAscending))
        {
            ulong id = nextBrowseId++;
            browseRows[id] = BrowseRow(entry.name, entry.path, entry.directory);
            browseFileIds ~= id;
            UiCollectionItem item;
            item.id = id;
            item.text = browseRowText(entry);
            item.icon = entry.directory ? browseFolderIcon : browseFileIcon;
            cast(void) ui.insertCollectionItem(ui.findControl(browseListIdentifier), item);
        }
        if (browsePendingSelection.length != 0)
        {
            foreach (id; browseFileIds)
            {
                if (browseRows[id].path != browsePendingSelection)
                {
                    continue;
                }
                string text = browseMode == BrowseMode.selectDirectory || browseRows[id].directory
                    ? browseRows[id].path : browseRows[id].name;
                setBrowseText(browseSelectionIdentifier, text);
                cast(void) ui.selectCollectionItem(ui.findControl(browseListIdentifier), id, true);
                browsePendingSelection = null;
                return;
            }
            browsePendingSelection = null;
        }
        if (resetSelection)
        {
            string selection = browseMode == BrowseMode.selectDirectory ? browseDirectory : "";
            setBrowseText(browseSelectionIdentifier, selection);
        }
    }

    private void updateBrowseChrome()
    {
        cast(void) ui.setEnabled(ui.findControl(browseUpIdentifier),
            browseDirectory.length != 0 && !isFilesystemRoot(browseDirectory));
        cast(void) ui.setEnabled(ui.findControl(browseBackIdentifier), browseHistoryStack.canBack());
        cast(void) ui.setEnabled(ui.findControl(browseForwardIdentifier), browseHistoryStack.canForward());
        cast(void) ui.setEnabled(ui.findControl(browseAcceptIdentifier), currentBrowseChoice().valid);
        cast(void) ui.setText(ui.findControl(browseNameHeaderIdentifier),
            sortHeader("Name", BrowseSortColumn.name));
        cast(void) ui.setText(ui.findControl(browseTypeHeaderIdentifier),
            sortHeader("Type", BrowseSortColumn.type));
        cast(void) ui.setText(ui.findControl(browseSizeHeaderIdentifier),
            sortHeader("Size", BrowseSortColumn.size));
        cast(void) ui.setText(ui.findControl(browseDateHeaderIdentifier),
            sortHeader("Modified", BrowseSortColumn.modified));
    }

    private string sortHeader(string label, BrowseSortColumn column)
    {
        if (browseSort != column)
        {
            return label;
        }
        return label ~ (browseSortAscending ? " ↑" : " ↓");
    }

    private BrowseChoice currentBrowseChoice()
    {
        return chooseBrowseTarget(browseMode, browseDirectory, fieldText(browseSelectionIdentifier),
            activeBrowseExtensions());
    }

    private string[] activeBrowseExtensions()
    {
        if (browseMode == BrowseMode.selectDirectory)
        {
            return null;
        }
        string* ext = browseFilterId in browseFilterExtensions;
        if (ext is null || (*ext).length == 0)
        {
            return null;
        }
        return [*ext];
    }

    private void selectBrowseRow(ulong itemId)
    {
        BrowseRow* row = itemId in browseRows;
        if (row is null)
        {
            return;
        }
        browseOverwriteArmed = false;
        string text = browseMode == BrowseMode.selectDirectory || row.directory ? row.path : row.name;
        setBrowseText(browseSelectionIdentifier, text);
        updateBrowseChrome();
    }

    private void activateBrowseRow(ulong itemId)
    {
        BrowseRow* row = itemId in browseRows;
        if (row is null)
        {
            return;
        }
        if (row.directory)
        {
            navigateBrowser(row.path, BrowseNavigation.visit);
            return;
        }
        selectBrowseRow(itemId);
        if (browseMode == BrowseMode.selectFile)
        {
            confirmBrowse();
        }
    }

    private void activateBrowseShortcut(ulong itemId)
    {
        BrowseRow* row = itemId in browseRows;
        if (row is null)
        {
            return;
        }
        navigateBrowser(row.path, BrowseNavigation.visit);
    }

    private void browseUp()
    {
        string parent = parentDirectory(browseDirectory);
        if (parent.length == 0)
        {
            return;
        }
        navigateBrowser(parent, BrowseNavigation.visit);
    }

    private void moveBrowseHistory(bool forward)
    {
        string destination = forward ? browseHistoryStack.next() : browseHistoryStack.previous();
        if (destination.length == 0)
        {
            updateBrowseChrome();
            return;
        }
        navigateBrowser(destination, forward ? BrowseNavigation.forward : BrowseNavigation.back);
    }

    private void createBrowseFolder()
    {
        if (browseMode == BrowseMode.selectFile || browseDirectory.length == 0)
        {
            return;
        }
        string error;
        string created = createChildDirectory(browseDirectory, error);
        if (created.length == 0)
        {
            setBrowseError(error.length != 0 ? error : "The folder could not be created.");
            return;
        }
        browsePendingSelection = created;
        navigateBrowser(browseDirectory, BrowseNavigation.refresh);
    }

    private void toggleBrowseSort(BrowseSortColumn column)
    {
        if (browseSort == column)
        {
            browseSortAscending = !browseSortAscending;
        }
        else
        {
            browseSort = column;
            browseSortAscending = true;
        }
        showBrowseEntries(false);
        updateBrowseChrome();
    }

    private void setBrowseHidden(bool show)
    {
        browseHidden = show;
        if (browseDirectory.length != 0)
        {
            navigateBrowser(browseDirectory, BrowseNavigation.refresh);
        }
    }

    private void setBrowseFilter(ulong itemId)
    {
        browseFilterId = itemId;
        browseOverwriteArmed = false;
        showBrowseEntries(false);
        updateBrowseChrome();
    }

    private void noteBrowseSelectionEdit(string text)
    {
        if (text == browseProgrammedSelection)
        {
            return;
        }
        browseOverwriteArmed = false;
        updateBrowseChrome();
    }

    private void confirmBrowse()
    {
        if (!browseOpen)
        {
            return;
        }
        BrowseChoice choice = currentBrowseChoice();
        if (!choice.valid)
        {
            setBrowseError(choice.error);
            updateBrowseChrome();
            return;
        }
        if (choice.overwrite && !(browseOverwriteArmed && browseArmedPath == choice.path))
        {
            browseOverwriteArmed = true;
            browseArmedPath = choice.path;
            setBrowseError("That file already exists. Save again to replace it.");
            updateBrowseChrome();
            return;
        }
        dismissBrowser(true, choice.path);
    }

    private void dismissBrowser(bool write, string path)
    {
        if (!browseOpen)
        {
            return;
        }
        string target = browseTarget;
        browseOpen = false;
        browseTarget = null;
        ++browseGeneration;
        setBrowserKeysActive(false);
        if (write && target.length != 0)
        {
            setField(target, path);
        }
        closeDialog(browseDialogIdentifier);
        clearBrowseRows();
        browseEntries = null;
        browseDirectory = null;
        browsePendingSelection = null;
        browseHistoryStack.reset();
    }

    private void fillBrowseShortcuts()
    {
        string project = projects.openProjectPath();
        if (project.length == 0)
        {
            project = projects.projectsDirectory();
        }
        foreach (BrowseShortcut shortcut; browseShortcuts(project))
        {
            ulong id = nextBrowseId++;
            browseRows[id] = BrowseRow(shortcut.label, shortcut.path, true);
            browseShortcutIds ~= id;
            UiCollectionItem item;
            item.id = id;
            item.text = shortcut.label;
            item.icon = browseFolderIcon;
            cast(void) ui.insertCollectionItem(ui.findControl(browseSidebarIdentifier), item);
        }
    }

    private void clearBrowseRows()
    {
        clearBrowseFiles();
        UiControlHandle sidebar = ui.findControl(browseSidebarIdentifier);
        foreach (id; browseShortcutIds)
        {
            browseRows.remove(id);
            cast(void) ui.removeCollectionItem(sidebar, id);
        }
        browseShortcutIds = null;
    }

    private void clearBrowseFiles()
    {
        UiControlHandle list = ui.findControl(browseListIdentifier);
        foreach (id; browseFileIds)
        {
            browseRows.remove(id);
            cast(void) ui.removeCollectionItem(list, id);
        }
        browseFileIds = null;
    }

    private void setBrowseText(string identifier, string text)
    {
        if (identifier == browseSelectionIdentifier)
        {
            browseProgrammedSelection = text is null ? "" : text;
        }
        setField(identifier, text);
    }

    private void setBrowseError(string message)
    {
        setField(browseErrorIdentifier, message);
    }

    private void setBrowserKeysActive(bool active)
    {
        if (browseInput is null || !browseKeysReady)
        {
            return;
        }
        if (active)
        {
            cast(void) browseInput.activateContext(browserContextIdentifier);
        }
        else
        {
            cast(void) browseInput.deactivateContext(browserContextIdentifier);
        }
    }

    private string defaultBrowseLabel(BrowseMode mode)
    {
        final switch (mode)
        {
            case BrowseMode.selectDirectory:
                return "Select Folder";
            case BrowseMode.selectFile:
                return "Open";
            case BrowseMode.saveFile:
                return "Save";
        }
    }

    private void changeNamedEntry(string name, bool allow, bool mod)
    {
        string entry = name.strip;
        if (entry.length == 0)
        {
            showStatus(mod ? "Enter a mod id before changing its access." :
                "Enter a document origin before changing its access.");
            return;
        }
        if (mod)
        {
            removeName(scriptPolicy.allowedMods, entry);
            removeName(scriptPolicy.deniedMods, entry);
            if (allow)
            {
                scriptPolicy.allowedMods ~= entry;
            }
            else
            {
                scriptPolicy.deniedMods ~= entry;
            }
        }
        else
        {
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
        }
        storeScriptPolicy();
    }

    private void showLanguage(ulong itemId)
    {
        if (itemId < scriptLanguageItemBase)
        {
            return;
        }
        ScriptSyntax[] languages = scriptLanguages();
        ulong index = itemId - scriptLanguageItemBase;
        if (index >= languages.length)
        {
            return;
        }
        ScriptSyntax language = languages[cast(size_t) index];
        setField(scriptDetailsIdentifier, scriptLanguageSummary(language));
        string current = fieldText(scriptEditorIdentifier);
        if (current.length == 0 || current == languageSample)
        {
            setField(scriptEditorIdentifier, language.sample);
        }
        languageSample = language.sample;
    }

    private void refreshScripts()
    {
        string projectPath = projects.openProjectPath();
        string buildText = "Open a project to see src/build.sh.";
        if (projectPath.length != 0)
        {
            string buildScript = buildPath(projectPath, scriptBuildScript);
            if (exists(buildScript) && isFile(buildScript))
            {
                buildText = scriptBuildScript ~
                    " is present. Cook, build, and bundle run it when the project is trusted.";
            }
            else
            {
                buildText = scriptBuildScript ~
                    " is not in this project. Cook, build, and bundle run it when it exists and the project is trusted.";
            }
        }
        setField(scriptBuildIdentifier, buildText);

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
        if (languageSample.length == 0)
        {
            showLanguage(scriptLanguageItemBase);
        }
        showTrustPolicy();
    }

    private void openListedScript(ulong itemId)
    {
        if ((itemId in scriptsById) is null)
        {
            return;
        }
        FoundScript script = scriptsById[itemId];
        string lower = script.path.toLower();
        if (lower.extension == ".wasm")
        {
            setField(scriptEditorIdentifier,
                "Compiled WebAssembly. Edit the matching source; cook writes this file.");
            languageSample = "";
            return;
        }
        string source;
        try
        {
            if (getSize(script.path) > 256 * 1024)
            {
                setField(scriptEditorIdentifier, "This file is too large to show in the editor.");
                languageSample = "";
                return;
            }
            source = readText(script.path);
        }
        catch (Exception)
        {
            setField(scriptEditorIdentifier, "Could not read " ~ script.relative ~ ".");
            languageSample = "";
            return;
        }
        setField(scriptEditorIdentifier, source);
        languageSample = "";
        ScriptSyntax language;
        if (languageById(script.languageId, language))
        {
            ulong languageItem = scriptLanguageItemBase;
            foreach (index, candidate; scriptLanguages())
            {
                if (candidate.id == language.id)
                {
                    languageItem = scriptLanguageItemBase + cast(ulong) index;
                    break;
                }
            }
            cast(void) ui.selectDropdownItem(ui.findControl(scriptLanguageIdentifier), languageItem);
            setField(scriptDetailsIdentifier, scriptLanguageSummary(language));
        }
        else if (script.buildScript)
        {
            setField(scriptDetailsIdentifier, scriptBuildScript ~
                " compiles D, JavaScript, and TypeScript to WebAssembly during cook, build, and bundle when the project is trusted.");
        }
        else if (script.embeddedDocument)
        {
            setField(scriptDetailsIdentifier,
                "Embedded document script. It stays sandboxed unless this origin is allowed, and --no-scripts disables it.");
        }
    }

    private void showTrustPolicy()
    {
        string text = "Game / project scripts: ";
        text ~= scriptPolicy.wasm.enabled ? "WASM on" : "WASM off";
        text ~= scriptPolicy.javascript.enabled ? ", JavaScript on" : ", JavaScript off";
        text ~= scriptPolicy.python.enabled ? ", Python on" : ", Python off";
        text ~= scriptPolicy.java.enabled ? ", Java on" : ", Java off";
        text ~= ". Mod scripts: " ~ modScriptAccessLabel(scriptPolicy.modAccess);
        if (scriptPolicy.modNativeModules)
        {
            text ~= ", native modules allowed";
        }
        if (scriptPolicy.modShaders)
        {
            text ~= ", shaders allowed";
        }
        text ~= ". Allowed mods: " ~ joinNames(scriptPolicy.allowedMods);
        text ~= ". Denied mods: " ~ joinNames(scriptPolicy.deniedMods);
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
        applyingFields = true;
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
        showLanguagePolicy(scriptRuntimeJava, scriptPolicy.java, false);
        setChecked(scriptModNativeIdentifier, scriptPolicy.modNativeModules);
        setChecked(scriptModShaderIdentifier, scriptPolicy.modShaders);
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
        applyingFields = false;
        showTrustPolicy();
    }

    private void showLanguagePolicy(string runtime, ScriptLanguagePolicy policy, bool compile)
    {
        setChecked(scriptGameControl(runtime), policy.enabled);
        setChecked(scriptGameControl(runtime, "scene"), policy.scene);
        setChecked(scriptGameControl(runtime, "ui"), policy.ui);
        setChecked(scriptGameControl(runtime, "input"), policy.input);
        setChecked(scriptGameControl(runtime, "physics"), policy.physics);
        if (compile)
        {
            setChecked(scriptGameControl(runtime, "compile"), policy.compile);
        }
    }

    private bool applyScriptToggle(string identifier, bool enabled)
    {
        if (applyGameToggle(identifier, enabled))
        {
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
        enum prefix = "builder.script.game.";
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
        }
        else if (permission == "scene")
        {
            policy.scene = enabled;
        }
        else if (permission == "ui")
        {
            policy.ui = enabled;
        }
        else if (permission == "input")
        {
            policy.input = enabled;
        }
        else if (permission == "physics")
        {
            policy.physics = enabled;
        }
        else if (permission == "compile")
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
        case DesignerCommand.clean:
            return "clean";
    }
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
