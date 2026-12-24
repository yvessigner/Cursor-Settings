import Foundation

// Commands run from the binary inside the installed app, never from a copy in
// the repo folder or .build (except the build steps `icon` and `preview`).
AppBundle.ensureRunningFromApp()

if FinderInstall.isAppOpen(CommandLine.arguments) {
    exit(FinderInstall.run())
}
exit(CLI.run(arguments: CommandLine.arguments))
