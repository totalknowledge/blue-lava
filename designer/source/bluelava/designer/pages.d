// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.designer.pages;

import bluelava.designer.build : buildFields, buildParts;
import bluelava.designer.interface_designer : kindLabel, paletteKinds, buttonStates, buttonColors;
import bluelava.designer.script_languages : ScriptToken;
import std.uni : toLower;
import bluelava.designer.projects : PropertyEditor;
import bluelava.designer.timeline : transformPropertyLabel;
import bluelava.modules.cutscene.api : transformProperties;
import std.json : JSONType, JSONValue;
import bluelava.modules.ui.api;
import std.path : pathSeparator;
import std.string : indexOf;

enum pagesIdentifier = "designer.pages";
enum moduleBarIdentifier = "designer.module-bar";
enum moduleGroupIdentifier = "designer.modules";
enum moduleProjectsIdentifier = "designer.module.projects";
enum resourceSearch = "designer.resources.search";
enum resourceNext = "designer.resources.next";
enum resourceList = "designer.resources.list";
enum resourceInspect = "designer.resources.inspect";
enum resourceScreen = "designer.resources.screen";
enum assetsPageIdentifier = "designer.page.assets";
enum assetQuery = "designer.assets.query";
enum assetDestination = "designer.assets.destination";
enum assetReport = "designer.assets.report";
enum assetFind = "designer.assets.find";
enum assetMove = "designer.assets.move";
enum assetDelete = "designer.assets.delete";
enum assetApply = "designer.assets.apply";
enum assetUndo = "designer.assets.undo";
enum assetRedo = "designer.assets.redo";
enum moduleDesignerIdentifier = "designer.module.designer";
enum moduleModelerIdentifier = "designer.module.modeler";
enum moduleScriptIdentifier = "designer.module.script";
enum moduleInputIdentifier = "designer.module.input";
enum projectsPageIdentifier = "designer.page.projects";
enum designerPageIdentifier = "designer.page.designer";
enum modelerPageIdentifier = "designer.page.modeler";
enum scriptPageIdentifier = "designer.page.script";
enum flowPageIdentifier = "designer.page.flow";
enum flowSurfaceIdentifier = "designer.flow.surface";
enum flowImageIdentifier = "designer.flow.image";
enum flowStatusIdentifier = "designer.flow.status";
enum flowSearchIdentifier = "designer.flow.search";
enum flowFitIdentifier = "designer.flow.fit";
enum flowScriptsIdentifier = "designer.flow.scripts";
enum flowStepsIdentifier = "designer.flow.steps";
enum flowTitleIdentifier = "designer.flow.title";
enum flowDetailsIdentifier = "designer.flow.details";
enum flowOpenIdentifier = "designer.flow.open";
enum flowGroupIdentifier = "designer.flow.group";
enum flowLinksIdentifier = "designer.flow.links";
enum flowAddScreenIdentifier = "designer.flow.add-screen";
enum flowArrangeIdentifier = "designer.flow.arrange";
enum flowStartupIdentifier = "designer.flow.startup";
enum flowPagesIdentifier = "designer.flow.pages";
/// The part of the page that edits the buttons of the chosen step. The rows end in `.row`.
enum flowEditorIdentifier = "designer.flow.editor";
enum flowButtonIdentifier = "designer.flow.button";
enum flowAddButtonIdentifier = "designer.flow.add-button";
enum flowTextIdentifier = "designer.flow.button-text";
enum flowActionStepIdentifier = "designer.flow.action-step";
enum flowActionIdentifier = "designer.flow.action";
enum flowTargetIdentifier = "designer.flow.action-target";
enum flowValueIdentifier = "designer.flow.action-value";
enum flowRemoveIdentifier = "designer.flow.action-remove";
enum flowAdviceIdentifier = "designer.flow.advice";
enum scriptFlowIdentifier = "designer.script.flow";
enum inputPageIdentifier = "designer.page.input";
enum settingsPageIdentifier = "designer.page.settings";
enum settingsDirectoryIdentifier = "designer.settings.directory";

enum designerIconProjects = "builtin://branding/designer/projects.svg";
enum designerIconUi = "builtin://branding/designer/ui-designer.svg";
enum designerIconModeler = "builtin://branding/designer/scene-composer.svg";
enum designerIconScript = "builtin://branding/designer/script-editor.svg";
enum designerIconInput = "builtin://branding/designer/input.svg";
enum designerIconSettings = "builtin://branding/designer/settings.svg";

enum clearControls = "designer.ui.clear-selection";
enum groupFlags = "designer.ui.common";
enum groupVisible = groupFlags ~ ".visible";
enum groupEnabled = groupFlags ~ ".enabled";
enum designerSelectionIdentifier = "designer.ui.selection";
/// The selected control's size and position, live while it is resized.
enum designerSizeIdentifier = "designer.ui.size";
enum themeNameField = "designer.ui.theme.name";
enum themeVariantField = "designer.ui.theme.variant";
enum themeApply = "designer.ui.theme.apply";
enum themePublish = "designer.ui.theme.publish";
enum themeReset = "designer.ui.theme.reset";
enum themeSummary = "designer.ui.theme.summary";
enum languageSelector = "designer.ui.locale";
enum languageExtract = "designer.ui.extract";
enum languageManage = "designer.ui.languages";
enum languageFind = "designer.ui.find-translation";
enum languageDialog = "designer.dialog.languages";
enum languageLocale = languageDialog ~ ".locale";
enum languageNew = languageDialog ~ ".new";
enum languageAdd = languageDialog ~ ".add";
enum languageRemove = languageDialog ~ ".remove";
enum languageProjectDefault = languageDialog ~ ".default";
enum languageRtl = languageDialog ~ ".rtl";
enum languageFilter = languageDialog ~ ".filter";
enum languageUntranslated = languageDialog ~ ".untranslated";
enum languageMessages = languageDialog ~ ".messages";
enum languageSummary = languageDialog ~ ".summary";
enum languageMessage = languageDialog ~ ".message";
enum languageMessageKey = languageDialog ~ ".key";
enum languageText = languageDialog ~ ".text";
enum languageGo = languageDialog ~ ".go";
enum languageFontChain = languageDialog ~ ".fonts";
enum languageAssetMap = languageDialog ~ ".assets";
enum languageWidgets = languageDialog ~ ".widgets";
enum languageError = languageDialog ~ ".error";
enum languageSave = "designer.ui.save-language";
enum languageName = "designer.ui.language";
enum languageDefault = "designer.ui.default-language";
enum languageKey = "designer.ui.translation-key";
enum languageValue = "designer.ui.translation";
enum languageStatus = "designer.ui.translation-status";
enum languageFonts = "designer.ui.language-fonts";
enum languageArguments = "designer.ui.arguments";
enum languageAssets = "designer.ui.language-assets";
enum designerCanvasIdentifier = "designer.ui.canvas";
/// The bar under the module buttons: what Run starts from this page, and how the last command went.
enum runTargetIdentifier = "designer.run.target";
enum runLastIdentifier = "designer.run.last";
enum runResultIdentifier = "designer.run.result";
enum runProjectIdentifier = "designer.run.project";
enum runDetailsIdentifier = "designer.run.details";
/// The state and controls of a run with the Designer overlay.
enum runLiveIdentifier = "designer.run.live";
enum runStateIdentifier = "designer.run.state";
enum runPauseIdentifier = "designer.run.pause";
enum runStepIdentifier = "designer.run.step";
enum runContinueIdentifier = "designer.run.continue";
enum runStepIntoIdentifier = "designer.run.step-into";
enum runStepOverIdentifier = "designer.run.step-over";
enum runProfile = "designer.run.profile.";
enum runInspect = "designer.run.inspect.";
enum runCaptureIdentifier = "designer.run.capture";
enum runStopIdentifier = "designer.run.stop";
enum designerCanvasStatusIdentifier = "designer.ui.canvas.status";
enum designerCanvasImageIdentifier = "designer.ui.canvas.image";
enum designerTreeIdentifier = "designer.ui.tree";
enum designerFileIdentifier = "designer.ui.file";
enum designerStartupIdentifier = "designer.ui.startup";
enum designerClearMissingStartup = "designer.ui.clear-missing-startup";
enum designerNewIdentifier = "designer.ui.new";
enum designerRenameIdentifier = "designer.ui.rename";
enum designerDeleteInterfaceIdentifier = "designer.ui.delete-interface";
enum soundsButton = "designer.ui.sounds";
enum soundDialog = "designer.dialog.sound";
enum soundBubble = soundDialog ~ ".bubble";
enum soundWhale = soundDialog ~ ".whale";
enum soundImport = soundDialog ~ ".import";
enum soundSource = soundDialog ~ ".source";
enum soundName = soundDialog ~ ".name";
enum soundError = soundDialog ~ ".error";
enum designerVisibleIdentifier = "designer.ui.visible";
enum designerShowHiddenIdentifier = "designer.ui.show-hidden";
enum designerToolPrefix = "designer.ui.tool.";
enum designerIdentifierField = "designer.ui.identifier";
enum designerTextField = "designer.ui.text";
enum designerBindingField = "designer.ui.binding";
enum designerProblemIdentifier = "designer.ui.problem";
enum designerMoveUpIdentifier = "designer.ui.move-up";
enum designerMoveDownIdentifier = "designer.ui.move-down";
enum designerDuplicateIdentifier = "designer.ui.duplicate";
enum designerDeleteIdentifier = "designer.ui.delete";
enum buttonStyleRow = "designer.ui.button-style";
enum buttonActionField = "designer.ui.button-action";
enum actionCaption = buttonActionField ~ ".caption";
enum actionTools = buttonActionField ~ ".tools";
enum actionPrevious = buttonActionField ~ ".previous";
enum actionNext = buttonActionField ~ ".next";
enum actionAdd = buttonActionField ~ ".add";
enum actionEarlier = buttonActionField ~ ".earlier";
enum actionLater = buttonActionField ~ ".later";
enum buttonActionTargetField = "designer.ui.button-action-target";
enum buttonActionValueField = "designer.ui.button-action-value";
enum buttonStyleEdit = buttonStyleRow ~ ".edit";
enum buttonStatePreview = buttonStyleRow ~ ".preview";
enum buttonStyleDialog = "designer.dialog.button-style";
enum buttonStyleVariant = buttonStyleDialog ~ ".variant";
enum buttonStyleReset = buttonStyleDialog ~ ".reset";
enum buttonStyleError = buttonStyleDialog ~ ".error";
enum buttonStyleHint = buttonStyleDialog ~ ".hint";
enum buttonStylePrefix = buttonStyleDialog ~ ".state.";
enum buttonStateLabels = ["Normal", "Hover", "Focused", "Pressed", "Disabled"];
enum designerAddImage = "designer.ui.addImage";
enum designerImageGroupIdentifier = "designer.ui.image";
enum designerImageSourceIdentifier = "designer.ui.image.source";
enum designerImagePositionIdentifier = "designer.ui.image.position";
enum designerReplaceImageIdentifier = "designer.ui.image.replace";
enum motionButton = "designer.ui.motion";
enum motionPreview = "designer.ui.motionPreview";
enum motionDialog = "designer.dialog.motion";
enum motionBase = motionDialog ~ ".base";
enum motionRange = motionDialog ~ ".range";
enum motionStartX = motionDialog ~ ".startX";
enum motionStartY = motionDialog ~ ".startY";
enum motionEndX = motionDialog ~ ".endX";
enum motionEndY = motionDialog ~ ".endY";
enum motionDuration = motionDialog ~ ".duration";
enum motionRepeat = motionDialog ~ ".repeat";
enum motionError = motionDialog ~ ".error";
enum layoutButton = "designer.ui.layout";
enum layoutDialog = "designer.dialog.layout";
enum layoutWidth = layoutDialog ~ ".width";
enum layoutHeight = layoutDialog ~ ".height";
enum layoutPosition = layoutDialog ~ ".position";
enum layoutX = layoutDialog ~ ".x";
enum layoutY = layoutDialog ~ ".y";
enum layoutInParent = layoutDialog ~ ".parent";
enum layoutChildren = layoutDialog ~ ".children";
enum layoutHorizontal = layoutDialog ~ ".horizontal";
enum layoutVertical = layoutDialog ~ ".vertical";
enum layoutSpacing = layoutDialog ~ ".spacing";
enum layoutGap = layoutDialog ~ ".gap";
enum styleInsets = layoutDialog ~ ".insets";
enum styleInsetX = styleInsets ~ ".x";
enum styleInsetY = styleInsets ~ ".y";
enum layoutPadding = layoutDialog ~ ".padding";
enum layoutError = layoutDialog ~ ".error";
enum typographyButton = "designer.ui.typography";
enum typographyDialog = "designer.dialog.typography";
enum typographyFont = typographyDialog ~ ".font";
enum typographyBrowse = typographyDialog ~ ".browse";
enum typographyWeight = typographyDialog ~ ".weight";
enum typographySize = typographyDialog ~ ".size";
enum typographyColor = typographyDialog ~ ".color";
enum typographySurface = typographyDialog ~ ".surface";
enum typographyBackground = typographyDialog ~ ".background";
enum typographyMidnight = typographyDialog ~ ".midnight";
enum typographyReset = typographyDialog ~ ".reset";
enum typographyError = typographyDialog ~ ".error";
enum designerNewDialogIdentifier = "designer.dialog.designer-new";
enum designerNewNameIdentifier = "designer.dialog.designer-new.name";
enum designerNewPreviewIdentifier = "designer.dialog.designer-new.preview";
enum designerNewErrorIdentifier = "designer.dialog.designer-new.error";
enum designerRenameDialogIdentifier = "designer.dialog.designer-rename";
enum designerRenameNameIdentifier = "designer.dialog.designer-rename.name";
enum designerRenamePreviewIdentifier = "designer.dialog.designer-rename.preview";
enum designerRenameErrorIdentifier = "designer.dialog.designer-rename.error";
enum designerDeleteDialogIdentifier = "designer.dialog.designer-delete";
enum designerDeleteMessageIdentifier = "designer.dialog.designer-delete.message";
enum designerDeleteErrorIdentifier = "designer.dialog.designer-delete.error";
enum modelerSelectionIdentifier = "designer.modeler.selection";
enum modelerHierarchyIdentifier = "designer.modeler.hierarchy";
enum modelerViewportIdentifier = "designer.modeler.viewport-label";
enum modelerDetailsIdentifier = "designer.modeler.details";
/// The column the selected component's property editors are created in.
enum modelerMixerIdentifier = "designer.modeler.audio-mixer";
enum entityAdd = "designer.modeler.attach";
enum entityRemove = "designer.modeler.remove-component";
enum attachDialog = "designer.dialog.attach";
enum attachSearch = attachDialog ~ ".search";
enum attachList = attachDialog ~ ".choices";
enum attachRelation = attachDialog ~ ".relation";
enum attachName = attachDialog ~ ".name";
enum attachError = attachDialog ~ ".error";
enum navPrefix = "designer.modeler.nav.";
enum navSettings = ["basis", "unitMeters", "step", "elevation", "radius", "height", "value"];
/// Shows the selected scene in the game, or stops showing it.
enum editEffects = "designer.modeler.effects";
enum editLight = "designer.modeler.light";
enum modelerSceneViewIdentifier = "designer.modeler.scene-view";
/// Which camera the game uses in the selected camera's scene, and the button that chooses the selected one.
enum modelerCameraIdentifier = "designer.modeler.camera";
enum modelerCameraNoteIdentifier = "designer.modeler.camera.note";
enum modelerCameraUseIdentifier = "designer.modeler.camera.use";
/// The artwork of the selected 2D entity: its file name, a preview, and buttons to choose and clear it.
enum timelinePanel = "designer.modeler.timeline";
enum tl = timelinePanel ~ ".";
enum timelineProperty = tl ~ "property.";
enum tileMapDialog = "designer.dialog.tile-map";
enum tileMapWidth = tileMapDialog ~ ".width";
enum tileMapHeight = tileMapDialog ~ ".height";
enum tileMapAnchor = tileMapDialog ~ ".anchor";
enum tileMapLayers = tileMapDialog ~ ".layers";
enum tileMapName = tileMapDialog ~ ".name";
enum tileMapStatus = tileMapDialog ~ ".status";
enum spriteDialog = "designer.dialog.sprites";
enum spriteSurface = spriteDialog ~ ".surface";
enum spriteStatus = spriteDialog ~ ".status";
enum spriteButton = "designer.modeler.sprites";

enum modelerArtworkIdentifier = "designer.modeler.artwork";
enum modelerArtworkNameIdentifier = "designer.modeler.artwork.name";
enum modelerArtworkPreviewIdentifier = "designer.modeler.artwork.preview";
enum modelerArtworkImageIdentifier = "designer.modeler.artwork.image";
enum modelerArtworkChooseIdentifier = "designer.modeler.artwork.choose";
enum modelerArtworkClearIdentifier = "designer.modeler.artwork.clear";
/// The selected object's own color, which replaces its shared material's for that placement only.
enum modelerColorIdentifier = "designer.modeler.color";
enum modelerColorFieldIdentifier = "designer.modeler.color.value";
enum modelerColorSampleIdentifier = "designer.modeler.color.sample";
enum modelerColorClearIdentifier = "designer.modeler.color.clear";
enum modelerColorNoteIdentifier = "designer.modeler.color.note";
enum modelerInspectorSpacerIdentifier = "designer.modeler.inspector.spacer";
enum modelerPropertiesIdentifier = "designer.modeler.properties";
/// Prefix of the property editors' identifiers: `<prefix><index>`, or `<prefix><index>.<element>`.
/// Offers to put the selected entity, which no scene shows, into a scene: a new one or one the prefab has.
enum modelerPlaceIdentifier = "designer.modeler.place";
enum modelerPlaceTextIdentifier = "designer.modeler.place.text";
enum modelerPlaceChoiceIdentifier = "designer.modeler.place.scene";
enum modelerPlaceButtonIdentifier = "designer.modeler.place.apply";
/// Offers a new scene in the viewport while the domain has entities to show and no scene.
enum modelerEmptyIdentifier = "designer.modeler.empty";
enum modelerEmptyTextIdentifier = "designer.modeler.empty.text";
enum modelerEmptyButtonIdentifier = "designer.modeler.empty.add";
enum modelerNoticeIdentifier = "designer.modeler.notice";
enum modelerPropertyPrefix = "designer.modeler.property.";
enum inputFileIdentifier = "designer.input.file";
enum inputTreeIdentifier = "designer.input.tree";
enum inputAddContextIdentifier = "designer.input.add-context";
enum inputAddActionIdentifier = "designer.input.add-action";
enum inputAddBindingIdentifier = "designer.input.add-binding";
enum inputListenIdentifier = "designer.input.listen";
enum inputCancelListenIdentifier = "designer.input.cancel-listen";
enum inputControllerTestIdentifier = "designer.input.controller-test";
enum inputStatusIdentifier = "designer.input.status";
enum inputDeleteIdentifier = "designer.input.delete";
enum inputSelectionIdentifier = "designer.input.selection";
enum inputSettingsIdentifier = "designer.input.settings";
enum inputSettingPrefix = "designer.input.setting.";
enum inputNotePrefix = "designer.input.note.";
enum inputConsumersIdentifier = "designer.input.consumers";
enum inputConsumerListIdentifier = "designer.input.consumers.list";
enum inputConsumerPrefix = "designer.input.consumer.";
enum inputConnectTargetIdentifier = "designer.input.connect.target";
enum inputConnectShowIdentifier = "designer.input.connect.show";
enum inputConnectScriptIdentifier = "designer.input.connect.script";
enum inputConnectOpenIdentifier = "designer.input.connect.open";
enum modelerEntityIdentifier = "designer.modeler.entity";
enum modelerXIdentifier = "designer.modeler.x";
enum modelerYIdentifier = "designer.modeler.y";
enum modelerZIdentifier = "designer.modeler.z";
enum modelerRotationXIdentifier = "designer.modeler.rotation-x";
enum modelerRotationYIdentifier = "designer.modeler.rotation-y";
enum modelerRotationZIdentifier = "designer.modeler.rotation-z";
enum modelerScaleXIdentifier = "designer.modeler.scale-x";
enum modelerScaleYIdentifier = "designer.modeler.scale-y";
enum modelerScaleZIdentifier = "designer.modeler.scale-z";
enum reimportModel = "designer.modeler.reimport";
enum reimportNote = "designer.modeler.reimport-note";
enum modelImportDialog = "designer.dialog.model-import";
enum previewMode = previewDialog ~ ".mode";
enum previewMainPanel = previewDialog ~ ".main-controls";
enum particlePanel = previewDialog ~ ".particles";
enum fx = particlePanel ~ ".";
enum previewEntity = "designer.modeler.preview";
enum previewDialog = "designer.dialog.entity-preview";
enum mixerDialog = "designer.dialog.audio-mixer";
enum mixerGroups = mixerDialog ~ ".groups";
enum mixerNewGroup = mixerDialog ~ ".new-group";
enum mixerAddGroup = mixerDialog ~ ".add-group";
enum mixerClearClips = mixerDialog ~ ".clear-clips";
enum mixerStatus = mixerDialog ~ ".status";
/// The routing and effects of one group or the master, chosen with `mixerChannel`.
enum mixerChannel = mixerDialog ~ ".channel";
enum mixerParent = mixerDialog ~ ".parent";
enum mixerEffects = mixerDialog ~ ".effects";
enum mixerEffectKind = mixerDialog ~ ".effect-kind";
enum mixerEffectAdd = mixerDialog ~ ".effect-add";
enum mixerEffectUp = mixerDialog ~ ".effect-up";
enum mixerEffectDown = mixerDialog ~ ".effect-down";
enum mixerEffectSwitch = mixerDialog ~ ".effect-switch";
enum mixerEffectRemove = mixerDialog ~ ".effect-remove";
enum mixerSettings = mixerDialog ~ ".settings";
enum mixerSettingsNote = mixerDialog ~ ".settings-note";
enum ulong mixerEffectRow = 1_600_000;
/// The loudest a group or the master can be set, in percent.
enum double mixerMaximum = 200;
enum previewSurface = previewDialog ~ ".surface";
enum previewFields = previewDialog ~ ".fields";
enum previewName = previewDialog ~ ".name";
enum previewStatus = previewDialog ~ ".status";
enum previewClip = previewDialog ~ ".clip";
enum previewGrid = previewDialog ~ ".grid";
enum previewSolo = previewDialog ~ ".solo";
enum previewSound = previewDialog ~ ".sound";
enum previewLoop = previewDialog ~ ".loop";
enum previewPlay = previewDialog ~ ".play";
enum previewStop = previewDialog ~ ".stop";
enum previewFrame = previewDialog ~ ".frame";
enum previewLoad = previewDialog ~ ".load";
enum surfaceFlow = previewDialog ~ ".flow";
enum surfaceName = previewDialog ~ ".material-name";
enum surfaceColor = previewDialog ~ ".color";
enum surfaceSection = previewDialog ~ ".section";
enum surfaceOutput = previewDialog ~ ".output";
enum surfaceChoose = previewDialog ~ ".choose-texture";
enum surfaceTexture = previewDialog ~ ".texture";
enum surfaceRoughness = previewDialog ~ ".roughness";
enum surfaceMetallic = previewDialog ~ ".metallic";
enum surfaceGain = previewDialog ~ ".gain";
enum surfaceSave = previewDialog ~ ".save";
enum surfaceCopy = previewDialog ~ ".copy";
enum previewReset = previewDialog ~ ".reset";

