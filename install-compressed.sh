#!/bin/sh
# Установка compressed awg-manager + sing-box (Keenetic / Entware)
# https://github.com/rndnaame/awg-compressed
#
# Запуск:
#   curl -sL https://raw.githubusercontent.com/rndnaame/awg-compressed/main/install-compressed.sh | sh
#   wget -qO- https://raw.githubusercontent.com/rndnaame/awg-compressed/main/install-compressed.sh | sh
#
# Без меню:
#   INSTALL_AWG=1 INSTALL_SB=0 sh -c "$(curl -sL .../install-compressed.sh)"
#   DL_IFACES="nwg0 t2s0" DL_TIMEOUT=60 ...
#   BACKUP_SB=1 NO_COLOR=1 ...

set -e

# Entware: opkg и утилиты в /opt — при запуске из чужого меню (NFQWS и т.п.) PATH часто пустой
export PATH="/opt/bin:/opt/sbin:/bin:/sbin:/usr/bin:/usr/sbin:${PATH:-}"

# ---------------------------------------------------------------------------
# Константы
# ---------------------------------------------------------------------------
REPO="rndnaame/awg-compressed"
FULL_REPO="rndnaame/awg-full-vm"
TAG="upx"
TMP="/tmp/awg-compressed-install"
SINGBOX_DIR="/opt/etc/awg-manager/singbox"
SB_BIN_PRIMARY="awgm-box"
SB_BIN_LEGACY="sing-box"
DEFAULT_IFACES="nwg0 nwg1 t2s0 t2s1 opkgtun10 awgm0 __default__"

# Уборка хвостов в /tmp при любом выходе (меню, Ctrl+C, ошибка)
cleanup_tmp() {
  rm -rf "$TMP" 2>/dev/null || true
  rm -f /tmp/awg-ver-list.$$ /tmp/awgm-upx-list.$$ /tmp/sb-off-list.$$ /tmp/sb-ver-list.$$ 2>/dev/null || true
  rm -f /tmp/awg-manager-tunnel-access.*.sh 2>/dev/null || true
  # хвосты от прошлых запусков (другие PID)
  rm -f /tmp/awg-ver-list.* /tmp/awgm-upx-list.* /tmp/sb-off-list.* /tmp/sb-ver-list.* 2>/dev/null || true
}
trap cleanup_tmp EXIT INT TERM

# ---------------------------------------------------------------------------
# UI (цвета как у awgm-installer; NO_COLOR=1 — без ANSI)
# ---------------------------------------------------------------------------
green="\033[92m"
red="\033[91m"
yellow="\033[93m"
light_blue="\033[96m"
bold="\033[1m"
reset="\033[0m"

HL_UPD='\033[1;93m'
HL_RST='\033[0m'

if [ -n "$NO_COLOR" ]; then
  green=""; red=""; yellow=""; light_blue=""; bold=""; reset=""
  HL_UPD=""; HL_RST=""
fi

ask() {
  prompt="$1"
  default="$2"
  if [ -r /dev/tty ]; then
    printf "%s" "$prompt" > /dev/tty
    read -r answer < /dev/tty || answer="$default"
  else
    answer="$default"
  fi
  [ -z "$answer" ] && answer="$default"
  echo "$answer"
}

yes_no() {
  # $1 prompt, $2 default y|n → 1|0
  a=$(ask "$1" "$2")
  case "$a" in
    y|Y|yes|YES) echo 1 ;;
    *) echo 0 ;;
  esac
}

hl_line() {
  if [ "$1" = "1" ]; then
    printf '%b%s%b\n' "$HL_UPD" "$2" "$HL_RST"
  else
    printf '%s\n' "$2"
  fi
}

print_banner() {
  clear 2>/dev/null || true
  printf '%b\n' "${light_blue}================================================${reset}"
  printf '%b\n' "${light_blue}  Интерактивный установщик AWG-Manager (Sing-Box)${reset}"
  printf '%b\n' "${light_blue}================================================${reset}"
  echo ""
}

# Подменю: clear + рамка (как у главного)
print_submenu() {
  _title="$1"
  clear 2>/dev/null || true
  printf '%b\n' "${light_blue}================================================${reset}"
  printf '%b\n' "${light_blue}  ${_title}${reset}"
  printf '%b\n' "${light_blue}================================================${reset}"
  echo ""
}

# 0 = equal, 1 = v1 > v2, 2 = v1 < v2
ver_cmp() {
  v1="$1"
  v2="$2"
  [ "$v1" = "$v2" ] && { echo 0; return; }
  first=$(printf '%s\n%s\n' "$v1" "$v2" | sort -V | head -1)
  if [ "$first" = "$v1" ]; then
    echo 2
  else
    echo 1
  fi
}

# Канал awg-manager: dev, если в версии есть «+» (2.22.0+r1)
awg_is_dev() {
  case "$1" in
    *+*) return 0 ;;
    *)   return 1 ;;
  esac
}

# Из списка URL IPK выбрать по каналу CUR_AWG:
#   dev → крайний *+*; stable → без +; не установлен → stable (иначе любой)
pick_awg_ipk_url() {
  _all=$(printf '%s\n' "$1" | grep -E "${2:-.}" || true)
  [ -n "$_all" ] || { printf ''; return 0; }
  if [ -n "$CUR_AWG" ] && awg_is_dev "$CUR_AWG"; then
    _ch=$(printf '%s\n' "$_all" | grep '\+' || true)
    if [ -n "$_ch" ]; then
      printf '%s\n' "$_ch" | sort -V | tail -1
      return 0
    fi
  elif [ -n "$CUR_AWG" ]; then
    _ch=$(printf '%s\n' "$_all" | grep -v '\+' || true)
    if [ -n "$_ch" ]; then
      printf '%s\n' "$_ch" | sort -V | tail -1
      return 0
    fi
  else
    _ch=$(printf '%s\n' "$_all" | grep -v '\+' || true)
    if [ -n "$_ch" ]; then
      printf '%s\n' "$_ch" | sort -V | tail -1
      return 0
    fi
  fi
  printf '%s\n' "$_all" | sort -V | tail -1
}


# ---------------------------------------------------------------------------
# Сеть
# ---------------------------------------------------------------------------
run_timeout() {
  secs="$1"
  shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$secs" "$@" 2>/dev/null
    return $?
  fi
  "$@" 2>/dev/null &
  pid=$!
  i=0
  while [ "$i" -lt "$secs" ]; do
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid"
      return $?
    fi
    sleep 1
    i=$((i + 1))
  done
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  return 124
}

iface_exists() {
  ip link show "$1" >/dev/null 2>&1 || ifconfig "$1" >/dev/null 2>&1
}

iface_ip() {
  ip -4 -o addr show dev "$1" 2>/dev/null | awk '{print $4}' | head -1 | cut -d/ -f1
}

# GitHub HTTP-зеркала/прокси (префикс к URL)
GH_PROXIES="https://gh-proxy.com/ https://ghfast.top/ https://mirror.ghproxy.com/ https://github.moeyy.xyz/"

# Скачать URL → OUT через curl/wget [iface] [proxy_prefix]
# $1=url $2=out $3=try_secs $4=curl_iface $5=wget_bind $6=proxy_prefix
_dl_once() {
  _u="$1"; _o="$2"; _ts="$3"; _ci="$4"; _wb="$5"; _px="$6"
  _real="$_u"
  [ -n "$_px" ] && _real="${_px}${_u}"
  rm -f "$_o"
  if [ "$HAS_CURL" -eq 1 ]; then
    # shellcheck disable=SC2086
    run_timeout "$_ts" curl -fL --connect-timeout 5 --max-time "$_ts" \
      --speed-time 15 --speed-limit 1000 \
      -H "Cache-Control: no-cache" -H "Pragma: no-cache" \
      $_ci -o "$_o" "$_real" && return 0
  fi
  if [ "$HAS_WGET" -eq 1 ]; then
    # shellcheck disable=SC2086
    run_timeout "$_ts" wget -q -T 10 --no-cache $_wb -O "$_o" "$_real" 2>/dev/null && return 0
  fi
  rm -f "$_o"
  return 1
}

# download_file URL OUT [min_bytes]
# Порядок: 1) напрямую → 2) зеркала GitHub → 3) туннель-интерфейсы
download_file() {
  url="$1"
  out="$2"
  min_size="${3:-1000}"
  try_secs="${DL_TIMEOUT:-45}"
  direct_secs="${DL_DIRECT_TIMEOUT:-20}"

  out_dir=$(dirname "$out")
  [ -n "$out_dir" ] && [ "$out_dir" != "." ] && mkdir -p "$out_dir" 2>/dev/null || true

  HAS_CURL=0
  HAS_WGET=0
  command -v curl >/dev/null 2>&1 && HAS_CURL=1
  command -v wget >/dev/null 2>&1 && HAS_WGET=1
  if [ "$HAS_CURL" -eq 0 ] && [ "$HAS_WGET" -eq 0 ]; then
    echo "   ✗ нет curl и wget"
    return 1
  fi

  rm -f "$out"
  ifaces="${DL_IFACES:-$DEFAULT_IFACES}"

  try_ok() {
    [ -s "$out" ] || return 1
    [ "$(wc -c < "$out" 2>/dev/null || echo 0)" -ge "$min_size" ]
  }

  # 1) Напрямую (без привязки к iface)
  echo "   ↻ напрямую (макс ${direct_secs}с) ..."
  if _dl_once "$url" "$out" "$direct_secs" "" "" ""; then
    if try_ok; then
      echo "   ✓ напрямую ($(du -h "$out" | awk '{print $1}'))"
      return 0
    fi
  fi
  rm -f "$out"

  # 2) HTTP-зеркала GitHub
  case "$url" in
    https://github.com/*|https://api.github.com/*|https://raw.githubusercontent.com/*|https://objects.githubusercontent.com/*)
      for px in $GH_PROXIES; do
        px_label=$(echo "$px" | sed 's|https://||;s|/$||')
        echo "   ↻ зеркало $px_label (макс ${try_secs}с) ..."
        if _dl_once "$url" "$out" "$try_secs" "" "" "$px"; then
          if try_ok; then
            echo "   ✓ зеркало/$px_label ($(du -h "$out" | awk '{print $1}'))"
            return 0
          fi
        fi
        rm -f "$out"
      done
      ;;
  esac

  # 3) Туннель-интерфейсы (nwg0, t2s0, …) — в конце
  for iface in $ifaces; do
    [ "$iface" = "__default__" ] && continue
    if ! iface_exists "$iface"; then
      echo "   ⏭  $iface — нет интерфейса"
      continue
    fi
    label="$iface"
    curl_iface="--interface $iface"
    _ip=$(iface_ip "$iface")
    [ -n "$_ip" ] && wget_bind="--bind-address=$_ip" || wget_bind=""

    echo "   ↻ туннель $label (макс ${try_secs}с) ..."
    if _dl_once "$url" "$out" "$try_secs" "$curl_iface" "$wget_bind" ""; then
      if try_ok; then
        echo "   ✓ туннель/$label ($(du -h "$out" | awk '{print $1}'))"
        return 0
      fi
    fi
    rm -f "$out"
  done

  echo "   ✗ не удалось скачать"
  return 1
}

# GitHub API для списков/меню: короткие таймауты, 2 зеркала по очереди, без туннелей
# GH_API_CONNECT / GH_API_MAX — можно переопределить
fetch_github_api() {
  url="$1"
  _out=""
  _ct="${GH_API_CONNECT:-3}"
  _mt="${GH_API_MAX:-6}"
  _px_fast=$(echo "$GH_PROXIES" | awk '{print $1, $2}')

  if command -v curl >/dev/null 2>&1; then
    _out=$(curl -s --connect-timeout "$_ct" --max-time "$_mt" "$url" 2>/dev/null) || true
    if [ -n "$_out" ]; then
      printf '%s\n' "$_out"
      return 0
    fi
    for px in $_px_fast; do
      [ -n "$px" ] || continue
      _out=$(curl -s --connect-timeout "$_ct" --max-time "$_mt" "${px}${url}" 2>/dev/null) || true
      if [ -n "$_out" ]; then
        printf '%s\n' "$_out"
        return 0
      fi
    done
  elif command -v wget >/dev/null 2>&1; then
    _out=$(wget -q -T "$_mt" -O - "$url" 2>/dev/null) || true
    if [ -n "$_out" ]; then
      printf '%s\n' "$_out"
      return 0
    fi
    for px in $_px_fast; do
      [ -n "$px" ] || continue
      _out=$(wget -q -T "$_mt" -O - "${px}${url}" 2>/dev/null) || true
      if [ -n "$_out" ]; then
        printf '%s\n' "$_out"
        return 0
      fi
    done
  fi
  return 1
}

# fetch текста (HTML/прочее): default → proxy → интерфейсы
fetch_text() {
  url="$1"
  try_secs="${FETCH_TEXT_TIMEOUT:-8}"
  short_secs=5
  ifaces="${DL_IFACES:-$DEFAULT_IFACES}"

  HAS_CURL=0
  HAS_WGET=0
  command -v curl >/dev/null 2>&1 && HAS_CURL=1
  command -v wget >/dev/null 2>&1 && HAS_WGET=1
  [ "$HAS_CURL" -eq 1 ] || [ "$HAS_WGET" -eq 1 ] || return 1

  tmpf=$(mktemp 2>/dev/null || echo "/tmp/ft_$$")

  # 1) Прямой канал без run_timeout (быстрее на Entware)
  if [ "$HAS_CURL" -eq 1 ]; then
    curl -sL --connect-timeout 5 --max-time "$short_secs" -o "$tmpf" "$url" 2>/dev/null || true
    if [ -s "$tmpf" ]; then
      cat "$tmpf"
      rm -f "$tmpf"
      return 0
    fi
    rm -f "$tmpf"
  fi

  # 2) HTTP-прокси для GitHub
  case "$url" in
    https://github.com/*|https://api.github.com/*|https://raw.githubusercontent.com/*)
      for px in $GH_PROXIES; do
        if [ "$HAS_CURL" -eq 1 ]; then
          curl -sL --connect-timeout 5 --max-time "$short_secs" -o "$tmpf" "${px}${url}" 2>/dev/null || true
          if [ -s "$tmpf" ]; then
            cat "$tmpf"
            rm -f "$tmpf"
            return 0
          fi
          rm -f "$tmpf"
        fi
      done
      ;;
  esac

  # 3) Интерфейсы (туннели)
  for iface in $ifaces; do
    [ "$iface" = "__default__" ] && continue
    iface_exists "$iface" || continue
    curl_iface="--interface $iface"
    _ip=$(iface_ip "$iface")
    [ -n "$_ip" ] && wget_bind="--bind-address=$_ip" || wget_bind=""
    if _dl_once "$url" "$tmpf" "$try_secs" "$curl_iface" "$wget_bind" ""; then
      if [ -s "$tmpf" ]; then
        cat "$tmpf"
        rm -f "$tmpf"
        return 0
      fi
    fi
    rm -f "$tmpf"
  done

  rm -f "$tmpf"
  return 1
}

# Показать body релиза из GitHub API JSON по tag_name
show_changelog() {
  _json="$1"
  _tag="$2"
  [ -n "$_json" ] && [ -n "$_tag" ] || { echo "   (changelog недоступен)"; return 1; }
  echo ""
  echo "========== Changelog: $_tag =========="
  echo "$_json" | sed -n "/\"tag_name\": *\"$_tag\"/,/\"body\":/p" | tail -n 1 | \
    sed 's/^[[:space:]]*"body":[[:space:]]*"//; s/\",$//; s/"$//; s/\\r\\n/\n/g; s/\\n/\n/g; s/\\"/"/g; s/\\\//\//g'
  echo "======================================"
  echo ""
}

# Предупреждение перед force-reinstall / force-downgrade

# Номер changelog из ввода cN / CN / сN / СН (кириллица).
# BusyBox grep часто не матчит UTF-8 в [сС] — поэтому без character class.
# stdout: число или пусто
changelog_num() {
  _in="$1"
  [ -n "$_in" ] || return 1
  # латиница c/C + цифры
  case "$_in" in
    [cC]*)
      _rest="${_in#[cC]}"
      if [ -n "$_rest" ] && echo "$_rest" | grep -qE '^[0-9]+$'; then
        echo "$_rest"
        return 0
      fi
      ;;
  esac
  # кириллица «с»/«С» (UTF-8) — без [сС] в grep (busybox)
  _rest=$(printf '%s' "$_in" | sed 's/^с//;s/^С//')
  if [ -n "$_rest" ] && [ "$_rest" != "$_in" ] && echo "$_rest" | grep -qE '^[0-9]+$'; then
    echo "$_rest"
    return 0
  fi
  return 1
}

warn_force_backup() {
  echo ""
  echo "⚠ ВНИМАНИЕ: перед переустановкой или откатом версии сделайте бэкап настроек AWGM!"
  if [ "$(yes_no "Продолжить установку? [Y/n]: " "y")" != "1" ]; then
    echo "→ установка отменена"
    return 1
  fi
  return 0
}

# Зависимости awg-manager (часто не в кэше opkg без update)
ensure_awg_deps() {
  printf '%b\n' "${green}→ Проверка зависимостей (ip-full, wireguard-tools, conntrack)...${reset}"
  opkg update 2>/dev/null || true
  for _dep in ip-full wireguard-tools conntrack; do
    if opkg list-installed 2>/dev/null | grep -q "^${_dep} "; then
      printf '%b\n' "   ${green}✓${reset} $_dep уже установлен"
    else
      printf '%b\n' "   ${green}→ установка $_dep ...${reset}"
      if opkg install "$_dep" 2>/dev/null; then
        printf '%b\n' "   ${green}✓ $_dep${reset}"
      else
        printf '%b\n' "   ${yellow}⚠ не удалось установить $_dep (продолжаем)${reset}"
      fi
    fi
  done
}

# opkg install локального IPK; при ошибке архитектуры/depends — повтор с force
# $1 = флаги (может быть пусто), $2 = путь к .ipk
opkg_install_ipk() {
  _flags="$1"
  _path="$2"
  # shellcheck disable=SC2086
  if opkg install $_flags "$_path"; then
    return 0
  fi
  echo "   ⚠ обычная установка не удалась — пробуем --force-depends ..."
  # shellcheck disable=SC2086
  if opkg install $_flags --force-depends "$_path"; then
    return 0
  fi
  echo "   ⚠ всё ещё ошибка — пробуем --force-depends --force-overwrite ..."
  # shellcheck disable=SC2086
  opkg install $_flags --force-depends --force-overwrite "$_path"
  return $?
}

