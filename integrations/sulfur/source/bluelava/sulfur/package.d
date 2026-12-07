// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.sulfur;

public import bluelava.sulfur.native;

interface SulfurSceneAudioAccess
{
    /// Lends a renderer for one scene's voices and listener until releaseSceneRenderer.
    sulfur_status acquireSceneRenderer(string domainIdentifier, out sulfur_audio_renderer* renderer,
        out uint sampleRate);
    void releaseSceneRenderer(sulfur_audio_renderer* renderer);
}
