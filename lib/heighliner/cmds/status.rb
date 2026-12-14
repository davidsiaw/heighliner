# frozen_string_literal: true

require 'json'
require 'time'
require 'heighliner/cmds/status_text'

module Heighliner
  module Cmds
    class Status < Cli
      include StatusText

      option :json, 'Print the status as JSON', short: :none

      option :wait_ready,
             'Wait until the app is up (exit 0), a container has died (exit 1) or the timeout passes (exit 2)',
             short: :none

      option :timeout, 'Seconds --wait-ready waits for', type: :integer, default: 600, short: :none

      # A container that stopped this long before --wait-ready began is left
      # over from an earlier run: `up` replaces it, so it is not a failure yet.
      STALE_SECONDS = 30
      POLL_SECONDS = 2

      def execute(opts)
        ensure_env

        code = 0
        if opts[:wait_ready]
          code, result, dead = wait_ready(opts[:timeout] || 600)
        else
          result = report
        end

        puts opts[:json] ? JSON.pretty_generate(result) : human(result)
        if dead
          warn "#{dead} is not running. Its last log lines:"
          warn container_log_tail(dead, 50)
        end
        exit code unless code.zero?
      end

      # Returns [exit code, report, name of the dead container or nil].
      def wait_ready(timeout)
        started = now
        loop do
          result = report
          dead = dead_container(result, since: started - STALE_SECONDS)
          return [1, result, dead] if dead
          return [0, result, nil] if ready?(result)

          if now - started >= timeout
            dead = dead_container(result)
            return dead ? [1, result, dead] : [2, result, nil]
          end

          sleep POLL_SECONDS
        end
      end

      def report
        {
          env: envname,
          branch: branch,
          work_dir: Config.work_dir,
          url: "http://#{envname}.#{http_suffix}",
          session: { present: File.exist?(session_file) },
          app: app_entry,
          db: db_present? ? container_entry(db_container_name) : nil,
          services: services.map { |s| { name: s.name.to_s, **container_entry(s.shared_name) } },
          shared: shared_entry,
          snapshots: snapshots,
          attach_mounts: Config.steerfile.attach_mounts
        }
      end

      private

      def now
        Time.now
      end

      def ready?(result)
        result[:app][:running] && (server_type != :http || !result[:app][:http].nil?)
      end

      # The first of app, db and services whose container exists but is not
      # running; with since:, only one that stopped at or after that time.
      def dead_container(result, since: nil)
        entries = [result[:app], result[:db], *result[:services]].compact
        dead = entries.find do |e|
          e[:exists] && !e[:running] && (since.nil? || finished_at(e) >= since)
        end
        dead && dead[:container]
      end

      def container_entry(name)
        state = container_state(name)
        entry = { container: name, exists: !state.nil?, running: state ? state['Running'] == true : false }
        entry.merge!(exit_code: state['ExitCode'], finished_at: state['FinishedAt']) if state && !entry[:running]
        entry
      end

      def app_entry
        entry = container_entry(app_container_name)
        entry[:http] = probe_http if entry[:running] && server_type == :http
        entry
      end

      def finished_at(entry)
        Time.iso8601(entry[:finished_at].to_s)
      rescue ArgumentError
        Time.at(0)
      end

      def shared_entry
        names = Config.config[:shared_names]
        %i[nginx dns chrome].to_h { |k| [k, container_state(names[k])&.dig('Running') == true] }
      end

      def branch
        current_branch
      rescue Heighliner::Error
        nil
      end

      # Reads the directory without db_image_path, which would create it.
      def snapshots
        return [] if branch.nil?

        Dir.glob("#{current_branch_db_image_dir}/*.tar.bz").map { |f| File.basename(f, '.tar.bz') }.sort
      end
    end
  end
end
