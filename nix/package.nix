{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchPnpmDeps,
  pnpmConfigHook,
  nodejs_24,
  pnpm_11,
  makeWrapper,
  restic,
  postgresql_18,
  openssh,
  cacert,
}: let
  pnpm = pnpm_11;

  version = "1.14.12";

  # System tools Kept shells out to at runtime (mirrors the Dockerfile's `os`
  # stage): restic for backups, the PostgreSQL 18 client for pg_dump/pg_restore,
  # and ssh for restic's SFTP transport.
  runtimeBinPath = lib.makeBinPath [
    restic
    postgresql_18
    openssh
  ];
in
  stdenv.mkDerivation (finalAttrs: {
    pname = "kept";
    inherit version;

    src = fetchFromGitHub {
      owner = "keptinventory";
      repo = "kept";
      rev = "v${version}";
      hash = "sha256-sIgdfNdiKY+arpQBvfyU1pfcS+ailfF/sC8FSGTyVFQ=";
    };

    nativeBuildInputs = [
      nodejs_24
      pnpm
      pnpmConfigHook
      makeWrapper
    ];

    pnpmDeps = fetchPnpmDeps {
      inherit (finalAttrs) pname version src;
      inherit pnpm;
      fetcherVersion = 5;
      hash = "sha256-G6pJMOq6q0EDxNXDyLCzeghejJ37lgx5tgClJFb9M1Y=";
    };

    # NOTE: no autoPatchelfHook here. The native addons (sharp, @napi-rs/canvas,
    # @myriaddreamin/typst-ts-node-compiler) are dlopen'd into Node, which already
    # links libstdc++/libgcc_s/glibc, so their needs resolve from the host
    # process; sharp's .node reaches its bundled libvips via an $ORIGIN-relative
    # RPATH through an optional-dep symlink that survives the copied pnpm layout.
    # autoPatchelf would rewrite that RPATH and patchelf corrupts the 18 MB
    # libvips-cpp.so, causing a segfault in its constructor.

    # Build order mirrors the Dockerfile: shared -> mcp -> server -> web. The web
    # build reads KEPT_VERSION (vite `define`) so the client reports the real
    # version. The server build converts the report fonts and chmods the CLI.
    buildPhase = ''
      runHook preBuild
      export HOME="$TMPDIR"
      pnpm --filter @kept/shared build
      pnpm --filter @kept/mcp build
      pnpm --filter @kept/server build
      KEPT_VERSION="${version}" pnpm --filter @kept/web build

      # Apply each workspace package's publishConfig the way a publish would, so
      # runtime `import ... from '@kept/shared'`/`'@kept/mcp'` resolves to dist/
      # rather than src/. Drop drizzle-kit's generation snapshots (~30 MB).
      node -e '
        const fs = require("node:fs");
        for (const file of ["packages/shared/package.json", "packages/mcp/package.json"]) {
          const pkg = JSON.parse(fs.readFileSync(file, "utf8"));
          Object.assign(pkg, pkg.publishConfig);
          delete pkg.publishConfig;
          delete pkg.devDependencies;
          fs.writeFileSync(file, JSON.stringify(pkg, null, 2) + "\n");
        }
      '
      find apps/server/migrations/meta -name '*_snapshot.json' -delete 2>/dev/null || true
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      local libdir="$out/lib/kept"
      mkdir -p "$libdir/apps/server" "$libdir/apps/web" "$libdir/packages/shared" "$libdir/packages/mcp"

      # Preserve the pnpm layout (root node_modules/.pnpm store plus the per-
      # package symlinks) so the workspace links from apps/server to
      # packages/{shared,mcp} keep resolving at runtime.
      cp -r node_modules "$libdir/node_modules"
      for pkg in apps/server packages/shared packages/mcp; do
        if [ -d "$pkg/node_modules" ]; then
          cp -r "$pkg/node_modules" "$libdir/$pkg/node_modules"
        fi
      done
      # Drop dangling workspace symlinks for packages we don't ship (@kept/docs,
      # @kept/web): nothing resolves through them at runtime, and stdenv's
      # noBrokenSymlinks check refuses the output otherwise.
      find "$libdir/node_modules" -xtype l -delete

      cp package.json "$libdir/"
      cp apps/server/package.json "$libdir/apps/server/"
      cp -r apps/server/dist "$libdir/apps/server/dist"
      cp -r apps/server/assets "$libdir/apps/server/assets"
      cp -r apps/server/migrations "$libdir/apps/server/migrations"
      cp packages/shared/package.json "$libdir/packages/shared/"
      cp -r packages/shared/dist "$libdir/packages/shared/dist"
      cp packages/mcp/package.json "$libdir/packages/mcp/"
      cp -r packages/mcp/dist "$libdir/packages/mcp/dist"
      cp -r apps/web/dist "$libdir/apps/web/dist"
      cp LICENSE "$libdir/LICENSE"

      # Operator CLI: `kept bootstrap`, `kept migrate`, `kept admin …`, …
      makeWrapper "${lib.getExe nodejs_24}" "$out/bin/kept" \
        --add-flags "$libdir/apps/server/dist/cli/index.js" \
        --prefix PATH : "${runtimeBinPath}" \
        --set-default KEPT_VERSION "${version}" \
        --set-default KEPT_REVISION "v${version}" \
        --set-default KEPT_RESTIC_BIN "${lib.getExe restic}" \
        --set-default SSL_CERT_FILE "${cacert}/etc/ssl/certs/ca-bundle.crt"

      # HTTP server entrypoint, mirroring the image ENTRYPOINT's `--import` preload.
      makeWrapper "${lib.getExe nodejs_24}" "$out/bin/kept-server" \
        --add-flags "--import" \
        --add-flags "$libdir/apps/server/dist/observability/tracing.js" \
        --add-flags "$libdir/apps/server/dist/main.js" \
        --prefix PATH : "${runtimeBinPath}" \
        --set-default KEPT_VERSION "${version}" \
        --set-default KEPT_REVISION "v${version}" \
        --set-default KEPT_RESTIC_BIN "${lib.getExe restic}" \
        --set-default SSL_CERT_FILE "${cacert}/etc/ssl/certs/ca-bundle.crt"

      runHook postInstall
    '';

    meta = {
      description = "Self-hosted, open-source inventory of everything you own and where it is";
      homepage = "https://keptinventory.info/";
      license = lib.licenses.agpl3Only;
      mainProgram = "kept";
      maintainers = [
        {
          name = "dartadaar";
          github = "dartadaar";
        }
      ];
      platforms = lib.platforms.linux;
    };
  })
