// Resonanse - Fluid waves shader (Yandex Music style)
#include <flutter/runtime_effect.glsl>

precision mediump float;

uniform vec2 uSize;
// Time, and everything derived from it that feeds hash()/noise(), is highp:
// with mediump (fp16 on the GLES backend) uTime quantises to 0.125 s steps
// after four minutes and 0.5 s after seventeen — the waves start to stutter
// and the grain freezes into blocks. Skia ignores precision hints; Impeller
// Vulkan/Metal already run fp32; only GLES devices ever paid for this.
uniform highp float uTime;
// Palette terms that depend only on uniforms are evaluated once per palette
// change in Dart (lib/shared/widgets/shader_palette_math.dart) instead of
// once per pixel: toneArtworkColor ×3, the mono→colour activation, the
// centre glow and the wave highlight — the same arithmetic, ~150 fewer
// operations per fragment.
uniform vec3 uColorBase;       // toneArtworkColor(color1, 0.92)
uniform vec3 uColorMid;        // toneArtworkColor(color2, 1.0)
uniform vec3 uColorAccent;     // toneArtworkColor(color3, 1.02)
uniform float uColorActivation; // smoothstep(0, 1, colorMix)
uniform float uQuality;
uniform float uSecondaryInfluence;
uniform float uTertiaryInfluence;
// 1.0: finish the image here (grain, vignette, tone) — the single-pass path.
// 0.0: this program renders only the slow colour field into a reduced-size
// texture and shaders/background_post.frag applies grain/vignette/tone at the
// panel's full resolution, so the per-pixel film grain never gets upscaled.
uniform float uInlinePost;
uniform float uPulse;          // sin(t * 2.2) * 0.4 + 0.4
uniform vec3 uGlowColor;       // mix(vec3(0.05), uColorBase * 0.72, activation)
uniform vec3 uWaveHighlight;   // uColorMid * 0.52 * secondary * activation

out vec4 fragColor;

