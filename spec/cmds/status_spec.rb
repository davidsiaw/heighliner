# frozen_string_literal: true

require 'tmpdir'

RSpec.describe Heighliner::Cmds::Status do
  let(:cmd) { described_class.new }
  let(:redis) { instance_double(Heighliner::Service, name: 'redis', shared_name: 'ix-redis') }
  let(:steerfile) { double(Heighliner::Steerfile, attach_mounts: [%w[app /srv/app]]) }
  let(:running) { { 'Running' => true, 'ExitCode' => 0, 'FinishedAt' => '0001-01-01T00:00:00Z' } }
  let(:clock) { Time.utc(2026, 1, 1, 12, 0, 0) }
  let(:states) { { 'ix-app' => running, 'ix-db' => running, 'ix-redis' => running } }

  def dead(at: clock)
    { 'Running' => false, 'ExitCode' => 1, 'FinishedAt' => at.iso8601(9) }
  end

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  before do
    allow(Heighliner::Config).to receive_messages(
      config_dir: @dir, work_dir: '/work/data-ix', steerfile: steerfile,
      out: StringIO.new, info_out: StringIO.new,
      config: { shared_names: { nginx: 'heighliner-nginx', dns: 'heighliner-dns', chrome: 'heighliner-chrome' } }
    )
    allow(cmd).to receive_messages(envname: 'ix', current_branch: 'feature-x', db_present?: true, services: [redis],
                                   server_type: :http, http_suffix: 'lvh.me', probe_http: 200)
    allow(cmd).to receive(:container_state) { |name| states.fetch(name, running) }
    allow(cmd).to receive(:container_log_tail).and_return("db log line\n")
    @now = clock
    allow(cmd).to receive(:now) { @now }
    allow(cmd).to receive(:sleep) { |s| @now += s }
    %i[ensure_setup killrm].each { |m| allow(cmd).to receive(m) }
    allow(Heighliner::CommandRunner).to receive(:run!)
    allow(Heighliner::CommandRunner).to receive(:run)
  end

  after do
    expect(cmd).not_to have_received(:ensure_setup)
    expect(cmd).not_to have_received(:killrm)
    expect(Heighliner::CommandRunner).not_to have_received(:run!)
    expect(Heighliner::CommandRunner).not_to have_received(:run)
  end

  describe '#report' do
    it 'describes a healthy environment' do
      FileUtils.mkdir_p("#{@dir}/databases/ix/feature-x")
      FileUtils.touch(%W[#{@dir}/databases/ix/feature-x/default.tar.bz #{@dir}/databases/ix/feature-x/before.tar.bz])
      File.write("#{@dir}/ix.session", 'token')

      expect(cmd.report).to eq(
        env: 'ix', branch: 'feature-x', work_dir: '/work/data-ix', url: 'http://ix.lvh.me',
        session: { present: true },
        app: { container: 'ix-app', exists: true, running: true, http: 200 },
        db: { container: 'ix-db', exists: true, running: true },
        services: [{ name: 'redis', container: 'ix-redis', exists: true, running: true }],
        shared: { nginx: true, dns: true, chrome: true },
        snapshots: %w[before default],
        attach_mounts: [%w[app /srv/app]]
      )
    end

    it 'reports dead and missing containers, without probing a dead app' do
      states.merge!('ix-db' => dead, 'ix-app' => nil)

      report = cmd.report

      expect(report[:app]).to eq(container: 'ix-app', exists: false, running: false)
      expect(report[:db]).to eq(container: 'ix-db', exists: true, running: false, exit_code: 1,
                                finished_at: clock.iso8601(9))
      expect(report[:session]).to eq(present: false)
      expect(report[:snapshots]).to eq([])
      expect(cmd).not_to have_received(:probe_http)
      expect(Dir.exist?("#{@dir}/databases")).to be false
    end

    it 'has no db entry when the Steerfile has no database' do
      allow(cmd).to receive(:db_present?).and_return(false)
      expect(cmd.report[:db]).to be_nil
    end

    it 'is valid JSON' do
      expect(JSON.parse(JSON.generate(cmd.report))['app']['http']).to eq 200
    end
  end

  describe '#wait_ready' do
    it 'returns 0 once the app answers HTTP' do
      allow(cmd).to receive(:probe_http).and_return(nil, nil, 502)

      code, report = cmd.wait_ready(600)

      expect(code).to eq 0
      expect(report[:app][:http]).to eq 502
      expect(@now - clock).to eq 4
    end

    it 'returns 0 for a running app that is not an http server' do
      allow(cmd).to receive(:server_type).and_return(:unknown)
      expect(cmd.wait_ready(600).first).to eq 0
    end

    it 'returns 1 as soon as the db dies, without waiting out the timeout' do
      allow(cmd).to receive(:probe_http).and_return(nil)
      allow(cmd).to receive(:container_state) do |name|
        name == 'ix-db' && @now > clock ? dead(at: @now) : running
      end

      code, _report, container = cmd.wait_ready(600)

      expect([code, container]).to eq [1, 'ix-db']
      expect(@now - clock).to eq 2
    end

    it 'waits for a container left dead by an earlier run to be replaced' do
      states['ix-app'] = dead(at: clock - 3600)

      code, report = cmd.wait_ready(10)

      expect(code).to eq 1
      expect(report[:app][:running]).to be false
      expect(@now - clock).to be >= 10
    end

    it 'returns 2 when the app does not come up in time' do
      states['ix-app'] = nil

      expect(cmd.wait_ready(10).first).to eq 2
      expect(@now - clock).to be >= 10
    end
  end

  describe '#execute' do
    before do
      allow(cmd).to receive(:exit)
      allow(cmd).to receive(:ensure_env)
    end

    it 'prints JSON with --json' do
      expect { cmd.execute({ json: true }) }.to output(/"env": "ix"/).to_stdout
    end

    it 'prints a human summary by default' do
      expect { cmd.execute({}) }.to output(/app: +ix-app running, HTTP 200/).to_stdout
    end

    it 'exits 1 with the dead container\'s logs on stderr' do
      states['ix-db'] = dead

      expect { cmd.execute({ json: true, wait_ready: true, timeout: 600 }) }
        .to output(/"exit_code": 1/).to_stdout.and output(/ix-db is not running.*db log line/m).to_stderr
      expect(cmd).to have_received(:exit).with(1)
    end
  end
end
