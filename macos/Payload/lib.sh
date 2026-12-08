# ZapretMac: общие функции для скриптов, выполняемых от root.
#
# Файл НЕ исполняется напрямую: его подключает блок zm-bootstrap каждого входного
# скрипта (`. "$SELF_DIR/lib.sh"`) только после проверки, что каталог скрипта и сам
# скрипт принадлежат root и недоступны на запись группе и остальным.
#
# Правила:
#   * root никогда не пишет, не chown-ит и не усекает пути внутри пользовательского
#     DATA_ROOT; запись туда выполняется от имени пользователя (zm_write_user_file);
#   * root не открывает пользовательские файлы напрямую: содержимое читается через
#     `sudo -u "#UID"` (zm_read_user_file), чтобы подложенные ссылки не сработали;
#   * чистые функции (проверка строк, фильтры списков) отделены от функций, вызывающих
#     команды root, — их можно тестировать на фикстурах. Команды, которые обращаются
#     к системе (zm_lookup_home, zm_stat_owner, zm_read_user_file, zm_root_own),
#     вынесены в маленькие функции и подменяются в тестах.
#
# Функции не используют `local` и не завязаны на set -e/-u вызывающего скрипта.

PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 022

ZM_LABEL=io.github.flowseal.zapretmac2
ZM_BASE='/Library/Application Support/ZapretMac2'
ZM_STATE="$ZM_BASE/state"
ZM_PLIST=/Library/LaunchDaemons/io.github.flowseal.zapretmac2.plist
ZM_ANCHOR=com.apple/zapret-macos2
ZM_TOKEN_FILE=/var/run/zapret-macos2.pf-token
ZM_KEEPINIT_FILE=/var/db/zapret-macos2.keepinit

# Идентификаторы старой службы (ZapretMac 1.x, ядро zapret v1). У версии 2 все свои:
# метка LaunchDaemon, каталог службы, якорь pf, интерфейс utun и имя процесса движка, —
# поэтому установка одной больше не затирает другую. Но перехватывать один и тот же
# трафик они не могут: pf берёт первое правило quick, а дочерние якоря com.apple/*
# разбираются по алфавиту, так что "zapret-macos" окажется раньше "zapret-macos2" и
# соединения уйдут в чужой движок. Поэтому установка отказывается идти, пока старая
# служба активна, а запуск пишет об этом в журнал.
ZM_LEGACY_LABEL=io.github.flowseal.zapretmac
ZM_LEGACY_PLIST=/Library/LaunchDaemons/io.github.flowseal.zapretmac.plist
ZM_LEGACY_ANCHOR=com.apple/zapret-macos
ZM_LEGACY_ENGINE=utunws
ZM_LEGACY_HINT='Обнаружена старая служба ZapretMac 1.x. Выйдите из старого приложения и удалите его службу (пункт «Удалить службу…» в его меню), затем повторите.'

# Активна ли старая служба: запущен её движок, загружен её LaunchDaemon или в её якоре
# pf остались правила перехвата.
zm_legacy_active() {
    /usr/bin/pgrep -x "$ZM_LEGACY_ENGINE" >/dev/null 2>&1 && return 0
    /bin/launchctl print "system/$ZM_LEGACY_LABEL" >/dev/null 2>&1 && return 0
    /sbin/pfctl -a "$ZM_LEGACY_ANCHOR" -sr 2>/dev/null | /usr/bin/grep -q route-to && return 0
    return 1
}

ZM_LIST_NAMES='list-general.txt list-general-user.txt list-google.txt list-exclude.txt list-exclude-user.txt ipset-all.txt ipset-exclude.txt ipset-exclude-user.txt'

# Каталог Lua-скриптов движка (zapret2). Стратегии ссылаются на него через @LUA@.
ZM_LUA_DIR="$ZM_BASE/lua"

# Режимы YouTube WS (профиль wssize для googlevideo, см. zm_ytws_* ниже).
ZM_YTWS_MODES='disabled ws-disorder ws-disorder2 ws-fake'
ZM_YTWS_DEFAULT=ws-disorder

# ---------------------------------------------------------------------------
# Сообщения
# ---------------------------------------------------------------------------

zm_err() {
    printf '%s\n' "$*" >&2
}

# ---------------------------------------------------------------------------
# Проверка путей и идентификаторов (чистые функции)
# ---------------------------------------------------------------------------

# Абсолютный путь без управляющих символов (включая перевод строки), без компонентов
# "." и "..", без "//". Символы вроде пробела, скобок и кириллицы здесь допустимы.
zm_path_sane() {
    case "${1-}" in
        /*) ;;
        *) return 1 ;;
    esac
    case "$1" in
        *//*|*/../*|*/..|*/./*|*/.) return 1 ;;
    esac
    _zm_ps_orig=$(printf '%s' "$1"; printf x)
    _zm_ps_clean=$(printf '%s' "$1" | LC_ALL=C /usr/bin/tr -d '\000-\037\177'; printf x)
    [ "$_zm_ps_orig" = "$_zm_ps_clean" ]
}

# Строгая проверка DATA_ROOT как строки: путь "здравого смысла" без оболочечных,
# XML- и plist-метасимволов и без завершающего "/". Не-ASCII символы (кириллица в
# имени пользователя) разрешены.
zm_data_root_string_ok() {
    zm_path_sane "${1-}" || return 1
    case "$1" in
        */) return 1 ;;
        *'&'*|*'<'*|*'>'*|*'"'*|*"'"*|*'`'*|*'\'*|*'|'*|*';'*|*'$'*|*'('*|*')'*|*'*'*|*'?'*|*'['*|*']'*|*'{'*|*'}'*|*'!'*) return 1 ;;
    esac
    return 0
}

# UID: только цифры без ведущих нулей, не короче 500 (никогда root и системные).
zm_uid_ok() {
    case "${1-}" in
        ''|0*|*[!0-9]*) return 1 ;;
    esac
    [ "${#1}" -le 10 ] || return 1
    [ "$1" -ge 500 ]
}

# stdin: вывод `dscl . -read /Users/NAME NFSHomeDirectory`; stdout: домашний каталог.
# Поддерживает однострочный ("NFSHomeDirectory: /Users/x") и двухстрочный формат.
zm_parse_dscl_home() {
    LC_ALL=C /usr/bin/awk '
        /^NFSHomeDirectory:/ {
            v = $0
            sub(/^NFSHomeDirectory:[ \t]*/, "", v)
            if (v != "") { print v; found = 1; exit }
            want = 1
            next
        }
        want {
            v = $0
            sub(/^[ \t]+/, "", v)
            print v
            found = 1
            exit
        }
        END { if (!found) exit 1 }
    '
}

