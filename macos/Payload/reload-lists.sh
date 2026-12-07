#!/bin/sh
# Обновляет списки без перезапуска сервиса: reload-lists.sh DATA_ROOT USER_UID
# Копирует пользовательские списки в root-каталог (с проверкой и фильтрацией) и, если
# движок запущен, посылает ему SIGHUP — он перечитывает все списки.
# Если сервис не установлен или не запущен, это не ошибка: списки будут скопированы
# при следующем запуске.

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
    zm_err 'Использование: reload-lists.sh DATA_ROOT USER_UID'
    exit 1
fi
DATA_ROOT=$1
USER_UID=$2

zm_validate_data_root "$DATA_ROOT" "$USER_UID" || exit 1

# Сервис не установлен: копировать некуда, списки будут скопированы при установке.
if [ ! -f "$ZM_BASE/run.sh" ]; then
    exit 0
fi

zm_install_user_lists "$DATA_ROOT" "$USER_UID" "$ZM_BASE/lists" || exit 1

if /usr/bin/pgrep -x utunws2 >/dev/null 2>&1; then
    if ! /usr/bin/pkill -HUP -x utunws2 >/dev/null 2>&1; then
        zm_err 'Списки обновлены, но не удалось отправить сигнал перезагрузки движку utunws2'
        exit 1
    fi
fi
exit 0
