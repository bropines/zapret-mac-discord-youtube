#!/bin/sh
# Полное удаление сервиса ZapretMac. Без аргументов.
# Запускается из stage-копии (удаляет установленный каталог, поэтому не должен
# зависеть от файлов в нём: все функции загружаются из lib.sh stage-копии заранее).
# Ничего не трогает внутри /Users.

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

set -u

# Остановка: отключение и выгрузка LaunchDaemon, сброс правил pf, снятие токена pf,
# возврат net.inet.tcp.keepinit, остановка движка.
zm_stop_service

# Блок в /etc/hosts служба не создаёт сама, но оставлять его после удаления нельзя:
# имена продолжали бы указывать на чужие узлы, когда приложения уже нет.
if [ -f "$SELF_DIR/update-hosts.sh" ]; then
    /bin/sh "$SELF_DIR/update-hosts.sh" remove || zm_err 'Не удалось снять блок в /etc/hosts'
fi

STATUS=0
/bin/rm -f "$ZM_PLIST" || STATUS=1
/bin/rm -rf "$ZM_BASE" || STATUS=1
/bin/rm -f "$ZM_KEEPINIT_FILE" || STATUS=1
/bin/rm -f /var/run/zapret-macos2.* || STATUS=1

if [ "$STATUS" -ne 0 ]; then
    zm_err 'Не удалось удалить часть файлов ZapretMac'
    exit 1
fi
exit 0
