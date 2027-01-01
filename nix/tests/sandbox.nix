# niri の VM をサンドボックスとして使うときに、何が動き、ホスト側で何を記録できるか確認する
#
# sandbox の通信は QEMU の filter-dump でホスト側のファイルに記録する。
# gateway は、インターネットとホスト側プロキシの代わりになる VM である。
{
  guest,
  helpers,
  pkgs,
  ...
}:

let
  domain = "site.example.test";

  certs = pkgs.runCommand "sandbox-test-certs" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    cd $out
    openssl req -x509 -newkey rsa:2048 -nodes -days 36500 \
      -subj "/CN=Sandbox Test CA" -keyout ca.key -out ca.pem
    openssl req -newkey rsa:2048 -nodes \
      -subj "/CN=${domain}" -keyout server.key -out server.csr
    openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 36500 \
      -extfile <(echo "subjectAltName=DNS:${domain}") -out server.pem
  '';

  site = pkgs.linkFarm "sandbox-test-site" {
    "index.html" = pkgs.writeText "index.html" ''
      <!doctype html>
      <meta charset="utf-8">
      <title>Sandbox Test Page</title>
      <h1>Sandbox Test Page</h1>
    '';
    "direct.txt" = pkgs.writeText "direct.txt" "secret-direct-tls";
    "proxied.txt" = pkgs.writeText "proxied.txt" "secret-via-proxy";
  };