# ---------------------------------------------------------------------------
# Обращения к системе, подменяемые в тестах
# ---------------------------------------------------------------------------

# UID -> домашний каталог из каталога пользователей (id + dscl).
zm_lookup_home() {
    _zm_lh_name=$(/usr/bin/id -nu "$1" 2>/dev/null) || return 1
    case "$_zm_lh_name" in
        ''|*/*|.|..) return 1 ;;
    esac
    [ "$(/usr/bin/id -u "$_zm_lh_name" 2>/dev/null)" = "$1" ] || return 1
    _zm_lh_home=$(/usr/bin/dscl /Search -read "/Users/$_zm_lh_name" NFSHomeDirectory 2>/dev/null | zm_parse_dscl_home) || return 1
    _zm_lh_home=${_zm_lh_home%/}
    [ -n "$_zm_lh_home" ] || return 1
    printf '%s\n' "$_zm_lh_home"
}

zm_stat_owner() {
    /usr/bin/stat -f %u -- "$1"
}

zm_root_own() {
    /usr/sbin/chown root:wheel "$@"
}

# Каталог существует, не является символической ссылкой и принадлежит UID.
zm_check_dir_owned() {
    if [ -L "$1" ]; then return 1; fi
    if [ ! -d "$1" ]; then return 1; fi
    [ "$(zm_stat_owner "$1" 2>/dev/null)" = "$2" ]
}

# ---------------------------------------------------------------------------
# Проверка DATA_ROOT
# ---------------------------------------------------------------------------

# zm_validate_data_root DATA_ROOT UID
# Возвращает 0 только если DATA_ROOT — ровно "<домашний каталог UID>/Library/Application
# Support/ZapretMac2", а сам каталог и lists/ — настоящие каталоги этого пользователя.
zm_validate_data_root() {
    _zm_vd_root=${1-}
    _zm_vd_uid=${2-}
    if ! zm_data_root_string_ok "$_zm_vd_root"; then
        zm_err 'Недопустимый путь к данным пользователя'
        return 1
    fi
    if ! zm_uid_ok "$_zm_vd_uid"; then
        zm_err 'Недопустимый идентификатор пользователя'
        return 1
    fi
    if ! _zm_vd_home=$(zm_lookup_home "$_zm_vd_uid"); then
        zm_err 'Не удалось определить домашний каталог пользователя'
        return 1
    fi
    if [ "$_zm_vd_root" != "$_zm_vd_home/Library/Application Support/ZapretMac2" ]; then
        zm_err 'Путь к данным не совпадает с домашним каталогом пользователя'
        return 1
    fi
    if ! zm_check_dir_owned "$_zm_vd_root" "$_zm_vd_uid"; then
        zm_err 'Каталог данных пользователя отсутствует, является ссылкой или принадлежит другому пользователю'
        return 1
    fi
    if ! zm_check_dir_owned "$_zm_vd_root/lists" "$_zm_vd_uid"; then
        zm_err 'Каталог списков отсутствует, является ссылкой или принадлежит другому пользователю'
        return 1
    fi
    return 0
}

# Проверка формы аргументов update-app.sh (без обращений к системе).
# zm_update_args_ok NEW_APP TARGET_APP APP_PID WORK_ROOT WAS_RUNNING DATA_ROOT USER_UID USER_GID
zm_update_args_ok() {
    [ "$#" -eq 8 ] || return 1
    for _zm_ua_p in "$1" "$2" "$4"; do
        zm_path_sane "$_zm_ua_p" || return 1
        case "$_zm_ua_p" in
            *:*) return 1 ;;
        esac
    done
    zm_data_root_string_ok "$6" || return 1
    case "$6" in
        *:*) return 1 ;;
    esac
    case "$1:$2:$4:$6" in
        "$4"/extracted/ZapretMac2.app:*.app:*/ZapretMac2-Update-*:/Users/*/'Library/Application Support/ZapretMac2') ;;
        *) return 1 ;;
    esac
    case "$3:$7:$8" in
        *[!0-9:]*) return 1 ;;
    esac
    case "$3" in ''|*[!0-9]*) return 1 ;; esac
    case "$8" in ''|*[!0-9]*) return 1 ;; esac
    zm_uid_ok "$7" || return 1
    case "$5" in
        0|1) ;;
        *) return 1 ;;
    esac
    return 0
}

# ---------------------------------------------------------------------------
# Работа от имени пользователя: root не следует пользовательским ссылкам
# ---------------------------------------------------------------------------

# zm_as_user UID КОМАНДА...
zm_as_user() {
    _zm_au_uid=$1
    shift
    /usr/bin/sudo -n -u "#$_zm_au_uid" -H "$@"
}

# zm_read_user_file UID FILE LIMIT_BYTES
# Печатает не более LIMIT_BYTES байт обычного файла. Коды: 2 — файла нет,
# 3 — ссылка или не обычный файл.
zm_read_user_file() {
    zm_as_user "$1" /bin/sh -c '
        if [ -L "$1" ]; then exit 3; fi
        if [ ! -e "$1" ]; then exit 2; fi
        if [ ! -f "$1" ]; then exit 3; fi
        exec /usr/bin/head -c "$2" -- "$1"
    ' zm-read "$2" "$3"
}

# zm_write_user_file UID FILE  (данные со stdin; запись выполняет пользователь)
zm_write_user_file() {
    zm_as_user "$1" /usr/bin/tee -- "$2" >/dev/null
}

zm_rm_user_file() {
    zm_as_user "$1" /bin/rm -f -- "$2" >/dev/null 2>&1 || true
}

# zm_read_user_state DATA_ROOT UID NAME -> первое слово файла без пробелов (до 256 байт);
# при любой ошибке печатает пустую строку и возвращает 0.
zm_read_user_state() {
    zm_read_user_file "$2" "$1/$3" 256 2>/dev/null | /usr/bin/tr -d '[:space:]' || true
}

# ---------------------------------------------------------------------------
# Фильтры списков (чистые: stdin -> stdout)
# ---------------------------------------------------------------------------

# Допустимые размеры и тип по имени файла.
zm_list_kind() {
    case "${1-}" in
        list-*.txt) echo host ;;
        ipset-*.txt) echo ip ;;
        *) return 1 ;;
    esac
}

zm_list_cap() {
    case "${1-}" in
        ipset-all.txt) echo 3145728 ;;
        *) echo 524288 ;;
    esac
}

zm_size_ok() {
    case "${1-}" in
        ''|*[!0-9]*) return 1 ;;
    esac
    case "${2-}" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "${#1}" -le 12 ] || return 1
    [ "$1" -le "$2" ]
}

# zm_filter_hostlist COUNTFILE LABEL
# Оставляет пустые строки, комментарии "#" (до 200 символов) и записи
# ^?[A-Za-z0-9_*][A-Za-z0-9_.*-]* (до 253 символов; ведущий "^" — маркер точного
# хоста, его понимает движок: HOSTLIST_POOL_FLAG_STRICT_MATCH в nfq/hostlist.c).
# Лишние пробелы по краям и BOM срезаются. Число отброшенных строк пишется в COUNTFILE,
# первые 5 отброшенных строк — в stderr.
zm_filter_hostlist() {
    LC_ALL=C /usr/bin/awk -v countfile="$1" -v label="$2" '
        function sample(s) {
            s = substr(s, 1, 60)
            gsub(/[^ -~]/, "?", s)
            return s
        }
        {
            line = $0
            if (NR == 1 && substr(line, 1, 3) == sprintf("%c%c%c", 239, 187, 191)) line = substr(line, 4)
            sub(/^[ \t]+/, "", line)
            sub(/[ \t]+$/, "", line)
            if (line == "") { print ""; next }
            if (substr(line, 1, 1) == "#") { print substr(line, 1, 200); next }
            if (length(line) <= 253 && line ~ /^\^?[A-Za-z0-9_*][A-Za-z0-9_.*-]*$/) { print line; next }
            dropped++
            if (dropped <= 5) printf "%s: строка %d отброшена: %s\n", label, NR, sample(line) > "/dev/stderr"
        }
        END { print dropped + 0 > countfile }
    '
}

# zm_filter_ipset COUNTFILE LABEL
# Оставляет только корректные IPv4/IPv6 адреса с необязательным /префиксом. Пустые
# строки и "#"-комментарии молча пропускаются (в результат не попадают).
zm_filter_ipset() {
    LC_ALL=C /usr/bin/awk -v countfile="$1" -v label="$2" '
        function sample(s) {
            s = substr(s, 1, 60)
            gsub(/[^ -~]/, "?", s)
            return s
        }
        function is_v4(a,   p, i) {
            if (a !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) return 0
            split(a, p, ".")
            for (i = 1; i <= 4; i++) {
                if (length(p[i]) > 3) return 0
                if (length(p[i]) > 1 && substr(p[i], 1, 1) == "0") return 0
                if (p[i] + 0 > 255) return 0
            }
            return 1
        }
        function hextets(s, allow4,   c, i, n, g, parts) {
            if (s == "") return 0
            c = split(s, parts, ":")
            n = 0
            for (i = 1; i <= c; i++) {
                g = parts[i]
                if (g == "") return -1
                if (index(g, ".")) {
                    if (!(i == c && allow4 && is_v4(g))) return -1
                    n += 2
                } else {
                    if (length(g) > 4 || g !~ /^[0-9A-Fa-f]+$/) return -1
                    n++
                }
            }
            return n
        }
        function is_v6(a,   p, l, r, nl, nr) {
            if (a !~ /^[0-9A-Fa-f:.]+$/) return 0
            p = index(a, "::")
            if (p) {
                l = substr(a, 1, p - 1)
                r = substr(a, p + 2)
                if (index(r, "::") || substr(r, 1, 1) == ":") return 0
                nl = hextets(l, 0)
                nr = hextets(r, 1)
                if (nl < 0 || nr < 0) return 0
                return (nl + nr <= 7)
            }
            return (hextets(a, 1) == 8)
        }
        {
            line = $0
            if (NR == 1 && substr(line, 1, 3) == sprintf("%c%c%c", 239, 187, 191)) line = substr(line, 4)
            sub(/^[ \t]+/, "", line)
            sub(/[ \t]+$/, "", line)
            if (line == "" || substr(line, 1, 1) == "#") next
            addr = line
            pfx = ""
            has = index(line, "/")
            ok = 0
            if (has) {
                addr = substr(line, 1, has - 1)
                pfx = substr(line, has + 1)
                if (pfx !~ /^[0-9]+$/ || length(pfx) > 3 || (length(pfx) > 1 && substr(pfx, 1, 1) == "0")) addr = ""
            }
            if (addr != "" && length(line) <= 64) {
                if (is_v4(addr)) ok = (!has || pfx + 0 <= 32)
                else if (index(addr, ":") && is_v6(addr)) ok = (!has || pfx + 0 <= 128)
            }
            if (ok) { print line; next }
            dropped++
            if (dropped <= 5) printf "%s: строка %d отброшена: %s\n", label, NR, sample(line) > "/dev/stderr"
        }
        END { print dropped + 0 > countfile }
    '
}

# zm_filter_list KIND COUNTFILE LABEL  (KIND: host|ip)
zm_filter_list() {
    case "${1-}" in
        host) zm_filter_hostlist "$2" "$3" ;;
        ip) zm_filter_ipset "$2" "$3" ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# Установка пользовательских списков в root-каталог
# ---------------------------------------------------------------------------

# zm__prepare_list SRC UID NAME WORK  -> готовый файл WORK/NAME.out
zm__prepare_list() {
    _zm_pl_src=$1
    _zm_pl_uid=$2
    _zm_pl_name=$3
    _zm_pl_work=$4
    if ! _zm_pl_kind=$(zm_list_kind "$_zm_pl_name"); then
        zm_err "Внутренняя ошибка: неизвестный список $_zm_pl_name"
        return 1
    fi
    _zm_pl_cap=$(zm_list_cap "$_zm_pl_name")
    _zm_pl_rc=0
    zm_read_user_file "$_zm_pl_uid" "$_zm_pl_src" "$((_zm_pl_cap + 1))" >"$_zm_pl_work/$_zm_pl_name.raw" 2>/dev/null || _zm_pl_rc=$?
    case "$_zm_pl_rc" in
        0) ;;
        2) zm_err "Файл списка не найден: $_zm_pl_name"; return 1 ;;
        3) zm_err "Файл списка должен быть обычным файлом, а не ссылкой: $_zm_pl_name"; return 1 ;;
        *) zm_err "Не удалось прочитать файл списка: $_zm_pl_name"; return 1 ;;
    esac
    _zm_pl_size=$(/usr/bin/wc -c <"$_zm_pl_work/$_zm_pl_name.raw" | /usr/bin/tr -d ' ')
    if ! zm_size_ok "$_zm_pl_size" "$_zm_pl_cap"; then
        zm_err "Файл списка слишком большой (максимум $((_zm_pl_cap / 1024)) КБ): $_zm_pl_name"
        return 1
    fi
    if ! LC_ALL=C /usr/bin/tr -d '\000\r' <"$_zm_pl_work/$_zm_pl_name.raw" \
        | zm_filter_list "$_zm_pl_kind" "$_zm_pl_work/$_zm_pl_name.count" "$_zm_pl_name" >"$_zm_pl_work/$_zm_pl_name.out"; then
        zm_err "Не удалось обработать файл списка: $_zm_pl_name"
        return 1
    fi
    _zm_pl_dropped=$(/bin/cat "$_zm_pl_work/$_zm_pl_name.count" 2>/dev/null || echo 0)
    case "$_zm_pl_dropped" in
        ''|0|*[!0-9]*) ;;
        *) zm_err "Предупреждение: в $_zm_pl_name отброшено строк с недопустимым содержимым: $_zm_pl_dropped" ;;
    esac
    /bin/rm -f "$_zm_pl_work/$_zm_pl_name.raw" "$_zm_pl_work/$_zm_pl_name.count"
    return 0
}

# zm_install_user_lists DATA_ROOT UID DEST_DIR
# Копирует 8 управляемых списков из DATA_ROOT/lists в root-каталог DEST_DIR:
# чтение от имени пользователя, ограничение размера, фильтрация строк, атомарная
# установка (временный файл рядом с целью, 0644, mv). Если хотя бы один обязательный
# файл отсутствует/слишком большой/не обычный — ничего не устанавливается (код 1).
# Отдельные некорректные строки отбрасываются с предупреждением в stderr.
zm_install_user_lists() {
    _zm_ul_root=${1-}
    _zm_ul_uid=${2-}
    _zm_ul_dest=${3-}
    if [ -z "$_zm_ul_root" ] || [ -z "$_zm_ul_dest" ]; then
        zm_err 'Внутренняя ошибка: не указан каталог списков'
        return 1
    fi
    if ! zm_uid_ok "$_zm_ul_uid"; then
        zm_err 'Недопустимый идентификатор пользователя'
        return 1
    fi
    if [ -L "$_zm_ul_root" ] || [ -L "$_zm_ul_root/lists" ] || [ ! -d "$_zm_ul_root/lists" ]; then
        zm_err 'Каталог списков отсутствует или является символической ссылкой'
        return 1
    fi
    /bin/mkdir -p "$_zm_ul_dest" || return 1
    zm_root_own "$_zm_ul_dest" || return 1
    /bin/chmod 755 "$_zm_ul_dest" || return 1
    # Остатки прерванных запусков (старше часа); чужие активные каталоги не трогаем.
    /usr/bin/find "$_zm_ul_dest" -maxdepth 1 -name '.zm-work.*' -mmin +60 -exec /bin/rm -rf {} + >/dev/null 2>&1 || true
    if ! _zm_ul_work=$(/usr/bin/mktemp -d "$_zm_ul_dest/.zm-work.XXXXXX"); then
        zm_err 'Не удалось создать временный каталог для списков'
        return 1
    fi
    _zm_ul_rc=0
    for _zm_ul_name in $ZM_LIST_NAMES; do
        if ! zm__prepare_list "$_zm_ul_root/lists/$_zm_ul_name" "$_zm_ul_uid" "$_zm_ul_name" "$_zm_ul_work"; then
            _zm_ul_rc=1
            break
        fi
    done
    if [ "$_zm_ul_rc" -eq 0 ]; then
        for _zm_ul_name in $ZM_LIST_NAMES; do
            if ! { /bin/chmod 644 "$_zm_ul_work/$_zm_ul_name.out" \
                && zm_root_own "$_zm_ul_work/$_zm_ul_name.out" \
                && /bin/mv -f "$_zm_ul_work/$_zm_ul_name.out" "$_zm_ul_dest/$_zm_ul_name"; }; then
                zm_err "Не удалось установить список: $_zm_ul_name"
                _zm_ul_rc=1
                break
            fi
        done
    fi
    /bin/rm -rf "$_zm_ul_work"
    return "$_zm_ul_rc"
}

# ---------------------------------------------------------------------------
# plist LaunchDaemon без sed
# ---------------------------------------------------------------------------

# zm_render_plist TEMPLATE DATA_ROOT -> stdout
# Подставляет DATA_ROOT вместо @DATA_ROOT@ (однократно, без повторного разбора
# подставленного текста) с XML-экранированием & < >.
zm_render_plist() {
    [ -f "${1-}" ] && [ -n "${2-}" ] || return 1
    ZM_RENDER_VALUE=$2 LC_ALL=C /usr/bin/awk '
        function esc(s,   o, i, c) {
            o = ""
            for (i = 1; i <= length(s); i++) {
                c = substr(s, i, 1)
                if (c == "&") o = o "&amp;"
                else if (c == "<") o = o "&lt;"
                else if (c == ">") o = o "&gt;"
                else o = o c
            }
            return o
        }
        BEGIN { v = esc(ENVIRON["ZM_RENDER_VALUE"]); tok = "@DATA_ROOT@" }
        {
            out = ""
            rest = $0
            while ((i = index(rest, tok)) > 0) {
                out = out substr(rest, 1, i - 1) v
                rest = substr(rest, i + length(tok))
            }
            print out rest
        }
    ' "$1"
}

# ---------------------------------------------------------------------------
# pf / sysctl / сервис (общие для stop.sh, uninstall.sh, run.sh, watchdog.sh)
# ---------------------------------------------------------------------------

zm_clear_intercept() {
    /sbin/pfctl -a "$ZM_ANCHOR" -F all >/dev/null 2>&1 || true
}

zm_release_pf_token() {
    if [ -s "$ZM_TOKEN_FILE" ]; then
        _zm_rt_token=$(/bin/cat "$ZM_TOKEN_FILE" 2>/dev/null || true)
        if [ -n "$_zm_rt_token" ]; then /sbin/pfctl -X "$_zm_rt_token" >/dev/null 2>&1 || true; fi
        /bin/rm -f "$ZM_TOKEN_FILE"
    fi
}

zm_restore_keepinit() {
    if [ -s "$ZM_KEEPINIT_FILE" ]; then
        _zm_rk_value=$(/bin/cat "$ZM_KEEPINIT_FILE" 2>/dev/null || true)
        case "$_zm_rk_value" in
            *[!0-9]*|'') ;;
            *) /usr/sbin/sysctl -w "net.inet.tcp.keepinit=$_zm_rk_value" >/dev/null 2>&1 || true ;;
        esac
        /bin/rm -f "$ZM_KEEPINIT_FILE"
    fi
}

# Остановка сервиса: ровно то, что делал stop.sh. Никогда не завершается ошибкой.
zm_stop_service() {
    /bin/launchctl disable "system/$ZM_LABEL" >/dev/null 2>&1 || true
    /bin/launchctl bootout "system/$ZM_LABEL" >/dev/null 2>&1 || true
    zm_clear_intercept
    /usr/bin/pkill -9 -x utunws2 >/dev/null 2>&1 || true
    zm_release_pf_token
    zm_restore_keepinit
    return 0
}

# Каталог состояния, принадлежащий root: прогресс и отчёт теста стратегий.
zm_ensure_state_dir() {
    /bin/mkdir -p "$ZM_STATE" || return 1
    zm_root_own "$ZM_BASE" "$ZM_STATE" || return 1
    /bin/chmod 755 "$ZM_BASE" "$ZM_STATE" || return 1
}

# ---------------------------------------------------------------------------
# Временные stage-каталоги (/var/db/zapretmac-stage.XXXXXX)
# ---------------------------------------------------------------------------

# Путь вида /var/db/zapretmac-stage.<буквы/цифры> (или /private/var/db/...).
zm_stage_dir_ok() {
    case "${1-}" in
        /var/db/zapretmac-stage.*) _zm_sd_suffix=${1#/var/db/zapretmac-stage.} ;;
        /private/var/db/zapretmac-stage.*) _zm_sd_suffix=${1#/private/var/db/zapretmac-stage.} ;;
        *) return 1 ;;
    esac
    case "$_zm_sd_suffix" in
        ''|*[!A-Za-z0-9]*) return 1 ;;
    esac
    return 0
}

# Удаляет stage-каталог, только если путь подходит под шаблон, это настоящий каталог
# (не ссылка) и он принадлежит root. Иначе ничего не делает.
zm_remove_stage_dir() {
    zm_stage_dir_ok "${1-}" || return 0
    if [ -L "$1" ] || [ ! -d "$1" ]; then return 0; fi
    [ "$(/usr/bin/stat -f %u -- "$1" 2>/dev/null)" = 0 ] || return 0
    /bin/rm -rf -- "$1" >/dev/null 2>&1 || true
    return 0
}

# ---------------------------------------------------------------------------
# Правила pf (чистая функция)
# ---------------------------------------------------------------------------

# zm_render_pf_rules ROOT_MODE -> правила якоря com.apple/zapret-macos2 в stdout.
# ROOT_MODE=0 (по умолчанию): трафик процессов root не перенаправляется (user { >root }).
# ROOT_MODE=1: перенаправляется и трафик root.
# Адреса назначения из таблицы zm_local (loopback, локальные сети, link-local, multicast,
# CGNAT Tailscale 100.64.0.0/10, broadcast) движку не отдаются.
# ---------------------------------------------------------------------------
# YouTube WS
# ---------------------------------------------------------------------------
# Отдельный профиль для googlevideo.com: клиент объявляет окно TCP в 1 байт, сервер
# отдаёт видео мелкими сегментами, и DPI не видит целого ответа. Режим задаёт, что
# делать с самим ClientHello.
#
# Профили с --in-range работают только по входящим пакетам. На macOS pf заворачивает
# в utun лишь исходящий трафик, поэтому wssize_first_retry и wssize_compensate не
# срабатывают; действующая часть (wssize на --in-range=x, то есть по исходящим) —
# работает. Параметры оставлены как в Windows-сборке, чтобы не расходиться с ней.

zm_ytws_mode_ok() {
    for _zm_yw_m in $ZM_YTWS_MODES; do
        [ "${1-}" = "$_zm_yw_m" ] && return 0
    done
    return 1
}

# zm_ytws_actions MODE -> строки --lua-desync для ClientHello, по одной на строку
zm_ytws_actions() {
    case "${1-}" in
        ws-fake)
            printf '%s\n' \
                '--lua-desync=fake:blob=gz:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=5' \
                '--lua-desync=multidisorder:pos=1,midsld:ip_id=zero'
            ;;
        ws-disorder)
            printf '%s\n' '--lua-desync=multidisorder:pos=1,midsld-1:ip_id=zero'
            ;;
        ws-disorder2)
            printf '%s\n' '--lua-desync=multidisorder:pos=1,sld+2,midsld+2,endhost-3:ip_id=zero'
            ;;
    esac
}

# zm_ytws_options MODE -> глобальные параметры (подставляются вместо @YTWS_OPTIONS@)
zm_ytws_options() {
    zm_ytws_mode_ok "${1-}" || return 0
    [ "${1-}" = disabled ] && return 0
    printf '%s\n' \
        '--ipcache-hostname=1' \
        "--lua-init=@\"$ZM_LUA_DIR/wssize-compensate.lua\"" \
        "--lua-init=@\"$ZM_LUA_DIR/wssize-retry.lua\""
    # режим ws-fake собирает фейк из нулевого блоба
    [ "${1-}" = ws-fake ] && printf '%s\n' '--blob=gz:0x00000000'
    return 0
}

# zm_ytws_profile MODE -> профиль googlevideo + --new (вместо @YTWS_PROFILE@)
zm_ytws_profile() {
    zm_ytws_mode_ok "${1-}" || return 0
    [ "${1-}" = disabled ] && return 0
    printf '%s\n' \
        '--name=GooglevideoWS' \
        '--filter-tcp=443' \
        '--hostlist-domains=googlevideo.com' \
        '--payload=all' \
        '--in-range=-s1' \
        '--lua-desync=wssize_first_retry' \
        '--lua-desync=wssize_compensate' \
        '--in-range=x' \
        '--lua-desync=wssize:wsize=1:scale=1' \
        '--payload=tls_client_hello'
    zm_ytws_actions "$1"
    printf '%s\n' '--new'
    return 0
}

# ---------------------------------------------------------------------------
# Закрытые сети (кэши провайдера)
# ---------------------------------------------------------------------------
# Бывает, что YouTube отдаёт видео только со своего кэша внутри сети провайдера
# (GGC), а этот кэш не работает: TCP открывается, TLS молчит, и десинхронизация
# не помогает — ломать нечего, ответа просто нет. Пока такой кэш «доступен»,
# плеер ходит только на него. Если закрыть к нему путь, плеер переходит на
# обычные серверы Google, которые обход пробивает.
#
# Список сетей лежит в DATA_ROOT/blocked-nets, по одной на строку. Правила
# ставятся перед правилами перехвата: block return даёт отказ сразу, без
# семисекундного ожидания, иначе плеер просто висит.
#
# zm_blocked_nets_filter: stdin -> stdout, только корректные публичные сети.
# Петля, частные сети и адреса без маски не проходят: закрыть локальную сеть
# значит отрезать себе машину от роутера.
zm_blocked_nets_filter() {
    /usr/bin/awk '
        { sub(/#.*/, ""); gsub(/[ \t\r]/, "") }
        $0 == "" { next }
        count >= 16 { next }
        /^10\./ || /^127\./ || /^192\.168\./ || /^169\.254\./ || /^0\./ { next }
        /^172\.(1[6-9]|2[0-9]|3[01])\./ { next }
        /^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\./ { next }
        /^(fe80|fc|fd|::1)/ { next }
        /^([0-9]{1,3}\.){3}[0-9]{1,3}\/(8|9|1[0-9]|2[0-9]|3[0-2])$/ { print; count++; next }
        /^[0-9a-fA-F:]+\/(3[2-9]|[4-9][0-9]|1[01][0-9]|12[0-8])$/ { print; count++; next }
    '
}

