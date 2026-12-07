// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.scene.api;

enum sceneCapability = "bluelava.scene";

/// Runtime prepare-phase priority at which scene instances are evaluated. Domains run their
/// `prepareRender` systems at priority 0 of the same phase, and higher priorities run first, so
/// instances are evaluated after gameplay has changed them and before the render phase.
enum int sceneEvaluationPriority = -100;

/// Identifies a scene instance of one scene provider. Zero is never valid.
struct SceneInstanceHandle
{
    ulong value;

    bool isValid() const
    {
        return value != 0;
    }
}

/// An authored node of an instance's scene, as the provider's scene library numbers it.
struct SceneNode
{
    uint value;
}

/// A direction along one coordinate axis of a scene.
enum SceneAxis
{
    unspecified,
    positiveX,
    negativeX,
    positiveY,
    negativeY,
    positiveZ,
    negativeZ,
}

/// Which axes of a scene point right, up and to the front. Their combination determines the
/// scene's handedness, so right-handed and left-handed, Y-up and Z-up conventions are all expressible.
struct SceneAxes
{
    SceneAxis right;
    SceneAxis up;
    SceneAxis front;
}

/// A scene coordinate convention: its axes and the length of one unit in meters. Blue Lava imposes
/// no convention: an unspecified convention leaves a scene in its authored coordinates.
struct SceneConvention
{
    SceneAxes axes;
    /// Meters per unit; zero leaves the unit unspecified.
    double unitMeters = 0;

    /// True when every axis is given.
    bool isSpecified() const
    {
        return axes.right != SceneAxis.unspecified && axes.up != SceneAxis.unspecified &&
            axes.front != SceneAxis.unspecified;
    }

    /// True for an unspecified convention, or for three axes along three different coordinate axes
    /// and a finite, non-negative unit.
    bool isValid() const
    {
        if (!(unitMeters >= 0 && unitMeters < double.infinity))
            return false;
        if (axes == SceneAxes.init)
            return true;
        if (!isSpecified() || axes.right < SceneAxis.min || axes.right > SceneAxis.max ||
            axes.up < SceneAxis.min || axes.up > SceneAxis.max ||
            axes.front < SceneAxis.min || axes.front > SceneAxis.max)
            return false;
        int coordinate(SceneAxis axis) { return (cast(int) axis - 1) / 2; }
        return coordinate(axes.right) != coordinate(axes.up) &&
            coordinate(axes.right) != coordinate(axes.front) &&
            coordinate(axes.up) != coordinate(axes.front);
    }
}

enum SceneStatus
{
    success,
    domainNotFound,
    resourceUnavailable,
    invalidScene,
    instanceNotFound,
    invalidNode,
    invalidConvention,
    unsupportedConvention,
    animationNotFound,
    lightNotFound,
    unsupported,
    failed,
}

/// Why a scene operation failed: the status, the scene resource involved and the scene
/// library's own diagnostic.
struct SceneFailure
{
    SceneStatus status;
    string resource;
    string reason;

    string describe() const
    {
        string text = "scene";
        if (resource.length != 0)
            text ~= " '" ~ resource ~ "'";
        text ~= ": " ~ statusText(status);
        if (reason.length != 0)
            text ~= ": " ~ reason;
        return text;
    }

    private static string statusText(SceneStatus status)
    {
        final switch (status)
        {
            case SceneStatus.success: return "success";
            case SceneStatus.domainNotFound: return "domain not found";
            case SceneStatus.resourceUnavailable: return "resource unavailable";
            case SceneStatus.invalidScene: return "invalid scene";
            case SceneStatus.instanceNotFound: return "instance not found";
            case SceneStatus.invalidNode: return "invalid node";
            case SceneStatus.invalidConvention: return "invalid coordinate convention";
            case SceneStatus.unsupportedConvention: return "unsupported coordinate convention";
            case SceneStatus.animationNotFound: return "animation not found";
            case SceneStatus.lightNotFound: return "light not found";
            case SceneStatus.unsupported: return "unsupported";
            case SceneStatus.failed: return "failed";
        }
    }
}

/// Library-neutral scene capability. Scene resources are loaded once per engine context through
/// its resource cache and shared by every instance of them. Each instance belongs to one domain
/// and is evaluated at that domain's simulation time; it is destroyed with its domain, by
/// `destroyInstance`, or when the provider is deactivated. The provider runs no loop of its own.
///
/// Coordinate conventions are chosen per domain and per instance. An instance is presented in its
/// own convention when one is given, otherwise in its domain's, otherwise in the scene's authored
/// coordinates. A provider converts the scene's authored axes and unit to that convention; it refuses
/// the instance with `unsupportedConvention` only when the scene records no axes or unit to convert
/// from, rather than presenting it in another convention.
interface SceneCapability
{
    /// Creates an instance of the scene stored at `sceneResource` in the domain named
    /// `domainIdentifier`, in the domain's convention. The scene may compose documents of several
    /// formats, as its format allows.
    SceneStatus createInstance(string domainIdentifier, string sceneResource,
        out SceneInstanceHandle instance, out SceneFailure failure);

    /// Creates an instance presented in `convention`, or in the domain's convention when
    /// `convention` is unspecified.
    SceneStatus createInstance(string domainIdentifier, string sceneResource, SceneConvention convention,
        out SceneInstanceHandle instance, out SceneFailure failure);

    /// Sets the convention of instances created afterwards in the domain without one of their own.
    /// An unspecified convention restores authored coordinates.
    SceneStatus setDomainConvention(string domainIdentifier, SceneConvention convention,
        out SceneFailure failure);

    SceneStatus setInstanceConvention(SceneInstanceHandle instance, SceneConvention convention,
        out SceneFailure failure);

    /// The convention of the domain, unspecified until one is set.
    SceneConvention domainConvention(string domainIdentifier);

    /// The convention the instance's scene was authored in, as its format records it. Axes the format
    /// does not record are unspecified.
    SceneConvention authoredConvention(SceneInstanceHandle instance);

    /// Composes the scene stored at `sceneResource` into `instance` beneath `parent`, replacing any
    /// scene composed there before. The composed scene is scaled from its own units to the
    /// instance's. It stays loaded until it is replaced or the instance is destroyed.
    SceneStatus attachScene(SceneInstanceHandle instance, SceneNode parent, string sceneResource,
        out SceneFailure failure);

    SceneStatus setDocumentAudioEnabled(SceneInstanceHandle instance, bool enabled, out SceneFailure failure);

    bool destroyInstance(SceneInstanceHandle instance);

    /// The live instances of a domain, in creation order.
    SceneInstanceHandle[] instances(string domainIdentifier);
}
