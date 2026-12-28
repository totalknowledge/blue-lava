// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.diagnostics.api;

enum diagnosticsCapability = "bluelava.diagnostics";
enum diagnosticsSurface = "diagnostics";

/// Host, firmware, processor, memory, display, and Vulkan device information for a running game.
interface DiagnosticsCapability
{
    /// JSON object describing the current machine and presentation settings.
    string systemInfo();
    /// Writes `contents` after asking for a destination named `suggestedName`.
    /// Returns the written path, or an empty string when the user cancels.
    string exportReportAs(string suggestedName, string contents);
}
