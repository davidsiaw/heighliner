# frozen_string_literal: true

require 'tmpdir'

RSpec.describe Heighliner::Cli do
  describe '#attach_app' do
    let(:cli) { described_class.new }
    let(:info_out) { StringIO.new }
    let(:attach_mounts) { [] }
    let(:app_params) { '' }

    around do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        example.run
      end
    end

    before do
      steerfile = double(Heighliner::Steerfile, attach_mounts: attach_mounts)
      allow(Heighliner::Config).to receive_messages(
        config_dir: @dir, work_dir: @dir, steerfile: steerfile, out: StringIO.new, info_out: info_out,
        config: { shared_names: { dns: 'heighliner-dns' } }
      )
      allow(cli).to receive_messages(
        envname: 'demo', network_name: 'net', ip_of_container: '172.0.0.2', http_suffix: 'lvh.me',
        app_port: 9001, app_expose: 3000, app_params: app_params, current_branch: 'main',
        killrm: nil, start_services: nil, stop_services: nil
      )
      allow(cli).to receive(:puts)
      allow(cli).to receive(:system)
    end

    def attach_with(*argv)
      ARGV.replace(argv)
      cli.send(:attach_app)
      argv_of_system
    end

    def argv_of_system
      argv = nil
      expect(cli).to have_received(:system) { |*args| argv = args }
      argv
    end

    def after_image(argv)
      argv.drop(argv.index('heighliner:demo-main') + 1)
    end

    describe 'the command' do
      it 'runs the image default with no command' do
        expect(after_image(attach_with)).to eq []
      end

      it 'passes several arguments as argv, quoted words whole' do
        argv = attach_with('rspec', '-e', 'creates a user')
        expect(after_image(argv)).to eq ['rspec', '-e', 'creates a user']
      end

      it 'runs one argument through sh -c' do
        argv = attach_with('bundle exec rspec && echo done')
        expect(after_image(argv)).to eq ['sh', '-c', 'bundle exec rspec && echo done']
      end

      it 'starts docker run with the environment flags' do
        argv = attach_with
        expect(argv.first(3)).to eq %w[docker run -ti]
        expect(argv).to include('--name', 'demo-app', '--network', 'net', '-p', '9001:3000',
                                '-e', 'VIRTUAL_HOST=demo.lvh.me')
      end

      it 'prints the command in a form that can be copied and run' do
        attach_with('rspec', '-e', 'creates a user')
        expect(cli).to have_received(:puts).with(/heighliner:demo-main rspec -e creates\\ a\\ user$/)
      end

      context 'with quoted Steerfile params' do
        let(:app_params) { '-e "FOO=a b" -e BAR=c' }

        it 'keeps a quoted value as one element' do
          argv = attach_with
          expect(argv.each_cons(2).to_a).to include(['-e', 'FOO=a b'], ['-e', 'BAR=c'])
        end
      end
    end

    describe 'attach mounts' do
      let(:attach_mounts) { [%w[app /srv/app], %w[Gemfile.lock /srv/Gemfile.lock]] }

      before do
        FileUtils.mkdir_p("#{@dir}/app")
        File.write("#{@dir}/Gemfile.lock", '')
      end

      it 'mounts them from the work dir' do
        argv = attach_with
        expect(argv.each_cons(2).to_a)
          .to include(['-v', "#{@dir}/app:/srv/app"], ['-v', "#{@dir}/Gemfile.lock:/srv/Gemfile.lock"])
      end

      it 'lists them, marking files' do
        attach_with
        expect(info_out.string)
          .to include('Attach mounts: ./app -> /srv/app, ./Gemfile.lock -> /srv/Gemfile.lock (file)')
      end

      it 'warns about the single-file mount only' do
        attach_with
        warnings = info_out.string.lines.grep(/^Warning:/)
        expect(warnings.length).to eq 1
        expect(warnings.first).to start_with('Warning: attach mount Gemfile.lock is a single file.')
      end
    end
  end
end