# Установка IPK awg-manager с умным выбором opkg-флагов.
# $1 = путь к .ipk, $2 = целевая версия (без v)
# missing / upgrade → opkg install
# same              → --force-reinstall (+ warn)  — только при совпадении версии
# downgrade         → --force-downgrade (+ warn)
install_awg_ipk() {
  _ipk="$1"
  _new="$2"
  _cur=$(opkg list-installed 2>/dev/null | awk '/^awg-manager /{print $3; exit}')

  # абсолютный путь — надёжнее для opkg на Entware
  case "$_ipk" in
    /*) _ipk_path="$_ipk" ;;
    *)  _ipk_path="$(pwd)/$_ipk" ;;
  esac
  [ -f "$_ipk_path" ] || { echo "❌ нет файла $_ipk_path"; return 1; }

  ensure_awg_deps

  if [ -z "$_cur" ]; then
    printf '%b\n' "${green}📦 Установка awg-manager $_new ...${reset}"
    opkg_install_ipk "" "$_ipk_path"
    return $?
  fi

  if [ "$_cur" = "$_new" ]; then
    printf '%b\n' "${green}📦 Переустановка той же версии $_new ...${reset}"
    warn_force_backup || return 2
    opkg_install_ipk "--force-reinstall" "$_ipk_path"
    return $?
  fi

  _cmp=$(ver_cmp "$_new" "$_cur")
  if [ "$_cmp" = "1" ]; then
    printf '%b\n' "${green}📦 Обновление awg-manager: $_cur → $_new ...${reset}"
    opkg_install_ipk "" "$_ipk_path"
    return $?
  fi

  printf '%b\n' "${green}📦 Откат awg-manager: $_cur → $_new ...${reset}"
  warn_force_backup || return 2
  opkg_install_ipk "--force-downgrade" "$_ipk_path"
  return $?
}


# Остановить FIRC / awgm-route runtime перед upgrade/remove
stop_firc_runtime() {
  printf '%b\n' "${green}→ остановка FIRC / awgm-route runtime ...${reset}"
  [ -x /opt/etc/init.d/S99firc ] && /opt/etc/init.d/S99firc stop 2>/dev/null || true
  [ -x /opt/etc/init.d/S99awgm-route ] && /opt/etc/init.d/S99awgm-route stop 2>/dev/null || true
  for _p in fircd tunvless; do
    _pids=$(pidof "$_p" 2>/dev/null || true)
    if [ -n "$_pids" ]; then
      # shellcheck disable=SC2086
      kill $_pids 2>/dev/null || true
      sleep 1
      # shellcheck disable=SC2086
      kill -9 $_pids 2>/dev/null || true
    fi
  done
  sleep 1
  if pidof fircd >/dev/null 2>&1 || pidof tunvless >/dev/null 2>&1; then
    printf '%b\n' "${yellow}⚠ процессы FIRC ещё работают — может понадобиться --force-remove${reset}"
    return 1
  fi
  echo "   ✓ runtime остановлен"
  return 0
}

# Запуск FIRC после успешной установки/обновления или при отмене
start_firc_runtime() {
  printf '%b\n' "${green}→ запуск FIRC / awgm-route runtime ...${reset}"
  if [ -x /opt/etc/init.d/S99firc ]; then
    /opt/etc/init.d/S99firc start 2>/dev/null || /opt/etc/init.d/S99firc restart 2>/dev/null || true
  elif [ -x /opt/etc/init.d/S99awgm-route ]; then
    /opt/etc/init.d/S99awgm-route start 2>/dev/null || true
  elif [ -x /opt/sbin/fircd ]; then
    /opt/sbin/fircd 2>/dev/null &
  fi
  sleep 1
  if pidof fircd >/dev/null 2>&1 || pidof tunvless >/dev/null 2>&1; then
    echo "   ✓ runtime запущен"
    return 0
  fi
  printf '%b\n' "${yellow}⚠ не удалось подтвердить запуск fircd (проверьте: /opt/etc/init.d/S99firc start)${reset}"
  return 1
}


# Установка IPK awgm-route (официальный, hoaxisr/awg-manager tags awgm-route-*)
# $1 = путь к .ipk, $2 = целевая версия
install_route_ipk() {
  _ipk="$1"
  _new="$2"
  _cur=$(opkg list-installed 2>/dev/null | awk '/^awgm-route /{print $3; exit}')
  _stopped=0

  case "$_ipk" in
    /*) _ipk_path="$_ipk" ;;
    *)  _ipk_path="$(pwd)/$_ipk" ;;
  esac
  [ -f "$_ipk_path" ] || { echo "❌ нет файла $_ipk_path"; return 1; }

  if [ -z "$_cur" ]; then
    printf '%b\n' "${green}📦 Установка awgm-route $_new ...${reset}"
    if opkg_install_ipk "" "$_ipk_path"; then
      start_firc_runtime || true
      return 0
    fi
    return 1
  fi

  # prerm падает, если FIRC/туннели ещё запущены
  stop_firc_runtime || true
  _stopped=1

  if [ "$_cur" = "$_new" ]; then
    printf '%b\n' "${green}📦 Переустановка той же версии $_new ...${reset}"
    if [ "$(yes_no "Переустановить awgm-route $_new? [y/N]: " "n")" != "1" ]; then
      echo "→ отменено"
      start_firc_runtime || true
      return 2
    fi
    if opkg_install_ipk "--force-reinstall" "$_ipk_path"; then
      start_firc_runtime || true
      return 0
    fi
    echo "   ⚠ повтор: --force-reinstall --force-remove ..."
    stop_firc_runtime || true
    if opkg install --force-reinstall --force-remove --force-depends --force-overwrite "$_ipk_path"; then
      start_firc_runtime || true
      return 0
    fi
    start_firc_runtime || true
    return 1
  fi

  _cmp=$(ver_cmp "$_new" "$_cur")
  if [ "$_cmp" = "1" ]; then
    printf '%b\n' "${green}📦 Обновление awgm-route: $_cur → $_new ...${reset}"
    if opkg_install_ipk "" "$_ipk_path"; then
      start_firc_runtime || true
      return 0
    fi
    echo "   ⚠ prerm/upgrade не удался — повтор после stop + --force-remove ..."
    stop_firc_runtime || true
    if opkg install --force-remove --force-depends --force-overwrite "$_ipk_path"; then
      start_firc_runtime || true
      return 0
    fi
    start_firc_runtime || true
    return 1
  fi

  printf '%b\n' "${green}📦 Откат awgm-route: $_cur → $_new ...${reset}"
  if [ "$(yes_no "Откатить awgm-route до $_new? [y/N]: " "n")" != "1" ]; then
    echo "→ отменено"
    start_firc_runtime || true
    return 2
  fi
  if opkg_install_ipk "--force-downgrade" "$_ipk_path"; then
    start_firc_runtime || true
    return 0
  fi
  stop_firc_runtime || true
  if opkg install --force-downgrade --force-remove --force-depends --force-overwrite "$_ipk_path"; then
    start_firc_runtime || true
    return 0
  fi
  start_firc_runtime || true
  return 1
}


# ---------------------------------------------------------------------------
# Архитектура и установленные версии
# ---------------------------------------------------------------------------
# Нормализация как в nfqws-menu: mipsel* ДО mips*
_arch_normalize() {
  case "$1" in
    aarch64*|arm64*)                    echo "aarch64" ;;
    armv7*|armv6*|arm*)                 echo "" ;;
    mipsel*|mipselsf*|mips64el*)        echo "mipsel" ;;
    mips*|mipssf*)                      echo "mips" ;;
    x86_64*|amd64*|x64*)                echo "x86_64" ;;
    i[3-6]86*|x86*|i686*)               echo "x86" ;;
    *)                                  echo "" ;;
  esac
}

# Лучшая строка «arch NAME PRIORITY» (opkg print-architecture / opkg.conf)
_arch_pick_best() {
  awk '
    $1 == "arch" && $2 != "" && $2 != "all" && $2 != "noarch" {
      p = $3 + 0
      n = $2
      bonus = 0
      if (n ~ /^mipsel/ || n ~ /^mipselsf/ || n ~ /^mips64el/) bonus = 2
      else if (n ~ /^aarch64/ || n ~ /^arm64/) bonus = 2
      score = p * 10 + bonus
      if (score > best) { best = score; name = n }
    }
    END { if (name != "") print name }
  '
}

_arch_from_opkg() {
  for _opkg in opkg /opt/bin/opkg /opt/sbin/opkg; do
    command -v "$_opkg" >/dev/null 2>&1 || [ -x "$_opkg" ] || continue
    _r=$("$_opkg" print-architecture 2>/dev/null | _arch_pick_best)
    if [ -n "$_r" ]; then
      echo "$_r"
      return 0
    fi
  done
  return 1
}

# /opt/etc/opkg.conf — arch … или URL src/gz (mipselsf-k3.4, aarch64-k3.10, …)
_arch_from_opkg_conf() {
  _conf="${1:-/opt/etc/opkg.conf}"
  [ -f "$_conf" ] || return 1
  _name=$(grep -E '^[[:space:]]*arch[[:space:]]+' "$_conf" 2>/dev/null | _arch_pick_best)
  if [ -n "$_name" ]; then
    echo "$_name"
    return 0
  fi
  _from_url=""
  while IFS= read -r _line || [ -n "$_line" ]; do
    case "$_line" in
      src/gz*|src\ *)
        case "$_line" in
          *mipselsf*|*mips64el*) _from_url="mipselsf"; break ;;
          *mipssf*)              _from_url="mipssf"; break ;;
          *aarch64*|*arm64*)     _from_url="aarch64"; break ;;
          */x64*|*x86_64*)       _from_url="x86_64"; break ;;
          */x86*|*i386*)         _from_url="x86"; break ;;
        esac
        ;;
    esac
  done < "$_conf"
  [ -n "$_from_url" ] && echo "$_from_url" && return 0
  return 1
}

detect_arch() {
  ARCH=""
  ARCH_RAW=""
  ARCH_SOURCE=""

  # 1) opkg print-architecture (как nfqws-menu)
  ARCH_RAW=$(_arch_from_opkg) || ARCH_RAW=""
  ARCH=$(_arch_normalize "$ARCH_RAW")
  [ -n "$ARCH" ] && ARCH_SOURCE="opkg"

  # 2) /opt/etc/opkg.conf
  if [ -z "$ARCH" ]; then
    ARCH_RAW=$(_arch_from_opkg_conf /opt/etc/opkg.conf) || ARCH_RAW=""
    ARCH=$(_arch_normalize "$ARCH_RAW")
    [ -n "$ARCH" ] && ARCH_SOURCE="conf"
  fi

  # 3) uname -m — mips* на Keenetic часто врёт, не используем (как nfqws-menu)
  if [ -z "$ARCH" ]; then
    _um=$(uname -m 2>/dev/null || true)
    case "$_um" in
      mips|mipsel|mips64|mips64el|"") ;;
      *)
        _cand=$(_arch_normalize "$_um")
        if [ -n "$_cand" ]; then
          ARCH="$_cand"
          ARCH_RAW="$_um"
          ARCH_SOURCE="uname"
        fi
        ;;
    esac
  fi

  case "$ARCH" in
    aarch64)
      IPK_PAT="awg-manager_.*_aarch64-3.10-kn_compressed\\.ipk"
      SB_PAT="(singbox|awgm-box)-.*-aarch64-3.10_compressed"
      ARCH_SUFFIX="aarch64-3.10-kn"
      ARCH_REPO="aarch64-k3.10"
      SB_ARCH_SUFFIX="aarch64-3.10"
      ;;
    mipsel)
      IPK_PAT="awg-manager_.*_mipsel-3.4-kn_compressed\\.ipk"
      SB_PAT="(singbox|awgm-box)-.*-mipsel-3.4_compressed"
      ARCH_SUFFIX="mipsel-3.4-kn"
      ARCH_REPO="mipsel-k3.4"
      SB_ARCH_SUFFIX="mipsel-3.4"
      ;;
    mips)
      IPK_PAT="awg-manager_.*_mips-3.4-kn_compressed\\.ipk"
      SB_PAT="(singbox|awgm-box)-.*-mips-3.4_compressed"
      ARCH_SUFFIX="mips-3.4-kn"
      ARCH_REPO="mips-k3.4"
      SB_ARCH_SUFFIX="mips-3.4"
      ;;
    *)
      printf '%b\n' "${red}❌ Неизвестная архитектура: ${ARCH_RAW:-пусто}${reset}"
      echo "Диагностика (как nfqws-menu: opkg → opkg.conf → uname):"
      echo "  PATH=$PATH"
      echo "  which opkg: $(command -v opkg 2>/dev/null || echo нет)"
      echo "  opkg print-architecture:"
      (opkg print-architecture 2>&1 || /opt/bin/opkg print-architecture 2>&1 || true) | sed 's/^/    /'
      echo "  uname -m: $(uname -m 2>/dev/null || echo ?)"
      if [ -f /opt/etc/opkg.conf ]; then
        echo "  opkg.conf:"
        grep -E '^[[:space:]]*(arch|src)' /opt/etc/opkg.conf 2>/dev/null | sed 's/^/    /' || true
      else
        echo "  opkg.conf: нет"
      fi
      exit 1
      ;;
  esac

  # A — для совместимости со старым выводом
  A="${ARCH_RAW:-$ARCH}"
  case "$ARCH_SOURCE" in
    opkg) printf '%b\n' "✅ Архитектура: $A → $ARCH" ;;
    conf) printf '%b\n' "${yellow}✅ Архитектура: $A → $ARCH${reset} (из opkg.conf)" ;;
    uname) printf '%b\n' "${yellow}✅ Архитектура: $A → $ARCH${reset} (из uname)" ;;
    *) echo "✅ Архитектура: $A → $ARCH" ;;
  esac
}



# Размер файла в человекочитаемом виде (напр. 3.2M)
file_hsize() {
  [ -f "$1" ] || { echo "?"; return; }
  if du -h "$1" >/dev/null 2>&1; then
    du -h "$1" 2>/dev/null | awk '{print $1}'
  else
    wc -c < "$1" 2>/dev/null | awk '{
      if ($1>=1048576) printf "%.1fM\n", $1/1048576
      else if ($1>=1024) printf "%.0fK\n", $1/1024
      else print $1
    }'
  fi
}

# Размер файла в байтах (0 если нет)
file_bytes() {
  [ -f "$1" ] || { echo 0; return; }
  wc -c < "$1" 2>/dev/null | tr -d ' \n' || echo 0
}

# UPX только по размеру (без чтения содержимого):
#   awg-manager UPX ≪ 10M,  обычная ~26M
#   sing-box    UPX ≪ 20M,  обычная ~55M
# $1=bin $2=порог_байт (ниже = UPX)
build_kind_label() {
  _bin="$1"
  _thr="${2:-10485760}"
  if [ ! -f "$_bin" ]; then
    echo ""
    return
  fi
  _b=$(file_bytes "$_bin")
  _sz=$(file_hsize "$_bin")
  if [ "${_b:-0}" -gt 0 ] 2>/dev/null && [ "$_b" -lt "$_thr" ] 2>/dev/null; then
    echo "UPX (${_sz})"
  else
    echo "${_sz}"
  fi
}


resolve_sb_bin() {
  if [ -x "$SINGBOX_DIR/$SB_BIN_PRIMARY" ]; then
    echo "$SINGBOX_DIR/$SB_BIN_PRIMARY"
  elif [ -x "$SINGBOX_DIR/$SB_BIN_LEGACY" ]; then
    echo "$SINGBOX_DIR/$SB_BIN_LEGACY"
  elif command -v awgm-box >/dev/null 2>&1; then
    command -v awgm-box
  elif command -v sing-box >/dev/null 2>&1; then
    command -v sing-box
  else
    echo ""
  fi
}

