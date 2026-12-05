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
}

interface WindowCapability
{
    bool isOpen();
    bool closeRequested();
    void requestClose();
}
