# 別のマシンから ssh で接続し、niri のセッションを操作できるか確認する
{
  guest,
  helpers,
  pkgs,
  ...
}:

let
  # nixpkgs が VM テスト用に公開している鍵で、秘密ではない
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
in
{
  name = "niri-ssh";

  nodes.machine = {
    imports = [ guest ];

    environment.systemPackages = [ pkgs.foot ];

    services.openssh = {
      enable = true;
      settings.PasswordAuthentication = false;
      settings.KbdInteractiveAuthentication = false;
    };
    users.users.alice.openssh.authorizedKeys.keys = [ keys.snakeOilPublicKey ];
  };

  nodes.client = { config, nodes, ... }: {
    environment.systemPackages = [
      nodes.machine.programs.niri.package
      pkgs.sshpass
    ];
  };

  testScript = ''
    ${helpers}

    start_all()
    niri = Niri(machine)
    report = Report("ssh 経由の操作のテスト結果", machine.out_dir)
    check = report.check

    niri.wait_ready()
    machine.wait_for_unit("sshd.service")
    client.wait_for_unit("multi-user.target")
    client.succeed(
        "install -Dm600 ${keys.snakeOilPrivateKey} /root/.ssh/id_ecdsa",
        "ssh-keyscan machine > /root/.ssh/known_hosts",
    )


    def ssh(command):
        return client.succeed(f"ssh -n alice@machine {shlex.quote(command)}", timeout=60)


    with check("接続", "公開鍵でログインできる"):
        assert ssh("whoami").strip() == "alice"

    with check("接続", "パスワードではログインできない"):
        client.fail(
            "sshpass -p alice ssh -o PubkeyAuthentication=no alice@machine true"
        )

    with check("操作", "niri msg で状態を読める"):
        assert len(json.loads(ssh("in-session niri msg -j outputs"))) == 1

    with check("操作", "アプリを起動できる"):
        ssh("in-session niri msg action spawn -- foot")
        left = niri.wait_window(lambda w: w["app_id"] == "foot")["id"]

    with check("操作", "仮想キーボード (wtype) で文字を入力できる"):
        time.sleep(3)
        ssh("in-session wtype 'touch /tmp/typed-over-ssh' -k Return")
        machine.wait_for_file("/tmp/typed-over-ssh", timeout=30)

    with check("操作", "仮想ポインタ (wlrctl) でウィンドウをクリックできる"):
        ssh("in-session niri msg action spawn -- foot")
        niri.wait_windows(2)
        right = niri.focused()["id"]
        ssh("in-session niri msg action focus-column-left")
        assert niri.focused()["id"] == left
        # ポインタは画面の中央にあるので、右へ動かすと右の列に乗る
        ssh("in-session wlrctl pointer move 250 0")
        ssh("in-session wlrctl pointer click left")
        niri.wait("focused-window", lambda w: w["id"] == right, timeout=10)

    with check("操作", "スクリーンショットを撮って手元に転送できる"):
        ssh("in-session grim /tmp/over-ssh.png")
        client.succeed("scp alice@machine:/tmp/over-ssh.png /tmp/over-ssh.png")
        client.copy_from_machine("/tmp/over-ssh.png")
        assert_drawn(Path(client.out_dir) / "over-ssh.png")

    with check("操作", "IPC ソケットを転送し、手元の niri msg で操作できる"):
        remote = ssh("in-session printenv NIRI_SOCKET").strip()
        client.succeed(
            f"ssh -f -N -o ExitOnForwardFailure=yes -L /tmp/niri.sock:{remote} alice@machine"
        )
        windows = json.loads(
            client.succeed("NIRI_SOCKET=/tmp/niri.sock niri msg -j windows")
        )
        assert len(windows) == 2

    report.finish()
  '';
}
