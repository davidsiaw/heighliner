# frozen_string_literal: true

module Heighliner
  module Cmds
    class Logs < Cli
      option :tail,
             'Show only the last N lines',
             type: :integer, short: :none

      option :follow,
             'Keep following the log; --no-follow prints it and exits',
             default: true, short: :none

      def usage
        <<~EOS
          Shows a container's logs: the application's by default, or the database's (\`db\`) or a service's (its name in the Steerfile). Follows the log unless \`--no-follow\` is given.

          USAGE: heighliner logs
                 heighliner logs db --tail 50 --no-follow
                 heighliner logs redis
        EOS
      end

      def execute(opts)
        flags = []
        flags << '-f' if opts[:follow]
        flags += ['--tail', opts[:tail].to_s] if opts[:tail]
        exec('docker', 'logs', *flags, container_for(ARGV.first))
      end

      private

      def container_for(name)
        case name
        when nil, 'app' then app_container_name
        when 'db'
          raise Heighliner::Error, 'This Steerfile has no database.' unless db_present?

          db_container_name
        else
          service = services.find { |s| s.name.to_s == name }
          return service.shared_name if service

          valid = ['app', ('db' if db_present?), *services.map { |s| s.name.to_s }].compact
          raise Heighliner::Error, "Unknown container '#{name}'. Valid names: #{valid.join(', ')}"
        end
      end
    end
  end
end