# zm_render_blocked_nets FILE -> правила block для сетей из файла.
zm_render_blocked_nets() {
    [ -s "${1-}" ] || return 0
    zm_blocked_nets_filter < "$1" | while IFS= read -r _zm_bn_net; do
        case "$_zm_bn_net" in
            *:*) _zm_bn_af=inet6 ;;
            *) _zm_bn_af=inet ;;
        esac
        printf '%s\n' \
            "block return out quick $_zm_bn_af proto tcp from any to $_zm_bn_net" \
            "block return out quick $_zm_bn_af proto udp from any to $_zm_bn_net"
    done
}

# zm_render_pf_rules PROXY_ROOT [TCP_STATE]
#
# TCP_STATE: keep (по умолчанию) или no.
#
# В macOS, начиная где-то с Darwin 27, `route-to` у правила БЕЗ состояния применяется
# только к пакету, открывающему поток: в utun60 попадает один SYN, а ACK и ClientHello
# уходят мимо движка. Обход при этом не срабатывает вообще — в тесте все стратегии
# дают одинаковый результат. `keep state` заставляет pf заворачивать весь поток.
#
# На старых macOS работало и без состояния. Точную версию, с которой поведение
# изменилось, здесь проверить не на чем, поэтому режим вынесен в настройку:
# по умолчанию keep (рабочий вариант на новых системах), а на старой системе, если
# keep почему-то мешает, можно вернуть прежнее поведение:
#
#     echo no > ~/Library/Application\ Support/ZapretMac2/pf-tcp-state
#
# Как проверить, какой режим нужен: во время запроса к сайту посмотреть
# `tcpdump -i utun60`. Должны идти пакеты с флагом P (данные), а не только S (SYN).
# Если видно только S — режим неверный.
#
# `flags any` задан явно, потому что для TCP-правила с состоянием pf иначе подставляет
# своё умолчание `flags S/SA`: правило матчит только SYN, а весь остальной поток идёт
# по записи состояния. В логе это видно по счётчикам правила — Evaluations 152 против
# Packets 5007. С `flags any` правило проверяется на каждом пакете.
#
# UDP состояние не нужно: каждая датаграмма сверяется с правилом сама по себе, и без
# состояния это уже работает — не трогаем то, что работает.
# Третий аргумент: файл со списком закрытых сетей (необязательный).
zm_render_pf_rules() {
    case "${1-0}" in
        1) _zm_pf_user= ;;
        *) _zm_pf_user=' user { >root }' ;;
    esac
    case "${2-keep}" in
        no) _zm_pf_tcp_state='no state' ;;
        *) _zm_pf_tcp_state='keep state' ;;
    esac
    printf '%s\n' \
        'table <zm_local> const { 127.0.0.0/8, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10, 224.0.0.0/4, 255.255.255.255 }'
    zm_render_blocked_nets "${3-}"
    printf '%s\n' \
        "pass out quick route-to (utun60 10.77.1.2) inet proto tcp from any to ! <zm_local> port {80,443,2053,2083,2087,2096,8443}${_zm_pf_user} flags any ${_zm_pf_tcp_state}" \
        "pass out quick route-to (utun60 10.77.1.2) inet proto udp from any to ! <zm_local> port {443,19294:19344,50000:50100}${_zm_pf_user} no state"
}

