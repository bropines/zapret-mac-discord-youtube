#!/bin/sh
# Тест стратегий: test-strategies.sh DATA_ROOT USER_UID USER_GID
# Каталог полезной нагрузки — каталог самого скрипта (root-stage-копия).
# Прогресс и отчёт пишутся в root-каталог состояния; флаг отмены пользователь создаёт
# в DATA_ROOT (root только проверяет его существование и удаляет от имени пользователя).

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

if [ "$#" -ne 3 ]; then
    zm_err 'Использование: test-strategies.sh DATA_ROOT USER_UID USER_GID'
    exit 1
fi
DATA_ROOT=$1
TEST_UID=$2
TEST_GID=$3
BASE=$ZM_BASE
case "$TEST_GID" in
    ''|*[!0-9]*) exit 1 ;;
esac
zm_validate_data_root "$DATA_ROOT" "$TEST_UID" || exit 1

REPORT="$ZM_STATE/strategy-test.txt"
# Машиночитаемые результаты: их читает приложение, чтобы показать стратегии
# по убыванию числа успешных проверок и дать выбрать одну из них.
RESULTS="$ZM_STATE/strategy-test.tsv"
# По одной строке на запуск: когда тест был и чем закончился.
HISTORY="$ZM_STATE/strategy-test-history.tsv"
ZM_HISTORY_MAX=50
PROGRESS="$ZM_STATE/strategy-test-progress"
CANCEL="$DATA_ROOT/strategy-test-cancel"
zm_ensure_state_dir || exit 1
TMP=$(/usr/bin/mktemp -d /tmp/zapret-strategy-test.XXXXXX) || exit 1
ORIGINAL_STRATEGY=$(zm_read_user_state "$DATA_ROOT" "$TEST_UID" selected-strategy)
ORIGINAL_IPSET=$(zm_read_user_state "$DATA_ROOT" "$TEST_UID" ipset-mode)
ORIGINAL_RUNNING=0
INSTALLED=0
CANCELLED=0

if /usr/bin/pgrep -x utunws2 >/dev/null 2>&1; then ORIGINAL_RUNNING=1; fi

# Состояние пользователя меняется только от его имени (root не пишет в DATA_ROOT).
write_user_state() {
    printf '%s\n' "$2" | zm_write_user_file "$TEST_UID" "$DATA_ROOT/$1"
}

restore() {
    trap - EXIT INT TERM HUP
    set_progress 'Восстановление настроек'
    write_user_state selected-strategy "$ORIGINAL_STRATEGY" || true
    write_user_state ipset-mode "$ORIGINAL_IPSET" || true
    if [ "$ORIGINAL_RUNNING" -eq 1 ]; then
        if [ "$INSTALLED" -eq 1 ]; then
            /bin/sh "$BASE/restart.sh" >/dev/null 2>&1 || true
        else
            /bin/sh "$SELF_DIR/install.sh" "$DATA_ROOT" "$TEST_UID" >/dev/null 2>&1 || true
        fi
    else
        /bin/sh "$SELF_DIR/stop.sh" >/dev/null 2>&1 || true
    fi
    /bin/chmod 644 "$REPORT" "$RESULTS" "$HISTORY" 2>/dev/null || true
    /bin/rm -f "$PROGRESS"
    zm_rm_user_file "$TEST_UID" "$CANCEL"
    /bin/rm -rf "$TMP"
}

# Сигналы завершают скрипт, а восстановление выполняется один раз в обработчике EXIT.
trap restore EXIT
trap 'exit 1' INT TERM HUP

run_user() {
    zm_as_user "$TEST_UID" "$@"
}

set_progress() {
    printf '%s\n' "$1" >"$PROGRESS"
}

cancel_requested() {
    [ -e "$CANCEL" ]
}