/// The column the Domain Modeler's live viewport covers.
enum modelerSurfaceIdentifier = "designer.modeler.surface";
enum modelerAddButtonIdentifier = "designer.modeler.add";
enum modelerAddDialogIdentifier = "designer.dialog.modeler-add";
enum modelerAddKindsIdentifier = "designer.dialog.modeler-add.kinds";
enum modelerAddNameIdentifier = "designer.dialog.modeler-add.name";
enum modelerAddXIdentifier = "designer.dialog.modeler-add.x";
enum modelerAddYIdentifier = "designer.dialog.modeler-add.y";
enum modelerAddZIdentifier = "designer.dialog.modeler-add.z";
enum modelerAddWidthIdentifier = "designer.dialog.modeler-add.width";
enum modelerAddHeightIdentifier = "designer.dialog.modeler-add.height";
enum modelerAddFileIdentifier = "designer.dialog.modeler-add.file";
enum modelerAddBrowseIdentifier = "designer.dialog.modeler-add.browse";
enum modelerAddHintIdentifier = "designer.dialog.modeler-add.hint";
enum modelerAddErrorIdentifier = "designer.dialog.modeler-add.error";
enum modelerSelectToolIdentifier = "designer.modeler.tool.select";
enum modelerMoveToolIdentifier = "designer.modeler.tool.move";
enum modelerRotateToolIdentifier = "designer.modeler.tool.rotate";
enum modelerRoomToolIdentifier = "designer.modeler.tool.room";
enum modelerScaleToolIdentifier = "designer.modeler.tool.scale";
/// Snapping of Move and Rotate drags: a toggle and an editable step for each.
enum modelerSnapGridIdentifier = "designer.modeler.snap.grid";
enum modelerSnapGridSizeIdentifier = "designer.modeler.snap.grid-size";
enum modelerSnapAngleIdentifier = "designer.modeler.snap.angle";
enum modelerSnapAngleStepIdentifier = "designer.modeler.snap.angle-step";
enum modelerFrameIdentifier = "designer.modeler.frame";
/// The Domain Modeler's view slider, from 0 (2D) to 100 (3D).
enum modelerDimensionIdentifier = "designer.modeler.dimension";
enum modelerDimensionLabelIdentifier = "designer.modeler.dimension.label";
/// Switches the viewport between the editor view and the game's camera, and the window shape it previews.
enum modelerGameCameraIdentifier = "designer.modeler.game-camera";
enum modelerGameFrameIdentifier = "designer.modeler.game-frame";
enum modelerDuplicateIdentifier = "designer.modeler.duplicate";
enum modelerDeleteIdentifier = "designer.modeler.delete";
enum ulong modelerAddEmpty = 1;
enum ulong modelerAddBox = 2;
enum ulong modelerAddSphere = 3;
enum ulong modelerAddCylinder = 4;
enum ulong modelerAddPlane = 5;
enum ulong modelerAddDirectionalLight = 6;
enum ulong modelerAddPointLight = 7;
enum ulong modelerAddCamera = 8;
enum ulong modelerAddPrefabGroup = 9;
/// "Mesh / 3D Asset": a model file chosen in the Add dialog.
enum ulong modelerAddAssetFile = 10;
enum ulong modelerAddShapeGroup = 11;
enum ulong modelerAddLightGroup = 12;
/// Shown, disabled, under "Prefab" when the project has no prefabs.
enum ulong modelerAddNoPrefabs = 13;
enum ulong modelerAddBasicGroup = 14;
enum ulong modelerAddAssetGroup = 15;
enum ulong modelerAddDomainGroup = 16;
enum ulong modelerAddGameplayDomain = 17;
enum ulong modelerAddMenuDomain = 18;
enum ulong modelerAddNewPrefab = 19;
enum ulong modelerAddWorld2D = 20;
enum ulong modelerAddQuad2D = 21;
enum ulong modelerAddAudioSource = 22;
enum ulong modelerAddPhysicsGroup = 23;
enum ulong modelerAddStaticBody = 24;
enum ulong modelerAddDynamicBody = 25;
enum ulong modelerAddStaticFloor = 26;
enum ulong modelerAddFallingCrate = 27;
enum ulong modelerAddTiles = 29;
enum ulong modelerAddSelection = 28;
enum ulong modelerAddWorld3D = 30;
enum ulong modelerAddPrefabBase = 1_000;
/// Model files the "Mesh / 3D Asset…" browser offers and the Domain Modeler can mount.
immutable string[] modelerAssetExtensions = [".glb", ".gltf", ".x3d", ".obj", ".fbx"];

enum scriptDetailsIdentifier = "designer.script.details";
enum scriptEditorIdentifier = "designer.script.editor";
enum scriptListIdentifier = "designer.script.list";
enum scriptSuggestionsIdentifier = "designer.script.suggestions";
enum scriptHintIdentifier = "designer.script.hint";
enum scriptDefinitionIdentifier = "designer.script.definition";
enum scriptUsesIdentifier = "designer.script.uses";
enum scriptStatusIdentifier = "designer.script.status";
enum scriptSettingsIdentifier = "designer.script.settings";
enum scriptSearchIdentifier = "designer.script.search";
enum scriptSearchRunIdentifier = "designer.script.search.run";
enum scriptSearchStatusIdentifier = "designer.script.search.status";
enum scriptSearchListIdentifier = "designer.script.search.list";
enum scriptHandlerDefinitionIdentifier = "designer.script.handler.definition";
enum scriptNewIdentifier = "designer.script.new";
enum scriptBuildCreateIdentifier = "designer.script.create-build";
enum scriptSaveIdentifier = "designer.script.save";
enum scriptBreakpointIdentifier = "designer.script.breakpoint";
enum scriptBreakpointsIdentifier = "designer.script.breakpoints";
enum scriptRegistrationIdentifier = "designer.script.registration";
enum scriptHandlerNameIdentifier = "designer.script.handler.name";
enum scriptHandlerRegisterIdentifier = "designer.script.handler.register";
enum scriptHandlerListIdentifier = "designer.script.handler.list";
enum scriptHandlerUnregisterIdentifier = "designer.script.handler.unregister";
enum scriptHandlerStatusIdentifier = "designer.script.handler.status";
enum scriptAttachTargetIdentifier = "designer.script.attach.target";
enum scriptAttachIdentifier = "designer.script.attach.add";
enum scriptAttachedListIdentifier = "designer.script.attach.list";
enum scriptDetachIdentifier = "designer.script.attach.remove";
enum scriptAttachStatusIdentifier = "designer.script.attach.status";
enum scriptArtifactRowIdentifier = "designer.script.artifact.row";
enum scriptArtifactIdentifier = "designer.script.artifact";
enum scriptEntryClassIdentifier = "designer.script.artifact.class";
enum scriptApiListIdentifier = "designer.script.api.list";
enum scriptApiRequestIdentifier = "designer.script.api.request";
enum scriptApiRemoveIdentifier = "designer.script.api.remove";
enum scriptApiAllowIdentifier = "designer.script.api.allow";
enum scriptApiStatusIdentifier = "designer.script.api.status";
enum scriptNewDialogIdentifier = "designer.dialog.script-new";
enum scriptNewNameIdentifier = "designer.dialog.script-new.name";
enum scriptNewLanguageIdentifier = "designer.dialog.script-new.language";
enum scriptNewLocationIdentifier = "designer.dialog.script-new.location";
enum scriptNewErrorIdentifier = "designer.dialog.script-new.error";
enum scriptPolicyIdentifier = "designer.script.policy";
enum scriptTrustTabsIdentifier = "designer.script.trust.tabs";
enum scriptTrustGameTabIdentifier = "designer.script.trust.game";
enum scriptTrustModTabIdentifier = "designer.script.trust.mods";
enum scriptTrustEmbeddedTabIdentifier = "designer.script.trust.embedded";
enum scriptTrustContextIdentifier = "designer.script.trust.context";
enum scriptRuntimeWasm = "wasm";
enum scriptRuntimeJavaScript = "javascript";
enum scriptRuntimePython = "python";
enum scriptRuntimeJava = "java";
enum scriptGameSelectorIdentifier = "designer.script.game.selector";
enum scriptGameMatrixIdentifier = "designer.script.game.matrix";
enum scriptGameMatrixEmptyIdentifier = "designer.script.game.matrix.empty";
enum scriptModAccessIdentifier = "designer.script.mod.access";
enum scriptModFilesystemIdentifier = "designer.script.mod.filesystem";
enum scriptModNetworkIdentifier = "designer.script.mod.network";
enum scriptModApiSceneIdentifier = "designer.script.mod.api.scene";
enum scriptModApiUiIdentifier = "designer.script.mod.api.ui";
enum scriptModApiInputIdentifier = "designer.script.mod.api.input";
enum scriptModApiPhysicsIdentifier = "designer.script.mod.api.physics";
enum scriptModApiAudioIdentifier = "designer.script.mod.api.audio";
enum scriptModNativeIdentifier = "designer.script.mod.native";
enum scriptModShaderIdentifier = "designer.script.mod.shaders";
enum scriptEmbeddedEnabledIdentifier = "designer.script.embedded.enabled";
enum scriptEmbeddedNetworkIdentifier = "designer.script.embedded.network";
enum scriptEmbeddedFilesIdentifier = "designer.script.embedded.filesystem";
enum scriptEmbeddedNativeIdentifier = "designer.script.embedded.native";
enum scriptEmbeddedOriginIdentifier = "designer.script.embedded.origin";
enum scriptEmbeddedAllowIdentifier = "designer.script.embedded.allow";
enum scriptEmbeddedDenyIdentifier = "designer.script.embedded.deny";
enum scriptEmbeddedClearIdentifier = "designer.script.embedded.clear";
enum ulong scriptModAccessUntrusted = 1;
enum ulong scriptModAccessSandbox = 2;
enum ulong scriptModAccessAllowed = 3;
enum ulong scriptModFilesystemNone = 1;
enum ulong scriptModFilesystemDataDir = 2;
enum ulong scriptModFilesystemReadOnly = 3;
enum openProjectOnNewAddIdentifier = "designer.settings.open-project-on-new-add";
enum naturalScrollingIdentifier = "designer.settings.natural-scrolling";
enum packagingToolsIdentifier = "designer.settings.packaging-tools";
enum designerUiRootIdentifier = "designer.ui.ui-root";
enum designerBackgroundIdentifier = "designer.ui.background";
enum designerChooseBackgroundIdentifier = "designer.ui.background.choose";
enum designerClearBackgroundIdentifier = "designer.ui.background.clear";
enum designerAmbientSoundField = "designer.ui.ambient-sound";
enum designerAmbientIntervalRow = "designer.ui.ambient-sound.interval";
enum designerAmbientMinField = "designer.ui.ambient-sound.min";
enum designerAmbientMaxField = "designer.ui.ambient-sound.max";

/// Identifier of a game-script runtime toggle, or one of its permission checkboxes.
string scriptGameControl(string runtime, string permission = null)
{
    string identifier = "designer.script.game." ~ runtime;
    if (permission.length != 0)
    {
        identifier ~= "." ~ permission;
    }
    return identifier;
}

/// Identifier of a language column header in the Project / Game capability matrix.
string scriptGameHeaderControl(string runtime)
{
    return "designer.script.game." ~ runtime ~ ".header";
}

/// Identifier of a capability matrix cell container for one language and permission.
string scriptGameCellControl(string runtime, string permission)
{
    return "designer.script.game." ~ runtime ~ "." ~ permission ~ ".cell";
}

/// Script Editor syntax colors for the dark Designer theme. False for text that keeps the style's color.
bool scriptTokenColor(ScriptToken.Kind kind, out UiColor color)
{
    final switch (kind)
    {
        case ScriptToken.Kind.other:
            return false;
        case ScriptToken.Kind.keyword:
            color = UiColor(0.78f, 0.57f, 0.96f, 1);
            return true;
        case ScriptToken.Kind.comment:
            color = UiColor(0.50f, 0.56f, 0.62f, 1);
            return true;
        case ScriptToken.Kind.stringLiteral:
            color = UiColor(0.62f, 0.84f, 0.52f, 1);
            return true;
        case ScriptToken.Kind.number:
            color = UiColor(0.96f, 0.70f, 0.42f, 1);
            return true;
        case ScriptToken.Kind.typeName:
            color = UiColor(0.44f, 0.76f, 0.96f, 1);
            return true;
    }
}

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
UiControlDescription designerWorkspace(UiControlDescription projectsBody)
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
        children: [projectsPage, designerPage(), modelerPage(), flowPage(), scriptPage(), inputPage(), settingsPage()],
    };
    UiControlDescription workspace = {
        kind: UiControlKind.column,
        identifier: "designer.workspace",
        placement: fill(),
        children: [moduleBar(), runBar(), stack],
    };
    return workspace;
}

UiControlDescription assetReferencesDialog()
{
    auto report = statusField(assetReport, "");
    report.minHeight = 260;
    report.placement = fill();
    report.textField.maxLines = 0;
    report.accessibilityName = "Resource references and proposed changes";
    UiControlDescription actions = {
        kind: UiControlKind.row,
        gap: 6,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            designerButton(assetFind, "Find references", "Search project resources"),
            designerButton(assetMove, "Preview move", "Preview a move or rename"),
            designerButton(assetDelete, "Preview delete", "Check whether the file can be deleted"),
            designerButton(assetApply, "Apply", "Confirm the previewed change"),
            designerButton(assetUndo, "Undo", "Undo the asset change"),
            designerButton(assetRedo, "Redo", "Redo the asset change"),
        ],
    };
    UiControlDescription page = {
        kind: UiControlKind.modal, identifier: assetsPageIdentifier, minWidth: 780,
        modalBody: [
            statusField(assetQuery, ""),
            designerField(assetDestination, "Move or rename to an existing folder", "asset/icons/start.png"),
            actions, report,
        ],
    };
    page.placement.absolute = true;
    page.modal.title = "Entity resource references";
    page.modal.blocking = true;
    page.modal.dimBackground = true;
    page.modal.acquireFocus = true;
    page.modal.contentSized = true;
    page.modalActions = [UiModalActionDescription(modelerAddCancelAction, "Close", false, true, true)];
    return page;
}

