//
//  ZenMarkdownStreamingTests.swift
//  ZenApp
//
//  The incremental parse of streaming Markdown equals a full parse for every
//  prefix, parses only the tail, and keeps the highlighting of the blocks
//  that no longer change.
//

import Foundation
import Testing

@testable import ZenAppMarkdown

/// A document with every construct whose extent a blank line does not end,
/// or that a later line could join to an earlier one.
private let mixedDocument = """
# Streaming title

A paragraph with **bold**, *emphasis*, `code` and a [link](https://example.com).
It continues on a second line.

- first item
- second item

- loose item after a blank line
  continued inside the item

  second paragraph of the item
1. ordered after bullets

2. second ordered

10) other delimiter
* star bullet

+ plus bullet

> a quote
> on two lines

> a second quote
lazy continuation

```swift
let a = 1

let b = 2
```

~~~
tilde fence

~~~

- item with a fence
  ```
  inside the item

  still inside
```
the column-0 fence above closed the item and opened this block

still in that block
```

| a | b |
|:--|--:|
| 1 | 2 |

| x |
|---|
| y |
no pipes row

<!-- a comment

with a blank line -->

<div>
html block
</div>

    indented code

    more indented code

Setext heading
==============

Another setext
---

***
- - -

```ts
interface A { [key: string]: number }
```

- [x] done task

- [ ] open task

Final paragraph without a newline
"""

/// Streams `document` one character at a time, like the transcript does with
/// tokens, and checks every version against a full parse.
///
/// - Returns: The UTF-8 length parsed for each version.
@discardableResult
private func expectStreamsLikeAFullParse(_ document: String) -> [Int] {
    var anchor: ZenMarkdownStreamAnchor?
    var prefix = ""
    var parsedLengths: [Int] = []
    for character in document {
        prefix.append(character)
        let result = ZenMarkdownStreamingParser.parse(prefix, reusing: anchor)
        #expect(result.blocks == ZenMarkdownParser.blocks(from: prefix), "\(prefix.debugDescription)")
        parsedLengths.append(result.parsedLength)
        if let next = result.anchor {
            if next.length > 0, next.length != anchor?.length {
                // The anchor's blocks are those of a full parse of its prefix.
                #expect(ZenMarkdownParser.blocks(from: next.prefix) == next.blocks, "\(next.prefix.debugDescription)")
                #expect(next.prefix.hasSuffix("\n"))
            }
            anchor = next
        }
    }
    return parsedLengths
}

@Suite("ZenMarkdownStreamingParser")
struct ZenMarkdownStreamingParserTests {



    @Test("CRLF line endings and Unicode text stream correctly")
    func lineEndingsAndUnicode() {
        expectStreamsLikeAFullParse("a\r\n\r\nb\r\n\r\n- c\r\n\r\nd\r\n")
        expectStreamsLikeAFullParse("Café ☕️ 東京\n\n- élan\n\nZoë 👩‍👩‍👧\n\n```\n✓\n\n✗\n```\n\ne\u{301}\n\nend\n")
    }



}

@Suite("ZenMarkdownStreamAnchors")
struct ZenMarkdownStreamAnchorsTests {
    private func anchor(_ text: String, length: Int) -> ZenMarkdownStreamAnchor {
        ZenMarkdownStreamAnchor(source: text, length: length, blocks: [])
    }



    @Test("the cached streaming parse equals a full parse for every prefix")
    func cachedStreaming() {
        var prefix = ""
        for character in mixedDocument {
            prefix.append(character)
            #expect(ZenMarkdownParser.cachedBlocks(from: prefix, isStreaming: true) == ZenMarkdownParser.blocks(from: prefix))
        }
        #expect(ZenMarkdownParser.cachedBlocks(from: mixedDocument, isStreaming: false) == ZenMarkdownParser.blocks(from: mixedDocument))
    }
}

@Suite("ZenMarkdownCodePresentation caching")
struct ZenMarkdownCodePresentationCachingTests {

    @Test("a completed block keeps its highlighting while the last block grows")
    func completedBlocksStayCached() {
        let stable = "let stable\(UUID().uuidString.prefix(8)) = 1"
        let first = ZenMarkdownCodePresentation.make(
            language: "swift",
            code: stable,
            isStreaming: ZenMarkdownView.isOpenBlock(at: 0, count: 2, isStreaming: true)
        )
        // The growing last block churns through many versions.
        var growing = "let growing\(UUID().uuidString.prefix(8)) = ["
        for index in 0..<64 {
            growing += "\(index), "
            _ = ZenMarkdownCodePresentation.make(language: "swift", code: growing, isStreaming: true)
        }
        #expect(ZenMarkdownCodePresentation.cachedPresentation(language: "swift", code: stable) == first)
        // The open block's versions never reach the cache of completed blocks.
        #expect(ZenMarkdownCodePresentation.cachedPresentation(language: "swift", code: growing) == nil)
        #expect(ZenMarkdownCodePresentation.cachedPresentation(language: "swift", code: growing, isStreaming: true) != nil)
    }

}