detect_installed() {
  CUR_AWG=$(opkg list-installed 2>/dev/null | awk '/^awg-manager /{print $3; exit}')
  [ -z "$CUR_AWG" ] && CUR_AWG=""

  # бинарник: сначала известные пути (без медленного opkg files)
  CUR_AWG_BIN=""
  CUR_AWG_KIND=""
  if [ -n "$CUR_AWG" ]; then
    for _p in /opt/sbin/awg-manager /opt/bin/awg-manager; do
      if [ -x "$_p" ]; then CUR_AWG_BIN="$_p"; break; fi
    done
    [ -z "$CUR_AWG_BIN" ] && CUR_AWG_BIN=$(command -v awg-manager 2>/dev/null || true)
    # порог 10M
    [ -n "$CUR_AWG_BIN" ] && CUR_AWG_KIND=$(build_kind_label "$CUR_AWG_BIN" 10485760)
  fi

  CUR_ROUTE=$(opkg list-installed 2>/dev/null | awk '/^awgm-route /{print $3; exit}')
  [ -z "$CUR_ROUTE" ] && CUR_ROUTE=""

  CUR_SB_RAW=""
  CUR_SB_VER=""
  CUR_SB_KIND=""
  CUR_SB_BIN=$(resolve_sb_bin)

  # meta (awgm-box / sing-box) — без запуска бинарника
  for _meta in "$SINGBOX_DIR/awgm-box.meta.json" "$SINGBOX_DIR/sing-box.meta.json"; do
    if [ -f "$_meta" ]; then
      CUR_SB_VER=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_meta" | head -1)
      [ -n "$CUR_SB_VER" ] && { CUR_SB_RAW="$CUR_SB_VER"; break; }
    fi
  done

  # Fallback: version из бинарника awgm-box или sing-box
  if [ -z "$CUR_SB_VER" ] && [ -n "$CUR_SB_BIN" ] && [ -x "$CUR_SB_BIN" ]; then
    CUR_SB_RAW=$("$CUR_SB_BIN" version 2>/dev/null | head -1 || true)
    if [ -n "$CUR_SB_RAW" ]; then
      CUR_SB_VER=$(echo "$CUR_SB_RAW" | sed -n 's/.*[Vv]ersion[[:space:]]*//p' | awk '{print $1}')
      [ -z "$CUR_SB_VER" ] && CUR_SB_VER=$(echo "$CUR_SB_RAW" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+[^[:space:]]*' | head -1 || true)
    fi
  fi

  if [ -n "$CUR_SB_BIN" ] && [ -x "$CUR_SB_BIN" ]; then
    CUR_SB_KIND=$(build_kind_label "$CUR_SB_BIN" 20971520)
  fi
}

show_installed() {
  echo "Сейчас на роутере:"
  if [ -n "$CUR_AWG" ]; then
    if [ -n "$CUR_AWG_KIND" ]; then
      echo "   awg-manager : $CUR_AWG  · $CUR_AWG_KIND"
    else
      echo "   awg-manager : $CUR_AWG"
    fi
  else
    echo "   awg-manager : не установлен"
  fi
  if [ -n "$CUR_SB_VER" ]; then
    if [ -n "$CUR_SB_KIND" ]; then
      echo "   sing-box    : $CUR_SB_VER  · $CUR_SB_KIND"
    else
      echo "   sing-box    : $CUR_SB_VER"
    fi
  elif [ -n "$CUR_SB_RAW" ]; then
    _sb=$(echo "$CUR_SB_RAW" | sed -n 's/.*[Vv]ersion[[:space:]]*//p' | awk '{print $1}')
    [ -z "$_sb" ] && _sb="$CUR_SB_RAW"
    if [ -n "$CUR_SB_KIND" ]; then
      echo "   sing-box    : $_sb  · $CUR_SB_KIND"
    else
      echo "   sing-box    : $_sb"
    fi
  else
    echo "   sing-box    : не найден"
  fi
  if [ -n "$CUR_ROUTE" ]; then
    echo "   awgm-route  : $CUR_ROUTE"
  else
    echo "   awgm-route  : не установлен"
  fi
  echo ""
}

# Записать версию (+ kind) в meta.json (для быстрого чтения в меню)
# $1=version $2=kind (upx|official, необязательно)
write_sb_meta() {
  _ver="$1"
  _kind="${2:-}"
  [ -n "$_ver" ] || return 0
  mkdir -p "$SINGBOX_DIR" 2>/dev/null || true
  if [ -n "$_kind" ]; then
    _js=$(printf '{"version":"%s","kind":"%s"}\n' "$_ver" "$_kind")
  else
    _js=$(printf '{"version":"%s"}\n' "$_ver")
  fi
  printf '%s' "$_js" > "$SINGBOX_DIR/awgm-box.meta.json" 2>/dev/null || true
  printf '%s' "$_js" > "$SINGBOX_DIR/sing-box.meta.json" 2>/dev/null || true
}


# ---------------------------------------------------------------------------
# Релиз compressed
# ---------------------------------------------------------------------------
# Свободное место (КБ) для /opt; пусто если неизвестно.
# Keenetic/BusyBox df: колонка Type сдвигает Available на $5; размеры могут быть 66.5M.
# DEBUG_DF=1 — сырой df в stderr
get_free_kb() {
  _df_to_kb() {
    # stdin: вывод df; stdout: килобайты или пусто
    awk '
      BEGIN { avail_col = 0 }
      NR == 1 {
        for (i = 1; i <= NF; i++) {
          if ($i == "Available" || $i == "Avail") avail_col = i
        }
        # без заголовка: если есть Type (поле 2 не число и не /) — Available = 5, иначе 4
        if (avail_col == 0) next
        next
      }
      {
        if (avail_col == 0) {
          # эвристика: Type присутствует если $2 ~ /[a-z]/ и $3 похож на размер
          if ($2 ~ /^[a-zA-Z]/ && $3 ~ /^[0-9]/) col = 5
          else col = 4
        } else col = avail_col
        v = $col
        if (v == "" || v == "-") next
        if (v ~ /^[0-9]+$/) { print v; exit }
        if (match(v, /^[0-9]+(\.[0-9]+)?[KkMmGgTt]/)) {
          n = v + 0
          u = v
          gsub(/[0-9.]/, "", u)
          if (u ~ /[Kk]/) print int(n)
          else if (u ~ /[Mm]/) print int(n * 1024)
          else if (u ~ /[Gg]/) print int(n * 1024 * 1024)
          else if (u ~ /[Tt]/) print int(n * 1024 * 1024 * 1024)
          else print int(n)
          exit
        }
      }
    '
  }

  _kb=""
  for _target in /opt /opt/ /; do
    [ -e "$_target" ] || continue
    _kb=$(df -Pk "$_target" 2>/dev/null | _df_to_kb)
    [ -n "$_kb" ] && break
    _kb=$(df -k "$_target" 2>/dev/null | _df_to_kb)
    [ -n "$_kb" ] && break
  done
  if [ -z "$_kb" ]; then
    _kb=$(df -k 2>/dev/null | awk '
      BEGIN { avail_col = 0 }
      NR == 1 {
        for (i = 1; i <= NF; i++)
          if ($i == "Available" || $i == "Avail") avail_col = i
        next
      }
      $NF == "/opt" || $NF ~ /^\/opt\// {
        col = (avail_col ? avail_col : 5)
        v = $col
        if (v ~ /^[0-9]+$/) { print v; exit }
        if (match(v, /^[0-9]+(\.[0-9]+)?[Mm]/)) { print int((v+0)*1024); exit }
        if (match(v, /^[0-9]+(\.[0-9]+)?[Gg]/)) { print int((v+0)*1024*1024); exit }
      }
    ')
  fi

  if [ -n "$DEBUG_DF" ]; then
    echo "DEBUG_DF: parsed_kb=${_kb:-empty}" >&2
    echo "DEBUG_DF: df -k /opt:" >&2
    df -k /opt 2>&1 >&2 || true
  fi
  # пустая строка = неизвестно; "0" = реально ноль
  echo "${_kb}"
}

# Байты → короткая метка ~12M
bytes_to_label() {
  _b="${1:-0}"
  if [ "$_b" -ge 1048576 ] 2>/dev/null; then
    echo "$(( (_b + 524288) / 1048576 ))M"
  elif [ "$_b" -ge 1024 ] 2>/dev/null; then
    echo "$(( (_b + 512) / 1024 ))K"
  else
    echo "${_b}B"
  fi
}

# КБ → метка
kb_to_label() {
  bytes_to_label $(( ${1:-0} * 1024 ))
}

# Размер ассета (байт) из JSON релиза по имени файла
asset_size_bytes() {
  _name="$1"
  _json="$2"
  [ -n "$_name" ] && [ -n "$_json" ] || { echo 0; return; }
  # объект ассета: "name":"...","size":N  или size раньше name
  echo "$_json" | tr '{' '\n' | grep -F "\"$_name\"" | head -1 | \
    grep -oE '"size"[[:space:]]*:[[:space:]]*[0-9]+' | head -1 | grep -oE '[0-9]+' || echo 0
}

fetch_release_assets() {
  API_JSON=$(fetch_github_api "https://api.github.com/repos/${REPO}/releases/tags/${TAG}" || true)
  ASSETS=$(echo "$API_JSON" | grep -oE '"browser_download_url":[[:space:]]*"[^"]+"' | sed 's/.*"\([^"]*\)"/\1/' || true)

  # HTML fallback — только быстрый curl (без туннелей, чтобы не ждать минутами)
  if [ -z "$ASSETS" ] && command -v curl >/dev/null 2>&1; then
    _html_url="https://github.com/${REPO}/releases/expanded_assets/${TAG}"
    HTML=$(curl -sL --connect-timeout 3 --max-time 6 "$_html_url" 2>/dev/null || true)
    if [ -z "$HTML" ]; then
      HTML=$(curl -sL --connect-timeout 3 --max-time 6 "https://gh-proxy.com/$_html_url" 2>/dev/null || true)
    fi
    ASSETS=$(echo "$HTML" | grep -oE 'href="[^"]*releases/download/[^"]+"' | sed 's/href="//;s/"$//' | while read -r p; do
      case "$p" in
        http*) echo "$p" ;;
        /*) echo "https://github.com$p" ;;
      esac
    done || true)
  fi

  if [ -z "$ASSETS" ]; then
    echo "⚠ Список файлов релиза недоступен (сеть). Меню без «Доступно в релизе»."
    NEW_AWG=""; NEW_SB=""; IPK_URL=""; SB_URL=""; IPK_NAME=""; SB_NAME=""
    SIZE_AWG_OFF_KB=46080
    SIZE_SB_OFF_KB=59392
    SIZE_AWG_UPX_KB=11264; SIZE_SB_UPX_KB=13312
    SIZE_ROUTE_OFF_KB=7168
    SIZE_AWG_FULL_KB=73728
    FREE_KB=$(get_free_kb)
    return 0
  fi

  # Канал обновления: stable ↔ только stable; dev ↔ только крайний dev
  IPK_URL=$(pick_awg_ipk_url "$ASSETS" "$IPK_PAT")
  SB_URL=$(echo "$ASSETS" | grep -E "$SB_PAT" | sort -V | tail -1)

  IPK_NAME=""
  SB_NAME=""
  NEW_AWG=""
  NEW_SB=""
  [ -n "$IPK_URL" ] && IPK_NAME=$(basename "$IPK_URL")
  [ -n "$SB_URL" ] && SB_NAME=$(basename "$SB_URL")

  if [ -n "$IPK_NAME" ]; then
    NEW_AWG=$(echo "$IPK_NAME" | sed -n 's/^awg-manager_\([^_]*\)_.*/\1/p')
  fi
  if [ -n "$SB_NAME" ]; then
    NEW_SB=$(echo "$SB_NAME" | sed -n -e 's/^singbox-\(.*\)-\(aarch64\|mipsel\|mips\)-.*/\1/p' -e 's/^awgm-box-\(.*\)-\(aarch64\|mipsel\|mips\)-.*/\1/p' | head -1)
  fi

  # Оценки места (КБ): свободно ≈ размер пакета + запас
  # [1] официальный awg-manager ~45M, [2] UPX ~11M, [6] full ~60–120M
  SIZE_AWG_OFF_KB=46080     # ~45M
  SIZE_SB_OFF_KB=59392      # ~58M
  SIZE_AWG_UPX_KB=11264     # ~11M
  SIZE_SB_UPX_KB=13312      # ~13M
  SIZE_ROUTE_OFF_KB=7168    # ~7M
  SIZE_AWG_FULL_KB=73728    # ~72M (IPK ~57–65M + запас)

  # UPX: реальный размер compressed-ассета из нашего релиза
  _awg_b=$(asset_size_bytes "$IPK_NAME" "$API_JSON")
  _sb_b=$(asset_size_bytes "$SB_NAME" "$API_JSON")
  if [ "${_awg_b:-0}" -gt 1000 ] 2>/dev/null; then
    SIZE_AWG_UPX_KB=$(( (_awg_b * 2 / 1024) + 1024 ))
  fi
  if [ "${_sb_b:-0}" -gt 1000 ] 2>/dev/null; then
    SIZE_SB_UPX_KB=$(( (_sb_b * 2 / 1024) + 1024 ))
  fi

  # Официальный: уточнить по размеру IPK с hoaxisr при наличии
  _off_ver="${NEW_AWG:-$CUR_AWG}"
  if [ -n "$_off_ver" ] && [ -n "$ARCH_SUFFIX" ]; then
    _off_name="awg-manager_${_off_ver}_${ARCH_SUFFIX}.ipk"
    _off_json=$(fetch_github_api "https://api.github.com/repos/hoaxisr/awg-manager/releases/tags/v${_off_ver}" 2>/dev/null || true)
    _off_b=$(asset_size_bytes "$_off_name" "$_off_json")
    if [ "${_off_b:-0}" -gt 100000 ] 2>/dev/null; then
      SIZE_AWG_OFF_KB=$(( _off_b / 1024 + 2048 ))
    fi
  fi

  FREE_KB=$(get_free_kb)
}

show_available() {
  echo "Доступно в релизе:"

  # Жёлтый/⚡ только если пакет уже стоит и в релизе есть новее
  AWG_HL=0
  if [ -n "$NEW_AWG" ] && [ -n "$CUR_AWG" ]; then
    _c=$(ver_cmp "$NEW_AWG" "$CUR_AWG")
    [ "$_c" = "1" ] && AWG_HL=1
  fi
  AWG_LINE="   awg-manager : ${NEW_AWG:-—}"
  [ "$AWG_HL" = "1" ] && AWG_LINE="${AWG_LINE}  ⚡"
  hl_line "$AWG_HL" "$AWG_LINE"

  SB_HL=0
  if [ -n "$NEW_SB" ] && [ -n "$CUR_SB_VER$CUR_SB_RAW" ]; then
    case "$CUR_SB_RAW$CUR_SB_VER" in
      *"$NEW_SB"*) SB_HL=0 ;;
      *)
        # сравнить версии, если обе похожи на semver-подобные
        if [ -n "$CUR_SB_VER" ]; then
          _c=$(ver_cmp "$NEW_SB" "$CUR_SB_VER")
          [ "$_c" = "1" ] && SB_HL=1
        else
          SB_HL=1
        fi
        ;;
    esac
  fi
  SB_LINE="   sing-box    : ${NEW_SB:-—}"
  [ "$SB_HL" = "1" ] && SB_LINE="${SB_LINE}  ⚡"
  hl_line "$SB_HL" "$SB_LINE"
  echo ""
}

# ---------------------------------------------------------------------------
# Меню и решения
# ---------------------------------------------------------------------------
run_menu() {
  DO_AWG=""
  DO_SB=""
  AWG_MODE=""
  SB_MODE=""

  if [ -n "$INSTALL_AWG" ] || [ -n "$INSTALL_SB" ]; then
    DO_AWG=${INSTALL_AWG:-0}
    DO_SB=${INSTALL_SB:-0}
    [ "$DO_AWG" = "1" ] && AWG_MODE="install"
    [ "$DO_SB" = "1" ] && SB_MODE="install"
    return 0
  fi

  # Цикл главного меню: 0 — полный выход; в подменю 0 — возврат сюда
  # Первый заход: баннер уже на экране (main), без повторного clear
  _menu_first=1
  while true; do
    if [ "$_menu_first" = "1" ]; then
      # Уже показано в main: баннер, arch, «Сейчас на роутере»
      _menu_first=0
    else
      clear 2>/dev/null || true
      printf '%b\n' "${light_blue}================================================${reset}"
      printf '%b\n' "${light_blue}  Интерактивный установщик AWG-Manager (Sing-Box)${reset}"
      printf '%b\n' "${light_blue}================================================${reset}"
      echo ""
      echo "✅ Архитектура: $A → $ARCH"
      echo ""
      show_installed
    fi
    show_available

    # Свободное место (обновить на каждый redraw); 0 — тоже показываем
    FREE_KB=$(get_free_kb)
    if [ -n "$FREE_KB" ] && [ "$FREE_KB" -ge 0 ] 2>/dev/null; then
      _fl=$(kb_to_label "$FREE_KB")
      if [ "$FREE_KB" -eq 0 ] 2>/dev/null; then
        printf '%b\n' "${red}Свободно на /opt: ${_fl}  (нет места!)${reset}"
      elif [ "$FREE_KB" -lt 10240 ] 2>/dev/null; then
        printf '%b\n' "${yellow}Свободно на /opt: ${_fl}${reset}"
      else
        printf 'Свободно на /opt: %s\n' "$_fl"
      fi
      echo ""
    fi

    # Пункт меню: цвет по месту (зелёный = хватает, красный = мало)
    # $1=номер $2=подпись $3=нужно_КБ
    menu_item() {
      _n="$1"; _lab="$2"; _need="$3"
      _need_l=$(kb_to_label "$_need")
      if [ -n "$FREE_KB" ] && [ "$FREE_KB" -ge 0 ] 2>/dev/null; then
        if [ "$FREE_KB" -ge "$_need" ] 2>/dev/null; then
          printf '%b\n' "    ${green}[${_n}]  ${_lab}  ~${_need_l}${reset}"
        else
          printf '%b\n' "    ${red}[${_n}]  ${_lab}  ~${_need_l}${reset}"
        fi
      else
        echo "    [${_n}]  ${_lab}  ~${_need_l}"
      fi
    }

    printf '%b\n' "${yellow}Выбрать пакет для установки:${reset}"
    echo ""
    echo "  AWG-Manager"
    menu_item 1 "официальная версия" "${SIZE_AWG_OFF_KB:-46080}"
    menu_item 2 "UPX версия (сжатая)" "${SIZE_AWG_UPX_KB:-11264}"
    menu_item 3 "full (manager / route)" "${SIZE_AWG_FULL_KB:-73728}"
    echo ""
    echo "  AWGM-Box (Sing-Box)"
    menu_item 4 "официальная версия" "${SIZE_SB_OFF_KB:-59392}"
    menu_item 5 "UPX версия (сжатая)" "${SIZE_SB_UPX_KB:-13312}"
    echo ""
    echo "  AWGM-Route (firc)"
    menu_item 6 "официальная версия" "${SIZE_ROUTE_OFF_KB:-7168}"
    echo ""
    echo "  прочее"
    echo "    [11]  Настроить доступ через туннель"
    echo "    [88] Удаление компонентов"
    echo "    [0]  выход"
    echo ""
    choice=$(ask "Выбор [0-6/11/88], Enter = выход: " "0")
    case "$choice" in
      1)
        if install_awg_version_select; then
          exit 0
        fi
        echo ""
        ;;
      2)
        if install_awg_upx_version_select; then
          exit 0
        fi
        echo ""
        ;;
      3)
        if install_full_section_menu; then
          exit 0
        fi
        echo ""
        ;;
      4)
        if install_sb_official_version_select; then
          exit 0
        fi
        echo ""
        ;;
      5)
        if install_sb_version_select; then
          exit 0
        fi
        echo ""
        ;;
      6)
        if install_route_version_select; then
          exit 0
        fi
        echo ""
        ;;
      11)
        run_tunnel_access || true
        echo ""
        ;;
      88)
        run_remove_components || true
        echo ""
        ;;
      0|n|N|q|Q)
        echo "Выход."
        exit 0
        ;;
      *)
        echo "Неверный выбор."
        echo ""
        ;;
    esac
  done
}

decide_awg() {
  [ "$DO_AWG" = "1" ] || return 0

  if [ -z "$IPK_URL" ]; then
    echo "❌ IPK для $ARCH не найден"
    DO_AWG=0
    return 0
  fi

  if [ -z "$CUR_AWG" ]; then
    AWG_MODE="install"
    echo "→ awg-manager: будет установка $NEW_AWG"
    return 0
  fi

  cmp=$(ver_cmp "$NEW_AWG" "$CUR_AWG")
  case "$cmp" in
    0)
      if [ "$(yes_no "awg-manager $CUR_AWG уже стоит (та же версия). Переустановить сжатый пакет? [y/N]: " "n")" = "1" ]; then
        AWG_MODE="reinstall"
      else
        echo "→ awg-manager пропущен (уже $CUR_AWG)"
        DO_AWG=0
      fi
      ;;
    1)
      if [ "$(yes_no "awg-manager: $CUR_AWG → $NEW_AWG. Обновить? [Y/n]: " "y")" = "1" ]; then
        AWG_MODE="upgrade"
      else
        echo "→ awg-manager пропущен"
        DO_AWG=0
      fi
      ;;
    2)
      if [ "$(yes_no "На роутере awg-manager $CUR_AWG новее, чем в релизе ($NEW_AWG). Всё равно поставить из релиза? [y/N]: " "n")" = "1" ]; then
        AWG_MODE="reinstall"
      else
        echo "→ awg-manager пропущен (оставлен $CUR_AWG)"
        DO_AWG=0
      fi
      ;;
  esac
}

