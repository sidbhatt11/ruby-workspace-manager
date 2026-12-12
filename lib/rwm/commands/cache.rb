# frozen_string_literal: true

module Rwm
  module Commands
    class Cache
      def initialize(argv)
        @argv = argv
      end

      def run
        subcommand = @argv.shift

        case subcommand
        when "clean"
          clean
        when nil
          raise UsageError, "rwm cache needs a subcommand. Usage: rwm cache clean [<package>]"
        else
          raise UsageError, "unknown cache subcommand: #{subcommand}. Usage: rwm cache clean [<package>]"
        end
      end

      private

      def clean
        workspace = Workspace.find
        package_name = @argv.shift

        if package_name
          workspace.find_package(package_name) # validates package exists
          TaskCache.clean(workspace, package_name: package_name)
          puts "Cleared cache for #{package_name}."
        else
          TaskCache.clean(workspace)
          puts "Cleared all cached task results."
        end

        0
      end
    end
  end
end
