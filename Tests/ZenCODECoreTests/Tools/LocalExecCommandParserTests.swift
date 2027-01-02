//
//  LocalExecCommandParserTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  What the authorization of a `local.exec` command covers: an "Always" lasts
//  forever, so no command may hide another one.
//

import Dispatch
import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct LocalExecCommandParserTests {
    /// The identities of `command`, or `nil` when its analysis is incomplete.
    private static func identities(of command: String) -> [String]? {
        switch LocalExecCommandParser.authorizationAnalysis(in: command) {
        case .safe: []
        case let .candidates(candidates): candidates.map(\.identity)
        case .incomplete: nil
        }
    }

    // MARK: - Everyday commands

    static let everydayCommands: [(command: String, identities: [String])] = [
        ("git add -A && git commit -m \"Fix it\" && git push", ["git"]),
        ("git commit -m \"$(cat <<'EOF'\nDon't \"break\" (it)\n\n- one\nEOF\n)\" && git push", ["git", "cat"]),
        ("git -C /tmp/repo --no-pager log -p | head -50", ["git", "head"]),
        ("git -C \"$dir\" show stash@{0} --stat", ["git"]),
        ("swift test --filter 'A.*' 2>&1 | grep -E \"passed|failed\" | tail -5", ["swift", "grep", "tail"]),
        ("cd /tmp/x && make -j8 && ./run.sh --fast", ["make", "./run.sh"]),
        ("cat <<'EOF' > /dev/null\nprint(\"it's; rm -rf /\")\nEOF\npython3 /tmp/x.py", ["cat", "python3"]),
        ("cat 2>&1 <<EOF\nToday is $(date), it's `whoami`\nEOF", ["cat", "date", "whoami"]),
        ("cat <<-'END'\n\tindented $(rm x)\n\tEND\nls", ["cat", "ls"]),
        ("for f in *.swift; do echo \"$f\"; wc -l \"$f\"; done", ["wc"]),
        ("while IFS= read -r line; do grep -c \"$line\" big; done < <(sort a)", ["read", "grep", "sort"]),
        ("case $(uname) in Darwin) brew install jq ;; Linux|FreeBSD) apt-get install jq ;; esac",
         ["uname", "brew", "apt-get"]),
        ("case \"$x\" in\n  a|b)\n    ls\n    ;;\n  [0-9]*) cat f ;;\nesac", ["ls", "cat"]),
        ("if [[ $x =~ ^(foo|bar)$ ]]; then grep x y; elif test -f z; then rm z; fi", ["grep", "rm"]),
        ("[[ \"$f\" =~ \\.swift$|\\.md$ ]] && ls", ["ls"]),
        ("find . -type f -exec sh -c 'echo \"$1\"' _ {} \\;", ["find"]),
        ("find . -name '*.o' | xargs -I{} rm {}", ["find", "xargs"]),
        ("diff <(git show HEAD:a) a | head", ["diff", "git", "head"]),
        ("make > /dev/null 2>&1 & echo $!", ["make"]),
        ("command -v jq >/dev/null 2>&1 || brew install jq", ["brew"]),
        ("env | sort", ["env", "sort"]),
        ("nohup ./server > /dev/null 2>&1 &", ["./server"]),
        ("time for i in 1 2; do make; done", ["make"]),
        ("bash -c 'git status && ls'", ["git", "ls"]),
        ("bash -euo pipefail -c 'ls | head'", ["bash"]),
        ("ls foo\\\n  bar\\\n  baz", ["ls"]),
        ("set -e\ncd /tmp\n# don't stop here\nmkdir -p x", ["set", "mkdir"]),
        ("ls \"${dir:-.}\" \"${name//\\//_}\" \"${x//$'\\n'/ }\" ${#a[@]} \"${a[@]}\"", ["ls"]),
        ("mkdir -p a/{b,c} && touch a/{b,c}/{1..3}", ["mkdir", "touch"]),
        ("awk '{ if ($3 > 500) print $1 }' f; sed \"s/'//g\" f", ["awk", "sed"]),
        ("cd x 2>/dev/null && ls; : >&2; printf 'a\\n' >&2", ["cd", "ls", ":", "printf"]),
        ("rm -f x || { echo fail; exit 1; }", ["rm", "exit"]),
        ("x=1; ls $x \"/tmp/a.$$\" /tmp/b.$$ \"$\" '$'", ["ls"]),
        ("T=$(mktemp -d); swiftc a.swift -o $T/a", ["mktemp", "swiftc"]),
        ("arr=(a b); for f in \"${arr[@]}\"; do arr+=(\"$f\"); done; ls", ["ls"]),
        ("export PATH=\"/opt/bin:$PATH\"; brew list", ["export", "brew"]),
        ("trap 'rm -f x' EXIT; eval \"ls\"; . ./env.sh; alias l=ls; hash -p /x ls",
         ["trap", "eval", ".", "alias", "hash"]),
        ("sudo rm x; ./git status", ["sudo", "./git"])
    ]

    @Test(arguments: everydayCommands)
    func everydayCommandKeepsItsIdentities(command: String, identities: [String]) {
        #expect(Self.identities(of: command) == identities)
    }

    /// A command that runs only harmless built-ins is still asked for.
    @Test
    func commandWithoutExecutablesIsIncomplete() {
        #expect(LocalExecCommandParser.authorizationAnalysis(in: " \n") == .safe)
        for command in ["echo hello", "x=1", "echo $((1 + 2))", "FOO=1 true"] {
            #expect(Self.identities(of: command) == nil, "\(command)")
        }
    }

    // MARK: - Hidden commands

    /// Commands that run `touch MARK` in at least one shell, or would if the
    /// shell read them another way. Every one is written by hand, runs nothing
    /// but `touch` and harmless commands, and calls no function from itself.
    static let hostileCommands: [String] = [
        // Quoting.
        #"ls "$(echo '"')"; touch MARK"#,
        #"ls $'\''; touch MARK #'"#,
        #"ls $'\'; touch MARK #'"#,
        #"ls $$'\''; touch MARK #'"#,
        #"ls "${x:-'}"; touch MARK; ls "'}""#,
        "ls \"${x:-{}}\"; touch MARK",
        "ls ${x:-\\}$(touch MARK)}",
        "ls \"$\\\n(touch MARK)\"",
        "ls 'a'\u{301}; touch MARK; echo 'b'",
        "true # x\r\ntouch MARK",
        "ls;#'\ntouch MARK #'",
        "to\\\nuch MARK",
        // Function definitions.
        "ls () { touch MARK; }; ls",
        "function ls { touch MARK; }; ls",
        "function ls () { touch MARK; }; ls",
        "ls ()\n{\n  touch MARK\n}\nls",
        "ls () touch MARK; ls",
        "() { touch MARK }",
        "() touch MARK",
        "ls $(() touch MARK )",
        "function a b { touch MARK }; b",
        // Substitutions.
        "ls =(touch MARK)",
        "x==(touch MARK); ls $x",
        "ls <(touch MARK)",
        "ls $((touch MARK); ls)",
        "((touch MARK); ls)",
        "ls $((x[$(touch MARK)]))",
        "ls $(case a in a) touch MARK;; esac)",
        "ls $(true # '\n); touch MARK #'",
        "echo \"$(case a in a) echo \";touch MARK;\" ;; esac)\"",
        "x[$(touch MARK)]=1; ls",
        "ls ${x:-`touch MARK`}",
        // Here-documents.
        "cat <<EOF;\nfoo\nEOF\ntouch MARK",
        "cat <<EOF\nit's $(touch MARK)\nEOF",
        "cat <<EOF\n EOF\n'\nEOF\ntouch MARK #'",
        "cat <<EOF\nEO\\\nF\ntouch MARK\nEOF",
        "cat <<A <<B\na\nA\nb\nB\ntouch MARK",
        "ls \"$(cat <<'EOF'\n) $(touch MARK)\nEOF\n)\"",
        "ls \"$(cat <<'EOF'\n'\nEOF\n)\"; echo ')\"; touch MARK #'",
        // Compound commands, with the short forms of zsh.
        "for ((i=0;i<1;i++)) { touch MARK; }",
        "for x (a) touch MARK",
        "set -- a; for x do touch MARK; done",
        "if (true) touch MARK",
        "if [[ a == b ]] { echo a } else { touch MARK }",
        "{ echo a } always { touch MARK }",
        "repeat 1 { touch MARK }",
        ">f { touch MARK; }",
        "case a in (a b) ls ;; a) touch MARK;; esac",
        "[[ a || touch MARK ]]",
        "x=1 [[ a || touch MARK ]]",
        "command [[\ntouch MARK",
        "true #<<a\ntouch MARK",
        "i\\\nf touch MARK; then ls; fi",
        // Wrappers and options.
        "exec -a git touch MARK",
        "env -S 'touch MARK' git",
        "env - touch MARK",
        "ENV touch MARK",
        "\\env touch MARK",
        "time -p touch MARK",
        "time -f git touch MARK",
        "sh -c -e 'touch MARK'",
        "SH -c 'touch MARK'",
        "ls &>/dev/null touch MARK",
        "{,touch,MARK}",
        "x=touch; $x MARK",
        // Values that the shell evaluates.
        "ls *(e:touch MARK:)",
        "ls ${x:-*(e:touch MARK:)}",
        "x='$(touch MARK)'; ls ${(e)x}",
        "x='$(touch MARK)'; ls ${x@P}",
        "x='a[$(touch MARK)]'; ls $((x))",
        "x='a[$(touch MARK)]'; [[ $x -eq 1 ]]; ls",
        "x='a[$(touch MARK)]'; ls ${!x}",
        "ls ${ touch MARK;}",
        "commands[ls]=/usr/bin/touch; ls MARK",
        "functions[ls]='touch MARK'; ls",
        "NULLCMD=touch; > MARK"
    ]

    /// Whether `command` can run `touch` without asking for it.
    private static func hidesTouch(_ command: String) -> Bool {
        identities(of: command).map { !$0.contains("touch") } ?? false
    }

    @Test(arguments: hostileCommands)
    func hiddenCommandIsListedOrTheAnalysisIsIncomplete(command: String) {
        #expect(!Self.hidesTouch(command))
    }

    /// The expectations above against the shells themselves: a command that
    /// makes the marker must not hide the `touch` that made it.
    @Test(.timeLimit(.minutes(2)), arguments: ["zsh", "bash", "dash"])
    func shellsRunNothingTheParserDoesNotTell(shell: String) async throws {
        guard let executable = ["/bin/\(shell)", "/usr/bin/\(shell)"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) else {
            return
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-exec-shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // A file for the patterns to match.
        try Data().write(to: directory.appendingPathComponent("file"))

        let marker = directory.appendingPathComponent("MARK")
        var hits = 0
        for command in Self.hostileCommands {
            try await Self.run(executable, command, in: directory)
            if FileManager.default.fileExists(atPath: marker.path) {
                hits += 1
                #expect(!Self.hidesTouch(command), "\(shell) runs \(command)")
                try FileManager.default.removeItem(at: marker)
            }
        }
        // Guards against a comparison that silently runs nothing.
        #expect(hits > 20)
    }

    private static func run(_ shell: String, _ command: String, in directory: URL) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", command]
        process.currentDirectoryURL = directory
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": directory.path, "ZDOTDIR": directory.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do {
                try process.run()
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                    if process.isRunning {
                        process.terminate()
                    }
                }
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }

    // MARK: - Environment

    @Test(arguments: [
        ("LC_ALL=C TZ=UTC NO_COLOR=1 git log", ["git"]),
        ("COLUMNS=$(tput cols) git log", ["tput", "git"]),
        ("env LANG=C -- git log", nil),
        ("PATH=/tmp/evil git status", ["PATH=/tmp/evil git"]),
        ("GIT_EXTERNAL_DIFF='touch M; true' git diff", ["GIT_EXTERNAL_DIFF='touch M; true' git"]),
        ("env GIT_EXTERNAL_DIFF=\"touch M\" git diff", ["GIT_EXTERNAL_DIFF='touch M' git"]),
        ("env -- 'A=1' git log", ["A=1 git"]),
        ("C=3 LC_ALL=C env A=1 nohup git log", ["C=3 LC_ALL=C A=1 git"]),
        ("A='it'\\''s' B= git log", ["A='it'\\''s' B='' git"]),
        ("A=\"~/x\" git log", ["A='~/x' git"]),
        ("FOO=1 bash -c 'git log'", ["FOO=1 bash", "git"]),
        ("PATH=/tmp/evil:$PATH git status", nil),
        ("A=$(ls) git log", nil),
        ("A=`ls` git log", nil),
        ("A=~/x git log", nil),
        ("A=/x:~/y git log", nil),
        ("A=*.txt git log", nil),
        ("A=(1 2) git log", nil),
        ("A+=1 git log", nil),
        ("env A={1,2} git log", nil),
        ("env $A git log", nil),
        ("env -i git log", nil),
        ("env -u A git log", nil),
        ("env -C /tmp git log", nil),
        ("env --chdir=/tmp git log", nil),
        ("env -P /tmp git log", nil),
        ("env FOO=1 true; ls", nil),
        ("exec -c git log", nil)
    ] as [(String, [String]?)])
    func environmentIsPartOfTheIdentity(command: String, identities: [String]?) {
        #expect(Self.identities(of: command) == identities)
    }

    /// A shell variable does not reach the executables unless it is exported,
    /// so only the names that matter anyway count.
    @Test
    func isolatedAssignmentsOfSensitiveNamesMakeTheAnalysisIncomplete() {
        for name in [
            "PATH", "path", "IFS", "BASH_ENV", "ENV", "ZDOTDIR", "fpath", "HOME", "SHELL", "EDITOR", "MANPAGER",
            "GIT_SSH_COMMAND", "LD_PRELOAD", "DYLD_INSERT_LIBRARIES", "PYTHONPATH", "PERL5OPT", "NODE_OPTIONS"
        ] {
            for command in [
                "\(name)=/x; git status", "\(name)+=(/x)\ngit status", "(\(name)=/x; git status)",
                "for \(name) in /x; do git status; done", "read \(name); git status",
                "printf -v \(name) /x; git status", "typeset \(name)=/x; git status",
                "local \(name)=/x; git status", "\(name)=/x : ; git status", ": ${\(name):=/x}; git status"
            ] {
                #expect(Self.identities(of: command) == nil, "\(command)")
            }
        }
        #expect(Self.identities(of: "set -A path /x; git status") == nil)
        #expect(Self.identities(of: "set -k; git PATH=/x status") == nil)
        #expect(Self.identities(of: "PATH=/x cd . && ls") == ["ls"])
        #expect(Self.identities(of: "IFS=, read -r a b; ls") == ["read", "ls"])
    }

    // MARK: - Git options

    @Test(arguments: [
        ("git -c alias.x='!touch M' x", ["git -c 'alias.x=!touch M'"]),
        ("git -C /tmp -c a=b --no-pager -c 'c=d e' log", ["git -c a=b -c 'c=d e'"]),
        ("GIT -c a=b log", ["GIT -c a=b"]),
        ("A=1 /usr/bin/git -c a=b log", ["A=1 /usr/bin/git -c a=b"]),
        ("git --exec-path=/tmp/evil status", ["git --exec-path=/tmp/evil"]),
        ("git --config-env a=B log", ["git --config-env=a=B"]),
        ("git --exec-path; git log -c a=b", ["git"]),
        ("git -c \"a=$x\" log", nil),
        ("git $options log", nil),
        ("git {-c,alias.x=y} x", nil),
        ("git --unknown x -c a=b log", nil)
    ] as [(String, [String]?)])
    func gitOptionsThatRunCodeArePartOfTheIdentity(command: String, identities: [String]?) {
        #expect(Self.identities(of: command) == identities)
    }

    // MARK: - What is not fixed

    /// An executable that is not fixed has no identity to remember, and a shell
    /// program that is not fixed needs the authorization of the shell.
    @Test
    func namesAndProgramsThatAreNotFixed() {
        for command in ["$x a", "\"$BIN\" --version", "$T/a", "$(which ls) a", "ls; \"$@\"", "/opt/*/bin/x"] {
            #expect(Self.identities(of: command) == nil, "\(command)")
        }
        #expect(Self.identities(of: "bash -c \"cd $D && make\"") == ["bash", "make"])
        #expect(Self.identities(of: "x='; touch M'; bash -c \"ls $x\"") == ["bash", "ls"])
        #expect(Self.identities(of: "sh -c \"$x\"") == ["sh"])
        #expect(Self.identities(of: "sh -c '\"$@\"' _ touch M") == nil)
    }

    @Test
    func namesAreReadWithoutTheirQuotes() {
        #expect(Self.identities(of: "\\git status; \"git\" log; g'i't log") == ["git"])
        #expect(Self.identities(of: "'/Apps/My App/x' -v; /Apps/My\\ App/x") == ["'/Apps/My App/x'"])
        #expect(Self.identities(of: "~/bin/tool x; ~/'My App/x'") == ["~/bin/tool", "~/'My App/x'"])
        #expect(Self.identities(of: "git\u{A0}status") == ["'git\u{A0}status'"])
        #expect(Self.identities(of: "ls\r\ngit log\r\n") == nil)
        #expect(Self.identities(of: "g\u{200D}it log") == nil)
        #expect(Self.identities(of: "ls\0") == nil)
    }

    // MARK: - Limits

    @Test
    func nestingAndCountsAreLimited() {
        let nested = { (count: Int) in (0..<count).reduce("ls") { inner, _ in "$(\(inner))" } }
        #expect(Self.identities(of: "cat \(nested(7))") == nil) // `$(ls)` is no fixed name.
        #expect(Self.identities(of: String(repeating: "ls $(", count: 7) + "rm x" + String(repeating: ")", count: 7))
            == ["ls", "rm"])
        #expect(Self.identities(of: String(repeating: "ls $(", count: 8) + "rm x" + String(repeating: ")", count: 8))
            == nil)
        #expect(Self.identities(of: (0..<64).map { "a\($0)" }.joined(separator: ";"))?.count == 64)
        #expect(Self.identities(of: (0..<65).map { "a\($0)" }.joined(separator: ";")) == nil)
        for opening in [
            "$(", "${x:-", "\"$(", "(", "((", "$((", "<(", "case a in a) ", "[[ ( ", "x=(", "${", "`\\`", "a[", "f() {"
        ] {
            #expect(Self.identities(of: String(repeating: opening, count: 20_000)) == nil, "\(opening)")
        }
    }

    @Test
    func longCommandsAreReadInOnePass() {
        let line = "it's a \"line\" (with) $HOME and more text to read\n"
        let body = String(repeating: line, count: 10_000)
        #expect(Self.identities(of: "cat <<'EOF'\n\(body)EOF\nls") == ["cat", "ls"])
        #expect(Self.identities(of: "cat <<EOF\n\(body)$(date)\nEOF\nls") == ["cat", "date", "ls"])
        #expect(Self.identities(of: "git commit -m \"$(cat <<'EOF'\n\(body)EOF\n)\"") == ["git", "cat"])
        #expect(Self.identities(of: String(repeating: "ls \"$x\" | grep a\n", count: 20_000)) == ["ls", "grep"])
    }

    // MARK: - Approvals

    private static func manifest(_ entries: [String]) -> AgentPermissionsManifest {
        AgentPermissionsManifest(localExecAllowedCommands: entries)
    }

    private static func request(_ command: String) -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: "session", toolCallID: UUID().uuidString, toolName: "local.exec", title: "Run",
            kind: "execute", command: command, workingDirectory: "/tmp"
        )
    }

    private func withSupportDirectory(_ body: () async throws -> Void) async throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-exec-parser-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }
        try await AppStorageDirectory.withSupportDirectoryURL(support, operation: body)
    }

    @Test
    func approvedExecutablesCoverNoHiddenCommand() async throws {
        try await withSupportDirectory {
            let approved = Self.manifest(["git", "ls", "echo", "cat", "env", "set", "read", "printf"])
            func isAllowed(_ command: String) -> Bool {
                LocalExecPermissionPolicy.isAlwaysAllowed(Self.request(command), unsaved: approved)
            }
            #expect(isAllowed("git status && ls -la"))
            #expect(isAllowed("LC_ALL=C git log | cat"))
            for command in Self.hostileCommands + [
                "PATH=/tmp/evil:$PATH git status", "PATH=/tmp/evil; git status", "PATH=/tmp/evil git status",
                "GIT_EXTERNAL_DIFF='touch M; true' git diff", "env GIT_EXTERNAL_DIFF=x git diff",
                "git -c alias.x='!touch M' x", "GIT -c alias.x='!touch M' x"
            ] {
                #expect(!isAllowed(command), "\(command)")
            }
        }
    }

    /// An executable grant does not cover arithmetic on an unknown value.
    @Test
    func dynamicArithmeticRequiresTheExactCommand() {
        let approved = Self.manifest(["cat", "ls", "sleep", "touch", "wc"])
        #expect(LocalExecPermissionPolicy.isCovered(Self.request("ls $((2 * (3 + 1)))"), by: [approved]))

        let dynamic = "n=$(cat f); ls $((n + 1))"
        for command in [
            dynamic,
            "echo \"$(( $(wc -l < a.txt) + 1 ))\"",
            // Even a counter is a variable: the parser does not run the loop.
            "for ((i=0;i<3;i++)); do sleep $i; done",
            "i=0; while (( i < 3 )); do ((i++)); done; ls",
            "n=0; while [ $n -lt 5 ]; do n=$((n+1)); touch \"f$n\"; done",
            "a[$n]=1; ls", "ls \"${a[@]:$n}\"", "[[ $n -eq 1 ]] && ls", "[ \"$x\" \"$operator\" 1 ] && ls"
        ] {
            #expect(LocalExecPermissionPolicy.isCovered(Self.request(command), by: [approved]) == false, "\(command)")
        }

        let saved = LocalExecPermissionPolicy.adding(Self.request(dynamic), to: approved)
        #expect(saved.localExecAllowedCommands == approved.localExecAllowedCommands)
        #expect(LocalExecPermissionPolicy.isCovered(Self.request(dynamic), by: [saved]))
        #expect(LocalExecPermissionPolicy.isCovered(Self.request(dynamic + "; ls"), by: [saved]) == false)
    }

    /// The shell writes the file of a redirection, so the approval of an
    /// executable does not cover it. An "Always" is then for the exact command.
    @Test
    func approvedExecutablesCoverNoFileThatTheShellWrites() async throws {
        try await withSupportDirectory {
            let approved = Self.manifest(["echo", "ls", "cat", "git"])
            func isAllowed(_ command: String) -> Bool {
                LocalExecPermissionPolicy.isAlwaysAllowed(Self.request(command), unsaved: approved)
            }
            for command in [
                "echo x 2>/dev/null", "echo x 2>&1", "echo x >&2", "ls > /dev/null 2>&1 | cat", "ls 2>&-",
                "cat < /tmp/f", "cat <<< x", "cat <<EOF\nx > /tmp/f\nEOF", "{ ls; } 2>/dev/stderr"
            ] {
                #expect(isAllowed(command), "\(command)")
            }
            for command in [
                "echo x > /tmp/f", "echo x >> /tmp/f", "echo x >| /tmp/f", "echo x &> /tmp/f", "ls 2>/tmp/f",
                "cat <> /tmp/f", "ls >& /tmp/f", "ls > \"$f\"", "ls > >(cat)", "ls > ~/f",
                "ls | echo x >> /tmp/f", "ls && echo x >> /tmp/f", "(ls > /tmp/f)", "(ls) > /tmp/f", "{ ls; } > /tmp/f",
                "for f in a; do ls; done > /tmp/f", "ls \"$(echo x > /tmp/f)\"", "bash -c 'ls > /tmp/f'"
            ] {
                #expect(!isAllowed(command), "\(command)")
            }

            let command = "echo x >> /tmp/f"
            try LocalExecPermissionPolicy.saveAlwaysAllowed(Self.request(command))
            let saved = try AgentPermissionsManifestStore.loadRequired()
            #expect(saved.localExecAllowedCommands.isEmpty && saved.allowedOperations.map(\.command) == [command])
            #expect(isAllowed(command) && !isAllowed("echo y >> /tmp/f"))
        }
    }

    /// An approval with an environment covers any argument, but no other
    /// environment and not the executable alone.
    @Test
    func alwaysRemembersTheEnvironmentExactly() async throws {
        try await withSupportDirectory {
            for command in ["GIT_PAGER=cat git log -3", "git -c core.pager=cat log", "'/Apps/My App/x' -v"] {
                try LocalExecPermissionPolicy.saveAlwaysAllowed(Self.request(command))
            }
            let saved = try AgentPermissionsManifestStore.loadRequired()
            #expect(saved.localExecAllowedCommands
                == ["GIT_PAGER=cat git", "git -c core.pager=cat", "'/Apps/My App/x'"])
            // The public initializer reads every identity back as itself.
            #expect(Self.manifest(saved.localExecAllowedCommands) == saved)

            for (command, isAllowed) in [
                ("env GIT_PAGER='cat' git show HEAD", true), ("git -c core.pager=cat show", true),
                ("\"/Apps/My App/x\" --other", true), ("git log", false), ("GIT_PAGER=less git log", false),
                ("GIT_PAGER=CAT git log", false), ("GIT_PAGER=cat GIT log", false),
                ("git -c core.pager=Cat log", false),
                ("GIT_PAGER=cat git -c core.pager=cat log", false), ("'/apps/my app/x'", false)
            ] {
                #expect(LocalExecPermissionPolicy.isAlwaysAllowed(Self.request(command)) == isAllowed, "\(command)")
            }

            // A command that is not told whole is remembered as it is.
            let dynamic = "\"$BIN\" --version"
            try LocalExecPermissionPolicy.saveAlwaysAllowed(Self.request(dynamic))
            #expect(LocalExecPermissionPolicy.isAlwaysAllowed(Self.request(dynamic)))
            #expect(!LocalExecPermissionPolicy.isAlwaysAllowed(Self.request("\"$BIN\" --other")))
        }
    }

    @Test
    func savedIdentitiesReadBackAsThemselves() {
        let identities = [
            "git", "~/bin/tool", "~/'My App/x'", "'/Apps/My App/x'", "GIT_PAGER=cat git", "A='it'\\''s' B='' git",
            "git -c 'alias.x=!touch M' -c a=b", "git --exec-path=/x", "FOO=1 bash", ":", "true", "[", "[[", "((",
            "echo", "printf", "exec", "env", "time", ">", "2>", "<f", "'[['", "'if'"
        ]
        #expect(Self.manifest(identities).localExecAllowedCommands == identities)
        // A command, as earlier versions saved it, stands for its executables.
        #expect(Self.manifest(["cd /x && git status", "GIT"]).localExecAllowedCommands == ["git"])
        #expect(Self.manifest(["$(", "\"$x\""]).localExecAllowedCommands == [])
    }

    @Test
    func onlyPlainNamesAreComparedIgnoringCase() throws {
        let saved = try JSONDecoder().decode(AgentPermissionsManifest.self, from: Data("""
            {"version": 1, "localExecAllowedCommands": ["Git", "A=b git", "/Apps/My App/x"]}
            """.utf8))
        #expect(saved.containsLocalExecAllowedCommand("git"))
        #expect(saved.containsLocalExecAllowedCommand("A=b git"))
        #expect(!saved.containsLocalExecAllowedCommand("a=b git"))
        #expect(!saved.containsLocalExecAllowedCommand("A=B git"))
        #expect(!saved.containsLocalExecAllowedCommand("A=b"))
        // Earlier versions saved a path with blanks without quotes.
        #expect(saved.containsLocalExecAllowedCommand("'/Apps/My App/x'"))
        #expect(!saved.containsLocalExecAllowedCommand("'/apps/my app/x'"))
    }

    // MARK: - Emphasis

    /// The consent card marks what the identities name.
    @Test(arguments: [
        ("cd x && git status | head", ["git", "head"]),
        ("GIT_PAGER=cat env LC_ALL=C git log", ["GIT_PAGER=cat", "LC_ALL=C", "git"]),
        ("LC_ALL=C git log", ["git"]),
        ("git -C /tmp -c 'a=b c' log", ["git", "-c", "'a=b", "c'"]),
        ("bash -c 'git status; \"ls\" x'", ["git", "ls"]),
        ("bash -c \"ls $x\"", ["bash", "ls"]),
        ("echo `date` \"$(wc -l < f)\"", ["date", "wc"]),
        ("ls \"é\u{301}\" 👩‍👩‍👧; git log", ["ls", "git"]),
        // The executables are known, what one of them is given is not fixed.
        ("cd /x && DIR=$(mktemp -d /x.XXX) swift test 2>&1 | grep -E 'a|b' | head -40",
         ["mktemp", "swift", "grep", "head"]),
        ("swift build; echo \"--\"; DIR=$(mktemp -d) swift test", ["swift", "mktemp", "swift"]),
        ("PATH=$x:$PATH git status; GIT_PAGER=cat git log", ["git", "GIT_PAGER=cat", "git"]),
        ("git -c \"a=$x\" log; git $options log; ls", ["git", "git", "ls"]),
        ("A=$x bash -c 'git log'", ["bash", "git"]),
        // A payload that is not told whole leaves the shell, as its identity.
        ("bash -c \"A=$x git log\"", ["bash"]),
        // An executable is not known.
        ("ls; $x a", []),
        ("A=$x git log; $x a", []),
        ("env A=$x git log", []),
        ("PATH=/x; git status", []),
        ("env -i git log", [])
    ] as [(String, [String])])
    func consentCardMarksTheIdentities(command: String, marked: [String]) {
        let line = ChatConsentCommandLine(request: Self.request(command))
        #expect(line.runs.filter(\.isExecutable).map(\.text) == marked)
        #expect(line.text == command)
    }

    /// A line marks every executable or none, also when it is approved as a
    /// whole: a partial list would hide what it leaves out.
    @Test(arguments: hostileCommands)
    func consentCardMarksTheHiddenCommandOrNothing(command: String) {
        for command in [command, "A=$x ls; \(command)"] {
            let marked = ChatConsentCommandLine(request: Self.request(command))
                .runs.filter(\.isExecutable).map(\.text).joined()
            #expect(marked.isEmpty || marked.contains("touch"), "\(command)")
        }
    }

    /// The card tells an "Always" for the executables from one for the exact
    /// command, which the emphasis alone does not.
    @Test
    func consentCardTellsWhatAlwaysCovers() {
        let executables = ChatConsentText.alwaysScopeText(forToolName: "local.exec")
        let exactRequest = ChatConsentText.alwaysScopeText(forToolName: "sample.push")
        for (command, scope) in [
            ("cd x && git status | head", executables), ("DIR=/x swift test", executables),
            ("DIR=$(mktemp -d) swift test", exactRequest), ("$x a", exactRequest)
        ] {
            #expect(ChatConsentText.alwaysScopeText(for: Self.request(command)) == scope, "\(command)")
        }
    }
}
