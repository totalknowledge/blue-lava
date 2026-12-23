// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.core;

import bluelava.core.module_descriptors : BlueLavaEngineVersion;
import std.conv : to;

public import bluelava.core.context;
public import bluelava.core.modules;
public import bluelava.core.types;
public import bluelava.core.type_registry;
public import bluelava.core.domain;
public import bluelava.core.entity;
public import bluelava.core.component;
public import bluelava.core.system;
public import bluelava.core.domain_manager;
public import bluelava.core.resource;
public import bluelava.core.builtin_resource;
public import bluelava.core.manifest;
public import bluelava.core.configuration;
public import bluelava.core.prefab;
public import bluelava.core.persistence;
public import bluelava.core.session;
public import bluelava.core.authentication;
public import bluelava.core.participant;
public import bluelava.core.membership;
public import bluelava.core.entity_control;
public import bluelava.core.command;
public import bluelava.core.network_identity;
public import bluelava.core.interest;
public import bluelava.core.content_package;
public import bluelava.core.scripting;
public import bluelava.core.serialization;

/// Blue Lava library package version information.
struct BlueLavaCoreVersion
{
    enum major = BlueLavaEngineVersion.major;
    enum minor = BlueLavaEngineVersion.minor;
    enum patch = BlueLavaEngineVersion.patch;

    /// Returns the public core package version.
    static string toString()
    {
        enum text = major.to!string ~ "." ~ minor.to!string ~ "." ~ patch.to!string;
        return text;
    }
}

/// Returns the public core package version.
string coreVersion()
{
    return BlueLavaCoreVersion.toString();
}

unittest
{
    assert(coreVersion() == "0.26.1223");
}
