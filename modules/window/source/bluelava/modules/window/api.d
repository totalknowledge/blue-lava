// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.window.api;

enum windowCapability = "bluelava.window";

struct WindowRequest
{
    string title = "Blue Lava";
    uint width = 1280;
    uint height = 720;
    bool resizable = true;
    /// Resource identifier of the window's title icon, such as `builtin://branding/icon.png`.
    /// Empty means no icon. Providers resolve it through the context's resource system.
    string iconResource;
    /// Report conditions that only matter while developing, such as a platform that cannot show
    /// the icon. Bundled games leave this off.
    bool developmentDiagnostics;
    string applicationId = "com.totalknowledge.BlueLava.Player";
    bool maximized;
    /// Resolve the client size from the active settings when the provider initializes.
    bool useConfiguredSize;
}

struct WindowDisplayInfo
{
    ulong id;
    string name;
    string description;
    uint width;
    uint height;
    uint refreshMillihz;
    uint scale;
}

enum WindowPresentationPreference : uint
{
    vsync = 0,
    lowLatency = 1,
    allowTearing = 2,
}

enum WindowPresentationMode : uint
{
    unconfigured = 0,
    queued = 1,
    latest = 2,
    immediate = 3,
}

struct WindowPresentationInfo
{
    WindowPresentationPreference requested = WindowPresentationPreference.vsync;
    WindowPresentationMode effective = WindowPresentationMode.unconfigured;
    bool changePending;
}

interface WindowCapability
{
    bool isOpen();
    bool closeRequested();
    void requestClose();

    WindowDisplayInfo[] displays();
    bool requestSize(uint width, uint height);
    bool setFullscreen(bool fullscreen);
    bool setFullscreenDisplay(ulong displayId);
    bool setMaximized(bool maximized);
    bool setPresentationPreference(WindowPresentationPreference preference);
    bool presentationInfo(out WindowPresentationInfo info);
    bool windowInfo(out uint width, out uint height, out bool fullscreen,
        out bool maximized, out double displayScale);
}
