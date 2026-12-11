# frozen_string_literal: true

module Heighliner
  module CliOptions
    def option(*option)
      @options ||= []
      @options << option
    end

    def options
      @options || []
    end

    # Options are parsed only up to the first non-option word; everything from
    # there on is left in ARGV untouched, for commands that pass a command line
    # on (login, root, up, attach). Otherwise `login rspec -fd` loses its `-fd`.
    def passthrough_args
      @passthrough_args = true
    end

    def passthrough_args?
      @passthrough_args || false
    end
  end
end
