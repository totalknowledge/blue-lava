// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.wardrobe.input_ui_store;

import bluelava.modules.input.api;
import bluelava.modules.ui.api;
import bluelava.wardrobe.manifest_store : decodeStringList, encodeStringList;
import bluelava.wardrobe.native.bson;
import std.algorithm.comparison : clamp;
import std.conv : ConvException, to;

private string bsonStr(const BsonValue doc, string key, string fallback = "")
{
    BsonValue f;
    return (doc.tryGet(key, f) && f.kind == BsonKind.stringValue) ? f.textValue : fallback;
}

private long bsonInt(const BsonValue doc, string key, long fallback = 0)
{
    BsonValue f;
    return (doc.tryGet(key, f) && (f.kind == BsonKind.int64 || f.kind == BsonKind.int32))
        ? f.intValue : fallback;
}

private double bsonFloat(const BsonValue doc, string key, double fallback = 0.0)
{
    BsonValue f;
    if (!doc.tryGet(key, f)) return fallback;
    if (f.kind == BsonKind.floatingPoint) return f.floatValue;
    if (f.kind == BsonKind.int64 || f.kind == BsonKind.int32) return cast(double) f.intValue;
    return fallback;
}

private bool bsonBool(const BsonValue doc, string key, bool fallback = false)
{
    BsonValue f;
    return (doc.tryGet(key, f) && f.kind == BsonKind.boolean) ? f.boolValue : fallback;
}

private T parseEnum(T)(string raw, T fallback)
{
    if (raw.length == 0)
        return fallback;
    try
        return to!T(raw);
    catch (ConvException)
        return fallback;
}

// =============================================================================
// Input Definition & User Preferences BSON Serialization
// =============================================================================

private BsonValue encodeControlMatch(const InputControlMatch m)
{
    BsonValue doc = BsonValue.makeDocument();
    if (m.deviceClass != InputDeviceClassification.unknown)
        doc.set("deviceClass", BsonValue.fromString(to!string(m.deviceClass)));
    if (m.persistentDeviceId.length != 0)
        doc.set("persistentDeviceId", BsonValue.fromString(m.persistentDeviceId));
    if (m.controlKind != InputControlKind.key)
        doc.set("controlKind", BsonValue.fromString(to!string(m.controlKind)));
    if (m.control.length != 0)
        doc.set("control", BsonValue.fromString(m.control));
    if (m.meaning != 0)
        doc.set("meaning", BsonValue.fromInt64(m.meaning));
    if (m.hasNativeCode)
        doc.set("nativeCode", BsonValue.fromInt64(m.nativeCode));
    return doc;
}

private InputControlMatch decodeControlMatch(const BsonValue doc)
{
    InputControlMatch m;
    if (doc.kind != BsonKind.document)
        return m;
    m.deviceClass = parseEnum!InputDeviceClassification(bsonStr(doc, "deviceClass"),
        InputDeviceClassification.unknown);
    m.persistentDeviceId = bsonStr(doc, "persistentDeviceId");
    m.controlKind = parseEnum!InputControlKind(bsonStr(doc, "controlKind"), InputControlKind.key);
    m.control = bsonStr(doc, "control");
    m.meaning = cast(uint) bsonInt(doc, "meaning");
    BsonValue nc;
    if (doc.tryGet("nativeCode", nc))
    {
        m.hasNativeCode = true;
        m.nativeCode = cast(uint) nc.intValue;
    }
    return m;
}

private BsonValue encodeInputBinding(const InputBindingDefinition b)
{
    BsonValue doc = BsonValue.makeDocument([
        BsonEntry("action", BsonValue.fromString(b.action)),
    ]);
    if (b.identifier.length != 0)
        doc.set("identifier", BsonValue.fromString(b.identifier));
    if (b.context.length != 0)
        doc.set("context", BsonValue.fromString(b.context));
    if (b.kind != InputBindingKind.control)
        doc.set("kind", BsonValue.fromString(to!string(b.kind)));
    if (!b.primary.isEmpty())
        doc.set("primary", encodeControlMatch(b.primary));
    if (!b.negative.isEmpty())
        doc.set("negative", encodeControlMatch(b.negative));
    if (!b.up.isEmpty())
        doc.set("up", encodeControlMatch(b.up));
    if (!b.down.isEmpty())
        doc.set("down", encodeControlMatch(b.down));
    if (!b.left.isEmpty())
        doc.set("left", encodeControlMatch(b.left));
    if (!b.right.isEmpty())
        doc.set("right", encodeControlMatch(b.right));
    if (b.chordControls.length != 0)
    {
        BsonValue[] arr;
        foreach (ref c; b.chordControls)
            arr ~= encodeControlMatch(c);
        doc.set("chordControls", BsonValue.fromArray(arr));
    }
    if (b.requiredModifiers != 0)
        doc.set("requiredModifiers", BsonValue.fromInt64(b.requiredModifiers));
    if (b.forbiddenModifiers != 0)
        doc.set("forbiddenModifiers", BsonValue.fromInt64(b.forbiddenModifiers));
    if (b.targetAxis != InputBindingAxis.scalar)
        doc.set("targetAxis", BsonValue.fromString(to!string(b.targetAxis)));
    if (b.interpretation != InputInterpretation.automatic)
        doc.set("interpretation", BsonValue.fromString(to!string(b.interpretation)));
    if (b.deadZone != 0.0)
        doc.set("deadZone", BsonValue.fromDouble(b.deadZone));
    if (b.sensitivity != 1.0)
        doc.set("sensitivity", BsonValue.fromDouble(b.sensitivity));
    if (b.scale != 1.0)
        doc.set("scale", BsonValue.fromDouble(b.scale));
    if (b.invert)
        doc.set("invert", BsonValue.fromBool(true));
    if (b.activationThreshold != 0.5)
        doc.set("activationThreshold", BsonValue.fromDouble(b.activationThreshold));
    if (b.repeatEnabled)
        doc.set("repeatEnabled", BsonValue.fromBool(true));
    if (b.repeatDelaySeconds != 0.0)
        doc.set("repeatDelaySeconds", BsonValue.fromDouble(b.repeatDelaySeconds));
    if (b.repeatIntervalSeconds != 0.0)
        doc.set("repeatIntervalSeconds", BsonValue.fromDouble(b.repeatIntervalSeconds));
    if (!b.normalizeComposite)
        doc.set("normalizeComposite", BsonValue.fromBool(false));
    if (!b.allowRebind)
        doc.set("allowRebind", BsonValue.fromBool(false));
    if (b.sourceOrigin.length != 0)
        doc.set("sourceOrigin", BsonValue.fromString(b.sourceOrigin));
    return doc;
}

private InputBindingDefinition decodeInputBinding(const BsonValue doc)
{
    InputBindingDefinition b;
    if (doc.kind != BsonKind.document)
        return b;
    b.identifier = bsonStr(doc, "identifier");
    b.action = bsonStr(doc, "action");
    b.context = bsonStr(doc, "context");
    b.kind = parseEnum!InputBindingKind(bsonStr(doc, "kind"), InputBindingKind.control);
    BsonValue f;
    if (doc.tryGet("primary", f)) b.primary = decodeControlMatch(f);
    if (doc.tryGet("negative", f)) b.negative = decodeControlMatch(f);
    if (doc.tryGet("up", f)) b.up = decodeControlMatch(f);
    if (doc.tryGet("down", f)) b.down = decodeControlMatch(f);
    if (doc.tryGet("left", f)) b.left = decodeControlMatch(f);
    if (doc.tryGet("right", f)) b.right = decodeControlMatch(f);
    if (doc.tryGet("chordControls", f) && f.kind == BsonKind.array)
    {
        foreach (ref item; f.arrayValues)
            b.chordControls ~= decodeControlMatch(item);
    }
    b.requiredModifiers = cast(uint) bsonInt(doc, "requiredModifiers");
    b.forbiddenModifiers = cast(uint) bsonInt(doc, "forbiddenModifiers");
    b.targetAxis = parseEnum!InputBindingAxis(bsonStr(doc, "targetAxis"), InputBindingAxis.scalar);
    b.interpretation = parseEnum!InputInterpretation(bsonStr(doc, "interpretation"),
        InputInterpretation.automatic);
    b.deadZone = bsonFloat(doc, "deadZone", 0.0);
    b.sensitivity = bsonFloat(doc, "sensitivity", 1.0);
    b.scale = bsonFloat(doc, "scale", 1.0);
    b.invert = bsonBool(doc, "invert", false);
    b.activationThreshold = bsonFloat(doc, "activationThreshold", 0.5);
    b.repeatEnabled = bsonBool(doc, "repeatEnabled", false);
    b.repeatDelaySeconds = bsonFloat(doc, "repeatDelaySeconds", 0.0);
    b.repeatIntervalSeconds = bsonFloat(doc, "repeatIntervalSeconds", 0.0);
    b.normalizeComposite = bsonBool(doc, "normalizeComposite", true);
    b.allowRebind = bsonBool(doc, "allowRebind", true);
    b.sourceOrigin = bsonStr(doc, "sourceOrigin");
    return b;
}