probe_direct() {
    HOST=$1
    IP=$2
    OUT=$3
    VALUE=$(run_user /usr/bin/curl --noproxy '*' --resolve "$HOST:443:$IP" --connect-timeout 2 --max-time 3 --tlsv1.2 --tls-max 1.2 --http1.1 -sS -o /dev/null -w '%{time_connect}\t%{http_code}\t%{time_total}' "https://$HOST/" 2>/dev/null)
    STATUS=$?
    OLD_IFS=$IFS
    IFS="$(printf '\t')"
    set -- $VALUE
    IFS=$OLD_IFS
    CONNECT=${1:-0}
    CODE=${2:-000}
    TOTAL=${3:-0}
    RANK=2
    if [ "$STATUS" -eq 0 ] && [ "$CODE" != 000 ]; then
        RANK=0
    elif /usr/bin/awk -v value="$CONNECT" 'BEGIN { exit !(value > 0) }'; then
        RANK=1
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$RANK" "$CONNECT" "$IP" "$CODE" "$TOTAL" >"$OUT"
}

discover_target() {
    INDEX=$1
    HOST=$2
    DIR="$TMP/discovery-$INDEX"
    /bin/mkdir -p "$DIR"
    run_user /usr/bin/dig +time=1 +tries=1 +short "$HOST" A >"$DIR/system" 2>/dev/null &
    run_user /usr/bin/dig @1.1.1.1 +time=1 +tries=1 +short "$HOST" A >"$DIR/cloudflare" 2>/dev/null &
    run_user /usr/bin/dig @8.8.8.8 +time=1 +tries=1 +short "$HOST" A >"$DIR/google" 2>/dev/null &
    wait
    /usr/bin/awk '/^([0-9]{1,3}\.){3}[0-9]{1,3}$/' "$DIR/system" "$DIR/cloudflare" "$DIR/google" 2>/dev/null | /usr/bin/sort -u >"$DIR/ips"
    NUMBER=0
    while IFS= read -r IP; do
        NUMBER=$((NUMBER + 1))
        probe_direct "$HOST" "$IP" "$DIR/probe-$NUMBER" &
    done <"$DIR/ips"
    wait
    if /bin/ls "$DIR"/probe-* >/dev/null 2>&1; then
        /bin/cat "$DIR"/probe-* | /usr/bin/sort -t "$(printf '\t')" -k1,1n -k2,2n >"$DIR/ranked"
        LINE=$(/usr/bin/awk -F "$(printf '\t')" '$1 < 2 { print; exit }' "$DIR/ranked")
        if [ -n "$LINE" ]; then
            printf '%s\n' "$LINE" >"$TMP/selected-$INDEX"
        fi
    fi
}

curl_test() {
    KIND=$1
    HOST=$2
    IP=$3
    OUT=$4
    PORT=443
    URL="https://$HOST/"
    TLS_ARGS=''
    case "$KIND" in
        http)
            PORT=80
            URL="http://$HOST/"
            ;;
        tls12)
            TLS_ARGS='--tlsv1.2 --tls-max 1.2'
            ;;
        tls13)
            TLS_ARGS='--tlsv1.3 --tls-max 1.3'
            ;;
    esac
    VALUE=$(run_user /usr/bin/curl --noproxy '*' --resolve "$HOST:$PORT:$IP" --connect-timeout 2 --max-time 4 --http1.1 $TLS_ARGS -sS -o /dev/null -w '%{http_code}\t%{time_total}' "$URL" 2>/dev/null)
    STATUS=$?
    OLD_IFS=$IFS
    IFS="$(printf '\t')"
    set -- $VALUE
    IFS=$OLD_IFS
    CODE=${1:-000}
    TIME=${2:-0}
    if [ "$STATUS" -eq 0 ] && [ "$CODE" != 000 ]; then
        printf 'OK\t%s\t%s\n' "$CODE" "$TIME" >"$OUT"
    else
        printf 'FAIL\t%s\t%s\t%s\n' "$CODE" "$TIME" "$STATUS" >"$OUT"
    fi
}

