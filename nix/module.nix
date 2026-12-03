{ config, lib, pkgs, ... }:

let
  cfg = config.services.kept;
  inherit (lib) mkEnableOption mkOption mkIf types literalExpression;

  stateDir = "/var/lib/kept";
  dataDir = "${stateDir}/data";
  configDir = "${stateDir}/config";
  ownerDir = "${stateDir}/owner";

  envValueType = with types; nullOr (oneOf [ str int bool ]);

  # Environment for the runtime server and one-shot steps. Defaults come first,
  # so `settings` and `environmentFile` can override individual variables.
  defaults =
    {
      NODE_ENV = "production";
      KEPT_SOURCE_URL = "https://github.com/keptinventory/kept";
      KEPT_PORT = toString cfg.port;
      KEPT_ROLE = cfg.role;
      KEPT_PUBLIC_URL = cfg.publicUrl;
      KEPT_DATA_DIR = dataDir;
      KEPT_CONFIG_DIR = configDir;
      HOME = stateDir;
    }
    // lib.optionalAttrs cfg.database.createLocally {
      KEPT_DATABASE_URL = "postgres://kept_app@127.0.0.1:${toString cfg.database.port}/kept";
      KEPT_AUTH_DATABASE_URL = "postgres://kept_auth@127.0.0.1:${toString cfg.database.port}/kept";
      KEPT_SYSTEM_DATABASE_URL = "postgres://kept_system@127.0.0.1:${toString cfg.database.port}/kept";
      KEPT_OWNER_DATABASE_URL = "postgres://kept_owner@127.0.0.1:${toString cfg.database.port}/kept";
      KEPT_DB_APP_PASSWORD_FILE = "${configDir}/database/kept_app";
      KEPT_DB_AUTH_PASSWORD_FILE = "${configDir}/database/kept_auth";
      KEPT_DB_SYSTEM_PASSWORD_FILE = "${configDir}/database/kept_system";
      KEPT_DB_OWNER_PASSWORD_FILE = "${ownerDir}/kept_owner";
    };

  # User settings win over defaults; nulls and booleans are dropped/stringified.
  settings = lib.mapAttrs' (n: v: {
    name = n;
    value = if builtins.isBool v then (if v then "1" else "0") else toString v;
  }) (lib.filterAttrs (_: v: v != null) cfg.settings);

  env = defaults // settings;

  keptPkg = cfg.package;
