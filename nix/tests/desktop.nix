# niri の標準機能を、既定の設定と既定のキー割り当てで確認する
{
  guest,
  helpers,
  pkgs,
  ...
}:

{
  name = "niri-desktop";

  nodes.machine = guest;

  testScript = ''
    ${helpers}

    CONFIG = "/home/alice/.config/niri/config.kdl"

    start_all()
    niri = Niri(machine)
    report = Report("niri 標準機能のテスト結果", machine.out_dir)
    check = report.check

    niri.wait_ready()


    def key(combo):
        machine.send_key(combo)
        # アニメーション中の状態を読まないように少し待つ
        time.sleep(1)


    def column(window_id):
        for window in niri.get("windows"):
            if window["id"] == window_id:
                return window["layout"]["pos_in_scrolling_layout"]
        raise Exception(f"ウィンドウ {window_id} がない")


    def tile_width():
        return niri.focused()["layout"]["tile_size"][0]


    def focused_workspace():
        return next(w for w in niri.get("workspaces") if w["is_focused"])


    def layer_open(namespace):
        return lambda layers: any(layer["namespace"] == namespace for layer in layers)


    with check("起動", "セッションが起動し、仮想ディスプレイを認識する") as note:
        outputs = niri.get("outputs")
        assert len(outputs) == 1, outputs
        note(", ".join(outputs))
        note(niri.run("niri msg version").strip().replace("\n", ", "))

    with check("起動", "初回起動で既定の設定ファイルが作られる"):
        machine.succeed(f"test -s {CONFIG}")
        niri.run("niri validate")

    with check("起動", "spawn-at-startup で waybar が起動する"):
        niri.wait("layers", layer_open("waybar"))

    with check("キー入力", "Mod+T で端末が開く"):
        key("meta_l-t")
        niri.wait_window(lambda w: w["app_id"] == "Alacritty")

    with check("キー入力", "端末に文字を入力できる"):
        time.sleep(3)
        machine.send_chars("touch /tmp/typed\n")
        machine.wait_for_file("/tmp/typed", timeout=30)

    with check("描画", "QEMU の画面に描画される") as note:
        machine.screenshot("desktop")
        note(f"{assert_drawn(Path(machine.out_dir) / 'desktop.png')} 色")

    with check("ウィンドウ", "2 つ目のウィンドウが右の列に並ぶ"):
        first = niri.focused()["id"]
        key("meta_l-t")
        niri.wait_windows(2)
        second = niri.focused()["id"]
        assert second != first
        assert column(first) == [1, 1] and column(second) == [2, 1]

    with check("ウィンドウ", "Mod+H と Mod+L でフォーカスが移る"):
        key("meta_l-h")
        assert niri.focused()["id"] == first
        key("meta_l-l")
        assert niri.focused()["id"] == second

    with check("ウィンドウ", "Mod+Ctrl+H と Mod+Ctrl+L で列が移動する"):
        key("meta_l-ctrl-h")
        assert column(second) == [1, 1]
        key("meta_l-ctrl-l")
        assert column(second) == [2, 1]

    with check("ウィンドウ", "Mod+[ で列に取り込み、Mod+] で列から出す"):
        key("meta_l-bracket_left")
        assert column(second) == [1, 2], column(second)
        key("meta_l-bracket_right")
        assert column(second) == [2, 1], column(second)

    with check("ウィンドウ", "Mod+R で列の幅が切り替わり、Mod+F で最大化する") as note:
        before = tile_width()
        key("meta_l-r")
        preset = tile_width()
        assert preset != before
        key("meta_l-f")
        maximized = tile_width()
        assert maximized > preset
        key("meta_l-f")
        note(f"{before} → {preset} → {maximized}")

    with check("ウィンドウ", "Mod+Shift+F で全画面になり、元に戻る"):
        logical = next(iter(niri.get("outputs").values()))["logical"]
        size = [logical["width"], logical["height"]]
        key("meta_l-shift-f")
        niri.wait("focused-window", lambda w: w["layout"]["window_size"] == size)
        key("meta_l-shift-f")
        niri.wait("focused-window", lambda w: w["layout"]["window_size"] != size)

    with check("ウィンドウ", "Mod+V でフローティングになり、元に戻る"):
        key("meta_l-v")
        assert niri.focused()["is_floating"]
        key("meta_l-v")
        assert not niri.focused()["is_floating"]

    with check("ワークスペース", "Mod+Ctrl+U で列を下へ送り、Mod+I で戻る"):
        origin = focused_workspace()
        key("meta_l-ctrl-u")
        moved = focused_workspace()
        assert moved["idx"] == origin["idx"] + 1
        assert niri.focused()["workspace_id"] == moved["id"]
        key("meta_l-i")
        assert focused_workspace()["id"] == origin["id"]
        key("meta_l-u")
        key("meta_l-ctrl-i")
        assert niri.focused()["workspace_id"] == origin["id"]

    with check("ワークスペース", "名前を付けられる"):
        niri.action("set-workspace-name work")
        assert focused_workspace()["name"] == "work"
        niri.action("unset-workspace-name")
        assert focused_workspace()["name"] is None

    with check("Overview", "Mod を単独で押すと開閉する"):
        key("meta_l")
        niri.wait("overview-state", lambda o: o["is_open"])
        machine.screenshot("overview")
        key("meta_l")
        niri.wait("overview-state", lambda o: not o["is_open"])

    with check("レイヤーシェル", "Mod+D でランチャーが開き、Esc で閉じる"):
        key("meta_l-d")
        niri.wait("layers", layer_open("launcher"))
        key("esc")
        niri.wait("layers", lambda layers: not layer_open("launcher")(layers))

    with check("クリップボード", "wl-copy の内容を wl-paste で読める"):
        niri.run("sh -c 'echo clipboard-test | wl-copy >/dev/null 2>&1'")
        assert niri.run("wl-paste").strip() == "clipboard-test"

    with check("スクリーンショット", "niri の screenshot-screen で撮れる"):
        niri.action("screenshot-screen --path /tmp/niri-screen.png")
        machine.wait_until_succeeds("test -s /tmp/niri-screen.png", timeout=30)
        time.sleep(1)
        machine.copy_from_machine("/tmp/niri-screen.png")
        assert_drawn(Path(machine.out_dir) / "niri-screen.png")

    with check("スクリーンショット", "niri の screenshot-window で撮れる"):
        niri.action("screenshot-window --path /tmp/niri-window.png")
        machine.wait_until_succeeds("test -s /tmp/niri-window.png", timeout=30)

    with check("スクリーンショット", "wlr-screencopy を使う grim で撮れる"):
        niri.run("grim /tmp/grim.png")
        machine.copy_from_machine("/tmp/grim.png")
        assert_drawn(Path(machine.out_dir) / "grim.png")

    with check("画面共有", "GNOME 互換の ScreenCast が D-Bus に登録される") as note:
        names = niri.run("busctl --user list --no-legend")
        assert "org.gnome.Mutter.ScreenCast" in names
        note("映像の配信は確認していない")

    with check("IPC", "イベントストリームを受け取れる"):
        events = niri.run("sh -c 'timeout 3 niri msg -j event-stream || true'")
        assert "WorkspacesChanged" in events and "WindowsChanged" in events

    with check("出力設定", "倍率を変えると論理サイズが変わる"):
        name, output = next(iter(niri.get("outputs").items()))
        width = output["logical"]["width"]
        niri.run(f"niri msg output {name} scale 2")
        niri.wait("outputs", lambda o: o[name]["logical"]["width"] == width // 2)
        niri.run(f"niri msg output {name} scale 1")
        niri.wait("outputs", lambda o: o[name]["logical"]["width"] == width)

    with check("設定", "設定ファイルの変更が再起動なしで反映される"):
        machine.succeed(f"cp {CONFIG} /tmp/config.orig")
        machine.succeed(
            f"sed -i 's|^binds {{|binds {{\\n    Mod+F12 {{ spawn \"touch\" \"/tmp/reloaded\"; }}|' {CONFIG}"
        )
        time.sleep(3)
        key("meta_l-f12")
        machine.wait_for_file("/tmp/reloaded", timeout=10)

    with check("設定", "壊れた設定を読んでも直前の設定で動き続ける"):
        machine.succeed(f"rm -f /tmp/reloaded; echo 'broken {{' >> {CONFIG}")
        time.sleep(3)
        machine.fail(niri.cmd("niri validate"))
        key("meta_l-f12")
        machine.wait_for_file("/tmp/reloaded", timeout=10)
        machine.succeed(f"cat /tmp/config.orig > {CONFIG}")
        time.sleep(3)

    with check("Xwayland", "xwayland-satellite 経由で X11 アプリが開く"):
        niri.action("spawn -- xterm")
        niri.wait_window(lambda w: w["app_id"] == "XTerm")
        key("meta_l-q")
        niri.wait("windows", lambda ws: all(w["app_id"] != "XTerm" for w in ws))

    with check("画面ロック", "ロック中はキー割り当てが効かず、パスワードで解除できる"):
        count = len(niri.get("windows"))
        key("meta_l-alt-l")
        # nixpkgs のラッパーを通るとプロセス名が変わるので、完全一致では探さない
        machine.wait_until_succeeds("pgrep -u alice swaylock", timeout=30)
        time.sleep(3)
        machine.screenshot("locked")
        key("meta_l-t")
        time.sleep(3)
        assert len(niri.get("windows")) == count
        # 直前のキー入力で入った文字を消してから入力する
        key("esc")
        machine.send_chars("alice\n")
        machine.wait_until_fails("pgrep -u alice swaylock", timeout=30)

    with check("ウィンドウ", "Mod+Q で閉じる"):
        count = len(niri.get("windows"))
        key("meta_l-q")
        niri.wait_windows(count - 1)

    with check("終了", "Mod+Shift+E と Enter で終了する"):
        pid = machine.succeed("pgrep -u alice -x niri").strip()
        key("meta_l-shift-e")
        key("ret")
        machine.wait_until_fails(f"test -d /proc/{pid}", timeout=30)
        machine.fail("coredumpctl list niri")

    report.finish()
  '';
}