# Системный curl в macOS собран с SecureTransport/LibreSSL и не принимает
# --tls-max 1.3: любая попытка закрепить версию возвращает код 4. Поэтому
# TLS 1.3 проверяем через openssl. Его код возврата тоже непригоден (в LibreSSL
# всегда 1 из-за poll error при закрытии stdin), так что успех определяем по
# строке Protocol в выводе.
tls13_test() {
    HOST=$1
    IP=$2
    OUT=$3
    TMPOUT="$OUT.ssl"
    run_user /usr/bin/openssl s_client -tls1_3 -connect "$IP:443" -servername "$HOST" </dev/null >"$TMPOUT" 2>&1 &
    SPID=$!
    N=0
    while [ "$N" -lt 40 ]; do
        kill -0 "$SPID" 2>/dev/null || break
        sleep 0.1
        N=$((N + 1))
    done
    if kill -0 "$SPID" 2>/dev/null; then kill -9 "$SPID" 2>/dev/null; fi
    wait "$SPID" 2>/dev/null
    if /usr/bin/grep -q 'Protocol  *: *TLSv1\.3' "$TMPOUT"; then
        printf 'OK\t200\t0\n' >"$OUT"
    else
        printf 'FAIL\t000\t0\t1\n' >"$OUT"
    fi
    /bin/rm -f "$TMPOUT"
}

ping_test() {
    IP=$1
    OUT=$2
    if run_user /sbin/ping -n -c 1 -W 1000 "$IP" >/dev/null 2>&1; then
        printf 'OK\n' >"$OUT"
    else
        printf 'FAIL\n' >"$OUT"
    fi
}

wait_for_engine() {
    OLD_PID=$1
    I=0
    while [ "$I" -lt 80 ]; do
        if cancel_requested; then return 2; fi
        NEW_PID=$(/usr/bin/pgrep -x utunws2 2>/dev/null | /usr/bin/head -1)
        if [ -n "$NEW_PID" ] && [ "$NEW_PID" != "$OLD_PID" ] && /sbin/ifconfig utun60 >/dev/null 2>&1 && /sbin/pfctl -a com.apple/zapret-macos2 -sr 2>/dev/null | /usr/bin/grep -q route-to; then
            return 0
        fi
        I=$((I + 1))
        sleep 0.1
    done
    return 1
}

start_strategy() {
    STRATEGY=$1
    OLD_PID=$(/usr/bin/pgrep -x utunws2 2>/dev/null | /usr/bin/head -1)
    write_user_state selected-strategy "$STRATEGY" || return 1
    write_user_state ipset-mode any || return 1
    if [ "$INSTALLED" -eq 0 ]; then
        if ! /bin/sh "$SELF_DIR/install.sh" "$DATA_ROOT" "$TEST_UID" >"$TMP/install.log" 2>&1; then return 1; fi
        INSTALLED=1
    else
        if ! /bin/sh "$BASE/restart.sh" >"$TMP/restart.log" 2>&1; then return 1; fi
    fi
    wait_for_engine "$OLD_PID"
}

# Цели проверки. Кроме главных страниц сюда входят CDN, с которых грузятся
# картинки: без них тест показывал отличный балл на сборке, где в Discord и X
# не отображались изображения, — оценивались только discord.com и youtube.
TARGETS='discord.com
gateway.discord.gg
cdn.discordapp.com
media.discordapp.net
updates.discord.com
www.youtube.com
youtu.be
i.ytimg.com
redirector.googlevideo.com
www.gstatic.com
x.com
pbs.twimg.com'

: >"$REPORT"
: >"$RESULTS"
/bin/chmod 644 "$REPORT" "$RESULTS"
set_progress 'Подготовка'
/bin/sh "$SELF_DIR/stop.sh" >/dev/null 2>&1 || true
INDEX=0
while IFS= read -r HOST; do
    INDEX=$((INDEX + 1))
    discover_target "$INDEX" "$HOST" &
