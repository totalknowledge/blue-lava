// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.ui_test;

import bluelava.core.component : ComponentStatus;
import bluelava.core.context;
import bluelava.core.domain;
import bluelava.core.entity;
import bluelava.core.modules;
import bluelava.core.scripting;
import bluelava.core.type_registry;
import bluelava.core.types;
import bluelava.modules.ui.api;
import bluelava.modules.ui.binding;
import bluelava.modules.ui.script;
import bluelava.sulfur.native;
import core.stdc.string : strlen;

@Component("bluelava.test.ui.player")
private struct UiTestPlayer
{
    @Editable
    long score = 0;

    @Editable
    double volume = 0.5;

    @Editable
    bool paused = false;

    @Editable
    string command;
}

private final class UiTestModule : EngineModule {}

/// An in-memory provider standing in for a UI toolkit, so the library-neutral parts are tested
/// without a window or Vulkan device.
private final class FakeUi : UiCapability
{
    static struct Control
    {
        UiControlKind kind;
        string identifier;
        string text;
        double value;
        bool enabled;
        bool visible;
        UiControlHandle parent;
    }

    Control[ulong] controls;
    UiControlListener[] listeners;
    ulong next = 1;
    size_t setTextCalls;

    UiStatus createControl(UiControlHandle parent, const UiControlDescription description,
        out UiControlHandle control, out UiFailure failure)
    {
        UiStatus status = validateUiDescription(description, failure);
        if (status != UiStatus.success)
            return status;
        if (parent.isValid() && ((parent.value in controls) is null || !isContainer(controls[parent.value].kind)))
            return UiStatus.controlNotFound;
        control = UiControlHandle(next++);
        controls[control.value] = Control(description.kind, description.identifier, description.text,
            description.value, description.enabled, description.visible, parent);
        foreach (child; description.children)
        {
            UiControlHandle built;
            createControl(control, child, built, failure);
        }
        return UiStatus.success;
    }

    bool destroyControl(UiControlHandle control)
    {
        return controls.remove(control.value);
    }

    UiControlHandle findControl(string identifier)
    {
        foreach (handle, control; controls)
        {
            if (control.identifier == identifier)
                return UiControlHandle(handle);
        }
        return UiControlHandle.init;
    }

    UiStatus controlKind(UiControlHandle control, out UiControlKind kind)
    {
        if ((control.value in controls) is null)
            return UiStatus.controlNotFound;
        kind = controls[control.value].kind;
        return UiStatus.success;
    }

    UiStatus setText(UiControlHandle control, string text)
    {
        if ((control.value in controls) is null)
            return UiStatus.controlNotFound;
        ++setTextCalls;
        controls[control.value].text = text;
        return UiStatus.success;
    }

    UiStatus setValue(UiControlHandle control, double value)
    {
        if ((control.value in controls) is null)
            return UiStatus.controlNotFound;
        controls[control.value].value = value;
        return UiStatus.success;
    }

    UiStatus value(UiControlHandle control, out double value)
    {
        if ((control.value in controls) is null)
            return UiStatus.controlNotFound;
        value = controls[control.value].value;
        return UiStatus.success;
    }

    UiStatus setEnabled(UiControlHandle control, bool enabled)
    {
        if ((control.value in controls) is null)
            return UiStatus.controlNotFound;
        controls[control.value].enabled = enabled;
        return UiStatus.success;
    }

    UiStatus setVisible(UiControlHandle control, bool visible)
    {
        if ((control.value in controls) is null)
            return UiStatus.controlNotFound;
        controls[control.value].visible = visible;
        return UiStatus.success;
    }

    void addListener(UiControlListener listener)
    {
        listeners ~= listener;
    }

    void removeListener(UiControlListener listener)
    {
        UiControlListener[] kept;
        foreach (existing; listeners)
        {
            if (existing !is listener)
                kept ~= existing;
        }
        listeners = kept;
    }

    /// What the toolkit does when the user changes a control.
    void userChanges(UiControlHandle control, UiControlChangeKind kind, double value)
    {
        if (kind == UiControlChangeKind.valueChanged)
            controls[control.value].value = value;
        foreach (listener; listeners)
            listener.controlChanged(control, kind, value);
    }
}

private struct Fixture
{
    EngineContext context;
    Domain domain;
    Entity entity;
    FakeUi ui;
    UiBindings bindings;
    enum playerType = "bluelava.test.ui.player";
    enum domainIdentifier = "bluelava.test.ui.domain";