package BsonValue encodeInputDefinitionRecord(string pointer, const InputDefinitionDocument def)
{
    BsonValue doc = BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString(pointer)),
        BsonEntry("identifier", BsonValue.fromString(def.identifier)),
    ]);
    if (def.origin.length != 0)
        doc.set("origin", BsonValue.fromString(def.origin));
    if (def.contexts.length != 0)
    {
        BsonValue[] arr;
        foreach (ref ctx; def.contexts)
        {
            BsonValue item = BsonValue.makeDocument([
                BsonEntry("identifier", BsonValue.fromString(ctx.identifier)),
            ]);
            if (ctx.displayName.length != 0) item.set("displayName", BsonValue.fromString(ctx.displayName));
            if (ctx.description.length != 0) item.set("description", BsonValue.fromString(ctx.description));
            if (ctx.priority != 0) item.set("priority", BsonValue.fromInt32(ctx.priority));
            if (!ctx.consumesMatchedInputs) item.set("consumesMatchedInputs", BsonValue.fromBool(false));
            if (ctx.blocksLowerContexts) item.set("blocksLowerContexts", BsonValue.fromBool(true));
            if (ctx.activeByDefault) item.set("activeByDefault", BsonValue.fromBool(true));
            if (ctx.globalContext) item.set("globalContext", BsonValue.fromBool(true));
            arr ~= item;
        }
        doc.set("contexts", BsonValue.fromArray(arr));
    }
    if (def.actions.length != 0)
    {
        BsonValue[] arr;
        foreach (ref act; def.actions)
        {
            BsonValue item = BsonValue.makeDocument([
                BsonEntry("identifier", BsonValue.fromString(act.identifier)),
            ]);
            if (act.displayName.length != 0) item.set("displayName", BsonValue.fromString(act.displayName));
            if (act.description.length != 0) item.set("description", BsonValue.fromString(act.description));
            if (act.valueKind != InputActionValueKind.digital)
                item.set("valueKind", BsonValue.fromString(to!string(act.valueKind)));
            if (act.contextIdentifier.length != 0)
                item.set("contextIdentifier", BsonValue.fromString(act.contextIdentifier));
            if (act.globalAction) item.set("globalAction", BsonValue.fromBool(true));
            if (act.allowDuringTextInput) item.set("allowDuringTextInput", BsonValue.fromBool(true));
            if (!act.consumeInput) item.set("consumeInput", BsonValue.fromBool(false));
            if (!act.enabled) item.set("enabled", BsonValue.fromBool(false));
            if (act.repeatDelaySeconds != 0.0) item.set("repeatDelaySeconds", BsonValue.fromDouble(act.repeatDelaySeconds));
            if (act.repeatIntervalSeconds != 0.0) item.set("repeatIntervalSeconds", BsonValue.fromDouble(act.repeatIntervalSeconds));
            arr ~= item;
        }
        doc.set("actions", BsonValue.fromArray(arr));
    }
    if (def.bindings.length != 0)
    {
        BsonValue[] arr;
        foreach (ref b; def.bindings)
            arr ~= encodeInputBinding(b);
        doc.set("bindings", BsonValue.fromArray(arr));
    }
    return doc;
}

package bool decodeInputDefinitionRecord(const BsonValue record, out InputDefinitionDocument def,
    out string error)
{
    if (record.kind != BsonKind.document)
    {
        error = "input definition record must be a document";
        return false;
    }
    def.identifier = bsonStr(record, "identifier");
    def.origin = bsonStr(record, "origin");
    BsonValue field;
    if (record.tryGet("contexts", field) && field.kind == BsonKind.array)
    {
        foreach (ref item; field.arrayValues)
        {
            InputContextDefinition ctx;
            ctx.identifier = bsonStr(item, "identifier");
            ctx.displayName = bsonStr(item, "displayName");
            ctx.description = bsonStr(item, "description");
            ctx.priority = cast(int) bsonInt(item, "priority");
            ctx.consumesMatchedInputs = bsonBool(item, "consumesMatchedInputs", true);
            ctx.blocksLowerContexts = bsonBool(item, "blocksLowerContexts", false);
            ctx.activeByDefault = bsonBool(item, "activeByDefault", false);
            ctx.globalContext = bsonBool(item, "globalContext", false);
            def.contexts ~= ctx;
        }
    }
    if (record.tryGet("actions", field) && field.kind == BsonKind.array)
    {
        foreach (ref item; field.arrayValues)
        {
            InputActionDefinition act;
            act.identifier = bsonStr(item, "identifier");
            act.displayName = bsonStr(item, "displayName");
            act.description = bsonStr(item, "description");
            act.valueKind = parseEnum!InputActionValueKind(bsonStr(item, "valueKind"),
                InputActionValueKind.digital);
            act.contextIdentifier = bsonStr(item, "contextIdentifier");
            act.globalAction = bsonBool(item, "globalAction", false);
            act.allowDuringTextInput = bsonBool(item, "allowDuringTextInput", false);
            act.consumeInput = bsonBool(item, "consumeInput", true);
            act.enabled = bsonBool(item, "enabled", true);
            act.repeatDelaySeconds = bsonFloat(item, "repeatDelaySeconds", 0.0);
            act.repeatIntervalSeconds = bsonFloat(item, "repeatIntervalSeconds", 0.0);
            def.actions ~= act;
        }
    }
    if (record.tryGet("bindings", field) && field.kind == BsonKind.array)
    {
        foreach (ref item; field.arrayValues)
            def.bindings ~= decodeInputBinding(item);
    }
    InputFailure failure;
    if (validateInputDefinition(def, failure) != InputStatus.success)
    {
        error = failure.describe();
        return false;
    }
    return true;
}

package BsonValue encodeInputUserPreferencesRecord(string pointer, const InputUserPreferences prefs)
{
    BsonValue[] arr;
    foreach (ref ov; prefs.overrides)
    {
        BsonValue item = BsonValue.makeDocument([
            BsonEntry("bindingIdentifier", BsonValue.fromString(ov.bindingIdentifier)),
        ]);
        if (ov.action.length != 0) item.set("action", BsonValue.fromString(ov.action));
        if (ov.context.length != 0) item.set("context", BsonValue.fromString(ov.context));
        if (ov.removed) item.set("removed", BsonValue.fromBool(true));
        else item.set("binding", encodeInputBinding(ov.binding));
        arr ~= item;
    }
    return BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString(pointer)),
        BsonEntry("gameIdentifier", BsonValue.fromString(prefs.gameIdentifier)),
        BsonEntry("overrides", BsonValue.fromArray(arr)),
    ]);
}

package bool decodeInputUserPreferencesRecord(const BsonValue record, out InputUserPreferences prefs,
    out string error)
{
    if (record.kind != BsonKind.document)
    {
        error = "input user preferences record must be a document";
        return false;
    }
    prefs.gameIdentifier = bsonStr(record, "gameIdentifier");
    BsonValue field;
    if (record.tryGet("overrides", field) && field.kind == BsonKind.array)
    {
        foreach (ref item; field.arrayValues)
        {
            InputBindingOverride ov;
            ov.bindingIdentifier = bsonStr(item, "bindingIdentifier");
            ov.action = bsonStr(item, "action");
            ov.context = bsonStr(item, "context");
            ov.removed = bsonBool(item, "removed", false);
            BsonValue bDoc;
            if (!ov.removed && item.tryGet("binding", bDoc))
                ov.binding = decodeInputBinding(bDoc);
            prefs.overrides ~= ov;
        }
    }
    return true;
}

// =============================================================================
// UI Definition BSON Serialization (singular `ui` drawer: `@ui:<identifier>`)
// =============================================================================

