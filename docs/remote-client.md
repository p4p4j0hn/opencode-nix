# Remote OpenCode

OpenCode separates its TUI client from a persistent remote backend.

## Backend host (NixOS + Home Manager)

```nix
{
  programs.opencode-nix = {
    enable = true;
    backend = {
      enable = true;
      host = "127.0.0.1";
      port = 4096;
      # Point to a runtime secret (sops-nix works):
      # Runtime credentials, never copied into the Nix store:
      # sshKeyCredentials = [
      #   "/run/user/1000/secrets/deploy-key"
      #   "/run/user/1000/secrets/signing-key"
      # ];
      # ssh.matchBlocks."github.com" = {
      #   user = "git";
      #   identityAgent = "$SSH_AUTH_SOCK";
      # };
      # apiKeyCredentials.ANTHROPIC_API_KEY = "/run/user/1000/secrets/anthropic";
      # environmentFiles = [ "/run/user/1000/secrets/opencode-environment" ];
      # Non-secret values only; these are written to the unit:
      # environment.OPENCODE_LOG_LEVEL = "debug";
    };
  };
}
```

`sshKeyCredentials` entries must point to unencrypted private SSH keys because the
unattended backend cannot answer a passphrase prompt. The backend starts a
dedicated `ssh-agent` and exposes it to OpenCode for SSH remotes and git
SSH-format signing. The key is provided with systemd `LoadCredential` and
is not placed in the Nix store.

SSH from the backend uses a self-contained configuration generated at
service startup at `$XDG_RUNTIME_DIR/opencode/ssh_config`. The backend reads
neither the user's `~/.ssh/config` nor the system SSH configuration, which
on NixOS is generated under the Nix store and may be unusable inside the
pasta namespace. Direct SSH calls and Git (through `GIT_SSH_COMMAND`) both
use a wrapper that forces this configuration; its path is also exported as
`OPENCODE_SSH_CONFIG`.

Declare host-specific settings with `backend.ssh.matchBlocks`, modeled
after `programs.ssh.matchBlocks`:

```nix
backend.ssh.matchBlocks = {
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
```

Supported per-block fields are `hostname`, `user`, `port`, `identityFile`,
`identityAgent`, `identitiesOnly`, `proxyJump`, `proxyCommand`,
`forwardAgent`, `compression`, `serverAliveInterval`, and
`serverAliveCountMax`; any other field is rejected at evaluation time.
`identityAgent = "$SSH_AUTH_SOCK"` refers to the backend's dedicated
ssh-agent and pairs with `sshKeyCredentials`.

`apiKeyCredentials` maps environment variable names to runtime files. Each
file is loaded with `LoadCredential` and exported only to the backend process,
for example `ANTHROPIC_API_KEY` or `OPENAI_API_KEY`. Credential files should
be protected and must not be committed. In contrast, `backend.environment`
values are embedded in the generated systemd unit and are world-readable;
never put secrets there.

`environmentFiles` supplies runtime environment files to systemd.

Enable lingering for the backend user if you want systemd user services
to survive logouts (`loginctl enable-linger USER`). The remote host
owns the working trees, development tools and session database.

## Laptop (Home Manager)

```nix
{
  programs.opencode-nix = {
    enable = true;
    backend.enable = false;
    client.connections.lab = {
      transport = "ssh";
      sshTarget = "opencode-host";
      localPort = 14096;
      remotePort = 4096;
      # Optional: runtime mode-600 file containing OPENCODE_PASSWORD.
      # passwordFile = "/home/me/.config/opencode/server-password";
    };
  };
}
```

Invoke `opencode-lab` on the laptop. That command starts the
`opencode-tunnel-lab.service` user unit, waits for its local TCP
listener, then runs `opencode --server http://127.0.0.1:14096`.

Configure `Host opencode-host` and authentication in your OpenSSH
client configuration. SSH must be able to connect noninteractively
(`BatchMode=yes`) and the backend must be running on the remote host.
To troubleshoot: `journalctl --user -u opencode-tunnel-lab.service`.
The tunnel remains available after the TUI exits; stop it with
`systemctl --user stop opencode-tunnel-lab.service`.

For multiple SSH targets choose a unique `localPort` for each one.
For a direct connection set `transport = "direct"; url = "https://...";`
and use its generated `opencode-<name>` command. Set `passwordFile` when the
server requires a password.

SSH tunnelling keeps the OpenCode service bound to loopback on the host.
Never expose an unauthenticated OpenCode backend directly to the internet.

## Private Unix-socket transport

For hosts where even a loopback TCP listener must not exist in the host
namespace, enable the opt-in private backend:

```nix
backend.privateSocket.enable = true;
```

The backend then runs in its own network namespace and is exposed
through the user-owned, mode-`0600` socket
`$XDG_RUNTIME_DIR/opencode/opencode.sock`. The socket directory is mode `0700`.

The namespace is created by pasta(1), which forwards outbound traffic
(including DNS) through the host in userspace; nothing is forwarded inbound,
so the backend has internet access while its listener stays off the host
namespace.

Use the Unix-socket SSH transport from a client:

```nix
client.connections.lab = {
  transport = "ssh-unix";
  sshTarget = "opencode-host";
  remoteSocket = "/run/user/1000/opencode/opencode.sock";
  localPort = 14096;
};
```

The remote SSH daemon must permit Unix-domain forwarding with
`AllowStreamLocalForwarding yes`; a more specific `Match` block must not
override it with `no`. Verify the socket with `stat` and verify that the
backend port is absent from the host namespace with `ss -lnt`.
