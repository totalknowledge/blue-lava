// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

/// The Designer overlay: an interface of its own inside the game's window. It shows the session and passes
/// what the developer does to it, and keeps no state of the game itself.
module bluelava.player.development.overlay;

import bluelava.core.context;
import bluelava.modules.graphics.api : GraphicsFrame;
import bluelava.modules.graphics.sulfur_provider : SulfurGraphicsFrame;
import bluelava.player.options : MovieOptions;
import bluelava.modules.input.sulfur_provider : SulfurInputAccess, sulfurInputModuleIdentifier;
import bluelava.modules.ui.api;
import bluelava.modules.ui.rows : Row = UiRow, RowList = UiRowList;
import bluelava.modules.ui.sulfur_provider : SulfurUiModule;
import bluelava.modules.window.sulfur_provider : SulfurWindowAccess, sulfurWindowModuleIdentifier;
import bluelava.player.development.debugger;
import bluelava.player.development.describe;
import bluelava.player.development.editing : PropertyEdit;
import bluelava.player.development.inspector;
import bluelava.player.development.profile;
import bluelava.player.development.session;
import std.algorithm.comparison : max, min;
import std.algorithm.searching : canFind;
import std.array : replace, split;
import std.conv : ConvException, to;
import std.string : strip;

/// The key that hides and shows the overlay, as a Linux input event code.
enum uint overlayKey = 68;
enum overlayKeyName = "F10";
private enum uint enterKey = 28;
private enum uint keypadEnterKey = 96;

private enum ulong overlayContextIdentifier = 3;
private enum int overlayStackingOrder = 1_000_000;
/// The most instances listed at once. The filter finds the others.
private enum size_t maximumRows = 1_000;
private enum double panelWidth = 440;
private enum double graphHeight = 110;

DevelopmentView createDesignerOverlay(EngineContext context, DevelopmentSession session, out string error)
{
    auto window = cast(SulfurWindowAccess) context.modules().activeModule(sulfurWindowModuleIdentifier);
    auto input = cast(SulfurInputAccess) context.modules().activeModule(sulfurInputModuleIdentifier);
    if (window is null || input is null)
    {
        error = "the Designer overlay needs the game's window and input";
        return null;
    }
    auto overlay = new DesignerOverlay(context, session, window);
    if (overlay.open(input, error))
        return overlay;
    overlay.close();
    return null;
}

bool renderMovieUi(EngineContext engine, GraphicsFrame frame)
{
    import bluelava.modules.ui.sulfur_provider : SulfurUiAccess;
    auto provider = engine.modules().capabilityProvider(uiCapability);
    if (provider is null) return true;
    auto game = cast(SulfurUiAccess)provider;
    auto target = cast(SulfurGraphicsFrame)frame;
    return game !is null && target !is null &&
        sulfur_ui_render(game.nativeUi(), target.nativeTarget(), cast(float)frame.scale()) == SULFUR_STATUS_SUCCESS;
}

private enum Page
{
    instances,
    scripts,
    profile,
    movie,
}

/// Which input the overlay keeps from the game.
struct InputRouting
{
    /// Presses the game saw, whose releases it must see as well.
    private bool[ulong] gameHolds;
    /// Presses the overlay kept, whose releases the game must not see.
    private bool[ulong] overlayHolds;

    private static ulong key(const ref sulfur_input_event event)
    {
        return event.device_id * 0x1_0000 + event.control_index;
    }

    /// Whether the game must not see `event`. `wanted` is whether the overlay would keep it.
    bool keeps(const ref sulfur_input_event event, bool wanted)
    {
        switch (event.kind)
        {
        case SULFUR_INPUT_KEY_PRESSED:
        case SULFUR_INPUT_BUTTON_PRESSED:
            (wanted ? overlayHolds : gameHolds)[key(event)] = true;
            return wanted;
        case SULFUR_INPUT_KEY_RELEASED:
        case SULFUR_INPUT_BUTTON_RELEASED:
            const bool kept = overlayHolds.remove(key(event));
            const bool seen = gameHolds.remove(key(event));
            return kept && !seen;
        case SULFUR_INPUT_KEY_REPEATED:
            return (key(event) in overlayHolds) !is null || wanted;
        case SULFUR_INPUT_SCROLLED:
        case SULFUR_INPUT_RELATIVE_CHANGED:
        case SULFUR_INPUT_POINTER_MOVED:
        case SULFUR_INPUT_TEXT_COMMITTED:
        case SULFUR_INPUT_TEXT_PREEDIT:
        case SULFUR_INPUT_GESTURE_BEGAN:
        case SULFUR_INPUT_GESTURE_UPDATED:
        case SULFUR_INPUT_GESTURE_ENDED:
        case SULFUR_INPUT_ABSOLUTE_CHANGED:
            return wanted;
        default:
            // Devices, focus, touches that end and synchronization matter to the game at any time.
            return wanted && event.kind == SULFUR_INPUT_CONTACT_BEGAN;
        }
    }

    bool gameHoldsButton() const
    {
        return gameHolds.length != 0;
    }
}