private UiControlDescription designerPage()
{
    UiControlDescription[] paletteRows;
    foreach (pair; [[0, 1], [2, 3], [4, 5]])
    {
        UiControlDescription paletteRow = {
            kind: UiControlKind.row,
            gap: 2,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            children: [
                designerButton(designerToolPrefix ~ paletteKinds[pair[0]], kindLabel(paletteKinds[pair[0]]),
                    "Add a " ~ kindLabel(paletteKinds[pair[0]]).toLower ~ " to the selected row or column"),
                designerButton(designerToolPrefix ~ paletteKinds[pair[1]], kindLabel(paletteKinds[pair[1]]),
                    "Add a " ~ kindLabel(paletteKinds[pair[1]]).toLower ~ " to the selected row or column"),
            ],
        };
        paletteRows ~= paletteRow;
    }
    paletteRows ~= designerButton(designerAddImage, "Image", "Add an image");
    UiControlDescription controlsTitle = wrappedLabel("designer.ui.tree.title", "Controls");
    auto clear = designerButton(clearControls, "Clear selection", "Clear selected controls (Esc)");
    UiControlDescription tree = {
        kind: UiControlKind.collection,
        identifier: designerTreeIdentifier,
        placement: fill(),
        accessibilityName: "Controls of the interface",
        minHeight: 120,
    };
    tree.collection.allowEmpty = true;
    tree.collection.multiple = true;
    tree.collection.emptyText = "Choose or create an interface file.";
    tree.collection.tree = true;
    UiControlDescription palette = sideColumn("designer.ui.palette", "Palette",
        paletteRows ~ [controlsTitle, tree, clear], 264);
    palette.padding = 6;
    palette.gap = 4;

    UiControlDescription file = {
        kind: UiControlKind.dropdown,
        identifier: designerFileIdentifier,
        accessibilityName: "Interface file",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    file.dropdownKind = UiDropdownKind.select;
    file.allowEmptySelection = true;
    designerControl(file);
    UiControlDescription newButton = designerButton(designerNewIdentifier, "New", "Create an interface file");
    newButton.placement.width = UiSize(UiSizeMode.content);
    newButton.minWidth = 64;
    UiControlDescription renameButton = designerButton(designerRenameIdentifier, "Rename",
        "Rename this interface file");
    renameButton.placement.width = UiSize(UiSizeMode.content);
    renameButton.minWidth = 72;
    UiControlDescription deleteButton = designerButton(designerDeleteInterfaceIdentifier, "Delete",
        "Delete this interface file");
    deleteButton.placement.width = UiSize(UiSizeMode.content);
    deleteButton.minWidth = 68;
    auto sounds = designerButton(soundsButton, "Sounds", "Create or import a sound effect");
    sounds.placement.width = UiSize(UiSizeMode.content);
    UiControlDescription startup = checkbox(designerStartupIdentifier, "Show at startup");
    startup.accessibilityName = "Show this interface when the game starts";
    smallText(startup);
    startup.placement.vertical = UiAlignment.center;
    startup.placement.alignVertical = true;
    auto clearMissing = designerButton(designerClearMissingStartup, "Clear missing startup",
        "Remove the startup choice for a missing interface");
    clearMissing.placement.width = UiSize(UiSizeMode.content);
    clearMissing.visible = false;
    UiControlDescription showHidden = checkbox(designerShowHiddenIdentifier, "Show hidden");
    showHidden.accessibilityName = "Show the controls the file hides";
    smallText(showHidden);
    showHidden.placement.vertical = UiAlignment.center;
    showHidden.placement.alignVertical = true;
    UiControlDescription fileRow = {
        kind: UiControlKind.row,
        identifier: "designer.ui.file-row",
        gap: 4,
        hasPaddingInsets: true,
        paddingInsets: UiInsets(4, 4, 4, 0),
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [file, newButton, renameButton, deleteButton, sounds, startup, clearMissing, showHidden],
    };
    // The canvas draws into this label's image, over the status text, so dropdown lists and
    // dialogs open over the canvas like over any other control.
    UiControlDescription canvasImage = {
        kind: UiControlKind.label,
        identifier: designerCanvasImageIdentifier,
        accessibilityName: "Interface preview",
        hasAcceptsInput: true,
        acceptsInput: false,
        // A Sulfur label shows only its text unless told otherwise, so without this the image
        // handed to it is never drawn.
        hasContentLayout: true,
        contentLayout: UiContentLayout.imageOnly,
    };
    canvasImage.placement.absolute = true;
    canvasImage.placement.width = UiSize(UiSizeMode.percent, 100);
    canvasImage.placement.height = UiSize(UiSizeMode.percent, 100);
    UiControlDescription surface = {
        kind: UiControlKind.column,
        identifier: designerCanvasIdentifier,
        placement: fill(),
        children: [
            wrappedLabel(designerCanvasStatusIdentifier, "Open a project to edit its interface."),
            canvasImage,
        ],
    };
    UiControlDescription languages = {
        kind: UiControlKind.dropdown,
        identifier: languageSelector,
        dropdownKind: UiDropdownKind.select,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    UiControlDescription languageRow = {
        kind: UiControlKind.row,
        identifier: "designer.ui.language-row",
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [languages, designerButton(languageExtract, "Extract text", "Update the project translation catalog"),
            designerButton(languageManage, "Languages", "Edit every language and message of the project")],
    };
    UiControlDescription canvas = {
        kind: UiControlKind.column,
        identifier: "designer.ui.canvas-column",
        padding: 0,
        gap: 4,
        placement: fill(),
        children: [fileRow, languageRow, surface],
    };

    UiControlDescription background = wrappedLabel(designerBackgroundIdentifier, "Screen background");
    designerLabel(background);
    UiControlDescription backgroundActions = {
        kind: UiControlKind.row,
        identifier: "designer.ui.background.actions",
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            designerButton(designerChooseBackgroundIdentifier, "Choose image", "Choose a screen background image"),
            designerButton(designerClearBackgroundIdentifier, "Clear", "Clear the screen background"),
        ],
    };
    auto ambientSound = select(designerAmbientSoundField, "Ambient sound");
    ambientSound.identifier = designerAmbientSoundField ~ ".group";
    auto ambientInterval = pair(designerAmbientIntervalRow,
        designerField(designerAmbientMinField, "Min (s)", "5"),
        designerField(designerAmbientMaxField, "Max (s)", "15"));
    ambientInterval.visible = false;
    UiControlDescription selection = wrappedLabel(designerSelectionIdentifier, "No control selected.");
    UiControlDescription size = wrappedLabel(designerSizeIdentifier, "");
    designerLabel(size);
    size.visible = false;
    designerLabel(selection);
    UiControlDescription location = wrappedLabel(designerUiRootIdentifier, "Open a project to edit its interface.");
    designerLabel(location);
    UiControlDescription problem = inspectorMessage(designerProblemIdentifier, "Problem");
    UiControlDescription order = {
        kind: UiControlKind.row,
        identifier: "designer.ui.order",
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            designerButton(designerMoveUpIdentifier, "Move up", "Move the control up (Alt+Up)"),
            designerButton(designerMoveDownIdentifier, "Move down", "Move the control down (Alt+Down)"),
        ],
    };
    UiControlDescription actions = {
        kind: UiControlKind.row,
        identifier: "designer.ui.actions",
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            designerButton(designerDuplicateIdentifier, "Duplicate", "Duplicate the control (Ctrl+D)"),
            designerButton(designerDeleteIdentifier, "Delete", "Delete the control (Delete)"),
        ],
    };
    UiControlDescription spacer = {
        kind: UiControlKind.pane,
        identifier: "designer.ui.inspector.spacer",
        placement: fill(),
    };
    UiControlDescription appearance = {
        kind: UiControlKind.row,
        identifier: "designer.ui.appearance",
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            designerButton(typographyButton, "Typography", "Edit font, weight, size and text color"),
            designerButton(layoutButton, "Layout", "Edit dimensions, alignment, spacing and padding"),
        ],
    };
    UiControlDescription preview = {
        kind: UiControlKind.dropdown,
        identifier: buttonStatePreview,
        dropdownKind: UiDropdownKind.select,
        selectedItemId: 1,
        accessibilityName: "Preview button state on canvas",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    designerControl(preview);
    foreach (index, label; buttonStateLabels)
    {
        preview.dropdownItems ~= UiDropdownItem(index + 1, 0, index + 1, label);
    }
    UiControlDescription buttonStyle = {
        kind: UiControlKind.row,
        identifier: buttonStyleRow,
        visible: false,
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            designerButton(buttonStyleEdit, "Button style", "Edit fill, border and caption colors"),
            preview,
        ],
    };
    auto action = select(buttonActionField, "Click action");
    action.identifier = buttonActionField ~ ".group";
    action.children[0].identifier = actionCaption;
    UiControlDescription steps = {
        kind: UiControlKind.row,
        identifier: actionTools,
        visible: false,
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            designerButton(actionPrevious, "<", "Previous click action"),
            designerButton(actionNext, ">", "Next click action"),
            designerButton(actionAdd, "+ Add", "Add a click action"),
            designerButton(actionEarlier, "Up", "Run this action earlier"),
            designerButton(actionLater, "Down", "Run this action later"),
        ],
    };
    foreach (index, width; [34, 34, 56, 40, 56])
        steps.children[index].placement.width = UiSize(UiSizeMode.fixed, width);
    action.visible = false;
    auto actionTarget = select(buttonActionTargetField, "Target");
    actionTarget.identifier = buttonActionTargetField ~ ".group";
    actionTarget.visible = false;
    auto actionValue = designerField(buttonActionValueField, "Value", "true, false, number or text");
    actionValue.identifier = buttonActionValueField ~ ".group";
    actionValue.visible = false;
    auto textFieldGroup = designerField(designerTextField, "Text", "Label, button or placeholder text");
    textFieldGroup.identifier = designerTextField ~ ".group";
    UiControlDescription imageSourceLabel = wrappedLabel(designerImageSourceIdentifier, "");
    designerLabel(imageSourceLabel);
    UiControlDescription imagePositionLabel = wrappedLabel(designerImagePositionIdentifier, "");
    designerLabel(imagePositionLabel);
    UiControlDescription imageSource = {
        kind: UiControlKind.column,
        identifier: designerImageGroupIdentifier,
        visible: false,
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            imageSourceLabel,
            imagePositionLabel,
            designerButton(designerReplaceImageIdentifier, "Replace image",
                "Replace this image with another supported image file"),
        ],
    };
    auto bindingFieldGroup = designerField(designerBindingField, "Binding", "type:property, setting:id, script:name");
    bindingFieldGroup.identifier = designerBindingField ~ ".group";
    auto visible = checkbox(designerVisibleIdentifier, "Visible");
    visible.accessibilityName = "Visible in Player";
    visible.visible = false;
    auto flagChoices = [UiDropdownItem(1, 0, 1, "Mixed"), UiDropdownItem(2, 0, 2, "Yes"),
        UiDropdownItem(3, 0, 3, "No")];
    UiControlDescription common = {
        kind: UiControlKind.column, identifier: groupFlags, visible: false,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)), gap: 4,
        children: [labeledDropdown(groupVisible, "Visible", "Visible on screen", flagChoices, 1),
            labeledDropdown(groupEnabled, "Enabled", "Enabled for interaction", flagChoices, 1)]
    };
    UiControlDescription inspector = sideColumn("designer.ui.inspector", "Property Inspector", [
        location,
        background,
        backgroundActions,
        ambientSound,
        ambientInterval,
        selection,
        size,
        visible,
        common,
        designerField(designerIdentifierField, "Identifier", "Control identifier"),
        textFieldGroup,
        pair("designer.ui.theme.names", designerField(themeNameField, "Screen theme", "Theme name"),
            designerField(themeVariantField, "Variant", "Type default")),
        pair("designer.ui.theme.actions", designerButton(themeApply, "Apply", "Use this theme on the screen and this variant on the selected control"),
            designerButton(themePublish, "Publish style", "Create or update the shared style from this control’s local values")),
        designerButton(themeReset, "Reset local style", "Clear local style, state artwork, padding and gap"),
        wrappedLabel(themeSummary, "Using built-in defaults."),
        wrappedLabel(languageStatus, "Localization"),
        designerField(languageName, "Locale", "en, fr-CA, ja, ar"),
        designerField(languageDefault, "Default", "Fallback locale"),
        designerField(languageKey, "Message key", "Extract text to bind this label"),
        designerField(languageValue, "Translation", "Text or plural forms as JSON"),
        designerField(languageArguments, "Arguments", "Named values as JSON, including count"),
        designerField(languageFonts, "Fonts", "Ordered font resource array (JSON)"),
        designerField(languageAssets, "Assets", "Resource overrides (JSON)"),
        pair("designer.ui.translation.actions",
            designerButton(languageSave, "Save translation", "Save the locale and selected message"),
            designerButton(languageFind, "Show in list", "Open this message in the list of translations")),
        imageSource,
        appearance,
        pair("designer.ui.motionRow", designerButton(motionButton, "Motion", "Edit motion for this control"),
            designerButton(motionPreview, "Preview", "Play or stop all motion on this screen")),
        buttonStyle,
        action,
        steps,
        actionTarget,
        actionValue,
        bindingFieldGroup,
        problem,
        spacer,
        order,
        actions,
        verticalScrollbar("designer.ui.inspector.scrollbar"),
    ], 252);
    inspector.padding = 6;
    inspector.gap = 4;
    inspector.overflow = UiOverflow.scroll;
    return page(designerPageIdentifier, "UI Designer", [palette, canvas, inspector]);
}

/// Keep captions visually distinct from the fields below them.
private void designerLabel(ref UiControlDescription label)
{
    inspectorLabel(label, 22);
    label.style.states[0].paddingY = 2;
}

/// Small text without a label's usual box and padding, which leave too little of a narrow column.
private void inspectorLabel(ref UiControlDescription label, double height)
{
    smallText(label);
    label.style.variant = UiStyleVariant.flat;
    label.style.states[0].fields |= UiStyleField.padding | UiStyleField.minSize;
    label.style.states[0].paddingX = 4;
    label.style.states[0].minHeight = height;
}

/// Small read-only text over several lines. A label draws its text on one line and cuts off the rest.
private UiControlDescription inspectorMessage(string identifier, string accessibilityName, double height = 112)
{
    UiControlDescription message = {
        kind: UiControlKind.textField,
        identifier: identifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fixed, height)),
        accessibilityName: accessibilityName,
    };
    message.textField.multiline = true;
    message.textField.readOnly = true;
    inspectorLabel(message, 22);
    return message;
}

/// A status message as read-only text, so that all of it can be selected and copied.
UiControlDescription statusField(string identifier, string text)
{
    UiControlDescription status = {
        kind: UiControlKind.textField,
        identifier: identifier,
        text: text,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Status",
        hasStyle: true,
    };
    status.textField.multiline = true;
    status.textField.readOnly = true;
    status.textField.maxLines = 4;
    status.style.variant = UiStyleVariant.flat;
    return status;
}

/// Use the same height for the file selector, buttons and text inputs on the UI Designer page.
private void designerControl(ref UiControlDescription control)
{
    compactField(control);
    control.placement.height = UiSize(UiSizeMode.fixed, 34);
}

private UiControlDescription designerButton(string identifier, string text, string description)
{
    auto button = actionButton(identifier, text);
    button.accessibilityName = description;
    button.placement.width = UiSize(UiSizeMode.fill, 1);
    designerControl(button);
    return button;
}

/// Keep the label above the input so both have the full width of the narrow inspector.
private UiControlDescription designerField(string identifier, string name, string placeholder)
{
    auto group = field(identifier, name, placeholder);
    group.gap = 2;
    designerLabel(group.children[0]);
    group.children[0].placement.width = UiSize(UiSizeMode.fill, 1);
    designerControl(group.children[1]);
    return group;
}

private UiControlDescription select(string identifier, string label)
{
    auto group = designerField(identifier, label, null);
    auto input = &group.children[1];
    input.kind = UiControlKind.dropdown;
    input.dropdownKind = UiDropdownKind.select;
    return group;
}

UiControlDescription[] buttonStyleFields()
{
    auto variant = select(buttonStyleVariant, "Base style");
    foreach (index, name; ["Standard", "Primary", "Destructive", "Flat", "Pill", "Circular"])
    {
        variant.children[1].dropdownItems ~= UiDropdownItem(index + 1, 0, index + 1, name);
    }
    UiControlDescription[] body = [variant];
    UiControlDescription row = {
        kind: UiControlKind.row,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    enum headings = ["Fill", "Border / ring", "Text"];
    foreach (title; ["Preview"] ~ headings ~ ["SVG skin"])
    {
        auto heading = wrappedLabel(null, title);
        designerLabel(heading);
        row.children ~= heading;
    }
    auto space = wrappedLabel(null, "");
    space.placement.width = UiSize(UiSizeMode.fixed, 64);
    row.children ~= space;
    body ~= row;
    foreach (index, state; buttonStates)
    {
        string prefix = buttonStylePrefix ~ state ~ ".";
        auto sample = designerButton(prefix ~ "sample", buttonStateLabels[index], buttonStateLabels[index]);
        sample.hasAcceptsInput = true;
        sample.acceptsInput = false;
        sample.hasFocusable = true;
        sample.focusable = false;
        sample.minWidth = 96;
        row.children = [sample];
        foreach (column, key; buttonColors)
        {
            string label = buttonStateLabels[index] ~ " " ~ headings[column];
            auto field = designerField(prefix ~ key, label, "Default");
            row.children ~= field.children[1];
        }
        row.children ~= designerButton(prefix ~ "skin", "Choose SVG", "Choose " ~ buttonStateLabels[index] ~ " skin");
        auto clear = designerButton(prefix ~ "clear", "Clear", "Clear " ~ buttonStateLabels[index] ~ " skin");
        clear.placement.width = space.placement.width;
        row.children ~= clear;
        body ~= row;
    }
    body ~= wrappedLabel(buttonStyleHint, "");
    body ~= designerButton(buttonStyleReset, "Restore defaults", "Reset the base style and all state colors");
    body ~= wrappedLabel(buttonStyleError, "");
    return body;
}

private UiControlDescription pair(string identifier, UiControlDescription left, UiControlDescription right)
{
    UiControlDescription row = {
        kind: UiControlKind.row,
        identifier: identifier,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [left, right],
    };
    return row;
}

UiControlDescription[] motionFields()
{
    auto repeat = select(motionRepeat, "Playback");
    foreach (index, name; ["Once", "Loop", "Back and forth", "Remove motion"])
    {
        repeat.children[1].dropdownItems ~= UiDropdownItem(index + 1, 0, index + 1, name);
    }
    return [
        wrappedLabel(motionDialog ~ ".hint",
            "Start and End are pixel offsets from the control's base position (+X right, +Y down). " ~
            "Drag Start or End on the canvas to adjust."),
        wrappedLabel(motionBase, ""),
        pair(motionDialog ~ ".start", designerField(motionStartX, "Start X offset (px)", "0"),
            designerField(motionStartY, "Start Y offset (px)", "0")),
        pair(motionDialog ~ ".end", designerField(motionEndX, "End X offset (px)", "0"),
            designerField(motionEndY, "End Y offset (px)", "0")),
        wrappedLabel(motionRange, ""),
        pair(motionDialog ~ ".time", designerField(motionDuration, "Seconds per trip", "1"), repeat),
        wrappedLabel(motionError, ""),
    ];
}

UiControlDescription[] layoutFields()
{
    UiControlDescription dimension(string identifier, string label)
    {
        auto mode = select(identifier, label);
        foreach (index, name; ["Content", "Fixed (px)", "Percent", "Fill (weight)"])
        {
            mode.children[1].dropdownItems ~= UiDropdownItem(index + 1, 0, index + 1, name);
        }
        return pair(identifier ~ ".row", mode, designerField(identifier ~ ".value", label ~ " value", "Auto"));
    }
    auto position = select(layoutInParent, "Alignment in parent");
    position.identifier = layoutInParent ~ ".group";
    return [
        dimension(layoutWidth, "Width"),
        dimension(layoutHeight, "Height"),
        pair(layoutPosition, designerField(layoutX, "X (px)", "0"),
            designerField(layoutY, "Y (px)", "0")),
        position,
        pair(layoutChildren, select(layoutHorizontal, "Children horizontally"),
            select(layoutVertical, "Children vertically")),
        pair(layoutSpacing, designerField(layoutGap, "Gap between children (px)", "0"),
            designerField(layoutPadding, "Padding (px)", "0")),
        pair(styleInsets, designerField(styleInsetX, "Content padding X (px)", "Inherit"),
            designerField(styleInsetY, "Content padding Y (px)", "Inherit")),
        wrappedLabel(layoutError, ""),
    ];
}

UiControlDescription[] soundFields()
{
    return [
        pair(soundDialog ~ ".presets", designerButton(soundBubble, "Bubbly click", "Generate a short gurgle"),
            designerButton(soundWhale, "Whale call", "Generate a two-second whale call")),
        designerButton(soundImport, "Import audio…", "Choose WAV, OGG, FLAC, Opus or MP3"),
        wrappedLabel(soundSource, ""),
        designerField(soundName, "Sound name", "Name without extension"),
        wrappedLabel(soundError, ""),
    ];
}

UiControlDescription[] typographyFields()
{
    UiControlDescription browse = designerButton(typographyBrowse, "Choose TTF", "Choose a TrueType font");
    browse.placement.width = UiSize(UiSizeMode.fixed, 116);
    browse.placement.vertical = UiAlignment.end;
    browse.placement.alignVertical = true;
    UiControlDescription fonts = {
        kind: UiControlKind.row,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [select(typographyFont, "Font"), browse],
    };
    UiControlDescription attributes = {
        kind: UiControlKind.row,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            select(typographyWeight, "Weight"),
            designerField(typographySize, "Size (px)", "Default"),
            designerField(typographyColor, "Text color", "#RRGGBB or #RRGGBBAA"),
        ],
    };
    auto midnight = designerButton(typographyMidnight, "Midnight blue", "Set the label background to #191970");
    midnight.placement.width = UiSize(UiSizeMode.fixed, 136);
    midnight.placement.vertical = UiAlignment.end;
    midnight.placement.alignVertical = true;
    return [
        fonts, attributes,
        pair(typographySurface, designerField(typographyBackground, "Label background", "Transparent"), midnight),
        designerButton(typographyReset, "Restore defaults", "Reset all four text properties"),
        wrappedLabel(typographyError, ""),
    ];
}

/// The language manager: the project's locales and every message of one of them.
UiControlDescription[] languageFields()
{
    // Beside a field and its label, a button or checkbox lines up with the field.
    static UiControlDescription low(UiControlDescription control)
    {
        control.placement.vertical = UiAlignment.end;
        control.placement.alignVertical = true;
        return control;
    }
    static UiControlDescription row(string name, UiControlDescription[] children)
    {
        UiControlDescription control = {
            kind: UiControlKind.row,
            identifier: languageDialog ~ name,
            gap: 8,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            children: children,
        };
        return control;
    }
    UiControlDescription rtl = checkbox(languageRtl, "Right to left");
    smallText(rtl);
    UiControlDescription untranslated = checkbox(languageUntranslated, "Only messages that need work");
    smallText(untranslated);
    UiControlDescription messages = {
        kind: UiControlKind.collection,
        identifier: languageMessages,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fixed, 160)),
        accessibilityName: "Messages",
    };
    messages.collection.allowEmpty = true;
    messages.collection.emptyText = "No messages. Use Extract text, or enter a key and its text below.";
    return [
        row(".locales", [select(languageLocale, "Language"), select(languageProjectDefault, "Project default"),
            designerField(languageNew, "New language", "fr-CA, ja, ar"),
            low(designerButton(languageAdd, "Add", "Add the language to the project")),
            low(designerButton(languageRemove, "Remove", "Remove the language and its translations"))]),
        row(".search", [designerField(languageFilter, "Find", "Key or text"), low(untranslated)]),
        wrappedLabel(languageSummary, ""),
        messages,
        wrappedLabel(languageMessage, ""),
        row(".selected", [designerField(languageMessageKey, "Message key", "menu.new_game"),
            designerField(languageText, "Translation", "Text or plural forms as JSON"),
            low(designerButton(languageGo, "Go to control", "Open the interface that shows this message"))]),
        row(".resources", [designerField(languageFontChain, "Fonts", "Ordered font list (JSON)"),
            designerField(languageAssetMap, "Assets", "Resource overrides (JSON)"),
            designerField(languageWidgets, "Built-in labels", `{"Cancel":"Annuler"}`), low(rtl)]),
        wrappedLabel(languageError, ""),
    ];
}

/// Controls of the Build panel, which takes the Property Inspector's place while a Build tool is open. A number of a
/// definition has the identifier `buildPrefix ~ "number." ~ key`, and a mesh `buildPrefix ~ "mesh." ~ part`.
enum buildPrefix = "designer.modeler.build.";

