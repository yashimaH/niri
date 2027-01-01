# VM テスト

niri を NixOS の VM で起動し、実際のキー入力、IPC、ssh で操作して動作を確認するテストである。

## 実行方法

KVM を使える x86_64 Linux と Nix が必要である。WSL2 でも動く。

```sh
nix build -L .#vmTests.desktop .#vmTests.ssh .#vmTests.sandbox
```

`result*/` に、項目ごとの合否を書いた `report.md` とスクリーンショットが出力される。
失敗したときは `result` が作られないので、ログの末尾に出る同じ表を見る。

VM の画面を見ながら手で操作するときは、対話モードを使う。

```sh
nix build .#vmTests.desktop.driverInteractive
./result/bin/nixos-test-driver
```

起動した Python のプロンプトで `start_all()` や `machine.send_key("meta_l-t")` を実行する。

## テストの内容

| ファイル | 内容 |
| --- | --- |
| `desktop.nix` | 既定の設定とキー割り当てで、niri の標準機能を確認する |
| `ssh.nix` | 別の VM から ssh で接続し、niri を操作する |
| `sandbox.nix` | curl とブラウザの動作と、ホスト側で記録できる通信を確認する |

サンドボックスとして使う場合の調査結果は [SANDBOX.md](SANDBOX.md) にまとめた。

## テスト用のパッチ

VM には GPU がなく、niri の TTY バックエンドはソフトウェア描画を拒否する。
`default.nix` は、テスト用のビルドでだけ `src/backend/tty.rs` の 2 行を書き換えて、この拒否を外す。
対象の行を変更すると `--replace-fail` でビルドが止まるので、`default.nix` も合わせて直す。

## 確認していないこと

- GPU を使う描画と、複数のディスプレイ
- 画面共有の映像の配信 (D-Bus への登録だけを確認している)
- タッチパッド、タッチスクリーン、タブレットの操作
- aarch64