// Улучшенный хеш
float hash(highp vec2 p) {
    highp vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// Перлиновский шум
float noise(highp vec2 p) {
    highp vec2 i = floor(p);
    highp vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);

    float a = hash(i);
    float b = hash(i + vec2(1.0, 0.0));
    float c = hash(i + vec2(0.0, 1.0));
    float d = hash(i + vec2(1.0, 1.0));

    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// Фрактальный шум (FBM)
float fbm(highp vec2 p) {
    float value = noise(p) * 0.5;
    value += noise(p * 2.0) * 0.25;
    if (uQuality > 0.5) {
        value += noise(p * 4.0) * 0.125;
        value += noise(p * 8.0) * 0.0625;
    }
    return value;
}

void main() {
    highp vec2 fragCoord = FlutterFragCoord().xy;
    highp vec2 uv = fragCoord / uSize;
    vec2 centeredUv = (fragCoord - 0.5 * uSize) / uSize.y;
    highp float t = uTime * 0.15;

    // Плавные волны, движущиеся по экрану
    highp vec2 waveUv = uv * 2.0;

    // Первый слой волн - горизонтальные (острые)
    float wave1 = sin(waveUv.x * 3.0 + t * 1.5 + fbm(waveUv * 2.0 + t * 0.3) * 2.0) * 0.5 + 0.5;
    wave1 = pow(wave1, 4.4); // Делаем острее
    wave1 += sin(waveUv.x * 5.0 - t * 2.0 + waveUv.y * 2.0) * 0.3;
    wave1 = clamp(wave1, 0.0, 1.0);

    // Второй слой волн - диагональные (острые)
    float wave2 = sin((waveUv.x + waveUv.y) * 4.0 - t * 1.8 + fbm(waveUv * 1.5 - t * 0.2) * 1.5) * 0.5 + 0.5;
    wave2 = pow(wave2, 2.2); // Делаем острее
    wave2 += sin((waveUv.x - waveUv.y) * 3.0 + t * 1.2) * 0.3;
    wave2 = clamp(wave2, 0.0, 1.0);

    // Третий слой - медленные большие волны (острые)
    float wave3Detail = uQuality > 0.5
        ? fbm(waveUv + t * 0.1)
        : noise(waveUv + t * 0.1);
    float wave3 = sin(waveUv.y * 2.0 + t * 0.8 + wave3Detail * 3.0) * 0.5 + 0.5;
    wave3 = pow(wave3, 1.1); // Делаем острее

    // Органичный шум для текстуры (меньше)
    float organicNoise = 0.0;
    if (uQuality > 0.5) {
        organicNoise = fbm(waveUv * 3.0 + vec2(t * 0.2, -t * 0.15));
    }

    // Комбинируем волны
    float waves = wave1 * 0.4 + wave2 * 0.35 + wave3 * 0.25;
    waves = smoothstep(0.1, 1.1, waves); // Увеличиваем контраст

    // Добавляем органичность (меньше)
    waves += organicNoise * 0.08;

    // Мягкий градиент от центра
    float dist = length(centeredUv);
    float radialGradient = smoothstep(0.8, 0.4, dist);

    // Пульсация (uPulse = sin(t * 2.2) * 0.4 + 0.4, computed in Dart per frame)
    float centerGlow = exp(-dist * 4.4) * (0.4 + uPulse * 0.14);

    // Базовые темные цвета
    vec3 darkBase = vec3(0.008, 0.008, 0.012);
    vec3 darkMid = vec3(0.02, 0.02, 0.03);
    vec3 darkAccent = vec3(0.04, 0.04, 0.05);

    // Монохромная палитра
    vec3 monoColor = mix(darkBase, darkMid, waves);
    monoColor = mix(monoColor, darkAccent, radialGradient * 0.5);

    // Цветная палитра из обложки: uColorBase/uColorMid/uColorAccent — это
    // toneArtworkColor(color, role) трёх цветов обложки, посчитанный в Dart.
    // Все три остаются реальными цветами изображения; меняется только их
    // пригодная для фона яркость.

    // Coverage still gates every accent, but perceptually meaningful details
    // need enough area to be recognised. Distinct masks prevent the palette
    // from collapsing into one flat averaged colour.
    float secondaryMask = smoothstep(0.12, 0.92, waves);
    float tertiaryField = clamp(wave2 * 0.72 + (1.0 - wave3) * 0.28, 0.0, 1.0);
    float tertiaryMask = smoothstep(0.10, 0.94, tertiaryField);
    float secondaryAmount = secondaryMask * 0.78 * clamp(uSecondaryInfluence, 0.0, 1.0);
    float tertiaryAmount = tertiaryMask * 0.58 * clamp(uTertiaryInfluence, 0.0, 1.0);
    vec3 colorGradient = mix(uColorBase, uColorMid, secondaryAmount);
    colorGradient = mix(colorGradient, uColorAccent, tertiaryAmount);

    // Добавляем глубину через волны
    colorGradient += uColorBase * 0.15 * wave1 * radialGradient;
    colorGradient += uColorMid * 0.10 * wave3 * radialGradient * uSecondaryInfluence;

    // Интерполяция между монохромом и цветом
    // (uColorActivation = smoothstep(0.0, 1.0, colorMix))
    vec3 col = mix(monoColor, colorGradient, uColorActivation);

    // Центральное свечение
    col += uGlowColor * centerGlow;

    // Акценты на волнах
    col += uWaveHighlight * wave1 * radialGradient * 0.25;

    if (uInlinePost > 0.5) {
        // Тонкий film grain
        float grain = uQuality > 0.5
            ? (hash(fragCoord + vec2(t * 10.0)) - 0.5) * 0.012
            : 0.0;
        col += grain;

        // Мягкая виньетка
        float vignette = smoothstep(1.5, 0.2, dist);
        col *= mix(0.65, 1.0, vignette);

        // Легкое повышение контраста. Ограничение перед pow защищает от NaN на
        // отдельных GPU, если цветовой шум дал едва отрицательный канал.
        col = pow(clamp(col, vec3(0.0), vec3(1.0)), vec3(0.88));
    }
    // Otherwise the same three steps run in background_post.frag, in the same
    // order, on the full-resolution screen after this field is upsampled.

    fragColor = vec4(col, 1.0);
}
