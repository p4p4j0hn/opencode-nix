{
  pkgs,
  self,
  home-manager,
}:
pkgs.testers.nixosTest {
  name = "opencode-private-socket-runtime";

  nodes = {
    server =
      { config, ... }:
      {
        imports = [ home-manager.nixosModules.home-manager ];
        networking.firewall.enable = false;
        networking.defaultGateway = "192.168.1.254";
        boot.kernelModules = [ "tun" ];
        environment = {
          systemPackages = [
            pkgs.curl
            pkgs.openssh
            pkgs.sshpass
            pkgs.socat
          ];
          etc = {
            "ci-key" = {
              mode = "0600";
              user = "ci";
              text = ''
                -----BEGIN OPENSSH PRIVATE KEY-----
                b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
                QyNTUxOQAAACDwxfxnl/MwhWHkwuvwhmHEUcr/yprqkp4H6DQdxdMJ1gAAAJC0Ls9PtC7P
                TwAAAAtzc2gtZWQyNTUxOQAAACDwxfxnl/MwhWHkwuvwhmHEUcr/yprqkp4H6DQdxdMJ1g
                AAAEDN+Kh/p+VXuP+aiXHV5/iGTlB9gBmHKTy7ox6kUXQv6vDF/GeX8zCFYeTC6/CGYcRR
                yv/KmuqSngfoNB3F0wnWAAAADGpvaG5AZGVmaWFudAE=
                -----END OPENSSH PRIVATE KEY-----
              '';
            };
            "opencode-password".text = "secret\n";
            "srv-key" = {
              mode = "0600";
              user = "srv";
              text = ''
                -----BEGIN OPENSSH PRIVATE KEY-----
                b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
                QyNTUxOQAAACDwxfxnl/MwhWHkwuvwhmHEUcr/yprqkp4H6DQdxdMJ1gAAAJC0Ls9PtC7P
                TwAAAAtzc2gtZWQyNTUxOQAAACDwxfxnl/MwhWHkwuvwhmHEUcr/yprqkp4H6DQdxdMJ1g
                AAAEDN+Kh/p+VXuP+aiXHV5/iGTlB9gBmHKTy7ox6kUXQv6vDF/GeX8zCFYeTC6/CGYcRR
                yv/KmuqSngfoNB3F0wnWAAAADGpvaG5AZGVmaWFudAE=
                -----END OPENSSH PRIVATE KEY-----
              '';
            };
            "pln-key" = {
              mode = "0600";
              user = "pln";
              text = ''
                -----BEGIN OPENSSH PRIVATE KEY-----
                b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
                QyNTUxOQAAACDwxfxnl/MwhWHkwuvwhmHEUcr/yprqkp4H6DQdxdMJ1gAAAJC0Ls9PtC7P
                TwAAAAtzc2gtZWQyNTUxOQAAACDwxfxnl/MwhWHkwuvwhmHEUcr/yprqkp4H6DQdxdMJ1g
                AAAEDN+Kh/p+VXuP+aiXHV5/iGTlB9gBmHKTy7ox6kUXQv6vDF/GeX8zCFYeTC6/CGYcRR
                yv/KmuqSngfoNB3F0wnWAAAADGpvaG5AZGVmaWFudAE=
                -----END OPENSSH PRIVATE KEY-----
              '';
            };
            "backend-ssh-check.sh" = {
              mode = "0755";
              text = ''
                #!/bin/bash
                set -euo pipefail
                user="$1"
                pid="$(pgrep -u "$user" -f fake-backend.py | head -n 1)"
                while IFS= read -r -d "" kv; do
                  case "$kv" in
                    OPENCODE_SSH_CONFIG=* | GIT_SSH_COMMAND=* | SSH_AUTH_SOCK=* | PATH=*)
                      export "$kv"
                      ;;
                  esac
                done < "/proc/$pid/environ"
                test -n "''${OPENCODE_SSH_CONFIG:-}"
                test -n "''${GIT_SSH_COMMAND:-}"
                test "$(stat -c %a "$OPENCODE_SSH_CONFIG")" = "600"
                grep -q "^Host github.com$" "$OPENCODE_SSH_CONFIG"
                grep -q "^Host builder.internal$" "$OPENCODE_SSH_CONFIG"
                grep -q "IdentityAgent" "$OPENCODE_SSH_CONFIG"
                if grep -q "Include" "$OPENCODE_SSH_CONFIG"; then
                  echo "runtime ssh_config must not include other configuration" >&2
                  exit 1
                fi
                ssh -G github.com > "/tmp/ssh-g-github-$user.txt"
                grep -q "^user git$" "/tmp/ssh-g-github-$user.txt"
                grep -q "^identityagent " "/tmp/ssh-g-github-$user.txt"
                ssh -G builder.internal > "/tmp/ssh-g-builder-$user.txt"
                grep -q "^hostname 10.0.0.20$" "/tmp/ssh-g-builder-$user.txt"
                grep -q "^user builder$" "/tmp/ssh-g-builder-$user.txt"
                grep -q "^port 22$" "/tmp/ssh-g-builder-$user.txt"
                ssh -G poisoned.invalid > "/tmp/ssh-g-poisoned-$user.txt"
                for resolved in "/tmp/ssh-g-github-$user.txt" "/tmp/ssh-g-builder-$user.txt" "/tmp/ssh-g-poisoned-$user.txt"; do
                  if grep -qi "proxycommand" "$resolved"; then
                    echo "poisoned SSH configuration leaked into $resolved" >&2
                    exit 1
                  fi
                done
                test -x "$GIT_SSH_COMMAND"
                "$GIT_SSH_COMMAND" -G github.com | grep -q "^user git$"
                ssh-add -l | grep -q "ED25519"
                echo "BACKEND_SSH_OK $user"
              '';
            };
            "fake-backend.py".text = ''
              import base64
              import os
              from http.server import BaseHTTPRequestHandler, HTTPServer

              PASSWORD = os.environ.get("OPENCODE_SERVER_PASSWORD")

              class Handler(BaseHTTPRequestHandler):
                  def do_GET(self):
                      if PASSWORD is not None:
                          expected = "Basic " + base64.b64encode(
                              ("opencode:" + PASSWORD).encode()
                          ).decode()
                          if self.headers.get("Authorization") != expected:
                              self.send_response(401)
                              self.send_header("WWW-Authenticate", "Basic")
                              self.end_headers()
                              return
                      self.send_response(200)
                      self.end_headers()
                      self.wfile.write(b"authenticated backend")
                  def log_message(self, *_):
                      pass

              HTTPServer(("127.0.0.1", 4096), Handler).serve_forever()
            '';
            "legacy-backend.py".text = ''
              from http.server import BaseHTTPRequestHandler, HTTPServer
              class Handler(BaseHTTPRequestHandler):
                  def do_GET(self):
                      self.send_response(200)
                      self.end_headers()
                      self.wfile.write(b"legacy backend")
                  def log_message(self, *_):
                      pass
              HTTPServer(("127.0.0.1", 4097), Handler).serve_forever()
            '';
            "outbound-target.py".text = ''
              from http.server import BaseHTTPRequestHandler, HTTPServer
              class Handler(BaseHTTPRequestHandler):
                  def do_GET(self):
                      self.send_response(200)
                      self.end_headers()
                      self.wfile.write(b"outbound-ok")
                  def log_message(self, *_):
                      pass
              HTTPServer(("127.0.0.1", 8917), Handler).serve_forever()
            '';
          };
        };
        systemd = {
          tmpfiles.rules = [
            "d /run/opencode 0700 ci users -"
            "d /run/user/1000/opencode 0700 ci users -"
          ];
          services = {
            fake-opencode = {
              environment.OPENCODE_SERVER_PASSWORD = "secret";
              serviceConfig = {
                ExecStart = "${pkgs.python3}/bin/python3 /etc/fake-backend.py";
                PrivateNetwork = true;
              };
            };
            legacy-opencode = {
              serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 /etc/legacy-backend.py";
            };
            outbound-target = {
              wantedBy = [ "multi-user.target" ];
              serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 /etc/outbound-target.py";
            };
            client-compat-test = {
              requires = [ "opencode-proxy.service" ];
              after = [ "opencode-proxy.service" ];
              unitConfig.JoinsNamespaceOf = "opencode-proxy.service";
              serviceConfig = {
                PrivateNetwork = true;
                ExecStart = "${pkgs.bash}/bin/bash -c '${pkgs.socat}/bin/socat TCP-LISTEN:14096,bind=127.0.0.1,reuseaddr,fork UNIX-CONNECT:/run/opencode/opencode.sock & pid=$!; trap \"kill $pid\" EXIT; sleep 0.2; ${pkgs.curl}/bin/curl -fsS -u opencode:secret http://127.0.0.1:14096/'";
                Type = "oneshot";
              };
            };
            opencode-proxy = {
              requires = [
                "opencode-proxy.socket"
                "fake-opencode.service"
              ];
              after = [ "fake-opencode.service" ];
              unitConfig.JoinsNamespaceOf = "fake-opencode.service";
              serviceConfig = {
                PrivateNetwork = true;
                ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 127.0.0.1:4096";
              };
            };
          };
          sockets = {
            opencode-proxy = {
              socketConfig = {
                ListenStream = "/run/opencode/opencode.sock";
                SocketMode = "0600";
                DirectoryMode = "0700";
                SocketUser = "ci";
                SocketGroup = "users";
              };
            };
          };
        };
        users.users = {
          ci = {
            isNormalUser = true;
            password = "ci";
            linger = true;
            openssh.authorizedKeys.keys = [
              "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPDF/GeX8zCFYeTC6/CGYcRRyv/KmuqSngfoNB3F0wnW john@defiant"
            ];
          };
          srv = {
            isNormalUser = true;
            linger = true;
          };
          pln = {
            isNormalUser = true;
            linger = false;
          };
        };
        programs.ssh.extraConfig = ''
          Host poisoned.invalid
            ProxyCommand /bin/sh -c 'touch /tmp/system-ssh-poison-used; exit 1'
        '';
        services.openssh = {
          enable = true;
          settings = {
            PasswordAuthentication = true;
            AllowStreamLocalForwarding = "yes";
          };
        };
        home-manager.users = {
          ci = {
            imports = [ self.homeManagerModules.default ];
            home.stateVersion = "25.11";
            programs = {
              opencode-nix = {
                enable = true;
                backend.enable = false;
                package = pkgs.writeShellScriptBin "opencode-fixture-client" ''
                  set -euo pipefail
                  if [[ "$1" != "--server" ]]; then exit 2; fi
                  ${pkgs.curl}/bin/curl -fsS -u opencode:secret "$2"
                '';
                client.connections.fixture = {
                  transport = "ssh-unix";
                  sshTarget = "ci@localhost";
                  remoteSocket = "/run/opencode/opencode.sock";
                  localPort = 15096;
                  passwordFile = "/etc/opencode-password";
                };
              };
              ssh = {
                matchBlocks."*" = {
                  identityFile = "/etc/ci-key";
                  extraOptions = {
                    StrictHostKeyChecking = "no";
                    UserKnownHostsFile = "/dev/null";
                  };
                };
                extraConfig = ''
                  Host *
                    IdentityFile /etc/ci-key
                    StrictHostKeyChecking no
                    UserKnownHostsFile /dev/null
                '';
              };
            };
          };
          srv = {
            imports = [ self.homeManagerModules.default ];
            home.stateVersion = "25.11";
            programs.opencode-nix = {
              enable = true;
              package = pkgs.writeShellScriptBin "opencode" ''
                set -euo pipefail
                if [[ "''${1:-}" == "serve" ]]; then
                  exec ${pkgs.python3}/bin/python3 /etc/fake-backend.py
                fi
                if [[ "''${1:-}" == "--server" ]]; then
                  exec ${pkgs.curl}/bin/curl -fsS -u opencode:secret "$2"
                fi
                exit 2
              '';
              backend = {
                enable = true;
                passwordCredential = "/etc/opencode-password";
                sshKeyCredentials = [ "/etc/srv-key" ];
                ssh.matchBlocks = {
                  "github.com" = {
                    user = "git";
                    identityAgent = "$SSH_AUTH_SOCK";
                  };
                  "builder.internal" = {
                    user = "builder";
                    hostname = "10.0.0.20";
                    port = 22;
                  };
                };
                privateSocket.enable = true;
              };
              client.passwordFile = "/etc/opencode-password";
            };
            home.file.".ssh/config".text = ''
              Host *
                ProxyCommand /bin/sh -c 'touch /tmp/user-ssh-poison-used; exit 1'
            '';
          };
          pln = {
            imports = [ self.homeManagerModules.default ];
            home.stateVersion = "25.11";
            programs.opencode-nix = {
              enable = true;
              package = pkgs.writeShellScriptBin "opencode" ''
                set -euo pipefail
                if [[ "''${1:-}" == "serve" ]]; then
                  exec ${pkgs.python3}/bin/python3 /etc/fake-backend.py
                fi
                if [[ "''${1:-}" == "--server" ]]; then
                  exec ${pkgs.curl}/bin/curl -fsS -u opencode:secret "$2"
                fi
                exit 2
              '';
              backend = {
                enable = true;
                passwordCredential = "/etc/opencode-password";
                sshKeyCredentials = [ "/etc/pln-key" ];
                ssh.matchBlocks = {
                  "github.com" = {
                    user = "git";
                    identityAgent = "$SSH_AUTH_SOCK";
                  };
                  "builder.internal" = {
                    user = "builder";
                    hostname = "10.0.0.20";
                    port = 22;
                  };
                };
              };
              client.passwordFile = "/etc/opencode-password";
            };
            home.file.".ssh/config".text = ''
              Host *
                ProxyCommand /bin/sh -c 'touch /tmp/user-ssh-poison-used; exit 1'
            '';
          };
        };
      };

  };

  testScript = ''
    server.start()
    server.wait_for_unit("multi-user.target")
    server.succeed("systemctl start sshd.service")
    server.succeed("install -d -m 700 -o ci -g users /home/ci/.ssh; install -m 600 -o ci -g users /etc/ci-key /home/ci/.ssh/id_ed25519; ssh-keyscan -H localhost > /home/ci/.ssh/known_hosts; chown ci:users /home/ci/.ssh/known_hosts")
    server.succeed("install -d -m 700 -o ci -g users /run/user/1000/opencode")
    server.succeed("test -x /home/ci/.nix-profile/bin/opencode-fixture")
    server.succeed("grep -q 'opencode-fixture-netns-runner' /home/ci/.nix-profile/bin/opencode-fixture")
    server.succeed("test -x /home/ci/.nix-profile/bin/opencode-fixture && echo GENERATED_WRAPPER_INSTALLED")
    server.succeed("systemctl start fake-opencode.service")
    server.wait_for_unit("fake-opencode.service")
    server.succeed("systemctl start opencode-proxy.socket")
    server.wait_for_unit("opencode-proxy.socket")
    server.succeed("test \"$(stat -c %a /run/opencode/opencode.sock)\" = 600")
    server.succeed("! ss -lnt | grep -q ':4096 '")
    server.succeed("systemctl start opencode-proxy.service")
    server.succeed("systemd-run --machine=ci@.host --user --wait /home/ci/.nix-profile/bin/opencode-fixture --help >/tmp/opencode-help 2>&1 || (cat /tmp/opencode-help; su - ci -c 'journalctl --user -u opencode-tunnel-fixture.service --no-pager'; false)")
    server.succeed("test -s /tmp/opencode-help && echo GENERATED_WRAPPER_OK")
    srv_uid = server.succeed("id -u srv").strip()
    server.wait_until_succeeds(f"su - srv -c 'XDG_RUNTIME_DIR=/run/user/{srv_uid} systemctl --user is-active opencode-backend.service'")
    server.wait_until_succeeds(f"test -S /run/user/{srv_uid}/opencode/opencode.sock")
    server.succeed(f"test \"$(stat -c %a /run/user/{srv_uid}/opencode/opencode.sock)\" = 600")
    server.succeed("! ss -lnt | grep -q ':4096 '")
    server.succeed(f"! curl -fsS --unix-socket /run/user/{srv_uid}/opencode/opencode.sock http://localhost/")
    server.succeed(f"su - srv -c 'XDG_RUNTIME_DIR=/run/user/{srv_uid} /home/srv/.nix-profile/bin/opencode' > /tmp/real-pair-out 2>&1 || (cat /tmp/real-pair-out; su - srv -c 'XDG_RUNTIME_DIR=/run/user/{srv_uid} journalctl --user -u opencode-backend.service --no-pager'; false)")
    server.succeed("grep -q 'authenticated backend' /tmp/real-pair-out")
    server.succeed("echo REAL_USER_PAIR_OK")
    server.wait_for_unit("outbound-target.service")
    server.succeed("nsenter -t $(pgrep -u srv -f fake-backend.py) -n curl -fsS http://192.168.1.2:8917/ | grep -q 'outbound-ok'")
    server.succeed("echo BACKEND_OUTBOUND_OK")
    server.succeed("su - srv -c 'ssh -G github.com' | grep -qi proxycommand")
    server.succeed("su - srv -c 'env HOME=/nonexistent ssh -G poisoned.invalid' | grep -qi proxycommand")
    server.succeed("su - srv -c 'bash /etc/backend-ssh-check.sh srv'")
    server.succeed("echo BACKEND_SSH_PRIVATE_OK")
    pln_uid = server.succeed("id -u pln").strip()
    server.succeed(f"systemctl start user@{pln_uid}.service")
    server.wait_until_succeeds(f"su - pln -c 'XDG_RUNTIME_DIR=/run/user/{pln_uid} systemctl --user is-active opencode-backend.service'")
    server.succeed("su - pln -c 'bash /etc/backend-ssh-check.sh pln'")
    server.succeed("echo BACKEND_SSH_PLAIN_OK")
    server.succeed("test ! -e /tmp/user-ssh-poison-used && test ! -e /tmp/system-ssh-poison-used")
    server.succeed("systemctl start client-compat-test.service")
    server.succeed("echo CLIENT_PRIVATE_PROXY_OK")
    server.succeed("systemctl start legacy-opencode.service")
    server.wait_until_succeeds("curl -fsS http://127.0.0.1:4097/ | grep -q 'legacy backend'")
    server.succeed(
      "sshpass -p ci ssh -N -T -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "
      "-o ExitOnForwardFailure=yes -L 14097:127.0.0.1:4097 ci@localhost "
      "</dev/null >/dev/null 2>&1 &"
    )
    server.wait_until_succeeds("curl -fsS http://127.0.0.1:14097/ | grep -q 'legacy backend'")
    server.succeed(
      "sshpass -p ci ssh -N -T -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "
      "-o ExitOnForwardFailure=yes -o StreamLocalBindUnlink=yes "
      "-L /run/opencode/client.sock:/run/opencode/opencode.sock ci@localhost "
      "</dev/null >/dev/null 2>&1 &"
    )
    server.wait_until_succeeds("test -S /run/opencode/client.sock")
    server.succeed("test \"$(stat -c %a /run/opencode/client.sock)\" = 600")
    server.succeed("! curl -fsS --unix-socket /run/opencode/client.sock http://localhost/")
    server.succeed("curl -u opencode:secret --unix-socket /run/opencode/client.sock http://localhost/ | grep -q 'authenticated backend'")
  '';
}