decide_sb() {
  [ "$DO_SB" = "1" ] || return 0

  if [ -z "$SB_URL" ]; then
    echo "⚠ sing-box для $ARCH нет в релизе"
    DO_SB=0
    return 0
  fi

  if [ -z "$CUR_SB_RAW" ]; then
    SB_MODE="install"
    echo "→ sing-box: будет установка ${NEW_SB:-из релиза}"
    return 0
  fi

  same=0
  if [ -n "$CUR_SB_VER" ] && [ -n "$NEW_SB" ]; then
    case "$CUR_SB_RAW" in
      *"$NEW_SB"*) same=1 ;;
    esac
    [ "$CUR_SB_VER" = "$NEW_SB" ] && same=1
  fi

  if [ "$same" = "1" ]; then
    if [ "$(yes_no "sing-box уже $NEW_SB. Заменить сжатым бинарником? [y/N]: " "n")" = "1" ]; then
      SB_MODE="replace"
    else
      echo "→ sing-box пропущен"
      DO_SB=0
    fi
  else
    if [ "$(yes_no "sing-box: обновить до ${NEW_SB:-новой версии}? (сейчас: ${CUR_SB_VER:-$CUR_SB_RAW}) [Y/n]: " "y")" = "1" ]; then
      SB_MODE="upgrade"
    else
      echo "→ sing-box пропущен"
      DO_SB=0
    fi
  fi
}

# ---------------------------------------------------------------------------
# Установка
# ---------------------------------------------------------------------------
install_awg_upx() {
  echo ""
  echo "⬇ Скачиваем $IPK_NAME ..."
  if ! download_file "$IPK_URL" "$IPK_NAME" 100000; then
    echo "❌ Ошибка скачивания IPK"
    exit 1
  fi

  _ver="${NEW_AWG:-unknown}"
  if install_awg_ipk "$IPK_NAME" "$_ver"; then
    echo "✅ awg-manager: ${CUR_AWG:-—} → $_ver"
  else
    _rc=$?
    [ "$_rc" = "2" ] && return 0
    echo "⚠️ opkg install не удался"
    return 1
  fi
}

install_sb_upx() {
  echo ""
  echo "⬇ Скачиваем $SB_NAME ..."
  if ! download_file "$SB_URL" "$SB_NAME" 100000; then
    echo "❌ Ошибка скачивания sing-box"
    exit 1
  fi
  install_sb_binary "$SB_NAME" "${NEW_SB:-unknown}" "upx"
  rm -f "$SB_NAME"
  echo "✅ sing-box ($SB_MODE) → $SINGBOX_DIR/$SB_BIN_PRIMARY"
  [ -n "$NEW_SB" ] && echo "   version: $NEW_SB"
  "$SINGBOX_DIR/$SB_BIN_PRIMARY" version 2>/dev/null | head -1 || true
}



# Теги релизов из JSON API GitHub
github_tag_list() {
  _json="${1:-}"
  _flt="${2:-}"
  _tags=$(printf '%s' "$_json" | grep -o '"tag_name": *"[^"]*"' | sed 's/"tag_name": *"//;s/"//g' | grep -v '^latest$' || true)
  if [ -n "$_flt" ]; then
    echo "$_tags" | grep -E -- "$_flt" | head -15
  else
    echo "$_tags" | head -15
  fi
}

# $1=tags  $2=API_JSON  $3=strip_prefix  $4=tag_prefix → PICKED_TAG; 2=назад
# tag|stable (зелёный крайний), tag|dev (жёлтый), иначе без цвета
prompt_pick_version() {
  _versions="$1"
  _api="$2"
  _strip="${3:-}"
  _pfx="${4:-}"
  PICKED_TAG=""
  [ -n "$_versions" ] || return 1
  _list="/tmp/ver-pick-$$.lst"
  _raw="/tmp/ver-pick-raw-$$.lst"
  : > "$_list"
  : > "$_raw"
  echo "$_versions" | while read -r _line; do
    [ -n "$_line" ] || continue
    case "$_line" in
      *\|*) printf '%s\n' "$_line" >> "$_raw" ;;
      *)    printf '%s\n' "${_line}|other" >> "$_raw" ;;
    esac
  done
  _first_stable=""
  while IFS='|' read -r _t _k; do
    [ -n "$_t" ] || continue
    if [ "$_k" = "stable" ] && [ -z "$_first_stable" ]; then
      _first_stable="$_t"
    fi
    printf '%s|%s\n' "$_t" "$_k" >> "$_list"
  done < "$_raw"
  rm -f "$_raw"

  echo ""
  printf "%b\n" "${light_blue}Доступные версии:${reset}"
  i=1
  while IFS='|' read -r v _kind; do
    [ -n "$v" ] || continue
    _disp="$v"
    [ -n "$_strip" ] && _disp="${v#$_strip}"
    case "$_kind" in
      stable)
        if [ "$v" = "$_first_stable" ]; then
          printf '%b\n' "   ${green}$i) ${_disp}${reset}"
        else
          echo "   $i) $_disp"
        fi
        ;;
      dev)
        printf '%b\n' "   ${yellow}$i) ${_disp}  [dev]${reset}"
        ;;
      *)
        echo "   $i) $_disp"
        ;;
    esac
    i=$((i + 1))
  done < "$_list"
  max=$((i - 1))
  [ "$max" -ge 1 ] || { rm -f "$_list"; return 1; }
  echo "   (cN — changelog, напр. c2; Enter/0 — в меню)"
  while true; do
    c=$(ask "Номер (1-$max) или версия (Enter/0 = в меню): " "")
    if [ -z "$c" ] || [ "$c" = "0" ]; then
      echo "→ главное меню"
      rm -f "$_list"
      return 2
    elif cl_num=$(changelog_num "$c"); then
      cl_tag=$(sed -n "${cl_num}p" "$_list" | cut -d'|' -f1)
      if [ -n "$cl_tag" ]; then show_changelog "$_api" "$cl_tag"
      else echo "❌ Нет версии под номером $cl_num"; fi
    elif echo "$c" | grep -qE '^[0-9]+$'; then
      if [ "$c" -ge 1 ] && [ "$c" -le "$max" ]; then
        PICKED_TAG=$(sed -n "${c}p" "$_list" | cut -d'|' -f1); break
      else echo "❌ Номер вне диапазона 1-$max"; fi
    else
      if [ -n "$_pfx" ]; then
        case "$c" in "$_pfx"*) PICKED_TAG="$c" ;; *) PICKED_TAG="${_pfx}$c" ;; esac
      else PICKED_TAG="$c"; fi
      break
    fi
  done
  rm -f "$_list"
  return 0
}

# $1=bin  $2=version  $3=kind
install_sb_binary() {
  _src="$1"; _ver="$2"; _kind="$3"
  mkdir -p "$SINGBOX_DIR"
  _old=$(resolve_sb_bin)
  if [ -n "$_old" ] && [ -x "$_old" ]; then
    do_bak=0
    if [ -n "$BACKUP_SB" ]; then
      case "$BACKUP_SB" in 1|y|Y|yes|YES) do_bak=1 ;; esac
    else
      [ "$(yes_no "Сохранить старый бинарник как .bak? [y/N]: " "n")" = "1" ] && do_bak=1
    fi
    if [ "$do_bak" = "1" ]; then
      cp "$_old" "${_old}.bak" 2>/dev/null || true
      echo "   💾 бэкап → ${_old}.bak"
    fi
  fi
  cp "$_src" "$SINGBOX_DIR/$SB_BIN_PRIMARY"
  chmod +x "$SINGBOX_DIR/$SB_BIN_PRIMARY"
  ln -sfn "$SB_BIN_PRIMARY" "$SINGBOX_DIR/$SB_BIN_LEGACY" 2>/dev/null     || cp "$SINGBOX_DIR/$SB_BIN_PRIMARY" "$SINGBOX_DIR/$SB_BIN_LEGACY"
  write_sb_meta "$_ver" "$_kind"
  echo "✅ sing-box/awgm-box $_ver → $SINGBOX_DIR/$SB_BIN_PRIMARY"
  echo "   version: $_ver"
}


# Пункт [1]: официальный IPK с выбором версии
install_awg_version_select() {
  print_submenu "AWG-Manager — официальная версия"
  S="$ARCH_SUFFIX"; R="$ARCH_REPO"
  if [ -z "$S" ] || [ -z "$R" ]; then echo "❌ Неизвестная архитектура: $ARCH"; return 1; fi
  echo "✅ Архитектура: $A → $S"
  mkdir -p /opt/etc/opkg
  echo "src/gz hoaxisr http://repo.hoaxisr.ru/$R" > /opt/etc/opkg/awg_manager.conf
  echo "✅ Репозиторий: http://repo.hoaxisr.ru/$R"
  echo "→ Список релизов hoaxisr/awg-manager (stable + Development)..."
  API_JSON=$(fetch_github_api "https://api.github.com/repos/hoaxisr/awg-manager/releases?per_page=20" || true)
  _stable=$(github_tag_list "$API_JSON" '^[vV]?[0-9]+\.[0-9]')
  if [ -z "$_stable" ]; then
    echo "   API пуст, пробуем HTML..."
    HTML=$(fetch_text "https://github.com/hoaxisr/awg-manager/releases" || true)
    _stable=$(echo "$HTML" | grep -oE '/hoaxisr/awg-manager/releases/tag/v[0-9][^"<> ]+' | sed 's|.*/||' | sort -u | sort -Vr | head -12)
  fi
  DEV_JSON=$(fetch_github_api "https://api.github.com/repos/hoaxisr/awg-manager/releases/tags/latest" || true)
  DEV_VER=$(printf '%s' "$DEV_JSON" | grep -oE "awg-manager_[^\"_]+_${S}\\.ipk" | head -1 \
    | sed "s/^awg-manager_//;s/_${S}\\.ipk$//" || true)
  if [ -z "$DEV_VER" ]; then
    DEV_VER=$(printf '%s' "$DEV_JSON" | grep -oE 'awg-manager_[^"_]+_aarch64-3\.10-kn\.ipk' | head -1 \
      | sed 's/^awg-manager_//;s/_aarch64-3\.10-kn\.ipk$//' || true)
  fi

  # порядок: крайний stable → dev → остальные stable
  VERSIONS=""
  _first=1
  for _t in $_stable; do
    [ -n "$_t" ] || continue
    _v=${_t#v}
    if [ -n "$DEV_VER" ] && [ "$_v" = "$DEV_VER" ]; then
      continue
    fi
    if [ "$_first" = "1" ]; then
      VERSIONS="${_t}|stable"
      if [ -n "$DEV_VER" ]; then
        VERSIONS="${VERSIONS}
${DEV_VER}|dev"
      fi
      _first=0
    else
      VERSIONS="${VERSIONS}
${_t}|other"
    fi
  done
  if [ "$_first" = "1" ] && [ -n "$DEV_VER" ]; then
    VERSIONS="${DEV_VER}|dev"
  fi
  VERSIONS=$(printf '%s\n' "$VERSIONS" | sed '/^$/d')
  # Фильтр по каналу установленной версии
  if [ -n "$CUR_AWG" ]; then
    if awg_is_dev "$CUR_AWG"; then
      VERSIONS=$(printf '%s\n' "$VERSIONS" | grep '|dev$' || true)
      echo "→ Канал Dev (установлен $CUR_AWG) — только Development builds"
    else
      VERSIONS=$(printf '%s\n' "$VERSIONS" | grep -v '|dev$' || true)
      echo "→ Канал stable (установлен $CUR_AWG) — без Development builds"
    fi
  fi
  [ -n "$VERSIONS" ] || { echo "❌ Не удалось получить список версий"; return 1; }
  prompt_pick_version "$VERSIONS" "$API_JSON" "v" "" || return $?
  ver=${PICKED_TAG#v}
  ipk_name="awg-manager_${ver}_${S}.ipk"
  url="https://github.com/hoaxisr/awg-manager/releases/download/v${ver}/${ipk_name}"
  if [ -n "$DEV_VER" ] && [ "$ver" = "$DEV_VER" ]; then
    url="https://github.com/hoaxisr/awg-manager/releases/download/latest/${ipk_name}"
  else
    case "$ver" in
      *+*) url="https://github.com/hoaxisr/awg-manager/releases/download/latest/${ipk_name}" ;;
    esac
  fi
  url_mirror="http://repo.hoaxisr.ru/${R}/${ipk_name}"
  echo ""; echo "📥 Скачивание $ver ($ipk_name)..."
  cd /tmp || return 1; rm -f "$ipk_name"
  if ! download_file "$url" "$ipk_name" 100000; then
    echo "   GitHub не удалось — пробуем зеркало / latest..."
    if ! download_file "$url_mirror" "$ipk_name" 100000; then
      if ! download_file "https://github.com/hoaxisr/awg-manager/releases/download/latest/${ipk_name}" "$ipk_name" 100000; then
        echo "❌ Ошибка скачивания $ver"; return 1
      fi
    fi
  fi
  if install_awg_ipk "$ipk_name" "$ver"; then
    echo "🎉 Установлен awg-manager v$ver"
  else
    _rc=$?; [ "$_rc" = "2" ] && { rm -f "./$ipk_name"; return 2; }
    echo "⚠️ Ошибка установки"; rm -f "./$ipk_name"; return 1
  fi
  rm -f "./$ipk_name"
  echo "Обновление позже: opkg update && opkg upgrade awg-manager"
  return 0
}

# Пункт [2]: UPX awg-manager (топики awgm-*)
install_awg_upx_version_select() {
  print_submenu "AWG-Manager — UPX версия (сжатая)"
  S="$ARCH_SUFFIX"
  [ -n "$S" ] || { echo "❌ Неизвестная архитектура: $ARCH"; return 1; }
  echo "✅ Архитектура: $A → $S"
  echo "→ Список релизов awg-manager (UPX) из ${REPO}..."
  API_JSON=$(fetch_github_api "https://api.github.com/repos/${REPO}/releases?per_page=40" || true)
  _tags=$(github_tag_list "$API_JSON" '^awgm-')
  if [ -z "$_tags" ]; then
    echo "   API пуст, пробуем HTML..."
    HTML=$(fetch_text "https://github.com/${REPO}/releases" || true)
    _tags=$(echo "$HTML" | grep -oE "/${REPO}/releases/tag/awgm-[^\"<> ]+" | sed 's|.*/||' | sort -u | sort -Vr | head -15)
  fi
  [ -n "$_tags" ] || { echo "❌ Не удалось получить список версий awg-manager UPX"; return 1; }
  # порядок: крайний stable → все dev (+r) → остальные
  _st_list=""
  _dev_list=""
  for _t in $_tags; do
    [ -n "$_t" ] || continue
    _disp=${_t#awgm-}
    case "$_disp" in
      *+*) _dev_list="${_dev_list}
${_t}|dev" ;;
      *)   _st_list="${_st_list}
${_t}" ;;
    esac
  done
  VERSIONS=""
  _first_st=1
  for _t in $_st_list; do
    [ -n "$_t" ] || continue
    if [ "$_first_st" = "1" ]; then
      VERSIONS="${_t}|stable"
      if [ -n "$_dev_list" ]; then
        VERSIONS="${VERSIONS}${_dev_list}"
      fi
      _first_st=0
    else
      VERSIONS="${VERSIONS}
${_t}|other"
    fi
  done
  if [ "$_first_st" = "1" ] && [ -n "$_dev_list" ]; then
    VERSIONS=$(printf '%s\n' "$_dev_list" | sed '/^$/d')
  fi
  VERSIONS=$(printf '%s\n' "$VERSIONS" | sed '/^$/d')
  if [ -n "$CUR_AWG" ]; then
    if awg_is_dev "$CUR_AWG"; then
      VERSIONS=$(printf '%s\n' "$VERSIONS" | grep '|dev$' || true)
      echo "→ Канал Dev (установлен $CUR_AWG) — только Development builds"
    else
      VERSIONS=$(printf '%s\n' "$VERSIONS" | grep -v '|dev$' || true)
      echo "→ Канал stable (установлен $CUR_AWG) — без Development builds"
    fi
  fi
  [ -n "$VERSIONS" ] || { echo "❌ Нет версий в выбранном канале (stable/dev)"; return 1; }
  prompt_pick_version "$VERSIONS" "$API_JSON" "awgm-" "awgm-" || return $?
  ver_tag="$PICKED_TAG"; ver_disp=${ver_tag#awgm-}
  ipk_name="awg-manager_${ver_disp}_${S}_compressed.ipk"
  url="https://github.com/${REPO}/releases/download/${ver_tag}/${ipk_name}"
  echo ""; echo "📥 Скачивание $ver_disp ($ipk_name)..."
  mkdir -p "$TMP"; cd "$TMP" || return 1; rm -f "$ipk_name"
  if ! download_file "$url" "$ipk_name" 100000; then
    echo "❌ Ошибка скачивания $ver_disp"; echo "   URL: $url"; return 1
  fi
  if install_awg_ipk "$ipk_name" "$ver_disp"; then
    echo "🎉 Установлен awg-manager $ver_disp (UPX)"
  else
    _rc=$?; [ "$_rc" = "2" ] && { rm -f "./$ipk_name"; return 2; }
    echo "⚠️ Ошибка установки"; rm -f "./$ipk_name"; return 1
  fi
  rm -f "./$ipk_name"
  return 0
}


# Номер сборки: "41" → 41, "1.15.0-alpha.13-awgm.40" → 40
sb_build_num() {
  case "$1" in
    *awgm.*) printf '%s' "$1" | sed -n 's/.*awgm\.\([0-9][0-9]*\).*/\1/p' ;;
    *[!0-9]*) printf '0' ;;
    *) printf '%s' "$1" ;;
  esac
}

# Имя оф. бинарника: тег 41 → awgm-box-41-ARCH; иначе singbox-TAG-ARCH
sb_official_bin_name() {
  _tag="$1"
  _arch="$2"
  case "$_tag" in
    *[!0-9]*) printf 'singbox-%s-%s' "$_tag" "$_arch" ;;
    *)        printf 'awgm-box-%s-%s' "$_tag" "$_arch" ;;
  esac
}

