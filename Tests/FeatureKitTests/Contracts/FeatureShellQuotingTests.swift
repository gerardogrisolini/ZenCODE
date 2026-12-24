import Testing
@testable import FeatureKit

@Suite
struct FeatureShellQuotingTests {
    /// The exact text is part of what an "always" approval is remembered by.
    @Test
    func anArgumentIsQuotedOnlyWhenItNeedsTo() {
        let arguments = [
            "main": "main",
            "HEAD:refs/heads/a_b-c.d@x%+=,": "HEAD:refs/heads/a_b-c.d@x%+=,",
            "": "''",
            "a b": "'a b'",
            "it's": #"'it'\''s'"#,
            "~/x": "'~/x'",
            "$(rm)": "'$(rm)'",
            "a\nb": "'a\nb'",
            "é": "'é'",
        ]
        for (argument, quoted) in arguments {
            #expect(FeatureShellQuoting.quoted(argument) == quoted)
        }
    }
}
