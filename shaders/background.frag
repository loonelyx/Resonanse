// Resonanse - Fluid waves shader (Yandex Music style)
#include <flutter/runtime_effect.glsl>

precision mediump float;

uniform vec2 uSize;
uniform float uTime;
uniform vec3 uColor1;
uniform vec3 uColor2;
uniform vec3 uColor3;
uniform float uColorMix;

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
    float value = 0.0;
    float amplitude = 0.5;
    float frequency = 1.0;

    for(int i = 0; i < 4; i++) {
        value += amplitude * noise(p * frequency);
        frequency *= 2.0;
        amplitude *= 0.5;
    }

    return value;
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

    // Второй слой волн - диагональные (острые)
    float wave2 = sin((waveUv.x + waveUv.y) * 4.0 - t * 1.8 + fbm(waveUv * 1.5 - t * 0.2) * 1.5) * 0.5 + 0.5;
    wave2 = pow(wave2, 2.2); // Делаем острее
    wave2 += sin((waveUv.x - waveUv.y) * 3.0 + t * 1.2) * 0.3;

    // Третий слой - медленные большие волны (острые)
    float wave3 = sin(waveUv.y * 2.0 + t * 0.8 + fbm(waveUv + t * 0.1) * 3.0) * 0.5 + 0.5;
    wave3 = pow(wave3, 1.1); // Делаем острее

    // Органичный шум для текстуры (меньше)
    float organicNoise = fbm(waveUv * 3.0 + vec2(t * 0.2, -t * 0.15));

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

    // Цветная палитра из обложки
    vec3 colorBase = uColor1 * 0.2;
    vec3 colorMid = uColor2 * 0.3;
    vec3 colorAccent = uColor3 * 0.25;

    // Плавный градиент между цветами
    vec3 colorGradient = mix(colorBase, colorMid, waves);
    colorGradient = mix(colorGradient, colorAccent, wave2 * 0.6);

    // Добавляем глубину через волны
    colorGradient += uColor1 * 0.15 * wave1 * radialGradient;
    colorGradient += uColor2 * 0.12 * wave3 * radialGradient;

    // Интерполяция между монохромом и цветом
    vec3 col = mix(monoColor, colorGradient, uColorMix);

    // Центральное свечение
    vec3 glowColor = mix(vec3(0.05), uColor1 * 0.4, uColorMix);
    col += glowColor * centerGlow;

    // Акценты на волнах
    vec3 waveHighlight = mix(vec3(0.0), uColor2 * 0.3, uColorMix);
    col += waveHighlight * wave1 * radialGradient * 0.25;

    // Тонкий film grain
    float grain = (hash(fragCoord + vec2(t * 10.0)) - 0.5) * 0.012;
    col += grain;

    // Мягкая виньетка
    float vignette = smoothstep(1.5, 0.2, dist);
    col *= mix(0.65, 1.0, vignette);

    // Легкое повышение контраста
    col = pow(col, vec3(0.88));

    fragColor = vec4(col, 1.0);
}
