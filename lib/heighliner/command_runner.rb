# frozen_string_literal: true

require 'pty'
require 'English'

module Heighliner
  # This is the command runner
  # it abstracts away the complicated syntax required to deal with
  # PTY and to pass the lines programmatically to the host application
  # as well as to capture the return code at the end.
  class CommandRunner
    # How many lines of output a failed run! shows in its error.
    KEPT_LINES = 30

    def self.run(out, cmd, env_vars: {}, &block)
      out.puts "> #{cmd}"
      CommandRunner.new(out, cmd, env_vars).run_command(&block)
    end

    def self.run!(out, cmd, env_vars: {}, &block)
      out.puts "> #{cmd}"
      runner = CommandRunner.new(out, cmd, env_vars)
      status = runner.run_command(&block)
      raise Heighliner::CmdError.new(cmd, status, output: runner.last_lines) if status.to_s != '0'
    end

    # The last KEPT_LINES lines of output. Without -v, `out` is a Dotter that
    # throws lines away, so this is the only record of why a command failed.
    attr_reader :last_lines

    def initialize(out, cmd, env_vars)
      @out = out
      @cmd = cmd.tr "\n", ' '
      @env_vars = env_vars
      @last_lines = []
    end

    def print_and_return_status(status = 0)
      @out.puts "$? = #{status}"
      @out.flush
      status
    end

    def print_lines(lines)
      lines.each do |line|
        @out.print line
        @out.flush
        keep_line(line.chomp)
        yield line.chomp if block_given?
      end
    rescue Errno::EIO
      # Happens when `lines` stream is closed
    end

    def keep_line(line)
      @last_lines << line
      @last_lines.shift if @last_lines.length > KEPT_LINES
    end

    def run_command(&block)
      PTY.spawn(@env_vars, "#{@cmd} 2>&1") do |stdout, _stdin, pid|
        print_lines(stdout, &block)
        Process.wait(pid)
      end
      print_and_return_status $CHILD_STATUS.exitstatus
    rescue PTY::ChildExited => e
      print_and_return_status(e.status)
    end
  end
end