private BsonValue encodeColor(const UiColor c)
{
    return BsonValue.fromArray([
        BsonValue.fromDouble(c.r), BsonValue.fromDouble(c.g),
        BsonValue.fromDouble(c.b), BsonValue.fromDouble(c.a),
    ]);
}

private UiColor decodeColor(const BsonValue v, UiColor fallback = UiColor.init)
{
    if (v.kind != BsonKind.array || v.arrayValues.length != 4)
        return fallback;
    double num(const BsonValue e) { return e.kind == BsonKind.floatingPoint ? e.floatValue : cast(double) e.intValue; }
    return UiColor(cast(float) num(v.arrayValues[0]), cast(float) num(v.arrayValues[1]),
        cast(float) num(v.arrayValues[2]), cast(float) num(v.arrayValues[3]));
}

private BsonValue encodeInsets(const UiInsets ins)
{
    return BsonValue.fromArray([
        BsonValue.fromDouble(ins.left), BsonValue.fromDouble(ins.top),
        BsonValue.fromDouble(ins.right), BsonValue.fromDouble(ins.bottom),
    ]);
}

private UiInsets decodeInsets(const BsonValue v)
{
    if (v.kind != BsonKind.array || v.arrayValues.length != 4)
        return UiInsets.init;
    double num(const BsonValue e) { return e.kind == BsonKind.floatingPoint ? e.floatValue : cast(double) e.intValue; }
    return UiInsets(num(v.arrayValues[0]), num(v.arrayValues[1]),
        num(v.arrayValues[2]), num(v.arrayValues[3]));
}

private BsonValue encodeSize(const UiSize s)
{
    BsonValue doc = BsonValue.makeDocument([
        BsonEntry("mode", BsonValue.fromString(to!string(s.mode))),
    ]);
    if (s.value != 0.0)
        doc.set("value", BsonValue.fromDouble(s.value));
    return doc;
}

private UiSize decodeSize(const BsonValue doc)
{
    UiSize s;
    if (doc.kind != BsonKind.document) return s;
    s.mode = parseEnum!UiSizeMode(bsonStr(doc, "mode"), UiSizeMode.content);
    s.value = bsonFloat(doc, "value", 0.0);
    return s;
}

private BsonValue encodeUiStyle(const UiStyle style)
{
    BsonValue[] states;
    foreach (ref state; style.states)
    {
        BsonValue stateDoc = BsonValue.makeDocument([
            BsonEntry("state", BsonValue.fromString(to!string(state.state))),
            BsonEntry("fields", BsonValue.fromInt64(state.fields)),
            BsonEntry("text", encodeColor(state.text)),
            BsonEntry("fontSize", BsonValue.fromDouble(state.fontSize)),
            BsonEntry("font", BsonValue.fromString(state.font)),
        ]);
        if (state.fields & UiStyleField.background)
            stateDoc.set("background", encodeColor(state.background));
        if (state.fields & UiStyleField.border)
        {
            stateDoc.set("border", encodeColor(state.border));
        }
        if (state.fields & UiStyleField.focus)
        {
            stateDoc.set("focus", encodeColor(state.focus));
        }
        if (state.fields & UiStyleField.padding)
        {
            stateDoc.set("paddingX", BsonValue.fromDouble(state.paddingX));
            stateDoc.set("paddingY", BsonValue.fromDouble(state.paddingY));
        }
        if (state.fields & UiStyleField.textShadow)
            stateDoc.set("textShadow", BsonValue.makeDocument([
                BsonEntry("color", encodeColor(state.textShadowColor)),
                BsonEntry("offsetX", BsonValue.fromDouble(state.textShadowOffsetX)),
                BsonEntry("offsetY", BsonValue.fromDouble(state.textShadowOffsetY)),
                BsonEntry("blur", BsonValue.fromDouble(state.textShadowBlur)),
            ]));
        states ~= stateDoc;
    }
    return BsonValue.makeDocument([
        BsonEntry("variant", BsonValue.fromString(to!string(style.variant))),
        BsonEntry("states", BsonValue.fromArray(states)),
    ]);
}

private UiStyle decodeUiStyle(const BsonValue f)
{
    UiStyle style;
    style.variant = parseEnum!UiStyleVariant(bsonStr(f, "variant"), UiStyleVariant.standard);
    BsonValue states;
    if (f.tryGet("states", states) && states.kind == BsonKind.array)
    {
        foreach (ref item; states.arrayValues)
        {
            UiStyleStateOverride state;
            state.state = parseEnum!UiVisualState(bsonStr(item, "state"), UiVisualState.normal);
            state.fields = cast(uint) bsonInt(item, "fields");
            BsonValue color;
            if (item.tryGet("text", color)) state.text = decodeColor(color);
            state.fontSize = bsonFloat(item, "fontSize", state.fontSize);
            state.font = bsonStr(item, "font");
            if (item.tryGet("background", color)) state.background = decodeColor(color);
            if (item.tryGet("border", color))
            {
                state.border = decodeColor(color);
            }
            if (item.tryGet("focus", color))
            {
                state.focus = decodeColor(color);
            }
            state.paddingX = bsonFloat(item, "paddingX", state.paddingX);
            state.paddingY = bsonFloat(item, "paddingY", state.paddingY);
            BsonValue shadow;
            if (item.tryGet("textShadow", shadow) && shadow.kind == BsonKind.document)
            {
                if (shadow.tryGet("color", color)) state.textShadowColor = decodeColor(color);
                state.textShadowOffsetX = bsonFloat(shadow, "offsetX", 0);
                state.textShadowOffsetY = bsonFloat(shadow, "offsetY", 0);
                state.textShadowBlur = bsonFloat(shadow, "blur", 0);
            }
            style.states ~= state;
        }
    }
    return style;
}

