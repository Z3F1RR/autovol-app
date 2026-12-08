#!/data/data/com.termux/files/usr/bin/bash
# PDM: complete setup from the phone (Termux), step by step, safe to re-run at any point:
#   app → router login → router components check → USB flash (ext4, from the phone via OTG)
#   → Entware on the router → python3 + pdm-agent → settings handed over to the app.
# Usage:  bash pdm-setup.sh [--server https://host/key]
set -u

REL="${PDM_REL:-https://github.com/Z3F1RR/autovol-app/releases/download/pdm-app}"
R="${PDM_ROUTER:-192.168.1.1}"
ST="$HOME/.pdm-setup"            # saved answers (router password, root password, server), mode 600
CJ="$HOME/.pdm-cookies"
DL="$HOME/pdm"
PKG=io.github.z3f1rr.pdm
mkdir -p "$DL"

ARG_SERVER=""
[ "${1:-}" = "--server" ] && ARG_SERVER="${2:-}"

say()  { printf '\n\033[1m%s\033[0m\n' "$*"; }
ok()   { printf '  ✓ %s\n' "$*"; }
die()  { printf '\n\033[31mСТОП:\033[0m %s\n' "$*"; exit 1; }
ask()  { local v; printf '%s' "$1" >&2; read -r v; printf '%s' "$v"; }
yes()  { case "$1" in д*|Д*|y*|Y*) return 0;; *) return 1;; esac; }

# ---------------------------------------------------------------- saved answers
SERVER=""
[ -f "$ST" ] && . "$ST"
[ -n "$ARG_SERVER" ] && SERVER="$ARG_SERVER"
save() {
  umask 077
  printf 'RLOGIN=%q\nRPASS=%q\nROOTPW=%q\nSERVER=%q\n' "${RLOGIN:-admin}" "${RPASS:-}" "${ROOTPW:-}" "${SERVER:-}" > "$ST"
}

# ---------------------------------------------------------------- 0. tools
say "0. Инструменты Termux"
need=""
for c in curl ssh sshpass md5sum sha256sum; do command -v $c >/dev/null || need="$need $c"; done
if [ -n "$need" ]; then
  pkg install -y curl openssh sshpass coreutils >/dev/null 2>&1 || die "не удалось поставить пакеты Termux (нужен интернет): pkg install curl openssh sshpass coreutils"
fi
ok "curl, ssh, sshpass есть"

# ---------------------------------------------------------------- 1. files from the release (need normal internet once)
say "1. Файлы установки"
fetch() {  # name
  # always the latest; the copy from last time only if GitHub is unreachable right now
  curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors -m 120 -o "$DL/$1.part" "$REL/$1" && mv "$DL/$1.part" "$DL/$1"
  [ -s "$DL/$1" ]
}
fetch pdm-agent-install.sh || die "не скачался установщик агента с GitHub. Нужен обычный интернет (не белые списки)."
ok "установщик агента скачан"

# ---------------------------------------------------------------- 2. the app: only when there is a newer build
say "2. Приложение ПДМ-статус"
have=$( { su -c "dumpsys package $PKG" 2>/dev/null || dumpsys package $PKG 2>/dev/null; } | grep -o 'versionCode=[0-9]*' | head -n1 | cut -d= -f2)
latest=$(curl -fsS -m 20 --retry 3 https://api.github.com/repos/Z3F1RR/autovol-app/releases/tags/pdm-app 2>/dev/null \
  | grep -o '"name": *"ПДМ-статус (сборка [0-9]*)"' | grep -o '[0-9]*' | head -n1)
if [ -n "$have" ] && [ -n "$latest" ] && [ "$have" -ge "$latest" ]; then
  ok "приложение свежее (сборка $have)"
elif [ -z "$latest" ] && [ -n "$have" ]; then
  ok "приложение стоит (сборка $have), проверить обновление не удалось"
