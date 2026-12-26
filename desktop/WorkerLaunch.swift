import Foundation

// Same confinement for saved programs and transient drawing code.
func configureWorker(_ process:Process,in bundle:URL)throws {
    // Foundation may shorten /private/tmp to /tmp. Seatbelt matches the
    // physical path; use that exact string for both the profile and exec.
    let path=bundle.appendingPathComponent("MacOS/ox-program").path
    guard let resolved=realpath(path,nil) else{throw CocoaError(.fileReadNoSuchFile)}
    defer{free(resolved)}
    let bin=String(cString:resolved)
    let profile=bundle.appendingPathComponent("Resources/program.sb")
    process.executableURL=URL(fileURLWithPath:"/usr/bin/sandbox-exec")
    process.arguments=["-D","BIN="+bin,"-f",profile.path,bin]
    process.currentDirectoryURL=URL(fileURLWithPath:"/")
    process.environment=["JSC_useJIT":"false","PATH":"/usr/bin:/bin","HOME":"/var/empty"]
}