# Пункт [3]: официальный sing-box (hoaxisr/awgm-box)
install_sb_official_version_select() {
  print_submenu "AWGM-Box (Sing-Box) — официальная версия"
  [ -n "$SB_ARCH_SUFFIX" ] || { echo "❌ Неизвестная архитектура: $ARCH"; return 1; }
  echo "✅ Архитектура: $A → $SB_ARCH_SUFFIX"
  echo "→ Список релизов hoaxisr/awgm-box..."
  API_JSON=$(fetch_github_api "https://api.github.com/repos/hoaxisr/awgm-box/releases?per_page=20" || true)
  VERSIONS=$(github_tag_list "$API_JSON")
  if [ -z "$VERSIONS" ]; then
    echo "   API пуст, пробуем HTML..."
    HTML=$(fetch_text "https://github.com/hoaxisr/awgm-box/releases" || true)
    VERSIONS=$(echo "$HTML" | grep -oE '/hoaxisr/awgm-box/releases/tag/[^"<> ]+' | sed 's|.*/||' | grep -v '^latest$' | sort -u | sort -Vr | head -15)
  fi
  [ -n "$VERSIONS" ] || { echo "❌ Не удалось получить список версий sing-box"; return 1; }
  # новые сверху по номеру сборки (41 > awgm.40)
  VERSIONS=$(echo "$VERSIONS" | while read -r _v; do
    [ -n "$_v" ] || continue
    printf '%s %s\n' "$(sb_build_num "$_v")" "$_v"
  done | sort -nr | awk '{print $2}')
  [ -n "$VERSIONS" ] || { echo "❌ Не удалось получить список версий sing-box"; return 1; }
  prompt_pick_version "$VERSIONS" "$API_JSON" "" "" || return $?
  ver_tag="$PICKED_TAG"
  ver_disp=${ver_tag#v}
  sb_name=$(sb_official_bin_name "$ver_tag" "$SB_ARCH_SUFFIX")
  url="https://github.com/hoaxisr/awgm-box/releases/download/${ver_tag}/${sb_name}"
  echo ""; echo "📥 Скачивание $ver_disp ($sb_name)..."
  mkdir -p "$TMP"; cd "$TMP" || return 1; rm -f "$sb_name"
  if ! download_file "$url" "$sb_name" 100000; then
    echo "❌ Ошибка скачивания $ver_disp"; echo "   URL: $url"; return 1
  fi
  install_sb_binary "$sb_name" "$ver_disp" "official"
  rm -f "$sb_name"
  echo "🎉 Установлен sing-box $ver_disp (официальный)"
  return 0
}

# Пункт [4]: UPX sing-box (топики sb-*)
install_sb_version_select() {
  print_submenu "AWGM-Box (Sing-Box) — UPX версия (сжатая)"
  [ -n "$SB_ARCH_SUFFIX" ] || { echo "❌ Неизвестная архитектура: $ARCH"; return 1; }
  echo "✅ Архитектура: $A → $SB_ARCH_SUFFIX"
  echo "→ Список релизов sing-box (UPX) из ${REPO}..."
  API_JSON=$(fetch_github_api "https://api.github.com/repos/${REPO}/releases?per_page=40" || true)
  VERSIONS=$(github_tag_list "$API_JSON" '^sb-')
  if [ -z "$VERSIONS" ]; then
    echo "   API пуст, пробуем HTML..."
    HTML=$(fetch_text "https://github.com/${REPO}/releases" || true)
    VERSIONS=$(echo "$HTML" | grep -oE '/rndnaame/awg-compressed/releases/tag/sb-[^"<> ]+' | sed 's|.*/||' | sort -u | sort -Vr | head -15)
  fi
  [ -n "$VERSIONS" ] || { echo "❌ Не удалось получить список версий sing-box"; return 1; }
  prompt_pick_version "$VERSIONS" "$API_JSON" "sb-" "sb-" || return $?
  ver_tag="$PICKED_TAG"; ver_disp=${ver_tag#sb-}
  # UPX: новые ассеты awgm-box-N-ARCH_compressed, старые singbox-..._compressed
  sb_name=""
  for _cand in     "awgm-box-${ver_disp}-${SB_ARCH_SUFFIX}_compressed"     "singbox-${ver_disp}-${SB_ARCH_SUFFIX}_compressed"
  do
    _u="https://github.com/${REPO}/releases/download/${ver_tag}/${_cand}"
    echo ""; echo "📥 Скачивание $ver_disp ($_cand)..."
    mkdir -p "$TMP"; cd "$TMP" || return 1
    rm -f "$_cand"
    if download_file "$_u" "$_cand" 100000; then
      sb_name="$_cand"
      break
    fi
  done
  if [ -z "$sb_name" ]; then
    echo "❌ Ошибка скачивания $ver_disp (awgm-box/singbox UPX)"
    return 1
  fi
  install_sb_binary "$sb_name" "$ver_disp" "upx"
  rm -f "$sb_name"
  echo "🎉 Установлен sing-box $ver_disp (UPX)"
  return 0
}


# Пункт [5]: официальный awgm-route (IPK из tags awgm-route-* на hoaxisr/awg-manager)
install_route_version_select() {
  print_submenu "AWGM-Route (firc) — официальная версия"

  # те же суффиксы, что у sing-box: aarch64-3.10 / mipsel-3.4 / mips-3.4
  R_ARCH="${SB_ARCH_SUFFIX}"
  if [ -z "$R_ARCH" ]; then
    echo "❌ Неизвестная архитектура: $ARCH"
    return 1
  fi
  echo "✅ Архитектура: $A → $R_ARCH"

  echo "→ Список релизов awgm-route (hoaxisr/awg-manager)..."
  API_JSON=$(fetch_github_api "https://api.github.com/repos/hoaxisr/awg-manager/releases?per_page=40" || true)
  VERSIONS=$(github_tag_list "$API_JSON" '^awgm-route-')
  if [ -z "$VERSIONS" ]; then
    echo "   API пуст, пробуем HTML..."
    HTML=$(fetch_text "https://github.com/hoaxisr/awg-manager/releases" || true)
    VERSIONS=$(echo "$HTML" | grep -oE '/hoaxisr/awg-manager/releases/tag/awgm-route-[^"<> ]+' | sed 's|.*/||' | sort -u | sort -Vr | head -15)
  fi
  [ -n "$VERSIONS" ] || { echo "❌ Не удалось получить список версий awgm-route"; return 1; }

  prompt_pick_version "$VERSIONS" "$API_JSON" "awgm-route-" "awgm-route-" || return $?
  ver_tag="$PICKED_TAG"
  ver_disp=${ver_tag#awgm-route-}
  ipk_name="awgm-route_${ver_disp}_${R_ARCH}.ipk"
  url="https://github.com/hoaxisr/awg-manager/releases/download/${ver_tag}/${ipk_name}"

  echo ""
  echo "📥 Скачивание $ver_disp ($ipk_name)..."
  mkdir -p "$TMP"
  cd "$TMP" || return 1
  rm -f "$ipk_name"
  if ! download_file "$url" "$ipk_name" 100000; then
    echo "❌ Ошибка скачивания $ver_disp"
    echo "   URL: $url"
    return 1
  fi

  if install_route_ipk "$ipk_name" "$ver_disp"; then
    echo "🎉 Установлен awgm-route $ver_disp"
  else
    _rc=$?
    [ "$_rc" = "2" ] && { rm -f "./$ipk_name"; return 2; }
    echo "⚠️ Ошибка установки"
    rm -f "./$ipk_name"
    return 1
  fi
  rm -f "./$ipk_name"
  return 0
}


# Пункт [7]: awgm-route из full-репо (rndnaame/awg-full-vm)
# Теги вида awgm-route_0.8.0-awgm.11.desync14, IPK: awgm-route_VER_ARCH.ipk
# ARCH = SB_ARCH_SUFFIX (aarch64-3.10 / mipsel-3.4 / mips-3.4)

# Пункт [3]: подменю full-репо (AWG-Manager full + AWGM-Route из FULL_REPO)
install_full_section_menu() {
  while true; do
    print_submenu "Full-репо (${FULL_REPO})"
    echo "  [1]  AWG-Manager full (всё вшито)   ~$(kb_to_label "${SIZE_AWG_FULL_KB:-73728}")"
    echo "  [2]  AWGM-Route (desync и др.)      ~$(kb_to_label "${SIZE_ROUTE_FULL_KB:-3072}")"
    echo "  [0]  Назад в главное меню"
    echo ""
    _fc=$(ask "Выбор [0-2], Enter = назад: " "0")
    case "$_fc" in
      1)
        install_awg_full_version_select
        _rc=$?
        [ "$_rc" = "0" ] && return 0
        [ "$_rc" = "2" ] && continue
        return "$_rc"
        ;;
      2)
        install_route_full_version_select
        _rc=$?
        [ "$_rc" = "0" ] && return 0
        [ "$_rc" = "2" ] && continue
        return "$_rc"
        ;;
      0|""|n|N|q|Q)
        return 2
        ;;
      *)
        echo "Неверный выбор."
        echo ""
        ;;
    esac
  done
}

install_route_full_version_select() {
  print_submenu "AWGM-Route (firc) — full-репо (${FULL_REPO})"

  R_ARCH="${SB_ARCH_SUFFIX}"
  if [ -z "$R_ARCH" ]; then
    echo "❌ Неизвестная архитектура: $ARCH"
    return 1
  fi
  echo "✅ Архитектура: $A → $R_ARCH"
  echo "Источник: https://github.com/${FULL_REPO}/releases"
  echo ""

  echo "→ Список релизов awgm-route (${FULL_REPO})..."
  API_JSON=$(fetch_github_api "https://api.github.com/repos/${FULL_REPO}/releases?per_page=30" || true)

  # Список: TAG|VERSION (VERSION из имени IPK или тега)
  _list="/tmp/route-full-$$.lst"
  : > "$_list"

  if [ -n "$API_JSON" ]; then
    _tags=$(printf '%s' "$API_JSON" | grep -o '"tag_name": *"[^"]*"' | sed 's/"tag_name": *"//;s/"//g' | grep -v '^latest$' || true)
    for _t in $_tags; do
      [ -n "$_t" ] || continue
      # только релизы route
      case "$_t" in
        awgm-route*|route*) ;;
        *) continue ;;
      esac
      _ipk=$(printf '%s' "$API_JSON" | tr '{' '\n' | grep -F "\"$_t\"" -A 30 | grep -oE "awgm-route_[^\"<> ]*_${R_ARCH}\\.ipk" | head -1 || true)
      [ -z "$_ipk" ] && _ipk=$(printf '%s' "$API_JSON" | grep -oE "awgm-route_[^\"<> ]*_${R_ARCH}\\.ipk" | head -1 || true)
      _ver=""
      if [ -n "$_ipk" ]; then
        _ver=$(echo "$_ipk" | sed -n "s/^awgm-route_\\(.*\\)_${R_ARCH}\\.ipk$/\\1/p")
      fi
      if [ -z "$_ver" ]; then
        case "$_t" in
          awgm-route_*) _ver="${_t#awgm-route_}" ;;
          awgm-route-*) _ver="${_t#awgm-route-}" ;;
          *) _ver="$_t" ;;
        esac
      fi
      printf '%s|%s\n' "$_t" "$_ver" >> "$_list"
    done
  fi

  if [ ! -s "$_list" ]; then
    echo "   API пуст, пробуем HTML..."
    HTML=$(fetch_text "https://github.com/${FULL_REPO}/releases" || true)
    _tags=$(echo "$HTML" | grep -oE "/${FULL_REPO}/releases/tag/[^\"<> ]+" | sed 's|.*/||' | grep -E 'awgm-route|route' | sort -u | sort -Vr | head -15)
    for _t in $_tags; do
      [ -n "$_t" ] || continue
      case "$_t" in
        awgm-route_*) _ver="${_t#awgm-route_}" ;;
        awgm-route-*) _ver="${_t#awgm-route-}" ;;
        *) _ver="$_t" ;;
      esac
      printf '%s|%s\n' "$_t" "$_ver" >> "$_list"
    done
  fi

  if [ ! -s "$_list" ]; then
    rm -f "$_list"
    echo "❌ Не удалось получить список awgm-route из full-репо"
    echo "   https://github.com/${FULL_REPO}/releases"
    return 1
  fi

  # уникальные по VERSION (оставить первый тег)
  _uniq="/tmp/route-full-u-$$.lst"
  : > "$_uniq"
  while IFS='|' read -r _t _v; do
    [ -n "$_v" ] || continue
    grep -q "|${_v}$" "$_uniq" 2>/dev/null && continue
    printf '%s|%s\n' "$_t" "$_v" >> "$_uniq"
  done < "$_list"
  mv "$_uniq" "$_list"

  echo ""
  printf "%b\n" "${light_blue}Доступные версии:${reset}"
  i=1
  while IFS='|' read -r _t _v; do
    [ -n "$_t" ] || continue
    echo "   $i) $_v"
    i=$((i + 1))
  done < "$_list"
  max=$((i - 1))
  [ "$max" -ge 1 ] || { rm -f "$_list"; echo "❌ Пустой список"; return 1; }
  echo "   (cN — changelog, напр. c1; Enter/0 — в меню)"

  ver_tag=""; ver_disp=""
  while true; do
    c=$(ask "Номер (1-$max) или версия (Enter/0 = в меню): " "")
    if [ -z "$c" ] || [ "$c" = "0" ]; then
      echo "→ главное меню"
      rm -f "$_list"
      return 2
    elif cl_num=$(changelog_num "$c"); then
      cl_tag=$(sed -n "${cl_num}p" "$_list" | cut -d'|' -f1)
      if [ -n "$cl_tag" ]; then show_changelog "$API_JSON" "$cl_tag"
      else echo "❌ Нет версии под номером $cl_num"; fi
    elif echo "$c" | grep -qE '^[0-9]+$'; then
      if [ "$c" -ge 1 ] && [ "$c" -le "$max" ]; then
        _line=$(sed -n "${c}p" "$_list")
        ver_tag=$(echo "$_line" | cut -d'|' -f1)
        ver_disp=$(echo "$_line" | cut -d'|' -f2)
        break
      else echo "❌ Номер вне диапазона 1-$max"; fi
    else
      while IFS='|' read -r _t _v; do
        [ -n "$_t" ] || continue
        if [ "$c" = "$_v" ] || [ "$c" = "$_t" ]; then
          ver_tag="$_t"; ver_disp="$_v"; break
        fi
      done < "$_list"
      if [ -z "$ver_tag" ]; then
        echo "❌ Неизвестная версия: $c"
        continue
      fi
      break
    fi
  done
  rm -f "$_list"

  [ -n "$ver_disp" ] || ver_disp="$ver_tag"
  ipk_name="awgm-route_${ver_disp}_${R_ARCH}.ipk"
  url="https://github.com/${FULL_REPO}/releases/download/${ver_tag}/${ipk_name}"

  # уточнить имя IPK из API тега
  TAG_JSON=$(fetch_github_api "https://api.github.com/repos/${FULL_REPO}/releases/tags/${ver_tag}" || true)
  if [ -n "$TAG_JSON" ]; then
    _found=$(printf '%s' "$TAG_JSON" | grep -oE "awgm-route_[^\"<> ]*_${R_ARCH}\\.ipk" | head -1 || true)
    [ -n "$_found" ] && ipk_name="$_found"
    url="https://github.com/${FULL_REPO}/releases/download/${ver_tag}/${ipk_name}"
  fi

  echo ""
  echo "📥 Скачивание $ver_disp ($ipk_name)..."
  mkdir -p "$TMP"
  cd "$TMP" || return 1
  rm -f "$ipk_name"
  if ! download_file "$url" "$ipk_name" 100000; then
    echo "❌ Ошибка скачивания $ver_disp"
    echo "   URL: $url"
    return 1
  fi

  # install_route_ipk сам вызывает stop_firc_runtime / start_firc_runtime
  if install_route_ipk "$ipk_name" "$ver_disp"; then
    echo "🎉 Установлен awgm-route $ver_disp (full-репо)"
  else
    _rc=$?
    [ "$_rc" = "2" ] && { rm -f "./$ipk_name"; return 2; }
    echo "⚠️ Ошибка установки"
    rm -f "./$ipk_name"
    return 1
  fi
  rm -f "./$ipk_name"
  return 0
}