in
{
  name = "niri-sandbox";

  nodes.sandbox = { nodes, ... }: {
    imports = [ guest ];

    environment.systemPackages = [ pkgs.curl ];

    programs.firefox = {
      enable = true;
      # 初回起動の案内が開くと、テスト用のページが前面に出ない
      policies = {
        OverrideFirstRunPage = "";
        OverridePostUpdatePage = "";
        SkipTermsOfUse = true;
      };
    };

    networking = {
      useDHCP = false;
      nameservers = [ nodes.gateway.networking.primaryIPAddress ];
      defaultGateway = nodes.gateway.networking.primaryIPAddress;
    };

    virtualisation = {
      memorySize = pkgs.lib.mkForce 4096;
      qemu.options = [
        "-object filter-dump,id=capture,netdev=vlan1,file=sandbox.pcap"
      ];
    };
  };

  nodes.gateway = { config, ... }: {
    networking.firewall.enable = false;
    networking.nameservers = [ "127.0.0.1" ];

    services.dnsmasq = {
      enable = true;
      settings = {
        no-resolv = true;
        # どの名前を引いても gateway を返し、インターネットの代わりにする
        address = "/#/${config.networking.primaryIPAddress}";
      };
    };

    services.nginx = {
      enable = true;
      virtualHosts.${domain} = {
        default = true;
        addSSL = true;
        sslCertificate = "${certs}/server.pem";
        sslCertificateKey = "${certs}/server.key";
        root = site;
      };
    };

    systemd.services.mitmproxy = {
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      serviceConfig = {
        # nginx の証明書はテスト用の CA が署名しているので、プロキシ側では検証しない
        ExecStart = "${pkgs.mitmproxy}/bin/mitmdump -p 8080 --set confdir=/var/lib/mitmproxy --set ssl_insecure=true --set flow_detail=3";
        StateDirectory = "mitmproxy";
      };
    };
  };

  testScript = ''
    ${helpers}

    start_all()
    niri = Niri(sandbox)
    report = Report("サンドボックス用途のテスト結果", sandbox.out_dir)
    check = report.check

    gateway.wait_for_unit("nginx.service")
    gateway.wait_for_unit("dnsmasq.service")
    gateway.wait_for_open_port(8080)
    niri.wait_ready()


    def tshark(display_filter, *fields):
        """ホスト側に記録された pcap から、条件に合うパケットの値を取り出す。"""
        pcap = next(Path(sandbox.state_dir).rglob("sandbox.pcap"))
        args = ["${pkgs.wireshark-cli}/bin/tshark", "-r", str(pcap), "-Y", display_filter, "-T", "fields"]
        for field in fields:
            args += ["-e", field]
        # 記録中のファイルは末尾が途切れていることがあり、その場合は終了コードが 0 にならない
        result = subprocess.run(args, capture_output=True, text=True, env={"HOME": "/tmp"})
        return sorted(set(filter(None, result.stdout.splitlines())))


    with check("機能", "curl で HTTP のページを取得できる"):
        assert "Sandbox Test Page" in niri.run("curl -fsS http://${domain}/?from=curl")

    with check("機能", "curl で HTTPS のページを取得できる"):
        body = niri.run("curl -fsS --cacert ${certs}/ca.pem https://${domain}/direct.txt")
        assert "secret-direct-tls" in body

    with check("機能", "ブラウザ (Firefox) が起動し、ページを表示する") as note:
        niri.action("spawn -- firefox 'http://${domain}/?from=firefox'")
        window = niri.wait_window(
            lambda w: "Sandbox Test Page" in (w["title"] or ""), timeout=180
        )
        note(f"app_id: {window['app_id']}")
        time.sleep(5)
        sandbox.screenshot("firefox")
        assert_drawn(Path(sandbox.out_dir) / "firefox.png")

    with check("制限", "gateway が転送しない宛先には接続できない"):
        sandbox.fail(niri.cmd("curl -m 5 http://198.51.100.10/"))

    with check("記録", "名前解決の問い合わせ先が分かる") as note:
        names = tshark("dns.flags.response == 0", "dns.qry.name")
        assert "${domain}" in names, names
        note("問い合わせた名前: " + ", ".join(names))

    with check("記録", "HTTP の URL と User-Agent が分かる") as note:
        requests = tshark("http.request", "http.request.full_uri", "http.user_agent")
        assert any("from=curl" in r and "curl/" in r for r in requests), requests
        assert any("from=firefox" in r and "Firefox/" in r for r in requests), requests
        note(f"{len(requests)} 種類のリクエスト")

    with check("記録", "HTTPS は接続先の名前 (SNI) だけが分かり、中身は読めない"):
        assert "${domain}" in tshark("tls.handshake.type == 1", "tls.handshake.extensions_server_name")
        assert not tshark('frame contains "secret-direct-tls" || frame contains "direct.txt"', "frame.number")

    with check("記録", "失敗した接続の宛先も分かる"):
        targets = tshark("tcp.flags.syn == 1 && tcp.flags.ack == 0", "ip.dst", "tcp.dstport")
        assert "198.51.100.10\t80" in targets, targets

    with check("記録", "TCP 以外 (UDP、ICMP) の通信も分かる"):
        sandbox.execute("echo udp-probe > /dev/udp/198.51.100.20/9999")
        sandbox.execute("ping -c 1 -W 1 198.51.100.21")
        time.sleep(1)
        assert tshark("udp && ip.dst == 198.51.100.20", "udp.dstport") == ["9999"]
        assert tshark("icmp && ip.dst == 198.51.100.21", "ip.dst")

    with check("記録", "VM 内の root がファイアウォールを消しても記録は続く"):
        sandbox.succeed("iptables -F; iptables -t raw -F")
        sandbox.succeed("curl -fsS http://${domain}/?from=root")
        time.sleep(1)
        assert any("from=root" in r for r in tshark("http.request", "http.request.full_uri"))

    with check("復号", "プロキシの CA を VM が信頼すれば、HTTPS の中身も記録できる"):
        ca = gateway.succeed("cat /var/lib/mitmproxy/mitmproxy-ca-cert.pem")
        sandbox.succeed(f"cat > /tmp/proxy-ca.pem <<'PEM'\n{ca}\nPEM")
        sandbox.succeed("chmod 644 /tmp/proxy-ca.pem")
        body = niri.run(
            "curl -fsS --proxy http://gateway:8080 --cacert /tmp/proxy-ca.pem https://${domain}/proxied.txt"
        )
        assert "secret-via-proxy" in body
        gateway.wait_until_succeeds(
            "journalctl -u mitmproxy | grep -F 'secret-via-proxy'", timeout=10
        )

    with check("復号", "プロキシの CA を信頼しない接続は失敗する"):
        sandbox.fail(
            niri.cmd("curl -m 10 --proxy http://gateway:8080 https://${domain}/proxied.txt")
        )

    with check("遮断", "ホスト側から VM の通信を切り、戻せる"):
        sandbox.block()
        sandbox.fail(niri.cmd("curl -m 5 http://${domain}/"))
        sandbox.unblock()
        sandbox.wait_until_succeeds(niri.cmd("curl -m 5 -fsS http://${domain}/"), timeout=60)

    pcap = next(Path(sandbox.state_dir).rglob("sandbox.pcap"))
    (Path(sandbox.out_dir) / "sandbox.pcap").write_bytes(pcap.read_bytes())

    report.finish()
  '';
}
