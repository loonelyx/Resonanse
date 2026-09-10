// Resonanse - full-resolution finishing pass over the reduced-resolution
// wave field rendered by background.frag.
//
// The wave field is a slow, blurred gradient: rendering it at 1/3 of the
// screen resolution and upsampling it bilinearly is visually identical, but
// film grain is a per-screen-pixel hash and would turn into soft 3x3 blobs if
// it were upscaled with the field. So grain, the vignette and the contrast
// curve — the exact same code and order as the inline path in
// background.frag — run here once per screen pixel. About 35 operations per
// pixel against ~2000 for the field itself.
#include <flutter/runtime_effect.glsl>

// Texel addressing at screen resolution needs more than fp16: a mediump uv
// step of 1/2400 is already below half-float precision near 1.0.
precision highp float;

uniform vec2 uSize;
uniform float uTime;
uniform float uQuality;
uniform sampler2D uBase;

out vec4 fragColor;

// Same hash as background.frag so the grain pattern is unchanged.
float hash(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

void main() {
    vec2 fragCoord = FlutterFragCoord().xy;
    vec2 uv = fragCoord / uSize;
    vec2 centeredUv = (fragCoord - 0.5 * uSize) / uSize.y;
    float t = uTime * 0.15;

    // Bilinear upsample of the wave field (sampler filter set from Dart).
    vec3 col = texture(uBase, uv).rgb;

    // Тонкий film grain
    float grain = uQuality > 0.5
        ? (hash(fragCoord + vec2(t * 10.0)) - 0.5) * 0.012
        : 0.0;
    col += grain;

    // Мягкая виньетка
    float dist = length(centeredUv);
    float vignette = smoothstep(1.5, 0.2, dist);
    col *= mix(0.65, 1.0, vignette);

    // Легкое повышение контраста. Ограничение перед pow защищает от NaN на
    // отдельных GPU, если цветовой шум дал едва отрицательный канал.
    col = pow(clamp(col, vec3(0.0), vec3(1.0)), vec3(0.88));

    fragColor = vec4(col, 1.0);
}
