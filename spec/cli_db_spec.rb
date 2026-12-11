# frozen_string_literal: true

require 'tmpdir'

RSpec.describe Heighliner::Cli do
  let(:cli) { described_class.new }

  describe '#current_branch' do
    around do |example|
      Dir.mktmpdir do |dir|
        @repo = dir
        example.run
      end
    end

    before { allow(Heighliner::Config).to receive(:work_dir) { @repo } }

    def git(*args)
      system('git', '-C', @repo, '-c', 'user.name=t', '-c', 'user.email=t@t', *args,
             out: File::NULL, err: File::NULL) or raise "git #{args.join(' ')} failed"
    end

    def init_repo(branch)
      git 'init', '-q', '-b', branch
      git 'commit', '-q', '--allow-empty', '-m', 'init'
    end

    it 'returns the sanitised branch name' do
      init_repo 'feature/thing_1'

      expect(cli.send(:current_branch)).to eq('feature-thing_1')
    end

    it 'keeps the legacy tag for a detached HEAD' do
      init_repo 'main'
      git 'checkout', '-q', '--detach'

      # `git branch | grep \*` printed "(HEAD detached at ...)", which sanitised to "-"
      expect(cli.send(:current_branch)).to eq('-')
    end

    it 'dies instead of returning an empty branch when git fails' do
      # Not a repository: the same failure path as git's "dubious ownership" on spice.
      # An empty branch used to send setup_db down the volume-deleting path.
      expect { cli.send(:current_branch) }.to raise_error(Heighliner::Error, /Cannot determine the git branch/)
    end
  end

  describe '#setup_db' do
    before do
      allow(cli).to receive_messages(
        ensure_db_volume: nil, start_db: nil, db_present?: true, db_volume_name: 'x-database',
        default_db_image: '/nonexistent/default.tar.bz', current_branch: 'new-branch'
      )
      allow(cli).to receive(:save_db)
      allow(cli).to receive(:provision_db)
      allow(Heighliner::Config).to receive(:info_out).and_return(StringIO.new)
    end

    it 'keeps an existing database on a branch with no snapshot' do
      allow(cli).to receive(:volume_exists?).and_return(true)
      expect(cli).not_to receive(:provision_db)
      expect(cli).to receive(:save_db).with('default')

      cli.send(:setup_db)
    end

    it 'provisions when the volume did not exist before this up' do
      allow(cli).to receive(:volume_exists?).and_return(false)
      expect(cli).to receive(:provision_db)

      cli.send(:setup_db)
    end

    it 'provisions an existing volume when asked for a fresh database' do
      allow(cli).to receive(:volume_exists?).and_return(true)
      expect(cli).to receive(:provision_db)

      cli.send(:setup_db, fresh: true)
    end

    it 'does nothing more when the branch already has a snapshot' do
      allow(cli).to receive(:volume_exists?).and_return(true)
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with('/nonexistent/default.tar.bz').and_return(true)
      expect(cli).not_to receive(:provision_db)
      expect(cli).not_to receive(:save_db)

      cli.send(:setup_db)
    end
  end

  describe '#save_db' do
    around do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        example.run
      end
    end

    let(:target) { "#{@dir}/default.tar.bz" }

    before do
      allow(cli).to receive_messages(db_present?: true, db_image_path: target, db_container_name: 'x-db',
                                     db_volume_name: 'x-database', db_data_directory: '/var/lib/data')
      allow(cli).to receive(:killrm)
      allow(cli).to receive(:start_db)
      allow(Heighliner::Config).to receive_messages(out: StringIO.new, info_out: StringIO.new, config_dir: '/unused')
    end

    context 'when the snapshot command fails' do
      before do
        File.write(target, 'previous good snapshot')
        allow(Heighliner::CommandRunner).to receive(:run!).and_raise(Heighliner::CmdError.new('tar', 1))
      end

      it 'restarts the database' do
        expect(cli).to receive(:start_db)

        expect { cli.send(:save_db, 'default') }.to raise_error(Heighliner::CmdError)
      end

      it 'leaves the previous snapshot intact and no partial file behind' do
        expect { cli.send(:save_db, 'default') }.to raise_error(Heighliner::CmdError)

        expect(File.read(target)).to eq('previous good snapshot')
        expect(Dir.children(@dir)).to eq(['default.tar.bz'])
      end
    end

    it 'mounts the snapshot file by its host path when running in docker' do
      allow(Heighliner::Config).to receive(:config_dir).and_return('/root/.heighliner')
      stub_const('ENV', ENV.to_h.merge('_HEIGHLINER_POS' => 'docker', '_HEIGHLINER_USER_HOME' => '/Users/me'))
      allow(cli).to receive(:db_image_path).and_return('/root/.heighliner/databases/x/main/default.tar.bz')
      allow(File).to receive(:write)
      allow(File).to receive(:rename)

      expect(Heighliner::CommandRunner).to receive(:run!) do |_out, cmd|
        expect(cmd).to include('-v /Users/me/.heighliner/databases/x/main/default.tar.bz.partial:' \
                               '/root/.heighliner/databases/x/main/default.tar.bz.partial')
      end

      cli.send(:save_db, 'default')
    end

    it 'moves the finished snapshot into place' do
      allow(Heighliner::CommandRunner).to receive(:run!) do |_out, cmd|
        File.write(cmd[/tar cvjf (\S+)/, 1], 'new snapshot')
      end

      cli.send(:save_db, 'default')

      expect(File.read(target)).to eq('new snapshot')
      expect(Dir.children(@dir)).to eq(['default.tar.bz'])
    end
  end

  describe '#load_db_state_from' do
    before do
      allow(cli).to receive(:db_data_directory).and_return('/var/lib/data')
      allow(Heighliner::Config).to receive_messages(out: StringIO.new, info_out: StringIO.new,
                                                    config_dir: '/root/.kaiser')
      stub_const('ENV', ENV.to_h.merge('_HEIGHLINER_POS' => 'docker', '_HEIGHLINER_USER_HOME' => '/Users/me'))
    end

    it 'mounts the snapshot file by its host path when running in docker' do
      expect(Heighliner::CommandRunner).to receive(:run) do |_out, cmd|
        expect(cmd).to include('-v /Users/me/.kaiser/databases/x/main/a.tar.bz:/root/.kaiser/databases/x/main/a.tar.bz')
      end

      cli.send(:load_db_state_from, file: '/root/.kaiser/databases/x/main/a.tar.bz', to_container: 'x-database')
    end
  end
end
