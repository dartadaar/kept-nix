# kept-nix

Nix and NixOS packaging for [Kept](https://keptinventory.info/) — a self-hosted,
open-source inventory of everything you own and where it is (with an AI
assistant and MCP server built in).

This flake provides:

- `packages.${system}.kept` — the `kept` CLI and server, built from the pnpm
  monorepo against Node 24, with `sharp`, `@napi-rs/canvas` and Typst's native
  binaries working out of the box.
- `nixosModules.kept` — a `services.kept` module that runs Kept (and a local
  PostgreSQL 18 + pgvector) via systemd.
- `checks.${system}.vm-test` — a NixOS VM test that boots Kept end-to-end.

## Quick start (NixOS)

```nix
# flake.nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    kept.url = "github:dartadaar/kept-nix";
  };

  outputs = { nixpkgs, kept, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        kept.nixosModules.kept
        {
          services.kept = {
            enable = true;
            publicUrl = "https://kept.example.com"; # required
          };
        }
      ];
    };
  };
}
```

Then `sudo nixos-rebuild switch`. On first boot, Kept generates a six-character
setup code and prints it to the journal:

```console
$ journalctl -u kept --no-pager | grep -i 'code'
```

Open `https://kept.example.com`, enter the code, and you're in.

## The module

`services.kept` runs:

1. **PostgreSQL 18 + pgvector** (`database.createLocally = true`, the default),
2. a one-shot **`kept bootstrap`** (creates Kept's four database logins and the
   `pg_trgm`, `unaccent`, `vector` extensions),
3. a one-shot **`kept migrate`** (runs pending migrations),
4. the **`kept.service`** web server.

All state lives under `/var/lib/kept` (a systemd `StateDirectory`, owned by a
dedicated `kept` user): `data/` (uploaded files), `config/` (generated keys and
database passwords), `owner/` (the database owner's password).

### Options

| Option | Default | Meaning |
| --- | --- | --- |
| `enable` | `false` | Enable the service. |
| `publicUrl` | — | **Required.** The public address (`KEPT_PUBLIC_URL`). |
| `port` | `8080` | Port Kept listens on (`KEPT_PORT`). |
| `role` | `"all"` | `all`, `web`, or `worker` (`KEPT_ROLE`). |
| `settings` | `{ }` | Extra `KEPT_*` environment variables. |
| `environmentFile` | `null` | systemd `EnvironmentFile` for secrets. |
| `database.createLocally` | `true` | Run local PostgreSQL + bootstrap/migrate. |
| `database.port` | `5432` | Local PostgreSQL TCP port. |

```nix
services.kept = {
  enable = true;
  publicUrl = "https://kept.example.com";
  settings = {
    KEPT_LOG_LEVEL = "debug";
    KEPT_MAX_FILE_MB = 50;
  };
  # Put secrets (SMTP creds, backup passwords, S3 keys) in a secret file:
  environmentFile = "/run/secrets/kept.env";
};
```

### External database

Set `database.createLocally = false` and supply the four URLs yourself (you also
run migrations manually, e.g. with `nix run .#kept -- migrate`):

```nix
services.kept = {
  enable = true;
  publicUrl = "https://kept.example.com";
  database.createLocally = false;
  settings = {
    KEPT_DATABASE_URL = "postgres://kept_app:…@dbhost:5432/kept";
    KEPT_AUTH_DATABASE_URL = "postgres://kept_auth:…@dbhost:5432/kept";
    KEPT_SYSTEM_DATABASE_URL = "postgres://kept_system:…@dbhost:5432/kept";
    KEPT_OWNER_DATABASE_URL = "postgres://kept_owner:…@dbhost:5432/kept";
  };
};
```

## HTTPS

Kept needs HTTPS for camera scanning, PWA install, push notifications and
geolocation. Point a reverse proxy at `127.0.0.1:8080` and, if it's not on the
same host, set `KEPT_TRUSTED_PROXIES` in `settings`.

**nginx:**

```nix
services.nginx.virtualHosts."kept.example.com" = {
  enableACME = true;
  forceSSL = true;
  locations."/" = {
    proxyPass = "http://127.0.0.1:8080";
    proxyWebsockets = true;
    recommendedProxySettings = true;
  };
};
```

**caddy:**

```nix
services.caddy.virtualHosts."kept.example.com".extraConfig = ''
  reverse_proxy 127.0.0.1:8080
'';
```

## Admin commands & the recovery kit

Run the `kept` CLI as the `kept` user with the service's environment. The most
important one is the recovery kit — keep it off the server:

```console
$ sudo -u kept \
    KEPT_CONFIG_DIR=/var/lib/kept/config \
    KEPT_DATA_DIR=/var/lib/kept/data \
    KEPT_OWNER_DATABASE_URL='postgres://kept_owner@127.0.0.1:5432/kept' \
    KEPT_DB_OWNER_PASSWORD_FILE=/var/lib/kept/owner/kept_owner \
    nix run github:YOURUSER/kept-nix -- admin recovery-kit
```

Without the recovery kit, secret values are unreadable after a key loss. See the
[Kept docs](https://keptinventory.info/) for backups (`kept admin backup …`),
S3/SFTP backup targets, and the `kept admin setup-code` command.

## Building locally

```console
$ nix build .#kept
$ nix run .#kept -- --help
$ nix build .#checks.x86_64-linux.vm-test   # boots the whole stack in a VM
```