private UiControlDescription buildPanel()
{
    UiControlDescription input(string name, string description)
    {
        UiControlDescription control = {
            kind: UiControlKind.textField, identifier: buildPrefix ~ name,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)), accessibilityName: description,
        };
        compactField(control);
        return control;
    }
    UiControlDescription choice(string name, string description)
    {
        UiControlDescription control = {
            kind: UiControlKind.dropdown, dropdownKind: UiDropdownKind.select, identifier: buildPrefix ~ name,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)), accessibilityName: description,
        };
        compactField(control);
        return control;
    }
    UiControlDescription row(string name, string label, UiControlDescription[] controls)
    {
        auto made = inspectorRow(label, controls);
        made.identifier = buildPrefix ~ "row." ~ name;
        made.children[0].minWidth = made.children[0].maxWidth = label.length ? 82 : 0;
        return made;
    }
    UiControlDescription button(string name, string text, string description)
    {
        return modelerButton(buildPrefix ~ name, text, description);
    }
    UiControlDescription covered = checkbox(buildPrefix ~ "covered", "Ceiling");
    compactField(covered);
    UiControlDescription[] rows = [
        row("name", "Name", [input("name", "Name of the definition. Another name makes a copy.")]),
    ];
    foreach (field; buildFields)
        rows ~= row("number." ~ field.key, field.label, [input("number." ~ field.key, field.help)]);
    rows ~= [
        row("style", "Style", [choice("style", "Shape of the generated ground")]),
        row("covered", "", [covered]),
    ];
    foreach (part; buildParts)
        rows ~= row("mesh." ~ part, propertyDisplayName(part), [choice("mesh." ~ part, "Mesh of each " ~ part ~ " piece")]);
    rows ~= [
        row("color", "Color", [input("color", "#RRGGBB. A texture is multiplied by it.")]),
        row("roughness", "Roughness", [input("roughness", "0 for a mirror, 1 for a dull surface")]),
        row("texture", "Texture", [input("texture", "A file of the asset folder, or empty"),
            button("texture-choose", "…", "Choose a texture from the asset folder")]),
        row("texture-size", "Tile size", [input("texture-size", "Units that one copy of the texture covers")]),
    ];
    UiControlDescription settings = {
        kind: UiControlKind.column, identifier: buildPrefix ~ "settings", gap: 4, overflow: UiOverflow.scroll,
        placement: fill(), children: rows ~ verticalScrollbar(buildPrefix ~ "settings.scrollbar"),
    };
    UiControlDescription spacer = {
        kind: UiControlKind.pane, identifier: buildPrefix ~ "spacer", placement: fill(), visible: false,
    };
    auto panel = sideColumn(buildPrefix ~ "panel", "Build", [
        row("tool", "Tool", [choice("tool", "What to build (T)")]),
        row("mode", "Mode", [choice("mode", "What a press in the viewport does (M)")]),
        row("radius", "Radius", [input("radius", "Radius of the terrain brush")]),
        row("strength", "Strength", [input("strength", "How far one stroke moves the ground")]),
        row("definition", "Definition", [choice("definition", "Saved settings to generate from (B)")]),
        settings,
        spacer,
        row("save", "", [button("save", "Save", "Save the definition without using it"),
            button("seed", "New seed", "Choose another seed at random")]),
        row("again", "", [button("again", "Generate again", "Generate every use of this definition again")]),
        row("terrain", "", [button("apply", "Apply settings", "Give every terrain of this definition its look, scale and walk slope, and keep the sculpted heights"),
            button("import", "Heightmap…", "Replace the selected terrain's heights with a grayscale image, or add a terrain from it")]),
        wrappedLabel(buildPrefix ~ "status", ""),
        button("close", "Close Build", "Return to the Property Inspector (Esc)"),
    ], modelerInspectorWidth);
    panel.minWidth = modelerInspectorWidth;
    panel.padding = 8;
    panel.gap = 4;
    panel.visible = false;
    return panel;
}

private UiControlDescription modelerPage()
{
    UiControlDescription hierarchy = {
        kind: UiControlKind.collection,
        identifier: modelerHierarchyIdentifier,
        placement: fill(),
        accessibilityName: "Project hierarchy",
        minHeight: 160,
    };
    hierarchy.collection.allowEmpty = true;
    hierarchy.collection.emptyText = "Open a project to see its manifest, domains, prefabs, entities, and components.";
    hierarchy.collection.tree = true;
    hierarchy.collection.multiple = true;
    UiControlDescription addButton = {
        kind: UiControlKind.button,
        identifier: modelerAddButtonIdentifier,
        text: "+ Add",
        accessibilityName: "Add a domain, prefab, entity, or model",
    };
    useFlatMenuStyle(addButton);
    UiControlDescription hierarchyTitle = {
        kind: UiControlKind.label,
        identifier: "designer.modeler.hierarchy-column.title",
        text: "Hierarchy",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    UiControlDescription hierarchyHeader = {
        kind: UiControlKind.row,
        identifier: "designer.modeler.hierarchy-header",
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [hierarchyTitle, addButton],
    };
    UiControlDescription hierarchyColumn = sideColumn("designer.modeler.hierarchy-column", "",
        [hierarchyHeader,
            designerField(resourceSearch, "Find by resource", "Name, type or missing"),
            modelerButton(resourceNext, "Find next entity", "Find entities by resource name or type"), hierarchy], 320);
    UiControlDescription emptyButton = {
        kind: UiControlKind.button,
        identifier: modelerEmptyButtonIdentifier,
        text: "Add 3D scene",
        accessibilityName: "Add a scene that shows the objects of this prefab",
    };
    UiControlDescription empty = {
        kind: UiControlKind.column,
        identifier: modelerEmptyIdentifier,
        visible: false,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [inspectorMessage(modelerEmptyTextIdentifier, "Why nothing is shown", 40), emptyButton],
    };
    UiControlDescription surface = {
        kind: UiControlKind.column,
        identifier: modelerSurfaceIdentifier,
        placement: fill(),
        children: [
            wrappedLabel(modelerViewportIdentifier, "Open a project to model its domains."),
            empty,
        ],
    };
    UiControlDescription viewport = {
        kind: UiControlKind.column,
        identifier: "designer.modeler.viewport",
        placement: fill(),
        children: [snapToolbar(), surface, timelineControls()],
    };
    UiControlDescription entityName = {
        kind: UiControlKind.textField,
        identifier: modelerEntityIdentifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Entity",
    };
    entityName.textField.placeholder = "Entity name";
    compactField(entityName);
    UiControlDescription selection = wrappedLabel(modelerSelectionIdentifier,
        "Select a domain, prefab, entity, or component to inspect it.");
    inspectorLabel(selection, 22);
    UiControlDescription details = inspectorMessage(modelerDetailsIdentifier, "Details");
    UiControlDescription navigationPanel = {
        identifier: navPrefix ~ "panel", kind: UiControlKind.column, visible: false, gap: 3,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    foreach (i, key; navSettings)
    {
        UiControlDescription input = {
            kind: UiControlKind.textField, identifier: navPrefix ~ key,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        };
        compactField(input);
        navigationPanel.children ~= inspectorRow(
            ["Basis", "m/unit", "Cell", "Plane", "Radius", "Height", "Value"][i], [input]);
    }
    foreach (pair; [["Walk", "Block"], ["Cost", "Ceiling"], ["Link", "Unlink"], ["Start", "End"],
                    ["Undo stroke", "Cook & save"]])
    {
        UiControlDescription row = {
            kind: UiControlKind.row, gap: 2, placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        };
        foreach (label; pair) row.children ~= modelerButton(navPrefix ~ label, label, label);
        navigationPanel.children ~= row;
    }
    navigationPanel.children ~= wrappedLabel(navPrefix ~ "status", "Drag to paint a walkable region.");
    auto attach = modelerButton(entityAdd, "+ Add", "Add a component, load a file or link an entity");
    auto detach = modelerButton(entityRemove, "Remove component", "Remove the selected component");
    attach.visible = detach.visible = false;
    UiControlDescription mixer = modelerButton(modelerMixerIdentifier, "Audio mixer…",
        "Balance the game's audio groups while their sounds play");
    mixer.visible = false;
    UiControlDescription sceneView = modelerButton(modelerSceneViewIdentifier, "Show in game",
        "Show this scene in the game behind its screens, or stop showing it");
    sceneView.visible = false;
    UiControlDescription placeText = inspectorMessage(modelerPlaceTextIdentifier, "Why nothing shows this object", 92);
    UiControlDescription placeChoice = {
        kind: UiControlKind.dropdown,
        identifier: modelerPlaceChoiceIdentifier,
        dropdownKind: UiDropdownKind.select,
        visible: false,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Scene that shows this object",
    };
    compactField(placeChoice);
    UiControlDescription place = {
        kind: UiControlKind.column,
        identifier: modelerPlaceIdentifier,
        visible: false,
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [placeText, placeChoice, modelerButton(modelerPlaceButtonIdentifier, "Add 3D scene",
            "Put this object in a scene, so the Designer and the game show it")],
    };
    UiControlDescription artworkName = wrappedLabel(modelerArtworkNameIdentifier, "");
    inspectorLabel(artworkName, 22);
    UiControlDescription artworkPreview = {
        kind: UiControlKind.column,
        identifier: modelerArtworkPreviewIdentifier,
        visible: false,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    UiControlDescription artworkButtons = {
        kind: UiControlKind.row,
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            modelerButton(modelerArtworkChooseIdentifier, "Choose artwork", "Choose the image this entity shows"),
            modelerButton(spriteButton, "Clips", "Edit sprite animation clips"),
            modelerButton(modelerArtworkClearIdentifier, "Clear", "Show the plain quad again"),
        ],
    };
    UiControlDescription artwork = {
        kind: UiControlKind.column,
        identifier: modelerArtworkIdentifier,
        visible: false,
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [inspectorRow("Artwork", [artworkName]), artworkPreview, artworkButtons],
    };
    UiControlDescription colorField = {
        kind: UiControlKind.textField,
        identifier: modelerColorFieldIdentifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Color of this object only",
        accessibilityDescription: "#RRGGBB. Empty uses the shared material's color.",
        minWidth: 64,
    };
    colorField.textField.placeholder = "#RRGGBB";
    compactField(colorField);
    UiControlDescription colorSample = {
        kind: UiControlKind.button,
        identifier: modelerColorSampleIdentifier,
        accessibilityName: "Sample of the saved color",
        visible: false,
        placement: UiPlacement(UiSize(UiSizeMode.fixed, 22), UiSize(UiSizeMode.fixed, 22)),
    };
    compactField(colorSample);
    UiControlDescription colorNote = inspectorMessage(modelerColorNoteIdentifier, "What this color changes", 36);
    UiControlDescription color = {
        kind: UiControlKind.column,
        identifier: modelerColorIdentifier,
        visible: false,
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [inspectorRow("Color", [colorField, colorSample]), colorNote,
            modelerButton(modelerColorClearIdentifier, "Use shared color",
                "Remove this object's own color and show the shared material again")],
    };
    UiControlDescription camera = {
        kind: UiControlKind.column,
        identifier: modelerCameraIdentifier,
        visible: false,
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [inspectorMessage(modelerCameraNoteIdentifier, "Camera the game uses", 36),
            modelerButton(modelerCameraUseIdentifier, "Use in game",
                "Show this camera's scene in the game through this camera, or stop using it")],
    };
    UiControlDescription properties = {
        kind: UiControlKind.column,
        identifier: modelerPropertiesIdentifier,
        visible: false,
        gap: 4,
        overflow: UiOverflow.scroll,
        placement: fill(),
        children: [verticalScrollbar(modelerPropertiesIdentifier ~ ".scrollbar")],
    };
    UiControlDescription tools = {
        kind: UiControlKind.row,
        identifier: "designer.modeler.tools",
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            modelerButton(modelerSelectToolIdentifier, "Select", "Select tool (Q)"),
            modelerButton(modelerMoveToolIdentifier, "Move", "Move tool (W)"),
            modelerButton(modelerRotateToolIdentifier, "Rotate", "Rotate tool (E)"),
            modelerButton(modelerScaleToolIdentifier, "Scale", "Scale tool (R)"),
            modelerButton(modelerRoomToolIdentifier, "Build", "Build with pieces, walls, rooms, buildings and terrain (B)"),
        ],
    };
    // How 2D or 3D the viewport is: flat and front-on at 2D, a little depth and tilt at Mostly 2D,
    // a perspective view kept above the ground at Mostly 3D, and free orbiting at 3D.
    UiControlDescription dimension = {
        kind: UiControlKind.slider,
        identifier: modelerDimensionIdentifier,
        accessibilityName: "View from 2D to 3D",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        minimum: 0,
        maximum: 100,
        value: 100,
        tickCount: 4,
    };
    dimension.keyboardIncrement = 100.0 / 3;
    dimension.pageIncrement = 100.0 / 3;
    dimension.wheelIncrement = 100.0 / 3;
    UiControlDescription flatEnd = {kind: UiControlKind.label, text: "2D"};
    inspectorLabel(flatEnd, 22);
    UiControlDescription deepEnd = {kind: UiControlKind.label, text: "3D"};
    inspectorLabel(deepEnd, 22);
    UiControlDescription dimensionLabel = {
        kind: UiControlKind.label,
        identifier: modelerDimensionLabelIdentifier,
        text: modelerDimensionName(1),
        minWidth: 64,
        maxWidth: 64,
    };
    inspectorLabel(dimensionLabel, 22);
    UiControlDescription dimensionRow = inspectorRow("View", [flatEnd, dimension, deepEnd]);
    dimensionRow.identifier = "designer.modeler.dimension.row";
    dimensionRow.gap = 6;
    UiControlDescription dimensionNameRow = inspectorRow("", [dimensionLabel]);
    dimensionNameRow.identifier = "designer.modeler.dimension.stage";
    UiControlDescription gameFrame = {
        kind: UiControlKind.dropdown,
        identifier: modelerGameFrameIdentifier,
        dropdownKind: UiDropdownKind.select,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Window shape of the game camera preview",
    };
    compactField(gameFrame);
    UiControlDescription gameCameraRow = inspectorRow("Preview", [modelerButton(modelerGameCameraIdentifier,
        "Game camera", "Switch between the editor view and what the game's camera shows")]);
    gameCameraRow.identifier = "designer.modeler.game-camera.row";
    UiControlDescription gameFrameRow = inspectorRow("Window", [gameFrame]);
    gameFrameRow.identifier = "designer.modeler.game-frame.row";
    UiControlDescription actions = {
        kind: UiControlKind.row,
        identifier: "designer.modeler.actions",
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            modelerButton(modelerFrameIdentifier, "Frame", "Frame the selection (F)"),
            modelerButton(modelerDuplicateIdentifier, "Duplicate", "Duplicate the entity (Ctrl+D)"),
            modelerButton(modelerDeleteIdentifier, "Delete", "Delete the entity (Delete)"),
        ],
    };
    // Takes the free height, so the tool buttons sit at the bottom of the column, below everything
    // the Property Inspector shows.
    UiControlDescription inspectorSpacer = {
        kind: UiControlKind.pane,
        identifier: modelerInspectorSpacerIdentifier,
        placement: fill(),
    };
    UiControlDescription builtinNote = wrappedLabel(reimportNote,
        "Built-in shape with no source file.");
    inspectorLabel(builtinNote, 22);
    builtinNote.visible = false;
    UiControlDescription inspector = sideColumn("designer.modeler.inspector", "Property Inspector", [
        selection,
        inspectorRow("", [modelerButton(previewEntity, "Preview entity", "Inspect the selected entity and try its animation and sound"),
            modelerButton(tl ~ "toggle", "Timeline", "Edit animation tracks and sound cues")]),
        inspectorRow("", [modelerButton(reimportModel, "Reimport model…", "Review and refresh the selected scene resource")]),
        builtinNote,
        inspectorRow("Entity", [entityName]),
        attach,
        detach,
        inlineSelect(resourceList, "Assigned resources"),
        modelerButton(resourceInspect, "References…", "Inspect owners, move or rename"),
        modelerButton(resourceScreen, "Edit screen", "Open the assigned screen in UI Designer"),
        vectorRow("Position", [modelerXIdentifier, modelerYIdentifier, modelerZIdentifier]),
        vectorRow("Rotation°", [modelerRotationXIdentifier, modelerRotationYIdentifier,
            modelerRotationZIdentifier]),
        vectorRow("Scale", [modelerScaleXIdentifier, modelerScaleYIdentifier, modelerScaleZIdentifier]),
        place,
        artwork,
        color,
        camera,
        sceneView,
        modelerButton(editEffects, "Fog and post-processing", "Edit scene fog, occlusion, bloom, tone mapping and color"),
        modelerButton(editLight, "Light settings", "Edit the type, color, intensity, range and shadows of this light"),
        modelerButton(navPrefix ~ "toggle", "Paint navigation", "Paint a grid on the selected geometry"),
        navigationPanel,
        mixer,
        details,
        properties,
        inspectorSpacer,
        dimensionRow,
        dimensionNameRow,
        gameCameraRow,
        gameFrameRow,
        tools,
        actions,
    ], modelerInspectorWidth);
    inspector.minWidth = modelerInspectorWidth;
    inspector.padding = 8;
    inspector.gap = 4;
    hierarchyColumn.padding = 8;
    return page(modelerPageIdentifier, "Domain Modeler", [hierarchyColumn, viewport, inspector, buildPanel()]);
}

/// The narrowest Property Inspector whose transform fields still show an ordinary number whole.
enum double modelerInspectorWidth = 288;

/// The words of property key `key` as a readable name: "fixedDeltaNanoseconds" becomes
/// "Fixed delta nanoseconds". Words written in capitals, such as "URL" or "X", keep them.
string propertyDisplayName(string key)
{
    import std.array : join;
    import std.uni : isLower, isNumber, isUpper, toLower, toUpper;
    import std.utf : toUTF8, toUTF32;

    dstring text = key.toUTF32;
    dstring[] words;
    dstring word;
    foreach (index, letter; text)
    {
        if (letter == '_' || letter == '-' || letter == '.' || letter == ' ')
        {
            words ~= word;
            word = null;
            continue;
        }
        if (word.length != 0)
        {
            dchar previous = word[$ - 1];
            bool endsCapitals = isUpper(previous) && isUpper(letter) && index + 1 < text.length &&
                isLower(text[index + 1]);
            if ((isLower(previous) && (isUpper(letter) || isNumber(letter))) || endsCapitals)
            {
                words ~= word;
                word = null;
            }
        }
        word ~= letter;
    }
    words ~= word;
    string[] result;
    foreach (part; words)
    {
        if (part.length == 0)
        {
            continue;
        }
        if (result.length == 0)
        {
            part = toUpper(part[0]) ~ part[1 .. $];
        }
        else if (part.length > 1 && !isUpper(part[1]))
        {
            part = toLower(part[0]) ~ part[1 .. $];
        }
        result ~= part.toUTF8;
    }
    return result.length == 0 ? key : result.join(" ");
}

/// Splits `name` into lines of 12-point text at most `width` pixels wide, between words where it
/// can. A label shows one line only and ends a longer one with an ellipsis.
string[] propertyNameLines(string name, double width)
{
    import std.array : split;
    import std.utf : stride;

    double letterWidth(string letter)
    {
        enum narrow = " !'(),.:;I[]fijlrt|";
        enum wide = "%@MWmw";
        return narrow.indexOf(letter) >= 0 ? 5.5 : wide.indexOf(letter) >= 0 ? 12.5 :
            letter[0] >= 'A' && letter[0] <= 'Z' ? 9.5 : letter[0] < 0x80 ? 8 : 12.5;
    }
    double textWidth(string text)
    {
        double total = 0;
        for (size_t index; index < text.length; index += stride(text, index))
        {
            total += letterWidth(text[index .. index + stride(text, index)]);
        }
        return total;
    }
    string[] lines;
    string line;
    foreach (word; name.split)
    {
        if (line.length != 0 && textWidth(line ~ " " ~ word) > width)
        {
            lines ~= line;
            line = null;
        }
        line ~= (line.length == 0 ? "" : " ") ~ word;
        while (textWidth(line) > width)
        {
            size_t end = stride(line, 0);
            while (textWidth(line[0 .. end + stride(line, end)]) <= width)
            {
                end += stride(line, end);
            }
            lines ~= line[0 .. end];
            line = line[end .. $];
        }
    }
    return line.length == 0 && lines.length != 0 ? lines : lines ~ line;
}

