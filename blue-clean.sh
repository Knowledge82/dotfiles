#!/usr/bin/env bash
# blue-clean — удаляет все известные системе Bluetooth-устройства.
#
# Использование:
#   blue-clean                  удалить всё
#   blue-clean AA:BB:CC:DD:EE:FF ...   удалить всё, КРОМЕ перечисленных MAC
#   blue-clean -n               "сухой прогон": только показать, что будет удалено
#
# Работает без sudo: bluetoothctl общается с bluetoothd через D-Bus
# от имени текущего пользователя.

set -u

DRY_RUN=0
KEEP=()

for arg in "$@"; do
    case "$arg" in
        -n|--dry-run) DRY_RUN=1 ;;
        -h|--help)
            sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) KEEP+=("${arg^^}") ;;   # MAC в верхний регистр, как выдаёт bluetoothctl
    esac
done

if ! command -v bluetoothctl >/dev/null 2>&1; then
    echo "blue-clean: bluetoothctl не найден (нужен пакет bluez)" >&2
    exit 1
fi

# Строки вида: "Device AA:BB:CC:DD:EE:FF Имя устройства"
mapfile -t MACS < <(bluetoothctl devices 2>/dev/null | awk '$1 == "Device" { print $2 }')

if [ "${#MACS[@]}" -eq 0 ]; then
    echo "blue-clean: устройств нет, удалять нечего"
    exit 0
fi

removed=0
failed=0
kept=0

for mac in "${MACS[@]}"; do
    name=$(bluetoothctl info "$mac" 2>/dev/null | awk -F': ' '/^[[:space:]]*Name:/ { print $2; exit }')

    for k in "${KEEP[@]:-}"; do
        if [ "$mac" = "$k" ]; then
            echo "оставлено:  $mac  ${name:-}"
            kept=$((kept + 1))
            continue 2
        fi
    done

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "удалю:      $mac  ${name:-}"
        continue
    fi

    if bluetoothctl remove "$mac" >/dev/null 2>&1; then
        echo "удалено:    $mac  ${name:-}"
        removed=$((removed + 1))
    else
        echo "не удалось: $mac  ${name:-}" >&2
        failed=$((failed + 1))
    fi
done

[ "$DRY_RUN" -eq 1 ] && exit 0
echo "Итого: удалено $removed, оставлено $kept, ошибок $failed"
[ "$failed" -eq 0 ]
