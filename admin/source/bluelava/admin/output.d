// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.admin.output;

import bluelava.admin.protocol : AdminReply, AdminStatus, adminStatusText;
import bluelava.core.types : PropertyValue, PropertyValueKind;
import std.conv : to;

int adminExitCode(const AdminReply reply)
{
    final switch (reply.status)
    {
    case AdminStatus.success:
    case AdminStatus.accepted:
        return 0;
    case AdminStatus.denied:
        return 4;
    case AdminStatus.confirmationRequired:
        return 5;
    case AdminStatus.invalid:
        return 2;
    case AdminStatus.unavailable:
    case AdminStatus.failed:
        return 1;
    }
}

string formatAdminReply(const AdminReply reply, bool json)
{
    if (json)
    {
        return "{\"requestId\":" ~ jsonString(reply.requestId) ~ ",\"status\":" ~
            jsonString(adminStatusText(reply.status)) ~ ",\"diagnostic\":" ~
            jsonString(reply.diagnostic) ~ ",\"result\":" ~ formatProperty(reply.result, true) ~ "}";
    }
    string text = adminStatusText(reply.status);
    if (reply.requestId.length != 0)
    {
        text ~= " (" ~ reply.requestId ~ ")";
    }
    if (reply.diagnostic.length != 0)
    {
        text ~= "\n" ~ reply.diagnostic;
    }
    string body = formatProperty(reply.result, false);
    if (body.length != 0 && body != "{}")
    {
        text ~= "\n" ~ body;
    }
    return text;
}

string formatProperty(const PropertyValue value, bool json)
{
    final switch (value.kind)
    {
    case PropertyValueKind.boolean:
        return value.booleanValue ? "true" : "false";
    case PropertyValueKind.signedInteger:
        return value.signedValue.to!string;
    case PropertyValueKind.unsignedInteger:
        return value.unsignedValue.to!string;
    case PropertyValueKind.floatingPoint:
        return value.floatingValue.to!string;
    case PropertyValueKind.string:
    case PropertyValueKind.enumeration:
        return json ? jsonString(value.stringValue) : value.stringValue;
    case PropertyValueKind.unsupported:
        return json ? "null" : "unavailable";
    case PropertyValueKind.bytes:
        return json ? "{\"bytes\":" ~ value.bytesValue.length.to!string ~ "}" :
            value.bytesValue.length.to!string ~ " bytes";
    case PropertyValueKind.array:
        string text = json ? "[" : "";
        foreach (index, ref item; value.arrayValue)
        {
            if (index != 0)
            {
                text ~= json ? "," : "\n";
            }
            text ~= formatProperty(item, json);
        }
        return json ? text ~ "]" : text;
    case PropertyValueKind.map:
        string text = json ? "{" : "";
        foreach (index, ref entry; value.mapValue)
        {
            if (index != 0)
            {
                text ~= json ? "," : "\n";
            }
            text ~= json ? jsonString(entry.key) ~ ":" ~ formatProperty(entry.value, true) :
                entry.key ~ ": " ~ formatProperty(entry.value, false);
        }
        return json ? text ~ "}" : text;
    }
}

private string jsonString(string value)
{
    string text = "\"";
    foreach (character; value)
    {
        if (character == '\\' || character == '"')
        {
            text ~= '\\';
        }
        else if (character == '\n')
        {
            text ~= "\\n";
            continue;
        }
        else if (character < ' ')
        {
            continue;
        }
        text ~= character;
    }
    return text ~ "\"";
}
