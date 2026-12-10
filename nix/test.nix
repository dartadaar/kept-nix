{ pkgs, version, ... }:

# NixOS VM test: boots a machine with services.kept enabled and asserts the
# full startup lifecycle works — PostgreSQL 18 + pgvector, the `kept bootstrap`
# step (roles + extensions + passwords), `kept migrate`, and the web server.
#
#   nix build .#checks.x86_64-linux.vm-test
#
pkgs.testers.nixosTest {
  name = "kept";

  nodes.machine = { pkgs, ... }: {
    imports = [ ./module.nix ];

    environment.systemPackages = [ pkgs.curl ];

    services.kept = {
      enable = true;
      publicUrl = "http://kept.test:8080";
      settings = {
        # Log pretty so failures are easy to read in the journal.
        KEPT_LOG_FORMAT = "pretty";
      };
    };
  };

  testScript = ''
    machine.wait_for_unit("postgresql.service")
    # Node startup (the full CLI + native addons) is slow under emulated CPUs,
    # so allow generous time for bootstrap -> migrate -> server.
    machine.wait_for_unit("kept.service", timeout=2400)

    # The one-shot bootstrap and migrate steps must have succeeded first.
    for unit in ["kept-bootstrap.service", "kept-migrate.service"]:
        result = machine.succeed(f"systemctl show {unit} -p Result --value").strip()
        assert result == "success", f"{unit} exited with {result!r}"

    machine.wait_for_open_port(8080)

    # The server reports its version and readiness.
    version = machine.succeed("curl -fsS http://127.0.0.1:8080/version")
    assert "${version}" in version, f"unexpected /version: {version}"
    machine.succeed("curl -fsS http://127.0.0.1:8080/readyz")

    # The web UI is served.
    machine.succeed("curl -fsS http://127.0.0.1:8080/ | grep -q '<title>Kept</title>'")

    # Bootstrap created the four logins and the extensions.
    roles = machine.succeed(
      "sudo -u postgres ${pkgs.postgresql_18}/bin/psql -tAc \"SELECT rolname FROM pg_roles WHERE rolname LIKE 'kept_%' ORDER BY 1\""
    )
    for r in ["kept_app", "kept_auth", "kept_owner", "kept_system"]:
        assert r in roles, f"missing role {r}: {roles}"

    exts = machine.succeed(
      "sudo -u postgres ${pkgs.postgresql_18}/bin/psql -tAc \"SELECT extname FROM pg_extension ORDER BY 1\" kept"
    )
    for e in ["pg_trgm", "unaccent", "vector"]:
        assert e in exts, f"missing extension {e}: {exts}"
  '';
}