private BsonValue encodeUiControl(const UiControlDescription c)
{
    BsonValue doc = BsonValue.makeDocument([
        BsonEntry("kind", BsonValue.fromString(to!string(c.kind))),
    ]);
    if (c.identifier.length != 0) doc.set("id", BsonValue.fromString(c.identifier));
    if (c.text.length != 0) doc.set("text", BsonValue.fromString(c.text));
    if (c.icon.length != 0) doc.set("icon", BsonValue.fromString(c.icon));
    if (c.iconWidth != 0) doc.set("iconWidth", BsonValue.fromDouble(c.iconWidth));
    if (c.iconHeight != 0) doc.set("iconHeight", BsonValue.fromDouble(c.iconHeight));
    if (c.image.length != 0) doc.set("image", BsonValue.fromString(c.image));
    if (c.motion.enabled)
    {
        doc.set("motion", BsonValue.makeDocument([
            BsonEntry("startX", BsonValue.fromDouble(c.motion.startX)),
            BsonEntry("startY", BsonValue.fromDouble(c.motion.startY)),
            BsonEntry("endX", BsonValue.fromDouble(c.motion.endX)),
            BsonEntry("endY", BsonValue.fromDouble(c.motion.endY)),
            BsonEntry("duration", BsonValue.fromDouble(c.motion.duration)),
            BsonEntry("repeat", BsonValue.fromString(to!string(c.motion.repeat))),
        ]));
    }
    if (c.skin.length != 0) doc.set("skin", BsonValue.fromString(c.skin));
    if (c.skins.length != 0)
    {
        BsonValue[] skins;
        foreach (ref skin; c.skins)
        {
            skins ~= BsonValue.makeDocument([
                BsonEntry("layer", BsonValue.fromString(to!string(skin.layer))),
                BsonEntry("appearance", BsonValue.fromString(to!string(skin.appearance))),
                BsonEntry("selected", BsonValue.fromBool(skin.selected)),
                BsonEntry("resource", BsonValue.fromString(skin.resource)),
                BsonEntry("elementId", BsonValue.fromString(skin.elementId)),
                BsonEntry("sizing", BsonValue.fromString(to!string(skin.sizing))),
                BsonEntry("nineSlice", encodeInsets(skin.nineSlice)),
            ]);
        }
        doc.set("skins", BsonValue.fromArray(skins));
    }
    if (c.hasStyle)
        doc.set("style", encodeUiStyle(c.style));
    if (!c.enabled) doc.set("enabled", BsonValue.fromBool(false));
    if (!c.visible) doc.set("visible", BsonValue.fromBool(false));
    if (c.selected) doc.set("selected", BsonValue.fromBool(true));
    if (c.hasStackingOrder) doc.set("stackingOrder", BsonValue.fromInt64(c.stackingOrder));

    // Placement (only emit non-default fields)
    if (c.placement.width.mode != UiSizeMode.content || c.placement.height.mode != UiSizeMode.content ||
        c.placement.absolute || c.placement.alignHorizontal || c.placement.alignVertical ||
        c.placement.shrink != 0 || c.placement.reserveHidden)
    {
        BsonValue p = BsonValue.makeDocument();
        if (c.placement.width.mode != UiSizeMode.content) p.set("w", encodeSize(c.placement.width));
        if (c.placement.height.mode != UiSizeMode.content) p.set("h", encodeSize(c.placement.height));
        if (c.placement.absolute)
        {
            p.set("abs", BsonValue.fromBool(true));
            p.set("x", BsonValue.fromDouble(c.placement.x));
            p.set("y", BsonValue.fromDouble(c.placement.y));
        }
        if (c.placement.alignHorizontal) p.set("ah", BsonValue.fromString(to!string(c.placement.horizontal)));
        if (c.placement.alignVertical) p.set("av", BsonValue.fromString(to!string(c.placement.vertical)));
        if (c.placement.shrink != 0) p.set("shrink", BsonValue.fromDouble(c.placement.shrink));
        if (c.placement.reserveHidden) p.set("reserveHidden", BsonValue.fromBool(true));
        doc.set("placement", p);
    }

    if (c.gap != 0) doc.set("gap", BsonValue.fromDouble(c.gap));
    if (c.padding != 0) doc.set("padding", BsonValue.fromDouble(c.padding));
    if (c.minWidth != 0) doc.set("minWidth", BsonValue.fromDouble(c.minWidth));
    if (c.minHeight != 0) doc.set("minHeight", BsonValue.fromDouble(c.minHeight));
    if (c.maxWidth != 0) doc.set("maxWidth", BsonValue.fromDouble(c.maxWidth));
    if (c.maxHeight != 0) doc.set("maxHeight", BsonValue.fromDouble(c.maxHeight));
    if (c.paneHorizontal != UiAlignment.start)
    {
        doc.set("paneHorizontal", BsonValue.fromString(to!string(c.paneHorizontal)));
    }
    if (c.paneVertical != UiAlignment.start)
    {
        doc.set("paneVertical", BsonValue.fromString(to!string(c.paneVertical)));
    }
    if (c.minimum != 0) doc.set("min", BsonValue.fromDouble(c.minimum));
    if (c.maximum != 100) doc.set("max", BsonValue.fromDouble(c.maximum));
    if (c.step != 0) doc.set("step", BsonValue.fromDouble(c.step));
    if (c.value != 0) doc.set("val", BsonValue.fromDouble(c.value));
    if (c.connectedButtons) doc.set("connected", BsonValue.fromBool(true));
    if (c.isCard) doc.set("card", BsonValue.fromBool(true));
    if (c.overflow != UiOverflow.clip) doc.set("overflow", BsonValue.fromString(to!string(c.overflow)));
    if (c.toggle) doc.set("toggle", BsonValue.fromBool(true));
    if (c.defaultAction) doc.set("defaultAction", BsonValue.fromBool(true));
    if (c.selectionGroup.length != 0) doc.set("group", BsonValue.fromString(c.selectionGroup));
    if (c.threeState) doc.set("threeState", BsonValue.fromBool(true));
    if (c.accessibilityName.length != 0) doc.set("a11yName", BsonValue.fromString(c.accessibilityName));
    if (c.accessibilityDescription.length != 0) doc.set("a11yDesc", BsonValue.fromString(c.accessibilityDescription));

    if (c.kind == UiControlKind.slider)
    {
        BsonValue sl = BsonValue.makeDocument();
        if (c.sliderOrientation != UiSliderOrientation.horizontal)
            sl.set("orientation", BsonValue.fromString(to!string(c.sliderOrientation)));
        if (c.reversed) sl.set("reversed", BsonValue.fromBool(true));
        if (c.sliderUpdateMode != UiSliderUpdateMode.live)
            sl.set("updateMode", BsonValue.fromString(to!string(c.sliderUpdateMode)));
        if (c.sliderTrackClick != UiSliderTrackClick.jump)
            sl.set("trackClick", BsonValue.fromString(to!string(c.sliderTrackClick)));
        if (c.tickCount != 0) sl.set("ticks", BsonValue.fromInt64(c.tickCount));
        if (c.tickLabels) sl.set("tickLabels", BsonValue.fromBool(true));
        if (c.showValueDisplay) sl.set("showValue", BsonValue.fromBool(true));
        if (c.hasSliderGeometry)
        {
            sl.set("trackThickness", BsonValue.fromDouble(c.sliderGeometry.trackThickness));
            sl.set("handleWidth", BsonValue.fromDouble(c.sliderGeometry.handleWidth));
            sl.set("handleHeight", BsonValue.fromDouble(c.sliderGeometry.handleHeight));
        }
        if (sl.entries.length != 0)
            doc.set("slider", sl);
    }
    if (c.hasIndicatorGeometry)
    {
        doc.set("indicator", BsonValue.makeDocument([
            BsonEntry("width", BsonValue.fromDouble(c.indicatorGeometry.width)),
            BsonEntry("height", BsonValue.fromDouble(c.indicatorGeometry.height)),
            BsonEntry("radius", BsonValue.fromDouble(c.indicatorGeometry.radius)),
            BsonEntry("borderWidth", BsonValue.fromDouble(c.indicatorGeometry.borderWidth)),
            BsonEntry("gap", BsonValue.fromDouble(c.indicatorGeometry.gap)),
            BsonEntry("markWidth", BsonValue.fromDouble(c.indicatorGeometry.markWidth)),
        ]));
    }
    if (c.kind == UiControlKind.textField)
    {
        BsonValue tf = BsonValue.makeDocument();
        if (c.textField.multiline) tf.set("multiline", BsonValue.fromBool(true));
        if (c.textField.readOnly) tf.set("readOnly", BsonValue.fromBool(true));
        if (c.textField.maxCharacters != 0) tf.set("maxChars", BsonValue.fromInt64(cast(long) c.textField.maxCharacters));
        if (c.textField.placeholder.length != 0) tf.set("placeholder", BsonValue.fromString(c.textField.placeholder));
        if (c.textField.wrap != UiTextWrap.word) tf.set("wrap", BsonValue.fromString(to!string(c.textField.wrap)));
        if (c.textField.purpose != UiTextPurpose.general) tf.set("purpose", BsonValue.fromString(to!string(c.textField.purpose)));
        if (c.textField.password) tf.set("password", BsonValue.fromBool(true));
        if (tf.entries.length != 0)
            doc.set("textField", tf);
    }
    if (c.kind == UiControlKind.dropdown)
    {
        BsonValue dd = BsonValue.makeDocument();
        if (c.dropdownKind != UiDropdownKind.select)
            dd.set("kind", BsonValue.fromString(to!string(c.dropdownKind)));
        if (c.allowEmptySelection) dd.set("allowEmpty", BsonValue.fromBool(true));
        if (c.allowCustomValue) dd.set("allowCustom", BsonValue.fromBool(true));
        if (c.asyncItems) dd.set("async", BsonValue.fromBool(true));
        if (c.selectedItemId != 0) dd.set("selected", BsonValue.fromInt64(cast(long) c.selectedItemId));
        if (c.hasDropdownItemStyle) dd.set("itemStyle", encodeUiStyle(c.dropdownItemStyle));
        if (c.dropdownItems.length != 0)
        {
            BsonValue[] items;
            foreach (ref it; c.dropdownItems)
            {
                BsonValue idoc = BsonValue.makeDocument([
                    BsonEntry("id", BsonValue.fromInt64(cast(long) it.id)),
                    BsonEntry("label", BsonValue.fromString(it.label)),
                ]);
                if (it.parentId != 0) idoc.set("parent", BsonValue.fromInt64(cast(long) it.parentId));
                if (it.shortcut.length != 0) idoc.set("shortcut", BsonValue.fromString(it.shortcut));
                if (it.flags != 0) idoc.set("flags", BsonValue.fromInt64(it.flags));
                items ~= idoc;
            }
            dd.set("items", BsonValue.fromArray(items));
        }
        if (dd.entries.length != 0)
            doc.set("dropdown", dd);
    }
    if (c.kind == UiControlKind.modal)
    {
        BsonValue md = BsonValue.makeDocument();
        if (c.modal.variant != UiModalVariant.dialog)
            md.set("variant", BsonValue.fromString(to!string(c.modal.variant)));
        if (c.modal.title.length != 0) md.set("title", BsonValue.fromString(c.modal.title));
        if (c.modal.text.length != 0) md.set("text", BsonValue.fromString(c.modal.text));
        if (!c.modal.blocking) md.set("blocking", BsonValue.fromBool(false));
        if (c.modal.passive) md.set("passive", BsonValue.fromBool(true));
        if (c.modal.dimBackground) md.set("dim", BsonValue.fromBool(true));
        if (c.modal.openInitially) md.set("open", BsonValue.fromBool(true));
        if (c.modal.position != UiModalPosition.centered)
            md.set("pos", BsonValue.fromString(to!string(c.modal.position)));
        if (c.modalAnchorControl.length != 0) md.set("anchor", BsonValue.fromString(c.modalAnchorControl));
        if (c.modalActions.length != 0)
        {
            BsonValue[] acts;
            foreach (ref a; c.modalActions)
            {
                BsonValue ad = BsonValue.makeDocument([
                    BsonEntry("id", BsonValue.fromInt64(cast(long) a.id)),
                    BsonEntry("label", BsonValue.fromString(a.label)),
                ]);
                if (a.defaultAction) ad.set("default", BsonValue.fromBool(true));
                if (a.cancel) ad.set("cancel", BsonValue.fromBool(true));
                if (!a.closes) ad.set("closes", BsonValue.fromBool(false));
                acts ~= ad;
            }
            md.set("actions", BsonValue.fromArray(acts));
        }
        if (md.entries.length != 0)
            doc.set("modal", md);
    }
    if (c.kind == UiControlKind.collection)
    {
        BsonValue col = BsonValue.makeDocument();
        if (c.collection.tree) col.set("tree", BsonValue.fromBool(true));
        if (c.collection.horizontal) col.set("horizontal", BsonValue.fromBool(true));
        if (c.collection.multiple) col.set("multiple", BsonValue.fromBool(true));
        if (!c.collection.allowEmpty) col.set("allowEmpty", BsonValue.fromBool(false));
        if (c.collection.dragReorder) col.set("dragReorder", BsonValue.fromBool(true));
        if (c.collectionItems.length != 0)
        {
            BsonValue[] items;
            foreach (ref it; c.collectionItems)
            {
                BsonValue idoc = BsonValue.makeDocument([
                    BsonEntry("id", BsonValue.fromInt64(cast(long) it.id)),
                    BsonEntry("text", BsonValue.fromString(it.text)),
                ]);
                if (it.parentId != 0) idoc.set("parent", BsonValue.fromInt64(cast(long) it.parentId));
                if (it.flags != 0) idoc.set("flags", BsonValue.fromInt64(it.flags));
                items ~= idoc;
            }
            col.set("items", BsonValue.fromArray(items));
        }
        if (col.entries.length != 0)
            doc.set("collection", col);
    }
    if (c.kind == UiControlKind.progress)
    {
        BsonValue pr = BsonValue.makeDocument();
        if (c.progress.mode != UiProgressMode.determinate)
            pr.set("mode", BsonValue.fromString(to!string(c.progress.mode)));
        if (c.progress.state != UiProgressState.normal)
            pr.set("state", BsonValue.fromString(to!string(c.progress.state)));
        if (c.progress.minimum != 0) pr.set("min", BsonValue.fromDouble(c.progress.minimum));
        if (c.progress.maximum != 100) pr.set("max", BsonValue.fromDouble(c.progress.maximum));
        if (c.progress.value != 0) pr.set("val", BsonValue.fromDouble(c.progress.value));
        if (!c.progress.running) pr.set("running", BsonValue.fromBool(false));
        if (pr.entries.length != 0)
            doc.set("progress", pr);
    }
    if (c.kind == UiControlKind.tabs)
    {
        BsonValue tb = BsonValue.makeDocument();
        if (c.tabs.edge != UiPaneEdge.top)
            tb.set("edge", BsonValue.fromString(to!string(c.tabs.edge)));
        if (c.tabItems.length != 0)
        {
            BsonValue[] items;
            foreach (ref ti; c.tabItems)
                items ~= BsonValue.makeDocument([BsonEntry("label", BsonValue.fromString(ti.label))]);
            tb.set("items", BsonValue.fromArray(items));
        }
        if (tb.entries.length != 0)
            doc.set("tabs", tb);
    }
    if (c.kind == UiControlKind.splitter)
    {
        BsonValue sp = BsonValue.makeDocument();
        if (c.splitterFirst.length != 0) sp.set("first", BsonValue.fromString(c.splitterFirst));
        if (c.splitterSecond.length != 0) sp.set("second", BsonValue.fromString(c.splitterSecond));
        if (c.splitter.collapsible) sp.set("collapsible", BsonValue.fromBool(true));
        if (sp.entries.length != 0)
            doc.set("splitter", sp);
    }
    if (c.kind == UiControlKind.scrollbar)
    {
        BsonValue sb = BsonValue.makeDocument();
        if (!c.scrollbarVertical) sb.set("vertical", BsonValue.fromBool(false));
        if (c.scrollbarTarget.length != 0) sb.set("target", BsonValue.fromString(c.scrollbarTarget));
        if (sb.entries.length != 0)
            doc.set("scrollbar", sb);
    }
    if (c.children.length != 0)
    {
        BsonValue[] arr;
        foreach (ref child; c.children)
            arr ~= encodeUiControl(child);
        doc.set("children", BsonValue.fromArray(arr));
    }
    if (c.modalHeader.length != 0)
    {
        BsonValue[] arr;
        foreach (ref child; c.modalHeader) arr ~= encodeUiControl(child);
        doc.set("header", BsonValue.fromArray(arr));
    }
    if (c.modalBody.length != 0)
    {
        BsonValue[] arr;
        foreach (ref child; c.modalBody) arr ~= encodeUiControl(child);
        doc.set("body", BsonValue.fromArray(arr));
    }
    if (c.modalFooter.length != 0)
    {
        BsonValue[] arr;
        foreach (ref child; c.modalFooter) arr ~= encodeUiControl(child);
        doc.set("footer", BsonValue.fromArray(arr));
    }
    return doc;
}

