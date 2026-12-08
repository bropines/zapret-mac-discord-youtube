#!/bin/sh
# Основной процесс LaunchDaemon: run.sh DATA_ROOT
# Запускает движок utunws2, настраивает pf и следит за сменой маршрута по умолчанию.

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

# Переопределения из окружения нужны только тестам lib.sh; рабочий запуск их не принимает.
unset ZM_ENGINE ZM_TMPDIR

BASE=$ZM_BASE
ANCHOR=$ZM_ANCHOR
KEEPINIT_FILE=$ZM_KEEPINIT_FILE
ENGINE_PID=
WATCHDOG_PID=

if [ "$#" -ne 1 ]; then
    zm_err 'Использование: run.sh DATA_ROOT'
    exit 1
fi
DATA_ROOT=$1

# run.sh работает только из установленной root-копии: движок и стратегии берутся оттуда.
if [ "$SELF_DIR" != "$BASE" ]; then
    zm_err 'run.sh должен запускаться из установленной копии ZapretMac'
    exit 1
fi

# UID берётся из владельца DATA_ROOT и проходит полную проверку.
if ! zm_data_root_string_ok "$DATA_ROOT"; then
    zm_err 'Недопустимый путь к данным пользователя'
    exit 1
fi
if ! USER_UID=$(zm_stat_owner "$DATA_ROOT" 2>/dev/null); then
    zm_err 'Каталог данных пользователя недоступен'
    exit 1
fi
zm_validate_data_root "$DATA_ROOT" "$USER_UID" || exit 1

# Служба 1.x, если она работает рядом, перехватывает тот же трафик раньше нас. Мы не
# трогаем её файлы и не убиваем её процессы: только сообщаем в журнал, иначе отказ был
# бы невидим для пользователя.
if zm_legacy_active; then
    zm_err "$ZM_LEGACY_HINT"
fi

if [ -s "$KEEPINIT_FILE" ]; then
    /usr/sbin/sysctl -w net.inet.tcp.keepinit=7000 >/dev/null
fi

cleanup() {
    trap - EXIT INT TERM HUP
    zm_clear_intercept
    if [ -n "$WATCHDOG_PID" ]; then kill "$WATCHDOG_PID" >/dev/null 2>&1 || true; fi
    if [ -n "$ENGINE_PID" ]; then kill "$ENGINE_PID" >/dev/null 2>&1 || true; fi
    if [ -n "$WATCHDOG_PID" ]; then wait "$WATCHDOG_PID" >/dev/null 2>&1 || true; fi
    if [ -n "$ENGINE_PID" ]; then wait "$ENGINE_PID" >/dev/null 2>&1 || true; fi
    /bin/rm -f /var/run/zapret-macos2.ytws-options /var/run/zapret-macos2.ytws-profile
    /bin/rm -f /var/run/zapret-macos2.blocked-nets /var/run/zapret-macos2.blocked-nets.raw
    zm_release_pf_token
}

trap cleanup EXIT INT TERM HUP
zm_clear_intercept
/usr/bin/pkill -9 -x utunws2 >/dev/null 2>&1 || true

PHYSICAL_IFACE=$(/sbin/route -n get default | /usr/bin/awk '/interface:/{print $2; exit}')
GATEWAY=$(/sbin/route -n get default | /usr/bin/awk '/gateway:/{print $2; exit}')
if [ -z "$PHYSICAL_IFACE" ] || [ -z "$GATEWAY" ]; then exit 1; fi
/sbin/ping -c 1 -t 1 "$GATEWAY" >/dev/null 2>&1 || true
GATEWAY_MAC=$(/usr/sbin/arp -n "$GATEWAY" | /usr/bin/awk '/ at /{print $4; exit}')
case "$GATEWAY_MAC" in
    *:*:*:*:*:*) ;;
    *) exit 1 ;;
esac

GATEWAY6_MAC=
if /sbin/route -n get -inet6 default >/var/run/zapret-macos2.route6 2>/dev/null; then
    GATEWAY6=$(/usr/bin/awk '/gateway:/{print $2; exit}' /var/run/zapret-macos2.route6)
    if [ -n "$GATEWAY6" ]; then
        GATEWAY6_MAC=$(/usr/sbin/ndp -n "$GATEWAY6" 2>/dev/null | /usr/bin/awk '/ at |%/{for(i=1;i<=NF;i++) if($i ~ /^([0-9a-f]{1,2}:){5}[0-9a-f]{1,2}$/){print $i; exit}}')
    fi
