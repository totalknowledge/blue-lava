#version 450

// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bryan Patrick Coleman

// Synthetic geometry shader: shades every fragment with the color parameter, premultiplied.
layout(location = 0) out vec4 output_color;

layout(push_constant) uniform SulfurDraw {
    mat4 transform;
    vec4 tint;
    vec4 viewport;
    vec4 parameters;
    uvec4 metadata;
} draw;

void main()
{
    output_color = vec4(draw.parameters.rgb * draw.parameters.a, draw.parameters.a);
}