else
  APK="$DL/PDM-status-${latest:-new}.apk"
  if [ ! -s "$APK" ]; then
    echo "  Качаю сборку ${latest:-новую}${have:+ (сейчас $have)}. Обрывы не страшны: докачка продолжится с места обрыва."
    # resume on a bad connection: -C - continues the .part file, retries on any error
    n=0
    until curl -fL -C - --retry 10 --retry-delay 3 --retry-all-errors -m 900 -o "$APK.part" "$REL/PDM-status.apk"; do
      n=$((n + 1)); [ $n -ge 5 ] && die "не скачалось приложение. Запусти скрипт ещё раз — докачка продолжится."
      sleep 5
    done
    mv "$APK.part" "$APK"
    ls "$DL"/PDM-status-*.apk 2>/dev/null | grep -v "$APK" | xargs rm -f 2>/dev/null
  fi
  termux-open "$APK" || die "не открылся установщик APK: открой $APK вручную."
  echo "  Подтверди установку в окне Android."
  ask "  Нажми Enter, когда приложение установится… " >/dev/null
  ok "приложение обновлено"
fi

# ---------------------------------------------------------------- 3. router login
say "3. Вход в роутер"
curl -s -m 4 -o /dev/null "http://$R/auth" || die "роутер $R не отвечает. Подключись к Wi-Fi вагона и выключи VPN на время установки."

rci_auth() {
  local h code realm chal md5 hash lj pj
  rm -f "$CJ"
  h=$(curl -s -m 6 -c "$CJ" -b "$CJ" -D - -o /dev/null "http://$R/auth" | tr -d '\r')
  code=$(printf '%s' "$h" | awk 'NR==1{print $2}')
  [ "$code" = "200" ] && return 0
  realm=$(printf '%s\n' "$h" | awk -F': ' 'tolower($1)=="x-ndm-realm"{print $2}')
  chal=$(printf '%s\n' "$h" | awk -F': ' 'tolower($1)=="x-ndm-challenge"{print $2}')
  [ -n "$realm" ] && [ -n "$chal" ] || return 2
  md5=$(printf '%s' "$RLOGIN:$realm:$RPASS" | md5sum | cut -d' ' -f1)
  hash=$(printf '%s' "$chal$md5" | sha256sum | cut -d' ' -f1)
  lj=$(printf '%s' "$RLOGIN" | sed 's/\\/\\\\/g; s/"/\\"/g')
  code=$(curl -s -m 6 -c "$CJ" -b "$CJ" -H 'Content-Type: application/json' -o /dev/null -w '%{http_code}' \
    -d "{\"login\":\"$lj\",\"password\":\"$hash\"}" "http://$R/auth")
  [ "$code" = "200" ]
}
rci_get() { curl -s -m 15 -b "$CJ" "http://$R/rci$1"; }
rci_cli() {  # one CLI command; prints the router's error if there is one
  local cmd out
  cmd=$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')
  out=$(curl -s -m 30 -b "$CJ" -H 'Content-Type: application/json' -d "[{\"parse\":\"$cmd\"}]" "http://$R/rci/")
  if printf '%s' "$out" | grep -q '"status": *"error"'; then
    printf '%s' "$out" | grep -o '"message": *"[^"]*"' | head -n1 | sed 's/.*: *"//; s/"$//'
    return 1
  fi
}

RLOGIN="${RLOGIN:-admin}"
if [ -z "${RPASS:-}" ] || ! rci_auth; then
  RLOGIN=$(ask "  Логин роутера [admin]: "); RLOGIN="${RLOGIN:-admin}"
  printf '  Пароль роутера: '; read -rs RPASS; echo
  rci_auth || die "роутер не принял логин или пароль."
  save
fi
ok "вошёл как $RLOGIN"

# ---------------------------------------------------------------- 4. components
say "4. Компоненты роутера"
ver=$(rci_get /show/version)
comps=$(printf '%s' "$ver" | tr -d '\n' | grep -o '"components": *"[^"]*"' | sed 's/.*: *"//; s/"$//')
if printf '%s' ",$comps," | grep -q ',opkg,'; then
  ok "OPKG установлен"
else
  echo "  Нужны два компонента: «Поддержка открытых пакетов (OPKG)» и «Файловая система Ext»."
  echo "  Их ставят в веб-интерфейсе роутера (из скрипта небезопасно: роутер может заодно обновить прошивку):"
  echo "    «Общие настройки» → «Изменить набор компонентов» → отметь оба → «Установить»."
  echo "  Роутер перезагрузится: 2–3 минуты без интернета в вагоне. Потом запусти этот скрипт снова."
  a=$(ask "  Они уже установлены? [д/Н] ")
  yes "$a" || { termux-open-url "http://$R/" 2>/dev/null; exit 0; }
fi