fi
/bin/rm -f /var/run/zapret-macos2.route6

# Состояние выбирается пользователем: читаем его от имени пользователя, не как root.
STRATEGY=$(zm_read_user_state "$DATA_ROOT" "$USER_UID" selected-strategy)
USER_STRATEGY=0
if zm_user_strategy_id_ok "$STRATEGY"; then
    # Пользовательская стратегия: файл читается от имени пользователя и целиком проходит
    # через allowlist (strategy-options.tsv); в движок попадает только очищенный шаблон.
    STRATEGY_TEMPLATE=/var/run/zapret-macos2.strategy
    if zm_validate_strategy_file "$DATA_ROOT" "$USER_UID" "$STRATEGY" >"$STRATEGY_TEMPLATE"; then
        USER_STRATEGY=1
    else
        zm_err "Пользовательская стратегия $STRATEGY отклонена, используется general-simple-fake"
        STRATEGY=general-simple-fake
        STRATEGY_TEMPLATE="$BASE/strategies/$STRATEGY.conf.in"
    fi
else
    if ! printf '%s\n' "$STRATEGY" | /usr/bin/grep -Eq '^general(-[a-z0-9]+)*$' || [ ! -f "$BASE/strategies/$STRATEGY.conf.in" ]; then
        STRATEGY=general-simple-fake
    fi
    STRATEGY_TEMPLATE="$BASE/strategies/$STRATEGY.conf.in"
fi

# Списки копируются в root-каталог с проверкой и фильтрацией (см. lib.sh).
RUNTIME_LISTS="$BASE/lists"
zm_install_user_lists "$DATA_ROOT" "$USER_UID" "$RUNTIME_LISTS" || exit 1
# Движок после сброса прав читает списки отсюда: каталог обязан быть доступен всем на обход
# (чинит и установку, у которой права оказались 0700).
/bin/chmod 755 "$BASE"

IPSET_MODE=$(zm_read_user_state "$DATA_ROOT" "$USER_UID" ipset-mode)
case "$IPSET_MODE" in
    loaded) IPSET="$RUNTIME_LISTS/ipset-all.txt" ;;
    any) IPSET="$BASE/ipset-any.txt" ;;
    *) IPSET="$BASE/ipset-none.txt" ;;
esac

# YouTube WS: отдельный профиль wssize для googlevideo (см. zm_ytws_* в lib.sh).
YTWS_MODE=$(zm_read_user_state "$DATA_ROOT" "$USER_UID" youtube-ws)
if ! zm_ytws_mode_ok "$YTWS_MODE"; then YTWS_MODE=$ZM_YTWS_DEFAULT; fi

# Режим proxy-root: 1 — перенаправлять и трафик root; всё остальное — как раньше (user { >root }).
PROXY_ROOT=$(zm_read_user_state "$DATA_ROOT" "$USER_UID" proxy-root)
case "$PROXY_ROOT" in
    1) zm_err 'Режим: обрабатывается и трафик процессов root' ;;
    *) PROXY_ROOT=0 ;;
esac

# Движок zapret2 читает стратегию из файла конфигурации: подставляем пути и
# вставки YouTube WS. Вставки идут отдельными файлами, потому что sed в BSD не умеет
# многострочную замену; пустой режим просто удаляет строку-метку.
YTWS_OPTIONS_FILE=/var/run/zapret-macos2.ytws-options
YTWS_PROFILE_FILE=/var/run/zapret-macos2.ytws-profile
zm_ytws_options "$YTWS_MODE" >"$YTWS_OPTIONS_FILE"
zm_ytws_profile "$YTWS_MODE" >"$YTWS_PROFILE_FILE"