unittest
{
    InputRouting routing;
    sulfur_input_event event;
    event.device_id = 2;
    event.control_index = 30;
    event.kind = SULFUR_INPUT_KEY_PRESSED;
    assert(!routing.keeps(event, false));
    // The overlay takes the keyboard while the game holds the key. The game still learns of its release.
    event.kind = SULFUR_INPUT_KEY_RELEASED;
    assert(!routing.keeps(event, true));
    event.kind = SULFUR_INPUT_KEY_PRESSED;
    assert(routing.keeps(event, true));
    event.kind = SULFUR_INPUT_KEY_RELEASED;
    assert(routing.keeps(event, false));
    event.kind = SULFUR_INPUT_FOCUS_CHANGED;
    assert(!routing.keeps(event, true));
    event.kind = SULFUR_INPUT_SCROLLED;
    assert(routing.keeps(event, true) && !routing.keeps(event, false));
}

unittest
{
    Row row(ulong id, ulong parent = 0) { return Row(id, parent); }
    assert(RowList.appendsPerParent([row(1), row(3, 1), row(2)], [row(1), row(3, 1), row(4, 1), row(2)]));
    assert(!RowList.appendsPerParent([row(1), row(3, 1)], [row(1), row(4, 1), row(3, 1)]));
}

private final class DesignerOverlay : DevelopmentView, UiEventListener
{
    private EngineContext context;
    private DevelopmentSession session;
    private SulfurWindowAccess window;
    private SulfurUiModule ui;
    private sulfur_input_context* nativeInput;
    private EventBatchSubscription inputSubscription;
    private EventBatchSubscription windowSubscription;
    private InputRouting routing;
    private bool visible = true;
    private bool closed;
    private bool pointerInside;
    private bool graphPressed;
    private double panelLeft = 0;
    private double panelHeight = 0;
    private double windowWidth = 0;
    private Page page;
    private ulong seen;
    private bool held;
    private string[string] texts;
    private bool[string] flags;
    private RowList instances, components, programs, source, variables, frameList;
    private InstanceKey[ulong] instanceKeys;
    /// The rows of the selected instance that hold a value.
    private InspectionRow[ulong] valueRows;
    private InstanceKey editedInstance;
    private string editedComponent, editedProperty;
    private string typedValue;
    private string shownResult;
    private string filter;
    private string shownProgram;
    private string shownSource;
    private string[ulong] programKeys;
    private int shownLine;
    private double[] bars;
    private double barLimit = 0;
    private ptrdiff_t markedBar = -1;
    private ulong firstBarFrame;

    this(EngineContext context, DevelopmentSession session, SulfurWindowAccess window)
    {
        this.context = context;
        this.session = session;
        this.window = window;
    }

    bool open(SulfurInputAccess input, out string error)
    {
        nativeInput = input.nativeInput();
        ui = new SulfurUiModule(context);
        if (!ui.initializeOverlay(window, nativeInput, overlayContextIdentifier, overlayStackingOrder))
        {
            error = "the Designer overlay could not open";
            return false;
        }
        UiControlHandle root;
        UiFailure failure;
        if (ui.createControl(UiControlHandle.init, describePanel(), root, failure) != UiStatus.success)
        {
            error = "the Designer overlay could not build its panel: " ~ failure.describe();
            return false;
        }
        foreach (list; [&instances, &components, &programs, &source, &variables, &frameList])
            list.ui = ui;
        instances.control = ui.findControl("overlay.instances.list");
        components.control = ui.findControl("overlay.instances.components");
        programs.control = ui.findControl("overlay.scripts.list");
        source.control = ui.findControl("overlay.scripts.source");
        variables.control = ui.findControl("overlay.scripts.variables");
        frameList.control = ui.findControl("overlay.profile.values");
        ui.addEventListener(this);
        ui.setOverlayPainter(&paintGraph);
        // Above the input module's observer, so nothing the overlay keeps reaches the game.
        if (context.registerBatchedEvent(&sulfur_input_event_type, 1_000, &receiveInput, cast(void*) this,
                &inputSubscription) != SULFUR_STATUS_SUCCESS ||
            context.registerBatchedEvent(&sulfur_window_event_type, 1_000, &windowEvent, cast(void*) this,
                &windowSubscription) != SULFUR_STATUS_SUCCESS)
        {
            error = "the Designer overlay could not follow the window";
            return false;
        }
        refresh();
        return true;
    }

    // --- DevelopmentView ---

    void refresh()
    {
        if (closed)
            return;
        ui.dispatchOverlayEvents();
        placePanel();
        if (!visible || seen == session.revision())
            return;
        seen = session.revision();
        const bool nowHeld = session.simulation().held();
        if (held && !nowHeld)
            releaseFocus();
        held = nowHeld;
        showState();
        final switch (page)
        {
        case Page.instances:
            showInstances();
            break;
        case Page.scripts:
            showScripts();
            break;
        case Page.movie:
            setText("overlay.movie.action", session.recording() ? "Stop and save" : "Record movie");
            setText("overlay.movie.status", movieError.length ? movieError : session.recordingStatus());
            foreach (field; ["path", "width", "height", "fps", "count", "audio"])
                setEnabled("overlay.movie." ~ field, !session.recording());
            break;
        case Page.profile:
            showProfile();
            break;
        }
    }

    void scriptStopped()
    {
        shownProgram = session.scripts().stop().program.resource;
        shownLine = 0;
        show(true);
        openPage(Page.scripts);
    }

    void drawHeld()
    {
        cast(void) window.drawHeldFrame();
    }

    void close()
    {
        if (closed)
            return;
        closed = true;
        if (inputSubscription.value != 0)
            cast(void) context.unregisterBatchedEvent(inputSubscription);
        if (windowSubscription.value != 0)
            cast(void) context.unregisterBatchedEvent(windowSubscription);
        if (ui !is null)
            ui.shutdownModule();
    }