# ---------------------------------------------------------------------------
# Пользовательские стратегии
# ---------------------------------------------------------------------------
# Файл $DATA_ROOT/strategies/user-<slug>.conf пишет пользователь (приложение), поэтому
# он НИКОГДА не попадает в движок как есть: zm_filter_strategy пропускает только строки,
# разрешённые таблицей strategy-options.tsv (формат описан в её заголовке), и печатает
# очищенный шаблон. Движок разбирает файл конфигурации через wordexp, поэтому значения
# с $ ` ; & | < > ( ) { } [ ] \ ' " * ? и ".." отклоняются независимо от таблицы.

ZM_STRATEGY_MAX_BYTES=65536

# Идентификатор пользовательской стратегии: user-<slug>, slug = [a-z0-9]+(-[a-z0-9]+)*,
# весь идентификатор не длиннее 40 символов. Диапазоны не используются (не зависят от locale).
zm_user_strategy_id_ok() {
    case "${1-}" in
        user-?*) ;;
        *) return 1 ;;
    esac
    [ "${#1}" -le 40 ] || return 1
    case "${1#user-}" in
        *[!abcdefghijklmnopqrstuvwxyz0123456789-]*|-*|*-|*--*) return 1 ;;
    esac
    return 0
}

# Имена обычных файлов (не ссылок) в каталоге bin пакета, по одному в строке.
# Подменяется в тестах; каталог можно задать переменной ZM_STRATEGY_BIN_DIR.
zm_strategy_bin_names() {
    _zm_bn_dir=${ZM_STRATEGY_BIN_DIR:-$ZM_BASE/bin}
    for _zm_bn_f in "$_zm_bn_dir"/*; do
        if [ ! -f "$_zm_bn_f" ] || [ -L "$_zm_bn_f" ]; then continue; fi
        _zm_bn_n=${_zm_bn_f##*/}
        case "$_zm_bn_n" in
            ''|*[!A-Za-z0-9_.-]*) continue ;;
        esac
        printf '%s\n' "$_zm_bn_n"
    done
}

