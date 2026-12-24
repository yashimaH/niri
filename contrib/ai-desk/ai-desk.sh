# ai-desk: AI 専用の niri を、人間のセッションから切り離してヘッドレスで動かす
#
#   ai-desk start [NAME]          フォアグラウンドで起動する (終わらせると中のアプリも終わる)
#   ai-desk exec  [NAME] -- CMD   デスクの中でコマンドを実行する (AI エージェントや MCP サーバもこれで起動する)
#   ai-desk env   [NAME]          デスクに繋ぐための環境変数を表示する
#
# 環境変数: AI_DESK_SIZE (既定 1920x1080)、AI_DESK_CONFIG (niri の設定ファイル)
#
# 構成: bwrap [ cage (headless) [ dbus-daemon, niri (cage の中のウィンドウ) [ アプリ ] ] ]
# niri 本体には手を入れない。詳しくは ai-background-operation-plan.md を参照

set -euo pipefail

die() { echo "ai-desk: $*" >&2; exit 1; }

cmd=${1:-}; shift || true
name=default
if [[ $# -gt 0 && $1 != -- ]]; then name=$1; shift; fi
[[ ${1:-} == -- ]] && shift
[[ $name =~ ^[a-z0-9-]{1,16}$ ]] || die "名前は a-z 0-9 - の 1 から 16 文字にする: $name"

: "${XDG_RUNTIME_DIR:?ai-desk: XDG_RUNTIME_DIR が無い}"
root=$XDG_RUNTIME_DIR/ai-desk/$name
run=$root/run      # AI 側の XDG_RUNTIME_DIR
outer=$root/cage   # cage のソケット置き場。niri が cage のソケットを自分のものと取り違えないように分ける

# 人間側の環境変数は既定で引き継がない。必要なものだけを通す
pass_env() {
    local v
    for v in HOME USER LOGNAME SHELL PATH LANG LC_ALL TERM TZ TZDIR LOCALE_ARCHIVE \
        XDG_DATA_DIRS XDG_CONFIG_DIRS XCURSOR_PATH FONTCONFIG_FILE XKB_CONFIG_ROOT \
        NIX_PATH NIX_PROFILES NIX_SSL_CERT_FILE SSL_CERT_FILE NIXOS_OZONE_WL \
        LIBGL_ALWAYS_SOFTWARE LIBGL_DRIVERS_PATH GBM_BACKENDS_PATH \
        __EGL_VENDOR_LIBRARY_DIRS __EGL_VENDOR_LIBRARY_FILENAMES LD_LIBRARY_PATH; do
        [[ -n ${!v:-} ]] && printf '%s\0' "$v=${!v}"
    done
    return 0
}

desk_env=(
    XDG_RUNTIME_DIR="$run"
    DBUS_SESSION_BUS_ADDRESS="unix:path=$run/bus"
    XDG_SESSION_TYPE=wayland
    XDG_CURRENT_DESKTOP=niri
)

# 人間側の /run/user/UID を空の tmpfs で隠し、デスクのディレクトリだけを見せる。
# これで中のプロセスは、人間の Wayland / niri IPC / D-Bus / systemd のソケットに手が届かない。
# X11 は抽象ソケットがネットワーク名前空間にあるので、これだけでは隠れない
sandbox=(
    bwrap --dev-bind / / --proc /proc --unshare-pid --die-with-parent
    --tmpfs "$XDG_RUNTIME_DIR" --bind "$root" "$root"
    --tmpfs /tmp/.X11-unix
)

live_socket() {
    # AI 側の niri の IPC ソケット。名前は niri.<Wayland ソケット名>.<PID>.sock
    local s
    for s in "$run"/niri.wayland-*.sock; do
        [[ -S $s ]] && { echo "$s"; return 0; }
    done
    return 1
}

connect_env() {
    local s d
    s=$(live_socket) || die "デスク $name は動いていない"
    d=${s##*/niri.}; d=${d%%.*}
    printf '%s\n' "${desk_env[@]}" "WAYLAND_DISPLAY=$d" "NIRI_SOCKET=$s"
}

case $cmd in
start)
    if live_socket >/dev/null && NIRI_SOCKET=$(live_socket) niri msg version >/dev/null 2>&1; then
        die "デスク $name はもう動いている"
    fi
    [[ -d $root ]] && rm -rf -- "${root:?}"
    install -d -m 700 "$XDG_RUNTIME_DIR/ai-desk" "$root" "$run" "$outer"

    size=${AI_DESK_SIZE:-1920x1080}
    [[ $size =~ ^[0-9]+x[0-9]+$ ]] || die "AI_DESK_SIZE は 1920x1080 の形で書く: $size"

    config=${AI_DESK_CONFIG:-}
    if [[ -z $config ]]; then
        config=$root/config.kdl
        cat > "$config" <<'KDL'
// 人間用の設定は読み込まない。spawn-at-startup やバインドを AI 側で動かさないため
hotkey-overlay { skip-at-startup; }
prefer-no-csd
animations { off; }
binds {}
KDL
    fi
    niri validate -c "$config" >/dev/null 2>&1 || die "niri の設定が正しくない: $config"

    mapfile -d '' -t passed < <(pass_env)

    # サービスの起動もこのバスの中で済むように、専用の設定で dbus-daemon を動かす
    cat > "$root/bus.conf" <<XML
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:path=$run/bus</listen>
  <auth>EXTERNAL</auth>
  <standard_session_servicedirs/>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
XML

    # cage の唯一のクライアント。D-Bus を先に上げ、出力の大きさを決めてから niri に置き換わる
    # shellcheck disable=SC2016
    inner='
        set -eu
        outer=$1 size=$2 config=$3; shift 3
        wlr-randr --output HEADLESS-1 --custom-mode "$size"
        outer_display=$outer/$WAYLAND_DISPLAY
        unset DISPLAY
        export "$@"
        dbus-daemon --config-file="${outer%/*}/bus.conf" --nofork --nopidfile &
        # 外側のコンポジタのフレーム待ちで niri が止まらないように、スワップ間隔を切る
        exec env WAYLAND_DISPLAY="$outer_display" vblank_mode=0 __GL_SYNC_TO_VBLANK=0 \
            niri -c "$config"
    '
    exec env -i "${passed[@]}" \
        XDG_RUNTIME_DIR="$outer" \
        WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER_ALLOW_SOFTWARE=1 \
        "${sandbox[@]}" \
        cage -d -- bash -c "$inner" ai-desk "$outer" "$size" "$config" "${desk_env[@]}"
    ;;
exec)
    [[ $# -gt 0 ]] || die "実行するコマンドが無い"
    vars=$(connect_env) || exit 1
    mapfile -t vars <<< "$vars"
    mapfile -d '' -t passed < <(pass_env)
    exec env -i "${passed[@]}" "${vars[@]}" "${sandbox[@]}" "$@"
    ;;
env)
    connect_env
    ;;
*)
    die "使い方: ai-desk start|exec|env [NAME] [-- CMD...]"
    ;;
esac