    static Fixture create()
    {
        Fixture fixture;
        fixture.context = EngineContext.create(EngineConfig.init);
        ModuleDescriptor descriptor;
        descriptor.identifier = "bluelava.test.ui-module";
        descriptor.displayName = "UI Test Module";
        descriptor.description = "Owns UI test component types";
        descriptor.semanticVersion = ModuleVersion(1, 0, 0);
        descriptor.engineCompatibility = ModuleEngineCompatibility(ModuleVersion(0, 1, 0), ModuleVersion.init);
        descriptor.executionEnvironments = [ModuleExecutionEnvironment.headless];
        descriptor.instanceFactory = () => cast(EngineModule) new UiTestModule();
        assert(fixture.context.modules().registerDescriptor(descriptor) == ModuleRegistrationStatus.success);
        assert(fixture.context.modules().activateModule(descriptor.identifier) == ModuleActivationStatus.success);
        assert(fixture.context.types().register!UiTestPlayer(descriptor.identifier) ==
            TypeRegistrationStatus.success);

        DomainConfig domainConfig;
        domainConfig.identifier = domainIdentifier;
        domainConfig.name = "UI Test Domain";
        domainConfig.description = "UI binding test domain";
        domainConfig.stepMode = DomainStepMode.manual;
        assert(fixture.context.domains().create(domainConfig, fixture.domain) == DomainStatus.success);
        assert(fixture.domain.entities().create(EntityConfig.init, fixture.entity) == EntityStatus.success);
        assert(fixture.domain.components().attachRaw(fixture.entity.id(), playerType) == ComponentStatus.success);

        fixture.ui = new FakeUi();
        fixture.bindings = new UiBindings(fixture.context, fixture.ui);
        return fixture;
    }

    void destroy()
    {
        bindings.destroy();
        context.destroy();
    }

    UiPropertyTarget target(string property)
    {
        return UiPropertyTarget(domainIdentifier, entity.id(), playerType, property);
    }

    UiControlHandle control(UiControlKind kind, string identifier)
    {
        UiControlDescription description;
        description.kind = kind;
        description.identifier = identifier;
        if (kind == UiControlKind.slider)
            description.maximum = 1;
        UiControlHandle handle;
        UiFailure failure;
        assert(ui.createControl(UiControlHandle.init, description, handle, failure) == UiStatus.success,
            failure.describe());
        return handle;
    }

    PropertyValue property(string name)
    {
        PropertyValue value;
        assert(domain.components().getProperty(entity.id(), playerType, name, value) == ComponentStatus.success);
        return value;
    }

    void setProperty(string name, PropertyValue value)
    {
        assert(domain.components().setProperty(entity.id(), playerType, name, value) == ComponentStatus.success);
    }
}

// Descriptions are validated before any toolkit sees them.
unittest
{
    UiControlDescription menu;
    menu.kind = UiControlKind.column;
    menu.identifier = "menu";
    UiControlDescription start;
    start.kind = UiControlKind.button;
    start.identifier = "start";
    start.text = "Start";
    UiControlDescription volume;
    volume.kind = UiControlKind.slider;
    volume.identifier = "volume";
    volume.maximum = 1;
    volume.step = 0.1;
    menu.children = [start, volume];
    UiFailure failure;
    assert(validateUiDescription(menu, failure) == UiStatus.success);

    UiControlDescription duplicate = menu;
    duplicate.children = [start, start];
    assert(validateUiDescription(duplicate, failure) == UiStatus.duplicateIdentifier);
    assert(failure.control == "start");

    UiControlDescription childOfButton = start;
    childOfButton.children = [volume];
    assert(validateUiDescription(childOfButton, failure) == UiStatus.invalidDescription);

    UiControlDescription emptyRange = volume;
    emptyRange.minimum = 1;
    assert(validateUiDescription(emptyRange, failure) == UiStatus.invalidDescription);
    assert(failure.describe() == "ui control 'volume': invalid description: " ~
        "a slider needs minimum < maximum, a non-negative step and a value in range");

    UiControlDescription notANumber = menu;
    notANumber.gap = double.nan;
    assert(validateUiDescription(notANumber, failure) == UiStatus.invalidDescription);

    UiControlDescription halfChecked;
    halfChecked.kind = UiControlKind.checkbox;
    halfChecked.value = 0.5;
    assert(validateUiDescription(halfChecked, failure) == UiStatus.invalidDescription);
}