    private void show(bool shown)
    {
        if (visible == shown)
            return;
        visible = shown;
        pointerInside = false;
        graphPressed = false;
        seen = 0;
        releaseFocus();
        ui.setOverlayVisible(shown);
        cast(void) context.requestRender();
    }

    /// Gives the keyboard back to the game.
    private void releaseFocus()
    {
        sulfur_ui_context* native = ui.nativeUi();
        if (native !is null)
            cast(void) sulfur_ui_focus_control(native, null, false);
    }

    private void openPage(Page next)
    {
        page = next;
        seen = 0;
        foreach (index, name; ["instances", "scripts", "profile", "movie"])
        {
            cast(void) ui.setVisible(ui.findControl("overlay." ~ name), index == next);
            cast(void) ui.setSelected(ui.findControl("overlay.tab." ~ name), index == next);
        }
        ui.repaintOverlay();
    }

    // --- Input ---

    private static extern(C) sulfur_event_flow receiveInput(const(void)* payload, void* user)
    {
        auto self = cast(DesignerOverlay) user;
        try
            return self.input(*cast(const(sulfur_input_event)*) payload) ? SULFUR_EVENT_STOP : SULFUR_EVENT_CONTINUE;
        catch (Exception)
            return SULFUR_EVENT_CONTINUE;
    }

    private static extern(C) sulfur_event_flow windowEvent(const(void)* payload, void* user)
    {
        auto event = cast(const(sulfur_window_event)*) payload;
        if (event.kind == SULFUR_WINDOW_CLOSE_REQUESTED)
            (cast(DesignerOverlay) user).session.letGo();
        return SULFUR_EVENT_CONTINUE;
    }

    /// Returns whether the game must not see the event.
    private bool input(const ref sulfur_input_event event)
    {
        if (isOverlayKey(event))
        {
            if (event.kind == SULFUR_INPUT_KEY_PRESSED)
                show(!visible);
            return true;
        }
        const bool gameHeld = session.simulation().held();
        if (!visible)
            return routing.keeps(event, gameHeld);
        if (event.kind == SULFUR_INPUT_KEY_PRESSED && editing() && isKey(event, enterKey, keypadEnterKey))
        {
            applyValue();
            return routing.keeps(event, true);
        }

        bool wanted = gameHeld;
        switch (event.kind)
        {
        case SULFUR_INPUT_POINTER_ENTERED:
        case SULFUR_INPUT_POINTER_MOVED:
            pointerInside = event.x >= panelLeft;
            // A drag that started in the game stays there.
            wanted = wanted || (pointerInside && !routing.gameHoldsButton());
            if (graphPressed)
                chooseBar(event.x);
            break;
        case SULFUR_INPUT_POINTER_LEFT:
            pointerInside = false;
            break;
        case SULFUR_INPUT_BUTTON_PRESSED:
            if (!isPointer(event))
                break;
            pointerInside = event.x >= panelLeft;
            wanted = wanted || pointerInside;
            if (!pointerInside)
                releaseFocus();
            else if (insideGraph(event.x, event.y))
            {
                graphPressed = true;
                chooseBar(event.x);
            }
            break;
        case SULFUR_INPUT_BUTTON_RELEASED:
            graphPressed = false;
            break;
        case SULFUR_INPUT_SCROLLED:
        case SULFUR_INPUT_RELATIVE_CHANGED:
        case SULFUR_INPUT_CONTACT_BEGAN:
            wanted = wanted || pointerInside;
            break;
        case SULFUR_INPUT_KEY_PRESSED:
        case SULFUR_INPUT_KEY_REPEATED:
        case SULFUR_INPUT_TEXT_COMMITTED:
        case SULFUR_INPUT_TEXT_PREEDIT:
            wanted = wanted || keyboardInside();
            break;
        default:
        }
        const bool kept = routing.keeps(event, wanted);
        // The overlay sees where the pointer goes even when the game does as well, to drop its highlight.
        if (kept || event.kind == SULFUR_INPUT_POINTER_MOVED || event.kind == SULFUR_INPUT_POINTER_LEFT ||
            event.kind == SULFUR_INPUT_POINTER_ENTERED ||
            event.kind == SULFUR_INPUT_FOCUS_CHANGED || event.kind == SULFUR_INPUT_MODIFIERS_CHANGED)
            cast(void) ui.handleOverlayInput(&event);
        return kept;
    }

    /// Typing and list navigation belong to the overlay. A button that was clicked does not take the keyboard.
    private bool keyboardInside()
    {
        UiControlHandle focused;
        UiControlKind kind;
        return ui.focusedControl(focused) == UiStatus.success && focused.isValid() &&
            ui.controlKind(focused, kind) == UiStatus.success &&
            (kind == UiControlKind.textField || kind == UiControlKind.collection);
    }

    private bool editing()
    {
        UiControlHandle focused;
        return ui.focusedControl(focused) == UiStatus.success && focused.isValid() &&
            focused == ui.findControl("overlay.edit.value");
    }

    private bool isOverlayKey(const ref sulfur_input_event event)
    {
        if (event.kind != SULFUR_INPUT_KEY_PRESSED && event.kind != SULFUR_INPUT_KEY_RELEASED &&
            event.kind != SULFUR_INPUT_KEY_REPEATED)
            return false;
        return isKey(event, overlayKey);
    }

    private bool isKey(const ref sulfur_input_event event, const uint[] codes...)
    {
        sulfur_input_control control;
        return sulfur_input_control_get(nativeInput, event.device_id, event.control_index, &control) ==
            SULFUR_STATUS_SUCCESS && codes.canFind(control.meaning != 0 ? control.meaning : control.native_code);
    }

