# API Apple для VideoShot_RS

[Сценарий сборки](../build.sh) задаёт платформу Apple Silicon, минимальную версию macOS 15.0 и режим языка Swift 5. Страницы Apple могут описывать и более новые методы.

Ссылки ведут на официальные страницы Apple. Перед изменением API проверь доступность на macOS 15.

| API и источник | Назначение |
| --- | --- |
| [SCScreenshotManager](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager) | Получение кадра для снимка |
| [SCStream](https://developer.apple.com/documentation/screencapturekit/scstream) | Поток кадров экрана |
| [AVAssetWriter](https://developer.apple.com/documentation/avfoundation/avassetwriter) | Запись MP4 |
| [AVCaptureDevice.requestAccess](https://developer.apple.com/documentation/avfoundation/avcapturedevice/requestaccess%28for%3Acompletionhandler%3A%29) | Доступ к микрофону для записи с голосом |
| [NSBezierPath](https://developer.apple.com/documentation/appkit/nsbezierpath) | Линии и стрелки в разметке |
| [NSTextField](https://developer.apple.com/documentation/appkit/nstextfield) | Ввод подписи |
| [NSWindow.canBecomeKey](https://developer.apple.com/documentation/appkit/nswindow/canbecomekey) | Обработка клавиатуры во время разметки |
| [NSPasteboard](https://developer.apple.com/documentation/appkit/nspasteboard) | Передача изображения или ссылки на файл в буфер обмена |
| [NSEvent.ModifierFlags](https://developer.apple.com/documentation/appkit/nsevent/modifierflags-swift.struct) | Модификаторы при вводе сочетания |
| [NSOpenPanel](https://developer.apple.com/documentation/appkit/nsopenpanel) | Выбор папки для PNG и MP4 |
| [URLResourceValues.fileResourceIdentifier](https://developer.apple.com/documentation/foundation/urlresourcevalues/fileresourceidentifier) | Сравнение файлов. Идентификатор не сохраняется после перезагрузки системы |
| [FileManager.removeItem](https://developer.apple.com/documentation/foundation/filemanager/removeitem%28at%3A%29) | Удаление файла. При передаче каталога удаляется и его содержимое |

## Что осталось уточнить

- В [main.swift](../Sources/main.swift) глобальную клавишу регистрирует `RegisterEventHotKey` из Carbon.HIToolbox. Отдельную страницу Apple для этой функции найти не удалось. Объявление сверено с `CarbonEvents.h` в SDK macOS 15.4. Допустимость конкретного сочетания нужно проверить при регистрации.
- В проекте не закреплены версии SDK и компилятора. Перед использованием новых методов проверь их доступность на macOS 15.0.
