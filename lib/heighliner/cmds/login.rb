# frozen_string_literal: true

module Heighliner
  module Cmds
    class Login < Cli
      passthrough_args

      def usage
        <<~EOS
          Executes a command on the application docker container. With no command you get a login shell.

          One argument is run by \`sh -c\` inside the container, so \`&&\`, \`;\`, pipes and \`VAR=x\` work there.
          Several arguments are run as they are through \`env\` (so leading \`VAR=x\` works), with no shell in
          between. Either way, everything from the first word that is not a flag belongs to the command: its
          flags are not read by heighliner. \`--\` ends heighliner's flags explicitly, if you want the boundary
          spelled out.

          USAGE: heighliner login
                 heighliner login 'cd spec && RAILS_ENV=test bundle exec rspec'
                 heighliner login bundle exec rspec -fd spec/models
                 heighliner -v login -- bundle exec rspec -v
        EOS
      end

      def execute(_opts)
        ensure_setup
        exec_in_app(ARGV)
      end
    end
  end
end
