// Resonanse - Fluid waves shader (Yandex Music style)
#include <flutter/runtime_effect.glsl>

precision mediump float;

uniform vec2 uSize;
uniform float uTime;
uniform vec3 uColor1;
uniform vec3 uColor2;
uniform vec3 uColor3;
uniform float uColorMix;
uniform float uQuality;
uniform float uSecondaryInfluence;
uniform float uTertiaryInfluence;
// 1.0: finish the image here (grain, vignette, tone) — the single-pass path.
// 0.0: this program renders only the slow colour field into a reduced-size
// texture and shaders/background_post.frag applies grain/vignette/tone at the
// panel's full resolution, so the per-pixel film grain never gets upscaled.
uniform float uInlinePost;

out vec4 fragColor;

// Улучшенный хеш
float hash(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// Перлиновский шум
float noise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);

    float a = hash(i);
    float b = hash(i + vec2(1.0, 0.0));
    float c = hash(i + vec2(0.0, 1.0));
    float d = hash(i + vec2(1.0, 1.0));

    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// Фрактальный шум (FBM)
float fbm(vec2 p) {
    float value = noise(p) * 0.5;
    value += noise(p * 2.0) * 0.25;
    if (uQuality > 0.5) {
        value += noise(p * 4.0) * 0.125;
        value += noise(p * 8.0) * 0.0625;
    }
    return value;
}

float luminance(vec3 color) {
    return dot(color, vec3(0.2126, 0.7152, 0.0722));
}

// Keep the artwork hue intact while fitting its brightness into a dark UI.
// Neutral covers are handled separately so a genuinely white cover remains a
// visible light field instead of being discarded or blowing out the screen.
vec3 toneArtworkColor(vec3 source, float role) {
    float sourceLuma = luminance(source);
    float maximum = max(source.r, max(source.g, source.b));
    float minimum = min(source.r, min(source.g, source.b));
    float chroma = maximum - minimum;

    // White artwork remains visible, but no longer washes the entire app into
    // a flat mid-grey surface.
    float neutralLevel = mix(0.018, 0.24, pow(sourceLuma, 0.78)) * role;
    vec3 neutral = vec3(neutralLevel);

    vec3 hue = maximum > 0.001 ? source / maximum : vec3(0.0);
    // Fit colours into one coherent dark-UI value range without rotating the
    // hue. Dark burgundy and olive details stay readable; bright blue artwork
    // still retains its light and dark shades.
    float targetValue = 0.09 + 0.39 * pow(sourceLuma, 0.55);
    vec3 chromatic = hue * targetValue * role;

    return mix(neutral, min(chromatic, vec3(0.68)), smoothstep(0.035, 0.16, chroma));
}

void main() {
    vec2 fragCoord = FlutterFragCoord().xy;
    vec2 uv = fragCoord / uSize;
    vec2 centeredUv = (fragCoord - 0.5 * uSize) / uSize.y;
    float t = uTime * 0.15;

    // Плавные волны, движущиеся по экрану
    vec2 waveUv = uv * 2.0;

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

    // Пульсация
    float pulse = sin(t * 2.2) * 0.4 + 0.4;
    float centerGlow = exp(-dist * 4.4) * (0.4 + pulse * 0.14);

    // Базовые темные цвета
    vec3 darkBase = vec3(0.008, 0.008, 0.012);
    vec3 darkMid = vec3(0.02, 0.02, 0.03);
    vec3 darkAccent = vec3(0.04, 0.04, 0.05);

    // Монохромная палитра
    vec3 monoColor = mix(darkBase, darkMid, waves);
    monoColor = mix(monoColor, darkAccent, radialGradient * 0.5);

    // Цветная палитра из обложки. Все три цвета остаются реальными цветами
    // изображения; здесь меняется только их пригодная для фона яркость.
    vec3 colorBase = toneArtworkColor(uColor1, 0.92);
    vec3 colorMid = toneArtworkColor(uColor2, 1.0);
    vec3 colorAccent = toneArtworkColor(uColor3, 1.02);

    // Coverage still gates every accent, but perceptually meaningful details
    // need enough area to be recognised. Distinct masks prevent the palette
    // from collapsing into one flat averaged colour.
    float secondaryMask = smoothstep(0.12, 0.92, waves);
    float tertiaryField = clamp(wave2 * 0.72 + (1.0 - wave3) * 0.28, 0.0, 1.0);
    float tertiaryMask = smoothstep(0.10, 0.94, tertiaryField);
    float secondaryAmount = secondaryMask * 0.78 * clamp(uSecondaryInfluence, 0.0, 1.0);
    float tertiaryAmount = tertiaryMask * 0.58 * clamp(uTertiaryInfluence, 0.0, 1.0);
    vec3 colorGradient = mix(colorBase, colorMid, secondaryAmount);
    colorGradient = mix(colorGradient, colorAccent, tertiaryAmount);

    // Добавляем глубину через волны
    colorGradient += colorBase * 0.15 * wave1 * radialGradient;
    colorGradient += colorMid * 0.10 * wave3 * radialGradient * uSecondaryInfluence;

    // Интерполяция между монохромом и цветом
    float colorActivation = smoothstep(0.0, 1.0, uColorMix);
    vec3 col = mix(monoColor, colorGradient, colorActivation);

    // Центральное свечение
    vec3 glowColor = mix(vec3(0.05), colorBase * 0.72, colorActivation);
    col += glowColor * centerGlow;

    // Акценты на волнах
    vec3 waveHighlight = mix(
        vec3(0.0),
        colorMid * 0.52 * uSecondaryInfluence,
        colorActivation
    );
    col += waveHighlight * wave1 * radialGradient * 0.25;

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
