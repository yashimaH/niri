# niri を AI でバックグラウンド操作する: おすすめの進め方

調査日: 2026-12-24 (upstream `main` は `7ad955d7`、最新リリースは 26.04)

2026-11-22 時点の検討メモを今の upstream と突き合わせ、最初にやることを決めた結果である。
ファイルごとの修正箇所は `add_comment` ブランチの `file_structure.md` にあるので、ここでは繰り返さない。

---

## 1. 結論

**niri 本体はまだ改造せず、リリース版の niri をヘッドレスの cage の中で動かして AI 専用のデスクトップにする。**

そのための起動スクリプト `ai-desk` をこのブランチに入れた (`contrib/ai-desk/`)。

| | 検討メモ | 今回の提案 |
| --- | --- | --- |
| 1 番目 | PR #3800 かフォークをビルドしてヘッドレスの niri を立てる | 無改造の niri 26.04 を cage の中で動かす |
| 2 番目 | `org.gnome.Mutter.RemoteDesktop` + EIS を実装する | MCP サーバを `ai-desk` の中で動かし、実際の作業で使ってみる |
| 3 番目 | seat / フォーカスの修正 | 性能か画面の構成が足りなければ PR #3800 に乗り換える |
| 保留 | 同じデスクトップでの非フォーカス送信 | RemoteDesktop + EIS と seat / フォーカスの修正 |

「セッションを分ける」というメモの方針は正しかった。変えたのは、分け方と、EIS の位置づけである。

### 理由

1. **保守するものが無い。** niri の winit バックエンドは、もともと他のコンポジタの中のウィンドウとして動く。外側をヘッドレスの cage にすれば、画面の無い niri になる。どちらも nixpkgs のビルド済みパッケージで足りる。
2. **EIS を入れても、許可の境界にはならない。** 同じソケットで `zwlr_virtual_pointer_v1` と `zwp_virtual_keyboard_v1` が無許可のまま開いているので、同意ダイアログを通らない経路が残る。境界を作るのは、AI のプロセスから人間側のソケットを見えなくすることである。
3. **AI 専用のデスクトップの中では、portal が要らない。** AI はその niri の持ち主なので、wlr の仮想入力をそのまま使えばよい。EIS が要るのは、KDE Connect や RDP、または人間と同じセッションを操作させるときである。

---

## 2. `ai-desk` の構成

```text
人間の niri (TTY)                 ← 何も変わらない
bwrap                             ← 人間側の /run/user/UID を隠す
└─ cage (ヘッドレス、入力デバイス無し)
   └─ niri 26.04 (cage の中のウィンドウ、出力名は winit)
      ├─ 専用の dbus-daemon
      └─ アプリ、MCP サーバ、grim / wtype / wlrctl
```

ディスプレイを分けるだけでは足りない。次の 3 つも分けている。

- **D-Bus:** 単一インスタンスのアプリは、D-Bus で先に動いている自分を探す。バスを共有したまま `WAYLAND_DISPLAY` だけを変えて GNOME Text Editor を開いたら、窓は人間側に出た。バスを分けるとデスク側に出た。
- **ランタイムディレクトリ:** 人間側の Wayland、niri IPC、D-Bus、systemd のソケットは、デスクの中からは存在しないように見える。環境変数を書き換えても届かない。
- **環境変数:** 許可リストにあるものだけを引き継ぐ。

### 使い方

```sh
# 試す (niri のビルドは走らない)
nix run github:yashimaH/niri/ai-background-desk#ai-desk -- start

# 別の端末から
ai-desk exec -- niri msg action spawn -- foot
ai-desk exec -- wtype 'こんにちは'
ai-desk exec -- grim /tmp/desk.png
```

`start` はフォアグラウンドで動き、終わらせると中のアプリも全部終わる。
`exec` で起動したものは、呼び出し元が終わると一緒に終わる。アプリは `niri msg action spawn` で開くとデスクに残る。

手元で人間側に影響が無いことを確かめるには、niri の中の端末でリポジトリのルートから次を実行する。

```sh
nix shell .#ai-desk nixpkgs#foot nixpkgs#jq -c contrib/ai-desk/check.sh
```

### NixOS に入れる

`package.nix` を **システムと同じ nixpkgs** で評価する。