in
{
  options.services.kept = {
    enable = mkEnableOption "Kept, a self-hosted, open-source inventory of everything you own";

    package = mkOption {
      type = types.package;
      default = pkgs.callPackage ./package.nix { };
      defaultText = literalExpression "pkgs.callPackage ./package.nix { }";
      description = "The kept package to use.";
    };

    user = mkOption {
      type = types.str;
      default = "kept";
      description = "User account under which Kept runs.";
    };

    group = mkOption {
      type = types.str;
      default = "kept";
      description = "Group under which Kept runs.";
    };

    port = mkOption {
      type = types.port;
      default = 8080;
      description = "Port Kept listens on (KEPT_PORT).";
    };

    role = mkOption {
      type = types.enum [ "all" "web" "worker" ];
      default = "all";
      description = "Kept process role (KEPT_ROLE).";
    };

    publicUrl = mkOption {
      type = types.str;
      default = "";
      example = "https://kept.example.com";
      description = ''
        The public address people use to reach Kept (KEPT_PUBLIC_URL). Required;
        links and printed-label QR codes are built from it.
      '';
    };

    environmentFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      description = ''
        Environment file passed to the systemd services, for secrets such as
        KEPT_SMTP_URL, backup passwords and S3 credentials.
      '';
    };

    settings = mkOption {
      type = types.attrsOf envValueType;
      default = { };
      example = literalExpression ''
        {
          KEPT_LOG_LEVEL = "debug";
          KEPT_MAX_FILE_MB = 25;
        }
      '';
      description = ''
        Extra KEPT_* environment variables passed to the server. These override
        the module's computed defaults. Put secrets (SMTP credentials, backup
        passwords, S3 keys) in `environmentFile` instead.
      '';
    };

    database = {
      createLocally = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Run a local PostgreSQL (with pgvector) and the bootstrap + migrate
          lifecycle. Disable to point Kept at an external database via
          `settings` (you must then supply the four KEPT_*_DATABASE_URL values
          and run migrations yourself).
        '';
      };

      port = mkOption {
        type = types.port;
        default = 5432;
        description = "TCP port of the local PostgreSQL instance.";
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.publicUrl != "";
        message = ''
          services.kept.publicUrl must be set (e.g. "https://kept.example.com").
          It is Kept's required KEPT_PUBLIC_URL.
        '';
      }
      {
        assertion = cfg.database.createLocally -> (lib.versions.major config.services.postgresql.package.version) == "18";
        message = ''
          services.kept requires PostgreSQL 18 (its pg_dump/pg_restore and
          pgvector must match). Set services.postgresql.package = pkgs.postgresql_18.
        '';
      }
    ];

    users.users.${cfg.user} = {
      isSystemUser = true;
      group = cfg.group;
      description = "Kept server user";
    };

    users.groups.${cfg.group} = { };

    services.postgresql = mkIf cfg.database.createLocally {
      enable = true;
      package = pkgs.postgresql_18;
      ensureDatabases = [ "kept" ];
      extensions = ps: [ ps.pgvector ];
      # Let the bootstrap step (running as the `kept` user) connect as the
      # Postgres superuser over the local socket via peer auth.
      identMap = lib.mkAfter ''
        postgres kept postgres
      '';
    };

    systemd.services.kept-bootstrap = mkIf cfg.database.createLocally {
      description = "Kept database bootstrap (roles, extensions, passwords)";
      after = [ "postgresql.service" ];
      requires = [ "postgresql.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [ keptPkg ];
      serviceConfig = {
        Type = "oneshot";
        User = cfg.user;
        Group = cfg.group;
        StateDirectory = "kept";
        StateDirectoryMode = "0750";
      };
      environment = {
        PGHOST = "/run/postgresql";
        PGUSER = "postgres";
        PGDATABASE = "kept";
        KEPT_DB_OWNER_PASSWORD_FILE = "${ownerDir}/kept_owner";
        KEPT_DB_APP_PASSWORD_FILE = "${configDir}/database/kept_app";
        KEPT_DB_AUTH_PASSWORD_FILE = "${configDir}/database/kept_auth";
        KEPT_DB_SYSTEM_PASSWORD_FILE = "${configDir}/database/kept_system";
      };
      script = "${lib.getExe keptPkg} bootstrap";
    };

    systemd.services.kept-migrate = mkIf cfg.database.createLocally {
      description = "Kept database migration";
      after = [ "kept-bootstrap.service" ];
      requires = [ "kept-bootstrap.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [ keptPkg ];
      serviceConfig = {
        Type = "oneshot";
        User = cfg.user;
        Group = cfg.group;
        StateDirectory = "kept";
        StateDirectoryMode = "0750";
      };
      environment = {
        KEPT_OWNER_DATABASE_URL = env.KEPT_OWNER_DATABASE_URL or "";
        KEPT_DB_OWNER_PASSWORD_FILE = "${ownerDir}/kept_owner";
      };
      script = "${lib.getExe keptPkg} migrate";
    };

    systemd.services.kept = {
      description = "Kept inventory server";
      after =
        [ "network.target" ]
        ++ lib.optionals cfg.database.createLocally [ "kept-migrate.service" "postgresql.service" ];
      requires = lib.optionals cfg.database.createLocally [ "kept-migrate.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [ keptPkg ];
      serviceConfig = {
        ExecStart = "${keptPkg}/bin/kept-server";
        User = cfg.user;
        Group = cfg.group;
        StateDirectory = "kept";
        StateDirectoryMode = "0750";
        Restart = "on-failure";
        RestartSec = "5s";
        EnvironmentFile = lib.optionals (cfg.environmentFile != null) [ cfg.environmentFile ];
        # Basic sandboxing; Kept needs no privilege beyond its state dir.
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "full";
        ProtectHome = true;
      };
      environment = env;
    };
  };
}
