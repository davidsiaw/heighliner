# frozen_string_literal: true

module Heighliner
  # To implement a Heighliner plugin you must inherit from this class.
  # For example,
  #
  #   class MyPlugin < Plugin
  #     def on_init
  #       puts 'My plugin is loaded!'
  #     end
  #   end
  #
  # Then in your Kasierfile
  #
  #   plugin :my_plugin
  #
  # Plugins has access the Steerfile DSL. For example,
  #
  #   class Ruby < Plugin
  #     def on_init
  #       attach_mount 'Gemfile', '/usr/app/Gemfile'
  #       attach_mount 'Gemfile.lock', '/usr/app/Gemfile.lock'
  #     end
  #   end
  #
  class Plugin
    def initialize(steerfile)
      @steerfile = steerfile
    end

    def self.loaded?(name)
      Plugin.all_plugins.key?(name)
    end

    def self.inherited(plugin)
      super

      # Runs at load time, before -v is parsed, so it cannot follow -v.
      warn "INHERITED #{plugin}" if ENV['HEIGHLINER_DEBUG']

      # underscore class name
      name = plugin.to_s.split('::').last
                   .gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2')
                   .gsub(/([a-z\d])([A-Z])/, '\1_\2')
                   .gsub(/([a-z])(\d)/, '\1_\2')
                   .tr('-', '_').downcase

      Plugin.all_plugins[name.to_sym] = plugin
    end

    def self.all_plugins
      @all_plugins ||= {}
    end

    def on_init
      raise 'Please implement #on_init'
    end

    def method_missing(method_sym, *arguments, &block) # rubocop:disable all
      @steerfile.send(method_sym, *arguments, &block)
    end
  end
end

# Little stub to initialize the namespace
module Heighliner
  module Plugins
  end
end
