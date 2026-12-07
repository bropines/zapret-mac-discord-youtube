#!/bin/sh
# Установка обновления приложения (запускается Swift-приложением от root в фоне):
#   update-app.sh NEW_APP TARGET_APP APP_PID WORK_ROOT WAS_RUNNING DATA_ROOT USER_UID USER_GID
#
# Скрипт запускается из root-stage-каталога /var/db/zapretmac-stage.XXXXXX, который никто
# кроме него самого не удаляет: он стирает собственный SELF_DIR в самом конце и на любом
# пути ошибки/отката (только если путь подходит под /var/db/zapretmac-stage.*).
# Новое приложение сначала копируется во второй root-stage-каталог, проверяется там
# (codesign, lipo), и только затем TARGET_APP заменяется копией из этого stage.
# Если после первого mv что-либо не удалось (в том числе обрыв из-за set -e), trap EXIT
# возвращает резервную копию на место.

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

# Состояние для обработчиков выхода: задаётся до установки trap.
NEW_APP=
TARGET_APP=
WORK_ROOT=
USER_UID=
BACKUP=
NEW_STAGE=
WORK_VALID=0

reopen() {
    /bin/launchctl asuser "$USER_UID" /usr/bin/sudo -n -u "#$USER_UID" -H /usr/bin/open "$TARGET_APP"
}

# Возвращает резервную копию, если замена приложения не завершилась.
rollback() {
    if [ -n "$BACKUP" ] && [ -d "$BACKUP" ]; then
        /bin/rm -rf "$TARGET_APP"
        /bin/mv "$BACKUP" "$TARGET_APP"
        reopen || true
    fi
}

# Удаляет временные каталоги. Каталог пользователя (WORK_ROOT) удаляется от его имени.
final_cleanup() {
    if [ -n "$NEW_STAGE" ]; then zm_remove_stage_dir "$NEW_STAGE"; fi
    if [ "$WORK_VALID" -eq 1 ]; then
        zm_as_user "$USER_UID" /bin/rm -rf -- "$WORK_ROOT" >/dev/null 2>&1 || true
    fi
    zm_remove_stage_dir "$SELF_DIR"
}

# Пока замена не завершена: откат + очистка.
on_exit_rollback() {
    ZM_RC=$?
    trap - EXIT INT TERM HUP
    set +e
    rollback
    final_cleanup
    exit "$ZM_RC"
}

# После успешной замены откат не нужен: только очистка.
on_exit_cleanup() {
    ZM_RC=$?
    trap - EXIT INT TERM HUP
    set +e
    final_cleanup
    exit "$ZM_RC"
}

trap on_exit_cleanup EXIT
trap 'exit 1' INT TERM HUP

if [ "$#" -ne 8 ]; then
    zm_err 'Использование: update-app.sh NEW_APP TARGET_APP APP_PID WORK_ROOT WAS_RUNNING DATA_ROOT USER_UID USER_GID'
    exit 1
fi
if ! zm_update_args_ok "$@"; then
    zm_err 'Недопустимые аргументы установки обновления'
    exit 1
fi
NEW_APP=$1
TARGET_APP=$2
APP_PID=$3
WORK_ROOT=$4
WAS_RUNNING=$5
DATA_ROOT=$6
USER_UID=$7
# $8 (USER_GID) проверен zm_update_args_ok; владельцами файлов под DATA_ROOT root не занимается.
zm_validate_data_root "$DATA_ROOT" "$USER_UID" || exit 1
# С этого момента WORK_ROOT — проверенный путь и будет удалён при выходе (от имени пользователя).
WORK_VALID=1

if [ -L "$NEW_APP" ] || [ ! -d "$NEW_APP" ] || [ -L "$TARGET_APP" ] || [ ! -d "$TARGET_APP" ]; then
    zm_err 'Не найдено новое или обновляемое приложение'
    exit 1
fi
if [ ! -f "$NEW_APP/Contents/Info.plist" ] || [ ! -x "$NEW_APP/Contents/MacOS/ZapretMac2" ]; then
    zm_err 'Новое приложение повреждено: нет Info.plist или исполняемого файла'
    exit 1
fi

# Проверка подписи и архитектур (macOS 27: lipo не принимает несколько -verify_arch сразу).
verify_bundle() {
    /usr/bin/codesign --verify --deep --strict "$1" \
        && /usr/bin/lipo "$1/Contents/MacOS/ZapretMac2" -verify_arch x86_64 \
        && /usr/bin/lipo "$1/Contents/MacOS/ZapretMac2" -verify_arch arm64
}

# Второй root-stage: новое приложение копируется сюда и проверяется уже в копии,
# которую пользователь изменить не может.
NEW_STAGE=$(/usr/bin/mktemp -d /var/db/zapretmac-stage.XXXXXX)
/usr/sbin/chown root:wheel "$NEW_STAGE"
/bin/chmod 700 "$NEW_STAGE"
STAGE_APP="$NEW_STAGE/ZapretMac2.app"
/usr/bin/ditto "$NEW_APP" "$STAGE_APP"
/usr/sbin/chown -R root:wheel "$NEW_STAGE"
/bin/chmod -R go-w "$NEW_STAGE"
/bin/chmod -R ug-s "$NEW_STAGE"
STAGE_PAYLOAD="$STAGE_APP/Contents/Resources/Payload"
if [ ! -x "$STAGE_APP/Contents/MacOS/ZapretMac2" ] || [ ! -f "$STAGE_PAYLOAD/install.sh" ] || [ ! -f "$STAGE_PAYLOAD/lib.sh" ]; then
    zm_err 'Новое приложение повреждено: не найдены исполняемый файл или скрипты Payload'
    exit 1
fi
if ! verify_bundle "$STAGE_APP"; then
    zm_err 'Проверка подписи или архитектур нового приложения не пройдена'
    exit 1
fi

I=0
while /bin/kill -0 "$APP_PID" >/dev/null 2>&1; do
    I=$((I + 1))
    [ "$I" -le 300 ] || exit 1
    /bin/sleep 0.1
done

PARENT=$(/usr/bin/dirname "$TARGET_APP")
BACKUP="$PARENT/.ZapretMac2.app.update-$$"
OWNER=$(/usr/bin/stat -f %u "$TARGET_APP")
GROUP=$(/usr/bin/stat -f %g "$TARGET_APP")
ERROR_FILE="$DATA_ROOT/update-error"

# Первый mv: с этого момента любая ошибка откатывается через trap EXIT.
trap on_exit_rollback EXIT
/bin/mv "$TARGET_APP" "$BACKUP"
/usr/bin/ditto "$STAGE_APP" "$TARGET_APP"
/usr/sbin/chown -R "$OWNER:$GROUP" "$TARGET_APP"
if ! verify_bundle "$TARGET_APP"; then
    zm_err 'Проверка установленного приложения не пройдена, выполняется откат'
    exit 1
fi
/bin/rm -rf "$BACKUP"
# Замена завершена: откат больше не нужен (trap сбрасывается, остаётся только очистка).
trap on_exit_cleanup EXIT

zm_rm_user_file "$USER_UID" "$ERROR_FILE"
if [ "$WAS_RUNNING" = 1 ]; then
    if ! /bin/sh "$STAGE_PAYLOAD/install.sh" "$DATA_ROOT" "$USER_UID"; then
        printf '%s\n' 'Приложение обновлено, но не удалось перезапустить Zapret. Запустите его из меню ещё раз.' | zm_write_user_file "$USER_UID" "$ERROR_FILE" || true
    fi
fi
reopen || true
exit 0
