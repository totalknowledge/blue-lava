// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.builder.pages;

import bluelava.builder.script_languages;
import bluelava.modules.ui.api;

enum pagesIdentifier = "builder.pages";
enum moduleBarIdentifier = "builder.module-bar";
enum moduleGroupIdentifier = "builder.modules";
enum moduleProjectsIdentifier = "builder.module.projects";
enum moduleDesignerIdentifier = "builder.module.designer";
enum moduleSceneIdentifier = "builder.module.scene";
enum moduleScriptIdentifier = "builder.module.script";
enum projectsPageIdentifier = "builder.page.projects";
enum designerPageIdentifier = "builder.page.designer";
enum scenePageIdentifier = "builder.page.scene";
enum scriptPageIdentifier = "builder.page.script";
enum settingsPageIdentifier = "builder.page.settings";
enum settingsDirectoryIdentifier = "builder.settings.directory";

enum designerIconProjects = "builtin://branding/designer/projects.svg";
enum designerIconUi = "builtin://branding/designer/ui-designer.svg";
enum designerIconScene = "builtin://branding/designer/scene-composer.svg";
enum designerIconScript = "builtin://branding/designer/script-editor.svg";
enum designerIconSettings = "builtin://branding/designer/settings.svg";

enum designerSelectionIdentifier = "builder.designer.selection";
enum designerCanvasIdentifier = "builder.designer.canvas";
enum sceneSelectionIdentifier = "builder.scene.selection";

enum scriptLanguageIdentifier = "builder.script.language";
enum scriptDetailsIdentifier = "builder.script.details";
enum scriptEditorIdentifier = "builder.script.editor";
enum scriptBuildIdentifier = "builder.script.build";
enum scriptListIdentifier = "builder.script.list";
enum scriptPolicyIdentifier = "builder.script.policy";
enum scriptRuntimeWasm = "wasm";
enum scriptRuntimeJavaScript = "javascript";
enum scriptRuntimePython = "python";
enum scriptRuntimeJava = "java";
enum scriptModAccessIdentifier = "builder.script.mod.access";
enum scriptModNativeIdentifier = "builder.script.mod.native";
enum scriptModShaderIdentifier = "builder.script.mod.shaders";
enum scriptModIdIdentifier = "builder.script.mod.id";
enum scriptModAllowIdentifier = "builder.script.mod.allow";
enum scriptModDenyIdentifier = "builder.script.mod.deny";
enum scriptModClearIdentifier = "builder.script.mod.clear";
enum scriptEmbeddedEnabledIdentifier = "builder.script.embedded.enabled";
enum scriptEmbeddedNetworkIdentifier = "builder.script.embedded.network";
enum scriptEmbeddedFilesIdentifier = "builder.script.embedded.filesystem";
enum scriptEmbeddedNativeIdentifier = "builder.script.embedded.native";
enum scriptEmbeddedOriginIdentifier = "builder.script.embedded.origin";
enum scriptEmbeddedAllowIdentifier = "builder.script.embedded.allow";
enum scriptEmbeddedDenyIdentifier = "builder.script.embedded.deny";
enum scriptEmbeddedClearIdentifier = "builder.script.embedded.clear";
enum ulong scriptModAccessUntrusted = 1;
enum ulong scriptModAccessSandbox = 2;
enum ulong scriptModAccessAllowed = 3;
enum naturalScrollingIdentifier = "builder.settings.natural-scrolling";
enum designerUiRootIdentifier = "builder.designer.ui-root";

/// Identifier of a game-script runtime toggle, or one of its permission checkboxes.
string scriptGameControl(string runtime, string permission = null)
{
    string identifier = "builder.script.game." ~ runtime;
    if (permission.length != 0)
    {
        identifier ~= "." ~ permission;
    }
    return identifier;
}

/// Item ids match `scriptLanguages` order, starting at 1.
enum ulong scriptLanguageItemBase = 1;

/// Flat menu and module buttons: no fill or border until hover or selection.
UiStyle flatMenuStyle()
{
    UiStyle style;
    style.variant = UiStyleVariant.flat;
    style.states = [
        flatState(UiVisualState.normal, UiColor(0, 0, 0, 0)),
        flatState(UiVisualState.hovered, UiColor(1, 1, 1, 0.10f)),
        flatState(UiVisualState.pressed, UiColor(1, 1, 1, 0.16f)),
        flatState(UiVisualState.selected, UiColor(0.45f, 0.62f, 0.90f, 0.40f)),
        flatState(UiVisualState.selectedHovered, UiColor(0.50f, 0.68f, 0.95f, 0.50f)),
        flatState(UiVisualState.selectedPressed, UiColor(0.40f, 0.55f, 0.82f, 0.55f)),
    ];
    return style;
}

