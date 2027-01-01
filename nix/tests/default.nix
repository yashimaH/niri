# niri を VM の中で起動し、実際のキー入力や IPC で操作するテスト
#
# 実行方法と方式の説明は README.md を参照する
{ pkgs, niri }:

let
  inherit (pkgs) lib;

  # VM には GPU がなく、niri の TTY バックエンドは llvmpipe などのソフトウェア描画を拒否する。
  # このままでは画面が出ないので、テスト用のビルドでだけ拒否を外す。
  #
  # 拒否の理由は、別のレンダラの dmabuf を取り込むと落ちることと、DRM リースの除外が必要なこと
  # (src/backend/tty.rs のコメントを参照)。VM の GPU は 1 つなので、どちらにも当たらない。
  #
  # 対象の行が変わると --replace-fail でビルドが止まるので、パッチの当て忘れには気付ける。
  niri-vm = niri.overrideAttrs (old: {
    pname = old.pname + "-vm";

    postPatch = old.postPatch + ''
      substituteInPlace src/backend/tty.rs \
        --replace-fail '!egl_device.is_software(),' 'true,' \
        --replace-fail '.unwrap_or(node);' '.unwrap_or(self.primary_render_node);'
    '';

    # cargo test は CI の別の job が実行している
    doCheck = false;

    # コア数の少ない CI のランナーで、ビルド時間を短くする
    env = old.env // {
      CARGO_PROFILE_RELEASE_LTO = "off";
      CARGO_PROFILE_RELEASE_DEBUG = "false";
    };
  });

  guest = import ./guest.nix { niri = niri-vm; };
  helpers = import ./helpers.nix { inherit pkgs; };

  runTest =
    file:
    pkgs.testers.runNixOSTest {
      imports = [ file ];
      _module.args = { inherit guest helpers; };

      # ヘルパーの辞書や JSON に型を付けても得るものが少ない
      skipTypeCheck = true;
    };
in
lib.mapAttrs (_: runTest) {
  desktop = ./desktop.nix;
  ssh = ./ssh.nix;
  sandbox = ./sandbox.nix;
}