    private bool isPointer(const ref sulfur_input_event event)
    {
        sulfur_input_device_information device;
        return sulfur_input_device_get(nativeInput, event.device_id, &device) == SULFUR_STATUS_SUCCESS &&
            device.classification == SULFUR_INPUT_CLASS_POINTER;
    }

    void onUiEvent(const UiEvent event)
    {
        switch (event.kind)
        {
        case UiEventKind.activated:
            activate(event.controlIdentifier);
            break;
        case UiEventKind.textChanged:
            if (event.controlIdentifier == "overlay.instances.filter")
            {
                filter = event.text.strip();
                seen = 0;
            }
            else if (event.controlIdentifier == "overlay.scripts.find")
                findLine(event.text);
            else if (event.controlIdentifier == "overlay.edit.value")
                typedValue = event.text;
            break;
        case UiEventKind.collectionSelectionChanged:
        case UiEventKind.collectionActivated:
            if (event.controlIdentifier == "overlay.instances.list")
            {
                if (auto key = event.itemId in instanceKeys)
                    session.select(*key);
            }
            else if (event.controlIdentifier == "overlay.instances.components")
            {
                if (auto row = event.itemId in valueRows)
                    openValue(*row);
                else if (event.itemId != 0)
                {
                    editedProperty = null;
                    seen = 0;
                }
            }
            else if (event.controlIdentifier == "overlay.scripts.list")
            {
                auto program = event.itemId in programKeys;
                if (program !is null && *program != shownProgram)
                {
                    shownProgram = *program;
                    shownLine = 0;
                    seen = 0;
                }
            }
            break;
        case UiEventKind.collectionCheckChanged:
            if (event.controlIdentifier == "overlay.scripts.source")
            {
                session.setBreakpoint(shownProgram, cast(int) event.itemId, event.flag);
            }
            break;
        default:
        }
    }

    private bool includeAudio;
    private string movieError;

    private void recordMovie()
    {
        movieError = null;
        seen = 0;
        if (session.recording())
        {
            session.stopMovie();
            return;
        }
        string field(string name)
        {
            string value;
            cast(void)ui.text(ui.findControl("overlay.movie." ~ name), value);
            return value.strip;
        }
        try
        {
            auto options = MovieOptions(field("path"), field("width").to!uint, field("height").to!uint,
                field("fps").to!uint, field("count").to!uint, includeAudio);
            movieError = session.startMovie(options);
        }
        catch (Exception ex) { movieError = "Cannot record: " ~ ex.msg; }
    }

    private void activate(string control)
    {
        switch (control)
        {
        case "overlay.hide":
            show(false);
            break;
        case "overlay.tab.instances":
            openPage(Page.instances);
            break;
        case "overlay.tab.scripts":
            openPage(Page.scripts);
            break;
        case "overlay.tab.movie":
            openPage(Page.movie);
            break;
        case "overlay.movie.action":
            recordMovie();
            break;
        case "overlay.movie.audio":
            includeAudio = !includeAudio;
            setText(control, includeAudio ? "Game audio on" : "Game audio off");
            break;
        case "overlay.tab.profile":
            openPage(Page.profile);
            break;
        case "overlay.pause":
            if (session.paused() || session.scripts().stopped())
                session.resume();
            else
                session.pause();
            break;
        case "overlay.step":
            cast(void) session.stepSimulation();
            break;
        case "overlay.stop":
            session.stopGame();
            break;
        case "overlay.edit.apply":
            applyValue();
            break;
        case "overlay.scripts.continue":
            session.continueScript(ScriptStep.resume);
            break;
        case "overlay.scripts.into":
            session.continueScript(ScriptStep.into);
            break;
        case "overlay.scripts.over":
            session.continueScript(ScriptStep.over);
            break;
        case "overlay.profile.capture":
            if (session.isCapturing())
                session.stopCapture();
            else
                session.startCapture();
            break;
        case "overlay.profile.export":
            cast(void) session.exportCapture();
            break;
        case "overlay.profile.previous":
            moveFrame(-1);
            break;
        case "overlay.profile.next":
            moveFrame(1);
            break;
        default:
        }
    }

    /// Scrolls the source to a line number, or to the first line that holds `text`.
    private void findLine(string text)
    {
        auto program = session.scripts().findProgram(shownProgram);
        if (program is null || text.length == 0)
            return;
        int line;
        try
            line = text.to!int;
        catch (ConvException)
        {
            foreach_reverse (index, content; program.source)
                if (content.canFind(text))
                    line = cast(int) index + 1;
        }
        if (line < 1 || line > program.source.length)
            return;
        revealLine(line);
    }

    private void revealLine(int line)
    {
        // The lines around it come into view first.
        foreach (near; [line + 3, line - 3, line])
            cast(void) ui.scrollCollectionToItem(source.control, near);
        cast(void) ui.selectCollectionItem(source.control, line, true);
    }

    private void moveFrame(int distance)
    {
        auto capture = session.capture();
        const ptrdiff_t at = session.selectedFrame();
        if (at >= 0 && at + distance >= 0 && at + distance < capture.length)
            session.selectFrame(capture[at + distance].number);
    }

    // --- Content ---

    private void setText(string control, string text)
    {
        if (auto last = control in texts)
            if (*last == text)
                return;
        texts[control] = text;
        auto handle = ui.findControl(control);
        cast(void) ui.setText(handle, text);
        // A line with nothing to say takes no room.
        cast(void) ui.setVisible(handle, text.length != 0);
    }

