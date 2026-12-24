#!/usr/bin/env bash
# デスクの中のアプリを操作できることと、その間に人間側の niri が何も気づかないことを確かめる
# 人間の niri セッションの中の端末から実行する。foot と jq が要る
#
#   nix shell .#ai-desk nixpkgs#foot nixpkgs#jq -c contrib/ai-desk/check.sh

set -euo pipefail

name=check-$$
root=$XDG_RUNTIME_DIR/ai-desk/$name
log=$(mktemp -d)
fail=0

check() { # 説明、期待値、実際の値
    if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: 期待 [$2] 実際 [$3]"; fail=1; fi
}

ai-desk start "$name" > "$log/desk.log" 2>&1 &
desk=$!
trap 'kill "$desk" ${events:-} 2>/dev/null || true; wait 2>/dev/null || true; rm -rf -- "${root:?}"' EXIT
for _ in $(seq 100); do ai-desk exec "$name" -- niri msg version > /dev/null 2>&1 && break; sleep 0.1; done
ai-desk exec "$name" -- niri msg version > /dev/null || { cat "$log/desk.log"; exit 1; }

# 人間側のイベントを記録し始める。操作の間は人間側に触らないこと
niri msg --json event-stream > "$log/human" &
events=$!
sleep 0.5
before=$(wc -l < "$log/human")

on_desk() { ai-desk exec "$name" -- "$@"; }
on_desk niri msg action spawn -- foot sh -c "cat > $root/typed"
sleep 2
on_desk wtype -s 200 'typed by ai 日本語'
on_desk wtype -k Return
sleep 0.5
on_desk grim "$root/shot.png"

check "デスクの中で文字を打てる" 'typed by ai 日本語' "$(cat "$root/typed")"
check "デスクの画面を撮れる" yes "$([[ -s $root/shot.png ]] && echo yes)"
check "開いた窓はデスク側にある" 1 "$(on_desk niri msg --json windows | jq length)"
check "人間側の niri のイベント数" 0 "$(($(wc -l < "$log/human") - before))"
check "デスクの中から人間側のソケットが見えない" ai-desk "$(on_desk ls "$XDG_RUNTIME_DIR")"

exit "$fail"
