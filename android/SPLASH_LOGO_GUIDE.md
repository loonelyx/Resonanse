# Создание splash logo с буквой "R"

Для создания правильного splash screen с буквой "R" из шрифта Sonic:

## Вариант 1: Использовать графический редактор

1. Открыть Figma/Photoshop/GIMP
2. Создать изображение 512x512px с прозрачным фоном
3. Установить шрифт Sonic (`assets/fonts/sonic-1-title-card.otf`)
4. Написать букву "R" размером ~300px
5. Цвет: #141414 (темно-серый)
6. Центрировать букву
7. Экспортировать как PNG

## Вариант 2: Использовать Python (требует Pillow)

```bash
pip install Pillow
```

```python
from PIL import Image, ImageDraw, ImageFont

# Создаём изображение 512x512 с прозрачным фоном
img = Image.new('RGBA', (512, 512), (0, 0, 0, 0))
draw = ImageDraw.Draw(img)

# Загружаем шрифт Sonic
font = ImageFont.truetype('assets/fonts/sonic-1-title-card.otf', 300)

# Получаем размеры текста
text = 'R'
bbox = draw.textbbox((0, 0), text, font=font)
text_width = bbox[2] - bbox[0]
text_height = bbox[3] - bbox[1]

# Центрируем текст
x = (512 - text_width) // 2 - bbox[0]
y = (512 - text_height) // 2 - bbox[1] - 30

# Рисуем букву R цветом #141414
draw.text((x, y), text, font=font, fill=(20, 20, 20, 255))

# Сохраняем
img.save('android/app/src/main/res/drawable-xxxhdpi/splash_logo.png')
```

## Текущее состояние

- Временно используется иконка приложения как splash logo
- Нужно заменить `splash_logo.png` на изображение с буквой "R"
- Путь: `android/app/src/main/res/drawable-xxxhdpi/splash_logo.png`

## Размеры для разных плотностей (опционально)

- `drawable-mdpi/splash_logo.png` - 128x128px
- `drawable-hdpi/splash_logo.png` - 192x192px
- `drawable-xhdpi/splash_logo.png` - 256x256px
- `drawable-xxhdpi/splash_logo.png` - 384x384px
- `drawable-xxxhdpi/splash_logo.png` - 512x512px
