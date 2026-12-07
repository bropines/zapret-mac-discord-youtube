#!/bin/sh
# Записывает или снимает блок ZapretMac 2 в /etc/hosts.
#
#   update-hosts.sh apply DATA_ROOT USER_UID   — записать то, что пользователь подтвердил
#   update-hosts.sh remove                     — снять блок
#
# Блок нужен там, где блокировка адресная и десинхронизация бессильна: имя
# указывается на другой узел того же CDN (см. hosts-candidates.tsv).
#
# Что именно писать, решает пользователь в окне «Файл hosts…»: приложение проверяет
# адреса, показывает готовый текст и кладёт подтверждённые строки в
# DATA_ROOT/hosts-pending.txt. Здесь этот файл читается от имени пользователя и
# проверяется заново: пройдёт только пара «имя — адрес», которая есть в
# hosts-candidates.tsv. Так подменённый или устаревший файл не уведёт чужой домен.
#
# Всё за пределами маркеров блока не трогается; прежний /etc/hosts сохраняется рядом.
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

ACTION=${1-}
BEGIN='# >>> ZapretMac 2 hosts (managed automatically) >>>'
END='# <<< ZapretMac 2 hosts <<<'
HOSTS=/etc/hosts
BACKUP=/etc/hosts.zapretmac2.bak
TABLE="$SELF_DIR/hosts-candidates.tsv"
ZM_HOSTS_MAX_LINES=200
ZM_HOSTS_MAX_BYTES=16384

# Пишет /etc/hosts целиком: текущий файл без нашего блока, затем блок из $1
# (пустой файл — просто снять блок). Замена атомарная, через временный файл на том
# же томе; прежний файл остаётся в $BACKUP.
zm_hosts_write() {
    _zm_hw_block=$1
    if [ ! -f "$HOSTS" ]; then
        zm_err 'Файл /etc/hosts не найден'
        return 1
    fi
    if [ -L "$HOSTS" ]; then
        zm_err '/etc/hosts является символической ссылкой, запись отменена'
        return 1
    fi
    if ! _zm_hw_tmp=$(/usr/bin/mktemp /etc/.hosts.zapretmac2.XXXXXX); then
        zm_err 'Не удалось создать временный файл в /etc'
        return 1
    fi
    {
        /usr/bin/awk -v b="$BEGIN" -v e="$END" '
            $0 == b { skip = 1; next }
            $0 == e { skip = 0; next }
            !skip { print }
        ' "$HOSTS"
        if [ -s "$_zm_hw_block" ]; then
            printf '%s\n' "$BEGIN"
            /bin/cat "$_zm_hw_block"
            printf '%s\n' "$END"
        fi
    } > "$_zm_hw_tmp" || {
        /bin/rm -f "$_zm_hw_tmp"
        zm_err 'Не удалось собрать новый /etc/hosts'
        return 1
    }
    /bin/cp -p "$HOSTS" "$BACKUP" 2>/dev/null || true
    /usr/sbin/chown root:wheel "$_zm_hw_tmp"
    /bin/chmod 644 "$_zm_hw_tmp"
    /bin/mv -f "$_zm_hw_tmp" "$HOSTS" || {
        /bin/rm -f "$_zm_hw_tmp"
        zm_err 'Не удалось заменить /etc/hosts'
        return 1
    }
    # Без сброса кэша новые адреса подхватятся не сразу.
    /usr/bin/dscacheutil -flushcache >/dev/null 2>&1 || true
    /usr/bin/killall -HUP mDNSResponder >/dev/null 2>&1 || true
    return 0
}

case "$ACTION" in
    remove)
        _zm_empty=$(/usr/bin/mktemp "${ZM_TMPDIR:-/var/run}/zapret-macos2.hosts-empty.XXXXXX") || exit 1
        zm_hosts_write "$_zm_empty"
        STATUS=$?
        /bin/rm -f "$_zm_empty"
        exit $STATUS
        ;;
    apply) ;;
    *)
        zm_err 'Использование: update-hosts.sh apply DATA_ROOT USER_UID | remove'
        exit 1
        ;;
esac

if [ "$#" -ne 3 ]; then
    zm_err 'Использование: update-hosts.sh apply DATA_ROOT USER_UID'
    exit 1
fi
DATA_ROOT=$2
USER_UID=$3
zm_validate_data_root "$DATA_ROOT" "$USER_UID" || exit 1
if [ ! -f "$TABLE" ]; then
    zm_err 'Таблица адресов hosts-candidates.tsv не найдена'
    exit 1
fi

PENDING=$(/usr/bin/mktemp "${ZM_TMPDIR:-/var/run}/zapret-macos2.hosts-pending.XXXXXX") || exit 1
trap '/bin/rm -f "$PENDING" "$PENDING.ok"' EXIT
if ! zm_read_user_file "$USER_UID" "$DATA_ROOT/hosts-pending.txt" "$ZM_HOSTS_MAX_BYTES" > "$PENDING"; then
    zm_err 'Не удалось прочитать подтверждённый список (hosts-pending.txt)'
    exit 1
fi

# Проверка: только строки "адрес имя", только пары из таблицы, без дубликатов,
# не больше ZM_HOSTS_MAX_LINES строк. Любая непонятная строка — отказ целиком:
# частично записанный блок хуже, чем незаписанный.
if ! /usr/bin/awk -v max="$ZM_HOSTS_MAX_LINES" '
    BEGIN { FS = "\t" }
    FILENAME == ARGV[1] {
        if ($0 ~ /^[ \t]*#/ || $0 ~ /^[ \t]*$/) next
        n = split($2, hosts, " ")
        m = split($3, ips, " ")
        for (i = 1; i <= n; i++)
            for (j = 1; j <= m; j++)
                allowed[ips[j] " " hosts[i]] = 1
        next
    }
    {
        line = $0
        sub(/\r$/, "", line)
        if (line ~ /^[ \t]*$/) next
        count++
        if (count > max) { print "слишком много строк" > "/dev/stderr"; bad = 1; exit }
        if (line !~ /^[0-9a-fA-F.:]+ [0-9A-Za-z._-]+$/) {
            printf "недопустимая строка: %s\n", line > "/dev/stderr"
            bad = 1
            exit
        }
        if (!(line in allowed)) {
            printf "пара отсутствует в таблице адресов: %s\n", line > "/dev/stderr"
            bad = 1
            exit
        }
        if (line in seen) next
        seen[line] = 1
        print line
    }
    END { if (bad || count == 0) exit 1 }
' "$TABLE" "$PENDING" > "$PENDING.ok"; then
    zm_err 'Подтверждённый список не прошёл проверку, /etc/hosts не изменён'
    exit 1
fi

zm_hosts_write "$PENDING.ok" || exit 1
zm_rm_user_file "$USER_UID" "$DATA_ROOT/hosts-pending.txt"
exit 0
