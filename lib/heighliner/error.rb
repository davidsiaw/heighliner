# frozen_string_literal: true

module Heighliner
  # Base class for Heighliner-related errors.
  class Error < StandardError
  end

  # Raised when a command exits with non-zero exit status.
  class CmdError < Error
    def initialize(cmd, status, output: [])
      message = "ERROR\n#{cmd}\n- exited with code #{status}"
      message += "\n--- last output ---\n#{output.join("\n")}" unless output.empty?
      super(message)
    end
  end
end