done <<EOF
$TARGETS
EOF
wait
if cancel_requested; then
    printf 'Остановлено\n' >>"$REPORT"
    # тест всё равно был запущен — запись об этом остаётся и в результатах, и в истории
    ZM_EARLY_STOP=$(/bin/date '+%Y-%m-%dT%H:%M:%S%z')
    printf '#run\t%s\t0\t0\t0\t1\n' "$ZM_EARLY_STOP" >>"$RESULTS"
    printf '%s\t\t\t-1\t0\t0\t1\n' "$ZM_EARLY_STOP" >>"$HISTORY"
    /bin/chmod 644 "$RESULTS" "$HISTORY" 2>/dev/null || true
    exit 0
fi

# TLS 1.3 меряем всегда: openssl есть в macOS из коробки, а прежняя проба
# доступности выполнялась уже после остановки службы — на сети, где без обхода
# закрыто всё, она не могла пройти и выключала целое измерение для всего теста.
TLS13=1

RUN_STARTED=$(/bin/date '+%Y-%m-%dT%H:%M:%S%z')
# Режим YouTube WS влияет на то, можно ли верить строке redirector.googlevideo.com:
# профиль wssize меняет сегментацию ответа, и проверка редиректора начинает врать в обе
# стороны. Об этом же предупреждает сборка Windows: загрузку видео проверяют глазами.
YTWS_MODE=$(zm_read_user_state "$DATA_ROOT" "$TEST_UID" youtube-ws)
zm_ytws_mode_ok "$YTWS_MODE" || YTWS_MODE=$ZM_YTWS_DEFAULT
{
    /bin/date '+%Y-%m-%d %H:%M:%S %z'
    if [ "$TLS13" -eq 1 ]; then printf 'TLS1.3: yes\n'; else printf 'TLS1.3: no\n'; fi
    printf 'YouTube WS: %s\n' "$YTWS_MODE"
    if [ "$YTWS_MODE" != disabled ]; then
        printf 'Внимание: при включённом YouTube WS строке redirector.googlevideo.com верить нельзя,\n'
        printf 'проверяйте загрузку видео вручную.\n'
    fi
    printf '\nIP:\n'
} >>"$REPORT"

INDEX=0
printf '%s\n' "$TARGETS" | while IFS= read -r HOST; do
    INDEX=$((INDEX + 1))
    if [ -s "$TMP/selected-$INDEX" ]; then
        OLD_IFS=$IFS
        IFS="$(printf '\t')"
        set -- $(/bin/cat "$TMP/selected-$INDEX")
        IFS=$OLD_IFS
        RANK=$1
        CONNECT=$2
        IP=$3
        if [ "$RANK" -eq 0 ]; then STATE='ok'; else STATE='tcp'; fi
        printf '%-30s %-15s %s\n' "$HOST" "$IP" "$STATE" >>"$REPORT"
        printf '1\n' >"$TMP/available-$INDEX"
    else
        printf '%-30s -\n' "$HOST" >>"$REPORT"
    fi