# Имена обычных файлов (не ссылок) в каталоге lua пакета, по одному в строке.
# Подменяется в тестах; каталог можно задать переменной ZM_STRATEGY_LUA_DIR.
zm_strategy_lua_names() {
    _zm_ln_dir=${ZM_STRATEGY_LUA_DIR:-$ZM_LUA_DIR}
    for _zm_ln_f in "$_zm_ln_dir"/*; do
        if [ ! -f "$_zm_ln_f" ] || [ -L "$_zm_ln_f" ]; then continue; fi
        _zm_ln_n=${_zm_ln_f##*/}
        case "$_zm_ln_n" in
            ''|*[!A-Za-z0-9_.-]*) continue ;;
        esac
        printf '%s\n' "$_zm_ln_n"
    done
}

# zm_filter_strategy [TSV]
# stdin: сырой файл стратегии (размер уже ограничен вызывающим; здесь он проверяется ещё
# раз). stdout: очищенный шаблон (только допустимые строки, без комментариев и пустых
# строк). stderr: русские сообщения о первых 5 некорректных строках. Код 0 — только если
# КАЖДАЯ строка допустима; при ошибке stdout пуст. Таблица: ZM_STRATEGY_OPTIONS или
# $SELF_DIR/strategy-options.tsv. Временные файлы: ZM_TMPDIR (по умолчанию /var/run).
zm_filter_strategy() {
    _zm_fs_opts=${1:-${ZM_STRATEGY_OPTIONS:-${SELF_DIR-}/strategy-options.tsv}}
    if [ ! -f "$_zm_fs_opts" ]; then
        zm_err 'Стратегия: не найдена таблица допустимых параметров'
        return 1
    fi
    if ! _zm_fs_tmp=$(/usr/bin/mktemp "${ZM_TMPDIR:-/var/run}/zapret-macos2.strategy-tmp.XXXXXX"); then
        zm_err 'Стратегия: не удалось создать временный файл'
        return 1
    fi
    if ! /bin/cat >"$_zm_fs_tmp"; then
        /bin/rm -f "$_zm_fs_tmp"
        return 1
    fi
    _zm_fs_size=$(/usr/bin/wc -c <"$_zm_fs_tmp" | /usr/bin/tr -d ' ')
    if ! zm_size_ok "$_zm_fs_size" "$ZM_STRATEGY_MAX_BYTES"; then
        zm_err "Стратегия: файл слишком большой (максимум $((ZM_STRATEGY_MAX_BYTES / 1024)) КБ)"
        /bin/rm -f "$_zm_fs_tmp"
        return 1
    fi
    if ! LC_ALL=C /usr/bin/tr -d '\000' <"$_zm_fs_tmp" | /usr/bin/cmp -s - "$_zm_fs_tmp"; then
        zm_err 'Стратегия: файл содержит нулевые байты'
        /bin/rm -f "$_zm_fs_tmp"
        return 1
    fi
    # В список попадают только имена без пробелов и спецсимволов (иначе имя "a b.bin" «склеилось» бы с "a").
    _zm_fs_bins=$(zm_strategy_bin_names | /usr/bin/grep -E '^[A-Za-z0-9_][A-Za-z0-9_.-]*$' | /usr/bin/tr '\n' ' ')
    _zm_fs_luas=$(zm_strategy_lua_names | /usr/bin/grep -E '^[A-Za-z0-9_][A-Za-z0-9_.-]*$' | /usr/bin/tr '\n' ' ')
    LC_ALL=C /usr/bin/awk -v binlist=" $_zm_fs_bins" -v lualist=" $_zm_fs_luas" -v maxlen=400 -v maxlines=200 '
        function sample(s) {
            s = substr(s, 1, 80)
            gsub(/[^ -~]/, "?", s)
            return s
        }
        function err(n, msg, s) {
            errors++
            if (errors <= 5) {
                if (n > 0) printf "Стратегия: строка %d: %s: %s\n", n, msg, sample(s) > "/dev/stderr"
                else printf "Стратегия: %s\n", msg > "/dev/stderr"
            }
        }
        function unquote(v) {
            # --lua-init=@"<file>" : the "read from file" @ sits outside the quotes
            if (length(v) >= 3 && substr(v, 1, 2) == "@\"" && substr(v, length(v), 1) == "\"") return substr(v, 3, length(v) - 3)
            if (length(v) >= 2 && substr(v, 1, 1) == "\"" && substr(v, length(v), 1) == "\"") return substr(v, 2, length(v) - 2)
            return v
        }
        function forbidden(v,   i) {
            for (i = 1; i <= length(forb); i++)
                if (index(v, substr(forb, i, 1)) > 0) return 1
            return 0
        }
        function row_ok(kind, arg, hasv, raw, v,   name, n, i, parts) {
            if (kind == "flag") return !hasv
            if (kind == "optvalue") {
                if (!hasv) return 1
                return (v != "" && v ~ ("^(" arg ")$"))
            }
            if (kind == "value") return (hasv && v != "" && v ~ ("^(" arg ")$"))
            if (kind == "bin") {
                if (!hasv) return 0
                if (raw !~ /^"@BASE@\/bin\/[A-Za-z0-9_][A-Za-z0-9_.-]*"$/) return 0
                name = substr(raw, 13, length(raw) - 13)
                if (index(binlist, " " name " ") == 0) { whyname = name; return 0 }
                return 1
            }
            if (kind == "lua") {
                if (!hasv) return 0
                if (raw !~ /^@"@LUA@\/[A-Za-z0-9_][A-Za-z0-9_.-]*"$/) return 0
                name = substr(raw, 9, length(raw) - 9)
                if (index(lualist, " " name " ") == 0) { whyname = name; return 0 }
                return 1
            }
            if (kind == "list") {
                if (!hasv) return 0
                if (raw == "\"@IPSET@\"") return (index("|" arg "|", "|@IPSET@|") > 0)
                if (raw !~ /^"@LISTS@\/[A-Za-z0-9_][A-Za-z0-9_.-]*"$/) return 0
                name = substr(raw, 10, length(raw) - 10)
                return (index("|" arg "|", "|" name "|") > 0)
            }
            if (kind == "domains") {
                if (!hasv || v == "") return 0
                n = split(v, parts, ",")
                for (i = 1; i <= n; i++)
                    if (parts[i] == "" || parts[i] !~ ("^(" arg ")$")) return 0
                return 1
            }
            return 0
        }
        BEGIN {
            bom = sprintf("%c%c%c", 239, 187, 191)
            forb = "\044\140\073\046\174\074\076\050\051\173\175\133\135\134\047\052\077\042"
        }
        FILENAME == ARGV[1] {
            t = $0
            sub(/^[ \t]+/, "", t)
            if (t == "" || substr(t, 1, 1) == "#") next
            nf = split($0, f, "\t")
            if (nf != 3 || f[1] !~ /^--[a-z0-9][a-z0-9-]*$/ || f[2] !~ /^(flag|optvalue|value|bin|lua|list|domains)$/ || f[3] == "") {
                tsverr++
                next
            }
            k = ++rows[f[1]]
            rk[f[1], k] = f[2]
            ra[f[1], k] = f[3]
            ntable++
            next
        }
        {
            ln++
            line = $0
            if (ln == 1 && substr(line, 1, 3) == bom) line = substr(line, 4)
            sub(/^[ \t]+/, "", line)
            sub(/[ \t\r]+$/, "", line)
            if (line == "" || substr(line, 1, 1) == "#") next
            if (length(line) > maxlen) { err(ln, "строка длиннее " maxlen " символов", line); next }
            if (line ~ /[^!-~]/) { err(ln, "недопустимый символ (пробел, управляющий или не-ASCII)", line); next }
            if (++nlines > maxlines) {
                if (nlines == maxlines + 1) err(0, "слишком много строк с параметрами (максимум " maxlines ")", "")
                next
            }
            eq = index(line, "=")
            if (eq > 0) { name = substr(line, 1, eq - 1); raw = substr(line, eq + 1); hasv = 1 }
            else { name = line; raw = ""; hasv = 0 }
            if (name !~ /^--[a-z0-9][a-z0-9-]*$/) { err(ln, "ожидается --параметр или --параметр=значение", line); next }
            if (!(name in rows)) { err(ln, "параметр не разрешён", line); next }
            v = unquote(raw)
            if (hasv && (index(v, "..") > 0 || forbidden(v))) { err(ln, "в значении запрещены .. и символы оболочки", line); next }
            ok = 0
            anyval = 0
            whyname = ""
            for (i = 1; i <= rows[name]; i++) {
                if (rk[name, i] != "flag") anyval = 1
                if (row_ok(rk[name, i], ra[name, i], hasv, raw, v)) { ok = 1; break }
            }
            if (!ok) {
                if (whyname != "") err(ln, "файл не найден в каталоге bin или lua пакета (" whyname ")", line)
                else if (!hasv) err(ln, "у параметра должно быть значение", line)
                else if (!anyval) err(ln, "этот параметр не принимает значение", line)
                else err(ln, "недопустимое значение", line)
                next
            }
            out[++nout] = line
            if (name == "--lua-desync") desync = 1
        }
        END {
            if (tsverr > 0 || ntable == 0) err(0, "таблица допустимых параметров повреждена или пуста", "")
            if (errors == 0 && nlines == 0) err(0, "в файле нет ни одного параметра", "")
            if (errors == 0 && !desync) err(0, "в стратегии нет параметра --lua-desync", "")
            if (errors > 5) printf "Стратегия: и ещё ошибок: %d\n", errors - 5 > "/dev/stderr"
            if (errors > 0) exit 1
            for (i = 1; i <= nout; i++) print out[i]
        }
    ' "$_zm_fs_opts" "$_zm_fs_tmp"
    _zm_fs_rc=$?
    /bin/rm -f "$_zm_fs_tmp"
    return "$_zm_fs_rc"
}

