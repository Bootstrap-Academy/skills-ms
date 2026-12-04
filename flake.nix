{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    poetry2nix.url = "github:nix-community/poetry2nix";
  };

  outputs = {
    self,
    nixpkgs,
    poetry2nix,
    ...
  }: let
    defaultSystems = [
      "x86_64-linux"
      "x86_64-darwin"
      "aarch64-linux"
      "aarch64-darwin"
    ];
    eachDefaultSystem = f:
      builtins.listToAttrs (map (system: {
          name = system;
          value = f system;
        })
        defaultSystems);
  in {
    packages = eachDefaultSystem (system: let
      # poetry2nix maps over the whole python package set; aliases of removed packages would throw there.
      pkgs = import nixpkgs {
        inherit system;
        config.allowAliases = false;
      };
      # poetry2nix is unmaintained; nix/poetry2nix-compat.patch keeps it working with current nixpkgs (see the patch header).
      poetry2nixSource = pkgs.applyPatches {
        name = "poetry2nix-compat";
        src = poetry2nix;
        patches = [./nix/poetry2nix-compat.patch];
      };
      inherit (import poetry2nixSource {inherit pkgs;}) mkPoetryApplication defaultPoetryOverrides;
    in {
      default = mkPoetryApplication {
        projectDir = ./.;
        python = pkgs.python311;
        doCheck = false;
        preferWheels = true;
        overrides = defaultPoetryOverrides.extend (self: super: {
          frozenlist = super.frozenlist.overridePythonAttrs (old: {
            buildInputs = (old.buildInputs or []) ++ [super.expandvars];
          });
        });
      };

      courses = ./config/courses;
      tracks = ./config/tracks;
    });

    nixosModules.default = {
      config,
      lib,
      pkgs,
      ...
    }: let
      settingsFormat = pkgs.formats.keyValue {};
    in {
      options.academy.backend.skills = with lib; {
        enable = mkEnableOption "Bootstrap Academy Skills Microservice";
        environmentFiles = mkOption {
          type = types.listOf types.path;
        };
        settings = mkOption {
          inherit (settingsFormat) type;
        };
        sweepDeletedUsers = {
          enable = mkEnableOption "periodic deletion of data belonging to deleted users";
          interval = mkOption {
            type = types.str;
            default = "daily";
          };
          randomizedDelay = mkOption {
            type = types.str;
            default = "5m";
          };
        };
      };

      config = let
        cfg = config.academy.backend.skills;
      in
        lib.mkIf cfg.enable {
          systemd.services = {
            academy-skills = {
              wantedBy = ["multi-user.target"];
              serviceConfig = {
                User = "academy-skills";
                Group = "academy-skills";
                DynamicUser = true;
                EnvironmentFile = cfg.environmentFiles ++ [(settingsFormat.generate "config" cfg.settings)];
              };
              preStart = ''
                cd ${lib.fileset.toSource {
                  root = ./.;
                  fileset = lib.fileset.unions [
                    ./alembic
                    ./alembic.ini
                  ];
                }}
                ${self.packages.${pkgs.system}.default}/bin/alembic upgrade head
              '';
              script = ''
                ${self.packages.${pkgs.system}.default}/bin/api
              '';
            };

            academy-skills-sweep-deleted-users = lib.mkIf cfg.sweepDeletedUsers.enable {
              serviceConfig = {
                Type = "oneshot";
                User = "academy-skills";
                Group = "academy-skills";
                DynamicUser = true;
                EnvironmentFile = cfg.environmentFiles ++ [(settingsFormat.generate "config" cfg.settings)];
              };
              script = ''
                ${self.packages.${pkgs.system}.default}/bin/sweep-deleted-users
              '';
            };
          };

          systemd.timers.academy-skills-sweep-deleted-users = lib.mkIf cfg.sweepDeletedUsers.enable {
            wantedBy = ["timers.target"];
            timerConfig = {
              OnCalendar = cfg.sweepDeletedUsers.interval;
              RandomizedDelaySec = cfg.sweepDeletedUsers.randomizedDelay;
              Persistent = true;
            };
          };
        };
    };

    devShells = eachDefaultSystem (system: let
      pkgs = import nixpkgs {inherit system;};
    in {
      default = pkgs.mkShell {
        packages = with pkgs; [
          python311
          poetry
          poethepoet
          pyright
          python311.pkgs.greenlet
          yt-dlp
        ];
        shellHook = ''
          poe setup
          source .venv/bin/activate
        '';
      };
    });
  };
}