private UiControlDescription decodeUiControl(const BsonValue doc)
{
    UiControlDescription c;
    if (doc.kind != BsonKind.document) return c;
    c.kind = parseEnum!UiControlKind(bsonStr(doc, "kind"), UiControlKind.column);
    c.identifier = bsonStr(doc, "id");
    c.text = bsonStr(doc, "text");
    c.icon = bsonStr(doc, "icon");
    c.iconWidth = bsonFloat(doc, "iconWidth", 0);
    c.iconHeight = bsonFloat(doc, "iconHeight", 0);
    c.image = bsonStr(doc, "image");
    c.skin = bsonStr(doc, "skin");
    c.enabled = bsonBool(doc, "enabled", true);
    c.visible = bsonBool(doc, "visible", true);
    c.selected = bsonBool(doc, "selected", false);
    c.gap = bsonFloat(doc, "gap", 0);
    c.padding = bsonFloat(doc, "padding", 0);
    c.minWidth = bsonFloat(doc, "minWidth", 0);
    c.minHeight = bsonFloat(doc, "minHeight", 0);
    c.maxWidth = bsonFloat(doc, "maxWidth", 0);
    c.maxHeight = bsonFloat(doc, "maxHeight", 0);
    c.paneHorizontal = parseEnum!UiAlignment(bsonStr(doc, "paneHorizontal"), UiAlignment.start);
    c.paneVertical = parseEnum!UiAlignment(bsonStr(doc, "paneVertical"), UiAlignment.start);
    c.minimum = bsonFloat(doc, "min", 0);
    c.maximum = bsonFloat(doc, "max", 100);
    c.step = bsonFloat(doc, "step", 0);
    c.value = bsonFloat(doc, "val", 0);
    c.connectedButtons = bsonBool(doc, "connected", false);
    c.isCard = bsonBool(doc, "card", false);
    c.overflow = parseEnum!UiOverflow(bsonStr(doc, "overflow"), UiOverflow.clip);
    c.toggle = bsonBool(doc, "toggle", false);
    c.defaultAction = bsonBool(doc, "defaultAction", false);
    c.selectionGroup = bsonStr(doc, "group");
    c.threeState = bsonBool(doc, "threeState", false);
    c.accessibilityName = bsonStr(doc, "a11yName");
    c.accessibilityDescription = bsonStr(doc, "a11yDesc");

    BsonValue f;
    if (doc.tryGet("stackingOrder", f) && (f.kind == BsonKind.int64 || f.kind == BsonKind.int32))
    {
        c.hasStackingOrder = true;
        c.stackingOrder = cast(int) clamp(f.intValue, int.min, int.max);
    }
    if (doc.tryGet("skins", f) && f.kind == BsonKind.array)
    {
        foreach (ref item; f.arrayValues)
        {
            UiSkinDescription skin;
            skin.layer = parseEnum!UiArtworkLayer(bsonStr(item, "layer"), skin.layer);
            skin.appearance = parseEnum!UiArtworkAppearance(bsonStr(item, "appearance"), skin.appearance);
            skin.selected = bsonBool(item, "selected");
            skin.resource = bsonStr(item, "resource");
            skin.elementId = bsonStr(item, "elementId");
            skin.sizing = parseEnum!UiSkinSizing(bsonStr(item, "sizing"), skin.sizing);
            BsonValue insets;
            if (item.tryGet("nineSlice", insets)) skin.nineSlice = decodeInsets(insets);
            c.skins ~= skin;
        }
    }
    if (doc.tryGet("style", f) && f.kind == BsonKind.document)
    {
        c.hasStyle = true;
        c.style = decodeUiStyle(f);
    }
    if (doc.tryGet("motion", f) && f.kind == BsonKind.document)
    {
        c.motion.enabled = true;
        c.motion.startX = bsonFloat(f, "startX", 0);
        c.motion.startY = bsonFloat(f, "startY", 0);
        c.motion.endX = bsonFloat(f, "endX", 0);
        c.motion.endY = bsonFloat(f, "endY", 0);
        c.motion.duration = bsonFloat(f, "duration", 1);
        c.motion.repeat = parseEnum!UiMotionRepeat(bsonStr(f, "repeat"), UiMotionRepeat.once);
    }
    if (doc.tryGet("placement", f) && f.kind == BsonKind.document)
    {
        BsonValue sf;
        if (f.tryGet("w", sf)) c.placement.width = decodeSize(sf);
        if (f.tryGet("h", sf)) c.placement.height = decodeSize(sf);
        c.placement.absolute = bsonBool(f, "abs", false);
        c.placement.x = bsonFloat(f, "x", 0);
        c.placement.y = bsonFloat(f, "y", 0);
        string ah = bsonStr(f, "ah");
        if (ah.length != 0) { c.placement.alignHorizontal = true; c.placement.horizontal = parseEnum!UiAlignment(ah, UiAlignment.start); }
        string av = bsonStr(f, "av");
        if (av.length != 0) { c.placement.alignVertical = true; c.placement.vertical = parseEnum!UiAlignment(av, UiAlignment.start); }
        c.placement.shrink = bsonFloat(f, "shrink", 0);
        c.placement.reserveHidden = bsonBool(f, "reserveHidden", false);
    }
    if (doc.tryGet("slider", f) && f.kind == BsonKind.document)
    {
        c.sliderOrientation = parseEnum!UiSliderOrientation(bsonStr(f, "orientation"), UiSliderOrientation.horizontal);
        c.reversed = bsonBool(f, "reversed", false);
        c.sliderUpdateMode = parseEnum!UiSliderUpdateMode(bsonStr(f, "updateMode"), UiSliderUpdateMode.live);
        c.sliderTrackClick = parseEnum!UiSliderTrackClick(bsonStr(f, "trackClick"), UiSliderTrackClick.jump);
        c.tickCount = cast(uint) bsonInt(f, "ticks");
        c.tickLabels = bsonBool(f, "tickLabels", false);
        c.showValueDisplay = bsonBool(f, "showValue", false);
        BsonValue geometryField;
        if (f.tryGet("trackThickness", geometryField))
        {
            c.hasSliderGeometry = true;
            c.sliderGeometry.trackThickness = bsonFloat(f, "trackThickness", c.sliderGeometry.trackThickness);
            c.sliderGeometry.handleWidth = bsonFloat(f, "handleWidth", c.sliderGeometry.handleWidth);
            c.sliderGeometry.handleHeight = bsonFloat(f, "handleHeight", c.sliderGeometry.handleHeight);
        }
    }
    if (doc.tryGet("indicator", f) && f.kind == BsonKind.document)
    {
        c.hasIndicatorGeometry = true;
        c.indicatorGeometry.width = bsonFloat(f, "width", c.indicatorGeometry.width);
        c.indicatorGeometry.height = bsonFloat(f, "height", c.indicatorGeometry.height);
        c.indicatorGeometry.radius = bsonFloat(f, "radius", c.indicatorGeometry.radius);
        c.indicatorGeometry.borderWidth = bsonFloat(f, "borderWidth", c.indicatorGeometry.borderWidth);
        c.indicatorGeometry.gap = bsonFloat(f, "gap", c.indicatorGeometry.gap);
        c.indicatorGeometry.markWidth = bsonFloat(f, "markWidth", c.indicatorGeometry.markWidth);
    }
    if (doc.tryGet("textField", f) && f.kind == BsonKind.document)
    {
        c.textField.multiline = bsonBool(f, "multiline", false);
        c.textField.readOnly = bsonBool(f, "readOnly", false);
        c.textField.maxCharacters = cast(size_t) bsonInt(f, "maxChars");
        c.textField.placeholder = bsonStr(f, "placeholder");
        c.textField.wrap = parseEnum!UiTextWrap(bsonStr(f, "wrap"), UiTextWrap.word);
        c.textField.purpose = parseEnum!UiTextPurpose(bsonStr(f, "purpose"), UiTextPurpose.general);
        c.textField.password = bsonBool(f, "password", false);
    }
    if (doc.tryGet("dropdown", f) && f.kind == BsonKind.document)
    {
        c.dropdownKind = parseEnum!UiDropdownKind(bsonStr(f, "kind"), UiDropdownKind.select);
        c.allowEmptySelection = bsonBool(f, "allowEmpty", false);
        c.allowCustomValue = bsonBool(f, "allowCustom", false);
        c.asyncItems = bsonBool(f, "async", false);
        c.selectedItemId = cast(ulong) bsonInt(f, "selected");
        BsonValue itemStyle;
        if (f.tryGet("itemStyle", itemStyle) && itemStyle.kind == BsonKind.document)
        {
            c.hasDropdownItemStyle = true;
            c.dropdownItemStyle = decodeUiStyle(itemStyle);
        }
        BsonValue arr;
        if (f.tryGet("items", arr) && arr.kind == BsonKind.array)
        {
            foreach (ref it; arr.arrayValues)
            {
                UiDropdownItem item;
                item.id = cast(ulong) bsonInt(it, "id");
                item.parentId = cast(ulong) bsonInt(it, "parent");
                item.label = bsonStr(it, "label");
                item.shortcut = bsonStr(it, "shortcut");
                item.flags = cast(uint) bsonInt(it, "flags");
                c.dropdownItems ~= item;
            }
        }
    }
    if (doc.tryGet("modal", f) && f.kind == BsonKind.document)
    {
        c.modal.variant = parseEnum!UiModalVariant(bsonStr(f, "variant"), UiModalVariant.dialog);
        c.modal.title = bsonStr(f, "title");
        c.modal.text = bsonStr(f, "text");
        c.modal.blocking = bsonBool(f, "blocking", true);
        c.modal.passive = bsonBool(f, "passive", false);
        c.modal.dimBackground = bsonBool(f, "dim", false);
        c.modal.openInitially = bsonBool(f, "open", false);
        c.modal.position = parseEnum!UiModalPosition(bsonStr(f, "pos"), UiModalPosition.centered);
        c.modalAnchorControl = bsonStr(f, "anchor");
        BsonValue arr;
        if (f.tryGet("actions", arr) && arr.kind == BsonKind.array)
        {
            foreach (ref a; arr.arrayValues)
            {
                UiModalActionDescription act;
                act.id = cast(ulong) bsonInt(a, "id");
                act.label = bsonStr(a, "label");
                act.defaultAction = bsonBool(a, "default", false);
                act.cancel = bsonBool(a, "cancel", false);
                act.closes = bsonBool(a, "closes", true);
                c.modalActions ~= act;
            }
        }
    }
    if (doc.tryGet("collection", f) && f.kind == BsonKind.document)
    {
        c.collection.tree = bsonBool(f, "tree", false);
        c.collection.horizontal = bsonBool(f, "horizontal", false);
        c.collection.multiple = bsonBool(f, "multiple", false);
        c.collection.allowEmpty = bsonBool(f, "allowEmpty", true);
        c.collection.dragReorder = bsonBool(f, "dragReorder", false);
        BsonValue arr;
        if (f.tryGet("items", arr) && arr.kind == BsonKind.array)
        {
            foreach (ref it; arr.arrayValues)
            {
                UiCollectionItem item;
                item.id = cast(ulong) bsonInt(it, "id");
                item.parentId = cast(ulong) bsonInt(it, "parent");
                item.text = bsonStr(it, "text");
                item.flags = cast(uint) bsonInt(it, "flags");
                c.collectionItems ~= item;
            }
        }
    }
    if (doc.tryGet("progress", f) && f.kind == BsonKind.document)
    {
        c.progress.mode = parseEnum!UiProgressMode(bsonStr(f, "mode"), UiProgressMode.determinate);
        c.progress.state = parseEnum!UiProgressState(bsonStr(f, "state"), UiProgressState.normal);
        c.progress.minimum = bsonFloat(f, "min", 0);
        c.progress.maximum = bsonFloat(f, "max", 100);
        c.progress.value = bsonFloat(f, "val", 0);
        c.progress.running = bsonBool(f, "running", true);
    }
    if (doc.tryGet("tabs", f) && f.kind == BsonKind.document)
    {
        c.tabs.edge = parseEnum!UiPaneEdge(bsonStr(f, "edge"), UiPaneEdge.top);
        BsonValue arr;
        if (f.tryGet("items", arr) && arr.kind == BsonKind.array)
        {
            foreach (ref it; arr.arrayValues)
            {
                UiTabItemConfig ti;
                ti.label = bsonStr(it, "label");
                c.tabItems ~= ti;
            }
        }
    }
    if (doc.tryGet("splitter", f) && f.kind == BsonKind.document)
    {
        c.splitterFirst = bsonStr(f, "first");
        c.splitterSecond = bsonStr(f, "second");
        c.splitter.collapsible = bsonBool(f, "collapsible", false);
    }
    if (doc.tryGet("scrollbar", f) && f.kind == BsonKind.document)
    {
        c.scrollbarVertical = bsonBool(f, "vertical", true);
        c.scrollbarTarget = bsonStr(f, "target");
    }
    if (doc.tryGet("children", f) && f.kind == BsonKind.array)
        foreach (ref child; f.arrayValues) c.children ~= decodeUiControl(child);
    if (doc.tryGet("header", f) && f.kind == BsonKind.array)
        foreach (ref child; f.arrayValues) c.modalHeader ~= decodeUiControl(child);
    if (doc.tryGet("body", f) && f.kind == BsonKind.array)
        foreach (ref child; f.arrayValues) c.modalBody ~= decodeUiControl(child);
    if (doc.tryGet("footer", f) && f.kind == BsonKind.array)
        foreach (ref child; f.arrayValues) c.modalFooter ~= decodeUiControl(child);
    return c;
}

