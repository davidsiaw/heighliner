# frozen_string_literal: true

require 'open3'
require 'prism'
require 'rbconfig'

# The spec suite loads a lot of libraries the gem itself never requires (rspec,
# aruba, factory_bot, the spec helpers), so code that uses e.g. SecureRandom
# without requiring it passes every spec and then crashes in the released gem
# with a NameError.
#
# So: find every constant the gem's code mentions (by parsing it), then check
# that each one resolves in a fresh Ruby that has loaded only the gem itself.
# Parsing happens here, because Prism is a library too and must not leak into
# the fresh process; the references are handed over with Marshal, which is core.
#
# This can't see methods a library adds to core classes (ActiveSupport's
# `.blank?`), only constants.
RSpec.describe 'constants used by the gem' do
  root = File.expand_path('..', __dir__)

  # A constant reference: where it is, its name as written (e.g.
  # ['Heighliner', 'Config'], with a leading nil for `::Foo`) and the lexical
  # scopes it sits in, innermost first (e.g. ['Heighliner::Cmds::Up',
  # 'Heighliner::Cmds', 'Heighliner']), which is what Ruby searches first.
  collect = lambda do |node, scopes, refs, file|
    case node
    when Prism::ModuleNode, Prism::ClassNode
      # The superclass is evaluated outside the class being opened.
      collect.call(node.superclass, scopes, refs, file) if node.is_a?(Prism::ClassNode) && node.superclass
      name = node.constant_path.full_name
      name = "#{scopes.first}::#{name}" if scopes.first && !node.constant_path.full_name.start_with?('::')
      collect.call(node.body, [name.delete_prefix('::')] + scopes, refs, file) if node.body
      return
    when Prism::SingletonClassNode
      # `class << self` is a scope of its own: the enclosing class's
      # singleton class, written here as a leading '<<'.
      if node.expression.is_a?(Prism::SelfNode) && scopes.first
        collect.call(node.body, ["<<#{scopes.first}"] + scopes, refs, file) if node.body
        return
      end
    when Prism::ConstantReadNode, Prism::ConstantPathNode
      parts = node.full_name_parts rescue nil # rubocop:disable Style/RescueModifier
      # Dynamic paths like `foo::Bar` can't be checked statically.
      if parts
        parts = [nil] + parts if node.full_name.start_with?('::')
        refs << { file: file, line: node.location.start_line, parts: parts, scopes: scopes }
      end
      return
    end
    node&.compact_child_nodes&.each { |child| collect.call(child, scopes, refs, file) }
  end

  # Run in the fresh process: load the gem, then resolve each reference the way
  # Ruby's constant lookup does (lexical scopes, then the innermost scope's
  # ancestors, then Object). Prints the ones that don't resolve.
  resolver = <<~'RUBY'
    refs = Marshal.load($stdin.binmode.read)
    require 'heighliner'
    Dir["#{ARGV[0]}/lib/**/*.rb"].sort.each { |f| require f }

    refs.each do |ref|
      first, *rest = ref[:parts]
      scopes = ref[:scopes].map do |s|
        s.start_with?('<<') ? Object.const_get(s.delete_prefix('<<')).singleton_class : Object.const_get(s)
      end
      found =
        if first.nil?
          Object
        elsif (scope = scopes.find { |s| s.const_defined?(first, false) })
          scope.const_get(first, false)
        elsif (scopes.first || Object).const_defined?(first)
          (scopes.first || Object).const_get(first)
        end
      found = rest.reduce(found) do |mod, part|
        break nil unless mod.is_a?(Module) && mod.const_defined?(part)
        mod.const_get(part)
      end
      puts "#{ref[:file]}:#{ref[:line]} #{ref[:parts].join('::')}" if found.nil?
    end
  RUBY

  it 'resolves every constant the code mentions, with only the gem loaded' do
    files = Dir["#{root}/lib/**/*.rb"] + ["#{root}/exe/heighliner"]
    refs = files.sort.flat_map do |path|
      [].tap do |found|
        collect.call(Prism.parse_file(path).value, [], found, path.delete_prefix("#{root}/"))
      end
    end

    out, status = Open3.capture2e(
      { 'RUBYOPT' => nil },
      RbConfig.ruby, '-rbundler/setup', "-I#{root}/lib", '-e', resolver, root,
      stdin_data: Marshal.dump(refs), chdir: root
    )

    expect(status).to be_success, out
    expect(out).to be_empty, "these constants don't resolve once the gem is loaded " \
                             "on its own (missing a require?):\n#{out}"
  end
end