    private void setEnabled(string control, bool enabled)
    {
        if (auto last = control in flags)
            if (*last == enabled)
                return;
        flags[control] = enabled;
        cast(void) ui.setEnabled(ui.findControl(control), enabled);
    }

    /// Follows the size of the window, at whose right edge the panel is.
    private void placePanel()
    {
        double width, height;
        ui.overlaySize(width, height);
        if (width == windowWidth && height == panelHeight)
            return;
        windowWidth = width;
        panelHeight = height;
        panelLeft = max(0.0, width - panelWidth);
        ui.repaintOverlay();
    }

    private void showState()
    {
        const bool stopped = session.scripts().stopped();
        const bool paused = session.paused();
        string state = "Running";
        if (stopped)
        {
            auto stop = &session.scripts().stop();
            state = "Stopped at " ~ programName(stop.program.resource) ~ ":" ~ stop.line.to!string ~
                (paused ? ", simulation paused" : "");
        }
        else if (paused)
        {
            const steps = session.simulation().stepCount();
            state = steps == 0 ? "Paused" : "Paused, " ~ steps.to!string ~ (steps == 1 ? " step" : " steps") ~ " taken";
        }
        setText("overlay.state", state);
        setText("overlay.pause", paused || stopped ? "Resume" : "Pause");
        setEnabled("overlay.step", paused && !stopped);
        setText("overlay.notice", session.notice());
    }

    private void showInstances()
    {
        Row[] rows;
        size_t count;
        InstanceKey[ulong] keys;
        foreach (domain; session.domains())
        {
            const ulong parent = domain.id << 40;
            keys[parent] = InstanceKey(domain.id);
            rows ~= Row(parent, 0, domain.identifier ~ "  (" ~ domain.instances.length.to!string ~ ", " ~
                domain.state ~ ", " ~ describeMode(domain.mode) ~ ")", UiCollectionItemFlag.branch);
            foreach (row; domain.instances)
            {
                if (!matches(row, filter) || ++count > maximumRows)
                    continue;
                // The generation keeps a new instance in the same slot apart from the old one.
                const ulong id = parent | ((cast(ulong) row.key.generation & 0xFFFF) << 24) | (row.key.entity & 0xFF_FFFF);
                keys[id] = row.key;
                rows ~= Row(id, parent, row.name ~ "  #" ~ row.key.entity.to!string ~
                    (row.prefab.length == 0 || row.prefab == row.name ? "" : "  " ~ row.prefab) ~
                    (row.active ? "" : "  (inactive)"));
            }
        }
        instanceKeys = keys;
        instances.show(rows);
        setText("overlay.instances.more", count > maximumRows ? (count - maximumRows).to!string ~
            " more. Type in the filter to find them." : "");
        showDetails();
    }

    private void showDetails()
    {
        auto domain = session.selectedDomain();
        setText("overlay.instances.clock", domain is null ? "" : describeClock(*domain, session.paused()));
        auto details = session.details();
        valueRows = null;
        if (details is null)
        {
            setText("overlay.instances.title", domain is null
                ? "Select an instance to see its values, or a domain to see its clock." : "");
            setText("overlay.instances.prefab", "");
            components.show(null);
            showEditor();
            return;
        }
        setText("overlay.instances.title", details.name ~ "  #" ~ details.key.entity.to!string ~
            (details.active ? "" : "  (inactive)"));
        setText("overlay.instances.prefab", details.prefab.length == 0 ? "Source prefab unknown"
            : "Prefab: " ~ details.prefab ~ (details.localId.length == 0 ? "" : ", part " ~ details.localId));
        Row[] rows;
        foreach (row; describeInstance(context, *details))
        {
            rows ~= Row(row.id, row.parent, row.text, row.branch ? UiCollectionItemFlag.branch : 0);
            if (row.property.length != 0)
                valueRows[row.id] = row;
        }
        components.show(rows);
        showEditor();
    }

    // --- Editor ---

    private void openValue(const InspectionRow row)
    {
        auto details = session.details();
        if (details is null)
            return;
        editedInstance = details.key;
        editedComponent = row.component;
        editedProperty = row.property;
        shownResult = null;
        enterValue(describeEditor(details, editedComponent, editedProperty).input);
        seen = 0;
    }

    /// Puts a value into the field, in place of what was typed.
    private void enterValue(string text)
    {
        typedValue = text;
        cast(void) ui.setText(ui.findControl("overlay.edit.value"), text);
    }

    private void applyValue()
    {
        if (editedProperty.length != 0)
            session.edit(PropertyEdit(editedInstance, editedComponent, editedProperty, typedValue));
    }

    private void showEditor()
    {
        auto details = session.details();
        if (details is null || details.key != editedInstance)
            editedProperty = null;
        const editor = editedProperty.length == 0 ? EditorText.init
            : describeEditor(details, editedComponent, editedProperty);
        // The editor keeps its place while nothing is chosen, so that the list does not move under the pointer.
        cast(void) ui.setVisible(ui.findControl("overlay.edit"), details !is null);
        foreach (identifier; ["overlay.edit.value", "overlay.edit.apply"])
            cast(void) ui.setEnabled(ui.findControl(identifier), editor.editable);
        if (editor.title.length == 0)
        {
            setText("overlay.edit.title", "No value selected");
            setText("overlay.edit.hint", "Select a value to change it in this run only.");
            if (typedValue.length != 0)
                enterValue(null);
            return;
        }
        setText("overlay.edit.title", editor.title);
        const result = session.lastEdit();
        const bool own = result.edit.component == editedComponent && result.edit.property == editedProperty;
        const string message = own ? result.message : null;
        if (message != shownResult)
        {
            shownResult = message;
            // The field takes the value the instance really holds.
            if (own && result.applied)
                enterValue(editor.input);
        }
        setText("overlay.edit.hint", message.length != 0 ? message : editor.hint);
    }

