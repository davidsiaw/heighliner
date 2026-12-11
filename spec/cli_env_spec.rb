# frozen_string_literal: true

RSpec.describe Heighliner::Cli do
  describe '#ensure_env' do
    let(:cli) { described_class.new }
    let(:envnames) { { '/old/path/data-ix' => 'ix', '/elsewhere/other' => 'other' } }

    before do
      allow(Heighliner::Config).to receive_messages(work_dir: '/new/path/data-ix',
                                                    config_file: '/home/me/.heighliner/config.yml',
                                                    config: { envnames: envnames })
    end

    it 'names the environment registered for a directory of the same name' do
      expect { cli.send(:ensure_env) }.to raise_error(Heighliner::Error) { |e|
        expect(e.message).to include('No environment for /new/path/data-ix.')
        expect(e.message).to include('An environment "ix" is registered for /old/path/data-ix.')
        expect(e.message).to include('/home/me/.heighliner/config.yml')
        expect(e.message).to include('heighliner init <name>')
        expect(e.message).not_to include('other')
      }
    end

    context 'when no registered directory has the same name' do
      let(:envnames) { { '/elsewhere/other' => 'other' } }

      it 'gives the plain message' do
        expect { cli.send(:ensure_env) }
          .to raise_error(Heighliner::Error, 'No environment? Please use heighliner init <name>')
      end
    end

    context 'when the directory is registered' do
      let(:envnames) { { '/new/path/data-ix' => 'ix' } }

      it 'passes' do
        expect { cli.send(:ensure_env) }.not_to raise_error
      end
    end
  end
end