/// The Property Inspector's editor for component property `key` holding `value`, as a column of
/// the property's readable name, on as many lines as it needs, and its inputs. `label` replaces
/// the name made from the key, and `choices` are the items of a dropdown. Number fields show
/// whole numbers without a fraction. Identifiers begin with `prefix` and `index`.
UiControlDescription componentPropertyEditor(size_t index, string key, const JSONValue value, PropertyEditor kind,
    string label = null, UiDropdownItem[] choices = null, string prefix = modelerPropertyPrefix)
{
    import bluelava.designer.json_text : compactJson;
    import std.conv : to;

    string shown = label.length != 0 ? label : propertyDisplayName(key);
    string keyDescription = "Property " ~ key;
    string identifier(size_t element = size_t.max)
    {
        return prefix ~ index.to!string ~ (element == size_t.max ? "" : "." ~ element.to!string);
    }
    UiControlDescription field(string id, string text, string name)
    {
        UiControlDescription input = {
            kind: UiControlKind.textField,
            identifier: id,
            text: text,
            accessibilityName: name,
            accessibilityDescription: keyDescription,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            minWidth: 40,
        };
        compactField(input);
        return input;
    }
    string number(const JSONValue element)
    {
        return element.type == JSONType.float_ ? formatPropertyNumber(element.floating) : compactJson(element);
    }
    UiControlDescription name(double width)
    {
        return inspectorLines(identifier() ~ ".name", shown, width, keyDescription);
    }
    UiControlDescription column = {
        kind: UiControlKind.column,
        identifier: identifier() ~ ".row",
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    if (kind == PropertyEditor.checkbox)
    {
        UiControlDescription box = {
            kind: UiControlKind.checkbox,
            identifier: identifier(),
            accessibilityName: shown,
            accessibilityDescription: keyDescription,
            value: value.type == JSONType.true_ ? 1 : 0,
        };
        smallText(box);
        if (propertyNameLines(shown, checkboxNameWidth).length == 1)
        {
            box.text = shown;
            box.placement.width = UiSize(UiSizeMode.fill, 1);
            column.children = [box];
            return column;
        }
        box.placement.width = UiSize(UiSizeMode.fixed, 26);
        UiControlDescription row = {
            kind: UiControlKind.row,
            gap: 2,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            children: [box, name(checkboxNameWidth)],
        };
        column.children = [row];
        return column;
    }
    UiControlDescription inputs = {
        kind: UiControlKind.row,
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    final switch (kind)
    {
        case PropertyEditor.checkbox:
            break;
        case PropertyEditor.number:
            inputs.children = [field(identifier(), number(value), shown)];
            break;
        case PropertyEditor.text:
            inputs.children = [field(identifier(), value.str, shown)];
            break;
        case PropertyEditor.vector:
            foreach (element, part; value.array)
            {
                inputs.children ~= field(identifier(element), number(part), shown ~ " " ~ (element + 1).to!string);
            }
            break;
        case PropertyEditor.json:
            inputs.children = [field(identifier(), compactJson(value), shown)];
            break;
        case PropertyEditor.choice:
            UiControlDescription list = field(identifier(), null, shown);
            list.kind = UiControlKind.dropdown;
            list.dropdownKind = UiDropdownKind.select;
            list.dropdownItems = choices;
            inputs.children = [list];
            break;
    }
    column.children = [name(propertyNameWidth), inputs];
    return column;
}

/// `text` in small type on as many lines of at most `width` pixels as it needs.
UiControlDescription inspectorLines(string identifier, string text, double width = propertyNameWidth,
    string description = null)
{
    UiControlDescription lines = {
        kind: UiControlKind.column,
        identifier: identifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    foreach (part; propertyNameLines(text, width))
    {
        UiControlDescription line = {
            kind: UiControlKind.label,
            text: part,
            accessibilityDescription: description,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fixed, 17)),
        };
        inspectorLabel(line, 16);
        lines.children ~= line;
    }
    return lines;
}

/// The width left for a property's name in the 252-pixel Property Inspector, inside its padding
/// and beside its scroll bar, and beside a checkbox.
private enum double propertyNameWidth = 212;
private enum double checkboxNameWidth = 184;

/// A number for a property field: at most six decimals, without trailing zeros.
string formatPropertyNumber(double value)
{
    import std.format : format;
    import std.string : stripRight;

    string text = format("%.6f", value).stripRight("0");
    return text.length != 0 && text[$ - 1] == '.' ? text[0 .. $ - 1] : text;
}

/// The name of the Domain Modeler view stage nearest `dimension`, from 0 (2D) to 1 (3D).
string modelerDimensionName(double dimension)
{
    static immutable string[4] names = ["2D", "Mostly 2D", "Mostly 3D", "3D"];
    long stage = cast(long) (dimension * 3 + 0.5);
    return names[stage < 0 ? 0 : stage > 3 ? 3 : stage];
}

/// The kinds the Domain Modeler's Add dialog offers, as a tree: basics, shapes, lights, physics,
/// a model file, and the project's prefabs, whose item ids run from `modelerAddPrefabBase`. Group
/// rows have value 0. In 2D mode the 3D scene, shapes, lights and camera are left out.
UiCollectionItem[] modelerAddKinds(const(string)[] prefabs, bool twoDimensional = false)
{
    UiCollectionItem item(ulong id, ulong parent, string text, uint flags = 0)
    {
        UiCollectionItem entry;
        entry.id = id;
        entry.parentId = parent;
        entry.value = parent == 0 ? 0 : id;
        entry.text = text;
        entry.flags = flags;
        return entry;
    }
    UiCollectionItem[] items = [
        item(modelerAddDomainGroup, 0, "Domain"),
        item(modelerAddGameplayDomain, modelerAddDomainGroup, "Gameplay Domain"),
        item(modelerAddMenuDomain, modelerAddDomainGroup, "Menu Domain"),
        item(modelerAddPrefabGroup, 0, "Prefab"),
        item(modelerAddSelection, modelerAddPrefabGroup, "Prefab from Selection"),
        item(modelerAddNewPrefab, modelerAddPrefabGroup, "New Prefab"),
    ];
    foreach (index, prefab; prefabs)
    {
        items ~= item(modelerAddPrefabBase + index, modelerAddPrefabGroup, prefab);
    }
    items ~= [
        item(modelerAddBasicGroup, 0, "Entity"),
        item(modelerAddEmpty, modelerAddBasicGroup, "Empty Entity"),
    ];
    if (!twoDimensional)
    {
        items ~= [
            item(modelerAddCamera, modelerAddBasicGroup, "Camera"),
            item(modelerAddWorld3D, modelerAddBasicGroup, "3D Scene"),
        ];
    }
    items ~= [
        item(modelerAddWorld2D, modelerAddBasicGroup, "2D Scene"),
        item(modelerAddTiles, modelerAddBasicGroup, "2D Tile Map"),
        item(modelerAddQuad2D, modelerAddBasicGroup, "2D Quad"),
        item(modelerAddAudioSource, modelerAddBasicGroup, "Audio Source"),
    ];
    if (!twoDimensional)
    {
        items ~= [
            item(modelerAddShapeGroup, 0, "Shape / Primitive"),
            item(modelerAddBox, modelerAddShapeGroup, "Box"),
            item(modelerAddSphere, modelerAddShapeGroup, "Sphere"),
            item(modelerAddCylinder, modelerAddShapeGroup, "Cylinder"),
            item(modelerAddPlane, modelerAddShapeGroup, "Plane"),
            item(modelerAddLightGroup, 0, "Light"),
            item(modelerAddDirectionalLight, modelerAddLightGroup, "Directional Light"),
            item(modelerAddPointLight, modelerAddLightGroup, "Point Light"),
        ];
    }
    items ~= [
        item(modelerAddPhysicsGroup, 0, "Physics"),
        item(modelerAddStaticBody, modelerAddPhysicsGroup, "Static Body"),
        item(modelerAddDynamicBody, modelerAddPhysicsGroup, "Dynamic Body"),
        item(modelerAddStaticFloor, modelerAddPhysicsGroup, "Static Floor"),
        item(modelerAddFallingCrate, modelerAddPhysicsGroup, "Falling Crate"),
        item(modelerAddAssetGroup, 0, "Mesh / 3D Asset"),
        item(modelerAddAssetFile, modelerAddAssetGroup, "Model file…"),
    ];
    return items;
}

/// The default name of a new entity of Add dialog kind `kind`, or null for a group row.
string modelerAddDefaultName(ulong kind)
{
    switch (kind)
    {
        case modelerAddGameplayDomain: return "World";
        case modelerAddMenuDomain: return "Menu";
        case modelerAddSelection: return "Assembly";
        case modelerAddNewPrefab: return "Scene";
        case modelerAddEmpty: return "Entity";
        case modelerAddWorld2D: return "World 2D";
        case modelerAddWorld3D: return "World 3D";
        case modelerAddTiles: return "Level";
        case modelerAddQuad2D: return "Quad";
        case modelerAddCamera: return "Camera";
        case modelerAddAudioSource: return "Sound";
        case modelerAddStaticBody: return "Static Body";
        case modelerAddDynamicBody: return "Dynamic Body";
        case modelerAddStaticFloor: return "Floor";
        case modelerAddFallingCrate: return "Crate";
        case modelerAddBox: return "Box";
        case modelerAddSphere: return "Sphere";
        case modelerAddCylinder: return "Cylinder";
        case modelerAddPlane: return "Plane";
        case modelerAddDirectionalLight: return "Directional Light";
        case modelerAddPointLight: return "Point Light";
        case modelerAddAssetFile: return "Model";
        default: return null;
    }
}

private UiControlDescription timelineControls()
{
    auto width = UiPlacement(UiSize(UiSizeMode.fill, 1));
    UiControlDescription row(UiControlDescription[] children)
    {
        UiControlDescription result = {kind: UiControlKind.row, placement: width, gap: 4, children: children};
        return result;
    }
    UiControlDescription action(string id, string label)
    {
        return modelerButton(tl ~ id, label, label);
    }
    UiControlDescription field(string id, string label)
    {
        UiControlDescription result = {kind: UiControlKind.textField, identifier: tl ~ id,
            placement: width, accessibilityName: label};
        result.textField.placeholder = label;
        compactField(result);
        return result;
    }
    UiControlDescription scrub = {kind: UiControlKind.slider, identifier: tl ~ "scrub",
        placement: width, minimum: 0, maximum: 1000, tickCount: 11, accessibilityName: "Timeline playhead"};
    UiControlDescription[] properties;
    foreach (name; transformProperties)
    {
        auto property = modelerButton(timelineProperty ~ name, transformPropertyLabel(name),
            "Key " ~ transformPropertyLabel(name));
        property.toggle = true;
        properties ~= property;
    }
    UiControlDescription binding = wrappedLabel(tl ~ "binding", "");
    inspectorLabel(binding, 18);
    binding.style.states[0].paddingX = 12;
    UiControlDescription panel = {kind: UiControlKind.column, identifier: timelinePanel,
        visible: false, gap: 4, placement: width, children: [
            wrappedLabel(tl ~ "tracks", "Select an entity to key its transform."),
            binding,
            scrub,
            row([action("play", "Play / pause"), action("reset", "Reset"), field("time", "Time (ms)"),
                action("go", "Go to ms"), action("previous", "‹ Key"), action("next", "Key ›")]),
            row(properties),
            row([field("value", "Value"), action("curve", "Linear"),
                action("put", "Set key"), action("move", "Move to ms"), action("erase", "Delete key")]),
            row([action("sound", "Sound ›"), field("length", "Length (ms)"), action("add", "Add sound"),
                action("remove", "Remove sound")]),
            row([action("track", "Next track"), action("undo", "Undo"), action("startup", "Use at startup"), action("toggleClose", "Close")]),
        ]};
    return panel;
}

/// The size and the layers of the tile map being painted.
UiControlDescription tileMapSettingsDialog()
{
    UiControlDescription[] fields;
    foreach (field; [[tileMapWidth, "Width in cells"], [tileMapHeight, "Height in cells"], [tileMapName, "Layer name"]])
    {
        UiControlDescription input = {kind: UiControlKind.textField, identifier: field[0], minWidth: 60,
            accessibilityName: field[1], placement: UiPlacement(UiSize(UiSizeMode.fill, 1))};
        input.textField.placeholder = field[1];
        fields ~= input;
    }
    UiControlDescription anchor = {kind: UiControlKind.dropdown, identifier: tileMapAnchor,
        accessibilityName: "Part of the map that stays in place", placement: UiPlacement(UiSize(UiSizeMode.fill, 1))};
    anchor.dropdownKind = UiDropdownKind.select;
    foreach (i, name; ["Top left", "Top", "Top right", "Left", "Center", "Right", "Bottom left", "Bottom",
        "Bottom right"])
        anchor.dropdownItems ~= UiDropdownItem(i + 1, 0, i + 1, name);
    UiControlDescription layers = {kind: UiControlKind.collection, identifier: tileMapLayers,
        accessibilityName: "Layers, back to front", minHeight: 170, maxHeight: 170,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1))};
    UiControlDescription button(string id, string text, string description)
    {
        return modelerButton(tileMapDialog ~ "." ~ id, text, description);
    }
    UiControlDescription dialog = {kind: UiControlKind.modal, identifier: tileMapDialog, minWidth: 520};
    dialog.placement.absolute = true;
    dialog.modal.variant = UiModalVariant.dialog;
    dialog.modal.title = "Map size and layers";
    dialog.modal.blocking = dialog.modal.dimBackground = dialog.modal.acquireFocus = true;
    dialog.modal.contentSized = true;
    dialog.modalActions = [UiModalActionDescription(1, "Apply", true, false, false),
        UiModalActionDescription(2, "Cancel", false, true, true)];
    dialog.modalBody = [
        inspectorRow("Map size", fields[0 .. 2]),
        inspectorRow("Anchor", [anchor]),
        wrappedLabel(tileMapDialog ~ ".hint",
            "Size is in cells. The anchored part stays in place, and cells are added or cut on the other sides."),
        wrappedLabel(tileMapDialog ~ ".order", "Layers, back to front"),
        layers,
        inspectorRow("Name", [fields[2]]),
        inspectorRow("", [button("add", "Add layer", "Add an empty layer in front"),
            button("back", "Move back", "Draw the layer further back"),
            button("forward", "Move forward", "Draw the layer further in front"),
            button("delete", "Delete layer", "Delete the layer and its cells")]),
        wrappedLabel(tileMapStatus, ""),
    ];
    return dialog;
}

UiControlDescription spriteEditorDialog()
{
    UiControlDescription row(UiControlDescription[] children)
    {
        UiControlDescription result = {kind: UiControlKind.row, gap: 6,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)), children: children};
        return result;
    }
    UiControlDescription field(string id, string text)
    {
        UiControlDescription input = {kind: UiControlKind.textField, identifier: spriteDialog ~ "." ~ id,
            minWidth: 46, accessibilityName: text, placement: UiPlacement(UiSize(UiSizeMode.fill, 1))};
        input.textField.placeholder = text;
        return input;
    }
    UiControlDescription button(string id, string text)
    {
        return modelerButton(spriteDialog ~ "." ~ id, text, text);
    }
    UiControlDescription surface = {kind: UiControlKind.column, identifier: spriteSurface,
        minHeight: 238, maxHeight: 238, placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [wrappedLabel(spriteSurface ~ ".empty", "Choose a sheet or a folder of images.")]};
    UiControlDescription dialog = {kind: UiControlKind.modal, identifier: spriteDialog, minWidth: 740};
    dialog.placement.absolute = true;
    dialog.modal.variant = UiModalVariant.dialog;
    dialog.modal.title = "Sprite clips";
    dialog.modal.blocking = dialog.modal.dimBackground = dialog.modal.acquireFocus = true;
    dialog.modal.contentSized = true;
    dialog.modalActions = [UiModalActionDescription(1, "Save clips", true, false, false),
        UiModalActionDescription(2, "Cancel", false, true, true)];
    dialog.modalBody = [
        row([button("sheet", "Sheet…"), button("sequence", "Sequence folder…"),
            inspectorRow("Rows", [field("rows","Rows")]), inspectorRow("Columns", [field("columns","Columns")]),
            button("slice", "Slice")]),
        row([button("previous", "Previous clip"), field("name","Clip name"), button("next","Next clip"),
            button("new","New clip"), button("delete","Delete clip"), button("default","Set default")]),
        row([inspectorRow("Frame ms", [field("ms","Milliseconds")]), checkedBox(spriteDialog ~ ".loop","Loop",true),
            inspectorRow("Origin X", [field("x","0–1")]), inspectorRow("Origin Y", [field("y","0–1")])]),
        surface,
        row([button("play","Play / Pause"), button("left","Move left"), button("right","Move right"),
            button("remove","Remove frame"), button("all","Use all"), button("clear","Clear frames")]),
        wrappedLabel(spriteStatus, "Click source frames to insert. Drag the timeline to scrub."),
    ];
    return dialog;
}

UiControlDescription modelImportWindow()
{
    enum id = modelImportDialog;
    UiControlDescription tree = {
        kind: UiControlKind.collection, identifier: id ~ ".tree",
        minHeight: 280, maxHeight: 280, accessibilityName: "Model contents",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    tree.collection.tree = true;
    tree.collection.allowEmpty = true;
    UiControlDescription dialog = {kind: UiControlKind.modal, identifier: id, minWidth: 600};
    dialog.placement.absolute = true;
    dialog.modal.variant = UiModalVariant.dialog;
    dialog.modal.title = "Import 3D model";
    dialog.modal.blocking = true;
    dialog.modal.dimBackground = true;
    dialog.modal.acquireFocus = true;
    dialog.modal.contentSized = true;
    // Modal actions cannot be disabled, and this one waits for a source that loads.
    UiControlDescription apply = {kind: UiControlKind.button, identifier: id ~ ".apply", text: "Apply import"};
    dialog.modalFooter = [apply];
    dialog.modalActions = [UiModalActionDescription(2, "Cancel", false, true, true)];
    dialog.modalBody = [
        wrappedLabel(id ~ ".target", ""),
        wrappedLabel(id ~ ".source", ""),
        inspectorRow("", [modelerButton(id ~ ".choose", "Choose source…", "Link the original model file"),
            modelerButton(id ~ ".reload", "Reload preview", "Read the source again")]),
        checkedBox(id ~ ".refresh", "Refresh textures and other dependencies from source", true),
        tree, wrappedLabel(id ~ ".status", ""),
    ];
    return dialog;
}

/// Identifies a setting of mixer row `index`, or of the master row with `size_t.max`.
string mixerControl(size_t index, string setting)
{
    import std.conv : to;

    return mixerDialog ~ ".row." ~ (index == size_t.max ? "master" : index.to!string) ~ "." ~ setting;
}

/// The row and setting that `identifier` names. False for the dialog's other controls.
bool readMixerControl(string identifier, out size_t index, out string setting)
{
    import std.algorithm.searching : startsWith;
    import std.array : split;
    import std.conv : to;
    import std.string : isNumeric;

    enum prefix = mixerDialog ~ ".row.";
    if (!identifier.startsWith(prefix))
        return false;
    auto parts = identifier[prefix.length .. $].split(".");
    if (parts.length != 2 || (parts[0] != "master" && !parts[0].isNumeric))
        return false;
    index = parts[0] == "master" ? size_t.max : parts[0].to!size_t;
    setting = parts[1];
    return true;
}

string mixerPercent(double percent)
{
    import std.conv : to;
    import std.math : round;
    return (cast(long) round(percent)).to!string ~ "%";
}

/// A level meter at `value` percent. Red means the sound went over full scale.
UiProgressConfig mixerMeter(double value, bool clipped)
{
    UiProgressConfig config = {
        state: clipped ? UiProgressState.error : value > 90 ? UiProgressState.warning : UiProgressState.normal,
        label: UiProgressLabel.text,
        value: value,
        thickness: 10,
    };
    return config;
}

/// One group of the audio mixer, or the master row, which plays nothing of its own.
UiControlDescription mixerRow(size_t index, string group, string[] sounds, double level)
{
    UiControlDescription fixed(UiControlDescription control, double width)
    {
        control.minWidth = control.maxWidth = width;
        control.placement = UiPlacement.init;
        control.placement.vertical = UiAlignment.center;
        return control;
    }
    UiControlDescription button(string identifier, string text, string description)
    {
        UiControlDescription control = {kind: UiControlKind.button, identifier: identifier, text: text,
            accessibilityName: description};
        return control;
    }
    bool isMaster = index == size_t.max;
    UiControlDescription name = {kind: UiControlKind.label, identifier: mixerControl(index, "name"), text: group};
    name.accessibilityDescription = group;
    name = fixed(name, 104);
    UiControlDescription slider = {
        kind: UiControlKind.slider, identifier: mixerControl(index, "level"),
        accessibilityName: group ~ " level in percent", placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        minimum: 0, maximum: mixerMaximum, value: level,
        keyboardIncrement: 1, pageIncrement: 10, wheelIncrement: 1,
    };
    slider.placement.vertical = UiAlignment.center;
    UiControlDescription percent = {kind: UiControlKind.label, identifier: mixerControl(index, "percent"),
        text: mixerPercent(level)};
    UiControlDescription meter = {kind: UiControlKind.progress, identifier: mixerControl(index, "meter"),
        accessibilityName: group ~ " meter", progress: mixerMeter(0, false)};
    UiControlDescription clip = {kind: UiControlKind.label, identifier: mixerControl(index, "clip"), text: ""};
    UiControlDescription[] controls = [name];
    if (isMaster)
    {
        controls ~= fixed(button(mixerClearClips, "Clear clip lights", "Clear every clip light"), 240);
    }
    else
    {
        UiControlDescription sound = {kind: UiControlKind.dropdown, identifier: mixerControl(index, "sound"),
            accessibilityName: "Sound to play in " ~ group};
        sound.dropdownKind = UiDropdownKind.select;
        foreach (i, label; sounds)
            sound.dropdownItems ~= UiDropdownItem(i + 1, 0, i + 1, label);
        controls ~= fixed(sound, 170);
        controls ~= fixed(button(mixerControl(index, "play"), "Play", "Play or stop this sound in " ~ group), 64);
    }
    controls ~= [slider, fixed(percent, 76), fixed(meter, 130), fixed(clip, 60)];
    if (!isMaster)
    {
        controls ~= fixed(checkbox(mixerControl(index, "mute"), "Mute"), 80);
        controls ~= fixed(checkbox(mixerControl(index, "solo"), "Solo"), 80);
    }
    else
    {
        UiControlDescription space = {kind: UiControlKind.column};
        controls ~= fixed(space, 166);
    }
    UiControlDescription row = {
        kind: UiControlKind.row, identifier: mixerControl(index, "row"), gap: 6,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)), children: controls,
    };
    return row;
}

/// Identifies a part of row `index` of the chosen effect's settings.
string mixerSetting(size_t index, string part)
{
    import std.conv : to;

    return mixerDialog ~ ".setting." ~ index.to!string ~ "." ~ part;
}

