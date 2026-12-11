#!/usr/bin/env bash
# bootstrap.sh — восстановление рабочего окружения на машине 42 Barcelona.
#
# Идемпотентен: можно запускать сколько угодно раз, уже сделанные шаги
# пропускаются. Всё тяжёлое кладётся в ~/goinfre (home маленький, ~4.7 GB).
#
# Запуск:   bash bootstrap.sh
# Флаги:    --no-android   пропустить Android SDK (быстро, если нужен только git/ssh/env)

set -euo pipefail

# ─── Настройки — поправь под себя ────────────────────────────────────────────
GIT_NAME="Valera Campus 42"                       # как подписывать коммиты
GIT_EMAIL="15800677+Knowledge82@users.noreply.github.com"  # noreply GitHub: коммиты привязаны к аккаунту, реальный email скрыт
GOINFRE="$HOME/goinfre"
ANDROID_API="35"                        # platform / build-tools
BUILD_TOOLS="35.0.0"
# Номер сборки cmdline-tools меняется; актуальный — на
# https://developer.android.com/studio#command-line-tools-only
CMDLINE_TOOLS_ZIP="commandlinetools-linux-13114758_latest.zip"
# ─────────────────────────────────────────────────────────────────────────────

WITH_ANDROID=1
[ "${1:-}" = "--no-android" ] && WITH_ANDROID=0

FLUTTER_DIR="$GOINFRE/flutter"
ANDROID_SDK="$GOINFRE/androidSDK"
PUB_CACHE_DIR="$GOINFRE/dart-cache"
GRADLE_DIR="$GOINFRE/gradle-home"
# Java: сперва JBR из Android Studio (уже лежит в goinfre), иначе свой JDK 17
if [ -x "$GOINFRE/android-studio/jbr/bin/java" ]; then
    JDK_DIR="$GOINFRE/android-studio/jbr"
else
    JDK_DIR="$GOINFRE/jdk17"
fi
BIN_DIR="$HOME/.local/bin"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

