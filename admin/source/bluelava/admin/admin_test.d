// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.admin.admin_test;

import bluelava.admin.commands : AdminInvocation, adminCommandOperation, parseAdminArguments,
    readCredentialFile;
import bluelava.admin.output : formatAdminReply, formatProperty;
import bluelava.admin.protocol;
import bluelava.core.authentication : ParticipantCredential;
import bluelava.core.persistence_model : propBool, propMap, propString;
import bluelava.core.types : PropertyMapEntry, PropertyValue, PropertyValueKind;
import std.algorithm.searching : canFind;
import std.file : getAttributes, mkdirRecurse, rmdirRecurse, setAttributes, tempDir, write;
import std.path : buildPath;
import std.uuid : randomUUID;

unittest
{
    assert(adminPermissionAllows(["admin.*"], adminShutdownPermission));
    assert(!adminPermissionAllows(["admin.status"], adminParticipantManagePermission));
    assert(adminOperationRequiresConfirmation("shutdown"));
    assert(!adminOperationRequiresConfirmation("status"));
    assert(adminSettingIsConfidential("deployment.tokenDigest", false));
    assert(!adminSettingIsConfidential("window.width", false));
    PropertyValue hello = adminHello(ParticipantCredential("token", "ada", [1, 2]), "Ada").payload;
    assert(adminCompatibilityFailure(hello) is null);
}

unittest
{
    AdminInvocation invocation;
    string error;
    assert(!parseAdminArguments(["--insecure", "status"], invocation, error));
    assert(parseAdminArguments([
        "--connect", "127.0.0.1:4433/admin", "--principal", "ada",
        "--credential-file", "token", "--ca-file", "ca.pem", "--json", "status",
    ], invocation, error), error);
    assert(invocation.host == "127.0.0.1" && invocation.port == 4433 && invocation.route == "/admin");
    assert(invocation.json && invocation.command == "status");
    string operation;
    PropertyValue parameters;
    assert(adminCommandOperation(invocation, operation, parameters, error), error);
    assert(operation == "status");

    assert(parseAdminArguments([
        "--connect", "127.0.0.1:4433", "--principal", "ada", "shutdown",
    ], invocation, error), error);
    assert(!adminCommandOperation(invocation, operation, parameters, error));
    assert(canFind(error, "needs --confirm"));
    invocation = AdminInvocation.init;
    assert(parseAdminArguments([
        "--connect", "127.0.0.1:4433", "--principal", "ada", "--confirm", "shutdown",
    ], invocation, error), error);
    assert(adminCommandOperation(invocation, operation, parameters, error), error);
    assert(operation == "shutdown" && adminParameterBool(parameters, "confirm"));

    invocation = AdminInvocation.init;
    assert(parseAdminArguments(["participant", "disconnect", "4", "leaving"], invocation, error), error);
    invocation.confirm = true;
    assert(adminCommandOperation(invocation, operation, parameters, error), error);
    assert(operation == "participant.disconnect");
    assert(adminParameterUint(parameters, "id", 0) == 4);
    assert(adminParameterString(parameters, "reason") == "leaving");
}

unittest
{
    string directory = buildPath(tempDir(), "bluelava-admin-" ~ randomUUID().toString());
    mkdirRecurse(directory);
    scope (exit) rmdirRecurse(directory);
    string path = buildPath(directory, "token");
    write(path, "secret\n");
    setAttributes(path, 384);
    immutable(ubyte)[] secret;
    string error;
    assert(readCredentialFile(path, secret, error), error);
    assert(cast(string) secret == "secret");
    setAttributes(path, 420);
    assert(!readCredentialFile(path, secret, error));
    assert((getAttributes(path) & 63) != 0);
}

unittest
{
    AdminReply reply;
    reply.status = AdminStatus.success;
    reply.result = propMap([
        PropertyMapEntry("token", propString("redacted")),
        PropertyMapEntry("open", propBool(true)),
    ]);
    string json = formatAdminReply(reply, true);
    assert(json.canFind("\"status\":\"success\""));
    PropertyValue missing;
    missing.kind = PropertyValueKind.unsupported;
    assert(formatProperty(missing, true) == "null");
}