render_conf() {
    /usr/bin/sed \
        -e "/^@YTWS_OPTIONS@\$/r $YTWS_OPTIONS_FILE" -e "/^@YTWS_OPTIONS@\$/d" \
        -e "/^@YTWS_PROFILE@\$/r $YTWS_PROFILE_FILE" -e "/^@YTWS_PROFILE@\$/d" \
        "$1" | /usr/bin/sed \
        -e "s|@BASE@|$BASE|g" -e "s|@LISTS@|$RUNTIME_LISTS|g" \
        -e "s|@LUA@|$ZM_LUA_DIR|g" -e "s|@IPSET@|$IPSET|g" > /var/run/zapret-macos2.conf
}
render_conf "$STRATEGY_TEMPLATE"
if [ "$USER_STRATEGY" -eq 1 ] && ! zm_engine_dry_run /var/run/zapret-macos2.conf; then
    # Движок отверг параметры, которые прошли фильтр: не уходим в цикл перезапусков.
    zm_err "Движок отклонил пользовательскую стратегию $STRATEGY, используется general-simple-fake"
    STRATEGY=general-simple-fake
    render_conf "$BASE/strategies/$STRATEGY.conf.in"
fi

export ZAPRET_IFACE="$PHYSICAL_IFACE"
export ZAPRET_GATEWAY_MAC="$GATEWAY_MAC"
export ZAPRET_GATEWAY6_MAC="$GATEWAY6_MAC"
export ZAPRET_UTUN_UNIT=61
# lua/blobs.lua берёт файлы фейков из $EXEDIR, который движок сам выставляет в каталог
# своего бинарника ($BASE/bin) — там же лежат и .bin, так что настраивать нечего.
"$BASE/bin/utunws2" @/var/run/zapret-macos2.conf >>"$BASE/engine.log" 2>&1 &
ENGINE_PID=$!

I=0
while ! /sbin/ifconfig utun60 >/dev/null 2>&1; do
    I=$((I + 1))
    if ! kill -0 "$ENGINE_PID" 2>/dev/null || [ "$I" -gt 100 ]; then exit 1; fi
    sleep 0.1
done
/sbin/ifconfig utun60 10.77.1.1 10.77.1.2 netmask 255.255.255.255 up
"$BASE/watchdog.sh" $$ "$ENGINE_PID" &
WATCHDOG_PID=$!

if /sbin/pfctl -s info 2>/dev/null | /usr/bin/grep -q '^Status: Disabled'; then
    TOKEN=$(/sbin/pfctl -E 2>&1 | /usr/bin/awk '/Token :/ { print $3 }')
    if [ -n "$TOKEN" ]; then /bin/echo "$TOKEN" >"$ZM_TOKEN_FILE"; fi
fi

# Режим состояния pf для TCP: см. комментарий к zm_render_pf_rules в lib.sh.
PF_TCP_STATE=$(zm_read_user_state "$DATA_ROOT" "$USER_UID" pf-tcp-state)
case "$PF_TCP_STATE" in
    no) zm_err 'pf: TCP без состояния (заданo настройкой pf-tcp-state)' ;;
    *) PF_TCP_STATE=keep ;;
esac

# Сети, к которым путь закрывается (кэш провайдера, см. zm_render_blocked_nets).
# Файл пользователя читается от его имени и копируется к себе: root не отдаёт
# пользовательский путь напрямую в правила.
BLOCKED_NETS=/var/run/zapret-macos2.blocked-nets
/bin/rm -f "$BLOCKED_NETS"
if zm_read_user_file "$USER_UID" "$DATA_ROOT/blocked-nets" 4096 2>/dev/null > "$BLOCKED_NETS.raw"; then
    zm_blocked_nets_filter < "$BLOCKED_NETS.raw" > "$BLOCKED_NETS"
    if [ -s "$BLOCKED_NETS" ]; then
        zm_err "pf: закрыт путь к сетям: $(/usr/bin/tr '\n' ' ' < "$BLOCKED_NETS")"
    fi
fi
/bin/rm -f "$BLOCKED_NETS.raw"

zm_render_pf_rules "$PROXY_ROOT" "$PF_TCP_STATE" "$BLOCKED_NETS" | /sbin/pfctl -a "$ANCHOR" -f -

while kill -0 "$ENGINE_PID" 2>/dev/null; do
    sleep 2
    CURRENT_IFACE=$(/sbin/route -n get default 2>/dev/null | /usr/bin/awk '/interface:/{print $2; exit}')
    CURRENT_GATEWAY=$(/sbin/route -n get default 2>/dev/null | /usr/bin/awk '/gateway:/{print $2; exit}')
    if [ "$CURRENT_IFACE" != "$PHYSICAL_IFACE" ] || [ "$CURRENT_GATEWAY" != "$GATEWAY" ]; then exit 1; fi
done
exit 1
