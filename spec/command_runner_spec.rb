# frozen_string_literal: true

require 'heighliner/command_runner'

RSpec.describe Heighliner::CommandRunner do
  # this is the core function of this class
  describe '#run_command' do
    it 'runs a simple command' do
      # out can also be $stderr or $stdout
      out = StringIO.new
      described_class.new(out, 'echo hello', {}).run_command
      expect(out.string).to eq <<~OUTPUT
        hello\r
        $? = 0
      OUTPUT
    end

    it 'can capture lines' do
      lines = []
      out = StringIO.new
      described_class.new(out, 'echo hello', {}).run_command do |line|
        lines << line
      end

      expect(lines).to eq ['hello']
    end

    it 'returns the 0 status if the command succeeds' do
      out = StringIO.new
      retval = described_class.new(out, 'true', {}).run_command
      expect(retval).to eq 0
    end

    it 'returns the 1 status if the command returns 1' do
      out = StringIO.new
      retval = described_class.new(out, 'false', {}).run_command
      expect(retval).to eq 1
    end

    it 'allows application of environment variables' do
      lines = []
      out = StringIO.new
      described_class.new(out, 'echo $HELLO', { 'HELLO' => 'WORLD' }).run_command do |line|
        lines << line
      end

      expect(lines).to eq ['WORLD']
    end
  end

  describe '.run' do
    it 'adds the appropriate lines to output' do
      out = StringIO.new
      described_class.run(out, 'echo hello', env_vars: {})

      expect(out.string).to eq <<~OUTPUT
        > echo hello
        hello\r
        $? = 0
      OUTPUT
    end

    it 'yields lines approprately' do
      lines = []
      out = StringIO.new
      described_class.run(out, 'echo hello', env_vars: {}) do |line|
        lines << line
      end

      expect(lines).to eq ['hello']
    end

    it 'handles env vars' do
      lines = []
      out = StringIO.new
      described_class.run(out, 'echo $HELLO', env_vars: { 'HELLO' => 'world' }) do |line|
        lines << line
      end

      expect(lines).to eq ['world']
    end
  end

  describe '.run!' do
    let(:out) { StringIO.new }

    it 'does whatever run does' do
      lines = []
      described_class.run!(out, 'echo $FOO', env_vars: { 'FOO' => 'bar' }) { |line| lines << line }

      expect(lines).to eq ['bar']
      expect(out.string).to start_with("> echo $FOO\n")
    end

    it 'throws when the return code is not 0' do
      expect { described_class.run!(out, 'false') }.to raise_error Heighliner::CmdError
    end

    it 'includes the output of the failed command in the error' do
      expect { described_class.run!(out, "sh -c 'echo why; exit 3'") }
        .to raise_error(Heighliner::CmdError, /exited with code 3\n--- last output ---\nwhy$/)
    end

    it 'keeps only the last 30 lines of output' do
      expect { described_class.run!(out, "sh -c 'seq 1 40; exit 1'") }
        .to raise_error(Heighliner::CmdError) { |e|
          output = e.message.split("--- last output ---\n").last.lines.map(&:chomp)
          expect(output).to eq((11..40).map(&:to_s))
        }
    end
  end

  describe '.run' do
    it 'returns the status of a failed command without raising' do
      expect(described_class.run(StringIO.new, "sh -c 'echo why; exit 3'")).to eq 3
    end
  end

  describe Heighliner::CmdError do
    it 'can still be built from just the command and status' do
      expect(described_class.new('false', 1).message).to eq "ERROR\nfalse\n- exited with code 1"
    end
  end
end