# Пункт [6]: full awg-manager (всё вшито) — rndnaame/awg-full-vm
# Требует ~60–120 МБ на /opt. IPK: awg-manager_VER-full_ARCH.ipk
# В списке — версия из имени IPK (2.21.5+home14-full), не тег full.
install_awg_full_version_select() {
  print_submenu "AWG-Manager — full версия (всё вшито)"
  S="$ARCH_SUFFIX"
  [ -n "$S" ] || { echo "❌ Неизвестная архитектура: $ARCH"; return 1; }
  echo "✅ Архитектура: $A → $S"
  echo "⚠ Требуется 60–120 МБ свободно на /opt (IPK ~57–65 МБ)."
  echo ""
  echo "→ Список релизов full (${FULL_REPO})..."
  API_JSON=$(fetch_github_api "https://api.github.com/repos/${FULL_REPO}/releases?per_page=20" || true)

  # Список: TAG|VERSION (TAG для download, VERSION для UI)
  _list="/tmp/full-ver-$$.lst"
  : > "$_list"

  if [ -n "$API_JSON" ]; then
    # Парсим JSON попоблочно: tag_name + IPK этого же релиза.
    # Раньше имя IPK брали из всего JSON (head -1), поэтому все релизы
    # получали версию первого релиза и в списке дублировалась одна и та же версия.
    _pairs=$(printf '%s' "$API_JSON" | awk -v sfx="$S" '
      function urlbase(u,   n, a) { n = split(u, a, "/"); return a[n] }
      function flush() { if (tag != "" && tag != "latest") print tag "|" (ipk != "" ? ipk : "__NONE__") }
      {
        while (match($0, /"(tag_name|browser_download_url)": *"[^"]*"/)) {
          f = substr($0, RSTART, RLENGTH); $0 = substr($0, RSTART + RLENGTH)
          if (f ~ /"tag_name"/) {
            flush()
            tag = f; sub(/.*"tag_name": *"/, "", tag); sub(/"$/, "", tag)
            ipk = ""
          } else if (tag != "") {
            u = f; sub(/.*"browser_download_url": *"/, "", u); sub(/"$/, "", u)
            nm = urlbase(u)
            gsub(/%2B/, "+", nm)
            if (nm ~ /^awg-manager_.*\.ipk$/) {
              if (sfx != "" && nm ~ ("_" sfx "\\.ipk$")) { if (ipk == "") ipk = nm }
            }
          }
        }
      }
      END { flush() }
    ')
    while IFS='|' read -r _t _ipk; do
      [ -n "$_t" ] || continue
      [ "$_t" = "latest" ] && continue
      # только awg-manager full; awgm-route и прочее — не в этом меню
      case "$_t" in
        awgm-route*|awgm_route*|route-*) continue ;;
      esac
      [ "$_ipk" = "__NONE__" ] && _ipk=""
      # без IPK awg-manager_* — пропускаем (чужой релиз в том же репо)
      [ -z "$_ipk" ] && continue
      _ver=$(echo "$_ipk" | sed -n "s/^awg-manager_\\(.*\\)_${S}\\.ipk$/\\1/p")
      [ -z "$_ver" ] && _ver=$(echo "$_ipk" | sed -n 's/^awg-manager_\(.*\)_\(aarch64\|mipsel\|mips\)[^_]*\.ipk$/\1/p')
      [ -z "$_ver" ] && continue
      printf '%s|%s\n' "$_t" "$_ver" >> "$_list"
    done <<EOF
$_pairs
EOF
    # удалить строки без версии и дубли версий (разные теги → одна версия)
    if [ -s "$_list" ]; then
      _tmp="${_list}.dedup"
      : > "$_tmp"
      while IFS='|' read -r _t _v; do
        [ -n "$_t" ] && [ -n "$_v" ] || continue
        if ! cut -d'|' -f2- "$_tmp" 2>/dev/null | grep -qxF "$_v"; then
          printf '%s|%s\n' "$_t" "$_v" >> "$_tmp"
        fi
      done < "$_list"
      mv "$_tmp" "$_list"
    fi
    # Сортировка: новые версии сверху (номер 1 = самая свежая).
    # sort -V на роутерах может отсутствовать (BusyBox) и молча
    # оставлять порядок API (старые релизы первыми), поэтому
    # сортируем awk'ом по числовым частям версии.
    if [ -s "$_list" ]; then
      _tmp="${_list}.sorted"
      awk '
        {
          v=$0; sub(/^[^|]*\|/, "", v)   # версия после тега
          n=split(v, p, /[^0-9]+/); key=""
          for(i=1;i<=n;i++) key=key sprintf("%06d", p[i] + 0) SUBSEP
          print key "|" $0
        }
      ' "$_list" | LC_ALL=C sort -r | sed 's/^[^|]*|//' > "$_tmp" 2>/dev/null \
        && mv "$_tmp" "$_list" || { rm -f "$_tmp"; echo "   ⚠ не удалось отсортировать, показываю как в релизах"; }
    fi
  fi

  if [ ! -s "$_list" ]; then
    echo "   API пуст, пробуем HTML..."
    HTML=$(fetch_text "https://github.com/${FULL_REPO}/releases" || true)
    _tags=$(echo "$HTML" | grep -oE "/${FULL_REPO}/releases/tag/[^\"<> ]+" | sed 's|.*/||' | sort -u | sort -Vr | head -15)
    for _t in $_tags; do
      [ -n "$_t" ] || continue
      case "$_t" in
        awgm-route*|awgm_route*|route-*) continue ;;
        full) _ver="2.21.5+home14-full" ;;
        full-*) _ver="${_t#full-}" ;;
        awg-manager_*) _ver=$(echo "$_t" | sed 's/^awg-manager_//; s/_/+/g') ;;
        *-full*|*-full) _ver="$_t" ;;
        *) continue ;;
      esac
      printf '%s|%s\n' "$_t" "$_ver" >> "$_list"
    done
  fi

  if [ ! -s "$_list" ]; then
    rm -f "$_list"
    echo "❌ Не удалось получить список версий full"
    echo "   Репозиторий: https://github.com/${FULL_REPO}/releases"
    return 1
  fi

  echo ""
  printf "%b\n" "${light_blue}Доступные версии:${reset}"
  i=1
  while IFS='|' read -r _t _v; do
    [ -n "$_t" ] || continue
    echo "   $i) $_v"
    i=$((i + 1))
  done < "$_list"
  max=$((i - 1))
  [ "$max" -ge 1 ] || { rm -f "$_list"; echo "❌ Пустой список версий"; return 1; }
  echo "   (cN — changelog, напр. c2; Enter/0 — в меню)"

  ver_tag=""; ver_disp=""
  while true; do
    c=$(ask "Номер (1-$max) или версия (Enter/0 = в меню): " "")
    if [ -z "$c" ] || [ "$c" = "0" ]; then
      echo "→ главное меню"
      rm -f "$_list"
      return 2
    elif cl_num=$(changelog_num "$c"); then
      cl_tag=$(sed -n "${cl_num}p" "$_list" | cut -d'|' -f1)
      if [ -n "$cl_tag" ]; then show_changelog "$API_JSON" "$cl_tag"
      else echo "❌ Нет версии под номером $cl_num"; fi
    elif echo "$c" | grep -qE '^[0-9]+$'; then
      if [ "$c" -ge 1 ] && [ "$c" -le "$max" ]; then
        _line=$(sed -n "${c}p" "$_list")
        ver_tag=$(echo "$_line" | cut -d'|' -f1)
        ver_disp=$(echo "$_line" | cut -d'|' -f2)
        break
      else echo "❌ Номер вне диапазона 1-$max"; fi
    else
      while IFS='|' read -r _t _v; do
        [ -n "$_t" ] || continue
        if [ "$c" = "$_v" ] || [ "$c" = "$_t" ]; then
          ver_tag="$_t"; ver_disp="$_v"; break
        fi
      done < "$_list"
      if [ -z "$ver_tag" ]; then
        # не принимать «с1»/мусор как тег релиза
        echo "❌ Неизвестная версия: $c"
        echo "   Укажите номер из списка, версию, или cN для changelog (напр. c1)"
        continue
      fi
      break
    fi
  done
  rm -f "$_list"

  TAG_JSON=$(fetch_github_api "https://api.github.com/repos/${FULL_REPO}/releases/tags/${ver_tag}" || true)
  ipk_name=$(printf '%s' "$TAG_JSON" | grep -oE "awg-manager_[^\"<> ]*_${S}\\.ipk" | head -1 || true)
  if [ -z "$ipk_name" ] && [ -n "$API_JSON" ]; then
    ipk_name=$(printf '%s' "$API_JSON" | grep -oE "awg-manager_[^\"<> ]*_${S}\\.ipk" | head -1 || true)
  fi
  if [ -z "$ipk_name" ]; then
    [ -n "$ver_disp" ] || ver_disp="$ver_tag"
    case "$ver_disp" in
      *-full) ;;
      *) ver_disp="${ver_disp}-full" ;;
    esac
    ipk_name="awg-manager_${ver_disp}_${S}.ipk"
  else
    _from_ipk=$(echo "$ipk_name" | sed -n "s/^awg-manager_\\(.*\\)_${S}\\.ipk$/\\1/p")
    [ -n "$_from_ipk" ] && ver_disp="$_from_ipk"
    [ -z "$ver_disp" ] && ver_disp="$ver_tag"
  fi

  url="https://github.com/${FULL_REPO}/releases/download/${ver_tag}/${ipk_name}"
  echo ""
  echo "📥 Скачивание $ver_disp ($ipk_name)..."
  mkdir -p "$TMP"
  cd "$TMP" || return 1
  rm -f "$ipk_name"
  if ! download_file "$url" "$ipk_name" 1000000; then
    echo "❌ Ошибка скачивания $ver_disp"
    echo "   URL: $url"
    return 1
  fi

  if install_awg_ipk "$ipk_name" "$ver_disp"; then
    echo "🎉 Установлен awg-manager $ver_disp (full)"
  else
    _rc=$?
    [ "$_rc" = "2" ] && { rm -f "./$ipk_name"; return 2; }
    echo "⚠️ Ошибка установки"
    rm -f "./$ipk_name"
    return 1
  fi
  rm -f "./$ipk_name"
  return 0
}


# ---------------------------------------------------------------------------
# Пункт [88]: удаление компонентов
# ---------------------------------------------------------------------------
remove_singbox() {
  print_submenu "Удаление AWGM-Box (Sing-Box)"
  _bin=$(resolve_sb_bin)
  if [ -z "$_bin" ]      && [ ! -f "$SINGBOX_DIR/sing-box.meta.json" ]      && [ ! -f "$SINGBOX_DIR/awgm-box.meta.json" ]; then
    echo "sing-box / awgm-box не найден — нечего удалять"
    return 0
  fi
  echo "Будет удалено:"
  echo "  $SINGBOX_DIR/awgm-box  (+ .bak, meta)"
  echo "  $SINGBOX_DIR/sing-box  (+ .bak, meta, symlink)"
  if [ "$(yes_no "Удалить Sing-Box / awgm-box? [y/N]: " "n")" != "1" ]; then
    echo "→ отменено"
    return 0
  fi
  rm -f "$SINGBOX_DIR/awgm-box" "$SINGBOX_DIR/awgm-box.bak" "$SINGBOX_DIR/awgm-box.meta.json" 2>/dev/null || true
  rm -f "$SINGBOX_DIR/sing-box" "$SINGBOX_DIR/sing-box.bak" "$SINGBOX_DIR/sing-box.meta.json" 2>/dev/null || true
  rmdir "$SINGBOX_DIR" 2>/dev/null || true
  printf '%b\n' "${green}OK: Sing-Box / awgm-box удалён${reset}"
}


remove_awg_manager() {
  print_submenu "Удаление AWG-Manager"
  _inst=$(opkg list-installed 2>/dev/null | awk '/^awg-manager /{print $0; exit}')
  if [ -z "$_inst" ]; then
    echo "awg-manager не установлен через opkg"
  else
    echo "Установлен: $_inst"
  fi
  echo "Будет выполнено: opkg remove awg-manager"
  echo "  (конфиг /opt/etc/awg-manager сохраняется)"
  if [ "$(yes_no "Удалить пакет awg-manager? [y/N]: " "n")" != "1" ]; then
    echo "→ отменено"
    return 0
  fi
  # остановить сервис, если есть
  if [ -x /opt/etc/init.d/S99awg-manager ]; then
    /opt/etc/init.d/S99awg-manager stop 2>/dev/null || true
  fi
  if opkg remove awg-manager 2>/dev/null; then
    printf '%b\n' "${green}OK: awg-manager удалён (opkg)${reset}"
  else
    printf '%b\n' "${yellow}⚠ opkg remove не удался — пробуем --force-depends${reset}"
    opkg remove --force-depends awg-manager 2>/dev/null || true
  fi
}

remove_awg_full() {
  print_submenu "Полное удаление AWG-Manager + Sing-Box"
  echo "Будет выполнено:"
  echo "  opkg remove awg-manager"
  echo "  rm -f /opt/etc/opkg/awg_manager.conf"
  echo "  rm -rf /opt/etc/awg-manager /opt/etc/awg-manager.pre-restore-*"
  echo "  ndmc -c \"no ip host awgm-dnscheck.test\""
  echo "  ndmc -c \"system configuration save\""
  echo ""
  printf '%b\n' "${red}ВНИМАНИЕ: удалятся все настройки AWG Manager!${reset}"
  if [ "$(yes_no "Продолжить полное удаление? [y/N]: " "n")" != "1" ]; then
    echo "→ отменено"
    return 0
  fi

  if [ -x /opt/etc/init.d/S99awg-manager ]; then
    echo "→ остановка S99awg-manager ..."
    /opt/etc/init.d/S99awg-manager stop 2>/dev/null || true
  fi

  echo "→ opkg remove awg-manager ..."
  opkg remove awg-manager 2>/dev/null || opkg remove --force-depends awg-manager 2>/dev/null || true

  echo "→ удаление conf и каталогов ..."
  rm -f /opt/etc/opkg/awg_manager.conf 2>/dev/null || true
  rm -rf /opt/etc/awg-manager 2>/dev/null || true
  rm -rf /opt/etc/awg-manager.pre-restore-* 2>/dev/null || true

  if command -v ndmc >/dev/null 2>&1; then
    echo "→ ndmc: no ip host awgm-dnscheck.test"
    ndmc -c "no ip host awgm-dnscheck.test" 2>/dev/null || true
    echo "→ ndmc: system configuration save"
    ndmc -c "system configuration save" 2>/dev/null || true
  else
    printf '%b\n' "${yellow}⚠ ndmc не найден — шаг Keenetic пропущен${reset}"
  fi

  printf '%b\n' "${green}OK: полное удаление выполнено${reset}"
}


remove_awgm_route() {
  print_submenu "Удаление AWGM-Route (firc)"
  _cur=$(opkg list-installed 2>/dev/null | awk '/^awgm-route /{print $3; exit}')
  if [ -z "$_cur" ]; then
    echo "awgm-route не установлен — нечего удалять"
    return 0
  fi
  echo "Установлено: awgm-route $_cur"
  if [ "$(yes_no "Удалить awgm-route? [y/N]: " "n")" != "1" ]; then
    echo "→ отменено"
    return 0
  fi
  stop_firc_runtime || true
  printf '%b\n' "${green}→ opkg remove awgm-route ...${reset}"
  if ! opkg remove awgm-route 2>/dev/null; then
    echo "   ⚠ prerm не удался — --force-remove ..."
    opkg remove --force-remove awgm-route 2>/dev/null \
      || opkg remove --force-remove --force-depends awgm-route 2>/dev/null || true
  fi
  if opkg list-installed 2>/dev/null | grep -q '^awgm-route '; then
    opkg remove --force-remove --force-depends awgm-route 2>/dev/null || true
  fi
  if opkg list-installed 2>/dev/null | grep -q '^awgm-route '; then
    printf '%b\n' "${red}⚠ awgm-route всё ещё в списке пакетов${reset}"
    return 1
  fi
  printf '%b\n' "${green}OK: awgm-route удалён${reset}"
}

run_remove_components() {
  while true; do
    print_submenu "Удаление компонентов"
    echo "  [1]  Удалить AWG-Manager (пакет, конфиг сохранить)"
    echo "  [2]  Удалить AWGM-Box (Sing-Box)"
    echo "  [3]  Удалить AWGM-Route (firc)"
    echo "  [4]  Полное удаление (пакет + конфиги + DNS-check)"
    echo "  [0]  в главное меню"
    echo ""
    _c=$(ask "Выбор [0-4], Enter = назад: " "0")
    case "$_c" in
      1) remove_awg_manager; echo "" ;;
      2) remove_singbox; echo "" ;;
      3) remove_awgm_route; echo "" ;;
      4) remove_awg_full; echo "" ;;
      0|"") return 0 ;;
      *) echo "Неверный выбор."; echo "" ;;
    esac
  done
}

# Пункт [11]: доступ через туннель (встроено, без скачивания)
run_tunnel_access() {
  echo ""
  print_submenu "Доступ через туннель (WG / ZeroTier)"
  echo ""

  TUN_TMP="/tmp/awg-manager-tunnel-access.$$.sh"
  rm -f "$TUN_TMP"

  # Встроенная копия awg-manager-tunnel-access.sh
  cat > "$TUN_TMP" << 'AWG_TUNNEL_EMBED_EOF'
#!/bin/sh
#
# AWG Manager Tunnel Access for Keenetic + Entware
# Russian interface
#
# Purpose:
#   Give AWG Manager access through a selected Keenetic tunnel interface
#   (WireGuard nwgN or ZeroTier ztN) and provide a reliable rollback
#   to the exact saved state.
#
# Requirements:
#   - KeeneticOS with ndmc
#   - Entware
#   - jq (opkg install jq)
#   - AWG Manager with /opt/etc/awg-manager/settings.json
#
# JSON layout this script edits (verified on schemaVersion 32):
#   .server.interfaces  -> array, e.g. ["br0"]
#   .server.port        -> number
#   .server.interface   -> NOT touched by this script (single primary iface)
#
# ndmc output format:
#   Разные сборки KeeneticOS отдают "show interface X" либо текстом
#   (key: value), либо JSON. Формат определяется один раз при старте
#   (ndmc_preflight) и парсер выбирается соответственно.
#
# Run as root.
#

PATH="/opt/bin:/opt/sbin:/bin:/sbin:/usr/bin:/usr/sbin:$PATH"

# settings.json содержит приватные ключи — временные файлы создаём
# только с правами владельца.
umask 077

AWG_SETTINGS="/opt/etc/awg-manager/settings.json"
AWG_DIR="/opt/etc/awg-manager"
AWG_INIT="/opt/etc/init.d/S99awg-manager"
AWG_PKG="awg-manager"
# HTTP, а не HTTPS: официальная инструкция AWG Manager использует именно
# http://repo.hoaxisr.ru/install.sh, так как busybox wget на многих
# прошивках Keenetic не умеет TLS. Это только текст подсказки при ошибке
# (скрипт больше не выполняет установку сам), поэтому безопасно.
AWG_INSTALL_URL="http://repo.hoaxisr.ru/install.sh"
BACKUP_ROOT="$AWG_DIR/.tunnel-access-backup"
STATE_FILE="$BACKUP_ROOT/state.tsv"
FULL_SETTINGS="$BACKUP_ROOT/settings.json"
LOCK_FILE="/tmp/awg-manager-tunnel-access.lock"

MAX_WG_INDEX=63
MAX_ZT_INDEX=15
PORT_WAIT_SECONDS=10

TMP_LIST="/tmp/awg-tun-list.$$"
TMP_SETTINGS="$AWG_DIR/.settings.tmp.$$"
TMP_STATE="$BACKUP_ROOT/.state.tmp.$$"

NDMC_FORMAT=""      # json | text, определяется в ndmc_preflight
LOCK_OWNED=0

say() { printf '%s\n' "$*"; }
warn() { printf '%s\n' "$*" >&2; }
die() { warn "ОШИБКА: $*"; exit 1; }

# Цвета (NO_COLOR=1 — без ANSI)
green="\033[92m"
red="\033[91m"
yellow="\033[93m"
light_blue="\033[96m"
reset="\033[0m"
if [ -n "$NO_COLOR" ]; then
  green=""; red=""; yellow=""; light_blue=""; reset=""
fi


# Интерактивный ввод всегда с /dev/tty (иначе при curl|sh меню читает мусор/пустоту).
read_tty() {
    _prompt="$1"
    _var="$2"
    if [ -n "$_prompt" ]; then
        if [ -w /dev/tty ]; then
            printf '%s' "$_prompt" > /dev/tty
        else
            printf '%s' "$_prompt"
        fi
    fi
    if [ -r /dev/tty ]; then
        IFS= read -r "$_var" < /dev/tty || return 1
    else
        IFS= read -r "$_var" || return 1
    fi
    return 0
}


cleanup() {
    [ "$LOCK_OWNED" = "1" ] && rm -f "$LOCK_FILE"
    rm -f "$TMP_LIST" "$TMP_SETTINGS" "$TMP_STATE"
    return 0
}

# ---------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------

[ "$(id -u 2>/dev/null)" = "0" ] || die "скрипт нужно запускать от root"
command -v opkg >/dev/null 2>&1 || die "не найден opkg (нужен Entware)"
command -v ndmc >/dev/null 2>&1 || die "не найден ndmc"

# jq обязателен для settings.json — предложить установить
if ! command -v jq >/dev/null 2>&1; then
  printf '%b\n' "${red}ОШИБКА: не найден jq${reset}" >&2
  printf '%b\n' "  jq нужен для чтения/записи settings.json" >&2
  _ans=""
  if [ -r /dev/tty ]; then
    printf '%s' "Установить jq через opkg? [Y/n]: " > /dev/tty
    IFS= read -r _ans < /dev/tty || _ans=""
  else
    printf '%s' "Установить jq через opkg? [Y/n]: "
    IFS= read -r _ans || _ans=""
  fi
  case "${_ans:-Y}" in
    n|N|no|NO)
      die "jq не установлен — настройка туннеля невозможна"
      ;;
    *)
      say "→ opkg update && opkg install jq ..."
      opkg update 2>/dev/null || true
      if ! opkg install jq; then
        die "не удалось установить jq (opkg install jq)"
      fi
      command -v jq >/dev/null 2>&1 || die "jq установлен, но не найден в PATH"
      printf '%b\n' "${green}OK: jq установлен${reset}"
      ;;
  esac
