{
  writeShellApplication,
  bash,
  bubblewrap,
  cage,
  coreutils,
  dbus,
  grim,
  niri,
  wlr-randr,
  wlrctl,
  wtype,
}:

writeShellApplication {
  name = "ai-desk";

  runtimeInputs = [
    bash
    bubblewrap
    cage
    coreutils
    dbus
    niri
    wlr-randr

    # デスクの中から画面を撮り、入力するための最小限の道具
    grim
    wlrctl
    wtype
  ];

  text = builtins.readFile ./ai-desk.sh;
}
