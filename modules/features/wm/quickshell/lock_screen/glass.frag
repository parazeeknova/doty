#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform Glass {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 sampleRect;
    vec2 maskPixel;
    vec2 scenePixel;
    vec4 tint;
};

layout(binding = 1) uniform sampler2D silhouette;
layout(binding = 2) uniform sampler2D backdrop;

float maskAt(vec2 uv) {
    vec2 inBounds = step(vec2(0.0), uv) * step(uv, vec2(1.0));
    return texture(silhouette, uv).a * inBounds.x * inBounds.y;
}

vec3 frosted(vec2 uv) {
    vec2 spread = scenePixel * 4.0;
    return texture(backdrop, uv).rgb * 0.40
        + (texture(backdrop, uv + vec2(spread.x, 0.0)).rgb
        + texture(backdrop, uv - vec2(spread.x, 0.0)).rgb
        + texture(backdrop, uv + vec2(0.0, spread.y)).rgb
        + texture(backdrop, uv - vec2(0.0, spread.y)).rgb) * 0.15;
}

void main() {
    vec2 uv = qt_TexCoord0;
    float coverage = maskAt(uv);
    if (coverage < 0.002) {
        fragColor = vec4(0.0);
        return;
    }

    float rim = 0.0;
    vec2 normal = vec2(0.0);
    for (int ring = 1; ring <= 3; ++ring) {
        vec2 px = maskPixel * float(ring * 2);
        vec2 axisX = vec2(px.x, 0.0);
        vec2 axisY = vec2(0.0, px.y);
        float left = maskAt(uv - axisX);
        float right = maskAt(uv + axisX);
        float top = maskAt(uv - axisY);
        float bottom = maskAt(uv + axisY);
        normal += vec2(left - right, top - bottom) / 3.0;
        rim += (1.0 - min(min(left, right), min(top, bottom))) / 3.0;
    }

    vec2 sceneUv = sampleRect.xy + uv * sampleRect.zw;
    vec3 refraction = frosted(sceneUv - normal * 17.0 * scenePixel);
    float keyLight = dot(normal, normalize(vec2(-0.6, -1.0)));
    float highlight = max(keyLight, 0.0);
    float shade = max(-keyLight, 0.0);
    vec3 ice = mix(tint.rgb, vec3(0.94, 0.97, 1.0), 0.72);
    vec3 glass = mix(refraction * (1.15 - 0.28 * shade), ice, 0.17 + (1.0 - uv.y) * 0.14);
    glass = mix(glass, ice, min(0.94, rim * 0.24 + highlight * 0.67));
    fragColor = vec4(glass * coverage, coverage) * qt_Opacity;
}
