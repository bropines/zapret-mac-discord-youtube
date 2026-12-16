# ZapretMac 2

Обход блокировок для macOS на ядре **[zapret2](https://github.com/bol-van/zapret2)**. Живёт в строке меню, работает без терминала.

**[Скачать последний релиз](https://github.com/bropines/zapret-mac-discord-youtube/releases/latest)** · [Установка](docs/install.md) · [Решение проблем](docs/troubleshooting.md)

Откройте меню  → **Об этом Mac** и посмотрите, какой у вас чип или процессор.

| Что написано | Какой файл скачать с версии 2.0.4 |
|---|---|
| Apple M1, M2, M3, M4 или новее | `ZapretMac2-Apple-Silicon.dmg` |
| Intel Core или Xeon | `ZapretMac2-Intel.dmg` |

В 2.0.3 один `ZapretMac2.dmg` для обоих процессоров, нужна macOS 14+. В 2.0.4 добавлена экспериментальная поддержка macOS 12 и 13.

Форк [zapret-mac-discord-youtube](https://github.com/Flowseal/zapret-mac-discord-youtube) от Flowseal, переведённый на ядро второй версии. Стратегии перенесены как есть из [сборки Windows 2.0.0](https://github.com/Flowseal/zapret-discord-youtube/), GameFilter вырезан.

## Быстрый старт

1. Выключите другие VPN с туннелированием и поставьте сторонний DNS (лучше — DoH).
2. Откройте выбранный DMG и перетащите приложение в «Программы».
3. В меню выберите стратегию и нажмите **Запустить**.

Подробности, обходные пути для предупреждений Gatekeeper и соседство с версией 1.x — в [установке](docs/install.md).

## Что умеет

| | |
|---|---|
| **24 стратегии** | перенесены из сборки Windows, переключаются из меню |
| **Тест стратегий** | прогоняет все по 12 хостам и показывает рейтинг — можно выбрать лучшую одним щелчком |
| **Списки и правила** | свои домены, готовые наборы для приложений, обновление списков из сети |
| **Файл hosts** | для блокировок по адресу, с обязательной проверкой перед записью |
| **YouTube WS и IPSet** | отдельные режимы под видео и обход по адресам |
| **Обновление** | проверка при запуске и раз в час, установка в один щелчок |
| **Touch ID** | подтверждение каждого действия, меняющего состояние |

## Документация

| Раздел | О чём |
|---|---|
| [Установка и обновление](docs/install.md) | установка, Touch ID, обновление, соседство с 1.x |
| [Стратегии, тест и режимы](docs/strategies.md) | выбор стратегии, тест и его результаты, свои стратегии, YouTube WS, IPSet |
| [Списки и правила](docs/rules.md) | какие сайты обходить и как добавить свои |
| [Когда блокируют по адресу](docs/hosts.md) | файл hosts, мёртвый кэш провайдера, почему видео не грузится |
| [Как это устроено](docs/internals.md) | ядро, перехват через `pf` и `utun`, его пределы и известные проблемы |
| [Сборка и релизы](docs/build.md) | локальная сборка, проверки, CI |
| [Если что-то не работает](docs/troubleshooting.md) | что проверить перед issue |

## Помощь проекту

Сейчас движок видит только исходящий трафик. [Измерения и ограничения](docs/internals.md) объясняют, как это влияет на стратегии.

Ближайшая цель — год участия в [Apple Developer Program](https://developer.apple.com/programs/whats-included/) (99 USD или местная цена) для подписи сборок и проверки прототипа Network Extension. Возможность обработки входящего трафика ещё предстоит проверить.

Помочь с тестированием можно [в Issues](https://github.com/bropines/zapret-mac-discord-youtube/issues). Укажите модель Mac, версию macOS, версию приложения и что произошло при запуске.

## Благодарности

- [bol-van/zapret](https://github.com/bol-van/zapret) и [bol-van/zapret2](https://github.com/bol-van/zapret2) — оригинал и ядро;
- [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) — стратегии, списки и Lua;
- [Flowseal/zapret-mac-discord-youtube](https://github.com/Flowseal/zapret-mac-discord-youtube) — исходный форк под macOS.

Лицензия — [MIT](LICENSE). Сторонние компоненты и их лицензии перечислены в [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
