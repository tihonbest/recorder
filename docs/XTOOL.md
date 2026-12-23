# Recorder Dev через xtool

Это дополнительный способ собрать и установить приложение на iPhone или iPad. Основная сборка остаётся в XcodeGen и GitHub Actions. У тестового приложения имя Recorder Dev и отдельный идентификатор com.tihonbest.recorder.xtool. Подпись может добавить префикс. Обычный Recorder и Dev хранят данные независимо. Перед экспериментами сохрани копию в личную папку через настройки Recorder.

## Windows и Linux

Для Windows подходит WSL 2 с Ubuntu. Отдельная загрузка компьютера в Linux не нужна. Следуй [инструкции xtool](https://xtool.sh/documentation/xtool/installation-linux/) для совместимых версий Swift, xtool, Apple SDK и подключения USB. Подготовь Xcode.xip из портала Apple и запусти `xtool setup` локально. Для установки через WSL понадобится [передать USB-устройство в Linux](https://learn.microsoft.com/windows/wsl/connect-usb). Не публикуй учётные данные, файлы подписи, SDK или ключи в репозитории.

В терминале Linux в каталоге репозитория:

```bash
bash Tools/xtool.sh check
bash Tools/xtool.sh build
```

Первая команда проверяет манифесты и синтаксис Swift. Вторая запускает `xtool dev build --ipa` и выводит путь к неподписанной IPA. Для сборки и установки на подключённое устройство после настройки xtool используй `bash Tools/xtool.sh run`. Чтобы только подготовить файлы без Swift и xtool, есть `bash Tools/xtool.sh prepare`.

## Как устроена сборка

Скрипт готовит игнорируемый Git каталог .build/recorder-xtool из App, Core, Engines и Tools/xtool. Он обновляет сгенерированные исходники при каждом запуске, оставляя кэш SwiftPM. Редактируй исходники в основных каталогах. Манифест приложения предоставляет один продукт Recorder. Для упаковки двоичного фреймворка имя цели llama совпадает с llama.framework. Значения версии берутся из project.yml. При изменении разрешений обновляй Tools/xtool/Info.plist.in.

Независимый [workflow xtool](https://github.com/tihonbest/recorder/actions/workflows/xtool.yml) запускается вручную или после изменений конфигурации xtool. Он использует Apple SDK на Mac, собирает без входа в Apple Account и проверяет содержимое архива. Такую проверку нужно дополнить запуском на WSL и реальном устройстве.

## Хранилище

Ручной экспорт и импорт через «Файлы» работает с выбранной пользователем папкой. Учётная запись iCloud+ не наделяет приложение правами CloudKit. Для автоматической синхронизации потребуется отдельная настройка контейнера и подписи. Этот профиль не запрашивает права CloudKit.