void useFlatMenuStyle(ref UiControlDescription control)
{
    control.hasStyle = true;
    control.style = flatMenuStyle();
}

/// Action bar, then the module bar, then the module pages. Settings stays off the module bar.
UiControlDescription builderWorkspace(UiControlDescription projectsBody)
{
    UiControlDescription projectsPage = {
        kind: UiControlKind.pane,
        identifier: projectsPageIdentifier,
        text: "Projects",
        visible: true,
        placement: fill(),
        children: [projectsBody],
    };
    UiControlDescription stack = {
        kind: UiControlKind.column,
        identifier: pagesIdentifier,
        placement: fill(),
        children: [projectsPage, designerPage(), scenePage(), scriptPage(), settingsPage()],
    };
    UiControlDescription workspace = {
        kind: UiControlKind.column,
        identifier: "builder.workspace",
        placement: fill(),
        children: [moduleBar(), stack],
    };
    return workspace;
}

private UiControlDescription designerPage()
{
    UiControlDescription palette = sideColumn("builder.designer.palette", "Palette", [
        toolButton("builder.designer.tool.button", "Button"),
        toolButton("builder.designer.tool.label", "Label"),
        toolButton("builder.designer.tool.text", "Text field"),
        toolButton("builder.designer.tool.checkbox", "Checkbox"),
        toolButton("builder.designer.tool.row", "Row"),
        toolButton("builder.designer.tool.column", "Column"),
    ]);
    UiControlDescription canvas = {
        kind: UiControlKind.column,
        identifier: "builder.designer.canvas-column",
        padding: 16,
        gap: 12,
        placement: fill(),
        children: [
            wrappedLabel(designerCanvasIdentifier,
                "Interface canvas. Choosing a palette control records it here. Layout editing is not wired yet."),
            wrappedLabel(designerSelectionIdentifier, "No control selected."),
        ],
    };
    UiControlDescription inspector = sideColumn("builder.designer.inspector", "UI options", [
        wrappedLabel(designerUiRootIdentifier, "Open a project to edit its interface."),
        field("builder.designer.identifier", "Identifier", "Control identifier"),
        field("builder.designer.text", "Text", "Label or button text"),
        field("builder.designer.binding", "Binding", "Component property or script callback"),
    ]);
    return page(designerPageIdentifier, "UI Designer", [palette, canvas, inspector]);
}

private UiControlDescription scenePage()
{
    UiControlDescription hierarchy = {
        kind: UiControlKind.collection,
        identifier: "builder.scene.hierarchy",
        placement: fill(),
        accessibilityName: "Scene hierarchy",
        minHeight: 160,
    };
    hierarchy.collection.allowEmpty = true;
    hierarchy.collection.emptyText = "No scene open.";
    hierarchy.collectionItems = [
        collectionItem(1, 0, "Scene"),
        collectionItem(2, 1, "View"),
        collectionItem(3, 1, "Camera"),
        collectionItem(4, 1, "Light"),
    ];
    hierarchy.collection.tree = true;
    UiControlDescription hierarchyColumn = sideColumn("builder.scene.hierarchy-column", "Hierarchy", [hierarchy]);
    UiControlDescription viewport = {
        kind: UiControlKind.column,
        identifier: "builder.scene.viewport",
        padding: 16,
        gap: 12,
        placement: fill(),
        children: [
            wrappedLabel("builder.scene.viewport-label",
                "Scene viewport. Presentation is not wired yet."),
            wrappedLabel(sceneSelectionIdentifier, "Select an entity to inspect its transform and components."),
        ],
    };
    UiControlDescription inspector = sideColumn("builder.scene.inspector", "Inspector", [
        field("builder.scene.entity", "Entity", "Entity name"),
        field("builder.scene.x", "X", "0"),
        field("builder.scene.y", "Y", "0"),
        field("builder.scene.z", "Z", "0"),
    ]);
    return page(scenePageIdentifier, "Scene Composer", [hierarchyColumn, viewport, inspector]);
}

