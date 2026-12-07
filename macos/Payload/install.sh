#!/bin/sh
# Установка и запуск сервиса: install.sh DATA_ROOT USER_UID
# Каталог полезной нагрузки — каталог самого скрипта (root-stage-копия). Копирует его в
# /Library/Application Support/ZapretMac2, создаёт LaunchDaemon и запускает его.

# --- zm-bootstrap: идентичный блок во всех входных скриптах (проверка до подключения lib.sh) ---
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
SELF_DIR=$(CDPATH= cd -P -- "$(/usr/bin/dirname -- "$0")" 2>/dev/null && pwd -P) || {
    echo 'ZapretMac: не удалось определить каталог скрипта' >&2
    exit 1
}
for ZM_P in "$SELF_DIR" "$SELF_DIR/${0##*/}" "$SELF_DIR/lib.sh"; do
    ZM_S=$(/usr/bin/stat -f '%u %Lp' -- "$ZM_P" 2>/dev/null) || ZM_S=bad
    case "$ZM_S" in
        '0 '*[2367]?|'0 '*[2367]) ZM_S=bad ;;
        '0 '*) ;;
        *) ZM_S=bad ;;
    esac
    if [ "$ZM_S" = bad ]; then
        echo "ZapretMac: небезопасный владелец или права, выполнение прервано: $ZM_P" >&2
        exit 1
    fi
done
unset ZM_P ZM_S
. "$SELF_DIR/lib.sh"
# --- end zm-bootstrap ---

set -eu

if [ "$#" -ne 2 ]; then
    zm_err 'Использование: install.sh DATA_ROOT USER_UID'
    exit 1
fi
DATA_ROOT=$1
USER_UID=$2
DEST=$ZM_BASE
PLIST=$ZM_PLIST
PLIST_TMP=

zm_validate_data_root "$DATA_ROOT" "$USER_UID" || exit 1

# Старая служба 1.x заворачивает тот же трафик в свой utun и делает это раньше нас
# (см. zm_legacy_active). Пока она активна, устанавливаться бессмысленно.
if zm_legacy_active; then
    zm_err "$ZM_LEGACY_HINT"
    exit 1
fi

# Полезная нагрузка должна быть полной и не содержать символических ссылок
# (иначе root-копия могла бы указывать на пользовательские файлы).
for NEEDED in lib.sh install.sh run.sh stop.sh restart.sh watchdog.sh reload-lists.sh uninstall.sh test-strategies.sh update-app.sh update-hosts.sh hosts-candidates.tsv io.github.flowseal.zapretmac2.plist.in strategies.tsv strategy-options.tsv ipset-none.txt bin/utunws2 lua/blobs.lua lua/zapret-lib.lua lua/zapret-antidpi.lua lua/wssize-compensate.lua lua/wssize-retry.lua lua/quic-upgrade.lua; do
    if [ ! -f "$SELF_DIR/$NEEDED" ]; then
        zm_err "Пакет ZapretMac неполон, не найден файл: $NEEDED"
        exit 1
    fi
done
if [ -n "$(/usr/bin/find "$SELF_DIR" -type l 2>/dev/null | /usr/bin/head -n 1)" ]; then
    zm_err 'Пакет ZapretMac содержит символические ссылки, установка отменена'
    exit 1
fi

trap 'if [ -n "$PLIST_TMP" ]; then /bin/rm -f "$PLIST_TMP"; fi' EXIT

/bin/launchctl bootout "system/$ZM_LABEL" >/dev/null 2>&1 || true
zm_clear_intercept
/usr/bin/pkill -9 -x utunws2 >/dev/null 2>&1 || true
/bin/mkdir -p "$DEST"
if [ "$SELF_DIR" != "$DEST" ]; then
    # Без сохранения владельца/группы; каталог state/ (прогресс и отчёт теста) не трогаем.
    /usr/bin/rsync -rlpt --delete --exclude=/state "$SELF_DIR/" "$DEST/"
fi
/usr/bin/touch "$DEST/ipset-any.txt"
/usr/sbin/chown -R root:wheel "$DEST"
/bin/chmod -R go-w "$DEST"
# rsync -p переносит права корня источника (временный каталог — 0700), а движок после сброса прав
# должен заходить в этот каталог: он обязан быть доступен всем на чтение и обход.
/bin/chmod 755 "$DEST"
/bin/chmod 755 "$DEST/install.sh" "$DEST/run.sh" "$DEST/restart.sh" "$DEST/stop.sh" "$DEST/test-strategies.sh" "$DEST/update-app.sh" "$DEST/update-hosts.sh" "$DEST/watchdog.sh" "$DEST/reload-lists.sh" "$DEST/uninstall.sh" "$DEST/lib.sh" "$DEST/bin/utunws2"
# Движок (ядро zapret2) читает Lua-скрипты и файлы фейков уже после сброса прав,
# поэтому каталоги обязаны быть доступны на обход, а файлы — на чтение всем.
/bin/chmod 755 "$DEST/bin" "$DEST/lua" "$DEST/strategies"
/bin/chmod 644 "$DEST"/lua/*.lua "$DEST"/bin/*.bin "$DEST"/strategies/*.conf.in
/bin/mkdir -p "$DEST/state"
/usr/sbin/chown root:wheel "$DEST/state"
/bin/chmod 755 "$DEST/state"

# plist без sed: значение подставляется awk с XML-экранированием, затем проверяется plutil.
PLIST_TMP=$(/usr/bin/mktemp "$PLIST.XXXXXX")
zm_render_plist "$DEST/io.github.flowseal.zapretmac2.plist.in" "$DATA_ROOT" > "$PLIST_TMP"
if ! /usr/bin/plutil -lint "$PLIST_TMP" >/dev/null 2>&1; then
    zm_err 'Не удалось сформировать корректный plist службы'
    exit 1
fi
/usr/sbin/chown root:wheel "$PLIST_TMP"
/bin/chmod 644 "$PLIST_TMP"
/bin/mv -f "$PLIST_TMP" "$PLIST"
PLIST_TMP=

if [ ! -s "$ZM_KEEPINIT_FILE" ]; then
    /usr/sbin/sysctl -n net.inet.tcp.keepinit > "$ZM_KEEPINIT_FILE"
    /bin/chmod 600 "$ZM_KEEPINIT_FILE"
fi
/usr/sbin/sysctl -w net.inet.tcp.keepinit=7000 >/dev/null
/bin/launchctl enable "system/$ZM_LABEL"
I=0
while ! /bin/launchctl bootstrap system "$PLIST"; do
    I=$((I + 1))
    if [ "$I" -gt 10 ]; then
        /bin/sh "$DEST/stop.sh"
        exit 1
    fi
    sleep 0.5
done
/bin/launchctl kickstart -k "system/$ZM_LABEL"

I=0
while ! /sbin/ifconfig utun60 >/dev/null 2>&1; do
    I=$((I + 1))
    if [ "$I" -gt 100 ]; then
        /bin/sh "$DEST/stop.sh"
        echo 'Не удалось запустить utunws2: процесс не удержался в запущенном состоянии' >&2
        /usr/bin/tail -40 "$DEST/engine.log" >&2 2>/dev/null || true
        exit 1
    fi
    sleep 0.1
done
