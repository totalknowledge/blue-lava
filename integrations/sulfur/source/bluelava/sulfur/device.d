// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.sulfur.device;

import bluelava.sulfur.native;

/// Implemented by modules that own an open Sulfur device and lend it, such as the Sulfur graphics
/// provider, whose device `sulfur_graphics_get_device` reports. A borrower reuses the device
/// instead of opening another logical device on the same GPU, and keeps the lender active while it
/// holds the device.
interface SulfurDeviceLender
{
    /// Borrowed: valid while the lending module is active. Never close it. Null when the module
    /// has no device.
    sulfur_device* lentDevice();
}