private UiControlDescription scriptPage()
{
    UiDropdownItem[] languages;
    foreach (index, language; scriptLanguages())
    {
        ulong id = scriptLanguageItemBase + cast(ulong) index;
        UiDropdownItem item;
        item.id = id;
        item.value = id;
        item.label = language.displayName;
        languages ~= item;
    }
    UiControlDescription language = {
        kind: UiControlKind.dropdown,
        identifier: scriptLanguageIdentifier,
        text: "Language",
        dropdownKind: UiDropdownKind.select,
        dropdownItems: languages,
        selectedItemId: scriptLanguageItemBase,
        accessibilityName: "Script language",
    };
    UiControlDescription editor = {
        kind: UiControlKind.textField,
        identifier: scriptEditorIdentifier,
        placement: fill(),
        accessibilityName: "Script source",
        minHeight: 180,
    };
    editor.textField.multiline = true;
    editor.textField.wrap = UiTextWrap.none;
    editor.textField.placeholder = "Script source";

    UiControlDescription scriptList = {
        kind: UiControlKind.collection,
        identifier: scriptListIdentifier,
        placement: fill(),
        accessibilityName: "Project scripts",
        minHeight: 120,
    };
    scriptList.collection.allowEmpty = true;
    scriptList.collection.emptyText = "Open a project to list its scripts.";
    scriptList.collection.activation = UiCollectionActivation.singleClick;

    UiControlDescription listColumn = sideColumn("builder.script.files", "Scripts", [
        wrappedLabel(scriptBuildIdentifier, "Open a project to see src/build.sh."),
        scriptList,
    ]);
    UiControlDescription editorColumn = {
        kind: UiControlKind.column,
        identifier: "builder.script.editor-column",
        padding: 16,
        gap: 8,
        placement: fill(),
        children: [
            language,
            wrappedLabel(scriptDetailsIdentifier, ""),
            editor,
        ],
    };
    UiControlDescription modAccess = {
        kind: UiControlKind.dropdown,
        identifier: scriptModAccessIdentifier,
        text: "Mod access",
        dropdownKind: UiDropdownKind.select,
        dropdownItems: [
            UiDropdownItem(scriptModAccessUntrusted, 0, scriptModAccessUntrusted, "Untrusted"),
            UiDropdownItem(scriptModAccessSandbox, 0, scriptModAccessSandbox, "Sandbox"),
            UiDropdownItem(scriptModAccessAllowed, 0, scriptModAccessAllowed, "Allowed"),
        ],
        selectedItemId: scriptModAccessUntrusted,
        accessibilityName: "Mod script access",
    };
    UiControlDescription trust = sideColumn("builder.script.trust", "Execution trust", [
        wrappedLabel("builder.script.trust-intro",
            "Game and project scripts, mod scripts, and embedded X3D scripts are authorized separately."),
        wrappedLabel("builder.script.game.heading", "Game / project scripts"),
        runtimeGroup(scriptRuntimeWasm, "WASM", true),
        runtimeGroup(scriptRuntimeJavaScript, "JavaScript", true),
        runtimeGroup(scriptRuntimePython, "Python", false),
        runtimeGroup(scriptRuntimeJava, "Java", false),
        wrappedLabel("builder.script.mod.heading", "Mod scripts"),
        modAccess,
        checkbox(scriptModNativeIdentifier, "Native modules"),
        checkbox(scriptModShaderIdentifier, "Executable shaders"),
        field(scriptModIdIdentifier, "Mod id", "Public mod identifier"),
        actionButton(scriptModAllowIdentifier, "Allow mod"),
        actionButton(scriptModDenyIdentifier, "Deny mod"),
        actionButton(scriptModClearIdentifier, "Clear mod overrides"),
        wrappedLabel("builder.script.embedded.heading", "Embedded X3D scripts"),
        checkedBox(scriptEmbeddedEnabledIdentifier, "Enable embedded scripts", true),
        checkbox(scriptEmbeddedNetworkIdentifier, "Network"),
        checkbox(scriptEmbeddedFilesIdentifier, "Filesystem"),
        checkbox(scriptEmbeddedNativeIdentifier, "Native modules"),
        field(scriptEmbeddedOriginIdentifier, "Document origin", "Origin of an embedded script"),
        actionButton(scriptEmbeddedAllowIdentifier, "Allow origin"),
        actionButton(scriptEmbeddedDenyIdentifier, "Deny origin"),
        actionButton(scriptEmbeddedClearIdentifier, "Clear origin overrides"),
        wrappedLabel(scriptPolicyIdentifier, ""),
    ]);
    trust.overflow = UiOverflow.scroll;
    return page(scriptPageIdentifier, "Script Editor", [listColumn, editorColumn, trust]);
}

private UiControlDescription runtimeGroup(string runtime, string label, bool compile)
{
    UiControlDescription[] children = [
        checkedBox(scriptGameControl(runtime), label, true),
        checkedBox(scriptGameControl(runtime, "scene"), "Scene", true),
        checkedBox(scriptGameControl(runtime, "ui"), "UI", true),
        checkedBox(scriptGameControl(runtime, "input"), "Input", true),
        checkbox(scriptGameControl(runtime, "physics"), "Physics"),
    ];
    if (compile)
    {
        children ~= checkbox(scriptGameControl(runtime, "compile"), "Compile during cook and build");
    }
    UiControlDescription group = {
        kind: UiControlKind.column,
        identifier: "builder.script.game." ~ runtime ~ ".group",
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: children,
    };
    return group;
}

