# テストスクリプトの先頭に差し込む Python のヘルパー
{ pkgs }:

''
  import json
  import shlex
  import subprocess
  import time
  from contextlib import contextmanager
  from pathlib import Path


  class Report:
      """
      項目ごとの合否を集めて report.md に書き出す。

      失敗した項目があっても残りを続けるのは、1 回の実行で全体の状況を知るため。
      """

      def __init__(self, title, out_dir):
          self.title = title
          self.path = Path(out_dir) / "report.md"
          self.rows = []

      @contextmanager
      def check(self, category, name):
          notes = []
          error = None
          with subtest(f"{category}: {name}"):
              try:
                  yield notes.append
              except Exception as e:
                  error = e
                  print(f"CHECK FAILED: {category}: {name}: {e!r}")
          if error is not None:
              notes.append(str(error).strip().split("\n")[0][:200])
          self.rows.append((category, name, error is None, "; ".join(notes)))

      def finish(self):
          lines = [
              f"# {self.title}",
              "",
              "| 分類 | 項目 | 結果 | 補足 |",
              "| --- | --- | --- | --- |",
          ]
          for category, name, ok, note in self.rows:
              note = note.replace("|", "\\|").replace("\n", " ")
              lines.append(f"| {category} | {name} | {'OK' if ok else 'NG'} | {note} |")
          text = "\n".join(lines) + "\n"
          self.path.write_text(text)
          # 失敗したテストは出力が残らないので、ログからも読めるようにする
          print(text)

          failed = [f"{c}: {n}" for c, n, ok, _ in self.rows if not ok]
          if failed:
              raise Exception(f"{len(failed)} 件の項目が失敗した: {failed}")


  class Niri:
      """VM で動いている niri を、セッションのユーザーとして操作する。"""

      def __init__(self, machine):
          self.machine = machine

      def cmd(self, command):
          return "su - alice -c " + shlex.quote("in-session " + command)

      def run(self, command, timeout=60):
          return self.machine.succeed(self.cmd(command), timeout=timeout)

      def get(self, what):
          return json.loads(self.run(f"niri msg -j {what}"))

      def action(self, action):
          self.run(f"niri msg action {action}")

      def wait_ready(self):
          self.machine.wait_until_succeeds(self.cmd("niri msg version"), timeout=300)

      def wait(self, what, predicate, timeout=60):
          """`niri msg` の結果が条件を満たすまで待ち、その結果を返す。"""
          deadline = time.monotonic() + timeout
          while True:
              value = self.get(what)
              if predicate(value):
                  return value
              if time.monotonic() > deadline:
                  raise Exception(f"niri msg {what} が条件を満たさない: {value}")
              time.sleep(0.5)

      def focused(self):
          return self.get("focused-window")

      def wait_windows(self, count):
          return self.wait("windows", lambda ws: len(ws) == count)

      def wait_window(self, predicate, timeout=60):
          windows = self.wait("windows", lambda ws: any(map(predicate, ws)), timeout)
          return next(filter(predicate, windows))


  def assert_drawn(path):
      """真っ黒な画像を成功と見なさないように、色の数を確かめる。"""
      colors = int(
          subprocess.check_output(
              ["${pkgs.imagemagick}/bin/magick", "identify", "-format", "%k", str(path)]
          )
      )
      assert colors > 50, f"{path} の色が {colors} 色しかなく、描画されていない"
      return colors
''