# zm_validate_strategy_file DATA_ROOT UID ID
# Читает $DATA_ROOT/strategies/ID.conf от имени пользователя (не более 64 КБ; ссылки и не
# обычные файлы отвергаются) и печатает очищенный шаблон. Код 0 — стратегия допустима.
zm_validate_strategy_file() {
    _zm_vs_root=${1-}
    _zm_vs_uid=${2-}
    _zm_vs_id=${3-}
    if ! zm_user_strategy_id_ok "$_zm_vs_id"; then
        zm_err 'Недопустимый идентификатор пользовательской стратегии'
        return 1
    fi
    if [ -z "$_zm_vs_root" ] || ! zm_uid_ok "$_zm_vs_uid"; then
        zm_err 'Недопустимые параметры пользовательской стратегии'
        return 1
    fi
    if ! _zm_vs_tmp=$(/usr/bin/mktemp "${ZM_TMPDIR:-/var/run}/zapret-macos2.strategy-raw.XXXXXX"); then
        zm_err 'Стратегия: не удалось создать временный файл'
        return 1
    fi
    _zm_vs_rc=0
    zm_read_user_file "$_zm_vs_uid" "$_zm_vs_root/strategies/$_zm_vs_id.conf" "$((ZM_STRATEGY_MAX_BYTES + 1))" >"$_zm_vs_tmp" 2>/dev/null || _zm_vs_rc=$?
    case "$_zm_vs_rc" in
        0) ;;
        2) zm_err "Файл пользовательской стратегии не найден: $_zm_vs_id.conf"; /bin/rm -f "$_zm_vs_tmp"; return 1 ;;
        3) zm_err "Файл пользовательской стратегии должен быть обычным файлом, а не ссылкой: $_zm_vs_id.conf"; /bin/rm -f "$_zm_vs_tmp"; return 1 ;;
        *) zm_err "Не удалось прочитать файл пользовательской стратегии: $_zm_vs_id.conf"; /bin/rm -f "$_zm_vs_tmp"; return 1 ;;
    esac
    zm_filter_strategy <"$_zm_vs_tmp"
    _zm_vs_rc=$?
    /bin/rm -f "$_zm_vs_tmp"
    return "$_zm_vs_rc"
}

# zm_engine_dry_run CONF
# Проверяет готовый файл конфигурации самим движком: `utunws2 --dry-run` разбирает параметры,
# загружает списки и завершается без сети и без pf. Движок: ZM_ENGINE или $ZM_BASE/bin/utunws2.
# При отказе последние строки вывода движка печатаются в stderr.
zm_engine_dry_run() {
    _zm_dr_conf=$1.dry
    if ! { printf '%s\n' '--dry-run'; /bin/cat "$1"; } >"$_zm_dr_conf"; then
        /bin/rm -f "$_zm_dr_conf"
        return 1
    fi
    "${ZM_ENGINE:-$ZM_BASE/bin/utunws2}" "@$_zm_dr_conf" >"$_zm_dr_conf.out" 2>&1
    _zm_dr_rc=$?
    if [ "$_zm_dr_rc" -ne 0 ]; then
        /usr/bin/tail -n 5 "$_zm_dr_conf.out" >&2 2>/dev/null || true
    fi
    /bin/rm -f "$_zm_dr_conf" "$_zm_dr_conf.out"
    return "$_zm_dr_rc"
}
