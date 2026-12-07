// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.shader.sulfur_api;

import bluelava.core.entity_model : EntityReference;
import bluelava.core.resource_cache : ResourceHandle;
import bluelava.modules.graphics.api : GraphicsDrawBufferBinding, GraphicsTextureHandle;
import bluelava.modules.scene.api : SceneInstanceHandle, SceneNode;
import bluelava.modules.shader.api;
import bluelava.sulfur.native;

/// Resource cache class holding Sulfur graphics shaders created from geometry and post-processing
/// shader definitions.
enum sulfurGraphicsShaderResourceClass = "bluelava.shader.sulfur_graphics";

/// Cached object of `sulfurGraphicsShaderResourceClass`: a shader definition and the Sulfur shader
/// created from its compiled stages on the graphics module's context.
final class SulfurGraphicsShader
{
    ShaderDefinition definition;
    sulfur_graphics_shader* native;
    sulfur_graphics_texture*[graphicsShaderTextureLimit] textures;
    package const(ubyte)[][] code;
    package GraphicsDrawBufferBinding[] defaultBuffers;
}

/// Counted reference to a cached Sulfur graphics shader.
struct SulfurGraphicsShaderHandle
{
    package ResourceHandle entry;

    this(ref return scope SulfurGraphicsShaderHandle other)
    {
        entry = other.entry;
    }

    bool isValid() const
    {
        return entry.isValid();
    }

    /// Borrowed; valid while this handle is held.
    const(ShaderDefinition)* definition() const
    {
        auto shader = cast(const(SulfurGraphicsShader)) entry.object();
        return shader is null ? null : &shader.definition;
    }

    /// Borrowed; valid while this handle is held. Never destroy it.
    sulfur_graphics_shader* native()
    {
        auto shader = cast(SulfurGraphicsShader) entry.object();
        return shader is null ? null : shader.native;
    }

    void applyDefaultTextures(ref sulfur_graphics_shader_inputs inputs)
    {
        auto shader = cast(SulfurGraphicsShader) entry.object();
        foreach (index, texture; shader.textures)
            inputs.textures[index].texture = texture;
    }

    /// Increases each time the shader is created again after its definition or code was invalidated.
    ulong resourceVersion() const
    {
        return entry.resourceVersion();
    }

    void release()
    {
        entry.release();
    }
}

/// The geometry shader an entity's `ShaderMaterialComponent` gives the occurrences that represent
/// it in one scene instance: `node` and the occurrences beneath it, or every occurrence of the
/// instance when `wholeInstance` is set, limited to mesh section `section` unless it is -1.
struct SceneShaderBinding
{
    EntityReference entity;
    string shader;
    bool wholeInstance;
    SceneNode node;
    int section = -1;
    float[4] parameters = 0;
    GraphicsTextureHandle[graphicsShaderTextureLimit] textures;
}

/// Sulfur-specific access to the shaders of the Sulfur `bluelava.shader` provider, for Sulfur-based
/// consumers that draw geometry or post-process frames with them.
interface SulfurShaderAccess
{
    /// Acquires the Sulfur shader of the geometry or post-processing definition `identifier`,
    /// creating it on first use. Sulfur creates shaders only once a graphics target exists.
    ShaderStatus acquireGraphicsShader(string identifier, out SulfurGraphicsShaderHandle shader,
        out ShaderFailure failure);

    ShaderStatus createBoundGraphicsShader(ref SulfurGraphicsShaderHandle shader,
        const(GraphicsDrawBufferBinding)[] bindings, out sulfur_graphics_shader* bound,
        out ShaderFailure failure);

    /// The shader bindings of entities represented in `instance`, with their current parameters.
    SceneShaderBinding[] sceneShaderBindings(SceneInstanceHandle instance);
}

/// Fills Sulfur's draw inputs with the values of `parameters`, which geometry and post-processing
/// programs receive as the four floats of the `parameters` push-constant vector. Textures are left
/// for the caller to bind.
void applyShaderParameters(const ref ShaderParameterBlock parameters, ref sulfur_graphics_shader_inputs inputs)
{
    const(ubyte)[] bytes = parameters.bytes();
    inputs.parameters[] = 0;
    foreach (index; 0 .. bytes.length / float.sizeof)
        inputs.parameters[index] = (cast(const(float)*) bytes.ptr)[index];
}