/// The setting whose slider `identifier` is.
bool readMixerSetting(string identifier, out size_t index)
{
    foreach (i; 0 .. 8)
        if (identifier == mixerSetting(i, "value"))
        {
            index = i;
            return true;
        }
    return false;
}

UiControlDescription mixerSettingRow(size_t index, string label, double minimum, double maximum, double value,
    string text)
{
    UiControlDescription name = {kind: UiControlKind.label, text: label, minWidth: 110, maxWidth: 110};
    UiControlDescription slider = {
        kind: UiControlKind.slider, identifier: mixerSetting(index, "value"), accessibilityName: label,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)), minimum: minimum, maximum: maximum, value: value,
        keyboardIncrement: (maximum - minimum) / 100, pageIncrement: (maximum - minimum) / 10,
        wheelIncrement: (maximum - minimum) / 100,
    };
    UiControlDescription shown = {kind: UiControlKind.label, identifier: mixerSetting(index, "text"), text: text,
        minWidth: 90, maxWidth: 90};
    UiControlDescription row = {kind: UiControlKind.row, identifier: mixerSetting(index, "row"), gap: 6,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)), children: [name, slider, shown]};
    return row;
}

/// Where the chosen group goes, its effects in order on the left, and the chosen effect on the right.
private UiControlDescription[] mixerChannelPanel()
{
    UiControlDescription row(UiControlDescription[] children)
    {
        UiControlDescription result = {kind: UiControlKind.row, gap: 6,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)), children: children};
        return result;
    }
    UiControlDescription label(string text, double width)
    {
        UiControlDescription result = {kind: UiControlKind.label, text: text, minWidth: width, maxWidth: width};
        return result;
    }
    UiControlDescription list(string identifier, string name)
    {
        UiControlDescription result = {kind: UiControlKind.dropdown, identifier: identifier, accessibilityName: name,
            dropdownKind: UiDropdownKind.select, placement: UiPlacement(UiSize(UiSizeMode.fill, 1))};
        return result;
    }
    UiControlDescription button(string identifier, string text, string description)
    {
        UiControlDescription result = {kind: UiControlKind.button, identifier: identifier, text: text,
            accessibilityName: description};
        return result;
    }
    UiControlDescription effects = {kind: UiControlKind.collection, identifier: mixerEffects, minHeight: 136,
        maxHeight: 136, accessibilityName: "Effects in the order that sound passes them",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1))};
    effects.collection.allowEmpty = true;
    UiControlDescription left = {kind: UiControlKind.column, gap: 6, minWidth: 430, maxWidth: 430, children: [
        row([list(mixerEffectKind, "Effect to add"), button(mixerEffectAdd, "Add effect", "Add this effect at the end")]),
        effects,
        row([button(mixerEffectUp, "Up", "Play this effect earlier"),
            button(mixerEffectDown, "Down", "Play this effect later"),
            button(mixerEffectSwitch, "Turn off", "Turn this effect off or on"),
            button(mixerEffectRemove, "Remove", "Remove this effect")]),
    ]};
    UiControlDescription settings = {kind: UiControlKind.column, identifier: mixerSettings, gap: 2, minHeight: 216,
        maxHeight: 216, placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [wrappedLabel(mixerSettingsNote, "")]};
    return [
        row([label("Routing and effects of", 180), list(mixerChannel, "Group to route and change"),
            label("goes to", 90), list(mixerParent, "Where this group's sound goes")]),
        row([left, settings]),
    ];
}

UiControlDescription audioMixerDialog()
{
    UiControlDescription rows = {
        kind: UiControlKind.column, identifier: mixerGroups, gap: 6, minHeight: 156, maxHeight: 156,
        overflow: UiOverflow.scroll, placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [verticalScrollbar(mixerGroups ~ ".scrollbar")],
    };
    UiControlDescription name = {kind: UiControlKind.textField, identifier: mixerNewGroup,
        accessibilityName: "Name of a new group, for scripts or to feed other groups into", placement: UiPlacement(UiSize(UiSizeMode.fill, 1))};
    name.textField.placeholder = "Name of a new group, for scripts or to feed other groups into";
    UiControlDescription add = {kind: UiControlKind.button, identifier: mixerAddGroup, text: "Add group",
        accessibilityName: "Add this group to the mixer"};
    UiControlDescription newGroup = {kind: UiControlKind.row, gap: 6,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)), children: [name, add]};
    UiControlDescription dialog = {kind: UiControlKind.modal, identifier: mixerDialog, minWidth: 990};
    dialog.placement.absolute = true;
    dialog.modal.variant = UiModalVariant.dialog;
    dialog.modal.title = "Audio mixer";
    dialog.modal.blocking = dialog.modal.dimBackground = dialog.modal.acquireFocus = true;
    dialog.modal.contentSized = true;
    dialog.modalActions = [UiModalActionDescription(1, "Save mix", true, false, false),
        UiModalActionDescription(2, "Cancel", false, true, true)];
    dialog.modalBody = [
        rows,
        mixerRow(size_t.max, "Master", null, 100),
        newGroup,
    ] ~ mixerChannelPanel() ~ [
        wrappedLabel(mixerStatus, ""),
    ];
    return dialog;
}

/// The viewport moves over the left column while this dialog is open.
UiControlDescription entityPreviewDialog()
{
    UiControlDescription surface = {
        kind: UiControlKind.column,
        identifier: previewSurface,
        minHeight: 240,
        maxHeight: 240,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [wrappedLabel(previewSurface ~ ".empty", "This entity has no scene to display.")],
    };
    UiControlDescription fields = {
        kind: UiControlKind.collection,
        identifier: previewFields,
        minWidth: 260,
        maxWidth: 260,
        minHeight: 240,
        maxHeight: 240,
        accessibilityName: "Entity and component fields",
    };
    fields.collection.allowEmpty = true;
    fields.collection.tree = true;
    UiControlDescription clips = {
        kind: UiControlKind.dropdown,
        identifier: previewClip,
        dropdownKind: UiDropdownKind.select,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Animation clip",
    };
    UiControlDescription row(UiControlDescription[] children)
    {
        UiControlDescription result = {
            kind: UiControlKind.row,
            gap: 8,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            children: children,
        };
        return result;
    }
    UiControlDescription dialog = {
        kind: UiControlKind.modal,
        identifier: previewDialog,
        minWidth: 700,
    };
    dialog.placement.absolute = true;
    dialog.modal.variant = UiModalVariant.dialog;
    dialog.modal.tone = UiModalTone.information;
    UiControlDescription slider(string id, string label)
    {
        UiControlDescription control = {
            kind: UiControlKind.slider,
            identifier: id,
            accessibilityName: label,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            minimum: 0, maximum: 100,
            keyboardIncrement: 1, pageIncrement: 10, wheelIncrement: 1,
        };
        return row([wrappedLabel(id ~ ".caption", label), control]);
    }
    UiControlDescription input(string id, string caption)
    {
        UiControlDescription control = {
            kind: UiControlKind.textField,
            identifier: id,
            accessibilityName: caption,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        };
        control.textField.placeholder = caption;
        return control;
    }
    UiControlDescription sections = clips;
    sections.identifier = surfaceSection;
    sections.accessibilityName = "Surface section";
    UiControlDescription output = clips;
    output.identifier = surfaceOutput;
    output.accessibilityName = "Shader operation and output";
    foreach (i, label; ["Lit · PBR", "Multiply → Unlit", "Add → Unlit"])
        output.dropdownItems ~= UiDropdownItem(i + 1, 0, i + 1, label);
    import bluelava.designer.particles : particleShapes;
    UiControlDescription mode = clips;
    mode.identifier = previewMode;
    mode.accessibilityName = "Entity preview mode";
    mode.dropdownItems = [UiDropdownItem(1, 0, 1, "Materials and animation"),
        UiDropdownItem(2, 0, 2, "Particles")];
    UiControlDescription shape = clips;
    shape.identifier = fx ~ "shape";
    shape.accessibilityName = "Emission shape";
    foreach (i, label; particleShapes)
        shape.dropdownItems ~= UiDropdownItem(i + 1, 0, i + 1, label);
    UiControlDescription setting(string key, string caption)
    {
        return row([wrappedLabel(fx ~ key ~ ".label", caption), input(fx ~ key, caption)]);
    }
    UiControlDescription particles = {
        kind: UiControlKind.column,
        identifier: particlePanel,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        visible: false,
        gap: 4,
        children: [
            row([shape, setting("dimension", "Shape XYZ"), setting("velocity", "Velocity XYZ")]),
            row([setting("maxParticles", "Limit"), setting("rate", "Per sec"), setting("burst", "Burst"),
                setting("lifetime", "Life (s)")]),
            row([setting("speed", "Speed"), setting("angularSpread", "Spread (rad)"), setting("size", "Size")]),
            row([setting("scale", "Size × start / mid / end"), setting("colorStart", "Start RGBA"),
                setting("colorEnd", "End RGBA")]),
            row([modelerButton(fx ~ "choose", "Texture…", "Choose an image from game assets"),
                input(fx ~ "texture", "Image or mesh resource, blank for a quad"),
                modelerButton(fx ~ "restart", "Restart", "Start the emitter from its initial state"),
                modelerButton(fx ~ "pause", "Pause", "Pause or resume this emitter"),
                modelerButton(fx ~ "stop", "Stop", "Remove all preview particles")]),
            row([input(fx ~ "name", "Effect name"),
                modelerButton(fx ~ "save", "Save effect", "Save a reusable preset in this project"),
                modelerButton(fx ~ "load", "Load effect…", "Load a saved preset"),
                modelerButton(fx ~ "attach", "Attach", "Apply the settings to this entity")]),
        ],
    };
    dialog.modal.title = "Entity preview";
    dialog.modal.blocking = true;
    dialog.modal.dimBackground = true;
    dialog.modal.acquireFocus = true;
    dialog.modal.contentSized = true;
    dialog.modalActions = [UiModalActionDescription(2, "Close", true, true, true)];
    dialog.modalBody = [
        row([wrappedLabel(previewName, ""), mode]),
        row([surface, fields]),
        row([checkedBox(previewSolo, "Isolate", true), checkedBox(previewGrid, "Grid", false),
            checkedBox(previewLoop, "Loop", false), checkedBox(previewSound, "Sound", true),
            modelerButton(previewFrame, "Frame", "Frame the entity")]),
        row([clips, modelerButton(previewPlay, "Play", "Play animation and attached audio"),
            modelerButton(previewStop, "Stop", "Stop animation and audio")]),
        wrappedLabel(surfaceFlow, "Color → PBR"),
        row([wrappedLabel(surfaceColor ~ ".caption", "Color"), input(surfaceColor, "#RRGGBB"),
            sections, output]),
        row([slider(surfaceRoughness, "Roughness"), slider(surfaceMetallic, "Metallic"),
            slider(surfaceGain, "Gain")]),
        row([modelerButton(surfaceChoose, "Texture…", "Choose an image from the game asset folder"),
            input(surfaceTexture, "content://@asset:image.png")]),
        row([input(surfaceName, "Material name"),
            modelerButton(surfaceSave, "Save shared", "Update this named graph for all its users"),
            modelerButton(surfaceCopy, "Save a copy", "Give the selected entity a new material"),
            modelerButton(previewLoad, "Load material…", "Try a surface material from a JSON file"),
            modelerButton(previewReset, "Original material", "Restore the authored surfaces")]),
    ];
    UiControlDescription mainPanel = {
        kind: UiControlKind.column,
        identifier: previewMainPanel,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        gap: 4,
        children: dialog.modalBody[2 .. $],
    };
    dialog.modalBody = dialog.modalBody[0 .. 2] ~ [mainPanel, particles,
        wrappedLabel(previewStatus, "Closing discards unsaved edits.")];
    return dialog;
}

/// The Domain Modeler's Add dialog: what to add on the left, its name, position and model file
/// on the right.
UiControlDescription modelerAddDialog()
{
    UiControlDescription kinds = {
        kind: UiControlKind.collection,
        identifier: modelerAddKindsIdentifier,
        accessibilityName: "What to add",
        minWidth: 200,
        maxWidth: 200,
        minHeight: 300,
    };
    kinds.collection.tree = true;
    kinds.collection.allowEmpty = true;
    UiControlDescription name = {
        kind: UiControlKind.textField,
        identifier: modelerAddNameIdentifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Name",
    };
    name.textField.placeholder = "Entity name";
    UiControlDescription[] position;
    foreach (index, identifier; [modelerAddXIdentifier, modelerAddYIdentifier, modelerAddZIdentifier])
    {
        UiControlDescription input = {
            kind: UiControlKind.textField,
            identifier: identifier,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            accessibilityName: "Position " ~ ["X", "Y", "Z"][index],
            minWidth: 48,
        };
        input.textField.placeholder = ["X", "Y", "Z"][index];
        position ~= input;
    }
    UiControlDescription file = {
        kind: UiControlKind.textField,
        identifier: modelerAddFileIdentifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Model file",
    };
    file.textField.placeholder = "Model or tile atlas file";
    UiControlDescription browse = {
        kind: UiControlKind.button,
        identifier: modelerAddBrowseIdentifier,
        text: "Browse",
        accessibilityName: "Browse for a model file",
    };
    auto coordinates = inspectorRow("Position", position);
    coordinates.children[0].identifier = modelerAddDialogIdentifier ~ ".coordinates";
    UiControlDescription[] sides;
    foreach (index, identifier; [modelerAddWidthIdentifier, modelerAddHeightIdentifier])
    {
        UiControlDescription side = {
            kind: UiControlKind.textField,
            identifier: identifier,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            accessibilityName: "Map " ~ ["width", "height"][index] ~ " in cells",
            minWidth: 48,
        };
        side.textField.placeholder = ["Width", "Height"][index];
        sides ~= side;
    }
    auto size = inspectorRow("Map size", sides);
    size.identifier = modelerAddDialogIdentifier ~ ".size";
    size.visible = false;
    UiControlDescription properties = {
        kind: UiControlKind.column,
        identifier: "designer.dialog.modeler-add.properties",
        gap: 6,
        minWidth: 300,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            inspectorRow("Name", [name]),
            coordinates,
            size,
            inspectorRow("File", [file, browse]),
            wrappedLabel(modelerAddHintIdentifier, ""),
            wrappedLabel(modelerAddErrorIdentifier, ""),
        ],
    };
    UiControlDescription layout = {
        kind: UiControlKind.row,
        identifier: "designer.dialog.modeler-add.layout",
        gap: 12,
        children: [kinds, properties],
    };
    UiControlDescription dialog = {
        kind: UiControlKind.modal,
        identifier: modelerAddDialogIdentifier,
        minWidth: 560,
    };
    dialog.placement.absolute = true;
    dialog.modal.variant = UiModalVariant.dialog;
    dialog.modal.tone = UiModalTone.information;
    dialog.modal.title = "Add to the Domain Modeler";
    dialog.modal.blocking = true;
    dialog.modal.dimBackground = true;
    dialog.modal.acquireFocus = true;
    dialog.modal.contentSized = true;
    dialog.modalActions = [
        UiModalActionDescription(modelerAddAcceptAction, "Add", true, false, false),
        UiModalActionDescription(modelerAddCancelAction, "Cancel", false, true, true),
    ];
    dialog.modalBody = [layout];
    return dialog;
}

/// Modal action ids of the Add dialog; they match the Designer's other dialogs.
enum ulong modelerAddAcceptAction = 1;
enum ulong modelerAddCancelAction = 2;

private UiControlDescription modelerButton(string identifier, string text, string description)
{
    UiControlDescription control = {
        kind: UiControlKind.button,
        identifier: identifier,
        text: text,
        accessibilityName: description,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    compactField(control);
    return control;
}

/// One Property Inspector row: a small fixed-width label, then the inputs packed beside it.
private UiControlDescription inspectorRow(string labelText, UiControlDescription[] inputs)
{
    UiControlDescription label = {
        kind: UiControlKind.label,
        text: labelText,
        minWidth: 70,
        maxWidth: 70,
    };
    inspectorLabel(label, 22);
    UiControlDescription row = {
        kind: UiControlKind.row,
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [label] ~ inputs,
    };
    return row;
}

/// The toolbar above the viewport: for each kind of snapping a toggle and its step.
private UiControlDescription snapToolbar()
{
    UiControlDescription[] snapping(string toggleIdentifier, string toggleText, double toggleWidth,
        string stepIdentifier, string stepName, string step, string unit, double unitWidth)
    {
        UiControlDescription toggle = checkbox(toggleIdentifier, toggleText);
        toggle.minWidth = toggleWidth;
        toggle.maxWidth = toggleWidth;
        compactField(toggle);
        UiControlDescription input = {
            kind: UiControlKind.textField,
            identifier: stepIdentifier,
            text: step,
            accessibilityName: stepName,
            minWidth: 64,
            maxWidth: 64,
        };
        compactField(input);
        UiControlDescription unitLabel = {
            kind: UiControlKind.label,
            text: unit,
            minWidth: unitWidth,
            maxWidth: unitWidth,
        };
        inspectorLabel(unitLabel, 22);
        auto controls = [toggle, input, unitLabel];
        foreach (ref control; controls)
        {
            control.placement.vertical = UiAlignment.center;
        }
        return controls;
    }
    UiControlDescription toolbar = {
        kind: UiControlKind.row,
        identifier: "designer.modeler.viewport.toolbar",
        gap: 4,
        padding: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: snapping(modelerSnapGridIdentifier, "Snap to grid", 108, modelerSnapGridSizeIdentifier,
            "Grid size in world units", "1", "units", 52) ~
            snapping(modelerSnapAngleIdentifier, "Snap angle", 112, modelerSnapAngleStepIdentifier,
            "Angle increment in degrees", "15", "degrees", 64),
    };
    return toolbar;
}

/// A Property Inspector row for one vector: three narrow fields, each after its axis letter.
private UiControlDescription vectorRow(string labelText, string[3] identifiers)
{
    UiControlDescription[] inputs;
    foreach (index, identifier; identifiers)
    {
        string axis = ["X", "Y", "Z"][index];
        UiControlDescription letter = {
            kind: UiControlKind.label,
            text: axis,
            minWidth: 9,
            maxWidth: 9,
        };
        inspectorLabel(letter, 22);
        letter.style.states[0].paddingX = 0;
        UiControlDescription input = {
            kind: UiControlKind.textField,
            identifier: identifier,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            accessibilityName: labelText ~ " " ~ axis,
            minWidth: 55,
        };
        compactField(input);
        input.style.states[0].paddingX = 3;
        inputs ~= [letter, input];
    }
    auto row = inspectorRow(labelText, inputs);
    row.children[0].minWidth = 66;
    row.children[0].maxWidth = 66;
    return row;
}

/// 12-point text, for the Property Inspector's labels and details.
private void smallText(ref UiControlDescription control)
{
    UiStyleStateOverride state;
    state.fields = UiStyleField.fontSize;
    state.fontSize = 12;
    control.hasStyle = true;
    if (control.kind == UiControlKind.label)
    {
        control.style.variant = UiStyleVariant.flat;
    }
    control.style.states = [state];
}

/// A short text field with small text and little padding.
private void compactField(ref UiControlDescription control)
{
    UiStyleStateOverride state;
    state.fields = UiStyleField.fontSize | UiStyleField.padding | UiStyleField.minSize;
    state.fontSize = 12;
    state.paddingX = 4;
    state.paddingY = 2;
    state.minHeight = 22;
    control.hasStyle = true;
    control.style.states = [state];
}

/// The suggestions for the name being typed next to the call around the caret. The height is fixed, so
/// the editor does not move while the author types.
private UiControlDescription scriptAssistRow()
{
    UiControlDescription suggestions = {
        kind: UiControlKind.collection,
        identifier: scriptSuggestionsIdentifier,
        placement: fill(),
        accessibilityName: "Suggestions",
    };
    suggestions.collection.allowEmpty = true;
    suggestions.collection.emptyText = "Suggestions appear here while you type.";
    suggestions.collection.activation = UiCollectionActivation.singleClick;

    UiControlDescription hint = wrappedLabel(scriptHintIdentifier, "");
    hint.accessibilityName = "Call at the caret";
    hint.placement = fill();
    UiControlDescription definition = designerButton(scriptDefinitionIdentifier, "Go to definition",
        "Open the project function named at the caret (F12)");
    UiControlDescription uses = designerButton(scriptUsesIdentifier, "Find in project",
        "List the lines of the project's scripts that hold the name at the caret (Ctrl+Shift+F)");
    definition.enabled = false;
    uses.enabled = false;
    UiControlDescription actions = {
        kind: UiControlKind.row,
        identifier: "designer.script.assist.actions",
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [definition, uses],
    };
    UiControlDescription call = {
        kind: UiControlKind.column,
        identifier: "designer.script.assist.call",
        gap: 4,
        placement: fill(),
        children: [hint, actions],
    };
    UiControlDescription row = {
        kind: UiControlKind.row,
        identifier: "designer.script.assist",
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fixed, 144)),
        children: [suggestions, call],
    };
    return row;
}

