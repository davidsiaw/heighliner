# frozen_string_literal: true

require 'fileutils'

module Heighliner
  module Cmds
    class Up < Cli
      passthrough_args

      option :attach,
             'Bind mount the current source code directory in the app container',
             short: '-a'

      def usage
        <<~EOS
          Boots up the application in docker as defined in the \`Steerfile\` in its source code. Usually this will create two docker containers \`<ENV_NAME>-db\` and \`<ENV_NAME>-app\` running your database and application respectively.

          A backup of the default database is created and saved to \`~/.heighliner/<ENV_NAME>/<current_github_branch_name>/default.tar.bz\`. This can be restored at any time using the \`db_reset\` command.

          USAGE: heighliner up
        EOS
      end

      def execute(opts)
        ensure_setup
        setup_app
        setup_db

        if opts[:attach]
          attach_app
        else
          start_app
        end
      end

      def build_cmd
        platform_args = ''
        platform_args = "--platform=#{force_platform}" unless force_platform.empty?
        build_args = docker_build_args.map { |k, v| "--build-arg #{k}=#{v}" }
        [
          'docker build',
          "-t heighliner:#{envname}-#{current_branch}",
          "-f #{tmp_dockerfile_name} #{Config.work_dir}",
          platform_args,
          build_args.join(' ').to_s
        ]
      end

      def setup_app
        Config.info_out.puts 'Setting up application'
        File.write(tmp_dockerfile_name, docker_file_contents)

        CommandRunner.run! Config.out, build_cmd.join("\n\t"), env_vars: {
          'DOCKER_BUILDKIT' => '1',
          'BUILDKIT_PROGRESS' => 'plain'
        }
        FileUtils.rm(tmp_dockerfile_name)
      end
    end
  end
end
