#!/bin/sh
# Проверяет каждую встроенную стратегию без root и без установки службы:
#
#   1. рендерит шаблон так же, как run.sh (@BASE@/@LISTS@/@LUA@/@IPSET@ и вставки
#      YouTube WS), для всех режимов YouTube WS;
#   2. скармливает результат движку с --intercept=0 — движок разбирает параметры,
#      загружает списки и ВЫПОЛНЯЕТ Lua-скрипты, после чего выходит;
#   3. прогоняет шаблон через тот же фильтр, которым служба проверяет
#      пользовательские стратегии (zm_filter_strategy + strategy-options.tsv).
#
# Рабочий каталог создаётся в пути С ПРОБЕЛОМ, потому что настоящий $BASE —
# "/Library/Application Support/ZapretMac2": так ловятся ошибки кавычек.
#
# Использование: ./macos/tools/check-strategies.sh [путь-к-utunws2]
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
PAYLOAD="$ROOT/macos/Payload"
ENGINE=${1:-$ROOT/nfq2/utunws}

if [ ! -x "$ENGINE" ]; then
    echo "Движок не найден: $ENGINE" >&2
    echo "Собери его: make -C '$ROOT/nfq2' mac SDKROOT=\"\$(xcrun --show-sdk-path)\"" >&2
    exit 1
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/zapretmac-check.XXXXXX")
trap 'rm -rf "$WORK"' EXIT INT TERM
BASE="$WORK/Application Support/ZapretMac2"
LISTS="$BASE/lists"
mkdir -p "$LISTS"
cp -R "$PAYLOAD/lua" "$BASE/lua"
cp -R "$PAYLOAD/bin" "$BASE/bin"
cp "$ENGINE" "$BASE/bin/utunws2"
# движок берёт файлы фейков из каталога своего бинарника, поэтому запускаем его оттуда
for f in "$PAYLOAD"/default-lists/*.txt; do
    case ${f##*/} in lists-version.txt) continue ;; esac
    cp "$f" "$LISTS/"
done
for n in list-general-user.txt list-exclude-user.txt ipset-exclude-user.txt; do
    [ -f "$LISTS/$n" ] || : > "$LISTS/$n"
done

. "$PAYLOAD/lib.sh"
ZM_LUA_DIR="$BASE/lua"
export ZM_STRATEGY_BIN_DIR="$BASE/bin" ZM_STRATEGY_LUA_DIR="$BASE/lua" ZM_TMPDIR="$WORK"

PASS=0
FAIL=0
for MODE in $ZM_YTWS_MODES; do
    zm_ytws_options "$MODE" >"$WORK/ytws-options"
    zm_ytws_profile "$MODE" >"$WORK/ytws-profile"
    for TEMPLATE in "$PAYLOAD"/strategies/*.conf.in; do
        NAME=$(basename "$TEMPLATE" .conf.in)
        { echo '--intercept=0'
          sed -e "/^@YTWS_OPTIONS@\$/r $WORK/ytws-options" -e "/^@YTWS_OPTIONS@\$/d" \
              -e "/^@YTWS_PROFILE@\$/r $WORK/ytws-profile" -e "/^@YTWS_PROFILE@\$/d" "$TEMPLATE" \
          | sed -e "s|@BASE@|$BASE|g" -e "s|@LISTS@|$LISTS|g" \
                -e "s|@LUA@|$ZM_LUA_DIR|g" -e "s|@IPSET@|$LISTS/ipset-all.txt|g"
        } >"$WORK/rendered.conf"
        if OUT=$("$BASE/bin/utunws2" "@$WORK/rendered.conf" 2>&1); then
            PASS=$((PASS + 1))
        else
            FAIL=$((FAIL + 1))
            echo "ДВИЖОК ОТКЛОНИЛ $NAME (YouTube WS: $MODE):"
            printf '%s\n' "$OUT" | tail -n 6 | sed 's/^/    /'
        fi
    done
done
echo "Движок: принято $PASS, отклонено $FAIL (стратегий $(ls "$PAYLOAD"/strategies/*.conf.in | wc -l | tr -d ' '), режимов YouTube WS $(set -- $ZM_YTWS_MODES; echo $#))"

# Встроенные стратегии служат заготовками в редакторе «Мои стратегии», поэтому каждая
# обязана проходить фильтр пользовательских стратегий (без строк-меток @YTWS_*).
VPASS=0
VFAIL=0
for TEMPLATE in "$PAYLOAD"/strategies/*.conf.in; do
    NAME=$(basename "$TEMPLATE" .conf.in)
    if OUT=$(grep -v '^@YTWS_' "$TEMPLATE" | zm_filter_strategy "$PAYLOAD/strategy-options.tsv" 2>&1 >/dev/null); then
        VPASS=$((VPASS + 1))
    else
        VFAIL=$((VFAIL + 1))
        echo "ФИЛЬТР ОТКЛОНИЛ $NAME:"
        printf '%s\n' "$OUT" | head -n 5 | sed 's/^/    /'
    fi
done
echo "Фильтр пользовательских стратегий: принято $VPASS, отклонено $VFAIL"

[ "$FAIL" -eq 0 ] && [ "$VFAIL" -eq 0 ]