/// Searches the text of every project script.
private UiControlDescription[] scriptSearchControls()
{
    UiControlDescription query = {
        kind: UiControlKind.textField,
        identifier: scriptSearchIdentifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Find in project scripts",
    };
    query.textField.placeholder = "Find in project scripts";
    designerControl(query);
    UiControlDescription run = designerButton(scriptSearchRunIdentifier, "Find",
        "List every line of the project's scripts that holds this text");
    run.placement = UiPlacement(UiSize(UiSizeMode.fixed, 56), UiSize(UiSizeMode.fixed, 34));
    UiControlDescription row = {
        kind: UiControlKind.row,
        identifier: "designer.script.search.row",
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [query, run],
    };
    UiControlDescription results = {
        kind: UiControlKind.collection,
        identifier: scriptSearchListIdentifier,
        placement: fill(),
        accessibilityName: "Search results",
        minHeight: 120,
    };
    results.collection.allowEmpty = true;
    results.collection.emptyText = "Results show the file, the line, and its text.";
    results.collection.activation = UiCollectionActivation.singleClick;
    return [row, wrappedLabel(scriptSearchStatusIdentifier, ""), results];
}

/// The graph of the game's flow, between the list of its steps and what is known about the chosen one.
/// A control of the Flow Editor's inspector with its name to the left, which leaves room for the links below.
private UiControlDescription flowRow(string labelText, UiControlDescription input, UiControlDescription[] buttons = null)
{
    UiControlDescription label = {
        kind: UiControlKind.label,
        text: labelText,
    };
    designerLabel(label);
    label.placement.width = UiSize(UiSizeMode.fixed, 64);
    UiControlDescription row = {
        kind: UiControlKind.row,
        identifier: input.identifier ~ ".row",
        gap: 6,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        paneVertical: UiAlignment.center,
        children: [label, input] ~ buttons,
    };
    return row;
}

private UiControlDescription flowField(string identifier, string name, string placeholder)
{
    UiControlDescription input = {
        kind: UiControlKind.textField,
        identifier: identifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: name,
    };
    input.textField.placeholder = placeholder;
    designerControl(input);
    return input;
}

/// The buttons of the chosen step, and what a click on one does.
private UiControlDescription flowEditor()
{
    UiControlDescription add = designerButton(flowAddButtonIdentifier, "Add button", "Add a button to this step");
    add.placement.width = UiSize(UiSizeMode.fixed, 104);
    UiControlDescription remove = designerButton(flowRemoveIdentifier, "Remove", "Remove this action of the button");
    remove.placement.width = UiSize(UiSizeMode.fixed, 84);
    UiControlDescription editor = {
        kind: UiControlKind.column,
        identifier: flowEditorIdentifier,
        gap: 4,
        visible: false,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            flowRow("Button", inlineSelect(flowButtonIdentifier, "Button of this step"), [add]),
            flowRow("Text", flowField(flowTextIdentifier, "Text of the button", "Text of the button")),
            flowRow("A click", inlineSelect(flowActionStepIdentifier, "Actions of a click, in order"), [remove]),
            flowRow("Action", inlineSelect(flowActionIdentifier, "What the click does")),
            flowRow("Target", inlineSelect(flowTargetIdentifier, "What the action is for")),
            flowRow("Value", flowField(flowValueIdentifier, "Value", "true, false, number or text")),
        ],
    };
    return editor;
}

private UiControlDescription flowPage()
{
    UiControlDescription search = {
        kind: UiControlKind.textField,
        identifier: flowSearchIdentifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Find in the flow",
        enabled: false,
    };
    search.textField.placeholder = "Find a screen, button or handler";
    designerControl(search);
    UiControlDescription steps = {
        kind: UiControlKind.collection,
        identifier: flowStepsIdentifier,
        placement: fill(),
        accessibilityName: "Steps of the game",
        minHeight: 120,
    };
    steps.collection.allowEmpty = true;
    steps.collection.emptyText = "No steps to show.";
    steps.collection.activation = UiCollectionActivation.singleClick;
    UiControlDescription scripts = designerButton(flowScriptsIdentifier, "All scripts",
        "Open the script editor with every script of the project");
    scripts.enabled = false;
    UiControlDescription fit = designerButton(flowFitIdentifier, "Fit to window", "Show the whole flow at once");
    fit.enabled = false;
    UiControlDescription addScreen = designerButton(flowAddScreenIdentifier, "Add screen",
        "Create a screen, to be connected with the others");
    addScreen.enabled = false;
    UiControlDescription arrange = designerButton(flowArrangeIdentifier, "Arrange again",
        "Forget where the steps were moved to, and arrange all of them automatically");
    arrange.enabled = false;
    UiControlDescription view = {
        kind: UiControlKind.row,
        gap: 6,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [fit, arrange],
    };
    UiControlDescription stepColumn = sideColumn("designer.flow.list", null, [addScreen, scripts, view, search, steps]);

    UiControlDescription image = {
        kind: UiControlKind.label,
        identifier: flowImageIdentifier,
        accessibilityName: "Flow of the game",
        hasAcceptsInput: true,
        acceptsInput: false,
        hasContentLayout: true,
        contentLayout: UiContentLayout.imageOnly,
    };
    image.placement.absolute = true;
    image.placement.width = UiSize(UiSizeMode.percent, 100);
    image.placement.height = UiSize(UiSizeMode.percent, 100);
    UiControlDescription surface = {
        kind: UiControlKind.column,
        identifier: flowSurfaceIdentifier,
        placement: fill(),
        children: [image],
    };
    UiControlDescription status = wrappedLabel(flowStatusIdentifier, "Open a project to see its flow.");
    UiControlDescription center = {
        kind: UiControlKind.column,
        identifier: "designer.flow.center",
        gap: 4,
        placement: fill(),
        children: [surface, status],
    };

    UiControlDescription open = designerButton(flowOpenIdentifier, "Open", "Open the file that this step comes from");
    open.enabled = false;
    UiControlDescription group = designerButton(flowGroupIdentifier, "Show each",
        "Show the steps of this group one by one, or as one step again");
    group.visible = false;
    UiControlDescription startup = checkbox(flowStartupIdentifier, "Open when the game starts");
    startup.visible = false;
    UiControlDescription advice = wrappedLabel(flowAdviceIdentifier, "");
    advice.visible = false;
    UiControlDescription links = {
        kind: UiControlKind.collection,
        identifier: flowLinksIdentifier,
        placement: fill(),
        accessibilityName: "Ways to and from this step",
        minHeight: 120,
    };
    links.collection.allowEmpty = true;
    links.collection.emptyText = "No ways to show.";
    links.collection.activation = UiCollectionActivation.singleClick;
    UiControlDescription details = sideColumn("designer.flow.inspector", null, [
        wrappedLabel(flowTitleIdentifier, "Choose a step or a line"),
        wrappedLabel(flowDetailsIdentifier, "Lines show what leads from one step to the next."),
        open, group, startup, flowRow("Pages", inlineSelect(flowPagesIdentifier,
            "Parts of this screen that are shown one at a time")), flowEditor(), advice, links,
    ], 380);
    return page(flowPageIdentifier, "Flow Editor", [stepColumn, center, details]);
}

private UiControlDescription scriptPage()
{
    UiControlDescription editor = {
        kind: UiControlKind.textField,
        identifier: scriptEditorIdentifier,
        placement: fill(),
        accessibilityName: "Script source",
        minHeight: 180,
    };
    editor.textField.multiline = true;
    editor.textField.documentHistory = true;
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
    scriptList.collection.emptyText = "No scripts yet. Choose New script to create one.";
    scriptList.collection.activation = UiCollectionActivation.singleClick;

    UiControlDescription backToFlow = designerButton(scriptFlowIdentifier, "Back to flow",
        "Return to the same place in the flow of the game");
    UiControlDescription newScript = designerButton(scriptNewIdentifier, "New script",
        "Create a new game script file in this project");
    UiControlDescription saveScript = designerButton(scriptSaveIdentifier, "Save",
        "Save changes to the open script");
    saveScript.enabled = false;
    saveScript.placement = UiPlacement(UiSize(UiSizeMode.fixed, 80), UiSize(UiSizeMode.fixed, 34));

    UiControlDescription toggleBreakpoint = designerButton(scriptBreakpointIdentifier, "Toggle breakpoint",
        "Set or clear a breakpoint on the line of the caret, for runs with the Designer overlay");
    toggleBreakpoint.enabled = false;
    toggleBreakpoint.placement = UiPlacement(UiSize(UiSizeMode.fixed, 136), UiSize(UiSizeMode.fixed, 34));

    UiControlDescription details = wrappedLabel(scriptDetailsIdentifier, "Select a script to edit it.");
    details.placement = UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fixed, 34));
    UiControlDescription editorHeader = {
        kind: UiControlKind.row,
        identifier: "designer.script.editor-header",
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [details, toggleBreakpoint, saveScript],
    };
    UiControlDescription breakpoints = statusField(scriptBreakpointsIdentifier, "");
    breakpoints.accessibilityName = "Breakpoints in this script";
    breakpoints.visible = false;

    UiControlDescription handlerName = {
        kind: UiControlKind.textField,
        identifier: scriptHandlerNameIdentifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "UI handler",
        enabled: false,
    };
    handlerName.textField.placeholder = "Zero-argument function name, e.g. startDive";
    designerControl(handlerName);
    UiControlDescription registerHandler = designerButton(scriptHandlerRegisterIdentifier, "Register handler",
        "Expose this zero-argument function as a UI Click action without editing the manifest");
    registerHandler.enabled = false;
    registerHandler.placement = UiPlacement(UiSize(UiSizeMode.fixed, 136), UiSize(UiSizeMode.fixed, 34));
    UiControlDescription registerRow = labeledActionRow("designer.script.handler.register-row", "UI handler",
        handlerName, [registerHandler]);

    UiControlDescription handlerList = inlineSelect(scriptHandlerListIdentifier, "Registered handlers");
    handlerList.enabled = false;
    UiControlDescription unregisterHandler = designerButton(scriptHandlerUnregisterIdentifier, "Unregister",
        "Remove the selected handler from this script's descriptor");
    unregisterHandler.enabled = false;
    unregisterHandler.placement = UiPlacement(UiSize(UiSizeMode.fixed, 136), UiSize(UiSizeMode.fixed, 34));
    UiControlDescription handlerDefinition = designerButton(scriptHandlerDefinitionIdentifier, "Go to definition",
        "Open the function that the selected handler calls");
    handlerDefinition.enabled = false;
    handlerDefinition.placement = UiPlacement(UiSize(UiSizeMode.fixed, 136), UiSize(UiSizeMode.fixed, 34));
    UiControlDescription registeredRow = labeledActionRow("designer.script.handler.list-row", "Registered handlers",
        handlerList, [handlerDefinition, unregisterHandler]);

    UiControlDescription attachTarget = inlineSelect(scriptAttachTargetIdentifier, "Attach target");
    attachTarget.enabled = false;
    UiControlDescription attachButton = designerButton(scriptAttachIdentifier, "Attach",
        "Create or update the script descriptor and attach it to the selected game, domain, or entity");
    attachButton.enabled = false;
    attachButton.placement = UiPlacement(UiSize(UiSizeMode.fixed, 136), UiSize(UiSizeMode.fixed, 34));
    UiControlDescription attachRow = labeledActionRow("designer.script.attach.target-row", "Attach target",
        attachTarget, [attachButton]);

    UiControlDescription attachedList = inlineSelect(scriptAttachedListIdentifier, "Attached to");
    attachedList.enabled = false;
    UiControlDescription detachButton = designerButton(scriptDetachIdentifier, "Detach",
        "Detach this script from the selected game, domain, or entity");
    detachButton.enabled = false;
    detachButton.placement = UiPlacement(UiSize(UiSizeMode.fixed, 136), UiSize(UiSizeMode.fixed, 34));
    UiControlDescription attachedRow = labeledActionRow("designer.script.attach.list-row", "Attached to",
        attachedList, [detachButton]);

    UiControlDescription artifact = select(scriptArtifactIdentifier, "Compiled class or JAR");
    artifact.enabled = false;
    UiControlDescription entryClass = select(scriptEntryClassIdentifier, "Entry class");
    entryClass.enabled = false;
    UiControlDescription artifactRow = {
        kind: UiControlKind.row,
        identifier: scriptArtifactRowIdentifier,
        visible: false,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [artifact, entryClass],
    };

    UiControlDescription apiList = inlineSelect(scriptApiListIdentifier, "APIs");
    apiList.enabled = false;
    UiControlDescription requestApi = designerButton(scriptApiRequestIdentifier, "Request",
        "Add the selected API to the ones this script asks for");
    requestApi.placement = UiPlacement(UiSize(UiSizeMode.fixed, 84), UiSize(UiSizeMode.fixed, 34));
    UiControlDescription removeApi = designerButton(scriptApiRemoveIdentifier, "Remove",
        "Remove the selected API from the ones this script asks for");
    removeApi.placement = UiPlacement(UiSize(UiSizeMode.fixed, 84), UiSize(UiSizeMode.fixed, 34));
    UiControlDescription allowApis = designerButton(scriptApiAllowIdentifier, "Allow in project",
        "Allow every API this script asks for in the project's settings, for all of the game's scripts");
    allowApis.placement = UiPlacement(UiSize(UiSizeMode.fixed, 128), UiSize(UiSizeMode.fixed, 34));
    foreach (button; [&requestApi, &removeApi, &allowApis])
    {
        button.enabled = false;
    }
    UiControlDescription apiRow = labeledActionRow("designer.script.api.row", "APIs",
        apiList, [requestApi, removeApi, allowApis]);

    UiControlDescription createBuild = designerButton(scriptBuildCreateIdentifier, "Create build script",
        "Create the project script build file in the scripts source folder");
    createBuild.enabled = false;
    UiControlDescription listColumn = sideColumn("designer.script.files", null,
        [backToFlow, newScript, createBuild, scriptList] ~ scriptSearchControls());
    UiControlDescription settings = {
        kind: UiControlKind.column,
        identifier: "designer.script.settings.content",
        padding: 12,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            registerRow,
            registeredRow,
            statusField(scriptHandlerStatusIdentifier, ""),
            artifactRow,
            attachRow,
            attachedRow,
            statusField(scriptAttachStatusIdentifier, ""),
            apiRow,
            statusField(scriptApiStatusIdentifier, ""),
            wrappedLabel(scriptRegistrationIdentifier, ""),
        ],
    };
    UiControlDescription settingsPane = {
        kind: UiControlKind.pane,
        identifier: scriptSettingsIdentifier,
        placement: fill(),
        children: [settings, verticalScrollbar(scriptSettingsIdentifier ~ ".scrollbar")],
    };
    settingsPane.overflow = UiOverflow.scroll;
    UiControlDescription status = {
        kind: UiControlKind.label,
        identifier: scriptStatusIdentifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fixed, 20)),
    };
    UiControlDescription editorColumn = {
        kind: UiControlKind.column,
        identifier: "designer.script.editor-column",
        padding: 16,
        gap: 8,
        placement: fill(),
        children: [editorHeader, breakpoints, editor, scriptAssistRow(), status, settingsPane],
    };
    UiControlDescription modAccess = labeledDropdown(scriptModAccessIdentifier, "Sandbox tier",
        "Mod sandbox tier", [
            UiDropdownItem(scriptModAccessUntrusted, 0, scriptModAccessUntrusted, "Untrusted"),
            UiDropdownItem(scriptModAccessSandbox, 0, scriptModAccessSandbox, "Sandbox"),
            UiDropdownItem(scriptModAccessAllowed, 0, scriptModAccessAllowed, "Allowed"),
        ], scriptModAccessUntrusted);
    UiControlDescription modFilesystem = labeledDropdown(scriptModFilesystemIdentifier, "Filesystem access",
        "Mod filesystem access", [
            UiDropdownItem(scriptModFilesystemNone, 0, scriptModFilesystemNone, "None"),
            UiDropdownItem(scriptModFilesystemDataDir, 0, scriptModFilesystemDataDir, "Mod data dir"),
            UiDropdownItem(scriptModFilesystemReadOnly, 0, scriptModFilesystemReadOnly, "Read-only"),
        ], scriptModFilesystemNone);
    UiControlDescription modApisLabel = wrappedLabel("designer.script.mod.api.label", "Host API access");
    smallText(modApisLabel);
    UiControlDescription modApis = {
        kind: UiControlKind.column,
        identifier: "designer.script.mod.api.group",
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            modApisLabel,
            checkbox(scriptModApiSceneIdentifier, "Scene"),
            checkbox(scriptModApiUiIdentifier, "UI"),
            checkbox(scriptModApiInputIdentifier, "Input"),
            checkbox(scriptModApiPhysicsIdentifier, "Physics"),
            checkbox(scriptModApiAudioIdentifier, "Audio"),
        ],
    };
    UiControlDescription tiers = {
        kind: UiControlKind.tabs,
        identifier: scriptTrustTabsIdentifier,
        placement: fill(),
        accessibilityName: "Execution trust tiers",
        children: [
            trustTab(scriptTrustGameTabIdentifier, "Project / Game", gameTrustMatrix()),
            trustTab(scriptTrustModTabIdentifier, "Mods", [
                modAccess,
                modFilesystem,
                checkbox(scriptModNetworkIdentifier, "Network access"),
                checkbox(scriptModNativeIdentifier, "Native modules"),
                checkbox(scriptModShaderIdentifier, "Executable shaders"),
                modApis,
            ]),
            trustTab(scriptTrustEmbeddedTabIdentifier, "Embedded / X3D", [
                checkedBox(scriptEmbeddedEnabledIdentifier, "Enable embedded scripts", true),
                checkbox(scriptEmbeddedNetworkIdentifier, "Network"),
                checkbox(scriptEmbeddedFilesIdentifier, "Filesystem"),
                checkbox(scriptEmbeddedNativeIdentifier, "Native modules"),
                field(scriptEmbeddedOriginIdentifier, "Document origin", "Origin of an embedded script"),
                actionButton(scriptEmbeddedAllowIdentifier, "Allow origin"),
                actionButton(scriptEmbeddedDenyIdentifier, "Deny origin"),
                actionButton(scriptEmbeddedClearIdentifier, "Clear origin overrides"),
            ]),
        ],
    };
    UiControlDescription trust = sideColumn("designer.script.trust", "Execution trust", [
        wrappedLabel(scriptTrustContextIdentifier,
            "Project and game scripts, mod scripts, and embedded X3D scripts are authorized separately."),
        tiers,
        wrappedLabel(scriptPolicyIdentifier, ""),
    ], 420);
    return page(scriptPageIdentifier, "Script Editor", [listColumn, editorColumn, trust]);
}

private UiControlDescription inlineSelect(string identifier, string accessibilityName)
{
    UiControlDescription control = {
        kind: UiControlKind.dropdown,
        identifier: identifier,
        dropdownKind: UiDropdownKind.select,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: accessibilityName,
    };
    designerControl(control);
    return control;
}

