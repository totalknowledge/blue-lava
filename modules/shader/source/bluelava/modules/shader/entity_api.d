// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

module bluelava.modules.shader.entity_api;

import bluelava.core.entity_model : EntityReference;
import bluelava.core.types : Component, Editable, Property;
import bluelava.modules.graphics.api : GraphicsTextureHandle;
import bluelava.modules.shader.api;

/// Draws the entity's scene representation with the geometry shader `shader` (a shader definition
/// identifier, `provider://definition`): the mesh sections of the node that represents the entity and
/// of the nodes beneath it, or of its whole instance when it holds one. `section` selects one
/// zero-based mesh section; -1 selects every section. The entity holds the program and its own
/// parameter values while it holds the component; changing `shader` loads the other program and
/// starts its parameters from that program's defaults. An empty `shader` holds no program, and the
/// authored materials apply.
@Component("bluelava.shader.material")
struct ShaderMaterialComponent
{
    @Editable
    @Property("shader")
    string shader;

    @Editable
    @Property("section")
    int section = -1;
}

/// Shader programs associated with entities through `ShaderMaterialComponent`, kept by the shader
/// provider, and the entities' parameter values.
interface ShaderEntityAssociation
{
    /// The program resource the entity holds, or null.
    string entityShader(EntityReference entity);

    /// Sets every value of the entity's program parameter named `name`.
    ShaderStatus setParameter(EntityReference entity, string name, const(double)[] values, out ShaderFailure failure);

    /// Reads every value of the entity's program parameter named `name`.
    ShaderStatus parameter(EntityReference entity, string name, out double[] values, out ShaderFailure failure);

    ShaderStatus setTexture(EntityReference entity, string name, GraphicsTextureHandle texture,
        out ShaderFailure failure);

    /// Why the entity's `ShaderMaterialComponent` holds no program. `ShaderStatus.success` when nothing failed.
    ShaderFailure associationFailure(EntityReference entity);
}
