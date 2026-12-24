import Foundation

if FinderInstall.isAppOpen(CommandLine.arguments) {
    exit(FinderInstall.run())
}
exit(CLI.run(arguments: CommandLine.arguments))
