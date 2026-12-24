//
//  LocalExecCommandParser+Environment.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  Which variables matter to what a command runs.
//

import Foundation

extension LocalExecCommandParser {
    /// Whether setting `name` in the environment of an executable cannot make it
    /// run or load anything, whatever the value: only the language, the time
    /// zone, the look of the output, or its buffering change.
    static func isHarmlessEnvironmentName(_ name: String) -> Bool {
        harmlessEnvironmentNames.contains(name)
            || name.hasPrefix("LC_")
            || name.hasPrefix("CLICOLOR")
    }

    private static let harmlessEnvironmentNames: Set<String> = [
        "LANG", "LANGUAGE", "TZ",
        "TERM", "COLORTERM", "NO_COLOR", "FORCE_COLOR", "COLUMNS", "LINES",
        "CI",
        // Buffering, byte-code caching, and backtraces of common toolchains.
        "NSUnbufferedIO", "PYTHONUNBUFFERED", "PYTHONDONTWRITEBYTECODE", "RUST_BACKTRACE"
    ]

    /// Whether changing the shell variable `name` can change what the commands
    /// after it run: the shell reads it itself, or it is often exported already,
    /// so that a new value reaches the executables.
    static func isSensitiveVariableName(_ name: String) -> Bool {
        sensitiveVariableNames.contains(name)
            || sensitiveVariablePrefixes.contains(where: name.hasPrefix)
            || sensitiveVariableSuffixes.contains(where: name.hasSuffix)
    }

    private static let sensitiveVariablePrefixes = [
        "GIT_", "LD_", "DYLD_", "LESSKEY", "BASH_FUNC_", "CARGO_", "npm_config_"
    ]
    private static let sensitiveVariableSuffixes = ["PAGER", "EDITOR", "_ASKPASS", "_functions"]

    private static let sensitiveVariableNames: Set<String> = [
        // What the shell looks commands up with, splits words with, or loads.
        "PATH", "path", "IFS", "HOME", "SHELL", "ENV", "BASH_ENV", "ZDOTDIR",
        "FPATH", "fpath", "CDPATH", "cdpath", "MODULE_PATH", "module_path",
        "NULLCMD", "READNULLCMD", "PS4", "PROMPT_COMMAND", "SHELLOPTS", "BASHOPTS", "POSIXLY_CORRECT",
        // The tables of commands, functions, and aliases that zsh and bash
        // expose as arrays.
        "commands", "functions", "aliases", "galiases", "saliases",
        "dis_functions", "dis_aliases", "dis_galiases", "dis_saliases", "BASH_CMDS", "BASH_ALIASES",
        // Programs that other programs start.
        "VISUAL", "LESS", "LESSOPEN", "LESSCLOSE", "BROWSER", "RSYNC_RSH", "CVS_RSH",
        "RUSTC", "RUSTC_WRAPPER", "SWIFT_EXEC",
        // Code, options, and configuration that interpreters and tools load.
        "PYTHONPATH", "PYTHONHOME", "PYTHONSTARTUP", "PYTHONUSERBASE", "PYTHONBREAKPOINT", "PYTHONINSPECT",
        "PYTHONWARNINGS", "PYTHONPLATLIBDIR", "PYTHONPYCACHEPREFIX",
        "PERL5OPT", "PERL5LIB", "PERLLIB", "PERL5DB", "RUBYOPT", "RUBYLIB", "GEM_HOME", "GEM_PATH", "BUNDLE_GEMFILE",
        "NODE_OPTIONS", "NODE_PATH", "JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "_JAVA_OPTIONS", "CLASSPATH",
        "LUA_INIT", "LUA_PATH", "LUA_CPATH", "PHPRC", "PHP_INI_SCAN_DIR", "R_PROFILE", "R_PROFILE_USER",
        "MAKEFLAGS", "GNUMAKEFLAGS", "MAKEFILES", "TAR_OPTIONS", "GCONV_PATH", "DEVELOPER_DIR", "XDG_CONFIG_HOME"
    ]
}

extension LocalExecCommandParser.Reader {
    /// Checks that a variable the command assigns cannot change what the rest of
    /// it runs.
    func checkAssignedName(_ name: String) throws {
        guard !LocalExecCommandParser.isSensitiveVariableName(name) else {
            throw incomplete("The command changes `\(name)`, which affects what it runs.")
        }
    }
}
