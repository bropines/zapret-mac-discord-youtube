#!/bin/sh
# Останавливает сервис ZapretMac. Без аргументов. Безопасен, если ничего не установлено.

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

zm_stop_service
exit 0
