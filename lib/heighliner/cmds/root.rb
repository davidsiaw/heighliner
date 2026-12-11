# frozen_string_literal: true

module Heighliner
  module Cmds
    class Root < Cli
      passthrough_args

      def usage
        <<~USAGE
          Executes a command on the application docker container as the root user. Arguments are handled
          as in \`heighliner login\`.

          USAGE: heighliner root
                 heighliner root 'apk add curl && curl -sI localhost:3000'
                 heighliner root ls -la /srv
        USAGE
      end

      def execute(_opts)
        ensure_setup
        exec_in_app(ARGV, user: 'root')
      end
    end
  end
end