# ---------------------------------------------------------------- 5. USB flash with label PDM
say "5. Флешка для Entware"
media=$(rci_get /show/media)
if printf '%s' "$media" | grep -q '"label": *"PDM"'; then
  ok "роутер видит флешку PDM"
else
  echo "  Роутер не видит флешку с меткой PDM."
  if su -c "sm list-volumes all" 2>/dev/null | grep -q '^public:'; then
    echo "  В телефоне есть USB-накопитель — готовлю его (формат ext4, всё на нём сотрётся)."
    fetch pdm-usb.sh || die "не скачался скрипт флешки с GitHub."
    bash "$DL/pdm-usb.sh" || die "флешка не подготовлена."
  else
    echo "  Вставь флешку в телефон через OTG и запусти скрипт снова — он её отформатирует."
    echo "  Если флешка уже подготовлена этим скриптом, просто вставь её в USB-порт роутера и запусти скрипт снова."
    exit 0
  fi
  echo
  echo "  Теперь вынь флешку из телефона и вставь в USB 3.0 порт роутера (синий, на корпусе)."
  ask "  Нажми Enter, когда вставишь… " >/dev/null
  for i in $(seq 1 20); do
    rci_get /show/media | grep -q '"label": *"PDM"' && break
    sleep 3
  done
  rci_get /show/media | grep -q '"label": *"PDM"' || die "роутер не увидел флешку PDM за минуту. Проверь, что стоит компонент «Файловая система Ext», и запусти снова."
  ok "роутер видит флешку PDM"
fi

# ---------------------------------------------------------------- 6. Entware
say "6. Entware на роутере"
port222() { timeout 3 bash -c "</dev/tcp/$R/222" 2>/dev/null; }
wait222() {  # seconds
  local n=$(( $1 / 5 ))
  for i in $(seq 1 $n); do
    port222 && return 0
    printf '.'
    sleep 5
  done
  return 1
}
if port222; then
  ok "Entware уже работает"
else
  rci_get /show/running-config | grep -q 'opkg disk PDM' || {
    e=$(rci_cli "opkg disk PDM:/") || die "роутер не принял «opkg disk PDM:/»: $e"
    rci_cli "system configuration save" >/dev/null
  }
  printf '  Жду установку Entware с флешки (до 4 минут)'
  if ! wait222 240; then
    echo
    echo "  С флешки не встало — пробую скачать установщик самим роутером (нужен обычный интернет)."
    rci_cli "no opkg disk" >/dev/null
    sleep 3
    e=$(rci_cli "opkg disk PDM:/ https://bin.entware.net/aarch64-k3.10/installer/aarch64-installer.tar.gz") || die "роутер не принял команду установки: $e"
    rci_cli "system configuration save" >/dev/null
    printf '  Жду (до 6 минут)'
    wait222 360 || die "Entware не поднялся. Открой «Диагностика» → «Системный журнал» в роутере, найди строки Opkg и пришли их."
  fi
  echo
  ok "Entware работает, SSH на порту 222"
fi

# ---------------------------------------------------------------- 7. root password
say "7. Пароль root на роутере"
sshr() {  # password, command...
  local pw="$1"; shift
  sshpass -p "$pw" ssh -p 222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
    -o ConnectTimeout=8 root@$R "$@"
}
if [ -n "${ROOTPW:-}" ] && sshr "$ROOTPW" true; then
  ok "вход по сохранённому паролю"
elif sshr keenetic true; then
  NEWPW=$(head -c 12 /dev/urandom | base64 | tr -d '/+=' | head -c 16)
  sshr keenetic "echo 'root:$NEWPW' | chpasswd 2>/dev/null || printf '%s\n%s\n' '$NEWPW' '$NEWPW' | passwd root >/dev/null 2>&1"
  if sshr "$NEWPW" true; then
    ROOTPW="$NEWPW"; save
    ok "стандартный пароль keenetic заменён (новый сохранён в $ST)"
  else
    ROOTPW=keenetic; save
    echo "  ! Не удалось сменить пароль root, остался keenetic. Смени позже: ssh root@$R -p 222, затем passwd"
  fi
else
  die "не получилось войти по SSH (ни сохранённый пароль, ни keenetic). Если менял пароль root сам — впиши его в $ST как ROOTPW=… и запусти снова."
fi

