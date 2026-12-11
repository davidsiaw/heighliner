# frozen_string_literal: true

RSpec.describe Heighliner::Cli do
  describe '.split_subcommand' do
    def split(*argv)
      described_class.split_subcommand(argv)
    end

    it 'takes the first non-flag word as the subcommand' do
      expect(split('login', 'echo', 'up')).to eq(['login', %w[echo up]])
    end

    it 'keeps global flags that come before the subcommand' do
      expect(split('-v', 'login', 'ls')).to eq(['login', %w[-v ls]])
    end

    it 'leaves everything after the subcommand in order' do
      expect(split('up', '-av', 'rspec', '--fail-fast')).to eq(['up', %w[-av rspec --fail-fast]])
    end

    it 'returns no subcommand when there is none' do
      expect(split('-h')).to eq([nil, %w[-h]])
    end

    it 'reports an unknown first word rather than hunting for a known one later' do
      expect(split('status', 'up')).to eq(['status', %w[up]])
    end
  end

  describe 'option parsing for commands that pass a command line on' do
    let(:global_opts) { [[:verbose, 'verbose', { short: '-v' }], [:quiet, 'quiet', { short: '-q' }]] }

    def parse(klass, *argv)
      ARGV.replace(argv)
      cmd = klass.new
      opts = cmd.define_options(global_opts + klass.options)
      [opts, ARGV.dup]
    end

    it 'leaves the flags of the command alone' do
      opts, rest = parse(Heighliner::Cmds::Login, 'bundle', 'exec', 'rspec', '-fd', '-v')
      expect(opts[:verbose]).to be false
      expect(rest).to eq(%w[bundle exec rspec -fd -v])
    end

    it 'still reads heighliner flags that come before the command' do
      opts, rest = parse(Heighliner::Cmds::Up, '-av', 'rspec', '--fail-fast')
      expect(opts[:attach]).to be true
      expect(opts[:verbose]).to be true
      expect(rest).to eq(%w[rspec --fail-fast])
    end

    it 'treats -- as the end of heighliner flags and drops it' do
      opts, rest = parse(Heighliner::Cmds::Login, '-v', '--', '-weird', '--flag')
      expect(opts[:verbose]).to be true
      expect(rest).to eq(%w[-weird --flag])
    end

    it 'keeps a -- that belongs to the command' do
      _, rest = parse(Heighliner::Cmds::Login, 'rake', 'task', '--', '--dry-run')
      expect(rest).to eq(%w[rake task -- --dry-run])
    end

    it 'still parses every flag for other commands' do
      opts, rest = parse(Heighliner::Cmds::DbSave, 'mysnap', '-v')
      expect(opts[:verbose]).to be true
      expect(rest).to eq(%w[mysnap])
    end
  end
end