package BsonValue encodeUiDefinitionRecord(string pointer, const UiDefinition def)
{
    BsonValue doc = BsonValue.makeDocument([
        BsonEntry("_id", BsonValue.fromString(pointer)),
        BsonEntry("identifier", BsonValue.fromString(def.identifier)),
        BsonEntry("root", encodeUiControl(def.root)),
    ]);
    if (def.displayName.length != 0) doc.set("displayName", BsonValue.fromString(def.displayName));
    if (def.description.length != 0) doc.set("description", BsonValue.fromString(def.description));
    if (def.theme.length != 0) doc.set("theme", BsonValue.fromString(def.theme));
    if (def.domainIdentifier.length != 0) doc.set("domain", BsonValue.fromString(def.domainIdentifier));
    if (def.presentationIdentifier.length != 0) doc.set("presentation", BsonValue.fromString(def.presentationIdentifier));
    if (def.scaling.enabled)
        doc.set("scaling", BsonValue.makeDocument([
            BsonEntry("referenceWidth", BsonValue.fromDouble(def.scaling.referenceWidth)),
            BsonEntry("referenceHeight", BsonValue.fromDouble(def.scaling.referenceHeight)),
            BsonEntry("mode", BsonValue.fromString(to!string(def.scaling.mode))),
        ]));
    if (def.ambientSounds.length != 0)
    {
        BsonValue[] arr;
        foreach (ref ambient; def.ambientSounds)
        {
            arr ~= BsonValue.makeDocument([
                BsonEntry("resource", BsonValue.fromString(ambient.resource)),
                BsonEntry("minIntervalSeconds", BsonValue.fromDouble(ambient.minIntervalSeconds)),
                BsonEntry("maxIntervalSeconds", BsonValue.fromDouble(ambient.maxIntervalSeconds)),
            ]);
        }
        doc.set("ambientSounds", BsonValue.fromArray(arr));
    }
    if (def.scripts.length != 0) doc.set("scripts", encodeStringList(def.scripts));
    if (def.selectionGroups.length != 0)
    {
        BsonValue[] arr;
        foreach (ref g; def.selectionGroups)
        {
            BsonValue gd = BsonValue.makeDocument([
                BsonEntry("id", BsonValue.fromString(g.identifier)),
            ]);
            if (g.policy != UiSelectionPolicy.required)
                gd.set("policy", BsonValue.fromString(to!string(g.policy)));
            if (g.multiple) gd.set("multiple", BsonValue.fromBool(true));
            arr ~= gd;
        }
        doc.set("groups", BsonValue.fromArray(arr));
    }
    if (def.bindings.length != 0)
    {
        BsonValue[] arr;
        foreach (ref b; def.bindings)
        {
            BsonValue bd = BsonValue.makeDocument([
                BsonEntry("control", BsonValue.fromString(b.controlIdentifier)),
            ]);
            if (b.targetKind != UiDefinitionBindingTargetKind.componentProperty)
                bd.set("targetKind", BsonValue.fromString(to!string(b.targetKind)));
            if (b.domainIdentifier.length != 0) bd.set("domain", BsonValue.fromString(b.domainIdentifier));
            if (b.entity != 0) bd.set("entity", BsonValue.fromInt64(cast(long) b.entity));
            if (b.entityName.length != 0) bd.set("entityName", BsonValue.fromString(b.entityName));
            if (b.componentType.length != 0) bd.set("component", BsonValue.fromString(b.componentType));
            if (b.property.length != 0) bd.set("property", BsonValue.fromString(b.property));
            if (b.settingIdentifier.length != 0) bd.set("setting", BsonValue.fromString(b.settingIdentifier));
            if (b.direction != UiDefinitionBindingDirection.both)
                bd.set("direction", BsonValue.fromString(to!string(b.direction)));
            if (b.controlProperty != UiDefinitionBindingProperty.automatic)
                bd.set("controlProp", BsonValue.fromString(to!string(b.controlProperty)));
            if (b.activationValue.kind != UiDefinitionValueKind.none)
            {
                BsonValue av = BsonValue.makeDocument([
                    BsonEntry("kind", BsonValue.fromString(to!string(b.activationValue.kind))),
                ]);
                final switch (b.activationValue.kind)
                {
                case UiDefinitionValueKind.none: break;
                case UiDefinitionValueKind.boolean: av.set("val", BsonValue.fromBool(b.activationValue.booleanValue)); break;
                case UiDefinitionValueKind.signedInteger: av.set("val", BsonValue.fromInt64(b.activationValue.signedValue)); break;
                case UiDefinitionValueKind.unsignedInteger: av.set("val", BsonValue.fromInt64(cast(long) b.activationValue.unsignedValue)); break;
                case UiDefinitionValueKind.floatingPoint: av.set("val", BsonValue.fromDouble(b.activationValue.floatingValue)); break;
                case UiDefinitionValueKind.stringValue:
                case UiDefinitionValueKind.enumeration:
                    av.set("val", BsonValue.fromString(b.activationValue.stringValue));
                    break;
                }
                bd.set("activation", av);
            }
            arr ~= bd;
        }
        doc.set("bindings", BsonValue.fromArray(arr));
    }
    if (def.actions.length != 0)
    {
        BsonValue[] arr;
        foreach (ref a; def.actions)
        {
            BsonValue ad = BsonValue.makeDocument([
                BsonEntry("control", BsonValue.fromString(a.controlIdentifier)),
                BsonEntry("action", BsonValue.fromString(a.actionIdentifier)),
            ]);
            if (a.kind != UiActionKind.gameplay)
            {
                ad.set("kind", BsonValue.fromString(to!string(a.kind)));
            }
            if ((a.kind == UiActionKind.showScreen || a.kind == UiActionKind.pushOverlay ||
                a.kind == UiActionKind.popOverlay) && a.screen.length != 0)
            {
                ad.set("screen", BsonValue.fromString(a.screen));
            }
            if (a.target.length != 0)
            {
                ad.set("target", BsonValue.fromString(a.target));
            }
            if (a.value.length != 0)
            {
                ad.set("value", BsonValue.fromString(a.value));
            }
            if (a.triggerEvent != UiEventKind.activated)
                ad.set("event", BsonValue.fromString(to!string(a.triggerEvent)));
            if (a.scalarValue != 1.0) ad.set("val", BsonValue.fromDouble(a.scalarValue));
            if (a.owner != 0) ad.set("owner", BsonValue.fromInt64(cast(long) a.owner));
            if (a.useControlValue) ad.set("useValue", BsonValue.fromBool(true));
            arr ~= ad;
        }
        doc.set("actions", BsonValue.fromArray(arr));
    }
    if (def.scriptHandlers.length != 0)
    {
        BsonValue[] arr;
        foreach (ref h; def.scriptHandlers)
        {
            BsonValue hd = BsonValue.makeDocument([
                BsonEntry("control", BsonValue.fromString(h.controlIdentifier)),
                BsonEntry("handler", BsonValue.fromString(h.handlerFunction)),
            ]);
            if (h.triggerEvent != UiEventKind.activated)
                hd.set("event", BsonValue.fromString(to!string(h.triggerEvent)));
            if (h.scriptIdentifier.length != 0) hd.set("script", BsonValue.fromString(h.scriptIdentifier));
            arr ~= hd;
        }
        doc.set("handlers", BsonValue.fromArray(arr));
    }
    return doc;
}