// Displayed properties reach their controls once per change, as text or as values.
unittest
{
    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();
    UiControlHandle score = fixture.control(UiControlKind.label, "score");
    UiControlHandle volume = fixture.control(UiControlKind.slider, "volume");
    UiControlHandle paused = fixture.control(UiControlKind.checkbox, "paused");

    UiBindingHandle handle;
    assert(fixture.bindings.bind(UiBindingDescription(score, fixture.target("score"),
        UiBindingDirection.display), handle) == UiBindingStatus.success);
    assert(fixture.bindings.bind(UiBindingDescription(volume, fixture.target("volume"),
        UiBindingDirection.display), handle) == UiBindingStatus.success);
    assert(fixture.bindings.bind(UiBindingDescription(paused, fixture.target("paused"),
        UiBindingDirection.display), handle) == UiBindingStatus.success);

    fixture.bindings.synchronize();
    assert(fixture.ui.controls[score.value].text == "0");
    assert(fixture.ui.controls[volume.value].value == 0.5);
    assert(fixture.ui.controls[paused.value].value == 0);

    size_t pushed = fixture.ui.setTextCalls;
    fixture.bindings.synchronize();
    assert(fixture.ui.setTextCalls == pushed);

    PropertyValue scored;
    scored.kind = PropertyValueKind.signedInteger;
    scored.signedValue = 42;
    fixture.setProperty("score", scored);
    PropertyValue pause;
    pause.kind = PropertyValueKind.boolean;
    pause.booleanValue = true;
    fixture.setProperty("paused", pause);
    fixture.bindings.synchronize();
    assert(fixture.ui.controls[score.value].text == "42");
    assert(fixture.ui.controls[paused.value].value == 1);
}

// User changes write bound properties; buttons write their activation value.
unittest
{
    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();
    UiControlHandle volume = fixture.control(UiControlKind.slider, "volume");
    UiControlHandle paused = fixture.control(UiControlKind.checkbox, "paused");
    UiControlHandle start = fixture.control(UiControlKind.button, "start");

    UiBindingHandle handle;
    assert(fixture.bindings.bind(UiBindingDescription(volume, fixture.target("volume"),
        UiBindingDirection.both), handle) == UiBindingStatus.success);
    assert(fixture.bindings.bind(UiBindingDescription(paused, fixture.target("paused"),
        UiBindingDirection.edit), handle) == UiBindingStatus.success);
    PropertyValue command;
    command.kind = PropertyValueKind.string;
    command.stringValue = "start";
    assert(fixture.bindings.bind(UiBindingDescription(start, fixture.target("command"),
        UiBindingDirection.edit, command), handle) == UiBindingStatus.success);

    fixture.ui.userChanges(volume, UiControlChangeKind.valueChanged, 0.8);
    fixture.ui.userChanges(paused, UiControlChangeKind.valueChanged, 1);
    fixture.ui.userChanges(start, UiControlChangeKind.activated, 0);
    assert(fixture.property("volume").floatingValue == 0.8);
    assert(fixture.property("paused").booleanValue);
    assert(fixture.property("command").stringValue == "start");

    // The slider already shows what the user chose, so nothing is pushed back.
    fixture.ui.controls[volume.value].value = -1;
    fixture.bindings.synchronize();
    assert(fixture.ui.controls[volume.value].value == -1);
}

// Bindings refuse what cannot work, and end with their control or domain.
unittest
{
    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();
    UiControlHandle score = fixture.control(UiControlKind.label, "score");
    UiControlHandle start = fixture.control(UiControlKind.button, "start");
    UiControlHandle column = fixture.control(UiControlKind.column, "column");
    UiControlHandle slider = fixture.control(UiControlKind.slider, "slider");

    UiBindingHandle handle;
    assert(fixture.bindings.bind(UiBindingDescription(score, fixture.target("score"),
        UiBindingDirection.edit), handle) == UiBindingStatus.unsupportedDirection);
    assert(fixture.bindings.bind(UiBindingDescription(column, fixture.target("score"),
        UiBindingDirection.display), handle) == UiBindingStatus.unsupportedDirection);
    assert(fixture.bindings.bind(UiBindingDescription(slider, fixture.target("command"),
        UiBindingDirection.display), handle) == UiBindingStatus.unsupportedDirection);
    assert(fixture.bindings.bind(UiBindingDescription(start, fixture.target("score"),
        UiBindingDirection.edit), handle) == UiBindingStatus.invalidActivationValue);
    assert(fixture.bindings.bind(UiBindingDescription(score, fixture.target("missing"),
        UiBindingDirection.display), handle) == UiBindingStatus.propertyNotFound);
    UiPropertyTarget elsewhere = fixture.target("score");
    elsewhere.domainIdentifier = "bluelava.test.ui.missing";
    assert(fixture.bindings.bind(UiBindingDescription(score, elsewhere,
        UiBindingDirection.display), handle) == UiBindingStatus.domainNotFound);
    assert(fixture.bindings.bind(UiBindingDescription(UiControlHandle(999), fixture.target("score"),
        UiBindingDirection.display), handle) == UiBindingStatus.controlNotFound);

    assert(fixture.bindings.bind(UiBindingDescription(score, fixture.target("score"),
        UiBindingDirection.display), handle) == UiBindingStatus.success);
    assert(fixture.bindings.bindingsOf(score) == [handle]);
    fixture.ui.destroyControl(score);
    fixture.bindings.synchronize();
    assert(fixture.bindings.bindingsOf(score).length == 0);
    assert(!fixture.bindings.unbind(handle));
}

