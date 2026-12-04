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
}

interface WindowCapability
{
    bool isOpen();
    bool closeRequested();
    void requestClose();
}