package bool decodeUiDefinitionRecord(const BsonValue record, out UiDefinition def, out string error)
{
    if (record.kind != BsonKind.document)
    {
        error = "UI definition record must be a document";
        return false;
    }
    def.identifier = bsonStr(record, "identifier");
    def.displayName = bsonStr(record, "displayName");
    def.description = bsonStr(record, "description");
    def.theme = bsonStr(record, "theme");
    def.domainIdentifier = bsonStr(record, "domain");
    def.presentationIdentifier = bsonStr(record, "presentation");
    BsonValue field;
    if (record.tryGet("scaling", field) && field.kind == BsonKind.document)
    {
        def.scaling.enabled = true;
        def.scaling.referenceWidth = bsonFloat(field, "referenceWidth", 0);
        def.scaling.referenceHeight = bsonFloat(field, "referenceHeight", 0);
        def.scaling.mode = parseEnum!UiScaleMode(bsonStr(field, "mode"), UiScaleMode.fit);
    }
    if (record.tryGet("ambientSounds", field) && field.kind == BsonKind.array)
    {
        foreach (ref item; field.arrayValues)
        {
            UiAmbientSound sound;
            sound.resource = bsonStr(item, "resource");
            sound.minIntervalSeconds = bsonFloat(item, "minIntervalSeconds", 5.0);
            sound.maxIntervalSeconds = bsonFloat(item, "maxIntervalSeconds", 15.0);
            def.ambientSounds ~= sound;
        }
    }
    if (record.tryGet("root", field))
        def.root = decodeUiControl(field);
    if (record.tryGet("scripts", field) && field.kind == BsonKind.array)
        def.scripts = decodeStringList(field);
    if (record.tryGet("groups", field) && field.kind == BsonKind.array)
    {
        foreach (ref gd; field.arrayValues)
        {
            UiSelectionGroupDescription g;
            g.identifier = bsonStr(gd, "id");
            g.policy = parseEnum!UiSelectionPolicy(bsonStr(gd, "policy"), UiSelectionPolicy.required);
            g.multiple = bsonBool(gd, "multiple", false);
            def.selectionGroups ~= g;
        }
    }
    if (record.tryGet("bindings", field) && field.kind == BsonKind.array)
    {
        foreach (ref bd; field.arrayValues)
        {
            UiDefinitionBinding b;
            b.controlIdentifier = bsonStr(bd, "control");
            b.targetKind = parseEnum!UiDefinitionBindingTargetKind(bsonStr(bd, "targetKind"),
                UiDefinitionBindingTargetKind.componentProperty);
            b.domainIdentifier = bsonStr(bd, "domain");
            b.entity = cast(ulong) bsonInt(bd, "entity");
            b.entityName = bsonStr(bd, "entityName");
            b.componentType = bsonStr(bd, "component");
            b.property = bsonStr(bd, "property");
            b.settingIdentifier = bsonStr(bd, "setting");
            b.direction = parseEnum!UiDefinitionBindingDirection(bsonStr(bd, "direction"),
                UiDefinitionBindingDirection.both);
            b.controlProperty = parseEnum!UiDefinitionBindingProperty(bsonStr(bd, "controlProp"),
                UiDefinitionBindingProperty.automatic);
            BsonValue av;
            if (bd.tryGet("activation", av) && av.kind == BsonKind.document)
            {
                b.activationValue.kind = parseEnum!UiDefinitionValueKind(bsonStr(av, "kind"),
                    UiDefinitionValueKind.none);
                final switch (b.activationValue.kind)
                {
                case UiDefinitionValueKind.none: break;
                case UiDefinitionValueKind.boolean: b.activationValue.booleanValue = bsonBool(av, "val"); break;
                case UiDefinitionValueKind.signedInteger: b.activationValue.signedValue = bsonInt(av, "val"); break;
                case UiDefinitionValueKind.unsignedInteger: b.activationValue.unsignedValue = cast(ulong) bsonInt(av, "val"); break;
                case UiDefinitionValueKind.floatingPoint: b.activationValue.floatingValue = bsonFloat(av, "val"); break;
                case UiDefinitionValueKind.stringValue:
                case UiDefinitionValueKind.enumeration:
                    b.activationValue.stringValue = bsonStr(av, "val");
                    break;
                }
            }
            def.bindings ~= b;
        }
    }
    if (record.tryGet("actions", field) && field.kind == BsonKind.array)
    {
        foreach (ref ad; field.arrayValues)
        {
            UiDefinitionAction a;
            a.controlIdentifier = bsonStr(ad, "control");
            a.actionIdentifier = bsonStr(ad, "action");
            a.kind = parseEnum!UiActionKind(bsonStr(ad, "kind"), UiActionKind.gameplay);
            a.screen = bsonStr(ad, "screen");
            a.target = bsonStr(ad, "target");
            a.value = bsonStr(ad, "value");
            a.triggerEvent = parseEnum!UiEventKind(bsonStr(ad, "event"), UiEventKind.activated);
            a.scalarValue = bsonFloat(ad, "val", 1.0);
            a.owner = cast(ulong) bsonInt(ad, "owner");
            a.useControlValue = bsonBool(ad, "useValue", false);
            def.actions ~= a;
        }
    }
    if (record.tryGet("handlers", field) && field.kind == BsonKind.array)
    {
        foreach (ref hd; field.arrayValues)
        {
            UiDefinitionHandler h;
            h.controlIdentifier = bsonStr(hd, "control");
            h.handlerFunction = bsonStr(hd, "handler");
            h.triggerEvent = parseEnum!UiEventKind(bsonStr(hd, "event"), UiEventKind.activated);
            h.scriptIdentifier = bsonStr(hd, "script");
            def.scriptHandlers ~= h;
        }
    }
    UiFailure failure;
    if (validateUiDefinition(def, failure) != UiStatus.success)
    {
        error = failure.describe();
        return false;
    }
    return true;
}
