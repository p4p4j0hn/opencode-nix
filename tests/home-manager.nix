{
  pkgs,
  home-manager,
  module,
}:
let
  makeHome =
    options:
    (home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      modules = [
        module
        (_: {
          home = {
            username = "ci";
            homeDirectory = "/home/ci";
            stateVersion = "26.11";
          };
          programs.opencode-nix = {
            enable = true;
            client.passwordFile = "/run/user/1000/opencode-password";
            backend = {
              enable = true;
              port = 4096;
              passwordCredential = "/run/user/1000/opencode-password";
              sshKeyCredentials = [
                "/run/user/1000/opencode-ssh-key"
                "/run/user/1000/opencode-signing-key"
              ];
              apiKeyCredentials.ANTHROPIC_API_KEY = "/run/user/1000/anthropic-key";
              environment.OPENCODE_LOG_LEVEL = "debug";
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
            tui.theme = "system";
            context = "Test global context";
            commands.audit = "Audit the changes";
            agents.reviewer = "Review code";
            skills.sample = "Sample skill";
            themes.custom = {
              primary = "#123456";
            };
            tools.example = "export default {}";
            extraPackages = [ pkgs.git ];
            enableMcpIntegration = true;
            client.connections = {
              lab = {
                transport = "ssh";
                sshTarget = "builder.internal";
                localPort = 14096;
                passwordFile = "/run/user/1000/opencode-password";
              };
              unix = {
                transport = "ssh-unix";
                sshTarget = "builder.internal";
                remoteSocket = "/run/user/1000/opencode/opencode.sock";
                localPort = 15096;
              };
              direct = {
                transport = "direct";
                url = "https://code.internal";
              };
            };
          }
          // options;
        })
      ];
    }).config;
  server = makeHome { };
  plainServer = makeHome {
    backend = {
      enable = true;
      passwordCredential = null;
      sshKeyCredentials = [ ];
      apiKeyCredentials = { };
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
      privateSocket.enable = false;
    };
  };
  client = makeHome { backend.enable = false; };
  takeoverServer = makeHome {
    backend = {
      enable = true;
      takeover.enable = true;
    };
  };
  aliasServer = makeHome {
    cli.tabs.mode = "auto";
    settings.model = "example/model";
    mutableSettings = true;
    validateFiles = {
      config = true;
      cli = true;
    };
  };
  backendLinuxAssertion = builtins.any (
    item:
    item.message == "OpenCode systemd backend requires Linux."
    && item.assertion == pkgs.stdenv.hostPlatform.isLinux
  ) server.assertions;
  makeDarwin =
    enable:
    (home-manager.lib.homeManagerConfiguration {
      pkgs = import pkgs.path { system = "aarch64-darwin"; };
      modules = [
        module
        (_: {
          home = {
            username = "ci";
            homeDirectory = "/Users/ci";
            stateVersion = "26.11";
          };
          programs.opencode-nix.enable = enable;
        })
      ];
    }).config;
  darwinServer = makeDarwin true;
  darwinDisabledServer = makeDarwin false;
  macosBlockerAssertion = builtins.any (
    item:
    item.message
    == "opencode-nix does not support macOS (Darwin): the backend and client require Linux and systemd."
    && item.assertion
  ) server.assertions;
  # Forcing the enabled Darwin configuration's assertions trips Home
  # Manager's assertion enforcement on the macOS blocker above, while the
  # same configuration with the module disabled evaluates cleanly.
  macosBlockedOnDarwin = !(builtins.tryEval (builtins.deepSeq darwinServer.assertions true)).success;
  darwinDisabledOk =
    (builtins.tryEval (builtins.deepSeq darwinDisabledServer.assertions true)).success;
  service = server.systemd.user.services.opencode-backend.Service;
  tunnel = server.systemd.user.services.opencode-tunnel-lab.Service;
  unixTunnel = server.systemd.user.services.opencode-tunnel-unix.Service;
  privateBackend = server.systemd.user.services.opencode-backend.Service;
  plainBackend = plainServer.systemd.user.services.opencode-backend.Service;
  plainBackendScript = builtins.readFile (builtins.head plainBackend.ExecStart);
  backendScript = builtins.readFile (builtins.head privateBackend.ExecStart);
  privateScriptPath = builtins.head (
    builtins.match ".*-- ([^ ]*opencode-backend-private) .*" backendScript
  );
  privateScript = builtins.readFile privateScriptPath;
  tmpfilesOk = server.systemd.user.tmpfiles.rules == [ "d %t/opencode 0700 - - -" ];
  localClient = server.programs.opencode.package.passthru.opencodeClientScript;
  serviceOk =
    service.Restart == "always"
    && service.RestartSteps == 8
    && service.RestartMaxDelaySec == "5min"
    && builtins.match ".*pasta.*" (builtins.readFile (builtins.head service.ExecStart)) != null
    &&
      service.LoadCredential == [
        "opencode-password:/run/user/1000/opencode-password"
        "opencode-ssh-key-1:/run/user/1000/opencode-ssh-key"
        "opencode-ssh-key-2:/run/user/1000/opencode-signing-key"
        "anthropic_api_key:/run/user/1000/anthropic-key"
      ]
    && builtins.elem "OPENCODE_LOG_LEVEL=debug" service.Environment
    && service.RuntimeDirectory == [ "opencode" ];
  tunnelOk =
    builtins.match ".*-L 127.0.0.1:14096:127.0.0.1:4096.*" (builtins.head tunnel.ExecStart) != null;
  unixTransportOk =
    builtins.match ".*-L %t/opencode/unix.sock:/run/user/1000/opencode/opencode.sock.*" (
      builtins.head unixTunnel.ExecStart
    ) != null;
  privateBackendOk =
    !(privateBackend ? PrivateNetwork)
    && builtins.match ".*pasta.*--config-net.*" backendScript != null
    && builtins.match ".*opencode-backend-private.*" backendScript != null
    && !(pkgs.lib.hasInfix "~/.ssh/config" privateScript)
    && !(pkgs.lib.hasInfix "Include " privateScript)
    && pkgs.lib.hasInfix "Host builder.internal" privateScript
    && pkgs.lib.hasInfix "HostName 10.0.0.20" privateScript
    && pkgs.lib.hasInfix "User builder" privateScript
    && pkgs.lib.hasInfix "Port 22" privateScript
    && pkgs.lib.hasInfix "Host github.com" privateScript
    && pkgs.lib.hasInfix "User git" privateScript
    && pkgs.lib.hasInfix "IdentityAgent $SSH_AUTH_SOCK" privateScript
    && pkgs.lib.hasInfix "GIT_SSH_COMMAND=" privateScript
    && pkgs.lib.hasInfix "OPENCODE_SSH_CONFIG" privateScript
    && pkgs.lib.hasInfix "ssh_config" privateScript
    && pkgs.lib.hasInfix "ssh-agent" privateScript
    && pkgs.lib.hasInfix "ssh-agent.sock" privateScript
    && pkgs.lib.hasInfix "ssh-add" privateScript
    && pkgs.lib.hasInfix "opencode-ssh-key-1" privateScript
    && pkgs.lib.hasInfix "opencode-ssh-key-2" privateScript
    && pkgs.lib.hasInfix "export ANTHROPIC_API_KEY" privateScript
    && pkgs.lib.hasInfix "anthropic_api_key" privateScript
    && builtins.match ".*export OPENCODE_PASSWORD=.*" backendScript == null
    && !(server.systemd.user.services ? opencode-proxy);
  plainBackendOk =
    plainBackend.RuntimeDirectory == [ "opencode" ]
    && pkgs.lib.hasInfix "OPENCODE_SSH_CONFIG" plainBackendScript
    && pkgs.lib.hasInfix "GIT_SSH_COMMAND=" plainBackendScript
    && pkgs.lib.hasInfix "Host builder.internal" plainBackendScript
    && pkgs.lib.hasInfix "HostName 10.0.0.20" plainBackendScript
    && pkgs.lib.hasInfix "Host github.com" plainBackendScript
    && pkgs.lib.hasInfix "IdentityAgent $SSH_AUTH_SOCK" plainBackendScript
    && !(pkgs.lib.hasInfix "~/.ssh/config" plainBackendScript)
    && !(pkgs.lib.hasInfix "Include " plainBackendScript)
    && !(pkgs.lib.hasInfix "ssh-agent" plainBackendScript)
    && !(pkgs.lib.hasInfix "ANTHROPIC_API_KEY" plainBackendScript)
    && !(pkgs.lib.hasInfix "OPENCODE_SERVER_PASSWORD" plainBackendScript);
  localRunner = builtins.readFile server.programs.opencode.package.passthru.opencodeLocalRunner;
  clientOk =
    pkgs.lib.hasInfix "--server" localRunner
    && pkgs.lib.hasInfix "http://127.0.0.1:4096" localRunner
    && pkgs.lib.hasInfix "PrivateNetwork=true" localClient
    && pkgs.lib.hasInfix "--working-directory" localClient
    && pkgs.lib.hasInfix "netns-runner" localClient
    && pkgs.lib.hasInfix "OPENCODE_PASSWORD" localClient
    && pkgs.lib.hasInfix "--setenv=OPENCODE_PASSWORD" localClient
    && pkgs.lib.hasInfix "opencode-password" localClient
    && pkgs.lib.hasInfix "refusing to start the standalone client" localClient;
  disabledOk = !(client.systemd.user.services ? opencode-backend);
  takeoverOk =
    builtins.length takeoverServer.systemd.user.services.opencode-backend.Service.ExecStartPre == 1
    &&
      builtins.match ".*takeover.*--port 4096.*" (
        builtins.head takeoverServer.systemd.user.services.opencode-backend.Service.ExecStartPre
      ) != null
    && server.systemd.user.services.opencode-backend.Service.ExecStartPre == [ ];
  commandsOk = builtins.length server.home.packages >= 3;
  upstreamAliasesOk =
    aliasServer.programs.opencode.cli.tabs.mode == "auto"
    && aliasServer.programs.opencode.mutableSettings
    && aliasServer.programs.opencode.validateFiles.cli
    && aliasServer.programs.opencode.validateFiles.config
    && builtins.hasAttr "opencode/home-manager-cli.json" aliasServer.xdg.configFile
    && builtins.hasAttr "opencode/home-manager.json" aliasServer.xdg.configFile
    && builtins.hasAttr "OPENCODE_CLI_CONFIG_CONTENT" aliasServer.home.sessionVariables
    && aliasServer.programs.opencode.package.passthru.jsonschema ? cli
    && aliasServer.programs.opencode.package.passthru.jsonschema ? config;
  upstreamOk =
    server.programs.opencode.enable
    && server.programs.opencode.tui.theme == "system"
    && server.programs.opencode.context == "Test global context"
    && server.programs.opencode.commands.audit == "Audit the changes"
    && server.programs.opencode.agents.reviewer == "Review code"
    && server.programs.opencode.skills.sample == "Sample skill"
    && builtins.hasAttr "compaction-recovery" server.programs.opencode.skills
    && server.programs.opencode.themes.custom.primary == "#123456"
    && server.programs.opencode.tools.example == "export default {}"
    && server.programs.opencode.enableMcpIntegration
    && builtins.length server.programs.opencode.extraPackages == 1;
in
assert backendLinuxAssertion;
assert macosBlockerAssertion;
assert macosBlockedOnDarwin;
assert darwinDisabledOk;
assert serviceOk;
assert tunnelOk;
assert unixTransportOk;
assert privateBackendOk;
assert plainBackendOk;
assert tmpfilesOk;
assert clientOk;
assert disabledOk;
assert takeoverOk;
assert commandsOk;
assert upstreamAliasesOk;
assert upstreamOk;
pkgs.writeText "opencode-home-manager-module-tested" "Home Manager remote client and systemd service evaluated successfully\n"