fi

# Stale-lock aware locking: store PID, verify liveness on collision.
# ВАЖНО: trap ставится только ПОСЛЕ захвата lock — иначе выход по
# "скрипт уже выполняется" удалил бы lock чужого работающего процесса.
if [ -e "$LOCK_FILE" ]; then
    old_pid="$(cat "$LOCK_FILE" 2>/dev/null)"
    if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
        die "скрипт уже выполняется (pid $old_pid)"
    fi
    say "Найден протухший lock-файл (pid ${old_pid:-?} не активен) — снимаю."
    rm -f "$LOCK_FILE"
fi
printf '%s\n' "$$" > "$LOCK_FILE" || die "не удалось создать $LOCK_FILE"
LOCK_OWNED=1
trap cleanup EXIT INT TERM

# Этот скрипт не устанавливает и не обновляет AWG Manager — это отдельная
# задача. Здесь только проверка, что пакет установлен и рабочий.
if ! opkg list-installed 2>/dev/null | grep -q "^$AWG_PKG - "; then
    die "AWG Manager не установлен. Установка: wget -qO- $AWG_INSTALL_URL | sh"
fi

[ -f "$AWG_SETTINGS" ] || die "не найден $AWG_SETTINGS"
[ -x "$AWG_INIT" ] || die "не найден $AWG_INIT"

jq empty "$AWG_SETTINGS" 2>/dev/null || die "$AWG_SETTINGS повреждён (невалидный JSON)"

# ---------------------------------------------------------------------------
# ndmc wrappers
#
# Раньше здесь было `ndmc -c "$1" 2>/dev/null` без проверки кода возврата:
# при недоступном CLI скрипт получал пустой вывод, считал, что WireGuard
# нет, и молча возвращался в меню. Теперь ошибка видна.
# ---------------------------------------------------------------------------

ndmc_run() {
    _cmd="$1"
    _quiet="${2:-}"

    _out="$(ndmc -c "$_cmd" 2>&1)"
    _rc=$?

    # ndmc может завершиться с кодом 0, напечатав диагностику ndm.
    case "$_out" in
        *'failed to initialize'*|*'ndmc: system failed'*|*'Cli::Main'*) _rc=1 ;;
    esac

    if [ "$_rc" -ne 0 ]; then
        [ -n "$_quiet" ] || warn "ndmc: $_out"
        return 1
    fi

    printf '%s\n' "$_out"
    return 0
}

ndmc_cmd() { ndmc_run "$1"; }
ndmc_try() { ndmc_run "$1" quiet; }

ndmc_preflight() {
    if ! _ver="$(ndmc_try 'show version')"; then
        say ""
        say "Keenetic CLI недоступен — ndmc не отвечает:"
        ndmc -c "show version" 2>&1 | sed 's/^/  /'
        say ""
        say "Что проверить:"
        say "  1. Слот CLI занят другой сессией. Закрой веб-интерфейс роутера"
        say "     и лишние telnet/SSH-сессии, затем повтори."
        say "     Текущие сессии: ps w | grep '[n]dmc'"
        say "  2. Если вход был по telnet с логин-шеллом ndmc, этот ndmc держит"
        say "     слот. Запусти скрипт из отдельной сессии (dropbear из Entware)."
        say "  3. Служба ndm запущена: ps w | grep '[n]dm'"
        return 1
    fi

    if printf '%s' "$_ver" | jq empty 2>/dev/null; then
        NDMC_FORMAT="json"
    else
        NDMC_FORMAT="text"
    fi
    return 0
}

# ---------------------------------------------------------------------------
# jq helpers — all reads/writes of settings.json go through these
# ---------------------------------------------------------------------------

get_server_port() {
    p="$(jq -r '.server.port // empty' "$AWG_SETTINGS" 2>/dev/null)"
    case "$p" in
        ''|*[!0-9]*) printf '2222\n' ;;
        *) printf '%s\n' "$p" ;;
    esac
}

# Записать .server.port (число) в settings.json
set_server_port() {
    _newport="$1"
    case "$_newport" in
        ''|*[!0-9]*) warn "некорректный порт: $_newport"; return 1 ;;
    esac
    if [ "$_newport" -lt 1 ] || [ "$_newport" -gt 65535 ]; then
        warn "порт вне диапазона 1–65535: $_newport"
        return 1
    fi
    jq --argjson p "$_newport" '.server.port = $p' \
        "$AWG_SETTINGS" > "$TMP_SETTINGS" 2>/dev/null || {
        rm -f "$TMP_SETTINGS"
        warn "не удалось изменить .server.port"
        return 1
    }
    commit_settings "$TMP_SETTINGS" || return 1
    return 0
}

# Кто слушает порт: free | awg | other
# awg = процесс awg-manager, либо это уже текущий порт AWG
port_owner() {
    _p="$1"
    _cur_awg_port="${2:-}"

    # Есть ли LISTEN на порту?
    if ! netstat -lnt 2>/dev/null | awk -v p=":$_p" '$4 ~ p"$" { found=1 } END { exit !found }'; then
        echo "free"
        return 0
    fi

    # Имя процесса (netstat -p / ss -p, если доступны)
    _proc=""
    _np=$(netstat -lntp 2>/dev/null | awk -v p=":$_p" '
        $4 ~ p"$" {
            for (i = 1; i <= NF; i++)
                if ($i ~ /^[0-9]+\//) { print $i; exit }
        }')
    [ -n "$_np" ] && _proc="$_np"

    if [ -z "$_proc" ] && command -v ss >/dev/null 2>&1; then
        _proc=$(ss -lntp 2>/dev/null | grep -E ":$_p\\b" | head -1 | \
            sed -n 's/.*"\([^"]*\)".*/\1/p')
    fi

    case "$_proc" in
        *awg-manager*|*awg_manager*)
            echo "awg"
            return 0
            ;;
    esac

    # Уже текущий порт AWG Manager
    if [ -n "$_cur_awg_port" ] && [ "$_p" = "$_cur_awg_port" ]; then
        echo "awg"
        return 0
    fi

    echo "other"
    return 0
}

# Returns 0 (true) if iface is already present in .server.interfaces
interface_present() {
    iface="$1"
    jq -e --arg i "$iface" '.server.interfaces | index($i) != null' \
        "$AWG_SETTINGS" >/dev/null 2>&1
}

# Атомарная подмена settings.json: временный файл лежит в том же каталоге,
# поэтому mv — переименование в пределах ФС, а не copy+unlink.
# Права оригинала сохраняются.
commit_settings() {
    _new="$1"

    [ -s "$_new" ] || { warn "пустой результат jq"; return 1; }
    jq empty "$_new" 2>/dev/null || { warn "jq сгенерировал невалидный JSON"; return 1; }

    _mode="$(stat -c '%a' "$AWG_SETTINGS" 2>/dev/null)"
    case "$_mode" in
        ''|*[!0-7]*) _mode=600 ;;
    esac
    chmod "$_mode" "$_new" 2>/dev/null

    mv "$_new" "$AWG_SETTINGS" || { warn "не удалось сохранить settings.json"; return 1; }
    return 0
}

add_interface_to_awg() {
    linux="$1"

    interface_present "$linux" && return 0

    jq --arg i "$linux" \
       '.server.interfaces = ((.server.interfaces // []) + [$i] | unique)' \
       "$AWG_SETTINGS" > "$TMP_SETTINGS" 2>/dev/null

    if ! jq -e --arg i "$linux" '.server.interfaces | index($i) != null' \
            "$TMP_SETTINGS" >/dev/null 2>&1; then
        rm -f "$TMP_SETTINGS"
        warn "не удалось добавить $linux в .server.interfaces"
        return 1
    fi

    commit_settings "$TMP_SETTINGS" || { rm -f "$TMP_SETTINGS"; return 1; }
    return 0
}

# ---------------------------------------------------------------------------
# Tunnel interface discovery (WireGuard + ZeroTier, Keenetic CLI)
# ---------------------------------------------------------------------------
#
# Keenetic names:
#   WireguardN  -> Linux nwgN
#   ZeroTierN   -> Linux ztN  (ndmc: ZeroTier0, ZeroTier1, ...)
#
# Парсеры печатают 5 полей через TAB: ip, desc, sec, state, link.
# Пустые значения → "-" (чтобы IFS=TAB не схлопывал поля).

parse_tun_json() {
    # $1 = raw json, $2 = expected type (wireguard|zerotier), case-insensitive
    _want="$2"
    printf '%s' "$1" | jq -r --arg want "$_want" '
        def d: if . == null or . == "" then "-" else . end;
        (($.type // "") | ascii_downcase) as $t |
        if $t == $want then
            [ (.address | d),
              (.description | d),
              (."security-level" | d),
              (.state | d),
              (.link | d) ] | @tsv
        else empty end' 2>/dev/null
}

parse_tun_text() {
    # $1 = raw text, $2 = expected type substring (wireguard|zerotier)
    _o="$1"
    _want="$2"

    printf '%s' "$_o" | grep -qi "type:[[:space:]]*${_want}" || return 1

    _ip="$(printf '%s' "$_o" | sed -n 's/^[[:space:]]*address:[[:space:]]*\([^[:space:]]*\).*/\1/p' | head -n 1)"
    _desc="$(printf '%s' "$_o" | sed -n 's/^[[:space:]]*description:[[:space:]]*\(.*\)$/\1/p' | head -n 1 | tr '\t' ' ')"
    _sec="$(printf '%s' "$_o" | sed -n 's/^[[:space:]]*security-level:[[:space:]]*\([^[:space:]]*\).*/\1/p' | head -n 1)"
    _state="$(printf '%s' "$_o" | sed -n 's/^[[:space:]]*state:[[:space:]]*\([^[:space:]]*\).*/\1/p' | head -n 1)"
    _link="$(printf '%s' "$_o" | sed -n 's/^[[:space:]]*link:[[:space:]]*\([^[:space:]]*\).*/\1/p' | head -n 1)"

    printf '%s\t%s\t%s\t%s\t%s\n' \
        "${_ip:--}" "${_desc:--}" "${_sec:--}" "${_state:--}" "${_link:--}"
    return 0
}

# probe one ndmc interface name; on success print: Name\tip\tdesc\tsec\tstate\tlink
probe_ndmc_iface() {
    _ndmc_name="$1"
    _type_want="$2"

    _out="$(ndmc_try "show interface $_ndmc_name")" || return 1
    [ -n "$_out" ] || return 1

    if [ "$NDMC_FORMAT" = "json" ]; then
        _fields="$(parse_tun_json "$_out" "$_type_want")"
    else
        _fields="$(parse_tun_text "$_out" "$_type_want")"
    fi
    [ -n "$_fields" ] || return 1
    printf '%s\t%s\n' "$_ndmc_name" "$_fields"
    return 0
}

list_wg_interfaces() {
    _i=0
    while [ "$_i" -le "$MAX_WG_INDEX" ]; do
        probe_ndmc_iface "Wireguard$_i" "wireguard" || true
        _i=$((_i + 1))
    done
}

list_zt_interfaces() {
    # Keenetic CLI: ZeroTier0, ZeroTier1, ... → Linux zt0, zt1, ...
    _i=0
    while [ "$_i" -le "$MAX_ZT_INDEX" ]; do
        probe_ndmc_iface "ZeroTier$_i" "zerotier" || true
        _i=$((_i + 1))
    done

    # Запасной путь: Linux ztN уже есть (Entware ZeroTier / другой клиент),
    # а в ndmc интерфейса ZeroTierN нет. Добавляем ztN в список.
    # security-level для таких записей не меняем (имя уже linux).
    for _zt in $(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | grep -E '^zt[0-9]+$' || true); do
        _n="${_zt#zt}"
        # уже есть из ndmc?
        if grep -qE "^(ZeroTier|Zerotier)${_n}	" "$TMP_LIST" 2>/dev/null; then
            continue
        fi
        if grep -q "^${_zt}	" "$TMP_LIST" 2>/dev/null; then
            continue
        fi
        _ip=$(ip -4 -o addr show dev "$_zt" 2>/dev/null | awk '{print $4}' | head -1 | cut -d/ -f1)
        [ -n "$_ip" ] || _ip="-"
        # name=ztN, ip, desc, sec=- (не трогаем), state=up/down, link=-
        _state="up"
        ip link show "$_zt" 2>/dev/null | grep -q 'state DOWN' && _state="down"
        printf '%s	%s	%s	%s	%s	%s
' "$_zt" "$_ip" "ZeroTier(linux)" "-" "$_state" "-"
    done
}

# Объединённый список: сначала WG, потом ZeroTier
list_tunnel_interfaces() {
    list_wg_interfaces
    list_zt_interfaces
}

get_linux_name() {
    # WireguardN -> nwgN, ZeroTierN/ZerotierN -> ztN
    case "$1" in
        Wireguard*)
            n="${1#Wireguard}"
            if ip link show "nwg$n" >/dev/null 2>&1; then
                printf 'nwg%s\n' "$n"
            else
                printf '%s\n' "-"
            fi
            ;;
        ZeroTier*|Zerotier*)
            n="${1#ZeroTier}"
            n="${n#Zerotier}"
            if ip link show "zt$n" >/dev/null 2>&1; then
                printf 'zt%s\n' "$n"
            elif ip link show "zt$n" >/dev/null 2>&1; then
                printf 'zt%s\n' "$n"
            else
                # иногда индекс в Linux совпадает, даже если ndmc-имя другое
                if ip link show zt0 >/dev/null 2>&1 && [ "$n" = "0" ]; then
                    printf 'zt0\n'
                else
                    printf '%s\n' "-"
                fi
            fi
            ;;
        *)
            # если передали уже linux-имя
            if ip link show "$1" >/dev/null 2>&1; then
                printf '%s\n' "$1"
            else
                printf '%s\n' "-"
            fi
            ;;
    esac
}

iface_kind_label() {
    case "$1" in
        Wireguard*) printf 'WG' ;;
        ZeroTier*|Zerotier*) printf 'ZT' ;;
        *) printf '?' ;;
    esac
}

show_wg_list() {
    say ""
    say "Опрашиваю Keenetic CLI (WireGuard + ZeroTier)..."
    : > "$TMP_LIST"
    list_tunnel_interfaces >> "$TMP_LIST"

    if [ ! -s "$TMP_LIST" ]; then
        say "Туннели не найдены (Wireguard0-$MAX_WG_INDEX, ZeroTier0-$MAX_ZT_INDEX)."
        return 1
    fi

    say ""
    say "Туннели:"
    while IFS='	' read -r name ip desc sec state link; do
        _k="$(iface_kind_label "$name")"
        printf '  [%s] %-12s %-15s %-9s %s (%s/%s)\n' "$_k" "$name" "$ip" "$sec" "$desc" "$state" "$link"
    done < "$TMP_LIST"
    return 0
}

# 0 — выбран интерфейс, 1 — отмена/неверный ввод, 2 — интерфейсов нет
select_wg() {
    say ""
    say "Опрашиваю Keenetic CLI (WireGuard + ZeroTier)..."
    : > "$TMP_LIST"
    list_tunnel_interfaces >> "$TMP_LIST"
    [ -s "$TMP_LIST" ] || return 2

    say ""
    say "Выберите туннель (WireGuard / ZeroTier):"
    say ""
    n=1
    while IFS='	' read -r name ip desc sec state link; do
        _k="$(iface_kind_label "$name")"
        printf '%s) [%s] %s — %s — %s (%s/%s)\n' "$n" "$_k" "$name" "$ip" "$desc" "$state" "$link"
        n=$((n + 1))
    done < "$TMP_LIST"

    if ! read_tty "Выбор [1-$((n - 1)), 0=отмена]: " choice; then
        return 1
    fi

    case "$choice" in
        0|"") return 1 ;;
        *[!0-9]*) say "Неверный ввод."; return 1 ;;
    esac

    selected="$(sed -n "${choice}p" "$TMP_LIST")"
    [ -n "$selected" ] || { say "Нет пункта $choice."; return 1; }

    OLD_IFS="$IFS"
    IFS='	'
    # shellcheck disable=SC2086
    set -- $selected
    IFS="$OLD_IFS"

    SEL_NAME="$1"
    SEL_IP="$2"
    SEL_DESC="$3"
    SEL_SEC="$4"
    SEL_STATE="$5"
    SEL_LINK="$6"
    SEL_LINUX="$(get_linux_name "$SEL_NAME")"
    return 0
}

# ---------------------------------------------------------------------------
# Backup / restore
# ---------------------------------------------------------------------------

ensure_backup() {
    mkdir -p "$BACKUP_ROOT" || die "не удалось создать $BACKUP_ROOT"

    # Create the original snapshot only once. This is the rollback point.
    if [ ! -f "$FULL_SETTINGS" ]; then
        extra="$(jq -r '.server.interfaces // [] | map(select(. != "br0")) | .[]' "$AWG_SETTINGS" 2>/dev/null)"
        if [ -n "$extra" ]; then
            say ""
            say "ВНИМАНИЕ: в settings.json уже есть интерфейсы, кроме br0:"
            printf '%s\n' "$extra" | while IFS= read -r e; do say "  - $e"; done
            say "Это состояние будет сохранено как точка отката (\"исходное\")."
            say "Если это не так — сначала поправь settings.json/security-level вручную."
            printf "Продолжить и считать текущее состояние исходным? [y/N]: "
            if ! read_tty "" confirm_extra; then confirm_extra=""; fi
            case "$confirm_extra" in
                y|Y|д|Д) ;;
                *) say "Отменено."; return 1 ;;
            esac
        fi
        cp -p "$AWG_SETTINGS" "$FULL_SETTINGS" || die "не удалось сохранить settings.json"
    fi

    [ -f "$STATE_FILE" ] || : > "$STATE_FILE"

    if ! grep -q "^$SEL_NAME	" "$STATE_FILE" 2>/dev/null; then
        # Append atomically: write to tmp, then replace.
        cp -p "$STATE_FILE" "$TMP_STATE" 2>/dev/null || : > "$TMP_STATE"
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$SEL_NAME" "$SEL_IP" "$SEL_SEC" "$SEL_LINUX" "$SEL_DESC" \
            "$(date '+%Y-%m-%d %H:%M:%S')" >> "$TMP_STATE"
        mv "$TMP_STATE" "$STATE_FILE" || die "не удалось обновить $STATE_FILE"
    fi
    return 0
}

