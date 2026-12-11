# frozen_string_literal: true

RSpec.shared_examples 'a command run inside the app container' do |user_flags|
  let(:cmd) { described_class.new }

  before do
    allow(cmd).to receive_messages(ensure_setup: nil, app_container_name: 'demo-app')
    allow(cmd).to receive(:container_dead?).with('demo-app').and_return(false)
    allow($stdin).to receive(:tty?).and_return(true)
    allow(cmd).to receive(:exec)
  end

  def run_with(*argv)
    ARGV.replace(argv)
    cmd.execute({})
  end

  it 'opens a shell when given nothing' do
    run_with
    expect(cmd).to have_received(:exec).with('docker', 'exec', '-ti', *user_flags, 'demo-app', 'sh')
  end

  it 'runs a single argument as a shell script inside the container' do
    run_with 'cd spec && RAILS_ENV=test rspec; echo $(pwd)'
    expect(cmd).to have_received(:exec)
      .with('docker', 'exec', '-ti', *user_flags, 'demo-app', 'sh', '-c', 'cd spec && RAILS_ENV=test rspec; echo $(pwd)')
  end

  it 'passes several arguments through verbatim, VAR=x included' do
    run_with 'RAILS_ENV=test', 'psql', '-c', 'select version()'
    expect(cmd).to have_received(:exec)
      .with('docker', 'exec', '-ti', *user_flags, 'demo-app', 'env', 'RAILS_ENV=test', 'psql', '-c', 'select version()')
  end

  it 'does not ask docker for a tty when stdin is not one' do
    allow($stdin).to receive(:tty?).and_return(false)
    run_with 'true'
    expect(cmd).to have_received(:exec).with('docker', 'exec', '-i', *user_flags, 'demo-app', 'sh', '-c', 'true')
  end

  it 'says the app is not running instead of passing on a docker error' do
    allow(cmd).to receive(:container_dead?).with('demo-app').and_return(true)
    expect { run_with 'true' }.to raise_error(Heighliner::Error, /demo-app is not running.*heighliner -av up/m)
    expect(cmd).not_to have_received(:exec)
  end
end

RSpec.describe Heighliner::Cmds::Login do
  it_behaves_like 'a command run inside the app container', []
end

RSpec.describe Heighliner::Cmds::Root do
  it_behaves_like 'a command run inside the app container', %w[--user root]
end
