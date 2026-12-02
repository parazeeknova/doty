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

float arrivalAt(vec2 uv) {
    return dot(texture(fieldTexture, uv).rg, vec2(65280.0, 255.0)) / 65535.0;
}

float revealAt(float arrival, float front, float feather) {
    return smoothstep(-feather, feather, front - arrival);
}

void main() {
    vec2 uv = (qt_TexCoord0 - 0.5) * crop + 0.5;
    vec3 image = texture(wallpaperTexture, uv).rgb;
    if (outlineMode < 0.5) {
        vec2 cell = (floor(qt_TexCoord0 * grid) + 0.5) / grid;
        float arrival = mix(arrivalAt(qt_TexCoord0), arrivalAt(cell), 0.35);
        float front = 1.05 * smoothstep(0.02, 0.98, progress) - 0.025;
        float cover = revealAt(arrival, front, 0.018);
        float edge = cover * (1.0 - smoothstep(0.0, 0.026, front - arrival))
            * (1.0 - smoothstep(0.90, 0.99, progress));
        fragColor = vec4(mix(image, vec3(0.84, 0.90, 1.0), edge * 0.23) * cover, cover) * qt_Opacity;
        return;
    }
    vec3 field = texture(fieldTexture, uv).rgb;

    float distance = field.r * 255.0 - 128.0;
    float unitsPerPixel = max(length(vec2(dFdx(distance), dFdy(distance))), 0.01);
    float screenDistance = distance / unitsPerPixel;
    float inside = 1.0 - smoothstep(-0.65, 0.65, screenDistance);
    float stroke = 1.0 - smoothstep(0.6, 1.7, abs(screenDistance));
    float draw = smoothstep(0.02, 0.40, progress);
    float ink = 0.86 * stroke * smoothstep(0.0, 1.0 / 255.0, field.g)
        * smoothstep(-0.012, 0.012, draw - field.g)
        * smoothstep(0.0, 0.045, progress) * (1.0 - smoothstep(0.40, 0.63, progress));

    float subjectFront = 1.06 * smoothstep(0.40, 0.68, progress) - 0.03;
    float worldFront = 1.06 * smoothstep(0.60, 0.97, progress) - 0.03;
    float coverage = mix(revealAt(field.b, worldFront, 0.025), revealAt(field.b, subjectFront, 0.025), inside);
    float shade = 0.24 * smoothstep(0.0, 0.22, progress);
    vec4 backdrop = vec4(vec3(0.93, 0.96, 1.0) * ink, ink + shade * (1.0 - ink));

    fragColor = mix(backdrop, vec4(image, 1.0), coverage) * qt_Opacity;
}
