# niri のセッションに自動でログインする VM の共通設定
{ niri }:
{ pkgs, ... }:

let
  # ssh や su で入ったシェルには NIRI_SOCKET などがないので、動作中のセッションから引き継ぐ
  in-session = pkgs.writeShellScriptBin "in-session" ''
    export XDG_RUNTIME_DIR="/run/user/$(id -u)"
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
    while IFS= read -r line; do
      export "$line"
    done < <(systemctl --user show-environment | grep -E '^(NIRI_SOCKET|WAYLAND_DISPLAY|DISPLAY)=')
    exec "$@"
  '';
in
{
  programs.niri = {
    enable = true;
    package = niri;
  };
  hardware.graphics.enable = true;

  environment.systemPackages = [
    in-session
  ]
  ++ (with pkgs; [
    # 既定の設定が起動するアプリ
    alacritty
    fuzzel
    swaylock
    waybar

    # 外からの操作と確認に使うツール
    grim
    wl-clipboard
    wlrctl
    wtype

    xterm
    xwayland-satellite
  ]);

  users.users.alice = {
    isNormalUser = true;
    uid = 1000;
    # swaylock の解除に使う
    password = "alice";
  };

  services.greetd = {
    enable = true;
    settings.default_session = {
      command = "${niri}/bin/niri-session";
      user = "alice";
    };
  };

  virtualisation = {
    cores = 4;
    memorySize = 2048;
    # 既定の VGA デバイスには DRM のレンダーノードがない
    qemu.options = [
      "-vga none"
      "-device virtio-gpu-pci"
    ];
  };
}