    private static string programName(string resource)
    {
        auto parts = resource.split(":");
        return parts[$ - 1].split("/")[$ - 1];
    }

    private void showScripts()
    {
        auto debugger = session.scripts();
        auto loaded = debugger.loadedPrograms();
        Row[] rows;
        string[ulong] keys;
        foreach (index, program; loaded)
        {
            const ulong id = hashOf(program.resource) | 1;
            keys[id] = program.resource;
            rows ~= Row(id, 0, programName(program.resource) ~ (program.supported() ? "" : "  (no breakpoints)"));
            if (shownProgram.length == 0 && program.supported())
                shownProgram = program.resource;
        }
        if (shownProgram.length == 0 && loaded.length != 0)
            shownProgram = loaded[0].resource;
        programKeys = keys;
        programs.show(rows);
        foreach (id, resource; keys)
            if (resource == shownProgram && !ui.isCollectionItemSelected(programs.control, id))
                cast(void) ui.selectCollectionItem(programs.control, id, true);

        const bool stopped = debugger.stopped();
        const int stoppedLine = stopped && debugger.stop().program.resource == shownProgram ? debugger.stop().line : 0;
        const(DebuggedProgram) program = debugger.findProgram(shownProgram);
        setText("overlay.scripts.reason", loaded.length == 0 ? "No script has loaded yet." :
            (program is null ? "" : (program.supported()
                ? "Check a line to stop there. Lines without a box hold no statement." : program.unsupported)));
        const string content = shownProgram ~ ":" ~ stoppedLine.to!string ~ ":" ~ debugger.changeCount().to!string;
        Row[] lines;
        if (program !is null && content != shownSource)
        {
            foreach (index, text; program.source)
            {
                const int line = cast(int) index + 1;
                uint flags;
                if (program.supported() && program.lines.canFind(line))
                    flags = UiCollectionItemFlag.checkbox |
                        (debugger.hasBreakpoint(program.resource, line) ? UiCollectionItemFlag.checked : 0);
                lines ~= Row(line, 0, (line == stoppedLine ? "> " : "") ~ line.to!string ~ "   " ~
                    text.replace("\t", "    "), flags);
            }
        }
        if (content != shownSource)
            source.show(lines);
        shownSource = content;
        if (stoppedLine != shownLine)
        {
            shownLine = stoppedLine;
            if (stoppedLine != 0)
                revealLine(stoppedLine);
        }

        foreach (control; ["continue", "into", "over"])
            setEnabled("overlay.scripts." ~ control, stopped);
        Row[] values;
        if (stopped)
        {
            auto stop = &debugger.stop();
            ulong next = 10;
            values ~= Row(1, 0, "Stack", UiCollectionItemFlag.branch);
            foreach (frame; stop.stack)
                values ~= Row(next++, 1, frame.functionName ~ ", line " ~ frame.line.to!string);
            values ~= Row(2, 0, "Locals", UiCollectionItemFlag.branch);
            if (stop.locals.length == 0)
                values ~= Row(next++, 2, "(none)");
            foreach (variable; stop.locals)
                values ~= Row(next++, 2, variable.name ~ " = " ~ variable.value);
            values ~= Row(3, 0, "Script variables", UiCollectionItemFlag.branch);
            foreach (variable; stop.script)
                values ~= Row(next++, 3, variable.name ~ " = " ~ variable.value);
        }
        variables.show(values);
    }

    private void showProfile()
    {
        auto capture = session.capture();
        const bool capturing = session.isCapturing();
        setText("overlay.profile.capture", capturing ? "Stop capture" : "Start capture");
        const size_t count = capture is null ? 0 : capture.length;
        setText("overlay.profile.status", capture is null ? "No capture. Nothing is measured until you start one." :
            count.to!string ~ (count == 1 ? " frame" : " frames") ~ (capturing ? ", capturing" : " captured") ~
            (capture.dropped == 0 ? "" : ", oldest dropped"));
        const ptrdiff_t chosen = session.selectedFrame();
        setEnabled("overlay.profile.previous", chosen > 0);
        setEnabled("overlay.profile.next", chosen >= 0 && chosen + 1 < count);
        setEnabled("overlay.profile.export", count != 0);

        bars = null;
        barLimit = 33_333_333;
        markedBar = -1;
        if (chosen < 0)
        {
            frameList.show(null);
            setText("overlay.profile.scale", "");
            ui.repaintOverlay();
            return;
        }
        // The graph holds as many frames as fit, with the chosen one among them.
        enum size_t visibleFrames = 130;
        size_t first = count > visibleFrames ? count - visibleFrames : 0;
        if (chosen < first)
            first = chosen > visibleFrames / 2 ? chosen - visibleFrames / 2 : 0;
        firstBarFrame = capture[first].number;
        foreach (index; first .. min(count, first + visibleFrames))
        {
            bars ~= capture[index].elapsed;
            barLimit = max(barLimit, cast(double) capture[index].elapsed);
        }
        markedBar = chosen - first;
        setText("overlay.profile.scale", "Elapsed time of each frame, 0 to " ~ milliseconds(cast(ulong) barLimit) ~
            ". Lines at 16.67 and 33.33 ms.");
        ui.repaintOverlay();

        const sample = capture[chosen];
        const bool compared = chosen > 0;
        const previous = compared ? capture[chosen - 1] : sample;
        Row[] rows;
        void value(string name, ulong now, ulong before, bool available, string why = "unavailable")
        {
            rows ~= Row(rows.length + 1, 0, name ~ ": " ~ (!available ? why : milliseconds(now) ~
                (compared ? "  (" ~ millisecondChange(before, now) ~ ")" : "")));
        }
        rows ~= Row(1, 0, "Frame " ~ sample.number.to!string ~ (compared ? ", change from frame " ~
            previous.number.to!string : "") ~ (sample.held ? ", held" : ""));
        value("Elapsed", sample.elapsed, previous.elapsed, true);
        static immutable string[5] names = ["CPU simulation", "CPU scripting", "CPU physics", "CPU render submission",
            "CPU development tools"];
        foreach (index, section; reportedSections)
            value(names[index], sample.cpu[section], previous.cpu[section], capture.counters.available(section));
        value("CPU engine thread, all", sample.engineThread, previous.engineThread, capture.counters.cpuClock);
        value("GPU", 0, 0, false, "unavailable. " ~ capture.counters.gpuUnavailable);
        foreach (line; breakdown(sample))
            rows ~= Row(rows.length + 1, 0, line);
        frameList.show(rows);
    }

