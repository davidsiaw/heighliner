# frozen_string_literal: true

require 'tmpdir'

RSpec.describe Heighliner::Cli do
  describe '#attach_app' do
    let(:cli) { described_class.new }
    let(:session_file) { "#{@dir}/demo.session" }

    around do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        example.run
      end
    end

    before do
      steerfile = double(Heighliner::Steerfile, attach_mounts: [])
      allow(Heighliner::Config).to receive_messages(
        config_dir: @dir, steerfile: steerfile, out: StringIO.new, info_out: StringIO.new,
        config: { shared_names: { dns: 'heighliner-dns' } }
      )
      allow(cli).to receive_messages(
        envname: 'demo', network_name: 'net', ip_of_container: '172.0.0.2', http_suffix: 'lvh.me',
        app_port: 9001, app_expose: 3000, app_params: '', current_branch: 'main'
      )
      allow(cli).to receive(:puts)
      allow(cli).to receive(:killrm)
      allow(cli).to receive(:start_services)
      allow(cli).to receive(:stop_services)
      ARGV.replace([])
    end

    it 'kills the old app before starting services, so a dying old session cannot stop them' do
      calls = []
      allow(cli).to receive(:killrm) { |name| calls << "killrm #{name}" }
      allow(cli).to receive(:start_services) { calls << 'start_services' }
      allow(cli).to receive(:system)

      cli.send(:attach_app)

      expect(calls.first(2)).to eq(['killrm demo-app', 'start_services'])
    end

    it 'cleans up after itself when it still owns the environment' do
      allow(cli).to receive(:system)

      cli.send(:attach_app)

      expect(cli).to have_received(:stop_services)
      expect(File.exist?(session_file)).to be false
    end

    it 'leaves services alone when another up has taken over the environment' do
      allow(cli).to receive(:system) { File.write(session_file, 'someone-else') }

      cli.send(:attach_app)

      expect(cli).not_to have_received(:stop_services)
      expect(File.read(session_file)).to eq('someone-else')
    end

    it 'cleans up, app container included, when killed while attached' do
      allow(cli).to receive(:system).and_raise(SignalException, 'TERM')

      expect { cli.send(:attach_app) }.to raise_error(SignalException)

      expect(cli).to have_received(:stop_services)
      expect(cli).to have_received(:killrm).with('demo-app').twice
    end
  end

  describe '#start_app' do
    it 'claims the environment, so an attached session it replaces does not tear down its services' do
      Dir.mktmpdir do |dir|
        cli = described_class.new
        allow(Heighliner::Config).to receive_messages(config_dir: dir, out: StringIO.new, info_out: StringIO.new,
                                                      config: { shared_names: { dns: 'heighliner-dns' } })
        allow(cli).to receive_messages(envname: 'demo', network_name: 'net', ip_of_container: '172.0.0.2',
                                       http_suffix: 'lvh.me', app_port: 9001, app_expose: 3000, app_params: '',
                                       current_branch: 'main', start_services: nil, killrm: nil, wait_for_app: nil)
        File.write("#{dir}/demo.session", 'old-attached-session')
        allow(Heighliner::CommandRunner).to receive(:run!)

        cli.send(:start_app)

        expect(File.read("#{dir}/demo.session")).not_to eq('old-attached-session')
      end
    end
  end
end
