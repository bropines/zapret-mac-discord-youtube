# Сборка и релизы

[← к оглавлению](../README.md)

Как собрать приложение локально и что делает CI.

Локально на macOS (нужны только Command Line Tools):

```bash
./macos/build.sh
```

В `dist/` появятся три файла для релиза.

- `ZapretMac2-Intel.dmg` — приложение и движок x86_64.
- `ZapretMac2-Apple-Silicon.dmg` — приложение и движок arm64.
- `ZapretMac2-macOS-universal.zip` — обе архитектуры для встроенного обновления, в том числе с 2.0.3.

Минимальная версия macOS задаётся в `macos/Info.plist`, `macos/build.sh` и `nfq2/Makefile`.

```bash
./macos/build.sh debug             # ZapretMacDebug.app со своим именем и bundle id
./macos/tools/make-icns.sh         # пересобрать иконку приложения
./macos/tools/check-strategies.sh  # проверить все стратегии без root и без установки
```

`check-strategies.sh` рендерит каждую встроенную стратегию так же, как это делает `run.sh`, для всех режимов YouTube WS, прогоняет её через движок (`--intercept=0`: разбор параметров, загрузка списков и выполнение Lua без перехвата трафика), а затем через фильтр пользовательских стратегий. Root не нужен.

GitHub Actions workflow `.github/workflows/macos.yml` собирает оба образа и универсальный архив. Сборка проверяется на каждый push, а `.github/workflows/release.yml` прикрепляет готовые файлы к релизу по тегу.

## Своя сборка и обновления

Если собираете сами и не хотите, чтобы релиз из чужого репозитория заменил вашу
сборку, очистите `ZapretUpdateRepo`: с пустым ключом проверка не выполняется вовсе.

---

[Установка](install.md) · [Стратегии](strategies.md) · [Правила](rules.md) · [Блокировки по адресу](hosts.md) · [Как устроено](internals.md) · Сборка · [Проблемы](troubleshooting.md)