private UiControlDescription labeledActionRow(string rowIdentifier, string labelText,
    UiControlDescription input, UiControlDescription[] buttons)
{
    UiControlDescription label = {
        kind: UiControlKind.label,
        text: labelText,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    designerLabel(label);
    UiControlDescription[] children = [input] ~ buttons;
    UiControlDescription row = {
        kind: UiControlKind.row,
        identifier: rowIdentifier,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        paneVertical: UiAlignment.center,
        children: children,
    };
    UiControlDescription group = {
        kind: UiControlKind.column,
        gap: 2,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [label, row],
    };
    return group;
}

private UiControlDescription trustTab(string identifier, string title, UiControlDescription[] children)
{
    UiControlDescription content = {
        kind: UiControlKind.column,
        identifier: identifier ~ ".content",
        padding: 12,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: children,
    };
    UiControlDescription tab = {
        kind: UiControlKind.pane,
        identifier: identifier,
        text: title,
        placement: fill(),
        children: [content, verticalScrollbar(identifier ~ ".scrollbar")],
    };
    tab.overflow = UiOverflow.scroll;
    return tab;
}

private UiControlDescription labeledDropdown(string identifier, string labelText, string accessibilityName,
    UiDropdownItem[] items, ulong selectedItemId)
{
    UiControlDescription label = {
        kind: UiControlKind.label,
        text: labelText,
    };
    smallText(label);
    UiControlDescription dropdown = {
        kind: UiControlKind.dropdown,
        identifier: identifier,
        text: labelText,
        dropdownKind: UiDropdownKind.select,
        dropdownItems: items,
        selectedItemId: selectedItemId,
        accessibilityName: accessibilityName,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    UiControlDescription group = {
        kind: UiControlKind.column,
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [label, dropdown],
    };
    return group;
}

private UiControlDescription[] gameTrustMatrix()
{
    struct RuntimeSpec
    {
        string id;
        string label;
        string fullLabel;
        bool compile;
    }
    struct CapabilitySpec
    {
        string id;
        string label;
        bool defaultOn;
    }
    static immutable RuntimeSpec[4] runtimes = [
        RuntimeSpec(scriptRuntimeWasm, "WASM", "WASM", true),
        RuntimeSpec(scriptRuntimeJavaScript, "JS", "JavaScript", true),
        RuntimeSpec(scriptRuntimePython, "Python", "Python", false),
        RuntimeSpec(scriptRuntimeJava, "Java", "Java", true),
    ];
    static immutable CapabilitySpec[5] capabilities = [
        CapabilitySpec("scene", "Scene", true),
        CapabilitySpec("ui", "UI", true),
        CapabilitySpec("input", "Input", true),
        CapabilitySpec("physics", "Physics", false),
        CapabilitySpec("compile", "Compile during cook and build", false),
    ];

    static immutable UiColor gridBorder = UiColor(0.28f, 0.32f, 0.39f, 1.0f);
    static immutable UiColor headerBackground = UiColor(0.18f, 0.21f, 0.27f, 1.0f);
    static immutable UiColor evenRowBackground = UiColor(0.11f, 0.13f, 0.17f, 1.0f);
    static immutable UiColor oddRowBackground = UiColor(0.14f, 0.16f, 0.20f, 1.0f);

    void styleTableCell(ref UiControlDescription cell, UiColor background, bool centerHorizontal)
    {
        cell.hasPaneAppearance = true;
        cell.paneAppearance.background = background;
        cell.paneAppearance.opacity = 1.0f;
        cell.hasPaddingInsets = true;
        cell.paddingInsets = centerHorizontal ? UiInsets(2, 2, 2, 2) : UiInsets(6, 3, 6, 3);
        cell.paneVertical = UiAlignment.center;
        if (centerHorizontal)
        {
            cell.paneHorizontal = UiAlignment.center;
        }
    }

    void styleTableLabel(ref UiControlDescription label)
    {
        smallText(label);
        label.style.states[0].fields |= UiStyleField.padding | UiStyleField.minSize;
        label.style.states[0].paddingX = 0;
        label.style.states[0].paddingY = 0;
        label.style.states[0].minHeight = 16;
    }

    UiControlDescription selectorLabel = wrappedLabel("designer.script.game.languages.label", "Enabled languages");
    smallText(selectorLabel);
    UiControlDescription[] selectorItems;
    UiControlDescription[] headerCells;

    UiControlDescription capabilityHeaderLabel = wrappedLabel("designer.script.game.matrix.capability-header",
        "Capability");
    styleTableLabel(capabilityHeaderLabel);
    UiControlDescription capabilityHeaderCell = {
        kind: UiControlKind.row,
        identifier: "designer.script.game.matrix.capability-header.cell",
        placement: UiPlacement(UiSize(UiSizeMode.fixed, 128)),
        minWidth: 128,
        maxWidth: 128,
        children: [capabilityHeaderLabel],
    };
    styleTableCell(capabilityHeaderCell, headerBackground, false);
    headerCells ~= capabilityHeaderCell;

    foreach (runtime; runtimes)
    {
        UiControlDescription toggle = checkbox(scriptGameControl(runtime.id), runtime.label);
        toggle.accessibilityName = runtime.fullLabel;
        selectorItems ~= toggle;

        UiControlDescription headerLabel = {
            kind: UiControlKind.label,
            text: runtime.label,
            accessibilityName: runtime.fullLabel,
        };
        styleTableLabel(headerLabel);
        UiControlDescription headerCell = {
            kind: UiControlKind.row,
            identifier: scriptGameHeaderControl(runtime.id),
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            minWidth: 46,
            visible: false,
            accessibilityName: runtime.fullLabel,
            children: [headerLabel],
        };
        styleTableCell(headerCell, headerBackground, true);
        headerCells ~= headerCell;
    }

    UiControlDescription selector = {
        kind: UiControlKind.row,
        identifier: scriptGameSelectorIdentifier,
        gap: 8,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: selectorItems,
    };

    UiControlDescription headerRow = {
        kind: UiControlKind.row,
        identifier: "designer.script.game.matrix.header",
        gap: 1,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: headerCells,
    };

    UiControlDescription[] matrixRows = [headerRow];
    foreach (rowIndex, capability; capabilities)
    {
        UiColor rowBackground = (rowIndex % 2 == 0) ? evenRowBackground : oddRowBackground;
        UiControlDescription[] rowCells;
        UiControlDescription rowLabel = wrappedLabel("designer.script.game.matrix.label." ~ capability.id,
            capability.label);
        styleTableLabel(rowLabel);
        UiControlDescription rowLabelCell = {
            kind: UiControlKind.row,
            identifier: "designer.script.game.matrix.label-cell." ~ capability.id,
            placement: UiPlacement(UiSize(UiSizeMode.fixed, 128)),
            minWidth: 128,
            maxWidth: 128,
            children: [rowLabel],
        };
        styleTableCell(rowLabelCell, rowBackground, false);
        rowCells ~= rowLabelCell;

        foreach (runtime; runtimes)
        {
            bool applicable = capability.id != "compile" || runtime.compile;
            UiControlDescription toggle = checkedBox(scriptGameControl(runtime.id, capability.id), "",
                applicable && capability.defaultOn);
            toggle.enabled = applicable;
            toggle.accessibilityName = applicable
                ? runtime.fullLabel ~ " " ~ capability.label
                : runtime.fullLabel ~ " " ~ capability.label ~ " (not applicable)";
            UiControlDescription cell = {
                kind: UiControlKind.row,
                identifier: scriptGameCellControl(runtime.id, capability.id),
                placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
                minWidth: 46,
                visible: false,
                children: [toggle],
            };
            styleTableCell(cell, rowBackground, true);
            rowCells ~= cell;
        }
        UiControlDescription row = {
            kind: UiControlKind.row,
            identifier: "designer.script.game.matrix.row." ~ capability.id,
            gap: 1,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
            children: rowCells,
        };
        matrixRows ~= row;
    }

    UiControlDescription matrix = {
        kind: UiControlKind.column,
        identifier: scriptGameMatrixIdentifier,
        gap: 1,
        padding: 1,
        visible: false,
        hasPaneAppearance: true,
        paneAppearance: UiPaneAppearance(gridBorder, gridBorder, 2.0f, 1.0f),
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        accessibilityName: "Script language capabilities matrix",
        children: matrixRows,
    };

    UiControlDescription empty = wrappedLabel(scriptGameMatrixEmptyIdentifier,
        "Enable one or more languages above to configure capabilities.");
    smallText(empty);

    return [selectorLabel, selector, empty, matrix];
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

private UiControlDescription inputPage()
{
    UiControlDescription file = {
        kind: UiControlKind.dropdown,
        identifier: inputFileIdentifier,
        accessibilityName: "Input definition file",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    file.dropdownKind = UiDropdownKind.select;
    file.allowEmptySelection = true;
    designerControl(file);
    UiControlDescription tree = {
        kind: UiControlKind.collection,
        identifier: inputTreeIdentifier,
        placement: fill(),
        accessibilityName: "Input contexts, actions and bindings",
        minHeight: 160,
    };
    tree.collection.allowEmpty = true;
    tree.collection.emptyText = "Choose Add context to start the game's input controls.";
    tree.collection.tree = true;
    UiControlDescription buttons = {
        kind: UiControlKind.row,
        identifier: "designer.input.actions",
        gap: 6,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            designerButton(inputAddContextIdentifier, "Add context", "Add a group of actions that is active together"),
            designerButton(inputAddActionIdentifier, "Add action", "Add an action to the selected context"),
            designerButton(inputAddBindingIdentifier, "Add binding",
                "Add a binding to the selected action, then choose a key, mouse button or controller control"),
            designerButton(inputListenIdentifier, "Listen",
                "Capture the next key, mouse button or controller control for the selected binding"),
            designerButton(inputCancelListenIdentifier, "Cancel", "Stop listening without changing the binding"),
            designerButton(inputDeleteIdentifier, "Delete", "Delete the selected context, action or binding"),
        ],
    };
    UiControlDescription test = statusField(inputControllerTestIdentifier,
        "Connect a controller and press its buttons or move its sticks to test it.");
    test.accessibilityName = "Controller test";
    test.textField.maxLines = 10;
    UiControlDescription list = {
        kind: UiControlKind.column,
        identifier: "designer.input.list",
        padding: 8,
        gap: 8,
        placement: fill(),
        children: [wrappedLabel("designer.input.list.title", "Contexts, actions and bindings"), file, buttons, tree,
            wrappedLabel("designer.input.test.title", "Test controllers"), test,
            statusField(inputStatusIdentifier, "")],
    };
    UiControlDescription selection = wrappedLabel(inputSelectionIdentifier, "");
    inspectorLabel(selection, 22);
    UiControlDescription consumers = {
        kind: UiControlKind.column,
        identifier: inputConsumersIdentifier,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
    };
    UiControlDescription settings = {
        kind: UiControlKind.column,
        identifier: inputSettingsIdentifier,
        gap: 4,
        overflow: UiOverflow.scroll,
        placement: fill(),
        children: [verticalScrollbar(inputSettingsIdentifier ~ ".scrollbar"), consumers],
    };
    UiControlDescription inspector = sideColumn("designer.input.inspector", "Property Inspector",
        [selection, settings], 320);
    inspector.padding = 8;
    inspector.gap = 4;
    return page(inputPageIdentifier, "Input", [list, inspector]);
}

/// Width of the text in the Input page's inspector.
private enum double inputTextWidth = 280;

/// A titled group of lines and controls in the Input page's inspector.
UiControlDescription inputInspectorGroup(string identifier, string title, string text,
    UiControlDescription[] children = null)
{
    UiControlDescription heading = {
        kind: UiControlKind.label,
        text: title,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fixed, 20)),
    };
    designerLabel(heading);
    UiControlDescription group = {
        kind: UiControlKind.column,
        identifier: identifier,
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [heading, inspectorLines(identifier ~ ".text", text, inputTextWidth)] ~ children,
    };
    return group;
}

/// A button in the Input page's inspector.
UiControlDescription inputInspectorButton(string identifier, string text, string description)
{
    return designerButton(identifier, text, description);
}

/// A dropdown in the Input page's inspector.
UiControlDescription inputInspectorChoice(string identifier, string name, UiDropdownItem[] items)
{
    UiControlDescription choice = inlineSelect(identifier, name);
    choice.dropdownItems = items;
    return choice;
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
            moduleButton(moduleModelerIdentifier, "Domain Modeler", designerIconModeler),
            moduleButton(moduleScriptIdentifier, "Flow Editor", designerIconScript),
            moduleButton(moduleInputIdentifier, "Input", designerIconInput),
        ],
    };
    return bar;
}

private UiControlDescription runBar()
{
    UiControlDescription target = statusField(runTargetIdentifier, "");
    target.accessibilityName = "What Run starts";
    UiControlDescription result = statusField(runResultIdentifier, "");
    result.accessibilityName = "Result of the last Build menu command";
    UiControlDescription project = modelerButton(runProjectIdentifier, "Run project",
        "Run the project from its saved startup and keep this selection");
    project.visible = false;
    UiControlDescription details = modelerButton(runDetailsIdentifier, "Show output",
        "Show the output of the last Build menu command on the Projects page");
    foreach (button; [&project, &details])
    {
        button.placement.width = UiSize(UiSizeMode.content);
        button.minWidth = 96;
    }
    inspectorLabel(target, 22);
    inspectorLabel(result, 22);
    UiControlDescription next = {
        kind: UiControlKind.row,
        identifier: "designer.run.next",
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [target, project],
    };
    UiControlDescription last = {
        kind: UiControlKind.row,
        identifier: runLastIdentifier,
        visible: false,
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [result, details],
    };
    UiControlDescription bar = {
        kind: UiControlKind.column,
        identifier: "designer.run.bar",
        gap: 2,
        hasPaddingInsets: true,
        paddingInsets: UiInsets(4, 0, 4, 2),
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [next, last, liveRunRow(), liveProfile(), liveInspection()],
    };
    return bar;
}

/// What a run with the Designer overlay does, with the controls the overlay has as well.
private UiControlDescription liveProfile()
{
    UiControlDescription list = {
        kind: UiControlKind.collection, identifier: runProfile ~ "rows",
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fixed, 154)),
    };
    list.collection.itemExtent = 22;
    UiControlDescription navigation = {
        kind: UiControlKind.row, gap: 4, placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: [
            modelerButton(runProfile ~ "previous", "Previous frame", "Inspect the preceding frame"),
            modelerButton(runProfile ~ "next", "Next frame", "Inspect the following frame"),
            modelerButton(runProfile ~ "latest", "Latest", "Follow the latest captured frame"),
            modelerButton(runProfile ~ "export", "Export capture", "Write the measured frames as JSON"),
        ],
    };
    UiControlDescription panel = {
        kind: UiControlKind.column, identifier: runProfile ~ "panel", visible: false,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)), children: [navigation, list],
    };
    return panel;
}

/// The live instances of a run with the Designer overlay and the values of the selected one.
private UiControlDescription liveInspection()
{
    const wide = UiSize(UiSizeMode.fill, 1);
    UiControlDescription text(string identifier, string name)
    {
        UiControlDescription line = statusField(runInspect ~ identifier, "");
        line.accessibilityName = name;
        inspectorLabel(line, 22);
        return line;
    }
    UiControlDescription input(string identifier, string name, string placeholder)
    {
        UiControlDescription field = {
            kind: UiControlKind.textField, identifier: runInspect ~ identifier, accessibilityName: name,
            placement: UiPlacement(wide),
        };
        field.textField.placeholder = placeholder;
        compactField(field);
        return field;
    }
    UiControlDescription list(string identifier, string name, double height)
    {
        UiControlDescription rows = {
            kind: UiControlKind.collection, identifier: runInspect ~ identifier, accessibilityName: name,
            placement: UiPlacement(wide, UiSize(UiSizeMode.fixed, height)),
        };
        rows.collection.tree = true;
        rows.collection.itemExtent = 22;
        rows.collection.spacing = 0;
        rows.collection.activation = UiCollectionActivation.singleClick;
        return rows;
    }
    UiControlDescription column(double share, UiControlDescription[] children)
    {
        UiControlDescription side = {
            kind: UiControlKind.column, gap: 2, placement: UiPlacement(UiSize(UiSizeMode.fill, share)),
            children: children,
        };
        return side;
    }
    UiControlDescription lists = {
        kind: UiControlKind.row, gap: 6, placement: UiPlacement(wide),
        children: [
            column(1, [input("filter", "Filter live instances", "Filter by name or prefab"),
                list("instances", "Live instances", 198), text("more", "Instances that are not listed")]),
            column(1.8, [list("values", "Physics and component values", 222), text("title", "Selected instance"),
                text("clock", "Clock of the domain")]),
        ],
    };
    UiControlDescription apply = modelerButton(runInspect ~ "apply", "Apply",
        "Change the value in the running game only");
    apply.placement.width = UiSize(UiSizeMode.content);
    apply.minWidth = 72;
    UiControlDescription edited = {
        kind: UiControlKind.row, identifier: runInspect ~ "edit", visible: false, gap: 4,
        placement: UiPlacement(wide),
        children: [text("property", "Selected value"), input("value", "New value", ""), apply],
    };
    UiControlDescription panel = {
        kind: UiControlKind.column, identifier: runInspect ~ "panel", visible: false, gap: 2,
        placement: UiPlacement(wide),
        children: [lists, edited, text("hint", "What the value takes"), text("result", "Result of the last edit")],
    };
    return panel;
}

private UiControlDescription liveRunRow()
{
    UiControlDescription state = statusField(runStateIdentifier, "");
    state.accessibilityName = "State of the running game";
    inspectorLabel(state, 22);
    UiControlDescription[] children = [state];
    void add(string identifier, string text, string description, double width)
    {
        UiControlDescription button = modelerButton(identifier, text, description);
        button.placement.width = UiSize(UiSizeMode.content);
        button.minWidth = width;
        children ~= button;
    }
    add(runContinueIdentifier, "Continue", "Let the stopped script run on", 72);
    add(runStepIntoIdentifier, "Step into", "Run the script to the next line, also in a function it calls", 72);
    add(runStepOverIdentifier, "Step over", "Run the script to the next line of this function", 72);
    add(runPauseIdentifier, "Pause", "Pause or resume the simulation", 72);
    add(runStepIdentifier, "Step simulation", "Advance the paused simulation by one step", 112);
    add(runCaptureIdentifier, "Start capture", "Start or stop measuring frames", 100);
    add(runProfile ~ "toggle", "Profile", "Show systems and workloads for a captured frame", 72);
    add(runInspect ~ "toggle", "Inspect", "Show live instances, physics and values, and edit them in the running game", 72);
    add(runStopIdentifier, "Stop game", "End the running game", 80);
    UiControlDescription row = {
        kind: UiControlKind.row,
        identifier: runLiveIdentifier,
        visible: false,
        gap: 4,
        placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        children: children,
    };
    return row;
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
    auto autoOpen = checkbox(openProjectOnNewAddIdentifier, "Open Project on New/Add");
    autoOpen.value = 1;
    UiControlDescription scrolling = checkbox(naturalScrollingIdentifier, "Natural scrolling");
    scrolling.accessibilityDescription = "Invert scroll direction. Off uses traditional scrolling.";
    auto tools = designerField(packagingToolsIdentifier, "Packaging tool folders",
        "Extra folders for tools such as rpmbuild, makeappx or iscc, separated by " ~ pathSeparator);
    UiControlDescription body = {
        kind: UiControlKind.column,
        identifier: "designer.settings.body",
        padding: 16,
        gap: 12,
        placement: fill(),
        children: [
            wrappedLabel("designer.settings.heading", "Settings"),
            scrolling,
            autoOpen,
            wrappedLabel(settingsDirectoryIdentifier, "Projects directory: not set"),
            tools,
        ],
    };
    UiControlDescription description = page(settingsPageIdentifier, "Settings", [body]);
    description.visible = false;
    return description;
}

/// A draggable divider between two adjacent panes in a row or column.
UiControlDescription paneSplitter(string identifier, string firstIdentifier, string secondIdentifier)
{
    UiControlDescription control = {
        kind: UiControlKind.splitter,
        identifier: identifier,
        splitterFirst: firstIdentifier,
        splitterSecond: secondIdentifier,
        accessibilityName: "Resize pane divider",
    };
    control.splitter.thickness = 6.0;
    control.splitter.hitSize = 10.0;
    control.splitter.resettable = true;
    return control;
}

/// A vertical scrollbar attached to the scrollable pane that owns it (or `targetIdentifier`).
UiControlDescription verticalScrollbar(string identifier, string targetIdentifier = null)
{
    UiControlDescription control = {
        kind: UiControlKind.scrollbar,
        identifier: identifier,
        scrollbarVertical: true,
        scrollbarTarget: targetIdentifier,
        accessibilityName: "Vertical scrollbar",
    };
    control.scrollbar.visibility = UiScrollbarVisibility.automatic;
    control.scrollbar.thickness = 10.0;
    return control;
}

private UiControlDescription page(string identifier, string title, UiControlDescription[] columns)
{
    UiControlDescription[] rowChildren = columns.dup;
    for (size_t index = 0; index + 1 < columns.length; ++index)
    {
        if (columns[index].identifier.length != 0 && columns[index + 1].identifier.length != 0)
        {
            rowChildren ~= paneSplitter(columns[index].identifier ~ ".splitter",
                columns[index].identifier, columns[index + 1].identifier);
        }
    }
    UiControlDescription description = {
        kind: UiControlKind.pane,
        identifier: identifier,
        text: title,
        visible: false,
        placement: fill(),
        children: [
            {
                kind: UiControlKind.row,
                gap: columns.length > 1 ? 0 : 8,
                placement: fill(),
                children: rowChildren,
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

private UiControlDescription sideColumn(string identifier, string title, UiControlDescription[] children,
    double width = 280)
{
    UiControlDescription[] content;
    if (title.length != 0)
    {
        content ~= wrappedLabel(identifier ~ ".title", title);
    }
    content ~= children;
    UiPlacement placement;
    placement.width = UiSize(UiSizeMode.fixed, width);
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

private UiPlacement fill()
{
    return UiPlacement(UiSize(UiSizeMode.fill, 1), UiSize(UiSizeMode.fill, 1));
}

/// Entity attachments are separate from the toolbar dialog that creates standalone entities.
UiControlDescription entityAddDialog()
{
    UiControlDescription input(string id, string hint)
    {
        UiControlDescription field = {
            kind: UiControlKind.textField, identifier: id, accessibilityName: hint,
            placement: UiPlacement(UiSize(UiSizeMode.fill, 1)),
        };
        field.textField.placeholder = hint;
        return field;
    }
    UiControlDescription choices = {
        kind: UiControlKind.collection, identifier: attachList, accessibilityName: "Add to entity",
        minHeight: 260, maxHeight: 260, minWidth: 420,
    };
    choices.collection.allowEmpty = true;
    UiControlDescription dialog = {
        kind: UiControlKind.modal, identifier: attachDialog, minWidth: 460,
    };
    dialog.placement.absolute = true;
    dialog.modal.variant = UiModalVariant.dialog;
    dialog.modal.title = "Add to entity";
    dialog.modal.blocking = true;
    dialog.modal.dimBackground = true;
    dialog.modal.acquireFocus = true;
    dialog.modal.contentSized = true;
    dialog.modalActions = [
        UiModalActionDescription(modelerAddAcceptAction, "Add", true, false, false),
        UiModalActionDescription(modelerAddCancelAction, "Cancel", false, true, true),
    ];
    dialog.modalBody = [
        input(attachSearch, "Search components, files and entities"), choices,
        input(attachRelation, "Relationship name"), input(attachName, "New entity name"),
        wrappedLabel(attachError, ""),
    ];
    return dialog;
}