step() { printf '\n\033[1;35m==> %s\033[0m\n' "$*"; }
ok()   { printf '    \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '    \033[33m!\033[0m %s\n' "$*"; }

mkdir -p "$GOINFRE" "$BIN_DIR"

# ─── 1. Shell rc: блок переменных окружения между маркерами ──────────────────
step "Переменные окружения"
case "$(basename "${SHELL:-bash}")" in
    zsh) RC="$HOME/.zshrc" ;;
    *)   RC="$HOME/.bashrc" ;;
esac
touch "$RC"

BEGIN="# >>> bootstrap-42 >>>"
END="# <<< bootstrap-42 <<<"
# Удаляем старый блок (если был) и пишем свежий — так правки в скрипте
# всегда доезжают до rc-файла, без дублей.
sed -i "/^$BEGIN\$/,/^$END\$/d" "$RC"
cat >> "$RC" <<EOF
$BEGIN
export GOINFRE="\$HOME/goinfre"
export ANDROID_HOME="\$GOINFRE/androidSDK"
export ANDROID_SDK_ROOT="\$ANDROID_HOME"
if [ -x "\$GOINFRE/android-studio/jbr/bin/java" ]; then export JAVA_HOME="\$GOINFRE/android-studio/jbr"
elif [ -d "\$GOINFRE/jdk17" ]; then export JAVA_HOME="\$GOINFRE/jdk17"; fi
# Кэши — в goinfre, иначе home забивается за пару flutter build
export PUB_CACHE="\$GOINFRE/dart-cache"
export GRADLE_USER_HOME="\$GOINFRE/gradle-home"
# scrcpy: использовать adb из SDK, а не свой встроенный (иначе два adb-сервера
# разных версий убивают друг друга), и явный путь к серверной части
export ADB="\$ANDROID_HOME/platform-tools/adb"
export SCRCPY_SERVER_PATH="\$GOINFRE/scrcpy/scrcpy-server"
# Алиасы
alias scr='scrcpy --max-size 1024 --stay-awake'
export PATH="\$HOME/.local/bin:\$GOINFRE/flutter/bin:\$GOINFRE/android-studio/bin:\$PUB_CACHE/bin:\$ANDROID_HOME/cmdline-tools/latest/bin:\$ANDROID_HOME/platform-tools:\${JAVA_HOME:+\$JAVA_HOME/bin:}\$PATH"
$END
EOF
ok "блок записан в $RC"

# Подхватываем те же переменные в текущий процесс скрипта
export ANDROID_HOME="$ANDROID_SDK" ANDROID_SDK_ROOT="$ANDROID_SDK"
export PUB_CACHE="$PUB_CACHE_DIR" GRADLE_USER_HOME="$GRADLE_DIR"
export PATH="$BIN_DIR:$FLUTTER_DIR/bin:$ANDROID_SDK/cmdline-tools/latest/bin:$ANDROID_SDK/platform-tools:$PATH"

# ─── 2. Git ──────────────────────────────────────────────────────────────────
step "Git"
git config --global user.name  "$GIT_NAME"
git config --global user.email "$GIT_EMAIL"
git config --global init.defaultBranch main
git config --global pull.rebase false
git config --global core.editor vim
ok "user: $GIT_NAME <$GIT_EMAIL>"
[[ "$GIT_EMAIL" == TODO* ]] && warn "поправь GIT_EMAIL в начале скрипта!"

# ─── 3. SSH-ключ ─────────────────────────────────────────────────────────────
step "SSH-ключ"
if [ ! -f "$HOME/.ssh/id_ed25519" ]; then
    mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
    ssh-keygen -t ed25519 -C "$GIT_EMAIL" -f "$HOME/.ssh/id_ed25519" -N ""
    ok "новый ключ создан"
    warn "добавь его в GitHub (Settings → SSH keys) и в профиль intra (для vogsphere):"
    cat "$HOME/.ssh/id_ed25519.pub"
else
    ok "ключ уже есть"
fi

# ─── 4. blue-clean ───────────────────────────────────────────────────────────
step "blue-clean"
if [ -f "$SCRIPT_DIR/blue-clean.sh" ]; then
    install -m 755 "$SCRIPT_DIR/blue-clean.sh" "$BIN_DIR/blue-clean"
    ok "установлен в $BIN_DIR/blue-clean"
else
    warn "blue-clean.sh не лежит рядом с bootstrap.sh — пропускаю"
fi

# ─── 4b. Симлинки home → goinfre (Android Studio, adb, Docker) ───────────────
step "Симлинки на goinfre"

# link SRC DST — делает DST симлинком на SRC.
# Если на месте DST уже настоящая папка (например, Studio успела стартовать
# с чистыми настройками), она не удаляется, а переименовывается в *.bak-ДАТА.
link() {
    local src="$1" dst="$2"
    if [ ! -e "$src" ]; then
        warn "нет $src — пропускаю"
        return
    fi
    if [ -L "$dst" ]; then
        ln -sfn "$src" "$dst"
    elif [ -e "$dst" ]; then
        local bak="$dst.bak-$(date +%Y%m%d-%H%M%S)"
        mv "$dst" "$bak"
        warn "$dst был настоящей папкой → отложен в $bak"
        ln -s "$src" "$dst"
    else
        mkdir -p "$(dirname "$dst")"
        ln -s "$src" "$dst"
    fi
    ok "$dst → $src"
}

AS_CFG="$GOINFRE/android-studio-config"
# Внутри cache/config/share может лежать либо папка Google/, либо сразу
# AndroidStudio20xx.y — поддерживаем оба варианта.
for kind in cache config share; do
    case "$kind" in
        cache)  base="$HOME/.cache" ;;
        config) base="$HOME/.config" ;;
        share)  base="$HOME/.local/share" ;;
    esac
    if [ -d "$AS_CFG/$kind/Google" ]; then
        link "$AS_CFG/$kind/Google" "$base/Google"
    else
        link "$AS_CFG/$kind" "$base/Google"
    fi
done
link "$AS_CFG/dotandroid" "$HOME/.android"      # adb-ключи, AVD, debug.keystore
link "$GOINFRE/docker"    "$HOME/.docker"       # клиентский конфиг Docker

# ─── 4c. scrcpy (зеркалирование экрана телефона, без sudo) ───────────────────
step "scrcpy"
SCRCPY_DIR="$GOINFRE/scrcpy"
if [ -x "$SCRCPY_DIR/scrcpy" ]; then
    ok "уже стоит: $("$SCRCPY_DIR/scrcpy" --version 2>/dev/null | head -1)"
