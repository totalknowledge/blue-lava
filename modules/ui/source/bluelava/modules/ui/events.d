// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.ui.events;

import bluelava.modules.ui.api;
import bluelava.sulfur.native;

/// Fixed-size Sulfur event payload emitted for all typed Blue Lava UI events.
struct UiEventPayload
{
    ulong contextIdentifier;
    UiEventKind kind;
    ulong control;
    ulong interfaceHandle;
    char[128] controlIdentifierBuffer = 0;
    size_t controlIdentifierLength;
    UiActivationSource source;
    ulong timestampNanoseconds;

    double value = 0.0;
    double previousValue = 0.0;
    long integerValue;
    long previousIntegerValue;
    bool flag;
    bool previousFlag;
    char[256] textBuffer = 0;
    size_t textLength;
    char[128] queryBuffer = 0;
    size_t queryLength;
    size_t selectionAnchor;
    size_t selectionCaret;

    ulong groupId;
    ulong itemId;
    ulong previousItemId;
    ulong parentItemId;
    ulong actionId;
    ulong requestId;
    bool customValue;
    UiModalCloseReason closeReason;

    ulong paneId;
    ulong previousPaneId;
    ulong firstPaneId;
    ulong secondPaneId;
    double scrollX = 0.0;
    double scrollY = 0.0;
    size_t position;

    string controlIdentifier() const
    {
        const len = controlIdentifierLength <= controlIdentifierBuffer.length
            ? controlIdentifierLength : controlIdentifierBuffer.length;
        return cast(string) controlIdentifierBuffer[0 .. len].idup;
    }

    string text() const
    {
        const len = textLength <= textBuffer.length ? textLength : textBuffer.length;
        return cast(string) textBuffer[0 .. len].idup;
    }

    string query() const
    {
        const len = queryLength <= queryBuffer.length ? queryLength : queryBuffer.length;
        return cast(string) queryBuffer[0 .. len].idup;
    }

    static UiEventPayload fromEvent(ulong contextId, const UiEvent ev)
    {
        UiEventPayload p;
        p.contextIdentifier = contextId;
        p.kind = ev.kind;
        p.control = ev.control.value;
        p.interfaceHandle = ev.interfaceHandle.value;
        p.controlIdentifierLength = ev.controlIdentifier.length < p.controlIdentifierBuffer.length
            ? ev.controlIdentifier.length : p.controlIdentifierBuffer.length;
        if (p.controlIdentifierLength != 0)
            p.controlIdentifierBuffer[0 .. p.controlIdentifierLength] =
                ev.controlIdentifier[0 .. p.controlIdentifierLength];
        p.source = ev.source;
        p.timestampNanoseconds = ev.timestampNanoseconds;
        p.value = ev.value;
        p.previousValue = ev.previousValue;
        p.integerValue = ev.integerValue;
        p.previousIntegerValue = ev.previousIntegerValue;
        p.flag = ev.flag;
        p.previousFlag = ev.previousFlag;
        p.textLength = ev.text.length < p.textBuffer.length ? ev.text.length : p.textBuffer.length;
        if (p.textLength != 0)
            p.textBuffer[0 .. p.textLength] = ev.text[0 .. p.textLength];
        p.queryLength = ev.query.length < p.queryBuffer.length ? ev.query.length : p.queryBuffer.length;
        if (p.queryLength != 0)
            p.queryBuffer[0 .. p.queryLength] = ev.query[0 .. p.queryLength];
        p.selectionAnchor = ev.selectionAnchor;
        p.selectionCaret = ev.selectionCaret;
        p.groupId = ev.groupId;
        p.itemId = ev.itemId;
        p.previousItemId = ev.previousItemId;
        p.parentItemId = ev.parentItemId;
        p.actionId = ev.actionId;
        p.requestId = ev.requestId;
        p.customValue = ev.customValue;
        p.closeReason = ev.closeReason;
        p.paneId = ev.paneId;
        p.previousPaneId = ev.previousPaneId;
        p.firstPaneId = ev.firstPaneId;
        p.secondPaneId = ev.secondPaneId;
        p.scrollX = ev.scrollX;
        p.scrollY = ev.scrollY;
        p.position = ev.position;
        return p;
    }
}

__gshared sulfur_event_type uiEventType = sulfur_event_type(UiEventPayload.sizeof, null, null, null, null);