```nix
{ inputs, pkgs, ... }:
let
  ai-desk = pkgs.callPackage "${inputs.niri-ai}/contrib/ai-desk/package.nix" { };
in
{
  environment.systemPackages = [ ai-desk ];

  systemd.user.services.ai-desk = {
    description = "AI 専用の niri";
    path = [ "/run/current-system/sw" ]; # 中で開くアプリを探す場所
    serviceConfig.ExecStart = "${ai-desk}/bin/ai-desk start";
    # wantedBy は付けず、使うときに systemctl --user start ai-desk で起動する
  };
}
```

`nix run` で EGL の `DisplayNotSupported` が出たら、原因はほぼ glibc の食い違いである。このリポジトリの `flake.lock` の niri は glibc 2.42 で、それより新しい glibc でビルドされた Mesa を読み込めない。今回の環境でも 2.42 と 2.44 の組み合わせで再現し、揃えたら直った。上の書き方なら揃う。

### 守れないもの

- **ホームディレクトリとネットワークは見えたままである。** SSH 鍵もブラウザのプロファイルも読める。ウェブを自由に見せるなら、別ユーザか VM に移す。
- **AI 本体が外で動いていれば、壁の外にいる。** MCP サーバだけを `ai-desk exec` で動かしても、Claude Code のシェルは人間側のソケットに届く。閉じ込めるなら `ai-desk exec -- claude` のように本体ごと入れる。
- **X11 の抽象ソケットは隠れない。** ネットワーク名前空間を共有しているためである。
- **人間のブラウザと同じプロファイルは使わない。** Chromium 系は動いているほうに窓を渡すので、AI 用に `--user-data-dir` を分ける。

---

## 3. 選択肢の比較

