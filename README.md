<div align="center">

# VideoShot_RS 1.0.0

**Quick capture, annotated screenshots and screen recording on macOS**

[![License: MIT](https://img.shields.io/badge/license-MIT-7c5cff)](LICENSE)
![VideoShot_RS 1.0.0](https://img.shields.io/badge/RS-1.0.0-7c5cff)
![macOS 15+](https://img.shields.io/badge/macOS-15%2B-5b8cff?logo=apple)
![Swift](https://img.shields.io/badge/Swift-AppKit-5b8cff?logo=swift&logoColor=white)

**[English](#english)** · **[Русский](#russian)**

</div>

<a id="english"></a>

## English

VideoShot_RS 1.0.0 (build 1, tag `rs-v1.0.0`) is the first independent version of this fork. It is based on [VideoShot v1.4.0](https://github.com/oiv-an/VideoShot/tree/v1.4.0) by Ivan Olyanskiy under the [MIT license](LICENSE). RS uses a separate app identifier and excludes the upstream updater.

[Specification](SPEC.md) · [Project rules](AGENTS.md) · [Apple API references](docs/README.md)

A small menu bar app. Press the shortcut, drag over an area, paste the result into a chat with Cmd+V. Choose a shortcut, folder and retention period from the menu bar.

### What it does

| Shortcut (⇧⌘X by default)                      | Result                                                                    |
| ----------------------------------------- | ------------------------------------------------------------------------- |
| **Press once**, select an area            | Screenshot in the clipboard                                               |
| **Press twice**, select an area           | Video without sound. A click outside the frame stops it                   |
| **Hold**, select an area and keep holding | Video with your voice from the Mac's built-in microphone. Release to stop |

- **Catches popups.** The screen freezes when you press the key, and the screenshot is cut from that picture. A popup that disappears while you select the area is still captured. Video is always recorded live.
- **Ready to paste.** A screenshot goes to the clipboard as an image, a video as an MP4 file.
- **Local files.** PNG and MP4 files go to `~/Downloads/VideoShot_RS/` by default. Screenshots are also copied as images and videos as file references.
- **Not darkened by MonitorControl.** When [MonitorControl](https://github.com/MonitorControl/MonitorControl) dims a display with an overlay window, ordinary screenshots come out dark. VideoShot leaves that window out of the picture.
- **Work while recording.** Clicks inside the frame go to the apps below, and the frame itself is not in the video.
- **Cancel** a selection with Esc, a right click or a click without dragging.

### Annotate a screenshot

Press Command+Shift+C and drag to select an area. The screen stays frozen. Drag the red arrow or switch to a line or text. Click to place text and press Return to finish. The color applies to new marks. Command+Z undoes the last change. Esc or × discards the screenshot. Click Copy or press the configured annotation shortcut again after selecting the area. Both finish any active caption, save the PNG, copy it to the clipboard and close the overlay. This shortcut never starts video recording.

### Menu bar settings

- **Быстрый захват** (Command+Shift+X) and **Разметка** (Command+Shift+C) are configured independently. Choose a key with Command, Option or Control, optionally with Shift, or use F1–F20. Esc cancels. A failed registration keeps the previous binding.
- **Папка** sets the destination for new files. Choose a writable folder without symbolic links.
- **Хранить** sets the lifetime in hours (1, 6, 12, 24, 48, 72 or 168). The default is 24 hours. Cleanup runs at launch, hourly and when changing the lifetime. It includes previous destinations. Copy files you want to keep elsewhere before reducing the lifetime.

Requires macOS 15+ on Apple Silicon. Screen capture needs permission. Voice recording also needs microphone permission. The interface is in Russian. A copy in `/Applications` attempts to register for login.

### Good to know

- Computer sound is not recorded, and neither are external or Bluetooth microphones.
- Video is H.264 at up to 60 frames per second, compressed while recording. The bitrate depends on the size of the area, 2 to 10 Mbit/s: up to about 45 MB per minute for an area of 2700×1700 pixels, less when little moves on the screen.

### Build VideoShot_RS from source

With Xcode command line tools installed, run these commands from the repository root. The build uses Swift 5 language mode and local ad hoc signing. Rebuilding may cause macOS to request permissions again.

```sh
./build.sh               # build/VideoShot_RS.app
zsh scripts/test.sh       # isolated checks
zsh scripts/test.sh --encoder  # also encode a synthetic frame
```

The checks do not launch the app or capture the screen or microphone.

<details>
<summary><b>How the code is organized</b></summary>

| File                    | Contents                                                                      |
| ----------------------- | ----------------------------------------------------------------------------- |
| `Sources/main.swift`    | The key and its choice, switching between modes, menu bar icon, start at login               |
| `Sources/Overlay.swift` | Area selection on every display and the recording frame                       |
| `Sources/Capture.swift` | ScreenCaptureKit screenshots and video, microphone choice |
| `Sources/Markup.swift`, `Sources/MarkupView.swift` | Annotation tools, toolbar and PNG rendering |
| `Sources/Shortcut.swift` | Shortcut validation and trigger modes |
| `Sources/Storage.swift` | Output files and retention |
| `Sources/Updater.swift` | Original updater, excluded from the RS build                                         |

To leave out the overlay of another dimming app, add its bundle identifier to `dimmerBundleIDs` in `Sources/Capture.swift`.

</details>

### Author and license

Ivan Olyanskiy, Telegram channel: [@olyanskiy_tech](https://t.me/olyanskiy_tech). License: [MIT](LICENSE).

---

<a id="russian"></a>

## Русский

VideoShot_RS 1.0.0 (сборка 1, тег `rs-v1.0.0`) — первая самостоятельная версия форка. В основе — [VideoShot v1.4.0](https://github.com/oiv-an/VideoShot/tree/v1.4.0) Ивана Олянского под [лицензией MIT](LICENSE). У RS отдельный идентификатор приложения. Модуль обновлений оригинала исключён из сборки.

[Спецификация](SPEC.md) · [Правила проекта](AGENTS.md) · [Документация Apple](docs/README.md)

Маленькое приложение в строке меню. Нажал сочетание, выделил область, вставил результат в чат через Cmd+V. В строке меню можно изменить сочетание клавиш, папку и срок хранения.

### Что умеет

| По умолчанию ⇧⌘X             | Результат                                                                         |
| -------------------------------------- | --------------------------------------------------------------------------------- |
| **Нажать один раз**, выделить область  | Скриншот в буфере обмена                                                          |
| **Нажать два раза**, выделить область  | Видео без звука. Останавливается кликом вне рамки                                 |
| **Зажать**, выделить область и держать | Видео с голосом со встроенного микрофона Mac. Отпустил кнопку, запись закончилась |

- **Успевает снять всплывающие окна.** При нажатии экран замирает, и скриншот вырезается из этой картинки. Окошко останется в кадре, даже если исчезнет, пока ты выделяешь область. Видео всегда пишется с живого экрана.
- **Сразу можно вставлять.** Скриншот попадает в буфер как картинка, видео как файл MP4.
- **Файлы на диске.** Снимки PNG и видео MP4 по умолчанию сохраняются в `~/Downloads/VideoShot_RS/`.
- **MonitorControl не затемняет снимки.** Когда [MonitorControl](https://github.com/MonitorControl/MonitorControl) убавляет яркость окном поверх экрана, обычные скриншоты получаются тёмными. VideoShot не берёт это окно в кадр.
- **Во время записи можно работать.** Клики внутри рамки уходят в приложения под ней, а сама рамка в видео не попадает.
- **Отменить** выделение можно клавишей Esc, правой кнопкой мыши или кликом без выделения.

### Снимок с разметкой

Нажми **Command+Shift+C** и выдели область. Экран останется замороженным. Под выделением или рядом с ним появится панель. Если места нет, уменьшится только предпросмотр.

- Потяни от начала стрелки к её концу. Для подчёркивания выбери линию и проведи её мышью.
- Для подписи выбери текст, щёлкни в нужном месте, введи строку и нажми Return.
- Цвет применяется к новым элементам. Каждый снимок начинается с красной стрелки.
- **Command+Z** отменяет последнее изменение. **Esc** или кнопка × закрывает разметку без сохранения.
- Нажми **«Копировать»** или повтори сочетание разметки (по умолчанию **⌘⇧C**). Текущая подпись попадёт в снимок даже без Return. Редактор закроется, готовый PNG появится в буфере и в настроенной папке с обычным сроком хранения.

До завершения выделения повторное нажатие игнорируется. Удержание клавиш не копирует снимок и не запускает видео.

### Настройки в строке меню

- Выбери **«Быстрый захват»** или **«Разметка»** и нажми новую комбинацию с Command, Option или Control. Можно добавить Shift или выбрать F1–F20. По умолчанию используются Command+Shift+X и Command+Shift+C соответственно. Сочетания должны отличаться. Esc отменяет выбор. Если сочетание не удалось зарегистрировать, сохраняется предыдущее.
- В пункте **«Папка»** выбери доступную для записи папку без символических ссылок. Смена папки влияет на новые файлы.
- В пункте **«Хранить»** выбери 1, 6, 12, 24, 48, 72 или 168 часов. По умолчанию установлено 24 часа. Очистка проверяет файлы RS при запуске, каждый час и сразу при изменении срока, в том числе в прежних папках. Перед сокращением срока скопируй нужные файлы в другое место.

Нужна macOS 15 или новее на Apple Silicon. Для захвата требуется разрешение на запись экрана, для видео с голосом дополнительно нужен доступ к микрофону. При запуске из `/Applications` приложение пытается включить автозапуск.

### Полезно знать

- Звук компьютера не записывается, внешние и Bluetooth-микрофоны тоже.
- Видео пишется в H.264, до 60 кадров в секунду, и сжимается прямо во время записи. Битрейт зависит от размера области, от 2 до 10 Мбит/с: до 45 МБ за минуту для области 2700×1700 пикселей, а если на экране мало движения, то меньше.

### Сборка VideoShot_RS из исходников

Нужны инструменты командной строки Xcode. Сторонних зависимостей нет. Из корня репозитория выполни нужную команду.

```sh
./build.sh               # build/VideoShot_RS.app
zsh scripts/test.sh       # изолированные проверки
zsh scripts/test.sh --encoder  # дополнительно кодирование искусственного кадра
```

Сборка использует режим Swift 5 и локальную подпись ad hoc. После пересборки macOS может запросить разрешения заново. Тесты не запускают приложение, не захватывают экран и не записывают микрофон.

<details>
<summary><b>Как устроен код</b></summary>

| Файл                    | Что внутри                                                                        |
| ----------------------- | --------------------------------------------------------------------------------- |
| `Sources/main.swift`    | Клавиша и её выбор, переключение режимов, иконка в строке меню, автозапуск                    |
| `Sources/Overlay.swift` | Выделение области на всех мониторах и рамка записи                                |
| `Sources/Capture.swift` | Скриншоты и видео через ScreenCaptureKit, выбор микрофона |
| `Sources/Markup.swift`, `Sources/MarkupView.swift` | Разметка, панель и экспорт PNG |
| `Sources/Shortcut.swift` | Проверка сочетаний и режимы нажатия |
| `Sources/Storage.swift` | Сохранение и очистка файлов |
| `Sources/Updater.swift` | Исходный механизм обновлений, исключён из сборки RS                                                 |

Чтобы убрать из кадра окно другого приложения для затемнения, добавь его bundle identifier в `dimmerBundleIDs` в `Sources/Capture.swift`.

</details>

### Автор и лицензия

Иван Олянский, Telegram-канал: [@olyanskiy_tech](https://t.me/olyanskiy_tech). Лицензия: [MIT](LICENSE).