    // --- Graph ---

    private bool graphBounds(out double x, out double y, out double width, out double height)
    {
        return visible && page == Page.profile && ui.controlBounds(ui.findControl("overlay.profile.graph"), x, y,
            width, height) == UiStatus.success && width > 0;
    }

    private bool insideGraph(double pointerX, double pointerY)
    {
        double x, y, width, height;
        return graphBounds(x, y, width, height) && pointerX >= x && pointerX < x + width && pointerY >= y &&
            pointerY < y + height;
    }

    private void chooseBar(double pointerX)
    {
        double x, y, width, height;
        if (bars.length == 0 || !graphBounds(x, y, width, height))
            return;
        const double at = (pointerX - x) / (width / max(bars.length, 40));
        session.selectFrame(firstBarFrame + cast(ulong) min(max(at, 0.0), bars.length - 1.0));
    }

    private void paintGraph(sulfur_graphics_target* target, double scale)
    {
        double x, y, width, height;
        if (bars.length == 0 || !graphBounds(x, y, width, height))
            return;
        const double step = width / max(bars.length, 40);
        foreach (limit; [16_666_667.0, 33_333_333.0])
            cast(void) sulfur_graphics_fill_rect(target, x, y + height - height * (limit / barLimit), width, 1,
                sulfur_graphics_color(0.45f, 0.5f, 0.6f, 0.7f));
        foreach (index, elapsed; bars)
        {
            const double size = max(1.0, height * (elapsed / barLimit));
            auto color = index == markedBar ? sulfur_graphics_color(1.0f, 0.85f, 0.35f, 1.0f) :
                (elapsed > 20_000_000 ? sulfur_graphics_color(0.95f, 0.45f, 0.35f, 1.0f)
                    : sulfur_graphics_color(0.35f, 0.7f, 0.95f, 1.0f));
            cast(void) sulfur_graphics_fill_rect(target, x + index * step, y + height - size, max(1.0, step - 1), size,
                color);
        }
    }
}

// --- Panel ---

private UiSize sized(UiSizeMode mode, double value = 0)
{
    return UiSize(mode, value);
}

private UiControlDescription control(UiControlKind kind, string identifier, string text = null)
{
    UiControlDescription description;
    description.kind = kind;
    description.identifier = identifier;
    description.text = text;
    return description;
}

private UiControlDescription container(UiControlKind kind, string identifier, UiControlDescription[] children,
    UiSize height = UiSize(UiSizeMode.content))
{
    auto description = control(kind, identifier);
    description.gap = 6;
    description.placement.width = sized(UiSizeMode.fill, 1);
    description.placement.height = height;
    description.children = children;
    return description;
}

private UiControlDescription label(string identifier, string text = null, bool quiet = false)
{
    auto description = control(UiControlKind.label, identifier, text);
    description.placement.width = sized(UiSizeMode.fill, 1);
    description.textWrap = UiTextWrap.word;
    if (quiet)
    {
        UiStyleStateOverride style;
        style.fields = UiStyleField.text | UiStyleField.fontSize;
        style.text = UiColor(0.68f, 0.73f, 0.82f, 1);
        style.fontSize = 12;
        description.hasStyle = true;
        description.style.variant = UiStyleVariant.flat;
        description.style.states = [style];
    }
    return description;
}

private UiControlDescription button(string identifier, string text, bool toggle = false)
{
    auto description = control(UiControlKind.button, identifier, text);
    description.toggle = toggle;
    description.placement.width = sized(UiSizeMode.fill, 1);
    return description;
}

private UiControlDescription list(string identifier, string name, bool tree, UiSize height, double extent = 24)
{
    auto description = control(UiControlKind.collection, identifier);
    description.accessibilityName = name;
    description.placement.width = sized(UiSizeMode.fill, 1);
    description.placement.height = height;
    description.collection.tree = tree;
    description.collection.itemExtent = extent;
    description.collection.spacing = 0;
    description.collection.activation = UiCollectionActivation.singleClick;
    return description;
}