else
    # Узнаём последнюю версию по редиректу /releases/latest → /tag/vX.Y.Z
    # (без GitHub API: у него лимит запросов, в кампусе с одного IP сидят все).
    SCRCPY_VER=$(curl -fsSLo /dev/null -w '%{url_effective}' \
        https://github.com/Genymobile/scrcpy/releases/latest | sed 's|.*/tag/||' || true)
    case "$SCRCPY_VER" in v[0-9]*) ;; *) SCRCPY_VER="v5.0.1" ;; esac   # запасной вариант
    TGZ="scrcpy-linux-x86_64-$SCRCPY_VER.tar.gz"
    curl -fL -o "/tmp/$TGZ" \
        "https://github.com/Genymobile/scrcpy/releases/download/$SCRCPY_VER/$TGZ"
    rm -rf "$SCRCPY_DIR" && mkdir -p "$SCRCPY_DIR"
    tar -xzf "/tmp/$TGZ" -C "$SCRCPY_DIR" --strip-components=1
    rm -f "/tmp/$TGZ"
    ok "scrcpy $SCRCPY_VER установлен в $SCRCPY_DIR"
fi
ln -sfn "$SCRCPY_DIR/scrcpy" "$BIN_DIR/scrcpy"
ok "$BIN_DIR/scrcpy → $SCRCPY_DIR/scrcpy"

[ "$WITH_ANDROID" -eq 0 ] && { step "Готово (без Android). Выполни: exec \$SHELL"; exit 0; }

# ─── 5. Java 17 (нужна sdkmanager и Gradle) ──────────────────────────────────
step "Java"
if java -version 2>&1 | grep -qE 'version "(1[7-9]|2[0-9])'; then
    ok "системная java подходит"
elif [ -x "$JDK_DIR/bin/java" ]; then
    ok "java из goinfre: $JDK_DIR"; export JAVA_HOME="$JDK_DIR" PATH="$JDK_DIR/bin:$PATH"
else
    warn "качаю Temurin JDK 17 в goinfre"
    curl -fL -o /tmp/jdk17.tar.gz \
      "https://api.adoptium.net/v3/binary/latest/17/ga/linux/x64/jdk/hotspot/normal/eclipse"
    mkdir -p "$JDK_DIR"
    tar -xzf /tmp/jdk17.tar.gz -C "$JDK_DIR" --strip-components=1
    rm -f /tmp/jdk17.tar.gz
    export JAVA_HOME="$JDK_DIR" PATH="$JDK_DIR/bin:$PATH"
    ok "JDK 17 установлен"
fi

# ─── 6. Flutter ──────────────────────────────────────────────────────────────
step "Flutter"
if [ ! -x "$FLUTTER_DIR/bin/flutter" ]; then
    git clone --depth 1 -b stable https://github.com/flutter/flutter.git "$FLUTTER_DIR"
    ok "склонирован stable"
else
    ok "уже стоит ($(cd "$FLUTTER_DIR" && git rev-parse --abbrev-ref HEAD))"
fi
flutter config --no-analytics >/dev/null
flutter config --no-enable-web --no-enable-linux-desktop >/dev/null   # только Android

# ─── 7. Android SDK (без Android Studio) ─────────────────────────────────────
step "Android SDK"
if [ ! -x "$ANDROID_SDK/cmdline-tools/latest/bin/sdkmanager" ]; then
    curl -fL -o /tmp/cmdtools.zip "https://dl.google.com/android/repository/$CMDLINE_TOOLS_ZIP"
    rm -rf /tmp/cmdline-tools
    unzip -q /tmp/cmdtools.zip -d /tmp
    mkdir -p "$ANDROID_SDK/cmdline-tools"
    mv /tmp/cmdline-tools "$ANDROID_SDK/cmdline-tools/latest"
    rm -f /tmp/cmdtools.zip
    ok "cmdline-tools установлены"
fi
yes | sdkmanager --licenses >/dev/null || true
sdkmanager "platform-tools" "platforms;android-$ANDROID_API" "build-tools;$BUILD_TOOLS"
flutter config --android-sdk "$ANDROID_SDK" >/dev/null
yes | flutter doctor --android-licenses >/dev/null 2>&1 || true
ok "SDK готов"

# ─── 8. Проверка ─────────────────────────────────────────────────────────────
step "flutter doctor"
flutter doctor || true

step "Готово. Выполни: exec \$SHELL   (чтобы подхватить новый PATH)"
df -h "$HOME" | tail -1 | awk '{print "    home: занято " $3 " из " $2}'
