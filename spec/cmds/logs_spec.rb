# frozen_string_literal: true

RSpec.describe Heighliner::Cmds::Logs do
  let(:cmd) { described_class.new }
  let(:redis) { instance_double(Heighliner::Service, name: 'redis', shared_name: 'ix-redis') }

  before do
    allow(cmd).to receive_messages(envname: 'ix', db_present?: true, services: [redis])
    allow(cmd).to receive(:exec)
  end

  def run_with(*argv, follow: true, tail: nil)
    ARGV.replace(argv)
    cmd.execute({ follow: follow, tail: tail })
  end

  it 'follows the app container by default' do
    run_with
    expect(cmd).to have_received(:exec).with('docker', 'logs', '-f', 'ix-app')
  end

  it 'prints the tail of the db without following' do
    run_with 'db', follow: false, tail: 50
    expect(cmd).to have_received(:exec).with('docker', 'logs', '--tail', '50', 'ix-db')
  end

  it 'maps a service name to its container' do
    run_with 'redis'
    expect(cmd).to have_received(:exec).with('docker', 'logs', '-f', 'ix-redis')
  end

  it 'refuses db when the Steerfile has no database' do
    allow(cmd).to receive(:db_present?).and_return(false)
    expect { run_with 'db' }.to raise_error(Heighliner::Error, /no database/)
    expect(cmd).not_to have_received(:exec)
  end

  it 'lists the valid names for an unknown one' do
    expect { run_with 'postgres' }
      .to raise_error(Heighliner::Error, /Unknown container 'postgres'. Valid names: app, db, redis/)
    expect(cmd).not_to have_received(:exec)
  end
end
