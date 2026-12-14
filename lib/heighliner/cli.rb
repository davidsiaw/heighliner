# frozen_string_literal: true

require 'erb'
require 'fileutils'
require 'json'
require 'optimist'
require 'open3'
require 'securerandom'
require 'shellwords'
require 'heighliner/command_runner'
require 'active_support/core_ext/object/blank'

module Heighliner
  # The commandline
  class Cli
    extend Heighliner::CliOptions

    # The certificate files Heighliner fetches, as extensions of the http
    # suffix: `<suffix>.chain.pem`, `<suffix>.crt`, `<suffix>.key`. These double
    # as the default 1Password field names, which is why `heighliner set
    # cert-1password-field` validates against this list.
    CERT_FILE_EXTS = %w[
      chain.pem
      crt
      key
    ].freeze

    attr_reader :use_steerfile

    def initialize
      @use_steerfile = true
    end

    def set_config
      # This is here for backwards compatibility since it can be used in Steerfiles.
      # It would be a good idea to deprecate this and make it more abstract.
      @work_dir = Config.work_dir
      @config_dir = Config.config_dir
      @config_file = Config.config_file
      @steerfile = Config.steerfile
      @config = Config.config
      @out = Config.out
      @info_out = Config.info_out

      @steerfile.validate! if @use_steerfile
    end

    # At first I did this in the constructor but the problem with that is Optimist
    # will parse the entire commandline for the first Cli command registered.
    # That means no matter what you call -h or --help on, it will always return the help
    # for the first subcommand. Fixed this by only running define_options when
    # a command is run. We can't just run the constructor at that point because
    # we need each Cli class to be constructed in the beginning so we can add their
    # usage text to the output of `heighliner -h`.
    def define_options(global_opts = [])
      # We can't just call usage within the options block because that actually shifts
      # the scope to Optimist::Parser. We can still reference variables but we can't
      # call instance methods of a Heighliner::Cli class.
      u = usage
      passthrough = self.class.passthrough_args?
      Optimist.options do
        banner u
        stop_on_unknown if passthrough

        global_opts.each { |o| opt(*o) }
      end
    end

    # The subcommand is the first word that is not a flag. Anything after it
    # belongs to the subcommand, even words that name other subcommands, as in
    # `login echo up`. Returns [subcommand or nil, the other arguments in order].
    def self.split_subcommand(argv)
      index = argv.index { |arg| !arg.start_with?('-') }
      return [nil, argv.dup] if index.nil?

      rest = argv.dup
      [rest.delete_at(index), rest]
    end

    def self.register(name, klass)
      @subcommands ||= {}
      @subcommands[name] = klass.new
    end

    def self.run_command(name, global_opts)
      cmd = @subcommands[name]
      opts = cmd.define_options(global_opts + cmd.class.options)

      # exe/heighliner has already removed the subcommand, and define_options
      # has removed the flags, so ARGV holds just the subcommand's own arguments.
      Heighliner::Config.load(Dir.pwd, use_steerfile: cmd.use_steerfile)

      # We do all this work in here instead of the exe/heighliner file because we
      # want -h options to output before we check if a Steerfile exists.
      # If we do it in exe/heighliner, people won't be able to check help messages
      # unless they create a Steerfile first.
      if opts[:quiet]
        Config.out = File.open(File::NULL, 'w')
        Config.info_out = File.open(File::NULL, 'w')
      elsif opts[:verbose] || Config.always_verbose?
        Config.out = $stderr
        Config.info_out = Heighliner::AfterDotter.new(dotter: Heighliner::Dotter.new)
      else
        Config.out = Heighliner::Dotter.new
        Config.info_out = Heighliner::AfterDotter.new(dotter: Config.out)
      end

      cmd.set_config

      cmd.execute(opts)
    end

    def self.all_subcommands_usage
      output = ''

      @subcommands.each do |name, klass|
        name_s = name.to_s

        output += "#{name_s}\n"
        output += name_s.gsub(/./, '-')
        output += "\n"
        output += klass.usage
        output += "\n\n"
      end

      output
    end

    def stop_app
      Config.info_out.puts 'Stopping application'
      killrm app_container_name
      stop_services
    end

    def start_services
      started = services.select do |service|
        Config.info_out.puts "Starting service: #{service.name}"
        run_if_dead(
          service.shared_name, service.start_docker_command
        )
      end
      settle_and_check(started.map { |s| [s.shared_name, 'Service'] })
    end

    def stop_services
      services.each do |service|
        Config.info_out.puts "Stopping service: #{service.name}"
        killrm service.shared_name
      end
    end

    private

    def ensure_db_volume
      create_if_volume_not_exist db_volume_name
    end

    # fresh: true rebuilds the database even if the volume already holds one
    # (db_reset_hard). Without it, an existing volume is never deleted: a branch
    # with no snapshot yet adopts the current data as its default instead.
    def setup_db(fresh: false)
      volume_existed = volume_exists?(db_volume_name)
      ensure_db_volume
      start_db
      return if File.exist?(default_db_image)
      return unless db_present?

      if volume_existed && !fresh
        Config.info_out.puts "No default snapshot for branch '#{current_branch}': " \
                             "keeping the existing database and saving it as this branch's default"
        save_db('default')
        return
      end

      provision_db
    end

    def provision_db
      # Some databases keep state around, best to clean it.
      stop_db
      delete_db_volume
      start_db

      Config.info_out.puts 'Provisioning database'
      killrm "#{envname}-apptemp"
      CommandRunner.run! Config.out, "docker run -ti
        --rm
        --name #{envname}-apptemp
        --network #{Config.config[:networkname]}
        #{app_params}
        heighliner:#{envname}-#{current_branch} #{db_reset_command}"

      save_db('default')
    end

    # Writes to a .partial file and renames it into place, so a failed snapshot
    # never replaces a good one, and always restarts the database it stopped.
    def save_db(name)
      return unless db_present?

      target = db_image_path(name)
      partial = "#{target}.partial"
      killrm db_container_name
      save_db_state_from container: db_volume_name, to_file: partial
      File.rename(partial, target)
    ensure
      if partial
        FileUtils.rm_f(partial)
        start_db
      end
    end

    def load_db(name)
      return unless db_present?

      check_db_image_exists(name)
      killrm db_container_name
      CommandRunner.run Config.out, "docker volume rm #{db_volume_name}"
      delete_db_volume
      create_if_volume_not_exist db_volume_name
      load_db_state_from file: db_image_path(name), to_container: db_volume_name
      start_db
    end

    def check_db_image_exists(name)
      return if File.exist?(db_image_path(name))

      Optimist.die 'No saved state exists with that name'
    end

    def save_db_state_from(container:, to_file:)
      Config.info_out.puts 'Saving database state'
      File.write(to_file, '')
      CommandRunner.run! Config.out, "docker run --rm
        -v #{container}:#{db_data_directory}
        -v #{host_path(to_file)}:#{to_file}
        ruby:alpine
        tar cvjf #{to_file} #{db_data_directory}"
    end

    def load_db_state_from(file:, to_container:)
      Config.info_out.puts 'Loading database state'
      CommandRunner.run Config.out, "docker run --rm
        -v #{to_container}:#{db_data_directory}
        -v #{host_path(file)}:#{file}
        ruby:alpine
        tar xvjf #{file} -C #{db_data_directory}
          --strip #{db_data_directory.scan(%r{/}).count}"
    end

    def stop_db
      return unless db_present?

      Config.info_out.puts 'Stopping database'
      killrm db_container_name
    end

    def start_db
      return unless db_present?

      Config.info_out.puts 'Starting up database'
      run_if_dead db_container_name, "docker run -d
        -p #{db_port}:#{db_expose}
        -v #{db_volume_name}:#{db_data_directory}
        --name #{db_container_name}
        --network #{network_name}
        #{db_params}
        #{db_image}
        #{db_commands}"
      if db_waitscript.nil?
        settle_and_check([[db_container_name, 'Database']])
      else
        wait_for_db
      end
    end

    # A waitscript can give up and still exit 0, and a container can die a
    # moment after `docker run -d` returns, so look at the container itself.
    def ensure_running!(container, kind)
      return unless container_dead?(container)

      raise Heighliner::Error,
            "#{kind} container #{container} is not running. Its last log lines:\n" \
            "#{container_log_tail(container, 50)}"
    end

    # Watches freshly started containers for a short while, so one that dies
    # at once is caught. containers: [[name, kind], ...]
    def settle_and_check(containers, seconds: 2, interval: 0.5)
      return if containers.empty?

      (seconds / interval).ceil.times do
        containers.each { |name, kind| ensure_running!(name, kind) }
        sleep interval
      end
      containers.each { |name, kind| ensure_running!(name, kind) }
    end

    def container_log_tail(container, lines)
      out, _status = Open3.capture2e('docker', 'logs', '--tail', lines.to_s, container)
      out
    end

    def delete_db_volume
      CommandRunner.run Config.out, "docker volume rm #{db_volume_name}"
    end

    def current_branch_db_image_dir
      "#{Config.config_dir}/databases/#{envname}/#{current_branch}"
    end

    def db_image_path(name)
      if name.start_with?('./')
        path = "#{home_dir_loc}/#{name.sub('./', '')}"
        Config.info_out.puts "Database image path is: #{path}"
        return path
      end
      FileUtils.mkdir_p current_branch_db_image_dir
      "#{current_branch_db_image_dir}/#{name}.tar.bz"
    end

    def default_db_image
      db_image_path('default')
    end

    # Runs a command in the app container. The command is handed to docker as
    # an argv, so nothing is parsed by a shell outside the container: one
    # argument is a script for `sh -c` inside it, several are run through `env`
    # so that a leading VAR=x still works.
    def exec_in_app(args, user: nil)
      if container_dead?(app_container_name)
        raise Heighliner::Error,
              "App container #{app_container_name} is not running. Start it with 'heighliner -av up'."
      end

      flags = $stdin.tty? ? ['-ti'] : ['-i']
      flags += ['--user', user] if user
      command = container_command(args, none: ['sh'], several: ['env'])
      exec('docker', 'exec', *flags, app_container_name, *command)
    end

    # The rule login, root and attach share for turning the user's words into
    # the container's argv: one argument is a script for `sh -c`, several are
    # run as they are (after `several`), none gives `none`.
    def container_command(args, none:, several: [])
      case args.length
      when 0 then none
      when 1 then ['sh', '-c', args.first]
      else several + args
      end
    end

    # Whoever last started this env's app container owns it, recorded as a
    # token in this file. An attached session whose container was replaced by a
    # later `up` sees someone else's token and leaves the services alone, rather
    # than stopping the ones the new session is using.
    def session_file
      "#{Config.config_dir}/#{envname}.session"
    end

    def claim_session
      token = SecureRandom.hex(8)
      File.write(session_file, token)
      token
    end

    def session_owned?(token)
      File.exist?(session_file) && File.read(session_file) == token
    end

    def attach_app
      # Claim before killing the old container: it is the kill that wakes the
      # old session up, and by then it must see that it has been replaced.
      session = claim_session
      killrm app_container_name
      start_services

      puts 'Attaching to app...'
      announce_attach_mounts

      argv = [
        'docker', 'run', '-ti',
        '--name', app_container_name,
        '--network', network_name,
        '--dns', ip_of_container(Config.config[:shared_names][:dns]),
        '--dns-search', http_suffix,
        '-p', "#{app_port}:#{app_expose}",
        '-e', "DEV_APPLICATION_HOST=#{envname}.#{http_suffix}",
        '-e', "VIRTUAL_HOST=#{envname}.#{http_suffix}",
        '-e', "VIRTUAL_PORT=#{app_expose}",
        *attach_mount_volumes,
        *Shellwords.split(app_params),
        "heighliner:#{envname}-#{current_branch}",
        *container_command(ARGV || [], none: [])
      ]

      puts Shellwords.join(argv)
      system(*argv)
    ensure
      release_session(session) if session
    end

    def attach_mount_volumes
      Config.steerfile.attach_mounts.flat_map { |from, to| ['-v', "#{Config.work_dir}/#{from}:#{to}"] }
    end

    # A single-file bind mount follows the file's inode, so a tool that
    # replaces the file (bundler, sed -i, editors saving via rename) leaves the
    # container seeing the old, deleted copy.
    def announce_attach_mounts
      mounts = Config.steerfile.attach_mounts
      return if mounts.empty?

      files = mounts.select { |from, _to| File.file?("#{Config.work_dir}/#{from}") }.map(&:first)
      list = mounts.map { |from, to| "./#{from} -> #{to}#{' (file)' if files.include?(from)}" }
      Config.info_out.puts "Attach mounts: #{list.join(', ')}"
      files.each do |from|
        Config.info_out.puts "Warning: attach mount #{from} is a single file. Tools that replace it " \
                             '(bundler, sed -i) leave the container seeing the old copy; mount its ' \
                             'directory instead, or restart after such edits.'
      end
    end

    # Also runs when the session is killed (TERM from spice, HUP from a closed
    # terminal), in which case the app container is still running: take it down
    # too, so that once this process has gone the app is really gone.
    def release_session(token)
      unless session_owned?(token)
        Config.out.puts 'Another session has taken over this environment; leaving its services alone.'
        return
      end

      killrm app_container_name
      stop_services
      FileUtils.rm_f(session_file)
      Config.out.puts 'Cleaning up...'
    end

    def start_app
      claim_session
      killrm app_container_name
      start_services

      Config.info_out.puts 'Starting up application'
      CommandRunner.run! Config.out, "docker run -d
        --name #{app_container_name}
        --network #{network_name}
        --dns #{ip_of_container(Config.config[:shared_names][:dns])}
        --dns-search #{http_suffix}
        -p #{app_port}:#{app_expose}
        -e DEV_APPLICATION_HOST=#{envname}.#{http_suffix}
        -e VIRTUAL_HOST=#{envname}.#{http_suffix}
        -e VIRTUAL_PORT=#{app_expose}
        #{app_params}
        heighliner:#{envname}-#{current_branch}"
      wait_for_app
    end

    def tmp_waitscript_name
      "#{Config.config_dir}/#{envname}-dbwaitscript"
    end

    def tmp_dockerfile_name
      "#{Config.config_dir}/#{envname}-dockerfile"
    end

    def tmp_db_waiter
      "#{envname}-dbwait"
    end

    def tmp_file_container
      "#{envname}-tmpfiles"
    end

    def tmp_file_volume
      "#{envname}-tmpfiles-vol"
    end

    def run_blocking_script(image, params, script, &block)
      killrm tmp_db_waiter
      killrm tmp_file_container

      create_if_volume_not_exist tmp_file_volume

      CommandRunner.run! Config.out, "docker create
        -v #{tmp_file_volume}:/tmpvol
        --name #{tmp_file_container} alpine"

      File.write(tmp_waitscript_name, script)

      CommandRunner.run! Config.out, "docker cp
        #{tmp_waitscript_name}
        #{tmp_file_container}:/tmpvol/wait.sh"

      CommandRunner.run!(
        Config.out,
        "docker run --rm -ti
          --name #{tmp_db_waiter}
          --network #{network_name}
          -v #{tmp_file_volume}:/tmpvol
          #{params}
          #{image} sh /tmpvol/wait.sh",
        &block
      )
    ensure
      killrm tmp_file_container
      FileUtils.rm(tmp_waitscript_name)
    end

    def wait_for_app
      return unless server_type == :http

      Config.info_out.puts 'Waiting for server to start...'

      http_code_extractor = "curl -s -o /dev/null -I -w \"\%<http_code>s\" http://#{app_container_name}:#{app_expose}"
      unreachable_test = "#{http_code_extractor} | grep -q 000"

      # This waitscript runs until curl returns a non-unreachable status code
      # and then checks to see if its 200. If its not, it will raise an error.
      wait_script = <<-SCRIPT
        apk update
        apk add curl
        while #{unreachable_test}; do
            echo 'o'
            sleep 1
        done
        echo '#{http_code_extractor}'
        echo $(#{http_code_extractor})
        if [ "$(#{http_code_extractor})" != "200" ]; then
          echo $(#{http_code_extractor})
        else
          echo '!'
        fi
      SCRIPT
      run_blocking_script('alpine', '', wait_script) do |line|
        # This script gets run every line that gets output.
        # The '!' exclamation mark means success
        # Three numbers means a status code has been returned
        # If curl returns an error status the script will cut out and
        # the app container died error will be displayed.
        raise Heighliner::Error, "Failed with HTTP status: #{line}" if line =~ /^[0-9]{3}$/ && line != '200'

        if line != '!' && container_dead?(app_container_name)
          raise Heighliner::Error,
                'App container died. Run `heighliner logs` to see why.'
        end
      end

      Config.info_out.puts 'Started successfully!'
    end

    # Asks the app over the docker network, as nginx would. Busybox wget
    # prints the response headers with -S, also for an error status. The last
    # status line wins, so a followed redirect reports where it ended up.
    # nil when nothing answers.
    def probe_http
      out, _status = Open3.capture2e(
        'docker', 'run', '--rm', '--network', network_name, 'alpine',
        'wget', '-q', '-S', '-T', '5', '-O', '/dev/null', "http://#{app_container_name}:#{app_expose}"
      )
      code = out.scan(%r{HTTP/\d(?:\.\d)?\s+(\d{3})}).last
      code && code.first.to_i
    end

    def wait_for_db
      return unless db_present?

      Config.info_out.puts 'Waiting for database to start...'
      run_blocking_script(db_image, db_waitscript_params, db_waitscript)
      ensure_running!(db_container_name, 'Database')
      Config.info_out.puts 'Started.'
    end

    def network_name
      Config.config[:networkname]
    end

    def services
      @services ||= Config.steerfile.services.map { |name, info| Service.new(envname, name, info) }
    end

    def force_platform
      Config.steerfile.platform || ''
    end

    def db_port
      Config.config[:envs][envname][:db_port]
    end

    def db_expose
      Config.steerfile.database[:port]
    end

    def db_params
      eval_template Config.steerfile.database[:params]
    end

    def db_image
      image = Config.steerfile.database[:image]
      platform = Config.steerfile.database[:platform].presence
      platform ? "--platform #{platform} #{image}" : image
    end

    def db_present?
      db_image != 'none'
    end

    def db_commands
      eval_template Config.steerfile.database[:commands]
    end

    def db_data_directory
      Config.steerfile.database[:data_dir]
    end

    def server_type
      Config.steerfile.server_type
    end

    def db_waitscript
      eval_template Config.steerfile.database[:waitscript]
    end

    def db_waitscript_params
      eval_template Config.steerfile.database[:waitscript_params]
    end

    def docker_file_contents
      eval_template Config.steerfile.docker_file_contents
    end

    def docker_build_args
      Config.steerfile.docker_build_args
    end

    def app_params
      eval_template Config.steerfile.params
    end

    def db_reset_command
      eval_template Config.steerfile.database_reset_command
    end

    def eval_template(value)
      ERB.new(value).result(binding)
    end

    def app_port
      Config.config[:envs][envname][:app_port]
    end

    def app_expose
      Config.steerfile.port
    end

    def db_volume_name
      "#{envname}-database"
    end

    def app_container_name
      "#{envname}-app"
    end

    def db_container_name
      "#{envname}-db"
    end

    def current_branch
      @current_branch ||= begin
        out, status = Open3.capture2e('git', 'rev-parse', '--abbrev-ref', 'HEAD', chdir: Config.work_dir)
        branch = out.strip
        unless status.success? && !branch.empty?
          raise Heighliner::Error, "Cannot determine the git branch of #{Config.work_dir}:\n#{branch}"
        end

        # A detached HEAD used to come out of `git branch` as "(HEAD detached at ...)",
        # which sanitised to "-". Keep that, so existing image tags and snapshots still match.
        branch = '(HEAD' if branch == 'HEAD'
        branch.gsub(/[^\-_0-9a-z]+/, '-')
      end
    rescue Errno::ENOENT => e
      raise Heighliner::Error, "Cannot determine the git branch of #{Config.work_dir}: #{e.message}"
    end

    def volume_exists?(vol)
      !JSON.parse(`docker volume inspect #{vol} 2>/dev/null`).empty?
    end

    def ensure_env
      return unless envname.nil?

      raise Heighliner::Error, missing_env_message
    end

    # Environments are keyed by absolute path, so a moved or re-cloned repo
    # looks uninitialised. Point at a registration under the same directory
    # name, so that `init` is not run again (new ports, empty database).
    def missing_env_message
      base = File.basename(Config.work_dir)
      moved = Config.config[:envnames].select { |path, _name| File.basename(path) == base }
      return 'No environment? Please use heighliner init <name>' if moved.empty?

      lines = ["No environment for #{Config.work_dir}."]
      moved.each { |path, name| lines << "An environment \"#{name}\" is registered for #{path}." }
      lines << "If this is the same project, move it back, or edit #{Config.config_file} to point " \
               "#{moved.values.map { |n| "\"#{n}\"" }.join(' or ')} at the new path. " \
               'Otherwise: heighliner init <name>'
      lines.join("\n")
    end

    def http_suffix
      Config.config[:http_suffix] || 'lvh.me'
    end

    def copy_keyfile(file)
      Config.info_out.puts "Loading certificate file: #{file}"
      cert_source = Config.config[:cert_source]

      if cert_source[:folder]
        copy_keyfile_from_folder(file)
      elsif cert_source[:url]
        copy_keyfile_from_url(file)
      elsif cert_source[:"1password"]
        copy_keyfile_from_1password(file)
      end
    end

    def copy_keyfile_from_folder(file)
      folder = Config.config[:cert_source][:folder]
      Config.info_out.puts "  Source: folder (#{folder})"
      CommandRunner.run! Config.out, "docker run --rm
        -v #{Config.config[:shared_names][:certs]}:/certs
        -v #{folder}:/cert_source
        alpine cp /cert_source/#{file} /certs/#{file}"
    end

    def copy_keyfile_from_url(file)
      url = Config.config[:cert_source][:url]
      Config.info_out.puts "  Source: URL (#{url}/#{file})"
      CommandRunner.run! Config.out, "docker run --rm
        -v #{Config.config[:shared_names][:certs]}:/certs
        alpine wget #{url}/#{file}
          -O /certs/#{file}"
    end

    def onepassword_field_for(file)
      origfield = file.sub(/^#{http_suffix}\./, '')
      fields = Config.config[:cert_source]['1password-fields']
      field = fields ? fields[origfield] : origfield
      [origfield, field]
    end

    def copy_keyfile_from_1password(file)
      item = Config.config[:cert_source][:"1password"]
      origfield, field = onepassword_field_for(file)

      raise Heighliner::Error, 'OP_SERVICE_ACCOUNT_TOKEN is not set' unless ENV['OP_SERVICE_ACCOUNT_TOKEN']

      Config.info_out.puts "  Source: 1Password (item: #{item}, field: #{field} (#{origfield}) )"

      certstoredir = "#{ENV['CONTEXT_DIR']}/.tmp.certstore"
      tmpfile = "#{certstoredir}/#{file}"

      # take it out
      CommandRunner.run!(Config.out, "mkdir -p #{certstoredir}")
      CommandRunner.run!(Config.out, "op read \"op://#{item}/#{field}\" > #{tmpfile}")
      Config.info_out.puts("wrote into file #{tmpfile}")
      CommandRunner.run!(Config.out, "ls #{tmpfile}")

      # put it in
      CommandRunner.run! Config.out, "docker run --rm
        -v #{Config.config[:shared_names][:certs]}:/certs
        -v #{certstoredir}:/tmpcert
        alpine
        cp /tmpcert/#{file} /certs/#{file}"

      unless File.exist?(tmpfile) && File.size(tmpfile).positive?
        raise Heighliner::Error,
              "1Password field '#{field}' not found in item '#{item}'"
      end

      CommandRunner.run! Config.out, "docker run --rm
        -v #{Config.config[:shared_names][:certs]}:/certs
        -v #{tmpfile}:/cert_source
        alpine cp /cert_source /certs/#{file}"
      CommandRunner.run!(Config.out, "rm #{tmpfile}")
    end

    def prepare_cert_volume!
      Config.info_out.puts 'Preparing certificate volume'
      create_if_volume_not_exist Config.config[:shared_names][:certs]
      return unless Config.config[:cert_source]

      CERT_FILE_EXTS.each do |file_ext|
        copy_keyfile("#{http_suffix}.#{file_ext}")
      end
      Config.info_out.puts 'Certificate loading complete'
    end

    def selenium_node_image
      return ENV['OVERRIDE_SELENIUM_NODE_IMAGE'] unless ENV['OVERRIDE_SELENIUM_NODE_IMAGE'].nil?

      if RUBY_PLATFORM.start_with?('arm64') || RUBY_PLATFORM.start_with?('aarch64')
        # use the seleniarm image because its more stable in arm procs
        # somehow the x64 image does not do well under qemu under arm
        return 'seleniarm/standalone-chromium'
      end

      # default to x64 image
      'selenium/standalone-chrome-debug'
    end

    def home_dir_loc
      return ENV['_HEIGHLINER_USER_HOME'] if ENV['_HEIGHLINER_POS'] == 'docker'

      ENV['HOME']
    end

    # Docker resolves -v sources on the host. When heighliner itself runs in
    # docker its config dir is mounted from the user's home, so a path under it
    # has a different name on the host.
    def host_path(path)
      prefix = "#{Config.config_dir}/"
      return path unless path.start_with?(prefix)

      "#{home_dir_loc}/#{File.basename(Config.config_dir)}/#{path.delete_prefix(prefix)}"
    end

    def ensure_setup
      ensure_env

      create_if_network_not_exist Config.config[:networkname]
      if_container_dead Config.config[:shared_names][:nginx] do
        prepare_cert_volume!
      end
      run_if_dead(
        Config.config[:shared_names][:nginx],
        "docker run -d
          -p 80:80
          -p 443:443
          -v #{Config.config[:shared_names][:certs]}:/etc/nginx/certs
          -v /var/run/docker.sock:/tmp/docker.sock:ro
          --privileged
          --name #{Config.config[:shared_names][:nginx]}
          --network #{Config.config[:networkname]}
          jwilder/nginx-proxy"
      )

      # The config dir is ~/.kaiser on hosts upgraded from Kaiser, so derive the
      # directory name instead of hardcoding .heighliner.
      config_dir_name = File.basename(Config.config_dir)
      innerdnsconffile = "#{Config.config_dir}/dnsconf"
      outerdnsconffile = "#{home_dir_loc}/#{config_dir_name}/dnsconf"
      File.write(innerdnsconffile, <<~HOSTS)
        log-queries
        no-resolv
        server=8.8.8.8
        server=1.1.1.1
        address=/.#{http_suffix}/#{ip_of_container(Config.config[:shared_names][:nginx])}
      HOSTS

      run_if_dead(
        Config.config[:shared_names][:dns],
        "docker run -d
          --name #{Config.config[:shared_names][:dns]}
          --network #{Config.config[:networkname]}
          -v #{outerdnsconffile}:/etc/dnsmasq.conf:ro
          degica/dnsmasq
        "
      )

      start_chrome_container
    end

    def start_chrome_container
      run_if_dead(
        Config.config[:shared_names][:chrome],
        "docker run -d
          -p 5900:5900
          --shm-size='2g'
          --name #{Config.config[:shared_names][:chrome]}
          --network #{Config.config[:networkname]}
          --dns #{ip_of_container(Config.config[:shared_names][:dns])}
          #{selenium_node_image}"
      )
    end

    def ip_of_container(containername)
      networkname = ".NetworkSettings.Networks.#{Config.config[:networkname]}.IPAddress"
      `docker inspect -f '{{#{networkname}}}' #{containername}`.chomp
    end

    def network_inspect_output(net)
      `docker network inspect #{net} 2>/dev/null`
    end

    def network_exists?(net)
      out = network_inspect_output(net)
      return false if out.strip.empty?

      !JSON.parse(out).empty?
    rescue JSON::ParserError
      # Unparseable output is not evidence the network is absent, and guessing
      # "absent" is the expensive guess: creating an existing network exits 1 and
      # kills the command. Assume present and let docker report a real problem.
      true
    end

    # The container's `State` from docker inspect, or nil if it does not exist.
    def container_state(container)
      x = JSON.parse(`docker inspect #{container} 2>/dev/null`)
      x.empty? ? nil : x[0]['State']
    end

    def container_dead?(container)
      state = container_state(container)
      state.nil? || state['Running'] == false
    end

    def if_container_dead(container)
      return unless container_dead?(container)

      yield if block_given?
    end

    def create_if_volume_not_exist(vol)
      return if volume_exists?(vol)

      CommandRunner.run! Config.out, "docker volume create #{vol}"
    end

    def create_if_network_not_exist(net)
      return if network_exists?(net)

      # Another heighliner process may create the network between the check and
      # here, so a failure is not fatal by itself: re-check instead of raising.
      CommandRunner.run Config.out, "docker network create #{net}"
      return if network_exists?(net)

      raise Heighliner::Error, "could not create docker network #{net}"
    end

    def run_if_dead(container, command)
      if_container_dead container do
        Config.info_out.puts "Starting up #{container}"
        killrm container
        CommandRunner.run Config.out, command
        true
      end
    end

    def envname
      Config.config[:envnames][Config.work_dir]
    end

    def save_config
      File.write(Config.config_file, Config.config.to_yaml)
    end

    def killrm(container)
      x = JSON.parse(`docker inspect #{container} 2>/dev/null`)
      return if x.empty?

      CommandRunner.run Config.out, "docker kill #{container}" if x[0]['State'] && x[0]['State']['Running'] == true
      CommandRunner.run Config.out, "docker rm #{container}" if x[0]['State']
    end
  end
end