| 方法 | 状態 (2026-12-24) | 判断 |
| --- | --- | --- |
| **niri 26.04 を cage の中で動かす** | リリース版だけで動く。出力は 1 つ | **最初にこれ** |
| PR #3800 のヘッドレス | 12/19 に更新された。cage が要らず、複数の出力と実行中の追加や削除ができる | 次の候補。今の `main` に取り込んで動作も確認した |
| c0de-coffee/niri-remote | 最終更新は 11/12。26.04 の後の `main` から分かれている | 使わない。README が、同じユーザのローカルとリモートの同時ログインはできないと書いている |
| sway などをヘッドレスで動かす | 枯れている | niri である必要が無ければ有力。niri の IPC と設定を使えるほうを優先した |
| wayvnc + wl-uinput-proxy | 中身は未調査。メモのとおり uinput を使うなら、デバイスはカーネル全体に見える | 使わない。人間側の libinput も拾いうるので、分離と逆になる |
| RemoteDesktop + EIS (PR #1966) | 未マージ。今の `main` と 4 ファイルで衝突する | 保留。必要になる条件は 5 章に書いた |

---

## 4. 検討メモから変わったこと

| 項目 | メモの記述 | 今の状態 |
| --- | --- | --- |
| PR #3800 | `master` でビルドが通らない、オフの仮想出力を消すとクラッシュする | 12/19 に rebase された。衝突は `use` 文の 2 か所だけで、取り込み後のビルドは通り、オフにしてから消しても落ちない。`prlist.md` の判定も古くなった |
| 仮想出力の更新 | screencopy の接続中しか更新されない (#3101 の実装) | #3800 は固定リフレッシュのタイマーで進む |
| PR #1966 | EIS は独自実装、`DP-2` の決め打ち | 10/10 に Smithay の libei バックエンドへ移行した。EI region は出力の一覧から作る。`DP-2` は `mutter_screen_cast.rs` に残り、クリップボードは未実装 |
| PR #4228 | 並行する別実装 | マージされずに閉じた |
| Smithay PR #2051 | 状態の記述なし | マージ済みで、niri が使うリビジョンに入っている |
| #403 仮想キーボードとバインド | バインドが発火しないことがある | 26.04 では発火せず、今の `main` では発火した。次のリリースから、AI の入力で niri のバインドが動くと考えておく。`ai-desk` の既定の設定ではバインドを空にしてある |
| サンドボックス用のソケット | 記述なし | 12/19 に `wayland-N-restricted` が入った (次のリリース)。画面の取得や仮想入力を使えないソケットで、AI が開くアプリをさらに絞るときに使える |

### PR #3800 に乗り換えるときの注意

1. **`--session` を付けない。** PR の文書には `NIRI_BACKEND=headless niri --session` の例があるが、`--session` は systemd と D-Bus の `WAYLAND_DISPLAY` を上書きし、D-Bus の名前も取りにいく。人間側の niri と並べると、その後に systemd や D-Bus 経由で起動するアプリが AI 側に出ることになる。
2. **`XDG_SEAT` に実在しない seat 名を入れる。** ヘッドレスでも libinput で `seat0` のデバイスを開こうとする。ユーザが `input` グループにいると、人間の打鍵が AI 側にも流れる。
3. D-Bus とランタイムディレクトリの分離は、cage のときと同じように要る。

---

## 5. 進め方

### 手順 1: 手元で動かす

`check.sh` を実機で通す。GPU のある環境では未確認なので、最初に見るのはここである。

### 手順 2: MCP サーバをつなぐ

検討メモの後に、niri を AI で操作する MCP サーバがいくつか出ている。自作の前に試す価値がある。

| 名前 | 特徴 | 注意 |
| --- | --- | --- |
| [wayland-mcp](https://github.com/alex-oleshkevich/wayland-mcp) 0.6.0 | スクリーンショット、入力、OCR、アクセシビリティ。コンポジタを選ばない | ソースからのビルドまで確認した。デスクへの接続は未確認 |
| [niri-computer-use](https://github.com/ayagmar/niri-computer-use) 0.2.3 | niri 専用。停止キー、画面ロック中の停止、監査ログがある。cage + niri の「desk」機能も試験的に持つ | desk は `at-spi2-core` を `/usr/lib` などでしか探さないので、NixOS ではそのまま動かない。パスを 1 行直せばビルドは通るが、起動は未確認 |

niri-computer-use の desk は `ai-desk` と同じ構成で、停止キーの分だけ進んでいる。NixOS で動くようになれば、`ai-desk` を捨ててそちらに寄せてよい。

### 手順 3: 足りなくなったら PR #3800 に移る

次のどれかが実際に困ったときに移る。

- cage を挟むぶんの描画の遅れや GPU の負荷が気になる
- 出力を 2 つ以上使いたい、または実行中に解像度を変えたい

### 保留: RemoteDesktop + EIS、seat とフォーカス

KDE Connect や RDP を使いたいとき、または人間のセッションそのものを AI に触らせたいときに再開する。
その場合も #1966 を土台にし、`DP-2` の決め打ちを先に外す。あわせて、仮想入力のプロトコルを信頼するクライアントだけに絞らないと、許可制にはならない。

### upstream に出すとき

niri の `CONTRIBUTING.md` は、LLM で書いたコード、テスト、Issue やレビューの文章を認めていない。
このブランチの内容は AI が書いたので、upstream には出せない。#3800 や #1966 に貢献するなら、手元で試した結果を自分の言葉で書くのが確実である。

---

## 6. 確認したこと、していないこと

GPU の無い Linux コンテナで、Nix のパッケージとソフトウェア描画を使って確認した。

**実際に動かした**

- `ai-desk` を root でないユーザで起動し、`check.sh` の 5 項目がすべて通った。デスクの中で日本語を含む文字を打ち、画面を撮る間、人間役の niri に届いたイベントは 0 件だった
- D-Bus を共有したままだと GNOME Text Editor の窓が人間側に出ること、`ai-desk` だとデスク側に出ること
- 画面を取得するクライアントがいなくてもフレームが進むこと (4 秒で 174 回)
- PR #3800 (`fe131547`) を `main` (`7ad955d7`) に取り込んだビルドで、ヘッドレス起動、文字入力、画面の取得、仮想出力の作成から削除まで
- 同じビルドの単体テスト。`niri` の 310 件と、`niri-config` と `niri-ipc` のテストがすべて成功した。このうち 3 件は、コンテナに EGL ドライバの場所を教えるまで失敗していた
- 仮想キーボードの F5 で niri のバインドが発火するか。26.04 では発火せず、上のビルドでは発火した
- NixOS の設定例が評価でき、ユニットファイルが作られること
- 上の 2 つの MCP サーバが Nix の環境でビルドできること (niri-computer-use はパスを 1 行直した版)

**読んだだけ**

- PR #1966、PR #3984、niri-remote、niri-computer-use のソース
- GitHub の Issue と Discussion の議論。一部は 9 月から 11 月の保存版しか読めず、`#3159` と `#3971` は開けなかった
- PR #3800 が libinput で `seat0` を開くこと、`--session` が環境変数を上書きすること (どちらもソースで確認)

**確認していない**

- NixOS の実機、GPU での描画、systemd のユーザサービスとしての起動
- MCP サーバからの操作。`ai-desk` の中で動かしたことはまだ無い
- ブラウザや Electron のアプリ、日本語入力 (IME)、Xwayland
- wayvnc でデスクを見ること。接続まではできたが画像が届かなかった。cage に直接つないでも同じだったので、テストのやり方の問題かもしれない