done
AVAILABLE_COUNT=$(/bin/ls "$TMP"/available-* 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')

BEST_SCORE=-1
BEST_TLS=-1
BEST_NAMES=''
BEST_ID=''
BEST_NAME=''
BEST_TIES=0
# Таблица в отчёте и машиночитаемые строки пишутся в подкаталог TMP: цикл по
# стратегиям идёт в основном шелле, но так проще не смешивать два формата.
RESULTS_TMP="$TMP/report-table"
RESULTS_ROWS="$TMP/results-rows"
: >"$RESULTS_TMP"
: >"$RESULTS_ROWS"
STRATEGY_NUMBER=0
STRATEGY_TOTAL=$(/usr/bin/wc -l <"$SELF_DIR/strategies.tsv" | /usr/bin/tr -d ' ')
MAX_TOTAL=$((AVAILABLE_COUNT * (3 + TLS13)))
printf '\n%-34s %7s %7s %7s %7s %7s\n' 'Strategy' 'Score' 'Ping' 'HTTP' 'TLS1.2' 'TLS1.3' >>"$REPORT"
TAB=$(printf '\t')
if [ "$AVAILABLE_COUNT" -eq 0 ]; then
    printf 'Нет доступных IP\n' >>"$REPORT"
fi
while IFS="$TAB" read -r STRATEGY_ID STRATEGY_NAME; do
    [ -n "$STRATEGY_ID" ] || continue
    [ "$AVAILABLE_COUNT" -gt 0 ] || break
    if cancel_requested; then CANCELLED=1; break; fi
    STRATEGY_NUMBER=$((STRATEGY_NUMBER + 1))
    set_progress "Стратегия $STRATEGY_NUMBER/$STRATEGY_TOTAL: $STRATEGY_NAME"
    RESULT_DIR="$TMP/results-$STRATEGY_NUMBER"
    /bin/mkdir -p "$RESULT_DIR"
    if ! start_strategy "$STRATEGY_ID"; then
        if cancel_requested; then CANCELLED=1; break; fi
        printf '%-34s %s\n' "$STRATEGY_NAME" 'ошибка запуска' >>"$REPORT"
        continue
    fi
    INDEX=0
    while IFS= read -r HOST; do
        INDEX=$((INDEX + 1))
        [ -s "$TMP/available-$INDEX" ] || continue
        IP=$(/usr/bin/awk -F "$TAB" '{print $3}' "$TMP/selected-$INDEX")
        ping_test "$IP" "$RESULT_DIR/$INDEX-ping" &
        curl_test http "$HOST" "$IP" "$RESULT_DIR/$INDEX-http" &
        curl_test tls12 "$HOST" "$IP" "$RESULT_DIR/$INDEX-tls12" &
        if [ "$TLS13" -eq 1 ]; then tls13_test "$HOST" "$IP" "$RESULT_DIR/$INDEX-tls13" & fi
    done <<EOF
$TARGETS
EOF
    wait
    if cancel_requested; then CANCELLED=1; break; fi
    SCORE=0
    TLS_SCORE=0
    TOTAL=0
    PING_OK=0
    HTTP_OK=0
    TLS12_OK=0
    TLS13_OK=0
    INDEX=0
    while IFS= read -r HOST; do
        INDEX=$((INDEX + 1))
        [ -s "$TMP/available-$INDEX" ] || continue
        IP=$(/usr/bin/awk -F "$TAB" '{print $3}' "$TMP/selected-$INDEX")
        PING=$(/usr/bin/awk -F "$TAB" '{print $1}' "$RESULT_DIR/$INDEX-ping")
        HTTP=$(/usr/bin/awk -F "$TAB" '{print $1}' "$RESULT_DIR/$INDEX-http")
        TLS12_RESULT=$(/usr/bin/awk -F "$TAB" '{print $1}' "$RESULT_DIR/$INDEX-tls12")
        TLS13_RESULT='N/A'
        if [ "$TLS13" -eq 1 ]; then TLS13_RESULT=$(/usr/bin/awk -F "$TAB" '{print $1}' "$RESULT_DIR/$INDEX-tls13"); fi
        TOTAL=$((TOTAL + 3 + TLS13))
        if [ "$PING" = OK ]; then SCORE=$((SCORE + 1)); PING_OK=$((PING_OK + 1)); fi
        if [ "$HTTP" = OK ]; then SCORE=$((SCORE + 1)); HTTP_OK=$((HTTP_OK + 1)); fi
        if [ "$TLS12_RESULT" = OK ]; then SCORE=$((SCORE + 1)); TLS_SCORE=$((TLS_SCORE + 1)); TLS12_OK=$((TLS12_OK + 1)); fi
        if [ "$TLS13_RESULT" = OK ]; then SCORE=$((SCORE + 1)); TLS_SCORE=$((TLS_SCORE + 1)); TLS13_OK=$((TLS13_OK + 1)); fi
    done <<EOF
$TARGETS
EOF
    if [ "$TLS13" -eq 1 ]; then TLS13_TEXT="$TLS13_OK/$AVAILABLE_COUNT"; else TLS13_TEXT='-'; fi
    printf '%-34s %7s %7s %7s %7s %7s\n' "$STRATEGY_NAME" "$SCORE/$TOTAL" "$PING_OK/$AVAILABLE_COUNT" "$HTTP_OK/$AVAILABLE_COUNT" "$TLS12_OK/$AVAILABLE_COUNT" "$TLS13_TEXT" >>"$RESULTS_TMP"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$STRATEGY_ID" "$STRATEGY_NAME" "$SCORE" "$TOTAL" \
        "$PING_OK" "$HTTP_OK" "$TLS12_OK" "$TLS13_OK" "$AVAILABLE_COUNT" >>"$RESULTS_ROWS"
    if [ "$SCORE" -gt "$BEST_SCORE" ] || { [ "$SCORE" -eq "$BEST_SCORE" ] && [ "$TLS_SCORE" -gt "$BEST_TLS" ]; }; then
        BEST_SCORE=$SCORE
        BEST_TLS=$TLS_SCORE
        BEST_NAMES=$STRATEGY_NAME
        BEST_ID=$STRATEGY_ID
        BEST_NAME=$STRATEGY_NAME
        BEST_TIES=0
    elif [ "$SCORE" -eq "$BEST_SCORE" ] && [ "$TLS_SCORE" -eq "$BEST_TLS" ]; then
        BEST_NAMES="$BEST_NAMES, $STRATEGY_NAME"
        BEST_TIES=$((BEST_TIES + 1))
    fi
done <"$SELF_DIR/strategies.tsv"

# Таблица со стратегиями попадает в текстовый отчёт целиком
/bin/cat "$RESULTS_TMP" >>"$REPORT"

if [ "$CANCELLED" -eq 1 ] || cancel_requested; then
    RUN_CANCELLED=1
    printf '\nОстановлено\n' >>"$REPORT"
elif [ "$BEST_SCORE" -ge 0 ]; then
    RUN_CANCELLED=0
    printf '\nЛучшая: %s (%s/%s)\n' "$BEST_NAMES" "$BEST_SCORE" "$MAX_TOTAL" >>"$REPORT"
else
    RUN_CANCELLED=0
    printf '\nЛучшая: не определена\n' >>"$REPORT"
fi

# Машиночитаемые результаты: строка #run с условиями запуска, затем по строке на
# стратегию. Приложение сортирует их по числу успешных проверок.
TESTED=$(/usr/bin/wc -l <"$RESULTS_ROWS" | /usr/bin/tr -d ' ')
{
    printf '#run\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$RUN_STARTED" "$AVAILABLE_COUNT" "$MAX_TOTAL" "$TLS13" "$RUN_CANCELLED" "$YTWS_MODE"
    /bin/cat "$RESULTS_ROWS"
} >>"$RESULTS"

# История: одна строка на запуск, последние $ZM_HISTORY_MAX записей.
HISTORY_NAME=$BEST_NAME
if [ "$BEST_TIES" -gt 0 ]; then HISTORY_NAME="$BEST_NAME +$BEST_TIES"; fi
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$RUN_STARTED" "$BEST_ID" "$HISTORY_NAME" "$BEST_SCORE" "$MAX_TOTAL" "$TESTED" "$RUN_CANCELLED" >>"$HISTORY"
if [ "$(/usr/bin/wc -l <"$HISTORY" | /usr/bin/tr -d ' ')" -gt "$ZM_HISTORY_MAX" ]; then
    if /usr/bin/tail -n "$ZM_HISTORY_MAX" "$HISTORY" >"$HISTORY.new"; then
        /bin/chmod 644 "$HISTORY.new"
        /bin/mv -f "$HISTORY.new" "$HISTORY"
    else
        /bin/rm -f "$HISTORY.new"
    fi
fi
/bin/chmod 644 "$RESULTS" "$HISTORY" 2>/dev/null || true
printf 'Готово\n'