private UiControlDescription describePanel()
{
    const UiSize fill = sized(UiSizeMode.fill, 1);

    auto title = label(null, "Designer overlay");
    auto hide = button("overlay.hide", "Hide (" ~ overlayKeyName ~ ")");
    hide.placement.width = sized(UiSizeMode.content);
    auto header = container(UiControlKind.row, null, [title, hide]);

    auto controls = container(UiControlKind.row, null, [button("overlay.pause", "Pause"),
        button("overlay.step", "Step simulation"), button("overlay.stop", "Stop game")]);
    auto tabs = container(UiControlKind.row, null, [button("overlay.tab.instances", "Instances", true),
        button("overlay.tab.scripts", "Scripts", true), button("overlay.tab.profile", "Profile", true),
        button("overlay.tab.movie", "Movie", true)]);
    tabs.children[0].selected = true;

    auto value = control(UiControlKind.textField, "overlay.edit.value");
    value.accessibilityName = "New value";
    value.placement.width = fill;
    auto apply = button("overlay.edit.apply", "Apply");
    apply.placement.width = sized(UiSizeMode.content);
    auto editor = container(UiControlKind.column, "overlay.edit", [label("overlay.edit.title"),
        container(UiControlKind.row, "overlay.edit.row", [value, apply]), label("overlay.edit.hint", null, true)]);
    editor.visible = false;

    auto filter = control(UiControlKind.textField, "overlay.instances.filter");
    filter.textField.placeholder = "Filter by name or prefab";
    filter.accessibilityName = "Filter instances";
    filter.placement.width = fill;
    auto instances = container(UiControlKind.column, "overlay.instances", [filter,
        list("overlay.instances.list", "Live instances", true, sized(UiSizeMode.fill, 1)),
        label("overlay.instances.more", null, true), label("overlay.instances.title"),
        label("overlay.instances.prefab", null, true),
        label("overlay.instances.clock", null, true),
        list("overlay.instances.components", "Physics and component values", true, sized(UiSizeMode.fill, 1.8), 22),
        editor], fill);

    auto find = control(UiControlKind.textField, "overlay.scripts.find");
    find.textField.placeholder = "Go to a line number or text";
    find.accessibilityName = "Go to line";
    find.placement.width = fill;
    auto scripts = container(UiControlKind.column, "overlay.scripts", [
        list("overlay.scripts.list", "Scripts", false, sized(UiSizeMode.fixed, 100)),
        label("overlay.scripts.reason", null, true), find,
        list("overlay.scripts.source", "Source lines", false, sized(UiSizeMode.fill, 1.4), 22),
        container(UiControlKind.row, null, [button("overlay.scripts.continue", "Continue script"),
            button("overlay.scripts.into", "Step into"), button("overlay.scripts.over", "Step over")]),
        list("overlay.scripts.variables", "Stack and variables", true, sized(UiSizeMode.fill, 1), 22)], fill);
    scripts.visible = false;

    auto graph = container(UiControlKind.pane, "overlay.profile.graph", null, sized(UiSizeMode.fixed, graphHeight));
    graph.hasPaneAppearance = true;
    graph.paneAppearance.background = UiColor(0.03f, 0.04f, 0.06f, 1);
    graph.accessibilityName = "Frame times";
    auto profile = container(UiControlKind.column, "overlay.profile", [
        container(UiControlKind.row, null, [button("overlay.profile.capture", "Start capture"),
            button("overlay.profile.export", "Export capture")]),
        label("overlay.profile.status", null, true), graph, label("overlay.profile.scale", null, true),
        container(UiControlKind.row, null, [button("overlay.profile.previous", "Previous frame"),
            button("overlay.profile.next", "Next frame")]),
        list("overlay.profile.values", "Times of the selected frame", false, fill)], fill);
    profile.visible = false;
    UiControlDescription input(string key, string value)
    {
        auto field = control(UiControlKind.textField, "overlay.movie." ~ key, value);
        field.placement.width = sized(UiSizeMode.fill, 1);
        return field;
    }
    auto movie = container(UiControlKind.column, "overlay.movie", [
        label("overlay.movie.destination", "New WebM file"),
        input("path", "gameplay.webm"),
        label("overlay.movie.resolution", "Width and height in pixels"),
        container(UiControlKind.row, null, [input("width", "1280"), input("height", "720")]),
        label("overlay.movie.rate", "Frames per second and total frames"),
        container(UiControlKind.row, null, [input("fps", "30"), input("count", "120")]),
        button("overlay.movie.audio", "Game audio off"),
        button("overlay.movie.action", "Record movie"),
        label("overlay.movie.status", null, true)], fill);
    movie.visible = false;

    auto panel = container(UiControlKind.column, "overlay", [header, label("overlay.state"), controls, tabs,
        instances, scripts, profile, movie, label("overlay.notice", null, true)], sized(UiSizeMode.percent, 100));
    panel.padding = 12;
    panel.gap = 8;
    panel.placement.width = sized(UiSizeMode.fixed, panelWidth);
    panel.hasPaneAppearance = true;
    panel.paneAppearance.background = UiColor(0.09f, 0.11f, 0.15f, 0.95f);
    panel.paneAppearance.border = UiColor(0.3f, 0.35f, 0.45f, 1);
    // The panel sits at the right edge of the window, whatever its size.
    auto root = container(UiControlKind.row, null, [panel], sized(UiSizeMode.percent, 100));
    root.placement.width = sized(UiSizeMode.percent, 100);
    root.paneHorizontal = UiAlignment.end;
    return root;
}