private UiControlDescription checkedBox(string identifier, string text, bool on)
{
    UiControlDescription control = checkbox(identifier, text);
    if (on)
    {
        control.value = 1;
    }
    return control;
}

private UiControlDescription moduleBar()
{
    UiControlDescription bar = {
        kind: UiControlKind.row,
        identifier: moduleBarIdentifier,
        padding: 2,
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            moduleButton(moduleProjectsIdentifier, "Projects", designerIconProjects),
            moduleButton(moduleDesignerIdentifier, "UI Designer", designerIconUi),
            moduleButton(moduleSceneIdentifier, "Scene Composer", designerIconScene),
            moduleButton(moduleScriptIdentifier, "Script Editor", designerIconScript),
        ],
    };
    return bar;
}

private UiControlDescription moduleButton(string identifier, string text, string icon)
{
    UiControlDescription control = {
        kind: UiControlKind.button,
        identifier: identifier,
        text: text,
        icon: icon,
        iconWidth: 16,
        iconHeight: 16,
        toggle: true,
        selectionGroup: moduleGroupIdentifier,
        hasContentLayout: true,
        contentLayout: UiContentLayout.imageBeforeText,
        accessibilityName: text,
    };
    useFlatMenuStyle(control);
    return control;
}

private UiControlDescription settingsPage()
{
    UiControlDescription scrolling = checkbox(naturalScrollingIdentifier, "Natural scrolling");
    scrolling.accessibilityDescription = "Invert scroll direction. Off uses traditional scrolling.";
    UiControlDescription body = {
        kind: UiControlKind.column,
        identifier: "builder.settings.body",
        padding: 16,
        gap: 12,
        placement: fill(),
        children: [
            wrappedLabel("builder.settings.heading", "Settings"),
            scrolling,
            wrappedLabel(settingsDirectoryIdentifier, "Projects directory: not set"),
        ],
    };
    UiControlDescription description = page(settingsPageIdentifier, "Settings", [body]);
    description.visible = false;
    return description;
}

private UiControlDescription page(string identifier, string title, UiControlDescription[] columns)
{
    UiControlDescription description = {
        kind: UiControlKind.pane,
        identifier: identifier,
        text: title,
        visible: false,
        placement: fill(),
        children: [
            {
                kind: UiControlKind.row,
                gap: 8,
                placement: fill(),
                children: columns,
            },
        ],
    };
    return description;
}

private UiStyleStateOverride flatState(UiVisualState state, UiColor background)
{
    UiStyleStateOverride description;
    description.state = state;
    description.fields = UiStyleField.background | UiStyleField.border | UiStyleField.radius |
        UiStyleField.padding | UiStyleField.minSize;
    description.background = background;
    description.border = UiColor(0, 0, 0, 0);
    description.radius = 4;
    description.paddingX = 10;
    description.paddingY = 4;
    description.minWidth = 28;
    description.minHeight = 28;
    return description;
}

private UiControlDescription sideColumn(string identifier, string title, UiControlDescription[] children)
{
    UiControlDescription[] content = [wrappedLabel(identifier ~ ".title", title)];
    content ~= children;
    UiPlacement placement;
    placement.width = UiSize(UiSizeMode.fixed, 280);
    placement.height = UiSize(UiSizeMode.fill, 1);
    UiControlDescription column = {
        kind: UiControlKind.column,
        identifier: identifier,
        padding: 12,
        gap: 8,
        placement: placement,
        children: content,
    };
    return column;
}

private UiControlDescription toolButton(string identifier, string text)
{
    UiControlDescription control = {
        kind: UiControlKind.button,
        identifier: identifier,
        text: text,
        accessibilityDescription: "Choose " ~ text ~ " for the interface canvas",
    };
    return control;
}

private UiControlDescription actionButton(string identifier, string text)
{
    UiControlDescription control = {
        kind: UiControlKind.button,
        identifier: identifier,
        text: text,
    };
    return control;
}

private UiControlDescription checkbox(string identifier, string text)
{
    UiControlDescription control = {
        kind: UiControlKind.checkbox,
        identifier: identifier,
        text: text,
    };
    return control;
}

private UiControlDescription field(string identifier, string labelText, string placeholder)
{
    UiControlDescription label = {
        kind: UiControlKind.label,
        text: labelText,
    };
    UiControlDescription input = {
        kind: UiControlKind.textField,
        identifier: identifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: labelText,
    };
    input.textField.placeholder = placeholder;
    UiControlDescription row = {
        kind: UiControlKind.column,
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [label, input],
    };
    return row;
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

private UiCollectionItem collectionItem(ulong id, ulong parentId, string text)
{
    UiCollectionItem item;
    item.id = id;
    item.parentId = parentId;
    item.text = text;
    return item;
}

private UiPlacement fill()
{
    return UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1));
}