set_security_level() {
    iface="$1"
    level="$2"
    ndmc_cmd "interface $iface security-level $level" >/dev/null || {
        warn "не удалось установить security-level $level для $iface"
        return 1
    }
    return 0
}

save_keenetic() {
    ndmc_cmd "system configuration save" >/dev/null || {
        warn "не удалось сохранить конфигурацию Keenetic"
        return 1
    }
    return 0
}

restart_awg() {
    "$AWG_INIT" restart >/dev/null 2>&1 || {
        say "ПРЕДУПРЕЖДЕНИЕ: AWG Manager не подтвердил перезапуск."
        return 1
    }
    return 0
}

# Совпадением считается и конкретный адрес, и wildcard (0.0.0.0 / :: / *),
# на котором демон слушает все интерфейсы.
port_is_listening() {
    _ip="$1"
    _port="$2"

    netstat -lnt 2>/dev/null | awk -v ip="$_ip" -v p="$_port" '
        $1 ~ /^tcp/ {
            n = split($4, a, ":")
            if (n < 2) next
            addr = ""
            for (i = 1; i < n; i++) addr = addr (i > 1 ? ":" : "") a[i]
            if (a[n] == p && (addr == ip || addr == "0.0.0.0" || addr == "::" || addr == "*"))
                found = 1
        }
        END { exit !found }'
}

# Ждёт до $PORT_WAIT_SECONDS, пока AWG Manager не начнёт слушать порт:
# после рестарта демону нужно время на инициализацию.
wait_for_port() {
    _ip="$1"
    _port="$2"

    command -v netstat >/dev/null 2>&1 || {
        say "ПРЕДУПРЕЖДЕНИЕ: netstat недоступен, проверка порта пропущена."
        return 2
    }

    say "Проверка порта..."
    _elapsed=0
    while [ "$_elapsed" -lt "$PORT_WAIT_SECONDS" ]; do
        port_is_listening "$_ip" "$_port" && return 0
        _elapsed=$((_elapsed + 1))
        sleep 1
    done

    port_is_listening "$_ip" "$_port"
}

# ---------------------------------------------------------------------------
# Main actions
# ---------------------------------------------------------------------------

configure_access() {
    select_wg
    case "$?" in
        1) return 0 ;;
        2) say ""
           say "Туннели не найдены (WireGuard / ZeroTier)."
           say "Проверь: ndmc -c \"show interface Wireguard0\""
           say "         ndmc -c \"show interface ZeroTier0\""
           say "         ip link | grep -E 'nwg|zt'"
           return 1 ;;
    esac

    [ "$SEL_IP" != "-" ] || {
        say "У выбранного интерфейса нет IPv4-адреса."
        return 1
    }

    [ "$SEL_LINUX" != "-" ] || {
        say "Не найден Linux-интерфейс для $SEL_NAME (ожидается nwgN или ztN)."
        return 1
    }

    port="$(get_server_port)"

    say ""
    say "Выбран:"
    say "  Интерфейс: $SEL_NAME"
    say "  IP:        $SEL_IP"
    say "  Описание:  $SEL_DESC"
    say "  Было:      security-level $SEL_SEC"
    say "  Linux:     $SEL_LINUX"
    say ""
    printf '%b\n' "${green}security-level${reset} ${yellow}private${reset} снимает изоляцию интерфейса целиком, а не"
    printf '%b\n' "только порт $port: ${red}с той стороны туннеля станут доступны все службы,${reset}"
    printf '%b\n' "${red}слушающие на 0.0.0.0.${reset} После настройки проверь: netstat -lnt"
    say ""

    printf "Продолжить? [y/N]: "
    if ! read_tty "" answer; then answer=""; fi
    case "$answer" in
        y|Y|д|Д) ;;
        *) say "Отменено."; return 0 ;;
    esac

    # Смена порта (Enter — оставить текущий); занятый чужим процессом — спросить снова
    CUR_PORT="$port"
    PORT_CHANGED=0
    while :; do
        say ""
        printf "Порт AWG Manager [%s], Enter = оставить: " "$CUR_PORT"
        if ! read_tty "" new_port; then new_port=""; fi

        if [ -z "$new_port" ]; then
            port="$CUR_PORT"
            PORT_CHANGED=0
            break
        fi

        case "$new_port" in
            *[!0-9]*)
                say "Некорректный порт, введите число 1–65535 или Enter."
                continue
                ;;
        esac
        if [ "$new_port" -lt 1 ] || [ "$new_port" -gt 65535 ]; then
            say "Порт вне 1–65535, попробуйте ещё раз."
            continue
        fi

        if [ "$new_port" = "$CUR_PORT" ]; then
            port="$CUR_PORT"
            PORT_CHANGED=0
            break
        fi

        _who=$(port_owner "$new_port" "$CUR_PORT")
        case "$_who" in
            free)
                say "Порт $new_port свободен."
                port="$new_port"
                PORT_CHANGED=1
                break
                ;;
            awg)
                say "Порт $new_port уже использует AWG Manager — ок."
                port="$new_port"
                PORT_CHANGED=1
                break
                ;;
            other)
                say "Порт $new_port занят другим приложением. Укажите другой или Enter."
                continue
                ;;
        esac
    done
    [ "$PORT_CHANGED" = "1" ] && say "Порт будет изменён: $CUR_PORT → $port"

    ensure_backup || return 1

    # Снимок непосредственно перед изменением — нужен для отката шага 1,
    # если шаг 2 не выполнится.
    before="$BACKUP_ROOT/settings.before.$SEL_NAME.json"
    cp -p "$AWG_SETTINGS" "$before" 2>/dev/null

    step=1
    total=4
    [ "$PORT_CHANGED" = "1" ] && total=5

    if [ "$PORT_CHANGED" = "1" ]; then
        say "[$step/$total] Меняю порт AWG Manager → $port ..."
        set_server_port "$port" || return 1
        step=$((step + 1))
    fi

    say "[$step/$total] Добавляю $SEL_LINUX в AWG Manager (.server.interfaces)..."
    add_interface_to_awg "$SEL_LINUX" || return 1
    step=$((step + 1))

    case "$SEL_NAME" in
        zt[0-9]*|nwg[0-9]*)
            # Уже linux-имя (например zt0 из ip link) — security-level в ndmc не трогаем
            say "[$step/$total] security-level: пропуск (интерфейс $SEL_NAME без ndmc-имени)"
            ;;
        *)
            say "[$step/$total] Устанавливаю $SEL_NAME = private..."
            if ! set_security_level "$SEL_NAME" "private"; then
                say "Откатываю изменение settings.json..."
                if [ -f "$before" ] && cp -p "$before" "$AWG_SETTINGS"; then
                    say "settings.json возвращён к состоянию до запуска."
                else
                    say "ВНИМАНИЕ: откат settings.json не удался, проверь $AWG_SETTINGS"
                fi
                return 1
            fi
            ;;
    esac
    step=$((step + 1))

    say "[$step/$total] Сохраняю конфигурацию Keenetic..."
    save_keenetic || say "ПРЕДУПРЕЖДЕНИЕ: конфигурация не сохранена, изменения пропадут после перезагрузки."
    step=$((step + 1))

    say "[$step/$total] Перезапускаю AWG Manager..."
    restart_awg

    say ""
    wait_for_port "$SEL_IP" "$port"
    case "$?" in
        0)
            printf '%b\n' "${green}OK: AWG Manager слушает порт ${red}${port}${reset}"
            ;;
        1) say "ПРЕДУПРЕЖДЕНИЕ: порт $port не обнаружен в LISTEN за $PORT_WAIT_SECONDS секунд."
           say "Проверь: netstat -lnt | grep $port" ;;
        2) : ;;  # already warned inside wait_for_port
    esac

    say ""
    say "Адрес AWG Manager:"
    printf '%b\n' "  ${yellow}http://${SEL_IP}:${port}${reset}"
    say ""
    say "Точка отката сохранена в:"
    say "  $FULL_SETTINGS"
    say "  $STATE_FILE"
    return 0
}

restore_all() {
    if [ ! -f "$FULL_SETTINGS" ] && [ ! -f "$STATE_FILE" ]; then
        say ""
        say "Сохранённого состояния нет."
        return 0
    fi

    say ""
    say "Будут восстановлены изменения этого скрипта."
    say "Исходный settings.json: $FULL_SETTINGS"
    say ""

    printf "ТОЧНО вернуть всё как было? [y/N]: "
    if ! read_tty "" answer; then answer=""; fi
    case "$answer" in
        y|Y|д|Д) ;;
        *) say "Отменено."; return 0 ;;
    esac

    fail_count=0

    # Restore exact original AWG settings.
    if [ -f "$FULL_SETTINGS" ]; then
        jq empty "$FULL_SETTINGS" 2>/dev/null || die "резервный settings.json повреждён, откат остановлен"
        cp -p "$FULL_SETTINGS" "$AWG_SETTINGS" || die "не удалось восстановить settings.json"
        say "[+] settings.json восстановлен"
    fi

    # Restore exact original security levels.
    if [ -f "$STATE_FILE" ]; then
        while IFS='	' read -r iface ip oldsec linux desc timestamp; do
            [ -n "$iface" ] || continue
            [ -n "$oldsec" ] || continue
            [ "$oldsec" != "-" ] || {
                say "[!] $iface: исходный security-level неизвестен, пропускаю"
                fail_count=$((fail_count + 1))
                continue
            }

            say "[+] $iface -> security-level $oldsec"
            if ! set_security_level "$iface" "$oldsec"; then
                fail_count=$((fail_count + 1))
            fi
        done < "$STATE_FILE"
    fi

    say "[+] Сохраняю конфигурацию Keenetic..."
    save_keenetic || fail_count=$((fail_count + 1))

    say "[+] Перезапускаю AWG Manager..."
    restart_awg

    say ""
    if [ "$fail_count" -gt 0 ]; then
        say "Откат завершён С ОШИБКАМИ ($fail_count шаг(ов) не выполнены)."
        say "Проверь вручную: ndmc -c \"show interface WireguardN\""
        say "Резервная копия НЕ удалена (нужна для повторной попытки):"
        say "  $BACKUP_ROOT"
        return 1
    fi

    say "Откат завершён."
    # Полный успех: точка отката больше не актуальна для будущих запусков —
    # снимаем её, чтобы следующий configure_access() снял свежий снапшот
    # текущего (уже восстановленного) состояния.
    rm -f "$FULL_SETTINGS" "$STATE_FILE"
    rm -f "$BACKUP_ROOT"/settings.before.*.json 2>/dev/null
    say "Точка отката снята — при следующей настройке будет создана заново."
    return 0
}

# IP интерфейса (первый IPv4) или пусто
iface_ipv4() {
    ip -4 -o addr show dev "$1" 2>/dev/null | awk '{print $4}' | head -1 | cut -d/ -f1
}

# По IP и списку ifaces найти имя интерфейса; primary — запасной
resolve_listen_iface() {
    _lip="$1"
    _primary="$2"
    shift 2
    # все / 0.0.0.0 / IPv6 any / loopback → primary
    case "$_lip" in
        0.0.0.0|127.0.0.1|::|::1|'')
            printf '%s\n' "$_primary"
            return 0
            ;;
    esac
    for _if in "$@"; do
        [ -n "$_if" ] || continue
        _ip=$(iface_ipv4 "$_if")
        [ "$_ip" = "$_lip" ] && { printf '%s\n' "$_if"; return 0; }
    done
    # не нашли — primary
    printf '%s\n' "$_primary"
}

show_status() {
    port="$(get_server_port)"
    primary="$(jq -r '.server.interface // "br0"' "$AWG_SETTINGS" 2>/dev/null)"
    [ -n "$primary" ] && [ "$primary" != "null" ] || primary="br0"

    # .server.interfaces — массив доп. интерфейсов (может отсутствовать)
    extra="$(jq -r '(.server.interfaces // []) | .[]' "$AWG_SETTINGS" 2>/dev/null)"

    clear 2>/dev/null || true
    printf '%b\n' "${light_blue}================================================${reset}"
    printf '%b\n' "${light_blue}  Текущая конфигурация${reset}"
    printf '%b\n' "${light_blue}================================================${reset}"
    say ""
    show_wg_list

    say ""
    say "AWG Manager сейчас слушает:"

    _printed=0
    if command -v netstat >/dev/null 2>&1; then
        # local address column: 0.0.0.0:8080, 10.0.130.4:8080, :::8080
        listen="$(netstat -lnt 2>/dev/null | awk -v p=":$port" '
            $4 ~ p"$" {
                a=$4
                sub(/:[0-9]+$/, "", a)
                if (a == ":::" || a == "::") a="0.0.0.0"
                print a
            }')"
        if [ -n "$listen" ]; then
            # shellcheck disable=SC2086
            set -- $extra
            echo "$listen" | sort -u | while read -r lip; do
                [ -n "$lip" ] || continue
                iname=$(resolve_listen_iface "$lip" "$primary" $extra)
                printf '                  %s:%s ("%b%s%b")\n' \
                    "$lip" "$port" "${green}" "$iname" "${reset}"
                _printed=1
            done
            _printed=1
        fi
    fi

    if [ "$_printed" = "0" ]; then
        # нет netstat / нет LISTEN — показать по конфигу
        if [ -n "$extra" ]; then
            echo "$extra" | while read -r iname; do
                [ -n "$iname" ] || continue
                ip4=$(iface_ipv4 "$iname")
                [ -n "$ip4" ] || ip4="?"
                printf '                  %s:%s ("%b%s%b")\n' \
                    "$ip4" "$port" "${green}" "$iname" "${reset}"
            done
        fi
        pip=$(iface_ipv4 "$primary")
        [ -n "$pip" ] || pip="0.0.0.0"
        printf '                  %s:%s ("%b%s%b")\n' \
            "$pip" "$port" "${green}" "$primary" "${reset}"
        if ! command -v netstat >/dev/null 2>&1; then
            say "  (netstat недоступен — по данным settings.json)"
        else
            say "  (LISTEN на порту $port не найден — по данным settings.json)"
        fi
    fi

    say ""
    if [ -f "$STATE_FILE" ]; then
        say "Точка отката: $BACKUP_ROOT"
        say "Изменённые интерфейсы:"
        while IFS='	' read -r iface ip oldsec linux desc ts; do
            [ -n "$iface" ] || continue
            printf '  %-11s было: %-8s %s (%s)\n' "$iface" "$oldsec" "$linux" "$ts"
        done < "$STATE_FILE"
    else
        say "Точка отката отсутствует."
    fi
    return 0
}

menu() {
    empty_streak=0
    light_blue="\033[96m"
    yellow="\033[93m"
    reset="\033[0m"
    while :; do
        clear 2>/dev/null || true
        printf '%b\n' "${light_blue}================================================${reset}"
        printf '%b\n' "${light_blue}  Доступ через туннель (WG / ZeroTier)${reset}"
        printf '%b\n' "${light_blue}================================================${reset}"
        say ""
        printf '%b\n' "${yellow}Выберите действие:${reset}"
        say ""
        say "  [1]  Настроить доступ через туннель"
        say "  [2]  Вернуть ВСЁ как было"
        say "  [3]  Показать текущую конфигурацию"
        say "  [0]  выход"
        say ""

        if ! read_tty "Выберите [0-3], Enter = выход: " choice; then
            say "Нет ввода (EOF) — выход."
            exit 0
        fi

        case "$choice" in
            1)
                empty_streak=0
                configure_access
                read_tty "Нажмите Enter для возврата в меню... " _
                ;;
            2)
                empty_streak=0
                restore_all
                read_tty "Нажмите Enter для возврата в меню... " _
                ;;
            3)
                empty_streak=0
                show_status
                say ""
                read_tty "Нажмите Enter для возврата в меню... " _
                ;;
            0|"")
                # Enter / 0 — выход в основное меню установщика
                exit 0
                ;;
            *)
                empty_streak=0
                say "Неверный выбор."
                ;;
        esac
    done
}

ndmc_preflight || die "Keenetic CLI недоступен — настройка невозможна"

menu

AWG_TUNNEL_EMBED_EOF

  if ! head -1 "$TUN_TMP" | grep -q '^#!'; then
    echo "❌ Встроенный скрипт туннеля повреждён"
    rm -f "$TUN_TMP"
    return 1
  fi

  chmod +x "$TUN_TMP"
  echo "→ Запуск встроенного модуля туннеля ..."
  echo ""
  # curl|sh: stdin — труба; без /dev/tty дочернее меню «крутится»
  if [ -r /dev/tty ]; then
    ( cd /tmp && exec </dev/tty >/dev/tty 2>/dev/tty; sh "$TUN_TMP" )
  else
    sh "$TUN_TMP"
  fi
  rc=$?
  rm -f "$TUN_TMP"
  return "$rc"
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
main() {
  print_banner

  detect_arch
  echo ""
  detect_installed
  show_installed
  echo "→ Проверяем доступные версии в релизе..."
  fetch_release_assets
  run_menu

  if [ "$DO_AWG" != "1" ] && [ "$DO_SB" != "1" ]; then
    echo "Нечего устанавливать. Выход."
    exit 0
  fi

  # NEW_AWG / NEW_SB уже из fetch_release_assets выше
  decide_awg
  decide_sb

  if [ "$DO_AWG" != "1" ] && [ "$DO_SB" != "1" ]; then
    echo "Нечего устанавливать. Выход."
    exit 0
  fi

  mkdir -p "$TMP"
  cd "$TMP"
  rm -f ./* 2>/dev/null || true

  [ "$DO_AWG" = "1" ] && install_awg_upx
  [ "$DO_SB" = "1" ] && install_sb_upx

  echo ""
  echo "=== Готово ($ARCH) ==="
  [ "$DO_AWG" = "1" ] && echo "   awg-manager: $NEW_AWG ($AWG_MODE)"
  [ "$DO_SB" = "1" ] && echo "   sing-box:    ${NEW_SB:-ok} ($SB_MODE)"
  # cleanup_tmp сработает по trap EXIT
}

main "$@"
