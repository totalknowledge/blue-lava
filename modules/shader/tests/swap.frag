#version 450

// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

// Synthetic post-processing shader: exchanges the red and blue channels of the processed frame by
// the `amount` parameter. A channel swap needs no knowledge of the target encoding.
layout(set = 0, binding = 0) uniform sampler2D frame;
layout(location = 0) out vec4 output_color;

layout(push_constant) uniform SulfurDraw {
    mat4 transform;
    vec4 tint;
    vec4 viewport;
    vec4 parameters;
    uvec4 metadata;
} draw;

#ifdef BOUND_BUFFER
layout(set = 1, binding = 0, std140) uniform Blend {
    vec4 amount;
} blend;
#endif

void main()
{
    vec2 uv = (gl_FragCoord.xy - draw.viewport.xy) / draw.viewport.zw;
    vec4 source = texture(frame, uv);
    output_color = mix(source, source.bgra, draw.parameters.x);
#ifdef BOUND_BUFFER
    output_color = mix(source, source.bgra, blend.amount.x);
#endif
}
