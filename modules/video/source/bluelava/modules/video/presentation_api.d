// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.video.presentation_api;

import bluelava.modules.graphics.api : GraphicsExtent, GraphicsFrame, GraphicsTextureHandle;
import bluelava.modules.ui.api : UiControlHandle;
import bluelava.modules.video.api : VideoHandle, VideoStatus;

enum videoPresentationCapability = "bluelava.video.presentation";

enum VideoFit { contain, cover, stretch }

struct VideoPlacement
{
    VideoFit fit;
    float horizontalAlignment = 0.5f, verticalAlignment = 0.5f;
    float opacity = 1.0f;
}

interface VideoPresentationCapability
{
    VideoStatus attach(VideoHandle playback);
    VideoStatus detach(VideoHandle playback);
    VideoStatus texture(VideoHandle playback, out GraphicsTextureHandle texture);
    /// Creates a dedicated image label. Detaching the playback destroys the label.
    VideoStatus showInUi(VideoHandle playback, UiControlHandle parent, GraphicsExtent extent,
        out UiControlHandle control);
    VideoStatus draw(VideoHandle playback, GraphicsFrame frame, VideoPlacement placement = VideoPlacement.init);
}
