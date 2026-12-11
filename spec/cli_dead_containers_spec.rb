# frozen_string_literal: true

RSpec.describe Heighliner::Cli do
  let(:cli) { described_class.new }

  before do
    allow(Heighliner::Config).to receive_messages(out: StringIO.new, info_out: StringIO.new)
    allow(cli).to receive_messages(envname: 'ix', db_present?: true, sleep: nil)
    allow(cli).to receive(:container_log_tail).with('ix-db', 50).and_return("FATAL: database files are incompatible\n")
    allow(cli).to receive(:container_log_tail).with('ix-redis', 50).and_return("redis: bad config\n")
  end

  describe '#wait_for_db' do
    before do
      allow(cli).to receive_messages(db_image: 'postgres:alpine', db_waitscript_params: '', db_waitscript: 'true')
      allow(cli).to receive(:run_blocking_script)
    end

    it 'raises with the last log lines when the db is dead after its waitscript' do
      allow(cli).to receive(:container_dead?).with('ix-db').and_return(true)

      expect { cli.send(:wait_for_db) }
        .to raise_error(Heighliner::Error,
                        /Database container ix-db is not running. Its last log lines:\nFATAL: database files/)
    end

    it 'does not raise for a healthy db' do
      allow(cli).to receive(:container_dead?).with('ix-db').and_return(false)

      expect { cli.send(:wait_for_db) }.not_to raise_error
    end
  end

  describe '#start_db without a waitscript' do
    before do
      allow(cli).to receive_messages(db_waitscript: nil, db_port: 5432, db_expose: 5432, network_name: 'net',
                                     db_params: '', db_image: 'postgres:alpine', db_commands: '',
                                     db_data_directory: '/var/lib/postgresql/data')
      allow(cli).to receive(:run_if_dead)
    end

    it 'catches a db that dies straight after starting' do
      allow(cli).to receive(:container_dead?).with('ix-db').and_return(false, true)

      expect { cli.send(:start_db) }.to raise_error(Heighliner::Error, /ix-db is not running/)
    end

    it 'does not raise for a db that stays up' do
      allow(cli).to receive(:container_dead?).with('ix-db').and_return(false)

      expect { cli.send(:start_db) }.not_to raise_error
    end
  end

  describe '#start_services' do
    let(:redis) { instance_double(Heighliner::Service, name: 'redis', shared_name: 'ix-redis', start_docker_command: 'run redis') }

    before do
      allow(cli).to receive_messages(services: [redis], killrm: nil)
      allow(Heighliner::CommandRunner).to receive(:run).and_return(0)
    end

    it 'raises when a service dies after docker run -d' do
      # dead before starting, then dead again once started
      allow(cli).to receive(:container_dead?).with('ix-redis').and_return(true)

      expect { cli.start_services }
        .to raise_error(Heighliner::Error, /Service container ix-redis is not running. Its last log lines:\nredis: bad/)
    end

    it 'does not inspect a service that was already running again' do
      allow(cli).to receive(:container_dead?).with('ix-redis').and_return(false)

      cli.start_services

      expect(cli).to have_received(:container_dead?).with('ix-redis').once
      expect(Heighliner::CommandRunner).not_to have_received(:run)
    end
  end
end