private sulfur_embed_value integerValue(long value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_I64;
    result.as.i64 = value;
    return result;
}

private sulfur_embed_value textValue(string value)
{
    sulfur_embed_value result;
    result.kind = SULFUR_EMBED_STRING;
    result.as.string.data = value.ptr;
    result.as.string.size = value.length;
    return result;
}

private struct ScriptCallResult
{
    sulfur_status status;
    sulfur_embed_value value;
    sulfur_embed_diagnostic diagnostic;

    string message() const
    {
        return diagnostic.message[0 .. strlen(diagnostic.message.ptr)].idup;
    }
}

private ScriptCallResult invoke(ScriptFunction[] functions, string name, sulfur_embed_value[] arguments...)
{
    foreach (function_; functions)
    {
        if (function_.name == name)
        {
            ScriptCallResult result;
            result.status = function_.call(null, null, arguments.ptr, arguments.length,
                &result.value, &result.diagnostic, function_.user);
            return result;
        }
    }
    assert(false, "unknown script function " ~ name);
}

// Scripts build an interface and bind it to gameplay state through the ui surface.
unittest
{
    Fixture fixture = Fixture.create();
    scope (exit) fixture.destroy();
    ScriptFunction[] functions = new ScriptUiApi(fixture.context, fixture.ui, fixture.bindings).functions();
    foreach (function_; functions)
        assert(function_.surface == ScriptApiSurface.ui);

    ScriptCallResult menu = invoke(functions, "ui_create", integerValue(0), textValue("column"),
        textValue("menu"), textValue(""));
    assert(menu.status == SULFUR_STATUS_SUCCESS, menu.message);
    ScriptCallResult start = invoke(functions, "ui_create", menu.value, textValue("button"),
        textValue("start"), textValue("Start"));
    assert(start.status == SULFUR_STATUS_SUCCESS, start.message);
    ScriptCallResult score = invoke(functions, "ui_create", menu.value, textValue("label"),
        textValue("score"), textValue(""));
    assert(score.status == SULFUR_STATUS_SUCCESS, score.message);
    assert(invoke(functions, "ui_find", textValue("start")).value.as.i64 == start.value.as.i64);

    ScriptCallResult unknown = invoke(functions, "ui_create", integerValue(0), textValue("dial"),
        textValue(""), textValue(""));
    assert(unknown.status != SULFUR_STATUS_SUCCESS);
    assert(unknown.message == "ui_create: unknown control kind dial");

    sulfur_embed_value domainId = integerValue(cast(long) fixture.domain.id());
    sulfur_embed_value entityId = integerValue(cast(long) fixture.entity.id());
    ScriptCallResult shown = invoke(functions, "ui_bind", score.value, domainId, entityId,
        textValue(Fixture.playerType), textValue("score"), textValue("display"));
    assert(shown.status == SULFUR_STATUS_SUCCESS, shown.message);
    ScriptCallResult pressed = invoke(functions, "ui_bind", start.value, domainId, entityId,
        textValue(Fixture.playerType), textValue("command"), textValue("edit"), textValue("start"));
    assert(pressed.status == SULFUR_STATUS_SUCCESS, pressed.message);

    fixture.bindings.synchronize();
    assert(fixture.ui.controls[score.value.as.i64].text == "0");
    fixture.ui.userChanges(UiControlHandle(start.value.as.i64), UiControlChangeKind.activated, 0);
    assert(fixture.property("command").stringValue == "start");

    ScriptCallResult wrongDirection = invoke(functions, "ui_bind", score.value, domainId, entityId,
        textValue(Fixture.playerType), textValue("score"), textValue("edit"));
    assert(wrongDirection.message == "ui_bind: unsupportedDirection");

    assert(invoke(functions, "ui_unbind", shown.value).value.as.i64 == 1);
    assert(invoke(functions, "ui_destroy", menu.value).value.as.i64 == 1);
    assert(invoke(functions, "ui_destroy", menu.value).value.as.i64 == 0);
    ScriptCallResult gone = invoke(functions, "ui_set_text", menu.value, textValue("x"));
    assert(gone.message == "ui_set_text: ui: control not found");
}
