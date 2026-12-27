<div align="center">

# VideoShot

**One key for screenshots, screen video and video with your voice on macOS**

[![License: MIT](https://img.shields.io/badge/license-MIT-7c5cff)](LICENSE)
[![Release](https://img.shields.io/github/v/release/oiv-an/VideoShot?color=7c5cff)](https://github.com/oiv-an/VideoShot/releases/latest)
![macOS 15+](https://img.shields.io/badge/macOS-15%2B-5b8cff?logo=apple)
![Swift](https://img.shields.io/badge/Swift-AppKit-5b8cff?logo=swift&logoColor=white)

**[English](#english)** · **[Русский](#russian)**

</div>

<a id="english"></a>

## English

A small menu bar app. Press the key, drag over an area, paste the result into a chat with Cmd+V. No windows, no cloud, one setting: the key.

### What it does

| Key (F13 by default)                      | Result                                                                    |
| ----------------------------------------- | ------------------------------------------------------------------------- |
| **Press once**, select an area            | Screenshot in the clipboard                                               |
| **Press twice**, select an area           | Video without sound. A click outside the frame stops it                   |
| **Hold**, select an area and keep holding | Video with your voice from the Mac's built-in microphone. Release to stop |

- **Catches popups.** The screen freezes when you press the key, and the screenshot is cut from that picture. A popup that disappears while you select the area is still captured. Video is always recorded live.
- **Ready to paste.** A screenshot goes to the clipboard as an image, a video as an MP4 file.
- **Cleans up after itself.** Videos are deleted 24 hours after recording.
- **Not darkened by MonitorControl.** When [MonitorControl](https://github.com/MonitorControl/MonitorControl) dims a display with an overlay window, ordinary screenshots come out dark. VideoShot leaves that window out of the picture.
- **Work while recording.** Clicks inside the frame go to the apps below, and the frame itself is not in the video.
- **Updates itself.** A new version is installed while the Mac is not in use, never during a selection or a recording.
- **Cancel** a selection with Esc, a right click or a click without dragging.

### Install

1. Download `VideoShot-<version>-macOS-arm64.zip` from [Releases](https://github.com/oiv-an/VideoShot/releases/latest), unzip it and move `VideoShot.app` to `/Applications`. The app is signed with a Developer ID and notarized by Apple.
2. Open it and allow screen recording in System Settings → Privacy & Security. Then quit VideoShot from its menu bar icon and open it again.
3. macOS asks for the microphone on the first recording with voice.

Requires macOS 15 or later on Apple Silicon. Developed and used on macOS 27. The few words in the interface are in Russian. The app adds itself to the login items.

### The key

The default is **F13**. Choose any key from F1 to F20 in the menu bar icon: **Клавиша** (Key). The choice is saved.

- Keys marked **занята macOS** (used by macOS) belong to a system shortcut. To free one, turn the shortcut off in System Settings → Keyboard → Keyboard Shortcuts.
- On Mac keyboards F1–F12 control brightness, sound and so on. Press them together with Fn, or turn on the standard function keys in the keyboard settings.
- To use a key outside F1–F20, map it to F13 in Logi Options+ (Logitech) or [Karabiner-Elements](https://karabiner-elements.pqrs.org) (any keyboard).

The voice mode needs a key that stays pressed while you hold it.

### Good to know

- Computer sound is not recorded, and neither are external or Bluetooth microphones.
- Video is H.264 at up to 60 frames per second, compressed while recording. The bitrate depends on the size of the area, 2 to 10 Mbit/s: up to about 45 MB per minute for an area of 2700×1700 pixels, less when little moves on the screen.
- Videos are kept in `~/Library/Caches/VideoShot/`. To keep one, copy it elsewhere within 24 hours.
- The only network connection is to GitHub: once a day and after launch VideoShot looks for a new release. An update is installed only if it has the same Developer ID signature. Versions before 1.4.0 have to be updated by hand once.
- Automatic updates work when the app is in `/Applications`. Builds signed with another certificate or ad hoc do not update themselves.

### Build from source

You need the Xcode command line tools. There are no other dependencies.

```sh
git clone https://github.com/oiv-an/VideoShot.git
cd VideoShot
./build.sh        # build/VideoShot.app
```

Without a certificate the app is signed ad hoc, and macOS may ask for the permissions again after each rebuild. To sign with your own certificate:

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
```

<details>
<summary><b>How the code is organized</b></summary>

| File                    | Contents                                                                      |
| ----------------------- | ----------------------------------------------------------------------------- |
| `Sources/main.swift`    | The key and its choice, switching between modes, menu bar icon, start at login               |
| `Sources/Overlay.swift` | Area selection on every display and the recording frame                       |
| `Sources/Capture.swift` | ScreenCaptureKit screenshots and video, microphone choice, deleting old files |
| `Sources/Updater.swift` | Automatic updates from GitHub Releases                                         |

To leave out the overlay of another dimming app, add its bundle identifier to `dimmerBundleIDs` in `Sources/Capture.swift`.

</details>

### Author and license

Ivan Olyanskiy, Telegram channel: [@olyanskiy_tech](https://t.me/olyanskiy_tech). License: [MIT](LICENSE).

---

<a id="russian"></a>

## Русский

Маленькое приложение в строке меню. Нажал кнопку, выделил область, вставил результат в чат через Cmd+V. Без окон и облака, настройка одна: клавиша.

### Что умеет

| Клавиша (по умолчанию F13)             | Результат                                                                         |
| -------------------------------------- | --------------------------------------------------------------------------------- |
| **Нажать один раз**, выделить область  | Скриншот в буфере обмена                                                          |
| **Нажать два раза**, выделить область  | Видео без звука. Останавливается кликом вне рамки                                 |
| **Зажать**, выделить область и держать | Видео с голосом со встроенного микрофона Mac. Отпустил кнопку, запись закончилась |

- **Успевает снять всплывающие окна.** При нажатии экран замирает, и скриншот вырезается из этой картинки. Окошко останется в кадре, даже если исчезнет, пока ты выделяешь область. Видео всегда пишется с живого экрана.
- **Сразу можно вставлять.** Скриншот попадает в буфер как картинка, видео как файл MP4.
- **Убирает за собой.** Видео удаляются через 24 часа после записи.
- **MonitorControl не затемняет снимки.** Когда [MonitorControl](https://github.com/MonitorControl/MonitorControl) убавляет яркость окном поверх экрана, обычные скриншоты получаются тёмными. VideoShot не берёт это окно в кадр.
- **Во время записи можно работать.** Клики внутри рамки уходят в приложения под ней, а сама рамка в видео не попадает.
- **Обновляется само.** Новая версия ставится, когда за Mac никто не работает, и никогда во время выделения или записи.
- **Отменить** выделение можно клавишей Esc, правой кнопкой мыши или кликом без выделения.

### Установка

1. Скачай `VideoShot-<версия>-macOS-arm64.zip` из [Releases](https://github.com/oiv-an/VideoShot/releases/latest), распакуй и перенеси `VideoShot.app` в `/Applications`. Приложение подписано Developer ID и нотаризовано Apple.
2. Открой его и разреши запись экрана: Системные настройки → Конфиденциальность и безопасность. Затем выйди из VideoShot через иконку в строке меню и открой снова.
3. Доступ к микрофону macOS спросит при первой записи с голосом.

Нужна macOS 15 или новее на Apple Silicon. Разработано и используется на macOS 27. Приложение само добавляется в автозапуск.

### Клавиша

По умолчанию это **F13**. Любую другую от F1 до F20 можно выбрать через иконку в строке меню: **Клавиша**. Выбор сохраняется.

- Клавиши с пометкой **занята macOS** заняты системным сочетанием. Чтобы освободить такую клавишу, отключи сочетание в Системных настройках → Клавиатура → Сочетания клавиш.
- На клавиатурах Mac клавиши F1–F12 управляют яркостью, звуком и так далее. Нажимай их вместе с Fn или включи в настройках клавиатуры стандартные функциональные клавиши.
- Чтобы использовать клавишу не из F1–F20, переназначь её на F13 в Logi Options+ (Logitech) или [Karabiner-Elements](https://karabiner-elements.pqrs.org) (любая клавиатура).

Для записи с голосом клавиша должна оставаться нажатой, пока её держишь.

### Полезно знать

- Звук компьютера не записывается, внешние и Bluetooth-микрофоны тоже.
- Видео пишется в H.264, до 60 кадров в секунду, и сжимается прямо во время записи. Битрейт зависит от размера области, от 2 до 10 Мбит/с: до 45 МБ за минуту для области 2700×1700 пикселей, а если на экране мало движения, то меньше.
- Видео лежат в `~/Library/Caches/VideoShot/`. Если запись нужна надолго, скопируй её в другое место в течение суток.
- В сеть VideoShot выходит только на GitHub: раз в сутки и после запуска проверяет, есть ли новая версия. Обновление ставится, только если оно подписано тем же Developer ID. Версии до 1.4.0 нужно один раз обновить вручную.
- Автообновление работает, когда приложение лежит в `/Applications`. Сборки с другим сертификатом или подписью ad hoc сами не обновляются.

### Сборка из исходников

Нужны инструменты командной строки Xcode. Других зависимостей нет.

```sh
git clone https://github.com/oiv-an/VideoShot.git
cd VideoShot
./build.sh        # build/VideoShot.app
```

Без сертификата приложение получает подпись ad hoc, и после каждой пересборки macOS может заново спрашивать разрешения. Подписать своим сертификатом:

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
```

<details>
<summary><b>Как устроен код</b></summary>

| Файл                    | Что внутри                                                                        |
| ----------------------- | --------------------------------------------------------------------------------- |
| `Sources/main.swift`    | Клавиша и её выбор, переключение режимов, иконка в строке меню, автозапуск                    |
| `Sources/Overlay.swift` | Выделение области на всех мониторах и рамка записи                                |
| `Sources/Capture.swift` | Скриншоты и видео через ScreenCaptureKit, выбор микрофона, удаление старых файлов |
| `Sources/Updater.swift` | Автообновление из GitHub Releases                                                 |

Чтобы убрать из кадра окно другого приложения для затемнения, добавь его bundle identifier в `dimmerBundleIDs` в `Sources/Capture.swift`.

</details>

### Автор и лицензия

Иван Олянский, Telegram-канал: [@olyanskiy_tech](https://t.me/olyanskiy_tech). Лицензия: [MIT](LICENSE).
