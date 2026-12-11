# frozen_string_literal: true

module Heighliner
  module Cmds
    # The help text and human-readable output of `heighliner status`. The
    # --json form is the report itself.
    module StatusText
      def usage
        <<~USAGE
          Shows what is running for this environment and whether it is healthy: the app, database and service containers, the shared containers, the database snapshots of the current branch and the attach mounts. It starts, stops and creates nothing.

          With \`--wait-ready\` it waits until the app is running and, for an http app, answers HTTP (exit 0); until the app, database or a service has a container that died (exit 1, with its last log lines on stderr); or until the timeout passes (exit 2). Containers that were already stopped when the wait began are given until the timeout to be replaced.

          USAGE: heighliner status
                 heighliner status --json
                 heighliner status --wait-ready --timeout 300 --json
        USAGE
      end

      private

      def human(result)
        [
          "env:       #{result[:env]} (branch #{result[:branch] || 'unknown'})",
          "work dir:  #{result[:work_dir]}",
          "url:       #{result[:url]}",
          "session:   #{result[:session][:present] ? 'present' : 'none'}",
          "app:       #{human_container(result[:app])}",
          *(result[:db] ? ["db:        #{human_container(result[:db])}"] : []),
          *result[:services].map { |s| "#{"#{s[:name]}:".ljust(10)} #{human_container(s)}" },
          "shared:    #{result[:shared].map { |k, v| "#{k} #{v ? 'running' : 'not running'}" }.join(', ')}",
          "snapshots: #{human_list(result[:snapshots])}",
          "attach mounts: #{human_list(result[:attach_mounts].map { |from, to| "#{from} -> #{to}" })}"
        ].join("\n")
      end

      def human_list(items)
        items.empty? ? 'none' : items.join(', ')
      end

      def human_container(entry)
        text = "#{entry[:container]} #{container_word(entry)}"
        text += ", HTTP #{entry[:http] || 'not answering'}" if entry.key?(:http)
        text
      end

      def container_word(entry)
        return 'does not exist' unless entry[:exists]
        return 'running' if entry[:running]

        "not running (exit code #{entry[:exit_code]})"
      end
    end
  end
end
