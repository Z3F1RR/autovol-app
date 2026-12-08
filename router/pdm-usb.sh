#!/data/data/com.termux/files/usr/bin/bash
# Prepares a USB flash drive for Entware on the Keenetic, from a rooted Android phone (Termux + su):
# formats it as ext4 (label PDM) and puts the Entware installer into the "install" folder.
# Only touches removable drives that Android itself lists as USB volumes (/dev/block/vold/public:*):
# the phone's own storage never appears there. Asks for confirmation before formatting.
set -u

URL="https://bin.entware.net/aarch64-k3.10/installer/EN_aarch64-installer.tar.gz"
ARCH="$HOME/EN_aarch64-installer.tar.gz"
MNT=/data/local/tmp/pdmusb

die() { echo; echo "СТОП: $*"; exit 1; }

su -c true 2>/dev/null || die "нет root. Разреши Termux в KernelSU (Суперпользователь) и запусти снова."

# 1. installer first: if there's no internet, nothing gets formatted
if [ ! -s "$ARCH" ]; then
  echo "Скачиваю установщик Entware…"
  command -v curl >/dev/null || pkg install -y curl >/dev/null 2>&1
  curl -fL --retry 3 -o "$ARCH.part" "$URL" && mv "$ARCH.part" "$ARCH" || die "не скачался установщик (нужен обычный интернет, не белые списки)."
fi
tar -tzf "$ARCH" >/dev/null 2>&1 || { rm -f "$ARCH"; die "архив установщика битый, запусти ещё раз."; }

# 2. removable volumes known to Android
VOLS=$(su -c "sm list-volumes all" 2>/dev/null | awk '$1 ~ /^public:/ {print $1}')
[ -n "$VOLS" ] || die "флешка не найдена. Вставь её через OTG, дождись уведомления Android о USB-накопителе и запусти снова."

BEST=""; BEST_SIZE=0
echo
echo "Найденные USB-накопители:"
for v in $VOLS; do
  dev="/dev/block/vold/$v"
  size=$(su -c "blockdev --getsize64 '$dev'" 2>/dev/null || echo 0)
  info=$(su -c "blkid '$dev'" 2>/dev/null | sed 's/^[^:]*: //')
  printf '  %s  %s ГБ  %s\n' "$v" "$((size / 1000000000))" "$info"
  if [ "$size" -gt "$BEST_SIZE" ]; then BEST="$v"; BEST_SIZE=$size; fi
done
DEV="/dev/block/vold/$BEST"
[ "$BEST_SIZE" -gt 1000000000 ] || die "накопитель меньше 1 ГБ — это точно флешка?"
[ "$BEST_SIZE" -lt 600000000000 ] || die "накопитель больше 600 ГБ — для этого скрипта выбери флешку поменьше."

echo
echo "Будет ОТФОРМАТИРОВАН: $BEST ($((BEST_SIZE / 1000000000)) ГБ). Всё на нём сотрётся."
printf 'Напиши ДА и нажми Enter: '
read -r ans
[ "$ans" = "ДА" ] || die "отменено, ничего не тронуто."

# 3. unmount, format
su -c "sm unmount $BEST" >/dev/null 2>&1
sleep 2
su -c "grep -q '$BEST' /proc/mounts" && die "Android не отпустил флешку. Отключи её в Настройки → Память → USB → Извлечь и запусти снова."
MKFS=$(su -c "command -v mke2fs || ls /system/bin/mke2fs" 2>/dev/null | head -n1)
[ -n "$MKFS" ] || die "в системе нет mke2fs."
echo "Форматирую в ext4…"
su -c "$MKFS -F -q -t ext4 -L PDM '$DEV'" || die "форматирование не удалось."

# 4. installer into /install
# one su call: with KernelSU each call may get its own mount namespace
su -c "mkdir -p $MNT && mount -t ext4 '$DEV' $MNT && mkdir -p $MNT/install && cp '$ARCH' $MNT/install/ && chmod 755 $MNT/install && sync && ls -l $MNT/install; R=\$?; umount $MNT; rmdir $MNT; exit \$R" || die "не получилось записать установщик на флешку."
echo
echo "Готово: флешка в ext4 (метка PDM), в папке install лежит установщик Entware."
echo "Android может написать, что накопитель не поддерживается, — это нормально. Вынимай и вставляй в роутер."