# ---------------------------------------------------------------- 8. python + agent
say "8. Python и агент"
if ! sshr "$ROOTPW" "test -x /opt/bin/python3"; then
  echo "  Ставлю python3 на роутер (1–3 минуты, нужен обычный интернет)…"
  sshr "$ROOTPW" "opkg update >/dev/null && opkg install python3 ca-certificates >/dev/null" || die "opkg не смог поставить python3. Скорее всего, сейчас белые списки — запусти скрипт, когда будет обычный интернет."
fi
ok "python3 есть"
sshr "$ROOTPW" "cat > /opt/pdm-install.sh" < "$DL/pdm-agent-install.sh" || die "не удалось передать установщик на роутер."
out=$(sshr "$ROOTPW" "sh /opt/pdm-install.sh" 2>&1)
printf '%s\n' "$out" | tail -n 3 | sed 's/^/  /'
printf '%s' "$out" | grep -q "pdm-agent работает" || die "агент не запустился, установщик откатил изменения."
# the key: from the installer's output, or straight from the config file
TOKEN=$(printf '%s\n' "$out" | grep -A2 'Ключ для приложения' | grep -oE '^[0-9a-f]{32}$' | head -n1)
if [ -z "$TOKEN" ]; then
  cfg=$(sshr "$ROOTPW" "cat /opt/pdm/config.json" 2>&1)
  TOKEN=$(printf '%s' "$cfg" | grep -oE '"token": *"[0-9a-f]+"' | grep -oE '[0-9a-f]{16,}')
  [ -n "$TOKEN" ] || die "не прочитался ключ агента. Ответ роутера: $cfg"
fi
ok "ключ агента получен"
# settings for the agent: router login (KeeneticOS 5 wants it even on localhost), check server,
# short links (wifi.pdm, and wifi.<your domain> if the server has one)
jq_s() { printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"; }
HOST=$(printf '%s' "$SERVER" | sed -E 's#^[a-z]+://##; s#[/:].*##')
LINKS='"wifi.pdm"'
case "$HOST" in *[a-z]*.*[a-z]*) LINKS="$LINKS, $(jq_s "wifi.$HOST")";; esac
PAY="{\"rlogin\": $(jq_s "$RLOGIN"), \"rpass\": $(jq_s "$RPASS"), \"links\": [$LINKS]"
[ -n "$SERVER" ] && PAY="$PAY, \"server\": $(jq_s "${SERVER%/}")"
PAY="$PAY}"
res=$(printf '%s' "$PAY" | sshr "$ROOTPW" '/opt/bin/python3 -c "import json,sys;p=\"/opt/pdm/config.json\";c=json.load(open(p));c.update(json.loads(sys.stdin.read()));json.dump(c,open(p,\"w\"));print(\"ok\")" && /opt/etc/init.d/S99pdm-agent restart' 2>&1)
if printf '%s' "$res" | grep -q '^ok'; then save; ok "настройки агента записаны"
else echo "  ! Настройки агента не записались: $res"; fi
sleep 3
curl -s -m 5 "http://$R:8099/health" | grep -q '"ok"' || die "агент не отвечает на порту 8099."
ok "агент работает: http://$R:8099/"

# ---------------------------------------------------------------- 9. hand everything to the app
say "9. Настройки в приложение"
enc() { local LC_ALL=C s="$1" o="" c i; for ((i=0; i<${#s}; i++)); do c="${s:i:1}"; case "$c" in [a-zA-Z0-9.~_-]) o+="$c";; *) o+=$(printf '%%%02X' "'$c");; esac; done; printf '%s' "$o"; }
LINK="pdmstatus://setup?token=$(enc "$TOKEN")&login=$(enc "$RLOGIN")&pass=$(enc "$RPASS")"
[ -n "$SERVER" ] && LINK="$LINK&server=$(enc "$SERVER")"
am start -a android.intent.action.VIEW -d "$LINK" >/dev/null 2>&1 || termux-open-url "$LINK"
ok "в приложении нажми «Применить»"

say "Готово."
cat <<EOF
  • Агент работает на роутере круглосуточно: статистика, пакеты, автовыбор канала, лечение модемов.
  • Страница для пассажиров: http://wifi.pdm${HOST:+ или http://wifi.$HOST} (запасной адрес http://$R:8099/)
  • Пакеты трафика внеси заново в приложении: карточка модема → «Трафик» → «Указать».
  • Повторный запуск этого скрипта обновит агента и приложение, ничего не сломав.
EOF
