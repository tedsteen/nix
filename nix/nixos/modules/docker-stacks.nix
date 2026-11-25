{ config, lib, utils, ... }:
with lib;

{
  options.services.dockerStack = {
    stacks = mkOption {
      type = types.attrsOf (types.submodule ({ ... }: {
        options = {
          path = mkOption {
            type = types.path;
            description = "Path to the stack directory.";
          };

          env = mkOption {
            type = types.attrsOf types.singleLineStr;
            default = { };
            description = "Environment variables written to the stack's env file.";
          };

          requiredMounts = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [ "/mnt/media" ];
            description = ''
              Mount points the stack needs. The stack is then started and stopped by
              docker-stack-<name>.service, only while these are mounted.
            '';
          };
        };
      }));
      default = { };
      description = "Compose stacks to configure, keyed by stack name.";
    };
  };

  config =
    let
      stackRoot = "/etc/docker-stacks";
      composeCommand = name:
        "docker compose --env-file ${escapeShellArg "${stackRoot}/${name}.env"} --project-name ${escapeShellArg name} -f ${escapeShellArg "${stackRoot}/${name}/docker-compose.yaml"}";
    in
    {
      environment.etc = listToAttrs (concatLists (mapAttrsToList (name: { path, env, ... }: [
        (nameValuePair "docker-stacks/${name}" { source = path; })
        (nameValuePair "docker-stacks/${name}.env" {
          text = generators.toKeyValue {
            mkKeyValue = flip generators.mkKeyValueDefault "=" {
              mkValueString = value: "'${replaceStrings [ "'" ] [ "\\'" ] value}'";
            };
          } env;
        })
      ]) config.services.dockerStack.stacks));

      # Docker can't wait for mounts per container. Stopping the stack here on shutdown
      # also means `restart: unless-stopped` won't bring it back before the mounts.
      systemd.services = mapAttrs' (name: { requiredMounts, ... }:
        let mountUnits = map (path: "${utils.escapeSystemdPath path}.mount") requiredMounts; in
        nameValuePair "docker-stack-${name}" {
          description = "Docker Compose stack ${name}";
          requires = [ "docker.service" ];
          bindsTo = mountUnits;
          after = [ "docker.service" ] ++ mountUnits;
          wantedBy = [ "multi-user.target" ] ++ mountUnits;
          # Deploys go through dcs-${name}-deploy; don't bounce the stack on a rebuild.
          restartIfChanged = false;
          path = [ config.virtualisation.docker.package ];
          script = ''
            if [ -z "$(${composeCommand name} ps --all --quiet)" ]; then
              echo "Not deployed yet, run dcs-${name}-deploy"
              exit 0
            fi
            ${composeCommand name} start
          '';
          preStop = "${composeCommand name} stop";
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
        }
      ) (filterAttrs (_: stack: stack.requiredMounts != [ ]) config.services.dockerStack.stacks);

      programs.zsh.shellAliases = listToAttrs (concatLists (mapAttrsToList (name: _:
        let command = composeCommand name; stackAlias = "dcs-${name}"; in
        [
          # Keep the main stack commands as aliases so zsh can reuse docker
          # compose completion for subcommands and arguments.
          (nameValuePair stackAlias command)
          (nameValuePair "${stackAlias}-deploy" "${command} up --build --remove-orphans -d")
        ]
      ) config.services.dockerStack.stacks));
    };
}
