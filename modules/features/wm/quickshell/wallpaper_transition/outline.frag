// The outline, inward fill, and outward reveal are inspired by Pocket Dots.
#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform Params {
    mat4 qt_Matrix;
    float qt_Opacity;
    float progress;
    vec2 crop;
    float outlineMode;
    vec2 grid;
};

layout(binding = 1) uniform sampler2D wallpaperTexture;
layout(binding = 2) uniform sampler2D fieldTexture;

void main() {
    vec2 uv = (qt_TexCoord0 - 0.5) * crop + 0.5;
    vec3 image = texture(wallpaperTexture, uv).rgb;
    if (outlineMode < 0.5) {
        vec2 cell = (floor(qt_TexCoord0 * grid) + 0.5) / grid;
        vec2 encoded = texture(fieldTexture, cell).rg;
        float arrival = dot(encoded, vec2(65280.0, 255.0)) / 65535.0;
        float front = 1.04 * smoothstep(0.02, 0.98, progress) - 0.02;
        float cover = smoothstep(-0.018, 0.0, front - arrival);
        float edge = cover * (1.0 - smoothstep(0.0, 0.035, front - arrival))
            * (1.0 - smoothstep(0.90, 0.99, progress));
        fragColor = vec4(mix(image, vec3(0.84, 0.90, 1.0), edge * 0.55) * cover, cover) * qt_Opacity;
        return;
    }
    vec3 field = texture(fieldTexture, uv).rgb;

    float draw = smoothstep(0.02, 0.44, progress);
    float ink = 0.86 * field.r * smoothstep(-0.025, 0.025, draw - field.g)
        * smoothstep(0.0, 0.045, progress) * (1.0 - smoothstep(0.47, 0.69, progress));

    float reveal = 1.04 * smoothstep(0.43, 0.97, progress) - 0.02;
    float coverage = smoothstep(-0.019, 0.019, reveal - field.b);
    float shade = 0.24 * smoothstep(0.0, 0.22, progress);
    vec4 backdrop = vec4(vec3(0.93, 0.96, 1.0) * ink, ink + shade * (1.0 - ink));

    fragColor = mix(backdrop, vec4(image, 1.0), coverage) * qt_Opacity;
}
