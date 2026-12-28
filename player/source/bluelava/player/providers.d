// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.player.providers;

import bluelava.modules.diagnostics.provider : diagnosticsModuleDescriptor;
import bluelava.modules.cutscene.controller : cutsceneModuleDescriptor;
import bluelava.modules.video.recording_sulfur : sulfurVideoRecordingModuleDescriptor;
import bluelava.modules.video.sulfur_provider : sulfurVideoModuleDescriptor;
import bluelava.modules.video.presentation_sulfur : sulfurVideoPresentationModuleDescriptor;
import bluelava.core.context : EngineContext;
import bluelava.core.module_descriptors : ModuleDescriptor, ModuleRegistrationStatus;
import bluelava.modules.math.sulfur_provider : sulfurMathModuleDescriptor;
import bluelava.modules.audio.sulfur_provider : sulfurAudioModuleDescriptor;
import bluelava.modules.physics.sulfur_provider : sulfurPhysicsModuleDescriptor;
import bluelava.modules.graphics.sulfur_provider : sulfurGraphicsModuleDescriptor;
import bluelava.modules.input.sulfur_provider : sulfurInputModuleDescriptor;
import bluelava.modules.scene.presentation_sulfur_provider : sulfurScenePresentationModuleDescriptor;
import bluelava.modules.scene.sulfur_provider : sulfurSceneModuleDescriptor;
import bluelava.modules.shader.sulfur_provider : sulfurShaderModuleDescriptor;
import bluelava.modules.ui.sulfur_provider : sulfurUiModuleDescriptor;
import bluelava.modules.window.api : WindowRequest;
import bluelava.modules.window.sulfur_provider : sulfurWindowModuleDescriptor;
import bluelava.player.options : PlayerOptions;

version (BlueLavaWebTransport)
    import bluelava.modules.network.webtransport : sulfurWebTransportModuleDescriptor;

ModuleRegistrationStatus registerLinkedProviders(EngineContext context, const PlayerOptions options,
    WindowRequest window)
{
    ModuleDescriptor[] linked = [
        sulfurWindowModuleDescriptor(context, window),
        sulfurGraphicsModuleDescriptor(context),
        sulfurSceneModuleDescriptor(context),
        sulfurScenePresentationModuleDescriptor(context),
        sulfurInputModuleDescriptor(context),
        sulfurUiModuleDescriptor(context),
        sulfurShaderModuleDescriptor(context),
        sulfurMathModuleDescriptor(context),
        sulfurPhysicsModuleDescriptor(context),
        sulfurAudioModuleDescriptor(context),
        sulfurVideoModuleDescriptor(context),
        cutsceneModuleDescriptor(context),
        sulfurVideoPresentationModuleDescriptor(context),
        sulfurVideoRecordingModuleDescriptor(context),
        diagnosticsModuleDescriptor(context),
    ];
    version (BlueLavaWebTransport)
        linked ~= sulfurWebTransportModuleDescriptor(context, options.network);
    foreach (descriptor; linked)
    {
        ModuleRegistrationStatus status = context.modules().registerDescriptor(descriptor);
        if (status != ModuleRegistrationStatus.success)
            return status;
    }
    return ModuleRegistrationStatus.success;
}
