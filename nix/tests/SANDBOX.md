# niri の VM をサンドボックスとして使う場合の調査結果

2027 年 1 月 1 日に、WSL2 上の QEMU で `sandbox.nix`、`ssh.nix`、`desktop.nix` を実行した結果である。

## 結論

- curl、Firefox、端末などの GUI アプリは VM の中で動き、外から ssh で操作できる
- VM の通信は、VM の中に何も入れずにホスト側ですべてのパケットを記録できる
- HTTPS の中身は、記録したパケットからは読めない。読むには、ホスト側のプロキシを通し、その CA を VM に信頼させる

テストはインターネットに接続せず、代わりの VM (gateway) を相手にしている。実在のサイトの閲覧は確認していない。

## 使える機能

| 機能 | 結果 |
| --- | --- |
| curl による HTTP と HTTPS の取得 | できる |
| Firefox の起動とページの表示 | できる (CPU で描画) |
| X11 アプリ | xwayland-satellite を入れると開ける |
| ssh からのアプリの起動と `niri msg` による操作 | できる |
| ssh からのキー入力 (wtype) とクリック (wlrctl) | できる |
| ssh でのスクリーンショットの取得 | できる (grim) |
| niri の IPC ソケットを転送し、ホスト側の `niri msg` で操作 | できる |
| 画面共有、音声、GPU を使う処理 | 確認していない |

ssh で入ったシェルには `NIRI_SOCKET` と `WAYLAND_DISPLAY` がない。`guest.nix` の `in-session` は、これらをセッションから引き継いでコマンドを実行する。

## ホスト側で記録できる通信

QEMU の `filter-dump` で、VM のネットワークデバイスを通るパケットを pcap ファイルに記録した。

| 通信 | 分かること | 分からないこと |
| --- | --- | --- |
| DNS | 問い合わせた名前 | - |
| HTTP | URL、User-Agent、本文 | - |
| HTTPS | 接続先の IP アドレスと名前 (SNI) | パス、本文 |
| プロキシと CA を使った HTTPS | 本文も含めて読める | - |
| 応答のない宛先への TCP | 宛先の IP アドレスとポート | - |
| UDP、ICMP | 宛先と内容 | - |

記録は VM の外で行うので、VM 内の root がファイアウォールの規則を消しても続いた。
ホスト側から VM のネットワークを切り、戻すこともできた。

Firefox は、開いたページ以外にも `firefox.settings.services.mozilla.com` や `incoming.telemetry.mozilla.org` などの名前を問い合わせた。通信を許可リストで制限する場合は、この通信を許可するか、Firefox のポリシーで止めるかを決める。

## 記録できないもの

- VM の中だけで終わる操作。ファイルの読み書きやプロセスの起動は通信に現れないので、必要なら VM の中で記録する。この記録は VM 内の root が改変できる
- 暗号化された DNS (DoH) の問い合わせ内容と、SNI を暗号化する ECH の接続先の名前。IP アドレスは記録できる (仕組みからの判断で、テストはしていない)
- プロキシの CA を信頼しないアプリの HTTPS の中身。テストでは、CA を渡さない curl の接続は失敗した

## 使うときの構成

1. VM のネットワークを、ホスト側のプロキシと DNS だけにつながる構成にする。プロキシを通さない通信は外に届かなくなる
2. `-object filter-dump,id=capture,netdev=<netdev の ID>,file=<保存先>` を QEMU に渡し、すべてのパケットを記録する
3. HTTPS の中身も必要なら mitmproxy を置き、その CA を VM に入れる
4. ホストのディレクトリを共有しない。共有したファイルは VM から読み書きでき、その操作は通信の記録に残らない
5. virgl などの GPU 仮想化を使わない。QEMU の[ドキュメント](https://www.qemu.org/docs/master/system/devices/virtio/virtio-gpu.html)は、3D アクセラレーションを信頼できるゲストに限るよう求めている

このテストは、VM からホストへの脱出を防げるかは確認していない。
